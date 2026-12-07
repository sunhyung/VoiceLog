import AVFoundation
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("VoiceprintLibrary")
struct VoiceprintLibraryTests {

    @Test("VoiceprintMath normalizes vectors, rejects invalid inputs, and computes cosine similarity")
    func vectorMath() throws {
        let unit = try #require(VoiceprintMath.normalize([3, 4]))
        #expect(abs(unit[0] - 0.6) < 1e-5)
        #expect(abs(unit[1] - 0.8) < 1e-5)

        #expect(VoiceprintMath.normalize([]) == nil)
        #expect(VoiceprintMath.normalize([0, 0, 0]) == nil)
        #expect(VoiceprintMath.normalize([1, .nan]) == nil)

        // Identical direction (different scales — mimics unnormalized FluidAudio centroids)
        let same = VoiceprintMath.cosineSimilarity([0.6, 0.8], [30, 40])
        #expect(abs(same - 1.0) < 1e-5)

        // Orthogonal vectors
        let ortho = VoiceprintMath.cosineSimilarity([1, 0, 0], [0, 1, 0])
        #expect(abs(ortho) < 1e-5)

        // Dimension mismatch
        #expect(VoiceprintMath.cosineSimilarity([1, 0], [1, 0, 0]) == -1)
    }

    @Test("Enrolling the same name folds embeddings as a weighted normalized centroid")
    func enrollAndUpdateCentroid() throws {
        var library = VoiceprintLibrary()
        let firstRaw = library.enroll(name: "Minjun", embedding: [1, 0, 0])
        let first = try #require(firstRaw)
        #expect(first.sampleCount == 1)
        #expect(library.profiles.count == 1)

        // Re-enrolling same person (case-insensitive) averages & increments sampleCount
        let secondRaw = library.enroll(name: "minjun", embedding: [0, 1, 0])
        let second = try #require(secondRaw)
        #expect(second.sampleCount == 2)
        #expect(library.profiles.count == 1)
        // Equal weights of [1,0,0] and [0,1,0] normalize to [0.7071, 0.7071, 0]
        #expect(abs(second.embedding[0] - 0.7071) < 1e-3)
        #expect(abs(second.embedding[1] - 0.7071) < 1e-3)
    }

    @Test("One-to-one matching assigns highest-similarity speaker and never duplicates a colleague")
    func oneToOneMatching() {
        var library = VoiceprintLibrary()
        library.enroll(name: "Alice", embedding: [1, 0, 0, 0])
        library.enroll(name: "Bob", embedding: [0, 1, 0, 0])

        let speakers = [
            Speaker(id: Speaker.localUserID, displayName: "Me", track: .microphone, colorIndex: 0, embedding: [1, 0, 0, 0]),
            // Best match for Alice (sim = 0.99)
            Speaker(id: "system-1", displayName: "참석자 1", track: .system, colorIndex: 1, embedding: [0.99, 0.1, 0, 0]),
            // Also somewhat close to Alice (sim = 0.85), should NOT steal Alice from system-1
            Speaker(id: "system-2", displayName: "참석자 2", track: .system, colorIndex: 2, embedding: [0.85, 0.52, 0, 0]),
            // Strong match for Bob (sim = 0.98)
            Speaker(id: "system-3", displayName: "참석자 3", track: .system, colorIndex: 3, embedding: [0.1, 0.99, 0, 0]),
            // Stranger (orthogonal -> sim = 0.0)
            Speaker(id: "system-4", displayName: "참석자 4", track: .system, colorIndex: 4, embedding: [0, 0, 1, 0]),
        ]

        let matched = library.applyingMatches(to: speakers, threshold: 0.65)
        // Local user is never overwritten by remote voiceprints
        #expect(matched[0].displayName == "Me")
        #expect(matched[1].displayName == "Alice")
        #expect(matched[2].displayName == "참석자 2")
        #expect(matched[3].displayName == "Bob")
        #expect(matched[4].displayName == "참석자 4")
    }

    @Test("Merging two speakers combines their embeddings weighted by spoken duration")
    func mergingSpeakersCombinesEmbeddings() throws {
        let rec = Recording(
            title: "Sync",
            duration: 120,
            localeIdentifier: "ko-KR",
            speakers: [
                Speaker(id: "system-1", displayName: "Alice", track: .system, colorIndex: 0, embedding: [1, 0, 0]),
                Speaker(id: "system-2", displayName: "참석자 2", track: .system, colorIndex: 1, embedding: [0, 1, 0]),
            ],
            segments: [
                TranscriptSegment(
                    track: .system, speakerID: "system-1",
                    range: TimeRange(start: 0, end: 30), text: "Longer turn", isFinal: true),
                TranscriptSegment(
                    track: .system, speakerID: "system-2",
                    range: TimeRange(start: 35, end: 45), text: "Shorter turn", isFinal: true),
            ])

        let merged = rec.mergingSpeaker(withID: "system-2", into: "system-1")
        #expect(merged.speakers.count == 1)
        let emb = try #require(merged.speakers[0].embedding)
        // 30s vs 10s -> 3:1 weighted vector normalized -> [3/sqrt(10), 1/sqrt(10), 0]
        #expect(abs(emb[0] - Float(3.0 / sqrt(10.0))) < 1e-4)
        #expect(abs(emb[1] - Float(1.0 / sqrt(10.0))) < 1e-4)
    }

