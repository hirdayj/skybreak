import Foundation
import AppKit
import Combine
import SwiftUI
import CloudglideCore
import CloudglideProviders
import CloudglideMacOS
import SkybreakBrowser
import SkybreakPage

/// The pages of Settings, in their order.
public enum CloudglideTab: String, CaseIterable, Identifiable {
    case general = "General"
    case models = "Agent"
    case web = "Browser"
    case voice = "Voice"
    case look = "Appearance"
    case access = "Permissions"
    case memory = "Memory"

    public var id: String { rawValue }
}

public enum IslandPositionPreset: String, CaseIterable, Identifiable, Sendable {
    case bottomCenter = "Bottom Center"
    case bottomLeft = "Bottom Left"
    case bottomRight = "Bottom Right"
    case topCenter = "Top Center"
    case custom = "Custom"

    public var id: String { rawValue }
}

public struct ActivityEntry: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let role: String // "user", "assistant", "action", "system"
    public let text: String

    public init(timestamp: Date = Date(), role: String, text: String) {
        self.timestamp = timestamp
        self.role = role
        self.text = text
    }
}

@MainActor
public final class CloudglideViewModel: ObservableObject {
    @Published public var state: AssistantState = .idle {
        didSet {
            guard state != oldValue else { return }
            if case .acting(let label) = state {
                holdActivityLabel(label)
            }
            island.saw(state)
            plans.look()
        }
    }
    let island = IslandState()
    /// Writes the plan on the island, beside the job.
    let plans = PlanKeeper()
    let oldGrants = OldGrants()
    /// Every answer, wherever it is shown. `Announcements` reads them to VoiceOver.
    let answers = PassthroughSubject<String, Never>()
    /// From the middle of the island to the edges of the screen: left, and right.
    @Published var islandRoom = CGSize(width: 620, height: 620)
    @Published public private(set) var recentActivityLabel: String?
    /// The label is about something that is done, so it gets a check.
    @Published private(set) var showsDone = false
    private var activityLabelTask: Task<Void, Never>?

