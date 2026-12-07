import Foundation

/// "Annulla e continua": recover from a mistake and carry on from the same place, in one gesture.
///
/// The problem this solves. Correcting a single wrong group today costs a trip to Correggi,
/// an Undo, and a walk back to the groups page — four or five fixations, and the user has to
/// remember where they were. For a mistaken character in a word of six, that is most of the
/// word again. The audit asked for the count of fixations needed to correct and continue,
/// which is the right unit: the thing being optimised is not clicks, it is fixations.
///
/// The model is a small explicit stack of composition states rather than a text diff. Each
/// state is (text, pending groups, page). Undo pops; **Continua** restores the state *and* the
/// page, so the user lands exactly where they were. Nothing is inferred from the text, which
/// matters because the text alone cannot say which group was being typed.
public struct RecoveryStack {

    public struct State: Equatable, Sendable {
        public var text: String
        /// The T9 groups chosen so far for the word in progress.
        public var evidence: [[Double]]
        /// Page the user was on when the state was captured.
        public var page: String
        /// Tile that produced the state, so the user can see which one is being undone.
        public var label: String

        public init(text: String, evidence: [[Double]], page: String, label: String) {
            self.text = text
            self.evidence = evidence
            self.page = page
            self.label = label
        }
    }

    /// Bounded so a long session cannot grow without limit. Twenty states is far more than
    /// anyone undoes in practice and small enough to keep in memory next to the composition.
    public static let maximumDepth = 20

    public private(set) var states: [State] = []
    /// Set when the user undoes something: the state they came from, offered as "Continua".
    public private(set) var resumable: State?

    public init() {}

    public var canUndo: Bool { !states.isEmpty }
    public var canResume: Bool { resumable != nil }
    public var depth: Int { states.count }

    public mutating func record(_ state: State) {
        // Recording the same state twice would make Undo appear to do nothing.
        if let last = states.last,
           last.text == state.text, last.page == state.page, last.evidence == state.evidence {
            return
        }
        states.append(state)
        if states.count > Self.maximumDepth { states.removeFirst(states.count - Self.maximumDepth) }
        // A new action replaces any pending resume: the user has moved on.
        resumable = nil
    }

    /// Pops the previous state and remembers the current one as resumable.
    public mutating func undo(current: State) -> State? {
        guard let previous = states.popLast() else { return nil }
        resumable = current
        return previous
    }

    /// The gesture that makes the feature worth having: one action returns to where the user
    /// was, without walking back through pages.
    public mutating func resume() -> State? {
        guard let state = resumable else { return nil }
        resumable = nil
        return state
    }

    public mutating func clear() {
        states.removeAll()
        resumable = nil
    }
}

/// What the two recovery tiles should say, given the stack. Kept out of the view so the
/// wording can be asserted in tests: a tile that says "Annulla" while doing "Continua" is a
/// bug that only ever shows up in front of a user.
public enum RecoveryPresentation {
    public struct Tiles: Equatable, Sendable {
        public var undoTitle: String
        public var undoEnabled: Bool
        public var undoHint: String
        public var continueTitle: String
        public var continueEnabled: Bool
        public var continueHint: String
    }

    public static func tiles(for stack: RecoveryStack) -> Tiles {
        Tiles(
            undoTitle: "Annulla",
            undoEnabled: stack.canUndo,
            undoHint: stack.states.last.map { "Torna prima di \($0.label)" } ?? "Niente da annullare",
            continueTitle: "Continua",
            continueEnabled: stack.canResume,
            continueHint: stack.resumable.map { "Riprendi da \($0.page == "dense" ? "questo punto" : $0.page)" }
                ?? "Annulla per poter riprendere"
        )
    }
}