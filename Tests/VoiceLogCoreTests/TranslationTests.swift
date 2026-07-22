import Foundation
import Testing

@testable import VoiceLogCore

private func segment(_ text: String, start: Double = 0) -> TranscriptSegment {
    TranscriptSegment(
        track: .microphone, speakerID: "mic-1",
        range: TimeRange(start: start, end: start + 4), text: text, isFinal: true)
}

private func translationFixture(_ texts: [String]) -> Recording {
    Recording(
        title: "주간 회의",
        createdAt: Date(timeIntervalSince1970: 1_770_000_000),
        duration: Double(texts.count) * 5,
        localeIdentifier: "ko-KR",
        speakers: [
            Speaker(id: "mic-1", displayName: "김철수", track: .microphone, colorIndex: 0)
        ],
        segments: texts.enumerated().map { index, text in
            segment(text, start: Double(index) * 5)
        })
}

// MARK: - Batching

@Suite("TranscriptTranslator.batches")
struct TranslationBatchTests {

    @Test("a short transcript is one batch")
    func shortTranscriptIsOneBatch() {
        let segments = translationFixture(["안녕하세요", "반갑습니다"]).segments

        #expect(TranscriptTranslator.batches(segments).count == 1)
    }

    @Test("no segments means no batches, so callers can tell nothing from empty")
    func emptyProducesNoBatches() {
        #expect(TranscriptTranslator.batches([]).isEmpty)
    }

    @Test("batching loses no segment and preserves their order")
    func batchingIsLossless() {
        let segments = translationFixture((1...40).map { "\($0)번째 발언입니다" }).segments
        let batches = TranscriptTranslator.batches(segments, limit: 100)

        #expect(batches.count > 1)
        #expect(batches.flatMap { $0 }.map(\.id) == segments.map(\.id))
    }

    @Test("a segment longer than the whole budget goes out alone rather than being cut")
    func oversizedSegmentIsNotSplit() {
        let long = String(repeating: "가", count: 500)
        let batches = TranscriptTranslator.batches(translationFixture([long]).segments, limit: 50)

        #expect(batches.count == 1)
        #expect(batches[0][0].text == long)
    }
}

// MARK: - Prompt

@Suite("TranscriptTranslator prompt")
struct TranslationPromptTests {

    @Test("each segment becomes one numbered line, starting at 1")
    func numbersLines() {
        let batch = translationFixture(["안녕하세요", "반갑습니다"]).segments

        #expect(TranscriptTranslator.userPrompt(for: batch) == "1. 안녕하세요\n2. 반갑습니다")
    }

    @Test("a newline inside a segment is flattened, since the reply is parsed by line")
    func flattensEmbeddedNewlines() {
        let batch = [segment("첫 줄\n둘째 줄")]

        #expect(TranscriptTranslator.userPrompt(for: batch) == "1. 첫 줄 둘째 줄")
    }

    @Test("the system prompt names the target language and forbids re-splitting lines")
    func systemPromptConstraints() {
        let prompt = TranscriptTranslator.systemPrompt(targetLanguage: "en")

        #expect(prompt.contains("줄 번호"))
        #expect(prompt.contains("나누거나"))
        #expect(prompt.contains(Locale.current.localizedString(forIdentifier: "en") ?? "en"))
    }
}

// MARK: - Parsing

@Suite("TranscriptTranslator.parse")
struct TranslationParseTests {

    @Test("a well-formed reply maps back onto the right segments")
    func parsesNumberedReply() {
        let batch = translationFixture(["안녕하세요", "반갑습니다"]).segments
        let parsed = TranscriptTranslator.parse("1. Hello\n2. Nice to meet you", for: batch)

        #expect(parsed[batch[0].id.uuidString] == "Hello")
        #expect(parsed[batch[1].id.uuidString] == "Nice to meet you")
    }

    @Test("closing and colon numbering are accepted alongside the dot form")
    func acceptsAlternateNumbering() {
        let batch = translationFixture(["가", "나", "다"]).segments
        let parsed = TranscriptTranslator.parse("1) One\n2: Two\n3. Three", for: batch)

        #expect(parsed.count == 3)
        #expect(parsed[batch[1].id.uuidString] == "Two")
    }

