import Foundation
import Testing
@testable import LocalFlow

@Suite("The agent on a local model (Ollama)")
struct AgentLocalModelTests {
    private let home = "/Users/me"

    @Test("on Ollama, Claude Code talks to the local server with no Claude key, from its own folder")
    func environment() {
        let env = AgentInvocation.environment(home: home, user: "me", tmp: "/tmp/x",
                                              configDirectory: AgentBackend.ollama.configDirectory(home: home),
                                              toolFolder: nil, shell: "/bin/zsh", backend: .ollama)
        #expect(env["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:11434")
        #expect(env["ANTHROPIC_AUTH_TOKEN"] == "ollama")
        #expect(env["ANTHROPIC_API_KEY"] == "")
        #expect(env["CLAUDE_CONFIG_DIR"] == "/Users/me/Library/Application Support/LocalFlow/claude-local")
    }

    @Test("on Ollama, Claude Code's own smaller-model calls use the local model too")
    func routedModels() {
        let env = AgentInvocation.environment(home: home, user: "me", tmp: "/tmp/x",
                                              configDirectory: AgentBackend.ollama.configDirectory(home: home),
                                              toolFolder: nil, shell: "/bin/zsh", backend: .ollama, model: "gemma4:12b")
        for key in ["ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL",
                    "ANTHROPIC_SMALL_FAST_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL"] {
            #expect(env[key] == "gemma4:12b")
        }
    }

    @Test("web search runs on Anthropic's servers, so a local run leaves it out")
    func tools() {
        #expect(!AgentBackend.ollama.tools(AgentInvocation.tools).contains("WebSearch"))
        #expect(AgentBackend.ollama.tools(AgentInvocation.tools).contains("Bash"))
        #expect(AgentBackend.claudePlan.tools(AgentInvocation.tools) == AgentInvocation.tools)
    }

    @Test("on the Claude plan nothing points elsewhere, and the folder is the Claude sign-in's")
    func claudePlan() {
        let env = AgentInvocation.environment(home: home, user: "me", tmp: "/tmp/x",
                                              configDirectory: AgentBackend.claudePlan.configDirectory(home: home),
                                              toolFolder: nil, shell: "/bin/zsh")
        #expect(env["ANTHROPIC_BASE_URL"] == nil)
        #expect(env["ANTHROPIC_AUTH_TOKEN"] == nil)
        #expect(env["CLAUDE_CONFIG_DIR"] == ClaudeInvocation.configDirectory(home: home))
    }

    @Test("a run's options carry the backend, Claude by default")
    func options() {
        #expect(AgentRunOptions().backend == .claudePlan)
        #expect(AgentRunOptions(backend: .ollama).backend == .ollama)
    }

    @Test("the agent follows Ask: local Ask means a local agent; Claude and ChatGPT mean Claude")
    func followsAsk() {
        #expect(AgentBackend.for(askEngine: .local) == .ollama)
        #expect(AgentBackend.for(askEngine: .claude) == .claudePlan)
        #expect(AgentBackend.for(askEngine: .chatGPT) == .claudePlan)
    }

    @Test("each backend gets a model it can run, whatever was typed in the other field")
    func models() {
        #expect(Settings.agentModel(for: .ollama, claude: "claude-opus-5-5", local: "gemma4:12b", askLocal: "qwen3.5:9b")
                == "gemma4:12b")
        #expect(Settings.agentModel(for: .ollama, claude: "claude-opus-5-5", local: "  ", askLocal: "qwen3.5:9b")
                == "qwen3.5:9b")
        #expect(Settings.agentModel(for: .claudePlan, claude: "claude-sonnet-5-5", local: "", askLocal: "qwen3.5:9b")
                == "claude-sonnet-5-5")
        #expect(Settings.agentModel(for: .claudePlan, claude: "opus", local: "", askLocal: "") == "opus")
        #expect(Settings.agentModel(for: .claudePlan, claude: "opus[1m]", local: "", askLocal: "") == "opus[1m]")
        #expect(Settings.agentModel(for: .claudePlan, claude: "us.anthropic.claude-opus-5-5", local: "", askLocal: "")
                == "us.anthropic.claude-opus-5-5")
        // A local model typed into the Claude field can't run on Claude: the default does.
        #expect(Settings.agentModel(for: .claudePlan, claude: "qwen3.5:9b", local: "", askLocal: "")
                == Settings.defaultAgentModel)
        #expect(Settings.agentModel(for: .claudePlan, claude: "", local: "", askLocal: "") == Settings.defaultAgentModel)
    }

    @Test("a local model saved in the Claude field moves to the local one, once")
    func migration() {
        #expect(Settings.migratedAgentModels(claude: "qwen3.5:9b", local: nil)
                == (claude: Settings.defaultAgentModel, local: "qwen3.5:9b"))
        #expect(Settings.migratedAgentModels(claude: "claude-opus-5-5", local: nil)
                == (claude: "claude-opus-5-5", local: nil))
        #expect(Settings.migratedAgentModels(claude: "sonnet[1m]", local: nil) == (claude: "sonnet[1m]", local: nil))
        #expect(Settings.migratedAgentModels(claude: "qwen3.5:9b", local: "gemma4:12b")
                == (claude: "qwen3.5:9b", local: "gemma4:12b"))
    }

    @Test("local failures say what's wrong with Ollama, not with Claude")
    func failures() {
        #expect(AskError.fromLocalAgent(text: "API Error: Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)",
                                        model: "qwen3.5:9b") == .ollamaNotRunning)
        #expect(AskError.fromLocalAgent(text: "There's an issue with the selected model (gemma9:1b). It may not exist or you may not have access to it.",
                                        model: "gemma9:1b") == .modelMissing("gemma9:1b"))
        #expect(AskError.fromLocalAgent(text: "something else broke", model: "qwen3.5:9b") == .ollama("something else broke"))
    }
}
