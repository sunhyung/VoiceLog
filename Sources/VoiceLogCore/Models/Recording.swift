import Foundation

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
        speakerSeparationNote: SpeakerSeparationNote? = nil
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
            speakers.contains(where: { $0.id == id }),
            speakers.contains(where: { $0.id == targetID })
        else { return self }

        var copy = self
        copy.speakers.removeAll { $0.id == id }
        copy.segments = segments.map { segment in
            guard segment.speakerID == id else { return segment }
            var moved = segment
            moved.speakerID = targetID
            return moved
        }
        return copy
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

    /// A default title built from when the meeting happened.
    public static func defaultTitle(for date: Date, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
