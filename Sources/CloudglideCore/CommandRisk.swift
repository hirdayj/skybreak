import Foundation

/// Commands for a terminal that can't be taken back: deleting, running a script straight from the internet, or anything with the
/// owner's full rights. They always ask, also with "Act without asking" on.
/// The kinds of command come from Freefall's `safety/gate.py` (MIT), and the rules are written again, much shorter.
public enum CommandRisk {
    /// Apps where a line that is typed runs. Only to ask more, never to make a task work.
    public static func isTerminal(bundleID: String, role: String = "", names: [String] = []) -> Bool {
        let id = bundleID.lowercased()
        if ["terminal", "iterm", "ghostty", "alacritty", "kitty", "wezterm", "warp", "hyper.is"].contains(where: id.contains) { return true }
        guard role.isEmpty || role == "textbox" || role == "area" else { return false }
        return names.contains { name in
            !Set(name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)).isDisjoint(with: ["terminal", "console", "shell", "zsh", "bash", "tty"])
        }
    }

    /// Why this can't be taken back. Nil for everything else.
    public static func reason(_ typed: String) -> String? {
        let line = plain(typed)
        guard !line.isEmpty else { return nil }
        for (pattern, why) in rules where line.range(of: pattern, options: .regularExpression) != nil { return why }
        return nil
    }

    /// Quotes and backslashes change nothing for the shell, so `r\m` and `"rm"` are read as `rm`.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\\\n", with: "").filter { !"\\'\"".contains($0) }.lowercased()
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// Where a command can begin.
    private static let start = #"(?:^|[\n;&|(`{]|\$\(|\b(?:then|do|else|sudo|doas|env|exec|command|nohup|time|xargs(?: -\S+)*)\b)\s*(?:\S*/)?"#
    private static let shell = #"(?:(?:ba|z|da|k|c|tc)?sh|fish|python[0-9.]*|perl|ruby|node|php|osascript)\b"#
    private static let fetch = #"\b(?:curl|wget|fetch)\b"#

    private static let rules: [(String, String)] = [
        (fetch + #"[^\n;]*\|\s*(?:sudo |env )?(?:\S*/)?"# + shell, "This runs a script straight from the internet."),
        (shell + #"[^\n;|]*(?:<\(|\$\(|`)\s*"# + fetch, "This runs a script straight from the internet."),
        (#"\b(?:eval|source)\b[^\n;|]*"# + fetch, "This runs a script straight from the internet."),
        (#"\bbase64 (?:-d|-D|--decode)\b[^\n;]*\|\s*(?:\S*/)?"# + shell, "This runs a hidden script."),
        (start + #"(?:rm|rmdir|unlink|shred|srm|trash)(?= |$)"#, "This deletes files for good."),
        (#"\bfind\b[^\n;|]* -(?:delete|exec(?:dir)? (?:\S*/)?rm)\b"#, "This deletes files for good."),
        (#"\bgit (?:\S+ )*?(?:clean\b[^\n;|]* -\w*f|reset\b[^\n;|]* --hard|push\b[^\n;|]* (?:--force|-f\b|--delete))"#, "This throws away work in Git."),
        (#"\bdiskutil (?:\w+ )?(?:erase|partition|zero|secureerase|reformat)|\bmkfs|\bdd\b[^\n;|]*\bof=|>\s*/dev/(?:r?disk|sd|nvme)"#, "This can erase a disk."),
        (start + #"(?:shutdown|reboot|halt|poweroff)(?= |$)"#, "This turns the Mac off."),
        (#"\b(?:sudo|doas) "#, "This runs with full rights over the Mac."),
        (#"\bdrop (?:table|database|schema)\b|\btruncate table\b"#, "This deletes a database."),
        (#"\b(?:chmod|chown)\b[^\n;|]* -\w*r"#, "This changes the rights of many files."),
        (#":\(\)\s*\{"#, "This can freeze the Mac."),
    ]
}
