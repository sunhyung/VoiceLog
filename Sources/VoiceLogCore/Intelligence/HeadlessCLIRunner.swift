import Foundation

/// Runs a headless coding-assistant CLI (`claude -p`) as a summarisation backend.
///
/// For people who already pay for Claude through a subscription or a managed API key: the
/// CLI reuses that login, so meeting summaries cost no extra key and no new account. The
/// transcript is still sent off this machine — to Anthropic, through the CLI — which is why
/// this is a cloud provider in `LLMProvider`, not a local one.
///
/// Three choices shape this runner:
///
/// - The prompt travels on **stdin**, not argv. An hour-long meeting is ~100KB of text and
///   argv has a ceiling; a pipe does not.
/// - **Tools are off** (`--tools ""`). The model is here to read and write prose, and a
///   stray file or shell action triggered by meeting text would be a bad surprise.
/// - It runs in a **neutral working directory**. `claude` discovers `CLAUDE.md` upward from
///   wherever it starts; summarising a meeting must not inherit some repo's instructions.
public struct HeadlessCLIRunner: Sendable {

    public init() {}

    // MARK: - Locating the command

    /// Absolute path of `command`, or `nil` when it cannot be found.
    ///
    /// GUI apps launched from Finder do not inherit the user's shell PATH (`~/.local/bin` is
    /// a common casualty), so a bare `command -v` is not enough. This checks the login-shell
    /// PATH first and then the places Homebrew and installers favour.
    public func resolve(_ command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("/") {
            return FileManager.default.isExecutableFile(atPath: trimmed) ? trimmed : nil
        }
        for directory in searchDirectories {
            let candidate = (directory as NSString).appendingPathComponent(trimmed)
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private var searchDirectories: [String] {
        var directories = loginShellPATH()
        directories += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        directories += [home + "/.local/bin", home + "/bin"]
        var seen = Set<String>()
        return directories.filter { seen.insert($0).inserted }
    }

    private func loginShellPATH() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-c", "print -r -- $PATH"]
        let pipe = Pipe()
        process.standardOutput = pipe
        if let null = FileHandle(forWritingAtPath: "/dev/null") {
            process.standardError = null
        }
        guard (try? process.run()) != nil else { return [] }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        let output = String(
            data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":").map(String.init).filter { !$0.isEmpty }
    }

    // MARK: - Arguments

    /// The argv for one summarisation, sans executable. Separated so it can be checked
    /// without spawning anything.
    public static func arguments(system: String, user _: String, model: String) -> [String] {
        var args = ["-p", "--output-format", "text", "--tools", ""]
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            args += ["--model", trimmedModel]
        }
        // The user text arrives on stdin (see `run`); only the short system prompt rides argv.
        args += ["--system-prompt", system]
        return args
    }

    // MARK: - Running

    /// Streams the CLI's stdout line by line, so a slow answer looks alive the same way an
    /// HTTP stream does. Stderr is collected, not streamed: on failure its tail becomes the
    /// error the user sees.
    public func run(
        command: String,
        system: String,
        user: String,
        model: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let executable = resolve(command) else {
                        throw LLMError.transport(
                            "'\(command)'을(를) 찾을 수 없습니다. Claude Code가 설치되어 있는지 "
                                + "확인하세요: npm install -g @anthropic-ai/claude-code")
                    }
                    for try await line in lines(
                        executable: executable,
                        arguments: Self.arguments(system: system, user: user, model: model),
                        stdin: user)
                    {
                        continuation.yield(line + "\n")
                    }
                    continuation.finish()
                } catch let error as LLMError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: LLMError.transport(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func lines(executable: String, arguments: [String], stdin input: String)
        -> AsyncThrowingStream<String, Error>
    {
        AsyncThrowingStream { continuation in
            let box = ProcessBox()
            let task = Task {
                do {
                    let process = box.process
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    // A neutral cwd: no CLAUDE.md, no repo context leaking into a summary.
                    process.currentDirectoryURL = FileManager.default.temporaryDirectory

                    let stdout = Pipe()
                    let stderr = Pipe()
                    let stdinPipe = Pipe()
                    process.standardOutput = stdout
                    process.standardError = stderr
                    process.standardInput = stdinPipe

                    try process.run()

                    // Feeding stdin concurrently: a long transcript exceeds the pipe buffer,
                    // and waiting for the write before reading stdout would deadlock.
                    async let feed: Void = {
                        if let data = input.data(using: .utf8) {
                            try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
                        }
                        try? stdinPipe.fileHandleForWriting.close()
                    }()

                    var stderrText = ""
                    // Collected as a return value rather than a shared var: the drain runs
                    // concurrently with the stdout loop, and Swift 6 forbids the sharing.
                    async let errorText: String = {
                        var text = ""
                        for try await line in stderr.fileHandleForReading.bytes.lines {
                            text += line + "\n"
                            if text.count > 4000 {
                                text = String(text.suffix(4000))
                            }
                        }
                        return text
                    }()

                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        try Task.checkCancellation()
                        continuation.yield(line)
                    }
                    try await feed
                    stderrText = try await errorText
                    process.waitUntilExit()
                    // A terminate() from cancellation lands here with a failure status;
                    // report it as a cancel, not a crash.
                    if Task.isCancelled {
                        box.process.terminate()
                        continuation.finish()
                        return
                    }

                    guard process.terminationStatus == 0 else {
                        let detail = stderrText.trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        throw LLMError.transport(
                            detail.isEmpty
                                ? "claude CLI가 실패했습니다 (종료 코드 \(process.terminationStatus))."
                                : "claude CLI가 실패했습니다: \(detail.prefix(500))")
                    }
                    continuation.finish()
                } catch let error as LLMError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    box.process.terminate()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: LLMError.transport(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                box.process.terminate()
            }
        }
    }
}

/// `Process` is not `Sendable`; this box confines it to the task that owns it while letting
/// cancellation handlers reach `terminate()`.
private final class ProcessBox: @unchecked Sendable {
    let process = Process()
}
