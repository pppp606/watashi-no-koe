import Foundation
import KoeCore

struct SynthesisRequest: Sendable {
    var text: String
    var style = ""
    var seed: UInt32 = 11
    var reference: URL?
}

struct SynthesisOutput: Sendable {
    var samples: [Float]
    var sampleRate: Int
    /// この要求の中で行ったロード。合成時間には含めない
    var loadMS: Double
    var synthesisMS: Double
    /// 要求から最初の PCM まで（ロードを含む）
    var firstPCMMS: Double
    var frontendMS: Double?
    var breakdown: [String: Double] = [:]
}

/// モデル別の実装はこの下に置く。合成は Task のキャンセルで止める
protocol SpeechEngine: Sendable {
    var info: [String: String] { get }
    /// 事前ロード。戻り値は ms
    func prepare() async throws -> Double
    func synthesize(_ request: SynthesisRequest) async throws -> SynthesisOutput
    func release() async
}

func nowMS() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

enum KoePaths {
    /// 拡張を含むビルドだけ Info.plist に App Group 名を持つ。通常アプリ単独なら自分の領域を使う
    static let appGroup = (Bundle.main.object(forInfoDictionaryKey: "KoeAppGroup") as? String).flatMap { $0.isEmpty ? nil : $0 }
    static let support = URL.applicationSupportDirectory.appendingPathComponent("Koe", isDirectory: true)
    static let root = appGroup
        .flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?
        .appendingPathComponent("Koe", isDirectory: true) ?? support

    static let irodoriStore = root.appendingPathComponent("Irodori", isDirectory: true)
    static let results = root.appendingPathComponent("results", isDirectory: true)
}
