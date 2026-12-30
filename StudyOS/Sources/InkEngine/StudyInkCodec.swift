import CryptoKit
import Foundation
@preconcurrency import PencilKit

enum StudyInkCodec {
    static let magic: [UInt8] = [0x53, 0x49, 0x4E, 0x4B] // "SINK"
    static let binaryVersion: UInt8 = 2

    private static let headerByteCount = 13
    private static let strokeHeaderByteCount = 97
    private static let pointByteCount = 32
    private static let tombstoneByteCount = 24

    /// Fast compact little-endian binary encoding: "SINK" + UInt8(2) + strokes + tombstones.
    static func encode(_ doc: StudyInkDocument) -> Data {
        let strokeCount = doc.strokes.count
        let tombstoneEntries = doc.deletedStrokeIDs.sorted { $0.key.uuidString < $1.key.uuidString }
        let tombstoneCount = tombstoneEntries.count

        let pointBytes = doc.strokes.reduce(0) { $0 + $1.points.count * pointByteCount }
        let capacity = headerByteCount
            + strokeCount * strokeHeaderByteCount
            + pointBytes
            + tombstoneCount * tombstoneByteCount

        var data = Data()
        data.reserveCapacity(capacity)

        data.append(contentsOf: magic)
        data.append(binaryVersion)
        appendUInt32LE(UInt32(clamping: strokeCount), to: &data)
        appendUInt32LE(UInt32(clamping: tombstoneCount), to: &data)

        for stroke in doc.strokes {
            appendUUID(stroke.id, to: &data)
            data.append(brushCode(for: stroke.brush))
            appendFloat32LE(stroke.color.r, to: &data)
            appendFloat32LE(stroke.color.g, to: &data)
            appendFloat32LE(stroke.color.b, to: &data)
            appendFloat32LE(stroke.color.a, to: &data)
            appendFloat32LE(stroke.baseWidth, to: &data)
            appendFloat64LE(Double(stroke.transform.a), to: &data)
            appendFloat64LE(Double(stroke.transform.b), to: &data)
            appendFloat64LE(Double(stroke.transform.c), to: &data)
            appendFloat64LE(Double(stroke.transform.d), to: &data)
            appendFloat64LE(Double(stroke.transform.tx), to: &data)
            appendFloat64LE(Double(stroke.transform.ty), to: &data)
            appendFloat64LE(stroke.updatedAt, to: &data)
            appendUInt32LE(UInt32(clamping: stroke.points.count), to: &data)

            for pt in stroke.points {
                appendFloat32LE(pt.x, to: &data)
                appendFloat32LE(pt.y, to: &data)
                appendFloat64LE(pt.timestamp, to: &data)
                appendFloat32LE(pt.force, to: &data)
                appendFloat32LE(pt.altitude, to: &data)
                appendFloat32LE(pt.azimuth, to: &data)
                appendFloat32LE(pt.width, to: &data)
            }
        }

        for (id, timestamp) in tombstoneEntries {
            appendUUID(id, to: &data)
            appendFloat64LE(timestamp, to: &data)
        }

        return data
    }

    /// Decodes "SINK" v2 binary; falls back to legacy PKDrawing(data:) conversion; returns nil only if corrupt non-empty data.
    static func decodeStrict(_ data: Data) -> StudyInkDocument? {
        guard !data.isEmpty else {
            return StudyInkDocument()
        }

        let hasMagic = data.starts(with: magic)

        if hasMagic {
            return decodeBinaryV2(data)
        }

        guard let drawing = try? PKDrawing(data: data) else {
            return nil
        }
        return fromPKDrawing(drawing)
    }

    /// Same as decodeStrict but returns empty StudyInkDocument() on empty/unreadable data.
    static func decode(_ data: Data) -> StudyInkDocument {
        decodeStrict(data) ?? StudyInkDocument()
    }

    /// Lossless bridge to legacy PKDrawing for backward-compatible exports/tests.
    static func toPKDrawing(_ doc: StudyInkDocument) -> PKDrawing {
        var pkStrokes: [PKStroke] = []
        pkStrokes.reserveCapacity(doc.strokes.count)

        for stroke in doc.strokes {
            guard !stroke.points.isEmpty else { continue }
            let startTime = stroke.points[0].timestamp
            var controlPoints: [PKStrokePoint] = []
            controlPoints.reserveCapacity(stroke.points.count)

            for pt in stroke.points {
                let width = CGFloat(max(pt.width.isFinite ? pt.width : stroke.baseWidth, 0.5))
                let timeOffset = max(0, pt.timestamp - startTime)
                let force = CGFloat(max(pt.force.isFinite ? pt.force : 1.0, 0.0))
                let azimuth = CGFloat(pt.azimuth.isFinite ? pt.azimuth : 0.0)
                let altitude = CGFloat(pt.altitude.isFinite ? pt.altitude : Float.pi * 0.5)
                controlPoints.append(
                    PKStrokePoint(
                        location: pt.location,
                        timeOffset: timeOffset,
                        size: CGSize(width: width, height: width),
                        opacity: 1.0,
                        force: force,
                        azimuth: azimuth,
                        altitude: altitude
                    )
                )
            }

            let ink = PKInk(pkInkType(for: stroke.brush), color: stroke.color.uiColor)
            let path = PKStrokePath(
                controlPoints: controlPoints,
                creationDate: Date(timeIntervalSince1970: startTime)
            )
            pkStrokes.append(
                PKStroke(ink: ink, path: path, transform: stroke.transform, mask: nil)
            )
        }

        return PKDrawing(strokes: pkStrokes)
    }

