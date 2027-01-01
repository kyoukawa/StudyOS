import CoreGraphics
import Foundation
import UIKit

enum StudyBrushKind: String, Codable, CaseIterable, Sendable {
    case ballpoint
    case fountain
    case marker
    case pencil
}

enum StudyEraserMode: String, Codable, CaseIterable, Sendable {
    case partial
    case stroke
}

enum StudyNibFlatness: String, Codable, CaseIterable, Identifiable, Sendable {
    case round = "round"
    case slight = "slight"
    case flat = "flat"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .round: return "圆头"
        case .slight: return "微扁"
        case .flat: return "扁头"
        }
    }

    var aspectModulation: Float {
        switch self {
        case .round: return 0.0
        case .slight: return 0.16
        case .flat: return 0.34
        }
    }
}

struct StudyFountainPenTuning: Codable, Equatable, Hashable, Sendable {
    /// 0.0...1.0 (0% = uniform tip, 50% = balanced taper, 100% = crisp velocity taper)
    var tipSharpness: Double
    /// 0.0...1.0 (0% = constant width, 50% = balanced pressure response, 100% = high dynamic range)
    var pressureSensitivity: Double
    /// Nib profile (`圆头` / `微扁` / `扁头`)
    var nibFlatness: StudyNibFlatness
    /// 0.0...1.0 (0% = raw Pencil input with zero forced smoothing/lag, 100% = strong jitter dampening)
    var stabilization: Double

    static let `default` = StudyFountainPenTuning(
        tipSharpness: 0.50,
        pressureSensitivity: 0.50,
        nibFlatness: .round,
        stabilization: 0.0
    )

    init(
        tipSharpness: Double = 0.50,
        pressureSensitivity: Double = 0.50,
        nibFlatness: StudyNibFlatness = .round,
        stabilization: Double = 0.0
    ) {
        self.tipSharpness = Self.clamp01(tipSharpness)
        self.pressureSensitivity = Self.clamp01(pressureSensitivity)
        self.nibFlatness = nibFlatness
        self.stabilization = Self.clamp01(stabilization)
    }

    static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(1.0, max(0.0, value))
    }
}

struct StudyColorRGBA: Codable, Equatable, Hashable, Sendable {
    var r: Float
    var g: Float
    var b: Float
    var a: Float

    private static let sRGBColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    init(r: Float, g: Float, b: Float, a: Float = 1.0) {
        self.r = Self.clamp01(r)
        self.g = Self.clamp01(g)
        self.b = Self.clamp01(b)
        self.a = Self.clamp01(a)
    }

    init(uiColor: UIColor) {
        // Resolve dynamic colors against a fixed light-paper trait so ink never flips in dark mode.
        let resolved = uiColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        if let converted = resolved.cgColor.converted(
            to: Self.sRGBColorSpace,
            intent: .defaultIntent,
            options: nil
        ), let comps = converted.components {
            if converted.numberOfComponents >= 4 {
                self.init(r: Float(comps[0]), g: Float(comps[1]), b: Float(comps[2]), a: Float(comps[3]))
                return
            } else if converted.numberOfComponents == 2 {
                let gray = Float(comps[0])
                self.init(r: gray, g: gray, b: gray, a: Float(comps[1]))
                return
            }
        }

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        if resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            self.init(r: Float(red), g: Float(green), b: Float(blue), a: Float(alpha))
        } else {
            var white: CGFloat = 0
            if resolved.getWhite(&white, alpha: &alpha) {
                let w = Float(white)
                self.init(r: w, g: w, b: w, a: Float(alpha))
            } else {
                self = .black
            }
        }
    }

    var uiColor: UIColor {
        UIColor(
            red: CGFloat(Self.clamp01(r)),
            green: CGFloat(Self.clamp01(g)),
            blue: CGFloat(Self.clamp01(b)),
            alpha: CGFloat(Self.clamp01(a))
        )
    }

    /// Thread-safe sRGB CGColor suitable for background CATiledLayer rendering.
    var cgColor: CGColor {
        let components: [CGFloat] = [
            CGFloat(Self.clamp01(r)),
            CGFloat(Self.clamp01(g)),
            CGFloat(Self.clamp01(b)),
            CGFloat(Self.clamp01(a))
        ]
        if let color = CGColor(colorSpace: Self.sRGBColorSpace, components: components) {
            return color
        }
        return CGColor(
            srgbRed: components[0],
            green: components[1],
            blue: components[2],
            alpha: components[3]
        )
    }

    static let black = StudyColorRGBA(r: 0.08, g: 0.09, b: 0.11, a: 1.0)
    static let red = StudyColorRGBA(r: 0.78, g: 0.18, b: 0.16, a: 1.0)
    static let blue = StudyColorRGBA(r: 0.14, g: 0.36, b: 0.66, a: 1.0)
    static let yellowMarker = StudyColorRGBA(r: 0.98, g: 0.84, b: 0.20, a: 0.42)

    private static func clamp01(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        let clamped = min(max(value, 0), 1)
        return clamped == 0 ? 0 : clamped
    }
}