    @Test("a preamble the model added is ignored rather than treated as a translation")
    func ignoresPreamble() {
        let batch = translationFixture(["안녕하세요"]).segments
        let parsed = TranscriptTranslator.parse("Here is the translation:\n1. Hello", for: batch)

        #expect(parsed.count == 1)
        #expect(parsed[batch[0].id.uuidString] == "Hello")
    }

    @Test("code fences are stripped")
    func ignoresCodeFences() {
        let batch = translationFixture(["안녕하세요"]).segments
        let parsed = TranscriptTranslator.parse("```\n1. Hello\n```", for: batch)

        #expect(parsed[batch[0].id.uuidString] == "Hello")
    }

    @Test("a translation that wrapped onto the next line is rejoined, not dropped")
    func rejoinsWrappedLines() {
        let batch = translationFixture(["안녕하세요"]).segments
        let parsed = TranscriptTranslator.parse("1. Hello there,\nnice to meet you", for: batch)

        #expect(parsed[batch[0].id.uuidString] == "Hello there, nice to meet you")
    }

    @Test("a missing line leaves that segment untranslated instead of shifting the rest")
    func missingLineDoesNotShift() {
        let batch = translationFixture(["하나", "둘", "셋"]).segments
        // The model skipped line 2 entirely.
        let parsed = TranscriptTranslator.parse("1. One\n3. Three", for: batch)

        #expect(parsed[batch[0].id.uuidString] == "One")
        #expect(parsed[batch[1].id.uuidString] == nil)
        // The critical assertion: "Three" must land on segment 3, never on segment 2.
        #expect(parsed[batch[2].id.uuidString] == "Three")
    }

    @Test("a reply numbered beyond the batch is discarded rather than wrapped around")
    func outOfRangeNumbersDiscarded() {
        let batch = translationFixture(["하나"]).segments
        let parsed = TranscriptTranslator.parse("1. One\n2. Two\n99. Ninety-nine", for: batch)

        #expect(parsed.count == 1)
        #expect(parsed[batch[0].id.uuidString] == "One")
    }

    @Test("an unnumbered reply translates nothing rather than guessing the order")
    func unnumberedReplyIsRejected() {
        let batch = translationFixture(["하나", "둘"]).segments

        #expect(TranscriptTranslator.parse("One\nTwo", for: batch).isEmpty)
    }

    @Test("a blank translation is treated as absent, not as an empty subtitle")
    func blankTranslationIsDropped() {
        let batch = translationFixture(["하나", "둘"]).segments
        let parsed = TranscriptTranslator.parse("1. \n2. Two", for: batch)

        #expect(parsed[batch[0].id.uuidString] == nil)
        #expect(parsed[batch[1].id.uuidString] == "Two")
    }

    @Test("an empty reply yields nothing")
    func emptyReply() {
        #expect(TranscriptTranslator.parse("", for: translationFixture(["하나"]).segments).isEmpty)
    }
}

// MARK: - The translation record

@Suite("TranslatedTranscript")
struct TranslatedTranscriptTests {

    @Test("an untranslated segment falls back to its original text")
    func fallsBackToOriginal() {
        let recording = translationFixture(["하나", "둘"])
        let translation = TranslatedTranscript(
            languageIdentifier: "en",
            texts: [recording.segments[0].id.uuidString: "One"],
            model: "claude-opus-4-8")

        #expect(translation.text(for: recording.segments[0]) == "One")
        #expect(translation.text(for: recording.segments[1]) == "둘")
        #expect(!translation.hasText(for: recording.segments[1]))
    }

    @Test("coverage reports the shortfall rather than hiding it")
    func coverageIsHonest() {
        let recording = translationFixture(["하나", "둘", "셋", "넷"])
        let partial = TranslatedTranscript(
            languageIdentifier: "en",
            texts: [
                recording.segments[0].id.uuidString: "One",
                recording.segments[1].id.uuidString: "Two",
            ],
            model: "m")

        #expect(partial.coverage(of: recording.segments) == 0.5)
        #expect(
            TranslatedTranscript(languageIdentifier: "en", texts: [:], model: "m")
                .coverage(of: recording.segments) == 0)
    }

    @Test("the stored form is a readable object keyed by segment id")
    func encodesAsAnObject() throws {
        let id = UUID(uuidString: "3F2A0C11-0000-0000-0000-000000000000")!
        let translation = TranslatedTranscript(
            languageIdentifier: "en", texts: [id.uuidString: "Hello"], model: "m")

        let data = try JSONEncoder().encode(translation)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let texts = try #require(json["texts"] as? [String: String])

        // Not a flat array of alternating keys and values, which is what a UUID-keyed
        // dictionary would have produced.
        #expect(texts[id.uuidString] == "Hello")
    }
}

