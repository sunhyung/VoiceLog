import AVFoundation
import CoreAudio
import Foundation
import os

/// A physical or virtual audio input device (microphone) available on this Mac.
public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let isDefault: Bool

    public init(id: AudioObjectID, uid: String, name: String, isDefault: Bool) {
        self.id = id
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
    }

    /// Lists every usable audio input device currently connected to this Mac, default first.
    public static func availableDevices() -> [AudioInputDevice] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let defaultID = defaultInputDeviceID()

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr,
            size > 0
        else { return [] }

        var deviceIDs = [AudioObjectID](
            repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &deviceIDs) == noErr
        else { return [] }

        var devices: [AudioInputDevice] = []
        for devID in deviceIDs {
            guard hasInputStreams(devID), canBeDefaultInput(devID) else { continue }
            guard let uid = stringProperty(devID, selector: kAudioDevicePropertyDeviceUID),
                let name = stringProperty(devID, selector: kAudioObjectPropertyName),
                !uid.isEmpty, !name.isEmpty
            else { continue }
            devices.append(
                AudioInputDevice(
                    id: devID,
                    uid: uid,
                    name: name,
                    isDefault: devID == defaultID))
        }

        return devices.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Resolves a persisted device UID back to a live `AudioObjectID`, or `nil` if disconnected.
    public static func deviceID(forUID uid: String) -> AudioObjectID? {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cfUID: CFString = uid as CFString
        var devID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &cfUID) { ptr in
            AudioObjectGetPropertyData(
                systemObject, &address, UInt32(MemoryLayout<CFString>.size), ptr, &size, &devID)
        }
        guard status == noErr, devID != kAudioObjectUnknown, hasInputStreams(devID) else {
            return nil
        }
        return devID
    }

    // MARK: - CoreAudio Property Queries

    private static func defaultInputDeviceID() -> AudioObjectID? {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var devID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &devID) == noErr,
            devID != kAudioObjectUnknown
        else { return nil }
        return devID
    }

    private static func hasInputStreams(_ devID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(devID, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func canBeDefaultInput(_ devID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceCanBeDefaultDevice,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var canBeDefault: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(devID, &address, 0, nil, &size, &canBeDefault) == noErr
            && canBeDefault != 0
    }

    private static func stringProperty(
        _ devID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(devID, &address, 0, nil, &size, &value) == noErr,
            let value
        else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// Instantaneous normalized audio levels (0.0…1.0) for the microphone and system-audio tracks.
public struct AudioLevels: Sendable, Equatable {
    public var microphone: Float
    public var system: Float

    public static let zero = AudioLevels(microphone: 0, system: 0)

    public init(microphone: Float, system: Float) {
        self.microphone = microphone
        self.system = system
    }

    /// Maps an `AVAudioPCMBuffer`'s RMS amplitude onto a perceptual `0.0…1.0` meter scale
    /// (`-55 dBFS` → `0.0`, `-6 dBFS` → `1.0`).
    public static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channelData = buffer.floatChannelData else { return 0 }
        let samples = channelData[0]
        var sumSq: Float = 0
        for i in 0..<frames {
            let s = samples[i]
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(frames))
        return normalizedLevel(fromRMS: rms)
    }

    /// Converts linear RMS (`0…1`) into a perceptual `0.0…1.0` meter scale.
    public static func normalizedLevel(fromRMS rms: Float) -> Float {
        guard rms > 1e-6 else { return 0 }
        let db = 20.0 * log10(rms)
        let minDB: Float = -55.0
        let maxDB: Float = -6.0
        let normalized = (db - minDB) / (maxDB - minDB)
        return min(max(normalized, 0), 1)
    }
}

/// Lock-protected latest level snapshot updated on real-time audio threads and read on the UI tick.
final class AudioLevelMonitor: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: AudioLevels.zero)

    func updateMicrophone(_ level: Float) {
        state.withLock { $0.microphone = level }
    }

    func updateSystem(_ level: Float) {
        state.withLock { $0.system = level }
    }

    func reset() {
        state.withLock { $0 = .zero }
    }

    func snapshot() -> AudioLevels {
        state.withLock { $0 }
    }
}