enum StudyVectorShapeKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case line = "line"
    case arrow = "arrow"
    case rectangle = "rectangle"
    case roundedRectangle = "roundedRectangle"
    case ellipse = "ellipse"
    case triangle = "triangle"
    case coordinateAxes = "coordinateAxes"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .line: return "直线"
        case .arrow: return "箭头"
        case .rectangle: return "矩形"
        case .roundedRectangle: return "圆角矩形"
        case .ellipse: return "椭圆"
        case .triangle: return "三角形"
        case .coordinateAxes: return "坐标系"
        }
    }

    var systemImage: String {
        switch self {
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .roundedRectangle: return "app"
        case .ellipse: return "circle"
        case .triangle: return "triangle"
        case .coordinateAxes: return "chart.xyaxis.line"
        }
    }

    /// True for endpoint-defined directional shapes (line, arrow); false for bounding-box shapes.
    var isEndpointDefined: Bool {
        self == .line || self == .arrow
    }
}

enum StudyActiveTool: Equatable, Sendable {
    case pen(brush: StudyBrushKind, colorRGBA: StudyColorRGBA, width: CGFloat)
    case shape(kind: StudyVectorShapeKind, colorRGBA: StudyColorRGBA, width: CGFloat)
    case eraser(mode: StudyEraserMode, radius: CGFloat)
    case lasso
}

struct StudyStrokePoint: Codable, Equatable, Sendable {
    var x: Float
    var y: Float
    var timestamp: TimeInterval
    var force: Float
    var altitude: Float
    var azimuth: Float
    var width: Float

    var location: CGPoint {
        CGPoint(x: CGFloat(x), y: CGFloat(y))
    }

    init(
        x: Float,
        y: Float,
        timestamp: TimeInterval,
        force: Float = 1.0,
        altitude: Float = Float.pi * 0.5,
        azimuth: Float = 0.0,
        width: Float = 2.0
    ) {
        self.x = x
        self.y = y
        self.timestamp = timestamp
        self.force = force
        self.altitude = altitude
        self.azimuth = azimuth
        self.width = width
    }
}

struct StudyStroke: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var brush: StudyBrushKind
    var color: StudyColorRGBA
    var baseWidth: Float
    var points: [StudyStrokePoint]
    var transform: CGAffineTransform
    var updatedAt: TimeInterval

    private var _boundingBox: CGRect = .null

    var boundingBox: CGRect { _boundingBox }

    private enum CodingKeys: String, CodingKey {
        case id
        case brush
        case color
        case baseWidth
        case points
        case transform
        case updatedAt
    }

    init(
        id: UUID = UUID(),
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        baseWidth: Float,
        points: [StudyStrokePoint],
        transform: CGAffineTransform = .identity,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.brush = brush
        self.color = color
        self.baseWidth = baseWidth
        self.points = points
        self.transform = transform
        self.updatedAt = updatedAt
        self.recomputeBounds()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.brush = try container.decode(StudyBrushKind.self, forKey: .brush)
        self.color = try container.decode(StudyColorRGBA.self, forKey: .color)
        self.baseWidth = try container.decode(Float.self, forKey: .baseWidth)
        self.points = try container.decode([StudyStrokePoint].self, forKey: .points)

        let m = try container.decode([Double].self, forKey: .transform)
        guard m.count == 6, m.allSatisfy(\.isFinite) else {
            throw DecodingError.dataCorruptedError(
                forKey: .transform,
                in: container,
                debugDescription: "Expected 6 finite CGAffineTransform elements [a, b, c, d, tx, ty]."
            )
        }
        self.transform = CGAffineTransform(
            a: CGFloat(m[0]),
            b: CGFloat(m[1]),
            c: CGFloat(m[2]),
            d: CGFloat(m[3]),
            tx: CGFloat(m[4]),
            ty: CGFloat(m[5])
        )
        self.updatedAt = try container.decode(TimeInterval.self, forKey: .updatedAt)
        self.recomputeBounds()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(brush, forKey: .brush)
        try container.encode(color, forKey: .color)
        try container.encode(baseWidth, forKey: .baseWidth)
        try container.encode(points, forKey: .points)
        let matrix: [Double] = [
            Double(transform.a),
            Double(transform.b),
            Double(transform.c),
            Double(transform.d),
            Double(transform.tx),
            Double(transform.ty)
        ]
        try container.encode(matrix, forKey: .transform)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    static func == (lhs: StudyStroke, rhs: StudyStroke) -> Bool {
        lhs.id == rhs.id &&
            lhs.brush == rhs.brush &&
            lhs.color == rhs.color &&
            lhs.baseWidth == rhs.baseWidth &&
            lhs.points == rhs.points &&
            lhs.transform == rhs.transform &&
            lhs.updatedAt == rhs.updatedAt
    }

    func transformedPoints() -> [CGPoint] {
        points.map { $0.location.applying(transform) }
    }

    func applying(_ delta: CGAffineTransform) -> StudyStroke {
        var copy = self
        copy.transform = copy.transform.concatenating(delta)
        copy.updatedAt = Date().timeIntervalSince1970
        copy.recomputeBounds()
        return copy
    }

    func recolored(_ color: StudyColorRGBA) -> StudyStroke {
        var copy = self
        copy.color = color
        copy.updatedAt = Date().timeIntervalSince1970
        return copy
    }

    mutating func recomputeBounds() {
        guard !points.isEmpty else {
            _boundingBox = .null
            return
        }

        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        var maxWidth = max(baseWidth.isFinite ? baseWidth : 0, 0)
        var foundFinitePoint = false

        for pt in points {
            let transformed = pt.location.applying(transform)
            guard transformed.x.isFinite && transformed.y.isFinite else { continue }
            foundFinitePoint = true
            if transformed.x < minX { minX = transformed.x }
            if transformed.y < minY { minY = transformed.y }
            if transformed.x > maxX { maxX = transformed.x }
            if transformed.y > maxY { maxY = transformed.y }
            if pt.width.isFinite && pt.width > maxWidth {
                maxWidth = pt.width
            }
        }

        guard foundFinitePoint else {
            _boundingBox = .null
            return
        }

        let scaleX = hypot(transform.a, transform.b)
        let scaleY = hypot(transform.c, transform.d)
        let transformScale = max(scaleX.isFinite ? scaleX : 1, scaleY.isFinite ? scaleY : 1, 0.001)
        let pad = max(CGFloat(maxWidth) * transformScale * 0.5 + 1.0, 1.0)
        _boundingBox = CGRect(
            x: minX - pad,
            y: minY - pad,
            width: (maxX - minX) + pad * 2.0,
            height: (maxY - minY) + pad * 2.0
        )
    }

    fileprivate var effectiveTransformScale: CGFloat {
        let scaleX = hypot(transform.a, transform.b)
        let scaleY = hypot(transform.c, transform.d)
        return max(scaleX.isFinite ? scaleX : 1, scaleY.isFinite ? scaleY : 1, 0.001)
    }
}

