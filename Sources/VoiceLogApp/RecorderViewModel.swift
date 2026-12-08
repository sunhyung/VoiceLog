import AVFoundation
import Foundation
import Observation
import OSLog
import UserNotifications
import VoiceLogCore

/// Drives the whole app: recording, post-processing, and the saved library.
@MainActor
@Observable
final class RecorderViewModel {

    enum Phase: Equatable {
        case idle
        case recording
        case paused
        /// Decoding an imported file into the canonical track, before transcription starts.
        case importing(filename: String, fraction: Double)
        case processing(stage: MeetingProcessor.Stage, fraction: Double)

        var isBusy: Bool { self != .idle }
        var isRecordingOrPaused: Bool { self == .recording || self == .paused }
    }

    // MARK: - Observable state

    private(set) var recordings: [Recording] = []
    private(set) var phase: Phase = .idle {
        didSet {
            if phase != oldValue {
                onPhaseChanged?(phase)
            }
        }
    }
    private(set) var elapsed: TimeInterval = 0
    private(set) var audioLevels: AudioLevels = .zero
    private(set) var availableLocales: [Locale] = []
    private(set) var availableMicrophones: [AudioInputDevice] = []
    private(set) var availableAudioApps: [AudioTargetApp] = []
    private(set) var voiceprints = VoiceprintLibrary()
    private(set) var modelsReady = false
    /// Why the models are not ready, when they are not. `nil` while a download is genuinely
    /// in flight or has never been attempted — the sidebar distinguishes "downloading" from
    /// "failed" on this.
    private(set) var modelErrorMessage: String?

    var selectedRecordingID: Recording.ID?
    var errorMessage: String?

    /// BCP-47 identifier of the meeting language, e.g. `"ko-KR"`.
    var localeIdentifier: String = Locale.current.identifier(.bcp47) {
        didSet {
            guard localeIdentifier != oldValue else { return }
            // Only persist a choice made against a populated list. A SwiftUI Picker rewrites
            // its binding to the first option whenever the selection is not among the options,
            // so while `availableLocales` is still empty any write here is the framework
            // talking, not the user. Persisting those wrote a language nobody picked.
            guard !availableLocales.isEmpty else { return }
            UserDefaults.standard.set(localeIdentifier, forKey: Self.localeDefaultsKey)
        }
    }
    /// Which recognizer to transcribe with. Changing it re-reads the supported languages,
    /// since Whisper and Apple do not cover the same set.
    var transcriptionEngine: TranscriptionEngine = .whisperLargeV3 {
        didSet {
            guard transcriptionEngine != oldValue else { return }
            UserDefaults.standard.set(transcriptionEngine.rawValue, forKey: Self.engineDefaultsKey)
            modelsReady = false
            Task {
                await refreshLocales()
                await prepareModels()
            }
        }
    }
    /// Names and jargon to bias every transcription toward.
    ///
    /// Kept with the app's settings rather than on a recording: a glossary of colleagues and
    /// product names belongs to the person, not to any one meeting, and re-entering it per
    /// recording would defeat the point of having it.
    var vocabulary = Vocabulary() {
        didSet {
            guard vocabulary != oldValue else { return }
            guard let data = try? JSONEncoder().encode(vocabulary) else { return }
            UserDefaults.standard.set(data, forKey: Self.vocabularyDefaultsKey)
        }
    }
    /// How many people are in the meeting, or `0` to let the diarizer decide.
    ///
    /// Worth asking for, because the diarizer is poor at deciding. On a real 64-minute meeting
    /// it split the audio into 458 spans and then merged every one of them into a single
    /// speaker; telling it there were seven people recovered the conversation. Lowering the
    /// clustering distance from 0.6 to 0.2 changed nothing, and a minimum-speaker constraint is
    /// ignored outright — this is the only lever measured to work.
    var expectedSpeakers: Int = 0 {
        didSet {
            guard expectedSpeakers != oldValue else { return }
            UserDefaults.standard.set(expectedSpeakers, forKey: Self.expectedSpeakersDefaultsKey)
        }
    }
    /// How this meeting is being held. Drives what gets captured and how speakers are found.
    var meetingMode: MeetingMode = .remote {
        didSet {
            guard meetingMode != oldValue else { return }
            UserDefaults.standard.set(meetingMode.rawValue, forKey: Self.meetingModeDefaultsKey)
        }
    }
    /// Transcript reading size, as steps around the default. Persisted: a reading preference
    /// belongs to the person, not to any one meeting.
    ///
    /// The default is `defaultTextSize` ("보통"); written as a literal here because a stored
    /// property initializer cannot reference `Self`.
    var transcriptTextSize: Int = 1 {
        didSet {
            transcriptTextSize = min(max(transcriptTextSize, 0), Self.textSizeNames.count - 1)
            guard transcriptTextSize != oldValue else { return }
            UserDefaults.standard.set(transcriptTextSize, forKey: Self.textSizeDefaultsKey)
        }
    }

    /// UI display language (`system`, `ko`, or `en`). Updating this writes through to `L10n`
    /// and immediately refreshes the SwiftUI view hierarchy.
    var appLanguage: AppLanguage = L10n.language {
        didSet {
            guard appLanguage != oldValue else { return }
            L10n.language = appLanguage
        }
    }

    /// Four steps, reader-style: fine enough to matter, coarse enough that every step is
    /// visibly different. Fonts stay in the view layer (`TranscriptTextSize.font`); the
    /// model only keeps the index.
    static var textSizeNames: [String] {
        [L10n.tr("작게"), L10n.tr("보통"), L10n.tr("크게"), L10n.tr("아주 크게")]
    }
    static let defaultTextSize = 1

    // Derived from the mode rather than stored, so the capture settings can never drift into
    // a combination that records the wrong thing.
    var capturesMicrophone: Bool { meetingMode.capturesMicrophone }
    var capturesSystemAudio: Bool { meetingMode.capturesSystemAudio }
    var diarizesMicrophoneTrack: Bool { meetingMode.diarizesMicrophoneTrack }

    /// Folder whose new audio and video files are transcribed automatically, or `nil` when the
    /// feature is off.
    ///
    /// Stored as a plain path rather than a security-scoped bookmark: this app is not
    /// sandboxed, so a bookmark would buy nothing and cost a resolution step that can fail
    /// silently on an unmounted volume.
    private(set) var watchFolderURL: URL?
    var isWatchingFolder: Bool { watchFolderURL != nil }

    /// Obsidian vault to file transcripts into, or `nil` when the integration is off.
    private(set) var obsidianVaultURL: URL?
    var hasObsidianVault: Bool { obsidianVaultURL != nil }

    /// Optional local folder where recordings are automatically mirrored as Markdown files
    /// whenever transcription, AI notes, memos, or metadata change.
    private(set) var autoSyncFolderURL: URL?
    var isAutoSyncEnabled: Bool { autoSyncFolderURL != nil }

    /// Optional custom Apple Voice Memos directory override chosen via `NSOpenPanel`.
    private(set) var voiceMemosFolderURL: URL?

    /// Webhook that finished transcripts are POSTed to — one URL covers Zapier, Make and n8n.
    private(set) var webhookURL: String = ""
    var hasWebhook: Bool { WebhookSender.isValidURL(webhookURL) }
    /// Set while the watcher is importing, so the UI can say why the app is busy on its own.
    private(set) var isImportingFromWatchFolder = false

    /// What the recognizer is hearing right now, or empty when not captioning.
    ///
    /// Not persisted and not the saved transcript: this is a live readout so the user can see
    /// the microphone is working and the language is right. The transcript that gets stored is
    /// produced from the recorded file afterwards, by the engine they chose.
    private(set) var liveCaption: String = ""

    /// Full accumulated live caption text for the current recording session, used as grounding
    /// context by the Live Mid-Meeting AI Copilot.
    private(set) var fullLiveCaption: String = ""

    /// Whether to caption while recording.
    var showsLiveCaptions: Bool = true {
        didSet {
            guard showsLiveCaptions != oldValue else { return }
            UserDefaults.standard.set(showsLiveCaptions, forKey: Self.liveCaptionDefaultsKey)
            if !showsLiveCaptions {
                liveCaption = ""
                fullLiveCaption = ""
                dualCaptionBuffer.reset()
                Task {
                    await captioner.stop()
                    await systemCaptioner.stop()
                }
            }
        }
    }

    /// UID of the preferred input microphone, or empty string for macOS's default input.
    var selectedMicrophoneUID: String = "" {
        didSet {
            guard selectedMicrophoneUID != oldValue else { return }
            UserDefaults.standard.set(selectedMicrophoneUID, forKey: Self.microphoneUIDDefaultsKey)
        }
    }

    /// Bundle ID of a specific app to capture via CoreAudio Process Tap, or empty string for all
    /// system audio (excluding VoiceLog itself).
    var selectedSystemAudioAppBundleID: String = "" {
        didSet {
            guard selectedSystemAudioAppBundleID != oldValue else { return }
            UserDefaults.standard.set(
                selectedSystemAudioAppBundleID, forKey: Self.systemAudioAppDefaultsKey)
        }
    }

    /// When enabled, finished WAV tracks are encoded to compact 32 kbps AAC (`.m4a`) once
    /// transcription completes, saving ~88% disk space.
    var compressesAudioAfterTranscription: Bool = false {
        didSet {
            guard compressesAudioAfterTranscription != oldValue else { return }
            UserDefaults.standard.set(
                compressesAudioAfterTranscription, forKey: Self.compressAudioDefaultsKey)
        }
    }

