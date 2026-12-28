import SwiftUI
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

/// Language to translate into. The translation runs on this Mac with the engine chosen in
/// TranslationEngine, so neither audio nor text leaves the Mac.
enum TranslationTarget: String, CaseIterable, Identifiable {
    case none
    case japanese
    case english
    case chineseSimplified
    case korean
    case french
    case german
    case spanish

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "翻訳なし"
        case .japanese: return "日本語に翻訳"
        case .english: return "英語に翻訳"
        case .chineseSimplified: return "中国語（簡体）に翻訳"
        case .korean: return "韓国語に翻訳"
        case .french: return "フランス語に翻訳"
        case .german: return "ドイツ語に翻訳"
        case .spanish: return "スペイン語に翻訳"
        }
    }

    /// 翻訳エンジンに渡す言語コード（翻訳なしは nil）
    var languageCode: String? {
        switch self {
        case .none: return nil
        case .japanese: return "ja"
        case .english: return "en"
        case .chineseSimplified: return "zh-Hans"
        case .korean: return "ko"
        case .french: return "fr"
        case .german: return "de"
        case .spanish: return "es"
        }
    }

    /// 同じ言語かどうかの判定用（"zh-Hans" → "zh"）
    var baseLanguageCode: String? {
        languageCode.map { String($0.prefix(2)) }
    }
}

/// What translates the finalized lines. Every engine runs on this Mac.
enum TranslationEngine: String, CaseIterable, Identifiable {
    /// Apple's Translation framework (macOS 15 or later)
    case apple
    case plamo2B
    case plamo8B

    var id: String { rawValue }

    var label: String {
        switch self {
        case .apple: return "Apple翻訳"
        case .plamo2B: return "PLaMo 3 2B（約1.8GB）"
        case .plamo8B: return "PLaMo 3 8B（約5.3GB・高精度）"
        }
    }

    /// The PLaMo model to load. nil for Apple's translation.
    var plamoModel: PlamoModel? {
        switch self {
        case .apple: return nil
        case .plamo2B: return .translate2B
        case .plamo8B: return .translate8B
        }
    }

    /// Whether this Mac can use the engine
    var isSupported: Bool {
        guard self == .apple else { return true }
        #if canImport(Translation)
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }

    static let plamoLicenseURL = URL(string: "https://huggingface.co/pfnet/plamo-3-translate-2b-GGUF/blob/main/LICENSE/ja")!

    static var available: [TranslationEngine] {
        allCases.filter(\.isSupported)
    }
}

/// 翻訳の設定（TranslationSession.Configuration）の置き場。
/// Command Line Tools だけの環境では SwiftUI の @State（マクロ版）がビルドできないため、
/// @StateObject で持てる箱にしている。型は macOS 15 以降にしかないので Any で保持する。
final class TranslationConfigurationBox: ObservableObject {
    @Published var value: Any?
}

/// 確定した行を順に翻訳して controller に書き戻す。macOS 14 では PLaMo だけが動く。
struct LiveTranslationModifier: ViewModifier {
    @ObservedObject var controller: TranscriptionController
    @StateObject private var configurationBox = TranslationConfigurationBox()

    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content
                .modifier(PlamoTranslationTask(controller: controller))
                .modifier(LiveTranslationTask(controller: controller, configurationBox: configurationBox))
        } else {
            content.modifier(PlamoTranslationTask(controller: controller))
        }
        #else
        content.modifier(PlamoTranslationTask(controller: controller))
        #endif
    }
}

/// Translates waiting lines one by one until the task is cancelled. Shared by all engines.
@MainActor
private func translateLines(
    of controller: TranscriptionController,
    with translate: @MainActor (TranscriptLine) async throws -> String
) async {
    var reportedError = false
    while !Task.isCancelled {
        guard let line = controller.nextLineToTranslate() else {
            try? await Task.sleep(for: .milliseconds(300))
            continue
        }
        // すでに翻訳先と同じ言語の行は訳さない（日本語＋英語モードで日本語に訳す場合など）
        if dominantLanguage(of: line.text) == line.translationTarget.baseLanguageCode {
            controller.setTranslation("", for: line.id)
            continue
        }
        do {
            let translated = try await translate(line).trimmingCharacters(in: .whitespacesAndNewlines)
            controller.setTranslation(translated == line.text ? "" : translated, for: line.id)
        } catch {
            if Task.isCancelled { break }
            controller.setTranslation("", for: line.id)
            // 同じエラーを行ごとに出し続けないよう、1回だけ表示する
            if !reportedError {
                reportedError = true
                controller.errorMessage = "翻訳できませんでした: \(error.localizedDescription)"
            }
        }
    }
}

