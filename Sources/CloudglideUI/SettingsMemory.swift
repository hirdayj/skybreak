import CloudglideCore
import SwiftUI

/// Settings, Memory: the notes, and what was asked and done.
struct MemoryPage: View {
    @ObservedObject var vm: CloudglideViewModel
    @ObservedObject var room: SettingsRoom
    @State private var open: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        PageHead("Notes") { if !vm.memories.isEmpty { DeleteAll(what: "notes", delete: vm.forgetNotes) } }
        ForEach(vm.memories) { note in
            Line(title: note.key, detail: note.content + (room.notePlace?(note).map { "\nOnly on \($0)" } ?? "")) {
                Button("Delete") { vm.forgetMemory(note) }.windowButton(.link).accessibilityLabel("Delete the note \(note.key)")
            }
        }
        HStack(spacing: 8) {
            Field(hint: "Name", text: $vm.newMemoryKey, submit: vm.addMemoryEntry).frame(width: 104)
            Field(hint: "Note", text: $vm.newMemoryValue, submit: vm.addMemoryEntry)
            Button("Add", action: vm.addMemoryEntry).windowButton()
                .disabled([vm.newMemoryKey, vm.newMemoryValue].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        }
        .padding(.vertical, 8)
        if let jobs = room.jobs {
            Parting()
            PageHead("History") { if !jobs.isEmpty, let all = room.forgetAll { DeleteAll(what: "history", delete: all) } }
            if jobs.isEmpty { Text("Nothing yet").foregroundStyle(Ink.quiet).frame(minHeight: 28) }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(SettingsRoom.days(jobs), id: \.name) { day in ForEach(day.jobs) { job($0, on: day.name) } }
            }
        }
    }

    @ViewBuilder private func job(_ job: SettingsRoom.Job, on day: String) -> some View {
        let shown = open == job.id
        Button { withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { open = shown ? nil : job.id } } label: {
            Line(title: job.request, detail: "\(day): \(job.result)") { Chevron(open: shown) }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(shown ? "Open" : "Closed")
        if shown {
            VStack(alignment: .leading, spacing: 8) {
                if !job.steps.isEmpty {
                    Text(job.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")).font(.system(size: 12.5)).lineSpacing(5).foregroundStyle(Ink.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    Spacer()
                    if let forget = room.forget { Button("Delete") { forget(job) }.windowButton(.link) }
                    if let again = room.doAgain { Button("Repeat") { again(job) }.windowButton(.small) }
                }
            }
            .padding(.bottom, 10)
            .transition(.opacity)
        }
    }
}

/// Gone is gone, so it takes a second click.
struct DeleteAll: View {
    let what: String
    let delete: @MainActor () -> Void
    @State private var asks = false

    var body: some View {
        Button(asks ? "Click again to delete" : "Delete all") {
            if asks { delete() }
            asks.toggle()
        }
        .windowButton(asks ? .red : .link)
        .accessibilityLabel(asks ? "Click again to delete all \(what)" : "Delete all \(what)")
        .task(id: asks) {
            guard asks else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { asks = false }
        }
    }
}
