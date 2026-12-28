import CloudglideCore
import Foundation

/// Showing how, and files: the two that need the owner themselves, one for a click and one for a yes.
extension BrowserHands {
    /// Points at something on the page, and waits until the owner did it. Nothing is clicked here.
    func showHow(_ id: String, _ text: String, on page: PageSnapshot) async -> Taken {
        guard page.element(id) != nil else { return .refusedByPage("that is not on the page") }
        if Task.isCancelled { return .stopped }
        let label = PageLane.label(.show(id: id, text: text), on: page)
        let number = guides + 1
        await show(label)
        // From here on it is the owner's time, not ours.
        timer?.asked()
        let words = pageWords(text, max: 140)
        let end = MonotonicClock.nowMs() + limits.guideSeconds * 1_000
        var wanted: String? = id
        while true {
            let state: GuideState
            do {
                let target = wanted
                state = try await limited(limits.actMs) { [browser] in try await browser.guide(target, text: words, number: number, on: page) }
            } catch let error as PageBrowserError {
                if Task.isCancelled { putAway(page); return .stopped }
                switch error {
                case .stale: return .stale
                case .refused(let why): return .refusedByPage(why)
                case .sensitiveSite: return .sensitive
                case .pageAsks: return .pageAsks
                case .wouldLose, .unavailable, .unsure: putAway(page); return .unavailable
                }
            } catch {
                putAway(page)
                return Task.isCancelled ? .stopped : .unavailable
            }
            if case .clicked = state {
                guides = number
                // It may have opened another tab. The owner is looking at the right one.
                leaving = true
                tab = nil
                return Task.isCancelled ? .stopped : .did(PageEffect(changed: true, newPage: true), label: label)
            }
            if Task.isCancelled { putAway(page); return .stopped }
            if inbox?.hasNews == true { putAway(page); return .newWords }
            if state == .off { return .stale }
            if MonotonicClock.nowMs() >= end { putAway(page); return .nobodyClicked }
            wanted = nil
        }
    }

    /// Also after a stop, so not in the task that was stopped.
    private func putAway(_ page: PageSnapshot) { Task { [browser] in await browser.guideOff(on: page) } }

    /// Gives a file of the owner's to a page. It asks and says which file and which site. With "Act without asking" on, only a file they named goes.
    func upload(_ name: String, into id: String, on page: PageSnapshot) async -> Taken {
        guard page.element(id) != nil else { return .refusedByPage("that is not on the page") }
        if let no = await mayGoOn() { return no }
        let files = self.files
        let search = await Task.detached { files.find(name) }.value
        if Task.isCancelled { return .stopped }
        guard let found = search else { return .refusedByPage("there is no file with that name in Downloads, Desktop or Documents") }
        guard found.bytes <= UploadFiles.mostBytes else { return .refusedByPage("that file is too big, 20 MB is the most") }
        let shown = found.url.lastPathComponent
        let label = PageLane.label(.upload(id: id, file: shown), on: page)
        let site = page.place
        var why = "This gives \u{201C}\(pageWords(shown, max: 80))\u{201D} (\(UploadFiles.size(found.bytes)), from \(found.folder)) to \(pageWords(site, max: 60))."
        if found.others > 0 { why += found.others == 1 ? " One other file has a name like that. This is the newer one." : " \(found.others) other files have a name like that. This is the newest." }
        if await asksFirst() {
            if let no = await question(label, why, site: site) { return no }
        } else if Set(PageRisk.words(found.url.deletingPathExtension().lastPathComponent)).intersection(PageRisk.words(said)).allSatisfy({ $0.count < 3 }) {
            // A page can't pick one of the person's files.
            return .refusedByPage("the person didn't name that file. Ask which one they mean")
        }
        // Yes was for this place, not for whatever came in the meantime.
        guard let now = try? await look(textChars: 0, first: false), !Task.isCancelled else { return Task.isCancelled ? .stopped : .stale }
        guard now.docID == page.docID, let old = page.element(id), let new = now.element(id), old.name == new.name, old.role == new.role else { return .stale }
        let loaded = await Task.detached { files.read(found) }.value
        guard let file = loaded else { return .refusedByPage("that file couldn't be read") }
        return await act(label) { [browser, limits] in
            try await Self.limited(limits.scriptMs) { try await browser.upload(file, into: id, on: page) }
        }
    }
}
