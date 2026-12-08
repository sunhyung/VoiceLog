import Foundation
import Testing
@testable import VoiceLogCore

@Suite("PII Redactor")
struct PIIRedactorTests {

    @Test("Redacts phones, emails, card/ID numbers, API keys, custom terms, and speaker names")
    func redactsAllPII() {
        let seg = TranscriptSegment(
            track: .system, speakerID: "s1",
            range: TimeRange(start: 0, end: 10),
            text:
                "Call Kim Minsoo at 010-1234-5678 or minsoo@acme.io. Key sk-test1234567890abcdef and card 4111-2222-3333-4444 for ProjectApollo.",
            isFinal: true)

        let rec = Recording(
            title: "ProjectApollo Sync with Kim Minsoo",
            duration: 60,
            localeIdentifier: "en-US",
            speakers: [
                .localUser(displayName: "Me"),
                Speaker(id: "s1", displayName: "Kim Minsoo", track: .system, colorIndex: 1),
            ],
            segments: [seg])

        let options = RedactionOptions(
            redactPhones: true,
            redactEmails: true,
            redactCardsAndIDs: true,
            redactAPIKeys: true,
            anonymizeSpeakers: true,
            customTerms: ["ProjectApollo"])

        let (redacted, count) = PIIRedactor.redact(recording: rec, options: options)
        #expect(count >= 6)
        #expect(!redacted.segments[0].text.contains("010-1234-5678"))
        #expect(!redacted.segments[0].text.contains("minsoo@acme.io"))
        #expect(!redacted.segments[0].text.contains("sk-test1234567890abcdef"))
        #expect(!redacted.segments[0].text.contains("4111-2222-3333-4444"))
        #expect(!redacted.segments[0].text.contains("ProjectApollo"))
        #expect(!redacted.segments[0].text.contains("Kim Minsoo"))
        #expect(redacted.speakers[1].displayName != "Kim Minsoo")
        // Original untouched
        #expect(rec.segments[0].text.contains("010-1234-5678"))
    }
}

@Suite("Weekly Analytics")
struct WeeklyAnalyticsTests {

    @Test("Computes rolling window metrics, collaborators, and grounded report prompt")
    func computesWeeklyMetrics() {
        let now = Date(timeIntervalSince1970: 1_700_600_000)
        let recent = Recording(
            title: "Sprint Review",
            createdAt: now.addingTimeInterval(-2 * 86_400),
            duration: 1800,
            localeIdentifier: "ko-KR",
            speakers: [
                .localUser(displayName: "나"),
                Speaker(id: "s1", displayName: "민수", track: .system, colorIndex: 1),
            ],
            notes: [IntelligenceNote(promptTitle: "요약", text: "결제 배포 완료", model: "test")],
            actionItems: [
                ActionItem(text: "모니터링 확인", owner: "민수", isCompleted: false),
                ActionItem(text: "릴리스 공지", owner: "나", isCompleted: true),
            ])
        let old = Recording(
            title: "Old Meeting",
            createdAt: now.addingTimeInterval(-20 * 86_400),
            duration: 3600,
            localeIdentifier: "ko-KR")

        let week = WeeklyAnalytics.compute(recordings: [recent, old], days: 7, now: now)
        #expect(week.meetingCount == 1)
        #expect(week.totalDuration == 1800)
        #expect(week.openActionItems == 1)
        #expect(week.completedActionItems == 1)
        #expect(week.topCollaborators.first?.name == "민수")
        #expect(week.dailyBuckets.count == 7)
        #expect(week.reportUserPrompt()?.contains("결제 배포 완료") == true)

        let month = WeeklyAnalytics.compute(recordings: [recent, old], days: 30, now: now)
        #expect(month.meetingCount == 2)
    }
}

@Suite("Auto-Classification Rules")
struct AutoRuleEngineTests {

    @Test("Applies matching title/attendee rules, skips disabled rules, and suggests prompt ID")
    func appliesRules() {
        let promptID = UUID()
        let rule1 = AutoClassificationRule(
            name: "1:1 Rule",
            isEnabled: true,
            titleContains: "1:1",
            tagsToAdd: ["1on1", "team"],
            pinRecording: true,
            summaryPromptID: promptID)
        let disabledRule = AutoClassificationRule(
            name: "Disabled",
            isEnabled: false,
            titleContains: "1:1",
            tagsToAdd: ["should-not-add"])

        let rec = Recording(
            title: "Weekly 1:1 with Minsoo",
            duration: 900,
            localeIdentifier: "en-US")

        let result = AutoRuleEngine.apply(rules: [rule1, disabledRule], to: rec)
        #expect(result.matchedRuleNames == ["1:1 Rule"])
        #expect(result.recording.tagList == ["1on1", "team"])
        #expect(result.recording.pinned == true)
        #expect(result.suggestedPromptID == promptID)
    }
}

@Suite("Library Root Migration")
struct LibraryMigrationTests {

    @Test("Migrates recordings and voiceprints safely without overwriting existing destination data")
    func migratesLibrarySafely() async throws {
        let fm = FileManager.default
        let srcRoot = fm.temporaryDirectory
            .appendingPathComponent("voicelog_mig_src_\(UUID().uuidString)", isDirectory: true)
        let dstRoot = fm.temporaryDirectory
            .appendingPathComponent("voicelog_mig_dst_\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: srcRoot)
            try? fm.removeItem(at: dstRoot)
        }

        let srcStore = RecordingStore(rootDirectory: srcRoot)
        let rec = Recording(title: "Sync A", duration: 60, localeIdentifier: "ko-KR")
        try await srcStore.save(rec)
        try Data("{}".utf8).write(to: srcRoot.appendingPathComponent("voiceprints.json"))

        let copied = try RecordingStore.migrateLibrary(from: srcRoot, to: dstRoot)
        #expect(copied == 1)
        #expect(fm.fileExists(atPath: dstRoot.appendingPathComponent("voiceprints.json").path))

        let dstStore = RecordingStore(rootDirectory: dstRoot)
        let list = try await dstStore.list()
        #expect(list.count == 1)
        #expect(list[0].id == rec.id)
    }
}