// MARK: - Attaching translations to a recording

@Suite("Recording translations")
struct RecordingTranslationTests {

    private func translation(_ language: String, for recording: Recording) -> TranslatedTranscript
    {
        TranslatedTranscript(
            languageIdentifier: language,
            texts: Dictionary(
                uniqueKeysWithValues: recording.segments.map {
                    ($0.id.uuidString, "\(language):\($0.text)")
                }),
            model: "claude-opus-4-8")
    }

    @Test("a recording starts with no translations")
    func startsEmpty() {
        #expect(translationFixture(["하나"]).translations == nil)
    }

    @Test("translations into different languages accumulate")
    func differentLanguagesAccumulate() {
        let original = translationFixture(["하나"])
        let updated = original
            .addingTranslation(translation("en", for: original))
            .addingTranslation(translation("ja", for: original))

        #expect(updated.translations?.count == 2)
        #expect(updated.translation(for: "en") != nil)
        #expect(updated.translation(for: "ja") != nil)
    }

    @Test("re-translating a language replaces the previous attempt rather than duplicating it")
    func sameLanguageReplaces() {
        let original = translationFixture(["하나"])
        let first = translation("en", for: original)
        var second = first
        second.texts = [original.segments[0].id.uuidString: "revised"]

        let updated = original.addingTranslation(first).addingTranslation(second)

        #expect(updated.translations?.count == 1)
        #expect(updated.translation(for: "en")?.texts.values.first == "revised")
    }

    @Test("a translation can be removed, and removing an absent one changes nothing")
    func removingTranslations() {
        let original = translationFixture(["하나"])
        let withEnglish = original.addingTranslation(translation("en", for: original))

        #expect(withEnglish.removingTranslation(for: "en").translations?.isEmpty == true)
        #expect(withEnglish.removingTranslation(for: "ja") == withEnglish)
        #expect(original.removingTranslation(for: "en") == original)
    }

    @Test("applying a translation swaps the text but keeps timing, speakers and identities")
    func applyingPreservesStructure() {
        let original = translationFixture(["하나", "둘"])
        let applied = original.applyingTranslation(translation("en", for: original))

        #expect(applied.segments.map(\.text) == ["en:하나", "en:둘"])
        #expect(applied.segments.map(\.id) == original.segments.map(\.id))
        #expect(applied.segments.map(\.range) == original.segments.map(\.range))
        #expect(applied.speakers == original.speakers)
        #expect(applied.localeIdentifier == "en")
    }

    @Test("an untranslated segment keeps its original words when applied")
    func applyingKeepsUntranslatedText() {
        let original = translationFixture(["하나", "둘"])
        let partial = TranslatedTranscript(
            languageIdentifier: "en",
            texts: [original.segments[0].id.uuidString: "One"], model: "m")

        #expect(original.applyingTranslation(partial).segments.map(\.text) == ["One", "둘"])
    }

    @Test("subtitles exported from a translation keep the original timings")
    func translatedSubtitlesKeepTimings() {
        let original = translationFixture(["하나", "둘"])
        let applied = original.applyingTranslation(translation("en", for: original))

        let source = TranscriptExporter.export(original, as: .srt)
        let translated = TranscriptExporter.export(applied, as: .srt)

        #expect(translated.contains("en:하나"))
        // Every timecode line in the original must appear unchanged in the translation.
        for line in source.split(separator: "\n") where line.contains("-->") {
            #expect(translated.contains(line))
        }
    }

    @Test("a recording saved before translations existed still decodes")
    func decodesWithoutTranslationsKey() throws {
        let original = translationFixture(["하나"])
        let data = try JSONEncoder().encode(original)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(json["translations"] == nil)
        #expect(try JSONDecoder().decode(Recording.self, from: data) == original)
    }
}
