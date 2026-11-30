import AppKit
import Foundation
import SwiftUI
import Testing
@testable import LocalFlow

@MainActor
@Suite("Ask's model: Opus, Sonnet or Haiku, picked in the box")
struct AskModelPickerTests {
    private final class Saved {
        var pick: AskModelPick
        var saves: [AskClaudeModel] = []
        init(_ pick: AskModelPick) { self.pick = pick }
    }

    private func store(_ saved: Saved) -> AskModelStore {
        AskModelStore(load: { saved.pick }, save: {
            saved.saves.append($0)
            saved.pick.model = $0
        })
    }

    @Test("the three models are the 5.5 ones")
    func models() {
        #expect(AskClaudeModel.allCases.map(\.rawValue) == ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"])
        #expect(AskClaudeModel.allCases.map(\.label) == ["Opus", "Sonnet", "Haiku"])
        #expect(AskClaudeModel(rawValue: AskEngine.claude.defaultModel) == .sonnet)
        for model in AskClaudeModel.allCases {
            #expect(model.help.contains("5.5"))
            #expect(AskTool.isValidModel(model.rawValue))
        }
    }

    @Test("the box shows the model in use when Claude answers Ask")
    func showsThePick() {
        let saved = Saved(AskModelPick(shows: true, model: .sonnet))
        let model = ComposerModel()
        let keeper = AskModelKeeper(model: model, store: store(saved))

        #expect(model.picksModel)
        #expect(model.claudeModel == .sonnet)
        #expect(saved.saves.isEmpty) // showing it isn't picking it
        _ = keeper
    }

    @Test("picking a model saves it and closes the chip; picking the same one again saves nothing")
    func pickSaves() {
        let saved = Saved(AskModelPick(shows: true, model: .sonnet))
        let model = ComposerModel()
        let keeper = AskModelKeeper(model: model, store: store(saved))
        model.isPickingModel = true

        model.pick(.opus)

        #expect(saved.saves == [.opus])
        #expect(model.claudeModel == .opus)
        #expect(!model.isPickingModel)

        model.isPickingModel = true
        model.pick(.opus)
        #expect(saved.saves == [.opus])
        #expect(!model.isPickingModel)
        _ = keeper
    }

    @Test("with another engine answering there's no model to pick in the box")
    func hiddenForOtherEngines() {
        let saved = Saved(AskModelPick(shows: false, model: nil))
        let model = ComposerModel()
        let keeper = AskModelKeeper(model: model, store: store(saved))

        #expect(!model.picksModel)
        #expect(model.claudeModel == nil)
        _ = keeper
    }

    @Test("a model typed in Settings that isn't one of the three shows as none picked, and isn't overwritten")
    func customModel() {
        let saved = Saved(AskModelPick(shows: true, model: nil))
        let model = ComposerModel()
        let keeper = AskModelKeeper(model: model, store: store(saved))

        #expect(model.picksModel)
        #expect(model.claudeModel == nil)
        #expect(saved.saves.isEmpty)
        _ = keeper
    }

    @Test("each time the box opens it rereads the model, since Settings can change in between")
    func refreshRereads() {
        let saved = Saved(AskModelPick(shows: true, model: .sonnet))
        let model = ComposerModel()
        let keeper = AskModelKeeper(model: model, store: store(saved))
        model.isPickingModel = true
        saved.pick = AskModelPick(shows: true, model: .haiku)

        keeper.refresh()

        #expect(model.claudeModel == .haiku)
        #expect(!model.isPickingModel)
        #expect(saved.saves.isEmpty)

        saved.pick = AskModelPick(shows: false, model: nil)
        keeper.refresh()
        #expect(!model.picksModel)
    }

    @Test("a fresh box closes the chip and keeps the model")
    func resetClosesTheChip() {
        let model = ComposerModel()
        model.picksModel = true
        model.claudeModel = .opus
        model.isPickingModel = true

        model.reset(mode: .typing)

        #expect(!model.isPickingModel)
        #expect(model.claudeModel == .opus && model.picksModel)
    }
}

@MainActor
@Suite("Ask's model chip: drawn in the box")
struct AskModelChipRenderTests {
    /// The Ask window at its real size with the chip closed or open, in plain and
    /// screenshot mode. Saved when LOCALFLOW_SNAPSHOT_DIR is set.
    @Test("the box keeps its size with the model chip closed or open", arguments: [
        (false, false), (false, true), (true, false), (true, true),
    ])
    func boxKeepsItsSize(isPicking: Bool, screenshotMode: Bool) throws {
        let model = ComposerModel()
        model.mode = .typing
        model.picksModel = true
        model.claudeModel = .sonnet
        model.isPickingModel = isPicking
        model.screenshotMode = screenshotMode
        let renderer = ImageRenderer(content: AskComposerView(model: model))
        renderer.scale = 2

        let image = try #require(renderer.nsImage)

        #expect(image.size == AskComposerView.size)
        if let dir = ProcessInfo.processInfo.environment["LOCALFLOW_SNAPSHOT_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let name = "ask-model-\(isPicking ? "open" : "closed")-\(screenshotMode ? "selection" : "screen").png"
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
    }
}
