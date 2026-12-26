import SwiftUI

#if DEBUG
/// Original, deterministic sleeves used only by the explicitly labelled design study.
struct StudyArtwork: View {
    let seed: Int

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 1_000, y: size.height / 1_000)
            let index = ((seed % 6) + 6) % 6
            switch index {
            case 0: StudySleeve.silk(in: &context)
            case 1: StudySleeve.orbit(in: &context)
            case 2: StudySleeve.print(in: &context)
            case 3: StudySleeve.relief(in: &context)
            case 4: StudySleeve.rhythm(in: &context)
            default: StudySleeve.bloom(in: &context)
            }
            StudySleeve.imprint(index: index, in: &context)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .accessibilityHidden(true)
    }
}

private enum StudySleeve {
    private static let bounds = CGRect(x: 0, y: 0, width: 1_000, height: 1_000)

    private static func color(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }

    /// Fine parallel filaments turn through a violet-to-citrus fold, like woven light.
    static func silk(in context: inout GraphicsContext) {
        context.fill(Path(bounds), with: .color(color(0x0A1026)))
        let palette = [color(0x244DF5), color(0x9167FF), color(0xFF66AE), color(0xFFB651), color(0xDDF399)]
        for index in 0..<86 {
            let step = CGFloat(index)
            var thread = Path()
            thread.move(to: CGPoint(x: -210, y: 535 + step * 9))
            thread.addCurve(
                to: CGPoint(x: 1_080, y: 160 + step * 6),
                control1: CGPoint(x: 690 - step * 3, y: 1_000 - step * 3),
                control2: CGPoint(x: 95 + step * 5, y: -510 + step * 10)
            )
            context.stroke(thread, with: .linearGradient(
                Gradient(colors: palette),
                startPoint: CGPoint(x: 90, y: 900), endPoint: CGPoint(x: 890, y: 160)
            ), style: StrokeStyle(lineWidth: index.isMultiple(of: 4) ? 7 : 3, lineCap: .round))
        }
        var inset = Path()
        inset.move(to: CGPoint(x: 80, y: 90))
        inset.addLine(to: CGPoint(x: 260, y: 90))
        context.stroke(inset, with: .color(color(0xDDF399)), lineWidth: 3)
    }

