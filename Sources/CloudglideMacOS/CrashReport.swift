import Foundation

/// The newest crash of Skybreak, from the reports macOS keeps. Only what broke and in which part of the program: names of
/// functions, no paths, no words from the screen.
public enum CrashReport {
    public static func newest(in folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports"), days: Double = 14, now: Date = Date()) -> String? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let ours = files.filter { $0.lastPathComponent.hasPrefix("Skybreak") && $0.pathExtension == "ips" }.compactMap { file -> (URL, Date)? in
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, now.timeIntervalSince(date) < days * 86_400 else { return nil }
            return (file, date)
        }
        guard let (file, date) = ours.max(by: { $0.1 < $1.1 }), let data = try? Data(contentsOf: file), data.count < 20_000_000 else { return nil }
        return read(data).map { "Newest crash, \(date.formatted(.iso8601)): \($0)" }
    }

    /// One line of JSON about the file, and then the report itself.
    static func read(_ data: Data) -> String? {
        guard let cut = data.firstIndex(of: 0x0A), let report = try? JSONSerialization.jsonObject(with: data[data.index(after: cut)...]) as? [String: Any] else { return nil }
        let exception = report["exception"] as? [String: Any]
        var out = [exception?["type"] as? String, exception?["signal"] as? String].compactMap { $0 }.joined(separator: " ")
        if let build = (report["bundleInfo"] as? [String: Any])?["CFBundleVersion"] as? String { out += ", build \(build)" }
        let threads = report["threads"] as? [[String: Any]] ?? [], images = report["usedImages"] as? [[String: Any]] ?? []
        let broken = threads.first { $0["triggered"] as? Bool == true } ?? (report["faultingThread"] as? Int).flatMap { threads.indices.contains($0) ? threads[$0] : nil }
        let frames = (broken?["frames"] as? [[String: Any]] ?? []).prefix(12).map { frame -> String in
            let image = (frame["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0]["name"] as? String : nil } ?? "?"
            return "  \(image) \(frame["symbol"] as? String ?? "+\(frame["imageOffset"] as? Int ?? 0)")"
        }
        return ([out.isEmpty ? "unknown" : out] + frames).joined(separator: "\n")
    }
}
