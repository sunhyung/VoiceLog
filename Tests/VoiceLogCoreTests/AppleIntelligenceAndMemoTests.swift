import Foundation
import Testing

@testable import VoiceLogCore

@Suite("AppleIntelligenceRunner & Provider")
struct AppleIntelligenceTests {

    @Test("Apple Intelligence provider is local, needs no key/URL, and uses tight on-device limits")
    func providerProperties() {
        let provider = LLMProvider.appleIntelligence
        #expect(provider.isLocal)
        #expect(provider.usesAppleIntelligence)
        #expect(!provider.requiresAPIKey)
        #expect(provider.wireFormat == .appleFoundationModels)
        #expect(provider.recommendedChunkLimit < TranscriptPrompt.defaultChunkLimit)
        #expect(provider.recommendedCrossMeetingLimit < CrossMeetingContext.defaultCharacterLimit)
        #expect(provider.recommendedTranslationBatchLimit < TranscriptTranslator.defaultBatchLimit)

        let config = LLMConfiguration(provider: .appleIntelligence)
        #expect(config.endpointURL == nil)
        #expect(config.model == "Apple Intelligence")
        #expect(config.isUsable(hasAPIKey: false) == AppleIntelligenceRunner.isAvailable)
    }

    @Test("HTTP makeRequest rejects Apple Intelligence provider cleanly")
    func makeRequestRejectsAppleIntelligence() {
        let config = LLMConfiguration(provider: .appleIntelligence)
        #expect(throws: LLMError.notConfigured) {
            try LLMClient().makeRequest(
                system: "sys", user: "hi", configuration: config, apiKey: nil)
        }
    }

    @Test("Extracts incremental deltas cleanly from cumulative ResponseStream snapshots")
    func snapshotDeltaExtraction() {
        #expect(AppleIntelligenceRunner.delta(from: "", to: "Hello") == "Hello")
        #expect(AppleIntelligenceRunner.delta(from: "Hello", to: "Hello, world") == ", world")
        #expect(AppleIntelligenceRunner.delta(from: "Hello, world", to: "Hello, world") == "")
        // Fallback if model rewrote prefix
        #expect(AppleIntelligenceRunner.delta(from: "Hello", to: "Hi there") == "Hi there")
    }

    @Test("All AppleIntelligenceStatus variants expose localized descriptions")
    func statusDescriptions() {
        let statuses: [AppleIntelligenceStatus] = [
            .available,
            .deviceNotEligible,
            .notEnabled,
            .modelNotReady,
            .unavailable(""),
            .unavailable("Custom detail"),
        ]
        #expect(statuses[0].isAvailable)
        for status in statuses.dropFirst() {
            #expect(!status.isAvailable)
        }
        for status in statuses {
            #expect(!status.localizedDescription.isEmpty)
        }
        #expect(AppleIntelligenceStatus.unavailable("Custom detail").localizedDescription == "Custom detail")
    }
}

@Suite("UserMemo & Enhance My Notes")
struct UserMemoTests {

    private func sampleRecording(memo: String? = nil) -> Recording {
        Recording(
            title: "Product Roadmap Sync",
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            duration: 900,
            localeIdentifier: "en-US",
            speakers: [
                Speaker(id: "me", displayName: "Me", track: .microphone, colorIndex: 0),
                Speaker(id: "s1", displayName: "Minjun", track: .system, colorIndex: 1),
            ],
            segments: [
                TranscriptSegment(
                    track: .system,
                    speakerID: "s1",
                    range: TimeRange(start: 30, end: 42),
                    text: "Let's ship the macOS beta on October 15.",
                    isFinal: true)
            ],
            userMemo: memo)
    }

    @Test("Recording.userMemo round-trips via Codable and stays optional for legacy JSON")
    func codableAndMutation() throws {
        let rec = sampleRecording(memo: "- ship date?\n- check beta signoff")
        #expect(rec.hasUserMemo)
        #expect(rec.trimmedUserMemo.contains("ship date"))

        let data = try JSONEncoder().encode(rec)
        let decoded = try JSONDecoder().decode(Recording.self, from: data)
        #expect(decoded.userMemo == rec.userMemo)

        let cleared = rec.updatingUserMemo("   \n  ")
        #expect(cleared.userMemo == nil)
        #expect(!cleared.hasUserMemo)

        // Updating to identical blank text is a no-op
        #expect(cleared.updatingUserMemo("") == cleared)
    }

    @Test("PromptLibrary.enhanceNotes fills both {{notes}} and {{transcript}} placeholders")
    func enhanceNotesPromptFilling() {
        let prompt = PromptLibrary.enhanceNotes
        let filled = prompt.filled(
            transcript: "[00:30] Minjun: Ship Oct 15",
            notes: "- release date\n- beta checklist")

        #expect(filled.contains("- release date"))
        #expect(filled.contains("- beta checklist"))
        #expect(filled.contains("[00:30] Minjun: Ship Oct 15"))
        #expect(!filled.contains("{{notes}}"))
        #expect(!filled.contains("{{transcript}}"))
    }

    @Test("RecordingSearch matches personal memo text")
    func searchMatchesUserMemo() {
        let rec = sampleRecording(memo: "Follow up on SOC2 audit timeline")
        #expect(RecordingSearch.matches(rec, query: "SOC2"))
        #expect(!RecordingSearch.matches(rec, query: "unrelated-term-xyz"))
    }

    @Test("ObsidianExporter includes personal memo section only when present")
    func obsidianExportIncludesMemo() {
        let withMemo = sampleRecording(memo: "- Confirm Q4 budget")
        let mdWithMemo = ObsidianExporter.note(for: withMemo)
        #expect(mdWithMemo.contains("- Confirm Q4 budget"))

        let withoutMemo = sampleRecording(memo: nil)
        let mdWithoutMemo = ObsidianExporter.note(for: withoutMemo)
        #expect(!mdWithoutMemo.contains("## \(L10n.tr("내 메모"))"))
    }

    @Test("CrossMeetingContext ranks and includes userMemo content")
    func crossMeetingContextIncludesMemo() {
        let target = sampleRecording(memo: "Negotiate enterprise SLA with Acme Corp")
        let other = Recording(
            title: "Design Critique",
            createdAt: Date(timeIntervalSince1970: 1_760_100_000),
            duration: 300,
            localeIdentifier: "en-US",
            segments: [
                TranscriptSegment(
                    track: .microphone, speakerID: "me",
                    range: TimeRange(start: 0, end: 5), text: "Colors look balanced.",
                    isFinal: true)
            ])

        let selection = CrossMeetingContext.build(
            question: "Acme SLA negotiation",
            recordings: [other, target],
            scope: .all)

        #expect(selection.recordings.map(\.id) == [target.id])
        #expect(selection.contextText.contains("Negotiate enterprise SLA with Acme Corp"))
    }
}
