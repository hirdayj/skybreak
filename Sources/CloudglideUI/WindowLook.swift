import SwiftUI

/// The look of Skybreak's windows, light and dark. The colors are the ones in docs/design.md. Color only ever means something.
enum Ink {
    static let page = pair(0xffffff, 0x191919), side = pair(0xf8f8f7, 0x202020), field = pair(0xffffff, 0x232323)
    static let text = pair(0x37352f, 0xe2e2e2), quiet = pair(0x63625e, 0xa3a3a3)
    static let line = pair(0xe9e9e7, 0x2f2f2f), edge = pair(0xdcdcd9, 0x3a3a3a), track = pair(0xf0f0ee, 0x2a2a2a), raised = pair(0xffffff, 0x444444)
    static let blue = pair(0x2383e2, 0x5e9fe6), orange = pair(0xd9730d, 0xc77d48), green = pair(0x448361, 0x529e72), red = pair(0xd44c47, 0xdf5452)
    static let dawn = sky(from: UnitPoint(x: 0.43, y: 0), to: UnitPoint(x: 0.57, y: 1))
    /// For something flat and wide, where the other one would lie on its side.
    static let lowDawn = sky(from: UnitPoint(x: 0.485, y: 0), to: UnitPoint(x: 0.515, y: 1.12))

    private static func sky(from start: UnitPoint, to end: UnitPoint) -> LinearGradient {
        LinearGradient(stops: [.init(color: hex(0x1c3f78), location: 0), .init(color: hex(0x5479bd), location: 0.46),
                               .init(color: hex(0xd59277), location: 0.82), .init(color: hex(0xf0b583), location: 1)],
                       startPoint: start, endPoint: end)
    }

    private static func parts(_ value: Int) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat(value >> 16 & 255) / 255, CGFloat(value >> 8 & 255) / 255, CGFloat(value & 255) / 255)
    }
    private static func hex(_ value: Int) -> Color {
        let (r, g, b) = parts(value)
        return Color(red: r, green: g, blue: b)
    }
    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { look in
            let (r, g, b) = parts(look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        })
    }
}

private struct RoomyKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// In Settings: space keeps the lines apart, not a rule above each, and a choice has no box around it.
    var roomy: Bool { get { self[RoomyKey.self] } set { self[RoomyKey.self] = newValue } }
}

/// `strong` is the one button that goes on. The rest are quiet. `bare`, `link` and `red` are only words.
struct WindowButton: ButtonStyle {
    enum Kind { case strong, plain, small, bare, link, red }
    var kind = Kind.plain
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        let words = [.bare, .link, .red].contains(kind), shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(.system(size: [.small, .link, .red].contains(kind) ? 12.5 : 13, weight: .medium))
            .foregroundStyle(kind == .strong ? Ink.page : kind == .red ? Ink.red : kind == .link ? Ink.quiet : Ink.text)
            .fixedSize()
            .padding(.horizontal, words ? 0 : kind == .small ? 11 : 12)
            .frame(height: kind == .small || words ? 26 : 28)
            .background { if kind == .strong { shape.fill(Ink.text) } else if !words { shape.fill(Ink.field).overlay(shape.strokeBorder(Ink.edge)) } }
            .contentShape(shape)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduced ? 0.96 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func windowButton(_ kind: WindowButton.Kind = .plain) -> some View { buttonStyle(WindowButton(kind: kind)) }
}

/// Done, needs you, or what it is about while it waits: its own icon, or its number when things go in order.
struct StepMark: View {
    enum Kind: Equatable { case done, wrong, icon(String), number(Int) }
    let kind: Kind

    var body: some View {
        ZStack {
            switch kind {
            case .done:
                Circle().fill(Ink.green)
                Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white)
            case .wrong:
                Circle().fill(Ink.orange)
                Image(systemName: "exclamationmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            case .icon(let name): Image(systemName: name).font(.system(size: 14)).foregroundStyle(Ink.quiet)
            case .number(let number): Text("\(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.quiet)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == .done ? "Done" : kind == .wrong ? "Needs you" : "Not done yet")
    }
}

/// One line of a list: what it is, a word about it, and what you can do.
struct Line<Trailing: View>: View {
    var mark: StepMark.Kind?
    let title: String
    var detail: String?
    var warns = false
    @ViewBuilder let trailing: Trailing
    @Environment(\.roomy) private var roomy

    var body: some View {
        HStack(spacing: 12) {
            if let mark { StepMark(kind: mark) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.text)
                if let detail { Text(detail).font(.system(size: 12.5)).foregroundStyle(warns ? Ink.orange : Ink.quiet).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            HStack(spacing: roomy ? 12 : 8) { trailing }.fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, roomy ? 4 : 7)
        .frame(minHeight: !roomy ? 44 : detail == nil ? 40 : 48)
        .overlay(alignment: .top) { if !roomy { Rectangle().fill(Ink.line).frame(height: 1) } }
    }
}

extension Line where Trailing == EmptyView {
    init(mark: StepMark.Kind? = nil, title: String, detail: String? = nil, warns: Bool = false) {
        self.init(mark: mark, title: title, detail: detail, warns: warns) { EmptyView() }
    }
}

/// One of several, with a blue ring around the picked one.
struct ChoiceLine: View {
    let on: Bool
    let title: String
    var detail: String?
    var right: String?
    let pick: @MainActor () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                PickDot(on: on)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).fontWeight(.medium).foregroundStyle(Ink.text)
                    if let detail { Text(detail).font(.system(size: 12.5)).foregroundStyle(Ink.quiet) }
                }
                Spacer(minLength: 8)
                if let right { Text(right).foregroundStyle(Ink.quiet) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(minHeight: 40)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(on ? Ink.blue : Ink.line, lineWidth: on ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct PickDot: View {
    let on: Bool
    var body: some View { Circle().strokeBorder(on ? Ink.blue : Ink.edge, lineWidth: on ? 4.5 : 1.5).frame(width: 14, height: 14).accessibilityHidden(true) }
}

struct Meter: View {
    let share: Double
    var width: CGFloat = 120
    var body: some View {
        Capsule().fill(Ink.line).frame(width: width, height: 4)
            .overlay(alignment: .leading) { Capsule().fill(Ink.blue).frame(width: max(4, width * min(1, share)), height: 4) }
            .accessibilityElement()
            .accessibilityLabel("Download")
            .accessibilityValue("\(Int(share * 100))%")
    }
}

struct Key: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Ink.text).padding(.horizontal, 6).frame(minWidth: 22, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(Ink.field).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.edge)))
    }
}