    /// Lossless bridge from legacy PKDrawing to StudyInkDocument.
    static func fromPKDrawing(_ drawing: PKDrawing) -> StudyInkDocument {
        var converted: [StudyStroke] = []
        converted.reserveCapacity(drawing.strokes.count)

        for (strokeIndex, pkStroke) in drawing.strokes.enumerated() {
            let path = pkStroke.path
            guard path.count > 0 else { continue }

            let brush = studyBrushKind(for: pkStroke.ink.inkType)
            let baseTime = path.creationDate.timeIntervalSince1970

            var points: [StudyStrokePoint] = []
            points.reserveCapacity(path.count)
            var widthSum: Float = 0
            var opacitySum: CGFloat = 0

            for pkPoint in path {
                let width = Float(max(pkPoint.size.width, pkPoint.size.height, 0.5))
                widthSum += width
                opacitySum += min(max(pkPoint.opacity, 0), 1)
                points.append(
                    StudyStrokePoint(
                        x: Float(pkPoint.location.x),
                        y: Float(pkPoint.location.y),
                        timestamp: baseTime + pkPoint.timeOffset,
                        force: Float(max(pkPoint.force, 0)),
                        altitude: Float(pkPoint.altitude),
                        azimuth: Float(pkPoint.azimuth),
                        width: width
                    )
                )
            }

            let avgWidth = max(widthSum / Float(points.count), 0.5)
            let avgOpacity = Float(min(max(opacitySum / CGFloat(points.count), 0), 1))
            var color = StudyColorRGBA(uiColor: pkStroke.ink.color)
            color.a = min(max(color.a * avgOpacity, 0), 1)

            let updatedAt = max(baseTime, points.last?.timestamp ?? baseTime)
            let deterministicID = deterministicStrokeID(
                strokeIndex: strokeIndex,
                brush: brush,
                color: color,
                baseTime: baseTime,
                transform: pkStroke.transform,
                points: points
            )

            converted.append(
                StudyStroke(
                    id: deterministicID,
                    brush: brush,
                    color: color,
                    baseWidth: avgWidth,
                    points: points,
                    transform: pkStroke.transform,
                    updatedAt: updatedAt
                )
            )
        }

        return StudyInkDocument(schemaVersion: 2, strokes: converted, deletedStrokeIDs: [:])
    }

    // MARK: - Binary Decoder

