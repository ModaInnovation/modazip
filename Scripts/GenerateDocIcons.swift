// Run from the repository root: swift Scripts/GenerateDocIcons.swift <output-dir>
import AppKit
import Foundation

private let size = 1024
private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private let icons: [(file: String, label: String)] = [
    ("DocZIP", "ZIP"),
    ("Doc7Z", "7Z"),
    ("DocRAR", "RAR"),
    ("DocTAR", "TAR"),
    ("DocGZ", "GZ"),
    ("DocTGZ", "TGZ"),
]

private func fillGradient(_ canvas: CGContext, _ path: CGPath, colors: [CGFloat], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorSpace: colorSpace, colorComponents: colors, locations: nil, count: colors.count / 4)!
    canvas.saveGState()
    canvas.addPath(path)
    canvas.clip(using: .evenOdd)
    canvas.drawLinearGradient(
        gradient,
        start: start,
        end: end,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    canvas.restoreGState()
}

private func makeSheetPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 198, y: 64))
    path.addLine(to: CGPoint(x: 662, y: 64))
    path.addLine(to: CGPoint(x: 882, y: 284))
    path.addLine(to: CGPoint(x: 882, y: 904))
    path.addArc(tangent1End: CGPoint(x: 882, y: 960), tangent2End: CGPoint(x: 826, y: 960), radius: 56)
    path.addLine(to: CGPoint(x: 198, y: 960))
    path.addArc(tangent1End: CGPoint(x: 142, y: 960), tangent2End: CGPoint(x: 142, y: 904), radius: 56)
    path.addLine(to: CGPoint(x: 142, y: 120))
    path.addArc(tangent1End: CGPoint(x: 142, y: 64), tangent2End: CGPoint(x: 198, y: 64), radius: 56)
    path.closeSubpath()
    return path
}

private func makeFlapPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 662, y: 64))
    path.addLine(to: CGPoint(x: 662, y: 248))
    path.addArc(tangent1End: CGPoint(x: 662, y: 284), tangent2End: CGPoint(x: 698, y: 284), radius: 36)
    path.addLine(to: CGPoint(x: 882, y: 284))
    path.closeSubpath()
    return path
}

