import CoreGraphics
import Foundation
@preconcurrency import PencilKit

/// Lightweight, deterministic Ink-to-Shape recognizer (GoodNotes Draw-and-Hold style).
/// Converts hand-drawn `PKStroke` paths into clean native vector `PKStroke`s while preserving
/// the original `PKInk` (type, color), stroke width, opacity, and 100% `.drawing` compatibility.
/// Supports: Line (with 0°/45°/90° angle snap), Arrow, Circle/Ellipse, Rectangle/Square, Triangle.
enum StudyOSShapeRecognizer {
    enum RecognizedKind: String, Sendable {
        case line
        case arrow
        case rectangle
        case triangle
        case ellipse
    }

    struct RecognitionResult: Sendable {
        let kind: RecognizedKind
        let strokes: [PKStroke]
    }

    /// Detects whether the user paused at the end of a stroke ("Draw-and-Hold").
    /// Checks the trailing time stamps of `PKStroke.path` where total movement is tiny
    /// over the last `minHoldDuration` seconds.
    static func didHoldAtEnd(of stroke: PKStroke, minHoldDuration: TimeInterval = 0.28, maxDrift: CGFloat = 10.0) -> Bool {
        let path = stroke.path
        guard path.count >= 6 else { return false }
        let lastPoint = path[path.count - 1]
        let lastTime = lastPoint.timeOffset
        guard lastTime >= minHoldDuration else { return false }

        var earliestInHold = lastPoint.timeOffset
        for i in stride(from: path.count - 1, through: 0, by: -1) {
            let pt = path[i]
            let dist = hypot(pt.location.x - lastPoint.location.x, pt.location.y - lastPoint.location.y)
            if dist <= maxDrift {
                earliestInHold = pt.timeOffset
            } else {
                break
            }
        }
        return (lastTime - earliestInHold) >= minHoldDuration
    }

    /// Attempts to fit a single hand-drawn stroke into a clean geometric shape.
    /// Returns `nil` when the stroke looks like ordinary handwriting (preserving natural ink).
    static func recognize(_ stroke: PKStroke) -> RecognitionResult? {
        // Never reshape highlighter sweeps into boxes/arrows unexpectedly unless very straight
        let rawPoints = sampleLocations(from: stroke.path, maxPoints: 160)
        guard rawPoints.count >= 5 else { return nil }

        let totalLen = polylineLength(rawPoints)
        guard totalLen >= 28 else { return nil }

        let baseWidth = averageWidth(of: stroke.path)
        let first = rawPoints.first!
        let last = rawPoints.last!
        let endpointDist = hypot(last.x - first.x, last.y - first.y)
        let box = boundingRect(of: rawPoints)
        let diag = hypot(box.width, box.height)
        guard diag >= 24 else { return nil }

        let isClosed = endpointDist <= max(26, diag * 0.28)

        // 1. Open shapes: Line (with angle snap) or Arrow
        if !isClosed {
            if let line = tryFitLine(points: rawPoints, totalLen: totalLen, stroke: stroke, width: baseWidth) {
                return line
            }
            if let arrow = tryFitArrow(points: rawPoints, stroke: stroke, width: baseWidth) {
                return arrow
            }
            return nil
        }

        // 2. Closed shapes: Circle/Ellipse, Triangle, Rectangle/Square
        let simplified = rdpSimplify(rawPoints + [first], epsilon: max(6.0, diag * 0.045))
        let vertices = simplified.count > 1 ? Array(simplified.dropLast()) : simplified

        if let rectResult = tryFitRectangle(vertices: vertices, box: box, points: rawPoints, stroke: stroke, width: baseWidth) {
            return rectResult
        }
        if let triResult = tryFitTriangle(vertices: vertices, box: box, stroke: stroke, width: baseWidth) {
            return triResult
        }
        if let ellipseResult = tryFitEllipse(points: rawPoints, box: box, stroke: stroke, width: baseWidth) {
            return ellipseResult
        }
        return nil
    }