struct StudySpatialHashGrid: Sendable {
    let cellSize: CGFloat

    private struct CellKey: Hashable, Sendable {
        let x: Int
        let y: Int
    }

    private static let maxCellsPerOperation = 4096
    private static let minSafeCellCoord = Double(Int32.min / 2)
    private static let maxSafeCellCoord = Double(Int32.max / 2)

    private var cells: [CellKey: [Int]] = [:]
    private var overflowIndices: [Int] = []

    init(cellSize: CGFloat = 64.0) {
        self.cellSize = cellSize.isFinite ? max(cellSize, 1.0) : 64.0
    }

    mutating func rebuild(with strokes: [StudyStroke]) {
        cells.removeAll(keepingCapacity: true)
        overflowIndices.removeAll(keepingCapacity: true)
        for (index, stroke) in strokes.enumerated() {
            insert(index: index, bounds: stroke.boundingBox)
        }
    }

    mutating func insert(index: Int, bounds: CGRect) {
        guard let range = cellRange(for: bounds) else { return }
        if isWithinOperationLimit(range) {
            for cy in range.minY...range.maxY {
                for cx in range.minX...range.maxX {
                    cells[CellKey(x: cx, y: cy), default: []].append(index)
                }
            }
        } else {
            overflowIndices.append(index)
        }
    }

    func query(rect: CGRect) -> [Int] {
        guard let range = cellRange(for: rect) else { return [] }
        var unique = Set<Int>()
        if !overflowIndices.isEmpty {
            unique.formUnion(overflowIndices)
        }
        if isWithinOperationLimit(range) {
            for cy in range.minY...range.maxY {
                for cx in range.minX...range.maxX {
                    if let bucket = cells[CellKey(x: cx, y: cy)] {
                        unique.formUnion(bucket)
                    }
                }
            }
        } else {
            for (key, bucket) in cells where key.x >= range.minX && key.x <= range.maxX && key.y >= range.minY && key.y <= range.maxY {
                unique.formUnion(bucket)
            }
        }
        return unique.sorted()
    }

