import SkybreakPage
import SwiftUI

/// Below "Always listening", in the setup and in Settings: when it rests, and its wake word.
struct RestLines: View {
    @ObservedObject var vm: CloudglideViewModel
    @State private var word = ""

    var body: some View {
        let name = vm.wakes ? "Rests when quiet" : "Turns off when quiet"
        Line(title: name) { Pick(name: name, options: WakeWord.rests, picked: vm.restAfter) { vm.restAfter = $0 } }
        if vm.wakes {
            Line(title: "Wake word", detail: "A longer word is heard better") {
                Field(hint: "Sky", text: $word) { vm.ownWakeWord = WakeWord.clean(word); word = vm.ownWakeWord }.frame(width: 150)
            }
            .onAppear { word = vm.ownWakeWord }
            .onDisappear { vm.ownWakeWord = WakeWord.clean(word) }
        }
    }
}
