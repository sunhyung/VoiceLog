import Foundation
import Testing

@testable import VoiceLogCore

/// A throwaway directory under the system temp path.
private final class TempDirectory {
    let url: URL

    init(_ label: String = "VoiceLogYTTests") throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @discardableResult
    func write(_ name: String, bytes: Int) throws -> URL {
        let file = url.appendingPathComponent(name)
        try Data(repeating: 0x41, count: bytes).write(to: file)
        return file
    }

    /// Writes a real, tiny WAV so the download path has something AVFoundation can actually
    /// open. Bytes that merely *look* like a media file are rejected by the decodability check,
    /// which is the point of that check.
    @discardableResult
    func writeWAV(_ name: String, seconds: Double = 0.1) throws -> URL {
        let rate = 16_000
        let frames = Int(Double(rate) * seconds)
        let dataBytes = frames * 2  // mono, 16-bit

        var wav = Data()
        func append(_ string: String) { wav.append(contentsOf: string.utf8) }
        func append32(_ value: UInt32) {
            wav.append(contentsOf: (0..<4).map { UInt8((value >> ($0 * 8)) & 0xFF) })
        }
        func append16(_ value: UInt16) {
            wav.append(contentsOf: (0..<2).map { UInt8((value >> ($0 * 8)) & 0xFF) })
        }

        append("RIFF"); append32(UInt32(36 + dataBytes)); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(1)
        append32(UInt32(rate)); append32(UInt32(rate * 2)); append16(2); append16(16)
        append("data"); append32(UInt32(dataBytes))
        wav.append(Data(repeating: 0, count: dataBytes))

        let file = url.appendingPathComponent(name)
        try wav.write(to: file)
        return file
    }

