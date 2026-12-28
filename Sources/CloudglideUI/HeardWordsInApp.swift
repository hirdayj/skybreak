import Foundation
import SkybreakPage

/// What was said while something else runs, beside the island until it is clear what it means, and then for a moment with what came of it.
/// The rules are in `HeardLine`.
extension CloudglideViewModel {
    /// Said during a task. The listener is finding out what it means for it.
    func stillSorting(_ text: String) { heard(HeardLine(text), for: HeardLine.most) }

    /// What came of it. Nil: it speaks for itself. Not while the next sentence is being said, because that one is shown now.
    func heardBecame(_ came: HeardLine.Came?, _ text: String) {
        guard !hearingSpeech, partialTranscript.isEmpty else { return }
        heard(came.flatMap { HeardLine(text, came: $0) }, for: nil)
    }

    /// They are read, so they aren't the first half of anything any more. What came of the last ones stays for its moment.
    func forgetHeard() { if heardLine?.came == nil { heard(nil, for: nil) } }

    /// Somebody speaks again. Words that are still being read are the first half of it, and stay in sight.
    func wordsGoOn() {
        let isRead = decodeTask != nil && pendingConfirmation == nil
        heard(isRead ? HeardLine(shownWords, goesOn: true) : HeardLine(heldWords), for: HeardLine.most)
    }

    private func heard(_ line: HeardLine?, for seconds: Double?) {
        forgetsHeard?.cancel()
        if heardLine != line { heardLine = line }
        guard let line else { return }
        forgetsHeard = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds ?? line.stays)) } catch { return }
            self?.heardLine = nil
        }
    }
}
