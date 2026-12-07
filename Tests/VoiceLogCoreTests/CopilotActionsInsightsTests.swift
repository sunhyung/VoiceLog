import Foundation
import Testing
@testable import VoiceLogCore

@Suite("Live Copilot")
struct LiveCopilotTests {

    @Test("Empty live caption and memo return nil prompt")
    func emptyInputsReturnNil() {
        #expect(LiveCopilot.userPrompt(mode: .recentCatchup, liveCaption: "   \n ", memo: "") == nil)
        #expect(LiveCopilot.userPrompt(mode: .meetingSoFar, liveCaption: "", memo: "  ") == nil)
        #expect(LiveCopilot.userPrompt(mode: .custom("결론?"), liveCaption: "", memo: "") == nil)
    }

    @Test("Recent catchup slices long live caption to tail window on word boundary")
    func recentCatchupSlicesTail() {
        let prefix = Array(repeating: "alpha", count: 600).joined(separator: " ")
        let suffix = "final decision ship Friday"
        let full = prefix + " " + suffix

        let prompt = LiveCopilot.userPrompt(
            mode: .recentCatchup, liveCaption: full, memo: "", characterLimit: 8_000)

        #expect(prompt != nil)
        #expect(prompt?.contains(suffix) == true)
        #expect((prompt?.count ?? 0) < full.count)
    }

    @Test("Meeting so far includes both personal memo and live captions")
    func meetingSoFarIncludesMemoAndCaptions() {
        let prompt = LiveCopilot.userPrompt(
            mode: .meetingSoFar,
            liveCaption: "우리는 다음 주 화요일에 베타를 열기로 했습니다.",
            memo: "결제 QA 재확인 필요")

        #expect(prompt?.contains("<my_notes>") == true)
        #expect(prompt?.contains("결제 QA 재확인 필요") == true)
        #expect(prompt?.contains("<live_captions>") == true)
        #expect(prompt?.contains("다음 주 화요일에 베타") == true)
    }

    @Test("Custom question embeds user query")
    func customQuestionIncludesQuery() {
        let prompt = LiveCopilot.userPrompt(
            mode: .custom("마감일이 언제인가요?"),
            liveCaption: "금요일 오후 5시까지 제출합니다.",
            memo: "")

        #expect(prompt?.contains("마감일이 언제인가요?") == true)
        #expect(prompt?.contains("금요일 오후 5시까지 제출합니다.") == true)
    }
}

@Suite("Action Item Extractor & Recording Model")
struct ActionItemTests {

    @Test("Parses structured LLM OWNER | TASK | DUE lines with placeholder and dedup handling")
    func parsesStructuredLLMOutput() {
        let raw = """
            민수 | API 스펙 문서 공유 [04:12] | 금요일
            - | 디자인 시안 검토 | 미정
            민수 | api 스펙 문서 공유 | 금요일
            지영 | 테스트 계정 발급 | 4/20
            """

        let items = ActionItemExtractor.parseLLMOutput(raw)
        #expect(items.count == 3)
        #expect(items[0].owner == "민수")
        #expect(items[0].text == "API 스펙 문서 공유")
        #expect(items[0].dueDateText == "금요일")
        #expect(items[1].owner == nil)
        #expect(items[1].text == "디자인 시안 검토")
        #expect(items[1].dueDateText == nil)
        #expect(items[2].owner == "지영")
        #expect(items[2].dueDateText == "4/20")
    }

    @Test("Harvests checkboxes and action headings from Markdown while ignoring summary bullets")
    func parsesMarkdownActionSections() {
        let md = """
            ## 핵심 요약
            - Q3 로드맵을 리뷰했습니다.
            - 신규 가입률이 12% 올랐습니다.

            ## 액션 아이템
            - [ ] **민수**: 결제 버그 핫픽스 배포 [12:30] (기한: 내일)
            - [x] [지영] 릴리스 노트 초안 작성 (Due: Friday)
            - 고객사 피드백 메일 회신
            """

        let items = ActionItemExtractor.parseFromMarkdown(md)
        #expect(items.count == 3)

        #expect(items[0].owner == "민수")
        #expect(items[0].text == "결제 버그 핫픽스 배포")
        #expect(items[0].dueDateText == "내일")
        #expect(items[0].isCompleted == false)

        #expect(items[1].owner == "지영")
        #expect(items[1].text == "릴리스 노트 초안 작성")
        #expect(items[1].dueDateText == "Friday")
        #expect(items[1].isCompleted == true)

        #expect(items[2].owner == nil)
        #expect(items[2].text == "고객사 피드백 메일 회신")
        #expect(items[2].isCompleted == false)
    }

