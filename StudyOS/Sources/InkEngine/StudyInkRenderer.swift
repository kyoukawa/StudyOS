import CoreGraphics
import UIKit

/// Low-latency adaptive 2D jitter filter (Casiez et al., 2012 "1€ Filter").
/// Smooths slow handwriting wobble without introducing perceptible lag on fast strokes.
struct OneEuroFilter2D: Sendable {
    var minCutoff: Double
    var beta: Double
    var dCutoff: Double

    private var lastTimestamp: TimeInterval?
    private var prevX: Double = 0.0
    private var prevY: Double = 0.0
    private var prevDX: Double = 0.0
    private var prevDY: Double = 0.0

    init(minCutoff: Double = 1.6, beta: Double = 0.025, dCutoff: Double = 1.0) {
        self.minCutoff = max(0.01, minCutoff)
        self.beta = max(0.0, beta)
        self.dCutoff = max(0.01, dCutoff)
    }

    /// Maps a user-facing stabilization ratio (`0.0...1.0`) to an adaptive 1€ filter.
    /// Returns `nil` at `0%` (`<= 0.001`) so raw Apple Pencil samples pass through with zero forced smoothing or lag.
    static func forStabilization(_ level: Double) -> OneEuroFilter2D? {
        guard level.isFinite else { return nil }
        let s = min(1.0, max(0.0, level))
        guard s > 0.001 else { return nil }
        let minCutoff = 6.5 * pow(0.6 / 6.5, s)
        let beta = 0.14 * pow(0.004 / 0.14, s)
        return OneEuroFilter2D(minCutoff: minCutoff, beta: beta, dCutoff: 1.0)
    }

    mutating func reset() {
        lastTimestamp = nil
        prevX = 0.0
        prevY = 0.0
        prevDX = 0.0
        prevDY = 0.0
    }

    mutating func filter(point: CGPoint, timestamp: TimeInterval) -> CGPoint {
        let x = Double(point.x)
        let y = Double(point.y)
        guard x.isFinite, y.isFinite, timestamp.isFinite else {
            return point
        }

        guard let prevTime = lastTimestamp else {
            lastTimestamp = timestamp
            prevX = x
            prevY = y
            prevDX = 0.0
            prevDY = 0.0
            return point
        }

        var dt = timestamp - prevTime
        if dt > 0.5 {
            lastTimestamp = timestamp
            prevX = x
            prevY = y
            prevDX = 0.0
            prevDY = 0.0
            return point
        }
        if dt <= 0.0001 {
            dt = 1.0 / 240.0
        }

        let dx = (x - prevX) / dt
        let dy = (y - prevY) / dt

        let aD = Self.smoothingFactor(dt: dt, cutoff: dCutoff)
        let edx = aD * dx + (1.0 - aD) * prevDX
        let edy = aD * dy + (1.0 - aD) * prevDY

        let speed = hypot(edx, edy)
        let cutoff = minCutoff + beta * speed
        let a = Self.smoothingFactor(dt: dt, cutoff: cutoff)

        let fx = a * x + (1.0 - a) * prevX
        let fy = a * y + (1.0 - a) * prevY

        lastTimestamp = timestamp
        prevX = fx
        prevY = fy
        prevDX = edx
        prevDY = edy

        return CGPoint(x: fx, y: fy)
    }

    private static func smoothingFactor(dt: Double, cutoff: Double) -> Double {
        let r = 2.0 * Double.pi * cutoff * dt
        return r / (r + 1.0)
    }
}

/// Thread-safe pure CoreGraphics vector ink renderer.
/// Uses centripetal Catmull-Rom interpolation and variable-width normal envelopes for smooth
/// ribbon paths at arbitrary zoom levels with zero per-tile UIImage allocations.
enum StudyInkRenderer {
    private struct Sample {
        let point: CGPoint
        let halfWidth: CGFloat
    }

    // MARK: - Public API

    /// Builds a variable-width ribbon `CGPath` using centripetal Catmull-Rom smoothing
    /// and a left/right normal envelope with rounded endcaps.
    static func buildRibbonPath(for stroke: StudyStroke, scale: CGFloat = 2.0) -> CGPath {
        let samples = extractSamples(from: stroke, scale: scale)
        guard let first = samples.first else {
            return CGMutablePath()
        }

        if samples.count == 1 {
            let r = max(0.25, first.halfWidth)
            let rect = CGRect(x: first.point.x - r, y: first.point.y - r, width: r * 2.0, height: r * 2.0)
            return CGPath(ellipseIn: rect, transform: nil)
        }

        let dense = densifyCentripetalCatmullRom(samples: samples, scale: scale)
        guard dense.count >= 2 else {
            let r = max(0.25, first.halfWidth)
            let rect = CGRect(x: first.point.x - r, y: first.point.y - r, width: r * 2.0, height: r * 2.0)
            return CGPath(ellipseIn: rect, transform: nil)
        }

        return buildEnvelopePath(from: dense)
    }

