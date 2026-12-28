import SwiftUI
import CloudglideCore
import CloudglideProviders
import SkybreakPage

/// Skybreak's colors on dark glass. See docs/design.md.
enum IslandLook {
    static let text = Color.white.opacity(0.92), soft = Color.white.opacity(0.64), guess = Color.white.opacity(0.46)
    static let blue = Color(red: 0.37, green: 0.62, blue: 0.90), orange = Color(red: 0.88, green: 0.58, blue: 0.35)
    static let green = Color(red: 0.37, green: 0.71, blue: 0.52), mic = Color(red: 1, green: 0.84, blue: 0.62)
    /// The S while it works, and everything that asks for a look for a moment.
    static let lit = Color(red: 0.56, green: 0.76, blue: 1)
    static let glass = Color(red: 0.067, green: 0.067, blue: 0.075)
    static let pearl = LinearGradient(colors: [.white, Color(red: 0.78, green: 0.92, blue: 1), Color(red: 0.87, green: 0.98, blue: 0.95), .white],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)

    static func height(_ text: String, width: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, most: Int) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let box = (text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let line = ceil(font.ascender - font.descender + font.leading)
        return min(ceil(box.height), line * CGFloat(most)) + 1
    }
}

/// A button with words. One pale one at most, the rest quiet.
struct IslandPill: View {
    let title: String
    var strong = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: strong ? .semibold : .medium))
                .foregroundStyle(strong ? Color(white: 0.07) : IslandLook.text)
                .fixedSize()
                .padding(.horizontal, 15)
                .frame(height: 30)
                .background { if strong { Capsule().fill(IslandLook.pearl) } else { Capsule().fill(.white.opacity(0.1)) } }
                .contentShape(Capsule())
        }
        .buttonStyle(IslandControlStyle())
    }
}

struct IslandIcon: View {
    let symbol: String
    let title: String
    var tint = Color.white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.085), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(IslandControlStyle())
        .accessibilityLabel(title)
        .help(title)
    }
}

/// Needs you: orange. Nothing else on the island is.
private struct OrangeDot: View {
    var body: some View { Circle().fill(IslandLook.orange).frame(width: 7, height: 7).accessibilityHidden(true) }
}

/// Words that light up blue for a moment where they changed, and then are like the rest.
struct LitText: View {
    let text: String
    var color = IslandLook.text
    /// The owner changed something. Otherwise new words are only new words.
    var lights = false
    @State private var before: String?
    @State private var marks: [Bool] = []

    var body: some View {
        words.lineLimit(1).truncationMode(.tail)
            .task(id: text) {
                let old = before
                before = text
                marks = []
                guard lights, let old, !old.isEmpty, old != text else { return }
                marks = ChangedWords.marks(old, text)
                try? await Task.sleep(for: .milliseconds(1_300))
                if !Task.isCancelled { marks = [] }
            }
            .accessibilityLabel(text)
    }

    private var words: Text {
        guard marks.contains(true) else { return Text(text).foregroundStyle(color) }
        return text.split(separator: " ").enumerated().reduce(Text("")) { line, word in
            line + Text((word.offset == 0 ? "" : " ") + word.element).foregroundStyle(marks.indices.contains(word.offset) && marks[word.offset] ? IslandLook.lit : color)
        }
    }
}

/// The S, the title and the stop button are in the same place on every card. The S itself is drawn by `FloatingIslandView`.
struct IslandCard: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject var island: IslandState
    let shape: IslandShape

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if vm.cardTitle.isEmpty { Text(vm.islandLabel).lineLimit(1) } else { LitText(text: vm.cardTitle, lights: island.corrected).id(island.job) }
            }
            .font(.system(size: 13.5, weight: .semibold))
            .padding(.leading, IslandShape.indent).padding(.trailing, 54)
            .frame(height: 30).padding(.top, 13)
            .frame(height: IslandShape.head, alignment: .top)
            .accessibilityAddTraits(.isHeader)
            IslandRows(rows: shape.rows, since: island.since, lights: island.corrected && island.plan != nil).id(island.job)
            if !shape.waits.isEmpty {
                if !shape.rows.isEmpty { IslandLine().frame(height: IslandShape.gap) }
                IslandRows(rows: shape.waits, lights: island.corrected)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { vm.openComposer() }
    }
}

/// Between the steps and what is something else. As long as the words.
struct IslandLine: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.leading, IslandShape.indent).padding(.trailing, 18).accessibilityHidden(true)
    }
}

