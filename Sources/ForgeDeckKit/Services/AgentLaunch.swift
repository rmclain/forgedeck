import Foundation

// The AI coding agents ForgeDeck can start, and how each one takes folders, a model, and a first
// message. Every launch is an argument array: no shell parses any of it.

public struct AgentSpec: Sendable, Hashable, Identifiable {
    public var id: String { program }
    /// The executable name.
    public var program: String
    public var name: String
    /// Flag that adds a readable folder, repeated per folder. nil when the agent has none.
    public var addFolderFlag: String?
    /// Flag that sets the model. nil when unsupported.
    public var modelFlag: String?
    /// How a first message is passed while staying interactive.
    public enum FirstMessage: Sendable, Hashable { case positional, flag(String) }
    public var firstMessage: FirstMessage
    /// A flag for text added to the system prompt, kept apart from the first message.
    public var systemPromptFlag: String?
    /// The agent takes its working folder as an argument instead of the current directory.
    public var takesDirectoryArgument = false
    /// Folders the app writes for the agent (context, packs) are granted with a read rule passed in
    /// --settings instead of the folder flag. Claude Code asks to trust every --add-dir folder it has not
    /// opened as a project, and nobody opens the context folder, so --add-dir would ask every session.
    public var grantsReadBySettings = false
    /// Models offered in Settings when the agent cannot list its own.
    public var suggestedModels: [String] = []
    /// A command that prints the available models, in a form `AgentCatalog.parseModels` reads.
    public var listModels: [String]?
    /// Where to get an agent that has no `AgentInstaller`.
    public var homepage: String?
}

/// How much an agent may do without asking, when ForgeDeck starts it for hands-off work (plan tasks, helpers,
/// reviews, setup). Passed as the agent's own command-line flags for that one session: nothing is written to the
/// agent's config files, and a terminal the person opens themselves keeps the agent's usual prompts.
public enum AgentAccess: String, CaseIterable, Codable, Sendable {
    /// The agent's own defaults: it asks before edits and commands as it usually does.
    case ask
    /// File edits go ahead; commands still ask.
    case edits
    /// Edits and commands in the project go ahead without asking, inside the agent's sandbox where it has one.
    case auto
    /// Nothing asks and nothing is sandboxed. Only for a machine and repositories you trust.
    case full

    public var title: String {
        switch self {
        case .ask: "Ask (agent default)"
        case .edits: "Accept edits"
        case .auto: "Auto in the project"
        case .full: "Full access, never ask"
        }
    }
}

public enum AgentCatalog {
    public static let all: [AgentSpec] = [
        AgentSpec(program: "claude", name: "Claude Code", addFolderFlag: "--add-dir", modelFlag: "--model", firstMessage: .positional,
                  systemPromptFlag: "--append-system-prompt", grantsReadBySettings: true, suggestedModels: ["opus", "sonnet", "haiku"]),
        AgentSpec(program: "codex", name: "Codex", addFolderFlag: nil, modelFlag: "--model", firstMessage: .positional),
        AgentSpec(program: "opencode", name: "OpenCode", addFolderFlag: nil, modelFlag: "--model", firstMessage: .flag("--prompt"),
                  takesDirectoryArgument: true, homepage: "https://opencode.ai"),
        AgentSpec(program: "gemini", name: "Gemini CLI", addFolderFlag: "--include-directories", modelFlag: "--model",
                  firstMessage: .flag("--prompt-interactive"), homepage: "https://github.com/google-gemini/gemini-cli"),
        AgentSpec(program: "agy", name: "Antigravity (agy)", addFolderFlag: "--add-dir", modelFlag: "--model",
                  firstMessage: .flag("--prompt-interactive"), listModels: ["models"]),
        AgentSpec(program: "grok", name: "Grok CLI", addFolderFlag: "--add-dir", modelFlag: "--model", firstMessage: .positional,
                  systemPromptFlag: "--rules", listModels: ["models"]),
    ]

    public static func spec(_ program: String) -> AgentSpec? { all.first { $0.program == program } }

    /// The flags that give an agent this access for one session. Empty for `ask`, and for an agent without such
    /// flags (OpenCode reads permissions only from its own config).
    public static func accessFlags(_ program: String, _ access: AgentAccess) -> [String] {
        switch (program, access) {
        case (_, .ask): []
        case ("claude", .edits): ["--permission-mode", "acceptEdits"]
        case ("claude", .auto): ["--permission-mode", "auto"]
        case ("claude", .full): ["--dangerously-skip-permissions"]
        case ("codex", .edits): ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"]
        case ("codex", .auto): ["--sandbox", "workspace-write", "--ask-for-approval", "never"]
        case ("codex", .full): ["--dangerously-bypass-approvals-and-sandbox"]
        case ("agy", .edits): ["--mode", "accept-edits"]
        case ("agy", .auto): ["--mode", "auto"]
        case ("agy", .full): ["--dangerously-skip-permissions"]
        case ("grok", .edits): ["--permission-mode", "acceptEdits"]
        case ("grok", .auto): ["--permission-mode", "auto"]
        case ("grok", .full): ["--always-approve"]
        case ("gemini", .edits): ["--approval-mode", "auto_edit"]
        case ("gemini", .auto): ["--approval-mode", "yolo", "--sandbox"]
        case ("gemini", .full): ["--approval-mode", "yolo"]
        default: []
        }
    }

