// 在仓库根目录运行 swift Scripts/GenerateIcon.swift。
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let canvas = CGContext(
    data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
canvas.translateBy(x: 0, y: 1024)
canvas.scaleBy(x: 1, y: -1)

func fill(_ path: CGPath, colors: [CGFloat], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorSpace: space, colorComponents: colors, locations: nil, count: colors.count / 4)!
    canvas.saveGState()
    canvas.addPath(path)
    canvas.clip(using: .evenOdd)
    canvas.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    canvas.restoreGState()
}

// 与 modaPaste 共用连续圆角轮廓，白色底板宽 824 像素。
let plate = CGMutablePath()
plate.move(to: CGPoint(x: 352, y: 100))
for quarter in 0..<4 {
    let turn = CGAffineTransform(translationX: 512, y: 512)
        .rotated(by: CGFloat(quarter) * .pi / 2)
        .translatedBy(x: -512, y: -512)
    plate.addLine(to: CGPoint(x: 672, y: 100), transform: turn)
    plate.addCurve(to: CGPoint(x: 924, y: 352), control1: CGPoint(x: 848, y: 100),
                   control2: CGPoint(x: 924, y: 176), transform: turn)
}
plate.closeSubpath()
canvas.saveGState()
canvas.setShadow(offset: CGSize(width: 0, height: -12), blur: 16, color: CGColor(gray: 0.1, alpha: 0.16))
canvas.addPath(plate)
canvas.setFillColor(CGColor(gray: 1, alpha: 1))
canvas.fillPath()
canvas.restoreGState()
fill(plate, colors: [1, 1, 1, 1, 0.941, 0.948, 0.964, 1], from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924))

// 后片和前片之间露出 7 像素的白色底板。
let tab = CGMutablePath()
tab.move(to: CGPoint(x: 244, y: 386))
tab.addLine(to: CGPoint(x: 244, y: 355))
tab.addArc(tangent1End: CGPoint(x: 244, y: 268), tangent2End: CGPoint(x: 435, y: 268), radius: 87)
tab.addLine(to: CGPoint(x: 435, y: 268))
tab.addCurve(to: CGPoint(x: 557, y: 337), control1: CGPoint(x: 497, y: 268), control2: CGPoint(x: 491, y: 337))
tab.addLine(to: CGPoint(x: 345, y: 337))
tab.addCurve(to: CGPoint(x: 244, y: 386), control1: CGPoint(x: 304, y: 337), control2: CGPoint(x: 268, y: 355))
tab.closeSubpath()
fill(tab, colors: [0.60, 0.62, 1, 1, 0.41, 0.45, 0.93, 1],
     from: CGPoint(x: 323, y: 259), to: CGPoint(x: 341, y: 370))

let folder = CGMutablePath()
folder.move(to: CGPoint(x: 345, y: 344))
folder.addArc(tangent1End: CGPoint(x: 800, y: 344), tangent2End: CGPoint(x: 800, y: 750), radius: 96)
folder.addArc(tangent1End: CGPoint(x: 800, y: 750), tangent2End: CGPoint(x: 224, y: 750), radius: 96)
folder.addArc(tangent1End: CGPoint(x: 224, y: 750), tangent2End: CGPoint(x: 224, y: 344), radius: 96)
folder.addArc(tangent1End: CGPoint(x: 224, y: 344), tangent2End: CGPoint(x: 800, y: 344), radius: 121)
folder.closeSubpath()
fill(folder, colors: [
    0.46, 0.49, 0.97, 1,
    81 / 255, 90 / 255, 221 / 255, 1,
    0.23, 0.27, 0.76, 1,
], from: CGPoint(x: 373, y: 310), to: CGPoint(x: 626, y: 774))

// 两侧沿中心带错开半个齿距，齿根用圆弧过渡。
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

func metal(_ path: CGPath, blur: CGFloat, from start: CGPoint, to end: CGPoint) {
    canvas.saveGState()
    canvas.setShadow(offset: CGSize(width: 4, height: -blur / 2), blur: blur,
                     color: CGColor(srgbRed: 0.04, green: 0.07, blue: 0.28, alpha: 0.38))
    canvas.addPath(path)
    canvas.setFillColor(CGColor(gray: 1, alpha: 1))
    canvas.fillPath(using: .evenOdd)
    canvas.restoreGState()
    fill(path, colors: [
        1, 1, 1, 1,
        0.975, 0.98, 1, 1,
        0.88, 0.89, 0.94, 1,
    ], from: start, to: end)
}

let ring = CGMutablePath()
ring.addEllipse(in: CGRect(x: 585, y: 572, width: 86, height: 86))
ring.addEllipse(in: CGRect(x: 604, y: 591, width: 48, height: 48))
metal(ring, blur: 14, from: CGPoint(x: 612, y: 578), to: CGPoint(x: 654, y: 648))

// 先沿竖轴构造拉片和贯通的长孔，再绕连接点向左转 30°。
canvas.saveGState()
canvas.translateBy(x: 622, y: 624)
canvas.rotate(by: .pi / 6)
let neck = CGPath(roundedRect: CGRect(x: -15, y: -14, width: 30, height: 50),
                  cornerWidth: 15, cornerHeight: 15, transform: nil)
fill(neck, colors: [1, 1, 1, 1, 0.83, 0.85, 0.94, 1],
     from: CGPoint(x: -15, y: 0), to: CGPoint(x: 15, y: 0))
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
metal(pull, blur: 28, from: CGPoint(x: -26, y: 46), to: CGPoint(x: 43, y: 165))
canvas.restoreGState()

let bitmap = NSBitmapImageRep(cgImage: canvas.makeImage()!)
let png = bitmap.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: "Resources/modaZip.png"), options: .atomic)
