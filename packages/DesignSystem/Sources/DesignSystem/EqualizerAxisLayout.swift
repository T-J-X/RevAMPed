import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// Measured text for a frequency or gain axis. Pass the two endpoints first
/// so a crowded scale omits intermediate labels before losing either end.
public struct EqualizerAxisLayout: Sendable {
    public struct Tick: Sendable {
        let fraction: CGFloat
        let size: CGSize

        public init(fraction: CGFloat, size: CGSize) {
            self.fraction = fraction
            self.size = size
        }

        fileprivate func fits(_ bounds: CGSize) -> Bool {
            fraction.isFinite && (0...1).contains(fraction)
                && size.width.isFinite && size.height.isFinite
                && size.width > 0 && size.width <= bounds.width
                && size.height > 0 && size.height <= bounds.height
        }
    }

    public let plot: CGRect
    public let levels: [CGRect?]
    public let frequencies: [CGRect?]

    public init?(size: CGSize, levels: [Tick], frequencies: [Tick]) {
        guard size.width.isFinite, size.height.isFinite, size.width >= 32, size.height >= 32 else { return nil }
        let margin: CGFloat = 3
        let gap: CGFloat = 6
        let available = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
        let vertical = levels.filter { $0.fits(available.size) }
        let horizontal = frequencies.filter { $0.fits(available.size) }
        let leading = vertical.map(\.size.width).max() ?? 0
        let halfLabel = (vertical.map(\.size.height).max() ?? 0) / 2
        let footer = horizontal.map(\.size.height).max() ?? 0
        let showLevels = leading > 0 && available.width - leading - gap >= 64
            && available.height - 2 * halfLabel >= 40
        let offset = showLevels ? halfLabel : 0
        let showFrequencies = footer > 0 && available.height - 2 * offset - gap - footer >= 40
        let left = showLevels ? leading + gap : 0
        let below = showFrequencies ? footer + gap : 0
        let area = CGRect(x: available.minX + left, y: available.minY + offset,
                          width: available.width - left, height: available.height - 2 * offset - below)
        plot = area

        func placed(_ ticks: [Tick], verticalAxis: Bool) -> [CGRect?] {
            var placed = [CGRect]()
            return ticks.map { tick in
                guard tick.fits(available.size), verticalAxis ? showLevels : showFrequencies else { return nil }
                let label: CGRect
                if verticalAxis {
                    label = CGRect(x: area.minX - gap - tick.size.width,
                                   y: area.minY + area.height * tick.fraction - tick.size.height / 2,
                                   width: tick.size.width, height: tick.size.height)
                } else {
                    guard tick.size.width <= area.width else { return nil }
                    let center = area.minX + area.width * tick.fraction
                    label = CGRect(x: min(max(area.minX, center - tick.size.width / 2), area.maxX - tick.size.width),
                                   y: available.maxY - tick.size.height, width: tick.size.width, height: tick.size.height)
                }
                guard !placed.contains(where: { $0.insetBy(dx: -gap, dy: -gap).intersects(label) }) else { return nil }
                placed.append(label)
                return label
            }
        }
        self.levels = placed(levels, verticalAxis: true)
        self.frequencies = placed(frequencies, verticalAxis: false)
    }
}

/// A shared logarithmic frequency axis and linear dB axis. The end labels
/// have priority in the layout, followed by unity and then interior labels.
public extension EqualizerAxisLayout {
    struct Scale: Sendable {
        public let lowerDB: Double
        public let upperDB: Double
        public let upperFrequency: Double
        public let levels: [Double]
        public let frequencies: [Double]

        public init?(lowerDB: Double, upperDB: Double, upperFrequency: Double) {
            guard lowerDB < 0, upperDB > 0, (upperDB - lowerDB).isFinite,
                  upperFrequency > 20, upperFrequency.isFinite else { return nil }
            self.lowerDB = lowerDB
            self.upperDB = upperDB
            self.upperFrequency = upperFrequency
            levels = [upperDB, lowerDB, 0] + [-12.0, 12, -24, 24].filter { lowerDB < $0 && $0 < upperDB }
            frequencies = [20, upperFrequency] + [100.0, 1_000, 10_000].filter { $0 < upperFrequency }
        }

