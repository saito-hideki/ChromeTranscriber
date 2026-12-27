import Foundation

/// 文字起こしの表示形式（コピー・保存の形式も兼ねる）
enum DisplayMode: String, CaseIterable, Identifiable {
    /// 確定した行ごとに時刻を付けて並べる（従来の動作）
    case timeline
    /// 時刻を付けず、話の間や文脈の切れ目で段落にまとめる
    case paragraph

    var id: String { rawValue }

    var label: String {
        switch self {
        case .timeline: return "時系列"
        case .paragraph: return "段落"
        }
    }
}

/// 連続する行をまとめた段落
struct TranscriptParagraph: Identifiable, Equatable {
    /// 先頭の行の ID。後から行が増えても変わらない
    let id: UUID
    let text: String
    /// 訳文。訳した行がひとつも無ければ nil
    let translation: String?
    /// まだ訳し終わっていない行が含まれているか
    let isTranslating: Bool
}

/// 確定した行を段落にまとめる。
/// 前から順に決めていくので、行が増えてもすでにできた段落の区切りは変わらない。
enum ParagraphGrouping {
    // 調整用パラメータ（文字数は日本語換算。英数字などは 0.5 文字と数える）
    private static let longPauseSeconds = 3.0    // これ以上声が途切れたら必ず段落を変える
    private static let shortPauseSeconds = 1.0   // 文末でこれ以上途切れ、minLength を超えていたら変える
    private static let minLength = 80.0          // 短い間や話題転換の言葉で区切るのに必要な長さ
    private static let targetLength = 200.0      // これを超えたら次の文末で変える
    private static let maxLength = 400.0         // 文末が見つからなくても変える

    /// 行の頭にあれば話題が変わったとみなす言葉
    private static let topicOpeners = [
        "さて", "ところで", "それでは", "では", "次に", "次は", "続いて", "続きまして", "一方",
        "まとめると", "最後に", "ちなみに", "話は変わ",
        "next,", "now,", "anyway", "moving on", "finally,", "by the way", "in conclusion", "let's move on",
    ]

    /// Whisper は句点を省くことがあるので、よくある文末の形も文の終わりとみなす
    static let sentenceEndings = [
        "です", "ます", "でした", "ました", "ません", "ください", "でしょう", "ましょう",
        "ですね", "ますね", "ですよ", "ますよ", "ですか", "ますか",
    ]

    static func paragraphs(from lines: [TranscriptLine]) -> [TranscriptParagraph] {
        var groups: [[TranscriptLine]] = []
        var length = 0.0
        for line in lines {
            if let previous = groups.last?.last, !startsNewParagraph(line, after: previous, length: length) {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
                length = 0
            }
            length += weightedLength(line.text)
        }
        return groups.map(makeParagraph)
    }

    private static func startsNewParagraph(_ line: TranscriptLine, after previous: TranscriptLine, length: Double) -> Bool {
        let pause = line.speechStart.timeIntervalSince(previous.speechEnd)
        if pause >= longPauseSeconds || length >= maxLength { return true }
        guard endsSentence(previous.text) else { return false }
        if length >= targetLength { return true }
        return length >= minLength && (pause >= shortPauseSeconds || opensTopic(line.text))
    }

    private static func makeParagraph(_ lines: [TranscriptLine]) -> TranscriptParagraph {
        let hasTranslation = lines.contains { !($0.translation ?? "").isEmpty }
        let isTranslating = lines.contains { $0.translation == nil && $0.translationTarget != .none }
        // 訳さなかった行（すでに翻訳先の言語など）は原文で補い、訳文だけでも通して読めるようにする
        let translated = lines.compactMap { line -> String? in
            if let translation = line.translation, !translation.isEmpty { return translation }
            return line.translation == nil && line.translationTarget != .none ? nil : line.text
        }
        return TranscriptParagraph(
            id: lines[0].id,
            text: join(lines.map(\.text)),
            translation: hasTranslation ? join(translated) : nil,
            isTranslating: isTranslating)
    }

    /// 日本語・中国語どうしはそのまま、英語や韓国語など分かち書きする言語の間は空白を入れてつなぐ
    static func join(_ texts: [String]) -> String {
        texts.reduce(into: "") { result, text in
            if let last = result.last, let first = text.first, needsSpace(last, first) { result += " " }
            result += text
        }
    }

    private static func needsSpace(_ left: Character, _ right: Character) -> Bool {
        if ".,!?;:".contains(left) { return true }
        return !isUnspaced(left) && !isUnspaced(right)
    }

    /// 分かち書きしない文字（かな・漢字・全角記号）か
    private static func isUnspaced(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        switch value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }

    private static func weightedLength(_ text: String) -> Double {
        text.reduce(0) { $0 + (isUnspaced($1) ? 1 : 0.5) }
    }

    private static func endsSentence(_ text: String) -> Bool {
        // 閉じかっこの手前にある句点も見る
        let body = text.trimmingCharacters(in: CharacterSet(charactersIn: " 」』）)\"”'’"))
        guard let last = body.last else { return true }
        return "。！？.!?…".contains(last) || sentenceEndings.contains { body.hasSuffix($0) }
    }

    private static func opensTopic(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return topicOpeners.contains { lowered.hasPrefix($0) }
    }
}
