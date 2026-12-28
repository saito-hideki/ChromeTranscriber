import Foundation
import AVFoundation
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case chromeNotRunning
    case noDisplay

    var errorDescription: String? {
        switch self {
        case .chromeNotRunning:
            return "Google Chrome が起動していません。Chrome を起動してから開始してください。"
        case .noDisplay:
            return "ディスプレイが見つかりませんでした。"
        }
    }
}

/// ScreenCaptureKit で Google Chrome の音声だけを取り込み、
/// 16kHz・モノラル・Float32 のサンプル列に変換して渡す。
final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    static let chromeBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary",
    ]

    /// 16kHz モノラルのサンプルが届くたびに呼ばれる（キャプチャ用キュー上）
    var onSamples: (([Float]) -> Void)?
    /// ストリームが異常終了したときに呼ばれる
    var onError: ((Error) -> Void)?

    private var stream: SCStream?
    private let queue = DispatchQueue(label: "ChromeTranscriber.audio")
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    func start() async throws {
        // 初回はここで「画面収録とシステムオーディオ録音」の許可を求められる
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)

        guard let chrome = content.applications.first(where: { Self.chromeBundleIDs.contains($0.bundleIdentifier) }) else {
            throw CaptureError.chromeNotRunning
        }
        guard let display = content.displays.first else {
            throw CaptureError.noDisplay
        }

        // Chrome アプリだけを対象にする（他アプリの音は入らない）
        let filter = SCContentFilter(display: display, including: [chrome], exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        // 映像は使わないので最小限にする
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        queue.sync {
            converter = nil
            converterInputFormat = nil
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let samples = convert(sampleBuffer), !samples.isEmpty else { return }
        onSamples?(samples)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?(error)
    }

    // MARK: - 変換

    private func convert(_ sampleBuffer: CMSampleBuffer) -> [Float]? {
        guard
            let description = sampleBuffer.formatDescription,
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
            let inputFormat = AVAudioFormat(streamDescription: asbd)
        else { return nil }

        let frameCount = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frameCount > 0,
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount)
        else { return nil }
        inputBuffer.frameLength = frameCount

        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: inputBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return nil }

        if converter == nil || converterInputFormat != inputFormat {
            converter = AVAudioConverter(from: inputFormat, to: outputFormat)
            // Mix both channels. By default only remapping happens, which can lose audio panned to one side.
            converter?.downmix = true
            converterInputFormat = inputFormat
        }
        guard let converter else { return nil }

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(frameCount) * ratio) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }

        guard status != .error, let channel = outputBuffer.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(outputBuffer.frameLength)))
    }
}