    /// Draws a single stroke directly into a `CGContext` using pure CoreGraphics calls.
    static func drawStroke(_ stroke: StudyStroke, in ctx: CGContext, scale: CGFloat) {
        let path = buildRibbonPath(for: stroke, scale: scale)
        guard !path.isEmpty else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch stroke.brush {
        case .ballpoint, .fountain:
            ctx.setFillColor(srgbCGColor(stroke.color))
            ctx.addPath(path)
            ctx.fillPath(using: .winding)

        case .marker:
            let alpha = min(0.55, max(0.08, CGFloat(stroke.color.a)))
            ctx.setFillColor(srgbCGColor(stroke.color, overrideAlpha: alpha))
            ctx.addPath(path)
            ctx.fillPath(using: .winding)

        case .pencil:
            let baseAlpha = max(0.05, min(1.0, CGFloat(stroke.color.a)))
            // Soft outer graphite body.
            ctx.setFillColor(srgbCGColor(stroke.color, overrideAlpha: baseAlpha * 0.68))
            ctx.addPath(path)
            ctx.fillPath(using: .winding)

            // Crisp thin graphite core for subtle tooth/shading contrast.
            let corePath = buildCorePath(for: stroke, scale: scale)
            if !corePath.isEmpty {
                let widthScale = effectiveTransformScale(stroke.transform)
                let avgWidth = max(0.6, CGFloat(stroke.baseWidth) * widthScale * 0.42)
                ctx.setStrokeColor(srgbCGColor(stroke.color, overrideAlpha: baseAlpha * 0.34))
                ctx.setLineWidth(avgWidth)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.addPath(corePath)
                ctx.strokePath()
            }
        }
    }

    /// Two-pass "Highlight Behind Ink" renderer directly into `CGContext` using
    /// `StudySpatialHashGrid` culling. Safe to call from background `CATiledLayer` threads:
    /// performs zero UIKit calls and zero per-tile `UIImage` allocations.
    static func draw(
        _ doc: StudyInkDocument,
        in ctx: CGContext,
        clipRect: CGRect,
        scale: CGFloat,
        markerBlendMode: CGBlendMode = .normal
    ) {
        guard !doc.strokes.isEmpty,
              !clipRect.isNull,
              !clipRect.isInfinite,
              !clipRect.isEmpty,
              clipRect.width > 0,
              clipRect.height > 0 else {
            return
        }

        let paddedClip = clipRect.insetBy(dx: -24.0, dy: -24.0)
        var candidateIndices = doc.spatialGrid.query(rect: paddedClip)
        guard !candidateIndices.isEmpty else { return }

        candidateIndices.sort()

        var markerIndices: [Int] = []
        var inkIndices: [Int] = []
        markerIndices.reserveCapacity(min(candidateIndices.count, 32))
        inkIndices.reserveCapacity(candidateIndices.count)

        var lastIndex = -1
        for idx in candidateIndices {
            guard idx != lastIndex, idx >= 0, idx < doc.strokes.count else { continue }
            lastIndex = idx
            if doc.strokes[idx].brush == .marker {
                markerIndices.append(idx)
            } else {
                inkIndices.append(idx)
            }
        }

        // Pass 1: Highlight Behind Ink — group markers by RGBA inside bounded transparency layers
        // so overlapping strokes of the same color maintain uniform translucency with zero seams.
        if !markerIndices.isEmpty {
            drawMarkerPass(
                doc: doc,
                indices: markerIndices,
                in: ctx,
                clipRect: clipRect,
                scale: scale,
                markerBlendMode: markerBlendMode
            )
        }

        // Pass 2: Crisp non-marker ink strokes in deterministic creation order.
        for idx in inkIndices {
            let stroke = doc.strokes[idx]
            guard stroke.boundingBox.insetBy(dx: -4.0, dy: -4.0).intersects(paddedClip) else { continue }
            drawStroke(stroke, in: ctx, scale: scale)
        }
    }

