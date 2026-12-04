import AVFoundation
import Foundation
import OSLog

/// Detects speakerphone acoustic echo between a recorded microphone track and system-audio track,
/// and non-destructively masks pure-echo spans in a temporary copy before speech recognition.
///
/// Without headphones, remote participants' voices from the Mac's speakers leak into the local
/// microphone at a consistent room acoustic lag (typically 10–150 ms, or a steady inter-track
/// latency offset up to 2 s). Because VoiceLog captures both tracks to aligned 16 kHz mono WAV
/// files (*file time == session time*), we can compare their 10 ms loudness envelopes across the
/// whole meeting before transcribing:
///
/// - **Headphone safety**: Echo is declared present only with strong statistical evidence at a
///   consistent lag. When someone wears headphones, `isEchoPresent` is `false` and neither audio
///   nor microphone segments are touched.
/// - **Double-talk safety**: Pre-STT masking zeroes out only blocks where the system track is
///   active, the local 1 s envelope tracks the system track closely (`r >= 0.72`), *and* the
///   microphone amplitude stays within the room's measured leak gain (`<= 1.45 × medianLeakGain`).
///   Whenever the local user speaks — during pauses or over remote participants — their voice
///   passes through untouched.
public enum EchoDetector {

    private static let log = Logger(subsystem: "app.voicelog", category: "EchoDetector")

    /// Duration of one RMS envelope block (10 ms = 160 samples at 16 kHz).
    public static let blockSeconds: TimeInterval = 0.01
    /// Number of 10 ms blocks in one correlation analysis window (2.0 s).
    static let windowBlocks = 200
    /// Maximum room acoustic lag searched in the near pass (300 ms).
    static let maxNearLagBlocks = 30
    /// Maximum steady inter-track offset searched in the far pass (2.0 s).
    static let maxFarLagBlocks = 200

    static let systemLoudThreshold: Float = 0.004
    static let micActiveThreshold: Float = 0.0006
    static let correlationThreshold: Float = 0.60

    static let minActiveWindows = 10
    static let minCorrelationRate: Double = 0.40
    static let strongCorrelationRate: Double = 0.55
    static let minSteadyLagShare: Double = 0.70

    // Short recordings (15–30 s) may have fewer than 10 two-second active windows; require a
    // markedly stricter rate, lag steadiness, and correlation so random overlap never passes.
    static let shortMinActiveWindows = 4
    static let shortMinRate: Double = 0.75
    static let shortMinSteadyShare: Double = 0.80
    static let shortMinMeanCorrelation: Float = 0.72

    static let farMinActiveWindows = 15
    static let farStrongCorrelation: Float = 0.70

    static let minLineSpeakingBlocks = 20
    static let knownLagShare: Double = 0.20
    static let lagSlackBlocks = 2
    static let loudRatioMultiplier: Float = 2.0
    static let pureCorrelationThreshold: Float = 0.80
    static let pureRatioMultiplier: Float = 1.5
    static let pureCoverageThreshold: Double = 0.40

    // Pre-STT pure-echo block masking thresholds.
    static let maskLocalWindowHalfBlocks = 50  // 1.0 s local window
    static let maskLocalMinSpeakingBlocks = 20
    static let maskLocalCorrelationThreshold: Float = 0.72
    static let maskLeakMargin: Float = 1.45
    static let maskRampSeconds: TimeInterval = 0.004

    /// Per-segment audio evidence evaluated against the meeting's measured echo model.
    public struct SpanEvidence: Sendable, Equatable {
        /// The mic envelope closely tracked the system envelope at a known room lag over this span.
        public let correlated: Bool
        /// The span falls inside a 2 s window that correlated globally.
        public let inCorrelatedWindow: Bool
        /// The mic level over this span stayed within `2.0 × medianLeakGain` (i.e. not louder
        /// than speakerphone leakage; if `false`, the local user was likely speaking loudly).
        public let withinLeakLevel: Bool
        /// Strong evidence that this span contains *only* speakerphone echo (`r >= 0.80`,
        /// `ratio <= 1.5 × gain`, `coverage >= 40%`).
        public let isPureEcho: Bool

