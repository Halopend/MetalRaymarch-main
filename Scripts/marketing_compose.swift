// Store-listing compositor for App Store screenshots. Run by Scripts/marketing_renders.sh.
//
//   swift Scripts/marketing_compose.swift downscale IN.png OUT.png WxH
//       High-quality downscale of a supersampled render to the exact store size.
//   swift Scripts/marketing_compose.swift compose PLATFORM IN.png OUT.png "Headline" "Subline" [LANG]
//   swift Scripts/marketing_compose.swift batch JOBS.tsv
//       TSV of platform, lang, in, out, headline, subline; composed in parallel.
//       Lays the render out as a store screenshot at the platform's exact size:
//       blurred backdrop from the render itself, headline + subline, and a drawn
//       device (iPhone, iPad, MacBook) or a floating visionOS window.
//
// Output PNGs are opaque sRGB (App Store Connect rejects alpha). Devices are drawn
// with CoreGraphics paths, so no third-party or Apple bezel artwork is needed.
import AppKit
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let sizes: [String: CGSize] = [
    "iphone": CGSize(width: 1320, height: 2868), "ipad": CGSize(width: 2064, height: 2752),
    "mac": CGSize(width: 2880, height: 1800), "vision": CGSize(width: 3840, height: 2160),
    "duo": CGSize(width: 2007, height: 2853),   // iPhone Duo inner (unfolded) display
]

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }

func load(_ path: String) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fail("cannot read \(path)") }
    return img
}

func makeContext(_ size: CGSize) -> CGContext {
    guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fail("no context") }
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    return ctx
}

func save(_ ctx: CGContext, _ path: String) {
    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                     UTType.png.identifier as CFString, 1, nil) else { fail("cannot write \(path)") }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { fail("cannot write \(path)") }
}

/// Draw `img` to fill `rect` (centre crop), clipped to `clip` if given.
func drawFill(_ ctx: CGContext, _ img: CGImage, in rect: CGRect, clip: CGPath? = nil) {
    let iw = CGFloat(img.width), ih = CGFloat(img.height)
    let s = max(rect.width / iw, rect.height / ih)
    let r = CGRect(x: rect.midX - iw * s / 2, y: rect.midY - ih * s / 2, width: iw * s, height: ih * s)
    ctx.saveGState()
    ctx.addPath(clip ?? CGPath(rect: rect, transform: nil)); ctx.clip()
    ctx.draw(img, in: r)
    ctx.restoreGState()
}

func rrect(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil)
}

func gray(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: a) }

/// Backdrop: the render itself, blurred and darkened, so each shot carries its scene's palette.
func backdrop(_ ctx: CGContext, _ img: CGImage, _ size: CGSize, blur: CGFloat, dim: CGFloat) {
    let small = CGSize(width: size.width / 8, height: size.height / 8)
    let sctx = makeContext(small)
    drawFill(sctx, img, in: CGRect(origin: .zero, size: small))
    let ci = CIImage(cgImage: sctx.makeImage()!).clampedToExtent()
        .applyingGaussianBlur(sigma: blur).cropped(to: CGRect(origin: .zero, size: small))
    let cictx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    let blurred = cictx.createCGImage(ci, from: ci.extent)!
    ctx.draw(blurred, in: CGRect(origin: .zero, size: size))
    // Darken more at the top, where the text sits.
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [gray(0, dim + 0.25), gray(0, dim)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: 0, y: size.height * 0.45),
                           options: [.drawsAfterEndLocation])
}

struct Caption { var headline: String; var subline: String; var lang: String }

/// Lines CoreText needs for `text` at `width`.
func lineCount(_ text: NSAttributedString, _ width: CGFloat) -> Int {
    let fs = CTFramesetterCreateWithAttributedString(text)
    let frame = CTFramesetterCreateFrame(fs, CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 100_000), transform: nil), nil)
    return CFArrayGetCount(CTFrameGetLines(frame))
}

