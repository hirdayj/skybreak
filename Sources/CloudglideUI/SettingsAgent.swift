import CloudglideCore
import CloudglideProviders
import SkybreakPage
import SwiftUI

/// Settings, Agent: who does the work, with which model, and how much of it in a day.
struct AgentPage: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject var web: WebPages
    @ObservedObject var room: SettingsRoom
    /// Nil until it is clicked. Until then it is open when there is no agent that works.
    @State private var adds: Bool?
    @State private var addsKey = false

    private typealias Item = CloudglideViewModel.SubscriptionProviderItem

    var body: some View {
        let mine = vm.subscriptionProviders.filter { isMine($0) }, others = vm.subscriptionProviders.filter { !isMine($0) }
        Text("Sees your requests, page text and screenshots.").foregroundStyle(Ink.quiet).padding(.top, -6).padding(.bottom, 8)
        ForEach(mine, content: subscription)
        ForEach(OwnKey.kinds.filter { vm.hasOwnKey($0.0) }, id: \.0) { key($0.0, $0.1) }
        Fold("Add agent", open: Binding(get: { adds ?? (vm.hasCheckedDiagnostics && !vm.agentIsReady) }, set: { adds = $0 })) {
            ForEach(others) { item in
                let health = vm.providerHealth(for: item.id)
                Line(title: item.title, detail: "Goes to " + company(item.id)) {
                    if let button = AgentWords.button(health) { small(button) { vm.launchSubscriptionLogin(for: item.id) } } else { quiet(AgentWords.status(health)) }
                }
            }
            Line(title: "Your own key") { small(addsKey ? "Close" : "Add") { addsKey.toggle() } }
            if addsKey { OwnKey(vm: vm).padding(.vertical, 6) }
            Line(title: "Agents on this Mac") { small("Look again") { Task { await vm.refreshDiagnostics() } } }
        }
        if !addsKey, let said = vm.loginMessage {
            Text(OnboardingEvaluator.sanitizeCredentialFreeStatus(said)).font(.system(size: 12.5)).foregroundStyle(Ink.quiet).fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
        }
        Parting()
        models
    }

    /// The picked one, those that work, and one that is being set up right now.
    private func isMine(_ item: Item) -> Bool {
        vm.selectedProviderID == item.id || vm.providerHealth(for: item.id)?.available == true || vm.signingIn == item.id || vm.installing == item.id
    }

    private func company(_ id: String) -> String {
        let company = CompanyRule.company(of: id)
        return company.name + (company.passesOn ? " and the model's maker" : "")
    }

    // MARK: The agents

    @ViewBuilder private func subscription(_ item: Item) -> some View {
        let health = vm.providerHealth(for: item.id), on = vm.selectedProviderID == item.id, ready = health?.available == true
        let connecting = vm.signingIn == item.id, status = AgentWords.status(health)
        agent(on, item.title, detail: connecting ? "Finish in your browser" : ready || status == "Looking" ? nil : status, missing: on && vm.hasCheckedDiagnostics && !ready,
              pick: ready && !on ? { vm.pickAgent(id: item.id, model: vm.firstModel(of: item)) } : nil) {
            if connecting { small("Cancel", vm.cancelLogin) }
            else if vm.installing == item.id { small("Close") { vm.installing = nil } }
            else if !ready, let button = AgentWords.button(health) { Button(button) { vm.launchSubscriptionLogin(for: item.id) }.windowButton(on ? .strong : .small) }
            else {
                if on, ready { Button(item.id == "acp-opencode" ? "Add account" : "Switch account") { vm.launchSubscriptionLogin(for: item.id) }.windowButton(.link) }
                quiet(company(item.id))
            }
        }
        if vm.installing == item.id { InstallSteps(vm: vm, agent: item).padding(.leading, 26).padding(.bottom, 8) }
    }

    private func key(_ id: String, _ title: String) -> some View {
        let on = vm.selectedProviderID == id, api = DirectAPI(rawValue: id), fromMac = api.map(vm.usesEnvironmentKey) ?? false, company = company(id)
        return agent(on, title, detail: nil, missing: false, pick: on ? nil : { vm.pickAgent(id: id, model: CloudglideViewModel.ownKeyModels(id).first ?? "default") }) {
            if !fromMac {
                Button("Remove") {
                    if let api { vm.removeDirectKey(api) } else if id == OpenCodeGoProvider.id { vm.removeGoKey() } else { vm.removeOpenAIAPIKey() }
                }
                .windowButton(.link)
                .accessibilityLabel("Remove the \(title) key")
            }
            quiet(company == title ? "Your key" : "Your key, \(company)")
        }
    }

    private func agent<Right: View>(_ on: Bool, _ title: String, detail: String?, missing: Bool, pick: (@MainActor () -> Void)?, @ViewBuilder _ right: () -> Right) -> some View {
        HStack(spacing: 12) {
            Button { pick?() } label: {
                HStack(spacing: 12) {
                    Group { if missing { StepMark(kind: .wrong) } else { PickDot(on: on) } }.frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).fontWeight(.medium)
                        if let detail { Text(detail).font(.system(size: 12.5)).foregroundStyle(Ink.quiet) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).allowsHitTesting(pick != nil)
            .accessibilityAddTraits(on ? .isSelected : [])
            HStack(spacing: 12) { right() }.fixedSize()
        }
        .frame(minHeight: detail == nil ? 40 : 48)
    }

    // MARK: The models

    @ViewBuilder private var models: some View {
        let id = vm.selectedProviderID, item = vm.subscriptionProviders.first { $0.id == id }
        let choices = item.map { vm.modelsForProvider($0) } ?? CloudglideViewModel.ownKeyModels(id)
        if vm.agentIsReady, choices.count > 1 {
            Line(title: "Model") { Pick(name: "Model", options: choices.map { ($0, Self.short($0)) }, picked: vm.selectedModel) { vm.selectProvider(id: id, model: $0) } }
        }
        Line(title: "Fast model", detail: fastDetail, warns: web.failedSafety != nil && web.choice != .off) {
            Pick(name: "Fast model", options: fastChoices.map { ($0, $0.title) }, picked: web.choice) { web.choice = $0 }
        }
        if web.choice == .claudeAPI, !vm.storedDirectKeys.contains(DirectAPI.anthropic.rawValue) { ClaudeKey(vm: vm).padding(.bottom, 8) }
        if web.choice == .cerebras || web.hasCerebrasKey {
            Line(title: "Cerebras key") { if web.hasCerebrasKey { small("Remove", web.removeCerebrasKey) } }
            if !web.hasCerebrasKey { CerebrasKey(web: web).padding(.bottom, 8) }
        }
        if let use = room.use {
            Line(title: "Daily limit", detail: use.line) { Pick(name: "Daily limit", options: use.limits.map { ($0, $0) }, picked: use.limit) { room.setLimit?($0) } }
        }
    }

    private var fastDetail: String {
        if web.choice == .off { return "Web pages are slower without one" }
        if let failed = web.failedSafety { return web.choice == .automatic ? "\(failed) failed the safety test, so it isn't used" : "\(failed) failed the safety test" }
        guard let name = web.quickModel()?.name else { return "Your agent has none, so web pages are slower" }
        return (web.choice == .cerebras ? "Cerebras" : web.choice.goesTo).map { "\(name). Page text goes to \($0)." } ?? "\(name), for small steps"
    }

    /// The ones that would work now, and the two anyone can add a key for.
    private var fastChoices: [WebPages.Choice] {
        WebPages.Choice.allCases.filter { choice in
            if choice == web.choice { return true }
            return switch choice {
            case .automatic, .off, .cerebras, .claudeAPI: true
            case .claudeCode: vm.providerHealth(for: "claude-subscription")?.available == true
            case .chatGPT: vm.providerHealth(for: "codex-subscription")?.available == true
            case .openAI: vm.hasOpenAIAPIKey
            case .gemini: vm.hasOwnKey(DirectAPI.gemini.rawValue)
            case .openRouter: vm.hasOwnKey(DirectAPI.openRouter.rawValue)
            case .openCodeGo: vm.hasGoKey
            }
        }
    }

    private static func short(_ model: String) -> String { model.hasPrefix("opencode/") ? String(model.dropFirst(9)) : model }
    private func small(_ title: String, _ action: @escaping @MainActor () -> Void) -> some View { Button(title, action: action).windowButton(.small) }
    private func quiet(_ text: String) -> some View { Text(text).foregroundStyle(Ink.quiet) }
}
