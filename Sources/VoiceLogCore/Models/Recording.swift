import Foundation

/// A user-dropped timestamp bookmark marking an important moment during recording or playback.
public struct RecordingBookmark: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var time: TimeInterval
    public var note: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        time: TimeInterval,
        note: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.time = max(0, time)
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.note = trimmed.isEmpty ? nil : trimmed
        self.createdAt = createdAt
    }
}

/// An AI-generated topic chapter marking a major section boundary in a recording.
public struct RecordingChapter: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var startTime: TimeInterval
    public var title: String

    public init(id: UUID = UUID(), startTime: TimeInterval, title: String) {
        self.id = id
        self.startTime = max(0, startTime)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A trackable follow-up task extracted from or added to a meeting recording.
public struct ActionItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var text: String
    public var owner: String?
    public var dueDateText: String?
    public var isCompleted: Bool
    public var sentToReminders: Bool?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        text: String,
        owner: String? = nil,
        dueDateText: String? = nil,
        isCompleted: Bool = false,
        sentToReminders: Bool? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOwner = owner?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.owner = cleanOwner.isEmpty ? nil : cleanOwner
        let cleanDue = dueDateText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.dueDateText = cleanDue.isEmpty ? nil : cleanDue
        self.isCompleted = isCompleted
        self.sentToReminders = sentToReminders
        self.createdAt = createdAt
    }

    public var isSentToReminders: Bool { sentToReminders == true }
}

/// One recorded meeting: its audio tracks, its transcript, and who was in it.
///
/// Track files are stored as *filenames* rather than absolute URLs so a recording folder
/// stays valid when it is moved, backed up, or restored under a different home directory.
public struct Recording: Identifiable, Codable, Hashable, Sendable {

