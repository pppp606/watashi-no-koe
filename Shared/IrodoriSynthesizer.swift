import Foundation
import IrodoriTTSV5
import KoeCore

/// Irodori-TTS v5 Small MF INT8。SDK v0.5.0 の既定（4ステップ、標準 48 kHz デコーダー）
final class IrodoriSynthesizer: SpeechEngine {
    private let engine: IrodoriV5Engine

    init(directory: URL) { engine = IrodoriV5Engine(modelDirectory: directory) }

    let info = ["name": "Irodori-TTS v5 Small MF INT8", "sdk": "irodori-tts-coreml 0.5.0", "bundle": "0.1.0",
                "steps": "4", "decoder": "standard-48k", "useWideDecoder": "false"]

    static func installed() -> URL? {
        IrodoriV5ModelStore(directory: KoePaths.irodoriStore).installed(.mfInt8)?.directory
    }

    func prepare() async throws -> Double {
        let start = nowMS()
        // サンプルアプリの「事前ロード」と同じ呼び出し
        _ = try await engine.preloadFirstSegment(IrodoriV5Request(text: Sample.short.text)) { _ in }
        return nowMS() - start
    }

    func synthesize(_ r: SynthesisRequest) async throws -> SynthesisOutput {
        let start = nowMS()
        let result = try await engine.synthesize(IrodoriV5Request(text: r.text, style: r.style, seed: r.seed, referenceURL: r.reference))
        let total = nowMS() - start
        let m = result.metrics
        // SDK は全区間の完成後に PCM を返すので、最初の PCM = 完成
        return SynthesisOutput(samples: result.samples, sampleRate: result.sampleRate, loadMS: m.loadMS,
                               synthesisMS: m.synthesisMS, firstPCMMS: total, frontendMS: m.textMS + m.styleMS,
                               breakdown: ["reference": m.referenceMS, "text": m.textMS, "style": m.styleMS,
                                           "duration": m.durationMS, "dit": m.ditMS, "decoder": m.decoderMS,
                                           "segments": Double(m.segments), "latentFrames": Double(m.latentFrames),
                                           "ditOnANE": m.ditComputeUnits?.contains("ANE") == true ? 1 : 0])
    }

    func release() async { await engine.unload() }
}
