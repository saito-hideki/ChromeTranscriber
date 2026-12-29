import Foundation
import AppKit
import WhisperKit
import os

struct TranscriptLine: Identifiable, Equatable {
    let id = UUID()
    let time: Date
    let text: String
    /// 前後の無音を除いて、実際に声（音）が鳴っていた範囲。段落の区切りの判定に使う
    let speechStart: Date
    let speechEnd: Date
    /// 確定した時点の翻訳先（翻訳なしなら .none）
    var translationTarget: TranslationTarget = .none
    /// 訳文。nil は未翻訳、空文字は「訳さない／訳せなかった」
    var translation: String?
    /// The text came from the second model because the main one lost speech
    var isFromSecondModel = false
}

/// キャプチャ用キューとメインスレッドの両方から触るサンプル置き場
final class SampleStore: @unchecked Sendable {
    private var samples: [Float] = []
    private let lock = NSLock()

    func append(_ newSamples: [Float]) {
        lock.lock(); defer { lock.unlock() }
        samples.append(contentsOf: newSamples)
    }

    func snapshot() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    func dropFirst(_ count: Int) {
        lock.lock(); defer { lock.unlock() }
        samples.removeFirst(min(count, samples.count))
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        samples.removeAll()
    }
}

struct ModelOption: Identifiable, Hashable {
    enum Engine {
        case whisper, cohere, cohereNano
    }

    let id: String
    let label: String
    var engine: Engine = .whisper
}

/// A model loaded in memory. Exactly one of the engines is set.
private struct LoadedModel {
    let option: ModelOption
    var whisper: WhisperKit?
    var cohere: CohereTranscriber?
    /// 言語モードごとの例文をトークンにしたもの（自動判定は言語が決まらないので無し）
    var stylePromptTokens: [LanguageMode: [Int]] = [:]
}

/// 文字起こしの言語モード
enum LanguageMode: String, CaseIterable, Identifiable {
    /// 日本語で起こしつつ、英語の部分も英語のまま残す（推奨）
    case mixed
    /// 区間ごとに言語を自動判定する（言語が切り替わる動画など）
    case auto
    /// 日本語に固定する（従来の動作）
    case japanese
    /// 英語に固定する（英語の動画向け）
    case english

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mixed: return "日本語＋英語"
        case .auto: return "言語を自動判定"
        case .japanese: return "日本語のみ"
        case .english: return "英語のみ"
        }
    }
}

@MainActor
final class TranscriptionController: ObservableObject {
    static let models: [ModelOption] = [
        ModelOption(id: "openai_whisper-large-v3-v20240930_626MB", label: "高精度 (large-v3 turbo / 約630MB)"),
        ModelOption(id: "openai_whisper-large-v3-v20240930_turbo", label: "高精度・非圧縮 (large-v3 turbo)"),
        ModelOption(id: "openai_whisper-large-v3_947MB", label: "高精度・低速 (large-v3 / 約950MB)"),
        ModelOption(id: "cohere-transcribe-2.0", label: "試験的 (Cohere 2.0 / 約4GB)", engine: .cohere),
        ModelOption(id: "cohere-transcribe-2.0-nano", label: "試験的・軽量 (Cohere 2.0 Nano / 約0.5GB)", engine: .cohereNano),
        ModelOption(id: "openai_whisper-small", label: "標準 (small / 約250MB)"),
        ModelOption(id: "openai_whisper-base", label: "軽量 (base / 約80MB)"),
    ]

    @Published var lines: [TranscriptLine] = [] {
        didSet { paragraphs = ParagraphGrouping.paragraphs(from: lines) }
    }
    /// lines を段落にまとめたもの（段落表示用）
    @Published private(set) var paragraphs: [TranscriptParagraph] = []
    @Published var partial: String = ""
    @Published var status: String = "停止中"
    @Published var isRunning = false
    @Published var isLoadingModel = false
    @Published var level: Float = 0
    @Published var errorMessage: String?
    /// まだ確定していない音声の長さ（秒）。大きいままなら処理が追いついていない
    @Published var backlogSeconds: Double = 0
    /// 音は鳴っていたのに文字にならなかった区間の数（取りこぼしの目安）
    @Published var droppedSegments = 0
    /// Segments discarded as silence although they contained some faint sound
    @Published var silentSegments = 0
    @Published var modelID: String {
        didSet { UserDefaults.standard.set(modelID, forKey: "modelID") }
    }
    /// Second model whose results are compared with the main one. Empty means no comparison.
    @Published var comparisonModelID: String {
        didSet { UserDefaults.standard.set(comparisonModelID, forKey: "comparisonModelID") }
    }
    /// Comparison results. The key is the line ID, or a new ID for segments the main model dropped.
    @Published private(set) var comparisons: [UUID: ModelComparison] = [:]
    /// The second model is still working on finalized lines
    @Published private(set) var isComparing = false
    @Published var languageMode: LanguageMode {
        didSet { UserDefaults.standard.set(languageMode.rawValue, forKey: "languageMode") }
    }
    @Published var translationTarget: TranslationTarget {
        didSet {
            UserDefaults.standard.set(translationTarget.rawValue, forKey: "translationTarget")
            if translationTarget != oldValue { skipWaitingTranslations(for: oldValue) }
        }
    }
    @Published var translationEngine: TranslationEngine {
        didSet { UserDefaults.standard.set(translationEngine.rawValue, forKey: "translationEngine") }
    }
    /// Download or loading progress of the translation model. nil when there is nothing to show.
    @Published private(set) var translationStatus: String?
    /// The translation task that may change translationStatus
    private var translationStatusOwner: UUID?
    @Published var displayMode: DisplayMode {
        didSet { UserDefaults.standard.set(displayMode.rawValue, forKey: "displayMode") }
    }

