import Foundation

/// Result of transcribing one segment with the second model
struct ModelComparison: Identifiable, Equatable {
    /// ID of the transcript line, or a new ID when the main model dropped the segment
    let id: UUID
    let time: Date
    let mainLabel: String
    let secondLabel: String
    /// Empty when the main model produced no text
    let main: String
    /// nil when the comparison was skipped
    let second: String?
    let diff: TextDiff.Result?

    init(id: UUID, time: Date, mainLabel: String, secondLabel: String, main: String, second: String?) {
        self.id = id
        self.time = time
        self.mainLabel = mainLabel
        self.secondLabel = secondLabel
        self.main = main
        self.second = second
        diff = second.map { TextDiff.compare(main, $0) }
    }

    var isDifferent: Bool { diff.map { !$0.isMatch } ?? false }

    /// Text file listing only the segments where the two models differ
    static func report(_ comparisons: [ModelComparison]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let compared = comparisons.filter { $0.second != nil }
        let different = compared.filter(\.isDifferent).sorted { $0.time < $1.time }
        let summary = "比較した行: \(compared.count) / 一致: \(compared.count - different.count)"
            + " / 相違: \(different.count) / 比較省略: \(comparisons.count - compared.count)"
        let entries = different.map { item in
            """
            [\(formatter.string(from: item.time))]
            主 \(item.mainLabel): \(item.main.isEmpty ? "（文字なし）" : item.main)
            比較 \(item.secondLabel): \(item.second.flatMap { $0.isEmpty ? nil : $0 } ?? "（文字なし）")
            """
        }
        return ([summary] + entries).joined(separator: "\n\n") + "\n"
    }
}

/// A segment waiting to be transcribed by the second model
struct ComparisonJob {
    var id: UUID
    let time: Date
    let speechStart: Date
    let speechEnd: Date
    let samples: [Float]
    /// Seconds of sound in the samples
    let voiced: Double
    /// Empty when the main model produced no text
    var main: String
    /// The main model's text is far too short for the amount of sound
    let isSparse: Bool
    let endsSentence: Bool
    let mode: LanguageMode

    /// The main model lost speech, so the second model's text may replace it
    var needsRescue: Bool { main.isEmpty || isSparse }
}
