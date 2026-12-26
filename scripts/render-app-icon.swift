import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Original vector identity. System icon masks/materials remain the platform's responsibility.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let colors = [CGColor(red: 0.025, green: 0.045, blue: 0.13, alpha: 1),
              CGColor(red: 0.16, green: 0.10, blue: 0.32, alpha: 1)] as CFArray
let field = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
context.drawLinearGradient(field, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])
let ribbon = CGMutablePath()
ribbon.move(to: CGPoint(x: -160, y: 200))
ribbon.addCurve(to: CGPoint(x: 560, y: 720), control1: CGPoint(x: 80, y: 1050), control2: CGPoint(x: 260, y: -110))
ribbon.addCurve(to: CGPoint(x: 1200, y: 480), control1: CGPoint(x: 790, y: 1200), control2: CGPoint(x: 930, y: 130))
context.saveGState()
context.addPath(ribbon.copy(strokingWithWidth: 170, lineCap: .round, lineJoin: .round, miterLimit: 1))
context.clip()
let spectrum = [CGColor(red: 0.14, green: 0.42, blue: 0.99, alpha: 1),
                CGColor(red: 0.85, green: 0.21, blue: 0.67, alpha: 1),
                CGColor(red: 1, green: 0.71, blue: 0.18, alpha: 1),
                CGColor(red: 0.5, green: 0.9, blue: 0.88, alpha: 1)] as CFArray
context.drawLinearGradient(CGGradient(colorsSpace: space, colors: spectrum, locations: [0, 0.42, 0.72, 1])!,
                           start: CGPoint(x: 0, y: 0), end: CGPoint(x: 1024, y: 800), options: [])
context.restoreGState()
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
let base = NSFont.systemFont(ofSize: 640, weight: .black)
let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 640) } ?? base
let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.25); shadow.shadowBlurRadius = 22; shadow.shadowOffset = NSSize(width: 0, height: -10)
let text = NSAttributedString(string: "R", attributes: [.font: font, .foregroundColor: NSColor.white, .shadow: shadow])
let bounds = text.size()
text.draw(at: CGPoint(x: (1024 - bounds.width) / 2, y: (1024 - bounds.height) / 2 + 28))
NSGraphicsContext.restoreGraphicsState()
let image = context.makeImage()!
let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
precondition(CGImageDestinationFinalize(destination))
