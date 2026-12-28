import AppKit
import Combine
import CloudglideCore
import SkybreakPage

/// What VoiceOver says by itself: a question, an answer, that it is done, and every line that comes and goes beside the island.
/// Without VoiceOver nothing is ever said out loud.
@MainActor public final class Announcements {
    private var watching: Set<AnyCancellable> = []
    private var last: (words: String, at: Date)?
    /// Swapped by the tests.
    var speak: @MainActor (String, _ urgent: Bool) -> Void = { Announcements.tellVoiceOver($0, urgent: $1) }

    public init(vm: CloudglideViewModel) {
        vm.$pendingConfirmation.compactMap { $0 }.removeDuplicates { $0.id == $1.id }
            .sink { [weak self] in self?.say(Self.question($0), urgent: true) }.store(in: &watching)
        vm.$heldRequest.compactMap { $0 }
            .sink { [weak self] in self?.say("Use \(CloudglideViewModel.title(of: $0.agent))? " + CompanyRule.company(of: $0.agent).line + " Waiting for your answer.", urgent: true) }.store(in: &watching)
        vm.$needsConsent.removeDuplicates().filter { $0 }
            .sink { [weak self, weak vm] _ in self?.say("Show your screen to \(vm?.activeAgentDisplayName ?? "your agent")? Waiting for your answer.", urgent: true) }.store(in: &watching)
        vm.answers.sink { [weak self] in self?.say(Self.answer($0), urgent: true) }.store(in: &watching)
        vm.$showsDone.removeDuplicates().filter { $0 }
            .sink { [weak self, weak vm] _ in self?.say(["Done", vm?.recentActivityLabel].compactMap { $0 }.joined(separator: ". "), urgent: false) }.store(in: &watching)
        // What went wrong is said here too, and so is everything else that would be gone before it is found.
        vm.$keptForLater.compactMap { $0?.line }.removeDuplicates().sink { [weak self] in self?.say($0 + ". Waiting for you.", urgent: false) }.store(in: &watching)
        vm.$ambientToast.compactMap { $0 }.sink { [weak self] in self?.say($0, urgent: false) }.store(in: &watching)
    }

    private func say(_ words: String, urgent: Bool) {
        let now = Date()
        if let last, last.words == words, now.timeIntervalSince(last.at) < 1.5 { return }
        last = (words, now)
        speak(words, urgent)
    }

    /// Never the words "yes" or "no": without headphones the microphone hears VoiceOver as well.
    static func question(_ request: PendingConfirmation) -> String {
        let words = IslandAsking.words(request)
        return [words.title, words.risk, words.place + ".", "Waiting for your answer."].compactMap { $0 }.joined(separator: " ")
    }

    static func answer(_ text: String) -> String {
        let words = AnswerText.short(text), most = 600
        guard words.count > most else { return words }
        return String(words.prefix(most)) + ". The rest is in the answer window."
    }

    private static func tellVoiceOver(_ words: String, urgent: Bool) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let app = NSApp else { return }
        let level: NSAccessibilityPriorityLevel = urgent ? .high : .medium
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [.announcement: words, .priority: level.rawValue])
    }
}
