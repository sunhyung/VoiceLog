import Foundation

/// Per-recording bounded Undo/Redo stack for transcript and speaker edits (text edits, segment
/// split/merge, speaker rename/merge/reassign, find-and-replace, highlights).
public struct TranscriptEditHistory: Sendable {

    public struct Snapshot: Equatable, Sendable {
        public let speakers: [Speaker]
        public let segments: [TranscriptSegment]

        public init(from recording: Recording) {
            self.speakers = recording.speakers
            self.segments = recording.segments
        }

        public func applying(to recording: Recording) -> Recording {
            var copy = recording
            copy.speakers = speakers
            copy.segments = segments
            return copy
        }
    }

    public let maxDepth: Int
    private var undoStacks: [UUID: [Snapshot]] = [:]
    private var redoStacks: [UUID: [Snapshot]] = [:]

    public init(maxDepth: Int = 30) {
        self.maxDepth = max(1, maxDepth)
    }

    public func canUndo(for recordingID: UUID) -> Bool {
        !(undoStacks[recordingID]?.isEmpty ?? true)
    }

    public func canRedo(for recordingID: UUID) -> Bool {
        !(redoStacks[recordingID]?.isEmpty ?? true)
    }

    /// Records the pre-edit state of `recording`, clearing any redo branch.
    public mutating func record(previous recording: Recording) {
        let snap = Snapshot(from: recording)
        var stack = undoStacks[recording.id] ?? []
        if stack.last == snap { return }
        stack.append(snap)
        if stack.count > maxDepth {
            stack.removeFirst(stack.count - maxDepth)
        }
        undoStacks[recording.id] = stack
        redoStacks[recording.id] = []
    }

    /// Pops the previous snapshot and pushes `current` onto the redo stack.
    public mutating func undo(current recording: Recording) -> Recording? {
        guard var undoStack = undoStacks[recording.id], let previous = undoStack.popLast() else {
            return nil
        }
        undoStacks[recording.id] = undoStack

        var redoStack = redoStacks[recording.id] ?? []
        redoStack.append(Snapshot(from: recording))
        if redoStack.count > maxDepth {
            redoStack.removeFirst(redoStack.count - maxDepth)
        }
        redoStacks[recording.id] = redoStack

        return previous.applying(to: recording)
    }

    /// Pops the next redo snapshot and pushes `current` onto the undo stack.
    public mutating func redo(current recording: Recording) -> Recording? {
        guard var redoStack = redoStacks[recording.id], let next = redoStack.popLast() else {
            return nil
        }
        redoStacks[recording.id] = redoStack

        var undoStack = undoStacks[recording.id] ?? []
        undoStack.append(Snapshot(from: recording))
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
        undoStacks[recording.id] = undoStack

        return next.applying(to: recording)
    }

    public mutating func clear(for recordingID: UUID) {
        undoStacks.removeValue(forKey: recordingID)
        redoStacks.removeValue(forKey: recordingID)
    }
}
