import AppKit
import CloudglideCore
import SkybreakPage

/// What went wrong between two states of the island, each shown once and then fixed. See docs/audit-0.2.0.md.
@MainActor public enum AuditChecks {
    private static func expect(_ fine: Bool, _ what: String) throws { if !fine { throw IslandChecks.Wrong(what: what) } }

    /// The key was let go and the words are still being worked out.
    public static func wordsStay(_ vm: CloudglideViewModel) throws {
        defer { vm.stopOrPause() }
        vm.isListening = true
        vm.partialTranscript = "Reply to"
        try expect(vm.shownWords == "Reply to", "the words being said don't show")
        vm.hearing.keyUp = true
        vm.isListening = false
        vm.state = .thinking(label: "Understanding")
        try expect(vm.shownWords == "Reply to" && !vm.islandIsBusy && IslandShape(vm).kind == .listening, "the words are gone while they are being worked out")
        vm.hearing.keyUp = false
        vm.partialTranscript = ""
    }

    /// "Set up" is worth a line, not a card over what the owner is saying.
    public static func linesCoverNothing(_ vm: CloudglideViewModel) throws {
        defer { vm.dismissToast(); vm.stopOrPause() }
        vm.showAmbientToast("This voice model doesn't know Dutch.", opens: .voice)
        try expect(IslandShape(vm).kind == .missing, "nothing happens, and it is no card")
        vm.isListening = true
        vm.partialTranscript = "Open the"
        try expect(IslandShape(vm).kind == .listening, "it covers the listening: \(IslandShape(vm).kind)")
    }

    private static func inPlace(_ island: FloatingIslandWindowController, _ home: NSPoint) -> Bool {
        abs(island.panel.frame.minX - home.x) < 2 && abs(island.panel.frame.minY - home.y) < 2
    }

    /// A screen is unplugged, or gets another size.
    public static func screensChange(_ vm: CloudglideViewModel) async throws {
        let before = vm.islandPosition, island = FloatingIslandWindowController(vm: vm)
        defer { island.hide(); vm.setIslandPosition(before) }
        vm.setIslandPosition(.topCenter)
        island.show()
        try await Task.sleep(for: .milliseconds(400))
        let home = island.panel.frame.origin, room = vm.islandRoom
        // What macOS leaves behind: the window somewhere, and all that was worked out for the old screen.
        island.panel.setFrameOrigin(NSPoint(x: home.x + 90, y: home.y - 160))
        vm.islandOpensDown = false
        vm.islandRoom = CGSize(width: 100, height: 100)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await Task.sleep(for: .milliseconds(800))
        try expect(inPlace(island, home), "it stays at \(island.panel.frame.origin), not \(home)")
        try expect(vm.islandOpensDown && vm.islandRoom == room, "it opens as on the old screen")
        try expect(abs(island.backdropDistance.width) < 1 && abs(island.backdropDistance.height) < 1, "the particles stayed behind")
    }

    /// Esc in the middle of a drag.
    public static func dragTakenBack(_ vm: CloudglideViewModel) async throws {
        let before = vm.islandPosition, island = FloatingIslandWindowController(vm: vm)
        defer { island.hide(); vm.setIslandPosition(before) }
        vm.setIslandPosition(.topCenter)
        island.show()
        try await Task.sleep(for: .milliseconds(400))
        let home = island.panel.frame.origin
        island.panel.onNativeDragBegan?()
        island.panel.onNativeDragMoved?(home, .zero, NSPoint(x: 0, y: -2_000))
        try expect(!vm.islandOpensDown, "the drag went nowhere")
        island.panel.setFrameOrigin(home)
        island.panel.onNativeDragEnded?()
        try expect(vm.islandOpensDown, "it is at the top again and opens upwards, out of the screen")
    }

    /// A second request comes while it still asks about the company.
    public static func companyKeepsBoth(_ vm: CloudglideViewModel) async throws {
        let place = "agreedCompanies", before = UserDefaults.standard.data(forKey: place)
        defer { UserDefaults.standard.set(before, forKey: place) }
        UserDefaults.standard.set(try JSONEncoder().encode(CompanyRule(agreed: ["Google"])), forKey: place)
        vm.selectedProviderID = "claude-subscription"
        vm.composerText = "Open the invoice"
        vm.submitComposerText()
        vm.composerText = "Pick a nice mug for the kitchen"
        vm.submitComposerText()
        try expect(vm.heldRequest?.text == "Open the invoice" && vm.upNext == ["Pick a nice mug for the kitchen"], "one is gone: \(vm.heldRequest?.text ?? "nothing"), then \(vm.upNext)")
        // A spoken no does what the button does.
        try expect(vm.waitsForCompany("No", voiceMs: nil, fromVoice: true) && vm.heldRequest == nil, "a no is no yes")
        try expect(vm.keptForLater?.jobs.map(\.request) == ["Pick a nice mug for the kitchen"], "what waited is gone")
        vm.dropKept()
    }
}
