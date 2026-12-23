// Draws the Nivo 0.5.3 app icon at 1024 × 1024: a deep indigo ground with the warm-white
// companion peeking in from the bottom edge. The geometry comes from the approved sketch
// (Nivo 新应用图标方案) and is kept in the same 256-point box the sketch uses.
//
//   swift render-app-icon.swift <out.png>
//
// The image is full-bleed. iOS applies its own rounded mask to app icons, so the file does not
// draw the sketch's preview corners.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let scale = CGFloat(size) / 256

let indigo = CGColor(srgbRed: 0x30 / 255, green: 0x34 / 255, blue: 0x56 / 255, alpha: 1)
let cream = CGColor(srgbRed: 0xFF / 255, green: 0xF9 / 255, blue: 0xF2 / 255, alpha: 1)
let ink = CGColor(srgbRed: 0x35 / 255, green: 0x30 / 255, blue: 0x44 / 255, alpha: 1)

guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }
context.setAllowsAntialiasing(true)
context.setShouldAntialias(true)
context.interpolationQuality = .high
// The sketch's coordinates run from a top-left origin; a bitmap context starts at bottom-left.
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: scale, y: -scale)

// Ground.
context.setFillColor(indigo)
context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))

// The companion: one closed path, bottom edge on the icon's bottom edge.
let body = CGMutablePath()
body.move(to: CGPoint(x: 51, y: 256))
body.addLine(to: CGPoint(x: 51, y: 181))
body.addCurve(to: CGPoint(x: 77, y: 133), control1: CGPoint(x: 51, y: 157), control2: CGPoint(x: 59, y: 142))
body.addLine(to: CGPoint(x: 77, y: 120))
body.addCurve(to: CGPoint(x: 87, y: 109), control1: CGPoint(x: 77, y: 113), control2: CGPoint(x: 81, y: 109))
body.addCurve(to: CGPoint(x: 103, y: 122), control1: CGPoint(x: 94, y: 109), control2: CGPoint(x: 99, y: 114))
body.addCurve(to: CGPoint(x: 153, y: 122), control1: CGPoint(x: 119, y: 115), control2: CGPoint(x: 137, y: 115))
body.addCurve(to: CGPoint(x: 169, y: 109), control1: CGPoint(x: 157, y: 114), control2: CGPoint(x: 162, y: 109))
body.addCurve(to: CGPoint(x: 179, y: 120), control1: CGPoint(x: 175, y: 109), control2: CGPoint(x: 179, y: 113))
body.addLine(to: CGPoint(x: 179, y: 133))
body.addCurve(to: CGPoint(x: 205, y: 181), control1: CGPoint(x: 197, y: 142), control2: CGPoint(x: 205, y: 157))
body.addLine(to: CGPoint(x: 205, y: 256))
body.closeSubpath()
context.setFillColor(cream)
context.addPath(body)
context.fillPath()

// Eyes.
context.setFillColor(ink)
context.fillEllipse(in: CGRect(x: 100.5, y: 163.5, width: 11, height: 11))
context.fillEllipse(in: CGRect(x: 144.5, y: 163.5, width: 11, height: 11))

// A short, restrained smile.
context.setStrokeColor(ink)
context.setLineWidth(3)
context.setLineCap(.round)
let smile = CGMutablePath()
smile.move(to: CGPoint(x: 120, y: 188))
smile.addQuadCurve(to: CGPoint(x: 136, y: 188), control: CGPoint(x: 128, y: 195))
context.addPath(smile)
context.strokePath()

guard let image = context.makeImage() else { exit(1) }
let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "nivo-app-icon.png")
guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(destination, image, nil)
exit(CGImageDestinationFinalize(destination) ? 0 : 1)
