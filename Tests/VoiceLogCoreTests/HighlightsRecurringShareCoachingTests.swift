import Foundation
import Testing
@testable import VoiceLogCore

@Suite("Segment Highlights")
struct HighlightTests {

    @Test("Setting, replacing, clearing, and Codable round-tripping segment highlights")
    func highlightMutationsAndCodable() throws {
        let seg1 = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 0, end: 5), text: "We ship v1.4 on Friday", isFinal: true)
        let seg2 = TranscriptSegment(
            track: .system, speakerID: "s1",
            range: TimeRange(start: 6, end: 11), text: "Sounds good", isFinal: true)

        var rec = Recording(
            title: "Release Planning",
            duration: 20,
            localeIdentifier: "en-US",
            speakers: [
                .localUser(displayName: "Me"),
                Speaker(id: "s1", displayName: "Alex", track: .system, colorIndex: 1),
            ],
            segments: [seg1, seg2])

        #expect(rec.highlightedSegments.isEmpty)

        rec = rec.settingHighlight(.green, forSegmentWithID: seg1.id)
        #expect(rec.highlightedSegments.count == 1)
        #expect(rec.highlightedSegments[0].highlight == .green)

        let data = try JSONEncoder().encode(rec)
        let decoded = try JSONDecoder().decode(Recording.self, from: data)
        #expect(decoded.highlightedSegments.count == 1)
        #expect(decoded.highlightedSegments[0].highlight == .green)

        let cleared = decoded.settingHighlight(nil, forSegmentWithID: seg1.id)
        #expect(cleared.highlightedSegments.isEmpty)
    }
}

@Suite("Recurring Meeting Context")
struct RecurringMeetingTests {

    @Test("Matches previous occurrence by normalized title ignoring dates and round numbers")
    func matchesByNormalizedTitle() {
        let older = Recording(
            title: "주간 스프린트 #11 (11/24)",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 1200,
            localeIdentifier: "ko-KR",
            actionItems: [ActionItem(text: "옛날 할 일", isCompleted: false)])

        let recent = Recording(
            title: "주간 스프린트 #12 (12/01)",
            createdAt: Date(timeIntervalSince1970: 1_700_600_000),
            duration: 1800,
            localeIdentifier: "ko-KR",
            notes: [IntelligenceNote(promptTitle: "회의 요약", text: "## 요약\n- API 전환 완료", model: "test")],
            actionItems: [
                ActionItem(text: "결제 모듈 QA", owner: "민수", isCompleted: false),
                ActionItem(text: "이미 끝난 작업", owner: "지영", isCompleted: true),
            ])

        let match = RecurringMeetingMatcher.findPrevious(
            title: "주간 스프린트 #13 (12/08)",
            in: [older, recent])

        #expect(match != nil)
        #expect(match?.previousRecording.id == recent.id)
        #expect(match?.openActionItems.count == 1)
        #expect(match?.openActionItems[0].text == "결제 모듈 QA")
        #expect(match?.formattedMemoSnippet().contains("결제 모듈 QA") == true)
    }

    @Test("Matches previous meeting by shared attendees when title differs")
    func matchesBySharedAttendees() {
        let prev = Recording(
            title: "Ad-hoc Sync",
            createdAt: Date(timeIntervalSince1970: 1_700_500_000),
            duration: 600,
            localeIdentifier: "en-US",
            speakers: [
                Speaker(id: "s1", displayName: "Minsoo", track: .system, colorIndex: 1),
                Speaker(id: "s2", displayName: "Jiyoung", track: .system, colorIndex: 2),
            ],
            actionItems: [ActionItem(text: "Prepare slides", owner: "Minsoo", isCompleted: false)])

        let match = RecurringMeetingMatcher.findPrevious(
            title: "Quarterly Kickoff",
            attendees: ["Minsoo", "Jiyoung", "Alex"],
            in: [prev])

        #expect(match?.previousRecording.id == prev.id)
        #expect(match?.openActionItems.count == 1)
    }
}

