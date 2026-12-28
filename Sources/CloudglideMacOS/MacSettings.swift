import AppKit
import SkybreakPage

/// Does a `MacCommand` with the tools every Mac has. None of them needs a permission.
public enum MacSettings {
    /// What it did, and an answer when they asked something. Nil when it didn't work.
    public static func perform(_ command: MacCommand, input: MacOSInputController) async -> (done: String, answer: String?)? {
        switch command {
        case .battery:
            guard let text = await output("/usr/bin/pmset", ["-g", "batt"]) else { return nil }
            return ("Checked the battery", MacCommand.battery(from: text))
        case .lock:
            guard let front = NSWorkspace.shared.frontmostApplication, (try? await input.press("ctrl+cmd+q", in: front.processIdentifier)) != nil else { return nil }
            return ("Locked the screen", nil)
        case .howLoud:
            guard let level = await volume("") else { return nil }
            return ("Checked the volume", "The volume is at \(level)%.")
        case .volume(let level): return await volume("set volume output volume \(level) without output muted").map { ("Volume \($0)%", nil) }
        case .louder: return await volume("set volume output volume ((output volume of (get volume settings)) + 12) without output muted").map { ("Volume \($0)%", nil) }
        case .quieter: return await volume("set volume output volume ((output volume of (get volume settings)) - 12)").map { ("Volume \($0)%", nil) }
        case .mute: return await output("/usr/bin/osascript", ["-e", "set volume with output muted"]).map { _ in ("Muted", nil) }
        case .unmute: return await output("/usr/bin/osascript", ["-e", "set volume without output muted"]).map { _ in ("Unmuted", nil) }
        }
    }

    /// How loud it is after the change. A screen with its own speakers may not say, and then it can't be changed from here either.
    private static func volume(_ change: String) async -> Int? {
        let lines = [change, "output volume of (get volume settings)"].filter { !$0.isEmpty }
        return await output("/usr/bin/osascript", lines.flatMap { ["-e", $0] }).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private static func output(_ tool: String, _ words: [String]) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            let process = Process(), out = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = words
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = out
            guard (try? process.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        }.value
    }
}