    /// Renders a `StudyInkDocument` into a `UIImage` (transparent by default, or opaque white paper).
    static func renderImage(
        _ doc: StudyInkDocument,
        bounds: CGRect,
        scale: CGFloat,
        opaqueWhite: Bool = false,
        markerBlendMode: CGBlendMode = .normal
    ) -> UIImage? {
        guard !bounds.isNull,
              !bounds.isInfinite,
              !bounds.isEmpty,
              bounds.width > 0.5,
              bounds.height > 0.5 else {
            return nil
        }

        let safeScale = max(1.0, min(6.0, scale.isFinite ? scale : 2.0))
        let format = UIGraphicsImageRendererFormat()
        format.scale = safeScale
        format.opaque = opaqueWhite
        format.preferredRange = .standard

        var indexedDoc = doc
        if !indexedDoc.strokes.isEmpty && indexedDoc.spatialGrid.query(rect: bounds.insetBy(dx: -24.0, dy: -24.0)).isEmpty {
            indexedDoc.rebuildIndex()
        }

        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        return renderer.image { rendererContext in
            let ctx = rendererContext.cgContext
            if opaqueWhite {
                ctx.saveGState()
                ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
                ctx.fill(bounds)
                ctx.restoreGState()
            }
            draw(
                indexedDoc,
                in: ctx,
                clipRect: bounds,
                scale: safeScale,
                markerBlendMode: markerBlendMode
            )
        }
    }

    // MARK: - Pass Helpers