    @Test("Recording.applyingVoiceprints renames matching speakers and reports changed count")
    func recordingApplyingVoiceprints() {
        var library = VoiceprintLibrary()
        library.enroll(name: "Seoyeon", embedding: [0, 0, 1])

        let rec = Recording(
            title: "Retro",
            duration: 60,
            localeIdentifier: "ko-KR",
            speakers: [
                Speaker(id: "system-1", displayName: "참석자 1", track: .system, colorIndex: 0, embedding: [0.05, 0, 0.99]),
                Speaker(id: "system-2", displayName: "참석자 2", track: .system, colorIndex: 1, embedding: [1, 0, 0]),
            ])

        let (updated, count) = rec.applyingVoiceprints(library)
        #expect(count == 1)
        #expect(updated.speakers[0].displayName == "Seoyeon")
        #expect(updated.speakers[1].displayName == "참석자 2")

        // Running again is idempotent (0 changes)
        let (_, secondCount) = updated.applyingVoiceprints(library)
        #expect(secondCount == 0)
    }

    @Test("VoiceprintStore persists and reloads profiles cleanly")
    func storeRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_vp_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = VoiceprintStore(fileURL: tempDir.appendingPathComponent("voiceprints.json"))
        let empty = await store.load()
        #expect(empty.profiles.isEmpty)

        var lib = VoiceprintLibrary()
        lib.enroll(name: "Minjun", embedding: [0.2, 0.8, 0.4])
        lib.enroll(name: "Alice", embedding: [0.9, 0.1, 0.0])
        try await store.save(lib)

        let reloaded = await store.load()
        #expect(reloaded.profiles.count == 2)
        #expect(reloaded.profiles.map(\.name) == ["Alice", "Minjun"])
    }

    @Test("VoiceprintExtractor selects longest speaker ranges chronologically within budget")
    func extractorSelectsRanges() {
        let segments = [
            TranscriptSegment(
                track: .system, speakerID: "s1",
                range: TimeRange(start: 0, end: 0.2), text: "uh", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "s1",
                range: TimeRange(start: 2, end: 6), text: "Four seconds", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "s2",
                range: TimeRange(start: 6, end: 20), text: "Other speaker", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "s1",
                range: TimeRange(start: 25, end: 40), text: "Fifteen seconds", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "s1",
                range: TimeRange(start: 50, end: 60), text: "Ten seconds", isFinal: true),
        ]

        // Budget of 20s picks 15s (25..40) + 5s trimmed from 10s (50..55), ignoring 0.2s and 4s
        let selected = VoiceprintExtractor.selectRanges(
            forSpeakerID: "s1", in: segments, maxDuration: 20)
        #expect(selected.count == 2)
        #expect(selected[0] == TimeRange(start: 25, end: 40))
        #expect(selected[1] == TimeRange(start: 50, end: 55))
    }

    @Test("VoiceprintExtractor writes exact sliced duration from a WAV file")
    func extractorWritesSpeakerClip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_clip_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcURL = tempDir.appendingPathComponent("source.wav")
        let outURL = tempDir.appendingPathComponent("clip.wav")

        // Write a 6-second 16kHz mono Float32 WAV
        let format = try #require(
            AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        do {
            let file = try AVAudioFile(forWriting: srcURL, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000))
            buffer.frameLength = 96_000
            if let ch = buffer.floatChannelData?[0] {
                for i in 0..<96_000 { ch[i] = sin(Float(i) * 0.05) * 0.25 }
            }
            try file.write(from: buffer)
        }

        let written = try VoiceprintExtractor.writeSpeakerClip(
            from: srcURL,
            ranges: [TimeRange(start: 1.0, end: 2.5), TimeRange(start: 4.0, end: 5.0)],
            to: outURL)
        #expect(abs(written - 2.5) < 0.05)

        let check = try AVAudioFile(forReading: outURL)
        #expect(check.length == 40_000)
    }

    @Test("Recording.updatingSpeakerEmbedding stores normalized vector on target speaker")
    func updatingSpeakerEmbedding() throws {
        let rec = Recording(
            title: "Legacy",
            duration: 60,
            localeIdentifier: "ko-KR",
            speakers: [
                Speaker(id: "s1", displayName: "Minjun", track: .system, colorIndex: 0)
            ])
        let updated = rec.updatingSpeakerEmbedding(withID: "s1", embedding: [3, 4])
        let emb = try #require(updated.speakers[0].embedding)
        #expect(abs(emb[0] - 0.6) < 1e-5)
        #expect(abs(emb[1] - 0.8) < 1e-5)
    }
}