    public var id: UUID
    public var title: String
    public var createdAt: Date
    /// Length of the recording in seconds.
    public var duration: TimeInterval
    /// BCP-47 identifier of the language the transcript was produced in, e.g. `"ko-KR"`.
    public var localeIdentifier: String
    /// Which recognizer produced `segments`. Optional so recordings written before the engine
    /// became selectable still decode; `nil` means "unknown, predates the setting".
    public var transcriptionEngine: TranscriptionEngine?
    /// Original name of the file this was imported from, or `nil` when it was recorded here.
    ///
    /// An imported podcast or interview lands in the same library as a recorded meeting, and
    /// the list would be unreadable if there were no way to tell them apart.
    public var importedFilename: String?
    public var microphoneTrackFilename: String?
    public var systemTrackFilename: String?
    public var speakers: [Speaker]
    public var segments: [TranscriptSegment]
    /// Summaries and answers a language model produced for this recording.
    ///
    /// Optional so recordings written before the feature existed still decode; `nil` and `[]`
    /// mean the same thing here.
    public var notes: [IntelligenceNote]?
    /// Translations of this transcript, one per target language.
    ///
    /// Kept beside the original rather than replacing it: the transcript is the record of what
    /// was said, and a translation is an interpretation of it. Losing the source to a
    /// translation would make a mistranslation permanent and uncheckable.
    public var translations: [TranslatedTranscript]?
    /// Why `segments` is empty, when it is.
    ///
    /// Stored rather than worked out on demand, because the answer depends on the audio and the
    /// engine as they were at the time: the track files can be gone, and the engine setting can
    /// have been changed since. Recomputing later would give a confident explanation of a run
    /// that never happened.
    public var emptyTranscriptReason: EmptyTranscriptReason?
    /// Why the speaker labels may be wrong, when they may be.
    ///
    /// Stored for the same reason as `emptyTranscriptReason`: the answer depends on what
    /// happened during that run, and the run cannot be reconstructed from what is kept on disk.
    public var speakerSeparationNote: SpeakerSeparationNote?
    /// Whether the user pinned this recording to the top of the library.
    ///
    /// Optional so recordings written before pinning existed still decode cleanly.
    public var isPinned: Bool?
    /// User-assigned organization tags (stored without a leading `#`).
    ///
    /// Optional so recordings written before tagging existed still decode cleanly.
    public var tags: [String]?
    /// Attendee names captured from the active macOS Calendar event when recording started,
    /// offered as one-click rename suggestions in the speaker manager.
    public var suggestedSpeakers: [String]?
    /// Free-form personal notes jotted down during or after the meeting (Granola-style
    /// scratchpad), used as the primary outline when expanding notes with AI.
    public var userMemo: String?
    /// Timestamp bookmarks dropped during live recording (`⌘M`) or playback review.
    public var bookmarks: [RecordingBookmark]?
    /// AI-generated clickable topic chapters for fast navigation through long meetings.
    public var chapters: [RecordingChapter]?
    /// Trackable follow-up action items (extracted from AI notes or added manually).
    public var actionItems: [ActionItem]?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        duration: TimeInterval = 0,
        localeIdentifier: String,
        transcriptionEngine: TranscriptionEngine? = nil,
        importedFilename: String? = nil,
        microphoneTrackFilename: String? = nil,
        systemTrackFilename: String? = nil,
        speakers: [Speaker] = [],
        segments: [TranscriptSegment] = [],
        notes: [IntelligenceNote]? = nil,
        translations: [TranslatedTranscript]? = nil,
        emptyTranscriptReason: EmptyTranscriptReason? = nil,
        speakerSeparationNote: SpeakerSeparationNote? = nil,
        isPinned: Bool? = nil,
        tags: [String]? = nil,
        suggestedSpeakers: [String]? = nil,
        userMemo: String? = nil,
        bookmarks: [RecordingBookmark]? = nil,
        chapters: [RecordingChapter]? = nil,
        actionItems: [ActionItem]? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.localeIdentifier = localeIdentifier
        self.transcriptionEngine = transcriptionEngine
        self.importedFilename = importedFilename
        self.microphoneTrackFilename = microphoneTrackFilename
        self.systemTrackFilename = systemTrackFilename
        self.speakers = speakers
        self.segments = segments
        self.notes = notes
        self.translations = translations
        self.emptyTranscriptReason = emptyTranscriptReason
        self.speakerSeparationNote = speakerSeparationNote
        self.isPinned = isPinned
        self.tags = tags
        self.suggestedSpeakers = suggestedSpeakers
        self.userMemo = userMemo
        self.bookmarks = bookmarks
        self.chapters = chapters
        self.actionItems = actionItems
    }

    /// Convenience accessor treating `nil` as `false`.
    public var pinned: Bool { isPinned == true }

    /// Convenience accessor treating `nil` as `[]`.
    public var tagList: [String] { tags ?? [] }

    /// Bookmarks ordered chronologically.
    public var bookmarkList: [RecordingBookmark] {
        (bookmarks ?? []).sorted { $0.time < $1.time }
    }

    /// Returns a copy with a new timestamp bookmark inserted chronologically.
    public func addingBookmark(at time: TimeInterval, note: String? = nil) -> Recording {
        var copy = self
        var list = copy.bookmarks ?? []
        list.append(RecordingBookmark(time: time, note: note))
        list.sort { $0.time < $1.time }
        copy.bookmarks = list
        return copy
    }

    /// Updates a bookmark's optional label.
    public func updatingBookmark(withID id: UUID, note: String?) -> Recording {
        guard var list = bookmarks, let idx = list.firstIndex(where: { $0.id == id }) else {
            return self
        }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        list[idx].note = trimmed.isEmpty ? nil : trimmed
        var copy = self
        copy.bookmarks = list
        return copy
    }

    /// Removes a bookmark by ID, normalizing an empty list to `nil`.
    public func deletingBookmark(withID id: UUID) -> Recording {
        guard var list = bookmarks else { return self }
        list.removeAll { $0.id == id }
        var copy = self
        copy.bookmarks = list.isEmpty ? nil : list
        return copy
    }

    /// Topic chapters ordered chronologically.
    public var chapterList: [RecordingChapter] {
        (chapters ?? []).sorted { $0.startTime < $1.startTime }
    }

    /// Replaces the recording's AI-generated topic chapters.
    public func updatingChapters(_ newChapters: [RecordingChapter]) -> Recording {
        let sorted = newChapters.sorted { $0.startTime < $1.startTime }
        var copy = self
        copy.chapters = sorted.isEmpty ? nil : sorted
        return copy
    }

    /// Action items tracked for this recording.
    public var actionItemList: [ActionItem] { actionItems ?? [] }

    public func addingActionItem(
        text: String,
        owner: String? = nil,
        dueDateText: String? = nil
    ) -> Recording {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        var copy = self
        var list = copy.actionItems ?? []
        list.append(ActionItem(text: trimmed, owner: owner, dueDateText: dueDateText))
        copy.actionItems = list
        return copy
    }

    public func mergingActionItems(_ incoming: [ActionItem]) -> Recording {
        guard !incoming.isEmpty else { return self }
        var copy = self
        var list = copy.actionItems ?? []
        var existing = Set(list.map { $0.text.lowercased() })
        for item in incoming where !item.text.isEmpty {
            let key = item.text.lowercased()
            if existing.insert(key).inserted {
                list.append(item)
            }
        }
        copy.actionItems = list.isEmpty ? nil : list
        return copy
    }

    public func togglingActionItem(withID id: UUID) -> Recording {
        guard var list = actionItems, let idx = list.firstIndex(where: { $0.id == id }) else {
            return self
        }
        list[idx].isCompleted.toggle()
        var copy = self
        copy.actionItems = list
        return copy
    }

    public func markingActionItemSentToReminders(withID id: UUID) -> Recording {
        guard var list = actionItems, let idx = list.firstIndex(where: { $0.id == id }) else {
            return self
        }
        list[idx].sentToReminders = true
        var copy = self
        copy.actionItems = list
        return copy
    }

    public func deletingActionItem(withID id: UUID) -> Recording {
        guard var list = actionItems else { return self }
        list.removeAll { $0.id == id }
        var copy = self
        copy.actionItems = list.isEmpty ? nil : list
        return copy
    }

    /// Trimmed personal scratchpad memo text, or empty when unset.
    public var trimmedUserMemo: String {
        (userMemo ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasUserMemo: Bool { !trimmedUserMemo.isEmpty }

    /// Returns a copy with `userMemo` updated (`nil` when blank/whitespace-only).
    public func updatingUserMemo(_ text: String) -> Recording {
        let normalized: String? =
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        guard normalized != userMemo else { return self }
        var copy = self
        copy.userMemo = normalized
        return copy
    }

    public var locale: Locale { Locale(identifier: localeIdentifier) }

    public func speaker(withID id: String) -> Speaker? {
        speakers.first { $0.id == id }
    }

    /// Display name for `id`, falling back to the raw identifier for segments whose speaker
    /// is missing from the roster (possible if a transcript is edited by hand).
    public func displayName(forSpeakerID id: String) -> String {
        speaker(withID: id)?.displayName ?? id
    }

    /// A copy with one speaker renamed.
    ///
    /// In-person recordings cannot tell which cluster is the person holding the Mac, so the
    /// transcript starts with everyone labelled "참석자 N" and the user corrects it here —
    /// typically by renaming one of them to "나". Only `displayName` changes; segments keep
    /// referring to the speaker by `id`, so nothing else has to be rewritten.
    ///
    /// A blank or whitespace-only name is ignored rather than persisted, since an unnamed
    /// speaker would leave the transcript unreadable.
    public func renamingSpeaker(withID id: String, to newName: String) -> Recording {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }

        var copy = self
        copy.speakers = speakers.map { speaker in
            guard speaker.id == id else { return speaker }
            var renamed = speaker
            renamed.displayName = trimmed
            return renamed
        }
        return copy
    }

    /// A copy with one segment's text replaced.
    ///
    /// No recognizer is perfect, and a transcript people rely on has to be correctable. Only
    /// the text changes: the time range and speaker stay put, so playback still jumps to the
    /// right moment and attribution survives the edit.
    ///
    /// A blank replacement is ignored. Deleting a segment is a different operation with
    /// different consequences, and it should not be reachable by accidentally clearing a field.
    /// A copy with one segment attributed to a different speaker.
    ///
    /// Diarization decides who spoke from the sound alone, and where it decides wrong there is
    /// no arguing with it — a stretch given to the wrong person can only be given back by hand.
    ///
    /// How much of that is needed was measured rather than guessed. On a real 63.7-minute
    /// seven-speaker meeting about thirty speaker changes an hour land in the middle of a
    /// sentence, and the number holds for every diarization setting tried and for the pending
    /// upstream rewrite — ``DiarizationEngine`` carries the table. So this is not a convenience
    /// for the fussy; it is the only thing that fixes those thirty.
    /// Speakers left with nothing to say are dropped, since a legend listing someone who now
    /// says nothing claims a participant the transcript does not have.
    public func assigningSpeaker(withID speakerID: String, toSegmentWithID segmentID: UUID)
        -> Recording
    {
        guard speakers.contains(where: { $0.id == speakerID }),
            segments.contains(where: { $0.id == segmentID })
        else { return self }

        var copy = self
        copy.segments = segments.map { segment in
            guard segment.id == segmentID else { return segment }
            var moved = segment
            moved.speakerID = speakerID
            return moved
        }
        return copy.droppingSilentSpeakers()
    }

    /// A copy with one segment attributed to a newly created speaker.
    ///
    /// The participant the diarizer never separated out has no entry to be moved to, so naming
    /// them and moving the line are one action — two would leave a speaker that, for a moment,
    /// belongs to nobody.
    public func assigningNewSpeaker(named name: String, toSegmentWithID segmentID: UUID)
        -> Recording
    {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let segment = segments.first(where: { $0.id == segmentID })
        else { return self }

        // Identifiers from the diarizer look like `room-1` and `system-2`; this prefix keeps a
        // hand-made speaker from ever colliding with one invented by a later re-run.
        let speaker = Speaker(
            id: "manual-\(UUID().uuidString)",
            displayName: trimmed,
            track: segment.track,
            colorIndex: (speakers.map(\.colorIndex).max() ?? -1) + 1)

        var copy = self
        copy.speakers.append(speaker)
        return copy.assigningSpeaker(withID: speaker.id, toSegmentWithID: segmentID)
    }

    private func droppingSilentSpeakers() -> Recording {
        let spoken = Set(segments.map(\.speakerID))
        var copy = self
        copy.speakers = speakers.filter { spoken.contains($0.id) }
        return copy
    }

    /// A copy with one speaker folded into another.
    ///
    /// Diarization splits one person in two more readily than it merges two into one, and it
    /// offers no way back: telling it how many people were in the room forces exactly that
    /// many, so a quiet participant and an over-split talker pull the same knob in opposite
    /// directions. This is the way back — the segments move to the speaker being kept and the
    /// phantom disappears.
    ///
    /// The kept speaker's name and colour are the ones that survive. They are what the user has
    /// been reading down the page, and adopting the discarded speaker's identity instead would
    /// undo the naming already done.
    public func mergingSpeaker(withID id: String, into targetID: String) -> Recording {
        guard id != targetID,
            let source = speakers.first(where: { $0.id == id }),
            let target = speakers.first(where: { $0.id == targetID })
        else { return self }

        // Combine speaker embeddings weighted by spoken duration so merging an over-split
        // speaker produces a cleaner voiceprint before the user enrolls it.
        let mergedEmbedding: [Float]?
        switch (target.embedding, source.embedding) {
        case (let targetEmb?, let sourceEmb?):
            let targetDur = Float(
                max(
                    1.0,
                    segments.filter { $0.speakerID == targetID }.reduce(0) {
                        $0 + $1.range.duration
                    }))
            let sourceDur = Float(
                max(
                    1.0,
                    segments.filter { $0.speakerID == id }.reduce(0) {
                        $0 + $1.range.duration
                    }))
            mergedEmbedding =
                VoiceprintMath.merge(
                    existing: targetEmb, weight: targetDur,
                    incoming: sourceEmb, incomingWeight: sourceDur) ?? targetEmb
        case (let targetEmb?, nil):
            mergedEmbedding = targetEmb
        case (nil, let sourceEmb?):
            mergedEmbedding = sourceEmb
        case (nil, nil):
            mergedEmbedding = nil
        }

        var copy = self
        copy.speakers = speakers.compactMap { speaker in
            if speaker.id == id { return nil }
            if speaker.id == targetID {
                var updated = speaker
                updated.embedding = mergedEmbedding
                return updated
            }
            return speaker
        }
        copy.segments = segments.map { segment in
            guard segment.speakerID == id else { return segment }
            var moved = segment
            moved.speakerID = targetID
            return moved
        }
        return copy
    }

    /// Stores a normalized voiceprint embedding on one speaker (e.g. after on-demand extraction
    /// from an older recording's audio track).
    public func updatingSpeakerEmbedding(withID id: String, embedding: [Float]) -> Recording {
        guard let normalized = VoiceprintMath.normalize(embedding),
            speakers.contains(where: { $0.id == id })
        else { return self }
        var copy = self
        copy.speakers = speakers.map { speaker in
            guard speaker.id == id else { return speaker }
            var updated = speaker
            updated.embedding = normalized
            return updated
        }
        return copy
    }

    /// Renames any speakers whose embeddings match `library` above `threshold`.
    public func applyingVoiceprints(
        _ library: VoiceprintLibrary,
        threshold: Float = VoiceprintLibrary.defaultSimilarityThreshold
    ) -> (recording: Recording, matchedCount: Int) {
        let matches = library.match(speakers: speakers, threshold: threshold)
        guard !matches.isEmpty else { return (self, 0) }
        var copy = self
        var changed = 0
        copy.speakers = speakers.map { speaker in
            guard let matched = matches[speaker.id] else { return speaker }
            var updated = speaker
            if updated.displayName != matched.profileName {
                updated.displayName = matched.profileName
                changed += 1
            }
            return updated
        }
        return (copy, changed)
    }

    public func updatingSegment(withID id: UUID, text newText: String) -> Recording {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }

        var copy = self
        copy.segments = segments.map { segment in
            guard segment.id == id else { return segment }
            var edited = segment
            edited.text = trimmed
            return edited
        }
        return copy
    }

    /// A copy with one segment split into two at a specific timestamp.
    ///
    /// Useful when the recognizer lumped two distinct thoughts together or when a speaker change
    /// occurred mid-segment. The split time must fall strictly within the segment's duration.
    public func splittingSegment(
        withID id: UUID,
        atTime splitTime: TimeInterval,
        prefixText: String,
        suffixText: String
    ) -> Recording {
        let prefixTrimmed = prefixText.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixTrimmed = suffixText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefixTrimmed.isEmpty, !suffixTrimmed.isEmpty,
            let index = segments.firstIndex(where: { $0.id == id })
        else { return self }

        let original = segments[index]
        guard splitTime > original.range.start, splitTime < original.range.end else {
            return self
        }

        let first = TranscriptSegment(
            id: UUID(),
            track: original.track,
            speakerID: original.speakerID,
            range: TimeRange(start: original.range.start, end: splitTime),
            text: prefixTrimmed,
            isFinal: original.isFinal)

        let second = TranscriptSegment(
            id: UUID(),
            track: original.track,
            speakerID: original.speakerID,
            range: TimeRange(start: splitTime, end: original.range.end),
            text: suffixTrimmed,
            isFinal: original.isFinal)

        var copy = self
        copy.segments.remove(at: index)
        copy.segments.insert(contentsOf: [first, second], at: index)

        if let existingTranslations = copy.translations {
            let oldKey = original.id.uuidString
            let firstKey = first.id.uuidString
            let secondKey = second.id.uuidString
            let totalChars = max(1, prefixTrimmed.count + suffixTrimmed.count)
            let ratio = Double(prefixTrimmed.count) / Double(totalChars)

            copy.translations = existingTranslations.map { translation in
                var updated = translation
                guard let translatedText = updated.texts.removeValue(forKey: oldKey) else {
                    return updated
                }
                let (t1, t2) = Self.splitTranslatedText(translatedText, ratio: ratio)
                if !t1.isEmpty { updated.texts[firstKey] = t1 }
                if !t2.isEmpty { updated.texts[secondKey] = t2 }
                return updated
            }
        }

        return copy
    }

    /// Splits a translated sentence proportionally near `ratio` along a whitespace or punctuation
    /// boundary when possible, falling back to a character split so neither half loses its
    /// translation when a segment is divided.
    private static func splitTranslatedText(_ text: String, ratio: Double) -> (String, String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return (trimmed, trimmed) }

        let clampedRatio = min(max(ratio, 0.1), 0.9)
        let targetOffset = max(1, min(trimmed.count - 1, Int(round(Double(trimmed.count) * clampedRatio))))

        // Prefer the nearest whitespace boundary so Latin/Korean words are not cut in half.
        let chars = Array(trimmed)
        var bestSplit: Int?
        var bestDistance = Int.max
        for i in 1..<chars.count where chars[i].isWhitespace {
            let dist = abs(i - targetOffset)
            if dist < bestDistance {
                bestDistance = dist
                bestSplit = i
            }
        }

        let splitOffset = bestSplit ?? targetOffset
        let firstPart = String(chars[..<splitOffset]).trimmingCharacters(in: .whitespacesAndNewlines)
        let secondPart = String(chars[splitOffset...]).trimmingCharacters(in: .whitespacesAndNewlines)

        if firstPart.isEmpty || secondPart.isEmpty {
            let fallbackFirst = String(chars[..<targetOffset]).trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackSecond = String(chars[targetOffset...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (
                fallbackFirst.isEmpty ? trimmed : fallbackFirst,
                fallbackSecond.isEmpty ? trimmed : fallbackSecond
            )
        }
        return (firstPart, secondPart)
    }

    /// A copy with one segment split into two at a text cursor character offset.
    ///
    /// The timestamp is calculated proportionally based on the character position.
    public func splittingSegment(
        withID id: UUID,
        atCharacterOffset offset: Int
    ) -> Recording {
        guard let segment = segments.first(where: { $0.id == id }) else { return self }
        let text = segment.text
        guard offset > 0, offset < text.count else { return self }

        let index = text.index(text.startIndex, offsetBy: offset)
        let prefix = String(text[..<index])
        let suffix = String(text[index...])

        let fraction = Double(offset) / Double(text.count)
        let duration = segment.range.end - segment.range.start
        let splitTime = segment.range.start + fraction * duration

        return splittingSegment(
            withID: id,
            atTime: splitTime,
            prefixText: prefix,
            suffixText: suffix)
    }

    /// A copy with two segments merged into one.
    ///
    /// The merged segment takes the earlier start time, the later end time, and joins the texts.
    /// Both segments must belong to the same audio track; merging a microphone segment with a
    /// system-audio segment would create a single segment whose playback can only play one file.
    public func mergingSegments(firstID: UUID, secondID: UUID) -> Recording {
        guard firstID != secondID,
            let first = segments.first(where: { $0.id == firstID }),
            let second = segments.first(where: { $0.id == secondID }),
            first.track == second.track
        else { return self }

        let earlier = first.range.start <= second.range.start ? first : second
        let later = first.range.start <= second.range.start ? second : first

        let mergedStart = min(first.range.start, second.range.start)
        let mergedEnd = max(first.range.end, second.range.end)
        let mergedText = "\(earlier.text.trimmingCharacters(in: .whitespacesAndNewlines)) \(later.text.trimmingCharacters(in: .whitespacesAndNewlines))"

        let merged = TranscriptSegment(
            id: UUID(),
            track: earlier.track,
            speakerID: earlier.speakerID,
            range: TimeRange(start: mergedStart, end: mergedEnd),
            text: mergedText,
            isFinal: earlier.isFinal && later.isFinal)

        var copy = self
        var newSegments: [TranscriptSegment] = []
        for seg in segments {
            if seg.id == earlier.id {
                newSegments.append(merged)
            } else if seg.id == later.id {
                continue
            } else {
                newSegments.append(seg)
            }
        }
        copy.segments = newSegments

        if let existingTranslations = copy.translations {
            let earlierKey = earlier.id.uuidString
            let laterKey = later.id.uuidString
            let mergedKey = merged.id.uuidString
            copy.translations = existingTranslations.map { translation in
                var updated = translation
                let t1 = updated.texts.removeValue(forKey: earlierKey)
                let t2 = updated.texts.removeValue(forKey: laterKey)
                if let t1, let t2 {
                    updated.texts[mergedKey] = "\(t1.trimmingCharacters(in: .whitespacesAndNewlines)) \(t2.trimmingCharacters(in: .whitespacesAndNewlines))"
                } else if let single = t1 ?? t2 {
                    updated.texts[mergedKey] = single
                }
                return updated
            }
        }

        return copy.droppingSilentSpeakers()
    }

    /// A copy with one generated note added, newest first.
    ///
    /// Notes accumulate rather than replace: running "요약" and then "액션 아이템" should leave
    /// you with both, and a second summary is worth keeping next to the first when you have
    /// corrected the transcript in between.
    public func addingNote(_ note: IntelligenceNote) -> Recording {
        var copy = self
        copy.notes = [note] + (notes ?? [])
        return copy
    }

    public func removingNote(withID id: UUID) -> Recording {
        guard let notes else { return self }
        var copy = self
        copy.notes = notes.filter { $0.id != id }
        return copy
    }

    public func translation(for languageIdentifier: String) -> TranslatedTranscript? {
        translations?.first { $0.languageIdentifier == languageIdentifier }
    }

    /// A copy with `translation` stored, replacing any existing one for the same language.
    ///
    /// Replacing rather than accumulating: two translations into the same language are two
    /// attempts at one thing, and keeping both would leave the export menu asking which
    /// English the user meant.
    public func addingTranslation(_ translation: TranslatedTranscript) -> Recording {
        var copy = self
        var existing = translations ?? []
        existing.removeAll { $0.languageIdentifier == translation.languageIdentifier }
        copy.translations = existing + [translation]
        return copy
    }

    /// A copy whose segment texts are `translation`'s, for handing to the exporter.
    ///
    /// Producing a translated *recording* rather than teaching every export format about
    /// translations keeps the change in one place and makes the exported file exactly what it
    /// claims to be: this transcript, in that language. Timings, speakers and segment
    /// identities are untouched, so subtitles still line up with the audio.
    ///
    /// For export only — never save the result. It carries the original's `id`, so storing it
    /// would overwrite the source transcript with its own translation.
    public func applyingTranslation(_ translation: TranslatedTranscript) -> Recording {
        var copy = self
        copy.localeIdentifier = translation.languageIdentifier
        copy.segments = segments.map { segment in
            var translated = segment
            translated.text = translation.text(for: segment)
            return translated
        }
        return copy
    }

    public func removingTranslation(for languageIdentifier: String) -> Recording {
        guard let translations else { return self }
        var copy = self
        copy.translations = translations.filter { $0.languageIdentifier != languageIdentifier }
        return copy
    }

    // MARK: - Pinning & Tags

    /// Normalizes a user-entered tag: trims whitespace, strips leading `#`, collapses internal
    /// runs of whitespace, and returns `nil` for blank input.
    public static func normalizedTag(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("#") {
            trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let collapsed = trimmed
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// A copy with `pinned` flipped.
    public func togglingPinned() -> Recording {
        var copy = self
        copy.isPinned = pinned ? nil : true
        return copy
    }

    /// A copy with `raw` normalized and appended if not already present (case-insensitive).
    public func addingTag(_ raw: String) -> Recording {
        guard let clean = Self.normalizedTag(raw) else { return self }
        var existing = tagList
        guard !existing.contains(where: { $0.localizedCaseInsensitiveCompare(clean) == .orderedSame })
        else { return self }
        existing.append(clean)
        var copy = self
        copy.tags = existing
        return copy
    }

    /// A copy with any tag matching `tag` (case-insensitive) removed.
    public func removingTag(_ tag: String) -> Recording {
        guard let existing = tags else { return self }
        let target = Self.normalizedTag(tag) ?? tag
        let remaining = existing.filter {
            $0.localizedCaseInsensitiveCompare(target) != .orderedSame
        }
        guard remaining.count != existing.count else { return self }
        var copy = self
        copy.tags = remaining.isEmpty ? nil : remaining
        return copy
    }

    /// Segments that the user highlighted with a color marker.
    public var highlightedSegments: [TranscriptSegment] {
        segments.filter { $0.highlight != nil }
    }

    /// Sets or clears the highlight marker on one segment.
    public func settingHighlight(
        _ color: HighlightColor?,
        forSegmentWithID segmentID: UUID
    ) -> Recording {
        guard let idx = segments.firstIndex(where: { $0.id == segmentID }) else { return self }
        guard segments[idx].highlight != color else { return self }
        var copy = self
        copy.segments[idx].highlight = color
        return copy
    }

    /// Returns a copy trimmed to `[start, end]`, shifting segment, bookmark, and chapter
    /// timestamps so the trimmed start becomes `00:00`.
    public func trimming(start: TimeInterval, end: TimeInterval) -> Recording {
        let clampedStart = max(0, start)
        let clampedEnd = max(clampedStart, end)
        let newDuration = max(0, clampedEnd - clampedStart)
        guard newDuration > 0 else { return self }

        var copy = self
        copy.duration = newDuration
        copy.segments = segments.compactMap { seg in
            guard seg.range.end > clampedStart && seg.range.start < clampedEnd else { return nil }
            var shifted = seg
            let s = max(0, seg.range.start - clampedStart)
            let e = min(newDuration, max(s, seg.range.end - clampedStart))
            shifted.range = TimeRange(start: s, end: e)
            return shifted
        }
        if let existingBookmarks = bookmarks {
            let shiftedBookmarks: [RecordingBookmark] = existingBookmarks.compactMap { bm in
                guard bm.time >= clampedStart && bm.time <= clampedEnd else { return nil }
                var b = bm
                b.time = max(0, bm.time - clampedStart)
                return b
            }
            copy.bookmarks = shiftedBookmarks.isEmpty ? nil : shiftedBookmarks
        }
        if let existingChapters = chapters {
            let shiftedChapters: [RecordingChapter] = existingChapters.compactMap { ch in
                guard ch.startTime >= clampedStart && ch.startTime <= clampedEnd else { return nil }
                var c = ch
                c.startTime = max(0, ch.startTime - clampedStart)
                return c
            }
            copy.chapters = shiftedChapters.isEmpty ? nil : shiftedChapters
        }
        return copy
    }

    /// Returns a copy with stored audio filenames cleared while preserving transcript, AI notes,
    /// action items, highlights, bookmarks, and memos.
    public func clearingAudioTracks() -> Recording {
        var copy = self
        copy.microphoneTrackFilename = nil
        copy.systemTrackFilename = nil
        return copy
    }

    /// A default title built from when the meeting happened.
    public static func defaultTitle(for date: Date, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