    // 調整用パラメータ
    private let sampleRate = 16_000
    private let language = "ja"
    private let englishLanguage = "en"
    /// 日本語＋英語モードで Whisper に渡す「直前の文脈」。
    /// 英単語・英文をカタカナ化したり読み飛ばしたりせず、そのまま書く文体だと教える。
    private let mixedPrompt = "今日はmeetingで新しいAPIのdesignについて話します。So, let's get started. では始めましょう。"
    /// 日本語のみ・英語のみモードで渡す例文。句読点を付ける文体だと教える。
    private let japanesePrompt = "はい、それでは始めます。今日は、新しい機能について、順番に説明します。準備はいいですか？"
    private let englishPrompt = "Okay, let's get started. Today, we'll look at a few new features, one by one. Are you ready?"
    private let tickInterval: Duration = .milliseconds(250)  // 区切りの検出間隔（途中経過の更新間隔とは別）
    private let maxSegmentSeconds = 15.0     // これより長くなったら強制的に確定
    private let softSegmentSeconds = 8.0     // これを超えたら息継ぎ程度の短い間でも確定
    private let minSegmentSeconds = 2.0      // これ以上 + 無音で確定
    private let silenceTailSeconds = 0.6     // 末尾がこの長さ無音なら区切りとみなす
    private let pauseWindowSeconds = 0.3     // 息継ぎとみなす短い間の長さ（短すぎると「っ」などで単語の途中を切る）
    private let pauseRelativeLevel: Float = 0.25  // 区間の平均音量の何割以下を「間」とみなすか
    private let silenceRMS: Float = 0.008    // 無音判定のしきい値（上限）
    private let minSilenceRMS: Float = 0.002 // 音量の小さい動画でも、しきい値をこれより下げない
    private let silenceRelativeLevel: Float = 0.15     // Silence is below this share of the loudest sound in the same buffer
    private let minVoicedSeconds = 0.3       // Discard a segment as silence when it has less sound than this
    private let minCharactersPerVoicedSecond = 4.0  // Fewer characters than this means the model lost speech
    private let sparseCheckSeconds = 3.0     // Only segments with at least this much sound are checked for lost speech
    private let minPartialSeconds = 1.0
    private let minPartialInterval = 1.0     // 途中経過を更新する最短間隔（秒）
    private let maxComparisonBacklogSeconds = 60.0  // Skip comparisons when more audio than this is waiting
    /// 未確定の音声がこれ以上たまったら「遅れている」と表示する
    var lagWarningSeconds: Double { maxSegmentSeconds + 4 }

    /// 無音・BGM で Whisper がよく出す決まり文句（これだけの行は捨てる）
    private let hallucinations: Set<String> = [
        "ご視聴ありがとうございました", "ご視聴ありがとうございました。",
        "チャンネル登録よろしくお願いします", "チャンネル登録よろしくお願いします。",
        "おやすみなさい", "おやすみなさい。",
        "(音楽)", "（音楽）", "♪", "...", "。",
        // 英語モード・自動判定で無音や BGM のときに出がちなもの
        "Thanks for watching!", "Thanks for watching.", "Thank you for watching!", "Thank you for watching.",
        "Please subscribe to my channel.", "(music)", "[music]", "[Music]", "(Music)", ".",
    ]

    /// Phrases Whisper makes up on noise or music when a segment is retried with looser checks.
    /// They can be real speech, so only a retry that returns nothing else is discarded.
    private let retryHallucinations: Set<String> = ["Thank you.", "Thank you", "you", "You", "So", "So,", "Bye."]

