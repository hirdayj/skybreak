import CloudglideCore
import Foundation

public enum ScriptEnd: Sendable, Equatable {
    /// It ran to its end. The value is what it ended with, as JSON.
    case value(String?)
    case failed(String)
    case stopped
}

/// Runs a script the model wrote. It has the language and `call`, and nothing else: no files, no network, no Mac.
public protocol ScriptRunner: Sendable {
    /// `call` gets a function's name and its input as a JSON list, and answers in JSON.
    func run(_ script: String, call: @escaping @Sendable (String, String) async -> String) async -> ScriptEnd
}

/// What every script can use. The functions wait for their answer by themselves, so a script needs no `await`.
public enum ScriptTools {
    // The part between the two marks is also run in Node by browser-extension/test/unit/script.test.mjs.
    // PRELUDE START
    public static let prelude = #"""
    (function (global) {
      'use strict';
      const ask = global.__call;
      delete global.__call;
      const stopped = { toString: () => 'stopped' };
      const call = (name, ...input) => {
        const answer = JSON.parse(ask(name, JSON.stringify(input)));
        if (answer.stop) throw stopped;
        if (!answer.ok) throw new Error(answer.error || 'it did not work');
        return answer.value;
      };
      const many = (x) => (x === undefined || x === null ? [] : Array.isArray(x) ? x : typeof x === 'object' && typeof x[Symbol.iterator] === 'function' ? [...x] : [x]);
      const id = (x) => (x !== null && typeof x === 'object' ? x.id : x);
      const ids = (x) => many(x).map(id);
      const tabOf = (x) => (x !== null && typeof x === 'object' && x.tab !== undefined ? x.tab : null);
      const address = (x) => (x !== null && typeof x === 'object' ? x.href || x.address || x.url : x);
      // Both `tabs()` and `tabs.filter(...)` work.
      const tabs = new Proxy(() => call('tabs'), {
        get(_, key) {
          const list = call('tabs');
          const value = list[key];
          return typeof value === 'function' ? value.bind(list) : value;
        }
      });
      const words = (x) => (typeof x === 'string' ? x : '');
      // A function that runs inside the page sees nothing from here, so what it needs goes along as text.
      const data = (how) => (how !== null && typeof how === 'object' && how.data !== undefined ? JSON.stringify(how.data) : '');
      // A function as text, also one written as `{ rows() { ... } }`.
      const source = (f) => { const text = String(f); return reads('(' + text + '\n)') ? text : 'function ' + text; };
      const cell = (x) => (x === null || x === undefined ? '' : typeof x === 'object' ? JSON.stringify(x) : String(x));
      const table = (x) => (typeof x === 'string' ? x : many(x).map((r) => (Array.isArray(r) ? r : r !== null && typeof r === 'object' ? Object.values(r) : [r]).map(cell)));
      let lists = 0;
      const change = (what) => (list) => { call('changeTabs', ids(list), what); };
      const tools = {
        tabs,
        readTabs: (list, most) => call('readTabs', ids(list), most === undefined ? 4000 : most),
        page: (tab) => (tab === undefined ? call('page') : call('page', id(tab))),
        closeTabs: (list) => { const all = ids(list); if (all.length) call('closeTabs', all); },
        openTabs: (list) => { const all = many(list).map(address).filter(Boolean); if (all.length) call('openTabs', all); },
        reopenTabs: () => { call('reopenTabs'); },
        switchTo: (tab) => { call('switchTo', id(tab)); },
        open: (where) => { call('open', address(where)); },
        search: (what) => { call('search', String(what)); },
        pin: change('pin'), unpin: change('unpin'), mute: change('mute'), unmute: change('unmute'), sleep: change('sleep'),
        group: change('group'), ungroup: change('ungroup'), newWindow: change('newWindow'),
        click: (x) => {
          if (typeof x === 'string' && !/^e\d+$/.test(x)) x = tools.find(x);
          if (x === null || x === undefined) throw new Error('there is nothing to click, it was not found');
          if (x.look) call('watch', '() => ({ click: find(' + x.look + '), done: true })', 'Click ' + x.name.slice(0, 40), { seconds: 5, times: 1 });
          else call('click', id(x), null, tabOf(x));
        },
        menu: (path) => { call('menu', String(path)); },
        app: (name) => { call('app', String(name)); },
        rows: (x) => call('rows', id(x), null, tabOf(x)),
        doubleClick: (x) => { call('doubleClick', id(x), null, tabOf(x)); },
        rightClick: (x) => { call('rightClick', id(x), null, tabOf(x)); },
        drag: (x, onto) => { call('drag', id(x), id(onto), tabOf(x)); },
        upload: (x, name) => { call('upload', id(x), String(name), tabOf(x)); },
        hover: (x) => { call('hover', id(x), null, tabOf(x)); },
        clickAll: (list) => call('clickAll', ids(list), null, many(list).length ? tabOf(many(list)[0]) : null),
        type: (x, text) => { call('type', id(x), String(text), tabOf(x)); },
        choose: (x, option) => { call('choose', id(x), String(option), tabOf(x)); },
        inPage: (code, what, more) => {
          const answer = call('inPage', typeof code === 'function' ? '(' + code + ')(' + data(more) + ')' : String(code), words(what));
          if (answer === null) return undefined;
          try { return JSON.parse(answer); } catch (_) { return answer; }
        },
        find: (what) => {
          const fits = what !== null && typeof what === 'object' && what.test ? (s) => what.test(s) : (s) => s.toLowerCase().includes(String(what).toLowerCase());
          const seen = call('page');
          const list = seen.controls;
          const near = list.find((c) => String(what).toLowerCase() === c.name.toLowerCase()) || list.find((c) => fits(c.name));
          if (near) return near;
          // The list of an app has everything that can be found.
          if (seen.app) return null;
          // Further down on the page, where the list of controls doesn't reach.
          const look = what !== null && typeof what === 'object' && what.test ? String(what) : JSON.stringify(String(what));
          return call('watch', '() => ({ done: find(' + look + ') ? 1 : 0 })', '', {}) ? { id: 'further', name: String(what), look } : null;
        },
        outline: (tab) => (tab === undefined ? call('outline') : call('outline', id(tab))),
        watch: (look, what, how) => {
          const { times, seconds } = how || {};
          return call('watch', '(memory) => (' + look + '\n)(memory, ' + data(how) + ')', words(what), { times, seconds });
        },
        collect: (how, what, more) => {
          const { rows, read, next, most, data: own } = how !== null && typeof how === 'object' && !Array.isArray(how) ? how : { rows: how };
          const on = typeof next === 'string' ? '() => all(' + JSON.stringify(next) + ')[0] || null' : next;
          const parts = [['rows', rows], ['read', read], ['next', on], ['most', most]].filter((p) => p[1] !== undefined && p[1] !== null)
            .map(([name, x]) => name + ': ' + (typeof x === 'function' ? source(x) : name === 'next' ? x : JSON.stringify(x)));
          const given = data(more) || (own === undefined ? 'null' : JSON.stringify(own));
          const got = call('collect', '(memory) => ((data) => collecting({ ' + parts.join(', ') + ' }, memory))(' + given + ')', words(what), { seconds: (more || {}).seconds });
          if (got.note) Object.defineProperty(got.rows, 'note', { value: got.note });
          return got.rows;
        },
        each: (list, steps, what, more) => {
          const all = many(list), taken = [], left = [], chain = String(++lists);
          let done = 0;
          for (let at = 0; at < all.length;) {
            let end = at, size = 0;
            while (end < all.length && end - at < 200 && size < 150000) { size += (JSON.stringify(all[end]) || '').length; end += 1; }
            const items = all.slice(at, end);
            const look = '(memory) => ((data) => stepping({ items: ' + JSON.stringify(items) + ', steps: ' + source(steps) + ', from: ' + at + ', of: ' + all.length + ' }, memory))(' + (data(more) || 'null') + ')';
            const got = call('each', look, words(what), { chain, of: all.length, items, seconds: (more || {}).seconds });
            for (const row of got.rows) taken.push(row);
            for (const i of got.left || []) left.push(all[i]);
            done += got.count;
            at = end;
          }
          return { done, left, taken };
        },
        hold: (text) => { call('hold', words(text)); },
        pasteHeld: () => { call('pasteHeld'); },
        paste: (x) => { call('paste', table(x)); },
        clipboard: (x) => { call('clipboard', table(x)); },
        copyAll: () => call('copyAll'),
        goOn: () => { const value = call('goOn'); return value === null ? undefined : value; },
        kept: () => call('kept'),
        press: (key) => { call('press', String(key)); },
        scroll: (where) => { call('scroll', where === undefined ? 'down' : String(where)); },
        back: () => { call('back'); },
        forward: () => { call('forward'); },
        wait: (ms) => { if (ms === undefined) call('wait'); else call('wait', ms); },
        say: (text) => { call('say', String(text)); }
      };
      for (const name of ['all', 'text', 'field', 'color', 'at', 'middle', 'shown']) tools[name] = () => { throw new Error(name + '(...) only works in a function that runs inside the page: the one you give to inPage, watch, collect or each'); };
      for (const name of Object.keys(tools)) Object.defineProperty(global, name, { value: tools[name], configurable: true, writable: true });
      const evaluate = global.eval;
      const reads = (code) => { try { evaluate('if (0) {' + code + '\n}'); return true; } catch (_) { return false; } };
      const show = (value) => {
        if (value === undefined || value === null || typeof value === 'function') return null;
        let text;
        try { text = typeof value === 'string' ? value : JSON.stringify(value); } catch (_) { text = String(value); }
        return text === undefined ? null : text.slice(0, 8000);
      };
      let result = { value: null };
      const failed = (error) => { result = error === stopped ? { stopped: true } : { error: String((error && error.message) || error).slice(0, 300) }; };
      Object.defineProperty(global, '__run', { value: (given) => {
        try {
          let value;
          // "a(); run b()" on one line: the second "run" is only a habit.
          const tidy = given.replace(/(^|[;\n])(\s*)run\s+(?=[a-z_$])/gi, '$1$2');
          const code = reads(given) || !reads('(function () {' + tidy + '\n})') ? given : tidy;
          if (reads(code)) value = evaluate(code);
          else if (reads('(function () {' + code + '\n})')) value = evaluate('(function () {' + code + '\n})()');
          else value = evaluate('(async function () {' + code + '\n})()');
          if (value !== null && typeof value === 'object' && typeof value.then === 'function') {
            result = { error: 'it never finished' };
            value.then((v) => { result = { value: show(v) }; }, failed);
          } else result = { value: show(value) };
        } catch (error) { failed(error); }
      } });
      Object.defineProperty(global, '__result', { value: () => JSON.stringify(result) });
    })(globalThis);
    """#
    // PRELUDE END

    /// What a script can do in an app, on top of the rest.
    static let appManual = """
    In an app on the Mac, page(), click, type, choose, press, scroll, doubleClick and rightClick work the same. And these: \
    menu("File > Export") chooses any item of its menu bar by name, without opening it. app("Notes") goes to another app, or opens it. press("Cmd+S") presses its keys. \
    rows(table) gives every row of a table or list as [["a", "b"], ...], also those not in view. paste(rows) puts a whole table in at the chosen cell or the cursor. \
    inPage, watch, collect and each only work in the browser. In an app, use page(), click and a loop.
    """

    /// How a job ends, for the quick model and the agent.
    static let showsIt = """
    Asked to find, look for, pick or show something, put it in front of the person: open the page of the one you chose, or bring it into view with hover when it has none. \
    Then say in one short sentence which one it is and why. A question such as "how much is it?" or "which one is the cheapest?" only wants its answer, so stay on the page. \
    Never end by saying what you will do next. Do it, and end when it is done or when you can say what is in the way.
    """

    /// The same for the quick model and the agent.
    public static let manual = """
    Functions for scripts, in plain JavaScript. They work at once, without await:
    tabs()              every open tab: {id, title, site, address, front, shown, minutes, pinned, playing, muted, asleep, window, group}. \
    front is the one the person sees, minutes is how long ago it was last used
    closeTabs(list)  switchTo(tab)  reopenTabs()  openTabs(addresses)  open(address)
    search("words")     looks it up on the web in a new tab. Then page() has the results
    pin(list)  unpin(list)  mute(list)  unmute(list)  sleep(list)  group(list)  ungroup(list)  newWindow(list)
    readTabs(list)      the text of several tabs at once: [{id, title, text}]
    page()              the page in front: {title, address, text, controls: [{id, role, name, value, context, href, options}]}. page(tab) for another tab
    click(control)  clickAll(controls)  type(control, "text")  choose(control, "option")  press("Enter")  scroll("down")  back()  forward()  wait()
    hover(control)  doubleClick(control)  rightClick(control)  drag(control, onto)  upload(control, "file name")
    find("words")       the first control in front with these words in its name
    inPage(() => ..., "what it changes")   runs a function inside the page in front, with document and everything on it, and gives back its value. \
    It sees nothing from outside, except what you give as third input, {data: ...}. One that only looks runs at once. One that changes something asks the person, with your few words about it
    watch(look, "what it does", {times, seconds, data})   for the same quick thing many times, or waiting for something and acting at once. \
    look runs inside the page in front, over and over, many times a second. It only looks, and gives back what to do now: a thing on the page \
    (clicks it), {click: thing}, {into: field, type: "text"} (replaces), {type: "text"} as single keys, {press: "Enter"} in a look of its own, \
    {scroll: 800}, {done: value} to end, or null to keep looking. {click: thing, done: true} is the last click. Each thing is clicked only once while it stays the \
    same. To press the same button again and again: {click: thing, again: true}. It ends with the value itself. Its first input is an object to remember words and numbers in, no things on the page, its second is data. In it you \
    can use find("words", selector), all(selector), field("label"), text(thing), color(thing) as a word such as "green", at(x, y), middle(), \
    shown(thing). These work in inPage too, and look inside frames, which document.querySelector doesn't. In it, count with for...of, not in a forEach, and don't use {...object}, delete or matchAll. Give times or seconds when it never says done
    collect({rows: "table tr", next: () => find("Next")}, "what it collects", {data})   every row of a long list, page after page, each once. \
    rows is a selector or a function inside the page that gives all rows shown now, headline included. read: row => [...] picks the values, else you get \
    the cells or the text. next gives the button for more, or null at the end. Without next it scrolls down by itself. It waits for each page. \
    Gives back the list, for you to use in the same script
    each(list, item => [step, step, ...], "what it does", {data})   the same steps for each thing, one after the other. Each step is a function inside \
    the page, like look: it gives back a thing to click, {into: field("Name"), type: item[0]}, {open: address}, {take: value} to bring something back, \
    null while it isn't there yet, true to go on, "skip" to leave this one out. When several have the same words, the list is their numbers. \
    Get everything on the page first, for example with watch(() => find("More") || {done: true}). Gives back {done, left, taken}
    hold(text)          keeps exactly this text for later scripts in this request, without changing the clipboard. pasteHeld() pastes it once into the destination editor
    paste(rows or "text")   all at once, where the cursor is, or in the biggest editor of the page in front. Use it for anything long, never type. \
    It asks once and checks what arrived. clipboard(rows)   puts it on the clipboard for the person
    copyAll()           the whole text of a page that draws itself, such as a spreadsheet, tabs between the cells
    kept()  goOn()      the rows of the last list, and going on with a long script that was stopped
    outline()           how the page is built: tags, classes, ids. Look at it before you write inPage or watch for a page you only know as text
    say("answer for the person")
    A script that ends with a value shows it to you, and you go on from there. Use find, filter, map and loops for lists. \
    Always give closeTabs, openTabs and clickAll the whole list at once, never one by one. The page changes after a click: call page() again for new ids.
    """
}

/// The agent's way to the browser: the same hands, rules and questions as the quick model's.
public struct ScriptBrowser: AgentBrowser {
    private let hands: BrowserHands

    /// It can read the apps on this Mac too.
    private let apps: Bool

    public init(_ hands: BrowserHands, apps: Bool = false) {
        self.hands = hands
        self.apps = apps
    }

    public var manual: String {
        """
        \(apps ? "The browser and the apps on this Mac can be read and used directly. For anything on a web page, with tabs or in the window of an app" : "A browser is connected, and you can use it directly. For anything on a web page or with tabs"), use this first: an action with \
        "kind": "browser", the script in "text", and a short label in "reason". It needs no coordinates, works on many things at once, and \
        does not move the person's mouse. Click on the screen only when a script can't do it. To know what is on a page, let the script end \
        with page() and read the answer, instead of looking at the picture. Set needsVerification to true when you want to see the result.
        \(ScriptTools.showsIt)
        \(ScriptTools.manual)\(apps ? "\n" + ScriptTools.appManual : "")
        """
    }

    public func hasHeldText() async -> Bool { await hands.progress.held != nil }
    public func changedRequest() async { await hands.changedRequest() }
    public func somethingElseIsInFront() async { await hands.startOver() }

    public func run(_ script: String, said: String) async -> AgentBrowserAnswer {
        await hands.hear(said)
        let ran = await hands.run(script)
        let found = [ran.answer, ran.value].compactMap { $0 }.joined(separator: " ")
        switch ran.end {
        case .finished: return AgentBrowserAnswer(.done, steps: ran.steps, found: found)
        case .failed(let why): return AgentBrowserAnswer(.failed, steps: ran.steps, found: ([ran.answer].compactMap { $0 } + ["The script stopped: \(why)"]).joined(separator: " "))
        case .sensitive: return AgentBrowserAnswer(.failed, steps: ran.steps, found: PageLane.sensitiveLine)
        case .notAllowed: return AgentBrowserAnswer(.notAllowed, steps: ran.steps)
        case .newWords: return AgentBrowserAnswer(.newWords, steps: ran.steps, found: ran.answer ?? "")
        case .stopped: return AgentBrowserAnswer(.stopped, steps: ran.steps)
        case .unsure(let label): return AgentBrowserAnswer(.unsure, steps: ran.steps + [label])
        }
    }
}

#if canImport(JavaScriptCore)
import JavaScriptCore

/// JavaScriptCore is part of macOS. Each script gets a thread and a world of its own, which end with it.
public final class JavaScriptRunner: ScriptRunner {
    /// Its own computing time. Waiting for the browser or for the owner's answer doesn't count.
    private let limitSeconds: Double

    public init(limitSeconds: Double = 3) { self.limitSeconds = limitSeconds }

    /// Asked now and then by JavaScriptCore while a script computes.
    fileprivate final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var waiting: DispatchSemaphore?
        private var late = false
        private var used = 0.0
        private var tell: (@Sendable () -> Void)?
        let limit: Double
        init(limit: Double) { self.limit = limit }

        func stop() {
            let (open, tell) = lock.withLock { () -> (DispatchSemaphore?, (@Sendable () -> Void)?) in
                stopped = true
                return (waiting, self.tell)
            }
            open?.signal()
            tell?()
        }
        func onStop(_ tell: @escaping @Sendable () -> Void) {
            let now = lock.withLock { () -> Bool in
                self.tell = tell
                return stopped
            }
            if now { tell() }
        }
        var isStopped: Bool { lock.withLock { stopped } }
        var isLate: Bool { lock.withLock { late } }
        /// True ends the script.
        func check(after seconds: Double) -> Bool {
            lock.withLock {
                used += seconds
                if used >= limit { late = true }
                return stopped || late
            }
        }
        func wait(for semaphore: DispatchSemaphore) {
            let go = lock.withLock { () -> Bool in
                waiting = semaphore
                return !stopped
            }
            if go { semaphore.wait() }
            lock.withLock { waiting = nil }
        }
    }

    /// Answers once.
    private final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<ScriptEnd, Never>?
        init(_ waiting: CheckedContinuation<ScriptEnd, Never>) { self.waiting = waiting }
        func give(_ end: ScriptEnd) {
            let open = lock.withLock { () -> CheckedContinuation<ScriptEnd, Never>? in
                defer { waiting = nil }
                return waiting
            }
            open?.resume(returning: end)
        }
    }

    private final class Reply: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: String?
        var text: String? {
            get { lock.withLock { kept } }
            set { lock.withLock { kept = newValue } }
        }
    }

    public func run(_ script: String, call: @escaping @Sendable (String, String) async -> String) async -> ScriptEnd {
        let watch = Watch(limit: limitSeconds)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let end = Ending(continuation)
                watch.onStop {
                    // The script ends by itself within a moment. If it ever doesn't, the owner still isn't kept waiting.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { end.give(.stopped) }
                }
                let thread = Thread { end.give(Self.evaluate(script, watch: watch, call: call)) }
                thread.name = "skybreak-script"
                thread.stackSize = 4 << 20
                thread.start()
            }
        } onCancel: { watch.stop() }
    }

    fileprivate static let every = 0.1

    private static func evaluate(_ script: String, watch: Watch, call: @escaping @Sendable (String, String) async -> String) -> ScriptEnd {
        guard let machine = JSVirtualMachine(), let context = JSContext(virtualMachine: machine) else { return .failed("scripts don't work here") }
        let ask: @convention(block) (String, String) -> String = { name, input in
            if watch.isStopped { return #"{"stop":true}"# }
            let done = DispatchSemaphore(value: 0)
            let reply = Reply()
            let work = Task {
                reply.text = await call(name, input)
                done.signal()
            }
            watch.wait(for: done)
            if watch.isStopped { work.cancel(); return #"{"stop":true}"# }
            return reply.text ?? #"{"stop":true}"#
        }
        context.setObject(ask, forKeyedSubscript: "__call" as NSString)
        context.evaluateScript(ScriptTools.prelude)
        guard context.exception == nil else { return .failed("scripts don't work here") }
        guard let group = JSContextGetGroup(context.jsGlobalContextRef) else { return .failed("scripts don't work here") }
        let held = Unmanaged.passRetained(watch)
        defer { held.release() }
        setTimeLimit(group, every, checkTime, held.toOpaque())
        context.objectForKeyedSubscript("__run")?.call(withArguments: [script])
        // The end of a script that uses await comes a moment later, but still before the next line.
        let text = context.objectForKeyedSubscript("__result")?.call(withArguments: [])?.toString() ?? ""
        clearTimeLimit(group)
        if watch.isStopped { return .stopped }
        if watch.isLate { return .failed("the script took too long and was stopped") }
        guard let result = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return .failed("the script ended without a result") }
        if result["stopped"] as? Bool == true { return .stopped }
        if let error = result["error"] as? String { return .failed(error) }
        return .value(result["value"] as? String)
    }
}

/// JavaScriptCore asks once per time limit, so a script that may go on gets a new one.
private func checkTime(_ context: JSContextRef?, _ info: UnsafeMutableRawPointer?) -> Bool {
    guard let context, let info, let group = JSContextGetGroup(context) else { return true }
    if Unmanaged<JavaScriptRunner.Watch>.fromOpaque(info).takeUnretainedValue().check(after: JavaScriptRunner.every) { return true }
    setTimeLimit(group, JavaScriptRunner.every, checkTime, info)
    return false
}

/// Exported by JavaScriptCore, but only declared in its private header. It is the one way to end a loop without an end.
@_silgen_name("JSContextGroupSetExecutionTimeLimit")
private func setTimeLimit(_ group: JSContextGroupRef, _ limit: Double, _ callback: @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool, _ info: UnsafeMutableRawPointer?)

@_silgen_name("JSContextGroupClearExecutionTimeLimit")
private func clearTimeLimit(_ group: JSContextGroupRef)
#endif