    /// Live audio-health guard: warns during recording if the microphone is muted or no audio
    /// input arrives so silent-recording accidents are caught within seconds.
    var warnsOnAudioSilence: Bool = true {
        didSet {
            guard warnsOnAudioSilence != oldValue else { return }
            UserDefaults.standard.set(warnsOnAudioSilence, forKey: Self.warnsOnSilenceDefaultsKey)
            healthMonitor?.updateConfig(currentHealthConfig)
            if !warnsOnAudioSilence { healthWarning = nil }
        }
    }

    /// Opt-in prolonged-silence auto-stop threshold in minutes (`0` = disabled).
    var autoStopSilenceMinutes: Int = 0 {
        didSet {
            guard autoStopSilenceMinutes != oldValue else { return }
            UserDefaults.standard.set(
                autoStopSilenceMinutes, forKey: Self.autoStopMinutesDefaultsKey)
            healthMonitor?.updateConfig(currentHealthConfig)
            if autoStopSilenceMinutes <= 0 {
                autoStopCountdown = nil
            } else {
                requestNotificationPermissionIfBundled()
            }
        }
    }

    /// Opt-in one-time reminder after the linked Calendar meeting passes its scheduled end time.
    var remindsOnCalendarEnd: Bool = false {
        didSet {
            guard remindsOnCalendarEnd != oldValue else { return }
            UserDefaults.standard.set(
                remindsOnCalendarEnd, forKey: Self.remindsCalendarEndDefaultsKey)
            healthMonitor?.updateConfig(currentHealthConfig)
            if !remindsOnCalendarEnd {
                calendarEndReminderTitle = nil
            } else {
                requestNotificationPermissionIfBundled()
            }
        }
    }

    static let autoStopMinuteOptions = [0, 3, 5, 10, 15]

    /// Current live audio-health warning while recording, if any.
    private(set) var healthWarning: RecordingHealthWarning?
    /// Remaining seconds before prolonged silence automatically stops recording, if imminent.
    private(set) var autoStopCountdown: TimeInterval?
    /// Title of the linked Calendar meeting that has just ended while still recording.
    private(set) var calendarEndReminderTitle: String?
    /// Post-recording notice shown after prolonged silence automatically stopped a recording.
    private(set) var autoStopNotice: String?

    /// Aggregated local disk-usage breakdown displayed in Settings › Storage.
    private(set) var storageSummary: LibraryStorageSummary = .empty
    private(set) var isRunningStorageOperation = false

    /// Unfinished recording folders found on disk without `meta.json` after a crash or power loss.
    private(set) var orphanedRecordings: [OrphanedRecording] = []

    /// Per-recording Undo/Redo history for transcript and speaker edits.
    private(set) var editHistory = TranscriptEditHistory()

    /// User-defined local auto-classification rules applied when recordings finish transcribing.
    var autoRules: [AutoClassificationRule] = [] {
        didSet {
            guard autoRules != oldValue else { return }
            if let data = try? JSONEncoder().encode(autoRules) {
                UserDefaults.standard.set(data, forKey: Self.autoRulesDefaultsKey)
            }
        }
    }

    /// Active root directory for recordings and voiceprints (default Application Support,
    /// iCloud Drive, or a user-selected sync folder).
    private(set) var libraryRootURL: URL = RecordingStore.resolvedRootURL()

    var isUsingCustomLibraryRoot: Bool {
        libraryRootURL.standardizedFileURL != RecordingStore.defaultRootURL.standardizedFileURL
    }

    var isUsingICloudDrive: Bool {
        guard let icloud = RecordingStore.iCloudDriveRootURL else { return false }
        return libraryRootURL.standardizedFileURL == icloud.standardizedFileURL
    }

    /// Optional post-transcription hook (wired by `VoiceLogApp` to run auto-title / auto-summary).
    /// Parameters: finished recording, whether it still carries a default date title, and optional
    /// summary prompt override from a matched auto-classification rule.
    var onTranscriptionCompleted: (@MainActor (Recording, Bool, UUID?) async -> Void)?

    /// Optional provider that returns the currently active macOS Calendar meeting when a
    /// recording starts (wired by `VoiceLogApp` when opt-in Calendar integration is enabled).
    var calendarMeetingProvider: (@MainActor () -> CalendarMeeting?)?

    /// Notified whenever `phase` changes so background monitors (e.g. call detection) react
    /// immediately even if the main window is closed.
    var onPhaseChanged: (@MainActor (Phase) -> Void)?

    /// Calendar meeting captured at the moment the current live recording started, if any.
    private(set) var activeCalendarMeeting: CalendarMeeting?

    /// Context from the most recent previous occurrence of the current recurring meeting, if matched.
    private(set) var previousMeetingContext: RecurringMeetingMatch?

    /// Granola-style free-form notes typed while a recording is in progress; persisted onto
    /// the finished recording's `userMemo` when recording stops.
    var liveMemoDraft: String = ""

    /// Timestamp bookmarks dropped via `⌘M` or the quick button while recording; persisted onto
    /// the finished recording's `bookmarks` when recording stops.
    private(set) var liveBookmarks: [RecordingBookmark] = []

    /// Live filter over the library. Not persisted — a search is about the moment, and
    /// restoring yesterday's query would hide most of the library on launch.
    var searchQuery: String = ""
    /// Optional tag filter applied on top of `searchQuery`.
    var selectedTagFilter: String? = nil
    /// When true, narrows the sidebar list to pinned recordings.
    var showsPinnedOnly: Bool = false

    var filteredRecordings: [Recording] {
        RecordingSearch.filter(
            recordings,
            query: searchQuery,
            tag: selectedTagFilter,
            pinnedOnly: showsPinnedOnly)
    }

    var allTags: [String] {
        RecordingSearch.allTags(in: recordings)
    }

    var hasPinnedRecordings: Bool {
        recordings.contains(where: \.pinned)
    }

