import CloudglideCore
import Foundation
import Security

/// The key that reads new versions while the repo is private. Nobody needs one once it is public.
///
/// macOS ties a Keychain item to the exact build that saved it, unless Apple signed the app. Then every update asks for the
/// Mac's password. So this one item is saved and read through macOS's own `security` tool, which stays the same.
/// The price: other programs of the same person can read it too. That is why only this key goes here, which can do nothing but
/// read one repo, and never a key that costs money.
public enum UpdateKey {
    private static let service = "app.skybreak.updates"
    private static let askedOnce = "movedUpdateKey"

    public static func isPlausible(_ key: String) -> Bool {
        (20...255).contains(key.count) && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// Said to the tool, not written on its command line, where other programs could see it.
    public static func save(_ key: String, account: String = "github") -> Bool {
        guard isPlausible(key) else { return false }
        _ = security(["-i"], saying: "add-generic-password -U -a \(account) -s \(service) -w \(key)\n")
        return load(account: account) == key
    }

    public static func load(account: String = "github") -> String? {
        security(["find-generic-password", "-a", account, "-s", service, "-w"]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func exists(account: String = "github") -> Bool { security(["find-generic-password", "-a", account, "-s", service]) != nil }
    @discardableResult public static func delete(account: String = "github") -> Bool { security(["delete-generic-password", "-a", account, "-s", service]) != nil }

    /// The key from before moves over. macOS asks for the password one last time, and never again, whatever the answer is.
    public static func moveOld() {
        let old: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.skybreak.api-keys", kSecAttrAccount as String: "github-updates"]
        // Looking whether it is there doesn't ask for anything. Reading it does.
        guard !UserDefaults.standard.bool(forKey: askedOnce), !exists(), SecItemCopyMatching(old as CFDictionary, nil) == errSecSuccess else { return }
        UserDefaults.standard.set(true, forKey: askedOnce)
        var found: AnyObject?
        guard SecItemCopyMatching(old.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data, let key = String(data: data, encoding: .utf8), save(key) else { return }
        SecItemDelete(old as CFDictionary)
    }

    private static func security(_ arguments: [String], saying words: String? = nil) -> String? {
        let process = Process(), out = Pipe(), into = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = words == nil ? FileHandle.nullDevice : into
        guard (try? process.run()) != nil else { return nil }
        if let words {
            try? into.fileHandleForWriting.write(contentsOf: Data(words.utf8))
            try? into.fileHandleForWriting.close()
        }
        let data = (try? out.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