        /// Keep the exact endpoint legible near a whole kHz, including the
        /// small sub-Hz margin on low-rate streams. VoiceOver uses hertz.
        public static func hertz(_ frequency: Double, locale: Locale = .autoupdatingCurrent) -> String {
            frequency.formatted(.number.precision(.fractionLength(0...3)).locale(locale))
        }

        public static func label(_ frequency: Double, locale: Locale = .autoupdatingCurrent) -> String {
            if frequency >= 1_000, frequency.truncatingRemainder(dividingBy: 1_000) == 0 {
                return "\(hertz(frequency / 1_000, locale: locale)) kHz"
            }
            return "\(hertz(frequency, locale: locale)) Hz"
        }

        public func levelFraction(_ decibels: Double) -> CGFloat {
            CGFloat((upperDB - decibels) / (upperDB - lowerDB))
        }

        public func frequencyFraction(_ hertz: Double) -> CGFloat {
            CGFloat(log10(hertz / 20) / log10(upperFrequency / 20))
        }
    }
}

#if canImport(SwiftUI)
public extension EqualizerAxisLayout.Scale {
    /// Measure the same resolved text that will be drawn. The curve and fill
    /// remain platform specific and must use the returned plot area.
    func drawAxes(in context: inout GraphicsContext, size: CGSize, increasedContrast: Bool) -> CGRect? {
        let levelLabels = levels.map { level in
            context.resolve(Text("\(level, specifier: "%.0f") dB")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary))
        }
        let frequencyLabels = frequencies.map { frequency in
            let label = Self.label(frequency)
            return context.resolve(Text(label).font(.caption2.monospacedDigit()).foregroundStyle(.secondary))
        }
        let proposed = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
        let levelTicks = zip(levels, levelLabels).map { level, label in
            EqualizerAxisLayout.Tick(fraction: levelFraction(level), size: label.measure(in: proposed))
        }
        let frequencyTicks = zip(frequencies, frequencyLabels).map { frequency, label in
            EqualizerAxisLayout.Tick(fraction: frequencyFraction(frequency), size: label.measure(in: proposed))
        }
        guard let layout = EqualizerAxisLayout(size: size, levels: levelTicks, frequencies: frequencyTicks) else {
            return nil
        }
        let area = layout.plot
        for (index, level) in levels.enumerated() {
            guard level == 0 || layout.levels[index] != nil else { continue }
            let y = area.minY + levelFraction(level) * area.height
            var axis = Path()
            axis.move(to: CGPoint(x: area.minX, y: y))
            axis.addLine(to: CGPoint(x: area.maxX, y: y))
            context.stroke(axis, with: .color(.secondary.opacity(increasedContrast ? 0.65 : 0.25)),
                           style: StrokeStyle(lineWidth: level == 0 ? 1.2 : 0.8, dash: level == 0 ? [] : [3, 4]))
            if let rect = layout.levels[index] {
                context.draw(levelLabels[index], at: CGPoint(x: rect.midX, y: rect.midY))
            }
        }
        for (index, frequency) in frequencies.enumerated() {
            guard let rect = layout.frequencies[index] else { continue }
            let x = area.minX + frequencyFraction(frequency) * area.width
            var axis = Path()
            axis.move(to: CGPoint(x: x, y: area.minY))
            axis.addLine(to: CGPoint(x: x, y: area.maxY))
            context.stroke(axis, with: .color(.secondary.opacity(increasedContrast ? 0.5 : 0.15)), lineWidth: 1)
            context.draw(frequencyLabels[index], at: CGPoint(x: rect.midX, y: rect.midY))
        }
        return area
    }
}
#endif
