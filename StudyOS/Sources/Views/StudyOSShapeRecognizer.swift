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
    /// Returns `nil` for ordinary CJK/English handwriting so natural ink is preserved.
    static func recognize(_ stroke: StudyStroke) -> StudyRecognitionResult? {
        let rawPoints = sampleLocations(from: stroke.points, transform: stroke.transform, maxPoints: 200)
        guard rawPoints.count >= 5 else { return nil }

        let trimmedPoints = trimTrailingHoldPoints(rawPoints)
        let workingPoints = trimmedPoints.count >= 5 ? trimmedPoints : rawPoints

        let totalLen = polylineLength(workingPoints)
        guard totalLen >= 30 else { return nil }

        let baseWidth = averageWidth(of: stroke)
        let first = workingPoints[0]
        let last = workingPoints[workingPoints.count - 1]
        let endpointDist = hypot(last.x - first.x, last.y - first.y)
        let box = boundingRect(of: workingPoints)
        let diag = hypot(box.width, box.height)
        guard diag >= 28 else { return nil }

        // Reject complex multi-turn cursive / CJK character strokes early.
        let (totalTurnRad, sharpReversals) = turningMetrics(of: workingPoints)
        let isClosed = endpointDist <= max(26, diag * 0.28)

        // 1. Open shapes: Line, Coordinate Axes (L-shaped), Double Arrow, Arrow.
        if !isClosed {
            if let line = tryFitStudyLine(points: workingPoints, totalLen: totalLen, template: stroke, width: baseWidth) {
                return line
            }
            // Only snap highlighter sweeps into straight lines, not arrows/axes/boxes.
            guard stroke.brush != .marker else { return nil }
            // Complex open handwriting (e.g., cursive words, "S", "M", "W", CJK multi-bend strokes)
            // exhibits many sharp reversals or excessive cumulative turning.
            guard sharpReversals <= 4, totalTurnRad <= .pi * 2.6 else { return nil }

            if let axes = tryFitStudyCoordinateAxes(points: workingPoints, box: box, diag: diag, template: stroke, width: baseWidth) {
                return axes
            }
            if let doubleArrow = tryFitStudyDoubleArrow(points: workingPoints, template: stroke, width: baseWidth) {
                return doubleArrow
            }
            if let arrow = tryFitStudyArrow(points: workingPoints, template: stroke, width: baseWidth) {
                return arrow
            }
            return nil
        }

        guard stroke.brush != .marker else { return nil }

        // Closed handwriting characters ("口", "日", "o", "e", "a", "8", "g") are typically small
        // or contain extra inner turns/loops exceeding a single clean geometric perimeter.
        guard box.width >= 28, box.height >= 28, diag >= 42, totalLen >= 88 else { return nil }
        guard sharpReversals <= 5, totalTurnRad <= .pi * 2.75 else { return nil }

        // 2. Closed shapes: Rectangle/Square, Triangle, Circle/Ellipse.
        let simplified = rdpSimplify(workingPoints + [first], epsilon: max(6.0, diag * 0.045))
        let rawVertices = simplified.count > 1 ? Array(simplified.dropLast()) : simplified
        let vertices = mergeNearbyLoopVertices(rawVertices, threshold: max(10.0, diag * 0.085))

        if let rectResult = tryFitStudyRectangle(
            vertices: vertices,
            box: box,
            points: workingPoints,
            totalLen: totalLen,
            template: stroke,
            width: baseWidth
        ) {
            return rectResult
        }
        if let triResult = tryFitStudyTriangle(
            vertices: vertices,
            box: box,
            diag: diag,
            points: workingPoints,
            totalLen: totalLen,
            template: stroke,
            width: baseWidth
        ) {
            return triResult
        }
        if let ellipseResult = tryFitStudyEllipse(
            points: workingPoints,
            box: box,
            totalLen: totalLen,
            template: stroke,
            width: baseWidth
        ) {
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
        guard chord >= 30 else { return nil }
        guard chord / max(1, totalLen) >= 0.91 else { return nil }

        let maxDev = points.map { perpendicularDistance($0, lineStart: a, lineEnd: b) }.max() ?? 0
        guard maxDev <= max(9.0, chord * 0.075) else { return nil }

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
        guard len1 >= 36, len2 >= 36 else { return nil }

        // Reject extremely lopsided "L" hooks that resemble handwriting strokes like "乚" or "7".
        let armRatio = max(len1, len2) / max(1, min(len1, len2))
        guard armRatio <= 4.5 else { return nil }

        // Check near-orthogonality (~71°–109°).
        let cosAngle = (arm1.dx * arm2.dx + arm1.dy * arm2.dy) / max(1e-4, len1 * len2)
        guard abs(cosAngle) <= 0.32 else { return nil }

        // One arm should be nearly horizontal and the other nearly vertical (within ~21°).
        let a1Horiz = abs(arm1.dy) <= len1 * 0.36
        let a1Vert = abs(arm1.dx) <= len1 * 0.36
        let a2Horiz = abs(arm2.dy) <= len2 * 0.36
        let a2Vert = abs(arm2.dx) <= len2 * 0.36
        guard (a1Vert && a2Horiz) || (a1Horiz && a2Vert) else { return nil }

        let maxArm = max(len1, len2)
        let maxDev = trimmed.map { pt in
            min(
                distanceToSegment(pt, a: p0, b: corner),
                distanceToSegment(pt, a: corner, b: p2)
            )
        }.max() ?? 0
        guard maxDev <= max(13.0, maxArm * 0.10) else { return nil }

        let expectedLen = len1 + len2
        let actualLen = polylineLength(trimmed)
        guard actualLen <= expectedLen * 1.18 else { return nil }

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
        guard chord >= 42, chord / max(1, shaftLen) >= 0.87 else { return nil }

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
        // Both wings must fold inward along the shaft at a realistic arrowhead angle.
        let cos1 = (shaftVec.dx * v1.dx + shaftVec.dy * v1.dy) / max(1e-4, chord * head1Len)
        let cos2 = ((-shaftVec.dx) * v2.dx + (-shaftVec.dy) * v2.dy) / max(1e-4, chord * head2Len)
        guard cos1 >= 0.20, cos1 <= 0.985, cos2 >= 0.20, cos2 <= 0.985 else { return nil }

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

        let searchStart = max(3, Int(Double(trimmed.count) * 0.50))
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
        guard chord >= 38, shaftLen >= 38, chord / max(1, shaftLen) >= 0.89 else { return nil }

        let maxShaftDev = shaft.map { perpendicularDistance($0, lineStart: start, lineEnd: tip) }.max() ?? 0
        guard maxShaftDev <= max(11.0, chord * 0.09) else { return nil }

        // Support both single-wing retraced arrows (shaft -> wing1) and 2-wing chevron arrows.
        let headEnd = head[head.count - 1]
        let headSpan = hypot(headEnd.x - tip.x, headEnd.y - tip.y)
        let headPathLen = polylineLength(head)
        guard headSpan >= 10, headSpan <= chord * 0.45, headPathLen <= chord * 0.90 else { return nil }

        let shaftVec = CGVector(dx: tip.x - start.x, dy: tip.y - start.y)
        let headVec = CGVector(dx: headEnd.x - tip.x, dy: headEnd.y - tip.y)
        let cosBack = ((-shaftVec.dx) * headVec.dx + (-shaftVec.dy) * headVec.dy) / max(1e-4, chord * headSpan)
        guard cosBack >= 0.22, cosBack <= 0.985 else { return nil }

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
        totalLen: CGFloat,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        guard vertices.count >= 4 && vertices.count <= 6 else { return nil }
        guard box.width >= 28, box.height >= 28 else { return nil }

        let aspect = max(box.width, box.height) / max(1, min(box.width, box.height))
        guard aspect <= 6.0 else { return nil }

        let rectPerimeter = 2.0 * (box.width + box.height)
        let lenRatio = totalLen / max(1, rectPerimeter)
        guard lenRatio >= 0.78, lenRatio <= 1.32 else { return nil }

        let edgeTol = max(12, min(box.width, box.height) * 0.18)
        var nearLeft = 0
        var nearRight = 0
        var nearTop = 0
        var nearBottom = 0
        var hits = 0
        for pt in points {
            let dL = abs(pt.x - box.minX)
            let dR = abs(pt.x - box.maxX)
            let dT = abs(pt.y - box.minY)
            let dB = abs(pt.y - box.maxY)
            if min(min(dL, dR), min(dT, dB)) <= edgeTol {
                hits += 1
            }
            if dL <= edgeTol { nearLeft += 1 }
            if dR <= edgeTol { nearRight += 1 }
            if dT <= edgeTol { nearTop += 1 }
            if dB <= edgeTol { nearBottom += 1 }
        }
        guard Double(hits) / Double(points.count) >= 0.80 else { return nil }
        // All four sides must have meaningful ink coverage (prevents 3-sided "U"/"C" or triangles).
        let minSideHits = max(2, points.count / 18)
        guard nearLeft >= minSideHits, nearRight >= minSideHits, nearTop >= minSideHits, nearBottom >= minSideHits else {
            return nil
        }

        var rect = box
        if aspect <= 1.15 {
            let side = (box.width + box.height) * 0.5
            rect = CGRect(x: box.midX - side * 0.5, y: box.midY - side * 0.5, width: side, height: side)
        }

        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY)
        ]
        let cleanStroke = makeStudySharpPolygonStroke(vertices: corners, closed: true, template: template, width: width)
        return StudyRecognitionResult(kind: .rectangle, strokes: [cleanStroke])
    }

    private static func tryFitStudyTriangle(
        vertices: [CGPoint],
        box: CGRect,
        diag: CGFloat,
        points: [CGPoint],
        totalLen: CGFloat,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        guard vertices.count == 3 else { return nil }
        guard box.width >= 28, box.height >= 28 else { return nil }

        let area = abs(
            (vertices[1].x - vertices[0].x) * (vertices[2].y - vertices[0].y) -
            (vertices[2].x - vertices[0].x) * (vertices[1].y - vertices[0].y)
        ) * 0.5
        let boxArea = max(1, box.width * box.height)
        guard area / boxArea >= 0.24 else { return nil }

        let e01 = hypot(vertices[1].x - vertices[0].x, vertices[1].y - vertices[0].y)
        let e12 = hypot(vertices[2].x - vertices[1].x, vertices[2].y - vertices[1].y)
        let e20 = hypot(vertices[0].x - vertices[2].x, vertices[0].y - vertices[2].y)
        guard min(e01, min(e12, e20)) >= max(22.0, diag * 0.22) else { return nil }

        let triPerimeter = e01 + e12 + e20
        let lenRatio = totalLen / max(1, triPerimeter)
        guard lenRatio >= 0.78, lenRatio <= 1.32 else { return nil }

        let edgeTol = max(12.0, diag * 0.10)
        let hits = points.filter { pt in
            let d0 = distanceToSegment(pt, a: vertices[0], b: vertices[1])
            let d1 = distanceToSegment(pt, a: vertices[1], b: vertices[2])
            let d2 = distanceToSegment(pt, a: vertices[2], b: vertices[0])
            return min(d0, min(d1, d2)) <= edgeTol
        }.count
        guard Double(hits) / Double(points.count) >= 0.80 else { return nil }

        // Gently level near-horizontal or near-vertical edges (within 6°) for cleaner study triangles.
        var snapped = vertices
        for i in 0..<3 {
            let j = (i + 1) % 3
            let dx = snapped[j].x - snapped[i].x
            let dy = snapped[j].y - snapped[i].y
            let len = hypot(dx, dy)
            guard len > 1 else { continue }
            if abs(dy) <= len * 0.105 {
                let avgY = (snapped[i].y + snapped[j].y) * 0.5
                snapped[i].y = avgY
                snapped[j].y = avgY
            } else if abs(dx) <= len * 0.105 {
                let avgX = (snapped[i].x + snapped[j].x) * 0.5
                snapped[i].x = avgX
                snapped[j].x = avgX
            }
        }

        let cleanStroke = makeStudySharpPolygonStroke(vertices: snapped, closed: true, template: template, width: width)
        return StudyRecognitionResult(kind: .triangle, strokes: [cleanStroke])
    }

    private static func tryFitStudyEllipse(
        points: [CGPoint],
        box: CGRect,
        totalLen: CGFloat,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyRecognitionResult? {
        guard box.width >= 28, box.height >= 28 else { return nil }
        let cx = box.midX
        let cy = box.midY
        var rx = box.width * 0.5
        var ry = box.height * 0.5
        let aspect = max(rx, ry) / max(1, min(rx, ry))
        guard aspect <= 4.5 else { return nil }

        // Ramanujan ellipse perimeter approximation to reject figure-8 / double loops.
        let h = pow(rx - ry, 2) / max(1e-4, pow(rx + ry, 2))
        let approxPerimeter = .pi * (rx + ry) * (1.0 + (3.0 * h) / (10.0 + sqrt(max(0.0, 4.0 - 3.0 * h))))
        let lenRatio = totalLen / max(1, approxPerimeter)
        guard lenRatio >= 0.78, lenRatio <= 1.32 else { return nil }

        var totalErr: CGFloat = 0
        var maxErr: CGFloat = 0
        var angleBuckets = Set<Int>()
        for pt in points {
            let nx = (pt.x - cx) / max(1, rx)
            let ny = (pt.y - cy) / max(1, ry)
            let err = abs(hypot(nx, ny) - 1.0)
            totalErr += err
            if err > maxErr { maxErr = err }
            var theta = atan2(ny, nx)
            if theta < 0 { theta += .pi * 2.0 }
            let bucket = min(15, Int(theta / (.pi * 2.0) * 16.0))
            angleBuckets.insert(bucket)
        }
        guard (totalErr / CGFloat(points.count)) <= 0.16, maxErr <= 0.36 else { return nil }
        // Require >= 75% angular sector coverage around center (12 of 16 sectors) to reject open arcs.
        guard angleBuckets.count >= 12 else { return nil }

        if aspect <= 1.16 {
            let r = (rx + ry) * 0.5
            rx = r
            ry = r
        }

        let segments = 72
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

    private static func turningMetrics(of points: [CGPoint]) -> (totalTurnRad: CGFloat, sharpReversals: Int) {
        // Subsample by minimum chord step so normal micro-jitter does not count as handwriting bends.
        var filtered: [CGPoint] = []
        filtered.reserveCapacity(points.count)
        for pt in points {
            if let last = filtered.last {
                if hypot(pt.x - last.x, pt.y - last.y) >= 4.0 {
                    filtered.append(pt)
                }
            } else {
                filtered.append(pt)
            }
        }
        guard filtered.count >= 3 else { return (0, 0) }

        var totalTurn: CGFloat = 0
        var sharpReversals = 0
        for i in 1..<(filtered.count - 1) {
            let v1x = filtered[i].x - filtered[i - 1].x
            let v1y = filtered[i].y - filtered[i - 1].y
            let v2x = filtered[i + 1].x - filtered[i].x
            let v2y = filtered[i + 1].y - filtered[i].y
            let l1 = hypot(v1x, v1y)
            let l2 = hypot(v2x, v2y)
            guard l1 > 1e-3, l2 > 1e-3 else { continue }
            let cosA = max(-1.0, min(1.0, (v1x * v2x + v1y * v2y) / (l1 * l2)))
            let turn = acos(cosA)
            totalTurn += turn
            if turn >= (.pi * 0.62) { // ~112° sharp bend or reversal
                sharpReversals += 1
            }
        }
        return (totalTurn, sharpReversals)
    }

    private static func mergeNearbyLoopVertices(_ vertices: [CGPoint], threshold: CGFloat) -> [CGPoint] {
        guard vertices.count >= 2 else { return vertices }
        var out: [CGPoint] = []
        out.reserveCapacity(vertices.count)
        for pt in vertices {
            if let prev = out.last, hypot(pt.x - prev.x, pt.y - prev.y) <= threshold {
                continue
            }
            out.append(pt)
        }
        while out.count > 2,
              let first = out.first,
              let last = out.last,
              hypot(first.x - last.x, first.y - last.y) <= threshold {
            out.removeLast()
        }
        return out
    }

    /// Densifies straight polygon edges with tight corner brackets so `StudyInkRenderer`'s
    /// Catmull-Rom ribbon produces crisp, non-rounded geometric vertices.
    static func densifiedSharpPolygonPoints(vertices: [CGPoint], closed: Bool) -> [CGPoint] {
        guard vertices.count >= 2 else { return vertices }
        let ordered = closed ? (vertices + [vertices[0]]) : vertices
        var dense: [CGPoint] = []
        dense.reserveCapacity(ordered.count * 8)

        for i in 0..<(ordered.count - 1) {
            let a = ordered[i]
            let b = ordered[i + 1]
            let segLen = hypot(b.x - a.x, b.y - a.y)
            guard segLen > 0.01 else { continue }

            if dense.isEmpty {
                dense.append(a)
            }

            let bracket = min(1.6, segLen * 0.14)
            let tStart = bracket / segLen
            let tEnd = 1.0 - tStart
            if segLen > 4.0 {
                dense.append(CGPoint(x: a.x + (b.x - a.x) * tStart, y: a.y + (b.y - a.y) * tStart))
            }

            let interiorSteps = max(1, Int(segLen / 14.0))
            if interiorSteps > 1 {
                for s in 1..<interiorSteps {
                    let t = CGFloat(s) / CGFloat(interiorSteps)
                    if t > tStart + 0.02 && t < tEnd - 0.02 {
                        dense.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                    }
                }
            }

            if segLen > 4.0 {
                dense.append(CGPoint(x: a.x + (b.x - a.x) * tEnd, y: a.y + (b.y - a.y) * tEnd))
            }
            dense.append(b)
        }
        return dense
    }

    private static func makeStudySharpPolygonStroke(
        vertices: [CGPoint],
        closed: Bool,
        template: StudyStroke,
        width: CGFloat
    ) -> StudyStroke {
        let dense = densifiedSharpPolygonPoints(vertices: vertices, closed: closed)
        return makeStudyPolylineStroke(points: dense, template: template, width: width)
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
        return makeStudySharpPolygonStroke(vertices: [w1, tip, w2], closed: false, template: template, width: width)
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

// MARK: - Standalone Vector Shape Builder (`图形` Tool)

/// Generates crisp native `StudyStroke` vector geometry for the standalone Shape (`图形`) tool.
/// Output strokes serialize natively in SINK v2, support incremental undo/redo, lasso editing,
/// and export cleanly as pure CoreGraphics vectors via `StudyVectorPDFExporter`.
enum StudyVectorShapeBuilder {
    private static let snapAngles15: [CGFloat] = stride(from: -180.0, through: 180.0, by: 15.0).map { CGFloat($0) }

    static func normalizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    static func snappedEndpoint(from start: CGPoint, to end: CGPoint, thresholdDegrees: CGFloat = 5.0) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let len = hypot(dx, dy)
        guard len > 1.0 else { return end }
        let deg = atan2(dy, dx) * 180.0 / .pi
        if let best = snapAngles15.min(by: { abs($0 - deg) < abs($1 - deg) }),
           abs(best - deg) <= thresholdDegrees {
            let rad = best * .pi / 180.0
            return CGPoint(x: start.x + cos(rad) * len, y: start.y + sin(rad) * len)
        }
        return end
    }

    static func buildStrokes(
        kind: StudyVectorShapeKind,
        from start: CGPoint,
        to end: CGPoint,
        color: StudyColorRGBA,
        width: CGFloat,
        brush: StudyBrushKind = .ballpoint,
        snapAngles: Bool = true,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) -> [StudyStroke] {
        let clampedWidth = Float(max(0.8, min(12.0, width)))
        let effectiveBrush: StudyBrushKind = (brush == .marker) ? .ballpoint : brush

        switch kind {
        case .line:
            let target = snapAngles ? snappedEndpoint(from: start, to: end) : end
            guard hypot(target.x - start.x, target.y - start.y) >= 4.0 else { return [] }
            return [makeLinearStroke(from: start, to: target, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp)]

        case .arrow:
            let target = snapAngles ? snappedEndpoint(from: start, to: end) : end
            let len = hypot(target.x - start.x, target.y - start.y)
            guard len >= 8.0 else { return [] }
            let angle = atan2(target.y - start.y, target.x - start.x)
            let wingLen = min(24.0, max(10.0, len * 0.16))
            let shaft = makeLinearStroke(from: start, to: target, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp)
            let head = makeArrowHeadStroke(tip: target, angle: angle, wingLength: wingLen, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp + 0.001)
            return [shaft, head]

        case .rectangle:
            let rect = normalizedRect(from: start, to: end)
            guard rect.width >= 6.0 || rect.height >= 6.0 else { return [] }
            let safeRect = CGRect(x: rect.minX, y: rect.minY, width: max(6.0, rect.width), height: max(6.0, rect.height))
            let corners = [
                CGPoint(x: safeRect.minX, y: safeRect.minY),
                CGPoint(x: safeRect.maxX, y: safeRect.minY),
                CGPoint(x: safeRect.maxX, y: safeRect.maxY),
                CGPoint(x: safeRect.minX, y: safeRect.maxY)
            ]
            let dense = StudyOSShapeRecognizer.densifiedSharpPolygonPoints(vertices: corners, closed: true)
            return [makeStroke(points: dense, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp)]

        case .roundedRectangle:
            let rect = normalizedRect(from: start, to: end)
            guard rect.width >= 6.0 || rect.height >= 6.0 else { return [] }
            let safeRect = CGRect(x: rect.minX, y: rect.minY, width: max(8.0, rect.width), height: max(8.0, rect.height))
            let pts = roundedRectanglePoints(in: safeRect)
            return [makeStroke(points: pts, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp)]

        case .ellipse:
            let rect = normalizedRect(from: start, to: end)
            guard rect.width >= 6.0 || rect.height >= 6.0 else { return [] }
            let safeRect = CGRect(x: rect.minX, y: rect.minY, width: max(6.0, rect.width), height: max(6.0, rect.height))
            let cx = safeRect.midX
            let cy = safeRect.midY
            let rx = safeRect.width * 0.5
            let ry = safeRect.height * 0.5
            let segments = 72
            var pts: [CGPoint] = []
            pts.reserveCapacity(segments + 1)
            for i in 0...segments {
                let theta = CGFloat(i) / CGFloat(segments) * (.pi * 2.0)
                pts.append(CGPoint(x: cx + cos(theta) * rx, y: cy + sin(theta) * ry))
            }
            return [makeStroke(points: pts, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp)]

        case .triangle:
            let rect = normalizedRect(from: start, to: end)
            guard rect.width >= 6.0 || rect.height >= 6.0 else { return [] }
            let safeRect = CGRect(x: rect.minX, y: rect.minY, width: max(8.0, rect.width), height: max(8.0, rect.height))
            let vertices = [
                CGPoint(x: safeRect.midX, y: safeRect.minY),
                CGPoint(x: safeRect.maxX, y: safeRect.maxY),
                CGPoint(x: safeRect.minX, y: safeRect.maxY)
            ]
            let dense = StudyOSShapeRecognizer.densifiedSharpPolygonPoints(vertices: vertices, closed: true)
            return [makeStroke(points: dense, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp)]

        case .coordinateAxes:
            let rect = normalizedRect(from: start, to: end)
            guard rect.width >= 16.0 || rect.height >= 16.0 else { return [] }
            let safeRect = CGRect(x: rect.minX, y: rect.minY, width: max(24.0, rect.width), height: max(24.0, rect.height))
            let origin = CGPoint(x: safeRect.minX, y: safeRect.maxY)
            let xEnd = CGPoint(x: safeRect.maxX, y: safeRect.maxY)
            let yEnd = CGPoint(x: safeRect.minX, y: safeRect.minY)
            let xWing = min(16.0, max(8.0, safeRect.width * 0.13))
            let yWing = min(16.0, max(8.0, safeRect.height * 0.13))

            let xShaft = makeLinearStroke(from: origin, to: xEnd, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp)
            let xHead = makeArrowHeadStroke(tip: xEnd, angle: 0.0, wingLength: xWing, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp + 0.001)
            let yShaft = makeLinearStroke(from: origin, to: yEnd, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp + 0.002)
            let yHead = makeArrowHeadStroke(tip: yEnd, angle: -.pi * 0.5, wingLength: yWing, brush: effectiveBrush, color: color, width: clampedWidth, timestamp: timestamp + 0.003)
            return [xShaft, xHead, yShaft, yHead]
        }
    }

    private static func roundedRectanglePoints(in rect: CGRect) -> [CGPoint] {
        let r = min(28.0, max(4.0, min(rect.width, rect.height) * 0.18))
        let maxR = min(rect.width, rect.height) * 0.45
        let radius = min(r, maxR)

        let arcCenters: [(center: CGPoint, startAngle: CGFloat, endAngle: CGFloat)] = [
            // Top-right corner
            (CGPoint(x: rect.maxX - radius, y: rect.minY + radius), -.pi * 0.5, 0.0),
            // Bottom-right corner
            (CGPoint(x: rect.maxX - radius, y: rect.maxY - radius), 0.0, .pi * 0.5),
            // Bottom-left corner
            (CGPoint(x: rect.minX + radius, y: rect.maxY - radius), .pi * 0.5, .pi),
            // Top-left corner
            (CGPoint(x: rect.minX + radius, y: rect.minY + radius), .pi, .pi * 1.5)
        ]

        let arcSteps = 8
        var pts: [CGPoint] = []
        pts.reserveCapacity(64)

        func appendStraight(from a: CGPoint, to b: CGPoint) {
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 0.5 else { return }
            let steps = max(2, Int(len / 14.0))
            for i in 1..<steps {
                let t = CGFloat(i) / CGFloat(steps)
                pts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }

        for (idx, arc) in arcCenters.enumerated() {
            let arcStart = CGPoint(
                x: arc.center.x + cos(arc.startAngle) * radius,
                y: arc.center.y + sin(arc.startAngle) * radius
            )
            if let prev = pts.last {
                appendStraight(from: prev, to: arcStart)
            }
            for s in 0...arcSteps {
                let t = CGFloat(s) / CGFloat(arcSteps)
                let a = arc.startAngle + (arc.endAngle - arc.startAngle) * t
                let pt = CGPoint(x: arc.center.x + cos(a) * radius, y: arc.center.y + sin(a) * radius)
                if pts.last.map({ hypot($0.x - pt.x, $0.y - pt.y) > 0.25 }) ?? true {
                    pts.append(pt)
                }
            }
            if idx == arcCenters.count - 1, let first = pts.first, let last = pts.last {
                appendStraight(from: last, to: first)
                pts.append(first)
            }
        }
        return pts
    }

    private static func makeLinearStroke(
        from a: CGPoint,
        to b: CGPoint,
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        width: Float,
        timestamp: TimeInterval
    ) -> StudyStroke {
        let steps = max(8, Int(hypot(b.x - a.x, b.y - a.y) / 14.0))
        var pts: [CGPoint] = []
        pts.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            pts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return makeStroke(points: pts, brush: brush, color: color, width: width, timestamp: timestamp)
    }

    private static func makeArrowHeadStroke(
        tip: CGPoint,
        angle: CGFloat,
        wingLength: CGFloat,
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        width: Float,
        timestamp: TimeInterval
    ) -> StudyStroke {
        let wingAngle: CGFloat = .pi * 0.80
        let w1 = CGPoint(x: tip.x + cos(angle + wingAngle) * wingLength, y: tip.y + sin(angle + wingAngle) * wingLength)
        let w2 = CGPoint(x: tip.x + cos(angle - wingAngle) * wingLength, y: tip.y + sin(angle - wingAngle) * wingLength)
        let dense = StudyOSShapeRecognizer.densifiedSharpPolygonPoints(vertices: [w1, tip, w2], closed: false)
        return makeStroke(points: dense, brush: brush, color: color, width: width, timestamp: timestamp)
    }

    private static func makeStroke(
        points: [CGPoint],
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        width: Float,
        timestamp: TimeInterval
    ) -> StudyStroke {
        var controlPoints: [StudyStrokePoint] = []
        controlPoints.reserveCapacity(points.count)
        for (idx, pt) in points.enumerated() {
            controlPoints.append(
                StudyStrokePoint(
                    x: Float(pt.x),
                    y: Float(pt.y),
                    timestamp: timestamp + TimeInterval(idx) * 0.002,
                    force: 1.0,
                    altitude: Float.pi * 0.5,
                    azimuth: 0.0,
                    width: width
                )
            )
        }
        return StudyStroke(
            id: UUID(),
            brush: brush,
            color: color,
            baseWidth: width,
            points: controlPoints,
            transform: .identity,
            updatedAt: timestamp
        )
    }
}
