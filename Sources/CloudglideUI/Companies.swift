import CloudglideCore
import CloudglideProviders
import Foundation
import SkybreakPage

/// A request that waits until the owner has said that this company may get it.
struct HeldRequest: Equatable {
    let agent: String
    let text: String
    let voiceMs: Double?
    let fromVoice: Bool
}

extension CloudglideViewModel {
    private static let place = "agreedCompanies"

    private var companies: CompanyRule {
        get { UserDefaults.standard.data(forKey: Self.place).flatMap { try? JSONDecoder().decode(CompanyRule.self, from: $0) } ?? CompanyRule() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.place) }
    }

    /// Whoever used Skybreak before this was asked has chosen already.
    func keepEarlierCompany() {
        if hasCompletedOnboarding, UserDefaults.standard.data(forKey: Self.place) == nil { agree(to: selectedProviderID) }
    }

    func agree(to agent: String) {
        guard companies.asks(about: agent) else { return }
        companies.agree(to: agent)
    }

    static func title(of agent: String) -> String {
        allSubscriptionProviders.first { $0.id == agent }?.title ?? DirectAPI(rawValue: agent)?.title
            ?? (agent == "openai-api" ? "OpenAI" : agent == OpenCodeGoProvider.id ? "OpenCode Go" : agent)
    }

    func hasOwnKey(_ id: String) -> Bool {
        switch id {
        case OpenCodeGoProvider.id: hasGoKey
        case "openai-api": hasOpenAIAPIKey
        default: DirectAPI(rawValue: id).map { storedDirectKeys.contains(id) || usesEnvironmentKey($0) } ?? false
        }
    }

    static func ownKeyModels(_ id: String) -> [String] {
        id == OpenCodeGoProvider.id ? OpenCodeGoProvider.visionModels : id == "openai-api" ? openAIAPIModels : DirectAPI(rawValue: id)?.models ?? ["default"]
    }

    /// The model an agent starts with when it is picked by hand.
    func firstModel(of item: SubscriptionProviderItem) -> String {
        let models = modelsForProvider(item)
        return models.contains(item.defaultModel) ? item.defaultModel : models.first ?? item.defaultModel
    }

    /// Signed in, or with a key that is there.
    var readyAgents: [(id: String, title: String, model: String)] {
        Self.allSubscriptionProviders.filter { providerHealth(for: $0.id)?.available == true }.map { ($0.id, $0.title, firstModel(of: $0)) }
            + OwnKey.kinds.filter { hasOwnKey($0.0) }.map { ($0.0, Self.title(of: $0.0), Self.ownKeyModels($0.0).first ?? "default") }
    }

    /// Chosen by hand. A company that is new here is named first.
    func pickAgent(id: String, model: String) {
        guard companies.asks(about: id) else { return selectProvider(id: id, model: model) }
        Task {
            guard await SmallWindow.ask("Use \(Self.title(of: id))?", CompanyRule.company(of: id).line, buttons: ["Use it", "Cancel"]) == 0 else { return }
            agree(to: id)
            selectProvider(id: id, model: model)
        }
    }

    /// The agent can also be picked by signing in, or because the last one is gone. Then the first request asks, and waits.
    func waitsForCompany(_ text: String, voiceMs: Double?, fromVoice: Bool) -> Bool {
        guard web.practice == nil, companies.asks(about: selectedProviderID) else { return false }
        if isExpanded { collapseComposer() }
        composerText = ""
        if !islandIsBusy { state = isListening ? .listening(partialTranscript: "") : .idle }
        if heldRequest?.agent == selectedProviderID {
            switch ConfirmationIntentClassifier.classify(text) {
            // Anyone in the room can say "yes". Like showing the screen, this takes a click or a typed one.
            case .approve:
                if !fromVoice { answerCompany(true) }
                return true
            case .ambiguous: return true
            case .deny:
                answerCompany(false)
                return true
            case .newInstruction: break
            }
        }
        // One is waiting for the answer already. This one comes after it.
        if let held = heldRequest {
            if hasRoom(for: text) { upNext.append(text) }
            heldRequest = HeldRequest(agent: selectedProviderID, text: held.text, voiceMs: held.voiceMs, fromVoice: held.fromVoice)
            return true
        }
        heldRequest = HeldRequest(agent: selectedProviderID, text: text, voiceMs: voiceMs, fromVoice: fromVoice)
        return true
    }

    func answerCompany(_ yes: Bool) {
        guard let held = heldRequest else { return }
        heldRequest = nil
        guard yes else {
            if !upNext.isEmpty, !working { keepForLater("Still to do") }
            return
        }
        agree(to: held.agent)
        // If another agent was picked meanwhile, this asks about that one.
        send(held.text, voiceMs: nil, fromVoice: held.fromVoice)
    }
}

extension WebPages.Choice {
    /// The company that reads pages for the quick model, when that isn't simply the agent's. Cerebras has a line of its own.
    var goesTo: String? {
        let agent: String? = switch self {
        case .claudeCode, .claudeAPI: "anthropic-api"
        case .chatGPT, .openAI: "openai-api"
        case .gemini: "gemini-api"
        case .openRouter: "openrouter-api"
        case .openCodeGo: OpenCodeGoProvider.id
        case .automatic, .cerebras, .off: nil
        }
        return agent.map { CompanyRule.company(of: $0).name }
    }
}