private func dominantLanguage(of text: String) -> String? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let code = recognizer.dominantLanguage?.rawValue else { return nil }
    return String(code.prefix(2))
}

/// Translates with PLaMo while a PLaMo engine and a target language are selected.
/// The model lives only as long as the task, so switching away frees its memory.
private struct PlamoTranslationTask: ViewModifier {
    @ObservedObject var controller: TranscriptionController

    private static let historyLines = 2

    private var model: PlamoModel? {
        controller.translationTarget == .none ? nil : controller.translationEngine.plamoModel
    }

    func body(content: Content) -> some View {
        content.task(id: model) { await run(model) }
    }

    @MainActor
    private func run(_ model: PlamoModel?) async {
        // Taking over the status also silences the task this one replaces, which may still be ending
        let owner = UUID()
        controller.beginTranslationStatus(model == nil ? nil : Self.loadingStatus, owner: owner)
        guard let model else { return }

        let controller = self.controller
        let percent = PercentTracker()
        do {
            let translator = try await PlamoTranslator.load(model) { fraction in
                guard let value = percent.advance(to: fraction) else { return }
                Task { @MainActor in
                    controller.updateTranslationStatus(
                        value < 100 ? "PLaMo をダウンロード中 \(value)%" : Self.loadingStatus, owner: owner)
                }
            }
            controller.endTranslationStatus(owner: owner)
            await translateLines(of: controller) { line in
                try await translator.translate(
                    line.text,
                    from: controller.translationSourceCode,
                    to: line.translationTarget.languageCode ?? "",
                    history: Self.history(before: line, in: controller.lines))
            }
        } catch {
            controller.endTranslationStatus(owner: owner)
            if Task.isCancelled { return }
            controller.errorMessage = "PLaMo を使えません: \(error.localizedDescription)"
            // Lines keep coming in, so mark them until the engine or the target changes
            while !Task.isCancelled {
                while let line = controller.nextLineToTranslate() {
                    controller.setTranslation("", for: line.id)
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private static let loadingStatus = "PLaMo を読み込み中"

    /// The translated lines among the two directly before `line`, so that wording stays consistent
    private static func history(before line: TranscriptLine, in lines: [TranscriptLine]) -> [PlamoTranslator.Pair] {
        guard let index = lines.lastIndex(where: { $0.id == line.id }) else { return [] }
        return lines[..<index].suffix(historyLines).compactMap { earlier in
            guard earlier.translationTarget == line.translationTarget,
                  let translation = earlier.translation, !translation.isEmpty else { return nil }
            return PlamoTranslator.Pair(source: earlier.text, translation: translation)
        }
    }
}

/// Turns download progress, reported on any thread, into whole percents that only go up
private final class PercentTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    /// The new percent, or nil if it has not gone up since the last call
    func advance(to fraction: Double) -> Int? {
        lock.lock(); defer { lock.unlock() }
        let value = Int(fraction * 100)
        guard value > last else { return nil }
        last = value
        return value
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct LiveTranslationTask: ViewModifier {
    @ObservedObject var controller: TranscriptionController
    @ObservedObject var configurationBox: TranslationConfigurationBox

    private var configuration: TranslationSession.Configuration? {
        configurationBox.value as? TranslationSession.Configuration
    }

    func body(content: Content) -> some View {
        content
            // 初回は必要な言語のダウンロード確認がシステムから表示される
            .translationTask(configuration) { session in
                await translateLines(of: controller) { line in
                    try await session.translate(line.text).targetText
                }
            }
            .onAppear { updateConfiguration() }
            .onChange(of: controller.translationTarget) { updateConfiguration() }
            .onChange(of: controller.translationEngine) { updateConfiguration() }
            .onChange(of: controller.languageMode) { updateConfiguration() }
    }

    private func updateConfiguration() {
        guard controller.translationEngine == .apple, let code = controller.translationTarget.languageCode else {
            configurationBox.value = nil
            return
        }
        // 「日本語のみ」「英語のみ」なら翻訳元を固定、それ以外は翻訳側で自動判定
        let source = controller.translationSourceCode.map { Locale.Language(identifier: $0) }
        configurationBox.value = TranslationSession.Configuration(source: source, target: Locale.Language(identifier: code))
    }
}
#endif
