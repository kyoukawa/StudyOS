import CoreGraphics
import Foundation
// Legacy PKStroke bridge kept for backward compatibility (zero PKCanvasView/PKToolPicker).
@preconcurrency import PencilKit

/// Deterministic Ink-to-Shape recognizer (GoodNotes Draw-and-Hold style).
/// Supports native `StudyStroke` recognition (`line` with 0°/15°/30°/45°/60°/90° snap,
/// `arrow`, `doubleArrow`, `coordinateAxes`, `rectangle`, `triangle`, `ellipse`) as well as
/// legacy `PKStroke` compatibility methods.
enum StudyOSShapeRecognizer {
    enum RecognizedKind: String, Sendable {
        case line
        case arrow
        case doubleArrow
        case coordinateAxes
        case rectangle
        case triangle
        case ellipse
    }

    struct StudyRecognitionResult: Sendable {
        let kind: RecognizedKind
        let strokes: [StudyStroke]
    }

    struct RecognitionResult: Sendable {
        let kind: RecognizedKind
        let strokes: [PKStroke]
    }

    // MARK: - Native StudyStroke API

    /// Detects whether the user paused at the end of a `StudyStrokePoint` sequence ("Draw-and-Hold").
    static func didHoldAtEnd(
        of points: [StudyStrokePoint],
        minHoldDuration: TimeInterval = 0.28,
        maxDrift: CGFloat = 10.0
    ) -> Bool {
        guard points.count >= 6, let first = points.first, let last = points.last else {
            return false
        }
        guard (last.timestamp - first.timestamp) >= minHoldDuration else {
            return false
        }

        var earliestInHold = last.timestamp
        for i in stride(from: points.count - 1, through: 0, by: -1) {
            let pt = points[i]
            let dist = hypot(CGFloat(pt.x - last.x), CGFloat(pt.y - last.y))
            if dist <= maxDrift {
                earliestInHold = pt.timestamp
            } else {
                break
            }
        }
        return (last.timestamp - earliestInHold) >= minHoldDuration
    }

    /// Attempts to fit a single hand-drawn `StudyStroke` into a clean geometric vector shape.
    /// Returns `nil` for ordinary handwriting so natural ink is preserved.
    static func recognize(_ stroke: StudyStroke) -> StudyRecognitionResult? {
        let rawPoints = sampleLocations(from: stroke.points, transform: stroke.transform, maxPoints: 180)
        guard rawPoints.count >= 5 else { return nil }

        let totalLen = polylineLength(rawPoints)
        guard totalLen >= 28 else { return nil }

        let baseWidth = averageWidth(of: stroke)
        let first = rawPoints[0]
        let last = rawPoints[rawPoints.count - 1]
        let endpointDist = hypot(last.x - first.x, last.y - first.y)
        let box = boundingRect(of: rawPoints)
        let diag = hypot(box.width, box.height)
        guard diag >= 24 else { return nil }

        let isClosed = endpointDist <= max(26, diag * 0.28)

        // 1. Open shapes: Line, Coordinate Axes (L-shaped), Double Arrow, Arrow.
        if !isClosed {
            if let line = tryFitStudyLine(points: rawPoints, totalLen: totalLen, template: stroke, width: baseWidth) {
                return line
            }
            // Only snap highlighter sweeps into straight lines, not arrows/axes/boxes.
            guard stroke.brush != .marker else { return nil }

            if let axes = tryFitStudyCoordinateAxes(points: rawPoints, box: box, diag: diag, template: stroke, width: baseWidth) {
                return axes
            }
            if let doubleArrow = tryFitStudyDoubleArrow(points: rawPoints, template: stroke, width: baseWidth) {
                return doubleArrow
            }
            if let arrow = tryFitStudyArrow(points: rawPoints, template: stroke, width: baseWidth) {
                return arrow
            }
            return nil
        }

        guard stroke.brush != .marker else { return nil }

        // 2. Closed shapes: Rectangle/Square, Triangle, Circle/Ellipse.
        let simplified = rdpSimplify(rawPoints + [first], epsilon: max(6.0, diag * 0.045))
        let vertices = simplified.count > 1 ? Array(simplified.dropLast()) : simplified

        if let rectResult = tryFitStudyRectangle(vertices: vertices, box: box, points: rawPoints, template: stroke, width: baseWidth) {
            return rectResult
        }
        if let triResult = tryFitStudyTriangle(vertices: vertices, box: box, template: stroke, width: baseWidth) {
            return triResult
        }
        if let ellipseResult = tryFitStudyEllipse(points: rawPoints, box: box, template: stroke, width: baseWidth) {
            return ellipseResult
        }
        return nil
    }

