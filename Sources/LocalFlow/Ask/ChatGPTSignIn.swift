import AppKit
import SwiftUI

/// Which account a Codex sign-in folder is on.
enum ChatGPTAccount: Equatable {
    case signedIn(email: String?, plan: String?)
    /// Signed in with an OpenAI API key, not a ChatGPT plan.
    case apiKey
    case signedOut

    /// Plans run by a school or company, whose admin may keep Codex to the Codex app.
    private static let workPlans: Set<String> = ["education", "edu", "k12", "enterprise"]

    /// From the `auth.json` that `codex login` writes. Only the id token's account and plan
    /// are read; nothing else in the file is kept. Nil when it isn't that file.
    static func parse(auth: Data) -> ChatGPTAccount? {
        guard let object = try? JSONSerialization.jsonObject(with: auth) as? [String: Any] else { return nil }
        if (object["auth_mode"] as? String)?.lowercased() == "apikey" { return .apiKey }
        guard let tokens = object["tokens"] as? [String: Any] else { return .signedOut }
        let claims = (tokens["id_token"] as? String).flatMap(Self.claims(ofToken:))
        let auth = claims?["https://api.openai.com/auth"] as? [String: Any]
        return .signedIn(email: claims?["email"] as? String, plan: auth?["chatgpt_plan_type"] as? String)
    }

