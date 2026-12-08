import Foundation

/// A local read-only Model Context Protocol (MCP) JSON-RPC 2.0 server over stdio.
///
/// Exposes VoiceLog's local `RecordingStore` so AI assistants such as Claude Code, Claude
/// Desktop, and Cursor can list, search, and read transcripts and AI notes across all meetings
/// without requiring an embedded RAG stack or cloud sync.
public actor MCPServer {

    public static let serverName = "voicelog-mcp"
    public static let serverVersion = "2.0.0"
    public static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let store: RecordingStore

    public init(store: RecordingStore = RecordingStore()) {
        self.store = store
    }

    /// Processes a single newline-delimited JSON-RPC 2.0 message and returns the encoded
    /// JSON response line, or `nil` for JSON-RPC notifications that require no reply.
    public func handleLine(_ line: String) async -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let data = trimmed.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return encodeJSON(errorResponse(id: nil, code: -32700, message: "Parse error"))
        }

        let id = object["id"]
        guard let method = object["method"] as? String else {
            guard id != nil else { return nil }
            return encodeJSON(errorResponse(id: id, code: -32600, message: "Invalid Request"))
        }

        // JSON-RPC notifications omit `id` and expect no response.
        if id == nil {
            return nil
        }

        let params = object["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let version =
                (requested != nil && Self.supportedProtocolVersions.contains(requested!))
                ? requested!
                : Self.supportedProtocolVersions[0]
            let result: [String: Any] = [
                "protocolVersion": version,
                "capabilities": [
                    "tools": [:]
                ],
                "serverInfo": [
                    "name": Self.serverName,
                    "version": Self.serverVersion,
                ],
            ]
            return encodeJSON(successResponse(id: id, result: result))

        case "ping":
            return encodeJSON(successResponse(id: id, result: [:]))

        case "tools/list":
            return encodeJSON(successResponse(id: id, result: ["tools": toolDefinitions]))

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeJSON(
                    errorResponse(id: id, code: -32602, message: "Missing tool name"))
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let toolResult = await callTool(name: name, arguments: arguments)
            return encodeJSON(successResponse(id: id, result: toolResult))

        default:
            return encodeJSON(
                errorResponse(id: id, code: -32601, message: "Method not found: \(method)"))
        }
    }

    // MARK: - Tool Dispatch

    private func callTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        do {
            switch name {
            case "list_recordings":
                return try await toolListRecordings(arguments: arguments)
            case "search_recordings":
                return try await toolSearchRecordings(arguments: arguments)
            case "get_recording":
                return try await toolGetRecording(arguments: arguments)
            case "get_transcript":
                return try await toolGetTranscript(arguments: arguments)
            case "get_notes":
                return try await toolGetNotes(arguments: arguments)
            case "get_recent_summary":
                return try await toolGetRecentSummary(arguments: arguments)
            case "list_action_items":
                return try await toolListActionItems(arguments: arguments)
            case "add_action_item":
                return try await toolAddActionItem(arguments: arguments)
            case "toggle_action_item":
                return try await toolToggleActionItem(arguments: arguments)
            case "list_highlights":
                return try await toolListHighlights(arguments: arguments)
            default:
                return toolError("Unknown tool: \(name)")
            }
        } catch {
            return toolError(error.localizedDescription)
        }
    }

    private func toolListRecordings(arguments: [String: Any]) async throws -> [String: Any] {
        let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = (arguments["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let speaker = (arguments["speaker"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let afterDate = parseDateArg(arguments["after"])
        let beforeDate = parseDateArg(arguments["before"])
        let pinnedOnly = boolArg(arguments["pinned_only"]) ?? false
        let limit = min(max(intArg(arguments["limit"]) ?? 20, 1), 100)

        let all = try await store.list()
        let baseFiltered = RecordingSearch.filter(
            all, query: query, tag: tag, pinnedOnly: pinnedOnly)
        let filtered = applyAdvancedFilters(
            baseFiltered, speaker: speaker, after: afterDate, before: beforeDate)
        let slice = Array(filtered.prefix(limit))

        let items: [[String: Any]] = slice.map { rec in
            [
                "id": rec.id.uuidString,
                "title": rec.title,
                "created_at": isoDate(rec.createdAt),
                "duration_seconds": Int(rec.duration.rounded()),
                "locale": rec.localeIdentifier,
                "speakers": rec.speakers.map(\.displayName),
                "is_pinned": rec.pinned,
                "tags": rec.tagList,
                "segment_count": rec.segments.count,
                "note_count": (rec.notes ?? []).count,
                "translations": (rec.translations ?? []).map(\.languageIdentifier),
                "preview": previewLine(for: rec),
            ]
        }

        let payload: [String: Any] = [
            "total": filtered.count,
            "returned": items.count,
            "recordings": items,
        ]
        return toolJSON(payload)
    }

    private func toolSearchRecordings(arguments: [String: Any]) async throws -> [String: Any] {
        let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return toolError("Missing required argument: query")
        }
        let tag = (arguments["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let speaker = (arguments["speaker"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let afterDate = parseDateArg(arguments["after"])
        let beforeDate = parseDateArg(arguments["before"])
        let pinnedOnly = boolArg(arguments["pinned_only"]) ?? false
        let limit = min(max(intArg(arguments["limit"]) ?? 10, 1), 50)

        let all = try await store.list()
        let baseMatches = RecordingSearch.filter(
            all, query: query, tag: tag, pinnedOnly: pinnedOnly)
        let matches = applyAdvancedFilters(
            baseMatches, speaker: speaker, after: afterDate, before: beforeDate)
        let slice = Array(matches.prefix(limit))

        let results: [[String: Any]] = slice.map { rec in
            let hitIDs = RecordingSearch.matchingSegmentIDs(in: rec, query: query)
            let snippets: [[String: Any]] = rec.segments
                .filter { hitIDs.contains($0.id) }
                .prefix(5)
                .map { seg in
                    [
                        "start_seconds": Int(seg.range.start.rounded()),
                        "speaker": rec.displayName(forSpeakerID: seg.speakerID),
                        "text": seg.text,
                    ]
                }
            let matchingNotes: [[String: Any]] = (rec.notes ?? [])
                .filter {
                    $0.titleMatchesOrTextContains(query)
                }
                .prefix(2)
                .map { note in
                    [
                        "prompt_title": note.promptTitle,
                        "text": String(note.text.prefix(400)),
                    ]
                }

            return [
                "id": rec.id.uuidString,
                "title": rec.title,
                "created_at": isoDate(rec.createdAt),
                "duration_seconds": Int(rec.duration.rounded()),
                "speakers": rec.speakers.map(\.displayName),
                "is_pinned": rec.pinned,
                "tags": rec.tagList,
                "matching_segments": snippets,
                "matching_notes": matchingNotes,
            ]
        }

        return toolJSON([
            "query": query,
            "total_matches": matches.count,
            "results": results,
        ])
    }

    private func toolGetRecording(arguments: [String: Any]) async throws -> [String: Any] {
        guard let idString = arguments["id"] as? String, let uuid = UUID(uuidString: idString) else {
            return toolError("Invalid or missing UUID argument: id")
        }
        let rec = try await store.load(id: uuid)
        let micPath = await store.trackURL(for: rec, track: .microphone)?.path
        let sysPath = await store.trackURL(for: rec, track: .system)?.path

        let notes: [[String: Any]] = (rec.notes ?? []).map { note in
            [
                "id": note.id.uuidString,
                "prompt_title": note.promptTitle,
                "created_at": isoDate(note.createdAt),
                "model": note.model,
                "text": note.text,
            ]
        }

        var payload: [String: Any] = [
            "id": rec.id.uuidString,
            "title": rec.title,
            "created_at": isoDate(rec.createdAt),
            "duration_seconds": Int(rec.duration.rounded()),
            "locale": rec.localeIdentifier,
            "speakers": rec.speakers.map { ["id": $0.id, "name": $0.displayName] },
            "is_pinned": rec.pinned,
            "tags": rec.tagList,
            "segment_count": rec.segments.count,
            "notes": notes,
            "translations": (rec.translations ?? []).map(\.languageIdentifier),
        ]
        if let micPath { payload["microphone_audio_path"] = micPath }
        if let sysPath { payload["system_audio_path"] = sysPath }
        return toolJSON(payload)
    }

    private func toolGetTranscript(arguments: [String: Any]) async throws -> [String: Any] {
        guard let idString = arguments["id"] as? String, let uuid = UUID(uuidString: idString) else {
            return toolError("Invalid or missing UUID argument: id")
        }
        var rec = try await store.load(id: uuid)

        if let lang = arguments["translation_language"] as? String, !lang.isEmpty {
            guard let translation = rec.translation(for: lang) else {
                return toolError("No translation found for language: \(lang)")
            }
            rec = rec.applyingTranslation(translation)
        }

        let formatName = (arguments["format"] as? String ?? "markdown").lowercased()
        let format: TranscriptFormat = switch formatName {
        case "text", "txt", "plaintext": .plainText
        case "srt": .srt
        case "vtt": .vtt
        case "json": .json
        case "csv": .csv
        default: .markdown
        }

        let exported = TranscriptExporter.export(rec, as: format)
        return toolText(exported)
    }

    private func toolGetNotes(arguments: [String: Any]) async throws -> [String: Any] {
        guard let idString = arguments["id"] as? String, let uuid = UUID(uuidString: idString) else {
            return toolError("Invalid or missing UUID argument: id")
        }
        let rec = try await store.load(id: uuid)
        let notes = rec.notes ?? []
        let items: [[String: Any]] = notes.map { note in
            [
                "id": note.id.uuidString,
                "prompt_title": note.promptTitle,
                "created_at": isoDate(note.createdAt),
                "model": note.model,
                "text": note.text,
            ]
        }
        return toolJSON([
            "recording_id": rec.id.uuidString,
            "title": rec.title,
            "notes": items,
        ])
    }

    private func toolGetRecentSummary(arguments: [String: Any]) async throws -> [String: Any] {
        let count = min(max(intArg(arguments["count"]) ?? 5, 1), 20)
        let recent = Array(try await store.list().prefix(count))

        let digest: [[String: Any]] = recent.map { rec in
            var entry: [String: Any] = [
                "id": rec.id.uuidString,
                "title": rec.title,
                "created_at": isoDate(rec.createdAt),
                "duration_seconds": Int(rec.duration.rounded()),
                "speakers": rec.speakers.map(\.displayName),
                "is_pinned": rec.pinned,
                "tags": rec.tagList,
            ]
            if let latestNote = (rec.notes ?? []).first {
                entry["latest_note_title"] = latestNote.promptTitle
                entry["latest_note"] = latestNote.text
            } else {
                let opening = rec.segments.prefix(5).map {
                    "\(rec.displayName(forSpeakerID: $0.speakerID)): \($0.text)"
                }.joined(separator: "\n")
                entry["opening_transcript"] = opening
            }
            return entry
        }

        return toolJSON([
            "count": digest.count,
            "meetings": digest,
        ])
    }

    private func toolListActionItems(arguments: [String: Any]) async throws -> [String: Any] {
        let statusFilter = (arguments["status"] as? String ?? "open").lowercased()
        let ownerFilter = (arguments["owner"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let recordings: [Recording]
        if let idStr = arguments["recording_id"] as? String, !idStr.isEmpty {
            guard let uuid = UUID(uuidString: idStr) else {
                return toolError("Invalid UUID argument: recording_id")
            }
            recordings = [try await store.load(id: uuid)]
        } else {
            recordings = try await store.list()
        }

        var items: [[String: Any]] = []
        for rec in recordings {
            for item in rec.actionItemList {
                switch statusFilter {
                case "open": if item.isCompleted { continue }
                case "completed": if !item.isCompleted { continue }
                default: break
                }
                if let ownerFilter, !ownerFilter.isEmpty {
                    guard item.owner?.localizedCaseInsensitiveContains(ownerFilter) == true else {
                        continue
                    }
                }
                var entry: [String: Any] = [
                    "item_id": item.id.uuidString,
                    "recording_id": rec.id.uuidString,
                    "recording_title": rec.title,
                    "text": item.text,
                    "is_completed": item.isCompleted,
                    "created_at": isoDate(item.createdAt),
                ]
                if let owner = item.owner { entry["owner"] = owner }
                if let due = item.dueDateText { entry["due_date"] = due }
                items.append(entry)
            }
        }

        return toolJSON([
            "count": items.count,
            "status": statusFilter,
            "action_items": items,
        ])
    }

    private func toolAddActionItem(arguments: [String: Any]) async throws -> [String: Any] {
        guard let idStr = arguments["recording_id"] as? String, let uuid = UUID(uuidString: idStr)
        else {
            return toolError("Invalid or missing UUID argument: recording_id")
        }
        let text = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return toolError("Missing required argument: text")
        }
        let owner = arguments["owner"] as? String
        let due = arguments["due_date"] as? String

        let rec = try await store.load(id: uuid)
        let updated = rec.addingActionItem(text: text, owner: owner, dueDateText: due)
        try await store.save(updated)
        let created = updated.actionItemList.last

        return toolJSON([
            "recording_id": updated.id.uuidString,
            "item_id": created?.id.uuidString ?? "",
            "text": created?.text ?? text,
            "owner": created?.owner ?? "",
            "due_date": created?.dueDateText ?? "",
            "is_completed": created?.isCompleted ?? false,
        ])
    }

    private func toolToggleActionItem(arguments: [String: Any]) async throws -> [String: Any] {
        guard let recIDStr = arguments["recording_id"] as? String,
            let recUUID = UUID(uuidString: recIDStr)
        else {
            return toolError("Invalid or missing UUID argument: recording_id")
        }
        guard let itemIDStr = arguments["item_id"] as? String,
            let itemUUID = UUID(uuidString: itemIDStr)
        else {
            return toolError("Invalid or missing UUID argument: item_id")
        }

        var rec = try await store.load(id: recUUID)
        guard let current = rec.actionItemList.first(where: { $0.id == itemUUID }) else {
            return toolError("Action item not found: \(itemIDStr)")
        }

        let desired = boolArg(arguments["completed"])
        if let desired {
            if current.isCompleted != desired {
                rec = rec.togglingActionItem(withID: itemUUID)
                try await store.save(rec)
            }
        } else {
            rec = rec.togglingActionItem(withID: itemUUID)
            try await store.save(rec)
        }

        let finalItem = rec.actionItemList.first(where: { $0.id == itemUUID })
        return toolJSON([
            "recording_id": rec.id.uuidString,
            "item_id": itemUUID.uuidString,
            "text": finalItem?.text ?? current.text,
            "is_completed": finalItem?.isCompleted ?? !current.isCompleted,
        ])
    }

    private func toolListHighlights(arguments: [String: Any]) async throws -> [String: Any] {
        let colorFilter = (arguments["color"] as? String)?.lowercased()
        let recordings: [Recording]
        if let idStr = arguments["recording_id"] as? String, !idStr.isEmpty {
            guard let uuid = UUID(uuidString: idStr) else {
                return toolError("Invalid UUID argument: recording_id")
            }
            recordings = [try await store.load(id: uuid)]
        } else {
            recordings = try await store.list()
        }

        var highlights: [[String: Any]] = []
        var bookmarks: [[String: Any]] = []

        for rec in recordings {
            for seg in rec.highlightedSegments {
                if let colorFilter, !colorFilter.isEmpty, seg.highlight?.rawValue != colorFilter {
                    continue
                }
                highlights.append([
                    "recording_id": rec.id.uuidString,
                    "recording_title": rec.title,
                    "segment_id": seg.id.uuidString,
                    "start_seconds": Int(seg.range.start.rounded()),
                    "speaker": rec.displayName(forSpeakerID: seg.speakerID),
                    "color": seg.highlight?.rawValue ?? "yellow",
                    "text": seg.text,
                ])
            }
            for bm in rec.bookmarkList {
                bookmarks.append([
                    "recording_id": rec.id.uuidString,
                    "recording_title": rec.title,
                    "bookmark_id": bm.id.uuidString,
                    "time_seconds": Int(bm.time.rounded()),
                    "note": bm.note ?? "",
                ])
            }
        }

        return toolJSON([
            "highlight_count": highlights.count,
            "bookmark_count": bookmarks.count,
            "highlights": highlights,
            "bookmarks": bookmarks,
        ])
    }

    // MARK: - Tool Schema Definitions

    private var toolDefinitions: [[String: Any]] {
        [
            [
                "name": "list_recordings",
                "description": "List saved VoiceLog recordings newest-first, with optional keyword, tag, or pinned filtering.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": [
                            "type": "string",
                            "description": "Optional search query matching title, tags, speakers, transcript, or notes.",
                        ],
                        "tag": [
                            "type": "string",
                            "description": "Optional tag filter (with or without leading '#').",
                        ],
                        "speaker": [
                            "type": "string",
                            "description": "Optional speaker name filter (case-insensitive substring).",
                        ],
                        "after": [
                            "type": "string",
                            "description": "Optional ISO-8601 date or YYYY-MM-DD lower bound (inclusive).",
                        ],
                        "before": [
                            "type": "string",
                            "description": "Optional ISO-8601 date or YYYY-MM-DD upper bound (inclusive).",
                        ],
                        "pinned_only": [
                            "type": "boolean",
                            "description": "When true, return only pinned recordings.",
                        ],
                        "limit": [
                            "type": "integer",
                            "description": "Maximum number of recordings to return (1–100, default 20).",
                        ],
                    ],
                ],
            ],
            [
                "name": "search_recordings",
                "description": "Search across all VoiceLog meetings by keyword with optional tag, speaker, date range, or pinned filters.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": [
                            "type": "string",
                            "description": "Keyword or phrase to search across all recordings.",
                        ],
                        "tag": [
                            "type": "string",
                            "description": "Optional tag filter (with or without leading '#').",
                        ],
                        "speaker": [
                            "type": "string",
                            "description": "Optional speaker name filter (case-insensitive substring).",
                        ],
                        "after": [
                            "type": "string",
                            "description": "Optional ISO-8601 date or YYYY-MM-DD lower bound.",
                        ],
                        "before": [
                            "type": "string",
                            "description": "Optional ISO-8601 date or YYYY-MM-DD upper bound.",
                        ],
                        "pinned_only": [
                            "type": "boolean",
                            "description": "When true, search only within pinned recordings.",
                        ],
                        "limit": [
                            "type": "integer",
                            "description": "Maximum matching recordings to return (1–50, default 10).",
                        ],
                    ],
                    "required": ["query"],
                ],
            ],
            [
                "name": "get_recording",
                "description": "Get metadata, speakers, saved AI notes, available translations, and audio file paths for one recording.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": [
                            "type": "string",
                            "description": "Recording UUID from list_recordings or search_recordings.",
                        ]
                    ],
                    "required": ["id"],
                ],
            ],
            [
                "name": "get_transcript",
                "description": "Read the full transcript of a recording in markdown, text, json, srt, vtt, or csv format.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": [
                            "type": "string",
                            "description": "Recording UUID.",
                        ],
                        "format": [
                            "type": "string",
                            "enum": ["markdown", "text", "json", "srt", "vtt", "csv"],
                            "description": "Output format (default: markdown).",
                        ],
                        "translation_language": [
                            "type": "string",
                            "description": "Optional language code (e.g. 'en', 'ko') to read a saved translation instead of the original.",
                        ],
                    ],
                    "required": ["id"],
                ],
            ],
            [
                "name": "get_notes",
                "description": "Get all saved AI summaries and Q&A notes for a recording.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": [
                            "type": "string",
                            "description": "Recording UUID.",
                        ]
                    ],
                    "required": ["id"],
                ],
            ],
            [
                "name": "get_recent_summary",
                "description": "Get a compact digest of the most recent meetings (titles, dates, speakers, and latest AI summary or opening lines).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "count": [
                            "type": "integer",
                            "description": "Number of recent meetings to include (1–20, default 5).",
                        ]
                    ],
                ],
            ],
            [
                "name": "list_action_items",
                "description": "List action items across all meetings or for one recording, filterable by completion status and owner.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "recording_id": [
                            "type": "string",
                            "description": "Optional recording UUID to scope results to a single meeting.",
                        ],
                        "status": [
                            "type": "string",
                            "enum": ["open", "completed", "all"],
                            "description": "Filter by completion status (default: open).",
                        ],
                        "owner": [
                            "type": "string",
                            "description": "Optional owner name filter.",
                        ],
                    ],
                ],
            ],
            [
                "name": "add_action_item",
                "description": "Add a new action item to a VoiceLog recording and persist it locally.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "recording_id": [
                            "type": "string",
                            "description": "Recording UUID.",
                        ],
                        "text": [
                            "type": "string",
                            "description": "Action item description.",
                        ],
                        "owner": [
                            "type": "string",
                            "description": "Optional owner/assignee name.",
                        ],
                        "due_date": [
                            "type": "string",
                            "description": "Optional due date label.",
                        ],
                    ],
                    "required": ["recording_id", "text"],
                ],
            ],
            [
                "name": "toggle_action_item",
                "description": "Mark an action item completed or incomplete in a VoiceLog recording.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "recording_id": [
                            "type": "string",
                            "description": "Recording UUID.",
                        ],
                        "item_id": [
                            "type": "string",
                            "description": "Action item UUID from list_action_items.",
                        ],
                        "completed": [
                            "type": "boolean",
                            "description": "Optional explicit target completion state; omits to toggle.",
                        ],
                    ],
                    "required": ["recording_id", "item_id"],
                ],
            ],
            [
                "name": "list_highlights",
                "description": "List highlighted transcript segments and timestamp bookmarks across all meetings or one recording.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "recording_id": [
                            "type": "string",
                            "description": "Optional recording UUID.",
                        ],
                        "color": [
                            "type": "string",
                            "enum": ["yellow", "green", "blue", "pink"],
                            "description": "Optional highlight color filter.",
                        ],
                    ],
                ],
            ],
        ]
    }

    // MARK: - Helpers

    private func applyAdvancedFilters(
        _ recordings: [Recording],
        speaker: String?,
        after: Date?,
        before: Date?
    ) -> [Recording] {
        recordings.filter { rec in
            if let speaker, !speaker.isEmpty {
                let matched = rec.speakers.contains {
                    $0.displayName.localizedCaseInsensitiveContains(speaker)
                }
                if !matched { return false }
            }
            if let after, rec.createdAt < after { return false }
            if let before, rec.createdAt > before { return false }
            return true
        }
    }

    private func parseDateArg(_ value: Any?) -> Date? {
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: raw) { return d }
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        return dayFormatter.date(from: raw)
    }

    private func previewLine(for recording: Recording) -> String {
        recording.segments.first(where: {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.text ?? ""
    }

    private func isoDate(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private func intArg(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let num = value as? NSNumber { return num.intValue }
        return nil
    }

    private func boolArg(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let num = value as? NSNumber { return num.boolValue }
        return nil
    }

    private func toolText(_ text: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": text]],
            "isError": false,
        ]
    }

    private func toolJSON(_ value: [String: Any]) -> [String: Any] {
        let data =
            (try? JSONSerialization.data(
                withJSONObject: value, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        let text = String(data: data, encoding: .utf8) ?? "{}"
        return toolText(text)
    }

    private func toolError(_ message: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": message]],
            "isError": true,
        ]
    }

    private func successResponse(id: Any?, result: [String: Any]) -> [String: Any] {
        var dict: [String: Any] = ["jsonrpc": "2.0", "result": result]
        if let id { dict["id"] = id }
        return dict
    }

    private func errorResponse(id: Any?, code: Int, message: String) -> [String: Any] {
        var dict: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": message],
        ]
        dict["id"] = id ?? NSNull()
        return dict
    }

    private func encodeJSON(_ object: [String: Any]) -> String? {
        guard
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
            let string = String(data: data, encoding: .utf8)
        else { return nil }
        return string
    }
}

private extension IntelligenceNote {
    func titleMatchesOrTextContains(_ query: String) -> Bool {
        promptTitle.localizedCaseInsensitiveContains(query)
            || text.localizedCaseInsensitiveContains(query)
    }
}
