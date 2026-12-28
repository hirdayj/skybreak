import CloudglideProviders
import SkybreakPage
import SwiftUI

/// The setup walks through these one at a time. The raw values are saved, so that it goes on there after a restart.
/// `listen` asks how it should listen, and `listening` shows what that means. `ask` is about "Bypass permissions".
public enum SetupPage: String, Sendable {
    case hello, voice, screen, agent, quick, chrome, listen, listening, ask, tryIt, done

    /// Each step is one stroke of the logo.
    var strokes: Int {
        switch self {
        case .hello: 0
        case .voice: 1
        case .screen: 2
        case .agent, .quick: 3
        case .chrome: 4
        case .listen, .listening, .ask: 5
        case .tryIt, .done: 6
        }
    }

    /// How far the sun is up: 0 is night, 1 is day.
    var dawn: Double { self == .hello ? 0.46 : 0.03 + 0.115 * Double(self == .done ? 7 : strokes) }

    /// A click on the logo goes back.
    var before: SetupPage {
        switch self {
        case .hello, .voice: .hello
        case .screen: .voice
        case .agent: .screen
        case .quick, .chrome: .agent
        case .listen: .chrome
        case .listening: .listen
        case .ask: .listening
        case .tryIt: .ask
        case .done: .tryIt
        }
    }
}

extension CloudglideViewModel {
    private static let savedPage = "setupPage"
    /// Instead of an agent in `installing`: the page for a key.
    static let ownKeyPage = "own-key"

    var hearsYou: Bool { permissions.microphone == "authorized" }
    var seesTheScreen: Bool { permissions.screenRecording && permissions.accessibility }

    /// The next one. What is on already is passed over, a choice never is.
    func setupPage(after page: SetupPage) -> SetupPage {
        switch page {
        case .hello: return .voice
        case .voice: return seesTheScreen ? .agent : .screen
        case .screen: return .agent
        case .agent where agentIsReady && web.choice != .off && web.quickModel() == nil: return .quick
        case .agent, .quick: return web.connected.isEmpty ? .chrome : .listen
        case .chrome: return .listen
        case .listen: return .listening
        case .listening: return .ask
        case .ask: return .tryIt
        case .tryIt, .done: return .done
        }
    }

    func setupGoes(to page: SetupPage) {
        loginMessage = nil
        installing = nil
        connecting.stop()
        onSetupBeside?(false)
        setupPage = page
        UserDefaults.standard.set(page.rawValue, forKey: Self.savedPage)
        // "Say Sky" has to be true there.
        if page == .tryIt { restFromStart() }
    }

    func setupGoesOn() { setupGoes(to: setupPage(after: setupPage)) }

    /// macOS wants a restart after Screen Recording. The setup is then still where it was.
    var setupStart: SetupPage {
        guard !hasCompletedOnboarding, let saved = UserDefaults.standard.string(forKey: Self.savedPage).flatMap(SetupPage.init) else { return .hello }
        switch saved {
        case .done: return .tryIt
        case .screen where seesTheScreen, .chrome where !web.connected.isEmpty: return setupPage(after: saved)
        default: return saved
        }
    }

    func forgetSetupPage() { UserDefaults.standard.removeObject(forKey: Self.savedPage) }

    /// Like everywhere else, bypassing lasts until Skybreak quits.
    func setupAsks(first: Bool) {
        setActsWithoutAsking(!first)
        setupGoesOn()
    }

    // MARK: The agents

    /// The lines on the agent page: Claude and ChatGPT, the picked one, and who is signed in already. At most four. The rest is in the list below them.
    var setupAgents: [SubscriptionProviderItem] {
        let first = ["claude-subscription", "codex-subscription"], busy = [signingIn, agentIsReady ? selectedProviderID : nil].compactMap { $0 }
        let ready = subscriptionProviders.map(\.id).filter { providerHealth(for: $0)?.available == true }
        var ids: [String] = []
        for id in first + busy + ready where !ids.contains(id) && ids.count < 4 { ids.append(id) }
        return ids.compactMap { id in subscriptionProviders.first { $0.id == id } }
    }

    // MARK: The voice

    /// The one that is coming, or the one that is there.
    var setupVoice: LocalVoiceModelOption { downloadingVoiceModelID.map(LocalVoiceModelOption.option(id:)) ?? activeVoiceModel }
    /// Those that know the language, the one to take first.
    var setupVoices: [LocalVoiceModelOption] {
        let best = LocalVoiceModelOption.suited(to: spokenLanguages)
        return [best] + voiceModels.filter { model in model != best && spokenLanguages.allSatisfy(model.supportedLanguages.contains) }
    }

    func setupSpeaks(_ language: String) {
        spokenLanguages = [language]
        if !setupVoice.supportedLanguages.contains(language) { setupPicks(.suited(to: [language])) }
    }

    func setupPicks(_ model: LocalVoiceModelOption) {
        guard model != setupVoice else { return }
        cancelVoiceModelDownload()
        isVoiceModelInstalled(model) ? selectVoiceModel(model) : downloadVoiceModel(model)
    }
}

/// The logo puts itself together, one stroke after the other.
struct ArrivingMark: View {
    @State private var here = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            ForEach(SkyMark.strokes.indices, id: \.self) { index in
                let from: CGFloat = index < 3 ? -46 : 46
                SkyStroke(index: index).fill(.white)
                    .offset(x: here ? 0 : from * 0.866, y: here ? 0 : -from * 0.5)
                    .opacity(here ? 1 : 0)
                    .animation(reduced ? nil : .smooth(duration: 0.55).delay(0.12 + Double(index) * 0.06), value: here)
            }
        }
        .onAppear { here = true }
        .accessibilityHidden(true)
    }
}