    /// The middle part of a JWT, decoded. Its signature isn't checked: this only labels
    /// the Settings row, and OpenAI checks the token itself on every answer.
    private static func claims(ofToken token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    var summary: String {
        switch self {
        case .signedOut:
            return "Not signed in"
        case .apiKey:
            return "Signed in with an API key, not a ChatGPT plan"
        case .signedIn(let email, let plan):
            let who = email.map { "Signed in as \($0)" } ?? "Signed in"
            return plan.map { "\(who) (\($0.capitalized) plan)" } ?? who
        }
    }

    /// A school or company plan, which may not allow the command-line tool Ask uses.
    var mayBeBlocked: Bool {
        guard case .signedIn(_, let plan?) = self else { return false }
        return Self.workPlans.contains(plan.lowercased())
    }
}

/// Signing LocalFlow's Ask in to ChatGPT, in a Terminal window where the Codex tool's own
/// sign-in runs, kept in LocalFlow's folder so it can be a different account from the
/// ChatGPT app's (a personal plan when the app is on a school one, say).
enum ChatGPTSignIn {
    /// Shell settings that could point the sign-in at an API key or another server.
    static let redirectingVariables = ["OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "CODEX_HOME"]
    static let authFile = "auth.json"

    /// LocalFlow's own sign-in.
    static func folder(home: String = NSHomeDirectory()) -> String {
        home + "/Library/Application Support/LocalFlow/codex"
    }

    /// The ChatGPT app's (and the Codex tool's) usual sign-in.
    static func appFolder(home: String = NSHomeDirectory()) -> String {
        home + "/.codex"
    }

    /// The sign-in Ask answers on: LocalFlow's own once it has a readable one, else the
    /// app's, which is how Ask worked before it had its own.
    static func activeHome(home: String = NSHomeDirectory()) -> String {
        let own = folder(home: home)
        switch account(codexHome: own) {
        case .signedIn?, .apiKey?: return own
        default: return appFolder(home: home)
        }
    }

    /// Which account a sign-in folder is on: signed out when it has no sign-in, nil when
    /// the file can't be read.
    static func account(codexHome: String) -> ChatGPTAccount? {
        let path = codexHome + "/" + authFile
        guard FileManager.default.fileExists(atPath: path) else { return .signedOut }
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return ChatGPTAccount.parse(auth: data)
    }

    /// A script that runs the Codex tool's ChatGPT sign-in against LocalFlow's folder only.
    static func script(executable: String, codexHome: String) -> String {
        """
        #!/bin/sh
        unset \(redirectingVariables.joined(separator: " "))
        export CODEX_HOME=\(quoted(codexHome))
        echo "Signing LocalFlow's Ask in to ChatGPT. Sign in with the ChatGPT account Ask should use."
        echo "A personal Plus or Pro plan works; a school or work plan may not allow it."
        echo
        \(quoted(executable)) login
        echo
        echo "Done. You can close this window."

        """
    }

    /// Writes the script next to LocalFlow's sign-in folder and opens it in Terminal.
    static func open(executable: String, codexHome: String) throws {
        let files = FileManager.default
        try files.createDirectory(atPath: codexHome, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codexHome)
        let url = URL(fileURLWithPath: codexHome).deletingLastPathComponent()
            .appendingPathComponent("Sign in to ChatGPT.command")
        try? files.removeItem(at: url)
        let contents = Data(script(executable: executable, codexHome: codexHome).utf8)
        guard files.createFile(atPath: url.path, contents: contents, attributes: [.posixPermissions: 0o700]) else {
            throw AskError.chatGPT("couldn't write the sign-in script")
        }
        guard NSWorkspace.shared.open(url) else {
            throw AskError.chatGPT("couldn't open Terminal for the sign-in")
        }
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// The Settings row for Ask's ChatGPT sign-in: which account Ask answers on, and a button
/// that signs LocalFlow in (or switches account) in Terminal.
struct ChatGPTAccountRow: View {
    private enum Lookup: Equatable {
        case checking, missing, unknown
        /// LocalFlow's own sign-in.
        case own(ChatGPTAccount)
        /// No sign-in of its own yet, so Ask uses the ChatGPT app's.
        case app(ChatGPTAccount)
    }

    /// How often, and for how long, the row checks back after the sign-in opens.
    private static let pollInterval: Duration = .seconds(3)
    private static let pollCount = 60

    @State private var lookup = Lookup.checking
    @State private var watch: Task<Void, Never>?
    @State private var problem: String?

    private let executable = CodexInvocation.locate()
    private let codexHome = ChatGPTSignIn.folder()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(hasOwnSignIn ? "Switch account…" : "Sign in to ChatGPT…", action: signIn)
                    .disabled(executable == nil)
            }
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .task { refresh() }
        .onDisappear { watch?.cancel() }
    }

    private var summary: String {
        switch lookup {
        case .checking: return "Checking the ChatGPT sign-in…"
        case .missing: return "The ChatGPT app isn't on this Mac (Ask reaches ChatGPT through it)"
        case .unknown: return "Couldn't read the ChatGPT sign-in"
        case .own(let account): return account.summary
        case .app(.signedOut): return "Not signed in"
        case .app(let account): return account.summary + ", through the ChatGPT app's sign-in"
        }
    }

    private var note: String? {
        if let problem { return problem }
        switch lookup {
        case .own(let account), .app(let account):
            if account == .apiKey { return "Ask needs a ChatGPT plan. Sign in with your ChatGPT account." }
            if account.mayBeBlocked {
                return "School and work plans often keep Codex to the Codex app. If Ask says so, sign in with a personal plan."
            }
            return nil
        default:
            return nil
        }
    }

    private var hasOwnSignIn: Bool {
        if case .own(.signedIn) = lookup { return true }
        return false
    }

    /// Reads LocalFlow's own sign-in, then the ChatGPT app's when there's none of its own.
    private func refresh() {
        guard executable != nil else {
            lookup = .missing
            return
        }
        switch ChatGPTSignIn.account(codexHome: codexHome) {
        case nil:
            lookup = .unknown
        case .signedOut?:
            lookup = .app(ChatGPTSignIn.account(codexHome: ChatGPTSignIn.appFolder()) ?? .signedOut)
        case let account?:
            lookup = .own(account)
        }
    }

    /// Opens the sign-in, then checks back until LocalFlow's own account changes.
    private func signIn() {
        guard let executable else { return }
        do {
            try ChatGPTSignIn.open(executable: executable, codexHome: codexHome)
            problem = nil
        } catch {
            problem = "Couldn't open the sign-in: \(error.localizedDescription)"
            return
        }
        let before = lookup
        watch?.cancel()
        watch = Task {
            for _ in 0..<Self.pollCount {
                try? await Task.sleep(for: Self.pollInterval)
                if Task.isCancelled { return }
                refresh()
                if hasOwnSignIn, lookup != before { return }
            }
        }
    }
}