    /// A dense gold orbit sits off-centre in a midnight field, with one eclipsing disc.
    static func orbit(in context: inout GraphicsContext) {
        context.fill(Path(bounds), with: .linearGradient(
            Gradient(colors: [color(0x081D27), color(0x021017)]),
            startPoint: .zero, endPoint: CGPoint(x: 800, y: 1_000)
        ))
        var orbital = context
        orbital.translateBy(x: 600, y: 478)
        orbital.rotate(by: .degrees(-34))
        for index in 0..<25 {
            let step = CGFloat(index)
            let ellipse = Path(ellipseIn: CGRect(x: -475 + step * 8, y: -260 + step * 7,
                                               width: 950 - step * 16, height: 520 - step * 14))
            orbital.stroke(ellipse, with: .linearGradient(
                Gradient(colors: [color(0x574424), color(0xFEDF82), color(0xFFF4C6), color(0x9D733C)]),
                startPoint: CGPoint(x: -400, y: 100), endPoint: CGPoint(x: 450, y: -180)
            ), lineWidth: index.isMultiple(of: 5) ? 5 : 2)
        }
        let planet = Path(ellipseIn: CGRect(x: 327, y: 320, width: 340, height: 340))
        context.fill(planet, with: .radialGradient(
            Gradient(colors: [color(0x374342), color(0x14252C), color(0x04151D)]),
            center: CGPoint(x: 380, y: 368), startRadius: 0, endRadius: 330
        ))
        context.stroke(planet, with: .color(color(0xD6B968).opacity(0.45)), lineWidth: 1.5)
        for index in 0..<37 {
            let x = CGFloat((index * 137 + 73) % 930 + 35)
            let y = CGFloat((index * 211 + 151) % 790 + 35)
            let radius: CGFloat = index.isMultiple(of: 7) ? 2.5 : 1
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                         with: .color(color(0xF2D993).opacity(0.55)))
        }
    }

    /// An oversized, cropped numeral and offset ink blocks make a tactile print sleeve.
    static func print(in context: inout GraphicsContext) {
        context.fill(Path(bounds), with: .color(color(0xF15A2A)))
        context.fill(Path(CGRect(x: 64, y: 74, width: 872, height: 16)), with: .color(color(0x2F1821)))
        context.fill(Path(CGRect(x: 66, y: 143, width: 495, height: 128)), with: .color(color(0xFBCB7A)))
        context.fill(Path(CGRect(x: 590, y: 143, width: 346, height: 128)), with: .color(color(0xB33125)))
        var printed = context
        printed.translateBy(x: 468, y: 599)
        printed.rotate(by: .degrees(-9))
        let shadow = Text("03").font(.system(size: 680, weight: .black, design: .rounded))
            .tracking(-64).foregroundStyle(color(0xB33125))
        printed.draw(shadow, at: CGPoint(x: 15, y: 12))
        let number = Text("03").font(.system(size: 680, weight: .black, design: .rounded))
            .tracking(-64).foregroundStyle(color(0x2F1821))
        printed.draw(number, at: .zero)
        for index in 0..<85 {
            let y = CGFloat(index) * 12 + 5
            let line = Path(CGRect(x: 0, y: y, width: 1_000, height: 0.8))
            context.fill(line, with: .color(color(0xFFE9B4).opacity(0.16)))
        }
        context.fill(Path(CGRect(x: 749, y: 776, width: 188, height: 60)), with: .color(color(0xFBCB7A)))
    }

    /// Glacial paper planes form a stepped, dimensional relief around a deep green cut.
    static func relief(in context: inout GraphicsContext) {
        context.fill(Path(bounds), with: .color(color(0xD2E9DC)))
        let faces: [UInt32] = [0x93CAB4, 0xADDBBD, 0xDDF1CA, 0x70B6A2, 0xEBF4CF]
        for index in 0..<8 {
            let step = CGFloat(index)
            let offset = step * 62
            var plane = Path()
            plane.move(to: CGPoint(x: -190 + offset, y: 410 - offset * 0.6))
            plane.addLine(to: CGPoint(x: 352 + offset, y: 90 - offset * 0.6))
            plane.addLine(to: CGPoint(x: 995 + offset, y: 505 - offset * 0.6))
            plane.addLine(to: CGPoint(x: 457 + offset, y: 835 - offset * 0.6))
            plane.closeSubpath()
            context.fill(plane, with: .linearGradient(
                Gradient(colors: [color(faces[index % faces.count]), color(0x459F8D)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 650, y: 950)
            ))
            context.stroke(plane, with: .color(color(0xF1FADD).opacity(0.75)), lineWidth: 2)
        }
        var cut = Path()
        cut.move(to: CGPoint(x: 70, y: 782))
        cut.addLine(to: CGPoint(x: 557, y: 484))
        cut.addLine(to: CGPoint(x: 933, y: 732))
        cut.addLine(to: CGPoint(x: 449, y: 1_030))
        cut.closeSubpath()
        context.fill(cut, with: .color(color(0x164E48)))
        for index in 0..<23 {
            let step = CGFloat(index) * 13
            var ridge = Path()
            ridge.move(to: CGPoint(x: 112 + step, y: 787 - step * 0.61))
            ridge.addLine(to: CGPoint(x: 490 + step, y: 1_036 - step * 0.61))
            context.stroke(ridge, with: .color(color(0xB9E6CC).opacity(0.35)), lineWidth: 1)
        }
    }

    /// Cobalt and hot pink alternate through four oversized quarter-circle print cells.
    static func rhythm(in context: inout GraphicsContext) {
        context.fill(Path(bounds), with: .color(color(0x1829CD)))
        let origins = [CGPoint(x: 40, y: 70), CGPoint(x: 520, y: 70),
                       CGPoint(x: 40, y: 480), CGPoint(x: 520, y: 480)]
        for (index, origin) in origins.enumerated() {
            var cell = context
            cell.clip(to: Path(CGRect(x: origin.x, y: origin.y, width: 440, height: 390)))
            let center = CGPoint(x: origin.x + (index.isMultiple(of: 2) ? 0 : 440),
                                 y: origin.y + (index < 2 ? 390 : 0))
            for ring in (0..<12).reversed() {
                let radius = CGFloat(ring + 1) * 50
                let disc = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                 width: radius * 2, height: radius * 2))
                let pink = index.isMultiple(of: 2) ? color(0xFE78CE) : color(0xF0429B)
                cell.fill(disc, with: .color(ring.isMultiple(of: 2) ? pink : color(0x1829CD)))
            }
        }
        context.fill(Path(CGRect(x: 476, y: 70, width: 8, height: 800)), with: .color(color(0xA4E7EF)))
        context.fill(Path(CGRect(x: 40, y: 462, width: 920, height: 8)), with: .color(color(0xA4E7EF)))
        context.fill(Path(ellipseIn: CGRect(x: 434, y: 420, width: 92, height: 92)), with: .color(color(0xFFDB57)))
    }

    /// Overlapping folded petals spiral from a dark wine centre into luminous rose edges.
    static func bloom(in context: inout GraphicsContext) {
        context.fill(Path(bounds), with: .linearGradient(
            Gradient(colors: [color(0x29122B), color(0x521E3E)]),
            startPoint: .zero, endPoint: CGPoint(x: 1_000, y: 1_000)
        ))
        let petalColors: [UInt32] = [0xB73D75, 0xE27D99, 0xFBA5AC, 0xA63064, 0xD5678D]
        for index in 0..<18 {
            var petalContext = context
            petalContext.translateBy(x: 502, y: 470)
            petalContext.rotate(by: .degrees(Double(index) * 137.5))
            let scale = 1 - CGFloat(index) * 0.035
            petalContext.scaleBy(x: scale, y: scale)
            var petal = Path()
            petal.move(to: CGPoint(x: -24, y: 70))
            petal.addCurve(to: CGPoint(x: 51, y: -485),
                           control1: CGPoint(x: -403, y: -137), control2: CGPoint(x: -232, y: -527))
            petal.addCurve(to: CGPoint(x: -24, y: 70),
                           control1: CGPoint(x: 410, y: -272), control2: CGPoint(x: 126, y: 36))
            petalContext.fill(petal, with: .linearGradient(
                Gradient(colors: [color(0xFFE4C8), color(petalColors[index % petalColors.count]), color(0x57213F)]),
                startPoint: CGPoint(x: -100, y: -470), endPoint: CGPoint(x: 85, y: 95)
            ))
            petalContext.stroke(petal, with: .color(color(0xFFC3BB).opacity(0.45)), lineWidth: 1.5)
            for vein in 0..<7 {
                let offset = CGFloat(vein) * 21
                var fold = Path()
                fold.move(to: CGPoint(x: -24, y: 63))
                fold.addQuadCurve(to: CGPoint(x: -65 + offset, y: -430 + offset * 0.7),
                                  control: CGPoint(x: -168 + offset, y: -203))
                petalContext.stroke(fold, with: .color(color(0xFFE6D1).opacity(0.12)), lineWidth: 1)
            }
        }
    }

    static func imprint(index: Int, in context: inout GraphicsContext) {
        let ink = index == 2 || index == 3 ? color(0x203E36) : color(0xFFF0DB)
        let label = Text("STUDY / 0\(index + 1)")
            .font(.system(size: 23, weight: .semibold, design: .monospaced))
            .tracking(4)
            .foregroundStyle(ink)
        context.draw(label, at: CGPoint(x: 66, y: 938), anchor: .leading)
        var rule = Path()
        rule.move(to: CGPoint(x: 718, y: 938))
        rule.addLine(to: CGPoint(x: 936, y: 938))
        context.stroke(rule, with: .color(ink), lineWidth: 2)
    }
}
#endif
