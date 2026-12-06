import Foundation
import Testing
@testable import VoiceLogCore

@Suite("UpdateChecker", .serialized)
struct UpdateCheckerTests {

    @Test("SemanticVersion parses and compares release and prerelease versions")
    func semverParsingAndComparison() throws {
        let v100 = try #require(SemanticVersion(string: "v1.0.0"))
        let v101 = try #require(SemanticVersion(string: "1.0.1"))
        let v110 = try #require(SemanticVersion(string: "1.10.0"))
        let v12 = try #require(SemanticVersion(string: "1.2"))
        let beta1 = try #require(SemanticVersion(string: "v1.0.0-beta.1"))
        let beta2 = try #require(SemanticVersion(string: "v1.0.0-beta.2"))

        #expect(v100.description == "1.0.0")
        #expect(v12.description == "1.2.0")
        #expect(beta1 < beta2)
        #expect(beta2 < v100)
        #expect(v100 < v101)
        #expect(v12 < v110)

        #expect(SemanticVersion(string: "") == nil)
        #expect(SemanticVersion(string: "abc") == nil)
        #expect(SemanticVersion(string: "1") == nil)
    }

    @Test("parseRelease extracts version, notes, htmlURL, and DMG asset URL")
    func parseGitHubReleaseJSON() throws {
        let json = """
            {
              "tag_name": "v1.2.0",
              "name": "VoiceLog v1.2.0",
              "body": "### What's Changed\\n- Added app icon",
              "html_url": "https://github.com/sunhyung/VoiceLog/releases/tag/v1.2.0",
              "assets": [
                {
                  "name": "VoiceLog-1.2.0-arm64.zip",
                  "browser_download_url": "https://github.com/sunhyung/VoiceLog/releases/download/v1.2.0/VoiceLog-1.2.0-arm64.zip"
                },
                {
                  "name": "VoiceLog-1.2.0-arm64.dmg",
                  "browser_download_url": "https://github.com/sunhyung/VoiceLog/releases/download/v1.2.0/VoiceLog-1.2.0-arm64.dmg"
                }
              ]
            }
            """.data(using: .utf8)!

        let info = try UpdateChecker.parseRelease(from: json)
        #expect(info.tagName == "v1.2.0")
        #expect(info.version == SemanticVersion(major: 1, minor: 2, patch: 0))
        #expect(info.name == "VoiceLog v1.2.0")
        #expect(info.htmlURL.absoluteString == "https://github.com/sunhyung/VoiceLog/releases/tag/v1.2.0")
        #expect(info.dmgDownloadURL?.lastPathComponent == "VoiceLog-1.2.0-arm64.dmg")
    }

    @Test("check reports updateAvailable and upToDate accurately via URLProtocol")
    func endToEndUpdateCheck() async throws {
        let payload = """
            {
              "tag_name": "v1.1.0",
              "name": "VoiceLog v1.1.0",
              "body": "Release notes",
              "html_url": "https://github.com/sunhyung/VoiceLog/releases/tag/v1.1.0",
              "assets": []
            }
            """.data(using: .utf8)!

        let session = UpdateStubURLProtocol.session(statusCode: 200, data: payload)

        let newer = try await UpdateChecker.check(currentVersion: "1.0.0", session: session)
        guard case .updateAvailable(let current, let release) = newer else {
            Issue.record("Expected updateAvailable, got \(newer)")
            return
        }
        #expect(current == SemanticVersion(major: 1, minor: 0, patch: 0))
        #expect(release.version == SemanticVersion(major: 1, minor: 1, patch: 0))

        let same = try await UpdateChecker.check(currentVersion: "1.1.0", session: session)
        #expect(
            same
                == .upToDate(
                    current: SemanticVersion(major: 1, minor: 1, patch: 0),
                    latest: SemanticVersion(major: 1, minor: 1, patch: 0)))
    }

    @Test("check maps HTTP 404 to noPublishedRelease")
    func handles404() async {
        let session = UpdateStubURLProtocol.session(statusCode: 404, data: Data())
        await #expect(throws: UpdateError.noPublishedRelease) {
            try await UpdateChecker.check(currentVersion: "1.0.0", session: session)
        }
    }
}

private final class UpdateStubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var stubStatus: Int = 200
    private nonisolated(unsafe) static var stubData: Data = Data()

    static func session(statusCode: Int, data: Data) -> URLSession {
        lock.withLock {
            stubStatus = statusCode
            stubData = data
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, data) = Self.lock.withLock { (Self.stubStatus, Self.stubData) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