/// Done, running, to come and waiting. The marks stand under the S.
struct IslandRows: View {
    let rows: [CardRow]
    var since: Date?
    var lights = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    mark(row.mark).frame(width: 30).padding(.leading, 17).padding(.trailing, 13)
                    LitText(text: row.text, color: color(row.mark), lights: lights).fontWeight(row.mark == .now ? .medium : .regular)
                    Spacer(minLength: 8)
                    if row.mark == .now, let since { Waited(since: since).font(.system(size: 12)) }
                }
                .padding(.trailing, 18)
                .frame(height: IslandShape.row)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.text + says(row.mark))
            }
        }
        .font(.system(size: 13))
    }

    @ViewBuilder private func mark(_ mark: CardRow.Mark) -> some View {
        switch mark {
        case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(IslandLook.green)
        case .now: WorkingRing()
        case .next: Circle().fill(.white.opacity(0.35)).frame(width: 5, height: 5)
        case .waits: Image(systemName: "clock").font(.system(size: 13, weight: .medium)).foregroundStyle(IslandLook.lit)
        case .more: Color.clear.frame(width: 1, height: 1)
        }
    }

    private func color(_ mark: CardRow.Mark) -> Color {
        switch mark {
        case .now: IslandLook.text
        case .done: IslandLook.soft
        case .waits: Color.white.opacity(0.72)
        case .next, .more: IslandLook.guess
        }
    }

    private func says(_ mark: CardRow.Mark) -> String {
        switch mark {
        case .done: ", done"
        case .now: ", running"
        case .next: ", to come"
        case .waits: ", waiting for its turn"
        case .more: ""
        }
    }
}

/// One plain question, and a yes or a no, on the same card as the steps before it. The words are the step's own and the app's, never the page's idea of what to say.
struct IslandAsking: View {
    @ObservedObject var vm: CloudglideViewModel
    let request: PendingConfirmation
    let rows: [CardRow]

    /// Below the steps: the line, where it is and the two buttons.
    static let foot: CGFloat = 72
    private static let width = IslandShape.card - IslandShape.indent - 40

    /// What the button can say when the step begins with it. Everything else stays "Allow".
    private static let verbs: Set<String> = ["send", "post", "reply", "publish", "share", "submit", "delete", "remove", "move", "save", "close", "open", "upload", "cancel", "forward", "invite", "archive"]

    struct Words { let title: String, risk: String?, place: String, yes: String }

    static func words(_ request: PendingConfirmation) -> Words {
        let reason = request.action.reason.trimmingCharacters(in: CharacterSet(charactersIn: " .")), place = "In \(request.targetApp)"
        guard !reason.isEmpty, !request.action.isFileDrop else { return Words(title: request.riskReason, risk: nil, place: place, yes: request.allowTitle) }
        let verb = reason.prefix { $0.isLetter }.lowercased()
        let known = verbs.contains(verb) ? verb : nil
        // "Send" says that it sends. "Click" says nothing about it, so then the reason stands there too.
        let says = known.map { request.riskReason.lowercased().contains($0) } ?? false
        return Words(title: reason.hasSuffix("?") ? reason : reason + "?", risk: says && request.needs == nil ? nil : request.riskReason, place: place,
                     yes: request.needs == nil ? known.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? request.allowTitle : request.allowTitle)
    }

    static func head(_ request: PendingConfirmation) -> CGFloat {
        let words = words(request)
        let title = IslandLook.height(words.title, width: width, size: 13.5, weight: .semibold, most: 4)
        let risk = words.risk.map { 3 + IslandLook.height($0, width: width, size: 12.5, most: 2) } ?? 0
        return max(IslandShape.head, 20 + title + risk + 10)
    }

    var body: some View {
        let words = Self.words(request)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(words.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(IslandLook.text).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let risk = words.risk { Text(risk).font(.system(size: 12.5)).foregroundStyle(IslandLook.soft).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(width: Self.width, alignment: .leading)
            .padding(.leading, IslandShape.indent).padding(.top, 20)
            .frame(height: Self.head(request), alignment: .top)
            IslandRows(rows: rows)
            IslandLine().padding(.top, 10)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text(hint(words.place)).font(.system(size: 12.5)).foregroundStyle(IslandLook.soft).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                IslandPill(title: "No") { vm.respondToConfirmation(approved: false) }
                IslandPill(title: words.yes, strong: true) { vm.respondToConfirmation(approved: true) }
            }
            .padding(.leading, IslandShape.indent).padding(.trailing, 12).padding(.bottom, 14)
        }
        .overlay(alignment: .topTrailing) { OrangeDot().padding(.top, 25).padding(.trailing, 25) }
    }

