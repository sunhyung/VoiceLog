import Darwin
import Foundation
import OSLog

/// Transcribes with TinyASR, a small INT4 on-device speech recogniser.
///
/// TinyASR is a Rust library, so it runs in a helper process (`voicelog-tinyasr`) rather than
/// in-process. The helper prints word-level JSON, which keeps this engine behind the same
/// ``Transcribing`` contract as Whisper, Apple, and Parakeet: every word has a time range and
/// can be attributed to a speaker.
///
/// Models are ~30–37 MiB per language pack (gzipped), far smaller than Whisper large-v3's
/// ~630 MB. A pack covers one or several languages; only the pack for the selected language
/// is downloaded. The helper and the model files are licensed GPL-3.0-or-later, unlike the
/// rest of VoiceLog.
public struct TinyASRTranscriber: Transcribing {

    public enum TinyASRError: Error, LocalizedError {
        case languageNotSupported(Locale)
        case helperMissing
        case downloadFailed(String)
        case transcriptionFailed(String)

        public var errorDescription: String? {
            switch self {
            case .languageNotSupported(let locale):
                let name =
                    L10n.activeLocale.localizedString(forIdentifier: locale.identifier)
                    ?? locale.identifier
                return L10n.tr("tinyasr.error.languageNotSupported", name)
            case .helperMissing:
                return L10n.tr("tinyasr.error.helperMissing")
            case .downloadFailed(let detail):
                return L10n.tr("tinyasr.error.downloadFailed", detail)
            case .transcriptionFailed(let detail):
                return L10n.tr("tinyasr.error.transcriptionFailed", detail)
            }
        }
    }

    private static let log = Logger(subsystem: "app.voicelog", category: "TinyASRTranscriber")

    /// The upstream TinyASR commit the helper and model list are pinned to.
    static let upstreamRevision = "39021c5372df3d311c9968583c60331e03ab097b"
    static let modelBaseURL =
        "https://raw.githubusercontent.com/dkaraush/tinyasr/\(upstreamRevision)/models/"

    /// Model packs and the exact language codes each one accepts.
    ///
    /// Taken from TinyASR's own model list (`web/index.html`). A language code must be one the
    /// pack names, or the library rejects the recognition request. English is part of
    /// `en-ru-uk`; the other packs also keep English words said inside their own language.
    static let modelPacks: [(file: String, languages: [String])] = [
        ("en-ru-uk.tzf", ["en", "ru", "uk"]),
        ("en-es-it-pt.tzf", ["es", "it", "pt"]),
        ("uz.tzf", ["uz-Latn", "uz-Latin-Russian", "uz-Cyrl"]),
        ("fa.tzf", ["fa"]),
        ("en-km.tzf", ["km"]),
        (
            "ar.tzf",
            [
                "ar", "ar-EG", "ar-Levantine", "ar-Gulf", "ar-IQ", "ar-MA", "ar-DZ", "ar-TN",
                "ar-LY", "ar-SD", "ar-YE", "ar-MR",
            ]
        ),
        ("id-ms.tzf", ["id", "ms"]),
        ("fr-de.tzf", ["fr", "de"]),
        ("zh.tzf", ["zh-Hans", "zh-Hant"]),
        ("tr-az.tzf", ["tr", "az"]),
        ("hi-mr-ur.tzf", ["hi", "hi-Deva", "mr", "mr-Deva", "ur"]),
        ("pl-cs-sk.tzf", ["pl", "cs", "sk"]),
        (
            "bg-sr-hr-bs-sl-mk.tzf",
            ["bg", "sr", "sr_latn", "hr", "bs", "sl", "mk"]
        ),
        ("ko.tzf", ["ko"]),
        ("vi.tzf", ["vi"]),
        (
            "nl-sv-no-da-is-af.tzf",
            ["nl", "sv", "no-Bokmål", "no-Nynorsk", "da", "is", "af"]
        ),
        ("ja.tzf", ["ja", "ja-Hira", "ja-Kana"]),
        ("he.tzf", ["he"]),
        ("kk-ky.tzf", ["kk", "ky"]),
        ("th-lo.tzf", ["th", "lo"]),
        ("my.tzf", ["my"]),
        ("gu-bn-pa-si-or-as.tzf", ["gu", "bn", "pa", "si", "or", "as"]),
        ("ta-te-kn-ml.tzf", ["ta", "te", "kn", "ml"]),
        ("hu-fi-et.tzf", ["hu", "fi", "et"]),
        ("ro-sq.tzf", ["ro", "sq"]),
        ("el.tzf", ["el"]),
        ("ka-hy.tzf", ["ka", "hy"]),
        ("yue.tzf", ["yue"]),
        ("lt-lv.tzf", ["lt", "lv"]),
        ("ku.tzf", ["ku-Kurmanji", "ku-Sorani"]),
        ("tt-ba.tzf", ["tt", "ba"]),
        ("mn.tzf", ["mn"]),
        ("tg.tzf", ["tg"]),
        ("tk.tzf", ["tk"]),
        ("am.tzf", ["am"]),
        ("be.tzf", ["be"]),
        ("bn.tzf", ["bn"]),
    ]

