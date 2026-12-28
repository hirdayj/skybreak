import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import SkybreakPage
import SwiftUI

/// Settings, in a window of its own: seven short pages, picked on the dawn at the left. Plain names, and each thing is on the page
/// where you would look for it. The pages for the agent, the look and the memory are in files of their own.
struct SettingsView: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject var web: WebPages
    @ObservedObject var updates: AppUpdates
    @ObservedObject var room: SettingsRoom
    @State private var connects = false
    @State private var showsKeySteps = false
    @State private var advanced = false
    @State private var copied = false

    static let size = CGSize(width: 720, height: 600)

    /// `advanced`: open from the start, for the pictures.
    init(vm: CloudglideViewModel, advanced: Bool = false) {
        self.vm = vm
        web = vm.web
        updates = vm.updates
        room = vm.room
        _advanced = State(initialValue: advanced)
    }

    var body: some View {
        HStack(spacing: 0) {
            rail.frame(width: 168)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(vm.settingsPage.rawValue).font(.system(size: 22, weight: .semibold)).tracking(-0.4).padding(.bottom, 16).accessibilityAddTraits(.isHeader)
                    page
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(EdgeInsets(top: 44, leading: 40, bottom: 28, trailing: 40))
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(vm.settingsPage)
        }
        .environment(\.roomy, true)
        .font(.system(size: 13))
        .foregroundStyle(Ink.text)
        .frame(width: Self.size.width)
        .frame(minHeight: Self.size.height, maxHeight: .infinity)
        .background(Ink.page)
        .ignoresSafeArea()
        .onAppear { WebPages.findBrowsers(); web.refreshSummary() }
        .onDisappear(perform: web.stopCheck)
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 4) {
            SkyMark().fill(.white).frame(width: 36, height: 36).padding(.leading, 5).padding(.bottom, 20).accessibilityHidden(true)
            ForEach(CloudglideTab.allCases) { tab in
                let on = tab == vm.settingsPage
                Button { vm.openSettings(tab: tab) } label: {
                    HStack(spacing: 8) {
                        Text(tab.rawValue).fontWeight(on ? .semibold : .medium)
                        Spacer(minLength: 0)
                        if needsYou(tab) {
                            Image(systemName: "exclamationmark").font(.system(size: 9.5, weight: .heavy)).foregroundStyle(Color(red: 0.769, green: 0.384, blue: 0.039))
                                .frame(width: 16, height: 16).background(Circle().fill(.white)).accessibilityLabel("Needs you")
                        }
                    }
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                    .padding(.leading, 12).padding(.trailing, 8).frame(height: 32)
                    .background { if on { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.2)) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer()
            let version = updates.version.isEmpty ? "Built by hand" : updates.version
            Button { AboutWindow.show(version) } label: {
                Text(version).fontWeight(.semibold).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("About Skybreak").accessibilityHint("Opens About Skybreak")
            // The dawn is light down here, so white would be hard to read.
            .foregroundStyle(Color(red: 0.11, green: 0.16, blue: 0.32))
            .font(.system(size: 11)).padding(.leading, 12)
        }
        .foregroundStyle(.white)
        .padding(EdgeInsets(top: 58, leading: 12, bottom: 20, trailing: 12))
        .background(Ink.dawn)
    }

    private func needsYou(_ tab: CloudglideTab) -> Bool {
        switch tab {
        case .general: updates.problem != nil
        case .models: vm.hasCheckedDiagnostics && !vm.agentIsReady
        case .web: web.connected.isEmpty
        case .voice: vm.modelDownloadProgress == nil && !vm.isVoiceModelInstalled(vm.activeVoiceModel)
        case .access: !vm.allCorePermissionsGranted
        case .look, .memory: false
        }
    }

    @ViewBuilder private var page: some View {
        switch vm.settingsPage {
        case .general: generalPage
        case .models: AgentPage(vm: vm, web: web, room: room)
        case .web: browserPage
        case .voice: voicePage
        case .look: AppearancePage(vm: vm)
        case .access: accessPage
        case .memory: MemoryPage(vm: vm, room: room)
        }
    }

    // MARK: General

    @ViewBuilder private var generalPage: some View {
        // A key that is missing or refused stands on top. Otherwise it is under "Advanced".
        let keyFirst = updates.canUpdate && updates.needsKey && (!updates.hasKey || updates.problem != nil)
        Line(title: "Version", detail: updates.line, warns: updates.problem != nil) {
            if case .ready = updates.stage { small("Restart now") { updates.restart() } }
            else if updates.canUpdate, updates.stage == .idle, updates.hasKey || !updates.needsKey { small("Check for updates") { updates.check() } }
        }
        if keyFirst { updateKey }
        LoginLine()
        SoundsLine()
        Parting()
        PageHead("Shortcuts")
        let wanted = vm.shortcuts.talk.shown
        ShortcutLine(choice: vm.shortcuts, kind: .talk, title: "Talk", works: vm.voiceShortcut, note: vm.voiceShortcut == wanted ? nil : "Another app uses \(wanted)")
        ShortcutLine(choice: vm.shortcuts, kind: .type, title: "Type", works: vm.composerRegistered ? vm.shortcuts.type.shown : nil, note: vm.composerRegistered ? nil : "Another app uses this one")
        Parting()
        if let copy = room.copyReport {
            Line(title: "Report a problem", detail: copied ? "Paste it to whoever helps you. Your words and keys aren't in it." : nil) {
                small(copied ? "Copied" : "Copy report") {
                    copy()
                    copied = true
                }
            }
        }
        Line(title: "Setup") { small("Run again", vm.openWelcome) }
        Line(title: "Restart Skybreak") { small("Restart", vm.restart) }
        Parting()
        Fold("Advanced", open: $advanced) {
            if updates.canUpdate, updates.needsKey, !keyFirst { updateKey }
            if web.candidate() != nil || web.checkResult != nil {
                Line(title: "Model test", detail: web.checking.map { "Testing \($0)" } ?? web.checkResult ?? "Speed and safety") {
                    if web.checking == nil { small("Run", web.check) } else { small("Stop", web.stopCheck) }
                }
            }
            Line(title: "Speed log", detail: speed) {
                if !web.summary.rows.isEmpty {
                    small("Copy", web.copySummary)
                    small("Clear", web.clearTimes)
                }
            }
        }
    }

    private var speed: String {
        let rows = web.summary.rows
        guard let row = rows.first(where: { $0.lane == .page }) ?? rows.first, let middle = row.middle else { return "Nothing yet" }
        return (row.lane == .page ? "Web pages: " : "") + String(format: "%.1f s to the first step", middle / 1000)
    }

    /// Only while the project is private.
    @ViewBuilder private var updateKey: some View {
        Line(title: "GitHub key") {
            if updates.hasKey { small("Remove", updates.removeKey) }
            small(showsKeySteps ? "Close" : updates.hasKey ? "Change" : "Add") { showsKeySteps.toggle() }
        }
        if showsKeySteps {
            Line(mark: .number(1), title: "Open the page on GitHub") { small("Open", updates.openKeyPage) }
            Line(mark: .number(2), title: "Choose only the skybreak-staging repo")
            Line(mark: .number(3), title: "Generate it, and paste it here")
            HStack(spacing: 8) {
                Field(hint: "GitHub key", text: $updates.keyInput, secret: true, submit: saveKey)
                Button("Add", action: saveKey).windowButton(.strong)
            }
            .padding(.vertical, 6)
        }
    }

    private func saveKey() {
        updates.saveKey()
        if updates.hasKey, updates.problem == nil { showsKeySteps = false }
    }

    // MARK: Browser

    @ViewBuilder private var browserPage: some View {
        if web.connected.isEmpty {
            Line(mark: .wrong, title: "No browser connected", detail: "Web pages are slower without one")
            Parting()
            PageHead("Connect Chrome")
            ConnectSteps(web: web)
        } else {
            ForEach(web.connected, id: \.self) { Line(mark: .done, title: $0) { quiet("Connected") } }
            Line(title: "Add browser", detail: "Edge, Brave or Arc") { small(connects ? "Close" : "Connect") { connects.toggle() } }
            if connects { ConnectSteps(web: web, another: true) }
        }
    }

    // MARK: Voice

    @ViewBuilder private var voicePage: some View {
        Line(title: "Always listening", detail: vm.wakes ? "Say \u{201C}\(vm.wakeWord.name)\u{201D} or \u{201C}Skybreak\u{201D} to wake it" : "Click the island to talk") {
            Switch(name: "Always listening", on: $vm.alwaysListens)
        }
        RestLines(vm: vm)
        LanguagesLine(spoken: $vm.spokenLanguages)
        voiceModel
        Line(title: "Microphone") {
            Pick(name: "Microphone", options: [("", "Mac default")] + vm.microphones.map { ($0.id, $0.name) }, picked: vm.microphone) { vm.microphone = $0 }
        }
        Line(title: "Pause length", detail: "How long you can pause before it starts") {
            Segments(name: "Pause length", options: [(Patience.quick, "Short"), (.normal, "Normal"), (.patient, "Long")], picked: $vm.patience)
        }
    }

    private var voiceModel: some View {
        let model = vm.activeVoiceModel, installed = vm.isVoiceModelInstalled(model)
        let coming = vm.downloadingVoiceModelID.map { LocalVoiceModelOption.option(id: $0) }
        let detail = coming.map { installed && $0.id != model.id ? "\($0.shortName). \(model.shortName) works until then." : $0.shortName }
            ?? vm.modelDownloadError ?? (installed ? model.strays(speaking: vm.spokenLanguages) : "Not on this Mac yet")
        return Line(title: "Voice model", detail: detail, warns: coming == nil && detail != nil) {
            if let share = vm.modelDownloadProgress {
                Meter(share: share, width: 80)
                Text("\(Int(share * 100))%").monospacedDigit()
                small("Cancel", vm.cancelVoiceModelDownload)
            } else {
                if !installed {
                    Button("Open folder", action: vm.showModelFolder).windowButton(.link)
                    small("Download") { vm.downloadVoiceModel(model) }
                }
                Pick(name: "Voice model", options: vm.voiceModels.map { ($0.id, "\($0.shortName), \($0.languagesLine), \($0.size)") }, picked: model.id, shown: model.shortName) { vm.selectVoiceModel(.option(id: $0)) }
            }
        }
    }

    // MARK: Permissions

    @ViewBuilder private var accessPage: some View {
        BypassCard(on: Binding(get: { vm.actsWithoutAsking }, set: { vm.setActsWithoutAsking($0) })).padding(.bottom, 16)
        access("Microphone", vm.permissions.microphone == "authorized", "Privacy_Microphone")
        access("Screen recording", vm.permissions.screenRecording, "Privacy_ScreenCapture")
        access(PermissionsManager.controlName, vm.permissions.accessibility, "Privacy_Accessibility")
        if let issue = vm.accessNotice { Text(issue).font(.system(size: 12.5)).foregroundStyle(Ink.orange).padding(.vertical, 6) }
        Parting()
        Line(title: "Share screen while listening", detail: "Screenshots go to \(vm.activeAgentDisplayName)") {
            if vm.sharing { small("Stop sharing", vm.revokeScreen) }
            Switch(name: "Share screen while listening", on: Binding(get: { vm.remembersVision }, set: { vm.rememberVision($0) })).disabled(vm.signingIn != nil)
        }
    }

    private func access(_ title: String, _ on: Bool, _ pane: String) -> some View {
        let old = vm.looksGranted(pane, on: on)
        return Line(mark: on ? .done : .wrong, title: title, detail: old && !on ? CloudglideViewModel.oldGrantWords : nil) {
            if old { Button("Ask again") { vm.askAgain(pane) }.windowButton(.strong) }
            else if !on { Button("Switch on") { vm.requestAccess(pane) }.windowButton(.strong) }
            else { quiet("On") }
        }
    }

    private func small(_ title: String, _ action: @escaping @MainActor () -> Void) -> some View { Button(title, action: action).windowButton(.small) }
    private func quiet(_ text: String) -> some View { Text(text).foregroundStyle(Ink.quiet) }
}

// MARK: Parts of a page

/// Between two groups of lines.
struct Parting: View {
    var body: some View { Rectangle().fill(Ink.line).frame(height: 1).padding(.vertical, 12) }
}

struct PageHead<Right: View>: View {
    let title: String
    @ViewBuilder let right: Right

    init(_ title: String, @ViewBuilder right: () -> Right) {
        self.title = title
        self.right = right()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            Spacer()
            right
        }
        .frame(minHeight: 28)
    }
}

