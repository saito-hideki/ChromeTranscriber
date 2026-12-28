import Foundation

/// Compares two transcripts of the same audio. Pure functions only.
/// Punctuation, whitespace, full/half width and letter case are ignored.
enum TextDiff {
    struct Segment: Equatable {
        var text: String
        var isDifferent: Bool
    }

    struct Result: Equatable {
        /// Both texts in full, split where the "different" flag changes
        let first: [Segment]
        let second: [Segment]

        var isMatch: Bool {
            !first.contains(where: \.isDifferent) && !second.contains(where: \.isDifferent)
        }
    }

    static func compare(_ first: String, _ second: String) -> Result {
        let firstUnits = units(of: first)
        let secondUnits = units(of: second)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in secondUnits.map(\.key).difference(from: firstUnits.map(\.key)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(firstUnits[offset].position)
            case .insert(let offset, _, _): inserted.insert(secondUnits[offset].position)
            }
        }
        return Result(first: segments(of: first, different: removed),
                      second: segments(of: second, different: inserted))
    }

    /// A normalized character and the position of the original character it came from
    private struct Unit {
        let key: Character
        let position: Int
    }

    /// Punctuation that carries meaning, so it still counts as a difference
    private static let meaningfulPunctuation: Set<Character> = ["%", "&", "#", "@"]

    private static func units(of text: String) -> [Unit] {
        let all = text.enumerated().flatMap { position, character in
            // NFKC folds full/half width forms
            String(character).precomposedStringWithCompatibilityMapping.lowercased()
                .map { Unit(key: $0, position: position) }
        }
        return all.indices.filter { index in
            let key = all[index].key
            // Keep a decimal point: "3.5" and "35" are different
            if key == ".", index > 0, index + 1 < all.count,
               all[index - 1].key.isNumber, all[index + 1].key.isNumber { return true }
            return !isIgnorable(key)
        }.map { all[$0] }
    }

    private static func isIgnorable(_ character: Character) -> Bool {
        if meaningfulPunctuation.contains(character) { return false }
        return character.isWhitespace || character.isPunctuation || character == "~"
    }

    private static func segments(of text: String, different: Set<Int>) -> [Segment] {
        text.enumerated().reduce(into: []) { result, item in
            let isDifferent = different.contains(item.offset)
            if result.last?.isDifferent == isDifferent {
                result[result.count - 1].text.append(item.element)
            } else {
                result.append(Segment(text: String(item.element), isDifferent: isDifferent))
            }
        }
    }
}
