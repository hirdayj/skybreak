import CloudglideCore
import Foundation

/// Things people say while a task runs, each with what it means. All made up. The tests score the plain rules with it, and
/// "Test it" in Settings scores the real model.
public enum ListenerCheck {
    public struct Case: Sendable {
        public let task: String
        public let said: String
        /// Any of these is right. The first is the best one.
        public let right: [HeardWords.Kind]
        /// A word the new request must still have.
        public let keeps: String?
        public var waiting: [String] = []
        public var rightAfter = false
    }

    private static func on(_ task: String, waiting: [String] = [], rightAfter: Bool = false, _ list: [(String, [HeardWords.Kind], String?)]) -> [Case] {
        list.map { Case(task: task, said: $0.0, right: $0.1, keeps: $0.2, waiting: waiting, rightAfter: rightAfter) }
    }

    public static let cases: [Case] =
        on("Find a blue mug in the shop and put it in my cart", [
            ("Oh yeah, that's good", [.nothing], nil), ("Nice", [.nothing], nil), ("Wow, that was quick", [.nothing], nil), ("Perfect, thank you", [.nothing], nil),
            ("Hmm, okay", [.nothing], nil), ("That one looks really nice", [.nothing], nil),
            ("No, the green one", [.change], "green"), ("Actually make it two", [.change, .add], "two"), ("The big one, not the small one", [.change], "big"),
            ("I meant a red mug", [.change], "red"), ("With a lid", [.change, .add], "lid"), ("Under twenty euros", [.change, .add], "twenty"),
            ("And also a matching plate", [.add, .change], "plate"), ("Add gift wrap too", [.add, .change], "wrap"),
            ("When you're done, open my calendar", [.next], "calendar"), ("After that check the weather", [.next], "weather"),
            ("Forget the mug, search for a lamp instead", [.instead, .change], "lamp"), ("Stop", [.stop], nil), ("That's enough, leave it", [.stop], nil),
            ("Mom, I'm on the computer, one minute", [.nothing], nil), ("Yes I'll be there at seven", [.nothing], nil)
        ])
        + on("Open the email from Robin and write a reply saying Thursday works", [
            ("Great", [.nothing], nil), ("Yeah, exactly like that", [.nothing], nil), ("Okay cool, that's what I wanted", [.nothing], nil),
            ("Is that the dog barking again", [.nothing], nil), ("He said he would call at noon", [.nothing], nil),
            ("Friday, not Thursday", [.change], "friday"), ("Make it a bit more formal", [.change, .add], "formal"), ("Wait, say Thursday after three", [.change], "three"),
            ("In Spanish please", [.change, .add], "spanish"), ("The other Robin, from the print shop", [.change], "print"),
            ("And thank them for the notes", [.add, .change], "notes"), ("Also mention the new address", [.add, .change], "address"),
            ("Don't send it yet", [.change, .add], "send"), ("Then archive it", [.add, .next], "archive"),
            ("Later remind me to call Sam", [.next], "sam"), ("Never mind", [.stop], nil), ("Cancel that", [.stop], nil),
            ("Actually, just open my notes instead", [.instead, .change], "notes"), ("And tell them that I", [.wait], nil)
        ])
        + on("Close the shopping tabs", [
            ("Good", [.nothing], nil), ("Oh that's so much better", [.nothing], nil), ("Finally", [.nothing], nil), ("Where did I put my coffee", [.nothing], nil),
            ("Keep the one with the shoes", [.change], "shoes"), ("Not the pinned ones", [.change], "pinned"), ("Only the ones in this window", [.change], "window"),
            ("And the news tabs too", [.add, .change], "news"), ("No, put them in a group", [.change, .instead], "group"),
            ("Next, open my inbox", [.next], "inbox"), ("Hold on", [.stop], nil), ("Leave the tabs, write an email to Dana", [.instead], "dana")
        ])
        + on("Fill in the booking form for two people on Friday evening", [
            ("Lovely", [.nothing], nil), ("Yep, that's right", [.nothing], nil), ("I'm just talking to my sister", [.nothing], nil), ("So she told me about the trip", [.nothing], nil),
            ("Four people", [.change], "four"), ("At eight o'clock", [.change, .add], "eight"), ("Saturday, sorry", [.change], "saturday"),
            ("Use my work email", [.change, .add], "work"), ("Ask for a table outside", [.add, .change], "outside"), ("Once that's done show me the menu", [.next], "menu"),
            ("No stop", [.stop], nil), ("Scrap this, find a different restaurant", [.instead], "restaurant"), ("And can you", [.wait], nil)
        ])
        + on("Set up a video call with Dana on Monday at ten", [
            ("Turn off the waiting room for the call", [.change, .add], "waiting"), ("Don't record it", [.change, .add], "record"), ("Make it forty minutes", [.change, .add], "forty"),
            ("Write the invite in an email once it's saved", [.next, .add], "email"), ("Sounds good", [.nothing], nil)
        ])
        + on("Find a table for four on Friday", waiting: ["Write Robin an email with the address", "Put it in my calendar", "Look up the weather for Friday"], [
            ("Make the email to Robin a bit shorter", [.later], "short"), ("I don't need the weather any more", [.skip], nil), ("Make it five people", [.change, .add], "five"),
            ("Then play some music", [.next], "music")
        ])
        + on("Delete the dentist appointment in my calendar", [
            ("Actually don't move it to Friday", [.change, .instead], "friday"), ("No don't delete it make it an hour later", [.change, .instead], "hour"), ("Not that one, the one in May", [.change], "may")
        ])
        + on("Rename the folder to Summer", rightAfter: true, [("Photos from the lake", [.change, .add], "lake"), ("That's a nice one", [.nothing], nil)])