    // A fast local action can finish before the island finishes expanding.
    // Keep its label readable without delaying execution or the next utterance.
    private func holdActivityLabel(_ label: String?) {
        activityLabelTask?.cancel()
        showsDone = false
        recentActivityLabel = isListening ? label : nil
        guard recentActivityLabel != nil else { return }
        activityLabelTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(760)) } catch { return }
            self?.recentActivityLabel = nil
        }
    }

    /// Worked, with nothing to say. One moment, so that the end isn't silent.
    func showDone(_ step: String?) {
        guard let step, !step.isEmpty, !isExpanded else { return }
        holdActivityLabel(nil)
        (recentActivityLabel, showsDone) = (step, true)
        // A longer job says more, so it stays longer.
        let stays = island.justEnded == nil ? 1_800 : 3_000
        activityLabelTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(stays)) } catch { return }
            self?.recentActivityLabel = nil
            self?.showsDone = false
        }
    }

    @Published public var isExpanded: Bool = false
    @Published var settingsPage: CloudglideTab = .general
    @Published public var isListening: Bool = false
    /// Only waits for its wake word. See WakeWordInApp.swift.
    @Published public internal(set) var asleep = false
    @Published public var audioLevel: Float = 0
    @Published public var partialTranscript: String = ""
    /// What was just said, while it isn't clear yet what comes of it. See HeardWordsInApp.swift.
    @Published var heardLine: HeardLine?
    var forgetsHeard: Task<Void, Never>?
    @Published public var composerText: String = ""
    @Published public var hovered = false
    @Published public var islandPosition: IslandPositionPreset = {
        if let raw = UserDefaults.standard.string(forKey: "islandPositionPreset"),
           let preset = IslandPositionPreset(rawValue: raw) {
            return preset
        }
        return .topCenter
    }()
    @Published public var isDraggingIsland: Bool = false
    @Published public var isSnappedToCenter: Bool = false
    /// It is in the upper half of the screen, so whatever opens there opens downwards.
    @Published public var islandOpensDown: Bool = false
    @Published public var activeTaskTitle: String = "Skybreak"
    @Published public var ambientToast: String?
    /// Where a click on that line leads.
    @Published var toastOpens: CloudglideTab?
    /// It says what went wrong.
    package private(set) var toastIsTrouble = false
    /// Or what it takes back.
    @Published var toastUndo: (@MainActor () -> Void)?
    /// Still to do, below the island. See KeptForLater.swift.
    @Published var keptForLater: KeptForLater?
    var forgetsKept: Task<Void, Never>?
    /// The tests have no hand.
    package var handsOffFor: @MainActor () -> Double = CloudglideViewModel.sinceLastTouch
    /// See ScreenLock.swift.
    package var ownerAway: @MainActor () -> Bool = CloudglideViewModel.ownerIsAway
    var listensWhenBack = false
    private var saidNotConnected = false
    @Published public var pendingConfirmation: PendingConfirmation? {
        didSet { audioCapture.expectsAnswer = pendingConfirmation != nil }
    }
    @Published public var confirmationNeedsClarification: Bool = false
    @Published public var activity: [ActivityEntry] = []

    public var confirmationVoiceHint: String {
        ConfirmationIntentClassifier.confirmationPromptHint(
            needsClarification: confirmationNeedsClarification,
            needs: pendingConfirmation?.needs
        )
    }

    // Providers & Subscriptions
    @Published public var providerHealths: [ProviderHealth] = []
    @Published public var selectedProviderID: String = "codex-subscription" {
        didSet { web.agent = selectedProviderID }
    }
    /// Web pages: the browser extension, the quick model and the timing log (WebPages.swift, PageLanes.swift).
    public let web = WebPages()
    /// The next pictures are about the page in the browser and nothing else.
    var pictureOfPageOnly = false
    /// What went wrong with a model in this request, to say it plainly.
    var troubleNow: ModelTrouble?
    public let updates = AppUpdates()
    var requestTimer: RequestTimer? { didSet { if requestTimer != nil { island.begin() } } }
    /// The page lane is reading or acting, so "stop sharing" has to end it.
    var readingPage: Int?
    @Published public var selectedModel: String = "gpt-6.2-sol"
    @Published public var sttAvailable: Bool = false
    @Published public var selectedVoiceModelID: String = {
        CloudglideViewModel.savedVoiceModel.id
    }()
    @Published public var installedVoiceModelIDs: Set<String> = []
    @Published public var downloadingVoiceModelID: String? = nil
    @Published public var openAIAPIKeyInput: String = ""
    @Published public var directKeyDrafts: [String: String] = [:]
    @Published public private(set) var storedDirectKeys = Set(DirectAPI.allCases.compactMap { provider in
        APIKeyKeychainStore.exists(account: provider.rawValue) ? provider.rawValue : nil
    })
    @Published public var goKeyInput = ""
    @Published public private(set) var hasGoKey = APIKeyKeychainStore.exists(account: OpenCodeGoProvider.id)
    @Published public var hasOpenAIAPIKey: Bool = APIKeyKeychainStore.hasOpenAIKey
    @Published public var permissions: PermissionStatus = PermissionsManager.currentStatus()

    // First-Run Welcome Assistant & Voice Model Downloader
    @Published public var hasCompletedOnboarding: Bool = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
    @Published public var showingWelcome: Bool = false
    @Published var setupPage: SetupPage = .hello
    /// The agent whose install steps are open.
    @Published var installing: String?
    /// Adding the extension to a browser, from the setup.
    let connecting = BrowserConnecting()
    @Published public var hasCheckedDiagnostics: Bool = false
    @Published public var modelDownloadProgress: Double? = nil
    @Published public var modelDownloadError: String? = nil
    private var modelDownloadTask: Task<Void, Never>?
    private var modelDownloadAttempt: UUID?
    private var retiringModelDownloadTask: Task<Void, Never>?

    // Memory
    /// One list, the newest first. The agent still keeps its own kinds underneath.
    @Published public var memories: [MemoryRecord] = []
    @Published public var recentTasks: [TaskRecord] = []
    @Published public var newMemoryKey: String = ""
    @Published public var newMemoryValue: String = ""

    // Metrics
    @Published public var metrics: SessionMetricsSnapshot?

    public let memoryStore: MemoryStore
    public let screenService: ScreenCaptureService
    public let inputController: MacOSInputController
    public let audioCapture: AudioCaptureService
    public let physicalMonitor: PhysicalInputMonitor
    public let engine: TurnEngine
    public var onAnnotationsChanged: (([ScreenAnnotation], DisplayDescriptor, (Int, Int)) -> Void)?
    public var onCursorMoveRequested: ((Point2D, Bool) -> Void)?
    public var onCursorChatBubble: ((String) -> Void)?
    public var onExpandStateChanged: ((Bool) -> Void)?
    var onShowWindow: ((SkybreakWindow) -> Void)?
    var onCloseWindow: ((SkybreakWindow) -> Void)?
    /// Gives the focus back to the app the owner was in. True when it had to.
    var onStepAside: (() -> Bool)?
    /// Something has to be done in another app: the setup stays in view, out of the way. False brings it back.
    var onSetupBeside: ((Bool) -> Void)?
    public var onIslandPositionPresetChanged: ((IslandPositionPreset) -> Void)?
    public var onCenterIslandRequested: (() -> Void)?
    public var onHideIslandRequested: (() -> Void)?

    private var toastDismissTask: Task<Void, Never>?

    private let sttProvider: CohereSTTProvider
    /// Prepares likely targets while the user speaks. Nil when `speculativePrewarm` is turned off.
    private let speculation: SpeculationController?
    private var activeProvider: any ModelProvider
    private var eventBridge: BridgeListener?
    private var permissionPollTask: Task<Void, Never>?

    public init(memoryStore: MemoryStore, initialProvider: any ModelProvider) {
        self.memoryStore = memoryStore
        self.screenService = ScreenCaptureService()
        self.inputController = MacOSInputController()
        self.audioCapture = AudioCaptureService()
        self.physicalMonitor = PhysicalInputMonitor()
        let savedVoiceOption = Self.savedVoiceModel
        self.sttProvider = CohereSTTProvider(option: savedVoiceOption)
        self.speculation = Self.makeSpeculationController(places: WebPages.savedPlaces)
        self.selectedVoiceModelID = savedVoiceOption.id
        self.selectedProviderID = initialProvider.capabilities.providerID
        self.selectedModel = initialProvider.capabilities.defaultModel
        self.activeProvider = initialProvider

        self.engine = TurnEngine(
            provider: initialProvider,
            screen: screenService,
            desktop: inputController,
            memory: memoryStore,
            safety: SafetyPolicy(),
            judge: AppRisk(),
            config: .longWork
        )

        Task(priority: .utility) { await InstalledApplicationIndex.shared.warmUp() }
        Task(priority: .utility) { await initialProvider.warmUp() }
        Task {
            guard (try? await sttProvider.prepare()) != nil else { return }
            _ = try? await sttProvider.transcribe(samples: Array(repeating: 0, count: 16000), languageHint: nil)
        }
        audioCapture.microphone = microphone
        plans.question = { [weak self] in
            // Only for a request that runs, so also only once its company was agreed to.
            guard let self, turn != nil, !island.steps.isEmpty else { return nil }
            return PlanQuestion(job: island.job, request: island.request, steps: island.steps, plan: island.plan)
        }
        plans.model = { [weak self] in self?.web.plannerModel() }
        plans.tell = { [weak self] in self?.island.heard($0) }
        island.onChange = { [weak self] in self?.plans.look() }
        let bridge = BridgeListener(owner: self)
        self.eventBridge = bridge

        Task {
            _ = await engine.addListener(bridge)
            try? await memoryStore.forgetOld()
            await refreshDiagnostics()
            await refreshMemory()
            if let resumed = await engine.resumeLastTaskIfAvailable() {
                self.activeTaskTitle = resumed.title
            }
        }

        installMonitor()
        // Refresh TCC permissions automatically whenever app activates or while any core permission is still pending
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAccess()
            }
        }
        for awake in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: awake, object: nil, queue: .main) { [screenService] _ in
                Task { await screenService.wokeUp() }
            }
        }
        watchTheLock()
        startPermissionWatcher()
        web.start(agent: selectedProviderID)
        stopWithChrome()
        web.apps = MacAppBrowser(input: inputController)
        Task { [screenService] in
            await screenService.setPagePrivacy { [weak self] pid in
                guard let self else { return nil }
                return await self.web.privacy(of: pid, alone: self.pictureOfPageOnly)
            }
        }
        updates.isQuiet = { [weak self] in
            guard let self else { return false }
            return !live && !working && !sharing && !isExpanded && composerText.isEmpty && pendingConfirmation == nil && hasCompletedOnboarding
                && upNext.isEmpty && keptForLater == nil && (!listensWhenBack || wakes)
        }
        web.onRecord = { [weak self] in self?.setupSaw($0); self?.countUse($0) }
        startRemembering()
        updates.say = { [weak self] in self?.showAmbientToast($0) }
        updates.start()
        keepEarlierCompany()
        restFromStart()
    }

    private func startPermissionWatcher() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshAccess()
                let allGranted = self.permissions.screenRecording
                    && self.permissions.accessibility
                    && self.permissions.microphone == "authorized"
                // Poll briskly only while onboarding/missing permissions; once all permissions
                // are granted, rely on NSApplication.didBecomeActiveNotification + a quiet 30s check.
                let intervalNs: UInt64 = allGranted ? 30_000_000_000 : 1_500_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    public func toggleExpanded() {
        if isExpanded {
            collapseComposer()
        } else {
            openComposer()
        }
    }

    public func openComposer() {
        isExpanded = true
        onExpandStateChanged?(true)
    }

    public func collapseComposer() {
        clearConsentState()
        isExpanded = false
        onExpandStateChanged?(false)
    }

    public func openSettings(tab: CloudglideTab = .general) {
        settingsPage = tab
        if isExpanded { collapseComposer() }
        onShowWindow?(.settings)
        Task {
            if tab == .models { await refreshDiagnostics() }
            if tab == .memory { await refreshMemory() }
        }
    }

    public var allCorePermissionsGranted: Bool {
        permissions.screenRecording && permissions.accessibility && permissions.microphone == "authorized"
    }

    /// The setup window. It says hello the first time, goes on where it was after that, and the voice for this Mac's language downloads meanwhile.
    public func openWelcome() {
        showingWelcome = true
        setupPage = setupStart
        if isExpanded { collapseComposer() }
        onShowWindow?(.setup)
        refreshVoiceModels()
        if !activeVoiceModel.isInstalled, modelDownloadTask == nil { downloadVoiceModel() }
        Task { await refreshDiagnostics() }
    }

    /// Signed in, or with a key that is there.
    var agentIsReady: Bool {
        if let api = DirectAPI(rawValue: selectedProviderID) { return storedDirectKeys.contains(api.rawValue) || usesEnvironmentKey(api) }
        switch selectedProviderID {
        case OpenCodeGoProvider.id: return hasGoKey
        case "openai-api": return hasOpenAIAPIKey
        default: return providerHealth(for: selectedProviderID)?.available == true
        }
    }

    /// Everything a spoken request needs. The browser can wait.
    var setupIsReady: Bool { allCorePermissionsGranted && agentIsReady && isVoiceModelInstalled(activeVoiceModel) }

    /// On to the next step, unless the owner went somewhere else while it signed in.
    func agentWasPicked() {
        loginMessage = nil
        if setupPage == .agent || setupPage == .quick { setupGoes(to: setupPage(after: .agent)) }
    }

    /// The first request that worked ends the setup.
    private func setupSaw(_ timing: RequestTiming) {
        guard showingWelcome, setupPage == .tryIt, timing.outcome == .worked else { return }
        setupPage = .done
    }

    public static let openAIAPIModels: [String] = OpenAICompatibleProvider.models

    public func saveOpenAIAPIKey(advanceOnboarding: Bool = false) {
        let trimmed = openAIAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("sk-"), trimmed.count >= 16 else {
            loginMessage = "That isn't an OpenAI key. It starts with sk-."
            return
        }
        guard APIKeyKeychainStore.save(trimmed, account: "openai-api") else {
            loginMessage = "The key couldn't be saved in your Keychain."
            return
        }
        openAIAPIKeyInput = ""
        hasOpenAIAPIKey = true
        let targetModel = Self.openAIAPIModels.contains(selectedModel) ? selectedModel : Self.openAIAPIModels[0]
        selectProvider(id: "openai-api", model: targetModel)
        loginMessage = "Saved in your Keychain."
        Task { await refreshDiagnostics() }
        if advanceOnboarding && showingWelcome {
            agentWasPicked()
        }
    }

    public func removeOpenAIAPIKey() {
        guard APIKeyKeychainStore.delete(account: "openai-api") else {
            loginMessage = "The key couldn't be removed from your Keychain."
            return
        }
        openAIAPIKeyInput = ""
        hasOpenAIAPIKey = APIKeyKeychainStore.hasOpenAIKey
        if selectedProviderID == "openai-api" {
            stopOrPause()
            selectProvider(id: "openai-api", model: selectedModel)
        }
        loginMessage = hasOpenAIAPIKey ? "Key removed. OPENAI_API_KEY is still set on this Mac."
                                     : "OpenAI key removed."
    }

    public func connectDirectAPI(_ provider: DirectAPI, onboarding: Bool, forQuickModel: Bool = false) {
        let id = provider.rawValue
        let key = directKeyDrafts[id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        guard signingIn == nil, !key.isEmpty, let model = provider.models.first else { return }
        signingIn = id
        loginMessage = "Checking the key"
        let epoch = providerEpoch
        loginTask = Task { [weak self] in
            do {
                try await provider.verify(key: key)
                guard let self, !Task.isCancelled, signingIn == id else { return }
                signingIn = nil
                guard providerEpoch == epoch else { loginMessage = nil; return }
                guard APIKeyKeychainStore.save(key, account: id) else {
                    loginMessage = "The key couldn't be saved in your Keychain."
                    return
                }
                storedDirectKeys.insert(id)
                directKeyDrafts.removeValue(forKey: id)
                if forQuickModel {
                    loginMessage = nil
                    web.choice = .claudeAPI
                    return
                }
                selectProvider(id: id, model: model)
                if onboarding && showingWelcome { agentWasPicked() }
                await refreshDiagnostics()
            } catch {
                guard let self, !Task.isCancelled, signingIn == id else { return }
                signingIn = nil
                loginMessage = (error as? LocalizedError)?.errorDescription ?? "That key didn't work. Check it, and your connection."
            }
        }
    }

    public func removeDirectKey(_ provider: DirectAPI) {
        let id = provider.rawValue
        if signingIn == id { cancelLogin() }
        guard APIKeyKeychainStore.delete(account: id) else {
            loginMessage = "The key couldn't be removed from your Keychain."
            return
        }
        storedDirectKeys.remove(id)
        directKeyDrafts.removeValue(forKey: id)
        if selectedProviderID == id {
            stopOrPause()
            selectProvider(id: id, model: selectedModel)
        }
        loginMessage = "\(provider.title) key removed."
    }

    public func usesEnvironmentKey(_ provider: DirectAPI) -> Bool {
        provider == .gemini && !storedDirectKeys.contains(provider.rawValue) &&
            ProcessInfo.processInfo.environment["GEMINI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    public func connectGo(onboarding: Bool) {
        let key = goKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard signingIn == nil, !key.isEmpty else { return }
        signingIn = OpenCodeGoProvider.id
        loginMessage = "Checking the key"
        let epoch = providerEpoch
        loginTask = Task { [weak self] in
            do {
                try await OpenCodeGoProvider(key: key).verifySubscription()
                guard let self, !Task.isCancelled else { return }
                signingIn = nil
                guard providerEpoch == epoch else { loginMessage = nil; return }
                guard APIKeyKeychainStore.save(key, account: OpenCodeGoProvider.id) else {
                    loginMessage = "The key couldn't be saved in your Keychain."
                    return
                }
                goKeyInput = ""
                hasGoKey = true
                selectProvider(id: OpenCodeGoProvider.id, model: OpenCodeGoProvider.defaultModel)
                if onboarding && showingWelcome { agentWasPicked() }
                await refreshDiagnostics()
            } catch {
                guard let self, !Task.isCancelled else { return }
                signingIn = nil
                loginMessage = error.localizedDescription
            }
        }
    }

    public func removeGoKey() {
        guard APIKeyKeychainStore.delete(account: OpenCodeGoProvider.id) else {
            loginMessage = "The key couldn't be removed from your Keychain."
            return
        }
        hasGoKey = APIKeyKeychainStore.exists(account: OpenCodeGoProvider.id)
        guard !hasGoKey else { loginMessage = "The key couldn't be removed."; return }
        goKeyInput = ""
        if selectedProviderID == OpenCodeGoProvider.id {
            stopOrPause()
            selectProvider(id: OpenCodeGoProvider.id, model: selectedModel)
        }
        loginMessage = "Go key removed. Pick another agent."
    }

    public func completeOnboarding() {
        hasCompletedOnboarding = true
        UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
        forgetSetupPage()
        showingWelcome = false
        onCloseWindow?(.setup)
        restFromStart()
    }

    public var voiceModels: [LocalVoiceModelOption] {
        LocalVoiceModelOption.catalog
    }

    public var activeVoiceModel: LocalVoiceModelOption {
        LocalVoiceModelOption.option(id: selectedVoiceModelID)
    }

    public func isVoiceModelInstalled(_ model: LocalVoiceModelOption) -> Bool {
        installedVoiceModelIDs.contains(model.id) || model.isInstalled
    }

    public func refreshVoiceModels() {
        let installed = Set(LocalVoiceModelOption.catalog.filter(\.isInstalled).map(\.id))
        installedVoiceModelIDs = installed
        sttAvailable = installed.contains(activeVoiceModel.id)
    }

    /// What was picked, or the one that knows the owner's language. One that is on this Mac already is never left for another.
    private static var savedVoiceModel: LocalVoiceModelOption {
        if let saved = UserDefaults.standard.string(forKey: "selectedVoiceModelID") { return .option(id: saved) }
        return LocalVoiceModelOption.catalog.first(where: \.isInstalled) ?? .suited(to: Spoken.speaking())
    }

    public func selectVoiceModel(_ model: LocalVoiceModelOption) {
        // The one in use goes on listening until the new one is on this Mac.
        if !model.isInstalled, activeVoiceModel.isInstalled { return downloadVoiceModel(model) }
        selectedVoiceModelID = model.id
        UserDefaults.standard.set(model.id, forKey: "selectedVoiceModelID")
        refreshVoiceModels()
        if model.isInstalled {
            Task { [sttProvider] in
                await sttProvider.setModel(model)
                _ = try? await sttProvider.prepare()
            }
            sttAvailable = true
        } else {
            sttAvailable = false
            Task { [sttProvider] in
                await sttProvider.setModel(model)
            }
        }
    }

    public func cancelVoiceModelDownload() {
        modelDownloadTask?.cancel()
        if let modelDownloadTask { retiringModelDownloadTask = modelDownloadTask }
        endModelDownload()
    }

    public func downloadVoiceModel() {
        downloadVoiceModel(activeVoiceModel)
    }

    public func downloadVoiceModel(_ model: LocalVoiceModelOption) {
        guard modelDownloadTask == nil else { return }
        let takesOver = !model.isInstalled && activeVoiceModel.isInstalled
        if !takesOver {
            selectedVoiceModelID = model.id
            UserDefaults.standard.set(model.id, forKey: "selectedVoiceModelID")
        }
        downloadingVoiceModelID = model.id
        modelDownloadError = nil
        modelDownloadProgress = 0.0

        let attempt = UUID()
        modelDownloadAttempt = attempt
        let previous = retiringModelDownloadTask
        retiringModelDownloadTask = nil

        modelDownloadTask = Task { [weak self, sttProvider] in
            await previous?.value
            do {
                if !model.isInstalled {
                    try await VoiceModelDownloader.download(model) { [weak self] fraction in
                        Task { @MainActor [weak self] in
                            guard let self, self.modelDownloadAttempt == attempt else { return }
                            self.modelDownloadProgress = fraction
                        }
                    }
                }
                guard let self else { return }
                if takesOver, self.modelDownloadAttempt == attempt {
                    self.selectedVoiceModelID = model.id
                    UserDefaults.standard.set(model.id, forKey: "selectedVoiceModelID")
                }
                if self.selectedVoiceModelID == model.id {
                    await sttProvider.setModel(model)
                    _ = try? await sttProvider.prepare()
                }
                guard self.modelDownloadAttempt == attempt || self.modelDownloadAttempt == nil else { return }
                self.refreshVoiceModels()
                if self.modelDownloadAttempt == attempt { self.endModelDownload() }
            } catch is CancellationError {
                if self?.modelDownloadAttempt == attempt { self?.endModelDownload() }
            } catch {
                guard let self, self.modelDownloadAttempt == attempt else { return }
                self.endModelDownload(error: error.localizedDescription)
            }
        }
    }

    private func endModelDownload(error: String? = nil) {
        modelDownloadAttempt = nil
        modelDownloadTask = nil
        downloadingVoiceModelID = nil
        modelDownloadProgress = nil
        modelDownloadError = error
    }

    public func setIslandPosition(_ preset: IslandPositionPreset) {
        islandPosition = preset
        UserDefaults.standard.set(preset.rawValue, forKey: "islandPositionPreset")
        if preset != .custom {
            UserDefaults.standard.removeObject(forKey: "islandCustomXRatio")
            UserDefaults.standard.removeObject(forKey: "islandCustomYRatio")
        }
        onIslandPositionPresetChanged?(preset)
    }

    public func centerIsland() {
        setIslandPosition(.topCenter)
        onCenterIslandRequested?()
    }

    public func hideToBackground() {
        stopOrPause()
        clearConsentState()
        hovered = false
        isExpanded = false
        onHideIslandRequested?()
    }

    public var activeAgentDisplayName: String {
        if let item = Self.allSubscriptionProviders.first(where: { $0.id == selectedProviderID }) {
            return item.title
        }
        if let api = DirectAPI(rawValue: selectedProviderID) { return api.title }
        if selectedProviderID == "openai-api" { return "OpenAI API" }
        if selectedProviderID == OpenCodeGoProvider.id { return "OpenCode Go" }
        return "Agent"
    }

    /// Goes away when it was there for three seconds. Until then it stays, whatever starts next.
    private func letToastBeRead() {
        if MonotonicClock.nowMs() - toastSince > 3_000 { dismissToast() }
    }

    public func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        ambientToast = nil
    }

    @Published public var voiceShortcut: String?
    @Published public var composerRegistered = false
    public let shortcuts = ShortcutChoice()
    /// Places in Settings for history, today's use, a report and going back a version.
    public let room = SettingsRoom()
    @Published public var hasAudio = false
    @Published public var needsConsent = false
    /// Waits for a yes to the company it would go to.
    @Published var heldRequest: HeldRequest?
    @Published public var consentNotice: String?
    @Published public private(set) var pendingVisionInstruction: String?
    @Published public var accessNotice: String?
    @Published public internal(set) var sharing = false
    @Published private var subscriptionVision: Bool = {
        if UserDefaults.standard.object(forKey: "liveSubscriptionVision") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "liveSubscriptionVision")
    }()
    private var liveVisionTask: Task<Void, Never>?
    private var visionEpoch = 0
    private var providerEpoch = 0
    private var changingProvider = false
    /// Why it went to the screen, each reason once.
    /// See `saysLater`.
    var later: (words: String, opens: CloudglideTab)?
    var saidNoFastModel = false

    public var remembersVision: Bool { subscriptionVision }

    public func rememberVision(_ enabled: Bool) {
        guard signingIn == nil else { return }
        subscriptionVision = enabled
        UserDefaults.standard.set(enabled, forKey: "liveSubscriptionVision")
        if enabled {
            if isListening || needsConsent { allowScreenForSession(fromVoice: isListening) }
        } else {
            revokeScreenInternal(silent: true)
        }
    }

    static var pointerDisplayID: UInt32? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }?
            .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
    }

    // Keep local ScreenCaptureKit frames hot in RAM (zero cloud tokens) at 5 FPS (200 ms,
    // staying strictly within the 250 ms fresh-frame window while halving WindowServer/GPU work).
    func startLiveVision() {
        guard live, isListening, sharing, !changingProvider, signingIn == nil, liveVisionTask == nil else { return }
        visionEpoch &+= 1
        let epoch = visionEpoch
        liveVisionTask = Task { [weak self, screenService] in
            await screenService.selectDisplay(Self.pointerDisplayID)
            guard !Task.isCancelled, self?.visionEpoch == epoch else { return }
            await screenService.startContinuousCapture(intervalMs: 200)
            guard !Task.isCancelled, self?.visionEpoch == epoch else { return }
            while !Task.isCancelled, self?.visionEpoch == epoch {
                let multiDisplay = NSScreen.screens.count > 1
                do { try await Task.sleep(for: .milliseconds(multiDisplay ? 500 : 3_000)) } catch { return }
                if multiDisplay, self?.turn == nil, let current = Self.pointerDisplayID {
                    await screenService.selectDisplay(current)
                }
            }
        }
    }

    func stopLiveVision() {
        visionEpoch &+= 1
        liveVisionTask?.cancel()
        liveVisionTask = nil
        Task { [screenService] in await screenService.stopContinuousCapture() }
    }

    @Published public var microphoneStarting = false
    public var onClearOverlay: (() -> Void)?
    /// Everything but its last words.
    public var onClearDrawing: (() -> Void)?
    public var onClickCompleted: (() -> Void)?
    var turn: Task<Void, Never>? { didSet { staysAwake.set(turn != nil) } }
    @Published var decodeTask: Task<Void, Never>?
    private var micStart: Task<Void, Never>?
    private var micToken = 0
    private var consentDismissTask: Task<Void, Never>?
    private var pendingVisionVoiceMs: Double?
    // Bound to the exact consent request. Resuming it must not repeat a completed local step.
    private var pendingLocalProgress: String?
    var pendingConfirmationGeneration: Int?
    var activeEngineTurnGeneration: Int?
    var lastOverlayReply: String?
    private var toastSince = 0.0
    var localExecutionActive = false
    var lastTurnWasVoice = false
    var generation = 0

    public func refreshAccess() {
        let status = web.practice == nil ? PermissionsManager.currentStatus() : permissions
        if web.practice == nil { oldGrants.saw(status, build: updates.build) }
        guard status != permissions else { return }
        let changedAX = permissions.accessibility != status.accessibility
        permissions = status
        if changedAX { installMonitor() }
        if status.microphone != "authorized" && (isListening || asleep) { hearing.noMic = true; stopOrPause() }
        if status.screenRecording && status.accessibility { accessNotice = nil }
        else if sharing { revokeScreenInternal(silent: false) }
    }

    private func installMonitor() {
        physicalMonitor.start { [weak self] escape in
            guard let self else { return }
            if escape, self.shortcuts.recording != nil {
                self.shortcuts.stop()
            } else if escape, self.connecting.byItself {
                self.connecting.stop()
            } else if escape, self.island.long != nil, self.island.longIsInFront(), !self.working, self.pendingConfirmation == nil {
                self.island.closeLong()
            } else if escape {
                if self.turn != nil || self.decodeTask != nil || self.sharing || self.isListening || self.microphoneStarting || self.pendingConfirmation != nil || self.needsConsent || self.heldRequest != nil || self.pendingVisionInstruction != nil || self.consentNotice != nil || self.state != .idle {
                    SoundFeedback.shared.playCancel()
                    self.stopOrPause()
                    if self.isExpanded { self.collapseComposer() }
                } else {
                    self.dismissToast()
                    self.dropKept()
                    self.onClearOverlay?()
                    self.island.closeLong()
                    if self.isExpanded { self.collapseComposer() }
                }
            } else {
                self.ownerUsedTheMac()
                Task {
                    await self.engine.notifyPhysicalUserInput()
                    await self.inputController.releaseAllHeldInputs()
                }
            }
        }
    }

    public func showModelFolder() {
        let models = CohereSTTProvider.defaultURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
            collapseComposer()
            NSWorkspace.shared.open(models)
        } catch {
            accessNotice = "The folder couldn't be opened."
        }
    }

    public func requestAccess(_ pane: String) {
        if isExpanded { collapseComposer() }
        refreshAccess()
        if pane == "Privacy_ScreenCapture", !permissions.screenRecording {
            PermissionsManager.requestScreenRecording()
        } else if pane == "Privacy_Accessibility", !permissions.accessibility {
            PermissionsManager.requestAccessibilityPrompt()
        } else if pane == "Privacy_Microphone", permissions.microphone == "notDetermined" {
            Task {
                _ = await PermissionsManager.requestMicrophone()
                refreshAccess()
            }
            return
        }
        PermissionsManager.openPrivacyPane(pane)
    }

    public func shutdown() async {
        cancelLogin()
        hearing.noMic = true
        stopOrPause()
        if await engine.currentState() != .idle { await engine.interrupt(reason: "Skybreak quit") }
        await activeProvider.shutdown()
        await sttProvider.close()
    }

    public func restart() {
        hearing.noMic = true
        stopOrPause()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["gui", "--after-restart", String(ProcessInfo.processInfo.processIdentifier)]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { @Sendable app, _ in
            if app != nil { terminateAfterRelaunch() }
        }
    }

    @Published public internal(set) var live = false
    private var partialJob: Task<Void, Never>?
    private(set) var speechID = 0

    // MARK: Turn taking (Skybreak)

    /// Requests said while something else was running. They run in order, one at a time.
    @Published public internal(set) var upNext: [String] = []
    @Published public var patience: Patience = UserDefaults.standard.string(forKey: Patience.key).flatMap(Patience.init) ?? .normal {
        didSet { UserDefaults.standard.set(patience.rawValue, forKey: Patience.key) }
    }
    /// The languages the owner speaks, as codes from `Spoken.all`: chosen in Settings, or English. Empty: the voice model finds out by itself.
    /// Exactly one is also told to the voice model.
    @Published public var spokenLanguages: [String] = Spoken.speaking() {
        didSet { UserDefaults.standard.set(Spoken.save(spokenLanguages), forKey: Spoken.key) }
    }
    /// On: while nobody needs it, it rests and hears only its wake word. Off: the microphone is off until a click or the voice key.
    @Published public var alwaysListens = UserDefaults.standard.object(forKey: WakeWord.alwaysKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(alwaysListens, forKey: WakeWord.alwaysKey)
            if alwaysListens != oldValue { alwaysChanged() }
        }
    }
    /// Seconds without a request until it rests, or switches itself off when it doesn't always listen. 0: never.
    @Published public var restAfter = UserDefaults.standard.object(forKey: WakeWord.restKey) as? Int ?? WakeWord.usualRest {
        didSet {
            guard restAfter != oldValue else { return }
            UserDefaults.standard.set(restAfter, forKey: WakeWord.restKey)
            if isListening { restWhenQuiet() }
        }
    }
    /// The owner's own word instead of "Sky". Empty: "Sky". "Skybreak" always works.
    @Published public var ownWakeWord = WakeWord.clean(UserDefaults.standard.string(forKey: WakeWord.key) ?? "") {
        didSet { UserDefaults.standard.set(ownWakeWord, forKey: WakeWord.key) }
    }
    /// The chosen microphone's id. Empty: the one chosen in macOS.
    @Published public var microphone = UserDefaults.standard.string(forKey: Microphones.key) ?? "" {
        didSet {
            UserDefaults.standard.set(microphone, forKey: Microphones.key)
            audioCapture.microphone = microphone
        }
    }
    /// What can be chosen now. Asked from macOS each time.
    public var microphones: [Microphone] { Microphones.all() }

    /// What is known around the words that are being said. See HearingInApp.swift.
    let hearing = HearingState()
    /// Where the pointer was when the owner began to say the running request, and what it was on. For "this" and "that".
    /// Nil when it was typed or had to wait its turn. In Chrome the element has the page's id for it, and a website's words.
    public internal(set) var pointed: PointedAt?

    @Published public var ownCursor = OwnCursor.isOn {
        didSet { UserDefaults.standard.set(ownCursor, forKey: OwnCursor.key) }
    }
    /// The specks around the island. They take most of what the island costs at rest, so they are off until somebody wants them.
    @Published public var showsParticles = Particles.areOn() {
        didSet { UserDefaults.standard.set(showsParticles, forKey: Particles.key) }
    }
    /// Act without the Allow card. Never saved, so it is off again the next time the app opens.
    @Published public private(set) var actsWithoutAsking = false
    var scrolling = ScrollMemory()
    static let mostWaiting = 50
    let staysAwake = StaysAwake()
    /// The model or the screen couldn't be reached for the running request, and how often that happened in a row.
    var hitch: ModelTrouble?
    var hitches = 0
    /// True from the first sound until the end of that piece of speech.
    @Published var hearingSpeech = false
    /// The task that waits while the owner talks.
    weak var held: TaskInbox?
    /// Words that may not be the whole request yet.
    var heldWords = ""
    var heldJob: Task<Void, Never>?
    /// Speech that was still being turned into words when the owner went on talking.
    private var decodingClip: [Float]?
    var unreadClips: [[Float]] = []
    /// Started while the owner was still talking, and not yet taken out of the final words.
    var begun: [String] = []
    /// What was asked before and what came of it, for every lane.
    var conversation = Conversation() { didSet { keepEnded(since: oldValue) } }
    let remembering = RememberingState()
    var conversationID = 0
    var runningRequest = ""
    /// The owner's own words for the running task. A model's version of them can't make a step safe.
    var ownWords = ""
    /// The same for requests a model wrote down. Asked when one of them starts.
    var saidFor: [String: String] = [:]
    /// Takes what is said during the task to whoever works on it.
    var inbox: TaskInbox?
    /// The held words are the rest of a sentence whose beginning is being done already.
    var isNextStep = false
    /// The first one that waits was said after a question.
    var answerCame = false
    /// Words the listener is sorting right now.
    var sorting: [Int: Task<Void, Never>] = [:]
    var sortings = 0
    /// Words that were still being heard when the owner stopped everything belong to what was stopped.
    private var stops = 0
    /// One after the other, so that the second remark builds on the first.
    var lastSorting: Task<Void, Never>?

    var working: Bool { turn != nil || localExecutionActive }

    public func setActsWithoutAsking(_ on: Bool) {
        actsWithoutAsking = on
        Task { await engine.setAsksFirst(!on) }
    }

    private var speculationUtterance: UInt64 = 0
    private var endpointCandidate: EndpointCandidate?

    private var endpointCandidateToken = 0

    /// A transcription of the audio the voice detector expects to finalize, started at the
    /// first 200 ms of trailing silence instead of the 420-560 ms endpoint.
    private struct EndpointCandidate {
        let token: Int
        let speechID: Int
        let samples: [Float]
        let job: Task<STTResult?, Never>
    }

    static let speculativePrewarmKey = "speculativePrewarm"

    /// Gets ready for the apps on this Mac and the sites that were opened before, instead of for a list of well-known ones.
    private static func makeSpeculationController(places: [String: String]) -> SpeculationController? {
        guard UserDefaults.standard.object(forKey: speculativePrewarmKey) as? Bool ?? true else { return nil }
        let folders = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        let apps = folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }.filter { $0.hasSuffix(".app") }.prefix(400)
            .map { SpeculativeIntentPredictor.App(name: String($0.dropLast(4)), aliases: []) }
        let sites = places.compactMap { name, address in
            URL(string: address)?.host.map { SpeculativeIntentPredictor.Site(name: name, host: $0, aliases: [name]) }
        }
        return SpeculationController(predictor: SpeculativeIntentPredictor(sites: sites, apps: apps), effects: SpeculativePrewarmer())
    }

    func beginSpeculation() {
        guard let speculation else { return }
        speculationUtterance &+= 1
        let id = speculationUtterance
        Task { await speculation.beginUtterance(id) }
    }

    private func observeSpeculative(_ text: String) {
        // Bringing a likely app forward early would get in the way of a task that is using the screen.
        guard let speculation, pendingConfirmation == nil, !working else { return }
        let id = speculationUtterance
        Task { await speculation.observePartial(text, utterance: id) }
    }

    private func finalizeSpeculation(_ text: String) {
        guard let speculation else { return }
        let id = speculationUtterance
        Task { await speculation.finalize(text, utterance: id) }
    }

    private func cancelSpeculation() {
        discardEndpointCandidate()
        guard let speculation else { return }
        let id = speculationUtterance
        Task { await speculation.cancel(utterance: id) }
    }

    private func startEndpointCandidate(_ samples: [Float]) {
        discardEndpointCandidate()
        endpointCandidateToken &+= 1
        let token = endpointCandidateToken
        let job = Task<STTResult?, Never> { [weak self] in try? await self?.words(in: samples, whole: true) }
        endpointCandidate = EndpointCandidate(token: token, speechID: speechID, samples: samples, job: job)
        let quietSince = MonotonicClock.nowMs()
        Task { [weak self] in
            guard let text = await job.value?.text, !text.isEmpty,
                  let self, self.endpointCandidate?.token == token else { return }
            if self.stopsEarly(text, paused: true) || self.hearing.writing != nil { return }
            // A short sentence is over before it was read in the middle, so these are the first words of it there are.
            if self.unreadClips.isEmpty { self.partialTranscript = TurnTaking.join(self.heldWords, text) }
            self.observeSpeculative(text)
            guard self.mayStartEarly(text) else { return }
            self.headStart(text, paused: true)
            self.getReady(text)
            guard HeadStart.isTabsAndWhole(text) else { return }
            try? await Task.sleep(for: .milliseconds(Int(max(0, 120 - (MonotonicClock.nowMs() - quietSince)))))
            if self.endpointCandidate?.token == token { self.headStart(text, paused: true, settled: true) }
        }
    }

    /// The voice model's words, with names spelled as they are here. Always the same way, so that a transcript can be used twice.
    private func words(in samples: [Float], whole: Bool) async throws -> STTResult {
        let sentence = speechID
        let names = hearing.names
        let hint = Spoken.hint(speaking: spokenLanguages, modelKnows: activeVoiceModel.supportedLanguages)
        var heard = try await sttProvider.transcribe(samples: samples, languageHint: hint, names: names)
        // With several languages the model finds out by itself, and may come up with one the owner doesn't speak.
        if hint == nil, let instead = WrittenLanguage.instead(of: heard.text, speaking: spokenLanguages, modelKnows: activeVoiceModel.supportedLanguages) {
            heard = try await sttProvider.transcribe(samples: samples, languageHint: instead, names: names)
        }
        // Said once for each voice model. After that it is in Settings.
        if !heard.text.isEmpty, !asleep, let why = activeVoiceModel.strays(speaking: spokenLanguages), !UserDefaults.standard.bool(forKey: "strays-\(activeVoiceModel.id)") {
            UserDefaults.standard.set(true, forKey: "strays-\(activeVoiceModel.id)")
            showAmbientToast(why, opens: .voice)
        }
        return STTResult(text: called(names.spelled(heard.text), whole: whole, sentence: sentence), latencyMs: heard.latencyMs, engineID: heard.engineID, modelID: heard.modelID)
    }

    /// Cancelling before the recognizer picks the job up skips the decode entirely.
    private func discardEndpointCandidate() {
        endpointCandidate?.job.cancel()
        endpointCandidate = nil
    }

    /// The candidate's transcript when the final clip is exactly the audio it already decoded.
    private func takeEndpointCandidate(matching samples: [Float]) -> Task<STTResult?, Never>? {
        guard let candidate = endpointCandidate,
              candidate.speechID == speechID,
              candidate.samples.count == samples.count,
              candidate.samples == samples else {
            discardEndpointCandidate()
            return nil
        }
        endpointCandidate = nil
        return candidate.job
    }

    public func toggleVoiceListening() {
        if asleep { return wake() }
        // If user presses Ctrl+Space right as they finish speaking, immediately flush & send their utterance
        // instead of discarding it; pressing again while idle stops listening cleanly.
        if isListening, audioCapture.finishUtterance() {
            return
        }
        if live || microphoneStarting || isListening { return micOff() }
        guard web.practice != nil || activeVoiceModel.isInstalled else {
            let share = downloadingVoiceModelID == activeVoiceModel.id ? modelDownloadProgress : nil
            return showAmbientToast(share.map { "The voice is still downloading, \(Int($0 * 100))%." } ?? "The voice isn't on this Mac yet.", opens: share == nil ? .voice : nil)
        }
        refreshAccess()
        // They want to say something about the task that runs, or answer its question. So it goes on.
        if !working {
            clearConsentState()
            cancelWork()
        }
        micBack()
    }

    func micBack() {
        guard !live, !microphoneStarting, !isListening else { return }
        guard !asleep else { return wake() }
        live = true
        if remembersVision && permissions.screenRecording && permissions.accessibility && signingIn == nil {
            sharing = true
        }
        beginMic()
    }

    /// Only the microphone, and nothing that is shown or waits goes with it. False: it was off.
    func micAway() -> Bool {
        guard live || microphoneStarting || isListening || asleep else { return false }
        cancelMicStart()
        stopListening()
        live = false
        hearing.keyUp = true
        keyWordsDone()
        return true
    }

    /// Only the microphone. A task that runs goes on, as when the voice key is let go. "Stop" and Esc stop that.
    public func micOff() {
        listensWhenBack = false
        guard working else { return stopOrPause() }
        _ = micAway()
    }

    private func cancelMicStart() {
        micToken &+= 1
        micStart?.cancel()
        micStart = nil
        microphoneStarting = false
    }

    /// Why it can't listen. A task that runs isn't told that it failed.
    private func micFailed(_ message: String?) {
        guard !working else {
            live = false
            hearing.keyUp = true
            if let message { showAmbientToast(message) }
            return
        }
        endLive()
        if let message { fail(message) } else { state = .idle }
    }

    /// The voice key. While it is off, it listens from the moment the key goes down.
    public func voiceKeyDown() {
        hearing.keyDown = live || microphoneStarting || isListening ? nil : MonotonicClock.nowMs()
        toggleVoiceListening()
    }

    /// A short press switched it on, and it stays on. Held down, it was for as long as the key was down.
    public func voiceKeyUp() {
        guard let down = hearing.keyDown else { return }
        hearing.keyDown = nil
        guard MonotonicClock.nowMs() - down >= 400, live || microphoneStarting else { return }
        guard isListening else {
            micOff()
            return showAmbientToast("The microphone wasn't ready yet. Hold the key a little longer.")
        }
        hearing.keyUp = true
        // Read as soon as they are complete. Nothing more is coming, so nothing is waited for.
        let spoke = audioCapture.finishUtterance() || decodeTask != nil || !heldWords.isEmpty
        if !heldWords.isEmpty, decodeTask == nil { hold("", end: MonotonicClock.nowMs()) }
        // These words still count.
        if wakes {
            fallAsleep()
            hearing.lastAwake = speechID
        } else { audioCapture.stop() }
        live = false
        isListening = false
        hasAudio = false
        audioLevel = 0
        hearingSpeech = false
        SoundFeedback.shared.playVoiceStop()
        if !spoke || decodeTask == nil { keyWordsDone() } else if !working { state = .thinking(label: "Understanding") }
    }

    /// What was said with the key held down is done, so it stops seeing the screen too.
    func keyWordsDone() {
        guard !working, decodeTask == nil, heldJob == nil, upNext.isEmpty, !needsConsent else { return }
        guard hearing.keyUp else {
            // After a typed request nothing needs the screen any more. The next one gets it again by itself.
            if !live, !isListening, sharing, remembersVision {
                sharing = false
                stopLiveVision()
            }
            return
        }
        hearing.keyUp = false
        guard !live else { return }
        sharing = false
        stopLiveVision()
        switch state {
        case .listening, .thinking: state = .idle
        default: break
        }
    }

    /// `asleep`: only for the wake word, without a sound or a sign.
    func beginMic(asleep rests: Bool = false) {
        // Not `generation`: a task may start or end while the microphone is getting ready.
        micToken &+= 1
        let token = micToken
        hearing.keyUp = false
        hearing.noMic = false
        learnNames()
        if !rests {
            if isExpanded { collapseComposer() }
            microphoneStarting = true
            if !working { state = .thinking(label: "Starting microphone") }
        }
        micStart = Task { [weak self] in
            guard let self else { return }
            if !rests, !working, await engine.currentState() != .idle, !working { await engine.interrupt(reason: "New instruction") }
            guard token == micToken else { return }
            defer { if token == micToken { microphoneStarting = false } }
            @MainActor func isOn() {
                if rests { return fallAsleep() }
                isListening = true
                if !working { state = .listening(partialTranscript: "") }
                restWhenQuiet()
            }
            if web.practice != nil {
                // The tests have no microphone. A real one takes about this long too.
                try? await Task.sleep(for: .milliseconds(150))
                guard token == micToken else { return }
                isOn()
                return
            }
            guard await sttProvider.isAvailable(), micToken == token else {
                if micToken == token, !rests { micFailed("Voice model missing. Press \(shortcuts.type.shown) to type.") }
                return
            }
            refreshAccess()
            if permissions.microphone == "notDetermined" {
                _ = await PermissionsManager.requestMicrophone()
                refreshAccess()
            }
            guard token == micToken else { return }
            guard permissions.microphone == "authorized" else {
                if rests { return }
                micFailed(nil)
                showAmbientToast("I can't hear you. The microphone is off.", opens: .access)
                PermissionsManager.openPrivacyPane("Privacy_Microphone")
                return
            }
            do {
                try await audioCapture.start(callbacks: .init(
                    onAudioLevel: { [weak self] level in
                        guard let self, !self.asleep else { return }
                        if !self.hasAudio { self.hasAudio = true }
                        let effective: Float = level < 0.03 ? 0 : level
                        if abs(self.audioLevel - effective) >= 0.012 || (effective == 0 && self.audioLevel != 0) {
                            self.audioLevel = effective
                        }
                    },
                    onSpeechStart: { [weak self] in self?.userBeganSpeaking() },
                    onPreview: { [weak self] samples in self?.preview(samples) },
                    onEndpointCandidate: { [weak self] samples in self?.startEndpointCandidate(samples) },
                    onEndpointCandidateRevoked: { [weak self] in
                        self?.discardEndpointCandidate()
                        self?.hearing.dropEarly()
                    },
                    onUtteranceAudioReady: { [weak self] samples, end in self?.decode(samples, end: end) },
                    onQuiet: { [weak self] in if self?.asleep == false { self?.showAmbientToast("Nothing comes from the microphone. Trying again.") } },
                    onBack: { [weak self] in if self?.asleep == false { self?.showAmbientToast("I can hear you again.") } },
                    onLost: { [weak self] in
                        guard let self else { return }
                        self.microphoneAway()
                        self.showAmbientToast("The microphone stopped working. Check it, then switch me on again.")
                    }
                ))
                guard token == micToken else { return audioCapture.stop() }
                isOn()
                if rests { return }
                SoundFeedback.shared.playVoiceStart()
                startLiveVision()
            } catch {
                // Switched off or on again while it opened.
                guard token == micToken else { return }
                if rests {
                    if !(error is CancellationError) { showAmbientToast("The microphone didn't start, so I can't hear \(wakeWord.name). Click the S to try again.") }
                    return
                }
                micFailed(error is CancellationError ? nil : "Microphone unavailable. Check your audio input.")
            }
        }
    }

    /// Somebody speaks while it rests. Only the sound is kept, for the voice model.
    private func heardWhileResting() {
        partialJob?.cancel()
        partialJob = nil
        // "Sky", a breath, "open Gmail": the first part may still be being read.
        if decodeTask != nil, let decodingClip, unreadClips.isEmpty { unreadClips.append(decodingClip) }
        begun = []
        decodingClip = nil
        decodeTask?.cancel()
        decodeTask = nil
        partialTranscript = ""
        hearingSpeech = true
    }

    private func userBeganSpeaking() {
        // Said with the key held down, and still being read. A sound after it doesn't take that away.
        if asleep, decodeTask != nil, hearing.lastAwake == speechID { return }
        speechID &+= 1
        discardEndpointCandidate()
        if asleep { return heardWhileResting() }
        wordsGoOn()
        holdActivityLabel(nil)
        beginSpeculation()
        partialJob?.cancel()
        partialJob = nil
        // Words still being read are the first half of this, not something to throw away.
        if decodeTask != nil, pendingConfirmation == nil, let decodingClip { unreadClips.append(decodingClip) } else { begun = [] }
        lookAround()
        decodingClip = nil
        decodeTask?.cancel()
        decodeTask = nil
        partialTranscript = ""
        beganTalking()
        if pendingConfirmation != nil {
            return
        }
        // More speech: the held words are the first half of it.
        heldJob?.cancel()
        heldJob = nil
        // Keep working. What was said decides whether to stop, change or queue.
        if working { return }
        if let writing = hearing.writing { writing.quiet?.cancel(); return }
        if needsConsent || pendingVisionInstruction != nil {
            dismissToast()
            state = .listening(partialTranscript: "")
            return
        }
        generation &+= 1
        turn?.cancel()
        turn = nil
        localExecutionActive = false
        activeEngineTurnGeneration = nil
        lastOverlayReply = nil
        letToastBeRead()
        onClearDrawing?()
        state = .listening(partialTranscript: "")
        Task {
            if await engine.currentState() != .idle { await engine.interrupt(reason: "New speech") }
            await inputController.releaseAllHeldInputs()
        }
    }

    private func preview(_ samples: [Float]) {
        // The wake word is at the beginning, so the rest of what others say isn't read over and over.
        guard partialJob == nil, !asleep || samples.count < 48_000 else { return }
        let id = speechID
        partialJob = Task {
            let partial = try? await words(in: samples, whole: false)
            guard !Task.isCancelled, id == speechID else { return }
            partialJob = nil
            if let text = partial?.text, !text.isEmpty {
                if stopsEarly(text, paused: false) { return }
                // What was said before is still being read, and comes first.
                if hearing.writing != nil, !unreadClips.isEmpty { return }
                if await writesAlong(text, whole: false) { return }
                guard !Task.isCancelled, id == speechID else { return }
                observeSpeculative(text)
                let soFar = TurnTaking.join(heldWords, text)
                partialTranscript = soFar
                if pendingConfirmation == nil && !working {
                    state = .listening(partialTranscript: soFar)
                }
                if mayStartEarly(text) { headStart(text) }
            }
        }
    }

    private static let shareScreenCommands: Set<String> = [
        "compartir pantalla", "comparte pantalla",
        "comparte mi pantalla", "comparte la pantalla",
        "compartir mi pantalla", "compartir la pantalla",
        "activar compartir pantalla", "activa compartir pantalla",
        "empezar a compartir pantalla", "empieza a compartir pantalla",
        "share screen", "share my screen", "start sharing"
    ]

    private static let stopSharingCommands: Set<String> = [
        "dejar de compartir", "deja de compartir",
        "dejar de compartir pantalla", "deja de compartir pantalla",
        "deja de ver mi pantalla", "deja de ver la pantalla",
        "no compartas pantalla", "no compartas mi pantalla",
        "no compartir pantalla", "no compartir", "no compartas",
        "para de compartir", "para de compartir pantalla",
        "stop sharing", "stop sharing screen"
    ]

    private static let cancelCommands: Set<String> = [
        "cancel", "cancel action", "cancelar", "cancela",
        "cancelar accion", "cancelar la accion", "cancela la accion",
        "stop", "para", "detente",
        "no", "no confirmo", "no permitir", "no permitas",
        "denegar", "deniega", "rechazar", "rechaza",
        "abortar", "aborta", "no gracias"
    ]

    private static func normalizeVoiceCommand(_ text: String) -> String {
        let trimSet = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        var normalized = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .trimmingCharacters(in: trimSet)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        normalized = normalized.replacingOccurrences(
            of: #"(?i)^(?:(?:hey|ey|oye|eh|skybreak|cloudglide|please|por favor|porfa)[,\s]+)+"#,
            with: "",
            options: .regularExpression
        )
        normalized = normalized.replacingOccurrences(
            of: #"(?i)[,\s]+(?:please|por favor|porfa)$"#,
            with: "",
            options: .regularExpression
        )
        return normalized
            .trimmingCharacters(in: trimSet)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private func decode(_ samples: [Float], end: Double) {
        partialJob?.cancel()
        partialJob = nil
        decodeTask?.cancel()
        decodeTask = nil
        let currentSpeechID = speechID
        let endNoticed = MonotonicClock.nowMs()
        hearing.times = nil
        let confirmSnapshot = pendingConfirmation
        let confirmGenSnapshot = pendingConfirmationGeneration
        let token = stops
        let candidateJob = takeEndpointCandidate(matching: samples)
        let unread = unreadClips
        // Words were seen, so this was no cough.
        let sawWords = !partialTranscript.isEmpty
        decodingClip = samples
        hearingSpeech = false
        if confirmSnapshot == nil && !working && !asleep && hearing.writing == nil {
            // Still listening: the owner may only be taking a breath.
            state = .listening(partialTranscript: partialTranscript)
        }
        decodeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if currentSpeechID == self.speechID {
                    self.decodeTask = nil
                    self.decodingClip = nil
                    if self.hearing.lastAwake == currentSpeechID { self.hearing.lastAwake = nil }
                    // The first half of a sentence can be left when the second half was a "yes".
                    if !self.heldWords.isEmpty, self.heldJob == nil, !self.hearingSpeech { self.hold("", end: end) }
                    self.keyWordsDone()
                }
            }
            for clip in unread {
                let heard = (try? await self.words(in: clip, whole: true))?.text ?? ""
                guard !Task.isCancelled, currentSpeechID == self.speechID, self.stops == token else { return }
                if !self.unreadClips.isEmpty { self.unreadClips.removeFirst() }
                if self.hearing.writing != nil, !heard.isEmpty, await self.writesAlong(heard, whole: true) { continue }
                let words = HeadStart.rest(of: heard, after: &self.begun)
                if words.contains(where: { $0.isLetter || $0.isNumber }) { self.heldWords = TurnTaking.join(self.heldWords, words) }
            }
            do {
                let ready = await withTaskCancellationHandler {
                    await candidateJob?.value
                } onCancel: {
                    candidateJob?.cancel()
                }
                let result: STTResult
                if let ready {
                    result = ready
                } else {
                    result = try await self.words(in: samples, whole: true)
                }
                guard !Task.isCancelled, currentSpeechID == self.speechID, self.stops == token else { return }
                // It wasn't called, so nothing was said.
                if self.asleep, self.hearing.lastAwake != currentSpeechID {
                    self.begun = []
                    self.saysThatItRests(after: samples.count)
                    return
                }
                self.hearing.times = HearingTimes(lastSound: end, endNoticed: endNoticed, wordsReady: MonotonicClock.nowMs())
                let whole = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !whole.isEmpty, await self.writesAlong(whole, whole: true) {
                    self.cancelSpeculation()
                    self.begun = []
                    return
                }
                guard !Task.isCancelled, currentSpeechID == self.speechID, self.stops == token else { return }
                self.finalizeSpeculation(whole)
                // What was started while they were still talking is not a request any more.
                let early = !self.begun.isEmpty
                let text = self.goingOn(with: HeadStart.rest(of: whole, after: &self.begun), of: whole, early: early)
                self.begun = []
                self.partialTranscript = ""
                self.forgetHeard()
                guard text.contains(where: { $0.isLetter || $0.isNumber }) else {
                    // Something was said, but not understood. Ask again instead of staying silent.
                    if self.pendingConfirmation != nil, !early { self.confirmationNeedsClarification = true }
                    // A cough after half a sentence should not lose the first half.
                    if !self.heldWords.isEmpty {
                        if self.heldJob == nil { self.hold("", end: end) }
                        return
                    }
                    if self.pendingConfirmation == nil && !self.working {
                        self.state = self.isListening ? .listening(partialTranscript: "") : .idle
                    }
                    if self.pendingConfirmation == nil, sawWords, !early { self.showAmbientToast("I couldn't hear that clearly.") }
                    return
                }
                let command = Self.normalizeVoiceCommand(text)
                if VoiceSleepClassifier.shouldStopVoiceSession(text) {
                    // "Turn off the microphone" is meant as it is said.
                    if TurnTaking.words(text).contains(where: { $0.hasPrefix("mic") }) { self.hearing.noMic = true }
                    self.stopOrPause()
                    if self.asleep { self.showAmbientToast("Say \u{201C}\(self.wakeWord.name)\u{201D} when you need me.") }
                    return
                }
                if let activePending = self.pendingConfirmation, let activeGen = self.pendingConfirmationGeneration {
                    let matchesPending = confirmSnapshot?.id == activePending.id
                        && confirmGenSnapshot == activeGen
                        && activeGen == self.generation
                        // The question came up in the middle of this sentence, so a "yes" in it can't be the answer.
                        && !early
                    if Self.stopSharingCommands.contains(command) {
                        self.revokeScreen()
                        return
                    }
                    var answer = ConfirmationIntentClassifier.classify(text, pending: activePending)
                    // "Ja" and "nee": yes and no in the other languages, when that is all that was said.
                    if answer == .newInstruction, let yes = Spoken.answer(text, speaking: self.spokenLanguages) { answer = yes ? .approve : .deny }
                    switch answer {
                    case .approve:
                        self.confirmationNeedsClarification = false
                        if matchesPending {
                            self.respondToConfirmation(approved: true, expectedID: activePending.id, expectedGeneration: activeGen)
                        } else {
                            // Said before the question was on screen, so it can't count as the answer.
                            self.confirmationNeedsClarification = true
                        }
                        return
                    case .deny:
                        self.confirmationNeedsClarification = false
                        if matchesPending {
                            self.respondToConfirmation(approved: false, expectedID: activePending.id, expectedGeneration: activeGen)
                        } else {
                            self.pendingConfirmation = nil
                            self.pendingConfirmationGeneration = nil
                            self.cancelExecutionKeepMic()
                            Task { await self.engine.interrupt(reason: "Action canceled") }
                        }
                        return
                    case .ambiguous:
                        // Ask for clarification without executing or cancelling the pending action.
                        self.confirmationNeedsClarification = true
                        return
                    case .newInstruction:
                        if Self.shareScreenCommands.contains(command) {
                            return
                        }
                        self.confirmationNeedsClarification = false
                        // About the task, or not for me at all. The question stays open until that is clear.
                        self.hold(text, end: end)
                        return
                    }
                }
                // "Stop" acts at once, even after half a sentence.
                if self.working, TurnTaking.classify(text) == .stop {
                    self.dropHeldWords()
                    self.stopTaskKeepListening()
                    return
                }
                if [Self.shareScreenCommands, Self.stopSharingCommands, Self.cancelCommands].contains(where: { $0.contains(command) }) {
                    self.dropHeldWords()
                }
                if Self.shareScreenCommands.contains(command) {
                    self.allowScreenForSession(fromVoice: true)
                    return
                }
                if Self.stopSharingCommands.contains(command) {
                    if self.sharing {
                        self.revokeScreen()
                    } else if self.needsConsent || self.pendingVisionInstruction != nil {
                        self.clearConsentState()
                        self.state = self.isListening ? .listening(partialTranscript: "") : .idle
                    } else {
                        self.state = self.isListening ? .listening(partialTranscript: "") : .idle
                    }
                    return
                }
                if Self.cancelCommands.contains(command) {
                    if self.needsConsent || self.pendingVisionInstruction != nil {
                        self.clearConsentState()
                        self.state = self.isListening ? .listening(partialTranscript: "") : .idle
                    } else if self.localExecutionActive || self.turn != nil || self.activeEngineTurnGeneration != nil {
                        self.cancelExecutionKeepMic()
                        Task {
                            await self.engine.interrupt(reason: "Canceled by voice")
                            await self.inputController.releaseAllHeldInputs()
                        }
                    } else {
                        self.state = self.isListening ? .listening(partialTranscript: "") : .idle
                        if TurnTaking.dropsIt(text) { self.hold(text, end: end) }
                    }
                    return
                }
                if (self.needsConsent || self.pendingVisionInstruction != nil),
                   ConfirmationIntentClassifier.classify(text) == .approve {
                    self.showConsentNotice("Screen off")
                    self.state = self.isListening ? .listening(partialTranscript: "") : .idle
                    return
                }
                if ["open keyboard", "text mode", "start typing", "escribir", "abre el teclado", "modo texto"].contains(command) {
                    self.clearConsentState()
                    self.stopOrPause()
                    self.openComposer()
                    return
                }
                self.hold(text, end: end)
            } catch {
                guard !Task.isCancelled, currentSpeechID == self.speechID, self.stops == token else { return }
                if self.asleep, self.hearing.lastAwake != currentSpeechID { return }
                self.cancelSpeculation()
                if !self.heldWords.isEmpty {
                    if self.heldJob == nil { self.hold("", end: end) }
                } else if self.pendingConfirmation == nil && self.working {
                    self.showAmbientToast("I couldn't hear that clearly.")
                } else if self.pendingConfirmation == nil {
                    self.fail("I couldn't hear that clearly. Try again.")
                }
            }
        }
    }

    private func endLive() {
        sharing = false
        live = false
        stopLiveVision()
    }

    public func stopListening() {
        let wasListening = isListening
        partialJob?.cancel()
        partialJob = nil
        decodeTask?.cancel()
        decodeTask = nil
        // With a wake word it rests, and only that wakes it.
        if wakes, isListening || asleep, !hearing.noMic { fallAsleep() } else {
            asleep = false
            hearing.quietJob?.cancel()
            audioCapture.stop()
        }
        cancelSpeculation()
        hearingSpeech = false
        dropHeldWords()
        isListening = false
        hasAudio = false
        audioLevel = 0
        partialTranscript = ""
        if wasListening { SoundFeedback.shared.playVoiceStop() }
        if case .listening = state { state = .idle }
    }

    func cancelExecutionKeepMic() {
        stops &+= 1
        hearing.dropEarly()
        if turn != nil { conversation.end(conversationID, .stopped, steps: stepsSoFar) }
        dropWaiting()
        holdActivityLabel(nil)
        generation &+= 1
        turn?.cancel()
        turn = nil
        localExecutionActive = false
        activeEngineTurnGeneration = nil
        lastOverlayReply = nil
        pendingConfirmation = nil
        pendingConfirmationGeneration = nil
        onClearOverlay?()
        state = isListening ? .listening(partialTranscript: "") : .idle
    }

    /// `keepWords`: what it last said stays until it has been read, also when the next thing starts.
    private func cancelWork(keepMic: Bool = false, keepWords: Bool = false) {
        holdActivityLabel(nil)
        generation &+= 1
        // On its way to listening counts as listening.
        if !keepMic { cancelMicStart() }
        turn?.cancel()
        turn = nil
        localExecutionActive = false
        activeEngineTurnGeneration = nil
        lastOverlayReply = nil
        pendingConfirmation = nil
        pendingConfirmationGeneration = nil
        if !keepMic {
            stopListening()
        } else {
            partialJob?.cancel()
            partialJob = nil
            decodeTask?.cancel()
            decodeTask = nil
            cancelSpeculation()
            dropHeldWords()
            partialTranscript = ""
        }
        if keepWords {
            letToastBeRead()
            onClearDrawing?()
        } else {
            dismissToast()
            onClearOverlay?()
        }
    }

    public func clearConsentState() {
        consentDismissTask?.cancel()
        consentDismissTask = nil
        needsConsent = false
        consentNotice = nil
        pendingVisionInstruction = nil
        pendingVisionVoiceMs = nil
        pendingLocalProgress = nil
        heldRequest = nil
    }

    private func showConsentNotice(_ text: String, expireAfterSeconds: UInt64 = 15) {
        consentDismissTask?.cancel()
        consentNotice = text
        let expectedOrder = pendingVisionInstruction
        consentDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: expireAfterSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.isExpanded && self.needsConsent { return }
            if self.pendingVisionInstruction == expectedOrder {
                self.clearConsentState()
            } else {
                self.consentNotice = nil
            }
        }
    }

    public func submitComposerText() {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let activePending = pendingConfirmation, let activeGen = pendingConfirmationGeneration, activeGen == generation {
            switch ConfirmationIntentClassifier.classify(text, pending: activePending) {
            case .approve:
                composerText = ""
                confirmationNeedsClarification = false
                respondToConfirmation(approved: true, expectedID: activePending.id, expectedGeneration: activeGen)
                return
            case .deny:
                composerText = ""
                confirmationNeedsClarification = false
                respondToConfirmation(approved: false, expectedID: activePending.id, expectedGeneration: activeGen)
                return
            case .ambiguous:
                composerText = ""
                confirmationNeedsClarification = true
                return
            case .newInstruction:
                confirmationNeedsClarification = false
                pendingConfirmation = nil
                pendingConfirmationGeneration = nil
            }
        }
        if working { return typed(text) }
        send(text, voiceMs: nil, fromVoice: false)
    }

    public func allowScreenForSession() {
        allowScreenForSession(fromVoice: false)
    }

    private func allowScreenForSession(fromVoice: Bool) {
        refreshAccess()
        guard permissions.screenRecording && permissions.accessibility else {
            let missing = [permissions.screenRecording ? nil : "Screen Recording", permissions.accessibility ? nil : PermissionsManager.controlName]
                .compactMap { $0 }.joined(separator: " and ")
            accessNotice = "Allow \(missing) in System Settings."
            if fromVoice {
                showConsentNotice("Check permissions")
                state = isListening ? .listening(partialTranscript: "") : .idle
            } else {
                openSettings(tab: .access)
            }
            return
        }
        let queuedOrder: String?
        let queuedVoiceMs: Double?
        if fromVoice {
            queuedOrder = pendingVisionInstruction
            queuedVoiceMs = pendingVisionVoiceMs
        } else {
            let typed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
            queuedOrder = typed.isEmpty ? pendingVisionInstruction : typed
            queuedVoiceMs = typed.isEmpty ? pendingVisionVoiceMs : nil
        }
        let progress = queuedOrder == pendingVisionInstruction ? pendingLocalProgress : nil
        sharing = true
        clearConsentState()
        startLiveVision()
        if let order = queuedOrder, !order.isEmpty {
            send(order, voiceMs: queuedVoiceMs, fromVoice: fromVoice, resuming: progress)
        } else {
            if isExpanded { collapseComposer() }
            state = isListening ? .listening(partialTranscript: "") : .idle
        }
    }

    public func revokeScreen() {
        if remembersVision {
            subscriptionVision = false
            UserDefaults.standard.set(false, forKey: "liveSubscriptionVision")
        }
        revokeScreenInternal(silent: false)
    }

    private func revokeScreenInternal(silent: Bool) {
        sharing = false
        clearConsentState()
        pendingConfirmation = nil
        pendingConfirmationGeneration = nil
        if activeEngineTurnGeneration != nil || readingPage == generation {
            conversation.end(conversationID, .stopped, steps: stepsSoFar)
            dropWaiting()
            generation &+= 1
            turn?.cancel()
            turn = nil
            activeEngineTurnGeneration = nil
            onClearOverlay?()
        }
        stopLiveVision()
        Task {
            if await engine.currentState() != .idle { await engine.interrupt(reason: "Screen sharing stopped") }
            await inputController.releaseAllHeldInputs()
        }
        if !localExecutionActive {
            state = isListening ? .listening(partialTranscript: "") : .idle
        }
        if !silent {
            showAmbientToast(isListening ? "Sharing stopped. Still listening." : "Screen sharing stopped.")
        }
    }

    func send(_ text: String, voiceMs: Double? = nil, fromVoice: Bool = false, resuming: String? = nil, afterUnfinished: Bool = false) {
        // It may go somewhere else, and nothing may be written there.
        if let session = hearing.tidying {
            let presses = session.isPressing
            stopTidying(finishes: true)
            if presses {
                // Half a sentence is away and comes back right now. That takes less than a second.
                Task { [weak self] in
                    await session.written()
                    self?.send(text, voiceMs: voiceMs, fromVoice: fromVoice, resuming: resuming, afterUnfinished: afterUnfinished)
                }
                return
            }
        }
        // "Keep scrolling" goes the way the last one went.
        let said = saidFor[text], text = scrolling.meant(text)
        if waitsForCompany(text, voiceMs: voiceMs, fromVoice: fromVoice) { return }
        scrolling.asked(text)
        confirmationNeedsClarification = false
        if turn != nil { conversation.end(conversationID, .stopped, steps: stepsSoFar) }
        cancelWork(keepMic: live, keepWords: true)
        clearConsentState()
        let token = generation
        lastTurnWasVoice = fromVoice
        runningRequest = text
        ownWords = said ?? text
        troubleNow = nil
        hitch = nil
        let news = TaskInbox()
        if let place = inbox?.place { conversation.worked(conversationID, in: place) }
        inbox = news
        if hearingSpeech { holdWhileTalking() }
        // Started from what was just heard, so the pointer and the times of that belong to it. Not when it waited its turn.
        let justHeard = fromVoice && voiceMs != nil
        pointed = justHeard ? hearing.pointed : nil
        let heard = hearing.times.flatMap { times in voiceMs.map { abs(MonotonicClock.nowMs() - $0 - times.lastSound) < 100 } == true ? times : nil }
        // Only a sentence as it was heard can have been for somebody else. What the listener sorted, or was asked for before, wasn't.
        let mayNotBeForMe = justHeard && !wasCalled && said == nil && resuming == nil && !afterUnfinished
        let answering = conversation.askedSomething
        let recent = conversation.acceptsFollowUp()
        island.goOn(answered: answering)
        island.asks(text)
        answerCame = false
        let talk = conversation.begin(text, said: ownWords)
        conversationID = talk
        Task { [web] in await web.undo.begin(talk) }
        refreshAccess()
        if !fromVoice { composerText = "" }
        accessNotice = nil
        let steppedAside = onStepAside?() ?? false, restoringFocus = isExpanded || steppedAside
        if isExpanded { collapseComposer() }
        state = .thinking(label: "Understanding")
        let timer = RequestTimer(spokenFor: voiceMs, heard: heard, version: WebPages.version)
        requestTimer = timer
        turn = Task { [self] in
            defer {
                web.record(timer.finish(token != generation || Task.isCancelled ? .stopped : .failed))
                // Something can come in between the last look at the queue and here.
                let isDone = conversation.ending(of: talk) == .done
                // Tried, and ended without a clear success. What waits still makes sense, because it gets told so.
                let goesOn = isDone || conversation.ending(of: talk) == .unfinished
                if isDone { hitches = 0 }
                conversation.end(talk, token != generation || Task.isCancelled ? .stopped : .unfinished)
                if token == generation {
                    leftovers()
                    turn = nil
                    if !upNext.isEmpty, conversation.waitsForAnswer, !answerCame {
                        waitForAnswer(token)
                    } else if let hitch, !upNext.isEmpty || conversation.didSomething(talk) {
                        // Nothing is wrong with any of them. The next one would fail the same way, so all of it waits for a better moment.
                        let pause = KeptForLater.pause(after: hitch, tries: hitches)
                        hitches += 1
                        keepForLater("Paused", goesOnAlone: pause != nil, after: pause ?? 0)
                    } else if conversation.ending(of: talk) == .unfinished, keepsUntilBack() {
                    } else if !upNext.isEmpty, goesOn {
                        goOnWithQueue(after: token, unfinished: !isDone)
                    } else if !upNext.isEmpty {
                        // After a no, that step is over. The rest wasn't refused.
                        let refused = conversation.ending(of: talk) == .notAllowed
                        // It only waits for the screen to be allowed. After that it is this one's turn.
                        keepForLater(refused || needsConsent ? "Still to do" : "Not finished", goesOnAlone: needsConsent)
                    }
                    localExecutionActive = false
                    activeEngineTurnGeneration = nil
                    keyWordsDone()
                    saysNow()
                }
            }
            if await engine.currentState() != .idle { await engine.interrupt(reason: "New instruction") }
            if restoringFocus { try? await Task.sleep(for: .milliseconds(95)) }
            guard token == generation, !Task.isCancelled else { return }

            if await remembers(text) {
                conversation.end(talk, .done, steps: ["Remembered it"])
                timer.route(Route(.instant, .exactCommand))
                web.record(timer.finish(.worked))
                finishedWell()
                state = isListening ? .listening(partialTranscript: "") : .idle
                await startNext(after: token)
                return
            }
            guard token == generation, !Task.isCancelled else { return }

            // Which lane: an exact command, the page as text, or a screenshot (LaneRouter.swift).
            let look = await web.look()
            guard token == generation, !Task.isCancelled else { return }
            if look.context.browserInFront, !look.context.extensionConnected, web.extensionReady, !saidNotConnected {
                saidNotConnected = true
                if !look.isHidden { saysLater("This browser isn't connected, so it goes slower.", opens: .web) }
            }
            // After something that didn't finish, a model decides whether this still makes sense.
            // "Go to Amazon" is "Open Amazon", once that name is known here.
            let command = OpenRequest.visit(text).flatMap { web.places.knowsWhole($0.name) ? $0.line : nil } ?? text
            var route = LaneRouter.route(command, in: look.context, triedInstant: afterUnfinished)
            // Results of a site whose search is known: one step, also from another app.
            if !afterUnfinished, !Chore.isMultiStep(text), web.results(for: command) != nil { route = Route(.instant, .exactCommand) }
            timer.route(route)
            // Costs no time. On a page the quick model gets it as always, and may say that it wasn't meant.
            let unclear = mayNotBeForMe && MeantForMe.judge(text, exact: route.lane == .instant, answering: answering, inCall: hearing.inCall, recent: recent) == .unclear && !saysAgain(text)
            if route.lane == .instant {
                if await runInstant(command, look, token: token, timer: timer) { return }
                guard token == generation, !Task.isCancelled else { return }
                state = .thinking(label: "Understanding")
                route = LaneRouter.route(text, in: look.context, triedInstant: true)
            }

            // Zero-latency native keyboard fast-path (Cmd+F find-in-page & reliable OS shortcuts).
            // Executes locally with AX verification and zero LLM tokens; falls through seamlessly
            // to the visual model whenever a shortcut is not applicable or unverifiable.
            if permissions.accessibility, !afterUnfinished, !Chore.isMultiStep(text),
               let parsedDirect = DesktopRequest.parse(text) {
                switch parsedDirect {
                case .findInPage, .shortcut:
                    localExecutionActive = true
                    state = .acting(label: Self.desktopStatus(parsedDirect))
                    timer.mark(.actionSent)
                    let directReply = (try? await AccessibleDesktop.performIfRecognized(text, input: inputController)) ?? nil
                    localExecutionActive = false
                    guard token == generation, !Task.isCancelled else { return }
                    if let directReply {
                        appendActivity(role: "user", text: text)
                        appendActivity(role: "action", text: directReply)
                        conversation.end(talk, .done, steps: [directReply])
                        timer.mark(.changeSeen)
                        web.record(timer.finish(.worked))
                        finishedWell()
                        state = isListening ? .listening(partialTranscript: "") : .idle
                        await startNext(after: token)
                        return
                    }
                    // The keys may have worked without a visible sign, so the next one has to look at the screen.
                    route = Route(.deep, .tooHard)
                    state = .thinking(label: "Understanding")
                default:
                    break
                }
            }

            guard !changingProvider, signingIn == nil else {
                hitch = .lost
                fail("Finish connecting your model first.")
                return
            }
            if isOverLimit {
                hitch = .limit
                fail("That's your limit for today, \(UseToday.name(remembering.limit)). You can change it in Settings, Agent.")
                return
            }
            if !sharing && remembersVision && signingIn == nil && permissions.screenRecording && permissions.accessibility {
                sharing = true
                startLiveVision()
                guard token == generation, !Task.isCancelled else { return }
            }
            guard permissions.screenRecording && permissions.accessibility && sharing else {
                if unclear { return await wasNotForMe(text, talk: talk, token: token, timer: timer) }
                pendingVisionInstruction = text
                pendingLocalProgress = resuming
                pendingVisionVoiceMs = voiceMs
                needsConsent = true
                state = isListening ? .listening(partialTranscript: "") : .idle
                if !fromVoice { composerText = text }
                let ready = permissions.screenRecording && permissions.accessibility
                showConsentNotice(ready ? "Screen off" : "Check permissions")
                _ = timer.finish(.stopped) // Not a request yet, so it isn't timed.
                conversation.drop(talk)
                return
            }
            timer.route(route, model: route.lane == .page ? web.quickModel()?.name ?? "" : selectedModel)
            var handOver = QuickPromptBuilder.HandOver()
            let job = pageLane(look, token: token, timer: timer)
            let agentsBrowser = job?.agentBrowser(apps: look.apps != nil)
            // A big job on pages that can be read needs a deeper model, not a picture.
            let thinker = route.lane == .deep && [.bigTask, .tooLong].contains(route.reason) && look.canRead ? web.thinker(selectedModel) : nil
            if let thinker { timer.route(Route(.page, route.reason), model: thinker.name) }
            // Without a deeper model that reads pages, the quick one is still better at it than a picture.
            let long = route.reason == .bigTask && look.canRead && Chore.isLong(text)
            if route.lane == .page || thinker != nil || long {
                guard case .deep(var found) = await runPage(text, look, job: job, model: thinker, unclear: unclear, token: token, timer: timer) else { return }
                // Too hard for the quick model, or no answer from it, is no reason for a picture. The page can still be read, so the
                // deeper one gets a go at it first.
                if thinker == nil, let reason = found.reason, [.quickModelFailed, .tooHard, .twoFailures].contains(reason),
                   let deeper = web.thinker(selectedModel), deeper.name != web.quickModel()?.name {
                    timer.route(Route(.page, reason), model: deeper.name)
                    let steps = found.steps
                    // The conversation already includes incoming corrections. Do not apply additions twice.
                    if news.take().contains(where: \.changesRequest) { await agentsBrowser?.changedRequest() }
                    guard token == generation, !Task.isCancelled else { return }
                    guard case .deep(let more) = await runPage(conversation.request(of: talk) ?? text, look, job: job, model: deeper, done: steps, token: token, timer: timer) else { return }
                    found = more
                    found.steps = steps + more.steps
                    if !steps.isEmpty { found.done = QuickPromptBuilder.handOver(steps: found.steps, page: nil).done }
                }
                if found.reason == .quickModelFailed {
                    // It just goes on with the screen. Only what the owner can do something about is said.
                    if let trouble = troubleNow, !trouble.passes { saysLater(trouble.words(agent: web.quickModel()?.name ?? activeAgentDisplayName), opens: .web) }
                }
                handOver = found
                state = .thinking(label: "Looking closer")
            }
            // A picture of the screen is slow and shows everything, so never for words that may not have been meant for it.
            // "Too hard" is an answer to a request: then a model has read it and thinks it is one.
            if unclear, handOver.steps.isEmpty, handOver.reason != .tooHard, handOver.reason != .twoFailures {
                let meant = await MeantForMe.check(text, with: TaskListener(model: web.listenerModel()), app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "", asked: answering)
                guard token == generation, !Task.isCancelled else { return }
                if !meant { return await wasNotForMe(text, talk: talk, token: token, timer: timer) }
            }
            knowPointed(await look.page?.newest)
            if route.reason == .noQuickModel, look.canRead, web.choice != .off, !saidNoFastModel {
                saidNoFastModel = true
                saysLater(web.failedSafety.map { "\($0) failed the safety test, so it goes slower." } ?? "\(activeAgentDisplayName) has no fast model, so it goes slower.", opens: .models)
            }
            // The page was read, and only what it paints is missing. So that is all the picture shows.
            pictureOfPageOnly = look.page != nil && (handOver.reason ?? route.reason) == .needsPicture
            await screenService.selectDisplay(Self.pointerDisplayID)
            guard token == generation, !Task.isCancelled else { return }
            // Everything said until now is in the request already. The agent still owes a step for it, see TaskInbox.
            if news.take().contains(where: \.changesRequest) { await agentsBrowser?.changedRequest() }
            guard token == generation, !Task.isCancelled else { return }
            let whole = conversation.request(of: talk) ?? text
            appendActivity(role: "user", text: whole)
            activeEngineTurnGeneration = token
            let known = [conversation.before(talk), pointedWords(), handOver.done].compactMap { $0 }.joined(separator: "\n\n")
            let result = await engine.submitInstruction(whole, voiceToIntentMs: voiceMs, alreadyDone: known.isEmpty ? nil : known, firstLook: handOver.page,
                                                        said: ownWords, inbox: news, browser: agentsBrowser)
            guard token == generation else { return }
            if !result.cancelled {
                // What was done on the page before the screen took over is part of it. A trouble's own words are no answer to the request.
                conversation.end(talk, result.succeeded ? .done : result.finalReply == TurnEngine.deniedReply ? .notAllowed : .unfinished,
                                 steps: handOver.steps + result.outcomes.filter(\.succeeded).map(\.detail), reply: result.trouble == nil ? result.finalReply : "")
                // Without an answer from the model or a picture of the screen, the next request would fail the same way.
                if let trouble = result.trouble, !trouble.isAboutTheRequest { hitch = trouble }
            }
            web.record(timer.finish(result.cancelled ? .stopped : result.succeeded ? .worked : .failed))
            activeEngineTurnGeneration = nil
            if !result.cancelled && !result.succeeded {
                let reason = result.finalReply.trimmingCharacters(in: .whitespacesAndNewlines)
                if !reason.isEmpty && (reason == lastOverlayReply || reason == TurnEngine.deniedReply) {
                    // They said no, so they know. Or the reply is already shown in the floating on-screen card; do not duplicate it in the island.
                    holdActivityLabel(nil)
                    turn = nil
                    localExecutionActive = false
                    activeEngineTurnGeneration = nil
                    state = isListening ? .listening(partialTranscript: "") : .idle
                } else {
                    if !fromVoice { composerText = whole }
                    if reason.hasPrefix(TurnEngine.modelProblem) {
                        let trouble = ModelTrouble.read(reason)
                        remembering.note(trouble, model: selectedModel)
                        fail(trouble.words(agent: activeAgentDisplayName))
                    } else if reason.hasPrefix(TurnEngine.screenProblem) {
                        fail("I can't see the screen. Look in Settings, Permissions.")
                    } else { fail(reason) }
                }
            } else {
                let last = lastStep
                if isListening {
                    state = .listening(partialTranscript: "")
                }
                if result.succeeded && !result.cancelled {
                    finishedWell()
                    if lastOverlayReply == nil { showDone(last) }
                }
            }
            // Nothing that comes next waits for these.
            Task {
                metrics = await engine.metricsSnapshot()
                await refreshMemory()
            }
            // Last on purpose: anything said while this was finishing is already in the queue.
            if result.succeeded && !result.cancelled { await startNext(after: token) }
        }
    }

    func performLocal(_ intent: LocalIntent, fromVoice: Bool) async throws -> String? {
        switch intent {
        case .inspectDesktop:
            guard permissions.screenRecording, permissions.accessibility else {
                accessNotice = "Allow access to " + [permissions.screenRecording ? nil : "Screen Recording", permissions.accessibility ? nil : PermissionsManager.controlName].compactMap { $0 }.joined(separator: " and ")
                if !fromVoice { openSettings(tab: .access) }
                return accessNotice
            }
            let frame = try await screenService.captureFreshFrame()
            let access = PermissionsManager.currentStatus()
            let ax = access.accessibility ? "Control allowed" : "Control off"
            let mic = access.microphone == "authorized" ? "Microphone allowed" : "Microphone off"
            return "Local capture \(frame.imageWidth) × \(frame.imageHeight) · \(ax) · \(mic)"
        case .locatePointer:
            guard let point = CGEvent(source: nil)?.location else { return nil }
            let p = Point2D(x: point.x, y: point.y)
            guard showTargetRing(at: p, label: "Your cursor", ttlSeconds: 3) else { return nil }
            return "Your cursor"
        case .youtube(let query):
            state = .acting(label: query.isEmpty ? "Opening YouTube" : "YouTube · \(query)")
            try Task.checkCancellation()
            return try await BrowserLauncher.openYouTube(query: query)
        case .launch(let name):
            guard let application = try await InstalledApplicationIndex.shared.resolve(name) else { return nil }
            let app = application.url.deletingPathExtension().lastPathComponent
            state = .acting(label: "Opening \(app)")
            try Task.checkCancellation()
            let running = try await inputController.launchVerifiedApplication(application)
            try Task.checkCancellation()
            return "\(running.localizedName ?? app) is active"
        }
    }

    private static func desktopStatus(_ request: DesktopRequest) -> String {
        switch request {
        case .shortcut(let shortcut):
            switch shortcut {
            case .copy: return "Copying selection"
            case .selectAll: return "Selecting all"
            case .nextTab, .previousTab: return "Switching tabs"
            case .newTab: return "Opening new tab"
            case .newWindow: return "Opening a new window"
            case .closeTab: return "Closing tab"
            case .reload: return "Reloading page"
            case .addressBar: return "Focusing address bar"
            case .goBack: return "Going back"
            case .goForward: return "Going forward"
            case .save: return "Saving"
            case .zoomIn: return "Zooming in"
            case .zoomOut: return "Zooming out"
            case .tabKey, .shiftTabKey: return "Moving focus"
            case .escape: return "Pressing Escape"
            case .undo: return "Undoing"
            case .redo: return "Redoing"
            case .find: return "Opening Find"
            }
        case .findInPage(let query):
            return "Finding \"\(query)\""
        case .click, .point, .typeText, .scroll: return "Working"
        }
    }

    @discardableResult
    private func showTargetRing(at point: Point2D, label: String?, ttlSeconds: Double = 4.0) -> Bool {
        let displays = ScreenCaptureService.enumerateDisplays()
        guard let screen = displays.first(where: {
            point.x >= $0.cgBounds.minX && point.x < $0.cgBounds.maxX &&
            point.y >= $0.cgBounds.minY && point.y < $0.cgBounds.maxY
        }) ?? displays.first(where: {
            point.x >= $0.cgBounds.minX && point.x <= $0.cgBounds.maxX &&
            point.y >= $0.cgBounds.minY && point.y <= $0.cgBounds.maxY
        }) else { return false }
        let local = Point2D(x: point.x - screen.cgBounds.minX, y: point.y - screen.cgBounds.minY)
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = (trimmed?.isEmpty == false) ? trimmed : nil
        let annotation = ScreenAnnotation(
            kind: .targetRing,
            point: local,
            label: cleanLabel,
            colorHex: "#F7E4AC",
            ttlSeconds: ttlSeconds
        )
        onAnnotationsChanged?([annotation], screen, (Int(screen.cgBounds.width), Int(screen.cgBounds.height)))
        return true
    }

    package func fail(_ message: String) {
        holdActivityLabel(nil)
        turn = nil
        localExecutionActive = false
        activeEngineTurnGeneration = nil
        state = isListening ? .listening(partialTranscript: "") : .idle
        appendActivity(role: "system", text: message)
        showAmbientToast(String(message.prefix(180)), trouble: true)
    }

    public func stopOrPause() {
        endWriting(now: true)
        let reached = web.chores.stop()
        defer { if let reached { showAmbientToast(reached) } }
        dropSorting()
        if turn != nil {
            dropKept()
            conversation.end(conversationID, .stopped, steps: stepsSoFar)
            if !heldWords.isEmpty { upNext.append(TurnTaking.withoutLead(heldWords)) }
        }
        dropWaiting()
        endLive()
        cancelWork()
        clearConsentState()
        pendingConfirmation = nil
        pendingConfirmationGeneration = nil
        activeEngineTurnGeneration = nil
        lastOverlayReply = nil
        localExecutionActive = false
        state = .idle
        Task {
            if await engine.currentState() != .idle { await engine.interrupt(reason: "Stopped") }
            await inputController.releaseAllHeldInputs()
        }
    }

    public func respondToConfirmation(approved: Bool) {
        guard let pending = pendingConfirmation, let expectedGen = pendingConfirmationGeneration else { return }
        respondToConfirmation(approved: approved, expectedID: pending.id, expectedGeneration: expectedGen)
    }

    func respondToConfirmation(approved: Bool, expectedID: String, expectedGeneration: Int) {
        guard let current = pendingConfirmation,
              current.id == expectedID,
              pendingConfirmationGeneration == expectedGeneration,
              generation == expectedGeneration else { return }
        pendingConfirmation = nil
        pendingConfirmationGeneration = nil
        let wasExpanded = isExpanded
        if wasExpanded { collapseComposer() }
        Task { [weak self] in
            if approved && wasExpanded { try? await Task.sleep(for: .milliseconds(120)) }
            guard let self, self.generation == expectedGeneration else { return }
            if self.web.approval.answer(expectedID, approved) { return }
            await self.engine.respondToConfirmation(approved: approved, id: expectedID)
        }
    }

    // MARK: - Providers & In-App Subscription Connect (T3 Code Compatible)

    public struct SubscriptionProviderItem: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let subtitle: String
        public let defaultModel: String
        public let fallbackModels: [String]
        public let cliName: String
        public let loginArgs: [String]
        public let usesTerminalLogin: Bool
    }

    public static let allSubscriptionProviders: [SubscriptionProviderItem] = [
        SubscriptionProviderItem(
            id: "claude-subscription",
            title: "Claude",
            subtitle: "Claude Code CLI",
            defaultModel: "sonnet",
            fallbackModels: ["sonnet", "haiku", "opus"],
            cliName: "claude",
            loginArgs: ["auth", "login"],
            usesTerminalLogin: false
        ),
        SubscriptionProviderItem(
            id: "codex-subscription",
            title: "ChatGPT",
            subtitle: "Codex app-server",
            defaultModel: "gpt-6.2-sol",
            fallbackModels: ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6-luna"],
            cliName: "codex",
            loginArgs: ["login"],
            usesTerminalLogin: false
        ),
        SubscriptionProviderItem(
            id: "acp-opencode",
            title: "OpenCode",
            subtitle: "OpenCode ACP",
            defaultModel: "opencode/nemotron-3.5-super-vl-free",
            fallbackModels: [
                "opencode/nemotron-3.5-super-vl-free",
                "opencode/big-pickle",
                "opencode/deepseek-v4.1-flash-free",
                "opencode/mimo-v2.6-flash-free"
            ],
            cliName: "opencode",
            loginArgs: ["auth", "login"],
            usesTerminalLogin: true
        ),
        SubscriptionProviderItem(
            id: "acp-antigravity",
            title: "Antigravity",
            subtitle: "Gemini 4 & Claude ACP",
            defaultModel: "gemini-4-neon-low",
            fallbackModels: [
                "gemini-4-neon-low",
                "gemini-4-neon-medium",
                "gemini-4-neon-high",
                "gemini-4-carbon-medium",
                "claude-sonnet-5-5-low",
                "claude-sonnet-5-5-medium"
            ],
            cliName: "agy",
            loginArgs: ["login"],
            usesTerminalLogin: false
        ),
        SubscriptionProviderItem(
            id: "acp-cursor",
            title: "Cursor",
            subtitle: "Cursor Agent ACP",
            defaultModel: "default",
            fallbackModels: ["default", "auto", "sonnet-4.5", "gpt-5"],
            cliName: "cursor-agent",
            loginArgs: ["login"],
            usesTerminalLogin: false
        ),
        SubscriptionProviderItem(
            id: "acp-devin",
            title: "Devin",
            subtitle: "Devin ACP",
            defaultModel: "default",
            fallbackModels: ["default"],
            cliName: "devin",
            loginArgs: ["auth", "login"],
            usesTerminalLogin: false
        )
    ]

    public var subscriptionProviders: [SubscriptionProviderItem] {
        Self.allSubscriptionProviders
    }

    public func providerHealth(for id: String) -> ProviderHealth? {
        providerHealths.first { $0.providerID == id }
    }

    public func modelsForProvider(_ item: SubscriptionProviderItem) -> [String] {
        if let discovered = providerHealth(for: item.id)?.capabilities.availableModels, !discovered.isEmpty {
            return discovered
        }
        return item.fallbackModels
    }

    public func refreshDiagnostics() async {
        refreshAccess()
        let epoch = providerEpoch
        let (best, healths) = await ProviderRegistry.selectBestProvider(
            preferredID: selectedProviderID,
            preferredModel: selectedModel
        )
        guard epoch == providerEpoch else { return }
        self.providerHealths = healths
        self.hasCheckedDiagnostics = true
        self.hasOpenAIAPIKey = APIKeyKeychainStore.hasOpenAIKey
        self.refreshVoiceModels()
        self.sttAvailable = await sttProvider.isAvailable()
        self.metrics = await engine.metricsSnapshot()

        // Takes the first signed-in subscription when the picked one isn't there. Never a key that costs money per request.
        let currentAvailable = healths.first(where: { $0.providerID == selectedProviderID })?.available ?? false
        let bestHealth = healths.first(where: { $0.providerID == best.capabilities.providerID })
        if epoch == providerEpoch,
           selectedProviderID != OpenCodeGoProvider.id,
           DirectAPI(rawValue: selectedProviderID) == nil,
           best.capabilities.authMode == .subscriptionCLI,
           !currentAvailable,
           !changingProvider,
           signingIn == nil,
           bestHealth?.available == true,
           best.capabilities.providerID != selectedProviderID {
            selectProvider(
                id: best.capabilities.providerID,
                model: bestHealth?.capabilities.defaultModel ?? best.capabilities.defaultModel
            )
        }
    }

    public func selectProvider(id: String, model: String) {
        if sharing || needsConsent || pendingVisionInstruction != nil {
            revokeScreenInternal(silent: true)
        }
        UserDefaults.standard.set(id, forKey: "provider")
        UserDefaults.standard.set(model, forKey: "model")
        providerEpoch &+= 1
        let epoch = providerEpoch
        changingProvider = true
        selectedProviderID = id
        selectedModel = model
        let newProvider = ProviderRegistry.makeProvider(
            id: id,
            model: model
        )
        let previousProvider = activeProvider
        activeProvider = newProvider
        Task {
            await previousProvider.shutdown()
            guard epoch == providerEpoch else { return }
            await engine.setProvider(newProvider)
            Task(priority: .utility) { await newProvider.warmUp() }
            guard epoch == providerEpoch else { return }
            changingProvider = false
            if remembersVision, live, isListening, permissions.screenRecording, permissions.accessibility {
                sharing = true
                startLiveVision()
            }
            if let api = DirectAPI(rawValue: id), !storedDirectKeys.contains(id), !usesEnvironmentKey(api) {
                loginMessage = api.title + " key removed. Pick another agent."
            } else if id == "openai-api" && !hasOpenAIAPIKey {
                loginMessage = "OpenAI key removed. Pick another agent."
            } else if id == "openai-api" && ProcessInfo.processInfo.environment["OPENAI_API_KEY"]?.isEmpty == false {
                loginMessage = "OpenAI is using OPENAI_API_KEY from the environment."
            } else if id == OpenCodeGoProvider.id && !hasGoKey {
                loginMessage = "Go key removed. Pick another agent."
            } else {
                loginMessage = nil
            }
        }
    }

    @Published public private(set) var signingIn: String?
    @Published public internal(set) var loginMessage: String?
    private var loginTask: Task<Void, Never>?

    public func cancelLogin() {
        loginTask?.cancel()
        loginTask = nil
        signingIn = nil
        loginMessage = nil
    }

    /// Let each provider own the OAuth exchange and its credential store.
    public func launchSubscriptionLogin(for providerID: String) {
        guard let item = Self.allSubscriptionProviders.first(where: { $0.id == providerID }) else { return }
        guard let path = CancellableProcess.findExecutable(item.cliName) else {
            installing = item.id
            return
        }
        cancelLogin()
        if sharing || needsConsent || pendingVisionInstruction != nil {
            revokeScreenInternal(silent: true)
        }

        if item.usesTerminalLogin {
            let escapedCmd = ([path] + item.loginArgs)
                .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
                .joined(separator: " ")
            let script = """
            tell application "Terminal"
                activate
                do script "\(escapedCmd)"
            end tell
            """
            let appleScript = NSAppleScript(source: script)
            var errorDict: NSDictionary?
            appleScript?.executeAndReturnError(&errorDict)
            loginMessage = "Finish the \(item.title) sign-in in Terminal, then come back here."
            Task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await refreshDiagnostics()
            }
            return
        }

        signingIn = providerID
        loginMessage = "Finish in your browser."
        loginTask = Task {
            defer { if !Task.isCancelled { signingIn = nil } }
            do {
                let result = try await CancellableProcess.run(executablePath: path, arguments: item.loginArgs, timeoutSeconds: 240)
                guard !Task.isCancelled else { return }
                await refreshDiagnostics()
                guard !Task.isCancelled else { return }
                let ok = result.exitCode == 0 && providerHealths.contains { $0.providerID == providerID && $0.available }
                loginMessage = ok ? "Connected \(item.title)." : "That didn't work. Try again."
                if ok {
                    installing = nil
                    let models = modelsForProvider(item)
                    let chosenModel = models.contains(item.defaultModel) ? item.defaultModel : models.first ?? item.defaultModel
                    selectProvider(id: providerID, model: chosenModel)
                    if showingWelcome {
                        agentWasPicked()
                    }
                }
            } catch {
                if !Task.isCancelled { loginMessage = "Couldn't start \(item.title) sign-in." }
            }
        }
    }

    // MARK: - Memory Inspection, Edit & Forget

    public func refreshMemory() async {
        do {
            var notes = try await memoryStore.listNotes(scope: .preference) + memoryStore.listNotes(scope: .global)
            recentTasks = try await memoryStore.listTasks(limit: 12)
            if let task = await engine.currentTaskRecord() {
                activeTaskTitle = task.title
                notes += try await memoryStore.listNotes(scope: .task(task.id))
            } else if let latest = recentTasks.first {
                notes += try await memoryStore.listNotes(scope: .task(latest.id))
            }
            memories = notes.sorted { $0.updatedAt > $1.updatedAt }
        } catch {
            showAmbientToast("I couldn't read what I remember: \(error.localizedDescription)", trouble: true)
        }
    }

    public func addMemoryEntry() {
        let k = newMemoryKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let v = newMemoryValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, !v.isEmpty else { return }
        newMemoryKey = ""
        newMemoryValue = ""

        Task {
            do {
                _ = try await memoryStore.upsertNote(scope: .global, key: k, content: v)
                await refreshMemory()
            } catch {
                if newMemoryKey.isEmpty, newMemoryValue.isEmpty { (newMemoryKey, newMemoryValue) = (k, v) }
                showAmbientToast("I couldn't save that: \(error.localizedDescription)", trouble: true)
            }
        }
    }

    public func forgetMemory(_ record: MemoryRecord) {
        Task {
            try? await memoryStore.forgetNote(id: record.id)
            await refreshMemory()
        }
    }

    /// The notes. What was asked and done is the history, see `forgetJobs`.
    public func forgetNotes() {
        Task {
            do { for note in try await memoryStore.listNotes() { try await memoryStore.forgetNote(id: note.id) } } catch { showAmbientToast("I couldn't delete them: \(error.localizedDescription)", trouble: true) }
            await refreshMemory()
        }
    }

    func undoRemembering(_ note: MemoryRecord, before: String?) {
        Task {
            if let before { _ = try? await memoryStore.upsertNote(scope: note.scope, key: note.key, content: before) } else { try? await memoryStore.forgetNote(id: note.id) }
            await refreshMemory()
        }
    }

    // MARK: - Event Handling

    fileprivate func handleEngineEvent(_ event: TurnEvent) {
        let isCurrentTurn = activeEngineTurnGeneration == generation
        switch event {
        case .stateChanged(let newState):
            guard isCurrentTurn else { return }
            if case .idle = newState, isListening {
                self.state = .listening(partialTranscript: "")
            } else {
                self.state = newState
            }
            if case .awaitingConfirmation(let c) = newState {
                if self.pendingConfirmation?.id != c.id {
                    self.pendingConfirmation = c
                    self.pendingConfirmationGeneration = self.generation
                    self.confirmationNeedsClarification = false
                }
            } else {
                self.pendingConfirmation = nil
                self.pendingConfirmationGeneration = nil
                self.confirmationNeedsClarification = false
            }
        case .partialTranscript(let text):
            self.partialTranscript = text
        case .finalTranscript:
            break
        case .modelDecision(let decision, let ms):
            guard isCurrentTurn else { return }
            requestTimer?.took(.screenDecisionMs, ms: ms)
            requestTimer?.mark(.lastModelText)
            if let title = decision.taskTitle, !title.isEmpty {
                self.activeTaskTitle = title
            }
            for news in decision.news { island.heard(news) }
            let reply = decision.spokenReply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty {
                appendActivity(role: "assistant", text: reply)
            }
        case .actionStarted(let action, let screenPoint):
            guard isCurrentTurn, action.kind != .wait else { return }
            requestTimer?.mark(.actionSent)
            requestTimer?.step()
            if let pt = screenPoint {
                let hasExplicitCoords = action.x != nil && action.y != nil
                let clicks = [.click, .doubleClick, .rightClick].contains(action.kind)
                let moves = hasExplicitCoords && (clicks ? !OwnCursor.isOn : [.drag, .move].contains(action.kind))
                onCursorMoveRequested?(pt, moves)
            }
            appendActivity(role: "action", text: action.words)
        case .actionCompleted(let outcome):
            guard isCurrentTurn else { return }
            if outcome.kind == .wait { requestTimer?.took(.screenWaitMs, ms: outcome.durationMs) }
            else if outcome.succeeded { requestTimer?.mark(.changeSeen) }
            if outcome.succeeded, [.click, .rightClick, .doubleClick].contains(outcome.kind) { onClickCompleted?() }
            if !outcome.succeeded {
                onClearDrawing?()
                if !outcome.cancelled { island.lastStepFailed() }
            }
        case .annotationsUpdated(let annotations, let display, let imageSize):
            guard isCurrentTurn else { return }
            onAnnotationsChanged?(annotations, display, imageSize)
        case .staleFrameDetected:
            onClearDrawing?()
        case .spokenOutput(let text):
            guard isCurrentTurn else { return }
            let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reply.isEmpty, reply != lastOverlayReply, reply != TurnEngine.deniedReply else { return }
            lastOverlayReply = reply
            dismissToast()
            onCursorChatBubble?(reply)
        case .interrupted:
            onClearDrawing?()
        case .confirmationRequired(let pending):
            guard isCurrentTurn else { return }
            requestTimer?.asked()
            self.pendingConfirmation = pending
            self.pendingConfirmationGeneration = self.generation
            self.state = .awaitingConfirmation(pending)
            if !self.live && !self.lastTurnWasVoice {
                openComposer()
            }
        case .remembered(let note, let before):
            showAmbientToast("Remembered: \(note.content.prefix(120))", undo: { [weak self] in self?.undoRemembering(note, before: before) })
            Task { await refreshMemory() }
        case .log: break
        }
    }

    func useToast() {
        let tab = toastOpens, undo = toastUndo
        dismissToast()
        if let undo { undo() } else if let tab { openSettings(tab: tab) }
    }

    func showAmbientToast(_ text: String, opens: CloudglideTab? = nil, undo: (@MainActor () -> Void)? = nil, trouble: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastOverlayReply else { return }
        toastDismissTask?.cancel()
        toastIsTrouble = trouble
        ambientToast = trimmed
        toastSince = MonotonicClock.nowMs()
        toastOpens = opens
        toastUndo = undo
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: opens == nil && undo == nil ? 5_500_000_000 : 12_000_000_000)
            if !Task.isCancelled {
                self.ambientToast = nil
            }
        }
    }

    func appendActivity(role: String, text: String) {
        activity.append(ActivityEntry(role: role, text: text))
        if activity.count > 40 {
            activity.removeFirst(activity.count - 40)
        }
    }
}

private final class BridgeListener: TurnEventListener, @unchecked Sendable {
    weak var owner: CloudglideViewModel?
    init(owner: CloudglideViewModel) { self.owner = owner }
    func onEvent(_ event: TurnEvent) async {
        await MainActor.run { [weak owner] in
            owner?.handleEngineEvent(event)
        }
    }
}