    // MARK: - Shape Fitters

    private static func tryFitLine(
        points: [CGPoint],
        totalLen: CGFloat,
        stroke: PKStroke,
        width: CGFloat
    ) -> RecognitionResult? {
        guard let a = points.first, let b = points.last else { return nil }
        let chord = hypot(b.x - a.x, b.y - a.y)
        guard chord >= 26 else { return nil }
        let straightness = chord / max(1, totalLen)
        guard straightness >= 0.90 else { return nil }

        let maxDev = points.map { perpendicularDistance($0, lineStart: a, lineEnd: b) }.max() ?? 0
        guard maxDev <= max(10, chord * 0.08) else { return nil }

        let snappedEnd = snapAngle(from: a, to: b, thresholdDegrees: 7.0)
        let cleanStroke = makeLinearStroke(from: a, to: snappedEnd, template: stroke, width: width)
        return RecognitionResult(kind: .line, strokes: [cleanStroke])
    }

    private static func tryFitArrow(
        points: [CGPoint],
        stroke: PKStroke,
        width: CGFloat
    ) -> RecognitionResult? {
        // Strip trailing stationary "Draw-and-Hold" points so the arrowhead turn isn't skewed.
        var trimmed = points
        if let endPt = trimmed.last {
            while trimmed.count > 6 {
                let prev = trimmed[trimmed.count - 2]
                if hypot(prev.x - endPt.x, prev.y - endPt.y) <= 6.0 {
                    trimmed.removeLast()
                } else {
                    break
                }
            }
        }
        guard trimmed.count >= 8 else { return nil }

        // Find the sharpest backward reversal vertex in the last 45% of the stroke (single-stroke arrow tip).
        let searchStart = max(3, Int(Double(trimmed.count) * 0.55))
        let searchEnd = trimmed.count - 2
        guard searchStart <= searchEnd else { return nil }

        let start = trimmed.first!
        var bestIdx = searchStart
        var bestDist: CGFloat = -1
        for i in searchStart...searchEnd {
            let d = hypot(trimmed[i].x - start.x, trimmed[i].y - start.y)
            if d > bestDist {
                bestDist = d
                bestIdx = i
            }
        }

        let shaft = Array(trimmed[0...bestIdx])
        let head = Array(trimmed[bestIdx..<trimmed.count])
        guard shaft.count >= 4, head.count >= 2 else { return nil }

        let tip = shaft.last!
        let shaftLen = polylineLength(shaft)
        let chord = hypot(tip.x - start.x, tip.y - start.y)
        guard shaftLen >= 36, chord / max(1, shaftLen) >= 0.88 else { return nil }

        let headEnd = head.last!
        let headLen = hypot(headEnd.x - tip.x, headEnd.y - tip.y)
        guard headLen >= 10, headLen <= chord * 0.48 else { return nil }

        let shaftVec = CGVector(dx: tip.x - start.x, dy: tip.y - start.y)
        let headVec = CGVector(dx: headEnd.x - tip.x, dy: headEnd.y - tip.y)
        let dot = shaftVec.dx * headVec.dx + shaftVec.dy * headVec.dy
        // Sharp backward turn (dot < 0 means > 90 deg turn)
        guard dot < 0 else { return nil }

        let snappedTip = snapAngle(from: start, to: tip, thresholdDegrees: 7.0)
        let angle = atan2(snappedTip.y - start.y, snappedTip.x - start.x)
        let wingLen = min(22, max(12, chord * 0.16))
        let wingAngle: CGFloat = .pi * 0.80

        let w1 = CGPoint(x: snappedTip.x + cos(angle + wingAngle) * wingLen,
                         y: snappedTip.y + sin(angle + wingAngle) * wingLen)
        let w2 = CGPoint(x: snappedTip.x + cos(angle - wingAngle) * wingLen,
                         y: snappedTip.y + sin(angle - wingAngle) * wingLen)

        let shaftStroke = makeLinearStroke(from: start, to: snappedTip, template: stroke, width: width)
        let headStroke = makePolylineStroke(points: [w1, snappedTip, w2], template: stroke, width: width)
        return RecognitionResult(kind: .arrow, strokes: [shaftStroke, headStroke])
    }

