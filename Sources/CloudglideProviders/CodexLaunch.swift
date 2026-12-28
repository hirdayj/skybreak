import Foundation
import os

/// How `codex app-server` is started: only as something that answers, without its tools.
///
/// Its switches come and go with every version, and one it doesn't know makes it quit at once. So it is asked first which
/// ones it has. The owner's own MCP servers are turned off by name, because an empty list doesn't do that.
/// Asking first is how Freefall does it (MIT, `providers/chatgpt.py`).
package enum CodexLaunch {
    static let unwanted = [
        "shell_tool", "unified_exec", "multi_agent", "multi_agent_v2", "apps", "browser_use", "browser_use_external", "computer_use", "goals", "image_generation",
        "in_app_browser", "in_app_chat", "in_app_dictation", "in_app_local_automation", "in_app_voice", "memories", "model_catalog_in_context", "pets", "plugins",
        "remote_plugin", "sleep_tool", "view_image", "hooks", "code_mode_host", "tool_suggest"
    ]

    /// Switching its tools off isn't enough. Its list of models says that each one is a coding agent with a tool for running
    /// code, helpers and a team, and 25,000 characters about that went along with every question. A model that reached for one
    /// of them lost a round, or its answer, and the request ended at a picture of the screen.
    /// So it gets its own list back, without that. Measured with 0.170 to 0.180 and a made-up server: 440 characters are left.
    private static let quiet = [
        "skills.include_instructions=false", "include_environment_context=false", "include_permissions_instructions=false", "include_apps_instructions=false",
        "include_collaboration_mode_instructions=false", "tools.experimental_request_user_input.enabled=false"
    ]

    /// The same models, each only to answer. Nil when this isn't a list of models.
    package static func onlyAnswers(_ models: String) -> Data? {
        guard var list = (try? JSONSerialization.jsonObject(with: Data(models.utf8))) as? [String: Any], let all = list["models"] as? [[String: Any]], !all.isEmpty else { return nil }
        let plain: [String: Any] = ["tool_mode": "direct", "multi_agent_version": NSNull(), "experimental_supported_tools": [String](), "supports_search_tool": false,
                                    "apply_patch_tool_type": NSNull(), "shell_type": "disabled", "node_repl_disabled": true]
        // Only what is there: another version may know fewer of these.
        list["models"] = all.map { model in model.merging(plain.filter { model[$0.key] != nil }) { $1 } }
        return try? JSONSerialization.data(withJSONObject: list)
    }

    private static func keep(_ models: Data?) -> String? {
        guard let models, let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("app.skybreak.desktop", isDirectory: true), file = folder.appendingPathComponent("chatgpt-models.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? models.write(to: file, options: .atomic)) == nil ? nil : file.path
    }

    /// The best way first. The others are for a version that doesn't take one of the settings.
    package static func ways(codexPath: String, reasoningEffort: String) async -> [[String]] {
        async let features = ask(codexPath, ["features", "list"])
        async let servers = ask(codexPath, ["mcp", "list", "--json"])
        async let models = ask(codexPath, ["debug", "models"])
        let has = await features ?? "", own = await servers ?? "", list = keep(onlyAnswers(await models ?? ""))
        let all = settings(servers: own, reasoningEffort: reasoningEffort) + catalog(list) + quiet
        let no = await refused(all, by: codexPath)
        // Without the names of the owner's servers.
        let names = Set(no.map { $0.hasPrefix("mcp_servers.") ? "one of its servers" : String($0.prefix { $0 != "=" }) }).sorted()
        note.withLock { $0 = no.isEmpty ? "took every setting" : "refused \(no.count) of \(all.count) settings: \(names.joined(separator: ", "))" }
        return ways(features: has, servers: own, models: list, reasoningEffort: reasoningEffort, refused: no)
    }

    /// What it said to our settings, for the report.
    private static let note = OSAllocatedUnfairLock<String?>(initialState: nil)
    package static var lastNote: String? { note.withLock { $0 } }

    /// The settings that make it quit. One bad one used to cost all the others: a server that comes with a plugin is in its
    /// list, but switching it off by name ends in "invalid transport", and then it ran with every tool it has.
    /// `features list` reads the same settings and takes 40 ms.
    private static func refused(_ settings: [String], by path: String) async -> Set<String> {
        @Sendable func takes(_ some: [String]) async -> Bool { await ask(path, ["features", "list"] + some.flatMap { ["-c", $0] }) != nil }
        if await takes(settings) { return [] }
        return await withTaskGroup(of: String?.self) { group in
            for one in settings { group.addTask { await takes([one]) ? nil : one } }
            return await group.reduce(into: Set<String>()) { all, one in if let one { all.insert(one) } }
        }
    }

    private static func settings(servers: String, reasoningEffort: String) -> [String] {
        let own = (try? JSONSerialization.jsonObject(with: Data(servers.utf8))) as? [[String: Any]] ?? []
        let names = own.compactMap { $0["name"] as? String }.filter { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
        return ["model_reasoning_effort=\(reasoningEffort)", "notify=[]", "project_doc_max_bytes=0", "web_search=disabled"] + names.map { "mcp_servers.\($0).enabled=false" }
    }

    private static func catalog(_ models: String?) -> [String] { models.map { ["model_catalog_json=\"\($0)\""] } ?? [] }

    /// `models`: where the list from `onlyAnswers` is.
    package static func ways(features: String, servers: String, models: String? = nil, reasoningEffort: String, refused: Set<String> = []) -> [[String]] {
        let known = Set(features.split(whereSeparator: \.isNewline).filter { !$0.contains(" removed ") }.compactMap { $0.split(separator: " ").first.map(String.init) })
        let off = unwanted.filter(known.contains).flatMap { ["--disable", $0] }
        let settings = Self.settings(servers: servers, reasoningEffort: reasoningEffort).filter { !refused.contains($0) }
        let list = catalog(models).filter { !refused.contains($0) }, quiet = Self.quiet.filter { !refused.contains($0) }
        return [settings + list + quiet, settings + list, settings, []].reduce(into: [[String]]()) { ways, some in
            let way = ["app-server"] + off + some.flatMap { ["-c", $0] }
            if !ways.contains(way) { ways.append(way) }
        }
    }

    private static func ask(_ path: String, _ arguments: [String]) async -> String? {
        guard let said = try? await CancellableProcess.run(executablePath: path, arguments: arguments, timeoutSeconds: 4), said.exitCode == 0 else { return nil }
        return said.stdout
    }

    /// Steps that only think and answer. Anything else is a tool, and it has none here.
    static func isTool(_ item: String) -> Bool {
        !["userMessage", "hookPrompt", "agentMessage", "reasoning", "plan", "contextCompaction"].contains(item)
    }

    /// The account or this version doesn't have the model.
    static func lacksModel(_ error: Error) -> Bool {
        let words = error.localizedDescription.lowercased()
        return words.contains("model_not_found") || words.contains("model") && ["not supported", "does not exist", "not available", "not found", "unknown model", "don't have access", "do not have access"].contains(where: words.contains)
    }
}