    private static func decodeBinaryV2(_ data: Data) -> StudyInkDocument? {
        data.withUnsafeBytes { raw -> StudyInkDocument? in
            let total = raw.count
            guard total >= headerByteCount else { return nil }

            var offset = 0
            for i in 0..<magic.count {
                guard raw[offset + i] == magic[i] else { return nil }
            }
            offset += magic.count

            let version = raw[offset]
            offset += 1
            guard version == binaryVersion else { return nil }

            guard let strokeCountU32 = readUInt32LE(raw, offset: &offset, total: total),
                  let tombstoneCountU32 = readUInt32LE(raw, offset: &offset, total: total) else {
                return nil
            }

            let strokeCount = Int(strokeCountU32)
            let tombstoneCount = Int(tombstoneCountU32)

            let remainingAfterHeader = total - offset
            let minBytesForTombstones = UInt64(tombstoneCount) * UInt64(tombstoneByteCount)
            guard minBytesForTombstones <= UInt64(remainingAfterHeader) else { return nil }
            guard UInt64(strokeCount) <= (UInt64(remainingAfterHeader) - minBytesForTombstones) / UInt64(strokeHeaderByteCount) else {
                return nil
            }

            var strokes: [StudyStroke] = []
            strokes.reserveCapacity(strokeCount)

            for _ in 0..<strokeCount {
                guard total - offset >= strokeHeaderByteCount else { return nil }

                guard let id = readUUID(raw, offset: &offset, total: total),
                      let brushByte = readUInt8(raw, offset: &offset, total: total),
                      let brush = studyBrush(for: brushByte),
                      let r = readFloat32LE(raw, offset: &offset, total: total),
                      let g = readFloat32LE(raw, offset: &offset, total: total),
                      let b = readFloat32LE(raw, offset: &offset, total: total),
                      let a = readFloat32LE(raw, offset: &offset, total: total),
                      let baseWidth = readFloat32LE(raw, offset: &offset, total: total),
                      let ta = readFloat64LE(raw, offset: &offset, total: total),
                      let tb = readFloat64LE(raw, offset: &offset, total: total),
                      let tc = readFloat64LE(raw, offset: &offset, total: total),
                      let td = readFloat64LE(raw, offset: &offset, total: total),
                      let tx = readFloat64LE(raw, offset: &offset, total: total),
                      let ty = readFloat64LE(raw, offset: &offset, total: total),
                      let updatedAt = readFloat64LE(raw, offset: &offset, total: total),
                      let pointCountU32 = readUInt32LE(raw, offset: &offset, total: total) else {
                    return nil
                }

                guard r.isFinite, g.isFinite, b.isFinite, a.isFinite,
                      baseWidth.isFinite, baseWidth >= 0,
                      ta.isFinite, tb.isFinite, tc.isFinite, td.isFinite, tx.isFinite, ty.isFinite,
                      updatedAt.isFinite else {
                    return nil
                }

                let pointCount = Int(pointCountU32)
                guard UInt64(pointCount) <= UInt64(total - offset) / UInt64(pointByteCount) else {
                    return nil
                }

                var points: [StudyStrokePoint] = []
                points.reserveCapacity(pointCount)

                for _ in 0..<pointCount {
                    guard let x = readFloat32LE(raw, offset: &offset, total: total),
                          let y = readFloat32LE(raw, offset: &offset, total: total),
                          let timestamp = readFloat64LE(raw, offset: &offset, total: total),
                          let force = readFloat32LE(raw, offset: &offset, total: total),
                          let altitude = readFloat32LE(raw, offset: &offset, total: total),
                          let azimuth = readFloat32LE(raw, offset: &offset, total: total),
                          let width = readFloat32LE(raw, offset: &offset, total: total) else {
                        return nil
                    }
                    guard x.isFinite, y.isFinite, timestamp.isFinite,
                          force.isFinite, altitude.isFinite, azimuth.isFinite,
                          width.isFinite, width >= 0 else {
                        return nil
                    }
                    points.append(
                        StudyStrokePoint(
                            x: x,
                            y: y,
                            timestamp: timestamp,
                            force: force,
                            altitude: altitude,
                            azimuth: azimuth,
                            width: width
                        )
                    )
                }

                let transform = CGAffineTransform(
                    a: CGFloat(ta),
                    b: CGFloat(tb),
                    c: CGFloat(tc),
                    d: CGFloat(td),
                    tx: CGFloat(tx),
                    ty: CGFloat(ty)
                )
                strokes.append(
                    StudyStroke(
                        id: id,
                        brush: brush,
                        color: StudyColorRGBA(r: r, g: g, b: b, a: a),
                        baseWidth: baseWidth,
                        points: points,
                        transform: transform,
                        updatedAt: updatedAt
                    )
                )
            }

            guard UInt64(tombstoneCount) <= UInt64(total - offset) / UInt64(tombstoneByteCount) else {
                return nil
            }

            var deleted: [UUID: TimeInterval] = [:]
            deleted.reserveCapacity(tombstoneCount)

            for _ in 0..<tombstoneCount {
                guard let id = readUUID(raw, offset: &offset, total: total),
                      let timestamp = readFloat64LE(raw, offset: &offset, total: total),
                      timestamp.isFinite else {
                    return nil
                }
                if let existing = deleted[id] {
                    deleted[id] = max(existing, timestamp)
                } else {
                    deleted[id] = timestamp
                }
            }

            guard offset == total else { return nil }
            return StudyInkDocument(schemaVersion: 2, strokes: strokes, deletedStrokeIDs: deleted)
        }
    }

    // MARK: - Brush Mappings

    private static func brushCode(for brush: StudyBrushKind) -> UInt8 {
        switch brush {
        case .ballpoint: return 0
        case .fountain: return 1
        case .marker: return 2
        case .pencil: return 3
        }
    }

    private static func studyBrush(for code: UInt8) -> StudyBrushKind? {
        switch code {
        case 0: return .ballpoint
        case 1: return .fountain
        case 2: return .marker
        case 3: return .pencil
        default: return nil
        }
    }

    private static func pkInkType(for brush: StudyBrushKind) -> PKInk.InkType {
        switch brush {
        case .ballpoint: return .pen
        case .fountain: return .fountainPen
        case .marker: return .marker
        case .pencil: return .pencil
        }
    }

    private static func studyBrushKind(for inkType: PKInk.InkType) -> StudyBrushKind {
        switch inkType {
        case .marker:
            return .marker
        case .pencil, .crayon:
            return .pencil
        case .fountainPen:
            return .fountain
        default:
            return .ballpoint
        }
    }