@Suite("Share Formatters")
struct ShareFormattersTests {

    @Test("Formats Slack mrkdwn, follow-up email, highlights markdown, and mailto URL")
    func formatsSlackEmailAndHighlights() {
        let seg = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 75, end: 82),
            text: "Launch target is December 15.",
            isFinal: true,
            highlight: .green)

        let rec = Recording(
            title: "Product Sync",
            duration: 900,
            localeIdentifier: "en-US",
            speakers: [.localUser(displayName: "Me")],
            segments: [seg],
            notes: [
                IntelligenceNote(
                    promptTitle: "Summary",
                    text: "## Decisions\n- **Ship** on Dec 15\n- [ ] Update docs",
                    model: "test")
            ],
            actionItems: [
                ActionItem(text: "Update release notes", owner: "Me", dueDateText: "Friday")
            ])

        let slack = ShareFormatters.slackMarkdown(for: rec)
        #expect(slack.contains("*Product Sync*"))
        #expect(slack.contains("*Decisions*"))
        #expect(slack.contains("*Ship*"))
        #expect(slack.contains("☐ *Me*: Update release notes _(Friday)_"))
        #expect(slack.contains("`[01:15]` *Me*: Launch target is December 15."))

        let email = ShareFormatters.followUpEmail(for: rec)
        #expect(email.subject.contains("Product Sync"))
        #expect(email.body.contains("Update release notes"))
        #expect(email.body.contains("Launch target is December 15."))

        let url = ShareFormatters.mailtoURL(subject: email.subject, body: email.body)
        #expect(url?.scheme == "mailto")

        let hl = ShareFormatters.highlightsMarkdown(for: rec)
        #expect(hl.contains("`[01:15]`"))
        #expect(hl.contains("Launch target is December 15."))
    }
}

@Suite("Speech Coaching Insights")
struct SpeechCoachingTests {

    @Test("Counts Korean and English filler words including bigrams")
    func countsFillers() {
        let ko = "음, 그러니까 약간 어... 이거는 사실 뭐지 괜찮아요."
        #expect(MeetingInsights.countFillerWords(in: ko) == 5)

        let en = "Um, I mean, you know, it is basically kind of ready, uh!"
        #expect(MeetingInsights.countFillerWords(in: en) == 6)
    }

    @Test("Detects cross-speaker overlaps and computes words per minute")
    func detectsOverlapsAndPace() {
        let me = Speaker.localUser(displayName: "Me")
        let bob = Speaker(id: "bob", displayName: "Bob", track: .system, colorIndex: 1)

        // Bob speaks 0..10 (10s, 10 words -> 60 WPM).
        // Me interrupts at 8..18 (2s overlap >= 0.3s, 10s, 20 words -> 120 WPM).
        let segs = [
            TranscriptSegment(
                track: .system, speakerID: bob.id,
                range: TimeRange(start: 0, end: 10),
                text: "one two three four five six seven eight nine ten",
                isFinal: true),
            TranscriptSegment(
                track: .microphone, speakerID: me.id,
                range: TimeRange(start: 8, end: 18),
                text: "um one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen",
                isFinal: true),
        ]

        let rec = Recording(
            title: "1:1 Coaching",
            duration: 20,
            localeIdentifier: "en-US",
            speakers: [me, bob],
            segments: segs)

        let insights = MeetingInsights.analyze(rec)
        #expect(insights.overlapCount == 1)
        #expect(insights.totalFillerWords == 1)
        #expect(abs(insights.averageWordsPerMinute - 90) < 0.1)

        let meStats = insights.speakers.first { $0.speakerID == me.id }
        #expect(meStats?.interruptionCount == 1)
        #expect(meStats?.fillerWordCount == 1)
        #expect(abs((meStats?.wordsPerMinute ?? 0) - 120) < 0.1)
    }
}
