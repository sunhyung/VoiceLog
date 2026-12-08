import CoreSpotlight
import Foundation
import UniformTypeIdentifiers
import VoiceLogCore

/// Indexes local VoiceLog recordings into macOS Spotlight (`CoreSpotlight`) so users can find
/// meetings by title, speaker, tag, AI summary, or transcript text straight from `⌘Space`.
enum SpotlightIndexer {

    static let domainIdentifier = "app.voicelog.recordings"
    private static let idPrefix = "voicelog-recording:"

    private static var isSupportedRuntime: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static func recordingID(from userActivity: NSUserActivity) -> Recording.ID? {
        guard userActivity.activityType == CSSearchableItemActionType,
            let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
            identifier.hasPrefix(idPrefix)
        else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(idPrefix.count)))
    }

    static func index(_ recordings: [Recording]) {
        guard isSupportedRuntime else { return }
        let items = recordings.map(searchableItem(for:))
        CSSearchableIndex.default().indexSearchableItems(items) { _ in }
    }

    static func remove(ids: [Recording.ID]) {
        guard isSupportedRuntime, !ids.isEmpty else { return }
        let identifiers = ids.map { "\(idPrefix)\($0.uuidString)" }
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers) { _ in }
    }

    private static func searchableItem(for recording: Recording) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = recording.title
        attributes.contentCreationDate = recording.createdAt
        attributes.contentModificationDate = recording.createdAt
        attributes.duration = NSNumber(value: recording.duration)

        var keywords: [String] = ["VoiceLog"]
        keywords.append(contentsOf: recording.tagList)
        keywords.append(contentsOf: recording.speakers.map(\.displayName))
        attributes.keywords = keywords

        var descriptionParts: [String] = []
        if let firstNote = (recording.notes ?? []).first {
            descriptionParts.append(String(firstNote.text.prefix(400)))
        }
        if recording.hasUserMemo {
            descriptionParts.append(String(recording.trimmedUserMemo.prefix(200)))
        }
        if !recording.segments.isEmpty {
            let excerpt = recording.segments
                .prefix(12)
                .map { "\(recording.displayName(forSpeakerID: $0.speakerID)): \($0.text)" }
                .joined(separator: " ")
            descriptionParts.append(String(excerpt.prefix(800)))
        }
        attributes.contentDescription = descriptionParts.joined(separator: "\n")

        return CSSearchableItem(
            uniqueIdentifier: "\(idPrefix)\(recording.id.uuidString)",
            domainIdentifier: domainIdentifier,
            attributeSet: attributes)
    }
}
