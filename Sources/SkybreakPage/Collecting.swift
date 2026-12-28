import CloudglideCore
import Foundation

/// Many small steps with one script: rows from page after page, the same steps for each thing, and all of it put somewhere
/// else at once. The looking and clicking is a watch, see Watching.swift. See docs/automations.md.
extension BrowserHands {
    /// Rows as a script's answer, without reading the long list again.
    static func rowsAnswer(_ rows: [String], _ more: [String: Any]) -> String {
        let list = "[" + rows.map { $0.dropFirst().dropLast() }.filter { !$0.isEmpty }.joined(separator: ",") + "]"
        let rest = String(answer(more).dropLast(2))
        // `answer` ends with "value":{...}} because "ok" comes before "value".
        return rest + (more.isEmpty ? "" : ",") + "\"rows\":" + list + "}}"
    }

    // MARK: Putting it somewhere

    func paste(_ input: Any?, from heldSource: String? = nil) async -> String {
        guard let clipboard else { return Self.problem("pasting doesn't work here") }
        guard var what = Pasteable(input) else { return Self.problem("there is nothing to paste") }
        guard what.text.utf8.count <= 20_000_000 else { return Self.problem("that is too much for one paste") }
        guard let page = try? await look(textChars: 0, first: true), !page.docID.isEmpty else { return Task.isCancelled ? Self.stopAnswer : Self.problem("nothing can be pasted into this page") }
        // Doing it again would leave everything there twice.
        let same = "\(page.tabID)|\(page.docID)|\(what.text.hashValue)"
        guard !pasted.contains(same) else { return Self.problem("that is on this page already, you pasted it before. Don't paste it again") }
        let count = Pasteable.count(what.rows)
        var label = "Paste \(count)"
        do {
            // Before the question, so that nobody is asked for something that can't work.
            var spot = try await limited(limits.actMs) { [browser] in try await browser.pasteSpot(on: page) }
            // Nothing is counted there, so a list can lose its numbers and become a real one.
            let writes = spot.kind == "drawn" && input is String && heldSource == nil
            if writes {
                what.html = PaintedWriting.html(what.text)
                label = "Write \(Pasteable.count(what.rows, "line"))"
            }
            if spot.kind == "line", what.rows > 1 { return Self.problem("the cursor is in a field for one line. Click the place where all of it should go") }
            let source = heldSource ?? chores.lastRows?.site ?? ""
            let leavingSource = !source.isEmpty && source != page.home && !(page.app != nil && page.url.isEmpty)
            if leavingSource && (heldSource != nil || what.rows > 1) || carriesText(String(what.text.prefix(500_000)), to: page) {
                if let no = await mayGoOn() { return stopped(by: no) ?? Self.stopAnswer }
                if await asksFirst() {
                    let from = source.isEmpty || source == page.home ? "" : " from \(pageWords(source.hasPrefix("app:") ? "an app" : source, max: 60))"
                    let title = pageWords(page.title, max: 40)
                    let why = "This puts \(count)\(from) into \(title.isEmpty ? "" : "\u{201C}\(title)\u{201D} on ")\(pageWords(page.place, max: 60))."
                    if let no = stopped(by: await question(label, why, site: page.place)) { return no }
                    // Yes was for this page, and the cursor may be somewhere else by now.
                    guard let now = try? await look(textChars: 0, first: false), now.docID == page.docID, now.tabID == page.tabID, now.home == page.home else {
                        return Task.isCancelled ? Self.stopAnswer : Self.problem("the page changed, try again")
                    }
                    let checked = try await limited(limits.actMs) { [browser] in try await browser.pasteSpot(on: now) }
                    let before = page.elements.first { $0.focused == true }?.id
                    guard checked.kind == spot.kind, checked.editor == spot.editor,
                          spot.editor != nil || before == nil || before == now.elements.first(where: { $0.focused == true })?.id else {
                        return Self.problem("the editor changed, check the destination again")
                    }
                    spot = checked
                }
            }
            if Task.isCancelled { return Self.stopAnswer }
            await show(label)
            if let no = stopped(by: await mayGoOn()) { return no }
            timer?.mark(.actionSent)
            let fresh = spot.newLine == true && what.html == nil && spot.kind != "line"
            await clipboard.borrow(text: (fresh ? "\n" : "") + what.text, html: what.html)
            if Task.isCancelled || inbox?.hasNews == true {
                await clipboard.giveBack()
                halt = Task.isCancelled ? .stopped : .newWords
                return Self.stopAnswer
            }
            let result: Result<Pasted, Error>
            do {
                result = .success(try await limited(25_000) { [browser, ends = what.ends] in try await browser.paste(ends: ends, on: page) })
                // It reads the clipboard by itself, a moment later.
                if case .success(let seen) = result, seen.unseen == true { try? await Task.sleep(nanoseconds: 400_000_000) }
            } catch { result = .failure(error) }
            await clipboard.giveBack()
            if Task.isCancelled { return Self.stopAnswer }
            let seen = try result.get()
            if seen.unseen != true, seen.changed != true { return Self.problem("the page didn't take it, nothing was pasted") }
            timer?.step()
            timer?.mark(.changeSeen)
            scriptSteps.append(seen.ends == true ? label + ", all of it arrived" : label)
            pasted.insert(same)
            if heldSource != nil || progress.held?.text == what.text { progress.held = nil }
            progress.wrote = true
            if heldSource != nil, seen.ends != true {
                // The edit may already be there. Don't send the model round for another paste.
                halt = .unsure(label)
                return Self.stopAnswer
            }
            if seen.unseen == true {
                // Somebody who dictates sees it appear.
                if !writes { note("I pasted \(count), but this page doesn't let me check whether all of it arrived.") }
            } else if seen.ends != true, max(seen.rows ?? 0, seen.lines ?? 0) < what.rows {
                note("Only \(max(seen.rows ?? 0, seen.lines ?? 0)) of \(count) seem to have arrived.")
            }
            return Self.answer(NSNull())
        } catch PageBrowserError.refused(let why) {
            return Self.problem(why)
        } catch PageBrowserError.sensitiveSite {
            halt = .sensitive
        } catch PageBrowserError.unavailable {
            return Self.problem("nothing can be pasted into this page")
        } catch {
            if !Task.isCancelled { halt = .unsure(label) }
        }
        return Self.stopAnswer
    }

