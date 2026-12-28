import Foundation

/// The top line of the menu: how things are, and what is missing.
public struct MenuStatus: Equatable {
    public enum Opens: Equatable { case setup, settings(CloudglideTab) }
    public let title: String
    public let detail: String
    /// Where a click on it goes.
    public let opens: Opens
    /// The line that puts right what is missing.
    public let fix: String?

    @MainActor public init(_ vm: CloudglideViewModel) {
        let browsers = vm.web.connected
        let missing: (String, Opens)? =
            !vm.allCorePermissionsGranted ? ("It needs access to your Mac", .settings(.access))
            : vm.hasCheckedDiagnostics && !vm.agentIsReady ? ("No agent is signed in", .settings(.models))
            : !vm.isVoiceModelInstalled(vm.activeVoiceModel) ? (vm.modelDownloadProgress == nil ? "The voice model is missing" : "Getting the voice model", .settings(.voice))
            : nil
        title = switch vm.state {
        case .acting(let words), .thinking(let words): words
        case .awaitingConfirmation: "Waiting for your yes"
        case .verifying: "Checking"
        default: missing != nil ? "Not ready yet" : vm.isListening ? "Listening" : vm.asleep ? "Say \u{201C}\(vm.wakeWord.name)\u{201D}" : "Microphone off"
        }
        detail = missing?.0 ?? vm.activeAgentDisplayName + (browsers.isEmpty ? ", no browser connected" : " in " + browsers.joined(separator: " and "))
        fix = switch missing?.1 {
        case .settings(.access): "Give it access"
        case .settings(.models): "Sign in an agent"
        case .settings(.voice) where vm.modelDownloadProgress == nil: "Get the voice"
        default: nil
        }
        opens = !vm.hasCompletedOnboarding ? .setup : missing?.1 ?? .settings(browsers.isEmpty ? .web : .models)
    }
}

extension AppUpdates {
    /// When a new version waits.
    public var readyLine: String? { if case .ready = stage { "An update is ready" } else { nil } }

    /// What is new, and whether to restart now. It also goes in by itself when nobody uses the Mac.
    public func showReady() {
        guard let readyLine else { return }
        Task { if await SmallWindow.ask(readyLine, "Your settings stay.", notes: notes, buttons: ["Restart now", "Later"]) == 0 { restart() } }
    }
}
