import Foundation

/// A file on its way into a page.
public struct UploadFile: Sendable, Equatable {
    public let name: String
    /// Such as "application/pdf".
    public let type: String
    public let data: Data

    public init(name: String, type: String, data: Data) {
        self.name = name
        self.type = type
        self.data = data
    }

    /// Chrome takes no message over 1 MB. Each piece is a whole number of three bytes, so the pieces read as one.
    public static let pieceBytes = 600_000
    public var pieces: [String] {
        guard !data.isEmpty else { return [""] }
        return stride(from: 0, to: data.count, by: Self.pieceBytes).map { start in
            data.subdata(in: (data.startIndex + start)..<(data.startIndex + min(start + Self.pieceBytes, data.count))).base64EncodedString()
        }
    }
}

/// Finds the file the owner means, by its name. Only in the folders people keep such files in, never a hidden one.
public struct UploadFiles: Sendable {
    public struct Found: Sendable, Equatable {
        public let url: URL
        public let bytes: Int
        /// The name of the folder it is in, for the question.
        public let folder: String
        /// How many others have a name like that. This is the newest.
        public let others: Int
    }

    public static let mostBytes = 20_000_000
    private static let mostLooked = 20_000, deepest = 4
    private let folders: [URL]

    public init(folders: [URL]? = nil) {
        self.folders = folders ?? ["Downloads", "Desktop", "Documents"].map { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0, isDirectory: true) }
    }

    /// `name` as it was said: "report.pdf", "Desktop/report.pdf", or only "my report".
    public func find(_ name: String) -> Found? {
        let parts = name.split(separator: "/").map(String.init)
        guard let last = parts.last, !last.hasPrefix("."), !parts.contains("..") else { return nil }
        // "~/Desktop/report.pdf" and "Desktop/report.pdf": then it is only looked for there.
        let named = folders.filter { folder in parts.dropLast().contains { $0.lowercased() == folder.lastPathComponent.lowercased() } }
        let wanted = last.lowercased(), words = PageRisk.words(last).filter { !["my", "the", "file", "document", "a", "latest", "newest", "last", "from"].contains($0) }
        var exact: [(URL, Date, Int, String)] = [], similar: [(URL, Date, Int, String)] = []
        var looked = 0
        for folder in named.isEmpty ? folders : named {
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in all {
                looked += 1
                if looked > Self.mostLooked { break }
                if all.level >= Self.deepest { all.skipDescendants() }
                let file = url.lastPathComponent.lowercased()
                let same = file == wanted || !wanted.contains(".") && url.deletingPathExtension().lastPathComponent.lowercased() == wanted
                let like = !same && !words.isEmpty && Set(PageRisk.words(url.lastPathComponent)).isSuperset(of: words)
                guard same || like, !file.hasPrefix("."), let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let entry = (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0, folder.lastPathComponent)
                if same { exact.append(entry) } else { similar.append(entry) }
            }
        }
        let fits = exact.isEmpty ? similar : exact
        guard let newest = fits.max(by: { $0.1 < $1.1 }) else { return nil }
        return Found(url: newest.0, bytes: newest.2, folder: newest.3, others: fits.count - 1)
    }

    public func read(_ found: Found) -> UploadFile? {
        guard found.bytes <= Self.mostBytes, let data = try? Data(contentsOf: found.url), data.count <= Self.mostBytes else { return nil }
        return UploadFile(name: found.url.lastPathComponent, type: Self.types[found.url.pathExtension.lowercased()] ?? "application/octet-stream", data: data)
    }

    static func size(_ bytes: Int) -> String {
        bytes < 1_000 ? "\(bytes) bytes" : bytes < 1_000_000 ? "\(bytes / 1_000) KB" : "\(Double(bytes / 100_000) / 10) MB"
    }

    private static let types = [
        "pdf": "application/pdf", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "heic": "image/heic", "svg": "image/svg+xml",
        "txt": "text/plain", "md": "text/markdown", "csv": "text/csv", "json": "application/json", "html": "text/html", "xml": "application/xml", "zip": "application/zip",
        "doc": "application/msword", "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls": "application/vnd.ms-excel", "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt": "application/vnd.ms-powerpoint", "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "mp4": "video/mp4", "mov": "video/quicktime", "webm": "video/webm"
    ]
}
