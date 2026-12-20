// Testi del verdetto che non dipendono dallo stato dello store (solo Foundation): li provano
// tests/swift/run.sh. CouncilStore li espone con gli stessi nomi di prima (verdictParts, plainVerdict).

import Foundation

enum VerdictText {
    /// Separatore del motore tra verdetto e sintesi del dibattito (`DEBATE_MARKER` in `prompts.ts`).
    static let debateMarker = "<!-- dibattito -->"

    /// Verdetto e sintesi del dibattito (nil nei verdetti senza separatore, es. quelli vecchi).
    static func parts(_ text: String) -> (verdict: String, debate: String?) {
        guard let r = text.range(of: debateMarker) else { return (text, nil) }
        let debate = text[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (text[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines), debate.isEmpty ? nil : debate)
    }

    /// Verdetto da copiare o esportare: il separatore diventa un titolo leggibile (`heading`, già tradotto).
    static func plain(_ text: String, heading: String) -> String {
        text.replacingOccurrences(of: debateMarker, with: "---\n\n**" + heading + "**")
    }
}