/// Centred headline + subline whose top edge sits at `top`; returns the bottom y.
/// Each shrinks until it fits in two lines, so longer translations stay tidy. The
/// language attribute makes CoreText pick the right Han glyphs (ja vs zh-Hans vs
/// zh-Hant vs ko) and fallback fonts; bidi handles right-to-left scripts.
@discardableResult
func drawText(_ ctx: CGContext, _ cap: Caption, top: CGFloat, width: CGFloat,
              canvas: CGSize, headSize: CGFloat, subRatio: CGFloat = 0.46) -> CGFloat {
    let para = NSMutableParagraphStyle(); para.alignment = .center
    let langKey = NSAttributedString.Key(kCTLanguageAttributeName as String)
    func styled(_ str: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) -> NSAttributedString {
        para.lineSpacing = size * 0.05
        return NSAttributedString(string: str, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(white: 1, alpha: alpha), .paragraphStyle: para.copy(),
            langKey: cap.lang])
    }
    func fitted(_ str: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) -> NSAttributedString {
        var sz = size
        var text = styled(str, size: sz, weight: weight, alpha: alpha)
        while lineCount(text, width) > 2 && sz > size * 0.55 {
            sz *= 0.94; text = styled(str, size: sz, weight: weight, alpha: alpha)
        }
        return text
    }
    let head = fitted(cap.headline, size: headSize, weight: .bold, alpha: 1)
    let sub = fitted(cap.subline, size: headSize * subRatio, weight: .medium, alpha: 0.8)
    var y = top
    for (text, gap) in [(head, headSize * 0.30), (sub, CGFloat(0))] where text.length > 0 {
        let fs = CTFramesetterCreateWithAttributedString(text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil,
                                                               CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        let rect = CGRect(x: (canvas.width - width) / 2, y: y - ceil(fit.height), width: width, height: ceil(fit.height))
        let frame = CTFramesetterCreateFrame(fs, CFRange(), CGPath(rect: rect, transform: nil), nil)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: headSize * 0.25, color: gray(0, 0.5))
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
        y = rect.minY - gap
    }
    return y
}

func dropShadow(_ ctx: CGContext, _ path: CGPath, _ blur: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -blur * 0.3), blur: blur, color: gray(0, 0.6))
    ctx.addPath(path); ctx.setFillColor(gray(0.05)); ctx.fillPath()
    ctx.restoreGState()
}

/// Phone/tablet slab: frame, rim highlight, screen with the render.
func drawSlab(_ ctx: CGContext, _ img: CGImage, outer: CGRect, bezel: CGFloat, radius: CGFloat, phone: Bool,
              duo: Bool = false) {
    let outerPath = rrect(outer, radius)
    dropShadow(ctx, outerPath, outer.width * 0.06)
    // Side buttons (drawn first so the frame overlaps them).
    ctx.setFillColor(gray(0.22))
    let bw = outer.width * 0.012, h = outer.height
    if duo {     // unfolded: buttons on the top edge, right half
        ctx.addPath(rrect(CGRect(x: outer.maxX - outer.width * 0.30, y: outer.maxY - bw, width: outer.width * 0.10, height: bw * 2), bw)); ctx.fillPath()
        ctx.addPath(rrect(CGRect(x: outer.maxX - outer.width * 0.17, y: outer.maxY - bw, width: outer.width * 0.06, height: bw * 2), bw)); ctx.fillPath()
    } else if phone {
        for (y0, len) in [(0.80, 0.045), (0.71, 0.075), (0.61, 0.075)] {
            ctx.addPath(rrect(CGRect(x: outer.minX - bw, y: outer.minY + h * CGFloat(y0) - h * CGFloat(len),
                                     width: bw * 2, height: h * CGFloat(len)), bw)); ctx.fillPath()
        }
        ctx.addPath(rrect(CGRect(x: outer.maxX - bw, y: outer.minY + h * 0.62, width: bw * 2, height: h * 0.11), bw)); ctx.fillPath()
    } else {
        ctx.addPath(rrect(CGRect(x: outer.maxX - outer.width * 0.18, y: outer.maxY - bw, width: outer.width * 0.08, height: bw * 2), bw)); ctx.fillPath()
    }
    // Frame: dark titanium with a soft vertical sheen.
    ctx.saveGState(); ctx.addPath(outerPath); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [gray(0.30), gray(0.16), gray(0.24)] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: outer.minX, y: 0), end: CGPoint(x: outer.maxX, y: 0), options: [])
    ctx.restoreGState()
    let rimInset = bezel * 0.22
    ctx.addPath(rrect(outer.insetBy(dx: rimInset, dy: rimInset), radius - rimInset))
    ctx.setFillColor(gray(0.02)); ctx.fillPath()
    let screen = outer.insetBy(dx: bezel, dy: bezel)
    drawFill(ctx, img, in: screen, clip: rrect(screen, radius - bezel))
    if duo {     // punch-hole camera on the right half (no crease: the screen reads as one)
        let d = screen.width * 0.032
        ctx.addEllipse(in: CGRect(x: screen.midX + screen.width * 0.25 - d / 2, y: screen.maxY - screen.width * 0.03 - d, width: d, height: d))
        ctx.setFillColor(gray(0)); ctx.fillPath()
    } else if phone {   // Dynamic Island
        let iw = screen.width * 0.29, ih = screen.width * 0.085
        ctx.addPath(rrect(CGRect(x: screen.midX - iw / 2, y: screen.maxY - screen.width * 0.03 - ih, width: iw, height: ih), ih / 2))
        ctx.setFillColor(gray(0)); ctx.fillPath()
    } else {     // front camera in the top bezel
        let d = bezel * 0.28
        ctx.addEllipse(in: CGRect(x: outer.midX - d / 2, y: outer.maxY - bezel / 2 - d / 2, width: d, height: d))
        ctx.setFillColor(gray(0.12)); ctx.fillPath()
    }
}

