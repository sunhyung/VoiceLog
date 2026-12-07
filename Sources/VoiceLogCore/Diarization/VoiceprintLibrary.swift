import Foundation
import OSLog

/// Vector math utilities for WeSpeaker embeddings returned by FluidAudio's diarizer.
///
/// FluidAudio's per-speaker mean embeddings (`DiarizationResult.speakerDatabase`) are
/// averaged from unit-length chunk vectors without re-normalization, so every vector must
/// be L2-normalized before storage or cosine similarity comparison.
public enum VoiceprintMath {

    /// Returns the L2-normalized unit vector, or `nil` when `vector` is empty, zero-norm,
    /// or contains non-finite values.
    public static func normalize(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        var sumSquares: Double = 0
        for value in vector {
            guard value.isFinite else { return nil }
            let d = Double(value)
            sumSquares += d * d
        }
        let norm = sqrt(sumSquares)
        guard norm > 1e-8 else { return nil }
        return vector.map { Float(Double($0) / norm) }
    }

    /// Cosine similarity in `[-1, 1]` between two embeddings (normalizing both inputs safely).
    /// Returns `-1` when vectors differ in dimension or either vector is invalid.
    public static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard lhs.count == rhs.count,
            let a = normalize(lhs),
            let b = normalize(rhs)
        else { return -1 }

        var dot: Double = 0
        for i in 0..<a.count {
            dot += Double(a[i]) * Double(b[i])
        }
        return Float(min(1, max(-1, dot)))
    }

    /// Combines two same-dimension embeddings with positive weights and returns the
    /// L2-normalized centroid.
    public static func merge(
        existing: [Float],
        weight: Float,
        incoming: [Float],
        incomingWeight: Float
    ) -> [Float]? {
        guard existing.count == incoming.count,
            let a = normalize(existing),
            let b = normalize(incoming)
        else { return nil }

        let wA = max(0, Double(weight))
        let wB = max(0, Double(incomingWeight))
        guard wA + wB > 0 else { return nil }

        var combined = [Float](repeating: 0, count: a.count)
        for i in 0..<a.count {
            combined[i] = Float(Double(a[i]) * wA + Double(b[i]) * wB)
        }
        return normalize(combined)
    }
}

/// One enrolled person's voiceprint (L2-normalized WeSpeaker centroid) stored locally on Mac.
public struct VoiceprintProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// L2-normalized speaker embedding (256-dim WeSpeaker vector).
    public var embedding: [Float]
    /// How many meeting enrollments have been folded into `embedding`.
    public var sampleCount: Int
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        embedding: [Float],
        sampleCount: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.embedding = embedding
        self.sampleCount = max(1, sampleCount)
        self.updatedAt = updatedAt
    }
}

/// A matched speaker-to-profile pairing produced by ``VoiceprintLibrary``.
public struct VoiceprintMatch: Equatable, Sendable {
    public let speakerID: String
    public let profileID: UUID
    public let profileName: String
    public let similarity: Float

    public init(speakerID: String, profileID: UUID, profileName: String, similarity: Float) {
        self.speakerID = speakerID
        self.profileID = profileID
        self.profileName = profileName
        self.similarity = similarity
    }
}

/// Local library of enrolled speaker voiceprints with one-to-one cosine-similarity matching.
public struct VoiceprintLibrary: Codable, Equatable, Sendable {

    /// Conservative similarity floor for WeSpeaker embeddings: favors precision over recall
    /// so an unfamiliar participant stays anonymous rather than receiving a colleague's name.
    public static let defaultSimilarityThreshold: Float = 0.65

    public var profiles: [VoiceprintProfile]

    public init(profiles: [VoiceprintProfile] = []) {
        self.profiles = profiles
    }