        public init(
            correlated: Bool,
            inCorrelatedWindow: Bool,
            withinLeakLevel: Bool,
            isPureEcho: Bool
        ) {
            self.correlated = correlated
            self.inCorrelatedWindow = inCorrelatedWindow
            self.withinLeakLevel = withinLeakLevel
            self.isPureEcho = isPureEcho
        }
    }

    /// Global echo analysis for one recording session.
    public struct Analysis: Sendable {
        /// True only when statistically steady acoustic echo was detected between the tracks.
        public let isEchoPresent: Bool
        /// Room acoustic lag(s) in 10 ms blocks (or `[offsetBlocks]` when a steady far offset exists).
        public let knownLags: [Int]
        /// Dominant lag in 10 ms blocks.
        public let primaryLag: Int
        /// Steady inter-track offset in 10 ms blocks when the mic lags > 300 ms behind system audio.
        public let offsetBlocks: Int
        /// Median `micRMS / systemRMS` ratio across correlated windows.
        public let medianLeakGain: Float
        /// Number of 2 s windows where both tracks carried audible signal.
        public let activeWindows: Int
        /// Indices of 2 s windows (in system-track coordinates) that correlated.
        public let correlatedWindows: Set<Int>

        let micEnvelope: [Float]
        let systemEnvelope: [Float]

        /// Steady inter-track offset in seconds (0 when both tracks share the same clock).
        public var offsetSeconds: TimeInterval {
            TimeInterval(offsetBlocks) * EchoDetector.blockSeconds
        }

        /// Dominant acoustic lag in milliseconds (for logging/diagnostics).
        public var primaryLagMilliseconds: Int {
            primaryLag * 10
        }

        /// Empty result representing a session with no detected echo.
        public static let none = Analysis(
            isEchoPresent: false,
            knownLags: [],
            primaryLag: 0,
            offsetBlocks: 0,
            medianLeakGain: 0,
            activeWindows: 0,
            correlatedWindows: [],
            micEnvelope: [],
            systemEnvelope: [])

        /// Whether the mic tracked system audio in the 2 s window holding `time` (in mic seconds).
        public func isCorrelated(at time: TimeInterval) -> Bool {
            let block = Int(floor(time / EchoDetector.blockSeconds)) - offsetBlocks
            guard block >= 0 else { return false }
            return correlatedWindows.contains(block / EchoDetector.windowBlocks)
        }

