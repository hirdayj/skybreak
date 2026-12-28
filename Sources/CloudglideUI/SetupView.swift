import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import SkybreakPage
import SwiftUI

/// From the first opening to the first request that works: hello, then one thing at a time. The window is one sky, with one card on it.
struct SetupView: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject var web: WebPages
    @ObservedObject var island: IslandState
    @ObservedObject var connecting: BrowserConnecting
    @State private var asked: Set<String> = []
    @State private var quick = WebPages.Choice.cerebras
    @Environment(\.accessibilityReduceMotion) private var reduced

    static let size = CGSize(width: 700, height: 500)
    static let sentence = "look up the northern lights on Wikipedia"

    init(vm: CloudglideViewModel) {
        self.vm = vm
        web = vm.web
        island = vm.island
        connecting = vm.connecting
    }

    var body: some View {
        ZStack {
            SetupSky(dawn: vm.setupPage.dawn)
            if vm.setupPage == .hello { greeting.transition(.opacity) } else { steps.transition(.opacity) }
        }
        .font(.system(size: 13.5))
        .foregroundStyle(.white)
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .animation(reduced ? nil : .smooth(duration: 1.1), value: vm.setupPage.dawn)
        .ignoresSafeArea()
        .onChange(of: vm.seesTheScreen) { goOn(from: .screen) }
        .onChange(of: web.connected.isEmpty) { goOn(from: .chrome) }
        .onChange(of: vm.setupIsReady, initial: true) { vm.restFromStart() }
    }

    /// It works now, so there is nothing left to press. A moment first, to see the check.
    private func goOn(from page: SetupPage) {
        func isOn() -> Bool { vm.setupPage == page && (page == .screen ? vm.seesTheScreen : !web.connected.isEmpty) }
        guard isOn() else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(1_200))
            if isOn() { vm.setupGoesOn() }
        }
    }

    private var greeting: some View {
        VStack(spacing: 0) {
            Spacer()
            ArrivingMark().frame(width: 132, height: 132)
            Text("Meet Skybreak.").font(.system(size: 38, weight: .bold)).tracking(-1).padding(.top, 26).accessibilityAddTraits(.isHeader)
            Text("Talk to your Mac. It does the rest.").font(.system(size: 16)).padding(.top, 6)
            Text(verbatim: "Made by " + AboutWindow.maker).font(.system(size: 14)).padding(.top, 10)
            Spacer()
            Button("Get started") { vm.setupGoesOn() }.buttonStyle(SkyButton()).keyboardShortcut(.defaultAction)
        }
        .padding(.bottom, 44)
        .frame(maxWidth: .infinity)
    }

    private var steps: some View {
        VStack(spacing: 0) {
            Button { goBack() } label: { SetupMark(strokes: vm.setupPage.strokes).frame(width: 50, height: 50).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("A step back")
                .accessibilityLabel("A step back")
            VStack(spacing: 0) {
                Text(words.title).font(.system(size: 27, weight: .bold)).tracking(-0.5).padding(.top, 10).accessibilityAddTraits(.isHeader)
                Text(words.line).font(.system(size: 15)).multilineTextAlignment(.center).padding(.top, 3)
                VStack(spacing: 14) { middle }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let note { SkyNote(text: note).padding(.bottom, 12) }
                HStack(spacing: 10) { base }.frame(minHeight: 40)
            }
            .id(vm.setupPage.rawValue + (vm.installing ?? ""))
            .transition(.opacity)
            .animation(reduced ? nil : .easeOut(duration: 0.2), value: vm.setupPage)
        }
        .padding(.top, 26).padding(.bottom, 26).padding(.horizontal, 40)
    }

    private func goBack() {
        if vm.installing != nil {
            vm.installing = nil
            vm.onSetupBeside?(false)
        } else { vm.setupGoes(to: vm.setupPage.before) }
    }

    private var installing: CloudglideViewModel.SubscriptionProviderItem? { vm.subscriptionProviders.first { $0.id == vm.installing } }
    private var talkKey: String { vm.voiceShortcut ?? vm.shortcuts.talk.shown }

    // MARK: Words

    private var words: (title: String, line: String) {
        switch vm.setupPage {
        case .hello: ("", "")
        case .voice: ("Set up voice", "Your voice stays on this Mac.")
        case .screen: ("Allow screen access", "So that it can see and click in your apps.")
        case .agent where vm.installing == CloudglideViewModel.ownKeyPage: ("Use your own key", "Instead of a subscription.")
        case .agent: installing.map { ("Get \($0.title)", "Once, in Terminal.") } ?? ("Choose an agent", "The AI that does the thinking.")
        case .quick: ("Make web pages quick", "\(vm.activeAgentDisplayName) has no fast model yet.")
        case .chrome: (web.connected.isEmpty ? "Connect Chrome" : "\(web.connected[0].replacingOccurrences(of: "Google ", with: "")) is connected", "A small extension lets it use web pages directly.")
        case .listen: ("How should it listen?", "You can change this in Settings.")
        case .listening: vm.alwaysListens ? ("Always on", "Say \u{201C}\(vm.wakeWord.name)\u{201D}, then a task.") : ("Press to talk", "Press \(talkKey), then say a task.")
        case .ask: ("When should it ask you?", "Some steps can\u{2019}t be undone, like deleting a file.")
        case .tryIt: ("Try it", vm.alwaysListens ? "Say this, or anything else." : "Press \(talkKey) and say this, or anything else.")
        case .done: ("You\u{2019}re set", vm.actsWithoutAsking ? "It asks only before email, paying or losing typed text." : "It asks before it sends, deletes or pays.")
        }
    }

    /// Small print, only where money, privacy or something missing is at stake.
    private var note: String? {
        switch vm.setupPage {
        case .screen where !vm.permissions.screenRecording && asked.contains("Privacy_ScreenCapture"): return "Switched it on? Then restart. It goes on here."
        case .agent where vm.installing == nil:
            if let said = vm.loginMessage, vm.signingIn == nil, !vm.agentIsReady { return OnboardingEvaluator.sanitizeCredentialFreeStatus(said) }
            return vm.agentIsReady ? CompanyRule.company(of: vm.selectedProviderID).line : nil
        case .quick: return quick == .claudeAPI ? vm.loginMessage : nil
        case .chrome where web.connected.isEmpty:
            if WebPages.forExtension == nil { return "Chrome isn't on this Mac. Edge, Brave and Arc work too." }
            return ConnectTiles.hint(connecting, sees: vm.permissions.accessibility)
        case .listening where vm.restAfter > 0:
            let after = vm.restAfter < 60 ? "\(vm.restAfter) quiet seconds" : vm.restAfter == 60 ? "a quiet minute" : "\(vm.restAfter / 60) quiet minutes"
            return "After \(after) it " + (vm.alwaysListens ? "rests again." : "turns off again.")
        case .ask: return "Hold the island to switch at any time. Bypassing turns off when you quit."
        case .tryIt: return vm.ambientToast ?? (vm.setupIsReady ? "\u{201C}Stop\u{201D} or Esc stops it." : nil)
        default: return nil
        }
    }

    // MARK: The card

    @ViewBuilder private var middle: some View {
        switch vm.setupPage {
        case .hello: EmptyView()
        case .voice: voice
        case .screen:
            SetupCard {
                access(PermissionsManager.controlName, "cursorarrow", vm.permissions.accessibility, refused: asked.contains("Privacy_Accessibility"), "Privacy_Accessibility")
                access("Screen Recording", "display", vm.permissions.screenRecording, refused: asked.contains("Privacy_ScreenCapture"), "Privacy_ScreenCapture", next: vm.permissions.accessibility || asked.contains("Privacy_Accessibility"))
            }
        case .agent where vm.installing == CloudglideViewModel.ownKeyPage: SetupCard { OwnKey(vm: vm, onboarding: true).padding(.vertical, 10) }
        case .agent:
            if let installing { SetupCard { InstallSteps(vm: vm, agent: installing) } } else { agents }
        case .quick:
            SetupCard {
                pick("Cerebras key", "Page text goes to Cerebras", .cerebras)
                if quick == .cerebras, !web.hasCerebrasKey { CerebrasKey(web: web).padding(.bottom, 10) }
                pick("Claude key", "Page text goes to Claude", .claudeAPI)
                if quick == .claudeAPI, !vm.storedDirectKeys.contains(DirectAPI.anthropic.rawValue) { ClaudeKey(vm: vm).padding(.bottom, 10) }
                pick("Neither", "Works, but slower", .off)
            }
        case .chrome:
            if let problem = web.problem, !web.extensionReady { SetupCard { Line(mark: .wrong, title: "Not ready", detail: problem) } }
            else { ConnectTiles(vm: vm, web: web, connecting: connecting) }
        case .listen:
            HStack(spacing: 12) {
                SetupChoice(title: "Always on", detail: "Say \u{201C}\(vm.wakeWord.name)\u{201D} any time", pick: { listens(true) }) { PictureIsland(state: .resting) }
                SetupChoice(title: "Press to talk", detail: "Only when you press a key", pick: { listens(false) }) { Keycap(text: talkKey) }
            }
        case .listening: ListeningTiles(always: vm.alwaysListens, word: vm.wakeWord.name, key: talkKey)
        case .ask:
            HStack(spacing: 12) {
                SetupChoice(title: "Ask first", detail: "Asks before it sends,\ndeletes or pays", pick: { vm.setupAsks(first: true) }) { PictureIsland(state: .asking("Delete 3 files?")) }
                SetupChoice(title: "Bypass permissions", detail: "Asks only before email,\npaying or losing typed text", pick: { vm.setupAsks(first: false) }) { PictureIsland(state: .working("Deleting 3 files"), bypasses: true) }
            }
        case .tryIt: if vm.setupIsReady { tryIt } else { SetupCard { missing } }
        case .done:
            SetupCard {
                Line(title: "Talk") { Key(talkKey) }
                Line(title: "Type") { Key(vm.shortcuts.type.shown) }
                Line(title: "Stop") { Key("esc") }
            }
        }
    }

    private func listens(_ always: Bool) {
        vm.alwaysListens = always
        vm.setupGoesOn()
    }

    /// Everything has a button that goes on. Only one is white.
    @ViewBuilder private var base: some View {
        switch vm.setupPage {
        case .hello, .listen, .ask: EmptyView()
        case .voice: next(vm.hearsYou)
        case .screen:
            if vm.seesTheScreen { next(true) } else {
                next(false)
                if !vm.permissions.screenRecording, asked.contains("Privacy_ScreenCapture") { Button("Restart", action: vm.restart).buttonStyle(SkyButton()) }
            }
        case .agent where vm.installing != nil: Button("Back", action: goBack).buttonStyle(SkyButton(quiet: true))
        case .agent:
            if vm.agentIsReady {
                Button("Continue with \(vm.activeAgentDisplayName)") {
                    // The line above the button says where everything goes.
                    vm.agree(to: vm.selectedProviderID)
                    vm.setupGoesOn()
                }
                .buttonStyle(SkyButton()).keyboardShortcut(.defaultAction)
            } else { next(false) }
        case .quick:
            let ready = quick == .off || (quick == .cerebras ? web.hasCerebrasKey : vm.storedDirectKeys.contains(DirectAPI.anthropic.rawValue))
            Button("Back", action: goBack).buttonStyle(SkyButton(quiet: true))
            if ready {
                Button(quick == .off ? "Go on without" : "Continue") {
                    web.choice = quick
                    vm.setupGoesOn()
                }
                .buttonStyle(SkyButton())
            }
        case .chrome:
            if !web.connected.isEmpty { next(true) }
            else if connecting.byItself { Button("Stop", action: connecting.stop).buttonStyle(SkyButton(quiet: true)) }
            else {
                let can = vm.permissions.accessibility && web.extensionReady && WebPages.forExtension != nil
                if connecting.byHand || !web.extensionReady || WebPages.forExtension == nil { next(false) }
                else { Button("I\u{2019}ll do it") { connecting.byHand = true }.buttonStyle(SkyButton(quiet: true)) }
                if can {
                    Button("Connect it for me") {
                        vm.onSetupBeside?(true)
                        connecting.connect(web, with: vm.inputController)
                    }
                    .buttonStyle(SkyButton())
                }
            }
        case .listening:
            Button("Back", action: goBack).buttonStyle(SkyButton(quiet: true))
            next(true)
        case .tryIt: Button("Skip", action: vm.setupGoesOn).buttonStyle(SkyButton(quiet: true))
        case .done: Button("Start", action: vm.completeOnboarding).buttonStyle(SkyButton()).keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func next(_ ready: Bool) -> some View {
        if ready { Button("Continue", action: vm.setupGoesOn).buttonStyle(SkyButton()).keyboardShortcut(.defaultAction) }
        else { Button("Later", action: vm.setupGoesOn).buttonStyle(SkyButton(quiet: true)) }
    }

    // MARK: One thing at a time

    private func access(_ name: String, _ icon: String, _ on: Bool, refused: Bool, _ pane: String, next: Bool = true) -> some View {
        let old = vm.looksGranted(pane, on: on)
        let detail = on ? nil : old ? CloudglideViewModel.oldGrantWords : refused ? "Still off. Switch on Skybreak there." : nil
        return Line(mark: on ? .done : refused ? .wrong : .icon(icon), title: name, detail: detail) {
            if !on {
                Button(old ? "Ask again" : refused ? "Open settings" : "Allow") {
                    asked.insert(pane)
                    old ? vm.askAgain(pane) : vm.requestAccess(pane)
                }
                .windowButton((refused && !old) || !next ? .plain : .strong)
            }
        }
    }

    @ViewBuilder private var voice: some View {
        let model = vm.setupVoice, best = vm.setupVoices[0], spoken = vm.spokenLanguages
        SetupCard {
            access("Microphone", "mic", vm.hearsYou, refused: !vm.hearsYou && vm.permissions.microphone != "notDetermined", "Privacy_Microphone")
            Line(title: "Language") {
                Pick(name: "Language", options: Spoken.all.map { ($0.code, $0.name) }, picked: spoken.first,
                     shown: spoken.isEmpty ? "Any" : spoken.count > 1 ? "\(spoken.count) languages" : nil, pick: vm.setupSpeaks)
            }
            Line(title: "Voice model") {
                Pick(name: "Voice model", options: vm.setupVoices.map { ($0.id, $0.shortName + ($0 == best ? ", recommended" : "")) }, picked: model.id,
                     shown: model.shortName + (model == best ? ", recommended" : "")) { vm.setupPicks(.option(id: $0)) }
            }
        }
        VoiceArrival(vm: vm)
    }

    /// What was put off, before anything can be tried.
    @ViewBuilder private var missing: some View {
        if !vm.hearsYou { lacks("Microphone is off", .voice) }
        if !vm.isVoiceModelInstalled(vm.activeVoiceModel) {
            if let share = vm.modelDownloadProgress {
                Line(mark: .icon("waveform"), title: "Getting the voice model") {
                    Meter(share: share, width: 80)
                    Text("\(Int(share * 100))%").monospacedDigit()
                }
            } else { lacks("No voice model yet", .voice) }
        }
        if !vm.seesTheScreen { lacks("It can't see or click yet", .screen) }
        if !vm.agentIsReady { lacks("No agent yet", .agent) }
    }

    private func lacks(_ what: String, _ page: SetupPage) -> some View {
        Line(mark: .wrong, title: what) { Button("Set up") { vm.setupGoes(to: page) }.windowButton(.strong) }
    }

    private func pick(_ title: String, _ detail: String, _ choice: WebPages.Choice) -> some View {
        Button { quick = choice } label: {
            Line(title: title, detail: detail) { PickDot(on: quick == choice) }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(quick == choice ? .isSelected : [])
    }

    // MARK: The agent

    private var agents: some View {
        let shown = vm.setupAgents, rest = vm.subscriptionProviders.filter { item in !shown.contains { $0.id == item.id } }
        return SetupCard {
            if vm.agentIsReady, !vm.subscriptionProviders.contains(where: { $0.id == vm.selectedProviderID }) {
                HStack(spacing: 12) { PickDot(on: true).frame(width: 18); Line(title: vm.activeAgentDisplayName) { Text("Your key").foregroundStyle(Ink.quiet) } }
            }
            ForEach(shown) { agent($0) }
            Line(title: "Another one, or your own key") {
                Pick(name: "Another agent", options: rest.map { ($0.id, $0.title) } + [(CloudglideViewModel.ownKeyPage, "Your own key")], picked: String?.none) { id in
                    guard let item = rest.first(where: { $0.id == id }) else { return vm.installing = id }
                    use(item)
                }
            }
        }
    }

    private func use(_ item: CloudglideViewModel.SubscriptionProviderItem) {
        let health = vm.providerHealth(for: item.id)
        if health?.available == true { vm.selectProvider(id: item.id, model: health?.capabilities.defaultModel ?? item.defaultModel) }
        else { vm.launchSubscriptionLogin(for: item.id) }
    }

    private func agent(_ item: CloudglideViewModel.SubscriptionProviderItem) -> some View {
        let health = vm.providerHealth(for: item.id), connecting = vm.signingIn == item.id, on = vm.selectedProviderID == item.id && health?.available == true
        return HStack(spacing: 12) {
            PickDot(on: on).frame(width: 18)
            Line(title: item.title) {
                Text(connecting ? "Finish in your browser" : AgentWords.status(health)).foregroundStyle(Ink.quiet)
                if connecting { Button("Cancel", action: vm.cancelLogin).windowButton() }
                else if let word = health?.available == true ? (on ? nil : "Use") : AgentWords.button(health) { Button(word) { use(item) }.windowButton(vm.agentIsReady ? .plain : .strong) }
            }
        }
    }

    // MARK: The first request

    @ViewBuilder private var tryIt: some View {
        let sentence = vm.alwaysListens ? "\(vm.wakeWord.name), \(Self.sentence)" : Self.sentence.prefix(1).uppercased() + Self.sentence.dropFirst()
        Text("\u{201C}\(sentence)\u{201D}").font(.system(size: 21, weight: .semibold)).tracking(-0.2).lineSpacing(3).multilineTextAlignment(.center)
            .frame(width: 330).fixedSize(horizontal: false, vertical: true)
        // The real one is at the top of the screen. This one shows the same, and a click does the same.
        Button(action: vm.toggleVoiceListening) {
            PictureIsland(state: vm.islandIsBusy ? .working(vm.islandLabel) : vm.isListening ? .listening : vm.asleep ? .resting : .off, level: vm.audioLevel, bypasses: vm.actsWithoutAsking)
        }
        .buttonStyle(.plain)
        .disabled(vm.islandIsBusy)
        .accessibilityHint("Listen")
        .padding(.top, 8)
        if !vm.partialTranscript.isEmpty { Text(vm.partialTranscript).font(.system(size: 15)).lineLimit(2).multilineTextAlignment(.center) }
    }
}

/// The voice model comes by itself while the setup goes on.
private struct VoiceArrival: View {
    @ObservedObject var vm: CloudglideViewModel

    var body: some View {
        let model = vm.setupVoice, installed = vm.isVoiceModelInstalled(model), share = installed ? 1 : vm.modelDownloadProgress
        HStack(spacing: 12) {
            if let share {
                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                    .overlay(alignment: .leading) { GeometryReader { Capsule().fill(.white).frame(width: max(4, $0.size.width * min(1, share))) } }
                    .accessibilityElement().accessibilityLabel("Download").accessibilityValue("\(Int(share * 100))%")
                Text(installed ? "Ready" : "\(Int(share * (Double(model.size.prefix { $0.isNumber }) ?? 0))) of \(model.size)").monospacedDigit().fixedSize()
            } else {
                Text(vm.modelDownloadError ?? "The voice model isn't on this Mac yet.").lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Button("Download") { vm.downloadVoiceModel(model) }.windowButton(.small)
            }
        }
        .font(.system(size: 12.5))
        .frame(width: SetupLook.card, height: 28)
    }
}

enum AgentWords {
    static func button(_ health: ProviderHealth?) -> String? {
        switch status(health) {
        case "Signed in": nil
        case "Looking": nil
        case "Not on this Mac": "Get it"
        default: "Sign in"
        }
    }

    static func status(_ health: ProviderHealth?) -> String {
        guard let health else { return "Looking" }
        if health.available { return "Signed in" }
        return health.reason.localizedCaseInsensitiveContains("CLI not found") ? "Not on this Mac" : "Signed out"
    }
}

extension LocalVoiceModelOption {
    /// "14 languages", without what the badge says about speed.
    var languagesLine: String { supportedLanguages.filter { $0 != "auto" }.count == 1 ? "English only" : badge.components(separatedBy: " \u{00B7} ").first { $0.contains("language") } ?? "\(supportedLanguages.count) languages" }
    var size: String { sizeLabel.replacingOccurrences(of: "~", with: "") }
}

/// An agent through a key of the owner's own.
struct OwnKey: View {
    @ObservedObject var vm: CloudglideViewModel
    var onboarding = false
    @State private var kind = "openrouter-api"

    static let kinds: [(String, String)] = [
        (DirectAPI.openRouter.rawValue, "OpenRouter"), (OpenCodeGoProvider.id, "OpenCode Go"), ("openai-api", "OpenAI"),
        (DirectAPI.anthropic.rawValue, "Claude"), (DirectAPI.gemini.rawValue, "Gemini")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Pick(name: "Kind of key", options: Self.kinds, picked: kind) { kind = $0 }
                Field(hint: "Paste the key", text: text, secret: true, submit: connect)
                if vm.signingIn == kind { Button("Cancel", action: vm.cancelLogin).windowButton() }
                else { Button("Connect", action: connect).windowButton().disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.signingIn != nil) }
            }
            Text(vm.loginMessage.map(OnboardingEvaluator.sanitizeCredentialFreeStatus) ?? "Kept in your Keychain. " + CompanyRule.company(of: kind).line)
                .font(.system(size: 12.5)).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var text: Binding<String> {
        switch kind {
        case OpenCodeGoProvider.id: $vm.goKeyInput
        case "openai-api": $vm.openAIAPIKeyInput
        default: Binding(get: { vm.directKeyDrafts[kind] ?? "" }, set: { vm.directKeyDrafts[kind] = $0 })
        }
    }

    private func connect() {
        vm.agree(to: kind)
        switch kind {
        case OpenCodeGoProvider.id: vm.connectGo(onboarding: onboarding)
        case "openai-api": vm.saveOpenAIAPIKey(advanceOnboarding: onboarding)
        default: if let api = DirectAPI(rawValue: kind) { vm.connectDirectAPI(api, onboarding: onboarding) }
        }
    }
}

/// A Claude key for the quick model only. The agent stays the same.
struct ClaudeKey: View {
    @ObservedObject var vm: CloudglideViewModel
    var body: some View {
        let id = DirectAPI.anthropic.rawValue
        HStack(spacing: 8) {
            Field(hint: "Paste the key", text: Binding(get: { vm.directKeyDrafts[id] ?? "" }, set: { vm.directKeyDrafts[id] = $0 }), secret: true, submit: add)
            Button("Add", action: add).windowButton(.strong).disabled(vm.signingIn != nil || (vm.directKeyDrafts[id] ?? "").isEmpty)
        }
    }
    private func add() { vm.connectDirectAPI(.anthropic, onboarding: false, forQuickModel: true) }
}
