import AVFAudio
import KoeCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct KoeApp: App {
    @StateObject private var bench = Bench()
    var body: some Scene {
        WindowGroup {
            BenchView().environmentObject(bench).preferredColorScheme(.light)
                .onAppear {
                    // 声の一覧の更新だけ。モデルの準備はここでは始めない
                    bench.styled = true // 画面では常にいまの声の設定を使う。基準の計測は起動引数で行う
                    if KoePaths.appGroup != nil { AVSpeechSynthesisProviderVoice.updateSpeechVoices() }
                    bench.runAutomatically()
                }
        }
    }
}

private let ink = Color(white: 0.08), sub = Color(white: 0.41), rule = Color(white: 0.88), fill = Color(white: 0.957)

struct BenchView: View {
    @EnvironmentObject private var bench: Bench
    @State private var showBench = false
    @State private var importing = false
    @State private var shared: Shared?
    @State private var renaming: SavedVoice?
    @State private var newName = ""
    @State private var removing: SavedVoice?
    @FocusState private var editing: Bool

    private struct Shared: Identifiable { let id = UUID(); let urls: [URL] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                stateLine
                field("文章", $bench.text)
                controls
                if let e = bench.error { Text(e).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("error") }
                if bench.selected == nil {
                    Text("声を探す間は、文章の最初の部分だけを読みます。保存すると全文を読みます。").font(.system(size: 13)).foregroundStyle(sub)
                }
                field("話し方（\(bench.style.count)文字・40文字くらいまで）", $bench.style)
                field("タグ", $bench.tag)
                Button(bench.selected == nil ? "この声を保存" : "変更を保存") { editing = false; bench.saveVoice() }
                    .buttonStyle(Solid()).disabled(!bench.canSave)
                voices
                DisclosureGroup(isExpanded: $showBench) { measurement.padding(.top, 12) } label: { Text("計測").foregroundStyle(sub) }
            }
            .padding(20)
        }
        .foregroundStyle(ink).background(.white).tint(ink)
        .scrollDismissesKeyboard(.immediately)
        .sheet(item: $shared) { ShareSheet(items: $0.urls) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { if case .success(let url) = $0 { bench.importVoice(url) } }
        .alert("名前を変更", isPresented: .init(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { v in
            TextField("名前", text: $newName)
            Button("変更") { bench.rename(v, newName) }
            Button("キャンセル", role: .cancel) {}
        }
        .confirmationDialog("「\(removing?.name ?? "")」を削除しますか？", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { v in
            Button("削除", role: .destructive) { bench.remove(v) }
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 13)).foregroundStyle(sub)
            TextField(label, text: text, axis: .vertical).focused($editing).lineLimit(1...6)
                .padding(12).background(fill, in: .rect(cornerRadius: 8))
        }.disabled(bench.activity != .idle)
    }

    private var voices: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("保存した声").font(.system(size: 13)).foregroundStyle(sub)
                Spacer()
                Button("音声ファイルから追加") { importing = true }.font(.system(size: 13)).frame(minHeight: 44)
            }
            ForEach(bench.library.voices) { v in
                HStack(spacing: 0) {
                    Button { editing = false; bench.use(v); if bench.canRun { bench.speak() } } label: {
                        HStack {
                            Text(v.name).font(.system(size: 17, weight: bench.selected?.id == v.id ? .bold : .regular))
                            Spacer()
                            if bench.selected?.id == v.id { Image(systemName: "checkmark") }
                        }.padding(.horizontal, 12).frame(minHeight: 48).contentShape(.rect)
                    }.accessibilityHint("この声で文章を読む")
                    Menu {
                        Button("名前を変更") { newName = v.name; renaming = v }
                        Button("削除", role: .destructive) { removing = v }
                    } label: { Image(systemName: "ellipsis").frame(width: 48, height: 48).contentShape(.rect) }
                        .accessibilityLabel("\(v.name)の操作")
                }.background(fill, in: .rect(cornerRadius: 8))
            }
        }.disabled(bench.activity != .idle)
    }

    private var measurement: some View {
        VStack(alignment: .leading, spacing: 16) {
            metrics
            HStack(spacing: 8) {
                Button("事前ロード") { bench.preload() }.buttonStyle(Outline()).disabled(!bench.canRun)
                Button("連続計測") { bench.runSuite() }.buttonStyle(Outline()).disabled(!bench.canRun)
                Button("結果を共有") { shared = Shared(urls: bench.export()) }.buttonStyle(Outline()).disabled(bench.activity != .idle)
            }
        }
    }

    private var metrics: some View {
        let t = bench.last
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) {
                Metric(label: t?.kind == .cold ? "初回の待ち" : "最初のPCM", value: t?.firstPCMMS ?? t?.loadMS, unit: "ms")
                Divider(); Metric(label: "合成", value: t?.synthesisMS, unit: "ms").padding(.leading, 12)
                Divider(); Metric(label: "ピークRAM", value: t?.memPeakProcess, unit: "MiB").padding(.leading, 12)
            }.fixedSize(horizontal: false, vertical: true)
            if let t {
                Text([t.model, t.kind.rawValue, t.textID, t.outcome.rawValue, t.rtf.map { String(format: "RTF %.3f", $0) },
                      t.loadMS.map { String(format: "ロード %.0f ms", $0) }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(sub)
            }
        }
    }

    private var stateLine: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(state).font(.system(size: 17, weight: .semibold)).accessibilityIdentifier("state")
                Spacer()
                if bench.activity == .idle, !bench.needsRestart, !bench.prepared {
                    Button(bench.installed ? "変換" : "取得 1.57 GB") { bench.setup() }.buttonStyle(Solid())
                }
            }
            if let p = bench.progress { ProgressView(value: min(1, max(0, p))) }
        }
    }

    private var state: String {
        if bench.activity != .idle { return bench.status.isEmpty ? "実行中" : bench.status }
        if bench.needsRestart { return "アプリを終了して開き直す" }
        if !bench.installed { return "モデルなし" }
        if !bench.prepared { return "変換が必要" }
        if bench.loaded { return "ロード済み" }
        return bench.usedModel == nil ? "未ロード（次が初回）" : "解放済み"
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("別の声を試す") { editing = false; bench.tryAnother() }.buttonStyle(Outline())
                .disabled(!playable || (bench.activity != .idle && bench.activity != .speaking))
            Text(bench.selected?.name ?? "seed \(String(bench.seed))").font(.system(size: 13)).foregroundStyle(sub).monospacedDigit()
            Spacer()
            Button {
                editing = false
                if bench.activity == .idle { bench.speak() } else { bench.stop() }
            } label: {
                Image(systemName: bench.activity == .idle ? "play.fill" : "stop.fill").font(.system(size: 22))
                    .frame(width: 56, height: 56).foregroundStyle(.white)
                    .background(ink.opacity(playable ? 1 : 0.35), in: .rect(cornerRadius: 8))
            }
            .disabled(!playable).accessibilityLabel(bench.activity == .idle ? "再生" : "停止")
        }
    }

    private var playable: Bool {
        bench.activity != .idle || (bench.canRun && !bench.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

private struct Metric: View {
    let label: String, value: Double?, unit: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 13)).foregroundStyle(sub)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.map { String(format: "%.0f", $0) } ?? "–").font(.system(size: 28, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(unit).font(.system(size: 12, weight: .semibold))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Outline: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 15)).padding(.horizontal, 12).frame(minHeight: 44)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(rule)).contentShape(.rect)
            .opacity(enabled ? (c.isPressed ? 0.5 : 1) : 0.35)
    }
}
private struct Solid: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 15, weight: .semibold)).padding(.horizontal, 14).frame(minHeight: 44)
            .foregroundStyle(.white).background(ink, in: .rect(cornerRadius: 8)).opacity(enabled ? (c.isPressed ? 0.6 : 1) : 0.35)
    }
}
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