        /// Evaluates audio-level echo evidence over a specific microphone segment time range.
        public func evaluate(range: TimeRange) -> SpanEvidence? {
            guard isEchoPresent, !knownLags.isEmpty, medianLeakGain > 0 else { return nil }

            let inWindow =
                isCorrelated(at: range.start)
                || isCorrelated(at: (range.start + range.end) * 0.5)
                || isCorrelated(at: range.end)

            let startBlock = max(
                0, Int(floor(range.start / EchoDetector.blockSeconds)) - offsetBlocks)
            let endBlock = min(
                systemEnvelope.count,
                Int(ceil(range.end / EchoDetector.blockSeconds)) - offsetBlocks)
            let spanCount = endBlock - startBlock
            guard spanCount > 0 else {
                return SpanEvidence(
                    correlated: false, inCorrelatedWindow: inWindow, withinLeakLevel: false,
                    isPureEcho: false)
            }

            var speakingCount = 0
            var systemSlice = [Float](repeating: 0, count: spanCount)
            var systemSum: Float = 0
            for i in 0..<spanCount {
                let v = systemEnvelope[startBlock + i]
                systemSlice[i] = v
                systemSum += v
                if v >= EchoDetector.systemLoudThreshold {
                    speakingCount += 1
                }
            }

            guard speakingCount >= EchoDetector.minLineSpeakingBlocks, systemSum > 0 else {
                return SpanEvidence(
                    correlated: false, inCorrelatedWindow: inWindow, withinLeakLevel: false,
                    isPureEcho: false)
            }

            let maxLag =
                offsetBlocks > 0
                ? EchoDetector.maxFarLagBlocks : EchoDetector.maxNearLagBlocks
            var bestCorr: Float = 0
            var bestLag = primaryLag
            var candidateLags = Set<Int>()
            for lag in knownLags {
                let low = max(0, lag - EchoDetector.lagSlackBlocks)
                let high = min(maxLag, lag + EchoDetector.lagSlackBlocks)
                for l in low...high { candidateLags.insert(l) }
            }

            var micSlice = [Float](repeating: 0, count: spanCount)
            for lag in candidateLags {
                for i in 0..<spanCount {
                    let mIdx = startBlock + i + lag
                    micSlice[i] = (mIdx >= 0 && mIdx < micEnvelope.count) ? micEnvelope[mIdx] : 0
                }
                let corr = EchoDetector.pearson(systemSlice, micSlice)
                if corr > bestCorr {
                    bestCorr = corr
                    bestLag = lag
                }
            }

            var micSum: Float = 0
            for i in 0..<spanCount {
                let mIdx = startBlock + i + bestLag
                if mIdx >= 0 && mIdx < micEnvelope.count {
                    micSum += micEnvelope[mIdx]
                }
            }
            let ratio = micSum / systemSum
            let coverage = Double(speakingCount) / Double(spanCount)

            let correlated = bestCorr >= EchoDetector.correlationThreshold
            let withinLeak = ratio <= EchoDetector.loudRatioMultiplier * medianLeakGain
            let pure =
                bestCorr >= EchoDetector.pureCorrelationThreshold
                && ratio <= EchoDetector.pureRatioMultiplier * medianLeakGain
                && coverage >= EchoDetector.pureCoverageThreshold

            return SpanEvidence(
                correlated: correlated,
                inCorrelatedWindow: inWindow,
                withinLeakLevel: withinLeak,
                isPureEcho: pure)
        }
    }

    // MARK: - Analysis Entry Points

    /// Analyzes two raw (un-normalized) track WAV files for acoustic speakerphone echo.
    public static func analyze(microphoneURL: URL, systemURL: URL) -> Analysis {
        guard
            let micEnv = computeEnvelope(from: microphoneURL),
            let sysEnv = computeEnvelope(from: systemURL),
            !micEnv.isEmpty, !sysEnv.isEmpty
        else { return .none }
        return analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
    }

    /// Analyzes raw Float32 sample buffers directly (useful for testing).
    public static func analyze(
        microphoneSamples: [Float],
        systemSamples: [Float],
        sampleRate: Double = CanonicalAudio.sampleRate
    ) -> Analysis {
        let blockFrames = max(1, Int(sampleRate * blockSeconds))
        let micEnv = computeEnvelope(samples: microphoneSamples, blockFrames: blockFrames)
        let sysEnv = computeEnvelope(samples: systemSamples, blockFrames: blockFrames)
        return analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
    }