    // MARK: - Legacy PKStroke Compatibility API

    /// Detects whether the user paused at the end of a `PKStroke` ("Draw-and-Hold").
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

    /// Legacy `PKStroke` shape fitting preserved for backward compatibility.
    static func recognize(_ stroke: PKStroke) -> RecognitionResult? {
        let rawPoints = sampleLocations(from: stroke.path, maxPoints: 160)
        guard rawPoints.count >= 5 else { return nil }

        let totalLen = polylineLength(rawPoints)
        guard totalLen >= 28 else { return nil }

        let baseWidth = averageWidth(of: stroke.path)
        let first = rawPoints[0]
        let last = rawPoints[rawPoints.count - 1]
        let endpointDist = hypot(last.x - first.x, last.y - first.y)
        let box = boundingRect(of: rawPoints)
        let diag = hypot(box.width, box.height)
        guard diag >= 24 else { return nil }

        let isClosed = endpointDist <= max(26, diag * 0.28)

        if !isClosed {
            if let line = tryFitLine(points: rawPoints, totalLen: totalLen, stroke: stroke, width: baseWidth) {
                return line
            }
            if let arrow = tryFitArrow(points: rawPoints, stroke: stroke, width: baseWidth) {
                return arrow
            }
            return nil
        }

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

    // MARK: - Native StudyStroke Shape Fitters

    private static let snapAngles15: [CGFloat] = stride(from: -180.0, through: 180.0, by: 15.0).map { CGFloat($0) }
    private static let snapAngles45: [CGFloat] = [-180, -135, -90, -45, 0, 45, 90, 135, 180]

    private static func tryFitStudyLine(
        points: [CGPoint],
        totalLen: CGFloat,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        guard let a = points.first, let b = points.last else { return nil }
        let chord = hypot(b.x - a.x, b.y - a.y)
        guard chord >= 26 else { return nil }
        guard chord / max(1, totalLen) >= 0.90 else { return nil }

        let maxDev = points.map { perpendicularDistance($0, lineStart: a, lineEnd: b) }.max() ?? 0
        guard maxDev <= max(10, chord * 0.08) else { return nil }

        let snappedEnd = snapAngle(from: a, to: b, targets: snapAngles15, thresholdDegrees: 5.5)
        let lineStroke = makeStudyLinearStroke(from: a, to: snappedEnd, template: template, width: width)
        return StudyRecognitionResult(kind: .line, strokes: [lineStroke])
    }

    private static func tryFitStudyCoordinateAxes(
        points: [CGPoint],
        box: CGRect,
        diag: CGFloat,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        let trimmed = trimTrailingHoldPoints(points)
        guard trimmed.count >= 8 else { return nil }

        let simplified = rdpSimplify(trimmed, epsilon: max(8.0, diag * 0.06))
        guard simplified.count == 3 else { return nil }

        let p0 = simplified[0]
        let corner = simplified[1]
        let p2 = simplified[2]

        let arm1 = CGVector(dx: p0.x - corner.x, dy: p0.y - corner.y)
        let arm2 = CGVector(dx: p2.x - corner.x, dy: p2.y - corner.y)
        let len1 = hypot(arm1.dx, arm1.dy)
        let len2 = hypot(arm2.dx, arm2.dy)
        guard len1 >= 32, len2 >= 32 else { return nil }

        // Check near-orthogonality (~70°–110°).
        let cosAngle = (arm1.dx * arm2.dx + arm1.dy * arm2.dy) / max(1e-4, len1 * len2)
        guard abs(cosAngle) <= 0.34 else { return nil }

        // One arm should be nearly horizontal and the other nearly vertical (within ~22°).
        let a1Horiz = abs(arm1.dy) <= len1 * 0.38
        let a1Vert = abs(arm1.dx) <= len1 * 0.38
        let a2Horiz = abs(arm2.dy) <= len2 * 0.38
        let a2Vert = abs(arm2.dx) <= len2 * 0.38
        guard (a1Vert && a2Horiz) || (a1Horiz && a2Vert) else { return nil }

        let maxArm = max(len1, len2)
        let maxDev = trimmed.map { pt in
            min(
                distanceToSegment(pt, a: p0, b: corner),
                distanceToSegment(pt, a: corner, b: p2)
            )
        }.max() ?? 0
        guard maxDev <= max(14.0, maxArm * 0.11) else { return nil }

        // Canonical L-shape origin at bottom-left of bounding box, horizontal X pointing right, vertical Y pointing up (-Y).
        let origin = CGPoint(x: box.minX, y: box.maxY)
        let xLen = max(40.0, a2Horiz ? len2 : len1)
        let yLen = max(40.0, a1Vert ? len1 : len2)
        let xEnd = CGPoint(x: origin.x + xLen, y: origin.y)
        let yEnd = CGPoint(x: origin.x, y: origin.y - yLen)

        let xWingLen = min(16.0, max(9.0, xLen * 0.13))
        let yWingLen = min(16.0, max(9.0, yLen * 0.13))

        let xShaft = makeStudyLinearStroke(from: origin, to: xEnd, template: template, width: width)
        let xHead = makeStudyArrowHead(tip: xEnd, angle: 0.0, wingLength: xWingLen, template: template, width: width)
        let yShaft = makeStudyLinearStroke(from: origin, to: yEnd, template: template, width: width)
        let yHead = makeStudyArrowHead(tip: yEnd, angle: -.pi * 0.5, wingLength: yWingLen, template: template, width: width)
        return StudyRecognitionResult(kind: .coordinateAxes, strokes: [xShaft, xHead, yShaft, yHead])
    }

    private static func tryFitStudyDoubleArrow(
        points: [CGPoint],
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        let trimmed = trimTrailingHoldPoints(points)
        guard trimmed.count >= 12 else { return nil }

        // Find the two points with maximum pairwise distance to serve as shaft tips.
        var idxA = 0
        var idxB = 0
        var maxDist: CGFloat = -1
        for i in 0..<trimmed.count {
            for j in (i + 1)..<trimmed.count {
                let d = hypot(trimmed[j].x - trimmed[i].x, trimmed[j].y - trimmed[i].y)
                if d > maxDist {
                    maxDist = d
                    idxA = i
                    idxB = j
                }
            }
        }
        if idxA > idxB { swap(&idxA, &idxB) }
        guard idxA >= 1, idxB <= trimmed.count - 2, idxB - idxA >= 4 else { return nil }

        let startTip = trimmed[idxA]
        let endTip = trimmed[idxB]
        let shaft = Array(trimmed[idxA...idxB])
        let shaftLen = polylineLength(shaft)
        let chord = hypot(endTip.x - startTip.x, endTip.y - startTip.y)
        guard chord >= 40, chord / max(1, shaftLen) >= 0.86 else { return nil }

        let startTailEnd = trimmed[0]
        let endTailEnd = trimmed[trimmed.count - 1]
        let head1Len = hypot(startTailEnd.x - startTip.x, startTailEnd.y - startTip.y)
        let head2Len = hypot(endTailEnd.x - endTip.x, endTailEnd.y - endTip.y)
        guard head1Len >= 10, head1Len <= chord * 0.42,
              head2Len >= 10, head2Len <= chord * 0.42 else {
            return nil
        }

        let shaftVec = CGVector(dx: endTip.x - startTip.x, dy: endTip.y - startTip.y)
        let v1 = CGVector(dx: startTailEnd.x - startTip.x, dy: startTailEnd.y - startTip.y)
        let v2 = CGVector(dx: endTailEnd.x - endTip.x, dy: endTailEnd.y - endTip.y)
        // Both wings must fold inward along the shaft.
        let dot1 = shaftVec.dx * v1.dx + shaftVec.dy * v1.dy
        let dot2 = (-shaftVec.dx) * v2.dx + (-shaftVec.dy) * v2.dy
        guard dot1 > 0, dot2 > 0 else { return nil }

        let snappedEnd = snapAngle(from: startTip, to: endTip, targets: snapAngles15, thresholdDegrees: 5.5)
        let angle = atan2(snappedEnd.y - startTip.y, snappedEnd.x - startTip.x)
        let wingLen = min(22.0, max(11.0, chord * 0.16))

        let shaftStroke = makeStudyLinearStroke(from: startTip, to: snappedEnd, template: template, width: width)
        let startHead = makeStudyArrowHead(tip: startTip, angle: angle + .pi, wingLength: wingLen, template: template, width: width)
        let endHead = makeStudyArrowHead(tip: snappedEnd, angle: angle, wingLength: wingLen, template: template, width: width)
        return StudyRecognitionResult(kind: .doubleArrow, strokes: [shaftStroke, startHead, endHead])
    }

    private static func tryFitStudyArrow(
        points: [CGPoint],
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        let trimmed = trimTrailingHoldPoints(points)
        guard trimmed.count >= 8 else { return nil }

        let searchStart = max(3, Int(Double(trimmed.count) * 0.55))
        let searchEnd = trimmed.count - 2
        guard searchStart <= searchEnd else { return nil }

        let start = trimmed[0]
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

        let tip = shaft[shaft.count - 1]
        let shaftLen = polylineLength(shaft)
        let chord = hypot(tip.x - start.x, tip.y - start.y)
        guard shaftLen >= 36, chord / max(1, shaftLen) >= 0.88 else { return nil }

        let headEnd = head[head.count - 1]
        let headLen = hypot(headEnd.x - tip.x, headEnd.y - tip.y)
        guard headLen >= 10, headLen <= chord * 0.48 else { return nil }

        let shaftVec = CGVector(dx: tip.x - start.x, dy: tip.y - start.y)
        let headVec = CGVector(dx: headEnd.x - tip.x, dy: headEnd.y - tip.y)
        guard (shaftVec.dx * headVec.dx + shaftVec.dy * headVec.dy) < 0 else { return nil }

        let snappedTip = snapAngle(from: start, to: tip, targets: snapAngles15, thresholdDegrees: 5.5)
        let angle = atan2(snappedTip.y - start.y, snappedTip.x - start.x)
        let wingLen = min(22.0, max(12.0, chord * 0.16))

        let shaftStroke = makeStudyLinearStroke(from: start, to: snappedTip, template: template, width: width)
        let headStroke = makeStudyArrowHead(tip: snappedTip, angle: angle, wingLength: wingLen, template: template, width: width)
        return StudyRecognitionResult(kind: .arrow, strokes: [shaftStroke, headStroke])
    }

    private static func tryFitStudyRectangle(
        vertices: [CGPoint],
        box: CGRect,
        points: [CGPoint],
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        guard vertices.count == 4 || vertices.count == 5 else { return nil }
        guard box.width >= 20, box.height >= 20 else { return nil }

        let aspect = max(box.width, box.height) / max(1, min(box.width, box.height))
        guard aspect <= 6.0 else { return nil }

        let edgeTol = max(12, min(box.width, box.height) * 0.18)
        let hits = points.filter { pt in
            let dx = min(abs(pt.x - box.minX), abs(pt.x - box.maxX))
            let dy = min(abs(pt.y - box.minY), abs(pt.y - box.maxY))
            return min(dx, dy) <= edgeTol
        }.count
        guard Double(hits) / Double(points.count) >= 0.78 else { return nil }

        var rect = box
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
        let cleanStroke = makeStudyPolylineStroke(points: corners, template: template, width: width)
        return StudyRecognitionResult(kind: .rectangle, strokes: [cleanStroke])
    }

    private static func tryFitStudyTriangle(
        vertices: [CGPoint],
        box: CGRect,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        guard vertices.count == 3 else { return nil }
        let area = abs(
            (vertices[1].x - vertices[0].x) * (vertices[2].y - vertices[0].y) -
            (vertices[2].x - vertices[0].x) * (vertices[1].y - vertices[0].y)
        ) * 0.5
        let boxArea = max(1, box.width * box.height)
        guard area / boxArea >= 0.25 else { return nil }

        let closed = [vertices[0], vertices[1], vertices[2], vertices[0]]
        let cleanStroke = makeStudyPolylineStroke(points: closed, template: template, width: width)
        return StudyRecognitionResult(kind: .triangle, strokes: [cleanStroke])
    }

    private static func tryFitStudyEllipse(
        points: [CGPoint],
        box: CGRect,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        guard box.width >= 20, box.height >= 20 else { return nil }
        let cx = box.midX
        let cy = box.midY
        var rx = box.width * 0.5
        var ry = box.height * 0.5

        var totalErr: CGFloat = 0
        for pt in points {
            let nx = (pt.x - cx) / max(1, rx)
            let ny = (pt.y - cy) / max(1, ry)
            totalErr += abs(hypot(nx, ny) - 1.0)
        }
        guard (totalErr / CGFloat(points.count)) <= 0.16 else { return nil }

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
        let cleanStroke = makeStudyPolylineStroke(points: ellipsePts, template: template, width: width)
        return StudyRecognitionResult(kind: .ellipse, strokes: [cleanStroke])
    }

    // MARK: - Legacy PKStroke Shape Fitters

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

        let snappedEnd = snapAngle(from: a, to: b, targets: snapAngles45, thresholdDegrees: 7.0)
        let cleanStroke = makeLinearStroke(from: a, to: snappedEnd, template: stroke, width: width)
        return RecognitionResult(kind: .line, strokes: [cleanStroke])
    }

