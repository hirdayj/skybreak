import AppKit
import CloudglideMacOS
import CloudglideProviders
import SwiftUI

/// How to get an agent that isn't on this Mac yet. The commands are the makers' own, and only the owner runs them.
enum AgentInstall {
    static let commands: [String: String] = [
        "claude-subscription": "curl -fsSL https://claude.ai/install.sh | bash",
        "codex-subscription": "curl -fsSL https://chatgpt.com/codex/install.sh | sh",
        "acp-opencode": "curl -fsSL https://opencode.ai/v2/install | bash",
        "acp-antigravity": "curl -fsSL https://antigravity.google/cli/install.sh | bash",
        "acp-cursor": "curl https://cursor.com/install -fsS | bash",
        "acp-devin": "curl -fsSL https://cli.devin.ai/install.sh | bash"
    ]
    /// What it needs besides the program, where the maker says so.
    static let needs: [String: String] = ["claude-subscription": "Needs a paid Claude plan."]

    @MainActor static func openTerminal(with command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Copy, paste, sign in. It sees by itself when the program is there.
struct InstallSteps: View {
    @ObservedObject var vm: CloudglideViewModel
    let agent: CloudglideViewModel.SubscriptionProviderItem
    @State private var opened = false
    @State private var found = false
    /// The pictures show it as if it weren't there.
    static var finds: @Sendable (String) -> Bool = { CancellableProcess.findExecutable($0) != nil }

    var body: some View {
        let command = AgentInstall.commands[agent.id] ?? "", ready = vm.providerHealth(for: agent.id)?.available == true
        VStack(alignment: .leading, spacing: 0) {
            Line(mark: found || opened ? .done : .number(1), title: "Copy this and open Terminal") {
                Button("Copy and open") {
                    AgentInstall.openTerminal(with: command)
                    opened = true
                    if vm.showingWelcome { vm.onSetupBeside?(true) }
                }
                .windowButton(opened || found ? .plain : .strong)
            }
            Text(verbatim: command).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(Ink.side))
                .padding(.leading, 30).padding(.bottom, 10)
            Line(mark: found ? .done : .number(2), title: "Paste it and press Return", detail: found ? nil : "About a minute. It ticks by itself.") {
                if !found { Key("\u{2318}V"); Key("\u{21A9}") }
            }
            Line(mark: ready ? .done : .number(3), title: "Sign in to \(agent.title)",
                 detail: vm.signingIn == agent.id ? "Finish in your browser" : AgentInstall.needs[agent.id]) {
                if vm.signingIn == agent.id { Button("Cancel", action: vm.cancelLogin).windowButton() }
                else if !ready, found { Button("Sign in") { vm.launchSubscriptionLogin(for: agent.id) }.windowButton(.strong) }
            }
        }
        .onChange(of: ready) { _, now in
            // Signed in from here, so this is the one that is wanted.
            guard now, vm.signingIn == nil else { return }
            vm.installing = nil
            vm.selectProvider(id: agent.id, model: vm.providerHealth(for: agent.id)?.capabilities.defaultModel ?? agent.defaultModel)
            if vm.showingWelcome { vm.agentWasPicked() }
        }
        .task {
            while !Task.isCancelled, !found {
                let name = agent.cliName, finds = Self.finds
                found = await Task.detached { finds(name) }.value
                if found { await vm.refreshDiagnostics() } else { try? await Task.sleep(for: .seconds(2)) }
            }
        }
    }
}
