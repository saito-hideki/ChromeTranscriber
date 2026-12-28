import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var controller: TranscriptionController
    @AppStorage("alwaysOnTop") private var alwaysOnTop = false

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            footer
        }
        .modifier(LiveTranslationModifier(controller: controller))
        .onAppear { applyWindowLevel() }
        .onChange(of: alwaysOnTop) { applyWindowLevel() }
    }

    // MARK: - ヘッダー

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button(action: controller.toggle) {
                    Label(controller.isRunning ? "停止" : "開始",
                          systemImage: controller.isRunning ? "stop.fill" : "record.circle")
                        .frame(minWidth: 70)
                }
                .keyboardShortcut(.space, modifiers: [.command])
                .buttonStyle(.borderedProminent)
                .tint(controller.isRunning ? .red : .accentColor)
                .disabled(controller.isLoadingModel)

                Picker("モデル", selection: $controller.modelID) {
                    ForEach(TranscriptionController.models) { model in
                        Text(model.label).tag(model.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                .disabled(controller.isRunning || controller.isLoadingModel)

                Picker("言語", selection: $controller.languageMode) {
                    ForEach(LanguageMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 150)
                .help("日本語＋英語: 英語の部分も英語のまま残します。自動判定: 区間ごとに言語を判定します。英語のみ: 英語の動画向けです。")

                Picker("翻訳", selection: $controller.translationTarget) {
                    ForEach(TranslationTarget.allCases) { target in
                        Text(target.label).tag(target)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 170)
                .disabled(!TranslationTarget.isSupported)
                .help(TranslationTarget.isSupported
                      ? "確定した行を Mac 内で翻訳して、原文の下に表示します（外部には送信しません）。"
                      : "翻訳には macOS 15 以降が必要です。")

                Spacer()

                Toggle("最前面", isOn: $alwaysOnTop)
                    .toggleStyle(.checkbox)
            }

            HStack(spacing: 8) {
                if controller.isLoadingModel {
                    ProgressView().controlSize(.small)
                } else {
                    Circle()
                        .fill(controller.isRunning ? Color.red : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                }
                Text(controller.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if controller.isRunning && controller.backlogSeconds >= controller.lagWarningSeconds {
                    Label("処理が約\(Int(controller.backlogSeconds))秒遅れています", systemImage: "tortoise")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .help("音声に処理が追いついていません。軽いモデルに切り替えると改善します。")
                }
                Spacer()
                if controller.isRunning {
                    LevelMeter(level: controller.level)
                        .frame(width: 100, height: 6)
                }
                Picker("表示形式", selection: $controller.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("時系列: 確定した行ごとに時刻を付けて表示します。段落: 時刻を付けず、話の間や文脈の切れ目でまとめます。コピーと保存も同じ形式になります。")
            }

            if let error = controller.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
    }

    // MARK: - 文字起こし本文

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if controller.lines.isEmpty && controller.partial.isEmpty {
                        Text(controller.isRunning
                             ? "Chrome で動画を再生すると、ここに文字起こしが表示されます。"
                             : "「開始」を押してから Chrome で動画を再生してください。")
                            .foregroundStyle(.secondary)
                            .padding(.top, 20)
                    }

                    switch controller.displayMode {
                    case .timeline:
                        ForEach(controller.lines) { line in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(Self.timeFormatter.string(from: line.time))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                TranscriptEntry(
                                    text: line.text,
                                    translation: line.translation,
                                    isTranslating: line.translation == nil && line.translationTarget != .none)
                            }
                        }
                    case .paragraph:
                        ForEach(controller.paragraphs) { paragraph in
                            TranscriptEntry(
                                text: paragraph.text,
                                translation: paragraph.translation,
                                isTranslating: paragraph.isTranslating)
                                .lineSpacing(4)
                                .padding(.bottom, 8)
                        }
                    }

                    if !controller.partial.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            if controller.displayMode == .timeline {
                                Text("…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .leading)
                            }
                            Text(controller.partial)
                                .foregroundStyle(.secondary)
                                .italic()
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(12)
            }
            .onChange(of: controller.lines.count) {
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: controller.partial) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: controller.displayMode) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: controller.lines.last?.translation) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    // MARK: - フッター

    private var footer: some View {
        HStack {
            Text(controller.displayMode == .timeline
                 ? "\(controller.lines.count) 行"
                 : "\(controller.paragraphs.count) 段落")
                .font(.caption)
                .foregroundStyle(.secondary)
            if controller.droppedSegments > 0 {
                Text("空振り \(controller.droppedSegments) 区間")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("音は鳴っていたのに文字にならなかった区間の数です。詳しくはターミナルで log stream --predicate 'subsystem == \"ChromeTranscriber\"' を実行すると見られます。")
            }
            Text(AppVersion.display)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .help("バージョンとビルドID")
            Spacer()
            Button("コピー", systemImage: "doc.on.doc", action: controller.copyAll)
                .disabled(controller.lines.isEmpty)
            Button("保存…", systemImage: "square.and.arrow.down", action: controller.save)
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(controller.lines.isEmpty)
            Button("クリア", systemImage: "trash", action: controller.clear)
                .disabled(controller.lines.isEmpty && controller.partial.isEmpty)
        }
        .padding(10)
    }

    private func applyWindowLevel() {
        DispatchQueue.main.async {
            for window in NSApp.windows where window.isVisible {
                window.level = alwaysOnTop ? .floating : .normal
            }
        }
    }
}

/// 原文と、その下に添える訳文
struct TranscriptEntry: View {
    let text: String
    let translation: String?
    let isTranslating: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text)
                .font(.body)
                .textSelection(.enabled)
            if let translation, !translation.isEmpty {
                Text(translation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if isTranslating {
                Text("翻訳中…")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(Color.green)
                    .frame(width: geo.size.width * CGFloat(max(0, min(1, level))))
            }
        }
        .animation(.linear(duration: 0.2), value: level)
    }
}