    /// Languages TinyASR can transcribe, as locales for the app's language picker.
    ///
    /// Derived from ``modelPacks`` so the picker cannot offer a language the engine then
    /// refuses. Chinese and Serbian script variants share a pack; the default variant is
    /// listed, and ``languageCode(for:)`` maps the locale's script to the right code.
    public static var supportedLocales: [Locale] {
        let codes = [
            "ko", "en", "ja", "zh-Hans", "zh-Hant", "es", "fr", "de", "it", "pt", "ru", "uk",
            "ar", "hi", "mr", "ur", "bn", "pa", "gu", "or", "as", "ta", "te", "kn", "ml", "si",
            "tr", "az", "vi", "th", "lo", "id", "ms", "nl", "sv", "no", "nb", "nn", "da", "is",
            "af", "pl", "cs", "sk", "bg", "sr", "hr", "bs", "sl", "mk", "el", "he", "fa", "kk",
            "ky", "uz", "ka", "hy", "lt", "lv", "et", "fi", "hu", "ro", "sq", "my", "km", "mn",
            "tg", "tk", "tt", "ba", "be", "am", "yue", "ku",
        ]
        return codes.map { Locale(identifier: $0) }
    }

    /// Maps a locale to the exact language code TinyASR accepts, or `nil` when unsupported.
    ///
    /// Script variants need the model's own spelling: Chinese is `zh-Hans`/`zh-Hant`, Serbian
    /// Latin is `sr_latn`, Uzbek Cyrillic is `uz-Cyrl`, and Norwegian is `no-Bokmål` or
    /// `no-Nynorsk` rather than `nb`/`nn`.
    static func languageCode(for locale: Locale) -> String? {
        guard let base = locale.language.languageCode?.identifier.lowercased() else { return nil }
        let script = locale.language.script?.identifier.lowercased()
        let candidates: [String]
        switch base {
        case "zh":
            candidates = [script == "hant" ? "zh-Hant" : "zh-Hans"]
        case "sr":
            candidates = [script == "latn" ? "sr_latn" : "sr"]
        case "uz":
            candidates = [script == "cyrl" ? "uz-Cyrl" : "uz-Latn"]
        case "no", "nb":
            candidates = ["no-Bokmål"]
        case "nn":
            candidates = ["no-Nynorsk"]
        case "kmr":
            candidates = ["ku-Kurmanji"]
        case "ckb":
            candidates = ["ku-Sorani"]
        default:
            candidates = [base]
        }
        for candidate in candidates where modelPacks.contains(where: { $0.languages.contains(candidate) })
        {
            return candidate
        }
        return nil
    }

    /// The model pack that contains `languageCode`.
    static func modelPack(for languageCode: String) -> String? {
        modelPacks.first { $0.languages.contains(languageCode) }?.file
    }

    // MARK: - Model storage and download