extension PageHead where Right == EmptyView {
    init(_ title: String) { self.init(title) { EmptyView() } }
}

/// What is rarely needed, one click away.
struct Fold<Content: View>: View {
    let title: String
    @Binding var open: Bool
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(_ title: String, open: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        _open = open
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.medium)
                    Chevron(open: open)
                }
                .foregroundStyle(Ink.quiet).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(open ? "Open" : "Closed")
            if open { content.transition(.opacity) }
        }
    }
}

struct Chevron: View {
    let open: Bool
    var body: some View { Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Ink.quiet).rotationEffect(.degrees(open ? 90 : 0)) }
}

/// "Bypass permissions" in the same light as the island while it is on.
struct BypassCard: View {
    @Binding var on: Bool

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Bypass permissions").fontWeight(.medium)
                Text("Asks only before sending email, paying or losing typed text.\nTurns off when you quit.").font(.system(size: 12.5)).foregroundStyle(on ? .white.opacity(0.78) : Ink.quiet)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Switch(name: "Bypass permissions", on: $on, dawn: true)
        }
        .foregroundStyle(on ? .white : Ink.text)
        .padding(16)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            if on { ZStack { shape.fill(InnerGlow.glass); InnerGlow(radius: 14) }.environment(\.colorScheme, .dark) } else { shape.fill(Ink.side) }
        }
    }
}
