// Renders an icon centred on a solid background and writes a 24-bit BMP (the format Inno Setup's
// wizard images use). macOS only — run by Branding/make-assets.sh.
//
//   swift render-bmp.swift <icon.png> <out.bmp> <width> <height> <#RRGGBB> <icon-fraction> [y-offset-fraction]
import AppKit

let a = CommandLine.arguments
guard a.count >= 7, let w = Int(a[3]), let h = Int(a[4]), let frac = Double(a[6]) else {
	FileHandle.standardError.write("usage: render-bmp <icon> <out.bmp> <w> <h> <#RRGGBB> <icon-fraction> [y-offset]\n".data(using: .utf8)!)
	exit(2)
}
let yOffset = a.count > 7 ? Double(a[7]) ?? 0 : 0
let hex = a[5].trimmingCharacters(in: CharacterSet(charactersIn: "#"))
let rgb = UInt32(hex, radix: 16)!
let (br, bg, bb) = (CGFloat((rgb >> 16) & 0xFF) / 255, CGFloat((rgb >> 8) & 0xFF) / 255, CGFloat(rgb & 0xFF) / 255)

guard let icon = NSImage(contentsOfFile: a[1])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
	FileHandle.standardError.write("cannot read \(a[1])\n".data(using: .utf8)!); exit(1)
}
let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
ctx.setFillColor(red: br, green: bg, blue: bb, alpha: 1)
ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
let side = Double(min(w, h)) * frac
let x = (Double(w) - side) / 2
let y = (Double(h) - side) / 2 + Double(h) * yOffset   // CoreGraphics origin is bottom-left
ctx.draw(icon, in: CGRect(x: x, y: y, width: side, height: side))

// 24-bit BMP: BITMAPFILEHEADER + BITMAPINFOHEADER, bottom-up BGR rows padded to 4 bytes.
let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
let rowSize = (w * 3 + 3) & ~3
let imageSize = rowSize * h
var out = Data()
func le16(_ v: Int) { out.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
func le32(_ v: Int) { le16(v & 0xFFFF); le16((v >> 16) & 0xFFFF) }
out.append(contentsOf: Array("BM".utf8)); le32(54 + imageSize); le32(0); le32(54)
le32(40); le32(w); le32(h); le16(1); le16(24); le32(0); le32(imageSize); le32(2835); le32(2835); le32(0); le32(0)
for row in 0..<h {                       // CGContext memory is top-down; BMP rows are bottom-up
	let src = px + (h - 1 - row) * w * 4
	var line = [UInt8](repeating: 0, count: rowSize)
	for col in 0..<w {
		let p = src + col * 4                // opaque background, so premultiplied == straight colour
		line[col * 3] = p[2]; line[col * 3 + 1] = p[1]; line[col * 3 + 2] = p[0]
	}
	out.append(contentsOf: line)
}
try! out.write(to: URL(fileURLWithPath: a[2]))
