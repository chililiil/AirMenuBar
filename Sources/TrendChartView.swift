import AppKit

final class TrendChartView: NSView {
    private var metric: MetricKey = .co2
    private var primaryPoints: [(Date, Double)] = []
    private var secondaryPoints: [(Date, Double)] = []
    private var primaryLegend: String?
    private var secondaryLegend: String?
    private var highlightedSlot: SensorSlot = .primary
    private var historyRange: HistoryRange?
    private(set) var guideThreshold: Double?
    private var firstBucket = 0
    private var cursor: Int?
    private var trackingArea: NSTrackingArea?
    var onInspect: ((Date?, Double?, Double?) -> Void)?

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    func update(
        metric: MetricKey,
        primaryPoints: [(Date, Double)],
        secondaryPoints: [(Date, Double)] = [],
        primaryLegend: String? = nil,
        secondaryLegend: String? = nil,
        highlightedSlot: SensorSlot = .primary,
        range: HistoryRange? = nil, firstBucket: Int = 0, threshold: Double? = nil
    ) {
        self.metric = metric
        self.primaryPoints = primaryPoints
        self.secondaryPoints = secondaryPoints
        self.primaryLegend = primaryLegend
        self.secondaryLegend = secondaryLegend
        self.highlightedSlot = highlightedSlot
        historyRange = range
        guideThreshold = threshold
        let hint = threshold.map { "图中橙色虚线表示 \(metric.displayName) 阈值 \(metric.formatValue($0)) \(metric.defaultUnit)，只在纵轴范围内显示。" }
        if toolTip != hint { toolTip = hint }
        self.firstBucket = firstBucket
        cursor = nil
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        guard onInspect != nil else { return }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        trackingArea = tracking
    }

    override func mouseMoved(with event: NSEvent) {
        guard let range = historyRange, let onInspect, bounds.width > 68,
              !primaryPoints.isEmpty || !secondaryPoints.isEmpty else { return }
        let x = convert(event.locationInWindow, from: nil).x
        let fraction = max(0, min(1, (x - 54) / (bounds.width - 66)))
        let last = range.bucketCount * 300 / range.step - 1
        let second = firstBucket + Int((Double(last) * fraction).rounded()) * range.step
        guard cursor != second else { return }
        cursor = second
        let date = Date(timeIntervalSince1970: Double(second))
        onInspect(date, primaryPoints.first { $0.0 == date }?.1, secondaryPoints.first { $0.0 == date }?.1)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        cursor = nil
        onInspect?(nil, nil, nil)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let bounds = self.bounds
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        if isDark {
            NSColor(white: 0.10, alpha: 0.72).setFill()
        } else {
            NSColor(white: 1.0, alpha: 0.78).setFill()
        }
        bgPath.fill()

        let hasDualLegend = (primaryLegend != nil && secondaryLegend != nil)
        let leftPad: CGFloat = historyRange == nil ? 42 : 54
        let rightPad: CGFloat = 12
        let topPad: CGFloat = hasDualLegend ? 22 : 14
        let bottomPad: CGFloat = 22
        let plotRect = NSRect(
            x: leftPad,
            y: bottomPad,
            width: max(10, bounds.width - leftPad - rightPad),
            height: max(10, bounds.height - topPad - bottomPad)
        )

        let allPoints = primaryPoints + secondaryPoints
        guard !allPoints.isEmpty else {
            drawEmptyState(in: bounds, text: historyRange == nil ? "正在采集趋势数据…" : "所选时段暂无有效记录")
            return
        }

        let range = TrendScale.range(metric: metric, values: allPoints.map { $0.1 })
        let minVal = range.lowerBound
        let maxVal = range.upperBound
        let span = max(0.0001, maxVal - minVal)

        let gridAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]

