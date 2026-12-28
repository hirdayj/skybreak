import CloudglideCore
import CloudglideMacOS
import Foundation

var updateTests: [(String, () async throws -> Void)] {
    [("Updates: only a newer, whole version counts", testUpdateFeed), ("Updates: only the same signature gets in", testUpdateInstall),
     ("Updates: the key is read without a password, by any version", testUpdateKey)]
}

/// Two real versions, as they were published: from the old one to the new one, back when the new one crashes, and what is left then, with the same steps as in the app.
/// `SKYBREAK_UPDATE` holds where the two are, with a line between them. Only copies are touched, and neither is started.
func tryRealUpdate(_ places: String) async throws {
    let files = FileManager.default, both = places.split(separator: "\n").map { URL(fileURLWithPath: String($0), isDirectory: true) }
    try expect(both.count == 2, "it needs an old and a new one")
    let work = files.temporaryDirectory.appendingPathComponent("skybreak-real-update-" + UUID().uuidString)
    defer { try? files.removeItem(at: work) }
    try files.createDirectory(at: work, withIntermediateDirectories: true)
    let target = work.appendingPathComponent("Skybreak.app", isDirectory: true), next = work.appendingPathComponent("next.app", isDirectory: true)
    try files.copyItem(at: both[0], to: target)
    try files.copyItem(at: both[1], to: next)
    func number(_ app: URL) throws -> Int {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let build = (info?["CFBundleVersion"] as? String).flatMap(Int.init) else { throw TestFailure(message: "no build number in \(app.lastPathComponent)") }
        return build
    }
    let old = try number(target), new = try number(next)
    try expect(new > old, "\(new) isn't newer than \(old)")
    try AppUpdateInstaller.replace(target, with: next, build: new)
    try expectEqual(try number(target), new)
    let earlier = EarlierVersion(folder: work.appendingPathComponent("Earlier", isDirectory: true), target: target)
    let kept = try earlier.keep(next)
    try expect(EarlierVersion.watch([String(new), target.path], running: kept, isUp: { false }, patience: 30, sleep: { _ in }), "a version that crashed stayed")
    try expectEqual(try number(target), old)
    // And forward again, as the next check does.
    try AppUpdateInstaller.replace(target, with: work.appendingPathComponent("Earlier/Skybreak.app", isDirectory: true), build: new)
    try expectEqual(try number(target), new)
    earlier.forget()
    try expect(!files.fileExists(atPath: work.appendingPathComponent("Earlier").path), "the old version is still on the Mac")
    print("  From build \(old) to \(new), back and forward again, and nothing is left of the old one")
}

