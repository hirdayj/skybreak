import CloudglideCore
import Foundation
import os

/// The steps and lines of an answer that is still coming. They are handed on one after the other, in the order they were written.
final class StreamedChunks: Sendable {
    private let parser = OSAllocatedUnfairLock(initialState: StreamingDecisionParser())
    private let line: AsyncStream<StreamingDecisionChunk>.Continuation
    private let reading: Task<Void, Never>

    init(_ onChunk: @escaping @Sendable (StreamingDecisionChunk) async -> Void) {
        let (chunks, line) = AsyncStream.makeStream(of: StreamingDecisionChunk.self)
        self.line = line
        reading = Task { for await chunk in chunks { await onChunk(chunk) } }
    }

    deinit { line.finish() }

    func feed(_ piece: String) {
        parser.withLock { parser in
            for chunk in parser.feed(piece) { line.yield(chunk) }
        }
    }

    /// The answer is over. Once this is back, nothing of it comes any more.
    func end() async {
        line.finish()
        await reading.value
    }
}
