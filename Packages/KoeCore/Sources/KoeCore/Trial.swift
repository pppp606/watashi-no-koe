import Foundation

public enum ModelID: String, Codable, CaseIterable, Sendable {
    case irodori
    public var label: String { "Irodori" }
}

/// 計測の種類。集計は種類ごとに分け、初回と連続を混ぜない
public enum TrialKind: String, Codable, Sendable {
    case prepare      // 初回セットアップ（取得・展開・コンパイル）
    case preload      // 事前ロード
    case cold         // 新しいプロセスで、事前ロードなしの最初の要求
    case single       // 画面からの単発
    case warmup
    case continuous
    case interval     // 間隔を空けた短文（再生あり）
    case cancel
    case afterCancel  // 停止直後の次の要求
    case release
    case reload       // 解放後の再ロード
    case request      // 拡張・呼び出し側での1要求
    case event        // 途中経過（異常終了の切り分け用）
}

public enum Outcome: String, Codable, Sendable {
    case ok, failed, cancelled, timeout
    /// 開始の記録だけが残り、終了の記録がない。原因は断定しない
    case terminated
}

public enum Route: String, Codable, Sendable {
    case app, `extension`, caller
}

public struct Trial: Codable, Sendable {
    public var schema = 1
    public var id = UUID().uuidString
    public var date = Date()
    public var session: String
    public var route: Route
    public var model: String
    public var kind: TrialKind
    public var condition = "baseline"
    public var textID: String?
    public var index: Int?
    public var outcome: Outcome = .ok
    public var error: String?

    // 時間（ms、単調時計）。要求を 0 とする
    public var loadMS: Double?
    public var frontendMS: Double?
    public var synthesisMS: Double?
    public var firstPCMMS: Double?
    public var completeMS: Double?
    public var playRequestMS: Double?
    public var firstOutputBufferMS: Double?

    public var audioSeconds: Double?
    public var sampleRate: Int?
    public var rmsDB: Double?

    // メモリ（MiB、physical footprint）
    public var memStart: Double?
    public var memAfterLoad: Double?
    public var memPeakSampled: Double?
    public var memPeakProcess: Double?
    public var memEnd: Double?
    public var memAvailable: Double?

    public var pid: Int32?
    public var processAgeMS: Double?
    public var breakdown: [String: Double] = [:]
    public var engine: [String: String] = [:]
    public var environment: [String: String] = [:]
    public var note: String?

    public init(session: String, route: Route, model: String, kind: TrialKind) {
        self.session = session
        self.route = route
        self.model = model
        self.kind = kind
    }

    /// 合成時間（文章の処理を含む。ロード・再生・保存は除く）÷ 生成音声の長さ
    public var rtf: Double? {
        guard let synthesisMS, let audioSeconds, audioSeconds > 0 else { return nil }
        return synthesisMS / 1000 / audioSeconds
    }
}

public struct Sample: Sendable, Hashable, Identifiable {
    public let id: String
    public let text: String

    public static let all = [
        Sample(id: "short", text: "次、右です。"),
        Sample(id: "numbers", text: "次のバスは14時35分。あと7分です。"),
        Sample(id: "long", text: "次の分岐まで、あと300メートルです。分岐を左に進むと、しばらく平坦な道が続きます。バス停までの残り時間は、およそ25分です。"),
    ]
    public static let short = all[0]
    public static let long = all[2]
}