/// A line to type on. `secret` hides what is typed.
struct Field: View {
    let hint: String
    @Binding var text: String
    var secret = false
    let submit: @MainActor () -> Void

    var body: some View {
        Group {
            if secret { SecureField(hint, text: $text) } else { TextField(hint, text: $text) }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .foregroundStyle(Ink.text)
        .onSubmit { submit() }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 7).fill(Ink.field).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.edge)))
        .accessibilityLabel(hint)
    }
}

/// A button that opens a list to pick from.
struct Pick<Value: Hashable>: View {
    let name: String
    let options: [(Value, String)]
    let picked: Value?
    /// When the picked one is named shorter than in the list.
    var shown: String?
    let pick: @MainActor (Value) -> Void
    @Environment(\.roomy) private var roomy

    var body: some View {
        Menu {
            ForEach(options, id: \.0) { value, title in
                Button { pick(value) } label: {
                    if value == picked { Label(title, systemImage: "checkmark") } else { Text(verbatim: title) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: shown ?? options.first { $0.0 == picked }?.1 ?? "Choose").lineLimit(1).truncationMode(.middle).frame(maxWidth: roomy ? 230 : 170, alignment: .trailing)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(Ink.quiet)
            }
            .fixedSize()
        }
        .menuStyle(.button)
        .windowButton(roomy ? .bare : .plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(name)
        .accessibilityValue(options.first { $0.0 == picked }?.1 ?? "")
    }
}

/// A few words side by side, one of them picked.
struct Segments<Value: Hashable>: View {
    let name: String
    let options: [(Value, String)]
    @Binding var picked: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, title in
                let on = value == picked
                Button { picked = value } label: {
                    Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(on ? Ink.text : Ink.quiet)
                        .padding(.horizontal, 11).frame(height: 24)
                        .background { if on { RoundedRectangle(cornerRadius: 6).fill(Ink.raised).shadow(color: .black.opacity(0.14), radius: 1, y: 1) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Ink.track))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// On in blue, or in the colors of the dawn for "Bypass permissions".
struct Switch: View {
    let name: String
    @Binding var on: Bool
    var dawn = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button { on.toggle() } label: {
            Capsule().fill(!on ? AnyShapeStyle(Ink.text.opacity(0.2)) : dawn ? AnyShapeStyle(Self.sky) : AnyShapeStyle(Ink.blue))
                .frame(width: 32, height: 19)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 15, height: 15).shadow(color: .black.opacity(0.28), radius: 0.75, y: 0.5).padding(2)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: on)
        .accessibilityRepresentation { Toggle(name, isOn: $on) }
    }

    private static let sky = LinearGradient(colors: [Color(red: 0.369, green: 0.549, blue: 0.922), Color(red: 0.929, green: 0.6, blue: 0.412)], startPoint: .leading, endPoint: .trailing)
}

/// The steps to connect a browser, in Settings. The setup shows them as three pictures, in `ConnectTiles`.
struct ConnectSteps: View {
    @ObservedObject var web: WebPages
    /// One is connected already, so that doesn't tick anything off.
    var another = false
    @State private var copied = false
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            if let problem = web.problem, !web.extensionReady {
                Line(mark: .wrong, title: "Not ready", detail: problem)
            } else {
                Line(mark: mark(1, copied), title: "Open Chrome and paste the address", detail: "The page for extensions. Chrome doesn't let an app open it.") {
                    Button("Copy and open") {
                        web.openExtensionsPage()
                        copied = true
                    }
                    .windowButton(copied ? .plain : .strong)
                }
                Line(mark: mark(2, shown), title: "Switch on Developer mode", detail: "Top right on that page.")
                Line(mark: mark(3, false), title: "Drag the folder onto the page") {
                    Button("Show folder") {
                        web.showExtensionFolder()
                        shown = true
                    }
                    .windowButton(copied && !shown ? .strong : .plain)
                }
            }
        }
    }

    private func mark(_ number: Int, _ done: Bool) -> StepMark.Kind { done || (!web.connected.isEmpty && !another) ? .done : .number(number) }
}

/// For the quick model. Kept in the Keychain.
struct CerebrasKey: View {
    @ObservedObject var web: WebPages
    var body: some View {
        HStack(spacing: 8) {
            Field(hint: "Paste the key", text: $web.cerebrasKeyInput, secret: true, submit: web.saveCerebrasKey)
            Button("Add", action: web.saveCerebrasKey).windowButton(.strong)
                .disabled(web.cerebrasKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
