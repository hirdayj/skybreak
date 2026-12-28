#if canImport(AppKit)
import AppKit
import SkybreakPage

/// The real one. What Skybreak puts there for a moment is marked, so that clipboard histories leave it out.
@MainActor
public final class MacClipboard: Clipboard {
    private var before: [NSPasteboardItem]?
    private var ours = -1
    private var board: NSPasteboard { .general }

    public nonisolated init() {}

    public func save() {
        before = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        ours = board.changeCount
    }

    public func borrow(text: String, html: String?) {
        save()
        put(text, html, passing: true)
        ours = board.changeCount
    }

    public func text() -> String? {
        defer { ours = board.changeCount }
        return board.string(forType: .string)
    }

    public func giveBack() {
        guard let items = before else { return }
        before = nil
        guard board.changeCount == ours else { return }
        board.clearContents()
        if !items.isEmpty { board.writeObjects(items) }
    }

    public func leave(text: String, html: String?) { put(text, html, passing: false) }

    private func put(_ text: String, _ html: String?, passing: Bool) {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let html { item.setString(html, forType: .html) }
        if passing { item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) }
        board.writeObjects([item])
    }
}
#endif