    /// Where it is, and how to answer when it listens.
    private func hint(_ place: String) -> String {
        guard vm.isListening else { return place }
        if request.needs != nil { return vm.confirmationVoiceHint }
        return (vm.confirmationNeedsClarification ? "Not clear" : place) + ". Say yes or no"
    }
}

/// Something is missing, or a question that isn't about a step. It says what, and the button goes right there.
struct IslandMissing: View {
    @ObservedObject var vm: CloudglideViewModel
    let words: Words

    struct Words {
        enum Way { case company, share, access, settings(CloudglideTab) }
        let title: String
        var detail: String?
        let way: Way

        @MainActor init?(_ vm: CloudglideViewModel) {
            if let held = vm.heldRequest {
                title = "Use \(CloudglideViewModel.title(of: held.agent))?"
                detail = CompanyRule.company(of: held.agent).line
                way = .company
            } else if vm.consentNotice != nil || vm.needsConsent {
                if vm.needsConsent, vm.permissions.screenRecording, vm.permissions.accessibility {
                    title = "Show your screen to \(vm.activeAgentDisplayName)?"
                    detail = "Pictures and text of it go to \(vm.selectedModel), until you stop."
                    way = .share
                } else {
                    title = vm.accessNotice ?? "A switch is off in System Settings."
                    way = .access
                }
            } else if let line = vm.ambientToast, let tab = vm.toastOpens, !vm.islandIsBusy, !vm.isListening, !vm.microphoneStarting, vm.island.answer == nil, !vm.showsDone {
                title = line
                way = .settings(tab)
            } else { return nil }
        }
    }

    private static let width = IslandShape.card - IslandShape.indent - 40
    static func height(_ words: Words) -> CGFloat {
        let title = IslandLook.height(words.title, width: width, size: 13.5, weight: .semibold, most: 3)
        let detail = words.detail.map { 4 + IslandLook.height($0, width: width, size: 12.5, most: 3) } ?? 0
        return 20 + title + detail + 14 + 30 + 14
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(words.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(IslandLook.text)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true).frame(width: Self.width, alignment: .leading)
            if let detail = words.detail {
                Text(detail).font(.system(size: 12.5)).foregroundStyle(IslandLook.soft).lineLimit(3).fixedSize(horizontal: false, vertical: true).frame(width: Self.width, alignment: .leading)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if case .share = words.way, vm.isListening {
                    Text("Or say \u{201C}share screen\u{201D}").font(.system(size: 12)).foregroundStyle(IslandLook.soft)
                }
                Spacer(minLength: 4)
                switch words.way {
                case .company:
                    IslandPill(title: "Not now") { vm.answerCompany(false) }
                    IslandPill(title: "Use it", strong: true) { vm.answerCompany(true) }
                case .share:
                    IslandPill(title: "Not now", action: vm.clearConsentState)
                    IslandPill(title: "Share", strong: true, action: vm.allowScreenForSession)
                case .access:
                    IslandPill(title: "Not now", action: vm.clearConsentState)
                    IslandPill(title: "Open settings", strong: true) { vm.openSettings(tab: .access) }
                case .settings:
                    IslandPill(title: "Not now", action: vm.dismissToast)
                    IslandPill(title: "Set up", strong: true, action: vm.useToast)
                }
            }
        }
        .padding(EdgeInsets(top: 20, leading: IslandShape.indent, bottom: 14, trailing: 12))
        .overlay(alignment: .topTrailing) {
            switch words.way {
            case .access, .settings: OrangeDot().padding(.top, 25).padding(.trailing, 25)
            case .company, .share: EmptyView()
            }
        }
    }
}

/// What it found out, what it wants to know, or that a longer job is done.
struct IslandAnswer: View {
    @ObservedObject var vm: CloudglideViewModel
    let text: String
    /// What it came from. Then it is done, and gets a check.
    let from: String?
    let choices: [String]
    let under: UnderAnswer?

    private static let width = IslandShape.card - IslandShape.indent - 46

