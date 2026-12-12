import SwiftUI

/// Settings for Ask on the user's own API key: paste a key and press Save, and LocalFlow
/// works out whose key it is, checks it by reading that provider's model list, keeps it in
/// the Keychain and picks a model (Sonnet when there is one).
struct APIKeySection: View {
    private enum Check: Equatable {
        case idle
        case checking
        case problem(String)
    }

    @ObservedObject private var settings = Settings.shared
    @State private var draft = ""
    @State private var savedKey: String?
    @State private var replacing = false
    @State private var check = Check.idle
    private let store: APIKeyStore = KeychainAPIKeyStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let savedKey, let provider = settings.askAPIProvider, !replacing {
                savedRow(provider: provider, masked: savedKey)
                modelPicker(provider: provider)
            } else {
                keyField
            }
            switch check {
            case .checking:
                Text("Checking the key…").font(.caption).foregroundStyle(.secondary)
            case .problem(let text):
                Text(text).font(.caption).foregroundStyle(.orange)
            case .idle:
                EmptyView()
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task { load() }
    }

    private var keyField: some View {
        HStack {
            SecureField("API key:", text: $draft, prompt: Text("sk-ant-…, sk-…, AIza…"))
                .onSubmit(save)
            Button("Save", action: save)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || check == .checking)
            if replacing {
                Button("Cancel") {
                    replacing = false
                    draft = ""
                    check = .idle
                }
            }
        }
    }

    private func savedRow(provider: APIProvider, masked: String) -> some View {
        HStack {
            Text("\(provider.name) key \(masked)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Replace…") { replacing = true }
            Button("Remove", action: remove)
        }
    }

    private func modelPicker(provider: APIProvider) -> some View {
        let models = settings.askAPIModels.contains(settings.askAPIModel) || settings.askAPIModel.isEmpty
            ? settings.askAPIModels : [settings.askAPIModel] + settings.askAPIModels
        return HStack {
            Picker("Model:", selection: $settings.askAPIModel) {
                ForEach(models, id: \.self) { Text($0).tag($0) }
            }
            Button("Refresh list") { Task { await refreshModels(provider: provider) } }
                .disabled(check == .checking)
        }
    }

    private var caption: String {
        let provider = settings.askAPIProvider?.name ?? "the provider"
        let agent = settings.askAPIProvider == .anthropic
            ? " The agent runs on this key and model too."
            : " The agent stays on your Claude plan (only an Anthropic key can run it)."
        return "Pay as you go on your own key: each question, with its screenshot, is billed to your \(provider) account. "
            + "The key stays in this Mac's Keychain and is sent only to \(provider). Dictation still stays on this Mac."
            + (settings.askAPIProvider == nil ? "" : agent)
    }

    /// The saved key, if any; its provider is read from the key when settings lost it.
    private func load() {
        guard let key = store.key(), let provider = settings.askAPIProvider ?? APIProvider.detect(key: key) else {
            savedKey = nil
            return
        }
        if settings.askAPIProvider == nil { settings.askAPIProvider = provider }
        savedKey = APIProvider.masked(key)
    }

    /// Works out the provider, checks the key against it, and keeps it only if it works.
    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard let provider = APIProvider.detect(key: key) else {
            check = .problem("That doesn't look like an Anthropic, OpenAI, OpenRouter, Google, Groq or xAI key.")
            return
        }
        check = .checking
        Task {
            do {
                let models = try await APIClient.models(provider: provider, key: key)
                guard let model = provider.preferredModel(in: models) else {
                    check = .problem("The key works, but \(provider.name) lists no models for it, so it wasn't saved.")
                    return
                }
                try store.save(key)
                settings.askAPIProvider = provider
                settings.askAPIModels = models
                settings.askAPIModel = model
                draft = ""
                replacing = false
                savedKey = APIProvider.masked(key)
                check = .idle
            } catch {
                check = .problem((error as? AskError)?.message ?? "Couldn't check the key: \(error.localizedDescription)")
            }
        }
    }

    private func refreshModels(provider: APIProvider) async {
        guard let key = store.key() else { return }
        check = .checking
        do {
            settings.askAPIModels = try await APIClient.models(provider: provider, key: key)
            check = .idle
        } catch {
            check = .problem((error as? AskError)?.message ?? "Couldn't read the model list: \(error.localizedDescription)")
        }
    }

    private func remove() {
        do {
            try store.remove()
            settings.askAPIProvider = nil
            settings.askAPIModels = []
            savedKey = nil
            check = .idle
        } catch {
            check = .problem((error as? AskError)?.message ?? error.localizedDescription)
        }
    }
}
