import Foundation
import AppKit
import WhisperKit

struct TranscriptLine: Identifiable, Equatable {
    let id = UUID()
    let time: Date
    let text: String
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
    let id: String
    let label: String
}

@MainActor
final class TranscriptionController: ObservableObject {
    static let models: [ModelOption] = [
        ModelOption(id: "openai_whisper-large-v3-v20240930_626MB", label: "高精度 (large-v3 / 約630MB)"),
        ModelOption(id: "openai_whisper-large-v3-v20240930_turbo", label: "高精度・非圧縮 (large-v3 turbo)"),
        ModelOption(id: "openai_whisper-small", label: "標準 (small / 約250MB)"),
        ModelOption(id: "openai_whisper-base", label: "軽量 (base / 約80MB)"),
    ]

    @Published var lines: [TranscriptLine] = []
    @Published var partial: String = ""
    @Published var status: String = "停止中"
    @Published var isRunning = false
    @Published var isLoadingModel = false
    @Published var level: Float = 0
    @Published var errorMessage: String?
    @Published var modelID: String {
        didSet { UserDefaults.standard.set(modelID, forKey: "modelID") }
    }

    // 調整用パラメータ
    private let sampleRate = 16_000
    private let language = "ja"
    private let tickInterval: Duration = .milliseconds(1000)
    private let maxSegmentSeconds = 12.0     // これより長くなったら強制的に確定
    private let minSegmentSeconds = 2.0      // これ以上 + 無音で確定
    private let silenceTailSeconds = 0.6     // 末尾がこの長さ無音なら区切りとみなす
    private let silenceRMS: Float = 0.008    // 無音判定のしきい値
    private let minPartialSeconds = 1.0

    /// 無音・BGM で Whisper がよく出す決まり文句（これだけの行は捨てる）
    private let hallucinations: Set<String> = [
        "ご視聴ありがとうございました", "ご視聴ありがとうございました。",
        "チャンネル登録よろしくお願いします", "チャンネル登録よろしくお願いします。",
        "おやすみなさい", "おやすみなさい。",
        "(音楽)", "（音楽）", "♪", "...", "。",
    ]

    private var whisper: WhisperKit?
    private var loadedModelID: String?
    private let capture = AudioCapture()
    private let store = SampleStore()
    private var loopTask: Task<Void, Never>?

    init() {
        let saved = UserDefaults.standard.string(forKey: "modelID")
        modelID = Self.models.contains(where: { $0.id == saved }) ? saved! : Self.models[0].id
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
            try await ensureModel()

            store.clear()
            partial = ""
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
        if Double(remaining.count) / Double(sampleRate) >= 0.5, rms(remaining) >= silenceRMS {
            status = "残りを文字起こし中…"
            await commit(remaining)
        }
        partial = ""
        level = 0
        status = "停止中"
    }

    func clear() {
        lines.removeAll()
        partial = ""
    }

    var fullText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return lines.map { "[\(formatter.string(from: $0.time))] \($0.text)" }.joined(separator: "\n")
    }

    func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fullText, forType: .string)
    }

    func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        panel.nameFieldStringValue = "文字起こし-\(formatter.string(from: Date())).txt"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try fullText.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                errorMessage = "保存できませんでした: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - モデル

    private func ensureModel() async throws {
        if whisper != nil, loadedModelID == modelID { return }
        isLoadingModel = true
        defer { isLoadingModel = false }
        status = "モデルを準備中…（初回はダウンロードに数分かかります）"
        whisper = nil
        let pipe = try await WhisperKit(WhisperKitConfig(model: modelID))
        whisper = pipe
        loadedModelID = modelID
    }

    // MARK: - メインループ

    private func tick() async {
        let all = store.snapshot()
        let count = all.count
        let seconds = Double(count) / Double(sampleRate)
        level = min(1, rms(all.suffix(sampleRate / 4)) * 8)

        guard seconds >= 0.5 else { return }

        let tailCount = Int(silenceTailSeconds * Double(sampleRate))
        let tailSilent = rms(all.suffix(tailCount)) < silenceRMS

        if seconds >= maxSegmentSeconds {
            // 長くなりすぎたので、直近3秒のうち一番静かなところで区切る
            let split = quietestSplit(in: all, searchSeconds: 3.0)
            store.dropFirst(split)
            await commit(Array(all.prefix(split)))
        } else if seconds >= minSegmentSeconds && tailSilent {
            store.dropFirst(count)
            await commit(all)
        } else if seconds >= minPartialSeconds && rms(all) >= silenceRMS {
            // 確定前の途中経過（グレー表示）
            let text = await transcribe(all)
            if isRunning { partial = text }
        }
    }

    private func commit(_ samples: [Float]) async {
        guard rms(samples) >= silenceRMS else {
            partial = ""
            return
        }
        let text = await transcribe(samples)
        partial = ""
        guard !text.isEmpty, !hallucinations.contains(text) else { return }
        lines.append(TranscriptLine(time: Date(), text: text))
    }

    private func transcribe(_ samples: [Float]) async -> String {
        guard let whisper else { return "" }
        var options = DecodingOptions()
        options.task = .transcribe
        options.language = language
        options.temperature = 0
        options.usePrefillPrompt = true
        options.detectLanguage = false
        options.skipSpecialTokens = true
        options.withoutTimestamps = true
        do {
            let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options)
            return results.map(\.text).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            errorMessage = "文字起こしエラー: \(error.localizedDescription)"
            return ""
        }
    }

    // MARK: - 音声ユーティリティ

    private func rms<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// 末尾 searchSeconds 秒の範囲で、0.1秒窓の音量が最小になる位置を返す
    private func quietestSplit(in samples: [Float], searchSeconds: Double) -> Int {
        let window = sampleRate / 10
        let start = max(0, samples.count - Int(searchSeconds * Double(sampleRate)))
        var best = samples.count
        var bestRMS = Float.greatestFiniteMagnitude
        var i = start
        while i + window <= samples.count {
            let value = rms(samples[i..<(i + window)])
            if value < bestRMS {
                bestRMS = value
                best = i + window / 2
            }
            i += window / 2
        }
        return best
    }
}
