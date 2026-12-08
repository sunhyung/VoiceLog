import Foundation

/// A local auto-classification rule evaluated whenever a recording finishes transcribing
/// (or when applied retroactively to existing meetings).
public struct AutoClassificationRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    /// Case-insensitive substring matched against `recording.title` (optional if `attendeeContains` is set).
    public var titleContains: String
    /// Case-insensitive substring matched against any speaker or Calendar attendee name.
    public var attendeeContains: String
    /// Tags to add automatically when the rule matches.
    public var tagsToAdd: [String]
    /// Whether to pin matching recordings to the top of the sidebar.
    public var pinRecording: Bool
    /// Optional built-in or custom AI prompt ID to run for auto-summary when this rule matches.
    public var summaryPromptID: UUID?

    public init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        titleContains: String = "",
        attendeeContains: String = "",
        tagsToAdd: [String] = [],
        pinRecording: Bool = false,
        summaryPromptID: UUID? = nil
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isEnabled = isEnabled
        self.titleContains = titleContains.trimmingCharacters(in: .whitespacesAndNewlines)
        self.attendeeContains = attendeeContains.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tagsToAdd = tagsToAdd.compactMap(Recording.normalizedTag)
        self.pinRecording = pinRecording
        self.summaryPromptID = summaryPromptID
    }

    public var isValid: Bool {
        (!titleContains.isEmpty || !attendeeContains.isEmpty)
            && (!tagsToAdd.isEmpty || pinRecording || summaryPromptID != nil)
    }

    public func matches(_ recording: Recording) -> Bool {
        guard isEnabled, isValid else { return false }

        if !titleContains.isEmpty {
            guard recording.title.localizedCaseInsensitiveContains(titleContains) else {
                return false
            }
        }

        if !attendeeContains.isEmpty {
            let names =
                recording.speakers.map(\.displayName) + (recording.suggestedSpeakers ?? [])
            let matchedAttendee = names.contains {
                $0.localizedCaseInsensitiveContains(attendeeContains)
            }
            guard matchedAttendee else { return false }
        }

        return true
    }
}

/// Evaluates ``AutoClassificationRule``s against recordings deterministically on device.
public enum AutoRuleEngine {

    public struct ApplicationResult: Equatable, Sendable {
        public let recording: Recording
        public let matchedRuleNames: [String]
        public let suggestedPromptID: UUID?
    }

    public static func apply(
        rules: [AutoClassificationRule],
        to recording: Recording
    ) -> ApplicationResult {
        var updated = recording
        var matchedNames: [String] = []
        var promptID: UUID?

        for rule in rules where rule.matches(recording) {
            matchedNames.append(rule.name.isEmpty ? rule.titleContains : rule.name)
            for tag in rule.tagsToAdd {
                updated = updated.addingTag(tag)
            }
            if rule.pinRecording && !updated.pinned {
                updated = updated.togglingPinned()
            }
            if promptID == nil, let rulePrompt = rule.summaryPromptID {
                promptID = rulePrompt
            }
        }

        return ApplicationResult(
            recording: updated,
            matchedRuleNames: matchedNames,
            suggestedPromptID: promptID)
    }
}
