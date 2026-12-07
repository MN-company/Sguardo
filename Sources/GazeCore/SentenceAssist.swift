import Foundation

/// Local, auditable sentence assistance. It never generates text: it ranks the existing
/// lexicon with the bigram context of the last committed word and the partial T9 evidence,
/// then exposes the ranking as suggestions the user confirms with a gaze.
///
/// Turning it off only removes the prediction tile from the keyboard; the decoder itself is
/// the same auditable table used everywhere else, with no network and no rewriting.
public struct SentenceAssist {
    public static let visibleSuggestionCount = 2

    public struct Context: Sendable {
        /// Letters already composed but not yet turned into a suggestion.
        public var partialWord: String
        /// Last committed word, lowercased.
        public var previousWord: String

        public init(partialWord: String = "", previousWord: String = "") {
            self.partialWord = partialWord
            self.previousWord = previousWord
        }
    }

    public static func suggestions(
        evidence: [[Double]], context: Context, limit: Int = visibleSuggestionCount
    ) -> [String] {
        // Lexicon reads the last word of its `context` string, so hand it the committed
        // word. A partial word alone carries no bigram; it already appears in the evidence.
        let words = Lexicon.suggestions(evidence, context: context.previousWord)
        // A next-word prediction is a word, not a one-letter article fragment that costs a
        // whole fixation to confirm. Single letters stay available in Lettera esatta.
        let filtered = evidence.isEmpty ? words.filter { $0.count >= 2 } : words
        return Array(filtered.prefix(max(0, limit)))
    }

    /// Builds the decoder context from the composed text.
    public static func context(for text: String, partialWord: String) -> Context {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return Context(partialWord: partialWord, previousWord: words.last.map(String.init) ?? "")
    }
}
