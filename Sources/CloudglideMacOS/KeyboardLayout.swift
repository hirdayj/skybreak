import Carbon
import CoreGraphics
import Foundation

/// Which key writes a character on the keyboard the owner uses. Key codes are places, not letters: on a French keyboard the
/// place of our A writes Q, so Cmd+A would quit the app.
/// From Freefall (`FreefallClient/KeyboardLayout.swift`, MIT, Copyright (c) 2026 Freefall contributors), with one change: nothing waits for
/// the main thread. Before the first look it says nil, and the caller uses the American places.
public final class KeyboardLayout: @unchecked Sendable {
    public struct Stroke: Equatable, Sendable {
        public let code: CGKeyCode
        /// Shift or Option, when the character needs them.
        public let flags: CGEventFlags
        public init(code: CGKeyCode, flags: CGEventFlags = []) { self.code = code; self.flags = flags }
    }

    public static let shared = KeyboardLayout()

    private let lock = NSLock()
    private var strokes: [String: Stroke] = [:]

    private init() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { [weak self] _ in self?.look() }
        if Thread.isMainThread { look() } else { DispatchQueue.main.async { self.look() } }
    }

    public func stroke(for character: String) -> Stroke? { lock.withLock { strokes[character.lowercased()] } }

    /// Carbon wants the main thread for this.
    private func look() {
        dispatchPrecondition(condition: .onQueue(.main))
        let kind = UInt32(LMGetKbdType())
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return }
        var next = Self.table(for: source, kind: kind)
        // A Cyrillic or Greek keyboard has no c for Cmd+C. The Latin one that macOS keeps next to it does.
        if let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            for (key, stroke) in Self.table(for: latin, kind: kind) where next[key] == nil { next[key] = stroke }
        }
        lock.withLock { strokes = next }
    }

    /// The main keys first, so that the number pad never wins.
    static func build(_ probe: (UInt16, UInt32) -> String?) -> [String: Stroke] {
        let shift = UInt32((shiftKey >> 8) & 0xff), option = UInt32((optionKey >> 8) & 0xff)
        let layers: [(UInt32, CGEventFlags)] = [(0, []), (shift, .maskShift), (option, .maskAlternate), (shift | option, [.maskShift, .maskAlternate])]
        var out: [String: Stroke] = [:]
        for codes in [Array(UInt16(0)...50) + [93, 94], Array(UInt16(65)..<128)] {
            for (held, flags) in layers {
                for code in codes {
                    guard let found = probe(code, held)?.lowercased(), found.count == 1, let scalar = found.unicodeScalars.first, scalar.value >= 0x20, out[found] == nil else { continue }
                    out[found] = Stroke(code: code, flags: flags)
                }
            }
        }
        return out
    }

    private static func table(for source: TISInputSource, kind: UInt32) -> [String: Stroke] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return [:] }
            return build { code, held in
                var dead: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), held, kind, OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
                return result == noErr && length == 1 ? String(utf16CodeUnits: characters, count: length) : nil
            }
        }
    }
}
