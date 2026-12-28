// 「私の声」アプリアイコン（1024px）を書き出す：swift design/make-icon.swift <出力先.png> [案]
// シリーズ共通の型：白地に、太いペンで一筆書きした黒い線だけ。角丸はiOSがかける
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let choice = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "a"
let size = 1024
let s = CGFloat(size) / 120 // デザインは 120×120 の座標で描いている

// ICON_LAYER=1 のときは線だけを透明な地に描く（Icon Composer 形式 App/AppIcon.icon の層。白地は icon.json の fill で塗る）
let layerOnly = ProcessInfo.processInfo.environment["ICON_LAYER"] == "1"
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: (layerOnly ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1) // SVG と同じ上向きの座標
if !layerOnly {
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
}

// 始点と、3次ベジェ（制御点2つと終点）の並び
let designs: [String: (start: [CGFloat], curves: [[CGFloat]])] = [
    // 声の波：小さく始まって大きく振れ、すっと消える
    "a": ([10, 58], [[16, 46, 24, 44, 30, 56], [36, 70, 38, 74, 42, 62], [48, 44, 50, 20, 58, 20],
                     [68, 20, 66, 98, 76, 98], [86, 98, 88, 60, 110, 52]]),
    // 話している横顔：額・鼻・大きく開いた口・あご
    "b": ([52, 10], [[46, 24, 50, 34, 42, 42], [34, 50, 24, 54, 22, 60], [30, 66, 58, 58, 70, 64],
                     [66, 76, 40, 78, 34, 88], [36, 104, 62, 98, 84, 108]]),
    // 声の波：とがった振れ
    "c": ([12, 66], [[18, 60, 24, 54, 30, 46], [34, 54, 38, 66, 42, 74], [48, 56, 54, 36, 60, 18],
                     [66, 44, 70, 72, 77, 98], [82, 84, 86, 70, 92, 56], [98, 58, 104, 59, 110, 57]]),
]
guard let d = designs[choice] else { fatalError("案は \(designs.keys.sorted())") }

func flip(_ v: [CGFloat], _ i: Int) -> CGPoint { CGPoint(x: v[i], y: v[i + 1]) }
let raw = CGMutablePath()
raw.move(to: flip(d.start, 0))
for c in d.curves { raw.addCurve(to: flip(c, 4), control1: flip(c, 0), control2: flip(c, 2)) }
// 線の外接を中央に寄せ、幅・高さが80に収まるようにする
let box = raw.boundingBoxOfPath
let fit = min(1.2, 80 / box.width, 80 / box.height)
var t = CGAffineTransform(scaleX: s, y: s).translatedBy(x: 60, y: 60).scaledBy(x: fit, y: fit).translatedBy(x: -box.midX, y: -box.midY)
ctx.addPath(raw.copy(using: &t)!)
ctx.setStrokeColor(CGColor(srgbRed: 0x14/255, green: 0x14/255, blue: 0x14/255, alpha: 1))
ctx.setLineWidth(13 * s)
ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.strokePath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