    func query(from a: CGPoint, to b: CGPoint, radius: CGFloat) -> [Int] {
        guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite && radius.isFinite else {
            return []
        }
        let pad = max(radius, 0)
        let minX = min(a.x, b.x) - pad
        let minY = min(a.y, b.y) - pad
        let maxX = max(a.x, b.x) + pad
        let maxY = max(a.y, b.y) + pad
        return query(rect: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }

    private struct CellRange {
        let minX: Int
        let maxX: Int
        let minY: Int
        let maxY: Int
    }

    private func cellRange(for rect: CGRect) -> CellRange? {
        guard !rect.isNull, !rect.isInfinite else { return nil }
        guard rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite else {
            return nil
        }
        let rawMinX = floor(Double(rect.minX / cellSize))
        let rawMaxX = floor(Double(rect.maxX / cellSize))
        let rawMinY = floor(Double(rect.minY / cellSize))
        let rawMaxY = floor(Double(rect.maxY / cellSize))
        let minX = Int(min(max(rawMinX, Self.minSafeCellCoord), Self.maxSafeCellCoord))
        let maxX = Int(min(max(rawMaxX, Self.minSafeCellCoord), Self.maxSafeCellCoord))
        let minY = Int(min(max(rawMinY, Self.minSafeCellCoord), Self.maxSafeCellCoord))
        let maxY = Int(min(max(rawMaxY, Self.minSafeCellCoord), Self.maxSafeCellCoord))
        guard minX <= maxX, minY <= maxY else { return nil }
        return CellRange(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
    }

    private func isWithinOperationLimit(_ range: CellRange) -> Bool {
        let spanX = Int64(range.maxX) - Int64(range.minX) + 1
        let spanY = Int64(range.maxY) - Int64(range.minY) + 1
        guard spanX > 0, spanY > 0 else { return false }
        guard spanX <= Int64(Self.maxCellsPerOperation), spanY <= Int64(Self.maxCellsPerOperation) else {
            return false
        }
        return spanX * spanY <= Int64(Self.maxCellsPerOperation)
    }
}

struct StudyInkDocument: Codable, Equatable, Sendable {
    var schemaVersion: Int = 2
    var strokes: [StudyStroke]
    var deletedStrokeIDs: [UUID: TimeInterval] = [:]

    private var _spatialGrid: StudySpatialHashGrid = StudySpatialHashGrid()

    var isEmpty: Bool { strokes.isEmpty }

    var combinedBounds: CGRect {
        strokes.reduce(CGRect.null) { partial, stroke in
            stroke.boundingBox.isNull ? partial : partial.union(stroke.boundingBox)
        }
    }

    var spatialGrid: StudySpatialHashGrid { _spatialGrid }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case strokes
        case deletedStrokeIDs
    }

    init(
        schemaVersion: Int = 2,
        strokes: [StudyStroke] = [],
        deletedStrokeIDs: [UUID: TimeInterval] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.strokes = strokes
        self.deletedStrokeIDs = deletedStrokeIDs
        self.rebuildIndex()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.strokes = try container.decodeIfPresent([StudyStroke].self, forKey: .strokes) ?? []
        self.deletedStrokeIDs =
            try container.decodeIfPresent([UUID: TimeInterval].self, forKey: .deletedStrokeIDs) ?? [:]
        self.rebuildIndex()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(strokes, forKey: .strokes)
        try container.encode(deletedStrokeIDs, forKey: .deletedStrokeIDs)
    }

    static func == (lhs: StudyInkDocument, rhs: StudyInkDocument) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion &&
            lhs.strokes == rhs.strokes &&
            lhs.deletedStrokeIDs == rhs.deletedStrokeIDs
    }

    mutating func rebuildIndex() {
        for idx in strokes.indices {
            strokes[idx].recomputeBounds()
        }
        _spatialGrid.rebuild(with: strokes)
    }

    mutating func append(_ stroke: StudyStroke) {
        var prepared = stroke
        prepared.recomputeBounds()
        let newIndex = strokes.count
        strokes.append(prepared)
        _spatialGrid.insert(index: newIndex, bounds: prepared.boundingBox)
    }

    mutating func replaceStrokes(at indices: [Int], with newStrokes: [StudyStroke]) -> CGRect? {
        let validSet = Set(indices.filter { $0 >= 0 && $0 < strokes.count })
        guard !validSet.isEmpty || !newStrokes.isEmpty else { return nil }

        let now = Date().timeIntervalSince1970
        var preparedNew: [StudyStroke] = []
        preparedNew.reserveCapacity(newStrokes.count)
        var dirty = CGRect.null
        var retainedIDs = Set<UUID>()
        retainedIDs.reserveCapacity(newStrokes.count)

        for stroke in newStrokes {
            var copy = stroke
            copy.recomputeBounds()
            retainedIDs.insert(copy.id)
            if !copy.boundingBox.isNull {
                dirty = dirty.union(copy.boundingBox)
            }
            preparedNew.append(copy)
        }

        for idx in validSet {
            let old = strokes[idx]
            if !old.boundingBox.isNull {
                dirty = dirty.union(old.boundingBox)
            }
            if !retainedIDs.contains(old.id) {
                deletedStrokeIDs[old.id] = max(deletedStrokeIDs[old.id] ?? -Double.infinity, now)
            }
        }

        let insertAt = validSet.min() ?? strokes.count
        var rebuilt: [StudyStroke] = []
        rebuilt.reserveCapacity(max(0, strokes.count - validSet.count + preparedNew.count))
        for idx in 0..<strokes.count {
            if idx == insertAt {
                rebuilt.append(contentsOf: preparedNew)
            }
            if !validSet.contains(idx) {
                rebuilt.append(strokes[idx])
            }
        }
        if insertAt == strokes.count {
            rebuilt.append(contentsOf: preparedNew)
        }

        strokes = rebuilt
        _spatialGrid.rebuild(with: strokes)
        return dirty.isNull ? nil : dirty
    }

    mutating func removeStrokes(at indices: Set<Int>) -> CGRect? {
        let validSet = Set(indices.filter { $0 >= 0 && $0 < strokes.count })
        guard !validSet.isEmpty else { return nil }

        let now = Date().timeIntervalSince1970
        var dirty = CGRect.null
        var kept: [StudyStroke] = []
        kept.reserveCapacity(strokes.count - validSet.count)

        for idx in 0..<strokes.count {
            if validSet.contains(idx) {
                let removed = strokes[idx]
                if !removed.boundingBox.isNull {
                    dirty = dirty.union(removed.boundingBox)
                }
                deletedStrokeIDs[removed.id] = max(deletedStrokeIDs[removed.id] ?? -Double.infinity, now)
            } else {
                kept.append(strokes[idx])
            }
        }

        strokes = kept
        _spatialGrid.rebuild(with: strokes)
        return dirty.isNull ? nil : dirty
    }