private func drawEmblem(_ canvas: CGContext) {
    canvas.saveGState()
    // Center the GenerateIcon.swift zipper-folder emblem on the upper-middle sheet,
    // cleanly below the top-right dog-ear fold (y = 284).
    canvas.translateBy(x: 512, y: 472)
    canvas.scaleBy(x: 0.78, y: 0.78)
    canvas.translateBy(x: -512, y: -537)

    let tab = CGMutablePath()
    tab.move(to: CGPoint(x: 244, y: 386))
    tab.addLine(to: CGPoint(x: 244, y: 355))
    tab.addArc(tangent1End: CGPoint(x: 244, y: 268), tangent2End: CGPoint(x: 435, y: 268), radius: 87)
    tab.addLine(to: CGPoint(x: 435, y: 268))
    tab.addCurve(to: CGPoint(x: 557, y: 337), control1: CGPoint(x: 497, y: 268), control2: CGPoint(x: 491, y: 337))
    tab.addLine(to: CGPoint(x: 345, y: 337))
    tab.addCurve(to: CGPoint(x: 244, y: 386), control1: CGPoint(x: 304, y: 337), control2: CGPoint(x: 268, y: 355))
    tab.closeSubpath()
    fillGradient(
        canvas, tab,
        colors: [0.60, 0.62, 1, 1, 0.41, 0.45, 0.93, 1],
        from: CGPoint(x: 323, y: 259), to: CGPoint(x: 341, y: 370)
    )

    let folder = CGMutablePath()
    folder.move(to: CGPoint(x: 345, y: 344))
    folder.addArc(tangent1End: CGPoint(x: 800, y: 344), tangent2End: CGPoint(x: 800, y: 750), radius: 96)
    folder.addArc(tangent1End: CGPoint(x: 800, y: 750), tangent2End: CGPoint(x: 224, y: 750), radius: 96)
    folder.addArc(tangent1End: CGPoint(x: 224, y: 750), tangent2End: CGPoint(x: 224, y: 344), radius: 96)
    folder.addArc(tangent1End: CGPoint(x: 224, y: 344), tangent2End: CGPoint(x: 800, y: 344), radius: 121)
    folder.closeSubpath()

    canvas.saveGState()
    canvas.setShadow(
        offset: CGSize(width: 0, height: -8),
        blur: 14,
        color: CGColor(srgbRed: 0.14, green: 0.17, blue: 0.45, alpha: 0.16)
    )
    canvas.addPath(folder)
    canvas.setFillColor(CGColor(srgbRed: 81 / 255, green: 90 / 255, blue: 221 / 255, alpha: 1))
    canvas.fillPath()
    canvas.restoreGState()

    fillGradient(
        canvas, folder,
        colors: [
            0.46, 0.49, 0.97, 1,
            81 / 255, 90 / 255, 221 / 255, 1,
            0.23, 0.27, 0.76, 1,
        ],
        from: CGPoint(x: 373, y: 310), to: CGPoint(x: 626, y: 774)
    )

    canvas.setFillColor(CGColor(gray: 1, alpha: 1))
    canvas.fill(CGRect(x: 625, y: 344, width: 18, height: 242))
    for index in 0..<10 {
        let transform = CGAffineTransform(translationX: 634, y: CGFloat(362 + index * 23))
            .scaledBy(x: index.isMultiple(of: 2) ? -1 : 1, y: 1)
        let tooth = CGMutablePath()
        tooth.move(to: CGPoint(x: 8, y: -18))
        tooth.addLine(to: CGPoint(x: 9, y: -18))
        tooth.addQuadCurve(to: CGPoint(x: 15, y: -12), control: CGPoint(x: 9, y: -12))
        tooth.addLine(to: CGPoint(x: 23, y: -12))
        tooth.addArc(center: CGPoint(x: 23, y: 0), radius: 12, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        tooth.addLine(to: CGPoint(x: 15, y: 12))
        tooth.addQuadCurve(to: CGPoint(x: 9, y: 18), control: CGPoint(x: 9, y: 12))
        tooth.addLine(to: CGPoint(x: 8, y: 18))
        tooth.closeSubpath()
        canvas.saveGState()
        canvas.concatenate(transform)
        canvas.addPath(tooth)
        canvas.fillPath()
        canvas.restoreGState()
    }

    func drawMetal(_ path: CGPath, blur: CGFloat, from start: CGPoint, to end: CGPoint) {
        canvas.saveGState()
        canvas.setShadow(
            offset: CGSize(width: 4, height: -blur / 2),
            blur: blur,
            color: CGColor(srgbRed: 0.04, green: 0.07, blue: 0.28, alpha: 0.38)
        )
        canvas.addPath(path)
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        canvas.fillPath(using: .evenOdd)
        canvas.restoreGState()
        fillGradient(
            canvas, path,
            colors: [1, 1, 1, 1, 0.975, 0.98, 1, 1, 0.88, 0.89, 0.94, 1],
            from: start, to: end
        )
    }

    let ring = CGMutablePath()
    ring.addEllipse(in: CGRect(x: 585, y: 572, width: 86, height: 86))
    ring.addEllipse(in: CGRect(x: 604, y: 591, width: 48, height: 48))
    drawMetal(ring, blur: 14, from: CGPoint(x: 612, y: 578), to: CGPoint(x: 654, y: 648))

    canvas.saveGState()
    canvas.translateBy(x: 622, y: 624)
    canvas.rotate(by: .pi / 6)
    let neck = CGPath(roundedRect: CGRect(x: -15, y: -14, width: 30, height: 50),
                      cornerWidth: 15, cornerHeight: 15, transform: nil)
    fillGradient(
        canvas, neck,
        colors: [1, 1, 1, 1, 0.83, 0.85, 0.94, 1],
        from: CGPoint(x: -15, y: 0), to: CGPoint(x: 15, y: 0)
    )
    let pull = CGMutablePath()
    pull.move(to: CGPoint(x: 0, y: 6))
    pull.addCurve(to: CGPoint(x: 39, y: 42), control1: CGPoint(x: 21, y: 6), control2: CGPoint(x: 37, y: 20))
    pull.addLine(to: CGPoint(x: 47, y: 133))
    pull.addCurve(to: CGPoint(x: 0, y: 183), control1: CGPoint(x: 50, y: 163), control2: CGPoint(x: 30, y: 183))
    pull.addCurve(to: CGPoint(x: -47, y: 133), control1: CGPoint(x: -30, y: 183), control2: CGPoint(x: -50, y: 163))
    pull.addLine(to: CGPoint(x: -39, y: 42))
    pull.addCurve(to: CGPoint(x: 0, y: 6), control1: CGPoint(x: -37, y: 20), control2: CGPoint(x: -21, y: 6))
    pull.closeSubpath()
    pull.addRoundedRect(in: CGRect(x: -13, y: 44, width: 26, height: 91), cornerWidth: 13, cornerHeight: 13)
    drawMetal(pull, blur: 28, from: CGPoint(x: -26, y: 46), to: CGPoint(x: 43, y: 165))
    canvas.restoreGState()

    canvas.restoreGState()
}

private func drawLabel(_ canvas: CGContext, _ label: String) {
    let baseFont = NSFont.systemFont(ofSize: 162, weight: .heavy)
    let roundedDescriptor = baseFont.fontDescriptor.withDesign(.rounded)
    let font = roundedDescriptor.flatMap { NSFont(descriptor: $0, size: 162) } ?? baseFont
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(srgbRed: 61 / 255, green: 69 / 255, blue: 196 / 255, alpha: 1),
        .kern: 5.0,
    ]
    let text = NSAttributedString(string: label, attributes: attributes)
    let bounds = text.size()
    let origin = CGPoint(x: 512 - bounds.width / 2, y: 824 - bounds.height / 2)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: true)
    text.draw(at: origin)
    NSGraphicsContext.restoreGraphicsState()
}

