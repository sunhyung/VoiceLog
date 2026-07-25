import Foundation
import Testing

@testable import VoiceLogCore

@Suite("DictationSession state machine")
struct DictationSessionTests {

    @Test("a fresh session is idle and not running")
    func startsIdle() {
        let session = DictationSession()

        #expect(session.state == .idle)
        #expect(!session.isRunning)
    }

    @Test("the first press starts recording")
    func firstPressRecords() {
        var session = DictationSession()

        #expect(session.handleHotkey() == .startRecording)
        #expect(session.state == .recording)
    }

    @Test("the second press stops and hands off to transcription")
    func secondPressStops() {
        var session = DictationSession()
        _ = session.handleHotkey()

        #expect(session.handleHotkey() == .stopAndTranscribe)
        #expect(session.state == .transcribing)
    }

    @Test("a press during transcription is refused rather than starting a second recording")
    func pressDuringTranscriptionIsBusy() {
        var session = DictationSession()
        _ = session.handleHotkey()  // record
        _ = session.handleHotkey()  // transcribe

        // Two dictations in flight would race to write into the same field — and the second
        // one's text would land wherever the user had moved to by the time it arrived.
        #expect(session.handleHotkey() == .busy)
        #expect(session.state == .transcribing)
    }

    @Test("a press while text is being inserted is refused too")
    func pressDuringInsertionIsBusy() {
        var session = DictationSession()
        _ = session.handleHotkey()
        _ = session.handleHotkey()
        session.beginInserting()

        #expect(session.handleHotkey() == .busy)
        #expect(session.state == .inserting)
    }

    @Test("insertion only follows transcription, never an earlier state")
    func insertionRequiresTranscribing() {
        var session = DictationSession()
        session.beginInserting()
        #expect(session.state == .idle)

        _ = session.handleHotkey()  // recording
        session.beginInserting()
        // Inserting straight from recording would mean pasting a transcript that does not exist.
        #expect(session.state == .recording)
    }

    @Test("finishing returns to idle so the next press works")
    func finishReturnsToIdle() {
        var session = DictationSession()
        _ = session.handleHotkey()
        _ = session.handleHotkey()
        session.beginInserting()
        session.finish()

        #expect(session.state == .idle)
        #expect(session.handleHotkey() == .startRecording)
    }

    @Test("cancelling from any state returns to idle")
    func cancelAlwaysRecovers() {
        for presses in 1...2 {
            var session = DictationSession()
            for _ in 0..<presses { _ = session.handleHotkey() }
            session.cancel()

            // A failure anywhere must not wedge the hotkey — that would need an app restart.
            #expect(session.state == .idle)
            #expect(session.handleHotkey() == .startRecording)
        }
    }

    @Test("a full dictation round trip returns the session to idle")
    func fullCycle() {
        var session = DictationSession()

        #expect(session.handleHotkey() == .startRecording)
        #expect(session.handleHotkey() == .stopAndTranscribe)
        session.beginInserting()
        session.finish()

        #expect(session == DictationSession())
    }
}

@Suite("DictationText")
struct DictationTextTests {

    @Test("ordinary text passes through trimmed")
    func trimsSurroundingSpace() {
        #expect(DictationText.prepared("  안녕하세요  ") == "안녕하세요")
    }

    @Test("blank input yields nothing, so a silent attempt cannot wipe a selection")
    func blankYieldsNil() {
        // Pasting an empty string still replaces the selection — a dictation that heard only
        // silence would delete whatever the user had highlighted.
        #expect(DictationText.prepared("") == nil)
        #expect(DictationText.prepared("   ") == nil)
        #expect(DictationText.prepared("\n\n") == nil)
    }

    @Test("newlines become spaces, so a single-line field is not submitted")
    func newlinesBecomeSpaces() {
        #expect(DictationText.prepared("첫 줄\n둘째 줄") == "첫 줄 둘째 줄")
        #expect(DictationText.prepared("a\r\nb") == "a b")
        #expect(DictationText.prepared("a\rb") == "a b")
    }

    @Test("runs of spaces collapse, since they read as typos in a document")
    func collapsesSpaceRuns() {
        #expect(DictationText.prepared("안녕하세요    반갑습니다") == "안녕하세요 반갑습니다")
    }

    @Test("a newline next to spaces does not leave a double space behind")
    func newlineAndSpacesTogether() {
        #expect(DictationText.prepared("안녕 \n 반갑습니다") == "안녕 반갑습니다")
    }
}

@Suite("DictationSettings")
struct DictationSettingsTests {

    @Test("the default hotkey is the key macOS itself uses for dictation")
    func sensibleDefaults() {
        let settings = DictationSettings()

        #expect(settings.keyCode == 96)  // F5
        #expect(settings.restoresPasteboard)
    }

    /// Accessibility permission lets an app watch every keystroke and drive the whole machine.
    /// Nobody should have to grant that before dictating a sentence, so the method that needs
    /// none of it is what a new user gets until they ask for something more.
    @Test("the default insertion method is the one that needs no permission")
    func defaultNeedsNoPermission() {
        #expect(DictationSettings().insertionMethod == .clipboard)
        #expect(!DictationSettings().insertionMethod.requiresAccessibility)
    }

    /// The split is the point of the setting: exactly the methods that fabricate keyboard events
    /// are the ones macOS gates, and the UI decides what to ask for from this.
    @Test("only the methods that synthesise keystrokes require Accessibility")
    func permissionSplit() {
        #expect(!TextInsertionMethod.clipboard.requiresAccessibility)
        #expect(TextInsertionMethod.paste.requiresAccessibility)
        #expect(TextInsertionMethod.keystrokes.requiresAccessibility)
    }

    @Test("each method says what it costs the user")
    func summariesExplainTheTradeoff() {
        #expect(TextInsertionMethod.clipboard.summary.contains("권한이 필요 없습니다"))
        #expect(TextInsertionMethod.paste.summary.contains("권한이 필요합니다"))
        #expect(TextInsertionMethod.keystrokes.summary.contains("한글"))
    }

    @Test("settings survive a round trip through storage")
    func roundTrips() throws {
        let settings = DictationSettings(
            keyCode: 49, modifiers: 1_572_864, insertionMethod: .keystrokes,
            restoresPasteboard: false, localeIdentifier: "ko-KR")

        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(DictationSettings.self, from: data) == settings)
    }

    @Test("settings written before a field existed still load, keeping the user's hotkey")
    func lenientDecoding() throws {
        // An older build wrote only these two keys.
        let json = #"{"keyCode":49,"modifiers":1572864}"#
        let settings = try JSONDecoder().decode(DictationSettings.self, from: Data(json.utf8))

        #expect(settings.keyCode == 49)
        #expect(settings.modifiers == 1_572_864)
        // Resetting the hotkey to the default here would be worse than any missing field.
        #expect(settings.insertionMethod == .clipboard)
        #expect(settings.restoresPasteboard)
    }

    /// A user who already asked to have text typed for them keeps that, permission and all.
    /// Quietly downgrading a stored choice would look like the feature had broken.
    @Test("a stored insertion method is not overridden by the new default")
    func storedChoiceSurvives() throws {
        let json = #"{"keyCode":96,"modifiers":0,"insertionMethod":"paste"}"#
        let settings = try JSONDecoder().decode(DictationSettings.self, from: Data(json.utf8))

        #expect(settings.insertionMethod == .paste)
    }
}