    /// `~/Library/Application Support/VoiceLog/TinyASR`.
    public static func modelsDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true)
        return appSupport.appendingPathComponent("VoiceLog/TinyASR", isDirectory: true)
    }

    /// Shared VAD model and paragraph splitter, plus the language pack. Names are the
    /// decompressed file names TinyASR loads; downloads are stored as `.gz` upstream.
    static let sharedFiles = ["silero_vad.onnx", "tinypar.tpar"]

    private static let modelStore = ModelStore()

    public func prepare(for locale: Locale) async throws {
        guard let language = Self.languageCode(for: locale) else {
            throw TinyASRError.languageNotSupported(locale)
        }
        _ = try Self.helperURL()
        try await Self.modelStore.prepare(language: language)
    }

    // MARK: - Transcribing

    public func transcribe(fileURL: URL, locale: Locale) async throws -> [TimedWord] {
        try await transcribe(fileURL: fileURL, locale: locale, prompt: nil)
    }

    public func transcribe(fileURL: URL, locale: Locale, prompt: String?) async throws -> [TimedWord] {
        guard let language = Self.languageCode(for: locale) else {
            throw TinyASRError.languageNotSupported(locale)
        }
        let helper = try Self.helperURL()
        let models = try await Self.modelStore.prepare(language: language)

        let phrases: [String] =
            prompt?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []

        var arguments = [
            "--asr", models.asr.path,
            "--vad", models.vad.path,
            "--para", models.para.path,
            "--lang", language,
            "--beam", "4",
            "--threads", String(Self.defaultThreadCount()),
        ]
        for phrase in phrases {
            arguments += ["--phrase", phrase]
        }
        arguments.append(fileURL.path)

        let data = try await Self.runHelper(helper, arguments: arguments)
        let output: HelperOutput
        do {
            output = try JSONDecoder().decode(HelperOutput.self, from: data)
        } catch {
            throw TinyASRError.transcriptionFailed(error.localizedDescription)
        }
        let words = Self.timedWords(from: output.words)
        Self.log.info(
            "Transcribed \(fileURL.lastPathComponent, privacy: .public): \(words.count) timed word(s)."
        )
        return words
    }

    // MARK: - Helper process

    /// Uses the performance cores only, as TinyASR's own documentation recommends.
    static func defaultThreadCount() -> Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 {
            return Int(count)
        }
        return max(1, min(ProcessInfo.processInfo.activeProcessorCount, 4))
    }

    static func helperCandidates() -> [URL] {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["VOICELOG_TINYASR_HELPER"],
            !override.isEmpty
        {
            candidates.append(URL(fileURLWithPath: override))
        }
        // Inside VoiceLog.app: Contents/Helpers/voicelog-tinyasr.
        candidates.append(
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/voicelog-tinyasr"))
        // Next to the running executable, e.g. a SwiftPM build directory.
        if let executable = Bundle.main.executableURL {
            candidates.append(
                executable.deletingLastPathComponent().appendingPathComponent(
                    "voicelog-tinyasr"))
        }
        // Development fallback: Tools/TinyASRRunner/target/release/voicelog-tinyasr in the
        // repository root. #filePath is the path at build time, which is the checkout the
        // binary was built from.
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Transcription
            .deletingLastPathComponent()  // VoiceLogCore
            .deletingLastPathComponent()  // Sources
            .deletingLastPathComponent()  // repository root
        candidates.append(
            sourceRoot.appendingPathComponent(
                "Tools/TinyASRRunner/target/release/voicelog-tinyasr"))
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Tools/TinyASRRunner/target/release/voicelog-tinyasr"))
        return candidates
    }

    static func helperURL() throws -> URL {
        for candidate in helperCandidates()
        where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw TinyASRError.helperMissing
    }

    private static func runHelper(_ executable: URL, arguments: [String]) async throws -> Data {
        let tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "voicelog-tinyasr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let outputURL = tempDirectory.appendingPathComponent("output.json")
        let errorURL = tempDirectory.appendingPathComponent("stderr.txt")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)

        let outputHandle = try FileHandle(forWritingTo: outputURL)
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        defer {
            try? outputHandle.close()
            try? errorHandle.close()
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = outputHandle
        process.standardError = errorHandle

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }

        try? outputHandle.synchronize()
        try? errorHandle.synchronize()
        try? outputHandle.close()
        try? errorHandle.close()

        let errorData = (try? Data(contentsOf: errorURL)) ?? Data()
        let errorText = String(decoding: errorData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard status == 0 else {
            let detail =
                errorText.isEmpty
                ? "helper exited with status \(status)" : errorText
            throw TinyASRError.transcriptionFailed(detail)
        }
        return try Data(contentsOf: outputURL)
    }

    // MARK: - Helper output

    struct HelperOutput: Decodable {
        let words: [HelperWord]
    }

    struct HelperWord: Decodable {
        let text: String
        let start: Double
        let end: Double
        let join: Bool?

        init(text: String, start: Double, end: Double, join: Bool? = false) {
            self.text = text
            self.start = start
            self.end = end
            self.join = join
        }
    }

    /// Converts helper words to ``TimedWord``s, preserving spacing.
    ///
    /// TinyASR marks with `join` the words written without a space before them (CJK
    /// characters and punctuation). Every other word carries one leading space, matching what
    /// ``TranscriptMerger`` expects when it concatenates a segment's words.
    static func timedWords(from words: [HelperWord]) -> [TimedWord] {
        var result: [TimedWord] = []
        for word in words where !word.text.isEmpty {
            let text: String
            if result.isEmpty || (word.join ?? false) {
                text = word.text
            } else {
                text = " " + word.text
            }
            result.append(
                TimedWord(
                    text: text,
                    range: TimeRange(start: TimeInterval(word.start), end: TimeInterval(word.end))))
        }
        return result
    }

    // MARK: - Model download

    private struct PreparedModels: Sendable {
        let asr: URL
        let vad: URL
        let para: URL
    }

    private actor ModelStore {
        func prepare(language: String) async throws -> PreparedModels {
            guard let pack = TinyASRTranscriber.modelPack(for: language) else {
                throw TinyASRError.transcriptionFailed("No TinyASR model for \(language).")
            }
            let directory = try TinyASRTranscriber.modelsDirectory()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            for file in TinyASRTranscriber.sharedFiles + [pack] {
                try await TinyASRTranscriber.ensureModelFile(named: file, in: directory)
            }
            return PreparedModels(
                asr: directory.appendingPathComponent(pack),
                vad: directory.appendingPathComponent("silero_vad.onnx"),
                para: directory.appendingPathComponent("tinypar.tpar"))
        }
    }

    private static func ensureModelFile(named fileName: String, in directory: URL) async throws {
        let destination = directory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destination.path) { return }

        log.info("Downloading TinyASR model \(fileName, privacy: .public)…")
        guard let url = URL(string: modelBaseURL + fileName + ".gz") else {
            throw TinyASRError.downloadFailed("Invalid model URL for \(fileName).")
        }

        let gzData: Data
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                throw TinyASRError.downloadFailed("\(fileName): HTTP \(status)")
            }
            gzData = data
        } catch let error as TinyASRError {
            throw error
        } catch {
            throw TinyASRError.downloadFailed(error.localizedDescription)
        }

        let tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "voicelog-tinyasr-download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let gzURL = tempDirectory.appendingPathComponent(fileName + ".gz")
        let rawURL = tempDirectory.appendingPathComponent(fileName)
        try gzData.write(to: gzURL)

        // `/usr/bin/gunzip` ships with macOS, so the app needs no third-party gzip library.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        process.arguments = ["-c", gzURL.path]
        let outputHandle: FileHandle
        do {
            FileManager.default.createFile(atPath: rawURL.path, contents: nil)
            outputHandle = try FileHandle(forWritingTo: rawURL)
        } catch {
            throw TinyASRError.downloadFailed(error.localizedDescription)
        }
        defer { try? outputHandle.close() }

        let errorPipe = Pipe()
        process.standardOutput = outputHandle
        process.standardError = errorPipe
        do {
            try process.run()
        } catch {
            throw TinyASRError.downloadFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        try? outputHandle.close()
        let errorText = String(
            decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw TinyASRError.downloadFailed(
                "gunzip \(fileName): \(errorText.isEmpty ? "status \(process.terminationStatus)" : errorText)"
            )
        }
        // Move only after decompression succeeds, so a failed download never leaves a
        // truncated model that later looks cached.
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: rawURL, to: destination)
        log.info("TinyASR model \(fileName, privacy: .public) ready.")
    }
}