    /// Core envelope-correlation analysis operating on 10 ms RMS arrays.
    public static func analyze(
        microphoneEnvelope micEnv: [Float],
        systemEnvelope sysEnv: [Float]
    ) -> Analysis {
        let commonLength = min(micEnv.count, sysEnv.count)
        guard commonLength >= windowBlocks else { return .none }

        struct Hit {
            let windowIndex: Int
            let lag: Int
            let corr: Float
            let ratio: Float
        }

        var activeWindows = 0
        var nearHits: [Hit] = []
        var farPendingStarts: [Int] = []

        var windowStart = 0
        while windowStart + windowBlocks + maxNearLagBlocks <= micEnv.count
            && windowStart + windowBlocks <= sysEnv.count
        {
            var sysMean: Float = 0
            var micMean: Float = 0
            for i in 0..<windowBlocks {
                sysMean += sysEnv[windowStart + i]
                micMean += micEnv[windowStart + i]
            }
            sysMean /= Float(windowBlocks)
            micMean /= Float(windowBlocks)

            if sysMean >= systemLoudThreshold && micMean >= micActiveThreshold {
                activeWindows += 1

                var speakingOffsets: [Int] = []
                var sysSpeaking: [Float] = []
                speakingOffsets.reserveCapacity(windowBlocks)
                sysSpeaking.reserveCapacity(windowBlocks)
                for i in 0..<windowBlocks {
                    let v = sysEnv[windowStart + i]
                    if v >= systemLoudThreshold {
                        speakingOffsets.append(i)
                        sysSpeaking.append(v)
                    }
                }

                if sysSpeaking.count >= minLineSpeakingBlocks {
                    var bestCorr: Float = 0
                    var bestLag = 0
                    var bestMicMean: Float = 0
                    var micSpeaking = [Float](repeating: 0, count: sysSpeaking.count)
                    let sysSpeakingMean = sysSpeaking.reduce(0, +) / Float(sysSpeaking.count)

                    for lag in 0...maxNearLagBlocks {
                        var sum: Float = 0
                        for j in 0..<speakingOffsets.count {
                            let v = micEnv[windowStart + speakingOffsets[j] + lag]
                            micSpeaking[j] = v
                            sum += v
                        }
                        let corr = pearson(sysSpeaking, micSpeaking)
                        if corr > bestCorr {
                            bestCorr = corr
                            bestLag = lag
                            bestMicMean = sum / Float(speakingOffsets.count)
                        }
                    }

                    if bestCorr >= correlationThreshold, sysSpeakingMean > 0 {
                        nearHits.append(
                            Hit(
                                windowIndex: windowStart / windowBlocks,
                                lag: bestLag,
                                corr: bestCorr,
                                ratio: bestMicMean / sysSpeakingMean))
                    } else {
                        farPendingStarts.append(windowStart)
                    }
                }
            }

            windowStart += windowBlocks
        }

        // Far lag search (310 ms – 2.0 s) for recordings where tracks sit at a steady offset.
        var farActive = 0
        var farHits: [Hit] = []
        for start in farPendingStarts {
            guard start + windowBlocks + maxFarLagBlocks <= micEnv.count else { continue }
            var speakingOffsets: [Int] = []
            var sysSpeaking: [Float] = []
            for i in 0..<windowBlocks {
                let v = sysEnv[start + i]
                if v >= systemLoudThreshold {
                    speakingOffsets.append(i)
                    sysSpeaking.append(v)
                }
            }
            guard sysSpeaking.count >= minLineSpeakingBlocks else { continue }
            farActive += 1

            let sysSpeakingMean = sysSpeaking.reduce(0, +) / Float(sysSpeaking.count)
            var bestCorr: Float = 0
            var bestLag = 0
            var bestMicMean: Float = 0
            var micSpeaking = [Float](repeating: 0, count: sysSpeaking.count)

            for lag in (maxNearLagBlocks + 1)...maxFarLagBlocks {
                var sum: Float = 0
                for j in 0..<speakingOffsets.count {
                    let v = micEnv[start + speakingOffsets[j] + lag]
                    micSpeaking[j] = v
                    sum += v
                }
                let corr = pearson(sysSpeaking, micSpeaking)
                if corr > bestCorr {
                    bestCorr = corr
                    bestLag = lag
                    bestMicMean = sum / Float(speakingOffsets.count)
                }
            }

            if bestCorr >= correlationThreshold, sysSpeakingMean > 0 {
                farHits.append(
                    Hit(
                        windowIndex: start / windowBlocks,
                        lag: bestLag,
                        corr: bestCorr,
                        ratio: bestMicMean / sysSpeakingMean))
            }
        }

        // Check steady far offset first.
        if farActive >= farMinActiveWindows,
            Double(farHits.count) / Double(farActive) >= minCorrelationRate
        {
            var lagCounts: [Int: Int] = [:]
            for hit in farHits { lagCounts[hit.lag, default: 0] += 1 }
            var modeLag = 0
            var mostCount = 0
            for lag in lagCounts.keys.sorted() {
                let neighborhood =
                    (lagCounts[lag - 1] ?? 0) + (lagCounts[lag] ?? 0) + (lagCounts[lag + 1] ?? 0)
                if neighborhood > mostCount {
                    mostCount = neighborhood
                    modeLag = lag
                }
            }
            let steadyFar = farHits.filter { abs($0.lag - modeLag) <= 1 }
            let steadyMeanCorr =
                steadyFar.isEmpty
                ? 0 : steadyFar.reduce(0) { $0 + $1.corr } / Float(steadyFar.count)

            if Double(steadyFar.count) / Double(farActive) >= minCorrelationRate,
                Double(steadyFar.count) / Double(farHits.count) >= minSteadyLagShare,
                steadyMeanCorr >= farStrongCorrelation,
                steadyFar.count > nearHits.count
            {
                let sortedRatios = steadyFar.map(\.ratio).sorted()
                let medianGain = sortedRatios[sortedRatios.count / 2]
                let windows = Set(steadyFar.map(\.windowIndex))
                return Analysis(
                    isEchoPresent: true,
                    knownLags: [modeLag],
                    primaryLag: modeLag,
                    offsetBlocks: modeLag,
                    medianLeakGain: medianGain,
                    activeWindows: activeWindows,
                    correlatedWindows: windows,
                    micEnvelope: micEnv,
                    systemEnvelope: sysEnv)
            }
        }

        // Check near room echo.
        guard activeWindows >= shortMinActiveWindows, !nearHits.isEmpty else {
            return .none
        }

        let rate = Double(nearHits.count) / Double(activeWindows)
        var lagCounts: [Int: Int] = [:]
        for hit in nearHits { lagCounts[hit.lag, default: 0] += 1 }
        let modeLag =
            lagCounts.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key > rhs.key
            }?.key ?? 0
        let steadyCount = nearHits.filter { abs($0.lag - modeLag) <= 1 }.count
        let steadyShare = Double(steadyCount) / Double(nearHits.count)
        let meanCorr = nearHits.reduce(0) { $0 + $1.corr } / Float(nearHits.count)

