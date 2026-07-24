import Foundation
import OSLog

/// Fetches the audio of an online video so it can go through the normal import pipeline.
///
/// Delegates to `yt-dlp`, which the user installs themselves. Bundling it was the alternative
/// and a worse one: it is a Python program that needs updating every time a site changes its
/// player, and a copy frozen inside this app would break silently and stay broken.
public enum YouTubeImporter {

    public enum DownloadError: LocalizedError, Equatable {
        case toolNotFound
        case unsupportedURL(String)
        case failed(exitCode: Int32, message: String)
        case noAudioProduced
        /// Audio arrived, but in a container this Mac cannot decode.
        case undecodableAudio(format: String)

        public var errorDescription: String? {
            switch self {
            case .toolNotFound:
                return """
                    yt-dlp을 찾을 수 없습니다. 터미널에서 `brew install yt-dlp`로 설치한 뒤 \
                    다시 시도하세요.
                    """
            case .unsupportedURL(let url):
                return "가져올 수 없는 주소입니다: \(url)"
            case .failed(let code, let message):
                let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty
                    ? "다운로드에 실패했습니다 (코드 \(code))."
                    : "다운로드에 실패했습니다: \(detail.suffix(300))"
            case .noAudioProduced:
                return "다운로드는 끝났지만 오디오 파일을 찾지 못했습니다."
            case .undecodableAudio(let format):
                // Naming the cause matters: without it this is just "import failed", and the
                // one thing that fixes it is not something anyone would guess.
                return """
                    받은 오디오 형식(.\(format))을 macOS가 디코딩하지 못합니다. \
                    yt-dlp이 m4a를 받지 못하면 이런 형식으로 떨어지는데, JavaScript 런타임이 \
                    없을 때 자주 발생합니다. `brew install deno` 후 다시 시도해 보세요.
                    """
            }
        }
    }

    private static let log = Logger(subsystem: "app.voicelog", category: "YouTubeImporter")

    // MARK: - Locating the tool

    /// Where `yt-dlp` usually lives.
    ///
    /// Searched explicitly because an app launched from the Finder inherits a bare `PATH`
    /// (`/usr/bin:/bin:/usr/sbin:/sbin`) containing none of the places Homebrew or pip install
    /// to. Relying on `PATH` would make the feature work from a terminal launch and
    /// mysteriously fail from the Dock.
    public static let searchPaths = [
        "/opt/homebrew/bin/yt-dlp",  // Homebrew on Apple silicon
        "/usr/local/bin/yt-dlp",  // Homebrew on Intel, and manual installs
        "/opt/local/bin/yt-dlp",  // MacPorts
        "/usr/bin/yt-dlp",
    ]

    /// The first executable among `candidates`, then `~/.local/bin`, or `nil`.
    public static func locateTool(
        candidates: [String] = searchPaths,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL? {
        let userLocal = homeDirectory.appendingPathComponent(".local/bin/yt-dlp").path
        for path in candidates + [userLocal] where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public static var isAvailable: Bool { locateTool() != nil }

    // MARK: - Input validation

    /// Whether this is an address worth handing to the downloader.
    ///
    /// Only `http` and `https`. `file:` would turn a paste into a local-file read, and the
    /// custom schemes a browser might hand over are not things yt-dlp can fetch anyway.
    public static func isSupportedURL(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            return false
        }
        guard scheme == "http" || scheme == "https" else { return false }
        return url.host?.isEmpty == false
    }

    // MARK: - Arguments

    /// The exact argument vector, with no shell involved.
    ///
    /// Three details are load-bearing. `--` ends option parsing, so a URL beginning with a dash
    /// is treated as an address rather than as a flag someone else chose for us. The format
    /// preference asks for m4a first: YouTube's best audio is usually Opus in a WebM container,
    /// which AVFoundation cannot decode — taking it would produce a file that downloads fine and
    /// then fails to import for no visible reason. And the output is named after the video, so
    /// the recording lands in the library called what the video is called; the importer already
    /// titles recordings from their filename, so no metadata round trip is needed.
    public static func arguments(for url: String, outputDirectory: URL) -> [String] {
        [
            "--no-playlist",  // a link from a playlist page should fetch one video, not fifty
            "--no-continue",  // the directory is fresh; a stale partial could only confuse
            "--newline",  // one progress line per update, instead of carriage returns
            // `--color never`, not `--no-color`: the latter is not an option yt-dlp has, and an
            // unrecognised option makes it exit immediately — every link import would have
            // failed. Colour matters because progress lines are matched by their `[download]`
            // prefix, which an ANSI escape sequence would sit in front of.
            "--color", "never",
            // Some titles are essay-length; a filename that long is rejected by the file system.
            "--trim-filenames", "120",
            "-f", "bestaudio[ext=m4a]/bestaudio[ext=mp4]/bestaudio/best",
            "-o", outputDirectory.appendingPathComponent("%(title)s.%(ext)s").path,
            "--", url,
        ]
    }

    // MARK: - Progress

    /// Extracts the fraction from a yt-dlp progress line, or `nil` if it is not one.
    ///
    /// Lines look like `[download]  45.2% of 3.21MiB at 1.10MiB/s ETA 00:02`.
    public static func progress(from line: String) -> Double? {
        guard line.hasPrefix("[download]") else { return nil }
        guard let percentRange = line.range(of: "%") else { return nil }

        let beforePercent = line[line.startIndex..<percentRange.lowerBound]
        let digits = beforePercent.reversed().prefix { $0.isNumber || $0 == "." }
        guard let value = Double(String(digits.reversed())) else { return nil }
        return min(1, max(0, value / 100))
    }

    /// The media file yt-dlp left behind.
    ///
    /// Partial and metadata files are skipped rather than picked up: importing a `.part` would
    /// look exactly like a video that cuts off halfway.
    public static func downloadedFile(
        in directory: URL, fileManager: FileManager = .default
    ) -> URL? {
        let skipped: Set<String> = ["part", "ytdl", "json", "description", "txt", "webp", "jpg"]
        let entries =
            (try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles])) ?? []

