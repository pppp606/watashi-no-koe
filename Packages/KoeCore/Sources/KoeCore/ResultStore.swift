import Foundation

/// 1行1試行の JSONL。1つのファイルに書くのは1プロセスだけにする（アプリと拡張で分ける）
public final class ResultStore: @unchecked Sendable {
    public let url: URL
    private let marker: URL
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
        marker = url.appendingPathExtension("running")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    /// 試行の開始を残す。終了の記録前にプロセスが消えたら `recover` で分かる
    public func begin(_ trial: Trial) {
        lock.withLock { try? Self.encoder().encode(trial).write(to: marker, options: .atomic) }
    }

    public func append(_ trial: Trial) throws {
        try lock.withLock {
            var line = try Self.encoder().encode(trial)
            line.append(0x0A)
            if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.synchronize()
            if trial.kind != .event { try? FileManager.default.removeItem(at: marker) }
        }
    }

    /// 前回のプロセスが試行の途中で終わっていれば、その試行を terminated として記録する
    @discardableResult
    public func recover() -> Trial? {
        let found: Trial? = lock.withLock {
            guard let data = try? Data(contentsOf: marker) else { return nil }
            try? FileManager.default.removeItem(at: marker)
            return try? Self.decoder().decode(Trial.self, from: data)
        }
        guard var trial = found else { return nil }
        trial.outcome = .terminated
        trial.error = "終了の記録がない。原因は端末ログで確認する"
        try? append(trial)
        return trial
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func load() -> [Trial] { Self.parse((try? Data(contentsOf: url)) ?? Data()) }

    /// 途中で切れた行は飛ばす
    public static func parse(_ data: Data) -> [Trial] {
        data.split(separator: 0x0A).compactMap { try? decoder().decode(Trial.self, from: Data($0)) }
    }
}
