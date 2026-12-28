import CloudglideCore
import CryptoKit
import Foundation
import Security

/// Downloads a new version, checks it, and puts it where the running one is.
public enum AppUpdateInstaller {
    public enum Problem: Error, Equatable { case offline, needsKey, keyRefused, notVerified, otherSignature, notInApplications, cantReplace }

    static let identifier = "app.skybreak.desktop"

    // MARK: Download

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(UpdateFeed.onward(request))
        }
    }

    /// Without a key when the repo is public. `key` can only read the repo. It goes to api.github.com and nowhere else.
    private static func fetch(_ url: URL, key: String?, accept: String, most: Int, to file: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        if let key { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Skybreak", forHTTPHeaderField: "User-Agent")
        let got: (URL, URLResponse)
        do { got = try await session.download(for: request) } catch { throw Problem.offline }
        defer { try? FileManager.default.removeItem(at: got.0) }
        switch (got.1 as? HTTPURLResponse)?.statusCode {
        case 200?: break
        // GitHub says "not found" when a key can't see a private repo.
        case 404? where key == nil: throw Problem.needsKey
        case 401?, 403?, 404?: throw key == nil ? Problem.offline : Problem.keyRefused
        default: throw Problem.offline
        }
        guard let size = try got.0.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= most else { throw Problem.notVerified }
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: got.0, to: file)
    }

    public static func check(_ place: UpdatePlace, key: String?, running: Int) async throws -> UpdateFeed? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-feed-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try await fetch(UpdateFeed.address(place), key: key, accept: "application/vnd.github+json", most: 4_000_000, to: file)
        do { return try UpdateFeed.newest(in: Data(contentsOf: file), running: running, from: place) } catch { throw Problem.offline }
    }

    /// Leaves the checked app in `folder`, and returns where.
    public static func download(_ update: UpdateFeed, key: String?, target: URL, folder: URL) async throws -> URL {
        try clean(folder)
        let zip = folder.appendingPathComponent("Skybreak.zip")
        try await fetch(update.download, key: key, accept: "application/octet-stream", most: update.bytes, to: zip)
        defer { try? FileManager.default.removeItem(at: zip) }
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        guard data.count == update.bytes, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == update.sha256 else {
            throw Problem.notVerified
        }
        return try unpack(zip, build: update.build, target: target, folder: folder)
    }

    /// An empty folder of our own, only for this.
    public static func clean(_ folder: URL) throws {
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    // MARK: Check

    package static func unpack(_ zip: URL, build: Int, target: URL, folder: URL) throws -> URL {
        let place = folder.appendingPathComponent("new", isDirectory: true)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, place.path]) else { throw Problem.notVerified }
        let app = place.appendingPathComponent("Skybreak.app", isDirectory: true)
        try verify(app, build: build, target: target)
        return app
    }

    /// The new app must meet the rule in the running app's own signature: same name, same certificate.
    /// macOS uses that rule for the permissions too, so what passes here also keeps them.
    package static func verify(_ app: URL, build: Int, target: URL) throws {
        var running: SecStaticCode?
        var rule: SecRequirement?
        var text: CFString?
        guard SecStaticCodeCreateWithPath(target as CFURL, [], &running) == errSecSuccess, let running,
              SecCodeCopyDesignatedRequirement(running, [], &rule) == errSecSuccess, let rule,
              SecRequirementCopyString(rule, [], &text) == errSecSuccess, let text = text as String?,
              text.contains("\"\(identifier)\""), text.contains("certificate leaf") else { throw Problem.otherSignature }
        guard (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else { throw Problem.notVerified }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { throw Problem.notVerified }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        switch SecStaticCodeCheckValidity(code, flags, rule) {
        case errSecSuccess: break
        case errSecCSReqFailed: throw Problem.otherSignature
        default: throw Problem.notVerified
        }
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier, info["CFBundleVersion"] as? String == String(build),
              // The other kind would look for its next version somewhere else, and may ask for a key.
              UpdatePlace(info: info) == UpdatePlace(info: NSDictionary(contentsOf: target.appendingPathComponent("Contents/Info.plist")) as? [String: Any])
        else { throw Problem.notVerified }
    }

    // MARK: Put in place

    /// Only a copy in an Applications folder is replaced.
    public static func canReplace(_ target: URL) -> Bool {
        ["/Applications/Skybreak.app", NSHomeDirectory() + "/Applications/Skybreak.app"].contains(target.path)
            && target.resolvingSymlinksInPath().path == target.path
    }

    /// The two trade places in one step, so there is always a whole app there. The old one stays at `app` until the next check.
    public static func replace(_ target: URL, with app: URL, build: Int) throws {
        try verify(app, build: build, target: target)
        guard swap(app, target) else { throw Problem.cantReplace }
    }

    @discardableResult
    public static func swap(_ first: URL, _ second: URL) -> Bool { renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 }

    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
