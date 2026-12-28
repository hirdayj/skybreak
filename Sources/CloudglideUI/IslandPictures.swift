import AppKit
import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import SkybreakPage
import SwiftUI

/// Takes pictures of the real island in every state, with made-up words, so that it can be looked at without a Mac at hand.
/// GitHub's Mac runs it when the commit message says [pictures].
@MainActor public enum IslandPictures {
    /// Metal and glass don't show up in a picture drawn by AppKit itself, so the plain drawing stands in.
    private(set) static var drawing = false

    public static func take(_ vm: CloudglideViewModel, into folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let screen = NSScreen.main else { return }
        let area = NSRect(x: screen.frame.midX - 480, y: screen.frame.maxY - 320, width: 960, height: 320)
        let wall = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        wall.level = .floating
        let island = FloatingIslandWindowController(vm: vm)
        defer {
            island.hide()
            wall.orderOut(nil)
        }
        vm.setIslandPosition(.topCenter)
        for dark in [false, true] {
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            wall.contentView = NSHostingView(rootView: LinearGradient(
                colors: dark ? [Color(white: 0.24), Color(white: 0.13)] : [Color(red: 0.93, green: 0.84, blue: 0.74), Color(red: 0.62, green: 0.70, blue: 0.75)],
                startPoint: .top, endPoint: .bottom))
            wall.orderFrontRegardless()
            island.show()
            for (name, set) in states {
                clear(vm)
                set(vm)
                try await Task.sleep(for: .milliseconds(1_100))
                let file = folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light")")
                try together(island, dark: dark)?.write(to: file.appendingPathExtension("plain.png"))
                // The real screen, with glass and movement, when macOS lets this program see it.
                let camera = Process()
                camera.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                camera.arguments = ["-x", "-R", "\(Int(area.minX)),0,\(Int(area.width)),\(Int(area.height))", file.appendingPathExtension("png").path]
                try? camera.run()
                camera.waitUntilExit()
            }
        }
        clear(vm)
        island.hide()
        try drift(into: folder)
        try marks(into: folder)
        try light(into: folder)
        let card = LongAnswerWindow(vm: vm)
        vm.island.keep(IslandChecks.longWords)
        try await Task.sleep(for: .milliseconds(400))
        try plainPicture(card.window, to: folder.appendingPathComponent("8b-long-answer.plain.png"))
        vm.island.closeLong()
        try await windows(vm, into: folder)
        try await menus(vm, into: folder)
        NSApplication.shared.appearance = nil
    }

    /// The island and the words beside it, which are in a window of their own.
    private static func together(_ island: FloatingIslandWindowController, dark: Bool) -> Data? {
        guard let front = plainPicture(island.panel), let back = plainPicture(island.behind) else { return nil }
        // The pill is in the middle of both, and opens down here.
        let size = CGSize(width: 1_100, height: 340), below: CGFloat = 300
        guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        picture.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        (dark ? NSColor(white: 0.2, alpha: 1) : NSColor(red: 0.82, green: 0.79, blue: 0.74, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        for part in [back, front] {
            part.draw(in: NSRect(x: (size.width - part.size.width) / 2, y: below - part.size.height / 2, width: part.size.width, height: part.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        if let content = island.panel.contentView {
            putMarks(of: content, at: CGPoint(x: (size.width - content.bounds.width) / 2, y: below - content.bounds.height / 2))
        }
        NSGraphicsContext.current?.flushGraphics()
        return picture.representation(using: .png, properties: [:])
    }

    /// The dust by itself: at rest, after five minutes, and a few moments of work.
    private static func drift(into folder: URL) throws {
        guard let renderer = try DriftRenderer() else { return }
        func shoot(_ swarm: DriftSwarm, _ name: String, across: Float, dark: Bool = false) throws {
            try renderer.picture(of: swarm, across: across, down: 48, dark: dark)?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("drift-\(name).png"))
        }
        var swarm = DriftSwarm()
        try shoot(swarm, "1-rest", across: 66)
        for _ in 0..<6_000 { swarm.step(ms: 50, hearing: 0, working: 0, level: 0) }
        try shoot(swarm, "2-rest-later", across: 66)
        try shoot(swarm, "3-rest-dark", across: 66, dark: true)
        for moment in 1...3 {
            for _ in 0..<120 { swarm.step(ms: 16, hearing: 0, working: 1, level: 0) }
            try shoot(swarm, "4-work-\(moment)", across: 146)
        }
        for _ in 0..<60 { swarm.step(ms: 16, hearing: 1, working: 0, level: 0.7) }
        try shoot(swarm, "5-hearing", across: 111)
    }

    /// The S by itself, as the graphics chip draws it: at rest and at work, while it asks and while it doesn't.
    private static func marks(into folder: URL) throws {
        guard let renderer = try FilmRenderer() else { return }
        for (name, hearing, working, dawn, off) in [("1-rest", 0.0, 0.0, 0.0, 0.0), ("2-work", 0, 1, 0, 0), ("3-rest-not-asking", 0, 0, 1, 0), ("4-work-not-asking", 0, 1, 1, 0),
                                                    ("5-off", 0, 0, 0, 1), ("6-off-not-asking", 0, 0, 1, 1), ("7-hearing", 1, 0, 0, 0)] {
            let frame = MarkFrame(time: 1.3, hearing: hearing, signal: .zero, working: working, dawn: dawn, off: off, still: false)
            try renderer.picture(of: frame)?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("mark-\(name).png"))
        }
    }

    /// Setup and Settings, every page, with made-up people and numbers.
    private static func windows(_ vm: CloudglideViewModel, into folder: URL) async throws {
        let windows = SkybreakWindows(vm: vm)
        func health(_ id: String, _ available: Bool, _ reason: String = "Signed out") -> ProviderHealth {
            ProviderHealth(providerID: id, available: available, reason: reason, capabilities: ProviderRegistry.makeProvider(id: id).capabilities)
        }
        func note(_ key: String, _ text: String, _ scope: MemoryScope) -> MemoryRecord {
            MemoryRecord(id: key, scope: scope, key: key, content: text, createdAt: Date(), updatedAt: Date())
        }
        let nobody = [health("claude-subscription", false), health("codex-subscription", false, "codex CLI not found"), health("acp-opencode", false, "OpenCode CLI not found")]
        let someone = [health("claude-subscription", true)] + nobody.dropFirst()
        var signedIn = nobody, allowed = false, agent = "claude-subscription", voices: Set<String> = [], rests = false
        let finds = InstallSteps.finds
        InstallSteps.finds = { _ in false }
        defer { InstallSteps.finds = finds }
        func shoot(_ kind: SkybreakWindow, _ name: String) async throws {
            windows.show(kind)
            // The app looks at the real ones again and again, so these go in just before.
            for _ in 0..<5 {
                vm.providerHealths = signedIn
                vm.selectedProviderID = agent
                vm.installedVoiceModelIDs = voices
                vm.asleep = rests
                vm.permissions = PermissionStatus(screenRecording: allowed, accessibility: allowed, microphone: allowed ? "authorized" : "notDetermined")
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let window = windows.window(kind) else { return }
            if kind == .setup { return try setupPicture(window, to: folder.appendingPathComponent(name + ".plain.png")) }
            try plainPicture(window, to: folder.appendingPathComponent(name + ".plain.png"))
        }
        for dark in [false, true] {
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let look = dark ? "dark" : "light"
            vm.showingWelcome = true
            vm.hasCheckedDiagnostics = true
            vm.web.pretend(connected: [], summary: TimingSummary([]))
            (signedIn, allowed) = (nobody, false)
            vm.downloadingVoiceModelID = vm.selectedVoiceModelID
            vm.modelDownloadProgress = 0.4
            func page(_ page: SetupPage, _ name: String) async throws {
                vm.setupPage = page
                windows.show(.setup)
                // The sky moves up behind it. The other half of the time passes in `shoot`.
                try await Task.sleep(for: .milliseconds(700))
                try await shoot(.setup, "setup-\(name)-\(look)")
            }
            try await page(.hello, "0-hello")
            try await page(.voice, "1-voice")
            try await page(.screen, "2-screen")
            try await page(.agent, "3-agent-signed-out")
            try await page(.tryIt, "6-try-missing")
            vm.installing = "codex-subscription"
            try await page(.agent, "3-agent-get")
            vm.installing = CloudglideViewModel.ownKeyPage
            try await page(.agent, "3-agent-key")
            vm.installing = nil
            (signedIn, allowed) = (someone, true)
            try await page(.agent, "3-agent")
            (signedIn, agent) = (someone + [health("acp-cursor", true)], "acp-cursor")
            try await page(.quick, "3-quick")
            (signedIn, agent) = (someone, "claude-subscription")
            try await page(.chrome, "4-chrome")
            (vm.connecting.byItself, vm.connecting.done) = (true, 1)
            try await page(.chrome, "4-chrome-running")
            (vm.connecting.byItself, vm.connecting.byHand) = (false, true)
            try await page(.chrome, "4-chrome-by-hand")
            (vm.connecting.byHand, vm.connecting.done) = (false, 0)
            let always = vm.alwaysListens
            defer { vm.alwaysListens = always }
            try await page(.listen, "5-listen")
            for on in [true, false] {
                vm.alwaysListens = on
                try await page(.listening, on ? "5-always" : "5-press")
                if on { try await page(.tryIt, "6-try-missing-some") }
                (voices, vm.downloadingVoiceModelID, vm.modelDownloadProgress) = ([vm.selectedVoiceModelID], nil, nil)
                // Really resting needs a microphone.
                rests = on
                try await page(.tryIt, on ? "6-try" : "6-try-press")
                rests = false
            }
            try await page(.ask, "5-ask")
            // Connected while the owner is on another page, or the setup would go on by itself.
            vm.web.pretend(connected: ["Google Chrome"], summary: TimingSummary([]))
            try await Task.sleep(for: .milliseconds(200))
            try await page(.chrome, "4-chrome-connected")
            vm.web.pretend(connected: [], summary: TimingSummary([]))
            voices = []
            vm.alwaysListens = true
            try await page(.done, "7-done")
            windows.window(.setup)?.close()

            (signedIn, allowed) = (nobody, false)
            (vm.downloadingVoiceModelID, vm.modelDownloadProgress) = (vm.selectedVoiceModelID, 0.4)
            for page in [CloudglideTab.models, .web, .access, .voice] {
                vm.settingsPage = page
                try await shoot(.settings, "settings-0-missing-\(page.rawValue)-\(look)")
            }
            (signedIn, allowed) = (someone, true)
            vm.downloadingVoiceModelID = nil
            vm.modelDownloadProgress = nil
            vm.web.pretend(connected: ["Google Chrome"], summary: TimingSummary([]))
            vm.voiceShortcut = "\u{2303}\u{2325}Space"
            vm.composerRegistered = true
            vm.memories = [note("Printer", "Harbor Print, posters on matte paper", .global), note("Trains", "Window seat, never before nine", .preference)]
            vm.room.jobs = [
                SettingsRoom.Job(id: "1", request: "Reply to Harbor Print that Saturday works", steps: ["Opened the mail", "Wrote the reply"], result: "Sent", at: Date()),
                SettingsRoom.Job(id: "2", request: "Look up trains to the coast", steps: ["Searched for trains"], result: "Stopped", at: Date().addingTimeInterval(-86_400))
            ]
            vm.updates.pretend(version: "0.3.1 alpha", build: 220)
            vm.room.use = SettingsRoom.Use(line: "31 requests today, 4 with screenshots", limits: ["No limit", "100 requests"], limit: "No limit")
            vm.room.copyReport = {}
            for page in CloudglideTab.allCases {
                vm.settingsPage = page
                try await shoot(.settings, "settings-\(page.rawValue)-\(look)")
            }
            vm.settingsPage = .voice
            vm.alwaysListens = false
            try await shoot(.settings, "settings-Voice-not-always-\(look)")
            vm.alwaysListens = true
            let asked = vm.actsWithoutAsking
            vm.setActsWithoutAsking(true)
            for page in [CloudglideTab.look, .access] {
                vm.settingsPage = page
                try await shoot(.settings, "settings-\(page.rawValue)-bypassing-\(look)")
            }
            vm.setActsWithoutAsking(asked)
            windows.window(.settings)?.close()
            vm.settingsPage = .general
            let opened = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsView.size.width, height: 860), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            opened.isReleasedWhenClosed = false
            opened.contentView = NSHostingView(rootView: SettingsView(vm: vm, advanced: true))
            opened.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(500))
            try plainPicture(opened, to: folder.appendingPathComponent("settings-General-open-\(look).plain.png"))
            opened.orderOut(nil)
            let about = AboutWindow.make("0.3.1 alpha")
            about.center()
            about.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(300))
            try plainPicture(about, to: folder.appendingPathComponent("small-about-\(look).plain.png"))
            about.orderOut(nil)
            for (name, title, detail, notes, buttons) in [
                ("install", "Put Skybreak in Applications?", "It needs to be there to update itself.", [], ["Copy and open", "Run once", "Cancel"]),
                ("update", "An update is ready", "Your settings stay.", ["Setup in a window of its own", "ChatGPT has a fast model now"], ["Restart now", "Later"])
            ] as [(String, String, String, [String], [String])] {
                let window = SmallWindow.make(title, detail, notes: notes, buttons: buttons) { _ in }
                window.center()
                window.orderFrontRegardless()
                try await Task.sleep(for: .milliseconds(300))
                try plainPicture(window, to: folder.appendingPathComponent("small-\(name)-\(look).plain.png"))
                window.orderOut(nil)
            }
        }
        vm.modelDownloadProgress = nil
        vm.downloadingVoiceModelID = nil
    }

    /// The menu in the menu bar, opened for real, in every situation.
    private static func menus(_ vm: CloudglideViewModel, into folder: URL) async throws {
        func health(_ id: String) -> ProviderHealth { ProviderHealth(providerID: id, available: true, reason: "", capabilities: ProviderRegistry.makeProvider(id: id).capabilities) }
        for dark in [false, true] {
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for name in ["1-every-day", "2-update", "3-working", "4-missing", "5-bypassing"] {
                clear(vm)
                vm.selectedProviderID = "codex-subscription"
                vm.providerHealths = [health("claude-subscription"), health("codex-subscription")]
                vm.hasCheckedDiagnostics = true
                vm.web.pretend(connected: ["Google Chrome"], summary: TimingSummary([]))
                vm.permissions = PermissionStatus(screenRecording: name != "4-missing", accessibility: true, microphone: "authorized")
                vm.installedVoiceModelIDs.insert(vm.activeVoiceModel.id)
                vm.updates.pretend(name == "2-update" ? .ready(141) : .idle)
                if name == "3-working" { vm.state = .acting(label: "Opening the page") }
                vm.setActsWithoutAsking(name == "5-bypassing")
                let made = SkybreakMenu(vm, island: (shown: { true }, show: {}), quit: {})
                let before = Set(NSApp.windows.map(ObjectIdentifier.init))
                var failed: (any Error)?
                // An open menu holds everything up, so the picture is taken from inside its own loop.
                let timer = Timer(timeInterval: 0.7, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        let open = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
                        print("   the menu \(name): \(open.map { "\(type(of: $0)) \(Int($0.frame.width)) x \(Int($0.frame.height))" }), lines \(made.menu.items.map(\.title))")
                        do { for (index, window) in open.enumerated() { try plainPicture(window, to: folder.appendingPathComponent("menu-\(name)-\(index)-\(dark ? "dark" : "light").plain.png")) } } catch { failed = error }
                        made.menu.cancelTrackingWithoutAnimation()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                made.menu.popUp(positioning: nil, at: NSPoint(x: (NSScreen.main?.frame.midX ?? 600), y: (NSScreen.main?.frame.maxY ?? 800) - 200), in: nil)
                timer.invalidate()
                if let failed { throw failed }
            }
        }
        vm.updates.pretend(.idle)
        clear(vm)
    }

    static func clear(_ vm: CloudglideViewModel) {
        if vm.isExpanded { vm.collapseComposer() }
        vm.isListening = false
        vm.asleep = false
        vm.audioLevel = 0
        vm.partialTranscript = ""
        vm.pendingConfirmation = nil
        vm.heldRequest = nil
        vm.upNext = []
        vm.dropKept()
        vm.hovered = false
        vm.dismissToast()
        vm.dismissAnswer()
        vm.composerText = ""
        vm.state = .idle
        vm.setActsWithoutAsking(false)
    }

    private static let states: [(String, @MainActor (CloudglideViewModel) -> Void)] = [
        ("1-off", { _ in }),
        ("1b-resting", { $0.asleep = true }),
        ("2-pointing", { $0.hovered = true }),
        ("2c-pointing-resting", { vm in
            vm.asleep = true
            vm.hovered = true
        }),
        ("2b-pointing-not-asking", { vm in
            vm.setActsWithoutAsking(true)
            vm.hovered = true
        }),
        ("3b-listening-pointing", { vm in
            vm.isListening = true
            vm.hovered = true
        }),
        ("3c-listening-quiet", { $0.isListening = true }),
        ("3-listening", { vm in
            vm.isListening = true
            vm.audioLevel = 0.5
            vm.partialTranscript = "Find a"
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                vm.partialTranscript = "Find a blue mug"
            }
        }),
        ("4-working", { vm in
            vm.isListening = true
            vm.state = .acting(label: "Looking for blue mugs")
            vm.partialTranscript = "The green one"
        }),
        ("4b-begins", { vm in
            vm.isListening = true
            vm.island.asks("Reply to Harbor Print that Saturday works")
            vm.state = .thinking(label: "Understanding")
        }),
        ("4c-done", { vm in
            vm.isListening = true
            vm.showDone("Sent the reply")
        }),
        ("5-steps", { vm in
            vm.isListening = true
            vm.island.asks("Reply to the print shop")
            for step in ["Opening the invoice", "Reading it", "Writing the reply"] { vm.state = .acting(label: step) }
        }),
        ("5b-plan", { planned($0) }),
        ("5c-plan-talking", { vm in
            planned(vm)
            vm.partialTranscript = "And check Saturday"
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                vm.partialTranscript = "And check Saturday in the calendar"
            }
        }),
        ("5d-waiting", { vm in
            planned(vm)
            vm.upNext = ["Check Saturday in the calendar"]
        }),
        ("5e-two-waiting", { vm in
            planned(vm)
            vm.upNext = ["Check Saturday in the calendar", "Text Sample that I am late"]
        }),
        ("5f-corrected", { vm in
            planned(vm, posters: "twelve")
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                vm.island.corrects()
                vm.island.heard(.plan(plan("fourteen")))
            }
        }),
        ("5g-done", { vm in
            planned(vm)
            vm.finishedWell()
            vm.state = .listening(partialTranscript: "")
            vm.showDone("Sending it")
        }),
        ("6-asking", { asks($0) }),
        ("6b-asking-talking", { vm in
            asks(vm)
            vm.partialTranscript = "Yes, but first tell me what it says about the posters"
        }),
        ("6c-asking-alone", { vm in
            let ask = PendingConfirmation(action: DesktopAction(kind: .click, reason: "Click the blue button"), riskReason: "This sends a message.", targetApp: "mail.example")
            vm.pendingConfirmation = ask
            vm.state = .awaitingConfirmation(ask)
        }),
        ("7-not-asking", { vm in
            vm.setActsWithoutAsking(true)
            vm.state = .acting(label: "Sending it")
        }),
        ("7b-not-asking-resting", { $0.setActsWithoutAsking(true) }),
        ("7c-not-asking-listening", { vm in
            vm.setActsWithoutAsking(true)
            vm.isListening = true
            vm.audioLevel = 0.5
        }),
        ("7d-not-asking-answer", { vm in
            vm.setActsWithoutAsking(true)
            _ = vm.island.say("Sent. Harbor Print has your reply.")
        }),
        ("8-answer", { vm in
            _ = vm.island.say("Twelve posters, $84.00 in total. They are waiting for your OK to print.")
        }),
        ("8e-answer-done", { vm in
            planned(vm)
            vm.finishedWell()
            vm.state = .idle
            _ = vm.island.say("Sent. Fourteen posters cost $98.")
        }),
        ("8f-choices", { vm in
            vm.isListening = true
            vm.island.heard(.choices(["6:30", "7:45", "8:15"]))
            _ = vm.island.say("7:00 is full. Which time?")
        }),
        ("8c-answer-talking", { vm in
            _ = vm.island.say("How long should the meeting be?")
            vm.isListening = true
            vm.partialTranscript = "Half an hour, and"
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                vm.partialTranscript = "Half an hour, and turn off"
            }
        }),
        ("8d-answer-working", { vm in
            _ = vm.island.say("How long should the meeting be?")
            vm.isListening = true
            vm.state = .acting(label: "Setting it to 30 minutes")
        }),
        ("9-missing", { $0.showAmbientToast("This browser isn't connected, so it goes slower.", opens: .web) }),
        ("9c-paused", { vm in
            vm.isListening = true
            vm.keptForLater = KeptForLater(title: "Paused", jobs: ["Check that the meeting is in the calendar", "Open the mail"].map { .init(request: $0, said: $0, began: true) })
        }),
        ("9b-company", { $0.heldRequest = HeldRequest(agent: "acp-cursor", text: "Open the invoice", voiceMs: nil, fromVoice: false) }),
        ("10c-typing-empty", { $0.openComposer() }),
        ("10-typing", { vm in
            vm.openComposer()
            vm.composerText = "Look up trains to the coast"
        }),
        ("10b-typing-talking", { vm in
            vm.openComposer()
            vm.isListening = true
            vm.partialTranscript = "And the return on Sunday"
        })
    ]

    private static func plan(_ posters: String) -> JobPlan {
        JobPlan(title: "Reply to the print shop", steps: ["Open the invoice", "Read what it costs", "Write the reply, \(posters) posters", "Send it"], now: 2)!
    }

    private static func planned(_ vm: CloudglideViewModel, posters: String = "fourteen") {
        vm.isListening = true
        vm.island.asks("Reply to the print shop")
        vm.state = .acting(label: "Writing the reply")
        vm.island.heard(.plan(plan(posters)))
    }

    private static func asks(_ vm: CloudglideViewModel) {
        planned(vm)
        vm.island.heard(.at(4))
        let ask = PendingConfirmation(action: DesktopAction(kind: .click, reason: "Send the reply to Harbor Print"), riskReason: "This sends a message.", targetApp: "mail.example")
        vm.pendingConfirmation = ask
        vm.state = .awaitingConfirmation(ask)
    }

    /// The darkness around a button, and the note beside something tiny.
    private static func light(into folder: URL) throws {
        let size = CGSize(width: 700, height: 400)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let page = VStack(alignment: .leading, spacing: 34) {
            ForEach(["Name", "Address", "Language"], id: \.self) { name in
                HStack {
                    Text(name)
                    Spacer()
                    Text("Change").padding(.horizontal, 14).padding(.vertical, 6).background(.blue, in: RoundedRectangle(cornerRadius: 7)).foregroundStyle(.white)
                }
            }
        }
        .font(.system(size: 15)).foregroundStyle(.black).padding(60).frame(width: size.width, height: size.height, alignment: .topLeading).background(.white)
        let box = CGRect(x: 557, y: 245, width: 81, height: 31)
        for (name, kind) in [("1-button", AnnotationKind.highlightBox), ("2-note", AnnotationKind.callout)] {
            let host = NSView(frame: NSRect(origin: .zero, size: size))
            host.wantsLayer = true
            let below = NSHostingView(rootView: page), above = NSView(frame: host.frame)
            below.frame = host.frame
            above.wantsLayer = true
            host.addSubview(below)
            host.addSubview(above)
            window.contentView = host
            window.orderFrontRegardless()
            let ink = SpatialInk(host: above)
            ink.draw(ScreenAnnotation(kind: kind, label: "The address they send it to"), rect: box, point: nil, end: nil, points: [])
            ink.finishDrawing()
            try plainPicture(window)?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("light-\(name).png"))
            ink.clearDrawing()
        }
    }

    static func plainPicture(_ window: NSWindow) -> NSBitmapImageRep? {
        drawing = true
        defer { drawing = false }
        guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    /// The S comes from the graphics chip, so it is put in where it stands.
    private static func putMarks(of content: NSView, at corner: CGPoint) {
        func put(_ view: NSView, _ opacity: CGFloat) {
            let opacity = opacity * view.alphaValue * CGFloat(view.layer?.opacity ?? 1)
            if let metal = view as? QuietMetalView, let mark = metal.still?() {
                var box = metal.convert(metal.bounds, to: content)
                if content.isFlipped { box.origin.y = content.bounds.height - box.maxY }
                mark.draw(in: box.offsetBy(dx: corner.x, dy: corner.y), from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: false, hints: nil)
            }
            view.subviews.forEach { put($0, opacity) }
        }
        put(content, 1)
    }

    /// The setup, twice as fine and with the S in it.
    private static func setupPicture(_ window: NSWindow, to file: URL) throws {
        drawing = true
        defer { drawing = false }
        guard let view = window.contentView, let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        picture.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: picture)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        putMarks(of: view, at: .zero)
        NSGraphicsContext.current?.flushGraphics()
        try picture.representation(using: .png, properties: [:])?.write(to: file)
    }

    private static func plainPicture(_ window: NSWindow, to file: URL) throws {
        try plainPicture(window)?.representation(using: .png, properties: [:])?.write(to: file)
    }
}