private func renderIcon(label: String) -> Data {
    let canvas = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    canvas.translateBy(x: 0, y: CGFloat(size))
    canvas.scaleBy(x: 1, y: -1)

    let sheet = makeSheetPath()
    canvas.saveGState()
    canvas.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 20,
        color: CGColor(gray: 0.08, alpha: 0.18)
    )
    canvas.addPath(sheet)
    canvas.setFillColor(CGColor(gray: 1, alpha: 1))
    canvas.fillPath()
    canvas.restoreGState()

    fillGradient(
        canvas, sheet,
        colors: [1, 1, 1, 1, 0.945, 0.952, 0.970, 1],
        from: CGPoint(x: 512, y: 64), to: CGPoint(x: 512, y: 960)
    )

    canvas.saveGState()
    canvas.addPath(sheet)
    canvas.setStrokeColor(CGColor(srgbRed: 0.72, green: 0.75, blue: 0.84, alpha: 0.55))
    canvas.setLineWidth(2.5)
    canvas.strokePath()
    canvas.restoreGState()

    drawEmblem(canvas)
    drawLabel(canvas, label)

    // Dog-ear fold flap clipped to the document sheet silhouette.
    let flap = makeFlapPath()
    canvas.saveGState()
    canvas.addPath(sheet)
    canvas.clip()
    canvas.saveGState()
    canvas.setShadow(
        offset: CGSize(width: -4, height: -8),
        blur: 14,
        color: CGColor(srgbRed: 0.12, green: 0.15, blue: 0.30, alpha: 0.14)
    )
    canvas.addPath(flap)
    canvas.setFillColor(CGColor(gray: 1, alpha: 1))
    canvas.fillPath()
    canvas.restoreGState()
    fillGradient(
        canvas, flap,
        colors: [0.98, 0.985, 0.998, 1, 0.875, 0.895, 0.95, 1],
        from: CGPoint(x: 770, y: 174), to: CGPoint(x: 670, y: 274)
    )
    canvas.addPath(flap)
    canvas.setStrokeColor(CGColor(srgbRed: 0.68, green: 0.72, blue: 0.82, alpha: 0.55))
    canvas.setLineWidth(1.5)
    canvas.strokePath()
    canvas.restoreGState()

    let bitmap = NSBitmapImageRep(cgImage: canvas.makeImage()!)
    return bitmap.representation(using: .png, properties: [:])!
}

private func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    let stderr = Pipe()
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        throw NSError(
            domain: "GenerateDocIcons",
            code: Int(process.terminationStatus),
            userInfo: [NSLocalizedDescriptionKey: "\(executable) failed: \(message)"]
        )
    }
}

let outputPath = CommandLine.arguments.dropFirst().first ?? ".build/doc-icons"
let outputDir = URL(fileURLWithPath: outputPath, isDirectory: true)
let fm = FileManager.default
try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

let tempRoot = fm.temporaryDirectory.appendingPathComponent("modaZip-doc-icons-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: tempRoot, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: tempRoot) }

for item in icons {
    let iconset = tempRoot.appendingPathComponent("\(item.file).iconset", isDirectory: true)
    try fm.createDirectory(at: iconset, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: iconset) }

    let master = iconset.appendingPathComponent("icon_512x512@2x.png")
    try renderIcon(label: item.label).write(to: master, options: .atomic)

    for (px, filename) in [
        (16, "icon_16x16.png"),
        (32, "icon_32x32.png"),
        (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"),
        (256, "icon_256x256.png"),
        (512, "icon_512x512.png"),
    ] {
        try run("/usr/bin/sips", ["-z", "\(px)", "\(px)", master.path, "--out", iconset.appendingPathComponent(filename).path])
    }
    for (source, target) in [
        ("icon_32x32.png", "icon_16x16@2x.png"),
        ("icon_256x256.png", "icon_128x128@2x.png"),
        ("icon_512x512.png", "icon_256x256@2x.png"),
    ] {
        try fm.copyItem(at: iconset.appendingPathComponent(source), to: iconset.appendingPathComponent(target))
    }

    let destination = outputDir.appendingPathComponent("\(item.file).icns")
    try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", destination.path])
}
