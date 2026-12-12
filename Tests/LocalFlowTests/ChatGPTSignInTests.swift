import Foundation
import Testing
@testable import LocalFlow

@Suite("Signing Ask in to ChatGPT")
struct ChatGPTSignInTests {
    private let home = "/Users/me"

    /// A Codex auth.json as `codex login` writes it, with an id token carrying `claims`.
    private func authFile(mode: String = "chatgpt", claims: [String: Any]?) throws -> Data {
        var tokens: [String: Any] = ["access_token": "a", "refresh_token": "r", "account_id": "x"]
        if let claims {
            let payload = try JSONSerialization.data(withJSONObject: claims)
                .base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            tokens["id_token"] = "header.\(payload).signature"
        }
        return try JSONSerialization.data(withJSONObject: ["auth_mode": mode, "tokens": tokens])
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("reads the account and plan from the sign-in, never the tokens")
    func account() throws {
        let data = try authFile(claims: ["email": "me@example.com",
                                         "https://api.openai.com/auth": ["chatgpt_plan_type": "plus"]])
        let account = try #require(ChatGPTAccount.parse(auth: data))
        #expect(account == .signedIn(email: "me@example.com", plan: "plus"))
        #expect(account.summary == "Signed in as me@example.com (Plus plan)")
    }

    @Test("a sign-in without a readable id token still counts as signed in")
    func accountWithoutClaims() throws {
        let account = try #require(ChatGPTAccount.parse(auth: try authFile(claims: nil)))
        #expect(account == .signedIn(email: nil, plan: nil))
        #expect(account.summary == "Signed in")
    }

    @Test("an API-key sign-in isn't a ChatGPT plan, and garbage is unreadable")
    func otherFiles() throws {
        #expect(ChatGPTAccount.parse(auth: try authFile(mode: "apikey", claims: nil)) == .apiKey)
        #expect(ChatGPTAccount.parse(auth: Data("garbage".utf8)) == nil)
    }

    @Test("school and company plans are flagged, since they may block the tool Ask uses")
    func workPlans() {
        #expect(ChatGPTAccount.signedIn(email: nil, plan: "education").mayBeBlocked)
        #expect(ChatGPTAccount.signedIn(email: nil, plan: "enterprise").mayBeBlocked)
        #expect(!ChatGPTAccount.signedIn(email: nil, plan: "plus").mayBeBlocked)
        #expect(!ChatGPTAccount.signedIn(email: nil, plan: "pro").mayBeBlocked)
    }

    @Test("LocalFlow keeps its own ChatGPT sign-in, apart from the ChatGPT app's")
    func ownFolder() {
        #expect(ChatGPTSignIn.folder(home: home) == "/Users/me/Library/Application Support/LocalFlow/codex")
        #expect(ChatGPTSignIn.appFolder(home: home) == "/Users/me/.codex")
    }

    @Test("Ask uses LocalFlow's own sign-in once there is one, else the ChatGPT app's")
    func whichSignIn() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let own = dir.appendingPathComponent("Library/Application Support/LocalFlow/codex")
        #expect(ChatGPTSignIn.activeHome(home: dir.path) == dir.path + "/.codex")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        #expect(ChatGPTSignIn.activeHome(home: dir.path) == dir.path + "/.codex")
        try Data("not a sign-in".utf8).write(to: own.appendingPathComponent("auth.json"))
        #expect(ChatGPTSignIn.activeHome(home: dir.path) == dir.path + "/.codex")
        try authFile(claims: [:]).write(to: own.appendingPathComponent("auth.json"))
        #expect(ChatGPTSignIn.activeHome(home: dir.path) == own.path)
    }

    @Test("the Codex tool runs on the sign-in it's given")
    func environment() {
        let env = CodexInvocation.environment(home: home, tmp: "/tmp/x",
                                              codexHome: "/Users/me/Library/Application Support/LocalFlow/codex")
        #expect(env["CODEX_HOME"] == "/Users/me/Library/Application Support/LocalFlow/codex")
        #expect(env["HOME"] == home)
        #expect(env["OPENAI_API_KEY"] == nil)
    }

    @Test("the sign-in script signs in LocalFlow's own folder and quotes every path")
    func script() {
        let script = ChatGPTSignIn.script(executable: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                                          codexHome: "/Users/o'neil/Library/Application Support/LocalFlow/codex")
        #expect(script.hasPrefix("#!/bin/sh\n"))
        #expect(script.contains("export CODEX_HOME='/Users/o'\\''neil/Library/Application Support/LocalFlow/codex'"))
        #expect(script.contains("'/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex' login\n"))
        for variable in ["OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY"] {
            #expect(script.contains(variable))
        }
        #expect(script.contains("unset "))
    }

    @Test("reads the account from a sign-in folder, and none means signed out")
    func accountInFolder() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ChatGPTSignIn.account(codexHome: dir.path) == .signedOut)
        try authFile(claims: ["email": "me@example.com"]).write(to: dir.appendingPathComponent("auth.json"))
        #expect(ChatGPTSignIn.account(codexHome: dir.path) == .signedIn(email: "me@example.com", plan: nil))
    }

    @Test("signed out and blocked messages point at LocalFlow's own Sign in to ChatGPT")
    func messages() {
        #expect(AskError.chatGPTSignedOut.message.contains("Sign in to ChatGPT"))
        #expect(AskError.chatGPTWorkspaceBlocked.message.contains("Sign in to ChatGPT"))
    }
}