func composePortrait(_ ctx: CGContext, _ img: CGImage, _ size: CGSize, phone: Bool, cap: Caption,
                     duo: Bool = false) {
    backdrop(ctx, img, size, blur: 18, dim: 0.35)
    let headSize = size.width * (duo ? 0.070 : phone ? 0.085 : 0.066)
    let textBottom = drawText(ctx, cap, top: size.height * 0.955,
                              width: size.width * 0.88, canvas: size, headSize: headSize, subRatio: 0.56)
    // Device: screen keeps the store aspect; fit below the text, bleeding past the bottom edge a little.
    let aspect = size.height / size.width
    let bezelFrac: CGFloat = duo ? 0.026 : phone ? 0.034 : 0.042
    let gap = size.height * 0.035
    let avail = textBottom - gap + size.height * (phone ? 0.10 : 0.06)
    var dw = size.width * (duo ? 0.84 : phone ? 0.80 : 0.84)
    func outerH(_ w: CGFloat) -> CGFloat { (w * (1 - 2 * bezelFrac)) * aspect + 2 * w * bezelFrac }
    if outerH(dw) > avail { dw = avail / outerH(1) }
    let outer = CGRect(x: (size.width - dw) / 2, y: textBottom - gap - outerH(dw), width: dw, height: outerH(dw))
    drawSlab(ctx, img, outer: outer, bezel: dw * bezelFrac, radius: dw * (duo ? 0.075 : phone ? 0.155 : 0.06),
             phone: phone, duo: duo)
}

func composeMac(_ ctx: CGContext, _ img: CGImage, _ size: CGSize, cap: Caption) {
    backdrop(ctx, img, size, blur: 18, dim: 0.35)
    let textBottom = drawText(ctx, cap, top: size.height * 0.93,
                              width: size.width * 0.8, canvas: size, headSize: size.height * 0.072)
    let aspect = size.height / size.width   // 16:10 screen
    let baseH: CGFloat = 0.028, bezel: CGFloat = 0.022, chin: CGFloat = 0.03
    func lidH(_ w: CGFloat) -> CGFloat { (w - 2 * w * bezel) * aspect + w * (bezel + chin) }
    let avail = textBottom - size.height * 0.05 - size.height * 0.04
    var sw = size.width * 0.70
    if lidH(sw) + sw * baseH > avail { sw = avail / (lidH(1) + baseH) }
    let baseY = size.height * 0.04
    let lid = CGRect(x: (size.width - sw) / 2, y: baseY + sw * baseH * 0.55, width: sw, height: lidH(sw))
    let lidPath = rrect(lid, sw * 0.022)
    dropShadow(ctx, lidPath, sw * 0.05)
    ctx.addPath(lidPath); ctx.setFillColor(gray(0.62)); ctx.fillPath()
    let inner = lid.insetBy(dx: sw * 0.003, dy: sw * 0.003)
    ctx.addPath(rrect(inner, sw * 0.019)); ctx.setFillColor(gray(0.03)); ctx.fillPath()
    let screen = CGRect(x: lid.minX + sw * bezel, y: lid.minY + sw * chin, width: sw * (1 - 2 * bezel),
                        height: sw * (1 - 2 * bezel) * aspect)
    drawFill(ctx, img, in: screen, clip: rrect(screen, sw * 0.008))
    let nw = sw * 0.1, nh = sw * 0.018   // notch
    ctx.addPath(rrect(CGRect(x: lid.midX - nw / 2, y: screen.maxY - nh, width: nw, height: nh + sw * 0.004), sw * 0.006))
    ctx.setFillColor(gray(0.03)); ctx.fillPath()
    // Base: wider aluminium slab with a thumb notch.
    let base = CGRect(x: lid.midX - sw * 0.56, y: baseY, width: sw * 1.12, height: sw * baseH)
    let basePath = CGMutablePath()
    basePath.addRoundedRect(in: base, cornerWidth: sw * 0.012, cornerHeight: base.height * 0.45)
    ctx.saveGState(); ctx.addPath(basePath); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [gray(0.82), gray(0.66), gray(0.42)] as CFArray, locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: base.maxY), end: CGPoint(x: 0, y: base.minY), options: [])
    ctx.restoreGState()
    ctx.addPath(rrect(CGRect(x: base.midX - sw * 0.07, y: base.maxY - sw * 0.007, width: sw * 0.14, height: sw * 0.009), sw * 0.004))
    ctx.setFillColor(gray(0.55)); ctx.fillPath()
}

