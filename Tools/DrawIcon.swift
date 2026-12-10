// Draws the VoicePad icon: a voice waveform on the CodePad glass tile, ending in a text cursor.
// Usage: swift Tools/DrawIcon.swift <out.png>   (1024×1024, macOS icon grid)
import AppKit

let size: CGFloat = 1024
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let rgb = { (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) in CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a) }
func gradient(_ c: [CGColor]) -> CGGradient { CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.displayP3), colors: c as CFArray, locations: nil)! }

// Tile: 824 pt squircle on the 1024 grid, soft drop shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(tilePath); ctx.setFillColor(rgb(20, 22, 40, 1)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState(); ctx.addPath(tilePath); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(52, 58, 98, 1), rgb(24, 26, 48, 1), rgb(10, 11, 22, 1)]),
                       start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// Accent glow behind the controller.
ctx.drawRadialGradient(gradient([rgb(56, 189, 248, 0.38), rgb(56, 189, 248, 0)]),
                       startCenter: CGPoint(x: 512, y: 470), startRadius: 0, endCenter: CGPoint(x: 512, y: 470), endRadius: 400, options: [])
// Glass sheen on the top half.
let sheen = CGMutablePath(); sheen.addRect(CGRect(x: 100, y: 560, width: 824, height: 364))
ctx.addPath(sheen); ctx.clip()
ctx.drawLinearGradient(gradient([rgb(255, 255, 255, 0.16), rgb(255, 255, 255, 0)]),
                       start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
ctx.restoreGState()
// Hairline rim, like glass catching light.
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
ctx.setStrokeColor(rgb(255, 255, 255, 0.14)); ctx.setLineWidth(4); ctx.strokePath()

// Waveform bars, tallest in the middle, then a caret: speech becoming text.
let heights: [CGFloat] = [120, 230, 360, 470, 360, 250, 150]
let accent = gradient([rgb(94, 234, 212, 1), rgb(56, 189, 248, 1), rgb(99, 102, 241, 1)])
ctx.saveGState()
let bars = CGMutablePath()
for (i, h) in heights.enumerated() {
    let x = 236 + CGFloat(i) * 78
    bars.addPath(CGPath(roundedRect: CGRect(x: x, y: 512 - h / 2, width: 44, height: h), cornerWidth: 22, cornerHeight: 22, transform: nil))
}
ctx.addPath(bars); ctx.clip()
ctx.drawLinearGradient(accent, start: CGPoint(x: 230, y: 760), end: CGPoint(x: 740, y: 260), options: [])
ctx.restoreGState()
// The caret, white like CodePad's controller.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: rgb(0, 0, 0, 0.4))
ctx.addPath(CGPath(roundedRect: CGRect(x: 790, y: 300, width: 26, height: 424), cornerWidth: 13, cornerHeight: 13, transform: nil))
ctx.setFillColor(rgb(255, 255, 255, 0.95)); ctx.fillPath()
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
