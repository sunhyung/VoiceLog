import Foundation
import Testing

@testable import VoiceLogCore

@Suite("Recording.splittingAndMerging")
struct SegmentSplitAndMergeTests {

    private func makeRecording() -> Recording {
        let speaker = Speaker(id: "speaker-1", displayName: "철수", track: .microphone, colorIndex: 0)
        let seg1 = TranscriptSegment(
            id: UUID(),
            track: .microphone,
            speakerID: "speaker-1",
            range: TimeRange(start: 10.0, end: 20.0),
            text: "안녕하세요 반갑습니다 오늘은 좋은 날입니다",
            isFinal: true)
        let seg2 = TranscriptSegment(
            id: UUID(),
            track: .microphone,
            speakerID: "speaker-1",
            range: TimeRange(start: 22.0, end: 28.0),
            text: "프로젝트 회의를 시작하겠습니다",
            isFinal: true)

        return Recording(
            title: "테스트 회의",
            duration: 30.0,
            localeIdentifier: "ko-KR",
            speakers: [speaker],
            segments: [seg1, seg2])
    }

    @Test("splitting segment by timestamp creates two contiguous segments with matching speaker")
    func splitByTimestamp() {
        let recording = makeRecording()
        let target = recording.segments[0]

        let updated = recording.splittingSegment(
            withID: target.id,
            atTime: 14.5,
            prefixText: "안녕하세요",
            suffixText: "반갑습니다 오늘은 좋은 날입니다")

        #expect(updated.segments.count == 3)

        let first = updated.segments[0]
        let second = updated.segments[1]
        let third = updated.segments[2]

        #expect(first.range.start == 10.0)
        #expect(first.range.end == 14.5)
        #expect(first.text == "안녕하세요")
        #expect(first.speakerID == target.speakerID)

        #expect(second.range.start == 14.5)
        #expect(second.range.end == 20.0)
        #expect(second.text == "반갑습니다 오늘은 좋은 날입니다")
        #expect(second.speakerID == target.speakerID)

        #expect(third.id == recording.segments[1].id)
    }

    @Test("splitting segment by invalid timestamp outside range returns original recording")
    func splitByInvalidTimestampIsNoOp() {
        let recording = makeRecording()
        let target = recording.segments[0]

        #expect(
            recording.splittingSegment(
                withID: target.id,
                atTime: 5.0,
                prefixText: "앞",
                suffixText: "뒤") == recording)

        #expect(
            recording.splittingSegment(
                withID: target.id,
                atTime: 25.0,
                prefixText: "앞",
                suffixText: "뒤") == recording)
    }

    @Test("splitting segment by character offset proportionally distributes duration")
    func splitByCharacterOffset() {
        let recording = makeRecording()
        let target = recording.segments[0]
        // Text is "안녕하세요 반갑습니다 오늘은 좋은 날입니다" (24 chars)
        // Offset 5 is right after "안녕하세요"
        let offset = 5

        let updated = recording.splittingSegment(withID: target.id, atCharacterOffset: offset)

        #expect(updated.segments.count == 3)
        let first = updated.segments[0]
        let second = updated.segments[1]

        #expect(first.text == "안녕하세요")
        #expect(second.text == "반갑습니다 오늘은 좋은 날입니다")
        #expect(first.range.start == 10.0)
        #expect(second.range.end == 20.0)
        #expect(first.range.end == second.range.start)
        #expect(first.range.end > 10.0 && first.range.end < 20.0)
    }

    @Test("merging two segments joins their time ranges and concatenates text")
    func mergeSegments() {
        let recording = makeRecording()
        let seg1 = recording.segments[0]
        let seg2 = recording.segments[1]

        let updated = recording.mergingSegments(firstID: seg1.id, secondID: seg2.id)

        #expect(updated.segments.count == 1)
        let merged = updated.segments[0]

        #expect(merged.range.start == 10.0)
        #expect(merged.range.end == 28.0)
        #expect(merged.text == "안녕하세요 반갑습니다 오늘은 좋은 날입니다 프로젝트 회의를 시작하겠습니다")
        #expect(merged.speakerID == seg1.speakerID)
    }

    @Test("merging with unknown ID or same ID is a no-op")
    func mergeWithInvalidIDsIsNoOp() {
        let recording = makeRecording()
        let seg1 = recording.segments[0]

        #expect(recording.mergingSegments(firstID: seg1.id, secondID: seg1.id) == recording)
        #expect(recording.mergingSegments(firstID: seg1.id, secondID: UUID()) == recording)
    }

    @Test("merging segments from different audio tracks is rejected")
    func mergeAcrossDifferentTracksIsNoOp() {
        var recording = makeRecording()
        let sysSpeaker = Speaker(id: "sys-1", displayName: "상대방", track: .system, colorIndex: 1)
        let sysSeg = TranscriptSegment(
            id: UUID(),
            track: .system,
            speakerID: "sys-1",
            range: TimeRange(start: 30.0, end: 35.0),
            text: "시스템 오디오 발언입니다",
            isFinal: true)
        recording.speakers.append(sysSpeaker)
        recording.segments.append(sysSeg)

        let micSeg = recording.segments[0]
        #expect(recording.mergingSegments(firstID: micSeg.id, secondID: sysSeg.id) == recording)
    }

    @Test("merging two segments combines their existing translations under the new segment ID")
    func mergePreservesTranslations() {
        let recording = makeRecording()
        let seg1 = recording.segments[0]
        let seg2 = recording.segments[1]

        let translation = TranslatedTranscript(
            languageIdentifier: "en",
            texts: [
                seg1.id.uuidString: "Hello nice to meet you today is a good day.",
                seg2.id.uuidString: "Let's start the project meeting."
            ],
            model: "test-model")
        let withTranslation = recording.addingTranslation(translation)

        let mergedRecording = withTranslation.mergingSegments(firstID: seg1.id, secondID: seg2.id)
        #expect(mergedRecording.segments.count == 1)

        let mergedSegment = mergedRecording.segments[0]
        let updatedTranslation = mergedRecording.translation(for: "en")
        #expect(updatedTranslation?.text(for: mergedSegment) == "Hello nice to meet you today is a good day. Let's start the project meeting.")
    }

    @Test("splitting a segment preserves translation coverage across both resulting segments")
    func splitPreservesTranslations() {
        let recording = makeRecording()
        let seg1 = recording.segments[0]
        let seg2 = recording.segments[1]

        let translation = TranslatedTranscript(
            languageIdentifier: "en",
            texts: [
                seg1.id.uuidString: "Hello nice to meet you today is a good day.",
                seg2.id.uuidString: "Let's start the project meeting."
            ],
            model: "test-model")
        let withTranslation = recording.addingTranslation(translation)

        let splitRecording = withTranslation.splittingSegment(
            withID: seg1.id,
            atTime: 14.5,
            prefixText: "안녕하세요",
            suffixText: "반갑습니다 오늘은 좋은 날입니다")

        #expect(splitRecording.segments.count == 3)
        let updatedTranslation = splitRecording.translation(for: "en")
        #expect(updatedTranslation != nil)
        #expect(updatedTranslation?.coverage(of: splitRecording.segments) == 1.0)
        let combined = "\(updatedTranslation!.text(for: splitRecording.segments[0])) \(updatedTranslation!.text(for: splitRecording.segments[1]))"
        #expect(combined == "Hello nice to meet you today is a good day.")
    }
}