    public func profile(named name: String) -> VoiceprintProfile? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return profiles.first {
            $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    /// Enrolls a speaker's embedding under `name`.
    ///
    /// If a profile with the same name (case-insensitive) already exists, folds the new vector
    /// into the existing centroid weighted by `sampleCount` so accuracy improves across meetings.
    @discardableResult
    public mutating func enroll(
        name: String,
        embedding: [Float],
        now: Date = Date()
    ) -> VoiceprintProfile? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let normalized = VoiceprintMath.normalize(embedding) else {
            return nil
        }

        if let index = profiles.firstIndex(where: {
            $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            var existing = profiles[index]
            if let merged = VoiceprintMath.merge(
                existing: existing.embedding,
                weight: Float(existing.sampleCount),
                incoming: normalized,
                incomingWeight: 1)
            {
                existing.embedding = merged
                existing.sampleCount += 1
                existing.name = trimmed
                existing.updatedAt = now
                profiles[index] = existing
                return existing
            }
            // Dimension mismatch (e.g. after a model upgrade): replace cleanly.
            existing.embedding = normalized
            existing.sampleCount = 1
            existing.name = trimmed
            existing.updatedAt = now
            profiles[index] = existing
            return existing
        }

        let created = VoiceprintProfile(
            name: trimmed, embedding: normalized, sampleCount: 1, updatedAt: now)
        profiles.append(created)
        profiles.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return created
    }

    public mutating func rename(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == id }) else {
            return
        }
        profiles[index].name = trimmed
        profiles[index].updatedAt = Date()
        profiles.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public mutating func delete(id: UUID) {
        profiles.removeAll { $0.id == id }
    }

    /// Matches speakers carrying embeddings against enrolled profiles using greedy 1-to-1
    /// assignment sorted by cosine similarity descending.
    ///
    /// One-to-one assignment guarantees that two distinct speakers in the same meeting are
    /// never both labeled with the same colleague's name.
    public func match(
        speakers: [Speaker],
        threshold: Float = defaultSimilarityThreshold
    ) -> [String: VoiceprintMatch] {
        guard !profiles.isEmpty else { return [:] }

        var candidates: [VoiceprintMatch] = []
        for speaker in speakers {
            guard speaker.id != Speaker.localUserID, let embedding = speaker.embedding else {
                continue
            }
            for profile in profiles {
                let similarity = VoiceprintMath.cosineSimilarity(embedding, profile.embedding)
                if similarity >= threshold {
                    candidates.append(
                        VoiceprintMatch(
                            speakerID: speaker.id,
                            profileID: profile.id,
                            profileName: profile.name,
                            similarity: similarity))
                }
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.similarity != rhs.similarity { return lhs.similarity > rhs.similarity }
            return lhs.speakerID < rhs.speakerID
        }

        var assignedSpeakers = Set<String>()
        var assignedProfiles = Set<UUID>()
        var result: [String: VoiceprintMatch] = [:]

        for candidate in candidates {
            guard !assignedSpeakers.contains(candidate.speakerID),
                !assignedProfiles.contains(candidate.profileID)
            else { continue }
            assignedSpeakers.insert(candidate.speakerID)
            assignedProfiles.insert(candidate.profileID)
            result[candidate.speakerID] = candidate
        }
        return result
    }

    /// Returns a copy of `speakers` with matched speakers renamed to their enrolled profile name.
    public func applyingMatches(
        to speakers: [Speaker],
        threshold: Float = defaultSimilarityThreshold
    ) -> [Speaker] {
        let matches = match(speakers: speakers, threshold: threshold)
        guard !matches.isEmpty else { return speakers }
        return speakers.map { speaker in
            guard let matched = matches[speaker.id] else { return speaker }
            var copy = speaker
            copy.displayName = matched.profileName
            return copy
        }
    }
}

/// Persists ``VoiceprintLibrary`` as a local JSON file under Application Support.
public actor VoiceprintStore {

    public let fileURL: URL
    private let log = Logger(subsystem: "app.voicelog", category: "VoiceprintStore")

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? FileManager.default.homeDirectoryForCurrentUser
            self.fileURL =
                appSupport
                .appendingPathComponent("VoiceLog", isDirectory: true)
                .appendingPathComponent("voiceprints.json", isDirectory: false)
        }
    }

    public func load() -> VoiceprintLibrary {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return VoiceprintLibrary()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(VoiceprintLibrary.self, from: data)
        } catch {
            log.warning("Failed to load voiceprints: \(error.localizedDescription)")
            return VoiceprintLibrary()
        }
    }

    public func save(_ library: VoiceprintLibrary) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(library)
        try data.write(to: fileURL, options: .atomic)
    }
}
