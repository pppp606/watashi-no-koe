import Foundation

public enum PCM {
    public static func rmsDB(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return -.infinity }
        let mean = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        return mean > 0 ? 10 * log10(mean) : -.infinity
    }

    /// 聴き比べの音量を揃える倍率。ピークが 0.99 を超えないようにする。保存する WAV には掛けない
    public static func gain(_ samples: [Float], targetDB: Double = -20) -> Float {
        let rms = rmsDB(samples)
        let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
        guard rms.isFinite, peak > 0 else { return 1 }
        return min(Float(pow(10, (targetDB - rms) / 20)), 0.99 / peak)
    }

    /// 本来のサンプルレートのまま 16bit モノラル WAV にする
    public static func wav(_ samples: [Float], sampleRate: Int) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: "RIFF".utf8); put(bytes + 36); data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(sampleRate)); put(UInt32(sampleRate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: "data".utf8); put(bytes)
        for s in samples { put(Int16((max(-1, min(1, s)) * 32767).rounded())) }
        return data
    }

    /// `wav` で書いたファイルを読む
    public static func read(wav data: Data) -> (samples: [Float], sampleRate: Int)? {
        let b = [UInt8](data)
        guard b.count > 44, b[0...3].elementsEqual("RIFF".utf8), b[36...39].elementsEqual("data".utf8) else { return nil }
        let rate = Int(b[24]) | Int(b[25]) << 8 | Int(b[26]) << 16 | Int(b[27]) << 24
        let samples = stride(from: 44, to: b.count - 1, by: 2).map { Float(Int16(bitPattern: UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8)) / 32767 }
        return (samples, rate)
    }
}

/// SSML から読み上げる本文を取り出す
public enum SSML {
    private final class Reader: NSObject, XMLParserDelegate {
        var text = ""
        var skip = 0
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            if e == "sub", let alias = a["alias"] { if skip == 0 { text += alias }; skip += 1; return }
            if skip > 0 || ["metadata", "meta", "desc"].contains(e) { skip += 1 }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if skip > 0 { skip -= 1 }
            else if e == "p" || e == "s" { text += "\n" }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if skip == 0 { text += s } }
    }

    public static func plainText(_ ssml: String) -> String {
        let trimmed = ssml.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<") else { return trimmed }
        let reader = Reader()
        let parser = XMLParser(data: Data(trimmed.utf8))
        parser.delegate = reader
        guard parser.parse() else { return "" }
        return reader.text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