        return
            entries
            .filter { !skipped.contains($0.pathExtension.lowercased()) }
            .max { left, right in
                let leftSize = (try? left.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let rightSize = (try? right.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return leftSize < rightSize
            }
    }

    // MARK: - Running

    /// Downloads the audio for `url` into a fresh temporary directory and returns the file.
    ///
    /// The caller owns the returned file's directory and should delete it once the audio has
    /// been converted into the library.
    ///
    /// - Parameter tool: Where the downloader lives. `nil` searches the usual places; passing a
    ///   path lets a user point at an install this does not know about — and lets the process
    ///   handling here be exercised without a network.
    public static func download(
        _ url: String,
        tool toolOverride: URL? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        guard isSupportedURL(url) else { throw DownloadError.unsupportedURL(url) }
        guard let tool = toolOverride ?? locateTool() else { throw DownloadError.toolNotFound }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceLogDownload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = tool
        process.arguments = arguments(for: url, outputDirectory: directory)
        // A bare environment: the tool needs no inherited state, and not passing one avoids
        // handing a subprocess whatever happens to be in this app's environment.
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "en_US.UTF-8"]

        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        try process.run()

        // Progress arrives on stdout as it downloads; stderr is collected for the error message.
        let progressTask = Task.detached {
            for try await line in output.fileHandleForReading.bytes.lines {
                if let fraction = progress(from: line) { onProgress?(fraction) }
            }
        }
        let errorTask = Task.detached { () -> String in
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self)
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                process.terminationHandler = { _ in continuation.resume() }
            }
        } onCancel: {
            process.terminate()
        }

        // Drain rather than cancel. Termination and the reader are concurrent, so cancelling
        // here throws away whatever is still buffered — on a fast download that is every
        // progress line, and the UI sits at zero until the file simply appears. Waiting is
        // bounded: the pipe reaches EOF the moment the process exits.
        try? await progressTask.value
        let errorText = await errorTask.value

        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: directory)
            log.error("yt-dlp exited \(process.terminationStatus): \(errorText)")
            throw DownloadError.failed(exitCode: process.terminationStatus, message: errorText)
        }
        guard let file = downloadedFile(in: directory) else {
            try? FileManager.default.removeItem(at: directory)
            throw DownloadError.noAudioProduced
        }

        // Checked here rather than left to the importer. The format request asks for m4a first
        // precisely because AVFoundation can read it, but yt-dlp falls back to whatever the
        // site offers — and on YouTube without a JavaScript runtime installed, the m4a stream
        // is among the formats that go missing. The fallback is usually Opus in WebM, which
        // downloads perfectly and then cannot be decoded. Catching it here is the difference
        // between a message naming the cause and a bare "import failed".
        guard await MediaImporter.canImport(file) else {
            let format = file.pathExtension.lowercased()
            try? FileManager.default.removeItem(at: directory)
            log.error("Downloaded audio is not decodable: .\(format)")
            throw DownloadError.undecodableAudio(format: format)
        }
        return file
    }
}
