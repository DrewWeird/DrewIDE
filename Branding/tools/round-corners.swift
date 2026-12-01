// Makes the area outside the icon's rounded square transparent, keeping the neon glow.
// macOS only. Used to derive Branding/DrewIDE/App-rounded/ from the approved 1024 px icon.
//
//   swift round-corners.swift measure <icon.png>
//   swift round-corners.swift cut <icon.png> <out.png> <inset-px> <radius-px>
//
// Inside the rounded square the artwork stays fully opaque. Outside it, the black background is
// "unscreened": alpha = brightest channel, so pure black becomes transparent while the pink glow
// keeps its colour with partial transparency.
import AppKit

func load(_ path: String) -> (CGContext, Int, Int) {
	guard let img = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
		fatalError("cannot read \(path)")
	}
	let w = img.width, h = img.height
	let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
	                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
	                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
	ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
	return (ctx, w, h)
}

let args = CommandLine.arguments
let (ctx, w, h) = load(args[2])
let px = ctx.data!.assumingMemoryBound(to: UInt8.self)   // row 0 = top of the image
func bright(_ x: Int, _ y: Int) -> Int {
	let p = px + (y * w + x) * 4
	return Int(max(p[0], max(p[1], p[2])))
}

if args[1] == "measure" {
	// First strongly-lit pixel walking inward along each edge's midline and the 4 diagonals.
	let threshold = 150
	func firstHit(_ points: [(Int, Int)]) -> Int { points.firstIndex { bright($0.0, $0.1) >= threshold } ?? -1 }
	let mid = w / 2
	let left = firstHit((0..<mid).map { ($0, h / 2) })
	let right = firstHit((0..<mid).map { (w - 1 - $0, h / 2) })
	let top = firstHit((0..<mid).map { (w / 2, $0) })
	let bottom = firstHit((0..<mid).map { (w / 2, h - 1 - $0) })
	let diagTL = firstHit((0..<mid).map { ($0, $0) })
	let diagTR = firstHit((0..<mid).map { (w - 1 - $0, $0) })
	let diagBL = firstHit((0..<mid).map { ($0, h - 1 - $0) })
	let diagBR = firstHit((0..<mid).map { (w - 1 - $0, h - 1 - $0) })
	print("size \(w)x\(h)")
	print("edge hits  left \(left) right \(right) top \(top) bottom \(bottom)")
	print("diag hits  TL \(diagTL) TR \(diagTR) BL \(diagBL) BR \(diagBR)")
	// Rounded square inset b, radius r: the diagonal meets the arc at b + r(1 - 1/sqrt2).
	let b = Double([left, right, top, bottom].sorted()[1])
	for (name, d) in [("TL", diagTL), ("TR", diagTR), ("BL", diagBL), ("BR", diagBR)] {
		print("  radius from \(name): \(String(format: "%.1f", (Double(d) - b) / (1 - 1 / 2.0.squareRoot())))")
	}
	exit(0)
}

// cut
let inset = Double(args[4])!, radius = Double(args[5])!
let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let dst = out.data!.assumingMemoryBound(to: UInt8.self)

// Signed distance from a pixel centre to the rounded square (negative = inside).
func distance(_ x: Double, _ y: Double) -> Double {
	let half = (Double(w) - 2 * inset) / 2
	let cx = Double(w) / 2, cy = Double(h) / 2
	let qx = abs(x - cx) - (half - radius), qy = abs(y - cy) - (half - radius)
	let outside = (max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)).squareRoot()
	return outside + min(max(qx, qy), 0) - radius
}

// In premultiplied colour this is simple: unscreening an opaque pixel S over black gives alpha
// g = max(S)/255 and premultiplied colour S itself, and blending that with the opaque inside
// (mask m) also keeps colour S. So colour bytes are unchanged; only alpha = m + (1 - m) * g.
for y in 0..<h {
	for x in 0..<w {
		let i = (y * w + x) * 4
		let s = px + i, d = dst + i
		let m = min(max(0.5 - distance(Double(x) + 0.5, Double(y) + 0.5), 0), 1) // 1 inside, AA edge
		let g = Double(max(s[0], max(s[1], s[2]))) / 255
		d[0] = s[0]; d[1] = s[1]; d[2] = s[2]
		d[3] = UInt8((255 * (m + (1 - m) * g)).rounded())
	}
}

let cg = out.makeImage()!
let rep = NSBitmapImageRep(cgImage: cg)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3]))
print("wrote \(args[3])")
