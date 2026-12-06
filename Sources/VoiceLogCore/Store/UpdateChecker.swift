import Foundation

/// Semantic version (`MAJOR.MINOR.PATCH` with optional `-prerelease`) used to compare
/// the installed app version against the latest GitHub Release.
public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease?.isEmpty == true ? nil : prerelease
    }

    /// Parses `"v1.2.3"`, `"1.2.3"`, `"1.2"`, or `"1.2.3-beta.1"`.
    public init?(string raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed = String(trimmed.dropFirst())
        }
        guard !trimmed.isEmpty else { return nil }

        // Drop optional build metadata (`+...`).
        if let plus = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plus])
        }

        let coreString: String
        let prerelease: String?
        if let hyphen = trimmed.firstIndex(of: "-") {
            coreString = String(trimmed[..<hyphen])
            let suffix = String(trimmed[trimmed.index(after: hyphen)...])
            prerelease = suffix.isEmpty ? nil : suffix
        } else {
            coreString = trimmed
            prerelease = nil
        }

        let parts = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }

        self.major = numbers[0]
        self.minor = numbers[1]
        self.patch = numbers.count == 3 ? numbers[2] : 0
        self.prerelease = prerelease
    }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        return prerelease.map { "\(base)-\($0)" } ?? base
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            // Per SemVer, a prerelease has lower precedence than the final release.
            return true
        case (nil, _?):
            return false
        case (let l?, let r?):
            return l.compare(r, options: .numeric) == .orderedAscending
        }
    }
}

/// Metadata parsed from GitHub's `/releases/latest` endpoint.
public struct ReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let name: String
    public let body: String
    public let htmlURL: URL
    /// Direct URL to the `.dmg` asset when attached to the release.
    public let dmgDownloadURL: URL?

    public init(
        tagName: String,
        version: SemanticVersion,
        name: String,
        body: String,
        htmlURL: URL,
        dmgDownloadURL: URL?
    ) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.dmgDownloadURL = dmgDownloadURL
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion)
    case updateAvailable(current: SemanticVersion, release: ReleaseInfo)
}

public enum UpdateError: LocalizedError, Equatable {
    case invalidCurrentVersion(String)
    case noPublishedRelease
    case http(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidCurrentVersion(let raw):
            return L10n.tr("현재 앱 버전(%@)을 확인할 수 없습니다.", raw)
        case .noPublishedRelease:
            return L10n.tr("아직 공개된 릴리즈가 없습니다.")
        case .http(let status):
            return L10n.tr("업데이트 확인에 실패했습니다 (HTTP %d).", status)
        case .invalidResponse:
            return L10n.tr("릴리즈 정보를 읽을 수 없습니다.")
        }
    }
}

/// Checks GitHub Releases on demand (never automatically in the background) so VoiceLog
/// stays offline by default while still letting users check for new versions in one click.
public enum UpdateChecker {

    public static let defaultRepository = "sunhyung/VoiceLog"

    public static func latestReleaseURL(repository: String = defaultRepository) -> URL {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    public static func check(
        currentVersion: String,
        repository: String = defaultRepository,
        session: URLSession = .shared
    ) async throws -> UpdateCheckResult {
        guard let current = SemanticVersion(string: currentVersion) else {
            throw UpdateError.invalidCurrentVersion(currentVersion)
        }

        var request = URLRequest(url: latestReleaseURL(repository: repository))
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("VoiceLog/\(current)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        if http.statusCode == 404 {
            throw UpdateError.noPublishedRelease
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.http(http.statusCode)
        }

        let release = try parseRelease(from: data)
        if release.version > current {
            return .updateAvailable(current: current, release: release)
        }
        return .upToDate(current: current, latest: release.version)
    }

    /// Parses the JSON payload returned by GitHub's `/releases/latest` endpoint.
    public static func parseRelease(from data: Data) throws -> ReleaseInfo {
        struct Payload: Decodable {
            struct Asset: Decodable {
                let name: String
                let browserDownloadURL: String

                enum CodingKeys: String, CodingKey {
                    case name
                    case browserDownloadURL = "browser_download_url"
                }
            }

            let tagName: String
            let name: String?
            let body: String?
            let htmlURL: String
            let assets: [Asset]?

            enum CodingKeys: String, CodingKey {
                case tagName = "tag_name"
                case name
                case body
                case htmlURL = "html_url"
                case assets
            }
        }

        let decoded: Payload
        do {
            decoded = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw UpdateError.invalidResponse
        }

        guard let version = SemanticVersion(string: decoded.tagName),
            let htmlURL = URL(string: decoded.htmlURL)
        else {
            throw UpdateError.invalidResponse
        }

        let dmgURL = (decoded.assets ?? [])
            .first { $0.name.lowercased().hasSuffix(".dmg") }
            .flatMap { URL(string: $0.browserDownloadURL) }

        return ReleaseInfo(
            tagName: decoded.tagName,
            version: version,
            name: decoded.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? decoded.name! : decoded.tagName,
            body: decoded.body ?? "",
            htmlURL: htmlURL,
            dmgDownloadURL: dmgURL)
    }
}