    /// Whether ForgeDeck can set this agent's access from here.
    public static func supportsAccess(_ program: String) -> Bool { !accessFlags(program, .full).isEmpty }
    public static func name(_ program: String) -> String { spec(program)?.name ?? program }
    public static func installed() -> [AgentSpec] { all.filter { ExecutableLocator.find($0.program) != nil } }

    /// The agent's command line.
    /// - folders: related checkouts the agent may read beyond the working directory.
    /// - contextFolders: folders the app writes for the agent (context, packs). Read-only where the agent allows it.
    /// - pointer: one line about CONTEXT.md. A system-prompt flag carries it where the agent has one;
    ///   otherwise it leads the first message.
    /// - message: what the agent should do first, if anything.
    public static func command(program: URL, folders: [String], contextFolders: [String] = [], pointer: String?, message: String?,
                               model: String?, workingDirectory: String, access: AgentAccess = .ask) -> [String] {
        let name = program.lastPathComponent
        guard let spec = spec(name) else { return [program.path] }
        var argv = [program.path] + accessFlags(name, access)
        if spec.grantsReadBySettings, let settings = readSettings(contextFolders) {
            argv += ["--settings", settings]
            if let flag = spec.addFolderFlag { argv += folders.flatMap { [flag, $0] } }
        } else if let flag = spec.addFolderFlag {
            argv += (contextFolders + folders).flatMap { [flag, $0] }
        }
        if let flag = spec.modelFlag, let model = model?.trimmingCharacters(in: .whitespaces), !model.isEmpty { argv += [flag, model] }
        var first = message
        if let pointer, !pointer.isEmpty {
            if let flag = spec.systemPromptFlag { argv += [flag, pointer] } else { first = [pointer, message].compactMap { $0 }.joined(separator: " ") }
        }
        if let first, !first.isEmpty {
            switch spec.firstMessage {
            case .positional: argv.append(first)
            case .flag(let flag): argv += [flag, first]
            }
        }
        if spec.takesDirectoryArgument { argv.append(workingDirectory) }
        return argv
    }

    /// Claude Code settings JSON that lets the agent read these folders without asking: one `Read(//path/**)`
    /// allow rule each (a leading `//` marks an absolute path). Read only: no edit or write rule.
    public static func readSettings(_ folders: [String]) -> String? {
        let rules = folders.filter { $0.hasPrefix("/") }.map { "Read(/\($0.hasSuffix("/") ? String($0.dropLast()) : $0)/**)" }
        guard !rules.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: ["permissions": ["allow": rules]], options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The models in an agent's own list: `id<TAB>name` lines (agy), or a bulleted list with the default starred (grok).
    static func parseModels(_ text: String) -> [(id: String, name: String)] {
        Toolbox.stripANSI(text).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { return parts[0].isEmpty || parts[0].contains(" ") ? nil : (id: parts[0], name: parts[1]) }
            let words = line.split(separator: " ")
            guard words.count >= 2, words[0] == "-" || words[0] == "*" else { return nil }
            return (id: String(words[1]), name: String(words[1]))
        }
    }

    /// Models the agent offers. Reads the agent's own list when it has one, else the suggestions.
    public static func models(_ spec: AgentSpec, runner: any ProcessRunning = SystemProcessRunner()) async -> [(id: String, name: String)] {
        if let arguments = spec.listModels, let program = ExecutableLocator.find(spec.program),
           let result = try? await runner.run(ProcessRequest(executable: program, arguments: arguments, timeout: 20)), result.ok {
            let parsed = parseModels(result.stdout)
            if !parsed.isEmpty { return parsed }
        }
        return spec.suggestedModels.map { (id: $0, name: $0) }
    }
}

/// One model an agent can start with, for menus that pick an agent and its model together.
public struct AgentModelOption: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }

    /// A model name typed or picked, trimmed; nil when empty, so the agent's usual model applies.
    public static func clean(_ model: String?) -> String? {
        guard let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        return trimmed
    }

    /// What a menu offers for an agent: its listed models when known (an empty list is still loading), else its suggestions, with the model already
    /// chosen for it kept on the list.
    public static func options(_ spec: AgentSpec, listed: [AgentModelOption]?, current: String?) -> [AgentModelOption] {
        var options = listed.flatMap { $0.isEmpty ? nil : $0 } ?? spec.suggestedModels.map { AgentModelOption(id: $0, name: $0) }
        if let current = clean(current), !options.contains(where: { $0.id == current }) {
            options.insert(AgentModelOption(id: current, name: current), at: 0)
        }
        return options
    }
}