    private var mainModel: LoadedModel?
    private var comparisonModel: LoadedModel?
    private var comparisonQueue: [ComparisonJob] = []
    private var comparisonTask: Task<Void, Never>?
    /// Incremented by clear() so that a comparison still running is discarded
    private var comparisonGeneration = 0
    /// Main model runs in progress. Comparisons start only while this is 0.
    private var mainRunCount = 0
    private let capture = AudioCapture()
    private let store = SampleStore()
    private var loopTask: Task<Void, Never>?
    private var lastPartialEnd: ContinuousClock.Instant?
    private var lastPartialDuration: Double = 0
    private let log = Logger(subsystem: "ChromeTranscriber", category: "segments")

    init() {
        let saved = UserDefaults.standard.string(forKey: "modelID")
        modelID = Self.models.contains(where: { $0.id == saved }) ? saved! : Self.models[0].id
        let savedComparison = UserDefaults.standard.string(forKey: "comparisonModelID")
        comparisonModelID = Self.models.contains(where: { $0.id == savedComparison }) ? savedComparison! : ""
        languageMode = LanguageMode(rawValue: UserDefaults.standard.string(forKey: "languageMode") ?? "") ?? .mixed
        displayMode = DisplayMode(rawValue: UserDefaults.standard.string(forKey: "displayMode") ?? "") ?? .timeline
        translationTarget = TranslationTarget(rawValue: UserDefaults.standard.string(forKey: "translationTarget") ?? "") ?? .none
        let engines = TranslationEngine.available
        let savedEngine = TranslationEngine(rawValue: UserDefaults.standard.string(forKey: "translationEngine") ?? "")
        translationEngine = engines.first { $0 == savedEngine } ?? engines[0]
    }

    // MARK: - 操作

    func toggle() {
        Task {
            if isRunning { await stop() } else { await start() }
        }
    }