    private static func drawMarkerPass(
        doc: StudyInkDocument,
        indices: [Int],
        in ctx: CGContext,
        clipRect: CGRect,
        scale: CGFloat,
        markerBlendMode: CGBlendMode
    ) {
        var groupOrder: [StudyColorRGBA] = []
        var groupedStrokes: [StudyColorRGBA: [Int]] = [:]
        var groupedBounds: [StudyColorRGBA: CGRect] = [:]

        for idx in indices {
            let stroke = doc.strokes[idx]
            let strokeBounds = stroke.boundingBox.insetBy(dx: -6.0, dy: -6.0)
            guard strokeBounds.intersects(clipRect) else { continue }
            let key = stroke.color
            if groupedStrokes[key] == nil {
                groupOrder.append(key)
                groupedStrokes[key] = [idx]
                groupedBounds[key] = strokeBounds
            } else {
                groupedStrokes[key]?.append(idx)
                groupedBounds[key] = (groupedBounds[key] ?? .null).union(strokeBounds)
            }
        }

        for color in groupOrder {
            guard let group = groupedStrokes[color], !group.isEmpty,
                  let bounds = groupedBounds[color] else { continue }
            let layerRect = clipRect.intersection(bounds)
            guard !layerRect.isNull, !layerRect.isEmpty, layerRect.width > 0, layerRect.height > 0 else {
                continue
            }

            let alpha = min(0.55, max(0.08, CGFloat(color.a)))
            ctx.saveGState()
            if markerBlendMode != .normal {
                ctx.setBlendMode(markerBlendMode)
            }
            ctx.setAlpha(alpha)
            ctx.beginTransparencyLayer(in: layerRect, auxiliaryInfo: nil)
            if markerBlendMode != .normal {
                ctx.setBlendMode(.normal)
            }
            ctx.setAlpha(1.0)
            ctx.setFillColor(srgbCGColor(color, overrideAlpha: 1.0))

            for idx in group {
                let path = buildRibbonPath(for: doc.strokes[idx], scale: scale)
                if !path.isEmpty {
                    ctx.addPath(path)
                    ctx.fillPath(using: .winding)
                }
            }

            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }

    // MARK: - Geometry & Ribbon Construction

    private static func extractSamples(from stroke: StudyStroke, scale: CGFloat) -> [Sample] {
        guard !stroke.points.isEmpty else { return [] }

        let transform = stroke.transform
        let widthScale = effectiveTransformScale(transform)
        let clampedScale = max(1.0, min(4.0, scale.isFinite ? scale : 2.0))
        let minDist = 0.12 / clampedScale
        let fallbackWidth = max(0.4, CGFloat(stroke.baseWidth))

        var out: [Sample] = []
        out.reserveCapacity(stroke.points.count)

        for (index, pt) in stroke.points.enumerated() {
            let loc = CGPoint(x: CGFloat(pt.x), y: CGFloat(pt.y)).applying(transform)
            guard loc.x.isFinite, loc.y.isFinite else { continue }

            let rawWidth: CGFloat
            if stroke.brush == .marker {
                rawWidth = max(fallbackWidth, CGFloat(pt.width > 0 ? pt.width : stroke.baseWidth))
            } else {
                rawWidth = CGFloat(pt.width > 0 ? pt.width : stroke.baseWidth)
            }
            let halfWidth = max(0.2, rawWidth * widthScale * 0.5)

            if let last = out.last {
                let dist = hypot(loc.x - last.point.x, loc.y - last.point.y)
                if dist < minDist && index < stroke.points.count - 1 {
                    continue
                }
                if dist < 0.001 && index == stroke.points.count - 1 {
                    out[out.count - 1] = Sample(point: last.point, halfWidth: max(last.halfWidth, halfWidth))
                    continue
                }
            }
            out.append(Sample(point: loc, halfWidth: halfWidth))
        }

        return out
    }

    private static func densifyCentripetalCatmullRom(samples: [Sample], scale: CGFloat) -> [Sample] {
        let count = samples.count
        if count <= 2 {
            return samples
        }

        let clampedScale = max(1.0, min(4.0, scale.isFinite ? scale : 2.0))
        var dense: [Sample] = []
        dense.reserveCapacity(count * 4)

        for i in 0..<(count - 1) {
            let s1 = samples[i]
            let s2 = samples[i + 1]
            let s0: Sample
            if i == 0 {
                s0 = Sample(
                    point: CGPoint(x: s1.point.x * 2.0 - s2.point.x, y: s1.point.y * 2.0 - s2.point.y),
                    halfWidth: s1.halfWidth
                )
            } else {
                s0 = samples[i - 1]
            }

            let s3: Sample
            if i + 2 >= count {
                s3 = Sample(
                    point: CGPoint(x: s2.point.x * 2.0 - s1.point.x, y: s2.point.y * 2.0 - s1.point.y),
                    halfWidth: s2.halfWidth
                )
            } else {
                s3 = samples[i + 2]
            }

            let segLen = hypot(s2.point.x - s1.point.x, s2.point.y - s1.point.y)
            if segLen < 0.5 {
                if i == 0 { dense.append(s1) }
                dense.append(s2)
                continue
            }

            let steps = max(2, min(28, Int(ceil((segLen * clampedScale) / 4.0))))

            let t0: CGFloat = 0.0
            let t1 = t0 + knotDelta(s0.point, s1.point)
            let t2 = t1 + knotDelta(s1.point, s2.point)
            let t3 = t2 + knotDelta(s2.point, s3.point)

            if i == 0 {
                dense.append(s1)
            }

            for step in 1...steps {
                let u = CGFloat(step) / CGFloat(steps)
                let t = t1 + (t2 - t1) * u
                let pt = evaluateCatmullRom(
                    p0: s0.point, p1: s1.point, p2: s2.point, p3: s3.point,
                    t0: t0, t1: t1, t2: t2, t3: t3, t: t
                )
                let hw = s1.halfWidth + (s2.halfWidth - s1.halfWidth) * u
                dense.append(Sample(point: pt, halfWidth: hw))
            }
        }

        return dense
    }

    private static func knotDelta(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let d = hypot(b.x - a.x, b.y - a.y)
        return max(0.001, sqrt(d))
    }

    /// Barry & Goldman pyramidal evaluation of centripetal Catmull-Rom (alpha = 0.5).
    private static func evaluateCatmullRom(
        p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint,
        t0: CGFloat, t1: CGFloat, t2: CGFloat, t3: CGFloat,
        t: CGFloat
    ) -> CGPoint {
        let d10 = max(1e-5, t1 - t0)
        let d21 = max(1e-5, t2 - t1)
        let d32 = max(1e-5, t3 - t2)
        let d20 = max(1e-5, t2 - t0)
        let d31 = max(1e-5, t3 - t1)

        let a1 = CGPoint(
            x: (t1 - t) / d10 * p0.x + (t - t0) / d10 * p1.x,
            y: (t1 - t) / d10 * p0.y + (t - t0) / d10 * p1.y
        )
        let a2 = CGPoint(
            x: (t2 - t) / d21 * p1.x + (t - t1) / d21 * p2.x,
            y: (t2 - t) / d21 * p1.y + (t - t1) / d21 * p2.y
        )
        let a3 = CGPoint(
            x: (t3 - t) / d32 * p2.x + (t - t2) / d32 * p3.x,
            y: (t3 - t) / d32 * p2.y + (t - t2) / d32 * p3.y
        )

        let b1 = CGPoint(
            x: (t2 - t) / d20 * a1.x + (t - t0) / d20 * a2.x,
            y: (t2 - t) / d20 * a1.y + (t - t0) / d20 * a2.y
        )
        let b2 = CGPoint(
            x: (t3 - t) / d31 * a2.x + (t - t1) / d31 * a3.x,
            y: (t3 - t) / d31 * a2.y + (t - t1) / d31 * a3.y
        )

        return CGPoint(
            x: (t2 - t) / d21 * b1.x + (t - t1) / d21 * b2.x,
            y: (t2 - t) / d21 * b1.y + (t - t1) / d21 * b2.y
        )
    }

    private static func buildEnvelopePath(from dense: [Sample]) -> CGPath {
        let count = dense.count
        var leftPoints: [CGPoint] = []
        var rightPoints: [CGPoint] = []
        leftPoints.reserveCapacity(count)
        rightPoints.reserveCapacity(count)

        var lastNormal = CGPoint(x: 0.0, y: 1.0)
        for i in 0..<count {
            let pPrev = i == 0 ? dense[0].point : dense[i - 1].point
            let pNext = i == count - 1 ? dense[count - 1].point : dense[i + 1].point
            let dx = pNext.x - pPrev.x
            let dy = pNext.y - pPrev.y
            let len = hypot(dx, dy)
            let normal: CGPoint
            if len > 1e-4 {
                normal = CGPoint(x: -dy / len, y: dx / len)
                lastNormal = normal
            } else {
                normal = lastNormal
            }

            let hw = dense[i].halfWidth
            let c = dense[i].point
            leftPoints.append(CGPoint(x: c.x + normal.x * hw, y: c.y + normal.y * hw))
            rightPoints.append(CGPoint(x: c.x - normal.x * hw, y: c.y - normal.y * hw))
        }

        let path = CGMutablePath()
        path.move(to: leftPoints[0])
        for i in 1..<count {
            path.addLine(to: leftPoints[i])
        }

        // Semicircular end cap around last point from left edge forward to right edge.
        let endCenter = dense[count - 1].point
        let endHW = dense[count - 1].halfWidth
        let endAngleL = atan2(leftPoints[count - 1].y - endCenter.y, leftPoints[count - 1].x - endCenter.x)
        path.addArc(
            center: endCenter,
            radius: max(0.15, endHW),
            startAngle: endAngleL,
            endAngle: endAngleL - .pi,
            clockwise: true
        )

        for i in stride(from: count - 2, through: 0, by: -1) {
            path.addLine(to: rightPoints[i])
        }

        // Semicircular start cap around first point from right edge backward to left edge.
        let startCenter = dense[0].point
        let startHW = dense[0].halfWidth
        let startAngleR = atan2(rightPoints[0].y - startCenter.y, rightPoints[0].x - startCenter.x)
        path.addArc(
            center: startCenter,
            radius: max(0.15, startHW),
            startAngle: startAngleR,
            endAngle: startAngleR - .pi,
            clockwise: true
        )

        path.closeSubpath()
        return path
    }

    static func buildCorePath(for stroke: StudyStroke, scale: CGFloat) -> CGPath {
        let samples = extractSamples(from: stroke, scale: scale)
        guard samples.count >= 2 else { return CGMutablePath() }
        let path = CGMutablePath()
        path.move(to: samples[0].point)
        for i in 1..<samples.count {
            path.addLine(to: samples[i].point)
        }
        return path
    }

    private static func effectiveTransformScale(_ t: CGAffineTransform) -> CGFloat {
        let sx = hypot(t.a, t.b)
        let sy = hypot(t.c, t.d)
        return max(0.05, sqrt(max(0.0025, sx * sy)))
    }

    private static func srgbCGColor(_ color: StudyColorRGBA, overrideAlpha: CGFloat? = nil) -> CGColor {
        let r = max(0.0, min(1.0, CGFloat(color.r.isFinite ? color.r : 0)))
        let g = max(0.0, min(1.0, CGFloat(color.g.isFinite ? color.g : 0)))
        let b = max(0.0, min(1.0, CGFloat(color.b.isFinite ? color.b : 0)))
        let a = overrideAlpha ?? max(0.0, min(1.0, CGFloat(color.a.isFinite ? color.a : 1)))
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