/// The official app as it was just built: `SKYBREAK_OFFICIAL_APP` holds where it and the owner's own are. Asks the real public repo, without a key.
func tryOfficial(_ places: String) async throws {
    let both = places.split(separator: "\n").map { URL(fileURLWithPath: String($0), isDirectory: true) }
    try expect(both.count == 2, "it needs the official one and the owner's own")
    let infos = both.map { NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist")) as? [String: Any] }
    try expect(UpdatePlace(info: infos[0]) == .official && UpdatePlace(info: infos[1]) == .nightly, "the two kinds are mixed up")
    guard let build = (infos[0]?["CFBundleVersion"] as? String).flatMap(Int.init) else { throw TestFailure(message: "no build number") }
    try AppUpdateInstaller.verify(both[0], build: build, target: both[0])
    do {
        try AppUpdateInstaller.verify(both[0], build: build, target: both[1])
        throw TestFailure(message: "the official kind got in over the owner's own")
    } catch AppUpdateInstaller.Problem.notVerified {}
    let newer = try await AppUpdateInstaller.check(.official, key: nil, running: 0)
    print("  The public repo answers without a key. Newest there: \(newer.map { "build \($0.build)" } ?? "nothing yet")")
}

private func testUpdateKey() async throws {
    let place = "test-" + UUID().uuidString, key = "github_pat_made_up_" + String(repeating: "x1", count: 20)
    defer { UpdateKey.delete(account: place) }
    try expect(!UpdateKey.exists(account: place) && UpdateKey.load(account: place) == nil)
    for wrong in ["short", key + "; delete-keychain", key + " x", key + "\n"] { try expect(!UpdateKey.save(wrong, account: place), wrong) }
    try expect(UpdateKey.save(key, account: place), "not saved")
    try expect(UpdateKey.save(key + "2", account: place), "not replaced")
    try expectEqual(UpdateKey.load(account: place), key + "2")
    try expect(UpdateKey.exists(account: place) && UpdateKey.delete(account: place) && !UpdateKey.exists(account: place))
}

private func testUpdateFeed() async throws {
    let hash = String(repeating: "ab", count: 32)
    func release(_ tag: String, draft: Bool = false, url: String = "https://api.github.com/repos/hirdayj/skybreak/releases/assets/7",
                 name: String = "Skybreak.zip", digest: String? = nil) -> [String: Any] {
        ["tag_name": tag, "draft": draft, "assets": [["name": name, "url": url, "size": 10, "digest": digest ?? "sha256:" + hash]]]
    }
    func newest(_ list: [Any], running: Int = 40) throws -> Int? {
        try UpdateFeed.newest(in: JSONSerialization.data(withJSONObject: list), running: running)?.build
    }
    try expectEqual(try newest([release("build-41"), release("build-43"), release("build-42")]), 43)
    try expectEqual(try newest([release("build-40"), release("build-9"), release("v9.9.9"), ["odd": 1], release("build-41")]), 41)
    try expectEqual(try newest([]), nil)
    try expectEqual(try newest([release("build-50", draft: true), release("build-51", name: "Other.zip"), release("build-52", digest: "sha256:ab"),
                                release("build-53", digest: "md5:" + hash), release("build-54", url: "https://elsewhere.example/releases/assets/7"),
                                release("build-55", url: "https://api.github.com/repos/hirdayj/skybreak/releases/assets/../../x")]), nil)
    // The repo may get another name. The download goes by its number.
    let renamed = try UpdateFeed.newest(in: JSONSerialization.data(withJSONObject: [release("build-56", url: "https://api.github.com/repos/hirdayj/another-name/releases/assets/7")]), running: 40)
    try expectEqual(renamed?.download.absoluteString, "https://api.github.com/repositories/1509679109/releases/assets/7")
    try expectEqual(try newest([release("build-57", url: "https://api.github.com/repos/somebody/skybreak/releases/assets/7")]), nil)
    try expect((try? UpdateFeed.newest(in: Data("{\"message\":\"Not Found\"}".utf8), running: 1)) == nil)

    // Everybody else's app looks in the public repo, and never asks for a key.
    try expect(UpdatePlace(info: nil) == .nightly && UpdatePlace(info: ["SkybreakOfficial": "0"]) == .nightly)
    let official = UpdatePlace(info: ["SkybreakOfficial": "1"])
    try expect(official == .official && !official.asksForKey && UpdatePlace.nightly.asksForKey)
    try expectEqual(UpdateFeed.address(official).absoluteString, "https://api.github.com/repositories/1514612505/releases?per_page=100")
    var shown = release("v0.3.0-alpha"), bare = release("v0.3.1"), tagged = release("build-99")
    shown["body"] = "- Faster\n\n<!-- build 58 -->"
    bare["body"] = "- No number"
    tagged["body"] = "<!-- build 99 -->"
    let open = try UpdateFeed.newest(in: JSONSerialization.data(withJSONObject: [shown, bare, tagged]), running: 40, from: official)
    try expect(open?.build == 58 && open?.notes == ["Faster"], "\(String(describing: open))")
    try expectEqual(try newest([shown]), nil)
    try expectEqual(open?.download.absoluteString, "https://api.github.com/repositories/1514612505/releases/assets/7")

    // What is new: only its own lines, few and short.
    var told = release("build-60")
    told["body"] = "- Faster\n- " + String(repeating: "long ", count: 40) + "\n\nBuilt from abc.\n- c\n- d\n- e"
    let notes = try UpdateFeed.newest(in: JSONSerialization.data(withJSONObject: [told]), running: 1)?.notes ?? []
    try expect(notes.count == 4 && notes[0] == "Faster" && notes[1].count == 90 && notes[3] == "d", "\(notes)")

    var request = URLRequest(url: URL(string: "https://release-assets.githubusercontent.com/file")!)
    request.setValue("Bearer made-up", forHTTPHeaderField: "Authorization")
    let onward = UpdateFeed.onward(request)
    try expect(onward != nil && onward?.value(forHTTPHeaderField: "Authorization") == nil, "the key went to another server")
    for address in ["http://api.github.com/x", "https://elsewhere.example/x", "https://githubusercontent.com.elsewhere.example/x"] {
        try expect(UpdateFeed.onward(URLRequest(url: URL(string: address)!)) == nil, address)
    }
}

private func testUpdateInstall() async throws {
    let files = FileManager.default
    let work = files.temporaryDirectory.appendingPathComponent("skybreak-update-test-" + UUID().uuidString)
    try files.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: work) }

    func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try expectEqual(process.terminationStatus, 0, path)
    }
    func app(_ place: String, build: Int, identity: String?, identifier: String = "app.skybreak.desktop", official: Bool = false) throws -> URL {
        let app = work.appendingPathComponent(place + "/Skybreak.app")
        try files.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try files.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/Skybreak").path)
        let info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Skybreak", "CFBundleVersion": String(build), "CFBundlePackageType": "APPL", "SkybreakOfficial": official ? "1" : "0"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        var arguments = ["--force", "--timestamp=none", "--sign", identity ?? "-"]
        if let identity { arguments += ["--requirements", "=designated => identifier \"\(identifier)\" and certificate leaf = H\"\(identity)\""] }
        try run("/usr/bin/codesign", arguments + [app.path])
        return app
    }
    func refused(_ wanted: AppUpdateInstaller.Problem, _ what: String, _ work: () throws -> Void) throws {
        do { try work() } catch let problem as AppUpdateInstaller.Problem { return try expectEqual(problem, wanted, what) }
        throw TestFailure(message: "let in: " + what)
    }

    let loose = try app("loose", build: 5, identity: nil)
    try refused(.otherSignature, "an update to a copy without a fixed signature") { try AppUpdateInstaller.verify(loose, build: 5, target: loose) }
    try expect(!AppUpdateInstaller.canReplace(loose))
    guard let identity = ProcessInfo.processInfo.environment["CLOUDGLIDE_SIGN_IDENTITY"], !identity.isEmpty else {
        print("   the signed half needs the certificate on GitHub's Mac")
        return
    }

    let running = try app("running", build: 5, identity: identity)
    let new = try app("new", build: 6, identity: identity)
    let zip = work.appendingPathComponent("Skybreak.zip")
    try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", new.path, zip.path])
    let folder = work.appendingPathComponent("Update")
    try AppUpdateInstaller.clean(folder)
    let staged = try AppUpdateInstaller.unpack(zip, build: 6, target: running, folder: folder)

    try refused(.otherSignature, "someone else's app") { try AppUpdateInstaller.verify(loose, build: 5, target: running) }
    try refused(.notVerified, "another build than promised") { try AppUpdateInstaller.verify(staged, build: 7, target: running) }
    let other = try app("other", build: 6, identity: identity, identifier: "app.other")
    try refused(.otherSignature, "another app with our certificate") { try AppUpdateInstaller.verify(other, build: 6, target: running) }
    let finished = try app("finished", build: 6, identity: identity, official: true)
    try refused(.notVerified, "the official kind over the owner's own") { try AppUpdateInstaller.verify(finished, build: 6, target: running) }
    try refused(.notVerified, "the owner's own over the official kind") { try AppUpdateInstaller.verify(new, build: 6, target: finished) }
    try AppUpdateInstaller.verify(finished, build: 6, target: finished)
    let broken = try app("broken", build: 6, identity: identity)
    try files.removeItem(at: broken.appendingPathComponent("Contents/MacOS/Skybreak"))
    try files.copyItem(atPath: "/bin/ls", toPath: broken.appendingPathComponent("Contents/MacOS/Skybreak").path)
    try refused(.otherSignature, "someone else's program inside our app") { try AppUpdateInstaller.replace(running, with: broken, build: 6) }
    let changed = try app("changed", build: 4, identity: identity)
    let list = changed.appendingPathComponent("Contents/Info.plist")
    try String(contentsOf: list, encoding: .utf8).replacingOccurrences(of: "<string>4</string>", with: "<string>6</string>").write(to: list, atomically: true, encoding: .utf8)
    try refused(.notVerified, "an old version dressed up as a new one") { try AppUpdateInstaller.replace(running, with: changed, build: 6) }

    func build(_ app: URL) -> String? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")))?["CFBundleVersion"] as? String
    }
    try expectEqual(build(running), "5", "a refused update changed the app")
    try AppUpdateInstaller.replace(running, with: staged, build: 6)
    try expectEqual(build(running), "6")
    try expectEqual(build(staged), "5", "the old version is kept until the new one runs")
    try AppUpdateInstaller.verify(running, build: 6, target: running)

    // The one before it stays until the new one runs, and comes back when that one crashes.
    let earlier = EarlierVersion(folder: work.appendingPathComponent("Earlier"), target: running)
    let kept = try earlier.keep(staged)
    try expect(!EarlierVersion.watch(["6", running.path], running: kept, isUp: { true }, patience: 3, sleep: { _ in }), "a version that is open was taken away")
    earlier.isRunning(6)
    try expect(!EarlierVersion.watch(["6", running.path], running: kept, isUp: { false }, patience: 30, sleep: { _ in }), "a version that said it runs was taken away")
    try earlier.keep(kept.deletingLastPathComponent().appendingPathComponent("Skybreak.app").moved(to: work.appendingPathComponent("aside.app")))
    try expect(EarlierVersion.watch(["6", running.path], running: kept, isUp: { false }, patience: 30, sleep: { _ in }), "a version that crashed stayed")
    try expectEqual(build(running), "5", "the earlier version is back")
    earlier.forget()
    earlier.isRunning(5)
    try expect(!files.fileExists(atPath: kept.deletingLastPathComponent().path), "a version that isn't needed any more stays on the Mac")
}

private extension URL {
    func moved(to other: URL) throws -> URL {
        try FileManager.default.moveItem(at: self, to: other)
        return other
    }
}
