import Foundation

/// One finished question and answer, shown above the newest one.
struct AnswerTurn: Equatable, Identifiable, Sendable {
    let id: UUID
    let question: String
    let answer: String

    /// Everything said so far in the chat the next question joins.
    static func earlier(in chat: AskChat?) -> [AnswerTurn] {
        (chat?.turns ?? []).map { AnswerTurn(id: $0.id, question: $0.question, answer: $0.answer) }
    }
}

/// What the answer window is showing.
enum AnswerStyle: Equatable, Sendable {
    /// The chat so far with the newest answer under it, and a box to carry on in.
    case conversation
    /// One question and its answer, nothing else (zero memory).
    case single
}

/// How tall the conversation is in the answer window. It fits what's said up to
/// `fitLimit` until the grabber is dragged; from then on it's the height it was left at.
enum TranscriptHeight {
    static let minimum: CGFloat = 120
    /// Taller conversations scroll, until the window is dragged taller.
    static let fitLimit: CGFloat = 380
    /// Room the rest of the window needs: its header, the box and the margins.
    static let chrome: CGFloat = 260
    /// How far one press of an arrow key moves it for VoiceOver.
    static let step: CGFloat = 60

    /// Pulled up it grows, pushed down it shrinks, by as far as the pointer went.
    static func dragged(from height: CGFloat, pointerStart: CGFloat, pointer: CGFloat, limit: CGFloat) -> CGFloat {
        clamped(height + (pointer - pointerStart), limit: limit)
    }

    /// The tallest it can be on a screen with this much visible height.
    static func limit(visibleHeight: CGFloat) -> CGFloat {
        max(minimum, visibleHeight - chrome)
    }

    /// A height saved earlier, if one was (0 means it was never dragged).
    static func saved(_ value: Double, limit: CGFloat) -> CGFloat? {
        value > 0 ? clamped(CGFloat(value), limit: limit) : nil
    }

    static func clamped(_ height: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(height, minimum), max(limit, minimum))
    }
}
