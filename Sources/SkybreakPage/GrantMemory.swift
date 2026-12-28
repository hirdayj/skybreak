/// macOS keeps a permission for the copy of the app it was given to. After an update the switch can still look on
/// in System Settings while it no longer counts. This remembers with which build each one last worked, to tell that apart from off.
public struct GrantMemory: Codable, Equatable, Sendable {
    private var builds: [String: Int] = [:]

    public init() {}

    public mutating func saw(_ name: String, on: Bool, build: Int) {
        guard build > 0 else { return }
        if on { builds[name] = build }
        // It worked with this very build, so the owner switched it off.
        else if builds[name] == build { builds[name] = nil }
    }

    /// Off, although it was on with an earlier build.
    public func looksGranted(_ name: String, on: Bool, build: Int) -> Bool {
        guard !on, build > 0, let last = builds[name] else { return false }
        return last != build
    }
}
