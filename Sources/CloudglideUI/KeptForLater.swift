import AppKit
import CloudglideCore
import Foundation
import SkybreakPage
import SwiftUI

/// What is still to do after the owner used the Mac themselves, or after something didn't finish. It waits below the island until
/// they decide. Only what was paused for their own hand goes on by itself, once they have left the Mac alone for a moment.
struct KeptForLater: Equatable {
    var title: String
    /// Each one by itself, in order.
    var jobs: [Conversation.OpenJob]
    var goesOnAlone = false
    /// Not before that, when the model or the screen couldn't be reached.
    var notBefore = Date.distantPast
    /// Nobody answered for a while. Out of sight, and "go on" still finds it.
    var isTucked = false

    /// "Paused: Check the calendar, and 1 more"
    var line: String {
        guard let first = jobs.first?.request else { return title }
        return title + ": " + (first.count > 70 ? first.prefix(70).trimmingCharacters(in: .whitespaces) + "…" : first) + (jobs.count > 1 ? ", and \(jobs.count - 1) more" : "")
    }

    /// How long nobody touches the mouse or the keys before it goes on.
    static let quiet = 10.0
    static let shows: Duration = .seconds(30 * 60), lasts: Duration = .seconds(24 * 3_600)

    /// Before the next try by itself. Nil: it needs the owner, for example to sign in.
    static func pause(after trouble: ModelTrouble, tries: Int) -> TimeInterval? {
        if trouble.passes { return tries < 40 ? [30, 60, 120, 300][min(tries, 3)] : nil }
        // Used up for now. It comes back by itself, after some hours.
        if trouble == .limit { return tries < 48 ? 1_800 : nil }
        return trouble == .other && tries < 3 ? 60 : nil
    }
}

extension CloudglideViewModel {
    /// The owner clicked, typed or moved the pointer somewhere else.
    /// Page steps use neither the pointer nor the keys, and neither does finding out what to do. So only work on the screen stops for it.
    package func ownerUsedTheMac() {
        guard readingPage != generation, localExecutionActive || activeEngineTurnGeneration != nil else { return }
        let isRunning = turn != nil
        cancelExecutionKeepMic()
        if isRunning { keepForLater("Paused", goesOnAlone: true) }
    }

    /// After the running request has ended: what is left of it, and everything that waited behind it.
    func keepForLater(_ title: String, goesOnAlone: Bool = false, after pause: TimeInterval = 0) {
        dropWaiting()
        let more = conversation.goOn(from: conversationID)
        guard !more.isEmpty else { return }
        var kept = KeptForLater(title: title, jobs: more, goesOnAlone: goesOnAlone, notBefore: Date().addingTimeInterval(pause))
        // Something older is still open. Neither may be lost.
        if let older = keptForLater {
            kept.jobs = older.jobs + more
            kept.goesOnAlone = older.goesOnAlone && goesOnAlone
        }
        keptForLater = kept
        forgetsKept?.cancel()
        forgetsKept = Task { [weak self] in
            let start = ContinuousClock.now
            while ContinuousClock.now < start + KeptForLater.lasts {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, let kept = keptForLater else { return }
                if kept.goesOnAlone, mayGoOnAlone(kept) { return goOnWithKept() }
                if !kept.goesOnAlone, !kept.isTucked, ContinuousClock.now > start + KeptForLater.shows { keptForLater?.isTucked = true }
            }
            self?.keptForLater = nil
        }
    }

    /// Nobody uses the Mac, nobody is talking, and nothing else runs or waits for an answer.
    private func mayGoOnAlone(_ kept: KeptForLater) -> Bool {
        Date() >= kept.notBefore && !working && !moreIsComing && !isExpanded && !needsConsent && heldRequest == nil && island.answer == nil
            && !isOverLimit && !ownerAway() && handsOffFor() >= KeptForLater.quiet
    }

    /// Since the last time the owner touched the mouse, the trackpad or a key.
    static func sinceLastTouch() -> Double {
        let kinds: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel, .keyDown]
        return kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }

    /// What "go on" means now: what waits below the island, or what was stopped last. The first of it, and the rest is back in the line.
    func takeOpen() -> (request: String, said: String)? {
        let jobs = keptForLater?.jobs ?? conversation.goOn()
        dropKept()
        guard let first = jobs.first else { return nil }
        for job in jobs { saidFor[job.asked] = job.said }
        upNext = jobs.dropFirst().map(\.asked) + upNext
        return (first.asked, first.said)
    }

    func dropKept() {
        forgetsKept?.cancel()
        forgetsKept = nil
        if keptForLater != nil { keptForLater = nil }
    }

    package func goOnWithKept() {
        guard keptForLater != nil, !working, let open = takeOpen() else { return }
        send(open.request)
    }

    /// The steps of the running request. The last one may have been cut off, and the model has to look.
    var stepsSoFar: [String] {
        guard case .acting = state, let last = island.steps.last else { return island.steps }
        return island.steps.dropLast() + [last + " (may not be finished)"]
    }
}

/// Keeps the Mac and its screen on while something runs. With the screen locked nothing can be seen or clicked.
@MainActor final class StaysAwake {
    private var hold: (any NSObjectProtocol)?

    func set(_ on: Bool) {
        if on, hold == nil {
            hold = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Skybreak is doing a task")
        } else if !on, let held = hold {
            ProcessInfo.processInfo.endActivity(held)
            hold = nil
        }
    }
}

/// Stays until it is answered, unlike `IslandNote`, whose look it has.
struct KeptNote: View {
    let kept: KeptForLater
    let goOn: () -> Void
    let drop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: kept.line).lineLimit(2).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            Button(action: goOn) { Text("Go on").fontWeight(.medium).foregroundStyle(IslandLook.blue).fixedSize().padding(.vertical, 4).contentShape(Rectangle()) }
            Button(action: drop) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                .accessibilityLabel("Forget it").help("Forget it")
        }
        .buttonStyle(IslandControlStyle())
        .font(.system(size: 12.5)).foregroundStyle(Color.white.opacity(0.8))
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 5)
        .background { IslandSurface(radius: 15, awake: true).shadow(color: .black.opacity(0.18), radius: 6, y: 2) }
        .frame(maxWidth: 400)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .transition(.opacity)
    }
}
