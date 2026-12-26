import Combine
import Foundation

struct UpdateReleaseInfo: Equatable, Sendable {
    let tag: String
    let version: String
    let dmgURL: URL
    let manifestURL: URL
    let manifest: UpdateManifest
}

@MainActor
final class UpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateReleaseInfo)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastError: String?

    private let httpClient: any HTTPClient
    private let currentVersion: String
    private let flight = UpdateFlight()
    private let latestReleaseURL = URL(
        string: "https://github.com/\(AppConfiguration.githubOwner)/\(AppConfiguration.githubRepo)/releases/latest"
    )!

    init(
        httpClient: any HTTPClient = ReleaseClient(),
        currentVersion: String = AppConfiguration.marketingVersion
    ) {
        self.httpClient = httpClient
        self.currentVersion = currentVersion
    }

    private struct ReleaseClient: HTTPClient {
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (data, response) = try await UpdateNetwork.data(request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }

    func checkAutomatically() async {
        if case .available = state { return }
        await flight.run(manual: false) { [self] in await check() }
    }

    func checkManually() async {
        await flight.run(manual: true) { [self] in await check() }
    }

    private func check() async {
        let stableState = state
        state = .checking
        lastError = nil
        do {
            if let release = try await fetchLatestRelease() { state = .available(release) }
            else { state = .upToDate }
        } catch {
            if flight.report {
                lastError = error.localizedDescription
                state = .failed(error.localizedDescription)
            } else { state = stableState }
        }
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        guard let candidate = SemanticVersion(candidate),
              let current = SemanticVersion(current) else { return false }
        return candidate > current
    }

    private func fetchLatestRelease() async throws -> UpdateReleaseInfo? {
        let (_, latestResponse) = try await httpClient.data(for: request(url: latestReleaseURL, method: "HEAD"))
        guard latestResponse.statusCode == 200 else {
            throw UpdateError.badResponse("GitHub returned \(latestResponse.statusCode) for the latest release.")
        }
        guard let finalURL = latestResponse.url,
              let tag = UpdateNetwork.tag(finalURL),
              tag.hasPrefix("v") else {
            throw UpdateError.missingVersion
        }
        let version = String(tag.dropFirst())
        guard let latest = SemanticVersion(version), let current = SemanticVersion(currentVersion)
        else { throw UpdateError.missingVersion }
        guard latest > current else { return nil }

        let baseURL = URL(
            string: "https://github.com/\(AppConfiguration.githubOwner)/\(AppConfiguration.githubRepo)/releases/download/\(tag)/"
        )!
        let dmgURL = baseURL.appendingPathComponent(AppConfiguration.dmgAssetName)
        let manifestURL = baseURL.appendingPathComponent(AppConfiguration.manifestAssetName)

        let (_, dmgResponse) = try await httpClient.data(for: request(url: dmgURL, method: "HEAD"))
        guard (200..<300).contains(dmgResponse.statusCode) else { throw UpdateError.missingAsset }

        let (manifestData, manifestResponse) = try await httpClient.data(
            for: request(url: manifestURL, method: "GET")
        )
        guard (200..<300).contains(manifestResponse.statusCode) else {
            throw UpdateError.missingManifest
        }
        guard let manifest = try? JSONDecoder().decode(UpdateManifest.self, from: manifestData) else {
            throw UpdateError.invalidManifest("The update manifest could not be decoded.")
        }
        try manifest.validate(version: version)

        return UpdateReleaseInfo(
            tag: tag,
            version: version,
            dmgURL: dmgURL,
            manifestURL: manifestURL,
            manifest: manifest
        )
    }

    private func request(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("AnalyticsBar-Updater", forHTTPHeaderField: "User-Agent")
        return request
    }


}

private struct SemanticVersion: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0,
              let patch = Int(parts[2]), patch >= 0 else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}
