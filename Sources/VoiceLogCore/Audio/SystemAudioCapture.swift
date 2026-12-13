import AVFoundation
import CoreAudio
import Foundation
import OSLog

/// Captures everything the Mac is playing — i.e. the remote participants of a call —
/// via a CoreAudio Process Tap, and appends it to a track file.
///
/// Using CoreAudio Process Taps (`CATapDescription` + `AudioHardwareCreateProcessTap`) instead
/// of ScreenCaptureKit brings two major advantages:
/// 1. It uses only the **System Audio Recording** TCC grant (`NSAudioCaptureUsageDescription`),
///    never prompting for Screen Recording permission or requiring a dummy display filter.
/// 2. It watches for Bluetooth HFP sample-rate switches (e.g. AirPods dropping from 48 kHz to
///    16 kHz when a call activates the headset mic) and default output device changes, rebuilding
///    the private aggregate device automatically while `TrackWriter` pads any brief gap with
///    silence so *file time == session time* holds across transitions.
///
/// VoiceLog's own process audio is excluded via `stereoGlobalTapButExcludeProcesses`, so
/// previewing a past recording while capturing a new one never feeds back into the system track.
public final class SystemAudioCapture: @unchecked Sendable {

    public enum CaptureError: Error, LocalizedError {
        case noOutputDevice
        case tapCreationFailed(OSStatus)
        case tapFormatUnavailable(OSStatus)
        case aggregateDeviceFailed(OSStatus)
        case ioProcFailed(OSStatus)
        case deviceStartFailed(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .noOutputDevice:
                return L10n.tr("시스템 오디오를 캡처할 기본 출력 장치를 찾을 수 없습니다.")
            case .tapCreationFailed(let status):
                return L10n.tr("error.systemAudio.tapCreationFailed", Int(status))
            case .tapFormatUnavailable(let status):
                return L10n.tr("시스템 오디오 탭 포맷을 읽을 수 없습니다 (오류 코드 %d).", Int(status))
            case .aggregateDeviceFailed(let status):
                return L10n.tr("시스템 오디오 통합 장치를 생성할 수 없습니다 (오류 코드 %d).", Int(status))
            case .ioProcFailed(let status):
                return L10n.tr("시스템 오디오 입력 콜백을 등록할 수 없습니다 (오류 코드 %d).", Int(status))
            case .deviceStartFailed(let status):
                return L10n.tr("시스템 오디오 장치 시작에 실패했습니다 (오류 코드 %d).", Int(status))
            }
        }
    }

    private let writer: TrackWriter
    private let targetAppBundleID: String?
    private let observer: (@Sendable (CapturedAudio) -> Void)?
    private let onLevel: (@Sendable (Float) -> Void)?
    private let log = Logger(subsystem: "app.voicelog", category: "SystemAudioCapture")
    private let controlQueue = DispatchQueue(
        label: "app.voicelog.systemaudio.control", qos: .userInitiated)

    // Protected by `controlQueue`.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var listeners:
        [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var activeSampleRate: Float64 = 0
    private var activeOutputUID: String?
    private var activeTargetProcessObjects: Set<AudioObjectID> = []
    private var sessionStartHostSeconds: TimeInterval = 0
    private var isRunning = false
    private var rebuildWorkItem: DispatchWorkItem?

    private static let rebuildDebounceSeconds: TimeInterval = 0.3
    private static let maxRebuildRetries = 6

    public init(
        writer: TrackWriter,
        targetAppBundleID: String? = nil,
        observer: (@Sendable (CapturedAudio) -> Void)? = nil,
        onLevel: (@Sendable (Float) -> Void)? = nil
    ) {
        self.writer = writer
        let trimmed = targetAppBundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.targetAppBundleID = trimmed.isEmpty ? nil : trimmed
        self.observer = observer
        self.onLevel = onLevel
    }

    deinit {
        controlQueue.sync {
            isRunning = false
            teardownTapLocked()
        }
    }

    public func start(sessionStartHostSeconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            controlQueue.async { [self] in
                self.sessionStartHostSeconds = sessionStartHostSeconds
                self.isRunning = true
                do {
                    try self.buildAndStartTapLocked()
                    continuation.resume()
                } catch {
                    self.isRunning = false
                    self.teardownTapLocked()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            controlQueue.async { [self] in
                self.isRunning = false
                self.teardownTapLocked()
                continuation.resume()
            }
        }
    }

    // MARK: - CoreAudio Tap Lifecycle (`controlQueue` only)

    private func buildAndStartTapLocked() throws {
        let description: CATapDescription
        if let targetBundleID = self.targetAppBundleID {
            // Watch CoreAudio's process list so helper processes spawned mid-call (e.g. a browser
            // tab joining a meeting after Record was pressed) are picked up automatically.
            addListenerLocked(
                AudioObjectID(kAudioObjectSystemObject),
                kAudioHardwarePropertyProcessObjectList
            ) { [weak self] in
                guard let self, self.isRunning, let bundleID = self.targetAppBundleID else { return }
                let updated = Set(AudioTargetAppDiscovery.processObjects(matchingBundleID: bundleID))
                guard updated != self.activeTargetProcessObjects else { return }
                self.scheduleRebuildLocked(reason: "target app audio process list changed")
            }

            let targetObjects = AudioTargetAppDiscovery.processObjects(matchingBundleID: targetBundleID)
            self.activeTargetProcessObjects = Set(targetObjects)
            guard !targetObjects.isEmpty else {
                // Stay armed until the selected app begins outputting audio; TrackWriter pads
                // any leading silence automatically so session timeline alignment stays intact.
                log.info(
                    "Target app \(targetBundleID, privacy: .public) has no active audio processes yet; waiting for audio."
                )
                return
            }
            description = CATapDescription(stereoMixdownOfProcesses: targetObjects)
            description.name = "VoiceLog App Audio (\(targetBundleID))"
        } else {
            let excludedProcesses = Self.currentProcessAudioObjects()
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcesses)
            description.name = "VoiceLog System Audio"
        }
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            throw CaptureError.tapCreationFailed(tapStatus)
        }
        self.tapID = newTapID

        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = Self.propertyAddress(kAudioTapPropertyFormat)
        let formatStatus = AudioObjectGetPropertyData(
            newTapID, &formatAddress, 0, nil, &asbdSize, &asbd)
        guard formatStatus == noErr else {
            throw CaptureError.tapFormatUnavailable(formatStatus)
        }

        guard let outputUID = Self.defaultOutputDeviceUID() else {
            throw CaptureError.noOutputDevice
        }
        self.activeOutputUID = outputUID

        // A private aggregate device clocked by the default output device keeps the tap
        // invisible in Sound Settings and running continuously even across silence intervals.
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "VoiceLog System Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary, &newAggregateID)
        guard aggStatus == noErr, newAggregateID != kAudioObjectUnknown else {
            throw CaptureError.aggregateDeviceFailed(aggStatus)
        }
        self.aggregateDeviceID = newAggregateID

        // Bluetooth headsets in hands-free (HFP) mode run the output device at 16 kHz while the
        // tap metadata can still report 48 kHz. Always label buffers with the device's actual
        // nominal sample rate so the recording is never sped up by 3x.
        let initialTapRate = asbd.mSampleRate
        if let deviceRate = Self.nominalSampleRate(of: newAggregateID),
            deviceRate > 0, deviceRate != asbd.mSampleRate
        {
            log.info(
                "Tap reported \(Int(asbd.mSampleRate)) Hz but aggregate device runs at \(Int(deviceRate)) Hz; using device rate."
            )
            asbd.mSampleRate = deviceRate
        }
        self.activeSampleRate = asbd.mSampleRate

        guard
            let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: asbd.mSampleRate,
                channels: 1,
                interleaved: false)
        else {
            throw CaptureError.tapFormatUnavailable(kAudioFormatUnsupportedDataFormatError)
        }

        // Watch for mid-call sample-rate or default-output changes and rebuild cleanly.
        addListenerLocked(newAggregateID, kAudioDevicePropertyNominalSampleRate) { [weak self] in
            guard let self, self.isRunning,
                let newRate = Self.nominalSampleRate(of: self.aggregateDeviceID),
                newRate != self.activeSampleRate
            else { return }
            self.scheduleRebuildLocked(
                reason: "device sample rate changed to \(Int(newRate)) Hz")
        }

        addListenerLocked(newTapID, kAudioTapPropertyFormat) { [weak self] in
            guard let self, self.isRunning,
                let newRate = Self.tapSampleRate(of: self.tapID),
                newRate != initialTapRate
            else { return }
            self.scheduleRebuildLocked(reason: "tap format rate changed to \(Int(newRate)) Hz")
        }

        addListenerLocked(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDefaultOutputDevice
        ) { [weak self] in
            guard let self, self.isRunning else { return }
            let newUID = Self.defaultOutputDeviceUID()
            guard newUID != self.activeOutputUID else { return }
            self.scheduleRebuildLocked(reason: "default output device changed")
        }

        let writer = self.writer
        let observer = self.observer
        let onLevel = self.onLevel
        let startHostSeconds = self.sessionStartHostSeconds
        let tapChannels = Int(max(1, asbd.mChannelsPerFrame))
        let isInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0

        var newIOProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&newIOProcID, newAggregateID, nil) {
            _, inInputData, inInputTime, _, _ in
            guard
                let monoBuffer = Self.extractMonoBuffer(
                    from: inInputData,
                    tapChannels: tapChannels,
                    isInterleaved: isInterleaved,
                    isFloat: isFloat,
                    monoFormat: monoFormat),
                monoBuffer.frameLength > 0
            else { return }

            if let onLevel {
                onLevel(AudioLevels.normalizedLevel(from: monoBuffer))
            }

            let hostTime =
                inInputTime.pointee.mFlags.contains(.hostTimeValid)
                ? inInputTime.pointee.mHostTime
                : mach_absolute_time()
            let sessionTime = max(0, AVAudioTime.seconds(forHostTime: hostTime) - startHostSeconds)
            writer.append(monoBuffer, atSessionTime: sessionTime)
            if let observer, let copy = CapturedAudio(copying: monoBuffer) {
                observer(copy)
            }
        }
        guard ioStatus == noErr, let newIOProcID else {
            throw CaptureError.ioProcFailed(ioStatus)
        }
        self.ioProcID = newIOProcID

        let startStatus = AudioDeviceStart(newAggregateID, newIOProcID)
        guard startStatus == noErr else {
            throw CaptureError.deviceStartFailed(startStatus)
        }

        log.info(
            "System audio process tap started on \(outputUID, privacy: .public) at \(Int(asbd.mSampleRate)) Hz (\(tapChannels) ch)."
        )
    }

    private func scheduleRebuildLocked(reason: String, attempt: Int = 0) {
        rebuildWorkItem?.cancel()
        let delay =
            attempt == 0
            ? Self.rebuildDebounceSeconds
            : min(5.0, Double(attempt))
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.log.info(
                "Rebuilding system audio tap (\(reason, privacy: .public), attempt \(attempt + 1)).")
            self.teardownTapLocked()
            do {
                try self.buildAndStartTapLocked()
            } catch {
                self.log.error(
                    "System audio tap rebuild failed (attempt \(attempt + 1)): \(error.localizedDescription, privacy: .public)"
                )
                // Always keep watching for the default output device to come back, and retry
                // transient CoreAudio/Bluetooth switch failures instead of going permanently silent.
                self.addListenerLocked(
                    AudioObjectID(kAudioObjectSystemObject),
                    kAudioHardwarePropertyDefaultOutputDevice
                ) { [weak self] in
                    guard let self, self.isRunning else { return }
                    self.scheduleRebuildLocked(reason: "default output device changed after failure")
                }
                if attempt + 1 < Self.maxRebuildRetries {
                    self.scheduleRebuildLocked(reason: reason, attempt: attempt + 1)
                }
            }
        }
        rebuildWorkItem = work
        controlQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func addListenerLocked(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        handler: @escaping () -> Void
    ) {
        var address = Self.propertyAddress(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if AudioObjectAddPropertyListenerBlock(objectID, &address, controlQueue, block) == noErr {
            listeners.append((objectID, address, block))
        }
    }

    private func teardownTapLocked() {
        rebuildWorkItem?.cancel()
        rebuildWorkItem = nil

        for (objectID, address, block) in listeners {
            var mutableAddress = address
            AudioObjectRemovePropertyListenerBlock(objectID, &mutableAddress, controlQueue, block)
        }
        listeners.removeAll()

        if aggregateDeviceID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateDeviceID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }

        ioProcID = nil
        aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        activeSampleRate = 0
        activeOutputUID = nil
        activeTargetProcessObjects.removeAll()
    }

    // MARK: - PCM Downmix (Audio Thread Safe)

    /// Copies the process tap's audio buffer out of CoreAudio's callback memory and mixes it down
    /// to a standalone non-interleaved mono Float32 `AVAudioPCMBuffer`.
    static func extractMonoBuffer(
        from inputData: UnsafePointer<AudioBufferList>,
        tapChannels: Int,
        isInterleaved: Bool,
        isFloat: Bool,
        monoFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard isFloat else { return nil }
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard !list.isEmpty else { return nil }

        if isInterleaved || tapChannels == 1 {
            // The tap's stream comes after any input streams belonging to the output sub-device.
            guard
                let tapBuf = list.last(where: {
                    Int($0.mNumberChannels) == tapChannels
                        && $0.mData != nil
                        && $0.mDataByteSize > 0
                }),
                let rawData = tapBuf.mData
            else { return nil }

            let bytesPerFrame = MemoryLayout<Float>.size * tapChannels
            let frameCount = Int(tapBuf.mDataByteSize) / bytesPerFrame
            guard frameCount > 0,
                let out = AVAudioPCMBuffer(
                    pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frameCount)),
                let dst = out.floatChannelData?[0]
            else { return nil }
            out.frameLength = AVAudioFrameCount(frameCount)

            let src = rawData.assumingMemoryBound(to: Float.self)
            if tapChannels == 1 {
                dst.update(from: src, count: frameCount)
            } else if tapChannels == 2 {
                for frame in 0..<frameCount {
                    dst[frame] = 0.5 * (src[frame * 2] + src[frame * 2 + 1])
                }
            } else {
                let scale = 1.0 / Float(tapChannels)
                for frame in 0..<frameCount {
                    var sum: Float = 0
                    let base = frame * tapChannels
                    for ch in 0..<tapChannels { sum += src[base + ch] }
                    dst[frame] = sum * scale
                }
            }
            return out
        } else {
            // Non-interleaved multi-channel tap: take the trailing `tapChannels` mono buffers.
            let monoBuffers = list.filter {
                $0.mNumberChannels == 1 && $0.mData != nil && $0.mDataByteSize > 0
            }
            guard monoBuffers.count >= tapChannels else { return nil }
            let slice = Array(monoBuffers.suffix(tapChannels))
            let frameCount = Int(slice[0].mDataByteSize) / MemoryLayout<Float>.size
            guard frameCount > 0,
                let out = AVAudioPCMBuffer(
                    pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frameCount)),
                let dst = out.floatChannelData?[0]
            else { return nil }
            out.frameLength = AVAudioFrameCount(frameCount)

            let scale = 1.0 / Float(tapChannels)
            for frame in 0..<frameCount { dst[frame] = 0 }
            for buf in slice {
                guard let rawData = buf.mData else { continue }
                let src = rawData.assumingMemoryBound(to: Float.self)
                let count = min(frameCount, Int(buf.mDataByteSize) / MemoryLayout<Float>.size)
                for frame in 0..<count {
                    dst[frame] += src[frame] * scale
                }
            }
            return out
        }
    }

    // MARK: - CoreAudio Property Queries

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain)
    }

    private static func currentProcessAudioObjects() -> [AudioObjectID] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let myPID = getpid()
        var result = Set<AudioObjectID>()

        var translateAddress = propertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pidValue = myPID
        var processObj = AudioObjectID(kAudioObjectUnknown)
        var objSize = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(
            systemObject,
            &translateAddress,
            UInt32(MemoryLayout<pid_t>.size),
            &pidValue,
            &objSize,
            &processObj) == noErr,
            processObj != kAudioObjectUnknown
        {
            result.insert(processObj)
        }

        var listAddress = propertyAddress(kAudioHardwarePropertyProcessObjectList)
        var listSize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(systemObject, &listAddress, 0, nil, &listSize) == noErr,
            listSize > 0
        {
            var objects = [AudioObjectID](
                repeating: 0, count: Int(listSize) / MemoryLayout<AudioObjectID>.size)
            if AudioObjectGetPropertyData(
                systemObject, &listAddress, 0, nil, &listSize, &objects) == noErr
            {
                for obj in objects {
                    var pidAddr = propertyAddress(kAudioProcessPropertyPID)
                    var objPID: pid_t = 0
                    var pidSize = UInt32(MemoryLayout<pid_t>.size)
                    if AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &objPID) == noErr,
                        objPID == myPID
                    {
                        result.insert(obj)
                    }
                }
            }
        }

        return Array(result)
    }

    private static func defaultOutputDeviceUID() -> String? {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var devAddress = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var devSize = UInt32(MemoryLayout<AudioObjectID>.size)
        guard
            AudioObjectGetPropertyData(
                systemObject, &devAddress, 0, nil, &devSize, &deviceID) == noErr,
            deviceID != kAudioObjectUnknown
        else { return nil }

        var uidAddress = propertyAddress(kAudioDevicePropertyDeviceUID)
        var cfUID: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard
            AudioObjectGetPropertyData(deviceID, &uidAddress, 0, nil, &uidSize, &cfUID) == noErr,
            let cfUID
        else { return nil }
        return cfUID.takeRetainedValue() as String
    }

    private static func nominalSampleRate(of deviceID: AudioObjectID) -> Float64? {
        var addr = propertyAddress(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr,
            rate > 0
        else { return nil }
        return rate
    }

    private static func tapSampleRate(of tapID: AudioObjectID) -> Float64? {
        var addr = propertyAddress(kAudioTapPropertyFormat)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd) == noErr,
            asbd.mSampleRate > 0
        else { return nil }
        return asbd.mSampleRate
    }
}