    mutating func updateStrokes(at indices: [Int], transform: CGAffineTransform) -> CGRect? {
        let validIndices = Array(Set(indices.filter { $0 >= 0 && $0 < strokes.count }))
        guard !validIndices.isEmpty else { return nil }

        var dirty = CGRect.null
        for idx in validIndices {
            if !strokes[idx].boundingBox.isNull {
                dirty = dirty.union(strokes[idx].boundingBox)
            }
            strokes[idx] = strokes[idx].applying(transform)
            if !strokes[idx].boundingBox.isNull {
                dirty = dirty.union(strokes[idx].boundingBox)
            }
        }

        _spatialGrid.rebuild(with: strokes)
        return dirty.isNull ? nil : dirty
    }

    mutating func recolorStrokes(at indices: [Int], color: StudyColorRGBA) -> CGRect? {
        let validIndices = Array(Set(indices.filter { $0 >= 0 && $0 < strokes.count }))
        guard !validIndices.isEmpty else { return nil }

        var dirty = CGRect.null
        for idx in validIndices {
            if !strokes[idx].boundingBox.isNull {
                dirty = dirty.union(strokes[idx].boundingBox)
            }
            strokes[idx] = strokes[idx].recolored(color)
        }
        return dirty.isNull ? nil : dirty
    }

    mutating func eraseWholeStrokes(from a: CGPoint, to b: CGPoint, radius: CGFloat) -> CGRect? {
        guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite && radius.isFinite else {
            return nil
        }
        let safeRadius = max(radius, 0.5)
        let candidates = _spatialGrid.query(from: a, to: b, radius: safeRadius)
        guard !candidates.isEmpty else { return nil }

        var toRemove = Set<Int>()
        for idx in candidates where idx >= 0 && idx < strokes.count {
            let stroke = strokes[idx]
            let worldPoints = stroke.transformedPoints()
            guard !worldPoints.isEmpty else { continue }
            let scale = stroke.effectiveTransformScale

            if worldPoints.count == 1 {
                let halfWidth = CGFloat(max(stroke.points[0].width, stroke.baseWidth, 0)) * scale * 0.5
                if Self.distanceFromPoint(worldPoints[0], toSegmentFrom: a, to: b) <= safeRadius + halfWidth {
                    toRemove.insert(idx)
                }
                continue
            }

            for seg in 0..<(worldPoints.count - 1) {
                let segWidth = max(stroke.points[seg].width, stroke.points[seg + 1].width, 0)
                let halfWidth = CGFloat(segWidth) * scale * 0.5
                let dist = Self.segmentToSegmentDistance(
                    worldPoints[seg],
                    worldPoints[seg + 1],
                    a,
                    b
                )
                if dist <= safeRadius + halfWidth {
                    toRemove.insert(idx)
                    break
                }
            }
        }

        return removeStrokes(at: toRemove)
    }

    /// Clips stroke segments against the swept eraser capsule (a -> b, radius) using exact analytical
    /// circle/rectangle-segment intersections, splitting affected strokes into tapered fresh-UUID fragments
    /// while recording the original stroke IDs in `deletedStrokeIDs`.
    mutating func erasePartial(from a: CGPoint, to b: CGPoint, radius: CGFloat) -> CGRect? {
        guard a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite && radius.isFinite else {
            return nil
        }
        let safeRadius = max(radius, 0.5)
        let candidates = _spatialGrid.query(from: a, to: b, radius: safeRadius)
        guard !candidates.isEmpty else { return nil }

        let now = Date().timeIntervalSince1970
        let candidateSet = Set(candidates.filter { $0 >= 0 && $0 < strokes.count })
        guard !candidateSet.isEmpty else { return nil }

        var anyModified = false
        var dirty = CGRect.null
        var rebuilt: [StudyStroke] = []
        rebuilt.reserveCapacity(strokes.count)

        for idx in 0..<strokes.count {
            let stroke = strokes[idx]
            guard candidateSet.contains(idx) else {
                rebuilt.append(stroke)
                continue
            }

            guard let fragments = Self.clipStroke(
                stroke,
                eraserFrom: a,
                to: b,
                radius: safeRadius,
                timestamp: now
            ) else {
                rebuilt.append(stroke)
                continue
            }

            anyModified = true
            if !stroke.boundingBox.isNull {
                dirty = dirty.union(stroke.boundingBox)
            }
            deletedStrokeIDs[stroke.id] = max(deletedStrokeIDs[stroke.id] ?? -Double.infinity, now)
            rebuilt.append(contentsOf: fragments)
        }

        guard anyModified else { return nil }
        strokes = rebuilt
        _spatialGrid.rebuild(with: strokes)
        return dirty.isNull ? nil : dirty
    }

