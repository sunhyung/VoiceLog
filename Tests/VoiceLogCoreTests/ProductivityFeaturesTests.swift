import Foundation
import Testing

@testable import VoiceLogCore

@Suite("Upcoming Calendar, Bookmarks & Templates")
struct UpcomingBookmarksTemplatesTests {

    private let base = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("upcomingMeetings puts in-progress first, then chronological within lookahead")
    func upcomingMeetingsOrdering() {
        let ended = CalendarMeeting(
            id: "ended", title: "Past Sync",
            startDate: base.addingTimeInterval(-3600),
            endDate: base.addingTimeInterval(-60))
        let ongoing = CalendarMeeting(
            id: "ongoing", title: "Live Standup",
            startDate: base.addingTimeInterval(-300),
            endDate: base.addingTimeInterval(900))
        let soon = CalendarMeeting(
            id: "soon", title: "1:1 with Minjun",
            startDate: base.addingTimeInterval(1800),
            endDate: base.addingTimeInterval(3600))
        let far = CalendarMeeting(
            id: "far", title: "Tomorrow Planning",
            startDate: base.addingTimeInterval(8 * 3600),
            endDate: base.addingTimeInterval(9 * 3600))

        let list = CalendarMeetingMatcher.upcomingMeetings(
            in: [far, soon, ended, ongoing], at: base, lookahead: 4 * 3600)
        #expect(list.map(\.id) == ["ongoing", "soon"])
        #expect(CalendarMeetingMatcher.nextMeeting(in: [far, soon, ended], at: base)?.id == "soon")
    }

    @Test("Recording bookmarks sort chronologically, update, delete, and reach prompts & Obsidian")
    func bookmarksLifecycle() throws {
        var rec = Recording(title: "Quarterly Review", duration: 600, localeIdentifier: "ko-KR")
        rec = rec.addingBookmark(at: 185, note: "Budget approved")
        rec = rec.addingBookmark(at: 42, note: "  ")
        #expect(rec.bookmarkList.map(\.time) == [42, 185])
        #expect(rec.bookmarkList[0].note == nil)
        #expect(rec.bookmarkList[1].note == "Budget approved")

        let data = try JSONEncoder().encode(rec)
        let decoded = try JSONDecoder().decode(Recording.self, from: data)
        #expect(decoded.bookmarkList.count == 2)

        let promptBlock = try #require(TranscriptPrompt.bookmarksSection(for: rec))
        #expect(promptBlock.contains("[00:42]"))
        #expect(promptBlock.contains("[03:05] Budget approved"))

        let obsidian = ObsidianExporter.note(for: rec)
        #expect(obsidian.contains("**[03:05]** Budget approved"))

        let firstID = rec.bookmarkList[0].id
        rec = rec.updatingBookmark(withID: firstID, note: "Opening goal")
        #expect(rec.bookmarkList[0].note == "Opening goal")

        rec = rec.deletingBookmark(withID: firstID)
        #expect(rec.bookmarkList.count == 1)
        rec = rec.deletingBookmark(withID: rec.bookmarkList[0].id)
        #expect(rec.bookmarks == nil)
    }

    @Test("PromptLibrary recommends meeting templates from Korean & English titles and tags")
    func templateRecommendations() {
        #expect(PromptLibrary.builtIns.count >= 10)

        let oneOnOne = Recording(title: "Minjun 1:1", localeIdentifier: "ko-KR")
        #expect(
            PromptLibrary.recommendedPrompts(for: oneOnOne).map(\.id)
                == [PromptLibrary.oneOnOneID])

        let interview = Recording(
            title: "프론트엔드 면접", localeIdentifier: "ko-KR", tags: ["채용"])
        #expect(
            PromptLibrary.recommendedPrompts(for: interview).map(\.id)
                == [PromptLibrary.interviewID])

        let retro = Recording(title: "Sprint 24 회고", localeIdentifier: "ko-KR")
        #expect(
            PromptLibrary.recommendedPrompts(for: retro).map(\.id)
                == [PromptLibrary.sprintRetroID])

        let sales = Recording(title: "Acme 고객 데모", localeIdentifier: "ko-KR")
        #expect(
            PromptLibrary.recommendedPrompts(for: sales).map(\.id)
                == [PromptLibrary.customerSalesID])

        let tech = Recording(title: "Payment API 아키텍처 리뷰", localeIdentifier: "ko-KR")
        #expect(
            PromptLibrary.recommendedPrompts(for: tech).map(\.id)
                == [PromptLibrary.techDesignID])
    }
}

@Suite("SilenceSkipper, ChapterGenerator & MarkdownFolderSync")
struct PlaybackChaptersSyncTests {