    func start() async {
        guard !isRunning, !isLoadingModel else { return }
        errorMessage = nil
        do {
            try await ensureModels()

            store.clear()
            partial = ""
            backlogSeconds = 0
            droppedSegments = 0
            silentSegments = 0
            lastPartialEnd = nil
            lastPartialDuration = 0
            let store = self.store
            capture.onSamples = { samples in store.append(samples) }
            capture.onError = { [weak self] error in
                Task { @MainActor in
                    self?.errorMessage = "キャプチャが停止しました: \(error.localizedDescription)"
                    await self?.stop()
                }
            }

            status = "Chrome の音声に接続中…"
            try await capture.start()

            isRunning = true
            status = "文字起こし中"
            loopTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: self?.tickInterval ?? .seconds(1))
                    guard !Task.isCancelled else { break }
                    await self?.tick()
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            status = "停止中"
            isRunning = false
        }
    }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        loopTask?.cancel()
        loopTask = nil
        await capture.stop()

        // 残っている音声を確定させる
        let remaining = store.snapshot()
        store.clear()
        let remainingStart = Date().addingTimeInterval(-Double(remaining.count) / Double(sampleRate))
        if Double(remaining.count) / Double(sampleRate) >= 0.5 {
            status = "残りを文字起こし中…"
            await commit(remaining, startedAt: remainingStart, reason: "stop")
        }
        partial = ""
        backlogSeconds = 0
        level = 0
        status = "停止中"
    }

    func clear() {
        lines.removeAll()
        comparisons.removeAll()
        comparisonQueue.removeAll()
        comparisonGeneration += 1
        partial = ""
    }

    /// コピー・保存する文字列。画面の表示形式に合わせる
    var fullText: String {
        switch displayMode {
        case .timeline: return timelineText
        case .paragraph: return paragraphText
        }
    }

    private var paragraphText: String {
        paragraphs.map { paragraph in
            [paragraph.text, paragraph.translation].compactMap { $0 }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private var timelineText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return lines.map { line in
            var entry = "[\(formatter.string(from: line.time))] \(line.text)"
            if line.isFromSecondModel { entry += "（比較モデル）" }
            if let translation = line.translation, !translation.isEmpty {
                entry += "\n           → \(translation)"
            }
            return entry
        }.joined(separator: "\n")
    }

    // MARK: - 翻訳（実際の翻訳は LiveTranslation.swift）

    /// 翻訳元の言語。言語を固定しているモードではそれを使い、それ以外は自動判定（nil）
    var translationSourceCode: String? {
        switch languageMode {
        case .japanese: return language
        case .english: return englishLanguage
        case .mixed, .auto: return nil
        }
    }

    /// まだ訳していない行のうち、いちばん古いもの
    func nextLineToTranslate() -> TranscriptLine? {
        guard translationTarget != .none else { return nil }
        return lines.first { $0.translation == nil && $0.translationTarget == translationTarget }
    }

    /// Lines still waiting for a target that is no longer selected would show "翻訳中…" forever
    private func skipWaitingTranslations(for target: TranslationTarget) {
        guard target != .none, lines.contains(where: { $0.translation == nil && $0.translationTarget == target }) else { return }
        // Assigned once, because every change to `lines` regroups the paragraphs
        lines = lines.map { line in
            guard line.translation == nil, line.translationTarget == target else { return line }
            var skipped = line
            skipped.translation = ""
            return skipped
        }
    }

    func setTranslation(_ text: String, for id: UUID) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[index].translation = text
    }

    func beginTranslationStatus(_ text: String?, owner: UUID) {
        translationStatusOwner = owner
        translationStatus = text
    }

    /// Ignored when another task has taken over, or after endTranslationStatus
    func updateTranslationStatus(_ text: String, owner: UUID) {
        guard translationStatusOwner == owner else { return }
        translationStatus = text
    }

    func endTranslationStatus(owner: UUID) {
        guard translationStatusOwner == owner else { return }
        translationStatusOwner = nil
        translationStatus = nil
    }

    func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fullText, forType: .string)
    }

    func save() {
        save(fullText, name: "文字起こし")
    }

    func saveComparison() {
        save(ModelComparison.report(Array(comparisons.values)), name: "モデル比較")
    }

    private func save(_ text: String, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        panel.nameFieldStringValue = "\(name)-\(formatter.string(from: Date())).txt"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                errorMessage = "保存できませんでした: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - モデル

    /// The second model to load, or nil when comparison is off
    private var comparisonOption: ModelOption? {
        guard comparisonModelID != modelID else { return nil }
        return Self.models.first { $0.id == comparisonModelID }
    }

    private func ensureModels() async throws {
        let mainOption = Self.models.first { $0.id == modelID } ?? Self.models[0]
        let secondOption = comparisonOption
        if mainModel?.option == mainOption, comparisonModel?.option == secondOption { return }
        isLoadingModel = true
        defer { isLoadingModel = false }
        status = "モデルを準備中…（初回はダウンロードに数分かかります）"
        // The waiting comparisons belong to the old second model, which may also be in use right now
        while let job = nextComparisonJob() { record(job, second: nil) }
        await comparisonTask?.value
        // Free the models no longer needed before loading new ones
        let reusable = [mainModel, comparisonModel].compactMap { $0 }
            .filter { $0.option == mainOption || $0.option == secondOption }
        mainModel = nil
        comparisonModel = nil
        mainModel = try await load(mainOption, reusing: reusable)
        if let secondOption {
            comparisonModel = try await load(secondOption, reusing: reusable)
        }
    }

    private func load(_ option: ModelOption, reusing loaded: [LoadedModel]) async throws -> LoadedModel {
        if let model = loaded.first(where: { $0.option == option }) { return model }
        var model = LoadedModel(option: option)
        switch option.engine {
        case .cohere: model.cohere = try await CohereTranscriber.load(.transcribe2)
        case .cohereNano: model.cohere = try await CohereTranscriber.load(.transcribe2Nano)
        case .whisper:
            let pipe = try await WhisperKit(WhisperKitConfig(model: option.id))
            model.whisper = pipe
            if let tokenizer = pipe.tokenizer {
                for mode in LanguageMode.allCases {
                    guard let prompt = stylePrompt(for: mode) else { continue }
                    model.stylePromptTokens[mode] = tokenizer.encode(text: " " + prompt)
                        .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
                }
            }
            // WhisperKit would otherwise load the model, and its tokenizer, only at the first transcription
            try await pipe.loadModels()
        }
        return model
    }

    /// 文体（句読点・英語の書き方）を教えるために Whisper に渡す例文
    private func stylePrompt(for mode: LanguageMode) -> String? {
        switch mode {
        case .mixed: return mixedPrompt
        case .japanese: return japanesePrompt
        case .english: return englishPrompt
        case .auto: return nil
        }
    }

    // MARK: - メインループ

    /// 250ms ごとに呼ばれる。区切りが見つかればすぐ確定し、途中経過の文字起こしは
    /// 前回かかった時間に応じて間引く（途中経過のせいで確定が遅れないようにする）。
    private func tick() async {
        let all = store.snapshot()
        let count = all.count
        let seconds = Double(count) / Double(sampleRate)
        level = min(1, rms(all.suffix(sampleRate / 4)) * 8)
        backlogSeconds = seconds

        guard seconds >= 0.5 else { return }
        let threshold = silenceThreshold(for: all)

        // バッファ先頭の音声が鳴っていたおおよその時刻（行のタイムスタンプに使う）
        let bufferStart = Date().addingTimeInterval(-seconds)
        let tailCount = Int(silenceTailSeconds * Double(sampleRate))
        let tailSilent = rms(all.suffix(tailCount)) < threshold

        if seconds >= minSegmentSeconds && tailSilent {
            // はっきりした無音: 全部確定
            store.dropFirst(count)
            await commit(all, startedAt: bufferStart, reason: "silence")
        } else if seconds >= maxSegmentSeconds {
            // 話し続けていて長くなった: 先頭 maxSegmentSeconds 以内の一番静かなところで区切る。
            // 処理が遅れてバッファが長くなっていても、1回に起こす長さを抑えて追いつく。
            let split = naturalPause(in: all) ?? quietestSplit(
                in: all,
                from: max(minSegmentSeconds, maxSegmentSeconds - 4),
                to: maxSegmentSeconds)
            store.dropFirst(split)
            await commit(Array(all.prefix(split)), startedAt: bufferStart, reason: "max")
        } else if seconds >= softSegmentSeconds, let split = naturalPause(in: all) {
            // 途切れない会話でも、息継ぎ程度の短い間があればそこで確定
            store.dropFirst(split)
            await commit(Array(all.prefix(split)), startedAt: bufferStart, reason: "pause")
        } else if seconds >= minPartialSeconds, shouldUpdatePartial(), rms(all) >= threshold {
            // 確定前の途中経過（グレー表示）
            let started = ContinuousClock.now
            let text = await transcribeWithMain(all, mode: languageMode, allowRetry: false)
            let end = ContinuousClock.now
            lastPartialDuration = Self.seconds(end - started)
            lastPartialEnd = end
            if isRunning { partial = isHallucination(text, mode: languageMode) ? "" : text }
        }
    }

    /// 途中経過の文字起こしは、前回かかった時間と同じだけ休んでから行う（処理時間の半分以下に抑える）
    private func shouldUpdatePartial() -> Bool {
        guard let lastPartialEnd else { return true }
        let interval = max(minPartialInterval, lastPartialDuration)
        return Self.seconds(ContinuousClock.now - lastPartialEnd) >= interval
    }

    private static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    private func commit(_ samples: [Float], startedAt: Date, reason: String) async {
        let duration = String(format: "%.1f", Double(samples.count) / Double(sampleRate))
        let loudness = rms(samples)
        let voiced = voicedSeconds(in: samples)
        guard voiced >= minVoicedSeconds else {
            let peak = windowLevels(samples).max() ?? 0
            if peak >= minSilenceRMS { silentSegments += 1 }
            log.notice("skip silent segment \(duration, privacy: .public)s rms=\(loudness, privacy: .public) peak=\(peak, privacy: .public) threshold=\(self.voiceThreshold(for: samples), privacy: .public) voiced=\(voiced, privacy: .public)s (\(reason, privacy: .public))")
            partial = ""
            return
        }
        let mode = languageMode
        var text = await transcribeWithMain(samples, mode: mode, allowRetry: true)
        var dropped = isHallucination(text, mode: mode)
        var isSparse = !dropped && isTooShort(text, voiced: voiced)
        if isSparse || (dropped && voiced >= sparseCheckSeconds), comparisonModel == nil,
           let better = await transcribeInHalves(samples, voiced: voiced, mode: mode, insteadOf: dropped ? "" : text) {
            log.notice("sparse: \(text.count, privacy: .public) -> \(better.count, privacy: .public) chars in halves, voiced=\(voiced, privacy: .public)s")
            text = better
            dropped = false
            isSparse = false
        }
        if isSparse, Double(Self.letterCount(text)) < voiced { dropped = true }  // Invented on noise or music
        partial = ""
        backlogSeconds = Double(store.snapshot().count) / Double(sampleRate)
        let speech = speechRange(in: samples)
        var job = ComparisonJob(
            id: UUID(), time: startedAt,
            speechStart: startedAt.addingTimeInterval(Double(speech.lowerBound) / Double(sampleRate)),
            speechEnd: startedAt.addingTimeInterval(Double(speech.upperBound) / Double(sampleRate)),
            samples: samples, voiced: voiced, main: dropped ? "" : text, isSparse: isSparse,
            endsSentence: reason != "max", mode: mode)
        if dropped {
            // 音は鳴っていたのに文字にならなかった
            droppedSegments += 1
            log.notice("DROPPED \(duration, privacy: .public)s rms=\(loudness, privacy: .public) voiced=\(voiced, privacy: .public)s (\(reason, privacy: .public)) text=\(text, privacy: .public)")
            compare(job)
            return
        }
        // 話の途中で強制的に区切ったときは文末とは限らないので、句点を補わない
        if reason != "max" { text = Punctuation.closeSentence(text) }
        log.notice("commit \(duration, privacy: .public)s rms=\(loudness, privacy: .public) voiced=\(voiced, privacy: .public)s sparse=\(isSparse, privacy: .public) (\(reason, privacy: .public)) \(text, privacy: .public)")
        job.main = text
        let line = TranscriptLine(
            time: startedAt, text: text, speechStart: job.speechStart, speechEnd: job.speechEnd,
            translationTarget: translationTarget)
        job.id = line.id
        lines.append(line)
        compare(job)
    }

    /// Transcribes a segment in two pieces cut at a pause. A model that lost speech in the middle of
    /// a segment often finds it in a shorter one. Returns nil unless the result is clearly more complete.
    private func transcribeInHalves(
        _ samples: [Float], voiced: Double, mode: LanguageMode, insteadOf text: String
    ) async -> String? {
        let seconds = Double(samples.count) / Double(sampleRate)
        let split = quietestSplit(in: samples, from: seconds * 0.3, to: seconds * 0.7)
        var pieces: [String] = []
        for piece in [samples[..<split], samples[split...]] {
            let result = await transcribeWithMain(Array(piece), mode: mode, allowRetry: false)
            if !isHallucination(result, mode: mode) { pieces.append(result) }
        }
        let joined = pieces.joined()
        // Phrases invented on noise or music add up too, but stay far below the length of real speech
        let isPlausible = Double(Self.letterCount(joined)) >= voiced * minCharactersPerVoicedSecond / 2
        return isPlausible && isClearlyLonger(joined, than: text) ? joined : nil
    }

    // MARK: - モデルの比較

    /// Queues a segment for the second model. Never waits, so the main loop is not delayed.
    private func compare(_ job: ComparisonJob) {
        guard comparisonModel != nil else { return }
        if job.needsRescue {
            // Lost speech comes first, and is never skipped
            comparisonQueue.insert(job, at: comparisonQueue.firstIndex { !$0.needsRescue } ?? comparisonQueue.count)
            startComparing()
            return
        }
        let waiting = (comparisonQueue + [job]).reduce(0) { $0 + $1.samples.count }
        guard Double(waiting) / Double(sampleRate) <= maxComparisonBacklogSeconds else {
            log.notice("comparison skipped, waiting=\(Double(waiting) / Double(self.sampleRate), privacy: .public)s")
            record(job, second: nil)
            return
        }
        comparisonQueue.append(job)
        startComparing()
    }

    private func startComparing() {
        guard comparisonTask == nil else { return }
        isComparing = true
        comparisonTask = Task {
            while let job = nextComparisonJob() { await runComparison(job) }
            isComparing = false
            comparisonTask = nil
        }
    }

    private func nextComparisonJob() -> ComparisonJob? {
        comparisonQueue.isEmpty ? nil : comparisonQueue.removeFirst()
    }

    private func runComparison(_ job: ComparisonJob) async {
        guard let model = comparisonModel else { return }
        let generation = comparisonGeneration
        // Let the main model go first
        while mainRunCount > 0 { try? await Task.sleep(for: .milliseconds(50)) }
        let text = await transcribe(job.samples, with: model, mode: job.mode, allowRetry: true)
        guard generation == comparisonGeneration else { return }
        let second = text.map { isHallucination($0, mode: job.mode) ? "" : $0 }
        // A few characters for a long stretch of sound is typical of text invented on noise or music
        let isInvented = job.main.isEmpty && isTooShort(second ?? "", voiced: job.voiced)
        let usesSecond = job.needsRescue && !isInvented && isClearlyLonger(second ?? "", than: job.main)
        log.notice("compared main=\(job.main.count, privacy: .public) second=\(second?.count ?? -1, privacy: .public) chars voiced=\(job.voiced, privacy: .public)s sparse=\(job.isSparse, privacy: .public) used=\(usesSecond ? "second" : "main", privacy: .public)")
        if job.isSparse, second?.isEmpty == true, let index = lines.firstIndex(where: { $0.id == job.id }) {
            // Hardly any text from one model and none from the other: there was no speech
            lines.remove(at: index)
            droppedSegments += 1
        }
        record(usesSecond ? useSecond(second ?? "", for: job) : job, second: second)
    }

    /// Shows the second model's text as the line, because the main model lost speech.
    /// The line gets a new ID, so a translation of the old text that is still running is ignored.
    private func useSecond(_ second: String, for job: ComparisonJob) -> ComparisonJob {
        let text = job.endsSentence ? Punctuation.closeSentence(second) : second
        let line = TranscriptLine(
            time: job.time, text: text, speechStart: job.speechStart, speechEnd: job.speechEnd,
            translationTarget: translationTarget, isFromSecondModel: true)
        if let index = lines.firstIndex(where: { $0.id == job.id }) {
            lines[index] = line
        } else {
            lines.insert(line, at: lines.firstIndex { $0.time > job.time } ?? lines.count)
            droppedSegments = max(0, droppedSegments - 1)
        }
        var updated = job
        updated.id = line.id
        return updated
    }

    /// - Parameter second: nil when the comparison was skipped or failed
    private func record(_ job: ComparisonJob, second: String?) {
        // Both models found nothing: there is nothing to compare
        if job.main.isEmpty, second?.isEmpty == true { return }
        guard let mainModel, let comparisonModel else { return }
        comparisons[job.id] = ModelComparison(
            id: job.id, time: job.time,
            mainLabel: mainModel.option.label, secondLabel: comparisonModel.option.label,
            main: job.main, second: second)
    }

    /// Far fewer characters than the amount of sound suggests: the model probably lost speech.
    /// Judged on voiced time, so slow speech with long pauses is not affected.
    private func isTooShort(_ text: String, voiced: Double) -> Bool {
        voiced >= sparseCheckSeconds && Double(Self.letterCount(text)) < voiced * minCharactersPerVoicedSecond
    }

    private func isClearlyLonger(_ text: String, than other: String) -> Bool {
        let count = Self.letterCount(text), otherCount = Self.letterCount(other)
        return count > 0 && (otherCount == 0 || (Double(count) >= Double(otherCount) * 1.3 && count >= otherCount + 5))
    }

    private static func letterCount(_ text: String) -> Int {
        text.filter { $0.isLetter || $0.isNumber }.count
    }

    private func isHallucination(_ text: String, mode: LanguageMode) -> Bool {
        if text.isEmpty || hallucinations.contains(text) { return true }
        // プロンプトをそのまま繰り返しただけの出力も捨てる
        if text.count >= 10, let prompt = stylePrompt(for: mode),
           prompt.contains(text) || text.contains(prompt) { return true }
        return false
    }

    private func transcribeWithMain(_ samples: [Float], mode: LanguageMode, allowRetry: Bool) async -> String {
        guard let mainModel else { return "" }
        mainRunCount += 1
        defer { mainRunCount -= 1 }
        return await transcribe(samples, with: mainModel, mode: mode, allowRetry: allowRetry) ?? ""
    }

    /// 1回目の結果が空（Whisper が「無音」「自信がない」と判断して区間ごと捨てた）なのに音が鳴っていた場合、
    /// 判定をゆるめて起こし直す。区間の頭が言葉の途中から始まると最初の1文字の自信が低くなり、
    /// WhisperKit は firstTokenLogProbThreshold で区間全体を空にしてしまうため、それも外す。
    /// 日本語＋英語・自動判定では、日本語固定で英語が空振りすることもあるので言語自動判定で起こし直す。
    /// 失敗したときは errorMessage に理由を入れて nil を返す。
    private func transcribe(
        _ samples: [Float], with model: LoadedModel, mode: LanguageMode, allowRetry: Bool
    ) async -> String? {
        if let cohere = model.cohere {
            return await transcribe(samples, with: cohere, mode: mode, allowRetry: allowRetry)
        }
        guard let whisper = model.whisper else { return nil }
        // The previous line is not given as context: large-v3 then leaves out much more speech
        var options = decodingOptions(for: mode)
        options.promptTokens = model.stylePromptTokens[mode]
        let first = await runWhisper(whisper, samples, options: options)
        guard allowRetry, isHallucination(first ?? "", mode: mode) else { return first }

        let retryMode = mode == .mixed ? .auto : mode
        var retry = decodingOptions(for: retryMode)
        // 例文が原因で空になることもあるので、再試行では渡さない
        // 再試行では「無音・自信なしなら捨てる」判定をゆるめる（音量はすでに RMS で確認済み）
        retry.noSpeechThreshold = 0.8
        retry.firstTokenLogProbThreshold = nil
        let second = await runWhisper(whisper, samples, options: retry)
        let secondFailed = isHallucination(second ?? "", mode: mode) || retryHallucinations.contains(second ?? "")
        let outcome = secondFailed ? "still empty" : (second ?? "")
        log.notice("retry (\(mode.rawValue, privacy: .public)): \(outcome, privacy: .public)")
        return secondFailed ? first : second
    }

    /// Cohere takes no prompt or thresholds, so only the language is chosen here.
    /// In mixed mode an empty result is retried with language detection, as with Whisper.
    private func transcribe(
        _ samples: [Float], with cohere: CohereTranscriber, mode: LanguageMode, allowRetry: Bool
    ) async -> String? {
        let code: String?
        switch mode {
        case .mixed, .japanese: code = language
        case .english: code = englishLanguage
        case .auto: code = nil
        }
        do {
            let first = try await cohere.transcribe(samples, language: code)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowRetry, mode == .mixed, isHallucination(first, mode: mode) else { return first }
            let second = try await cohere.transcribe(samples, language: nil)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return isHallucination(second, mode: mode) ? first : second
        } catch {
            errorMessage = "文字起こしエラー: \(error.localizedDescription)"
            return nil
        }
    }

    private func decodingOptions(for mode: LanguageMode) -> DecodingOptions {
        var options = DecodingOptions()
        options.task = .transcribe
        options.temperature = 0
        options.usePrefillPrompt = true
        options.skipSpecialTokens = true
        options.withoutTimestamps = true
        switch mode {
        case .japanese:
            options.language = language
            options.detectLanguage = false
        case .mixed:
            options.language = language
            options.detectLanguage = false
        case .english:
            options.language = englishLanguage
            options.detectLanguage = false
        case .auto:
            options.language = nil
            options.detectLanguage = true
        }
        return options
    }

    private func runWhisper(_ whisper: WhisperKit, _ samples: [Float], options: DecodingOptions) async -> String? {
        do {
            let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options)
            let text = results.map(\.text).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Punctuation.replaceSpaces(in: text)
        } catch {
            errorMessage = "文字起こしエラー: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - 音声ユーティリティ

    /// Level below which the end of a buffer counts as silence. Scaled to the loudest sound in the same
    /// buffer, so that a quiet speaker after a loud one is not taken for silence.
    private func silenceThreshold(for samples: [Float]) -> Float {
        min(silenceRMS, max(minSilenceRMS, (windowLevels(samples).max() ?? 0) * silenceRelativeLevel))
    }

    /// Level above which a 0.1 s window counts as sound when deciding whether to discard a segment.
    /// Below silenceRMS on average, it must also stand out from the background, or steady noise would pass.
    private func voiceThreshold(for samples: [Float]) -> Float {
        guard rms(samples) < silenceRMS else { return silenceThreshold(for: samples) }
        let levels = windowLevels(samples).sorted()
        return max(minSilenceRMS, levels.isEmpty ? 0 : levels[levels.count / 5] * 2)
    }

    private func voicedSeconds(in samples: [Float]) -> Double {
        let threshold = voiceThreshold(for: samples)
        return Double(windowLevels(samples).filter { $0 >= threshold }.count) / 10
    }

    /// RMS of each 0.1 s window
    private func windowLevels(_ samples: [Float]) -> [Float] {
        let window = sampleRate / 10
        return stride(from: 0, to: samples.count, by: window).map { rms(samples[$0..<min($0 + window, samples.count)]) }
    }

    private func rms<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// 前後の無音を除いた範囲を返す（0.1秒単位）。全体が無音しきい値未満なら全範囲
    private func speechRange(in samples: [Float]) -> Range<Int> {
        let window = sampleRate / 10
        let threshold = voiceThreshold(for: samples)
        let levels = windowLevels(samples)
        guard let first = levels.firstIndex(where: { $0 >= threshold }),
              let last = levels.lastIndex(where: { $0 >= threshold }) else { return 0..<samples.count }
        return first * window..<min((last + 1) * window, samples.count)
    }

    /// from〜to 秒の範囲で、0.1秒窓の音量が最小になる位置を返す
    private func quietestSplit(in samples: [Float], from: Double, to: Double) -> Int {
        let window = sampleRate / 10
        let start = max(0, Int(from * Double(sampleRate)))
        let end = min(samples.count, Int(to * Double(sampleRate)))
        var best = end
        var bestRMS = Float.greatestFiniteMagnitude
        var i = start
        while i + window <= end {
            let value = rms(samples[i..<(i + window)])
            if value < bestRMS {
                bestRMS = value
                best = i + window / 2
            }
            i += window / 2
        }
        return best
    }

    /// minSegmentSeconds〜maxSegmentSeconds の範囲で、息継ぎ程度の短い「間」を後ろから探す。
    /// BGM があっても見つかるよう、無音しきい値か区間平均の pauseRelativeLevel 倍の大きい方を基準にする。
    private func naturalPause(in samples: [Float]) -> Int? {
        let window = Int(pauseWindowSeconds * Double(sampleRate))
        let hop = window / 4
        let lower = Int(minSegmentSeconds * Double(sampleRate))
        let upper = min(samples.count - window, Int(maxSegmentSeconds * Double(sampleRate)) - window)
        guard upper >= lower else { return nil }
        let threshold = max(silenceThreshold(for: samples), rms(samples) * pauseRelativeLevel)
        var i = upper
        while i >= lower {
            if rms(samples[i..<(i + window)]) < threshold {
                return i + window / 2
            }
            i -= hop
        }
        return nil
    }
}
