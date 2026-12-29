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
                .help("確定した行を Mac 内で翻訳して、原文の下に表示します（外部には送信しません）。")

                Spacer()

                Toggle("最前面", isOn: $alwaysOnTop)
                    .toggleStyle(.checkbox)
            }

            HStack(spacing: 8) {
                Text("比較")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("比較するモデル", selection: $controller.comparisonModelID) {
                    Text("比較なし").tag("")
                    ForEach(TranscriptionController.models) { model in
                        Text(model.label).tag(model.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                .disabled(controller.isRunning || controller.isLoadingModel)
                .help("確定した行を2つ目のモデルでも起こし、違う部分を時系列表示で行の下に示します。上と同じモデルを選んだときは比較しません。メモリと処理の負荷が増えます。")
                Spacer()
            }

            HStack(spacing: 8) {
                Text("翻訳エンジン")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("翻訳エンジン", selection: $controller.translationEngine) {
                    ForEach(TranslationEngine.available) { engine in
                        Text(engine.label).tag(engine)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                .help("どれも Mac 内で翻訳します。PLaMo のモデルは初めて使うときにダウンロードします。PLaMo には独自のライセンス（PLaMo コミュニティライセンス）があります。")
                if controller.translationEngine.plamoModel != nil {
                    // Attribution required by the PLaMo Community License
                    Link("Built with PLaMo", destination: TranslationEngine.plamoLicenseURL)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .help("PLaMo コミュニティライセンスを開きます。")
                }
                if let translationStatus = controller.translationStatus {
                    ProgressView().controlSize(.small)
                    Text(translationStatus)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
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
                        ForEach(timelineItems) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(Self.timeFormatter.string(from: item.time))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    if let line = item.line {
                                        if line.isFromSecondModel {
                                            Text("比較モデルの結果で補いました")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                                .help("主のモデルが発言を落としたとみられるため、比較モデルの結果を本文に使っています。")
                                        }
                                        TranscriptEntry(
                                            text: line.text,
                                            translation: line.translation,
                                            isTranslating: line.translation == nil && line.translationTarget != .none)
                                    }
                                    if let comparison = item.comparison {
                                        ComparisonEntry(comparison: comparison)
                                    }
                                }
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
            .onChange(of: timelineItems.last?.comparison) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    /// Lines in order, plus segments where only the second model found text, too little to be used as a line
    private var timelineItems: [TimelineItem] {
        let comparisons = controller.comparisons
        let items = controller.lines.map {
            TimelineItem(id: $0.id, time: $0.time, line: $0, comparison: comparisons[$0.id])
        }
        let lineIDs = Set(items.map(\.id))
        let missed = comparisons.values.filter { $0.main.isEmpty && $0.second != nil && !lineIDs.contains($0.id) }.map {
            TimelineItem(id: $0.id, time: $0.time, line: nil, comparison: $0)
        }
        return missed.isEmpty ? items : (items + missed).sorted { $0.time < $1.time }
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
            if controller.silentSegments > 0 {
                Text("無音扱い \(controller.silentSegments) 区間")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("かすかな音はあったものの、声とみなせるほどの長さや大きさがなく、文字にしなかった区間の数です。一定の雑音や、とても小さい声が含まれます。")
            }
            comparisonSummary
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
                .disabled(controller.lines.isEmpty && controller.partial.isEmpty && controller.comparisons.isEmpty)
        }
        .padding(10)
    }

    @ViewBuilder
    private var comparisonSummary: some View {
        if !controller.comparisons.isEmpty {
            let compared = controller.comparisons.values.filter { $0.second != nil }
            let matching = compared.filter { !$0.isDifferent }.count
            let skipped = controller.comparisons.count - compared.count
            Text("一致 \(matching) / \(compared.count) 行" + (skipped > 0 ? "（省略 \(skipped)）" : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("2つのモデルの結果が一致した行と、比較した行の数です。句読点・空白・全角半角・大文字小文字の違いは無視します。省略は、処理が追いつかない、またはエラーのため比較しなかった行です。")
            if controller.isComparing {
                ProgressView().controlSize(.mini)
                    .help("比較中です。")
            }
            Button("比較を保存…", systemImage: "arrow.left.arrow.right.square", action: controller.saveComparison)
                .labelStyle(.iconOnly)
                .help("2つのモデルで結果が違った行だけをテキストに保存します。")
        }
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

/// A transcript line, or a segment the main model dropped (line is nil)
private struct TimelineItem: Identifiable {
    let id: UUID
    let time: Date
    let line: TranscriptLine?
    let comparison: ModelComparison?
}

/// Where the second model differs from the main one. Shows nothing when they match.
private struct ComparisonEntry: View {
    let comparison: ModelComparison

    var body: some View {
        if let diff = comparison.diff {
            if !diff.isMatch {
                VStack(alignment: .leading, spacing: 2) {
                    // Without this, words missing from the second result would not be visible
                    if diff.first.contains(where: \.isDifferent) || comparison.main.isEmpty {
                        row("主", diff.first)
                    }
                    row("比較", diff.second)
                }
            }
        } else {
            Text("比較を省略しました")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func row(_ label: String, _ segments: [TextDiff.Segment]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.tertiary)
            Text(segments.isEmpty ? "（文字なし）" : Self.highlighted(segments))
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func highlighted(_ segments: [TextDiff.Segment]) -> AttributedString {
        segments.reduce(into: AttributedString()) { result, segment in
            var part = AttributedString(segment.text)
            if segment.isDifferent { part.backgroundColor = Color.yellow.opacity(0.35) }
            result += part
        }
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