    var hasActiveFilter: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || selectedTagFilter != nil
            || showsPinnedOnly
    }

    var selectedRecording: Recording? {
        recordings.first { $0.id == selectedRecordingID }
    }

    /// Segments in `recording` that match the current query, for highlighting.
    func matchingSegmentIDs(in recording: Recording) -> Set<UUID> {
        RecordingSearch.matchingSegmentIDs(in: recording, query: searchQuery)
    }

    // MARK: - Collaborators

    private var store = RecordingStore()
    private var voiceprintStore = VoiceprintStore()
    private let log = Logger(subsystem: "app.voicelog", category: "RecorderViewModel")

    private var session: CaptureSession?
    private var activeRecordingID: UUID?
    private var tickTask: Task<Void, Never>?
    private var healthMonitor: RecordingHealthMonitor?

    private static let localeDefaultsKey = "VoiceLog.localeIdentifier"
    private static let engineDefaultsKey = "VoiceLog.transcriptionEngine"
    private static let meetingModeDefaultsKey = "VoiceLog.meetingMode"
    private static let vocabularyDefaultsKey = "VoiceLog.vocabulary"
    private static let expectedSpeakersDefaultsKey = "VoiceLog.expectedSpeakers"
    private static let watchFolderDefaultsKey = "VoiceLog.watchFolderPath"
    private static let obsidianVaultDefaultsKey = "VoiceLog.obsidianVaultPath"
    private static let autoSyncFolderDefaultsKey = "VoiceLog.autoSyncFolderPath"
    private static let voiceMemosFolderDefaultsKey = "VoiceLog.voiceMemosFolderPath"
    private static let webhookDefaultsKey = "VoiceLog.webhookURL"
    private static let liveCaptionDefaultsKey = "VoiceLog.showLiveCaptions"
    private static let textSizeDefaultsKey = "VoiceLog.transcriptTextSize"
    private static let microphoneUIDDefaultsKey = "VoiceLog.selectedMicrophoneUID"
    private static let systemAudioAppDefaultsKey = "VoiceLog.selectedSystemAudioAppBundleID"
    private static let compressAudioDefaultsKey = "VoiceLog.compressAudioAfterTranscription"
    private static let warnsOnSilenceDefaultsKey = "VoiceLog.warnsOnAudioSilence"
    private static let autoStopMinutesDefaultsKey = "VoiceLog.autoStopSilenceMinutes"
    private static let remindsCalendarEndDefaultsKey = "VoiceLog.remindsOnCalendarEnd"
    private static let autoRulesDefaultsKey = "VoiceLog.autoClassificationRules"

    private let captioner = LiveCaptioner()
    private let systemCaptioner = LiveCaptioner()
    private var dualCaptionBuffer = DualLiveCaptionBuffer()
    private static let ledgerDefaultsKey = "VoiceLog.importLedger"

    /// How often the watch folder is listed. Long enough to cost nothing, short enough that
    /// dropping a file in feels like it worked.
    private static let watchInterval = Duration.seconds(5)

    private var watcher: FolderWatcher?
    private var watchTask: Task<Void, Never>?
    private var ledger = ImportLedger()

    init() {
        if let saved = UserDefaults.standard.string(forKey: Self.localeDefaultsKey) {
            localeIdentifier = saved
        }
        if let saved = UserDefaults.standard.string(forKey: Self.engineDefaultsKey),
            let engine = TranscriptionEngine(rawValue: saved)
        {
            transcriptionEngine = engine
        }
        if let saved = UserDefaults.standard.string(forKey: Self.meetingModeDefaultsKey),
            let mode = MeetingMode(rawValue: saved)
        {
            meetingMode = mode
        }
        expectedSpeakers = UserDefaults.standard.integer(forKey: Self.expectedSpeakersDefaultsKey)
        if let data = UserDefaults.standard.data(forKey: Self.vocabularyDefaultsKey),
            let saved = try? JSONDecoder().decode(Vocabulary.self, from: data)
        {
            vocabulary = saved
        }
        if let path = UserDefaults.standard.string(forKey: Self.watchFolderDefaultsKey),
            !path.isEmpty
        {
            watchFolderURL = URL(fileURLWithPath: path)
        }
        if let path = UserDefaults.standard.string(forKey: Self.obsidianVaultDefaultsKey),
            !path.isEmpty
        {
            obsidianVaultURL = URL(fileURLWithPath: path)
        }
        if let path = UserDefaults.standard.string(forKey: Self.autoSyncFolderDefaultsKey),
            !path.isEmpty
        {
            autoSyncFolderURL = URL(fileURLWithPath: path)
        }
        if let path = UserDefaults.standard.string(forKey: Self.voiceMemosFolderDefaultsKey),
            !path.isEmpty
        {
            voiceMemosFolderURL = URL(fileURLWithPath: path)
        }
        webhookURL = UserDefaults.standard.string(forKey: Self.webhookDefaultsKey) ?? ""
        if UserDefaults.standard.object(forKey: Self.liveCaptionDefaultsKey) != nil {
            showsLiveCaptions = UserDefaults.standard.bool(forKey: Self.liveCaptionDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.textSizeDefaultsKey) != nil {
            transcriptTextSize = min(
                max(UserDefaults.standard.integer(forKey: Self.textSizeDefaultsKey), 0),
                Self.textSizeNames.count - 1)
        }
        if let data = UserDefaults.standard.data(forKey: Self.ledgerDefaultsKey),
            let saved = try? JSONDecoder().decode(ImportLedger.self, from: data)
        {
            ledger = saved
        }
        selectedMicrophoneUID =
            UserDefaults.standard.string(forKey: Self.microphoneUIDDefaultsKey) ?? ""
        selectedSystemAudioAppBundleID =
            UserDefaults.standard.string(forKey: Self.systemAudioAppDefaultsKey) ?? ""
        compressesAudioAfterTranscription =
            UserDefaults.standard.bool(forKey: Self.compressAudioDefaultsKey)
        if UserDefaults.standard.object(forKey: Self.warnsOnSilenceDefaultsKey) != nil {
            warnsOnAudioSilence = UserDefaults.standard.bool(forKey: Self.warnsOnSilenceDefaultsKey)
        }
        autoStopSilenceMinutes = UserDefaults.standard.integer(
            forKey: Self.autoStopMinutesDefaultsKey)
        remindsOnCalendarEnd = UserDefaults.standard.bool(
            forKey: Self.remindsCalendarEndDefaultsKey)
        if let data = UserDefaults.standard.data(forKey: Self.autoRulesDefaultsKey),
            let saved = try? JSONDecoder().decode([AutoClassificationRule].self, from: data)
        {
            autoRules = saved
        }
        libraryRootURL = RecordingStore.resolvedRootURL()
    }

    // MARK: - Lifecycle

    func load() async {
        refreshMicrophones()
        refreshAudioApps()
        voiceprints = await voiceprintStore.load()
        await refreshRecordings()
        orphanedRecordings = await CrashRecoveryScanner.scan(
            in: store, excludingID: activeRecordingID)
        await refreshLocales()
        startWatching()
    }

    func refreshMicrophones() {
        availableMicrophones = AudioInputDevice.availableDevices()
        if !selectedMicrophoneUID.isEmpty,
            !availableMicrophones.contains(where: { $0.uid == selectedMicrophoneUID })
        {
            // Keep persisted UID intact in case the mic is reconnected later; UI falls back gracefully.
        }
    }

    func refreshAudioApps() {
        availableAudioApps = AudioTargetAppDiscovery.runningApps()
    }

    private func refreshLocales() async {
        let locales = await transcriptionEngine.supportedLocales()
        availableLocales = locales.sorted { lhs, rhs in
            Self.displayName(for: lhs) < Self.displayName(for: rhs)
        }

        // If the saved language is not one this engine can transcribe, fall back to a
        // supported one rather than failing later with a confusing error.
        if !availableLocales.contains(where: { $0.identifier(.bcp47) == localeIdentifier }),
            let match = availableLocales.first(where: {
                $0.language.languageCode?.identifier
                    == Locale(identifier: localeIdentifier).language.languageCode?.identifier
            }) ?? availableLocales.first
        {
            localeIdentifier = match.identifier(.bcp47)
        }
    }

    /// Downloads the speech and diarization models ahead of time.
    ///
    /// Doing this up front matters: on a cold install both are hundreds of megabytes, and
    /// paying that cost when the user stops a meeting would look like the app had frozen.
    func prepareModels() async {
        // Cleared per attempt: without this a single failure at launch (offline laptop,
        // flaky network) left the sidebar claiming a download was in progress forever,
        // with the real error visible only in the log.
        modelErrorMessage = nil
        do {
            let processor = MeetingProcessor(engine: transcriptionEngine)
            try await processor.prepareModels(locale: Locale(identifier: localeIdentifier))
            modelsReady = true
        } catch {
            modelsReady = false
            modelErrorMessage = error.localizedDescription
            log.error("Model preparation failed: \(error.localizedDescription)")
        }
    }

    static func displayName(for locale: Locale) -> String {
        L10n.activeLocale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    // MARK: - Recording

    func startRecording(forCalendarMeeting explicitMeeting: CalendarMeeting? = nil) async {
        guard phase == .idle else { return }
        // No "nothing selected" case to guard: every MeetingMode records the microphone.

        let id = UUID()
        do {
            let directory = try await store.makeRecordingDirectory(id: id)
            let captioner = self.captioner
            let systemCaptioner = self.systemCaptioner
            var micObserver: (@Sendable (CapturedAudio) -> Void)?
            var sysObserver: (@Sendable (CapturedAudio) -> Void)?
            if showsLiveCaptions {
                micObserver = { audio in Task { await captioner.append(audio) } }
                if capturesSystemAudio {
                    sysObserver = { audio in Task { await systemCaptioner.append(audio) } }
                }
            }
            let session = CaptureSession(
                directory: directory,
                capturesMicrophone: capturesMicrophone,
                capturesSystemAudio: capturesSystemAudio,
                microphoneUID: selectedMicrophoneUID.isEmpty ? nil : selectedMicrophoneUID,
                systemAudioTargetBundleID: selectedSystemAudioAppBundleID.isEmpty
                    ? nil : selectedSystemAudioAppBundleID,
                onMicrophoneBuffer: micObserver,
                onSystemAudioBuffer: sysObserver)
            try await session.start()

            self.dualCaptionBuffer.reset()
            if showsLiveCaptions {
                await startLiveCaptioners(includeSystem: capturesSystemAudio)
            }

            self.session = session
            self.activeRecordingID = id
            let resolvedCalendar = explicitMeeting ?? calendarMeetingProvider?()
            self.activeCalendarMeeting = resolvedCalendar
            self.previousMeetingContext = RecurringMeetingMatcher.findPrevious(
                title: resolvedCalendar?.title,
                attendees: resolvedCalendar?.attendees ?? [],
                in: recordings)
            self.liveBookmarks = []
            self.elapsed = 0
            self.audioLevels = .zero
            self.liveCaption = ""
            self.fullLiveCaption = ""
            self.healthWarning = nil
            self.autoStopCountdown = nil
            self.calendarEndReminderTitle = nil
            self.autoStopNotice = nil
            self.healthMonitor = RecordingHealthMonitor(config: currentHealthConfig)
            self.phase = .recording
            startTicking(session)
        } catch {
            errorMessage = error.localizedDescription
            log.error("Failed to start recording: \(error.localizedDescription)")
            try? await store.delete(id: id)
        }
    }

    func addLiveBookmark(note: String? = nil) {
        guard phase.isRecordingOrPaused else { return }
        liveBookmarks.append(RecordingBookmark(time: elapsed, note: note))
    }

    func removeLiveBookmark(id: UUID) {
        liveBookmarks.removeAll { $0.id == id }
    }

    func pauseRecording() async {
        guard phase == .recording, let session else { return }
        await session.pause()
        await captioner.stop()
        await systemCaptioner.stop()
        audioLevels = .zero
        phase = .paused
    }

    func resumeRecording() async {
        guard phase == .paused, let session else { return }
        do {
            try await session.resume()
            if showsLiveCaptions {
                dualCaptionBuffer.prepareForResume()
                await startLiveCaptioners(includeSystem: capturesSystemAudio)
            }
            phase = .recording
        } catch {
            errorMessage = error.localizedDescription
            log.error("Failed to resume recording: \(error.localizedDescription)")
        }
    }

    private func startLiveCaptioners(includeSystem: Bool) async {
        let locale = Locale(identifier: localeIdentifier)
        // Started after capture, so a captioner that cannot run for this language never
        // delays or fails the recording itself.
        await captioner.start(locale: locale) { [weak self] buffer in
            Task { @MainActor in
                self?.ingestLiveCaption(buffer, track: .microphone)
            }
        }
        if includeSystem {
            await systemCaptioner.start(locale: locale) { [weak self] buffer in
                Task { @MainActor in
                    self?.ingestLiveCaption(buffer, track: .system)
                }
            }
        }
    }

    private func ingestLiveCaption(_ buffer: LiveCaptionBuffer, track: AudioTrack) {
        dualCaptionBuffer.update(from: buffer, track: track)
        liveCaption = dualCaptionBuffer.tail(limit: 240)
        fullLiveCaption = dualCaptionBuffer.fullTranscript()
    }

    func togglePause() async {
        switch phase {
        case .recording: await pauseRecording()
        case .paused: await resumeRecording()
        default: break
        }
    }

    func stopRecording() async {
        guard phase.isRecordingOrPaused, let session, let id = activeRecordingID else { return }

        stopTicking()
        await captioner.stop()
        await systemCaptioner.stop()
        dualCaptionBuffer.reset()
        let calendarMeeting = activeCalendarMeeting
        let rawMemo = liveMemoDraft
        let capturedBookmarks = liveBookmarks
        self.liveCaption = ""
        self.fullLiveCaption = ""
        self.audioLevels = .zero
        self.healthMonitor = nil
        self.healthWarning = nil
        self.autoStopCountdown = nil
        self.calendarEndReminderTitle = nil
        self.session = nil
        self.activeRecordingID = nil
        self.activeCalendarMeeting = nil
        self.previousMeetingContext = nil
        self.liveMemoDraft = ""
        self.liveBookmarks = []

        let capture: CaptureResult
        do {
            capture = try await session.stop()
        } catch {
            phase = .idle
            errorMessage = error.localizedDescription
            log.error("Failed to stop recording: \(error.localizedDescription)")
            return
        }

        let locale = Locale(identifier: localeIdentifier)
        let createdAt = Date()
        let hasDefaultTitle = calendarMeeting == nil
        let initialTitle = calendarMeeting?.title ?? Recording.defaultTitle(for: createdAt)
        let suggestedSpeakers = calendarMeeting.flatMap {
            $0.attendees.isEmpty ? nil : $0.attendees
        }
        let userMemo: String? =
            rawMemo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : rawMemo

        // Persist the audio before any processing runs. Transcription or diarization can
        // fail — the irreplaceable part is the recording itself, so it is saved first.
        var recording = Recording(
            id: id,
            title: initialTitle,
            createdAt: createdAt,
            duration: capture.duration,
            localeIdentifier: localeIdentifier,
            transcriptionEngine: transcriptionEngine,
            microphoneTrackFilename: capture.microphoneTrackURL?.lastPathComponent,
            systemTrackFilename: capture.systemTrackURL?.lastPathComponent,
            suggestedSpeakers: suggestedSpeakers,
            userMemo: userMemo,
            bookmarks: capturedBookmarks.isEmpty ? nil : capturedBookmarks)

        do {
            try await store.save(recording)
        } catch {
            errorMessage = error.localizedDescription
            log.error("Failed to save recording: \(error.localizedDescription)")
        }
        await refreshRecordings()
        selectedRecordingID = recording.id

        phase = .processing(stage: .preparingModels, fraction: 0)

        do {
            let processor = MeetingProcessor(
                engine: transcriptionEngine,
                diarizesMicrophoneTrack: diarizesMicrophoneTrack,
                vocabulary: vocabulary,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                voiceprints: voiceprints)
            let output = try await processor.process(
                capture: capture, locale: locale
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.phase = .processing(stage: progress.stage, fraction: progress.fraction)
                }
            }

            recording.segments = output.segments
            recording.speakers = output.speakers
            recording.emptyTranscriptReason = diagnoseEmptyTranscript(
                output.segments, capture: capture)
            recording.speakerSeparationNote = await processor.speakerSeparationNote
            let ruleResult = AutoRuleEngine.apply(rules: autoRules, to: recording)
            recording = ruleResult.recording
            try await store.save(recording)

            if compressesAudioAfterTranscription {
                recording = await AudioCompressor.compressTracks(for: recording, in: store)
            }
            syncToMarkdownFolderIfEnabled(recording)

            phase = .idle
            await refreshRecordings()
            selectedRecordingID = recording.id

            if !recording.segments.isEmpty, let hook = onTranscriptionCompleted {
                let completed = recording
                let rulePromptID = ruleResult.suggestedPromptID
                Task { @MainActor in
                    await hook(completed, hasDefaultTitle, rulePromptID)
                }
            }
            return
        } catch {
            errorMessage = L10n.tr("recorder.error.processingFailed", error.localizedDescription)
            log.error("Processing failed: \(error.localizedDescription)")
        }

        phase = .idle
        await refreshRecordings()
        selectedRecordingID = recording.id
    }

    /// Works out why a recording produced nothing, so the transcript view can say so.
    ///
    /// The audible-sound check is redone here rather than plumbed out of `MeetingProcessor`:
    /// reading a track's peak takes well under a second, and it keeps the processor's job to
    /// producing a transcript rather than also reporting on its own failures.
    private func diagnoseEmptyTranscript(
        _ segments: [TranscriptSegment], capture: CaptureResult
    ) -> EmptyTranscriptReason? {
        let tracks = [capture.microphoneTrackURL, capture.systemTrackURL].compactMap { $0 }
        let hadSound = tracks.contains { AudioProbe.containsAudibleSound($0) }
        return TranscriptDiagnosis.reasonForEmptyTranscript(
            segments: segments,
            duration: capture.duration,
            hadAudibleSound: hadSound,
            engine: transcriptionEngine)
    }

    // MARK: - Library

    func delete(_ recording: Recording) async {
        do {
            try await store.delete(id: recording.id)
            editHistory.clear(for: recording.id)
            SpotlightIndexer.remove(ids: [recording.id])
            if selectedRecordingID == recording.id { selectedRecordingID = nil }
            await refreshRecordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rename(_ recording: Recording, to title: String) async {
        var updated = recording
        updated.title = title
        await persist(updated, from: recording)
    }

    /// Saves the user's personal scratchpad memo for `recording`.
    func updateUserMemo(_ text: String, for recording: Recording) async {
        await persist(recording.updatingUserMemo(text), from: recording)
    }

    // MARK: - Bookmarks & Chapters

    func addBookmark(at time: TimeInterval, note: String? = nil, to recording: Recording) async {
        await persist(recording.addingBookmark(at: time, note: note), from: recording)
    }

    func deleteBookmark(withID id: UUID, from recording: Recording) async {
        await persist(recording.deletingBookmark(withID: id), from: recording)
    }

    func updateChapters(_ chapters: [RecordingChapter], for recording: Recording) async {
        await persist(recording.updatingChapters(chapters), from: recording)
    }

    // MARK: - Action Items

    var openActionItemCount: Int {
        recordings.reduce(0) { total, rec in
            total + rec.actionItemList.filter { !$0.isCompleted }.count
        }
    }

    func addActionItem(
        text: String,
        owner: String? = nil,
        dueDateText: String? = nil,
        to recording: Recording
    ) async {
        await persist(
            recording.addingActionItem(text: text, owner: owner, dueDateText: dueDateText),
            from: recording)
    }

    @discardableResult
    func mergeActionItems(_ items: [ActionItem], into recording: Recording) async -> Int {
        let before = recording.actionItemList.count
        let updated = recording.mergingActionItems(items)
        let added = updated.actionItemList.count - before
        guard added > 0 else { return 0 }
        await persist(updated, from: recording)
        return added
    }

    func toggleActionItem(withID id: UUID, in recording: Recording) async {
        await persist(recording.togglingActionItem(withID: id), from: recording)
    }

    func markActionItemSentToReminders(withID id: UUID, in recording: Recording) async {
        await persist(recording.markingActionItemSentToReminders(withID: id), from: recording)
    }

    func deleteActionItem(withID id: UUID, from recording: Recording) async {
        await persist(recording.deletingActionItem(withID: id), from: recording)
    }

    /// Deterministically scans every recording's existing AI notes for checklist / action-item
    /// lines and merges any newly discovered items into each recording.
    @discardableResult
    func harvestActionItemsFromAllNotes() async -> Int {
        var totalAdded = 0
        for rec in recordings {
            let notes = rec.notes ?? []
            guard !notes.isEmpty else { continue }
            var extracted: [ActionItem] = []
            for note in notes {
                extracted.append(contentsOf: ActionItemExtractor.parseFromMarkdown(note.text))
            }
            guard !extracted.isEmpty else { continue }
            let before = rec.actionItemList.count
            let updated = rec.mergingActionItems(extracted)
            let added = updated.actionItemList.count - before
            guard added > 0 else { continue }
            do {
                try await store.save(updated)
                syncToMarkdownFolderIfEnabled(updated)
                totalAdded += added
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        if totalAdded > 0 {
            await refreshRecordings()
        }
        return totalAdded
    }

    // MARK: - Batch Library Operations

    func addTag(_ raw: String, toRecordingIDs ids: Set<Recording.ID>) async {
        let targets = recordings.filter { ids.contains($0.id) }
        for rec in targets {
            let updated = rec.addingTag(raw)
            guard updated != rec else { continue }
            do {
                try await store.save(updated)
                syncToMarkdownFolderIfEnabled(updated)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        await refreshRecordings()
    }

    func deleteRecordings(withIDs ids: Set<Recording.ID>) async {
        for id in ids {
            do {
                try await store.delete(id: id)
                if selectedRecordingID == id { selectedRecordingID = nil }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        SpotlightIndexer.remove(ids: Array(ids))
        await refreshRecordings()
    }

    @discardableResult
    func exportRecordings(withIDs ids: Set<Recording.ID>, toFolder folder: URL) async -> Int {
        let targets = recordings.filter { ids.contains($0.id) }
        var exported = 0
        for rec in targets {
            do {
                _ = try MarkdownFolderSync.sync(rec, to: folder)
                exported += 1
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        return exported
    }

    @discardableResult
    func compressRecordings(withIDs ids: Set<Recording.ID>) async -> Int {
        let targets = recordings.filter { ids.contains($0.id) }
        var compressedCount = 0
        for rec in targets {
            let hasWav =
                (rec.microphoneTrackFilename?.lowercased().hasSuffix(".wav") == true)
                || (rec.systemTrackFilename?.lowercased().hasSuffix(".wav") == true)
            guard hasWav else { continue }
            let updated = await AudioCompressor.compressTracks(for: rec, in: store)
            if updated != rec {
                compressedCount += 1
            }
        }
        if compressedCount > 0 {
            await refreshRecordings()
        }
        return compressedCount
    }

    // MARK: - Auto Markdown Folder Sync

    func setAutoSyncFolder(_ url: URL?) {
        autoSyncFolderURL = url
        if let url {
            UserDefaults.standard.set(url.path, forKey: Self.autoSyncFolderDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.autoSyncFolderDefaultsKey)
        }
    }

    @discardableResult
    func syncAllToMarkdownFolder() async -> Int {
        guard let folder = autoSyncFolderURL else { return 0 }
        do {
            return try MarkdownFolderSync.syncAll(recordings, to: folder)
        } catch {
            errorMessage = error.localizedDescription
            return 0
        }
    }

    private func syncToMarkdownFolderIfEnabled(_ recording: Recording) {
        guard let folder = autoSyncFolderURL else { return }
        do {
            _ = try MarkdownFolderSync.sync(recording, to: folder)
        } catch {
            log.warning("Auto Markdown sync failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Speaker Voiceprints

    /// Enrolls (or updates) a voiceprint profile from `speaker`'s diarized WeSpeaker embedding,
    /// extracting an embedding on demand from the stored audio track when the recording predates
    /// v1.1.0 or the speaker is the local microphone track.
    @discardableResult
    func enrollVoiceprint(
        for speaker: Speaker,
        in recording: Recording,
        named name: String? = nil
    ) async -> Bool {
        let targetName = (name ?? speaker.displayName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else { return false }

        let embedding: [Float]
        if let existing = speaker.embedding {
            embedding = existing
        } else {
            guard let trackURL = await store.trackURL(for: recording, track: speaker.track) else {
                return false
            }
            do {
                guard
                    let extracted = try await VoiceprintExtractor.extractEmbedding(
                        forSpeakerID: speaker.id, in: recording, trackURL: trackURL)
                else { return false }
                embedding = extracted
                await persist(
                    recording.updatingSpeakerEmbedding(withID: speaker.id, embedding: extracted),
                    from: recording)
            } catch {
                log.warning("On-demand voiceprint extraction failed: \(error.localizedDescription)")
                errorMessage = error.localizedDescription
                return false
            }
        }

        var updated = voiceprints
        guard updated.enroll(name: targetName, embedding: embedding) != nil else { return false }
        do {
            try await voiceprintStore.save(updated)
            voiceprints = updated
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func renameVoiceprint(id: UUID, to newName: String) async {
        var updated = voiceprints
        updated.rename(id: id, to: newName)
        guard updated != voiceprints else { return }
        do {
            try await voiceprintStore.save(updated)
            voiceprints = updated
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteVoiceprint(id: UUID) async {
        var updated = voiceprints
        updated.delete(id: id)
        guard updated != voiceprints else { return }
        do {
            try await voiceprintStore.save(updated)
            voiceprints = updated
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Applies saved voiceprints to `recording`'s speakers and persists any matched renames.
    @discardableResult
    func applyVoiceprints(to recording: Recording) async -> Int {
        let (updated, count) = recording.applyingVoiceprints(voiceprints)
        guard count > 0 else { return 0 }
        await persist(updated, from: recording)
        return count
    }

    // MARK: - Transcript Undo / Redo

    func canUndo(for recording: Recording) -> Bool {
        editHistory.canUndo(for: recording.id)
    }

    func canRedo(for recording: Recording) -> Bool {
        editHistory.canRedo(for: recording.id)
    }

    func undoTranscriptEdit(for recording: Recording) async {
        guard let restored = editHistory.undo(current: recording) else { return }
        await persist(restored, from: recording)
    }

    func redoTranscriptEdit(for recording: Recording) async {
        guard let restored = editHistory.redo(current: recording) else { return }
        await persist(restored, from: recording)
    }

    /// Saves a transcript or speaker mutation while recording a pre-edit snapshot for `⌘Z`.
    private func persistTranscriptEdit(_ updated: Recording, from original: Recording) async {
        guard updated != original else { return }
        editHistory.record(previous: original)
        await persist(updated, from: original)
    }

    /// Renames one speaker within a recording and saves.
    ///
    /// This is how an in-person transcript gets a "나": the diarizer can separate the voices
    /// in a shared room but has no way to know which one is the person holding the Mac, so
    /// the user says which.
    func renameSpeaker(withID speakerID: String, in recording: Recording, to newName: String) async
    {
        await persistTranscriptEdit(
            recording.renamingSpeaker(withID: speakerID, to: newName), from: recording)
    }

    /// Corrects one segment's text and saves.
    ///
    /// No recognizer is perfect, and a transcript people act on has to be fixable without
    /// leaving the app.
    func updateSegment(withID segmentID: UUID, in recording: Recording, to newText: String) async {
        await persistTranscriptEdit(
            recording.updatingSegment(withID: segmentID, text: newText), from: recording)
    }

    /// Hands one segment to a different speaker.
    func assignSpeaker(
        withID id: String, toSegmentWithID segmentID: UUID, in recording: Recording
    ) async {
        await persistTranscriptEdit(
            recording.assigningSpeaker(withID: id, toSegmentWithID: segmentID), from: recording)
    }

    /// Hands one segment to a speaker who was not in the transcript until now.
    func assignNewSpeaker(
        named name: String, toSegmentWithID segmentID: UUID, in recording: Recording
    ) async {
        await persistTranscriptEdit(
            recording.assigningNewSpeaker(named: name, toSegmentWithID: segmentID),
            from: recording)
    }

    /// Splits one segment into two at a specific timestamp.
    func splitSegment(
        withID segmentID: UUID,
        in recording: Recording,
        atTime splitTime: TimeInterval,
        prefixText: String,
        suffixText: String
    ) async {
        await persistTranscriptEdit(
            recording.splittingSegment(
                withID: segmentID,
                atTime: splitTime,
                prefixText: prefixText,
                suffixText: suffixText),
            from: recording)
    }

    /// Splits one segment into two at a character offset.
    func splitSegment(
        withID segmentID: UUID,
        in recording: Recording,
        atCharacterOffset offset: Int
    ) async {
        await persistTranscriptEdit(
            recording.splittingSegment(withID: segmentID, atCharacterOffset: offset),
            from: recording)
    }

    /// Merges two segments into one.
    func mergeSegments(
        firstID: UUID,
        secondID: UUID,
        in recording: Recording
    ) async {
        await persistTranscriptEdit(
            recording.mergingSegments(firstID: firstID, secondID: secondID),
            from: recording)
    }

    /// Saves an edited copy, when it is actually a change.
    ///
    /// Shared by the speaker edits so they cannot drift apart in how they save — one writer,
    /// one refresh, one place for the error to surface.
    private func persist(_ updated: Recording, from original: Recording) async {
        guard updated != original else { return }
        do {
            try await store.save(updated)
            syncToMarkdownFolderIfEnabled(updated)
            await refreshRecordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Folds one speaker into another across a recording.
    ///
    /// The correction for the mistake diarization makes most: splitting one person in two. It
    /// cannot be undone from the diarizer's side — forcing a speaker count forces exactly that
    /// count — so it is undone here, in the transcript, where the user can see who is who.
    func mergeSpeaker(withID id: String, into targetID: String, in recording: Recording) async {
        await persistTranscriptEdit(
            recording.mergingSpeaker(withID: id, into: targetID), from: recording)
    }

    /// Transcribes and diarizes a stored recording again, using the settings as they are now.
    ///
    /// The audio is kept, so a recording whose transcript came out wrong is recoverable — and
    /// without this, it was not. Every adjustment to the engine, the vocabulary or the speaker
    /// count could only be tried by holding another meeting, which for a meeting that already
    /// happened is no answer at all.
    ///
    /// Replaces the transcript wholesale, including any hand-edited text and renamed speakers.
    /// That is the point of it, and it is why the caller confirms first.
    func reprocess(_ recording: Recording) async {
        guard phase == .idle else { return }

        let storedMicURL = await store.trackURL(for: recording, track: .microphone)
        let storedSystemURL = await store.trackURL(for: recording, track: .system)
        guard storedMicURL != nil || storedSystemURL != nil else {
            errorMessage = L10n.tr("이 녹음의 오디오 파일을 찾을 수 없어 다시 처리할 수 없습니다.")
            return
        }

        phase = .processing(stage: .preparingModels, fraction: 0)
        defer { phase = .idle }

        // If tracks were compressed to `.m4a`, decode temporary canonical WAVs so every
        // transcriber, echo detector, and diarizer receives identical 16 kHz mono PCM.
        var tempURLs: [URL] = []
        defer {
            for temp in tempURLs { try? FileManager.default.removeItem(at: temp) }
        }

        func canonicalURL(for stored: URL?) async throws -> URL? {
            guard let stored else { return nil }
            if stored.pathExtension.lowercased() == "wav" { return stored }
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("voicelog_reprocess_\(UUID().uuidString).wav")
            try await MediaImporter.convertToCanonicalTrack(from: stored, to: temp)
            tempURLs.append(temp)
            return temp
        }

        do {
            let micURL = try await canonicalURL(for: storedMicURL)
            let systemURL = try await canonicalURL(for: storedSystemURL)
            // Rebuilt from what is on disk rather than remembered: the duration recorded at capture
            // time is what the diagnosis should compare against, and it is already on the recording.
            let capture = CaptureResult(
                microphoneTrackURL: micURL, systemTrackURL: systemURL, duration: recording.duration)

            let processor = MeetingProcessor(
                engine: transcriptionEngine,
                // A recording made in one meeting mode is re-run under the mode selected now,
                // which is what makes a wrong choice at record time fixable afterwards.
                diarizesMicrophoneTrack: diarizesMicrophoneTrack,
                vocabulary: vocabulary,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                voiceprints: voiceprints)
            let output = try await processor.process(
                capture: capture, locale: Locale(identifier: localeIdentifier)
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.phase = .processing(stage: progress.stage, fraction: progress.fraction)
                }
            }

            var updated = recording
            updated.segments = output.segments
            updated.speakers = output.speakers
            // Follows the settings that produced this transcript, not the ones that produced
            // the last one — otherwise the recording would claim an engine it was not made with.
            updated.transcriptionEngine = transcriptionEngine
            updated.localeIdentifier = localeIdentifier
            updated.emptyTranscriptReason = diagnoseEmptyTranscript(
                output.segments, capture: capture)
            updated.speakerSeparationNote = await processor.speakerSeparationNote
            // Notes, translations, title and identity are the user's, not the recogniser's.
            try await store.save(updated)
            await refreshRecordings()
            selectedRecordingID = updated.id
        } catch {
            errorMessage = L10n.tr("recorder.error.reprocessFailed", error.localizedDescription)
            log.error("Reprocessing failed: \(error.localizedDescription)")
        }
    }

    /// How many times `search` appears in the transcript.
    ///
    /// Asked before replacing, so the button can say what it is about to do. Rewriting a whole
    /// transcript is not a thing to find out about after the fact.
    func matchCount(for search: String, in recording: Recording, caseSensitive: Bool = false) -> Int
    {
        TranscriptReplacement.matches(
            of: search, in: recording.segments, caseSensitive: caseSensitive
        ).count
    }

    /// Replaces every occurrence of `search` across the transcript.
    ///
    /// Goes through the same store as every other edit, for the same reason: one writer. Two
    /// objects saving their own copy of a recording is how an edited transcript gets quietly
    /// overwritten by a stale one.
    func replaceAll(
        _ search: String,
        with replacement: String,
        in recording: Recording,
        caseSensitive: Bool = false
    ) async {
        var updated = recording
        updated.segments = TranscriptReplacement.replacing(
            search, with: replacement, in: recording.segments, caseSensitive: caseSensitive)
        await persistTranscriptEdit(updated, from: recording)
    }

    /// Saves a model-generated summary or answer alongside the recording.
    ///
    /// Kept here rather than in `IntelligenceViewModel` so the recording store has exactly one
    /// writer. Two objects saving copies of the same recording is how an edited transcript
    /// gets silently overwritten by a stale one.
    func addNote(_ note: IntelligenceNote, to recording: Recording) async {
        let updated = recording.addingNote(note)
        do {
            try await store.save(updated)
            syncToMarkdownFolderIfEnabled(updated)
            await refreshRecordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteNote(withID id: UUID, from recording: Recording) async {
        let updated = recording.removingNote(withID: id)
        guard updated != recording else { return }
        do {
            try await store.save(updated)
            syncToMarkdownFolderIfEnabled(updated)
            await refreshRecordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Saves a translation beside the original transcript.
    func addTranslation(_ translation: TranslatedTranscript, to recording: Recording) async {
        do {
            try await store.save(recording.addingTranslation(translation))
            await refreshRecordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteTranslation(for languageIdentifier: String, from recording: Recording) async {
        let updated = recording.removingTranslation(for: languageIdentifier)
        guard updated != recording else { return }
        do {
            try await store.save(updated)
            await refreshRecordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePinned(_ recording: Recording) async {
        let updated = recording.togglingPinned()
        do {
            try await store.save(updated)
            await refreshRecordings()
            if showsPinnedOnly && !hasPinnedRecordings {
                showsPinnedOnly = false
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addTag(_ raw: String, to recording: Recording) async {
        let updated = recording.addingTag(raw)
        guard updated != recording else { return }
        do {
            try await store.save(updated)
            await refreshRecordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeTag(_ tag: String, from recording: Recording) async {
        let updated = recording.removingTag(tag)
        guard updated != recording else { return }
        do {
            try await store.save(updated)
            await refreshRecordings()
            if let filter = selectedTagFilter,
                !allTags.contains(where: { $0.localizedCaseInsensitiveCompare(filter) == .orderedSame })
            {
                selectedTagFilter = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Obsidian

    func setObsidianVault(_ url: URL?) {
        obsidianVaultURL = url
        UserDefaults.standard.set(url?.path, forKey: Self.obsidianVaultDefaultsKey)
    }

    /// Files the transcript into the vault and reports where it landed.
    ///
    /// Returns the note's URL so the caller can reveal it — an integration that writes a file
    /// somewhere and says nothing leaves the user to go looking for it.
    @discardableResult
    func sendToObsidian(_ recording: Recording) async -> URL? {
        guard let vault = obsidianVaultURL else {
            errorMessage = L10n.tr("Obsidian 볼트가 지정되지 않았습니다.")
            return nil
        }
        do {
            return try ObsidianExporter.write(recording, toVault: vault)
        } catch {
            errorMessage = error.localizedDescription
            log.error("Obsidian export failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Webhook

    func setWebhookURL(_ url: String) {
        webhookURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(webhookURL, forKey: Self.webhookDefaultsKey)
    }

    /// POSTs the transcript to the configured hook.
    @discardableResult
    func sendToWebhook(_ recording: Recording) async -> Bool {
        guard hasWebhook else {
            errorMessage = L10n.tr("웹훅 주소가 설정되지 않았습니다.")
            return false
        }
        do {
            _ = try await WebhookSender.send(recording, to: webhookURL)
            return true
        } catch {
            errorMessage = error.localizedDescription
            log.error("Webhook send failed: \(error.localizedDescription)")
            return false
        }
    }

    func trackURL(for recording: Recording, track: AudioTrack) async -> URL? {
        await store.trackURL(for: recording, track: track)
    }

    func markdown(for recording: Recording) -> String {
        MarkdownExporter.export(recording)
    }

    func transcript(for recording: Recording, as format: TranscriptFormat) -> String {
        TranscriptExporter.export(recording, as: format)
    }

    // MARK: - Import

    private struct ImportRequest {
        let url: URL
        let filename: String
        let title: String
        let createdAt: Date
    }

    func setVoiceMemosFolder(_ url: URL?) {
        voiceMemosFolderURL = url
        if let url {
            UserDefaults.standard.set(url.path, forKey: Self.voiceMemosFolderDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.voiceMemosFolderDefaultsKey)
        }
    }

    /// Imports selected Apple Voice Memos preserving their original titles and timestamps.
    func importVoiceMemos(_ items: [VoiceMemoItem]) async {
        let requests = items.map { item in
            ImportRequest(
                url: item.url,
                filename: item.filename,
                title: item.title,
                createdAt: item.createdAt)
        }
        await importRequests(requests)
    }

    /// Decodes existing audio or video files and runs them through the same pipeline as a
    /// recording, one after another.
    ///
    /// Sequential rather than concurrent on purpose: the transcription and diarization models
    /// are the bottleneck and neither is safe to drive from two tasks at once, so running
    /// files in parallel would be slower *and* incorrect.
    func importFiles(at urls: [URL]) async {
        let now = Date()
        let requests = urls.map { url in
            ImportRequest(
                url: url,
                filename: url.lastPathComponent,
                title: url.deletingPathExtension().lastPathComponent,
                createdAt: now)
        }
        await importRequests(requests)
    }

    private func importRequests(_ requests: [ImportRequest]) async {
        guard phase == .idle, !requests.isEmpty else { return }

        for item in requests {
            let filename = item.filename
            let id = UUID()
            phase = .importing(filename: item.title, fraction: 0)

            do {
                let directory = try await store.makeRecordingDirectory(id: id)
                let trackURL = directory.appendingPathComponent("source.wav")

                let duration = try await MediaImporter.convertToCanonicalTrack(
                    from: item.url, to: trackURL
                ) { [weak self] fraction in
                    Task { @MainActor in
                        self?.phase = .importing(filename: item.title, fraction: fraction)
                    }
                }

                // Persist before transcribing, for the same reason recordings are: the decoded
                // audio is the part that would be tedious to reproduce.
                var recording = Recording(
                    id: id,
                    title: item.title,
                    createdAt: item.createdAt,
                    duration: duration,
                    localeIdentifier: localeIdentifier,
                    transcriptionEngine: transcriptionEngine,
                    importedFilename: filename,
                    systemTrackFilename: trackURL.lastPathComponent)
                try await store.save(recording)
                await refreshRecordings()
                selectedRecordingID = id

                // An imported file has no "me" track — every voice in it is unknown, so the
                // system-track path (diarize, label 참석자 N) is the right one.
                let capture = CaptureResult(systemTrackURL: trackURL, duration: duration)
                let processor = MeetingProcessor(
                    engine: transcriptionEngine, vocabulary: vocabulary,
                    expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                    voiceprints: voiceprints)
                let output = try await processor.process(
                    capture: capture, locale: Locale(identifier: localeIdentifier)
                ) { [weak self] progress in
                    Task { @MainActor in
                        self?.phase = .processing(
                            stage: progress.stage, fraction: progress.fraction)
                    }
                }

                recording.segments = output.segments
                recording.speakers = output.speakers
                recording.emptyTranscriptReason = diagnoseEmptyTranscript(
                    output.segments, capture: capture)
                recording.speakerSeparationNote = await processor.speakerSeparationNote
                let ruleResult = AutoRuleEngine.apply(rules: autoRules, to: recording)
                recording = ruleResult.recording
                try await store.save(recording)

                if compressesAudioAfterTranscription {
                    recording = await AudioCompressor.compressTracks(for: recording, in: store)
                }
                syncToMarkdownFolderIfEnabled(recording)

                if !recording.segments.isEmpty, let hook = onTranscriptionCompleted {
                    let completed = recording
                    let rulePromptID = ruleResult.suggestedPromptID
                    Task { @MainActor in
                        await hook(completed, false, rulePromptID)
                    }
                }
            } catch {
                errorMessage = "\(item.title): \(error.localizedDescription)"
                log.error("Import failed for \(filename): \(error.localizedDescription)")
                try? await store.delete(id: id)
            }
        }

        phase = .idle
        await refreshRecordings()
    }

    // MARK: - Watch folder

    /// Points the watcher at `url`, or turns it off when `url` is `nil`.
    func setWatchFolder(_ url: URL?) {
        stopWatching()
        watchFolderURL = url
        UserDefaults.standard.set(url?.path, forKey: Self.watchFolderDefaultsKey)
        startWatching()
    }

    private func startWatching() {
        guard let directory = watchFolderURL, watchTask == nil else { return }
        let watcher = FolderWatcher(directory: directory)
        self.watcher = watcher

        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.watchInterval)
                guard !Task.isCancelled else { return }
                await self?.importSettledFiles(from: watcher)
            }
        }
    }

    private func stopWatching() {
        watchTask?.cancel()
        watchTask = nil
        watcher = nil
    }

    /// Imports whatever has finished arriving since the last poll.
    ///
    /// Skipped entirely while anything else is running. Recording is the case that matters:
    /// starting a transcription mid-meeting would compete for the same models and could make
    /// the recording itself stutter, and the files will still be there in five seconds.
    private func importSettledFiles(from watcher: FolderWatcher) async {
        guard phase == .idle else { return }

        let fresh = ledger.newFiles(among: await watcher.poll())
        guard !fresh.isEmpty else { return }

        isImportingFromWatchFolder = true
        defer { isImportingFromWatchFolder = false }

        await importFiles(at: fresh.map(\.url))

        // Recorded after the attempt, and whether or not it succeeded. Recording beforehand
        // would lose a file for good if the app quit mid-import; never recording a failure
        // would retry a corrupt file every five seconds, forever.
        for file in fresh { ledger.record(file) }
        persistLedger()
    }

    private func persistLedger() {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        UserDefaults.standard.set(data, forKey: Self.ledgerDefaultsKey)
    }

    // MARK: - Import from a URL

    /// Whether `yt-dlp` is installed, so the UI can explain its absence rather than fail later.
    var isYouTubeToolAvailable: Bool { YouTubeImporter.isAvailable }

    /// Downloads the audio behind `url` and runs it through the same pipeline as any other file.
    ///
    /// The download is a separate phase from the import because it is the slow, network-bound
    /// part and the one most likely to fail — showing "가져오는 중" while a 40-minute talk
    /// downloads would misreport where the time is going and where an error came from.
    func importFromURL(_ url: String) async {
        guard phase == .idle else { return }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        phase = .importing(filename: L10n.tr("다운로드 중…"), fraction: 0)
        let downloaded: URL
        do {
            downloaded = try await YouTubeImporter.download(trimmed) { [weak self] fraction in
                Task { @MainActor in
                    self?.phase = .importing(filename: L10n.tr("다운로드 중…"), fraction: fraction)
                }
            }
        } catch {
            phase = .idle
            errorMessage = error.localizedDescription
            log.error("URL import failed: \(error.localizedDescription)")
            return
        }

        phase = .idle
        await importFiles(at: [downloaded])
        // The temporary directory holds only this download; the audio now lives in the library.
        try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent())
    }

    private func refreshRecordings() async {
        do {
            recordings = try await store.list()
            SpotlightIndexer.index(recordings)
        } catch {
            errorMessage = error.localizedDescription
            log.error("Failed to list recordings: \(error.localizedDescription)")
        }
    }

    // MARK: - Recording Health & Auto-Stop

    private var currentHealthConfig: RecordingHealthConfig {
        RecordingHealthConfig(
            capturesMicrophone: capturesMicrophone,
            capturesSystemAudio: capturesSystemAudio,
            warnsOnAudioSilence: warnsOnAudioSilence,
            autoStopSilenceDuration: TimeInterval(max(0, autoStopSilenceMinutes) * 60),
            remindsOnCalendarEnd: remindsOnCalendarEnd)
    }

    func dismissHealthWarning() {
        if let warning = healthWarning {
            healthMonitor?.dismissWarning(warning)
        }
        healthWarning = nil
    }

    func snoozeAutoStop() {
        healthMonitor?.snoozeAutoStop()
        autoStopCountdown = nil
    }

    func dismissCalendarEndReminder() {
        healthMonitor?.markCalendarEndReminded()
        calendarEndReminderTitle = nil
    }

    func dismissAutoStopNotice() {
        autoStopNotice = nil
    }

    func dismissPreviousMeetingContext() {
        previousMeetingContext = nil
    }

    func copyPreviousMeetingContextToLiveMemo() {
        guard let ctx = previousMeetingContext else { return }
        let snippet = ctx.formattedMemoSnippet()
        guard !snippet.isEmpty else { return }
        if liveMemoDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            liveMemoDraft = snippet + "\n\n"
        } else {
            liveMemoDraft += "\n\n" + snippet
        }
    }

    func togglePreviousMeetingActionItem(withID itemID: UUID) async {
        guard let prev = previousMeetingContext?.previousRecording else { return }
        let current = recordings.first(where: { $0.id == prev.id }) ?? prev
        await toggleActionItem(withID: itemID, in: current)
        if let updated = recordings.first(where: { $0.id == prev.id }) {
            let open = updated.actionItemList.filter { !$0.isCompleted }
            previousMeetingContext = RecurringMeetingMatch(
                previousRecording: updated,
                openActionItems: open,
                latestSummaryExcerpt: previousMeetingContext?.latestSummaryExcerpt)
        }
    }

    /// Sets or clears a semantic highlight color on one transcript segment.
    func setHighlight(
        _ color: HighlightColor?,
        forSegmentWithID segmentID: UUID,
        in recording: Recording
    ) async {
        await persistTranscriptEdit(
            recording.settingHighlight(color, forSegmentWithID: segmentID),
            from: recording)
    }

    // MARK: - Crash Recovery

    /// Recovers an unfinished recording folder found on disk by saving its `meta.json` and
    /// running the full offline transcription and diarization pipeline.
    func recoverOrphanedRecording(_ orphan: OrphanedRecording) async {
        guard phase == .idle else { return }
        orphanedRecordings.removeAll { $0.id == orphan.id }

        let initialTitle = Recording.defaultTitle(for: orphan.createdAt)
        var recording = Recording(
            id: orphan.id,
            title: initialTitle,
            createdAt: orphan.createdAt,
            duration: orphan.estimatedDuration,
            localeIdentifier: localeIdentifier,
            transcriptionEngine: transcriptionEngine,
            microphoneTrackFilename: orphan.microphoneTrackURL?.lastPathComponent,
            systemTrackFilename: orphan.systemTrackURL?.lastPathComponent)

        do {
            try await store.save(recording)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        await refreshRecordings()
        selectedRecordingID = recording.id

        phase = .processing(stage: .preparingModels, fraction: 0)
        do {
            let capture = CaptureResult(
                microphoneTrackURL: orphan.microphoneTrackURL,
                systemTrackURL: orphan.systemTrackURL,
                duration: orphan.estimatedDuration)
            let processor = MeetingProcessor(
                engine: transcriptionEngine,
                diarizesMicrophoneTrack: orphan.systemTrackURL == nil && diarizesMicrophoneTrack,
                vocabulary: vocabulary,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                voiceprints: voiceprints)
            let output = try await processor.process(
                capture: capture, locale: Locale(identifier: localeIdentifier)
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.phase = .processing(stage: progress.stage, fraction: progress.fraction)
                }
            }
            recording.segments = output.segments
            recording.speakers = output.speakers
            recording.emptyTranscriptReason = diagnoseEmptyTranscript(
                output.segments, capture: capture)
            recording.speakerSeparationNote = await processor.speakerSeparationNote
            try await store.save(recording)

            if compressesAudioAfterTranscription {
                recording = await AudioCompressor.compressTracks(for: recording, in: store)
            }
            syncToMarkdownFolderIfEnabled(recording)
        } catch {
            errorMessage = L10n.tr("recorder.error.processingFailed", error.localizedDescription)
            log.error("Crash recovery processing failed: \(error.localizedDescription)")
        }

        phase = .idle
        await refreshRecordings()
        selectedRecordingID = recording.id

        if !recording.segments.isEmpty, let hook = onTranscriptionCompleted {
            let completed = recording
            Task { @MainActor in
                await hook(completed, true, nil)
            }
        }
    }

    func discardOrphanedRecording(_ orphan: OrphanedRecording) {
        orphanedRecordings.removeAll { $0.id == orphan.id }
        try? CrashRecoveryScanner.discard(orphan)
    }

    // MARK: - Auto-Classification Rules

    func addAutoRule(_ rule: AutoClassificationRule) {
        guard rule.isValid else { return }
        autoRules.append(rule)
    }

    func toggleAutoRule(id: UUID) {
        guard let idx = autoRules.firstIndex(where: { $0.id == id }) else { return }
        autoRules[idx].isEnabled.toggle()
    }

    func deleteAutoRule(id: UUID) {
        autoRules.removeAll { $0.id == id }
    }

    @discardableResult
    func applyAutoRulesToAllRecordings() async -> Int {
        guard !autoRules.isEmpty else { return 0 }
        var updatedCount = 0
        for rec in recordings {
            let result = AutoRuleEngine.apply(rules: autoRules, to: rec)
            guard result.recording != rec else { continue }
            do {
                try await store.save(result.recording)
                syncToMarkdownFolderIfEnabled(result.recording)
                updatedCount += 1
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        if updatedCount > 0 {
            await refreshRecordings()
        }
        return updatedCount
    }

    // MARK: - Custom / iCloud Library Storage Root

    /// Switches VoiceLog's active library root (nil resets to default Application Support),
    /// optionally migrating existing recordings & voiceprints to the new location.
    @discardableResult
    func setLibraryRoot(_ newRoot: URL?, migrateExisting: Bool) async -> Int {
        let target = newRoot ?? RecordingStore.defaultRootURL
        let current = libraryRootURL
        guard target.standardizedFileURL != current.standardizedFileURL else { return 0 }

        isRunningStorageOperation = true
        defer { isRunningStorageOperation = false }

        var migrated = 0
        if migrateExisting {
            do {
                migrated = try await Task.detached(priority: .utility) {
                    try RecordingStore.migrateLibrary(from: current, to: target)
                }.value
            } catch {
                errorMessage = error.localizedDescription
                return 0
            }
        }

        if let newRoot,
            newRoot.standardizedFileURL != RecordingStore.defaultRootURL.standardizedFileURL
        {
            UserDefaults.standard.set(
                newRoot.path, forKey: RecordingStore.customLibraryRootDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: RecordingStore.customLibraryRootDefaultsKey)
        }

        libraryRootURL = RecordingStore.resolvedRootURL()
        store = RecordingStore(rootDirectory: libraryRootURL)
        voiceprintStore = VoiceprintStore(
            fileURL: libraryRootURL.appendingPathComponent("voiceprints.json", isDirectory: false))
        selectedRecordingID = nil
        voiceprints = await voiceprintStore.load()
        await refreshRecordings()
        await refreshStorageSummary()
        return migrated
    }

    // MARK: - Audio Clip Export & Trim

    /// Exports one segment's audio span (with slight padding) as an `.m4a` or `.wav` clip.
    @discardableResult
    func exportAudioClip(
        for segment: TranscriptSegment,
        in recording: Recording,
        to destinationURL: URL
    ) async -> Bool {
        guard let trackURL = await store.trackURL(for: recording, track: segment.track),
            FileManager.default.fileExists(atPath: trackURL.path)
        else {
            errorMessage = AudioClipEditor.ClipError.noAudioTracks.localizedDescription
            return false
        }
        let paddedStart = max(0, segment.range.start - 0.15)
        let paddedEnd = min(
            max(recording.duration, segment.range.end),
            segment.range.end + 0.25)
        do {
            _ = try await AudioClipEditor.exportClip(
                from: trackURL,
                start: paddedStart,
                end: paddedEnd,
                to: destinationURL)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Trims all audio tracks of `recording` to `[start, end]` and shifts timestamps.
    @discardableResult
    func trimRecording(
        _ recording: Recording,
        start: TimeInterval,
        end: TimeInterval
    ) async -> Bool {
        do {
            let updated = try await AudioClipEditor.trimRecording(
                recording, in: store, keepingStart: start, keepingEnd: end)
            syncToMarkdownFolderIfEnabled(updated)
            await refreshRecordings()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Storage Management & Backup / Restore

    func refreshStorageSummary(olderThanDays: Int = 30) async {
        storageSummary = await LibraryStorageManager.analyze(
            recordings: recordings, in: store, olderThanDays: olderThanDays)
    }

    @discardableResult
    func compressAllWAVRecordings() async -> Int {
        guard !isRunningStorageOperation else { return 0 }
        isRunningStorageOperation = true
        defer { isRunningStorageOperation = false }
        let ids = Set(recordings.map(\.id))
        let count = await compressRecordings(withIDs: ids)
        await refreshStorageSummary()
        return count
    }

    @discardableResult
    func deleteAudioOlderThan(days: Int = 30) async -> (cleanedCount: Int, freedBytes: Int64) {
        guard !isRunningStorageOperation else { return (0, 0) }
        isRunningStorageOperation = true
        defer { isRunningStorageOperation = false }
        do {
            let result = try await LibraryStorageManager.deleteAudioOlderThan(
                days: days, in: store)
            await refreshRecordings()
            await refreshStorageSummary()
            return result
        } catch {
            errorMessage = error.localizedDescription
            return (0, 0)
        }
    }

    @discardableResult
    func createLibraryBackup(to zipURL: URL) async -> Int? {
        guard !isRunningStorageOperation else { return nil }
        isRunningStorageOperation = true
        defer { isRunningStorageOperation = false }
        do {
            return try await LibraryStorageManager.createBackupArchive(from: store, to: zipURL)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func restoreLibraryBackup(from zipURL: URL) async -> Int? {
        guard !isRunningStorageOperation else { return nil }
        isRunningStorageOperation = true
        defer { isRunningStorageOperation = false }
        do {
            let count = try await LibraryStorageManager.restoreBackupArchive(
                from: zipURL, into: store)
            voiceprints = await voiceprintStore.load()
            await refreshRecordings()
            await refreshStorageSummary()
            return count
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func evaluateHealthTick(delta: TimeInterval, levels: AudioLevels) {
        guard var monitor = healthMonitor else { return }
        let snapshot = monitor.tick(
            delta: delta,
            levels: levels,
            isPaused: phase == .paused,
            now: Date(),
            meetingEndDate: activeCalendarMeeting?.endDate)
        healthMonitor = monitor

        healthWarning = snapshot.warning
        autoStopCountdown = snapshot.autoStopCountdown

        if snapshot.shouldRemindCalendarEnd, let meeting = activeCalendarMeeting {
            calendarEndReminderTitle = meeting.title
            postLocalNotification(
                id: "voicelog-calendar-end-\(meeting.id)",
                title: L10n.tr("health.calendarEnd.notifTitle"),
                body: L10n.tr("health.calendarEnd.notifBody", meeting.title))
        }

        if snapshot.shouldAutoStop {
            let mins = max(1, autoStopSilenceMinutes)
            autoStopNotice = L10n.tr("health.autoStop.completedNotice", mins)
            postLocalNotification(
                id: "voicelog-autostop-\(UUID().uuidString)",
                title: L10n.tr("health.autoStop.notifTitle"),
                body: L10n.tr("health.autoStop.notifBody", mins))
            Task { [weak self] in
                await self?.stopRecording()
            }
        }
    }

    private static var canUseUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private func requestNotificationPermissionIfBundled() {
        guard Self.canUseUserNotifications else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
        }
    }

    private func postLocalNotification(id: String, title: String, body: String) {
        guard Self.canUseUserNotifications else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
            else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    // MARK: - Elapsed-time ticker

    private func startTicking(_ session: CaptureSession) {
        tickTask = Task { [weak self] in
            var lastTick = Date()
            while !Task.isCancelled {
                let seconds = await session.elapsed
                let levels = await session.currentLevels
                let now = Date()
                let delta = min(max(0, now.timeIntervalSince(lastTick)), 1.0)
                lastTick = now
                await MainActor.run {
                    guard let self else { return }
                    self.elapsed = seconds
                    self.audioLevels = levels
                    self.evaluateHealthTick(delta: delta, levels: levels)
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stopTicking() {
        tickTask?.cancel()
        tickTask = nil
    }
}

extension MeetingProcessor.Stage {
    var localizedDescription: String {
        switch self {
        case .preparingModels: return L10n.tr("모델 준비 중…")
        case .transcribingMicrophone: return L10n.tr("내 음성 전사 중…")
        case .transcribingSystemAudio: return L10n.tr("상대 음성 전사 중…")
        case .identifyingSpeakers: return L10n.tr("화자 분리 중…")
        case .assembling: return L10n.tr("정리 중…")
        }
    }
}
