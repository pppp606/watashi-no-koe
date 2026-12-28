import Foundation
import KoeCore

/// 保存した声。音声ファイルを参照音声に使うので、文が変わっても同じ声に寄る
struct SavedVoice: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var seed: Int
    var tag: String
    var style: String

    /// OS に登録する識別子。名前を変えても変わらない（OS は先頭に拡張の Bundle ID を付ける）
    var voiceID: String { "local.watashi.koe.irodori.voice.\(id.uuidString.lowercased())" }
    func request(_ text: String, reference: URL) -> SynthesisRequest {
        SynthesisRequest(text: tag + text, style: style, seed: UInt32(clamping: seed), reference: reference)
    }
}

/// 声の一覧と参照音声。拡張を含むビルドでは App Group に置き、拡張は読むだけにする。結果の共有には含めない
struct VoiceLibrary {
    private let folder = KoePaths.root.appendingPathComponent("voices", isDirectory: true)
    private var index: URL { folder.appendingPathComponent("voices.json") }
    private(set) var voices: [SavedVoice] = []

    init() {
        guard let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([SavedVoice].self, from: data) else { return }
        voices = saved.filter { FileManager.default.fileExists(atPath: audio($0).path) }
    }

    /// 以前の版がアプリの領域に置いた声を、拡張から読める場所へ移す
    static func adoptAppVoices() throws {
        let old = KoePaths.support.appendingPathComponent("voices", isDirectory: true)
        let new = KoePaths.root.appendingPathComponent("voices", isDirectory: true)
        guard old != new, FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: new.path) else { return }
        try FileManager.default.createDirectory(at: KoePaths.root, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: old, to: new)
    }

    func audio(_ v: SavedVoice) -> URL { folder.appendingPathComponent("\(v.id.uuidString).wav") }

    /// 使っていない最小の番号を付ける
    var nextName: String { "声\((1...).first { n in !voices.contains { $0.name == "声\(n)" } }!)" }

    mutating func add(_ v: SavedVoice, wav: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try wav.write(to: audio(v), options: .atomic)
        try replace(voices + [v])
    }
    mutating func update(_ v: SavedVoice) throws { try replace(voices.map { $0.id == v.id ? v : $0 }) }
    mutating func remove(_ v: SavedVoice) throws {
        try replace(voices.filter { $0.id != v.id })
        try? FileManager.default.removeItem(at: audio(v))
    }
    private mutating func replace(_ new: [SavedVoice]) throws {
        try JSONEncoder().encode(new).write(to: index, options: .atomic)
        voices = new
    }
}
