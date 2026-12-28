import AppKit
import Combine
import CloudglideCore
import SkybreakPage
import SwiftUI

/// An answer that is too long for the island. It stays until the owner closes it, scrolls, and can be copied.
///
/// Like the island it is left out of the agent's pictures, so while the agent works its clicks go through this window.
@MainActor public final class LongAnswerWindow {
    private let vm: CloudglideViewModel
    private let panel: AnswerPanel
    private var watching: Set<AnyCancellable> = []
    private var shown = false

    static let width: CGFloat = 430
    private static let margin: CGFloat = 16, leastHeight: CGFloat = 120

    public var windowID: CGWindowID { panel.pictureID }
    var window: NSPanel { panel }

    public init(vm: CloudglideViewModel) {
        self.vm = vm
        panel = AnswerPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.leastHeight), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Answer"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.appearance = NSAppearance(named: .darkAqua)
        vm.island.longIsInFront = { [weak panel] in panel?.isKeyWindow == true }
        vm.island.$long.sink { [weak self] in self?.show($0) }.store(in: &watching)
        vm.$state.sink { [weak panel] state in
            guard let panel else { return }
            let working = switch state {
            case .thinking, .acting, .verifying, .awaitingConfirmation: true
            default: false
            }
            panel.ignoresMouseEvents = working
            // What the agent types must never land here.
            if working, panel.isKeyWindow {
                panel.orderOut(nil)
                panel.orderFrontRegardless()
            }
        }
        .store(in: &watching)
    }

    private func show(_ text: String?) {
        guard let text else {
            shown = false
            panel.orderOut(nil)
            return
        }
        let blocks = AnswerText.blocks(text)
        let host = NSHostingView(rootView: LongAnswer(blocks: blocks, copy: { Self.copy(text) }, close: { [weak vm] in vm?.island.closeLong() }))
        host.sizingOptions = []
        panel.contentView = host
        let screen = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // As high as the words are, up to two thirds of the screen. From there on it scrolls.
        let words = NSHostingView(rootView: AnswerBlocks(blocks: blocks).frame(width: Self.width - 2 * LongAnswer.side)).fittingSize.height
        let height = min(max(Self.leastHeight, ceil(words) + LongAnswer.top + LongAnswer.bottom), (screen.height * 0.66).rounded())
        // Out of the way at the side. One that was moved stays where it was put.
        let top = shown ? panel.frame.maxY : screen.maxY - Self.margin, left = shown ? panel.frame.minX : screen.maxX - Self.width - Self.margin
        panel.setFrame(NSRect(x: left, y: max(screen.minY + Self.margin, top - height), width: Self.width, height: height), display: true)
        panel.invalidateShadow()
        shown = true
        panel.orderFrontRegardless()
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Takes the keys when it is clicked, for selecting and ⌘C, without bringing the whole app forward.
private final class AnswerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct LongAnswer: View {
    let blocks: [AnswerText.Block]
    let copy: @MainActor () -> Void
    let close: @MainActor () -> Void
    @State private var copied = false

    static let side: CGFloat = 20, top: CGFloat = 54, bottom: CGFloat = 20

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SkyMark().fill(IslandLook.soft).frame(width: 18, height: 18).accessibilityHidden(true)
                Spacer()
                IslandIcon(symbol: copied ? "checkmark" : "doc.on.doc", title: copied ? "Copied" : "Copy") {
                    copy()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                }
                IslandIcon(symbol: "xmark", title: "Close") { close() }
            }
            .padding(.leading, Self.side).padding(.trailing, 12)
            .frame(height: Self.top)
            ScrollView {
                AnswerBlocks(blocks: blocks)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Self.side).padding(.bottom, Self.bottom)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { IslandSurface(radius: 26, awake: true) }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .preferredColorScheme(.dark)
        .tint(.white)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answer")
    }
}

/// Headings, lists and sentences. The words come from a model, so a link shows where it goes and can't be clicked.
struct AnswerBlocks: View {
    let blocks: [AnswerText.Block]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { place, block in
                switch block {
                case .heading(let words):
                    Text(verbatim: words).font(.system(size: 14.5, weight: .semibold)).padding(.top, place == 0 ? 0 : 7).accessibilityAddTraits(.isHeader)
                case .text(let words):
                    Text(Self.styled(words))
                case .item(let mark, let words, let depth):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: mark).monospacedDigit().foregroundStyle(IslandLook.soft).frame(minWidth: 16, alignment: .trailing)
                        Text(Self.styled(words))
                    }
                    .padding(.leading, CGFloat(depth) * 16)
                    .accessibilityElement(children: .combine)
                case .code(let words):
                    Text(verbatim: words).font(.system(size: 12, design: .monospaced)).padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .font(.system(size: 13)).lineSpacing(2)
        .foregroundStyle(IslandLook.text)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    static func styled(_ words: String) -> AttributedString {
        let open = AnswerText.openLinks(words)
        guard var styled = try? AttributedString(markdown: open, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(open) }
        styled.link = nil
        return styled
    }
}
