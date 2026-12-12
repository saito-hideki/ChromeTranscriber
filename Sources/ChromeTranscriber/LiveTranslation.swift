import SwiftUI
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

/// 翻訳先の言語。翻訳は Apple のオンデバイス翻訳（Translation フレームワーク、macOS 15 以降）で行い、
/// 音声も文字も外部には送らない。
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

    /// Translation フレームワークに渡す言語コード（翻訳なしは nil）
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

    /// この Mac でオンデバイス翻訳が使えるか
    static var isSupported: Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }
}

/// 翻訳の設定（TranslationSession.Configuration）の置き場。
/// Command Line Tools だけの環境では SwiftUI の @State（マクロ版）がビルドできないため、
/// @StateObject で持てる箱にしている。型は macOS 15 以降にしかないので Any で保持する。
final class TranslationConfigurationBox: ObservableObject {
    @Published var value: Any?
}

/// 確定した行を順に翻訳して controller に書き戻す。macOS 14 では何もしない。
struct LiveTranslationModifier: ViewModifier {
    @ObservedObject var controller: TranscriptionController
    @StateObject private var configurationBox = TranslationConfigurationBox()

    @ViewBuilder
    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.modifier(LiveTranslationTask(controller: controller, configurationBox: configurationBox))
        } else {
            content
        }
        #else
        content
        #endif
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
                await translateLoop(session)
            }
            .onAppear { updateConfiguration() }
            .onChange(of: controller.translationTarget) { updateConfiguration() }
            .onChange(of: controller.languageMode) { updateConfiguration() }
    }

    private func updateConfiguration() {
        guard let code = controller.translationTarget.languageCode else {
            configurationBox.value = nil
            return
        }
        // 「日本語のみ」「英語のみ」なら翻訳元を固定、それ以外は翻訳側で自動判定
        let source = controller.translationSourceCode.map { Locale.Language(identifier: $0) }
        configurationBox.value = TranslationSession.Configuration(source: source, target: Locale.Language(identifier: code))
    }

    @MainActor
    private func translateLoop(_ session: TranslationSession) async {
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
                let response = try await session.translate(line.text)
                let translated = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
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
}
#endif
