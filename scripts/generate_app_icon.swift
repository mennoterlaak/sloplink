#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let output = CommandLine.arguments.dropFirst().first
    ?? "brand/SlopLink-Marketing-1024.png"
let size = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
guard let context = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else { fatalError("Could not create icon context") }

let midnight = CGColor(red: 11 / 255, green: 18 / 255, blue: 32 / 255, alpha: 1)
let electricBlue = CGColor(red: 22 / 255, green: 119 / 255, blue: 255 / 255, alpha: 1)
let cyan = CGColor(red: 66 / 255, green: 217 / 255, blue: 255 / 255, alpha: 1)

context.setFillColor(midnight)
context.fill(CGRect(x: 0, y: 0, width: size, height: size))

// Match the website's canonical Ribbon S SVG coordinates. Core Graphics uses
// a bottom-left origin, so draw in the SVG's top-left coordinate space.
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: 1, y: -1)
context.setLineCap(.round)
context.setLineJoin(.round)

let bluePath = CGMutablePath()
bluePath.move(to: CGPoint(x: 755, y: 225))
bluePath.addLine(to: CGPoint(x: 500, y: 225))
bluePath.addCurve(
    to: CGPoint(x: 270, y: 380),
    control1: CGPoint(x: 355, y: 225),
    control2: CGPoint(x: 270, y: 290)
)
bluePath.addCurve(
    to: CGPoint(x: 470, y: 545),
    control1: CGPoint(x: 270, y: 465),
    control2: CGPoint(x: 335, y: 510)
)
bluePath.addLine(to: CGPoint(x: 550, y: 565))
bluePath.addCurve(
    to: CGPoint(x: 760, y: 730),
    control1: CGPoint(x: 685, y: 600),
    control2: CGPoint(x: 760, y: 660)
)
bluePath.addCurve(
    to: CGPoint(x: 540, y: 815),
    control1: CGPoint(x: 760, y: 790),
    control2: CGPoint(x: 690, y: 815)
)
bluePath.addLine(to: CGPoint(x: 285, y: 815))
context.addPath(bluePath)
context.setStrokeColor(electricBlue)
context.setLineWidth(170)
context.setLineCap(.butt)
context.strokePath()

let cyanPath = CGMutablePath()
cyanPath.move(to: CGPoint(x: 500, y: 322))
cyanPath.addCurve(
    to: CGPoint(x: 350, y: 400),
    control1: CGPoint(x: 395, y: 322),
    control2: CGPoint(x: 350, y: 350)
)
cyanPath.addCurve(
    to: CGPoint(x: 485, y: 505),
    control1: CGPoint(x: 350, y: 450),
    control2: CGPoint(x: 395, y: 480)
)
cyanPath.addLine(to: CGPoint(x: 565, y: 525))
cyanPath.addCurve(
    to: CGPoint(x: 690, y: 630),
    control1: CGPoint(x: 650, y: 546),
    control2: CGPoint(x: 690, y: 585)
)
cyanPath.addCurve(
    to: CGPoint(x: 600, y: 720),
    control1: CGPoint(x: 690, y: 675),
    control2: CGPoint(x: 660, y: 706)
)
context.addPath(cyanPath)
context.setStrokeColor(cyan)
context.setLineWidth(30)
context.setLineCap(.round)
context.strokePath()

guard let image = context.makeImage() else { fatalError("Could not render icon") }
let url = URL(fileURLWithPath: output)
try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
guard let destination = CGImageDestinationCreateWithURL(
    url as CFURL,
    UTType.png.identifier as CFString,
    1,
    nil
) else {
    fatalError("Could not create PNG destination")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("Could not write icon PNG") }
print(url.path)