    /// Writes an executable shell script, standing in for a tool that is not installed here.
    @discardableResult
    func writeExecutable(_ name: String, script: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

// MARK: - URL validation

@Suite("YouTubeImporter.isSupportedURL")
struct YouTubeURLTests {

    @Test("ordinary video links are accepted")
    func acceptsHTTPLinks() {
        for url in [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://youtu.be/dQw4w9WgXcQ",
            "http://vimeo.com/12345",
            "https://example.com/talk.mp4",
        ] {
            #expect(YouTubeImporter.isSupportedURL(url))
        }
    }

    @Test("surrounding whitespace from a paste is tolerated")
    func trimsWhitespace() {
        #expect(YouTubeImporter.isSupportedURL("  https://youtu.be/abc  "))
    }

    @Test("a file URL is refused, so a paste cannot turn into a local-file read")
    func rejectsFileScheme() {
        #expect(!YouTubeImporter.isSupportedURL("file:///etc/passwd"))
        #expect(!YouTubeImporter.isSupportedURL("/Users/me/secret.txt"))
    }

    @Test("other schemes are refused rather than passed through")
    func rejectsOtherSchemes() {
        for url in ["javascript:alert(1)", "ftp://example.com/a.mp4", "data:text/plain,hi"] {
            #expect(!YouTubeImporter.isSupportedURL(url))
        }
    }

    @Test("something that is not a URL at all is refused")
    func rejectsNonURLs() {
        #expect(!YouTubeImporter.isSupportedURL(""))
        #expect(!YouTubeImporter.isSupportedURL("   "))
        #expect(!YouTubeImporter.isSupportedURL("youtube"))
        #expect(!YouTubeImporter.isSupportedURL("https://"))
    }
}

// MARK: - Arguments

@Suite("YouTubeImporter.arguments")
struct YouTubeArgumentTests {

    private func args(_ url: String) -> [String] {
        YouTubeImporter.arguments(for: url, outputDirectory: URL(fileURLWithPath: "/tmp/out"))
    }

    @Test("the URL is the last argument, behind a -- that ends option parsing")
    func urlIsPositionalAfterSeparator() {
        let arguments = args("https://youtu.be/abc")

        #expect(arguments.last == "https://youtu.be/abc")
        #expect(arguments.dropLast().last == "--")
    }

    @Test("a URL that looks like a flag cannot become one")
    func dashLeadingURLCannotInjectAFlag() throws {
        // Without the `--` separator this would be read as an option, not an address.
        let arguments = args("--exec=rm -rf /")
        let separator = try #require(arguments.firstIndex(of: "--"))
        let value = try #require(arguments.firstIndex(of: "--exec=rm -rf /"))

        #expect(value > separator)
    }

    @Test("m4a is preferred, because AVFoundation cannot decode WebM Opus")
    func prefersDecodableAudio() throws {
        let arguments = args("https://youtu.be/abc")
        let format = arguments[try #require(arguments.firstIndex(of: "-f")) + 1]

        #expect(format.hasPrefix("bestaudio[ext=m4a]"))
    }

    @Test("only one video is fetched, even from a playlist page")
    func neverFetchesAPlaylist() {
        #expect(args("https://youtu.be/abc").contains("--no-playlist"))
    }

    @Test("every option passed is one yt-dlp documents")
    func onlyDocumentedOptionsArePassed() {
        // Checked against yt-dlp's README option list. A stub cannot catch an invented flag —
        // it ignores what it does not recognise — but the real tool exits before downloading
        // anything, so one wrong flag breaks the whole feature silently in tests and loudly in
        // production. That is exactly how `--no-color`, which does not exist, shipped. Adding a
        // flag here forces a trip back to the documentation.
        let documented: Set<String> = [
            "--no-playlist", "--no-continue", "--newline", "--color",
            "--trim-filenames", "-f", "-o", "--",
        ]
        let arguments = YouTubeImporter.arguments(
            for: "https://youtu.be/abc", outputDirectory: URL(fileURLWithPath: "/tmp/out"))

        // Everything before `--` that looks like an option must be on the list; values follow.
        let separator = arguments.firstIndex(of: "--") ?? arguments.endIndex
        let undocumented = arguments[..<separator]
            .filter { $0.hasPrefix("-") && !documented.contains($0) }

        #expect(undocumented.isEmpty, "undocumented yt-dlp options: \(undocumented)")
    }

    @Test("colour is disabled with the option yt-dlp actually has")
    func usesRealColourOption() throws {
        let arguments = args("https://youtu.be/abc")

        // `--no-color` does not exist in yt-dlp; passing it makes the tool exit before it
        // downloads anything, so every link import fails. The documented form takes a policy
        // argument. A stub cannot catch this — it ignores options it does not know.
        #expect(!arguments.contains("--no-color"))
        let index = try #require(arguments.firstIndex(of: "--color"))
        #expect(arguments[index + 1] == "never")
    }

    @Test("the output is named after the video, which becomes the recording's title")
    func outputTemplateUsesTitle() throws {
        let arguments = args("https://youtu.be/abc")
        let template = arguments[try #require(arguments.firstIndex(of: "-o")) + 1]

        #expect(template.hasSuffix("%(title)s.%(ext)s"))
        #expect(template.hasPrefix("/tmp/out/"))
        #expect(arguments.contains("--trim-filenames"))
    }
}

// MARK: - Progress parsing

@Suite("YouTubeImporter.progress")
struct YouTubeProgressTests {

    @Test("a download line yields its fraction")
    func parsesPercentage() {
        let line = "[download]  45.2% of 3.21MiB at 1.10MiB/s ETA 00:02"

        #expect(YouTubeImporter.progress(from: line) == 0.452)
    }

    @Test("the endpoints parse")
    func parsesEndpoints() {
        #expect(YouTubeImporter.progress(from: "[download]   0.0% of 1.00MiB") == 0)
        #expect(YouTubeImporter.progress(from: "[download] 100.0% of 1.00MiB") == 1)
    }

    @Test("lines that are not progress yield nothing")
    func ignoresOtherOutput() {
        for line in [
            "[youtube] abc: Downloading webpage",
            "[info] abc: Downloading 1 format(s): 140",
            "[download] Destination: /tmp/out/Talk.m4a",
            "",
        ] {
            #expect(YouTubeImporter.progress(from: line) == nil)
        }
    }

    @Test("a percentage above 100 is clamped rather than reported as over-complete")
    func clampsOutOfRange() {
        #expect(YouTubeImporter.progress(from: "[download] 120.0% of 1.00MiB") == 1)
    }
}

// MARK: - Picking the downloaded file

@Suite("YouTubeImporter.downloadedFile")
struct YouTubeOutputTests {

    @Test("the media file is chosen and partial downloads are ignored")
    func skipsPartials() throws {
        let directory = try TempDirectory()
        try directory.write("Talk.m4a", bytes: 4096)
        try directory.write("Talk.m4a.part", bytes: 8192)  // larger, but incomplete
        try directory.write("Talk.info.json", bytes: 512)

        let found = YouTubeImporter.downloadedFile(in: directory.url)

        #expect(found?.lastPathComponent == "Talk.m4a")
    }

    @Test("thumbnails and descriptions are not mistaken for the audio")
    func skipsSidecars() throws {
        let directory = try TempDirectory()
        try directory.write("Talk.webp", bytes: 90_000)
        try directory.write("Talk.description", bytes: 2048)
        try directory.write("Talk.m4a", bytes: 4096)

        #expect(YouTubeImporter.downloadedFile(in: directory.url)?.pathExtension == "m4a")
    }

    @Test("an empty directory yields nothing rather than a phantom file")
    func emptyDirectory() throws {
        let directory = try TempDirectory()

        #expect(YouTubeImporter.downloadedFile(in: directory.url) == nil)
    }
}

// MARK: - Locating the tool

@Suite("YouTubeImporter.locateTool")
struct YouTubeToolLocationTests {

    @Test("an executable at a known path is found")
    func findsExecutable() throws {
        let directory = try TempDirectory()
        let tool = try directory.writeExecutable("yt-dlp", script: "#!/bin/sh\nexit 0\n")

        #expect(YouTubeImporter.locateTool(candidates: [tool.path]) == tool)
    }

    @Test("a file that exists but is not executable is not treated as the tool")
    func ignoresNonExecutable() throws {
        let directory = try TempDirectory()
        let file = try directory.write("yt-dlp", bytes: 10)

        #expect(
            YouTubeImporter.locateTool(candidates: [file.path], homeDirectory: directory.url)
                == nil)
    }

    @Test("the first working candidate wins, so a missing path does not stop the search")
    func skipsMissingPaths() throws {
        let directory = try TempDirectory()
        let tool = try directory.writeExecutable("yt-dlp", script: "#!/bin/sh\nexit 0\n")

        let found = YouTubeImporter.locateTool(
            candidates: ["/nowhere/yt-dlp", tool.path], homeDirectory: directory.url)

        #expect(found == tool)
    }

    @Test("nothing is found when the tool is not installed anywhere searched")
    func absentTool() throws {
        let directory = try TempDirectory()

        #expect(
            YouTubeImporter.locateTool(
                candidates: ["/nowhere/yt-dlp"], homeDirectory: directory.url) == nil)
    }

    @Test("the searched paths cover the installers people actually use")
    func searchPathsCoverCommonInstalls() {
        // A Finder-launched app sees none of these on PATH, so each must be searched by name.
        #expect(YouTubeImporter.searchPaths.contains("/opt/homebrew/bin/yt-dlp"))
        #expect(YouTubeImporter.searchPaths.contains("/usr/local/bin/yt-dlp"))
    }
}

// MARK: - Driving the process

/// Runs the real download path against a stub standing in for `yt-dlp`.
///
/// The unit tests above check the pieces; this checks the part that only shows up when a
/// process actually runs — that the arguments reach the tool, that progress written to stdout
/// is parsed as it arrives, and that a non-zero exit becomes an error carrying the tool's own
/// message. Everything but the network.
@Suite("YouTubeImporter.download")
struct YouTubeDownloadTests {

    /// A stub that mimics yt-dlp: prints progress, writes a real audio file at the `-o`
    /// template, and records the URL it was given alongside it.
    private func successfulStub(in directory: TempDirectory) throws -> URL {
        let source = try directory.writeWAV("source.wav")
        return try directory.writeExecutable(
            "yt-dlp",
            script: """
                #!/bin/sh
                # Find the -o template and turn it into a concrete path.
                while [ $# -gt 0 ]; do
                  case "$1" in
                    -o) template="$2"; shift 2 ;;
                    --) shift; url="$1"; shift ;;
                    *) shift ;;
                  esac
                done
                out=$(printf '%s' "$template" | sed 's/%(title)s/Stub Talk/; s/%(ext)s/wav/')
                echo "[youtube] stub: Downloading webpage"
                echo "[download]   0.0% of 1.00MiB"
                echo "[download]  45.0% of 1.00MiB at 1.00MiB/s ETA 00:01"
                echo "[download] 100.0% of 1.00MiB"
                cp "\(source.path)" "$out"
                printf '%s' "$url" > "$(dirname "$out")/url.txt"
                exit 0
                """)
    }

    @Test("a successful run returns the file the tool wrote")
    func returnsDownloadedFile() async throws {
        let directory = try TempDirectory()
        let stub = try successfulStub(in: directory)

        let file = try await YouTubeImporter.download("https://youtu.be/abc", tool: stub)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        #expect(file.lastPathComponent == "Stub Talk.wav")
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("the video's title becomes the filename, and so the recording's title")
    func titleReachesTheFilename() async throws {
        let directory = try TempDirectory()
        let stub = try successfulStub(in: directory)

        let file = try await YouTubeImporter.download("https://youtu.be/abc", tool: stub)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        #expect(file.deletingPathExtension().lastPathComponent == "Stub Talk")
    }

    @Test("the URL reaches the tool as an argument, not through a shell")
    func urlIsPassedThrough() async throws {
        let directory = try TempDirectory()
        let stub = try successfulStub(in: directory)

        let file = try await YouTubeImporter.download("https://youtu.be/xyz123", tool: stub)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let record = file.deletingLastPathComponent().appendingPathComponent("url.txt")
        #expect(try String(contentsOf: record, encoding: .utf8) == "https://youtu.be/xyz123")
    }

    @Test("progress is reported as it arrives, ending at completion")
    func reportsProgress() async throws {
        let directory = try TempDirectory()
        let stub = try successfulStub(in: directory)

        let collected = Mutex<[Double]>([])
        let file = try await YouTubeImporter.download("https://youtu.be/abc", tool: stub) {
            fraction in
            collected.withLock { $0.append(fraction) }
        }
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let values = collected.withLock { $0 }
        #expect(values.contains(0.45))
        #expect(values.last == 1)
    }

    @Test("a failing tool surfaces its own message instead of a generic error")
    func failureCarriesStderr() async throws {
        let directory = try TempDirectory()
        let stub = try directory.writeExecutable(
            "yt-dlp",
            script: """
                #!/bin/sh
                echo "ERROR: Video unavailable" >&2
                exit 1
                """)

        do {
            _ = try await YouTubeImporter.download("https://youtu.be/abc", tool: stub)
            Issue.record("a non-zero exit should not produce a file")
        } catch let error as YouTubeImporter.DownloadError {
            #expect(error.errorDescription?.contains("Video unavailable") == true)
        }
    }

    @Test("audio macOS cannot decode is named as such, not reported as a generic failure")
    func undecodableAudioIsNamed() async throws {
        let directory = try TempDirectory()
        // Bytes that are not audio, in the container yt-dlp falls back to when the m4a stream
        // is missing. It downloads fine and then cannot be decoded — the exact silent failure
        // this error exists to explain.
        let stub = try directory.writeExecutable(
            "yt-dlp",
            script: """
                #!/bin/sh
                while [ $# -gt 0 ]; do
                  case "$1" in -o) template="$2"; shift 2 ;; *) shift ;; esac
                done
                out=$(printf '%s' "$template" | sed 's/%(title)s/Opus Talk/; s/%(ext)s/webm/')
                echo "[download] 100.0% of 1.00MiB"
                printf 'not actually audio' > "$out"
                exit 0
                """)

        do {
            _ = try await YouTubeImporter.download("https://youtu.be/abc", tool: stub)
            Issue.record("undecodable audio should not be returned as a usable file")
        } catch let error as YouTubeImporter.DownloadError {
            #expect(error == .undecodableAudio(format: "webm"))
            let message = error.errorDescription ?? ""
            #expect(message.contains("webm"))
            // The one action that fixes it has to be in the message; nobody would guess it.
            #expect(message.contains("deno"))
        }
    }

    @Test("a tool that exits cleanly without writing anything is reported, not ignored")
    func silentToolIsReported() async throws {
        let directory = try TempDirectory()
        let stub = try directory.writeExecutable("yt-dlp", script: "#!/bin/sh\nexit 0\n")

        await #expect(throws: YouTubeImporter.DownloadError.noAudioProduced) {
            try await YouTubeImporter.download("https://youtu.be/abc", tool: stub)
        }
    }
}

/// Minimal lock, so a progress callback firing on another thread can collect safely.
private final class Mutex<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

// MARK: - Failure reporting

@Suite("YouTubeImporter errors")
struct YouTubeErrorTests {

    @Test("a missing tool says how to install it")
    func toolNotFoundIsActionable() {
        let message = YouTubeImporter.DownloadError.toolNotFound.errorDescription ?? ""

        #expect(message.contains("yt-dlp"))
        #expect(message.contains("brew install"))
    }

    @Test("a download refuses an unsupported address before running anything")
    func refusesBadURLBeforeLaunching() async {
        await #expect(throws: YouTubeImporter.DownloadError.unsupportedURL("file:///etc/passwd")) {
            try await YouTubeImporter.download("file:///etc/passwd")
        }
    }

    @Test("the tool's own error text reaches the user rather than a generic failure")
    func failureCarriesToolOutput() {
        let error = YouTubeImporter.DownloadError.failed(
            exitCode: 1, message: "ERROR: Video unavailable")

        #expect(error.errorDescription?.contains("Video unavailable") == true)
    }
}