    func leaveOnClipboard(_ input: Any?) async -> String {
        guard let clipboard else { return Self.problem("the clipboard doesn't work here") }
        guard let what = Pasteable(input) else { return Self.problem("there is nothing to copy") }
        await clipboard.leave(text: what.text, html: what.html)
        scriptSteps.append("Copy \(Pasteable.count(what.rows))")
        return Self.answer(NSNull())
    }

    /// The text of a page that paints it itself, the way a hand would get it. The owner's clipboard comes back after.
    func copyAll() async -> String {
        guard let clipboard else { return Self.problem("copying doesn't work here") }
        guard let page = try? await look(textChars: 0, first: true), !page.docID.isEmpty else { return Task.isCancelled ? Self.stopAnswer : Self.problem("this page can't be copied") }
        await show("Copy the page")
        await clipboard.borrow(text: "", html: nil)
        var found: String?
        if (try? await limited(limits.actMs, { [browser] in try await browser.copyAll(on: page) })) != nil {
            for _ in 0..<30 where found?.isEmpty != false && !Task.isCancelled {
                found = await clipboard.text()
                if found?.isEmpty != false { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
        }
        await clipboard.giveBack()
        if Task.isCancelled { return Self.stopAnswer }
        guard let found, !found.isEmpty else { return Self.problem("the page gave nothing when all of it was copied") }
        remember(String(found.prefix(2_000_000)), from: page.home)
        return Self.answer(found)
    }

    // MARK: Going on

    /// Runs the script that was stopped once more. What it finished comes from memory, and the rest is really done.
    func goOn() async -> String {
        guard replay == nil, let kept = chores.open, let runner else { return Self.problem("there is nothing to go on with") }
        replay = kept.calls
        resume = kept.part
        chore = ChoreMemory.Job(script: kept.script, said: kept.said)
        let end = await runner.run(kept.script) { [weak self] name, input in await self?.call(name, input) ?? Self.stopAnswer }
        replay = nil
        resume = nil
        switch end {
        case .value(let value): return Self.answer(value.map { $0 as Any } ?? NSNull())
        case .failed(let why): return Self.problem(pageWords(why, max: 300))
        case .stopped: return Self.stopAnswer
        }
    }

    /// The answer from before, when this script is only catching up. Anything that differs ends that.
    func fromBefore(_ name: String, _ input: String) -> String? {
        guard let next = replay?.first else { return nil }
        guard next.name == name, next.input == input else { replay = []; resume = nil; return nil }
        replay?.removeFirst()
        chore?.calls.append(next)
        return next.answer
    }

    func lastRows() -> String {
        guard let rows = chores.lastRows else { return Self.problem("there are no rows from before") }
        return #"{"ok":true,"value":"# + rows.json + "}"
    }
}
