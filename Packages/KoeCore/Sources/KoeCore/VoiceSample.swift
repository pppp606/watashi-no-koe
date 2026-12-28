import Foundation

/// 声を探すときに読む範囲。Irodori は長い文章を分けて合成し、参照音声がないと分けた所で声が変わるため、1回で作れる長さに収める
public enum VoiceSample {
    /// 長い順の候補。文の終わり、読点、文字数の順に切る。先頭から試し、分割されなかったものを使う
    public static func candidates(_ text: String, limit: Int = 60) -> [String] {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return [] }
        var found: [String] = source.count <= limit ? [source] : []
        for marks in ["。！？!?\n", "、,"] {
            let ends = source.indices.filter { marks.contains(source[$0]) }.map { source[...$0] }.filter { $0.count <= limit && $0.count >= 8 }
            found += ends.reversed().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        found += [40, 20].filter { $0 < source.count }.map { String(source.prefix($0)) }
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }
}