    func strokeIndicesContained(inPolygon polygon: [CGPoint]) -> [Int] {
        guard polygon.count >= 3 else { return [] }
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for vertex in polygon {
            guard vertex.x.isFinite && vertex.y.isFinite else { return [] }
            if vertex.x < minX { minX = vertex.x }
            if vertex.y < minY { minY = vertex.y }
            if vertex.x > maxX { maxX = vertex.x }
            if vertex.y > maxY { maxY = vertex.y }
        }
        let polyBounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let candidates = _spatialGrid.query(rect: polyBounds)
        guard !candidates.isEmpty else { return [] }

        var contained: [Int] = []
        for idx in candidates where idx >= 0 && idx < strokes.count {
            let stroke = strokes[idx]
            guard stroke.boundingBox.intersects(polyBounds) else { continue }
            let worldPoints = stroke.transformedPoints()
            guard !worldPoints.isEmpty else { continue }

            var insideCount = 0
            for pt in worldPoints where Self.isPoint(pt, insidePolygon: polygon) {
                insideCount += 1
            }
            if insideCount * 2 > worldPoints.count {
                contained.append(idx)
            }
        }
        return contained
    }

    func strokeIndices(intersecting rect: CGRect) -> [Int] {
        guard !rect.isNull, !rect.isInfinite else { return [] }
        let candidates = _spatialGrid.query(rect: rect)
        return candidates.filter { idx in
            idx >= 0 && idx < strokes.count && strokes[idx].boundingBox.intersects(rect)
        }
    }

    // MARK: - Geometric Helpers

    private struct FragmentChain {
        var points: [StudyStrokePoint]
        var cutStart: Bool
        var cutEnd: Bool
    }

    /// Returns `nil` if the stroke is untouched, or `0+` fresh-UUID fragments if modified.
    private static func clipStroke(
        _ stroke: StudyStroke,
        eraserFrom a: CGPoint,
        to b: CGPoint,
        radius: CGFloat,
        timestamp: TimeInterval
    ) -> [StudyStroke]? {
        let count = stroke.points.count
        guard count > 0 else { return nil }

        let worldPts = stroke.transformedPoints()
        if count == 1 {
            if distanceFromPoint(worldPts[0], toSegmentFrom: a, to: b) <= radius {
                return []
            }
            return nil
        }

        let paramEpsilon: CGFloat = 1e-5
        let minGrazeSpan: CGFloat = 1e-4
        let minVertexDistance: CGFloat = 0.05
        let minFragmentLength: CGFloat = 0.5

        var chains: [FragmentChain] = []
        var currentPoints: [StudyStrokePoint] = []
        var currentCutStart = false
        var wasModified = false

        func appendDedup(_ pt: StudyStrokePoint, world: CGPoint) {
            if let last = currentPoints.last {
                let lastWorld = last.location.applying(stroke.transform)
                if hypot(world.x - lastWorld.x, world.y - lastWorld.y) < minVertexDistance {
                    return
                }
            }
            currentPoints.append(pt)
        }

        func flushChain(cutEnd: Bool) {
            guard !currentPoints.isEmpty else {
                currentCutStart = false
                return
            }
            chains.append(FragmentChain(points: currentPoints, cutStart: currentCutStart, cutEnd: cutEnd))
            currentPoints.removeAll(keepingCapacity: true)
            currentCutStart = false
        }

        for seg in 0..<(count - 1) {
            let p0 = stroke.points[seg]
            let p1 = stroke.points[seg + 1]
            let w0 = worldPts[seg]
            let w1 = worldPts[seg + 1]

            guard let interval = capsuleSegmentInterval(
                p0: w0,
                p1: w1,
                eraserFrom: a,
                to: b,
                radius: radius
            ), (interval.upper - interval.lower) >= minGrazeSpan || hypot(w1.x - w0.x, w1.y - w0.y) < 1e-3 else {
                if currentPoints.isEmpty {
                    appendDedup(p0, world: w0)
                }
                appendDedup(p1, world: w1)
                continue
            }

            wasModified = true

            if interval.lower > paramEpsilon {
                if currentPoints.isEmpty {
                    appendDedup(p0, world: w0)
                }
                let cutPt = lerpPoint(from: p0, to: p1, t: interval.lower)
                appendDedup(cutPt, world: cutPt.location.applying(stroke.transform))
                flushChain(cutEnd: true)
            } else {
                flushChain(cutEnd: true)
            }

            if interval.upper < 1.0 - paramEpsilon {
                currentCutStart = true
                let resumePt = lerpPoint(from: p0, to: p1, t: interval.upper)
                appendDedup(resumePt, world: resumePt.location.applying(stroke.transform))
                appendDedup(p1, world: w1)
            }
        }
        flushChain(cutEnd: false)

        guard wasModified else { return nil }

        var fragments: [StudyStroke] = []
        fragments.reserveCapacity(chains.count)

        for var chain in chains {
            guard chain.points.count >= 2 else { continue }
            var totalLength: CGFloat = 0
            var prevWorld = chain.points[0].location.applying(stroke.transform)
            for i in 1..<chain.points.count {
                let nextWorld = chain.points[i].location.applying(stroke.transform)
                totalLength += hypot(nextWorld.x - prevWorld.x, nextWorld.y - prevWorld.y)
                prevWorld = nextWorld
            }
            guard totalLength >= minFragmentLength else { continue }

            applyCutTaper(to: &chain.points, cutStart: chain.cutStart, cutEnd: chain.cutEnd)

            let fragment = StudyStroke(
                id: UUID(),
                brush: stroke.brush,
                color: stroke.color,
                baseWidth: stroke.baseWidth,
                points: chain.points,
                transform: stroke.transform,
                updatedAt: timestamp
            )
            fragments.append(fragment)
        }

        return fragments
    }