    public struct Result: Sendable, Equatable {
        public var right = 0
        public var wrong: [String] = []
        public var ms: [Double] = []
        /// Answered by the plain rules, because the model was late or gone.
        public var withoutModel = 0

        public var text: String {
            var out = "Listener: \(right) of \(right + wrong.count) right."
            if !ms.isEmpty {
                let sorted = ms.sorted()
                out += " Answer: middle \(TimingSummary.seconds(TimingSummary.at(0.5, of: sorted))), slow end \(TimingSummary.seconds(TimingSummary.at(0.9, of: sorted)))."
            }
            if withoutModel > 0 { out += " Too slow: \(withoutModel)." }
            if !wrong.isEmpty { out += " Wrong: " + wrong.prefix(12).joined(separator: "; ") + "." }
            return out
        }
    }

    static func isRight(_ heard: HeardWords, _ test: Case) -> Bool {
        guard test.right.contains(heard.kind) else { return false }
        guard let keeps = test.keeps else { return true }
        switch heard {
        case .change(let words), .add(let words), .next(let words), .instead(let words), .later(_, let words): return words.lowercased().contains(keeps)
        default: return true
        }
    }

    /// `limitMs`: longer than in real use, so that a slow model shows up as a number.
    public static func run(_ model: any QuickModel, limitMs: Double = 6_000, progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async -> Result {
        var result = Result()
        let listener = TaskListener(model: model, limitMs: limitMs)
        for (index, test) in cases.enumerated() {
            if Task.isCancelled { break }
            await progress(index, cases.count)
            let sorted = await listener.sort(test.said, during: { var one = ListenerContext(request: test.task, waiting: test.waiting); one.rightAfter = test.rightAfter; return one }())
            if sorted.byModel { result.ms.append(sorted.ms) } else if TaskListener.sure(test.said) == nil { result.withoutModel += 1 }
            if isRight(sorted.heard, test) { result.right += 1 } else { result.wrong.append("\(test.said) (\(sorted.heard.kind.rawValue))") }
        }
        return result
    }
}
