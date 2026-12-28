import Foundation

public struct Stats: Sendable, Equatable {
    public let count: Int
    public let median: Double
    public let max: Double

    public init?(_ values: [Double]) {
        let sorted = values.filter(\.isFinite).sorted()
        guard let last = sorted.last else { return nil }
        count = sorted.count
        let mid = sorted.count / 2
        median = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
        max = last
    }
}

/// 経路 × モデル × 条件 × 種類 × 入力ごとの集計。異なるものは混ぜない
public struct SummaryRow: Sendable {
    public struct Key: Hashable, Sendable {
        public let route: Route, model: String, condition: String, kind: TrialKind, textID: String
    }
    public let key: Key
    public let attempts: Int
    public let successes: Int
    public let firstPCM: Stats?
    public let synthesis: Stats?
    public let load: Stats?
    public let rtf: Stats?
    public let output: Stats?
    /// プロセス全体の最大値（カーネル記録）。なければ観測最大値
    public let peakMiB: Double?

    public static func rows(_ trials: [Trial]) -> [SummaryRow] {
        let groups = Dictionary(grouping: trials.filter { $0.kind != .event && $0.kind != .prepare }) {
            Key(route: $0.route, model: $0.model, condition: $0.condition, kind: $0.kind, textID: $0.textID ?? "-")
        }
        return groups.map { key, group in
            let ok = group.filter { $0.outcome == .ok }
            // キャンセルの試行は、キャンセルできたことが成功
            let successes = key.kind == .cancel ? group.filter { $0.outcome == .cancelled }.count : ok.count
            return SummaryRow(key: key, attempts: group.count, successes: successes,
                              firstPCM: Stats(ok.compactMap(\.firstPCMMS)), synthesis: Stats(ok.compactMap(\.synthesisMS)),
                              load: Stats(ok.compactMap(\.loadMS)), rtf: Stats(ok.compactMap(\.rtf)),
                              output: Stats(ok.compactMap(\.firstOutputBufferMS)),
                              peakMiB: group.compactMap { $0.memPeakProcess ?? $0.memPeakSampled }.max())
        }.sorted {
            ($0.key.route.rawValue, $0.key.model, $0.key.condition, $0.key.kind.rawValue, $0.key.textID)
                < ($1.key.route.rawValue, $1.key.model, $1.key.condition, $1.key.kind.rawValue, $1.key.textID)
        }
    }

    public static func markdown(_ trials: [Trial]) -> String {
        func f(_ s: Stats?, _ d: Int = 0) -> String {
            s.map { String(format: "%.\(d)f / %.\(d)f", $0.median, $0.max) } ?? ""
        }
        var out = "| 経路 | モデル | 条件 | 種類 | 入力 | 成功/試行 | 最初のPCM ms 中央/最大 | 合成 ms 中央/最大 | ロード ms 中央/最大 | RTF 中央/最大 | 最初の出力バッファ ms 中央/最大 | ピーク MiB |\n"
        out += "|---|---|---|---|---|---|---|---|---|---|---|---|\n"
        for r in rows(trials) {
            out += "| \(r.key.route.rawValue) | \(r.key.model) | \(r.key.condition) | \(r.key.kind.rawValue) | \(r.key.textID) | \(r.successes)/\(r.attempts) | \(f(r.firstPCM)) | \(f(r.synthesis)) | \(f(r.load)) | \(f(r.rtf, 3)) | \(f(r.output)) | \(r.peakMiB.map { String(format: "%.0f", $0) } ?? "") |\n"
        }
        return out
    }
}

public enum CSV {
    static let header = ["date", "session", "route", "model", "kind", "condition", "text", "index", "outcome", "error",
                         "load_ms", "frontend_ms", "synthesis_ms", "first_pcm_ms", "complete_ms", "play_request_ms",
                         "first_output_buffer_ms", "audio_s", "rtf", "sample_rate", "rms_db", "mem_start_mib",
                         "mem_after_load_mib", "mem_peak_sampled_mib", "mem_peak_process_mib", "mem_end_mib",
                         "mem_available_mib", "pid", "process_age_ms", "breakdown", "engine", "environment", "note"]

    public static func text(_ trials: [Trial]) -> String {
        let iso = ISO8601DateFormatter()
        func n(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "" }
        func d(_ v: [String: String]) -> String { v.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") }
        let lines = trials.map { t -> String in
            let first: [String] = [iso.string(from: t.date), t.session, t.route.rawValue, t.model, t.kind.rawValue, t.condition,
                                   t.textID ?? "", t.index.map(String.init) ?? "", t.outcome.rawValue, t.error ?? ""]
            let times: [String] = [n(t.loadMS), n(t.frontendMS), n(t.synthesisMS), n(t.firstPCMMS), n(t.completeMS),
                                   n(t.playRequestMS), n(t.firstOutputBufferMS), n(t.audioSeconds), n(t.rtf),
                                   t.sampleRate.map(String.init) ?? "", n(t.rmsDB)]
            let memory: [String] = [n(t.memStart), n(t.memAfterLoad), n(t.memPeakSampled), n(t.memPeakProcess), n(t.memEnd),
                                    n(t.memAvailable), t.pid.map(String.init) ?? "", n(t.processAgeMS)]
            let rest: [String] = [d(t.breakdown.mapValues { String(format: "%.2f", $0) }), d(t.engine), d(t.environment), t.note ?? ""]
            return (first + times + memory + rest).map(escape).joined(separator: ",")
        }
        return ([header.joined(separator: ",")] + lines).joined(separator: "\n") + "\n"
    }

    static func escape(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