func composeVision(_ ctx: CGContext, _ img: CGImage, _ size: CGSize, cap: Caption) {
    // The render is the environment; a visionOS-style window floats in it.
    drawFill(ctx, img, in: CGRect(origin: .zero, size: size))
    backdrop(ctx, img, size, blur: 6, dim: 0.30)
    let textBottom = drawText(ctx, cap, top: size.height * 0.93,
                              width: size.width * 0.8, canvas: size, headSize: size.height * 0.07)
    let maxH = textBottom - size.height * 0.07 - size.height * 0.07
    var ww = size.width * 0.66
    if ww * 10 / 16 > maxH { ww = maxH * 16 / 10 }
    let win = CGRect(x: (size.width - ww) / 2, y: size.height * 0.10, width: ww, height: ww * 10 / 16)
    let path = rrect(win, ww * 0.035)
    dropShadow(ctx, path, ww * 0.05)
    drawFill(ctx, img, in: win, clip: path)
    ctx.addPath(path); ctx.setStrokeColor(gray(1, 0.35)); ctx.setLineWidth(ww * 0.0025); ctx.strokePath()
    // Window grabber below the window.
    let gw = ww * 0.07, gh = ww * 0.009
    ctx.addPath(rrect(CGRect(x: win.midX - gw / 2, y: win.minY - ww * 0.025 - gh, width: gw, height: gh), gh / 2))
    ctx.setFillColor(gray(1, 0.75)); ctx.fillPath()
}

func compose(_ platform: String, _ input: String, _ output: String, _ cap: Caption) {
    guard let size = sizes[platform] else { fail("unknown platform \(platform)") }
    let img = load(input)
    let ctx = makeContext(size)
    switch platform {
    case "iphone": composePortrait(ctx, img, size, phone: true, cap: cap)
    case "ipad": composePortrait(ctx, img, size, phone: false, cap: cap)
    case "duo": composePortrait(ctx, img, size, phone: true, cap: cap, duo: true)
    case "mac": composeMac(ctx, img, size, cap: cap)
    default: composeVision(ctx, img, size, cap: cap)
    }
    try? FileManager.default.createDirectory(atPath: (output as NSString).deletingLastPathComponent,
                                             withIntermediateDirectories: true)
    save(ctx, output)
}

let args = CommandLine.arguments
guard args.count >= 2 else { fail("usage: marketing_compose.swift downscale|compose|batch …") }
switch args[1] {
case "downscale":
    guard args.count == 5 else { fail("downscale IN OUT WxH") }
    let wh = args[4].split(separator: "x").compactMap { Double($0) }
    guard wh.count == 2 else { fail("bad size \(args[4])") }
    let size = CGSize(width: wh[0], height: wh[1])
    let ctx = makeContext(size)
    drawFill(ctx, load(args[2]), in: CGRect(origin: .zero, size: size))
    save(ctx, args[3])
case "compose":
    guard args.count >= 7 else { fail("compose PLATFORM IN OUT HEADLINE SUBLINE [LANG]") }
    compose(args[2], args[3], args[4], Caption(headline: args[5], subline: args[6], lang: args.count > 7 ? args[7] : "en"))
case "batch":
    // TSV lines: platform, lang, input, output, headline, subline. Runs in parallel.
    guard args.count == 3, let text = try? String(contentsOfFile: args[2], encoding: .utf8) else { fail("batch JOBS.tsv") }
    let jobs = text.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        .filter { $0.count == 6 }
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
        let j = jobs[i]
        autoreleasepool { compose(j[0], j[2], j[3], Caption(headline: j[4], subline: j[5], lang: j[1])) }
    }
    print("composed \(jobs.count) layout(s)")
default: fail("unknown command \(args[1])")
}
