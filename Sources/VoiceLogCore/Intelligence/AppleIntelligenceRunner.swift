import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Availability of macOS's built-in Apple Intelligence on-device language model.
public enum AppleIntelligenceStatus: Equatable, Sendable {
    case available
    case deviceNotEligible
    case notEnabled
    case modelNotReady
    case unavailable(String)

    public var isAvailable: Bool { self == .available }

    public var localizedDescription: String {
        switch self {
        case .available:
            return L10n.tr("ai.appleIntelligence.status.available")
        case .deviceNotEligible:
            return L10n.tr("ai.appleIntelligence.status.deviceNotEligible")
        case .notEnabled:
            return L10n.tr("ai.appleIntelligence.status.notEnabled")
        case .modelNotReady:
            return L10n.tr("ai.appleIntelligence.status.modelNotReady")
        case .unavailable(let detail):
            return detail.isEmpty
                ? L10n.tr("ai.appleIntelligence.status.unavailable")
                : detail
        }
    }
}

/// Runs prompts locally through macOS 26's built-in `FoundationModels` framework
/// (`SystemLanguageModel`) with zero external installs, zero API keys, and zero network egress.
public struct AppleIntelligenceRunner: Sendable {

    public init() {}

    /// Current readiness of Apple Intelligence on this Mac.
    public static var availabilityStatus: AppleIntelligenceStatus {
        #if canImport(FoundationModels)
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .deviceNotEligible
            case .appleIntelligenceNotEnabled:
                return .notEnabled
            case .modelNotReady:
                return .modelNotReady
            @unknown default:
                return .unavailable("")
            }
        }
        #else
        return .unavailable("")
        #endif
    }

    public static var isAvailable: Bool {
        availabilityStatus.isAvailable
    }

    /// Computes the incremental text piece emitted between two cumulative `ResponseStream`
    /// snapshots so callers expecting token deltas (like `LLMClient.stream`) receive clean chunks.
    public static func delta(from previous: String, to current: String) -> String {
        guard current != previous else { return "" }
        if current.hasPrefix(previous) {
            return String(current.dropFirst(previous.count))
        }
        return current
    }

    /// Streams an answer from Apple's on-device `SystemLanguageModel`.
    public func stream(
        system: String,
        user: String,
        maxOutputTokens: Int? = nil
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                #if canImport(FoundationModels)
                let status = Self.availabilityStatus
                guard status.isAvailable else {
                    continuation.finish(throwing: LLMError.transport(status.localizedDescription))
                    return
                }

                do {
                    // Use permissive content transformations so meeting transcripts containing
                    // quoted speech or sensitive business terms are summarized reliably.
                    let model = SystemLanguageModel(
                        useCase: .general,
                        guardrails: .permissiveContentTransformations)
                    let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
                    let session = LanguageModelSession(
                        model: model,
                        instructions: trimmedSystem.isEmpty ? nil : trimmedSystem)

                    // Only cap response tokens explicitly when the caller wants a short answer
                    // (e.g. auto-title); passing a large cloud ceiling like 8192 would exceed
                    // the on-device 4K context window.
                    let options: GenerationOptions
                    if let maxOutputTokens, maxOutputTokens > 0, maxOutputTokens <= 1024 {
                        options = GenerationOptions(maximumResponseTokens: maxOutputTokens)
                    } else {
                        options = GenerationOptions()
                    }

                    let responseStream = session.streamResponse(to: user, options: options)
                    var previous = ""
                    for try await snapshot in responseStream {
                        try Task.checkCancellation()
                        let piece = Self.delta(from: previous, to: snapshot.content)
                        previous = snapshot.content
                        if !piece.isEmpty {
                            continuation.yield(piece)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: LLMError.transport(error.localizedDescription))
                }
                #else
                continuation.finish(
                    throwing: LLMError.transport(L10n.tr("ai.appleIntelligence.status.unavailable")))
                #endif
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
