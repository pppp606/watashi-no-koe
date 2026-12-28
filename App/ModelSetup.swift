import Foundation
import IrodoriTTSV5
import KoeCore

/// 明示的に行う初回セットアップ。検証済みのファイルは残し、途中からやり直せる
enum ModelSetup {
    static let irodoriRevision = "620086ab9d3841c0bda8fd0a970ee39ae7732038" // = v0.1.0

    typealias Progress = @Sendable (String, Double) -> Void

    static func isInstalled(_ model: ModelID) -> Bool { IrodoriSynthesizer.installed() != nil }

    static func engine(_ model: ModelID) throws -> any SpeechEngine {
        guard let directory = IrodoriSynthesizer.installed() else { throw CocoaError(.fileNoSuchFile) }
        return IrodoriSynthesizer(directory: directory)
    }

    static func install(_ model: ModelID, progress: @escaping Progress) async throws {
        let files = FileManager.default
        try adoptStandaloneFiles()
        try files.createDirectory(at: KoePaths.root, withIntermediateDirectories: true)
        var root = KoePaths.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        let store = IrodoriV5ModelStore(directory: KoePaths.irodoriStore)
        let source = try IrodoriV5ModelSource(huggingFaceRepository: "AILogDev/Irodori-TTS-v5-Small-MF-CoreML", revision: irodoriRevision)
        try await store.install(.mfInt8, from: source) { progress("取得", $0.fraction) }
    }

    /// 比較が終わって使わなくなったミコのモデルと辞書を消す
    static func removeMiko() {
        for base in [KoePaths.root, KoePaths.support] { try? FileManager.default.removeItem(at: base.appendingPathComponent("Miko")) }
    }

    /// 通常アプリ単独で取得済みのモデルは、拡張ありのビルドで App Group へ移す。取り直しも二重配置もしない
    static func adoptStandaloneFiles() throws {
        let files = FileManager.default
        guard KoePaths.root != KoePaths.support else { return }
        for name in ["Irodori"] {
            let from = KoePaths.support.appendingPathComponent(name), to = KoePaths.root.appendingPathComponent(name)
            guard files.fileExists(atPath: from.path), !files.fileExists(atPath: to.path) else { continue }
            try files.createDirectory(at: KoePaths.root, withIntermediateDirectories: true)
            try files.moveItem(at: from, to: to)
        }
    }

    /// 重複（ハードリンク）を除いた実容量
    static func sizes(_ model: ModelID) -> [String: String] {
        ["size.model": String(format: "%.1f MB", Double(IrodoriV5ModelBundle.installedBytes(at: KoePaths.irodoriStore)) / 1e6)]
    }
}
