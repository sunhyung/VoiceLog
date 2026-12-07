import Foundation
import Testing

@testable import VoiceLogCore

@Suite("CrossMeetingContext")
struct CrossMeetingContextTests {

    private func makeRecording(
        title: String,
        daysAgo: Double,
        pinned: Bool = false,
        tags: [String]? = nil,
        segments: [(String, String)] = [],
        notes: [IntelligenceNote] = []
    ) -> Recording {
        let speakers = [
            Speaker(id: "me", displayName: "Me", track: .microphone, colorIndex: 0),
            Speaker(id: "s1", displayName: "Minjun", track: .system, colorIndex: 1),
        ]
        let transcript = segments.enumerated().map { idx, pair in
            TranscriptSegment(
                track: pair.0 == "me" ? .microphone : .system,
                speakerID: pair.0,
                range: TimeRange(start: Double(idx * 15), end: Double(idx * 15 + 10)),
                text: pair.1,
                isFinal: true)
        }
        return Recording(
            title: title,
            createdAt: Date(timeIntervalSince1970: 1_750_000_000 - daysAgo * 86_400),
            duration: 600,
            localeIdentifier: "en-US",
            speakers: speakers,
            segments: transcript,
            notes: notes.isEmpty ? nil : notes,
            isPinned: pinned ? true : nil,
            tags: tags)
    }

    @Test("Extracts meaningful keywords and drops Korean & English stop words")
    func extractsKeywords() {
        let en = CrossMeetingContext.extractKeywords(
            from: "What did we decide about the Kubernetes pricing migration?")
        #expect(en.contains("decide"))
        #expect(en.contains("Kubernetes"))
        #expect(en.contains("pricing"))
        #expect(en.contains("migration"))
        #expect(!en.contains("the"))
        #expect(!en.contains("What"))

        let ko = CrossMeetingContext.extractKeywords(
            from: "최근 회의에서 결제 API 일정 관련 내용 정리해줘")
        #expect(ko.contains("결제"))
        #expect(ko.contains("API"))
        #expect(ko.contains("일정"))
        #expect(!ko.contains("회의에서"))
        #expect(!ko.contains("정리해줘"))
    }

    @Test("Ranks keyword-matching meetings above unrelated ones")
    func ranksRelevantMeetingsFirst() {
        let billing = makeRecording(
            title: "Q3 Billing & Stripe Migration",
            daysAgo: 5,
            tags: ["billing"],
            segments: [
                ("s1", "We agreed to migrate Stripe webhooks before Friday."),
                ("me", "I will verify the Stripe sandbox keys tomorrow."),
            ])
        let hiring = makeRecording(
            title: "Design Hiring Debrief",
            daysAgo: 1,
            tags: ["hiring"],
            segments: [("s1", "The portfolio walkthrough went smoothly.")])

        let selection = CrossMeetingContext.build(
            question: "Stripe webhook migration plan",
            recordings: [hiring, billing],
            scope: .all)

        #expect(selection.recordings.map(\.id) == [billing.id])
        #expect(selection.contextText.contains("Q3 Billing & Stripe Migration"))
        #expect(selection.contextText.contains("Stripe webhooks"))
    }

    @Test("Respects scope filters: recent, pinned, and tag")
    func respectsScopeFilters() {
        let r1 = makeRecording(
            title: "Standup 1", daysAgo: 1, pinned: true, tags: ["eng"],
            segments: [("s1", "Release is green.")])
        let r2 = makeRecording(
            title: "Standup 2", daysAgo: 2, pinned: false, tags: ["design"],
            segments: [("s1", "Icons updated.")])
        let r3 = makeRecording(
            title: "Standup 3", daysAgo: 3, pinned: false, tags: ["eng"],
            segments: [("s1", "Tests passing.")])

        let all = [r3, r1, r2]

        let recent1 = CrossMeetingContext.build(question: "summary", recordings: all, scope: .recent(1))
        #expect(recent1.recordings.map(\.id) == [r1.id])

        let pinned = CrossMeetingContext.build(question: "summary", recordings: all, scope: .pinned)
        #expect(pinned.recordings.map(\.id) == [r1.id])

        let engOnly = CrossMeetingContext.build(
            question: "summary", recordings: all, scope: .tag("eng"))
        #expect(Set(engOnly.recordings.map(\.id)) == Set([r1.id, r3.id]))
    }

    @Test("Falls back to newest recordings for broad questions with no keyword hits")
    func broadQuestionFallback() {
        let older = makeRecording(
            title: "Old Sync", daysAgo: 10,
            segments: [("s1", "Discussed roadmap.")])
        let newer = makeRecording(
            title: "Latest Sync", daysAgo: 0,
            segments: [("s1", "Shipped v1.1.")])

        let selection = CrossMeetingContext.build(
            question: "최근 회의 요약해줘",
            recordings: [older, newer],
            scope: .all)

        #expect(selection.recordings.first?.id == newer.id)
        #expect(selection.recordings.count == 2)
    }

    @Test("Enforces character budget across many meetings")
    func enforcesCharacterBudget() {
        let longText = String(repeating: "Alpha beta gamma delta epsilon. ", count: 40)
        let many = (0..<12).map { idx in
            makeRecording(
                title: "Sprint \(idx)",
                daysAgo: Double(idx),
                segments: [("s1", longText), ("me", longText)])
        }

        let selection = CrossMeetingContext.build(
            question: "Alpha beta",
            recordings: many,
            scope: .all,
            characterLimit: 1_500)

        #expect(!selection.recordings.isEmpty)
        #expect(selection.recordings.count < many.count)
        #expect(selection.contextText.count <= 1_500)
    }
}
