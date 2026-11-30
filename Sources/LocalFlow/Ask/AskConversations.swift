import Foundation

/// How a question reaches a conversation Claude keeps itself: a new one, or one that
/// already holds the chat so far (every earlier question, answer and picture), which
/// Claude compacts by itself when it grows long.
struct AskConversationUse: Equatable, Sendable {
    let id: UUID
    /// It exists and knows the chat so far: only the new question is sent.
    let resumes: Bool
}

enum AskConversations {
    /// The ways to ask, best first; the next is tried only when one fails before a word
    /// of the answer. Continue the chat's kept conversation; or start one, told the chat
    /// so far as text; or ask with the chat as text and keep nothing. Zero memory (`isFresh`)
    /// and engines that keep no conversations only ever ask the last way.
    static func plans(session: UUID?, keepsConversations: Bool, isFresh: Bool,
                      newID: () -> UUID = UUID.init) -> [AskConversationUse?] {
        guard keepsConversations, !isFresh else { return [nil] }
        let resume = session.map { AskConversationUse(id: $0, resumes: true) }
        return [resume, AskConversationUse(id: newID(), resumes: false), nil].filter { $0 != nil } + [nil]
    }

    /// The folder kept conversations are run from, so Claude Code files them all under
    /// one name. Outside the home folder, like the throwaway one used when nothing is
    /// kept, so no CLAUDE.md of the user's is ever picked up on the way.
    static let folderName = "LocalFlowAskChats"

    static func folder(in parent: URL = FileManager.default.temporaryDirectory) -> URL {
        parent.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Made if it isn't there (the system clears temporary folders now and then), and
    /// made this account's alone either way. It stays empty: the conversations live with
    /// LocalFlow's Claude sign-in. Anything else at that path (a file, a link) is refused.
    static func makeFolder(_ folder: URL) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Not following a link: this is the item at the path itself.
        guard try files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw AskError.claude("the folder Ask keeps conversations in isn't a folder")
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        return folder
    }

    /// A kept conversation nobody refers to is left this long before it's cleared: the
    /// first question of a chat is saved by Claude before its answer is in the chat log.
    static let strayAge: TimeInterval = 3_600
    /// Folders beside `projects` where Claude Code can keep more about a conversation,
    /// in files named after it.
    static let sideFolders = ["session-env", "todos", "file-history", "debug"]

    /// Where Claude Code files the conversations run from Ask's folder: under its
    /// `projects`, in a folder named after the path they were run from (every character
    /// that isn't a letter or digit becomes a dash), so one whose name ends in a dash and
    /// Ask's folder name.
    static func stores(configDirectory: String) -> [URL] {
        let projects = URL(fileURLWithPath: configDirectory).appendingPathComponent("projects", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        return names.filter { $0.hasSuffix("-" + folderName) }.map { projects.appendingPathComponent($0, isDirectory: true) }
    }

    /// Deletes these conversations from this Mac: what was said and every picture sent
    /// in them. For a deleted chat, one that moved to a new conversation, or a question
    /// that never made it into a chat.
    static func forget(_ ids: Set<UUID>, configDirectory: String = ClaudeInvocation.configDirectory()) {
        let files = FileManager.default
        let names = ids.map(ClaudeInvocation.sessionName)
        for store in stores(configDirectory: configDirectory) {
            for name in names {
                try? files.removeItem(at: store.appendingPathComponent(name + ".jsonl"))
                try? files.removeItem(at: store.appendingPathComponent(name, isDirectory: true))
            }
        }
        for folder in sideFolders.map({ URL(fileURLWithPath: configDirectory).appendingPathComponent($0, isDirectory: true) }) {
            for entry in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where names.contains(where: entry.hasPrefix) {
                try? files.removeItem(at: folder.appendingPathComponent(entry))
            }
        }
    }

    /// Deletes kept conversations no chat refers to: a first question that was cancelled
    /// or failed, a chat deleted while LocalFlow wasn't running. Recent ones are left
    /// (see `strayAge`). Only a conversation's own file (`<id>.jsonl`) or folder (`<id>`)
    /// is ever touched.
    static func forgetStrays(keeping: Set<UUID>, configDirectory: String = ClaudeInvocation.configDirectory(),
                             now: Date = Date()) {
        let files = FileManager.default
        var strays: Set<UUID> = []
        for store in stores(configDirectory: configDirectory) {
            for name in (try? files.contentsOfDirectory(atPath: store.path)) ?? [] {
                let parts = name.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count == 1 || (parts.count == 2 && parts[1] == "jsonl"),
                      let id = UUID(uuidString: String(parts[0])), !keeping.contains(id) else { continue }
                let modified = (try? files.attributesOfItem(atPath: store.appendingPathComponent(name).path)[.modificationDate])
                    as? Date ?? now
                if now.timeIntervalSince(modified) > strayAge { strays.insert(id) }
            }
        }
        if !strays.isEmpty { forget(strays, configDirectory: configDirectory) }
    }
}