    private static func applyCutTaper(to points: inout [StudyStrokePoint], cutStart: Bool, cutEnd: Bool) {
        let count = points.count
        guard count >= 2 else { return }
        let minWidth: Float = 0.25

        if count == 2 {
            if cutStart { points[0].width = max(minWidth, points[0].width * 0.65) }
            if cutEnd { points[1].width = max(minWidth, points[1].width * 0.65) }
            return
        }

        if cutStart {
            points[0].width = max(minWidth, points[0].width * 0.48)
            if count >= 4 {
                points[1].width = max(minWidth, points[1].width * 0.74)
            }
            if count >= 6 {
                points[2].width = max(minWidth, points[2].width * 0.90)
            }
        }
        if cutEnd {
            points[count - 1].width = max(minWidth, points[count - 1].width * 0.48)
            if count >= 4 {
                points[count - 2].width = max(minWidth, points[count - 2].width * 0.74)
            }
            if count >= 6 {
                points[count - 3].width = max(minWidth, points[count - 3].width * 0.90)
            }
        }
    }

    private static func lerpPoint(
        from p0: StudyStrokePoint,
        to p1: StudyStrokePoint,
        t: CGFloat
    ) -> StudyStrokePoint {
        let clamped = min(max(t, 0), 1)
        let tf = Float(clamped)
        let td = TimeInterval(clamped)
        return StudyStrokePoint(
            x: p0.x + (p1.x - p0.x) * tf,
            y: p0.y + (p1.y - p0.y) * tf,
            timestamp: p0.timestamp + (p1.timestamp - p0.timestamp) * td,
            force: p0.force + (p1.force - p0.force) * tf,
            altitude: p0.altitude + (p1.altitude - p0.altitude) * tf,
            azimuth: lerpAngle(from: p0.azimuth, to: p1.azimuth, t: tf),
            width: p0.width + (p1.width - p0.width) * tf
        )
    }

    private static func lerpAngle(from a: Float, to b: Float, t: Float) -> Float {
        var delta = (b - a).truncatingRemainder(dividingBy: Float.pi * 2)
        if delta > Float.pi { delta -= Float.pi * 2 }
        if delta < -Float.pi { delta += Float.pi * 2 }
        return a + delta * t
    }

    /// Returns the exact parameter interval `[lower, upper] ⊆ [0, 1]` where segment `p0 -> p1`
    /// lies within `radius` of segment `a -> b`. Convexity of the capsule guarantees a single interval.
    private static func capsuleSegmentInterval(
        p0: CGPoint,
        p1: CGPoint,
        eraserFrom a: CGPoint,
        to b: CGPoint,
        radius: CGFloat
    ) -> (lower: CGFloat, upper: CGFloat)? {
        var result: (lower: CGFloat, upper: CGFloat)?

        func merge(_ interval: (lower: CGFloat, upper: CGFloat)?) {
            guard let interval else { return }
            if let existing = result {
                result = (min(existing.lower, interval.lower), max(existing.upper, interval.upper))
            } else {
                result = interval
            }
        }

        merge(circleSegmentInterval(p0: p0, p1: p1, center: a, radius: radius))

        let abx = b.x - a.x
        let aby = b.y - a.y
        let abLen = hypot(abx, aby)
        guard abLen > 1e-6 else { return result }

        merge(circleSegmentInterval(p0: p0, p1: p1, center: b, radius: radius))

        let ux = abx / abLen
        let uy = aby / abLen
        let nx = -uy
        let ny = ux

        let v0x = p0.x - a.x
        let v0y = p0.y - a.y
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y

        let alphaLen = v0x * ux + v0y * uy
        let betaLen = dx * ux + dy * uy
        if let lenInterval = linearRangeInterval(alpha: alphaLen, beta: betaLen, low: 0, high: abLen) {
            let alphaWid = v0x * nx + v0y * ny
            let betaWid = dx * nx + dy * ny
            if let widInterval = linearRangeInterval(alpha: alphaWid, beta: betaWid, low: -radius, high: radius) {
                let lo = max(lenInterval.lower, widInterval.lower)
                let hi = min(lenInterval.upper, widInterval.upper)
                if lo <= hi {
                    merge((lo, hi))
                }
            }
        }

        return result
    }

    private static func linearRangeInterval(
        alpha: CGFloat,
        beta: CGFloat,
        low: CGFloat,
        high: CGFloat
    ) -> (lower: CGFloat, upper: CGFloat)? {
        if abs(beta) < 1e-12 {
            return (alpha >= low && alpha <= high) ? (0, 1) : nil
        }
        let t1 = (low - alpha) / beta
        let t2 = (high - alpha) / beta
        let lo = max(0, min(t1, t2))
        let hi = min(1, max(t1, t2))
        return lo <= hi ? (lo, hi) : nil
    }

