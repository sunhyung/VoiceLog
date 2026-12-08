import AVFoundation
import Foundation
import Testing
@testable import VoiceLogCore

private func writeDummyWAV(to url: URL, durationSeconds: Double, sampleRate: Double = 16_000) throws
{
    let frameCount = AVAudioFrameCount(durationSeconds * sampleRate)
    let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
    buffer.frameLength = frameCount
    let samples = buffer.floatChannelData![0]
    for i in 0..<Int(frameCount) {
        samples[i] = 0.2 * sin(Float(2.0 * Double.pi * 440.0 * Double(i) / sampleRate))
    }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]
    let file = try AVAudioFile(
        forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
}

@Suite("Dual-Track Playback Cursor")
struct DualTrackPlaybackCursorTests {

    @Test("Nil track follows segments chronologically across both microphone and system tracks")
    func crossTrackNavigation() {
        let s1 = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 0, end: 4), text: "Hello", isFinal: true)
        let s2 = TranscriptSegment(
            track: .system, speakerID: "s1",
            range: TimeRange(start: 5, end: 9), text: "Hi there", isFinal: true)
        let s3 = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 10, end: 14), text: "Let's begin", isFinal: true)
        let all = [s1, s2, s3]

        #expect(PlaybackCursor.activeSegment(in: all, track: nil, at: 6)?.id == s2.id)
        #expect(PlaybackCursor.segment(after: 4.5, in: all, track: nil)?.id == s2.id)
        #expect(PlaybackCursor.segment(after: 6.0, in: all, track: nil)?.id == s3.id)
        #expect(PlaybackCursor.segment(before: 5.2, in: all, track: nil)?.id == s1.id)
    }
}

@Suite("Dual Live Caption Buffer")
struct DualLiveCaptionBufferTests {

    @Test("Interleaves microphone and system captions chronologically and survives pause/resume")
    func interleavesAndResumes() {
        var dual = DualLiveCaptionBuffer()
        var mic = LiveCaptionBuffer()
        var sys = LiveCaptionBuffer()

        mic.accept("안녕하세요", isFinal: true)
        dual.update(from: mic, track: .microphone)

        sys.accept("네 반갑습니다", isFinal: true)
        dual.update(from: sys, track: .system)

        sys.accept("지금 진행 상황", isFinal: false)
        dual.update(from: sys, track: .system)

        let text = dual.fullTranscript(meLabel: "나", remoteLabel: "상대")
        #expect(text.contains("[나] 안녕하세요"))
        #expect(text.contains("[상대] 네 반갑습니다"))
        #expect(text.contains("[상대] 지금 진행 상황"))

        // Simulate pause/resume where recognizer buffers reset to empty.
        dual.prepareForResume()
        mic.reset()
        sys.reset()
        mic.accept("계속 진행할게요", isFinal: true)
        dual.update(from: mic, track: .microphone)

        let afterResume = dual.fullTranscript(meLabel: "나", remoteLabel: "상대")
        #expect(afterResume.contains("[나] 안녕하세요"))
        #expect(afterResume.contains("[나] 계속 진행할게요"))
    }
}

@Suite("Crash Recovery Scanner")
struct CrashRecoveryScannerTests {

    @Test("Detects orphaned audio folders without meta.json and skips saved or active recordings")
    func scansAndDiscardsOrphans() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_recovery_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = RecordingStore(rootDirectory: root)

        // 1. Saved recording (has meta.json) -> must NOT be flagged
        let savedID = UUID()
        let savedDir = try await store.makeRecordingDirectory(id: savedID)
        try writeDummyWAV(to: savedDir.appendingPathComponent("mic.wav"), durationSeconds: 3.0)
        try await store.save(
            Recording(id: savedID, title: "Saved", duration: 3.0, localeIdentifier: "ko-KR"))

        // 2. Orphaned recording (no meta.json, 2.5s WAV) -> MUST be detected
        let orphanID = UUID()
        let orphanDir = try await store.makeRecordingDirectory(id: orphanID)
        try writeDummyWAV(to: orphanDir.appendingPathComponent("mic.wav"), durationSeconds: 2.5)

        // 3. Active recording being captured right now -> excluded via excludingID
        let activeID = UUID()
        let activeDir = try await store.makeRecordingDirectory(id: activeID)
        try writeDummyWAV(to: activeDir.appendingPathComponent("mic.wav"), durationSeconds: 2.0)

        let found = await CrashRecoveryScanner.scan(in: store, excludingID: activeID)
        #expect(found.count == 1)
        #expect(found[0].id == orphanID)
        #expect(found[0].estimatedDuration >= 2.3)

        try CrashRecoveryScanner.discard(found[0])
        let afterDiscard = await CrashRecoveryScanner.scan(in: store, excludingID: activeID)
        #expect(afterDiscard.isEmpty)
    }
}

@Suite("Transcript Edit History")
struct TranscriptEditHistoryTests {

    @Test("Supports multi-step undo/redo and clears redo branch on new edit")
    func undoRedoFlow() {
        let segID = UUID()
        let v0 = Recording(
            title: "Sync",
            duration: 10,
            localeIdentifier: "ko-KR",
            speakers: [.localUser(displayName: "나")],
            segments: [
                TranscriptSegment(
                    id: segID, track: .microphone, speakerID: Speaker.localUserID,
                    range: TimeRange(start: 0, end: 5), text: "원본", isFinal: true)
            ])

        var history = TranscriptEditHistory(maxDepth: 10)
        #expect(!history.canUndo(for: v0.id))
        #expect(!history.canRedo(for: v0.id))

        history.record(previous: v0)
        let v1 = v0.updatingSegment(withID: segID, text: "수정1")

        history.record(previous: v1)
        let v2 = v1.updatingSegment(withID: segID, text: "수정2")

        #expect(history.canUndo(for: v0.id))
        let back1 = history.undo(current: v2)
        #expect(back1?.segments[0].text == "수정1")
        #expect(history.canRedo(for: v0.id))

        let back0 = history.undo(current: back1!)
        #expect(back0?.segments[0].text == "원본")
        #expect(!history.canUndo(for: v0.id))

        let fwd1 = history.redo(current: back0!)
        #expect(fwd1?.segments[0].text == "수정1")

        // New edit clears redo branch
        history.record(previous: fwd1!)
        #expect(!history.canRedo(for: v0.id))
    }
}