    @Test("SilenceSkipper merges adjacent speech and skips only long silent gaps")
    func silenceSkipperBehavior() {
        let segments = [
            TranscriptSegment(
                track: .system, speakerID: "s1",
                range: TimeRange(start: 2.0, end: 5.0), text: "A", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "s1",
                range: TimeRange(start: 5.2, end: 8.0), text: "B", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "s1",
                range: TimeRange(start: 15.0, end: 20.0), text: "C", isFinal: true),
            TranscriptSegment(
                track: .microphone, speakerID: "me",
                range: TimeRange(start: 9.0, end: 11.0), text: "Other track", isFinal: true),
        ]

        let intervals = SilenceSkipper.speechIntervals(from: segments, track: .system)
        #expect(intervals == [TimeRange(start: 2.0, end: 8.0), TimeRange(start: 15.0, end: 20.0)])

        // Inside speech -> no skip
        #expect(SilenceSkipper.skipTarget(at: 4.0, intervals: intervals) == nil)
        // Inside 7s silence (at 8.5s) -> jumps to 15.0 - 0.15 = 14.85s
        let target = SilenceSkipper.skipTarget(at: 8.5, intervals: intervals)
        #expect(target != nil && abs(target! - 14.85) < 1e-4)
        // Only 1.0s before next speech (below 1.5s threshold) -> no skip
        #expect(SilenceSkipper.skipTarget(at: 14.0, intervals: intervals) == nil)
        // Past last speech -> no skip
        #expect(SilenceSkipper.skipTarget(at: 21.0, intervals: intervals) == nil)
    }

    @Test("ChapterGenerator parses varied timecode formats, deduplicates, and clamps to duration")
    func chapterParser() {
        let raw = """
            [00:00] **Opening & Introductions**
            - [03:45] Q3 Pricing Strategy
            3. 03:45 Duplicate timestamp ignored
            [1:05:10] Very late chapter clamped
            Not a chapter line
            """
        let chapters = ChapterGenerator.parse(raw, duration: 900)
        #expect(chapters.count == 3)
        #expect(chapters[0].startTime == 0)
        #expect(chapters[0].title == "Opening & Introductions")
        #expect(chapters[1].startTime == 225)
        #expect(chapters[1].title == "Q3 Pricing Strategy")
        #expect(chapters[2].startTime == 899.5)
    }

    @Test("MarkdownFolderSync updates the same recording in place and renames cleanly")
    func markdownFolderSyncRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_sync_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var rec = Recording(
            title: "Weekly Sync",
            createdAt: Date(timeIntervalSince1970: 1_760_000_000),
            duration: 300,
            localeIdentifier: "ko-KR",
            speakers: [Speaker(id: "me", displayName: "Me", track: .microphone, colorIndex: 0)],
            segments: [
                TranscriptSegment(
                    track: .microphone, speakerID: "me",
                    range: TimeRange(start: 10, end: 18), text: "Shipped v1.2!", isFinal: true)
            ],
            tags: ["eng"],
            userMemo: "- check release notes",
            bookmarks: [RecordingBookmark(time: 10, note: "Launch")],
            chapters: [RecordingChapter(startTime: 0, title: "Release Check")])

        let firstURL = try MarkdownFolderSync.sync(rec, to: tempDir)
        let firstBody = try String(contentsOf: firstURL, encoding: .utf8)
        #expect(firstBody.contains("voicelog_id: \"\(rec.id.uuidString)\""))
        #expect(firstBody.contains("- check release notes"))
        #expect(firstBody.contains("**[00:10]** Launch"))
        #expect(firstBody.contains("**[00:00]** Release Check"))
        #expect(firstBody.contains("Shipped v1.2!"))

        // Re-syncing after adding a note overwrites in place (no duplicate files)
        rec = rec.addingNote(
            IntelligenceNote(promptTitle: "Summary", text: "All green.", model: "local"))
        let secondURL = try MarkdownFolderSync.sync(rec, to: tempDir)
        #expect(secondURL == firstURL)
        let secondBody = try String(contentsOf: secondURL, encoding: .utf8)
        #expect(secondBody.contains("All green."))

        // Renaming the recording replaces the old filename cleanly
        rec.title = "Weekly Sync Final"
        let renamedURL = try MarkdownFolderSync.sync(rec, to: tempDir)
        #expect(renamedURL != firstURL)
        #expect(!FileManager.default.fileExists(atPath: firstURL.path))
        #expect(FileManager.default.fileExists(atPath: renamedURL.path))

        // A second distinct recording with the exact same title gets a disambiguated suffix
        let secondRec = Recording(
            title: "Weekly Sync Final",
            createdAt: rec.createdAt,
            duration: 60,
            localeIdentifier: "ko-KR")
        let collisionURL = try MarkdownFolderSync.sync(secondRec, to: tempDir)
        #expect(collisionURL != renamedURL)
        #expect(collisionURL.lastPathComponent.contains("2.md"))
    }
}