    private static func tryFitArrow(
        points: [CGPoint],
        stroke: PKStroke,
        width: CGFloat
    ) -> RecognitionResult? {
        let trimmed = trimTrailingHoldPoints(points)
        guard trimmed.count >= 8 else { return nil }

        let searchStart = max(3, Int(Double(trimmed.count) * 0.55))
        let searchEnd = trimmed.count - 2
        guard searchStart <= searchEnd else { return nil }

        let start = trimmed[0]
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

        let tip = shaft[shaft.count - 1]
        let shaftLen = polylineLength(shaft)
        let chord = hypot(tip.x - start.x, tip.y - start.y)
        guard shaftLen >= 36, chord / max(1, shaftLen) >= 0.88 else { return nil }

        let headEnd = head[head.count - 1]
        let headLen = hypot(headEnd.x - tip.x, headEnd.y - tip.y)
        guard headLen >= 10, headLen <= chord * 0.48 else { return nil }

        let shaftVec = CGVector(dx: tip.x - start.x, dy: tip.y - start.y)
        let headVec = CGVector(dx: headEnd.x - tip.x, dy: headEnd.y - tip.y)
        guard (shaftVec.dx * headVec.dx + shaftVec.dy * headVec.dy) < 0 else { return nil }

        let snappedTip = snapAngle(from: start, to: tip, targets: snapAngles45, thresholdDegrees: 7.0)
        let angle = atan2(snappedTip.y - start.y, snappedTip.x - start.x)
        let wingLen = min(22, max(12, chord * 0.16))
        let wingAngle: CGFloat = .pi * 0.80

        let w1 = CGPoint(
            x: snappedTip.x + cos(angle + wingAngle) * wingLen,
            y: snappedTip.y + sin(angle + wingAngle) * wingLen
        )
        let w2 = CGPoint(
            x: snappedTip.x + cos(angle - wingAngle) * wingLen,
            y: snappedTip.y + sin(angle - wingAngle) * wingLen
        )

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

        let edgeTol = max(12, min(box.width, box.height) * 0.18)
        let hits = points.filter { pt in
            let dx = min(abs(pt.x - box.minX), abs(pt.x - box.maxX))
            let dy = min(abs(pt.y - box.minY), abs(pt.y - box.maxY))
            return min(dx, dy) <= edgeTol
        }.count
        guard Double(hits) / Double(points.count) >= 0.78 else { return nil }

        var rect = box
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

        var totalErr: CGFloat = 0
        for pt in points {
            let nx = (pt.x - cx) / max(1, rx)
            let ny = (pt.y - cy) / max(1, ry)
            totalErr += abs(hypot(nx, ny) - 1.0)
        }
        guard (totalErr / CGFloat(points.count)) <= 0.16 else { return nil }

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

    // MARK: - Geometry & Stroke Builders

    private static func trimTrailingHoldPoints(_ points: [CGPoint]) -> [CGPoint] {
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
        return trimmed
    }

    private static func snapAngle(
        from a: CGPoint,
        to b: CGPoint,
        targets: [CGFloat],
        thresholdDegrees: CGFloat
    ) -> CGPoint {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0 else { return b }
        let deg = atan2(dy, dx) * 180.0 / .pi
        if let best = targets.min(by: { abs($0 - deg) < abs($1 - deg) }),
           abs(best - deg) <= thresholdDegrees {
            let rad = best * .pi / 180.0
            return CGPoint(x: a.x + cos(rad) * len, y: a.y + sin(rad) * len)
        }
        return b
    }

    private static func makeStudyLinearStroke(
        from a: CGPoint,
        to b: CGPoint,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyStroke {
        let steps = max(8, Int(hypot(b.x - a.x, b.y - a.y) / 14))
        var pts: [CGPoint] = []
        pts.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            pts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return makeStudyPolylineStroke(points: pts, template: template, width: width)
    }

    private static func makeStudyArrowHead(
        tip: CGPoint,
        angle: CGFloat,
        wingLength: CGFloat,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyStroke {
        let wingAngle: CGFloat = .pi * 0.80
        let w1 = CGPoint(x: tip.x + cos(angle + wingAngle) * wingLength, y: tip.y + sin(angle + wingAngle) * wingLength)
        let w2 = CGPoint(x: tip.x + cos(angle - wingAngle) * wingLength, y: tip.y + sin(angle - wingAngle) * wingLength)
        return makeStudyPolylineStroke(points: [w1, tip, w2], template: template, width: width)
    }

    private static func makeStudyPolylineStroke(
        points: [CGPoint],
        template: StudyStroke,
        width: CGFloat
    ) -> StudyStroke {
        let w = Float(max(0.8, width))
        let baseTime = template.points.first?.timestamp ?? template.updatedAt
        var controlPoints: [StudyStrokePoint] = []
        controlPoints.reserveCapacity(points.count)
        for (idx, pt) in points.enumerated() {
            controlPoints.append(
                StudyStrokePoint(
                    x: Float(pt.x),
                    y: Float(pt.y),
                    timestamp: baseTime + TimeInterval(idx) * 0.004,
                    force: 1.0,
                    altitude: Float.pi * 0.5,
                    azimuth: 0.0,
                    width: w
                )
            )
        }
        return StudyStroke(
            id: UUID(),
            brush: template.brush,
            color: template.color,
            baseWidth: w,
            points: controlPoints,
            transform: .identity,
            updatedAt: template.updatedAt
        )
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

    private static func sampleLocations(
        from points: [StudyStrokePoint],
        transform: CGAffineTransform,
        maxPoints: Int
    ) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        let strideStep = max(1, points.count / maxPoints)
        var out: [CGPoint] = []
        var i = 0
        while i < points.count {
            out.append(CGPoint(x: CGFloat(points[i].x), y: CGFloat(points[i].y)).applying(transform))
            i += strideStep
        }
        let last = CGPoint(x: CGFloat(points[points.count - 1].x), y: CGFloat(points[points.count - 1].y)).applying(transform)
        if out.last != last {
            out.append(last)
        }
        return out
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

    private static func averageWidth(of stroke: StudyStroke) -> CGFloat {
        guard !stroke.points.isEmpty else { return max(1.0, CGFloat(stroke.baseWidth)) }
        var sum: CGFloat = 0
        let sampleCount = min(stroke.points.count, 32)
        let step = max(1, stroke.points.count / sampleCount)
        var count = 0
        var i = 0
        while i < stroke.points.count {
            let w = stroke.points[i].width > 0 ? stroke.points[i].width : stroke.baseWidth
            sum += CGFloat(w)
            count += 1
            i += step
        }
        return max(1.0, sum / CGFloat(max(1, count)))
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

    private static func distanceToSegment(_ p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + dx * t), p.y - (a.y + dy * t))
    }

    private static func rdpSimplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var maxDist: CGFloat = 0
        var index = 0
        let first = points[0]
        let last = points[points.count - 1]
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