    private static func circleSegmentInterval(
        p0: CGPoint,
        p1: CGPoint,
        center: CGPoint,
        radius: CGFloat
    ) -> (lower: CGFloat, upper: CGFloat)? {
        let vx = p0.x - center.x
        let vy = p0.y - center.y
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y

        let a = dx * dx + dy * dy
        let c = vx * vx + vy * vy - radius * radius
        if a < 1e-12 {
            return c <= 0 ? (0, 1) : nil
        }
        let b = 2.0 * (vx * dx + vy * dy)
        let disc = b * b - 4.0 * a * c
        guard disc >= 0 else { return nil }

        let sqrtDisc = sqrt(disc)
        let t1 = (-b - sqrtDisc) / (2.0 * a)
        let t2 = (-b + sqrtDisc) / (2.0 * a)
        let lo = max(0, t1)
        let hi = min(1, t2)
        return lo <= hi ? (lo, hi) : nil
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        guard lenSq > 1e-12 else {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = min(max(((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq, 0), 1)
        let projX = a.x + t * abx
        let projY = a.y + t * aby
        return hypot(p.x - projX, p.y - projY)
    }

    private static func segmentToSegmentDistance(
        _ p0: CGPoint,
        _ p1: CGPoint,
        _ q0: CGPoint,
        _ q1: CGPoint
    ) -> CGFloat {
        if segmentsIntersect(p0, p1, q0, q1) {
            return 0
        }
        let d1 = distanceFromPoint(p0, toSegmentFrom: q0, to: q1)
        let d2 = distanceFromPoint(p1, toSegmentFrom: q0, to: q1)
        let d3 = distanceFromPoint(q0, toSegmentFrom: p0, to: p1)
        let d4 = distanceFromPoint(q1, toSegmentFrom: p0, to: p1)
        return min(min(d1, d2), min(d3, d4))
    }

    private static func segmentsIntersect(_ p0: CGPoint, _ p1: CGPoint, _ q0: CGPoint, _ q1: CGPoint) -> Bool {
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        func onSegment(_ a: CGPoint, _ b: CGPoint, _ p: CGPoint) -> Bool {
            p.x >= min(a.x, b.x) - 1e-9 && p.x <= max(a.x, b.x) + 1e-9 &&
                p.y >= min(a.y, b.y) - 1e-9 && p.y <= max(a.y, b.y) + 1e-9
        }

        let o1 = cross(p0, p1, q0)
        let o2 = cross(p0, p1, q1)
        let o3 = cross(q0, q1, p0)
        let o4 = cross(q0, q1, p1)

        if (o1 > 0 && o2 < 0 || o1 < 0 && o2 > 0) &&
            (o3 > 0 && o4 < 0 || o3 < 0 && o4 > 0) {
            return true
        }
        if abs(o1) < 1e-9 && onSegment(p0, p1, q0) { return true }
        if abs(o2) < 1e-9 && onSegment(p0, p1, q1) { return true }
        if abs(o3) < 1e-9 && onSegment(q0, q1, p0) { return true }
        if abs(o4) < 1e-9 && onSegment(q0, q1, p1) { return true }
        return false
    }

    private static func isPoint(_ point: CGPoint, insidePolygon polygon: [CGPoint]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i]
            let pj = polygon[j]
            if (pi.y > point.y) != (pj.y > point.y) {
                let intersectX = (pj.x - pi.x) * (point.y - pi.y) / (pj.y - pi.y) + pi.x
                if point.x < intersectX {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }
}

enum StudyInkMerger {
    /// CRDT LWW-element-set merge: merges tombstones by max timestamp, resolves same-UUID strokes
    /// by latest `updatedAt`, and ensures tombstones at `>= updatedAt` never resurrect erased strokes.
    static func merge(local: StudyInkDocument, remote: StudyInkDocument) -> StudyInkDocument {
        let schemaVersion = max(local.schemaVersion, remote.schemaVersion)

        var mergedDeleted = local.deletedStrokeIDs
        for (id, timestamp) in remote.deletedStrokeIDs {
            if let existing = mergedDeleted[id] {
                mergedDeleted[id] = max(existing, timestamp)
            } else {
                mergedDeleted[id] = timestamp
            }
        }

        var strokesByID: [UUID: StudyStroke] = [:]
        strokesByID.reserveCapacity(local.strokes.count + remote.strokes.count)

        for stroke in local.strokes {
            if let existing = strokesByID[stroke.id] {
                if stroke.updatedAt > existing.updatedAt {
                    strokesByID[stroke.id] = stroke
                }
            } else {
                strokesByID[stroke.id] = stroke
            }
        }
        for stroke in remote.strokes {
            if let existing = strokesByID[stroke.id] {
                if stroke.updatedAt > existing.updatedAt {
                    strokesByID[stroke.id] = stroke
                }
            } else {
                strokesByID[stroke.id] = stroke
            }
        }

        var surviving = strokesByID.values.filter { stroke in
            guard let tombstone = mergedDeleted[stroke.id] else { return true }
            return stroke.updatedAt > tombstone
        }
        surviving.sort { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt < rhs.updatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        return StudyInkDocument(
            schemaVersion: schemaVersion,
            strokes: surviving,
            deletedStrokeIDs: mergedDeleted
        )
    }
}