    @Test("LLM output parser falls back to markdown bullets when model omits pipes")
    func llmFallbackToMarkdown() {
        let raw = """
            - [ ] **Alex**: Send updated deck (by Monday)
            - [ ] Schedule follow-up call
            """
        let items = ActionItemExtractor.parseLLMOutput(raw)
        #expect(items.count == 2)
        #expect(items[0].owner == "Alex")
        #expect(items[0].text == "Send updated deck")
        #expect(items[0].dueDateText == "Monday")
    }

    @Test("Recording action-item CRUD and Codable round-trip preserve state")
    func recordingActionItemCRUD() throws {
        var rec = Recording(title: "Weekly Sync", duration: 120, localeIdentifier: "ko-KR")
        rec = rec.addingActionItem(text: "배포 체크리스트 작성", owner: "민수", dueDateText: "금요일")
        #expect(rec.actionItemList.count == 1)

        // Merging duplicate text (case-insensitive) skips duplicate, appends new item.
        rec = rec.mergingActionItems([
            ActionItem(text: "배포 체크리스트 작성", owner: "민수"),
            ActionItem(text: "QA 결과 공유", owner: "지영"),
        ])
        #expect(rec.actionItemList.count == 2)

        let firstID = rec.actionItemList[0].id
        rec = rec.togglingActionItem(withID: firstID)
        #expect(rec.actionItemList[0].isCompleted == true)

        rec = rec.markingActionItemSentToReminders(withID: firstID)
        #expect(rec.actionItemList[0].sentToReminders == true)

        // Codable round-trip
        let data = try JSONEncoder().encode(rec)
        let decoded = try JSONDecoder().decode(Recording.self, from: data)
        #expect(decoded.actionItemList.count == 2)
        #expect(decoded.actionItemList[0].isCompleted == true)
        #expect(decoded.actionItemList[0].sentToReminders == true)

        // Delete
        let afterDelete = decoded.deletingActionItem(withID: firstID)
        #expect(afterDelete.actionItemList.count == 1)
        #expect(afterDelete.actionItemList[0].text == "QA 결과 공유")
    }
}

@Suite("Meeting Insights")
struct MeetingInsightsTests {

    @Test("Empty recording produces empty insights")
    func emptyRecording() {
        let rec = Recording(title: "Empty", duration: 60, localeIdentifier: "ko-KR")
        let insights = MeetingInsights.analyze(rec)
        #expect(insights.isEmpty)
        #expect(insights.totalSpokenDuration == 0)
        #expect(insights.totalTurns == 0)
        #expect(insights.totalWords == 0)
        #expect(insights.speakingRatio == 0)
    }

    @Test("Multi-speaker analysis calculates share, turns, longest turn, words, and density")
    func multiSpeakerAnalysis() {
        let me = Speaker(id: Speaker.localUserID, displayName: "나", track: .microphone, colorIndex: 0)
        let alice = Speaker(id: "remote-1", displayName: "Alice", track: .system, colorIndex: 1)

        // Consecutive segments by Alice (0-10 and 10-30) count as a single 30s turn.
        let segments = [
            TranscriptSegment(
                track: .system, speakerID: alice.id,
                range: TimeRange(start: 0, end: 10), text: "Hello everyone welcome", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: alice.id,
                range: TimeRange(start: 10, end: 30), text: "Let us review the Q4 plan today",
                isFinal: true),
            TranscriptSegment(
                track: .microphone, speakerID: me.id,
                range: TimeRange(start: 35, end: 50), text: "Sounds great to me", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: alice.id,
                range: TimeRange(start: 55, end: 70), text: "Great let us begin", isFinal: true),
        ]

        let rec = Recording(
            title: "Q4 Planning",
            duration: 100,
            localeIdentifier: "en-US",
            speakers: [me, alice],
            segments: segments)

        let insights = MeetingInsights.analyze(rec)
        #expect(insights.speakers.count == 2)
        // Alice spoke 45s (75%), Me spoke 15s (25%) -> total 60s of 100s recording (60% density)
        #expect(abs(insights.totalSpokenDuration - 60) < 0.001)
        #expect(abs(insights.speakingRatio - 0.6) < 0.001)
        #expect(insights.totalTurns == 3)
        #expect(abs(insights.longestTurnDuration - 30) < 0.001)
        #expect(insights.totalWords == 18)

        let top = insights.speakers[0]
        #expect(top.speakerID == alice.id)
        #expect(abs(top.share - 0.75) < 0.001)
        #expect(top.turnCount == 2)
        #expect(abs(top.averageTurnDuration - 22.5) < 0.001)

        let second = insights.speakers[1]
        #expect(second.speakerID == me.id)
        #expect(abs(second.share - 0.25) < 0.001)
        #expect(second.turnCount == 1)

        let sumShare = insights.speakers.reduce(0.0) { $0 + $1.share }
        #expect(abs(sumShare - 1.0) < 0.001)
    }
}
