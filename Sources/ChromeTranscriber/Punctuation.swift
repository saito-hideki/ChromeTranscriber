import Foundation

/// Whisper が省いた日本語の句読点を補う。確実なところだけを直し、言葉そのものは変えない。
enum Punctuation {
    /// Whisper は句読点の代わりに空白を書くことがある。
    /// ひらがなの後・日本語の前の空白を、文末の形なら「。」、それ以外は「、」に置き換える。
    /// （「山田 太郎」のような漢字どうしや、英単語の前後の空白はそのまま残す）
    static func replaceSpaces(in text: String) -> String {
        var result = ""
        var pendingSpaces = ""
        for character in text {
            if character == " " || character == "　" {
                pendingSpaces.append(character)
                continue
            }
            if !pendingSpaces.isEmpty {
                if let last = result.last, isHiragana(last), isJapaneseLetter(character) {
                    result += endsLikeSentence(result) ? "。" : "、"
                } else {
                    result += pendingSpaces
                }
                pendingSpaces = ""
            }
            result.append(character)
        }
        return result + pendingSpaces
    }

    /// 「〜です」「〜ました」などで終わっていて句点が無ければ「。」を付ける
    static func closeSentence(_ text: String) -> String {
        endsLikeSentence(text) ? text + "。" : text
    }

    private static func endsLikeSentence(_ text: String) -> Bool {
        ParagraphGrouping.sentenceEndings.contains { text.hasSuffix($0) }
    }

    private static func isHiragana(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x3041...0x309F).contains(value)
    }

    /// かな・漢字（記号は含まない）
    private static func isJapaneseLetter(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x3041...0x309F).contains(value) || (0x30A1...0x30FA).contains(value)
            || (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value)
    }
}