    private static func tryFitRectangle(
        vertices: [CGPoint],
        box: CGRect,
        points: [CGPoint],
        stroke: PKStroke,
        width: CGFloat
    ) -> RecognitionResult? {
        guard vertices.count == 4 || vertices.count == 5 else { return nil }
        guard box.width >= 20, box.height >= 20 else { return nil }

        let aspect = max(box.width, box.height) / max(1, min(box.width, box.height))
        guard aspect <= 6.0 else { return nil }

        // Check how close sampled points lie to the axis-aligned bounding box edges
        let edgeTol = max(12, min(box.width, box.height) * 0.18)
        let hits = points.filter { pt in
            let dx = min(abs(pt.x - box.minX), abs(pt.x - box.maxX))
            let dy = min(abs(pt.y - box.minY), abs(pt.y - box.maxY))
            return min(dx, dy) <= edgeTol
        }.count
        guard Double(hits) / Double(points.count) >= 0.78 else { return nil }

        var rect = box
        // Gentle square snap if aspect ratio is very close to 1:1
        if aspect <= 1.15 {
            let side = (box.width + box.height) * 0.5
            rect = CGRect(x: box.midX - side * 0.5, y: box.midY - side * 0.5, width: side, height: side)
        }

        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.minY)
        ]
        let cleanStroke = makePolylineStroke(points: corners, template: stroke, width: width)
        return RecognitionResult(kind: .rectangle, strokes: [cleanStroke])
    }

    private static func tryFitTriangle(
        vertices: [CGPoint],
        box: CGRect,
        stroke: PKStroke,
        width: CGFloat
    ) -> RecognitionResult? {
        guard vertices.count == 3 else { return nil }
        let area = abs(
            (vertices[1].x - vertices[0].x) * (vertices[2].y - vertices[0].y) -
            (vertices[2].x - vertices[0].x) * (vertices[1].y - vertices[0].y)
        ) * 0.5
        let boxArea = max(1, box.width * box.height)
        guard area / boxArea >= 0.25 else { return nil }

        let closed = [vertices[0], vertices[1], vertices[2], vertices[0]]
        let cleanStroke = makePolylineStroke(points: closed, template: stroke, width: width)
        return RecognitionResult(kind: .triangle, strokes: [cleanStroke])
    }

    private static func tryFitEllipse(
        points: [CGPoint],
        box: CGRect,
        stroke: PKStroke,
        width: CGFloat
    ) -> RecognitionResult? {
        guard box.width >= 20, box.height >= 20 else { return nil }
        let cx = box.midX
        let cy = box.midY
        var rx = box.width * 0.5
        var ry = box.height * 0.5

        // Mean normalized radial error relative to ellipse equation (dx/rx)^2 + (dy/ry)^2 == 1
        var totalErr: CGFloat = 0
        for pt in points {
            let nx = (pt.x - cx) / max(1, rx)
            let ny = (pt.y - cy) / max(1, ry)
            let r = hypot(nx, ny)
            totalErr += abs(r - 1.0)
        }
        let avgErr = totalErr / CGFloat(points.count)
        guard avgErr <= 0.16 else { return nil }

        // Gentle circle snap if aspect ratio is near 1:1
        let aspect = max(rx, ry) / max(1, min(rx, ry))
        if aspect <= 1.18 {
            let r = (rx + ry) * 0.5
            rx = r
            ry = r
        }

        let segments = 64
        var ellipsePts: [CGPoint] = []
        ellipsePts.reserveCapacity(segments + 1)
        for i in 0...segments {
            let theta = CGFloat(i) / CGFloat(segments) * (.pi * 2.0)
            ellipsePts.append(CGPoint(x: cx + cos(theta) * rx, y: cy + sin(theta) * ry))
        }
        let cleanStroke = makePolylineStroke(points: ellipsePts, template: stroke, width: width)
        return RecognitionResult(kind: .ellipse, strokes: [cleanStroke])
    }

    // MARK: - Geometry & PKStroke Builders

    private static func snapAngle(from a: CGPoint, to b: CGPoint, thresholdDegrees: CGFloat) -> CGPoint {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0 else { return b }
        let deg = atan2(dy, dx) * 180.0 / .pi
        let snapTargets: [CGFloat] = [-180, -135, -90, -45, 0, 45, 90, 135, 180]
        if let best = snapTargets.min(by: { abs($0 - deg) < abs($1 - deg) }),
           abs(best - deg) <= thresholdDegrees {
            let rad = best * .pi / 180.0
            return CGPoint(x: a.x + cos(rad) * len, y: a.y + sin(rad) * len)
        }
        return b
    }

    private static func makeLinearStroke(from a: CGPoint, to b: CGPoint, template: PKStroke, width: CGFloat) -> PKStroke {
        let steps = max(8, Int(hypot(b.x - a.x, b.y - a.y) / 14))
        var pts: [CGPoint] = []
        pts.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            pts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return makePolylineStroke(points: pts, template: template, width: width)
    }

    private static func makePolylineStroke(points: [CGPoint], template: PKStroke, width: CGFloat) -> PKStroke {
        let size = CGSize(width: width, height: width)
        var controlPoints: [PKStrokePoint] = []
        controlPoints.reserveCapacity(points.count)
        for (idx, pt) in points.enumerated() {
            controlPoints.append(
                PKStrokePoint(
                    location: pt,
                    timeOffset: TimeInterval(idx) * 0.004,
                    size: size,
                    opacity: 1.0,
                    force: 1.0,
                    azimuth: 0.0,
                    altitude: .pi * 0.5
                )
            )
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: Date())
        return PKStroke(ink: template.ink, path: path, transform: .identity, mask: nil)
    }

    private static func sampleLocations(from path: PKStrokePath, maxPoints: Int) -> [CGPoint] {
        guard path.count > 0 else { return [] }
        let strideStep = max(1, path.count / maxPoints)
        var out: [CGPoint] = []
        var i = 0
        while i < path.count {
            out.append(path[i].location)
            i += strideStep
        }
        if let last = path.last?.location, out.last != last {
            out.append(last)
        }
        return out
    }

    private static func averageWidth(of path: PKStrokePath) -> CGFloat {
        guard path.count > 0 else { return 2.2 }
        var sum: CGFloat = 0
        let sampleCount = min(path.count, 32)
        let step = max(1, path.count / sampleCount)
        var count = 0
        var i = 0
        while i < path.count {
            sum += max(path[i].size.width, path[i].size.height)
            count += 1
            i += step
        }
        return max(1.0, sum / CGFloat(max(1, count)))
    }

    private static func boundingRect(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for pt in points {
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func polylineLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return total
    }

    private static func perpendicularDistance(_ p: CGPoint, lineStart a: CGPoint, lineEnd b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let denom = hypot(dx, dy)
        guard denom > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        return abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / denom
    }

    private static func rdpSimplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var maxDist: CGFloat = 0
        var index = 0
        let first = points.first!
        let last = points.last!
        for i in 1..<(points.count - 1) {
            let d = perpendicularDistance(points[i], lineStart: first, lineEnd: last)
            if d > maxDist {
                maxDist = d
                index = i
            }
        }
        if maxDist > epsilon {
            let left = rdpSimplify(Array(points[0...index]), epsilon: epsilon)
            let right = rdpSimplify(Array(points[index..<points.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        } else {
            return [first, last]
        }
    }
}