    static func height(_ text: String, from: String?, choices: Bool, under: Bool) -> CGFloat {
        let lines = IslandLook.height(text, width: width - (from == nil ? 0 : 20), size: 13.5, weight: .medium, most: 10)
        return max(56, 20 + lines + (from == nil ? 0 : 20) + (choices ? 42 : 0) + (under ? UnderAnswer.height : 0) + 18)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if from != nil {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(IslandLook.green).frame(width: 20, alignment: .leading).accessibilityLabel("Done")
                }
                Text(text).font(.system(size: 13.5, weight: .medium)).foregroundStyle(under == nil ? IslandLook.text : IslandLook.soft)
                    .lineLimit(10).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: Self.width, alignment: .leading)
            if let from { Text(from).font(.system(size: 12)).foregroundStyle(IslandLook.guess).lineLimit(1).frame(width: Self.width, height: 20, alignment: .bottomLeading) }
            if !choices.isEmpty {
                HStack(spacing: 8) { ForEach(choices, id: \.self) { words in IslandPill(title: words) { vm.choose(words) } } }.padding(.top, 12)
            }
            if let under { IslandUnderAnswer(vm: vm, under: under).frame(width: Self.width).transition(.opacity) }
        }
        .padding(.leading, IslandShape.indent).padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { vm.dismissAnswer() }
        .accessibilityAction(named: "Dismiss") { vm.dismissAnswer() }
        .overlay(alignment: .topTrailing) {
            if vm.hovered, !vm.islandIsBusy, vm.island.answer != nil { IslandIcon(symbol: "xmark", title: "Dismiss", action: vm.dismissAnswer).padding(13) }
        }
    }
}

/// What it heard or did, in one line beside the island. It fades by itself.
struct IslandNote: View {
    @ObservedObject var vm: CloudglideViewModel

    var body: some View {
        if let text = vm.ambientToast {
            Button(action: vm.useToast) {
                HStack(spacing: 8) {
                    if vm.toastIsTrouble { OrangeDot() }
                    Text(text).lineLimit(3).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    if vm.toastOpens != nil || vm.toastUndo != nil { Text(vm.toastUndo != nil ? "Undo" : "Set up").fontWeight(.medium).foregroundStyle(IslandLook.blue).fixedSize() }
                }
                .font(.system(size: 12.5)).foregroundStyle(Color.white.opacity(0.8))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background { IslandSurface(radius: 15, awake: true).shadow(color: .black.opacity(0.18), radius: 6, y: 2) }
                .contentShape(RoundedRectangle(cornerRadius: 15))
            }
            .buttonStyle(IslandControlStyle())
            .frame(maxWidth: 400)
            .fixedSize(horizontal: false, vertical: true)
            .help(vm.toastOpens == nil ? "Dismiss" : "Set up")
            .transition(.opacity)
        }
    }
}

/// The same island with a line to type on. Esc or a click beside it closes it.
struct IslandTyping: View {
    @ObservedObject var vm: CloudglideViewModel

    var body: some View {
        let empty = vm.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, off = empty || vm.needsConsent
        VStack(alignment: .leading, spacing: 0) {
            if vm.needsConsent { consent.padding(.leading, IslandShape.indent).padding(.trailing, 13).frame(height: 62, alignment: .topLeading) }
            HStack(alignment: .bottom, spacing: 8) {
                ComposerField(text: $vm.composerText, submit: vm.submitComposerText, dismiss: vm.collapseComposer)
                    .frame(width: ComposerField.width, height: ComposerField.height(vm.composerText))
                    .overlay(alignment: .topLeading) {
                        if vm.composerText.isEmpty {
                            Text("What should it do?").font(.system(size: ComposerField.size)).foregroundStyle(IslandLook.guess)
                                .padding(.top, 4).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                Spacer(minLength: 0)
                Group {
                    if vm.islandIsBusy { IslandIcon(symbol: "stop.fill", title: "Stop · Esc", action: vm.stopOrPause) }
                    else { IslandIcon(symbol: vm.micButton.symbol, title: vm.micButton.title, action: vm.switchMic) }
                    Button(action: vm.submitComposerText) {
                        Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(Color(white: 0.07))
                            .frame(width: 30, height: 30).background(IslandLook.pearl, in: Circle()).contentShape(Circle())
                    }
                    .buttonStyle(IslandControlStyle()).accessibilityLabel("Send").help("Send · Return")
                    .disabled(off).opacity(off ? 0.45 : 1)
                }
                .padding(.bottom, -2)
            }
            .padding(.leading, IslandShape.indent).padding(.trailing, 13)
        }
        .padding(.vertical, 15)
    }

    @ViewBuilder private var consent: some View {
        if let words = IslandMissing.Words(vm) {
            VStack(alignment: .leading, spacing: 4) {
                Text(words.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                HStack(spacing: 10) {
                    Text(words.detail ?? "").font(.system(size: 11.5)).foregroundStyle(IslandLook.soft).lineLimit(2)
                    Spacer(minLength: 0)
                    if case .share = words.way { IslandPill(title: "Share", strong: true, action: vm.allowScreenForSession) }
                    else { IslandPill(title: "Open settings", strong: true) { vm.openSettings(tab: .access) } }
                }
            }
        }
    }
}
