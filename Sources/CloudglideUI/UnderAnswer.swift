import CloudglideCore
import SkybreakPage
import SwiftUI

/// What stands below an answer that is still on the island, so that it never covers what goes on: the step. The owner's words are beside the island, as always.
enum UnderAnswer: Equatable {
    case working, done
    static let height: CGFloat = 36
}

extension CloudglideViewModel {
    var underAnswer: UnderAnswer? {
        if showsDone { return .done }
        // Not the step the answer itself came from. That one is over.
        guard islandIsBusy, island.wentOn else { return nil }
        return .working
    }

    /// What it is doing, in a few words.
    var islandLabel: String {
        switch state {
        case .idle: return recentActivityLabel ?? (isListening ? "Listening" : asleep ? "Resting. Say \u{201C}\(wakeWord.name)\u{201D}" : "Microphone off")
        case .listening: return recentActivityLabel ?? (hasAudio ? "Listening" : "Getting ready")
        case .thinking(let s), .acting(let s): return IslandState.isFiller(s) ? realLabel ?? s : s
        case .verifying: return realLabel ?? "Checking that it worked"
        case .awaitingConfirmation: return "Waiting for your yes"
        case .paused: return "Paused"
        case .error: return "Something went wrong"
        }
    }

    /// While there is nothing new to say: the last step, and before the first one what was asked for.
    private var realLabel: String? { lastStep ?? (island.title.isEmpty ? nil : island.title) }
}

/// The owner's words. Faint while they are a guess, clear once they are sure.
struct SpokenWords: View {
    @ObservedObject var vm: CloudglideViewModel
    @State private var sure = 0

    var body: some View {
        let text = vm.shownWords
        let cut = vm.partialTranscript.isEmpty ? text.endIndex : text.index(text.startIndex, offsetBy: min(sure, text.count))
        let came = vm.partialTranscript.isEmpty ? vm.heardLine?.came : nil
        HStack(spacing: 9) {
            if text.isEmpty {
                // From the first sound on. The words take its place as soon as there are any.
                Text("Listening\u{2026}").font(.system(size: 13)).foregroundStyle(IslandLook.guess).fixedSize()
            } else {
                (Text(text[..<cut]).foregroundStyle(IslandLook.text) + Text(text[cut...]).foregroundStyle(IslandLook.guess))
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            // What came of it, for as long as the words are there.
            if let came {
                Text(came.words).font(.system(size: 12, weight: .medium)).foregroundStyle(came == .ignored ? IslandLook.guess : IslandLook.lit)
                    .fixedSize().layoutPriority(1).transition(.opacity)
            }
        }
        .onChange(of: text) { before, now in sure = SureWords.sure(before, now) }
    }
}

/// Blue and open: this is being done.
struct WorkingRing: View {
    var body: some View {
        Circle().trim(from: 0.1, to: 0.7).stroke(IslandLook.blue, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .background(Circle().stroke(.white.opacity(0.2), lineWidth: 1.8)).frame(width: 10, height: 10)
    }
}

struct IslandUnderAnswer: View {
    @ObservedObject var vm: CloudglideViewModel
    let under: UnderAnswer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 8) {
                if under == .done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(IslandLook.green) } else { WorkingRing() }
                Text(vm.islandLabel).font(.system(size: 13, weight: .medium)).foregroundStyle(IslandLook.text).lineLimit(1).truncationMode(.tail)
                    .id(vm.islandLabel).transition(.opacity)
                if under == .working { Waited(since: vm.island.since).font(.system(size: 13)) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 9)
        .frame(height: UnderAnswer.height, alignment: .bottom)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.top, 9) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: under)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: vm.islandLabel)
        .accessibilityElement(children: .combine)
    }
}
