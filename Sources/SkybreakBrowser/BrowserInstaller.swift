// From Benson by Kenvero (MIT), see THIRD_PARTY.md. Changed for Skybreak.
import Foundation

/// Tells each Chromium browser on this Mac where the host program is, and puts the extension in a folder that stays put.
public enum BrowserInstaller {
    /// Each browser's folder in ~/Library/Application Support.
    static let browsers = [
        "Google/Chrome", "Google/Chrome Beta", "Google/Chrome Dev", "Google/Chrome Canary", "Chromium", "BraveSoftware/Brave-Browser",
        "BraveSoftware/Brave-Browser-Beta", "BraveSoftware/Brave-Browser-Nightly", "Microsoft Edge", "Microsoft Edge Beta", "Microsoft Edge Dev",
        "Microsoft Edge Canary", "Vivaldi", "Arc/User Data", "Dia/User Data", "net.imput.helium"
    ]

    public enum Problem: Error, Equatable {
        /// macOS runs a freshly downloaded app from a hidden copy until it is moved, and that copy goes away.
        case notInApplications
        case incomplete
    }

    /// The tests have a folder of their own, so that they never touch what the app on the same Mac keeps.
    public static var applicationSupport: URL {
        if let other = ProcessInfo.processInfo.environment["SKYBREAK_SUPPORT"], !other.isEmpty { return URL(fileURLWithPath: other, isDirectory: true) }
        return URL(fileURLWithPath: BridgeSocket.homeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// Where the owner points the browser with "Load unpacked".
    public static func extensionFolder(in support: URL = applicationSupport) -> URL {
        support.appendingPathComponent("Skybreak/Browser extension", isDirectory: true)
    }

    public static func manifest(hostPath: String) -> Data {
        let manifest: [String: Any] = [
            "name": BrowserBridgeProtocol.hostName, "description": "Skybreak", "path": hostPath, "type": "stdio",
            "allowed_origins": [BrowserBridgeProtocol.origin]
        ]
        return (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Returns the extension's version. Only touches browsers that are already here, and only Skybreak's own file in each.
    @discardableResult
    public static func install(from bundle: URL = Bundle.main.bundleURL, support: URL = applicationSupport) throws -> String {
        guard !bundle.path.contains("/AppTranslocation/") else { throw Problem.notInApplications }
        let files = FileManager.default
        let host = bundle.appendingPathComponent("Contents/Helpers/\(BrowserBridgeProtocol.hostExecutableName)").path
        let source = bundle.appendingPathComponent("Contents/Resources/browser-extension", isDirectory: true)
        guard files.isExecutableFile(atPath: host), let version = version(of: source) else { throw Problem.incomplete }

        let folder = extensionFolder(in: support)
        if !files.contentsEqual(atPath: source.path, andPath: folder.path) {
            try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fresh = folder.deletingLastPathComponent().appendingPathComponent(".extension-\(UUID().uuidString)")
            try files.copyItem(at: source, to: fresh)
            if files.fileExists(atPath: folder.path) {
                _ = try files.replaceItemAt(folder, withItemAt: fresh)
            } else {
                try files.moveItem(at: fresh, to: folder)
            }
        }

        let data = manifest(hostPath: host)
        for browser in browsers {
            let home = support.appendingPathComponent(browser, isDirectory: true)
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: home.path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            let hosts = home.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            let file = hosts.appendingPathComponent(BrowserBridgeProtocol.hostName + ".json")
            if (try? Data(contentsOf: file)) == data { continue }
            try? files.createDirectory(at: hosts, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return version
    }

    static func version(of folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return manifest["version"] as? String
    }
}