    // MARK: - Deterministic Legacy Stroke ID

    private static func deterministicStrokeID(
        strokeIndex: Int,
        brush: StudyBrushKind,
        color: StudyColorRGBA,
        baseTime: TimeInterval,
        transform: CGAffineTransform,
        points: [StudyStrokePoint]
    ) -> UUID {
        var hasher = SHA256()
        var indexLE = UInt64(strokeIndex).littleEndian
        withUnsafeBytes(of: &indexLE) { hasher.update(bufferPointer: $0) }
        hasher.update(data: [brushCode(for: brush)])

        for f in [color.r, color.g, color.b, color.a] {
            var bits = f.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
        }
        for d in [
            baseTime,
            Double(transform.a), Double(transform.b), Double(transform.c),
            Double(transform.d), Double(transform.tx), Double(transform.ty)
        ] {
            var bits = d.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
        }

        var countLE = UInt32(clamping: points.count).littleEndian
        withUnsafeBytes(of: &countLE) { hasher.update(bufferPointer: $0) }
        if let first = points.first {
            for f in [first.x, first.y, first.width] {
                var bits = f.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
            }
        }
        if let last = points.last {
            for f in [last.x, last.y, last.width] {
                var bits = f.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
            }
        }

        let digest = Array(hasher.finalize())
        let uuidBytes: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5],
            (digest[6] & 0x0F) | 0x50, digest[7],
            (digest[8] & 0x3F) | 0x80, digest[9],
            digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
        )
        return UUID(uuid: uuidBytes)
    }

    // MARK: - Alignment-Safe Little-Endian Writers

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    private static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
        data.append(UInt8(truncatingIfNeeded: value >> 32))
        data.append(UInt8(truncatingIfNeeded: value >> 40))
        data.append(UInt8(truncatingIfNeeded: value >> 48))
        data.append(UInt8(truncatingIfNeeded: value >> 56))
    }

    private static func appendFloat32LE(_ value: Float, to data: inout Data) {
        appendUInt32LE(value.bitPattern, to: &data)
    }

    private static func appendFloat64LE(_ value: Double, to data: inout Data) {
        appendUInt64LE(value.bitPattern, to: &data)
    }

    private static func appendUUID(_ id: UUID, to data: inout Data) {
        let u = id.uuid
        data.append(contentsOf: [
            u.0, u.1, u.2, u.3,
            u.4, u.5, u.6, u.7,
            u.8, u.9, u.10, u.11,
            u.12, u.13, u.14, u.15
        ])
    }

    // MARK: - Alignment-Safe Little-Endian Readers

    private static func readUInt8(_ raw: UnsafeRawBufferPointer, offset: inout Int, total: Int) -> UInt8? {
        guard total - offset >= 1 else { return nil }
        let value = raw[offset]
        offset += 1
        return value
    }

    private static func readUInt32LE(_ raw: UnsafeRawBufferPointer, offset: inout Int, total: Int) -> UInt32? {
        guard total - offset >= 4 else { return nil }
        let b0 = UInt32(raw[offset])
        let b1 = UInt32(raw[offset + 1]) << 8
        let b2 = UInt32(raw[offset + 2]) << 16
        let b3 = UInt32(raw[offset + 3]) << 24
        offset += 4
        return b0 | b1 | b2 | b3
    }

    private static func readUInt64LE(_ raw: UnsafeRawBufferPointer, offset: inout Int, total: Int) -> UInt64? {
        guard total - offset >= 8 else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(raw[offset + i]) << UInt64(i * 8)
        }
        offset += 8
        return value
    }

    private static func readFloat32LE(_ raw: UnsafeRawBufferPointer, offset: inout Int, total: Int) -> Float? {
        guard let bits = readUInt32LE(raw, offset: &offset, total: total) else { return nil }
        return Float(bitPattern: bits)
    }

    private static func readFloat64LE(_ raw: UnsafeRawBufferPointer, offset: inout Int, total: Int) -> Double? {
        guard let bits = readUInt64LE(raw, offset: &offset, total: total) else { return nil }
        return Double(bitPattern: bits)
    }

    private static func readUUID(_ raw: UnsafeRawBufferPointer, offset: inout Int, total: Int) -> UUID? {
        guard total - offset >= 16 else { return nil }
        let bytes: uuid_t = (
            raw[offset], raw[offset + 1], raw[offset + 2], raw[offset + 3],
            raw[offset + 4], raw[offset + 5], raw[offset + 6], raw[offset + 7],
            raw[offset + 8], raw[offset + 9], raw[offset + 10], raw[offset + 11],
            raw[offset + 12], raw[offset + 13], raw[offset + 14], raw[offset + 15]
        )
        offset += 16
        return UUID(uuid: bytes)
    }
}