        ctx.saveGState()
        ctx.setLineWidth(0.6)
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.45).cgColor)
        ctx.setLineDash(phase: 0, lengths: [2.5, 2.5])

        for i in 0...2 {
            let frac = CGFloat(i) / 2.0
            let y = plotRect.minY + plotRect.height * frac
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()

            let labelVal = minVal + Double(frac) * span
            let labelStr = formatAxisValue(labelVal) as NSString
            let size = labelStr.size(withAttributes: gridAttrs)
            labelStr.draw(
                at: NSPoint(x: plotRect.minX - size.width - 6, y: y - size.height / 2.0),
                withAttributes: gridAttrs
            )
        }
        ctx.restoreGState()

        if let guideThreshold, guideThreshold > minVal && guideThreshold < maxVal {
            let y = plotRect.minY + CGFloat((guideThreshold - minVal) / span) * plotRect.height
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.systemOrange.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()
        }

        let firstTime: Double
        let lastTime: Double
        if let range = historyRange {
            firstTime = Double(firstBucket)
            lastTime = firstTime + Double(range.bucketCount * 300 - range.step)
        } else {
            let allTimes = allPoints.map { $0.0.timeIntervalSince1970 }
            firstTime = allTimes.min() ?? 0
            lastTime = allTimes.max() ?? firstTime
        }
        let timeSpan = lastTime > firstTime ? lastTime - firstTime : 1

        let primaryColor = primaryStrokeColor(for: metric, latestValue: primaryPoints.last?.1 ?? 0)
        let secondaryColor = NSColor.systemPurple

        if highlightedSlot == .primary {
            if !secondaryPoints.isEmpty {
                drawSeries(ctx: ctx, points: secondaryPoints, plotRect: plotRect, firstTime: firstTime, lastTime: lastTime, timeSpan: timeSpan, minVal: minVal, span: span, color: secondaryColor, dashed: true, withFill: false)
            }
            if !primaryPoints.isEmpty {
                drawSeries(ctx: ctx, points: primaryPoints, plotRect: plotRect, firstTime: firstTime, lastTime: lastTime, timeSpan: timeSpan, minVal: minVal, span: span, color: primaryColor, dashed: false, withFill: true)
            }
        } else {
            if !primaryPoints.isEmpty {
                drawSeries(ctx: ctx, points: primaryPoints, plotRect: plotRect, firstTime: firstTime, lastTime: lastTime, timeSpan: timeSpan, minVal: minVal, span: span, color: primaryColor.withAlphaComponent(0.75), dashed: true, withFill: false)
            }
            if !secondaryPoints.isEmpty {
                drawSeries(ctx: ctx, points: secondaryPoints, plotRect: plotRect, firstTime: firstTime, lastTime: lastTime, timeSpan: timeSpan, minVal: minVal, span: span, color: secondaryColor, dashed: false, withFill: true)
            }
        }

        if let pLabel = primaryLegend, let sLabel = secondaryLegend {
            drawLegend(ctx: ctx, in: bounds, primaryText: pLabel, primaryColor: primaryColor, secondaryText: sLabel, secondaryColor: secondaryColor)
        }

        if let range = historyRange {
            if let cursor {
                let x = plotRect.minX + (Double(cursor) - firstTime) / timeSpan * plotRect.width
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.5).cgColor)
                ctx.setLineWidth(1)
                ctx.move(to: CGPoint(x: x, y: plotRect.minY))
                ctx.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                ctx.strokePath()
                ctx.restoreGState()
            }
            for i in 0...4 {
                let group = Int(((timeSpan / Double(range.step)) * Double(i) / 4).rounded())
                let fraction = Double(group * range.step) / timeSpan
                let date = Date(timeIntervalSince1970: firstTime + Double(group * range.step))
                let label = Self.historyFormatter.string(from: date) as NSString
                let width = label.size(withAttributes: gridAttrs).width
                let x = min(plotRect.maxX - width, max(plotRect.minX, plotRect.minX + fraction * plotRect.width - width / 2))
                label.draw(at: NSPoint(x: x, y: 4),
                           withAttributes: gridAttrs)
            }
            return
        }
        // 横轴是首末样本的实际时间，离线和缺测时不能把末次采样写成“现在”。
        if lastTime - firstTime >= 1 {
            let start = Self.timeFormatter.string(from: Date(timeIntervalSince1970: firstTime)) as NSString
            start.draw(at: NSPoint(x: plotRect.minX, y: 4), withAttributes: gridAttrs)
        }
        let last = Self.timeFormatter.string(from: Date(timeIntervalSince1970: lastTime))
        let end = "末次 \(last)" as NSString
        let endSize = end.size(withAttributes: gridAttrs)
        end.draw(at: NSPoint(x: plotRect.maxX - endSize.width, y: 4), withAttributes: gridAttrs)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static let historyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private func drawSeries(
        ctx: CGContext,
        points: [(Date, Double)],
        plotRect: NSRect,
        firstTime: TimeInterval,
        lastTime: TimeInterval,
        timeSpan: TimeInterval,
        minVal: Double,
        span: Double,
        color: NSColor,
        dashed: Bool,
        withFill: Bool
    ) {
        let cgPoints: [CGPoint] = points.enumerated().map { idx, item in
            let x: CGFloat
            if points.count == 1 && lastTime <= firstTime {
                x = plotRect.maxX
            } else if lastTime > firstTime {
                let tFrac = (item.0.timeIntervalSince1970 - firstTime) / timeSpan
                x = plotRect.minX + CGFloat(tFrac) * plotRect.width
            } else {
                let iFrac = CGFloat(idx) / CGFloat(max(1, points.count - 1))
                x = plotRect.minX + iFrac * plotRect.width
            }
            let yFrac = (item.1 - minVal) / span
            let y = plotRect.minY + CGFloat(yFrac) * plotRect.height
            return CGPoint(x: x, y: y)
        }

        // 失联期间不连线。孤立的分段也需要有一个可见的点。
        var start = 0
        if let range = historyRange {
            for i in points.indices.dropFirst() where points[i].0.timeIntervalSince(points[i - 1].0) > Double(range.step) {
                drawSegment(ctx, cgPoints[start..<i], plotRect, color, dashed, withFill)
                start = i
            }
        }
        drawSegment(ctx, cgPoints[start...], plotRect, color, dashed, withFill)
    }

    private func drawSegment(_ ctx: CGContext, _ cgPoints: ArraySlice<CGPoint>, _ plotRect: NSRect,
                             _ color: NSColor, _ dashed: Bool, _ withFill: Bool) {
        if cgPoints.count >= 2 {
            if withFill {
                ctx.saveGState()
                let fillPath = CGMutablePath()
                fillPath.move(to: CGPoint(x: cgPoints.first!.x, y: plotRect.minY))
                for p in cgPoints {
                    fillPath.addLine(to: p)
                }
                fillPath.addLine(to: CGPoint(x: cgPoints.last!.x, y: plotRect.minY))
                fillPath.closeSubpath()
                ctx.addPath(fillPath)
                ctx.clip()

                let colors = [
                    color.withAlphaComponent(0.28).cgColor,
                    color.withAlphaComponent(0.02).cgColor
                ] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
                    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: plotRect.maxY), end: CGPoint(x: 0, y: plotRect.minY), options: [])
                }
                ctx.restoreGState()
            }

            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(dashed ? 1.6 : 2.0)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            if dashed {
                ctx.setLineDash(phase: 0, lengths: [4, 3])
            }
            ctx.beginPath()
            ctx.move(to: cgPoints[cgPoints.startIndex])
            for p in cgPoints.dropFirst() {
                ctx.addLine(to: p)
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        if let lastPt = cgPoints.last {
            ctx.saveGState()
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: lastPt.x - 3.4, y: lastPt.y - 3.4, width: 6.8, height: 6.8))
            ctx.setStrokeColor(NSColor.controlBackgroundColor.cgColor)
            ctx.setLineWidth(1.3)
            ctx.strokeEllipse(in: CGRect(x: lastPt.x - 3.4, y: lastPt.y - 3.4, width: 6.8, height: 6.8))
            ctx.restoreGState()
        }
    }

    private func drawLegend(
        ctx: CGContext,
        in bounds: NSRect,
        primaryText: String,
        primaryColor: NSColor,
        secondaryText: String,
        secondaryColor: NSColor
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let y = bounds.height - 14
        var x: CGFloat = 44

        ctx.saveGState()
        ctx.setFillColor(primaryColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: x, y: y + 2, width: 6, height: 6))
        ctx.restoreGState()
        x += 9
        let pStr = primaryText as NSString
        pStr.draw(at: NSPoint(x: x, y: y - 1), withAttributes: attrs)
        x += pStr.size(withAttributes: attrs).width + 14

        ctx.saveGState()
        ctx.setFillColor(secondaryColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: x, y: y + 2, width: 6, height: 6))
        ctx.restoreGState()
        x += 9
        (secondaryText as NSString).draw(at: NSPoint(x: x, y: y - 1), withAttributes: attrs)
    }

    private func drawEmptyState(in bounds: NSRect, text: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let nsText = text as NSString
        let size = nsText.size(withAttributes: attrs)
        nsText.draw(at: NSPoint(x: (bounds.width - size.width) / 2.0, y: (bounds.height - size.height) / 2.0), withAttributes: attrs)
    }

    private func formatAxisValue(_ value: Double) -> String {
        switch metric {
        case .co2, .pm25, .pm10, .tvoc:
            return Int(exactly: value.rounded()).map(String.init) ?? "--"
        case .temperature, .humidity:
            return String(format: "%.1f", value)
        case .formaldehyde:
            return String(format: "%.3f", value)
        }
    }

    private func primaryStrokeColor(for metric: MetricKey, latestValue: Double) -> NSColor {
        switch metric {
        case .co2:
            if latestValue >= 1500 { return .systemRed }
            if latestValue >= 1000 { return .systemOrange }
            return .systemGreen
        case .pm25, .pm10:
            if latestValue >= 75 { return .systemRed }
            if latestValue >= 35 { return .systemOrange }
            return .systemTeal
        case .tvoc:
            if latestValue >= 500 { return .systemOrange }
            return .systemIndigo
        case .temperature:
            return .systemOrange
        case .humidity:
            return .systemBlue
        case .formaldehyde:
            if latestValue >= 0.1 { return .systemRed }
            return .systemPink
        }
    }
}

enum TrendScale {
    static func range(metric: MetricKey, values: [Double]) -> ClosedRange<Double> {
        var minVal = values.min() ?? 0
        var maxVal = values.max() ?? 1

        let lowerBound = metric == .temperature || minVal < 0 ? -Double.infinity : 0
        let minSpan: Double
        switch metric {
        case .co2: minSpan = 100
        case .pm25, .pm10: minSpan = 10
        case .tvoc: minSpan = 50
        case .temperature, .humidity: minSpan = 2
        case .formaldehyde: minSpan = 0.02
        }

        if (maxVal - minVal) < minSpan {
            let mid = (maxVal + minVal) / 2.0
            minVal = max(lowerBound, mid - minSpan / 2.0)
            maxVal = minVal + minSpan
        } else {
            let pad = (maxVal - minVal) * 0.12
            minVal = max(lowerBound, minVal - pad)
            maxVal += pad
        }
        return minVal...maxVal
    }
}