        let standardPresent =
            activeWindows >= minActiveWindows
            && rate >= minCorrelationRate
            && (rate >= strongCorrelationRate || steadyShare >= minSteadyLagShare)
        let shortPresent =
            activeWindows >= shortMinActiveWindows
            && rate >= shortMinRate
            && steadyShare >= shortMinSteadyShare
            && meanCorr >= shortMinMeanCorrelation

        guard standardPresent || shortPresent else {
            return .none
        }

        let knownLags = lagCounts
            .filter { Double($0.value) / Double(nearHits.count) >= knownLagShare }
            .map(\.key)
            .sorted()
        let finalKnownLags = knownLags.isEmpty ? [modeLag] : knownLags
        let sortedRatios = nearHits.map(\.ratio).sorted()
        let medianGain = sortedRatios[sortedRatios.count / 2]
        let windows = Set(nearHits.map(\.windowIndex))

        return Analysis(
            isEchoPresent: true,
            knownLags: finalKnownLags,
            primaryLag: modeLag,
            offsetBlocks: 0,
            medianLeakGain: medianGain,
            activeWindows: activeWindows,
            correlatedWindows: windows,
            micEnvelope: micEnv,
            systemEnvelope: sysEnv)
    }

    // MARK: - Pre-STT Non-Destructive Pure-Echo Masking

    /// Writes a temporary copy of `microphoneURL` with confirmed pure-echo blocks masked to silence,
    /// preserving the exact frame count and sample rate (*file time == session time*).
    ///
    /// - Returns: The number of 10 ms blocks masked to silence.
    @discardableResult
    public static func maskPureEcho(
        microphoneURL: URL,
        analysis: Analysis,
        outputURL: URL
    ) throws -> Int {
        let inputFile = try AVAudioFile(forReading: microphoneURL)
        let format = inputFile.processingFormat
        let frameCount = AVAudioFrameCount(inputFile.length)

        guard frameCount > 0 else {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try FileManager.default.copyItem(at: microphoneURL, to: outputURL)
            return 0
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw AudioPreprocessor.PreprocessorError.bufferAllocationFailed
        }
        try inputFile.read(into: buffer)

        var maskedBlocks = 0
        if let channelData = buffer.floatChannelData, Int(buffer.format.channelCount) > 0 {
            maskedBlocks = maskPureEcho(
                samples: channelData[0],
                count: Int(buffer.frameLength),
                sampleRate: format.sampleRate,
                analysis: analysis)
        }

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let outputFile = try AVAudioFile(
            forWriting: outputURL,
            settings: CanonicalAudio.fileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false)
        try outputFile.write(from: buffer)

        if maskedBlocks > 0 {
            log.info(
                "Masked \(maskedBlocks) pure-echo 10ms block(s) (\(Double(maskedBlocks) * 0.01, format: .fixed(precision: 1))s) from \(microphoneURL.lastPathComponent)."
            )
        }
        return maskedBlocks
    }

    /// Masks confirmed pure-echo 10 ms blocks in-place with smooth 4 ms boundary ramps.
    /// Never modifies blocks where the local user speaks louder than the room's leak ratio or
    /// where the system track is quiet.
    @discardableResult
    public static func maskPureEcho(
        samples: UnsafeMutablePointer<Float>,
        count: Int,
        sampleRate: Double = CanonicalAudio.sampleRate,
        analysis: Analysis
    ) -> Int {
        guard analysis.isEchoPresent, analysis.medianLeakGain > 0, count > 0 else { return 0 }

        let blockFrames = max(1, Int(sampleRate * blockSeconds))
        let totalBlocks = (count + blockFrames - 1) / blockFrames
        let micEnv = analysis.micEnvelope
        let sysEnv = analysis.systemEnvelope
        let lag = analysis.primaryLag
        guard totalBlocks > 0, !micEnv.isEmpty, !sysEnv.isEmpty else { return 0 }

        let leakCeiling = analysis.medianLeakGain * maskLeakMargin
        var isPureEchoBlock = [Bool](repeating: false, count: totalBlocks)

        // Precompute local correlation per 20-block (200 ms) stride over a 1.0 s window so a
        // 1-hour meeting finishes in a few milliseconds.
        let strideBlocks = 20
        let strideCount = (totalBlocks + strideBlocks - 1) / strideBlocks
        var localCorrelated = [Bool](repeating: false, count: strideCount)

        for s in 0..<strideCount {
            let center = s * strideBlocks + strideBlocks / 2
            let lo = max(lag, center - maskLocalWindowHalfBlocks)
            let hi = min(min(micEnv.count, sysEnv.count + lag), center + maskLocalWindowHalfBlocks)
            guard hi - lo >= maskLocalMinSpeakingBlocks else { continue }

            var sysWindow: [Float] = []
            var micWindow: [Float] = []
            sysWindow.reserveCapacity(hi - lo)
            micWindow.reserveCapacity(hi - lo)
            for b in lo..<hi {
                let sv = sysEnv[b - lag]
                if sv >= systemLoudThreshold {
                    sysWindow.append(sv)
                    micWindow.append(micEnv[b])
                }
            }
            if sysWindow.count >= maskLocalMinSpeakingBlocks {
                localCorrelated[s] = pearson(sysWindow, micWindow) >= maskLocalCorrelationThreshold
            } else {
                // Sparse syllable burst near a long pause: fall back to the enclosing 2 s window.
                let sysWindowIdx = max(0, center - lag) / windowBlocks
                localCorrelated[s] = analysis.correlatedWindows.contains(sysWindowIdx)
            }
        }

        var maskedCount = 0
        for b in 0..<totalBlocks {
            guard b < micEnv.count else { break }
            let sysIdx = b - lag
            guard sysIdx >= 0, sysIdx < sysEnv.count else { continue }
            guard sysEnv[sysIdx] >= micActiveThreshold else { continue }
            guard localCorrelated[b / strideBlocks] else { continue }

            // Check that neither this block nor its immediate ±20 ms neighbors exceed the leak
            // ceiling — protects soft local speech onsets during double-talk.
            let nLo = max(lag, b - 2)
            let nHi = min(min(micEnv.count, sysEnv.count + lag) - 1, b + 2)
            var withinLeak = true
            if nLo <= nHi {
                for nb in nLo...nHi {
                    let sVal = sysEnv[nb - lag]
                    let expectedCeiling = max(micActiveThreshold * 2, sVal * leakCeiling)
                    if micEnv[nb] > expectedCeiling {
                        withinLeak = false
                        break
                    }
                }
            }
            if withinLeak {
                isPureEchoBlock[b] = true
                maskedCount += 1
            }
        }

        guard maskedCount > 0 else { return 0 }

        let rampFrames = max(1, min(blockFrames / 2, Int(sampleRate * maskRampSeconds)))
        let audibleBoundaryFloor: Float = 0.002
        for b in 0..<totalBlocks where isPureEchoBlock[b] {
            let offset = b * blockFrames
            let len = min(blockFrames, count - offset)
            // Only ramp against an adjacent unmasked block if it actually carries audible speech;
            // ramping against a silent pause would preserve a 4 ms spike of echo at every burst edge.
            let prevActive =
                (b > 0 && !isPureEchoBlock[b - 1]
                    && b - 1 < micEnv.count && micEnv[b - 1] >= audibleBoundaryFloor)
            let nextActive =
                (b + 1 < totalBlocks && !isPureEchoBlock[b + 1]
                    && b + 1 < micEnv.count && micEnv[b + 1] >= audibleBoundaryFloor)

            for i in 0..<len {
                var factor: Float = 0
                if prevActive && i < rampFrames {
                    factor = max(factor, 1.0 - Float(i + 1) / Float(rampFrames))
                }
                if nextActive && i >= len - rampFrames {
                    let distFromEnd = len - i
                    factor = max(factor, 1.0 - Float(distFromEnd) / Float(rampFrames))
                }
                samples[offset + i] *= factor
            }
        }

        return maskedCount
    }

    // MARK: - Envelope & Statistics Helpers

    private static func computeEnvelope(from url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0 else { return nil }

        let blockFrames = max(1, Int(sampleRate * blockSeconds))
        // Read multiples of `blockFrames` so RMS blocks stay exact across read boundaries.
        let blocksPerRead = 400  // 4 seconds per read
        let readFrames = AVAudioFrameCount(blockFrames * blocksPerRead)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: readFrames) else {
            return nil
        }

        var envelope: [Float] = []
        envelope.reserveCapacity(Int(file.length) / blockFrames + 1)

        while file.framePosition < file.length {
            do {
                try file.read(into: buffer)
            } catch {
                return nil
            }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            let samples = channels[0]

            var offset = 0
            while offset < frames {
                let len = min(blockFrames, frames - offset)
                var sumSq: Float = 0
                for i in 0..<len {
                    let s = samples[offset + i]
                    sumSq += s * s
                }
                envelope.append(sqrt(sumSq / Float(len)))
                offset += len
            }
        }

        return envelope
    }

    private static func computeEnvelope(samples: [Float], blockFrames: Int) -> [Float] {
        guard !samples.isEmpty, blockFrames > 0 else { return [] }
        var envelope: [Float] = []
        envelope.reserveCapacity((samples.count + blockFrames - 1) / blockFrames)
        var offset = 0
        while offset < samples.count {
            let len = min(blockFrames, samples.count - offset)
            var sumSq: Float = 0
            for i in 0..<len {
                let s = samples[offset + i]
                sumSq += s * s
            }
            envelope.append(sqrt(sumSq / Float(len)))
            offset += len
        }
        return envelope
    }

    static func pearson(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        guard n > 1 else { return 0 }
        var sumA: Double = 0
        var sumB: Double = 0
        for i in 0..<n {
            sumA += Double(a[i])
            sumB += Double(b[i])
        }
        let meanA = sumA / Double(n)
        let meanB = sumB / Double(n)

        var cov: Double = 0
        var varA: Double = 0
        var varB: Double = 0
        for i in 0..<n {
            let da = Double(a[i]) - meanA
            let db = Double(b[i]) - meanB
            cov += da * db
            varA += da * da
            varB += db * db
        }
        guard varA > 0, varB > 0 else { return 0 }
        return Float(cov / sqrt(varA * varB))
    }
}
