import Foundation

/// A half-open span of time, in seconds, measured from the start of a recording.
public struct TimeRange: Codable, Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = max(start, end)
    }

    public var duration: TimeInterval { end - start }

    /// Seconds shared with `other`. Zero when the two spans are disjoint.
    public func overlap(with other: TimeRange) -> TimeInterval {
        max(0, min(end, other.end) - max(start, other.start))
    }

    public func contains(_ instant: TimeInterval) -> Bool {
        instant >= start && instant < end
    }
}

extension TimeRange: Comparable {
    public static func < (lhs: TimeRange, rhs: TimeRange) -> Bool {
        (lhs.start, lhs.end) < (rhs.start, rhs.end)
    }
}
