import Foundation
import CloudglideCore
import CloudglideProviders
import CloudglideUI

/// Every voice model in the menu, for real: download it, switch to it, and let it write down a sentence the Mac says itself.
/// Close to 2 GB, so it only runs when SKYBREAK_VOICES is set. On GitHub: [voices] in the commit message.
enum VoiceModelTests {
    static let sentence = "Open the invoice and send it to the printer"
    static let expected = ["open", "invoice", "send", "printer"]

    static var all: [(String, () async throws -> Void)] {
        let voice = CohereSTTProvider()
        return LocalVoiceModelOption.catalog.map { model in
            ("\(model.shortName) understands speech", { try await understands(model, with: voice) })
        }
    }

    static func firstChoice() async throws {
        for (language, model) in [("en-US", LocalVoiceModelOption.cohere2), ("de-DE", .cohere2), ("sv-SE", .parakeetV3), ("hi-IN", .whisperTurbo), ("ja", .cohere2)] {
            try expectEqual(LocalVoiceModelOption.suited(to: [language, "en-US"]).id, model.id, language)
        }
        try expectEqual(LocalVoiceModelOption.suited(to: []).id, LocalVoiceModelOption.defaultModel.id)
    }

    static func heardAgain() throws {
        // Heard in a language the owner doesn't speak: once more, in theirs.
        let knows = LocalVoiceModelOption.cohere2.supportedLanguages
        try expectEqual(WrittenLanguage.instead(of: "Abre la página de noticias y busca el clima de mañana", speaking: ["en", "fr"], modelKnows: knows), "en")
        try expectEqual(WrittenLanguage.instead(of: "Open the news page and look for the weather tomorrow", speaking: ["en", "fr"], modelKnows: knows), nil)
        try expectEqual(WrittenLanguage.instead(of: "Ouvre la page et cherche la météo de demain", speaking: ["en", "fr"], modelKnows: knows), nil)
        try expectEqual(WrittenLanguage.instead(of: "Abre la página de noticias y busca el clima de mañana", speaking: [], modelKnows: knows), nil)
        // Nobody chose: the voice model is told that it is English.
        try expectEqual(Spoken.hint(speaking: Spoken.speaking(saved: nil), modelKnows: knows), "en")
        // A voice model that doesn't keep to it says so, and names one that does.
        try expectEqual(LocalVoiceModelOption.parakeetV3.strays(speaking: ["en"]), "Parakeet v3 guesses the language. Cohere 2 keeps to English.")
        try expectEqual(LocalVoiceModelOption.cohere2.strays(speaking: ["hi"]), "Cohere 2 doesn't know Hindi. Whisper Turbo does.")
        for fine in [LocalVoiceModelOption.cohere2, .whisperTurbo, .moonshineSmall] { try expectEqual(fine.strays(speaking: ["en"]), nil) }
        try expectEqual(LocalVoiceModelOption.parakeetV3.strays(speaking: ["en", "nl"]), nil)
    }

    @MainActor static func keepsListening() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-voices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let before = UserDefaults.standard.string(forKey: "selectedVoiceModelID")
        setenv("CLOUDGLIDE_MODELS_DIR", folder.path, 1)
        defer {
            unsetenv("CLOUDGLIDE_MODELS_DIR")
            UserDefaults.standard.set(before, forKey: "selectedVoiceModelID")
            try? FileManager.default.removeItem(at: folder)
        }
        UserDefaults.standard.set(LocalVoiceModelOption.cohere2.id, forKey: "selectedVoiceModelID")
        try Data("not a model".utf8).write(to: LocalVoiceModelOption.cohere2.localURL())
        let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
        app.refreshVoiceModels()
        app.selectVoiceModel(.moonshineSmall)
        try expectEqual(app.downloadingVoiceModelID, LocalVoiceModelOption.moonshineSmall.id, "Picking it should start the download")
        try expectEqual(app.selectedVoiceModelID, LocalVoiceModelOption.cohere2.id, "The old one listens until the new one is there")
        try expect(app.sttAvailable, "It went deaf while the new one downloads")
        app.cancelVoiceModelDownload()
        try expectEqual(app.selectedVoiceModelID, LocalVoiceModelOption.cohere2.id)
        try Data("not a model".utf8).write(to: LocalVoiceModelOption.parakeetV3.localURL())
        app.selectVoiceModel(.parakeetV3)
        try expectEqual(app.selectedVoiceModelID, LocalVoiceModelOption.parakeetV3.id, "One that is there already takes over at once")
        try expect(app.sttAvailable)
        await app.shutdown()
    }

    private static func understands(_ model: LocalVoiceModelOption, with voice: CohereSTTProvider) async throws {
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-voice-test.aiff")
        if !FileManager.default.fileExists(atPath: clip.path) {
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-o", clip.path, sentence]
            try say.run()
            say.waitUntilExit()
            try expectEqual(say.terminationStatus, 0, "The Mac could not say the sentence")
        }
        if !model.isInstalled { try await VoiceModelDownloader.download(model) { _ in } }
        // The same steps as picking it in Settings, on the one recognizer the app has.
        await voice.setModel(model)
        let runsOn = try await voice.prepare()
        var result = try await voice.transcribe(audioFileURL: clip, languageHint: nil)
        try expectEqual(result.modelID, model.id, "Another model answered")
        let heard = result.text.lowercased()
        for word in expected { try expect(heard.contains(word), "\(model.shortName) heard \"\(result.text)\"") }
        // The first time includes warming up.
        var times: [Double] = []
        for _ in 0..<3 {
            result = try await voice.transcribe(audioFileURL: clip, languageHint: nil)
            times.append(result.latencyMs)
        }
        print("      \(model.shortName) on \(runsOn): \(Int(times.sorted()[1])) ms, \"\(result.text)\"")
        // Most owners speak one language, and then the app names it to every model.
        let named = try await voice.transcribe(audioFileURL: clip, languageHint: Spoken.hint(speaking: ["en"], modelKnows: model.supportedLanguages))
        for word in expected { try expect(named.text.lowercased().contains(word), "With English named, \(model.shortName) heard \"\(named.text)\"") }
        try await HearingBench.compare(model, with: voice)
        await voice.close()
        try? FileManager.default.removeItem(at: model.localURL())
    }
}
