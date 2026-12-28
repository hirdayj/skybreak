import Foundation

/// What a program has said and nobody has read yet, in the order it was said.
///
/// Each piece used to go to the reader in a `Task` of its own. Nothing promises that those start in the order they were made,
/// so a long answer could arrive with its pieces mixed up. Now a task only says that there is something, and takes all there is.
final class SaidInOrder: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Data] = []

    func put(_ piece: Data) { lock.withLock { waiting.append(piece) } }

    func take() -> [Data] {
        lock.withLock {
            defer { waiting = [] }
            return waiting
        }
    }
}
