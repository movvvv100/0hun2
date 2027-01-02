import Foundation

/// Actual route coordinates are projected to a local plane. The rehearsal scenery is schematic.
struct RehearsalPoint: Equatable {
    let x, z: Double
    func distance(to other: Self) -> Double { hypot(other.x - x, other.z - z) }
    func interpolated(to other: Self, at t: Double) -> Self {
        .init(x: x + (other.x - x) * t, z: z + (other.z - z) * t)
    }
}

struct RehearsalPath {
    let points: [RehearsalPoint]
    let cumulative: [Double]
    let displayPoints: [RehearsalPoint]
    var length: Double { cumulative.last ?? 0 }

    init?(_ source: [RehearsalPoint]) {
        var clean: [RehearsalPoint] = []
        var distances: [Double] = []
        for point in source {
            guard point.x.isFinite, point.z.isFinite else { return nil }
            let distance = clean.last.map { $0.distance(to: point) } ?? 0
            if !clean.isEmpty && distance < 0.001 { continue }
            guard distance.isFinite else { return nil }
            clean.append(point)
            distances.append((distances.last ?? 0) + distance)
        }
        guard clean.count >= 2, let total = distances.last, total.isFinite, total > 0 else { return nil }
        points = clean
        cumulative = distances
        displayPoints = Self.overviewPoints(clean)
    }

    func location(at fraction: Double) -> RehearsalPoint {
        let target = length * (fraction.isFinite ? min(1, max(0, fraction)) : 0)
        if target <= 0 { return points[0] }
        var low = 1, high = cumulative.count - 1
        while low < high {
            let middle = (low + high) / 2
            if cumulative[middle] < target { low = middle + 1 } else { high = middle }
        }
        let end = low
        let start = end - 1
        return points[start].interpolated(to: points[end], at: (target - cumulative[start]) / (cumulative[end] - cumulative[start]))
    }

    /// Look in the actual local direction; at the end use the preceding points instead.
    func facing(at fraction: Double) -> (from: RehearsalPoint, to: RehearsalPoint) {
        let value = fraction.isFinite ? min(1, max(0, fraction)) : 0
        let step = min(0.25, 5 / length)
        let at = location(at: value)
        let forward = location(at: min(1, value + step))
        if at.distance(to: forward) > 0.001 { return (at, forward) }
        let previous = location(at: max(0, value - step))
        if previous.distance(to: at) > 0.001 { return (previous, at) }
        // A short U-turn may put the samples on the same point. Use the next distinct vertex.
        if let next = cumulative.firstIndex(where: { $0 > length * value }),
           at.distance(to: points[next]) > 0.001 { return (at, points[next]) }
        return (points[points.count - 2], points[points.count - 1])
    }

    enum MarkerKind: String {
        case start, left, right, turnaround, passing, end
        var title: String {
            switch self {
            case .start: return "출발"
            case .left: return "왼쪽 굽이"
            case .right: return "오른쪽 굽이"
            case .turnaround: return "큰 방향 전환"
            case .passing: return "진행 지점"
            case .end: return "도착"
            }
        }
        var symbol: String {
            switch self {
            case .start: return "location.fill"
            case .left: return "arrow.turn.up.left"
            case .right: return "arrow.turn.up.right"
            case .turnaround: return "arrow.uturn.down"
            case .passing: return "location.circle"
            case .end: return "flag.checkered"
            }
        }
    }

    struct Marker: Identifiable, Equatable {
        let meters: Double
        let fraction: Double
        let kind: MarkerKind
        var id: Double { meters }
    }

    /// Geometric bends, not MapKit turn-by-turn instructions or verified physical objects.
    /// Smooth over short GPS vertices, cluster neighboring turns, and retain a bounded set.
    func markers() -> [Marker] {
        var bends: [(meters: Double, angle: Double)] = []
        let sample = 7.0
        if length > 2 * sample {
            for i in points.indices.dropFirst().dropLast() {
                let d = cumulative[i]
                guard d >= sample, length - d >= sample else { continue }
                let a = location(at: (d - sample) / length)
                let b = points[i]
                let c = location(at: (d + sample) / length)
                let ux = b.x - a.x, uz = b.z - a.z
                let vx = c.x - b.x, vz = c.z - b.z
                guard hypot(ux, uz) > 1, hypot(vx, vz) > 1 else { continue }
                // In the projected east/south plane, a positive angle is a right turn.
                let angle = atan2(ux * vz - uz * vx, ux * vx + uz * vz) * 180 / .pi
                if abs(angle) >= 38 { bends.append((d, angle)) }
            }
        }
        bends.sort {
            if abs($0.angle) == abs($1.angle) { return $0.meters < $1.meters }
            return abs($0.angle) > abs($1.angle)
        }
        var marks: [Marker] = []
        for bend in bends where marks.count < 12 {
            guard !marks.contains(where: { abs($0.meters - bend.meters) < 16 }) else { continue }
            marks.append(Marker(meters: bend.meters, fraction: bend.meters / length,
                                kind: abs(bend.angle) >= 145 ? .turnaround : bend.angle > 0 ? .right : .left))
        }
        // Add a few distance checkpoints to otherwise featureless sections.
        if length >= 50 {
            for fraction in [0.25, 0.5, 0.75] where marks.count < 15 {
                let meters = fraction * length
                if !marks.contains(where: { abs($0.meters - meters) < 16 }) {
                    marks.append(Marker(meters: meters, fraction: fraction, kind: .passing))
                }
            }
        }
        marks.append(Marker(meters: 0, fraction: 0, kind: .start))
        marks.append(Marker(meters: length, fraction: 1, kind: .end))
        return marks.sorted { $0.meters < $1.meters }
    }

    func nextMarker(at progress: Double, in marks: [Marker]) -> Marker? {
        guard progress.isFinite, progress < 1 else { return nil }
        return marks.first { $0.meters > max(0, progress) * length + 0.001 } ?? marks.last
    }

    func previousMarker(at progress: Double, in marks: [Marker]) -> Marker? {
        guard progress.isFinite, progress > 0 else { return nil }
        return marks.last { $0.meters < min(1, progress) * length - 0.001 } ?? marks.first
    }

    /// Remove only redundant collinear vertices from the overview; never cut a corner to meet a visual cap.
    private static func overviewPoints(_ points: [RehearsalPoint]) -> [RehearsalPoint] {
        guard points.count > 320 else { return points }
        var result: [RehearsalPoint] = [points[0]]
        for i in 1..<(points.count - 1) {
            let a = result.last!, b = points[i], c = points[i + 1]
            let ab = a.distance(to: b), bc = b.distance(to: c)
            if abs(ab + bc - a.distance(to: c)) > 1e-8 { result.append(b) }
        }
        result.append(points[points.count - 1])
        return result
    }

    /// Full traversed geometry, including bends, without resampling or cutting corners.
    func prefixPoints(at progress: Double) -> [RehearsalPoint] {
        let f = progress.isFinite ? min(1, max(0, progress)) : 0
        if f == 0 { return [points[0]] }
        if f == 1 { return points }
        let target = length * f
        var low = 1, high = cumulative.count - 1
        while low < high {
            let middle = (low + high) / 2
            if cumulative[middle] < target { low = middle + 1 } else { high = middle }
        }
        return Array(points.prefix(low)) + [location(at: f)]
    }

    /// Longer lookahead softens the camera heading, but never changes the avatar position.
    func comfortFacing(at fraction: Double) -> (from: RehearsalPoint, to: RehearsalPoint) {
        let f = fraction.isFinite ? min(1, max(0, fraction)) : 0
        let step = min(0.2, 8 / length)
        let a = location(at: max(0, f - step)), b = location(at: min(1, f + step))
        return a.distance(to: b) > 0.001 ? (a, b) : facing(at: f)
    }
}

/// Data provenance stays with each record. A location is a reference, never a verified entrance.
struct RehearsalLandmarkRecord: Equatable {
    enum Source: String { case shops, osm
        var label: String {
            switch self {
            case .shops: return "소상공인시장진흥공단 · 2026.09"
            case .osm: return "© OpenStreetMap 기여자 · 2026.12.28"
            }
        }
    }
    let name, category: String
    let lat, lon: Double
    let address: String?
    let source: Source

    var groupKey: String {
        "\(Int((lat * 100_000).rounded())):\(Int((lon * 100_000).rounded()))"
    }
    var inPilot: Bool {
        hypot((lat - 37.5299) * 111_000, (lon - 126.9648) * 111_000 * cos(37.5299 * .pi / 180)) <= 1500
    }
}

enum RehearsalLandmarkCatalog {
    static func shops(_ data: Data) -> [RehearsalLandmarkRecord] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["shops"] as? [[Any]] else { return [] }
        let categories = ["restaurant": "식당", "cafe": "카페", "bakery": "빵·디저트", "study": "스터디카페"]
        return rows.compactMap { row in
            guard row.count == 5, let name = row[0] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let kind = row[1] as? String, let category = categories[kind],
                  let lat = row[2] as? Double, let lon = row[3] as? Double,
                  lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180,
                  let address = row[4] as? String else { return nil }
            let record = RehearsalLandmarkRecord(name: name, category: category, lat: lat, lon: lon,
                                                address: address, source: .shops)
            return record.inPilot ? record : nil
        }
    }
    static func osm(_ data: Data) -> [RehearsalLandmarkRecord] {
        struct Root: Decodable {
            struct Row: Decodable { let id, name, kind, category: String; let lat, lon: Double }
            let records: [Row]
        }
        guard let root = try? JSONDecoder().decode(Root.self, from: data) else { return [] }
        return root.records.compactMap { row in
            guard ["culture", "park", "library", "market", "book"].contains(row.kind),
                  !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  row.lat.isFinite, row.lon.isFinite, abs(row.lat) <= 90, abs(row.lon) <= 180 else { return nil }
            let record = RehearsalLandmarkRecord(name: row.name, category: row.category,
                                                lat: row.lat, lon: row.lon, address: nil, source: .osm)
            return record.inPilot ? record : nil
        }
    }
}

struct RehearsalLandmark: Identifiable {
    let id: String
    let records: [RehearsalLandmarkRecord]
    let point: RehearsalPoint
    let along, offset: Double
    var name: String { records.first?.name ?? "" }
    var civic: Bool { records.first?.source == .osm }

    /// Orthogonal projection onto the actual polyline, not nearest vertex.
    static func nearest(_ point: RehearsalPoint, on path: RehearsalPath) -> (along: Double, offset: Double)? {
        guard point.x.isFinite, point.z.isFinite else { return nil }
        var best = Double.infinity, along = 0.0
        for i in 1..<path.points.count {
            let a = path.points[i - 1], b = path.points[i]
            let dx = b.x - a.x, dz = b.z - a.z
            let length = path.cumulative[i] - path.cumulative[i - 1]
            guard length > 0 else { continue }
            let t = min(1, max(0, ((point.x - a.x) * dx + (point.z - a.z) * dz) / (length * length)))
            let distance = point.distance(to: a.interpolated(to: b, at: t))
            if distance < best {
                best = distance
                along = path.cumulative[i - 1] + t * length
            }
        }
        return best.isFinite ? (along, best) : nil
    }

    /// Only display coordinates near this leg; group coincident entries, then thin crowded signs.
    static func select(_ projected: [(record: RehearsalLandmarkRecord, point: RehearsalPoint)],
                       on path: RehearsalPath, corridor: Double = 30, limit: Int = 12) -> [Self] {
        guard corridor.isFinite, corridor > 0, limit > 0 else { return [] }
        let minX = (path.points.map(\.x).min() ?? 0) - corridor
        let maxX = (path.points.map(\.x).max() ?? 0) + corridor
        let minZ = (path.points.map(\.z).min() ?? 0) - corridor
        let maxZ = (path.points.map(\.z).max() ?? 0) + corridor
        let near = projected.filter { $0.point.x >= minX && $0.point.x <= maxX && $0.point.z >= minZ && $0.point.z <= maxZ }
        var groups: [Self] = []
        for (key, items) in Dictionary(grouping: near, by: { $0.record.groupKey }) {
            let ordered = items.sorted {
                if $0.record.source != $1.record.source { return $0.record.source == .osm }
                if $0.record.name != $1.record.name { return $0.record.name < $1.record.name }
                return $0.record.category < $1.record.category
            }
            guard let lead = ordered.first, let projection = nearest(lead.point, on: path), projection.offset <= corridor else { continue }
            var seen = Set<String>()
            let records = ordered.map(\.record).filter {
                seen.insert($0.source.rawValue + ":" + $0.name + ":" + ($0.address ?? "")).inserted
            }
            groups.append(Self(id: key, records: records, point: lead.point,
                               along: projection.along, offset: projection.offset))
        }
        groups.sort {
            if $0.civic != $1.civic { return $0.civic }
            if $0.offset != $1.offset { return $0.offset < $1.offset }
            return $0.id < $1.id
        }
        var chosen: [Self] = []
        for group in groups where chosen.count < limit {
            if !chosen.contains(where: { abs($0.along - group.along) < 18 || $0.point.distance(to: group.point) < 8 }) {
                chosen.append(group)
            }
        }
        return chosen.sorted { $0.along < $1.along }
    }
}

/// Camera rotation is relative to the route tangent, not a compass or a live device heading.
struct RehearsalLook: Equatable {
    var yaw = 0.0
    var pitch = 0.0

    func adjusted(horizontal: Double, vertical: Double = 0) -> Self {
        let angle = yaw + (horizontal.isFinite ? horizontal : 0)
        let wrapped = ((angle + 180).truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360) - 180
        let elevation = pitch + (vertical.isFinite ? vertical : 0)
        return Self(yaw: wrapped.isFinite ? wrapped : 0, pitch: min(25, max(-25, elevation.isFinite ? elevation : 0)))
    }

    func direction(for forward: RehearsalPoint) -> RehearsalPoint {
        let angle = yaw * .pi / 180
        return .init(x: forward.x * cos(angle) - forward.z * sin(angle),
                     z: forward.x * sin(angle) + forward.z * cos(angle))
    }

    var slope: Double { tan(pitch * .pi / 180) }
}

extension RehearsalPath {
    func stepped(from progress: Double, meters: Double) -> Double {
        let prior = progress.isFinite ? min(1, max(0, progress)) : 0
        guard meters.isFinite else { return prior }
        return min(1, max(0, prior + meters / length))
    }
}

/// Rendering speed only, not the user's walking speed or the route ETA.
enum RehearsalPlaybackRate: String, CaseIterable {
    case relaxed = "여유"
    case standard = "기본"
    case fast = "빠르게"

    private var metersPerSecond: Double {
        switch self {
        case .relaxed: return 5
        case .standard: return 10
        case .fast: return 20
        }
    }
    func speed(for length: Double) -> Double {
        guard length.isFinite, length > 0 else { return 0 }
        return min(metersPerSecond, length / 6) // even a short path should be reviewable
    }
    func advanced(progress: Double, length: Double, elapsed: Double) -> Double {
        let prior = progress.isFinite ? min(1, max(0, progress)) : 0
        guard length.isFinite, length > 0, elapsed.isFinite, elapsed > 0 else { return prior }
        // Do not teleport after an app suspension or a stalled render frame.
        return min(1, prior + speed(for: length) * min(0.12, elapsed) / length)
    }
}

/// Shortest angular path and bounded turn rate while playing. Manual controls respond immediately.
struct RehearsalHeadingFollower {
    private(set) var value: Double?
    mutating func update(target: Double, elapsed: Double, continuous: Bool) -> Double {
        guard target.isFinite else { return value ?? 0 }
        guard let previous = value, continuous, elapsed.isFinite, elapsed > 0 else {
            value = target; return target
        }
        let dt = min(0.12, elapsed)
        let difference = atan2(sin(target - previous), cos(target - previous))
        let eased = difference * (1 - exp(-dt / 0.16))
        let step = max(-3.5 * dt, min(3.5 * dt, eased))
        let next = atan2(sin(previous + step), cos(previous + step))
        value = next
        return next
    }
}

/// Keep a still-clear building hidden briefly to avoid flashing at the edge of a viewing ray.
struct RehearsalOcclusionHold {
    private(set) var hidden = false
    private var clearTime = 0.0
    mutating func update(blocked: Bool, elapsed: Double, continuous: Bool) -> Bool {
        if blocked { hidden = true; clearTime = 0 }
        else if !continuous { hidden = false; clearTime = 0 }
        else if hidden {
            clearTime += elapsed.isFinite ? max(0, min(0.12, elapsed)) : 0
            if clearTime >= 0.24 { hidden = false; clearTime = 0 }
        }
        return hidden
    }
}

struct RehearsalBounds {
    let minX, maxX, minZ, maxZ: Double
    init(_ points: [RehearsalPoint]) {
        minX = points.map(\.x).min() ?? 0; maxX = points.map(\.x).max() ?? 0
        minZ = points.map(\.z).min() ?? 0; maxZ = points.map(\.z).max() ?? 0
    }
    func overlaps(_ a: RehearsalPoint, _ b: RehearsalPoint) -> Bool {
        min(a.x, b.x) <= maxX && max(a.x, b.x) >= minX &&
        min(a.z, b.z) <= maxZ && max(a.z, b.z) >= minZ
    }
}

/// Decorative model blocks only. Their positions are not real buildings, addresses or obstacles.
struct RehearsalBackdrop {
    struct Block {
        let center: RehearsalPoint
        let width, depth, height, rotation: Double
        let palette: Int
        var radius: Double { hypot(width / 2, depth / 2) }
    }

    static func blocks(on path: RehearsalPath, references: [RehearsalPoint], limit: Int = 36) -> [Block] {
        guard limit > 0, path.length >= 12 else { return [] }
        let count = min(24, max(1, Int(min(432, path.length) / 18)))
        var result: [Block] = []
        for i in 0..<count where result.count < limit {
            let f = (Double(i) + 0.5) / Double(count)
            let point = path.location(at: f)
            let facing = path.facing(at: f)
            let dx = facing.to.x - facing.from.x, dz = facing.to.z - facing.from.z
            let length = hypot(dx, dz)
            guard length > 0.001 else { continue }
            let x = dx / length, z = dz / length
            for side in [-1.0, 1.0] where result.count < limit {
                let variation = (i * 7 + (side > 0 ? 3 : 0)) % 5
                let offset = 8 + Double(variation % 3) * 1.4
                let center = RehearsalPoint(x: point.x - side * z * offset, z: point.z + side * x * offset)
                let block = Block(center: center, width: 3.6 + Double(variation % 2),
                                  depth: 5.2, height: 3.8 + Double(variation) * 0.85,
                                  rotation: atan2(x, z), palette: variation)
                // Use the entire path, including hairpins, and leave real reference markers unobscured.
                guard let near = RehearsalLandmark.nearest(center, on: path),
                      near.offset >= block.radius + 3.4,
                      !references.contains(where: { $0.distance(to: center) < block.radius + 3 }),
                      !result.contains(where: { $0.center.distance(to: center) < $0.radius + block.radius + 1.5 }) else { continue }
                result.append(block)
            }
        }
        return result
    }
}

/// Individually attributed OSM way outlines and tagged pedestrian features, not surveyed street geometry.
struct RehearsalGeometryCatalog: Decodable {
    struct Building: Decodable {
        let id: String
        let ring: [[Double]]
        let height, levels: Double?
        var renderHeight: Double { height ?? levels.map { $0 * 3 } ?? 6 }
        var heightKind: String { height != nil ? "OSM 높이" : levels != nil ? "층수 환산" : "높이 미상" }
    }
    struct Feature: Decodable {
        let id, kind, label: String
        let points: [[Double]]
    }
    let timestamp: String
    let bbox: [Double]
    let buildings: [Building]
    let features: [Feature]

    static func load(_ data: Data) -> Self? {
        guard let value = try? JSONDecoder().decode(Self.self, from: data),
              value.bbox.count == 4, value.bbox.allSatisfy(\.isFinite),
              value.bbox[0] < value.bbox[2], value.bbox[1] < value.bbox[3],
              !value.timestamp.isEmpty else { return nil }
        return value
    }
}

/// Separate OSM highway-way centerlines. Reference only; no walkability, width or level assurance.
struct RehearsalLineCatalog: Decodable {
    struct Row: Decodable { let id, kind, reference: String; let points: [[Double]] }
    let timestamp: String
    let lines: [Row]
    static func load(_ data: Data) -> Self? {
        guard let value = try? JSONDecoder().decode(Self.self, from: data),
              !value.timestamp.isEmpty else { return nil }
        return value
    }
}

struct RehearsalStreetGeometry {
    struct Line {
        let id, reference: String
        let points: [RehearsalPoint]
    }
    struct Building: Identifiable {
        let id: String
        let ring: [RehearsalPoint]
        let height: Double
        let heightKind: String
        var outlineOnly = false
    }
    struct Feature: Identifiable {
        let id, kind, label: String
        let points: [RehearsalPoint]
        var along = 0.0
        var offset = 0.0
        var symbol: String {
            switch kind {
            case "crossing": return "figure.walk"
            case "entrance": return "tram.fill"
            default: return "stairs"
            }
        }
    }
    var buildings: [Building] = []
    var features: [Feature] = []
    var timestamp = ""
    var lines: [Line] = []
    var lineTimestamp = ""
    var hasData: Bool { !buildings.isEmpty || !features.isEmpty || !lines.isEmpty }

    /// Hide the volume, not its true footprint, when it blocks the camera-to-route view.
    static func occludes(_ ring: [RehearsalPoint], from camera: RehearsalPoint, to focus: RehearsalPoint) -> Bool {
        guard camera.distance(to: focus) > 0.001 else { return contains(camera, in: ring) }
        return contains(camera, in: ring) || contains(focus, in: ring) ||
            edges(ring, closed: true).contains { intersection(camera, focus, $0.0, $0.1) != nil }
    }

    static func edges(_ ring: [RehearsalPoint], closed: Bool) -> [(RehearsalPoint, RehearsalPoint)] {
        guard ring.count >= 2 else { return [] }
        return Array(zip(ring, ring.dropFirst())) + (closed ? [(ring[ring.count - 1], ring[0])] : [])
    }

    static func projection(_ p: RehearsalPoint, _ a: RehearsalPoint, _ b: RehearsalPoint) -> (Double, Double) {
        let dx = b.x - a.x, dz = b.z - a.z
        let square = dx * dx + dz * dz
        let t = square > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.z - a.z) * dz) / square)) : 0
        return (t, p.distance(to: a.interpolated(to: b, at: t)))
    }

    /// Segment intersection, including endpoints and collinear overlap.
    static func intersection(_ a: RehearsalPoint, _ b: RehearsalPoint,
                             _ c: RehearsalPoint, _ d: RehearsalPoint) -> Double? {
        let ux = b.x - a.x, uz = b.z - a.z, vx = d.x - c.x, vz = d.z - c.z
        let wx = c.x - a.x, wz = c.z - a.z
        let det = ux * vz - uz * vx
        if abs(det) > 1e-9 {
            let t = (wx * vz - wz * vx) / det, s = (wx * uz - wz * ux) / det
            return t >= 0 && t <= 1 && s >= 0 && s <= 1 ? t : nil
        }
        for p in [c, d] {
            let (t, gap) = projection(p, a, b)
            if gap < 1e-7 { return t }
        }
        if projection(a, c, d).1 < 1e-7 { return 0 }
        if projection(b, c, d).1 < 1e-7 { return 1 }
        return nil
    }

    static func contains(_ p: RehearsalPoint, in ring: [RehearsalPoint]) -> Bool {
        var inside = false
        for (a, b) in edges(ring, closed: true) {
            if projection(p, a, b).1 < 1e-7 { return true }
            if (a.z > p.z) != (b.z > p.z),
               p.x < (b.x - a.x) * (p.z - a.z) / (b.z - a.z) + a.x {
                inside.toggle()
            }
        }
        return inside
    }

    /// Exact segment proximity in the local plane; feature position is the closest point on the route.
    static func proximity(_ points: [RehearsalPoint], closed: Bool,
                          to path: RehearsalPath) -> (along: Double, gap: Double)? {
        guard !points.isEmpty else { return nil }
        if closed, contains(path.points[0], in: points) { return (0, 0) }
        var best = Double.infinity, along = 0.0
        func consider(_ t: Double, _ gap: Double, _ i: Int) {
            let meters = path.cumulative[i - 1] + t * (path.cumulative[i] - path.cumulative[i - 1])
            if gap < best || (gap == best && meters < along) { best = gap; along = meters }
        }
        let segments = edges(points, closed: closed)
        for i in 1..<path.points.count {
            let a = path.points[i - 1], b = path.points[i]
            for p in points {
                let (t, gap) = projection(p, a, b); consider(t, gap, i)
            }
            for (c, d) in segments {
                if let t = intersection(a, b, c, d) { consider(t, 0, i) }
                consider(0, projection(a, c, d).1, i)
                consider(1, projection(b, c, d).1, i)
            }
        }
        return best.isFinite ? (along, best) : nil
    }

    static func select(buildings: [Building], features: [Feature], timestamp: String,
                       on path: RehearsalPath, lines: [Line] = [], lineTimestamp: String = "") -> Self {
        let minX = path.points.map(\.x).min()!, maxX = path.points.map(\.x).max()!
        let minZ = path.points.map(\.z).min()!, maxZ = path.points.map(\.z).max()!
        func overlaps(_ points: [RehearsalPoint], margin: Double) -> Bool {
            guard let x0 = points.map(\.x).min(), let x1 = points.map(\.x).max(),
                  let z0 = points.map(\.z).min(), let z1 = points.map(\.z).max() else { return false }
            return x0 <= maxX + margin && x1 >= minX - margin && z0 <= maxZ + margin && z1 >= minZ - margin
        }
        let ranked = buildings.compactMap { source -> (Building, Double)? in
            guard source.ring.count >= 3, overlaps(source.ring, margin: 50),
                  let near = proximity(source.ring, closed: true, to: path), near.gap <= 50 else { return nil }
            var building = source
            building.outlineOnly = near.gap <= 3 // preserve the verified path even when it is inside a building
            return (building, near.gap)
        }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }
        let found = features.compactMap { source -> Feature? in
            guard overlaps(source.points, margin: 18),
                  let near = proximity(source.points, closed: false, to: path), near.gap <= 18 else { return nil }
            var feature = source
            feature.along = near.along; feature.offset = near.gap
            return feature
        }.sorted { $0.offset == $1.offset ? $0.id < $1.id : $0.offset < $1.offset }
        let nearbyLines = lines.compactMap { line -> (Line, Double)? in
            guard line.points.count >= 2, ["road", "path"].contains(line.reference),
                  overlaps(line.points, margin: 45),
                  let near = proximity(line.points, closed: false, to: path), near.gap <= 45 else { return nil }
            return (line, near.gap)
        }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }
        return Self(buildings: ranked.prefix(60).map(\.0),
                    features: Array(found.prefix(15)).sorted { $0.along == $1.along ? $0.id < $1.id : $0.along < $1.along },
                    timestamp: timestamp, lines: nearbyLines.prefix(80).map(\.0), lineTimestamp: lineTimestamp)
    }
}

/// Visual-only, deterministic facade decoration. All building outlines and heights remain the supplied data.
/// Windows are not surveyed locations, floors, businesses or doors.
struct RehearsalFacade {
    struct Panel: Equatable {
        let a, b: RehearsalPoint
        let bottom, top: Double
    }

    static func palette(_ id: String) -> Int {
        id.utf8.reduce(0) { ($0 * 31 + Int($1)) % 5 }
    }

    static func panels(ring: [RehearsalPoint], height: Double, limit: Int = 96) -> [Panel] {
        guard ring.count >= 3, ring.allSatisfy({ $0.x.isFinite && $0.z.isFinite }),
              height.isFinite, height >= 3, height <= 300, limit > 0 else { return [] }
        let edges = RehearsalStreetGeometry.edges(ring, closed: true)
        let area = edges.reduce(0.0) { $0 + $1.0.x * $1.1.z - $1.1.x * $1.0.z }
        guard abs(area) > 1e-5 else { return [] }
        let side = area > 0 ? 1.0 : -1.0
        let rows = max(1, min(12, Int(height / 3.2)))
        let pitch = height / Double(rows)
        var windows: [Panel] = []
        for (a, b) in edges {
            let length = a.distance(to: b)
            guard length.isFinite, length >= 2.8 else { continue }
            let ux = (b.x - a.x) / length, uz = (b.z - a.z) / length
            let columns = max(1, Int(min(10, length / 3.2)))
            let spacing = length / Double(columns)
            let halfWidth = min(0.9, spacing * 0.30)
            for row in 0..<rows {
                let y = Double(row) * pitch + pitch * 0.50
                let halfHeight = min(0.72, pitch * 0.27)
                for column in 0..<columns {
                    let m = (Double(column) + 0.5) * spacing
                    let x = a.x + ux * m + uz * side * 0.035
                    let z = a.z + uz * m - ux * side * 0.035
                    windows.append(Panel(a: .init(x: x - ux * halfWidth, z: z - uz * halfWidth),
                                         b: .init(x: x + ux * halfWidth, z: z + uz * halfWidth),
                                         bottom: y - halfHeight, top: y + halfHeight))
                }
            }
        }
        guard windows.count > limit else { return windows }
        return (0..<limit).map { windows[$0 * windows.count / limit] }
    }
}

/// The two projected routes may have different Apple start coordinates and local scales.
/// Align them through the original map-point reference frame, never recenter or snap starts.
struct RehearsalLocalFrame: Equatable {
    let originX, originZ, scale: Double
    func convert(_ point: RehearsalPoint, from other: Self) -> RehearsalPoint? {
        guard scale.isFinite, scale > 0, other.scale.isFinite, other.scale > 0 else { return nil }
        let x = (other.originX - originX + point.x * other.scale) / scale
        let z = (other.originZ - originZ + point.z * other.scale) / scale
        guard x.isFinite, z.isFinite else { return nil }
        return .init(x: x, z: z)
    }
}

struct RehearsalAlignedPaths: Equatable {
    let id: String
    let outbound, inbound: [RehearsalPoint]
    var points: [RehearsalPoint] { outbound + inbound }
}

/// Fit the selected real route corridor, not a fabricated whole city.
struct RehearsalOverviewFrame: Equatable {
    let center: RehearsalPoint
    let height, radius, halfWidth, halfDepth: Double
    static let fieldOfView = 54.0
    var distance: Double { fittedDistance(azimuth: .pi / 4, elevation: 51 * .pi / 180, aspect: 0.85) }

    init(points: [RehearsalPoint], buildingHeight: Double) {
        let valid = points.filter { $0.x.isFinite && $0.z.isFinite }
        let x0 = valid.map(\.x).min() ?? 0, x1 = valid.map(\.x).max() ?? 0
        let z0 = valid.map(\.z).min() ?? 0, z1 = valid.map(\.z).max() ?? 0
        center = .init(x: (x0 + x1) / 2, z: (z0 + z1) / 2)
        let h = buildingHeight.isFinite ? min(300, max(0, buildingHeight)) : 0
        let r = max(12, hypot(x1 - x0, z1 - z0) / 2 + h * 0.5)
        height = h
        radius = r
        halfWidth = (x1 - x0) / 2
        halfDepth = (z1 - z0) / 2
    }

    /// Project the eight corners of the actual route/building envelope onto an upright camera.
    /// Fit the tighter of the horizontal and vertical viewport angles, with room for labels.
    func fittedDistance(azimuth: Double, elevation: Double, aspect: Double) -> Double {
        let ratio = aspect.isFinite && aspect > 0 ? min(4, max(0.35, aspect)) : 0.85
        let tanV = tan(Self.fieldOfView * .pi / 360) * 0.80
        let tanH = tanV * ratio
        let ca = cos(azimuth), sa = sin(azimuth), ce = cos(elevation), se = sin(elevation)
        let targetHeight = height * 0.28
        var distance = 48.0
        for x in [-halfWidth, halfWidth] {
            for z in [-halfDepth, halfDepth] {
                for y in [-targetHeight, height - targetHeight] {
                    let depth = x * ca * ce + y * se + z * sa * ce
                    let horizontal = abs(-x * sa + z * ca)
                    let vertical = abs(-x * ca * se + y * ce - z * sa * se)
                    distance = max(distance, depth + max(horizontal / tanH, vertical / tanV))
                }
            }
        }
        return distance
    }
}

/// The accelerated preview is not a real human walking rate. Animate limbs with a capped clock.
struct RehearsalWalkCycle {
    private var phase = 0.0
    mutating func advance(elapsed: Double, walking: Bool) -> (swing: Double, bob: Double) {
        guard walking else { phase = 0; return (0, 0) }
        let dt = elapsed.isFinite ? min(0.12, max(0, elapsed)) : 0
        phase = (phase + dt * 2 * .pi * 1.65).truncatingRemainder(dividingBy: 2 * .pi)
        return (sin(phase) * 0.5, abs(sin(phase)) * 0.045)
    }
}

enum RehearsalLeg: String, CaseIterable {
    case outbound = "가는 길"
    case inbound = "돌아오는 길"
}

/// Review points are projected onto an independently confirmed Apple path.
/// OSM features are nearby reference coordinates, not instructions or verified access.
struct RehearsalGuideStop: Identifiable, Equatable {
    enum Kind: String {
        case crossing, entrance, steps, landmark, bend, passing, arrival
        var symbol: String {
            switch self {
            case .crossing: return "figure.walk"
            case .entrance: return "tram.fill"
            case .steps: return "stairs"
            case .landmark: return "mappin.circle.fill"
            case .bend: return "arrow.turn.up.right"
            case .passing: return "location.circle"
            case .arrival: return "flag.checkered"
            }
        }
        var prompt: String {
            switch self {
            case .crossing: return "현장에서 실제 횡단 위치와 신호를 확인할 지점이에요."
            case .entrance: return "실제 출입구 번호·층·이용 가능 여부를 현장에서 확인하세요."
            case .steps: return "현장에서 계단과 이용 가능한 우회 동선을 확인하세요."
            case .landmark: return "주변 위치를 기억해 두세요. 외관과 실제 출입구는 미확인입니다."
            case .bend: return "경로가 굽는 모양을 익혀 두세요. 실제 회전 지시는 아니에요."
            case .passing: return "현재 위치와 남은 동선을 확인해 보세요."
            case .arrival: return "도착 좌표를 확인하세요. 실제 입구·영업 여부는 별도로 확인해야 해요."
            }
        }
        var priority: Int {
            switch self {
            case .crossing, .entrance, .steps: return 0
            case .landmark: return 1
            case .bend: return 2
            case .passing: return 3
            case .arrival: return 4
            }
        }
    }

    let id, title: String
    let kind: Kind
    let meters, fraction: Double
    let offset: Double?
    let source: String

    static func build(path: RehearsalPath, markers: [RehearsalPath.Marker],
                      landmarks: [RehearsalLandmark], geometry: RehearsalStreetGeometry,
                      leg: RehearsalLeg) -> [Self] {
        var candidates: [Self] = []
        func add(_ id: String, _ title: String, _ kind: Kind, _ meters: Double,
                 _ offset: Double?, _ source: String) {
            guard meters.isFinite, meters >= 8, path.length - meters >= 8,
                  offset.map({ $0.isFinite && $0 >= 0 }) ?? true else { return }
            candidates.append(Self(id: id, title: title, kind: kind, meters: meters,
                                   fraction: meters / path.length, offset: offset, source: source))
        }
        for item in geometry.features {
            guard let kind = Kind(rawValue: item.kind),
                  [.crossing, .entrance, .steps].contains(kind), item.offset <= 18 else { continue }
            add("feature:" + item.id, item.label, kind, item.along, item.offset,
                "OSM 참고 좌표 · " + String(geometry.timestamp.prefix(10)))
        }
        for item in landmarks where item.offset <= 30 {
            guard let record = item.records.first else { continue }
            add("landmark:" + item.id, item.name, .landmark, item.along, item.offset, record.source.label)
        }
        for marker in markers where marker.kind != .start && marker.kind != .end {
            add("marker:" + String(marker.meters), marker.kind.title, marker.kind == .passing ? .passing : .bend,
                marker.meters, nil, "Apple 경로 형상")
        }
        // A few meaningful pauses, prioritizing mapped reference features over geometric bends.
        candidates.sort {
            if $0.kind.priority != $1.kind.priority { return $0.kind.priority < $1.kind.priority }
            if ($0.offset ?? 0) != ($1.offset ?? 0) { return ($0.offset ?? 0) < ($1.offset ?? 0) }
            if $0.meters != $1.meters { return $0.meters < $1.meters }
            return $0.id < $1.id
        }
        var chosen: [Self] = []
        for item in candidates where chosen.count < 6 {
            guard path.length - item.meters >= 18,
                  !chosen.contains(where: { $0.id == item.id || abs($0.meters - item.meters) < 24 }) else { continue }
            chosen.append(item)
        }
        chosen.append(Self(id: "arrival", title: leg == .outbound ? "목적지 도착" : "복귀 지점 도착",
                           kind: .arrival, meters: path.length, fraction: 1, offset: nil, source: "Apple 경로 끝 좌표"))
        return chosen.sorted { $0.meters < $1.meters }
    }
}

/// In-memory review only: confirming a stop never verifies its real-world accessibility.
/// Outbound and inbound confirmations are independent, and switching a preview clears them.
struct RehearsalGuideState {
    struct Pending: Equatable {
        let leg: RehearsalLeg
        let stop: RehearsalGuideStop
    }
    private(set) var enabled = false
    private(set) var pending: Pending?
    private(set) var reviewed: [RehearsalLeg: Set<String>] = [:]

    mutating func start() { self = Self(); enabled = true }
    mutating func reset() { self = Self() }
    mutating func dismissPending() { pending = nil }

    func confirmed(_ stop: RehearsalGuideStop, leg: RehearsalLeg) -> Bool {
        reviewed[leg]?.contains(stop.id) ?? false
    }
    func count(_ stops: [RehearsalGuideStop], leg: RehearsalLeg) -> Int {
        stops.filter { confirmed($0, leg: leg) }.count
    }
    func next(after progress: Double, stops: [RehearsalGuideStop], leg: RehearsalLeg) -> RehearsalGuideStop? {
        guard enabled, progress.isFinite else { return nil }
        return stops.first { $0.fraction > progress && !confirmed($0, leg: leg) }
    }
    mutating func encounter(from progress: Double, to target: Double,
                            stops: [RehearsalGuideStop], leg: RehearsalLeg) -> RehearsalGuideStop? {
        guard enabled, pending == nil, target.isFinite, target > progress,
              let stop = next(after: progress, stops: stops, leg: leg), stop.fraction <= target else { return nil }
        pending = Pending(leg: leg, stop: stop)
        return stop
    }
    mutating func confirm() {
        guard let pending else { return }
        reviewed[pending.leg, default: []].insert(pending.stop.id)
        self.pending = nil
    }
}

/// Fixed training situations, distinct from live observations or route predictions.
enum RehearsalScenario: String, CaseIterable {
    case lost = "길 찾기"
    case closed = "임시 휴무"
    case queue = "대기 줄"
    var symbol: String {
        switch self {
        case .lost: return "signpost.right"
        case .closed: return "door.left.hand.closed"
        case .queue: return "hourglass"
        }
    }
    func stop(markers: [RehearsalPath.Marker]) -> Double {
        if self != .lost { return 1 }
        return markers.filter { [.left, .right, .turnaround].contains($0.kind) && $0.fraction >= 0.15 && $0.fraction <= 0.85 }
            .min { abs($0.fraction - 0.5) < abs($1.fraction - 0.5) }?.fraction ?? 0.5
    }
    func apply(to delays: inout DelayAssumptions) {
        if self == .lost { delays.detour = true }
        if self == .queue { delays.order = true }
    }
}

struct RehearsalScenarioState {
    var selected = RehearsalScenario.lost
    private(set) var enabled = false
    private(set) var triggered = false
    private(set) var open = false
    private(set) var unavailable: Set<String> = []
    mutating func arm(_ scenario: RehearsalScenario) {
        selected = scenario; enabled = true; triggered = false; open = false
    }
    mutating func encounter(from: Double, to: Double, stop: Double, place: String) -> Bool {
        guard enabled, !triggered, from < stop, to >= stop else { return false }
        triggered = true; open = true
        if selected == .closed { unavailable.insert(place) }
        return true
    }
    mutating func dismiss() { open = false }
    mutating func consume(delays: inout DelayAssumptions) {
        selected.apply(to: &delays); open = false
    }
    mutating func reset() { self = Self() }
}

#if canImport(SwiftUI) && canImport(MapKit) && os(iOS)
import SwiftUI
import MapKit
import SceneKit
import UIKit
import PhotosUI
import ImageIO

struct RehearsalRoute {
    let outbound, inbound: RehearsalPath
    let outwardMarkers, returnMarkers: [RehearsalPath.Marker]
    let outwardLandmarks, returnLandmarks: [RehearsalLandmark]
    let outwardGeometry, returnGeometry: RehearsalStreetGeometry
    // Full bundled reference snapshot for the district diorama; walking retains the narrow corridor.
    let districtGeometry: RehearsalStreetGeometry
    let districtCoverage: [RehearsalPoint]
    let outwardGuide, returnGuide: [RehearsalGuideStop]
    let localFrame: RehearsalLocalFrame
    let outwardOverview, returnOverview: RehearsalOverviewFrame

    func aligned(_ other: RehearsalRoute, id: String) -> RehearsalAlignedPaths? {
        let a = other.outbound.points.compactMap { localFrame.convert($0, from: other.localFrame) }
        let b = other.inbound.points.compactMap { localFrame.convert($0, from: other.localFrame) }
        guard a.count == other.outbound.points.count, b.count == other.inbound.points.count else { return nil }
        return .init(id: id, outbound: a, inbound: b)
    }

    private static let lineCatalog: RehearsalLineCatalog? = {
        guard let url = Bundle.main.url(forResource: "yongsan_rehearsal_lines", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return RehearsalLineCatalog.load(data)
    }()

    private static let streetCatalog: RehearsalGeometryCatalog? = {
        guard let url = Bundle.main.url(forResource: "yongsan_rehearsal_geometry", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return RehearsalGeometryCatalog.load(data)
    }()

    private static let catalog: [RehearsalLandmarkRecord] = {
        func load(_ name: String) -> Data? {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { return nil }
            return try? Data(contentsOf: url)
        }
        return (load("yongsan_shops").map(RehearsalLandmarkCatalog.shops) ?? []) +
               (load("yongsan_rehearsal_osm").map(RehearsalLandmarkCatalog.osm) ?? [])
    }()

    init?(outbound: MKPolyline, inbound: MKPolyline) {
        guard outbound.pointCount >= 2, inbound.pointCount >= 2 else { return nil }
        let origin = outbound.points()[0]
        let scale = MKMapPointsPerMeterAtLatitude(origin.coordinate.latitude)
        guard scale.isFinite, scale > 0 else { return nil }
        localFrame = .init(originX: origin.x, originZ: origin.y, scale: scale)
        func path(_ line: MKPolyline) -> RehearsalPath? {
            RehearsalPath((0..<line.pointCount).map { index in
                let p = line.points()[index]
                return RehearsalPoint(x: (p.x - origin.x) / scale, z: (p.y - origin.y) / scale)
            })
        }
        guard let a = path(outbound), let b = path(inbound) else { return nil }
        self.outbound = a
        self.inbound = b
        let aMarkers = a.markers(), bMarkers = b.markers()
        outwardMarkers = aMarkers
        returnMarkers = bMarkers
        let projected = Self.catalog.map { record -> (record: RehearsalLandmarkRecord, point: RehearsalPoint) in
            let p = MKMapPoint(CLLocationCoordinate2D(latitude: record.lat, longitude: record.lon))
            return (record, RehearsalPoint(x: (p.x - origin.x) / scale, z: (p.y - origin.y) / scale))
        }
        let aLandmarks = RehearsalLandmark.select(projected, on: a)
        let bLandmarks = RehearsalLandmark.select(projected, on: b)
        outwardLandmarks = aLandmarks
        returnLandmarks = bLandmarks

        func project(_ coordinate: [Double]) -> RehearsalPoint? {
            guard coordinate.count == 2, coordinate.allSatisfy(\.isFinite),
                  abs(coordinate[0]) <= 90, abs(coordinate[1]) <= 180 else { return nil }
            let p = MKMapPoint(CLLocationCoordinate2D(latitude: coordinate[0], longitude: coordinate[1]))
            return RehearsalPoint(x: (p.x - origin.x) / scale, z: (p.y - origin.y) / scale)
        }
        let buildings = (Self.streetCatalog?.buildings ?? []).compactMap { record -> RehearsalStreetGeometry.Building? in
            let points = record.ring.compactMap(project)
            guard points.count == record.ring.count, points.count >= 3,
                  record.renderHeight.isFinite, record.renderHeight > 0, record.renderHeight <= 300 else { return nil }
            return .init(id: record.id, ring: points, height: record.renderHeight, heightKind: record.heightKind)
        }
        let features = (Self.streetCatalog?.features ?? []).compactMap { record -> RehearsalStreetGeometry.Feature? in
            let points = record.points.compactMap(project)
            guard points.count == record.points.count, !points.isEmpty, ["crossing", "steps", "entrance"].contains(record.kind) else { return nil }
            return .init(id: record.id, kind: record.kind, label: record.label, points: points)
        }
        let lines = (Self.lineCatalog?.lines ?? []).compactMap { item -> RehearsalStreetGeometry.Line? in
            let points = item.points.compactMap(project)
            guard points.count == item.points.count, points.count >= 2, ["road", "path"].contains(item.reference) else { return nil }
            return .init(id: item.id, reference: item.reference, points: points)
        }
        let stamp = Self.streetCatalog?.timestamp ?? ""
        let lineStamp = Self.lineCatalog?.timestamp ?? ""
        districtGeometry = .init(buildings: buildings, features: features, timestamp: stamp, lines: lines, lineTimestamp: lineStamp)
        if let bbox = Self.streetCatalog?.bbox {
            districtCoverage = [[bbox[0], bbox[1]], [bbox[2], bbox[3]]].compactMap(project)
        } else { districtCoverage = [] }
        let aGeometry = RehearsalStreetGeometry.select(buildings: buildings, features: features, timestamp: stamp, on: a, lines: lines, lineTimestamp: lineStamp)
        let bGeometry = RehearsalStreetGeometry.select(buildings: buildings, features: features, timestamp: stamp, on: b, lines: lines, lineTimestamp: lineStamp)
        outwardGeometry = aGeometry
        returnGeometry = bGeometry
        func overview(_ path: RehearsalPath, _ data: RehearsalStreetGeometry) -> RehearsalOverviewFrame {
            // Reference streets can extend far beyond the selected route. Do not let their
            // distant endpoints shrink the route and its nearby buildings into a tiny island.
            let points = path.points + data.buildings.flatMap(\.ring)
            return .init(points: points, buildingHeight: data.buildings.map(\.height).max() ?? 0)
        }
        outwardOverview = overview(a, aGeometry)
        returnOverview = overview(b, bGeometry)
        outwardGuide = RehearsalGuideStop.build(path: a, markers: aMarkers, landmarks: aLandmarks,
                                                geometry: aGeometry, leg: .outbound)
        returnGuide = RehearsalGuideStop.build(path: b, markers: bMarkers, landmarks: bLandmarks,
                                               geometry: bGeometry, leg: .inbound)
    }
}

struct RehearsalSession: Identifiable {
    let id = UUID()
    let route: RehearsalRoute
    let pair: WalkPair
    let place: TimeMapData.Place
    let window: VisitWindow
    let buffer: Int
    var initialDelays = DelayAssumptions()
    var candidates: [TimeMapData.Place] = []
    var confirmedPairs: [String: WalkPair] = [:]
    var alternativeRoutes: [String: RehearsalRoute] = [:]
    var partial = false
}

private enum RehearsalIncident: String, CaseIterable {
    case slow = "느린 걸음"
    case detour = "길 찾기 +3분"
    case queue = "대기 +5분"
    case rain = "비 대비 +3분"

    var key: WritableKeyPath<DelayAssumptions, Bool> {
        switch self {
        case .slow: return \.slow
        case .detour: return \.detour
        case .queue: return \.order
        case .rain: return \.rain
        }
    }
}

private enum RehearsalCamera: String, CaseIterable {
    case overview = "전체 조망"
    case wide = "넓게 보기"
    case follow = "따라 걷기"
    case eyes = "눈높이"
}

private enum RehearsalQuality: String, CaseIterable {
    case detailed = "미니어처"
    case lite = "간단"
}

private enum RehearsalLighting: String, CaseIterable {
    case day = "낮"
    case dusk = "저녁"
    case night = "밤"
}

struct WalkRehearsalView: View {
    let session: RehearsalSession
    var chooseAlternative: ((String, DelayAssumptions) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var rate = RehearsalPlaybackRate.standard
    @State private var leg = RehearsalLeg.outbound
    @State private var camera = RehearsalCamera.wide
    @State private var lighting = RehearsalLighting.day
    @State private var quality = RehearsalQuality.detailed
    @State private var comparisonID: String?
    @State private var alignedComparison: RehearsalAlignedPaths?
    @State private var photoItem: PhotosPickerItem?
    @State private var checkpointPhotos: [String: UIImage] = [:]
    @State private var photoError: String?
    @State private var photoLoading = false
    @State private var showLandmarks = false
    @State private var showBackdrop = true
    @State private var viewSettingsOpen = false
    @State private var look = RehearsalLook()
    @State private var dragOrigin: RehearsalLook?
    @State private var previewID: String?
    @State private var landmarkDetails = false
    @State private var delays: DelayAssumptions
    @State private var progress = 0.0
    @State private var playing = false
    @State private var scenario = RehearsalScenarioState()
    @State private var guide = RehearsalGuideState()
    @State private var guideDetails = false
    @State private var showPlanB = false
    @State private var focusSceneRequest = 0

    init(session: RehearsalSession, chooseAlternative: ((String, DelayAssumptions) -> Void)? = nil) {
        self.session = session
        self.chooseAlternative = chooseAlternative
        _delays = State(initialValue: session.initialDelays)
        _camera = State(initialValue: session.route.outwardGeometry.hasData ? .overview : .wide)
    }

    private var accent: Color { Color(red: 0.42, green: 0.89, blue: 0.81) }
    /// An alternate stage uses its own verified pair and geometry; original recommendation stays unchanged.
    private var activePreview: (place: TimeMapData.Place, pair: WalkPair, route: RehearsalRoute) {
        if let id = previewID,
           let place = session.candidates.first(where: { $0.id == id }),
           let pair = session.confirmedPairs[id], let route = session.alternativeRoutes[id] {
            return (place, pair, route)
        }
        return (session.place, session.pair, session.route)
    }
    private var assessment: VisitAssessment {
        VisitAssessment(place: activePreview.place, window: session.window, buffer: session.buffer,
                        route: activePreview.pair, delays: delays)
    }
    private var baseline: VisitAssessment {
        VisitAssessment(place: activePreview.place, window: session.window, buffer: session.buffer,
                        route: activePreview.pair, delays: DelayAssumptions())
    }
    private var route: RehearsalPath { leg == .outbound ? activePreview.route.outbound : activePreview.route.inbound }
    private var markers: [RehearsalPath.Marker] {
        leg == .outbound ? activePreview.route.outwardMarkers : activePreview.route.returnMarkers
    }
    private var landmarks: [RehearsalLandmark] {
        leg == .outbound ? activePreview.route.outwardLandmarks : activePreview.route.returnLandmarks
    }
    private var streetGeometry: RehearsalStreetGeometry {
        leg == .outbound ? activePreview.route.outwardGeometry : activePreview.route.returnGeometry
    }
    private var nearbyLandmark: RehearsalLandmark? {
        let d = progress * route.length
        return landmarks.first(where: { $0.along >= d - 5 }) ?? landmarks.last
    }
    private var guideStops: [RehearsalGuideStop] {
        leg == .outbound ? activePreview.route.outwardGuide : activePreview.route.returnGuide
    }
    private var nextGuide: RehearsalGuideStop? {
        guide.pending?.stop ?? guide.next(after: progress, stops: guideStops, leg: leg)
    }
    private var priorGuideFraction: Double? {
        guard progress > 0 else { return nil }
        return guideStops.last(where: { $0.fraction < progress })?.fraction ?? 0
    }
    private var waitingForReview: Bool { scenario.open || guide.pending != nil }
    private var nextMarker: RehearsalPath.Marker? { route.nextMarker(at: progress, in: markers) }
    private var priorMarker: RehearsalPath.Marker? { route.previousMarker(at: progress, in: markers) }
    private var simulatedClosed: Bool { scenario.unavailable.contains(activePreview.place.id) }
    private var travelMinutes: Int { leg == .outbound ? assessment.out : assessment.back }
    private var planB: [RehearsalAlternative] {
        RehearsalAlternative.options(current: session.place.id, candidates: session.candidates.filter {
                                     !scenario.unavailable.contains($0.id) && $0.id != activePreview.place.id
                                 },
                                     window: session.window, buffer: session.buffer,
                                     routes: session.confirmedPairs, delays: delays)
    }
    private var previewOptions: [RehearsalAlternative] {
        planB.filter { $0.confirmed && session.confirmedPairs[$0.id] != nil && session.alternativeRoutes[$0.id] != nil }
    }

    private func clearComparison() {
        comparisonID = nil
        alignedComparison = nil
    }

    private func selectCamera(_ value: RehearsalCamera) {
        guard camera != value else { return }
        playing = false
        look = RehearsalLook()
        dragOrigin = nil
        if value != .overview { clearComparison() }
        camera = value
    }

    private func comparePreview(_ id: String) {
        guard previewOptions.contains(where: { $0.id == id }),
              let other = session.alternativeRoutes[id],
              let aligned = activePreview.route.aligned(other, id: id) else { return }
        playing = false
        comparisonID = id
        alignedComparison = aligned
        selectCamera(.overview)
        focusSceneRequest += 1
    }

    private func resetPosition() {
        playing = false; progress = 0; scenario.dismiss(); guide.dismissPending(); showPlanB = false
        clearComparison()
        landmarkDetails = false; look = RehearsalLook(); dragOrigin = nil
    }

    private func beginGuide() {
        scenario.reset()
        guide.start()
        guideDetails = false
        leg = .outbound
        resetPosition()
        focusSceneRequest += 1
    }

    private func beginPractice(_ item: RehearsalScenario?) {
        guide.reset()
        scenario.reset()
        if let item {
            scenario.arm(item)
            leg = .outbound
        }
        resetPosition()
        focusSceneRequest += 1
    }

    private func switchPreview(_ id: String?) {
        if let id, !previewOptions.contains(where: { $0.id == id }) { return }
        guard previewID != id else { return }
        resetPosition()
        if guide.enabled { guide.start() }
        guideDetails = false
        leg = .outbound
        previewID = id
    }

    private func move(to target: Double) {
        guard !waitingForReview else { return }
        if camera == .overview { selectCamera(.follow) }
        let next = target.isFinite ? min(1, max(0, target)) : progress
        if let stop = guide.encounter(from: progress, to: next, stops: guideStops, leg: leg) {
            playing = false
            progress = stop.fraction
            return
        }
        let stop = scenario.selected.stop(markers: markers)
        if leg == .outbound && scenario.encounter(from: progress, to: next, stop: stop, place: activePreview.place.id) {
            playing = false
            progress = stop
        } else { progress = next }
    }

    private func togglePlayback() {
        guard !waitingForReview else { return }
        if camera == .overview {
            selectCamera(.follow)
            return
        }
        guard !reduceMotion else { return }
        if progress >= 1 {
            progress = 0
            if leg == .outbound, scenario.enabled {
                let selected = scenario.selected
                scenario.reset()
                scenario.arm(selected)
            }
        }
        playing.toggle()
    }

    private func jump(_ marker: RehearsalPath.Marker?) {
        guard let marker else { return }
        playing = false
        move(to: marker.fraction)
    }

    private func step(_ meters: Double) {
        playing = false
        move(to: route.stepped(from: progress, meters: meters))
    }

    private func rotate(_ amount: Double) {
        playing = false
        look = look.adjusted(horizontal: amount)
    }

    private var explanation: String {
        if assessment.missesOrder { return "주문 마감 조건에 맞지 않아요." }
        if assessment.exceedsWalk || assessment.exceedsRoundWalk { return "선택한 도보 한도를 넘어요." }
        if assessment.margin < 0 { return "최소 체류에 \(-assessment.margin)분 부족해요." }
        return assessment.margin == 0 ? "최소 체류와 복귀 여유를 딱 충족해요." : "최소 체류 뒤 여유 \(assessment.margin)분"
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("미리 걷기").font(.title2.bold())
                            Text(activePreview.place.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                                .background(.white.opacity(0.1), in: Circle())
                        }.accessibilityLabel("리허설 닫기")
                    }
                    if !previewOptions.isEmpty || previewID != nil { previewSelector }
                    Picker("동선", selection: $leg) {
                        ForEach(RehearsalLeg.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    .onChange(of: leg) { _, _ in resetPosition() }
                    scenarioControls
                    scenePanel(height: min(620, max(320, geometry.size.height * 0.56)))
                    activeComparisonPanel
                    if scenario.open { scenarioCard.id("rehearsalScenario") }
                    if let pending = guide.pending { guideReviewCard(pending.stop).id("rehearsalGuideReview") }
                    if guide.enabled { guideSummary.id("rehearsalGuideSummary") }
                    checkpointControls
                    routeOverview
                    if scenario.triggered && !scenario.open {
                        Button("가상 상황 다시 연습") { beginPractice(scenario.selected) }
                            .buttonStyle(.bordered).frame(minHeight: 44)
                    }
                    DisclosureGroup("시야·배경 설정", isExpanded: $viewSettingsOpen) {
                        VStack(alignment: .leading, spacing: 10) {
                            lookControls
                            Picker("그래픽 표현", selection: $quality) {
                                ForEach(RehearsalQuality.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented).accessibilityIdentifier("rehearsal.quality")
                            HStack(spacing: 8) {
                                Text("분위기 가정").font(.caption.bold()).foregroundStyle(.secondary)
                                Picker("분위기 가정", selection: $lighting) {
                                    ForEach(RehearsalLighting.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }.pickerStyle(.segmented).accessibilityIdentifier("rehearsal.lighting")
                            }
                            HStack {
                                Toggle("OSM 거리 모형", isOn: $showBackdrop).font(.caption.bold()).disabled(!streetGeometry.hasData)
                                Text(streetGeometry.hasData ? "형상·참고 위치" : "자료 없음").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 8)
                    }.font(.subheadline.bold())
                    if showBackdrop, streetGeometry.hasData { streetGeometryPanel }
                    landmarkPanel
                    HStack {
                        Text("지연 가정").font(.headline)
                        Spacer()
                        if delays.active {
                            Button("초기화") { delays = DelayAssumptions() }
                                .font(.caption.bold()).tint(accent).frame(minHeight: 44)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], spacing: 6) {
                        incidentButtons
                    }
                    if delays.active {
                        Text("선택한 지연 가정을 합산했어요. 실제 발생을 예측하지 않아요.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if simulatedClosed {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("연습상 방문 불가", systemImage: "door.left.hand.closed").font(.headline).foregroundStyle(.orange)
                            HStack(spacing: 8) {
                                stat("가는 길", assessment.out, .cyan)
                                stat("체류", 0, .orange)
                                stat("복귀", assessment.back, .yellow)
                            }
                            Text("왕복·대기·복귀 여유 반영 후 \(session.window.minutes - assessment.out - assessment.back - assessment.waiting - session.buffer)분. 실제 휴무 정보는 변경하지 않아요.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: 8) {
                            stat("가는 길", assessment.out, .cyan)
                            stat("가능 체류", assessment.usable, assessment.fits ? accent : .orange)
                            stat("복귀", assessment.back, .yellow)
                            stat("복귀 여유", session.buffer, .secondary)
                        }
                        budgetBar
                        if delays.active {
                            stayComparison
                        }
                        Label(explanation, systemImage: assessment.fits ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.subheadline.bold()).foregroundStyle(assessment.fits ? accent : .orange)
                    }
                    if previewID != nil {
                        Text("대안 동선 리허설 중 · 원래 추천은 변경되지 않았어요.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let id = previewID, let chooseAlternative, assessment.fits, !simulatedClosed {
                            Button("이 대안을 시간 지도에서 선택") {
                                chooseAlternative(id, delays); dismiss()
                            }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black).frame(minHeight: 44)
                        }
                    }
                    if showPlanB || simulatedClosed || delays.active || !assessment.fits || previewID != nil {
                        alternativePanel
                    }
                    Text("리허설 시작 시점 시간 예산 \(session.window.minutes)분 기준 · 굽이·참고 좌표는 경로 형상에서 계산해요. Apple 도보 좌표와 OSM 참고 선형을 별도로 표시해요. 도로 폭·층·출입 가능·공사·혼잡은 미확인입니다. OSM 자료가 없는 곳은 경로만 표시합니다. 지연은 선택한 가정이며 실제 예측이 아닙니다.\(activePreview.place.hoursKnown ? "" : " 영업시간 미확인 장소입니다.")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
                }
                .onChange(of: previewID) { _, _ in
                    scroll.scrollTo("rehearsalScene", anchor: .top)
                }
                .onChange(of: focusSceneRequest) { _, _ in
                    scroll.scrollTo("rehearsalScene", anchor: .top)
                }
                .onChange(of: scenario.open) { _, value in
                    if value { scroll.scrollTo("rehearsalScenario", anchor: .center) }
                }
                .onChange(of: guide.pending) { prior, value in
                    if value != nil {
                        scroll.scrollTo("rehearsalGuideReview", anchor: .center)
                    } else if prior != nil && guide.enabled && progress >= 1 {
                        scroll.scrollTo("rehearsalGuideSummary", anchor: .center)
                    }
                }
                .onChange(of: showPlanB) { _, value in
                    if value { scroll.scrollTo("rehearsalPlanB", anchor: .top) }
                }
            }
        }
        .background(Color(red: 0.035, green: 0.07, blue: 0.10).ignoresSafeArea())
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .task(id: playing) {
            guard playing, !reduceMotion else { return }
            var previous = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled && playing && progress < 1 {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, playing else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - previous
                previous = now
                move(to: rate.advanced(progress: progress, length: route.length, elapsed: elapsed))
                if waitingForReview { break }
            }
            if !Task.isCancelled { playing = false }
        }
        .onChange(of: photoItem) { _, item in loadCheckpointPhoto(item) }
        .onChange(of: delays) { _, _ in
            if let id = comparisonID, !previewOptions.contains(where: { $0.id == id }) { clearComparison() }
        }
        .onChange(of: reduceMotion) { _, value in if value { playing = false } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { playing = false } }
        .onDisappear { playing = false }
    }

    private func scenePanel(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                RehearsalScene(route: activePreview.route, leg: leg, progress: progress, cameraMode: camera,
                               lighting: lighting, showLandmarks: showLandmarks,
                               showBackdrop: showBackdrop, look: look, playing: playing && !reduceMotion,
                               guided: guide.enabled, guideFraction: nextGuide?.fraction,
                               quality: quality, reduceMotion: reduceMotion,
                               comparison: alignedComparison, scenarioActive: scenario.open,
                               scenarioKind: scenario.open ? scenario.selected : nil)
                    .id(activePreview.place.id)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if dragOrigin == nil { dragOrigin = look; playing = false }
                            look = (dragOrigin ?? look).adjusted(horizontal: Double(value.translation.width) * 0.55,
                                                                vertical: -Double(value.translation.height) * 0.24)
                        }.onEnded { _ in dragOrigin = nil })
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Label(camera == .overview ? "동네 조망 · Apple 도보 안내선" : "Apple 도보 안내선",
                          systemImage: camera == .overview ? "building.2.crop.circle" : "figure.walk")
                        .font(.caption.bold())
                    Text(!showBackdrop ? "배경 숨김 · 경로만" : !streetGeometry.lines.isEmpty ? "OSM 도로선 참고 · 폭 미확인" : streetGeometry.hasData ? "OSM 참고 윤곽 · 도로선 없음" : "참고 자료 없음 · 경로만")
                        .font(.caption2)
                    if showBackdrop && !streetGeometry.buildings.isEmpty {
                        Text("외관·창문은 미니어처 표현").font(.caption2)
                    }
                }.padding(9).background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
                    .padding(12).allowsHitTesting(false)
                if scenario.open {
                    VStack {
                        Spacer()
                        HStack {
                            Label("가상 상황 · " + scenario.selected.rawValue, systemImage: scenario.selected.symbol)
                                .font(.caption.bold()).foregroundStyle(.black)
                                .padding(10).background(.orange, in: Capsule())
                            Spacer()
                        }
                    }.padding(12).allowsHitTesting(false)
                } else if camera == .overview {
                    VStack {
                        Spacer()
                        HStack {
                            Label("출발", systemImage: "circle.fill").foregroundStyle(.white)
                            Label(leg == .outbound || alignedComparison != nil ? "목적지" : "복귀점", systemImage: "circle.fill").foregroundStyle(accent)
                            if alignedComparison != nil { Label("대안", systemImage: "circle.fill").foregroundStyle(.orange) }
                        }.font(.caption.bold()).padding(9)
                            .background(.black.opacity(0.78), in: Capsule())
                    }.padding(12).allowsHitTesting(false)
                }
            }
            .frame(height: height)
            Picker("시점", selection: Binding(get: { camera }, set: { selectCamera($0) })) {
                ForEach(RehearsalCamera.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("rehearsal.camera")
                .padding(.horizontal, 9).padding(.top, 8)
            // Dock is adjacent to the scene, not over the avatar or route.
            playbackDock.padding(9)
        }
        .background(.black.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .id("rehearsalScene")
    }

    @ViewBuilder private var activeComparisonPanel: some View {
        if let id = comparisonID, let item = session.candidates.first(where: { $0.id == id }) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Label(item.name, systemImage: "arrow.triangle.branch").font(.caption.bold())
                    if let option = planB.first(where: { $0.id == id }) {
                        Text("체류 \(simulatedClosed ? 0 : assessment.usable) → \(option.assessment.usable)분 · 대안 왕복 \(option.assessment.out + option.assessment.back)분")
                            .font(.caption.bold()).foregroundStyle(accent).monospacedDigit()
                    }
                    Text("청록·하늘: 현재 · 주황·노랑: 대안 · 점선: 복귀. 현재 경로 주변 모형만 표시.").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button("비교 닫기") { clearComparison() }.font(.caption.bold()).frame(minHeight: 44)
            }.padding(10).background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("rehearsal.comparisonActive")
        }
    }

    private var playbackDock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: waitingForReview ? "pause.circle.fill" : progress >= 1 ? "flag.checkered" : "location.fill")
                    .foregroundStyle(waitingForReview ? .orange : accent)
                Text(guide.pending != nil ? "확인 지점 · 잠시 정지" : scenario.open ? "상황 발생 · 대응 선택" : camera == .overview ? "전체 조망 · 걸어보기" : progress >= 1 ? "도착" : "남은 약 \(max(0, Int((route.length * (1 - progress)).rounded())))m")
                    .font(.caption.bold()).lineLimit(1)
                Spacer()
                Text("\(Int((route.length * progress).rounded())) / \(Int(route.length.rounded()))m")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            if camera == .overview {
                Button {
                    selectCamera(.follow)
                } label: {
                    Label("이 길 걸어보기", systemImage: "figure.walk")
                        .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                    .disabled(waitingForReview)
                    .accessibilityIdentifier("rehearsal.enterWalk")
            } else {
                HStack(spacing: 6) {
                Button { togglePlayback() } label: {
                    Image(systemName: camera == .overview ? "figure.walk" : playing ? "pause.fill" : progress >= 1 ? "arrow.counterclockwise" : "play.fill")
                        .font(.title3).frame(width: 44, height: 44)
                        .background(accent, in: Circle()).foregroundStyle(.black)
                }.disabled((reduceMotion && camera != .overview) || waitingForReview)
                    .accessibilityLabel(camera == .overview ? "걷기 시점으로 이동" : playing ? "일시 정지" : progress >= 1 ? "다시 걷기" : "동선 재생")
                    .accessibilityIdentifier("rehearsal.play")
                Button { step(-10) } label: {
                    Text("−10m").font(.caption.bold()).frame(minWidth: 44, minHeight: 44)
                }.disabled(progress <= 0 || waitingForReview).accessibilityLabel("10미터 뒤")
                Slider(value: Binding(get: { progress }, set: { move(to: $0) }), in: 0...1, onEditingChanged: {
                    if $0 { playing = false }
                })
                .disabled(waitingForReview).tint(accent)
                .accessibilityLabel("경로 진행 위치").accessibilityValue("\(Int(progress * 100))퍼센트")
                Button { step(10) } label: {
                    Text("+10m").font(.caption.bold()).frame(minWidth: 44, minHeight: 44)
                }.disabled(progress >= 1 || waitingForReview).accessibilityLabel("10미터 앞")
                }
            }
        }.padding(10).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 13))
            .accessibilityIdentifier("rehearsal.playbackDock")
    }

    private var checkpointControls: some View {
        HStack(spacing: 4) {
            Button {
                if guide.enabled, let fraction = priorGuideFraction { playing = false; move(to: fraction) }
                else if !guide.enabled { jump(priorMarker) }
            } label: {
                Label("이전 지점", systemImage: "backward.end.fill").font(.caption.bold())
                    .frame(maxWidth: .infinity, minHeight: 44)
            }.disabled((guide.enabled ? priorGuideFraction == nil : priorMarker == nil) || waitingForReview)
            Button {
                if guide.enabled, let stop = nextGuide { playing = false; move(to: stop.fraction) }
                else if !guide.enabled { jump(nextMarker) }
            } label: {
                Label("다음 지점", systemImage: "forward.end.fill").font(.caption.bold())
                    .frame(maxWidth: .infinity, minHeight: 44)
            }.disabled((guide.enabled ? nextGuide == nil : nextMarker == nil) || waitingForReview)
            Menu {
                ForEach(RehearsalPlaybackRate.allCases, id: \.self) { item in
                    Button {
                        rate = item
                    } label: {
                        if rate == item { Label(item.rawValue, systemImage: "checkmark") }
                        else { Text(item.rawValue) }
                    }
                }
            } label: {
                Label(rate.rawValue, systemImage: "speedometer").font(.caption.bold())
                    .frame(maxWidth: .infinity, minHeight: 44)
            }.accessibilityLabel("압축 재생 속도").accessibilityIdentifier("rehearsal.speed")
        }.background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private var previewSelector: some View {
        HStack(spacing: 8) {
            Label(previewID == nil ? "기존 동선" : "대안 리허설", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.caption.bold()).foregroundStyle(previewID == nil ? accent : .orange)
            Spacer()
            Menu {
                Button("기존: \(session.place.name)") { switchPreview(nil) }
                ForEach(previewOptions) { option in
                    Button("대안: \(option.place.name)") { switchPreview(option.id) }
                }
            } label: {
                Label("경로 전환", systemImage: "arrow.triangle.swap").font(.caption.bold())
                    .frame(minHeight: 44)
            }.accessibilityIdentifier("rehearsal.routeSwitch")
            if previewID != nil {
                Button("기존으로") { switchPreview(nil) }.font(.caption.bold()).frame(minHeight: 44)
            }
        }.padding(.horizontal, 10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var lookControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button { rotate(-30) } label: {
                    Image(systemName: "arrow.turn.up.left").frame(maxWidth: .infinity, minHeight: 44)
                }.accessibilityLabel("왼쪽 30도 둘러보기")
                Button { playing = false; look = RehearsalLook() } label: {
                    Label("정면", systemImage: "scope").frame(maxWidth: .infinity, minHeight: 44)
                }.accessibilityLabel("경로 진행 방향으로 시점 초기화")
                Button { rotate(30) } label: {
                    Image(systemName: "arrow.turn.up.right").frame(maxWidth: .infinity, minHeight: 44)
                }.accessibilityLabel("오른쪽 30도 둘러보기")
            }.buttonStyle(.bordered)
            HStack {
                Text("화면을 드래그해 둘러보기").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("좌우 \(Int(look.yaw.rounded()))° · 상하 \(Int(look.pitch.rounded()))°")
                    .font(.caption2.monospacedDigit()).foregroundStyle(accent)
            }
        }.accessibilityIdentifier("rehearsal.lookControls")
    }

    private var streetGeometryPanel: some View {
        let data = streetGeometry
        let d = progress * route.length
        let upcoming = data.features.first(where: { $0.along >= d - 3 })
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("거리 참고 모형", systemImage: "building.2.fill").font(.subheadline.bold())
                Spacer()
                Text("\(data.lines.count)개 도로선 · \(data.buildings.count)개 윤곽").font(.caption2).foregroundStyle(.secondary)
            }
            if let feature = upcoming {
                HStack {
                    Image(systemName: feature.symbol).font(.title3).foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(feature.label).font(.subheadline.bold())
                        Text("경로상 약 \(max(0, Int((feature.along - d).rounded())))m 앞 · 경로에서 약 \(Int(feature.offset.rounded()))m").font(.caption2)
                    }
                    Spacer()
                    Button("보기") {
                        playing = false
                        move(to: feature.along / route.length)
                    }.buttonStyle(.bordered).frame(minHeight: 44)
                }
            }
            Text("높이 태그 \(data.buildings.filter { $0.heightKind == "OSM 높이" }.count) · 층수 환산 \(data.buildings.filter { $0.heightKind == "층수 환산" }.count) · 기타 근사 \(data.buildings.filter { $0.heightKind != "OSM 높이" && $0.heightKind != "층수 환산" }.count)")
                .font(.caption2).foregroundStyle(.secondary)
            Text("외벽 색과 창문은 가상 스타일입니다. 실제 건물 외관이 아니에요.").font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Label("Apple 경로", systemImage: "minus").foregroundStyle(accent)
                Label("OSM 참고 선형", systemImage: "minus").foregroundStyle(.gray)
            }.font(.caption2.bold())
            Text("가리는 건물은 바닥 윤곽만 표시 · 선 굵기는 실제 도로 폭이 아님").font(.caption2).foregroundStyle(.secondary)
            if !data.lineTimestamp.isEmpty { Text("도로선 OSM \(data.lineTimestamp.prefix(10))").font(.caption2).foregroundStyle(.secondary) }
            Text("횡단·계단·출입구는 참고 위치뿐이며 이용 가능 여부, 신호, 층·실내 동선은 미확인입니다. 파일럿 일부 범위만 표시.").font(.caption2).foregroundStyle(.secondary)
            if let url = URL(string: "https://www.openstreetmap.org/copyright") {
                Link("© OpenStreetMap 기여자 · ODbL 1.0 · \(data.timestamp.prefix(10))", destination: url).font(.caption2)
            }
        }.padding(10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var scenarioControls: some View {
        HStack(spacing: 6) {
            Button { if guide.enabled || scenario.enabled { beginPractice(nil) } } label: {
                modeTile("자유", icon: "figure.walk", selected: !guide.enabled && !scenario.enabled, color: accent)
            }.buttonStyle(.plain)
                .accessibilityLabel("자유 걷기")
                .accessibilityAddTraits(!guide.enabled && !scenario.enabled ? .isSelected : [])
            Button { if !guide.enabled { beginGuide() } } label: {
                modeTile("안내", icon: "checklist", selected: guide.enabled, color: accent)
            }.buttonStyle(.plain)
                .accessibilityLabel("안내 걷기")
                .accessibilityAddTraits(guide.enabled ? .isSelected : [])
                .accessibilityIdentifier("rehearsal.guideStart")
            Menu {
                ForEach(RehearsalScenario.allCases, id: \.self) { item in
                    Button { beginPractice(item) } label: { Label(item.rawValue, systemImage: item.symbol) }
                }
            } label: {
                modeTile(scenario.enabled ? scenario.selected.rawValue : "상황", icon: "exclamationmark.triangle",
                         selected: scenario.enabled, color: .orange)
            }.accessibilityLabel("가상 상황 연습")
        }.accessibilityIdentifier("rehearsal.scenarioControls")
    }

    private func modeTile(_ title: String, icon: String, selected: Bool, color: Color) -> some View {
        Label(title, systemImage: icon).font(.caption.bold())
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? color.opacity(0.22) : .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(selected ? color : .white)
    }

    /// User-selected local reference only. No network request, geotag claim, or persisted photo.
    private func checkpointPhotoKey(_ stop: RehearsalGuideStop) -> String {
        activePreview.place.id + "|" + leg.rawValue + "|" + stop.id
    }

    private func checkpointPhoto(_ stop: RehearsalGuideStop) -> some View {
        let key = checkpointPhotoKey(stop)
        return VStack(alignment: .leading, spacing: 8) {
            if let image = checkpointPhotos[key] {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("사용자가 선택한 참고 사진")
                HStack {
                    Text("사용자 추가 사진 · 촬영 위치 및 시점 미검증").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button("삭제") { checkpointPhotos.removeValue(forKey: key) }.font(.caption.bold()).frame(minHeight: 44)
                }
            }
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label(checkpointPhotos[key] == nil ? "내 참고 사진 추가" : "참고 사진 바꾸기", systemImage: "photo.badge.plus")
                    .font(.caption.bold()).frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.bordered).disabled(photoLoading)
                .accessibilityIdentifier("rehearsal.checkpointPhoto")
            if photoLoading { ProgressView("사진 준비 중").font(.caption) }
            Text("사진은 이 리허설에서만 사용하며 저장하거나 서버에 전송하지 않아요.").font(.caption2).foregroundStyle(.secondary)
            if let photoError { Text(photoError).font(.caption2).foregroundStyle(.orange) }
        }
    }

    private func loadCheckpointPhoto(_ item: PhotosPickerItem?) {
        guard let item, let stop = guide.pending?.stop, !photoLoading else { return }
        let key = checkpointPhotoKey(stop)
        let canAdd = checkpointPhotos[key] != nil || checkpointPhotos.count < 8
        guard canAdd else { photoError = "최대 8장까지 추가할 수 있어요."; photoItem = nil; return }
        photoError = nil
        photoLoading = true
        Task { @MainActor in
            defer { photoItem = nil; photoLoading = false }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 900
            ]
            guard let bytes = try? await item.loadTransferable(type: Data.self), bytes.count <= 40_000_000,
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                photoError = "사진을 읽지 못했어요. 다른 사진을 선택해 주세요."
                return
            }
            // Capture the checkpoint before the asynchronous load so a route change cannot relabel it.
            guard checkpointPhotos[key] != nil || checkpointPhotos.count < 8 else { return }
            checkpointPhotos[key] = UIImage(cgImage: thumbnail)
        }
    }

    private func guideReviewCard(_ stop: RehearsalGuideStop) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: stop.kind.symbol)
                    .font(.title2).foregroundStyle(.yellow)
                    .frame(width: 42, height: 42)
                    .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(stop.title).font(.headline)
                    Text(stop.source).font(.caption2).foregroundStyle(.secondary)
                    if let offset = stop.offset {
                        Text("경로와 약 \(Int(offset.rounded()))m 떨어진 참고 좌표")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            Text(stop.kind.prompt).font(.subheadline)
            checkpointPhoto(stop)
            HStack {
                Button("건너뛰기") {
                    guide.dismissPending()
                    if progress < 1 { focusSceneRequest += 1 }
                }.buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("rehearsal.guideSkip")
                Spacer()
                Button {
                    guide.confirm()
                    if progress < 1 { focusSceneRequest += 1 }
                } label: {
                    Label("리허설 확인", systemImage: "checkmark.circle.fill")
                }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("rehearsal.guideConfirm")
            }
        }.padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.yellow.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("rehearsal.guideReview")
    }

    private var guideSummary: some View {
        let outward = activePreview.route.outwardGuide
        let returning = activePreview.route.returnGuide
        let outCount = guide.count(outward, leg: .outbound)
        let backCount = guide.count(returning, leg: .inbound)
        let complete = outCount == outward.count && backCount == returning.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(complete ? "왕복 리허설 확인 완료" : "왕복 리허설", systemImage: complete ? "checkmark.seal.fill" : "checklist")
                    .font(.subheadline.bold()).foregroundStyle(accent)
                Spacer()
                Text("\(outCount + backCount)/\(outward.count + returning.count)")
                    .font(.subheadline.bold().monospacedDigit())
            }
            HStack(spacing: 12) {
                guideLegProgress("가는 길", count: outCount, total: outward.count, color: .cyan)
                guideLegProgress("돌아오는 길", count: backCount, total: returning.count, color: .yellow)
            }
            if guide.pending == nil {
                if progress >= 1 {
                    if leg == .outbound {
                        Button {
                            leg = .inbound
                            resetPosition()
                            focusSceneRequest += 1
                        } label: {
                            Label("복귀 동선 시작", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                    } else {
                        Button(complete ? "처음부터 다시 연습" : "가는 길부터 다시 확인") {
                            if complete {
                                beginGuide()
                            } else {
                                leg = .outbound
                                resetPosition()
                                focusSceneRequest += 1
                            }
                        }.buttonStyle(.bordered).frame(minHeight: 44)
                    }
                } else if let stop = nextGuide {
                    HStack(spacing: 6) {
                        Image(systemName: stop.kind.symbol).foregroundStyle(.yellow)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(stop.title).font(.caption.bold()).lineLimit(2)
                            Text("다음 확인 · 약 \(max(0, Int((stop.meters - progress * route.length).rounded())))m")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("이동") {
                            playing = false
                            move(to: stop.fraction)
                        }.buttonStyle(.bordered).frame(minHeight: 44)
                            .accessibilityLabel("다음 확인 지점으로 이동")
                    }
                }
            }
            DisclosureGroup("이번 방향 확인 지점", isExpanded: $guideDetails) {
                Button("왕복 확인 기록 초기화") { beginGuide() }
                    .buttonStyle(.bordered).frame(minHeight: 44)
                ForEach(guideStops) { stop in
                    HStack(spacing: 8) {
                        Image(systemName: guide.confirmed(stop, leg: leg) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(guide.confirmed(stop, leg: leg) ? accent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stop.title).font(.caption.bold())
                            Text(stop.source).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(Int(stop.meters.rounded()))m").font(.caption.monospacedDigit())
                    }.padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
                Text("건너뛴 지점은 슬라이더를 그보다 앞선 위치로 되돌린 뒤 다시 이동하면 확인할 수 있어요.")
                    .font(.caption2).foregroundStyle(.secondary)
            }.font(.caption.bold())
            Text("리허설에서 직접 확인한 지점만 집계해요. 실제 시설·보행 가능 여부의 인증은 아닙니다.")
                .font(.caption2).foregroundStyle(.secondary)
        }.padding(12)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("rehearsal.guideSummary")
    }

    private func guideLegProgress(_ title: String, count: Int, total: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption2.bold())
                Spacer(minLength: 2)
                Text("\(count)/\(total)").font(.caption.monospacedDigit())
            }
            ProgressView(value: Double(count), total: Double(max(1, total))).tint(color)
                .accessibilityLabel("\(title) 확인 지점")
        }
    }

    private var scenarioCard: some View {
        var assumed = delays
        scenario.selected.apply(to: &assumed)
        let projected = VisitAssessment(place: activePreview.place, window: session.window,
                                        buffer: session.buffer, route: activePreview.pair, delays: assumed)
        return VStack(alignment: .leading, spacing: 10) {
            Label("가상 상황 · \(scenario.selected.rawValue)", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(.orange)
            if scenario.selected == .closed {
                Text("목적지가 갑자기 문을 닫았다고 가정해 볼게요. 이 연습에서만 방문할 수 없는 장소로 처리했어요.")
                    .font(.subheadline)
                HStack(spacing: 8) {
                    stat("체류", 0, .orange)
                    stat("복귀 경로", assessment.back, .yellow)
                    stat("표시 대안", planB.count, accent, unit: "곳")
                }
                HStack {
                    Button("출발 전 대안 비교") { scenario.dismiss(); showPlanB = true }
                        .buttonStyle(.borderedProminent).tint(.orange).foregroundStyle(.black)
                    Button("복귀 동선 연습") {
                        scenario.dismiss(); leg = .inbound; resetPosition(); focusSceneRequest += 1
                    }.buttonStyle(.bordered)
                }
            } else {
                Text(scenario.selected == .lost ? "길을 다시 찾는 데 3분 더 걸린다면?" : "주문이나 입장까지 5분 더 기다린다면?")
                    .font(.subheadline)
                HStack(spacing: 10) {
                    stat("현재 체류", assessment.usable, .white)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    stat("가정 후 체류", projected.usable, projected.fits ? accent : .orange)
                }
                Label(projected.fits ? "가정 후에도 최소 체류 조건 충족" : "가정 후 시간 또는 도보 조건 부족",
                      systemImage: projected.fits ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption.bold()).foregroundStyle(projected.fits ? accent : .orange)
                HStack {
                    Button(scenario.selected == .lost ? "3분 반영" : "5분 반영") {
                        scenario.consume(delays: &delays); focusSceneRequest += 1
                    }.buttonStyle(.borderedProminent).tint(.orange).foregroundStyle(.black)
                    Button("반영 없이 계속") {
                        scenario.dismiss(); playing = !reduceMotion && progress < 1; focusSceneRequest += 1
                    }.buttonStyle(.bordered)
                }
            }
            Text("실제 영업·혼잡·길 찾기 정보가 아닌 선택한 연습입니다.").font(.caption2).foregroundStyle(.secondary)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("rehearsal.scenarioCard")
    }

    private var landmarkPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("주변 참고 장소", systemImage: "mappin.and.ellipse").font(.subheadline.bold())
                Spacer()
                Toggle("표시", isOn: $showLandmarks).labelsHidden()
                    .accessibilityLabel("3D 주변 장소 표시")
            }
            if landmarks.isEmpty {
                Text("이 구간과 겹치는 용산 파일럿 좌표 자료가 없어요. 장소가 없다는 뜻은 아니에요.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if showLandmarks, let landmark = nearbyLandmark {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: landmark.civic ? "building.columns.fill" : "mappin.circle.fill")
                        .font(.title3).foregroundStyle(.yellow)
                        .frame(width: 34, height: 34).background(.yellow.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(landmark.name).font(.subheadline.bold()).lineLimit(2)
                        let ahead = landmark.along - progress * route.length
                        Text(ahead > 5 ? "약 \(Int(ahead.rounded()))m 앞 참고 지점" : ahead < -5 ? "지나온 참고 지점" : "현재 구간 참고 지점")
                            .font(.caption2).foregroundStyle(accent)
                        Text("경로 옆 약 \(Int(landmark.offset.rounded()))m · 좌표 기준")
                            .font(.caption).foregroundStyle(.secondary)
                        if landmark.records.count > 1 {
                            Text("같은 부근 좌표 \(landmark.records.count)개 기록 · 출입구 미확인")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(landmark.records[0].source.label).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        ForEach(landmarks) { item in
                            Button(item.name) {
                                playing = false
                                move(to: item.along / route.length)
                            }
                        }
                    } label: {
                        Label("\(landmarks.count)곳", systemImage: "chevron.down").font(.caption.bold())
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("참고 장소 가까운 경로 지점으로 이동")
                }
                DisclosureGroup("좌표 자료 상세", isExpanded: $landmarkDetails) {
                    ForEach(Array(landmark.records.prefix(5).enumerated()), id: \.offset) { _, record in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(record.name) · \(record.category)").font(.caption.bold())
                            if let address = record.address, !address.isEmpty {
                                Text(address).font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(record.source.label).font(.caption2).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }
                    if landmark.records.count > 5 {
                        Text("외 \(landmark.records.count - 5)개 기록").font(.caption2).foregroundStyle(.secondary)
                    }
                }.onChange(of: landmark.id) { _, _ in landmarkDetails = false }
                Text("용산 1.5km 파일럿 · 경로 30m 이내 참고 좌표 · 영업·층·출입 가능 미확인")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if showLandmarks, landmarks.contains(where: { $0.records.contains(where: { $0.source == .osm }) }),
               let url = URL(string: "https://www.openstreetmap.org/copyright") {
                Link("© OpenStreetMap 기여자 · ODbL 1.0", destination: url).font(.caption2)
            }
        }.padding(10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var routeOverview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                RouteOverview(path: route, markers: markers, progress: progress, accent: accent,
                              landmarks: showLandmarks && !guide.enabled ? landmarks : [],
                              guideStops: guide.enabled ? guideStops : [],
                              reviewedGuideIDs: guide.reviewed[leg] ?? [])
                    .frame(width: 112, height: 100)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Label(guide.enabled ? (nextGuide?.title ?? "이번 구간 확인") : (nextMarker?.kind.title ?? "이번 구간 완료"),
                          systemImage: guide.enabled ? (nextGuide?.kind.symbol ?? "flag.checkered") : (nextMarker?.kind.symbol ?? "flag.checkered"))
                        .font(.subheadline.bold()).foregroundStyle(accent)
                    if let meters = guide.enabled ? nextGuide?.meters : nextMarker?.meters {
                        Text("약 \(max(0, Int((meters - progress * route.length).rounded())))m 후")
                            .font(.title2.monospacedDigit().bold())
                    }
                    ProgressView(value: progress).tint(accent).accessibilityLabel("경로 진행률")
                    HStack {
                        Text("예상 \(travelMinutes)분")
                        Spacer()
                        Text("\(Int(progress * 100))%")
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Text(guide.enabled ? "노란 고리: 안내 확인 지점 · 참고 좌표의 경로상 위치" :
                    "노란 고리: 다음 진행 지점 · 실제 회전 지시 아님 · 압축 재생")
                .font(.caption2).foregroundStyle(.secondary)
            if guide.enabled {
                HStack(spacing: 10) {
                    Label("미확인", systemImage: "circle.fill").foregroundStyle(.yellow)
                    Label("리허설 확인", systemImage: "circle.fill").foregroundStyle(accent)
                }.font(.caption2)
            } else if showLandmarks, !landmarks.isEmpty {
                Label("노란 점: 주변 참고 좌표", systemImage: "circle.fill").font(.caption2).foregroundStyle(.yellow)
            }
        }.padding(10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("rehearsal.routeOverview")
    }

    private var alternativePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("출발 전 플랜 B", systemImage: "arrow.triangle.branch").font(.headline)
            Text("출발점과 복귀점이 같은 기존 후보를 지연 가정으로 다시 계산했어요. 현재 걷는 위치에서의 길 찾기는 아니에요.")
                .font(.caption).foregroundStyle(.secondary)
            if !scenario.unavailable.isEmpty {
                Text("가상 휴무로 지정한 장소는 이 비교에서만 제외해요.").font(.caption2).foregroundStyle(.orange)
            }
            if session.partial {
                Text("일부 또는 이전 수집 자료를 기준으로 비교해요.").font(.caption).foregroundStyle(.orange)
            }
            if chooseAlternative == nil && session.candidates.isEmpty {
                Text("리허설을 닫고 출발 지연 화면의 플랜 B를 확인해 주세요.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if planB.isEmpty {
                Text("이 자료에는 같은 조건을 충족하는 대안이 없어요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(planB) { option in
                Button {
                    if let chooseAlternative {
                        chooseAlternative(option.id, delays)
                        dismiss()
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(option.place.name).font(.subheadline.bold())
                            Text("\(option.confirmed ? "Apple 왕복 경로 조회" : "거리 추정 · 경로 미확인") · \(option.place.hoursKnown ? "영업시간 자료 있음" : "영업시간 미확인")")
                                .font(.caption2).foregroundStyle(.secondary)
                            Text("왕복 \(option.assessment.out + option.assessment.back)분 · 체류 \(option.assessment.usable)분 · 최소 조건 여유 \(option.assessment.margin)분")
                                .font(.caption).foregroundStyle(accent).monospacedDigit()
                        }
                        Spacer()
                        if chooseAlternative != nil { Image(systemName: "chevron.right").foregroundStyle(accent) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).disabled(chooseAlternative == nil)
                if option.confirmed, let alternate = session.alternativeRoutes[option.id],
                   let aligned = activePreview.route.aligned(alternate, id: option.id) {
                    SharedRouteComparison(currentOut: activePreview.route.outbound.points,
                                          currentBack: activePreview.route.inbound.points, alternative: aligned)
                        .frame(height: 128)
                        .accessibilityLabel("현재와 대안 왕복 경로의 동일한 축척 비교")
                    Text("청록·하늘: 현재 · 주황·노랑: 대안 · 점선: 복귀").font(.caption2).foregroundStyle(.secondary)
                    Button {
                        comparePreview(option.id)
                    } label: {
                        Label("같은 3D 공간에서 비교", systemImage: "square.stack.3d.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.bordered)
                        .accessibilityIdentifier("rehearsal.compare3D")
                    if option.confirmed && session.confirmedPairs[option.id] != nil {
                        Button {
                            switchPreview(option.id)
                        } label: {
                            Label(previewID == option.id ? "현재 대안 리허설 중" : "이 대안 미리 걷기",
                                  systemImage: "figure.walk").frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.bordered).disabled(previewID == option.id)
                            .accessibilityIdentifier("rehearsal.previewAlternative")
                    }
                }
            }
            Button(chooseAlternative == nil ? "리허설 닫기" : "시간 지도로 돌아가기") { dismiss() }
                .frame(minHeight: 44).buttonStyle(.bordered)
        }.padding(12).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            .id("rehearsalPlanB")
    }

    private var stayComparison: some View {
        let maxMinutes = max(1, max(baseline.usable, max(assessment.usable, assessment.needed)))
        let rows: [(String, Int, Color)] = [("기본", baseline.usable, .white.opacity(0.55)),
                                          ("가정 후", assessment.usable, assessment.fits ? accent : .orange)]
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("체류 시간 변화").font(.subheadline.bold())
                Spacer()
                Text("\(baseline.usable) → \(assessment.usable)분")
                    .font(.subheadline.bold().monospacedDigit())
                    .foregroundStyle(assessment.fits ? accent : .orange)
            }
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: 7) {
                    Text(rows[index].0).font(.caption2).frame(width: 43, alignment: .leading)
                    GeometryReader { size in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.08))
                            Capsule().fill(rows[index].2)
                                .frame(width: size.size.width * Double(rows[index].1) / Double(maxMinutes))
                            Rectangle().fill(.white).frame(width: 2)
                                .offset(x: max(0, size.size.width * Double(assessment.needed) / Double(maxMinutes) - 2))
                        }
                    }.frame(height: 11)
                    Text("\(rows[index].1)분").font(.caption2.monospacedDigit()).frame(minWidth: 36, alignment: .trailing)
                }
            }
            Text("흰 선: 최소 체류 \(assessment.needed)분").font(.caption2).foregroundStyle(.secondary)
        }.padding(10).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
    }

    private var budgetBar: some View {
        let required = assessment.out + assessment.waiting + assessment.needed + assessment.back + session.buffer
        let scale = max(1, max(required, session.window.minutes))
        let segments: [(Color, Int)] = [(.cyan, assessment.out), (.orange, assessment.waiting),
                                         (accent, assessment.needed), (.yellow, assessment.back),
                                         (.gray, session.buffer)]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("최소 필요 \(required)분")
                Spacer()
                Text("예산 \(session.window.minutes)분")
            }.font(.caption.bold()).monospacedDigit()
            GeometryReader { size in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.09))
                    HStack(spacing: 0) {
                        ForEach(segments.indices, id: \.self) { i in
                            Rectangle().fill(segments[i].0)
                                .frame(width: size.size.width * Double(segments[i].1) / Double(scale))
                        }
                        Spacer(minLength: 0)
                    }.clipShape(Capsule())
                    Rectangle().fill(.white).frame(width: 2)
                        .offset(x: max(0, size.size.width * Double(session.window.minutes) / Double(scale) - 2))
                }
            }.frame(height: 12)
            Text("이동 · 대기 · 최소 체류 · 복귀 · 여유").font(.caption2).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }

    private var incidentButtons: some View {
        ForEach(RehearsalIncident.allCases, id: \.self) { item in
            Button { delays[keyPath: item.key].toggle() } label: {
                Label(item.rawValue, systemImage: delays[keyPath: item.key] ? "checkmark.circle.fill" : "circle")
                    .font(.caption.bold()).frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 4)
                    .background(delays[keyPath: item.key] ? accent.opacity(0.22) : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(delays[keyPath: item.key] ? accent : .white)
            }.buttonStyle(.plain).accessibilityAddTraits(delays[keyPath: item.key] ? .isSelected : [])
        }
    }

    private func stat(_ name: String, _ minutes: Int, _ color: Color, unit: String = "분") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text("\(minutes)\(unit)").font(.headline.monospacedDigit()).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RouteOverview: View {
    let path: RehearsalPath
    let markers: [RehearsalPath.Marker]
    let progress: Double
    let accent: Color
    var landmarks: [RehearsalLandmark] = []
    var guideStops: [RehearsalGuideStop] = []
    var reviewedGuideIDs: Set<String> = []

    var body: some View {
        Canvas { context, size in
            let points = path.displayPoints
            let bounds = path.points + landmarks.map(\.point)
            let minX = bounds.map(\.x).min() ?? 0, maxX = bounds.map(\.x).max() ?? 0
            let minZ = bounds.map(\.z).min() ?? 0, maxZ = bounds.map(\.z).max() ?? 0
            let scale = min(max(1, size.width - 24) / max(1, maxX - minX),
                            max(1, size.height - 24) / max(1, maxZ - minZ))
            func project(_ p: RehearsalPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + (p.x - (minX + maxX) / 2) * scale,
                        y: size.height / 2 + (p.z - (minZ + maxZ) / 2) * scale)
            }
            func dot(_ point: CGPoint, _ radius: Double, _ color: Color) {
                context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                    width: radius * 2, height: radius * 2)), with: .color(color))
            }
            var trace = Path()
            trace.addLines(points.map(project))
            context.stroke(trace, with: .color(accent.opacity(0.35)),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            var walked = Path()
            let passed = path.prefixPoints(at: progress).map(project)
            if let first = passed.first {
                walked.move(to: first)
                for point in passed.dropFirst() { walked.addLine(to: point) }
                walked.addLine(to: project(path.location(at: progress)))
                context.stroke(walked, with: .color(accent), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            if guideStops.isEmpty {
                for marker in markers {
                    let point = project(path.location(at: marker.fraction))
                    dot(point, marker.kind == .start || marker.kind == .end ? 4 : 2.5,
                        marker.fraction <= progress ? accent : .white.opacity(0.72))
                }
            } else {
                for stop in guideStops {
                    dot(project(path.location(at: stop.fraction)), 3.5,
                        reviewedGuideIDs.contains(stop.id) ? accent : .yellow)
                }
            }
            for landmark in landmarks {
                dot(project(landmark.point), 3.5, .yellow)
            }
            let current = project(path.location(at: progress))
            dot(current, 7, .white)
            dot(current, 4, accent)
        }.background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Compare all four Apple polyline traces in a single physical reference frame.
private struct SharedRouteComparison: View {
    let currentOut, currentBack: [RehearsalPoint]
    let alternative: RehearsalAlignedPaths

    var body: some View {
        Canvas { context, size in
            let all = currentOut + currentBack + alternative.points
            let x0 = all.map(\.x).min() ?? 0, x1 = all.map(\.x).max() ?? 0
            let z0 = all.map(\.z).min() ?? 0, z1 = all.map(\.z).max() ?? 0
            let scale = min(max(1, size.width - 24) / max(1, x1 - x0),
                            max(1, size.height - 24) / max(1, z1 - z0))
            func project(_ p: RehearsalPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + (p.x - (x0 + x1) / 2) * scale,
                        y: size.height / 2 + (p.z - (z0 + z1) / 2) * scale)
            }
            func trace(_ points: [RehearsalPoint], color: Color, dashed: Bool) {
                guard points.count >= 2 else { return }
                var line = Path()
                line.addLines(points.map(project))
                context.stroke(line, with: .color(color),
                               style: StrokeStyle(lineWidth: dashed ? 2.4 : 3.5, lineCap: .round,
                                                  lineJoin: .round, dash: dashed ? [3, 4] : []))
            }
            func endpoint(_ p: RehearsalPoint?, color: Color) {
                guard let p else { return }
                let q = project(p)
                context.fill(Path(ellipseIn: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)), with: .color(color))
            }
            trace(currentOut, color: .teal, dashed: false)
            trace(alternative.outbound, color: .orange, dashed: false)
            trace(currentBack, color: .cyan, dashed: true)
            trace(alternative.inbound, color: .yellow, dashed: true)
            endpoint(currentOut.first, color: .white)
            endpoint(currentOut.last, color: .teal)
            endpoint(alternative.outbound.last, color: .orange)
        }.background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A small, original three-dimensional route stage; not an imitation of a street or a map.
private struct RehearsalScene: UIViewRepresentable {
    let route: RehearsalRoute
    let leg: RehearsalLeg
    let progress: Double
    let cameraMode: RehearsalCamera
    let lighting: RehearsalLighting
    let showLandmarks: Bool
    let showBackdrop: Bool
    let look: RehearsalLook
    let playing: Bool
    let guided: Bool
    let guideFraction: Double?
    let quality: RehearsalQuality
    let reduceMotion: Bool
    let comparison: RehearsalAlignedPaths?
    let scenarioActive: Bool
    let scenarioKind: RehearsalScenario?

    func makeCoordinator() -> Stage { Stage(route: route) }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 30
        view.rendersContinuously = false
        view.allowsCameraControl = false
        return view
    }
    func updateUIView(_ view: SCNView, context: Context) {
        if view.rendersContinuously != playing { view.rendersContinuously = playing }
        let aa: SCNAntialiasingMode = quality == .detailed ? .multisampling2X : .none
        if view.antialiasingMode != aa { view.antialiasingMode = aa }
        let fps = quality == .detailed ? 30 : 24
        if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }
        context.coordinator.update(leg: leg, progress: progress, mode: cameraMode,
                                   lighting: lighting, showLandmarks: showLandmarks,
                                   showBackdrop: showBackdrop, look: look, playing: playing,
                                   guided: guided, guideFraction: guideFraction, quality: quality,
                                   reduceMotion: reduceMotion, comparison: comparison, scenarioActive: scenarioActive,
                                   scenarioKind: scenarioKind,
                                   viewportAspect: view.bounds.height > 0 ? Double(view.bounds.width / view.bounds.height) : 0.85)
    }

    final class Stage {
        let scene = SCNScene()
        let camera = SCNNode()
        private let avatar = SCNNode()
        private let avatarRig = SCNNode()
        private let overviewOut = SCNNode()
        private let overviewBack = SCNNode()
        private let comparisonRoot = SCNNode()
        private let scenarioHalo = SCNNode()
        private var scenarioSigns: [RehearsalScenario: SCNNode] = [:]
        private var comparisonKey: String?
        private var comparisonLeg: RehearsalLeg?
        private var comparisonFrame: RehearsalOverviewFrame?
        private var windowNodes: [SCNNode] = []
        private let glassMaterial = SCNMaterial()
        private var walkCycle = RehearsalWalkCycle()
        private var arms: [SCNNode] = []
        private var legs: [SCNNode] = []
        private var currentQuality: RehearsalQuality?
        private let route: RehearsalRoute
        private let outward = SCNNode()
        private let returning = SCNNode()
        private let outwardPOI = SCNNode()
        private let returnPOI = SCNNode()
        private let outwardBackdrop = SCNNode()
        private let returnBackdrop = SCNNode()
        private struct Volume {
            let node: SCNNode
            let ring: [RehearsalPoint]
            let leg: RehearsalLeg
            let bounds: RehearsalBounds
            var hold = RehearsalOcclusionHold()
        }
        private var volumes: [Volume] = []
        private struct FrameState: Equatable {
            let leg: RehearsalLeg
            let progress: Double
            let mode: RehearsalCamera
            let lighting: RehearsalLighting
            let showLandmarks, showBackdrop: Bool
            let look: RehearsalLook
            let playing: Bool
            let guided: Bool
            let guideFraction: Double?
            let quality: RehearsalQuality
            let reduceMotion: Bool
            let comparisonKey: String?
            let scenarioActive: Bool
            let scenarioKind: RehearsalScenario?
            let viewportAspect: Double
        }
        private var lastFrame: FrameState?
        private var lastUpdateTime: Double?
        private var cameraHeading = RehearsalHeadingFollower()
        private var avatarHeading = RehearsalHeadingFollower()
        private let focusHalo = SCNNode()
        private let nextHalo = SCNNode()
        private let ground = SCNFloor()
        private let ambient = SCNNode()
        private let sun = SCNNode()
        private var currentLighting: RehearsalLighting?

        init(route: RehearsalRoute) {
            self.route = route
            scene.background.contents = UIColor(red: 0.075, green: 0.13, blue: 0.19, alpha: 1)
            scene.fogColor = UIColor(red: 0.075, green: 0.13, blue: 0.19, alpha: 1)
            scene.fogStartDistance = 40
            scene.fogEndDistance = 130
            camera.camera = SCNCamera()
            camera.camera?.zFar = 250
            camera.camera?.fieldOfView = 68
            scene.rootNode.addChildNode(camera)
            ground.reflectivity = 0
            material(ground, UIColor(red: 0.10, green: 0.17, blue: 0.22, alpha: 1))
            scene.rootNode.addChildNode(SCNNode(geometry: ground))
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 850
            scene.rootNode.addChildNode(ambient)
            sun.light = SCNLight()
            sun.light?.type = .directional
            sun.light?.intensity = 650
            sun.eulerAngles = SCNVector3(-0.8, 0.5, 0)
            scene.rootNode.addChildNode(sun)

            glassMaterial.isDoubleSided = true
            glassMaterial.lightingModel = .constant
            glassMaterial.diffuse.contents = UIColor(red: 0.32, green: 0.49, blue: 0.56, alpha: 1)
            draw(route.outbound, markers: route.outwardMarkers, into: outward, tint: UIColor.systemTeal)
            draw(route.inbound, markers: route.returnMarkers, into: returning, tint: UIColor.systemOrange)
            scene.rootNode.addChildNode(outward)
            scene.rootNode.addChildNode(returning)
            drawOverviewRoute(route.outbound, frame: route.outwardOverview, color: .systemTeal, group: overviewOut)
            drawOverviewRoute(route.inbound, frame: route.returnOverview, color: .systemTeal, group: overviewBack)
            scene.rootNode.addChildNode(overviewOut)
            scene.rootNode.addChildNode(overviewBack)
            scene.rootNode.addChildNode(comparisonRoot)
            drawLandmarks(route.outwardLandmarks, into: outwardPOI)
            drawLandmarks(route.returnLandmarks, into: returnPOI)
            scene.rootNode.addChildNode(outwardPOI)
            scene.rootNode.addChildNode(returnPOI)
            if route.outwardGeometry.hasData { drawStreet(route.outwardGeometry, leg: .outbound, in: outwardBackdrop) }
            if route.returnGeometry.hasData { drawStreet(route.returnGeometry, leg: .inbound, in: returnBackdrop) }
            scene.rootNode.addChildNode(outwardBackdrop)
            scene.rootNode.addChildNode(returnBackdrop)
            drawAvatar()
            scene.rootNode.addChildNode(avatar)
            let focus = SCNTorus(ringRadius: 0.95, pipeRadius: 0.055)
            material(focus, .systemTeal)
            focus.firstMaterial?.lightingModel = .constant
            focusHalo.geometry = focus
            scene.rootNode.addChildNode(focusHalo)
            let upcoming = SCNTorus(ringRadius: 1.15, pipeRadius: 0.075)
            material(upcoming, .systemYellow)
            upcoming.firstMaterial?.lightingModel = .constant
            nextHalo.geometry = upcoming
            scene.rootNode.addChildNode(nextHalo)
            let warning = SCNTorus(ringRadius: 1.6, pipeRadius: 0.12)
            material(warning, .systemOrange); warning.firstMaterial?.lightingModel = .constant
            scenarioHalo.geometry = warning
            scene.rootNode.addChildNode(scenarioHalo)
            for item in RehearsalScenario.allCases {
                let sign = scenarioSign(item)
                sign.isHidden = true
                scenarioSigns[item] = sign
                scene.rootNode.addChildNode(sign)
            }
            update(leg: .outbound, progress: 0, mode: route.outwardGeometry.hasData ? .overview : .wide,
                   lighting: .day, showLandmarks: false, showBackdrop: true, look: RehearsalLook(), playing: false)
        }

        private func material(_ geometry: SCNGeometry, _ color: UIColor) {
            let m = SCNMaterial()
            m.diffuse.contents = color
            m.roughness.contents = 0.8
            geometry.materials = [m]
        }

        /// Floating training marker, not a modeled real storefront, queue or traffic sign.
        private func scenarioSign(_ item: RehearsalScenario) -> SCNNode {
            let plane = SCNPlane(width: 4.7, height: 1.40)
            let texture = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 152)).image { _ in
                UIColor(red: 0.21, green: 0.13, blue: 0.08, alpha: 0.96).setFill()
                UIBezierPath(roundedRect: CGRect(x: 2, y: 2, width: 508, height: 148), cornerRadius: 19).fill()
                UIColor.systemOrange.setFill()
                UIBezierPath(roundedRect: CGRect(x: 15, y: 15, width: 12, height: 122), cornerRadius: 6).fill()
                (("가상 · " + item.rawValue) as NSString).draw(in: CGRect(x: 42, y: 24, width: 449, height: 51),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: UIColor.systemOrange])
                ("실제 발생 여부 미확인" as NSString).draw(in: CGRect(x: 42, y: 86, width: 449, height: 41),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: UIColor.white])
            }
            let material = SCNMaterial()
            material.diffuse.contents = texture
            material.lightingModel = .constant
            material.isDoubleSided = true
            plane.materials = [material]
            let node = SCNNode(geometry: plane)
            node.constraints = [SCNBillboardConstraint()]
            return node
        }

        private func drawAvatar() {
            let jacket = UIColor(red: 0.16, green: 0.66, blue: 0.62, alpha: 1)
            let pants = UIColor(red: 0.16, green: 0.23, blue: 0.30, alpha: 1)
            let skin = UIColor(red: 0.92, green: 0.76, blue: 0.59, alpha: 1)
            func part(_ geometry: SCNGeometry, color: UIColor, at position: SCNVector3, parent: SCNNode) -> SCNNode {
                material(geometry, color)
                let node = SCNNode(geometry: geometry)
                node.position = position
                parent.addChildNode(node)
                return node
            }
            avatar.addChildNode(avatarRig)
            _ = part(SCNBox(width: 0.57, height: 0.58, length: 0.32, chamferRadius: 0.12),
                     color: jacket, at: SCNVector3(0, 1.03, 0), parent: avatarRig)
            _ = part(SCNSphere(radius: 0.255), color: skin, at: SCNVector3(0, 1.56, -0.015), parent: avatarRig)
            let hair = part(SCNSphere(radius: 0.257), color: UIColor(red: 0.16, green: 0.12, blue: 0.12, alpha: 1),
                            at: SCNVector3(0, 1.66, 0.045), parent: avatarRig)
            hair.scale = SCNVector3(1, 0.62, 0.93)
            _ = part(SCNBox(width: 0.45, height: 0.49, length: 0.23, chamferRadius: 0.08),
                     color: .systemOrange, at: SCNVector3(0, 1.01, 0.25), parent: avatarRig)
            for side: Float in [-1, 1] {
                // Pivot at shoulder and hip; geometry extends below each joint.
                let arm = SCNNode(); arm.position = SCNVector3(side * 0.37, 1.24, 0)
                avatarRig.addChildNode(arm)
                _ = part(SCNCapsule(capRadius: 0.105, height: 0.45), color: jacket,
                         at: SCNVector3(0, -0.19, 0), parent: arm)
                _ = part(SCNSphere(radius: 0.09), color: skin, at: SCNVector3(0, -0.40, 0), parent: arm)
                arms.append(arm)
                let leg = SCNNode(); leg.position = SCNVector3(side * 0.145, 0.77, 0)
                avatarRig.addChildNode(leg)
                _ = part(SCNBox(width: 0.23, height: 0.59, length: 0.23, chamferRadius: 0.06),
                         color: pants, at: SCNVector3(0, -0.29, 0), parent: leg)
                _ = part(SCNBox(width: 0.25, height: 0.17, length: 0.37, chamferRadius: 0.045),
                         color: .white, at: SCNVector3(0, -0.67, -0.04), parent: leg)
                legs.append(leg)
            }
        }

        private func facadeNode(_ panels: [RehearsalFacade.Panel]) -> SCNNode {
            var vertices: [SCNVector3] = []
            var indices: [Int32] = []
            for panel in panels {
                let i = Int32(vertices.count)
                vertices += [SCNVector3(Float(panel.a.x), Float(panel.bottom), Float(panel.a.z)),
                             SCNVector3(Float(panel.b.x), Float(panel.bottom), Float(panel.b.z)),
                             SCNVector3(Float(panel.a.x), Float(panel.top), Float(panel.a.z)),
                             SCNVector3(Float(panel.b.x), Float(panel.top), Float(panel.b.z))]
                indices += [i, i+1, i+2, i+2, i+1, i+3]
            }
            guard !vertices.isEmpty else { return SCNNode() }
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                       elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            geometry.materials = [glassMaterial]
            return SCNNode(geometry: geometry)
        }

        private func styledMass(_ building: RehearsalStreetGeometry.Building, shape: SCNShape) {
            let palette: [UIColor] = [
                UIColor(red: 0.78, green: 0.72, blue: 0.61, alpha: 1),
                UIColor(red: 0.49, green: 0.66, blue: 0.69, alpha: 1),
                UIColor(red: 0.76, green: 0.56, blue: 0.47, alpha: 1),
                UIColor(red: 0.72, green: 0.75, blue: 0.71, alpha: 1),
                UIColor(red: 0.61, green: 0.61, blue: 0.73, alpha: 1)
            ]
            let wall = SCNMaterial()
            wall.diffuse.contents = palette[RehearsalFacade.palette(building.id)]
            wall.roughness.contents = 0.90
            let roof = SCNMaterial()
            roof.diffuse.contents = UIColor(red: 0.33, green: 0.43, blue: 0.47, alpha: 1)
            roof.roughness.contents = 0.93
            shape.materials = [roof, roof, wall]
        }

        private func drawOverviewRoute(_ path: RehearsalPath, frame: RehearsalOverviewFrame,
                                       color: UIColor, group: SCNNode) {
            let width = min(12, max(2.4, frame.radius * 0.024))
            group.addChildNode(stroke([path.points], width: width, y: 0.22, color: color))
            let radius = CGFloat(min(4.5, max(1.15, frame.radius * 0.010)))
            for (fraction, tint) in [(0.0, UIColor.white), (1.0, color)] {
                let p = path.location(at: fraction)
                let node = SCNNode(geometry: SCNSphere(radius: radius))
                if let geometry = node.geometry { material(geometry, tint); geometry.firstMaterial?.lightingModel = .constant }
                node.position = SCNVector3(Float(p.x), Float(radius), Float(p.z))
                group.addChildNode(node)
            }
        }

        /// Keep dash phase continuous across original vertices; never replace a bend with a chord.
        private func dashed(_ points: [RehearsalPoint], unit: Double) -> [[RehearsalPoint]] {
            var strips: [[RehearsalPoint]] = []
            var phase = 0.0
            for (a, b) in zip(points, points.dropFirst()) {
                let length = a.distance(to: b)
                guard length > 0.001 else { continue }
                var taken = 0.0
                while taken < length {
                    let cycle = phase.truncatingRemainder(dividingBy: unit * 2)
                    let visible = cycle < unit
                    let remaining = (visible ? unit : unit * 2) - cycle
                    let amount = min(length - taken, max(0.0001, remaining))
                    if visible {
                        strips.append([a.interpolated(to: b, at: taken / length),
                                       a.interpolated(to: b, at: (taken + amount) / length)])
                    }
                    taken += amount
                    phase += amount
                }
            }
            return strips
        }

        private func prepareComparison(_ value: RehearsalAlignedPaths?, leg: RehearsalLeg) {
            guard comparisonKey != value?.id || comparisonLeg != leg else { return }
            comparisonKey = value?.id
            comparisonLeg = leg
            comparisonRoot.childNodes.forEach { $0.removeFromParentNode() }
            comparisonFrame = nil
            guard let value else { return }
            let geometry = leg == .outbound ? route.outwardGeometry : route.returnGeometry
            let all = route.outbound.points + route.inbound.points + value.points + geometry.buildings.flatMap(\.ring)
            let frame = RehearsalOverviewFrame(points: all, buildingHeight: geometry.buildings.map(\.height).max() ?? 0)
            comparisonFrame = frame
            let width = min(12, max(2.4, frame.radius * 0.024))
            // Elevated schematic traces; positions are all in the current route's true map-point frame.
            comparisonRoot.addChildNode(stroke([route.outbound.points], width: width, y: 0.22, color: .systemTeal))
            comparisonRoot.addChildNode(stroke([value.outbound], width: width * 0.76, y: 0.28, color: .systemOrange))
            let unit = max(2.5, frame.radius * 0.017)
            comparisonRoot.addChildNode(stroke(dashed(route.inbound.points, unit: unit),
                                               width: width * 0.55, y: 0.33, color: .systemCyan))
            comparisonRoot.addChildNode(stroke(dashed(value.inbound, unit: unit),
                                               width: width * 0.55, y: 0.39, color: .systemYellow))
            let radius = CGFloat(min(4.5, max(1.2, width / 2)))
            for (point, tint) in [(route.outbound.points.first, UIColor.white),
                                  (route.outbound.points.last, UIColor.systemTeal),
                                  (value.outbound.last, UIColor.systemOrange)] {
                guard let point else { continue }
                let geom = SCNSphere(radius: radius); material(geom, tint)
                geom.firstMaterial?.lightingModel = .constant
                let node = SCNNode(geometry: geom); node.position = SCNVector3(Float(point.x), Float(radius), Float(point.z))
                comparisonRoot.addChildNode(node)
            }
        }

        /// Compact strip mesh with every original segment. Width is a symbolic stroke, not road width.
        private func stroke(_ strips: [[RehearsalPoint]], width: Double, y: Double, color: UIColor) -> SCNNode {
            var vertices: [SCNVector3] = []
            var indices: [Int32] = []
            for points in strips {
                for (a, b) in zip(points, points.dropFirst()) {
                    let length = a.distance(to: b)
                    guard length > 0.001 else { continue }
                    let nx = -(b.z - a.z) / length * width / 2
                    let nz = (b.x - a.x) / length * width / 2
                    let base = Int32(vertices.count)
                    vertices += [SCNVector3(Float(a.x + nx), Float(y), Float(a.z + nz)),
                                 SCNVector3(Float(a.x - nx), Float(y), Float(a.z - nz)),
                                 SCNVector3(Float(b.x + nx), Float(y), Float(b.z + nz)),
                                 SCNVector3(Float(b.x - nx), Float(y), Float(b.z - nz))]
                    indices += [base, base + 1, base + 2, base + 2, base + 1, base + 3]
                }
            }
            guard !vertices.isEmpty else { return SCNNode() }
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                       elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.lightingModel = .constant
            material.isDoubleSided = true
            geometry.materials = [material]
            return SCNNode(geometry: geometry)
        }

        private func draw(_ path: RehearsalPath, markers: [RehearsalPath.Marker], into group: SCNNode, tint: UIColor) {
            // The bright line always uses the full Apple polyline, including short bends.
            group.addChildNode(stroke([path.points], width: 1.6, y: 0.075, color: tint.withAlphaComponent(0.55)))
            group.addChildNode(stroke([path.points], width: 0.55, y: 0.095, color: tint))
            let count = min(55, max(1, Int(path.length / 12)))
            var arrows: [[RehearsalPoint]] = []
            for i in 1...count {
                let fraction = Double(i) / Double(count + 1), p = path.location(at: fraction)
                let direction = path.facing(at: fraction)
                let dx = direction.to.x - direction.from.x, dz = direction.to.z - direction.from.z
                let length = max(0.0001, hypot(dx, dz)), x = dx / length, z = dz / length
                arrows.append([.init(x: p.x - x * 0.65 - z * 0.55, z: p.z - z * 0.65 + x * 0.55),
                               .init(x: p.x + x * 0.35, z: p.z + z * 0.35),
                               .init(x: p.x - x * 0.65 + z * 0.55, z: p.z - z * 0.65 - x * 0.55)])
            }
            group.addChildNode(stroke(arrows, width: 0.19, y: 0.12, color: .white))
            // Flat endpoint symbols, no fictional gates or roadside posts.
            for marker in markers where marker.kind == .start || marker.kind == .end {
                let p = path.location(at: marker.fraction)
                let disc = SCNCylinder(radius: 0.85, height: 0.055)
                material(disc, marker.kind == .start ? .white : tint)
                let node = SCNNode(geometry: disc)
                node.position = SCNVector3(Float(p.x), 0.12, Float(p.z))
                group.addChildNode(node)
            }
        }

        /// Symbolic signs at published coordinates; no building meshes or inferred doors.
        private func drawLandmarks(_ landmarks: [RehearsalLandmark], into group: SCNNode) {
            for landmark in landmarks {
                let marker = SCNNode()
                marker.position = SCNVector3(Float(landmark.point.x), 0, Float(landmark.point.z))
                let dot = SCNCylinder(radius: 0.35, height: 0.08)
                material(dot, .systemYellow)
                let footprint = SCNNode(geometry: dot); footprint.position.y = 0.08
                marker.addChildNode(footprint)
                // Elevated floating reference signs keep the walking lane free of false obstacles.
                let plane = SCNPlane(width: 4.8, height: 1.45)
                let image = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 155)).image { _ in
                    UIColor(red: 0.10, green: 0.18, blue: 0.23, alpha: 0.95).setFill()
                    UIBezierPath(roundedRect: CGRect(x: 3, y: 3, width: 506, height: 149), cornerRadius: 20).fill()
                    UIColor.systemYellow.setFill()
                    UIBezierPath(roundedRect: CGRect(x: 14, y: 14, width: 12, height: 127), cornerRadius: 6).fill()
                    let font = UIFont.systemFont(ofSize: 34, weight: .bold)
                    let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
                    (landmark.name as NSString).draw(in: CGRect(x: 39, y: 18, width: 451, height: 49),
                        withAttributes: [.font: font, .foregroundColor: UIColor.white, .paragraphStyle: paragraph])
                    let category = landmark.records.first?.category ?? "참고 장소"
                    let suffix = landmark.records.count > 1 ? " · 외 \(landmark.records.count - 1)" : ""
                    ("\(category)\(suffix) · 참고 좌표" as NSString).draw(in: CGRect(x: 39, y: 79, width: 451, height: 41),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 25, weight: .medium),
                                         .foregroundColor: UIColor.systemYellow, .paragraphStyle: paragraph])
                }
                let mat = SCNMaterial(); mat.diffuse.contents = image; mat.isDoubleSided = true
                mat.lightingModel = .constant; plane.materials = [mat]
                let sign = SCNNode(geometry: plane); sign.position.y = 4
                sign.constraints = [SCNBillboardConstraint()]
                marker.addChildNode(sign)
                group.addChildNode(marker)
            }
        }

        private func drawStreet(_ data: RehearsalStreetGeometry, leg: RehearsalLeg, in group: SCNNode) {
            let staticGroup = SCNNode()
            // Separate muted OSM centerlines, never a replacement for the Apple route.
            let roads = data.lines.filter { $0.reference == "road" }.map(\.points)
            let ways = data.lines.filter { $0.reference == "path" }.map(\.points)
            staticGroup.addChildNode(stroke(roads, width: 2.1, y: 0.022, color: UIColor(red: 0.26, green: 0.32, blue: 0.36, alpha: 0.95)))
            staticGroup.addChildNode(stroke(roads, width: 0.75, y: 0.027, color: UIColor(white: 0.69, alpha: 0.75)))
            staticGroup.addChildNode(stroke(ways, width: 0.48, y: 0.035, color: UIColor(red: 0.50, green: 0.68, blue: 0.67, alpha: 0.85)))
            for building in data.buildings {
                let ring = building.ring
                // Every footprint stays visible even if its volume is hidden for camera comfort.
                staticGroup.addChildNode(stroke([ring + [ring[0]]], width: 0.20, y: 0.052,
                                                color: UIColor(red: 0.52, green: 0.75, blue: 0.82, alpha: 0.65)))
                if building.outlineOnly { continue }
                // True footprint coordinates on the ground; neutral extrusions are not building facades.
                let x = ring.map(\.x).reduce(0, +) / Double(ring.count)
                let z = ring.map(\.z).reduce(0, +) / Double(ring.count)
                let polygon = UIBezierPath()
                polygon.move(to: CGPoint(x: ring[0].x - x, y: z - ring[0].z))
                for p in ring.dropFirst() { polygon.addLine(to: CGPoint(x: p.x - x, y: z - p.z)) }
                polygon.close()
                let form = SCNShape(path: polygon, extrusionDepth: CGFloat(building.height))
                form.chamferRadius = 0
                styledMass(building, shape: form)
                let volume = SCNNode()
                let node = SCNNode(geometry: form)
                node.eulerAngles.x = -.pi / 2
                node.position = SCNVector3(Float(x), Float(building.height / 2), Float(z))
                volume.addChildNode(node)
                let windows = facadeNode(RehearsalFacade.panels(ring: ring, height: building.height))
                volume.addChildNode(windows)
                windowNodes.append(windows)
                group.addChildNode(volume)
                volumes.append(Volume(node: volume, ring: ring, leg: leg, bounds: RehearsalBounds(ring)))
            }
            group.addChildNode(staticGroup.flattenedClone())
            // Tagged features are abstract markers, never traffic control or a step count.
            for feature in data.features {
                if feature.kind == "steps" {
                    for (a, b) in RehearsalStreetGeometry.edges(feature.points, closed: false) {
                        let length = a.distance(to: b)
                        guard length > 0.01 else { continue }
                        let strip = SCNBox(width: 0.32, height: 0.035, length: CGFloat(length), chamferRadius: 0)
                        material(strip, .systemPurple)
                        let line = SCNNode(geometry: strip)
                        line.position = SCNVector3(Float((a.x + b.x) / 2), 0.15, Float((a.z + b.z) / 2))
                        line.eulerAngles.y = Float(atan2(b.x - a.x, b.z - a.z))
                        group.addChildNode(line)
                    }
                }
                // Small ground reference dot; the nearby feature panel names the next feature.
                let p = feature.points[feature.points.count / 2]
                let tint: UIColor = feature.kind == "steps" ? .systemPurple : feature.kind == "entrance" ? .systemBlue : .systemPink
                let dot = SCNCylinder(radius: 0.38, height: 0.06)
                material(dot, tint)
                let node = SCNNode(geometry: dot)
                node.position = SCNVector3(Float(p.x), 0.13, Float(p.z))
                group.addChildNode(node)
            }
        }

        private func applyLighting(_ value: RehearsalLighting) {
            guard currentLighting != value else { return }
            currentLighting = value
            let sky: UIColor, floor: UIColor, color: UIColor
            let ambientIntensity: CGFloat, sunIntensity: CGFloat
            switch value {
            case .day:
                sky = UIColor(red: 0.63, green: 0.79, blue: 0.86, alpha: 1)
                floor = UIColor(red: 0.31, green: 0.40, blue: 0.43, alpha: 1)
                color = .white; ambientIntensity = 760; sunIntensity = 1050
                glassMaterial.diffuse.contents = UIColor(red: 0.25, green: 0.43, blue: 0.54, alpha: 1)
            case .dusk:
                sky = UIColor(red: 0.52, green: 0.30, blue: 0.38, alpha: 1)
                floor = UIColor(red: 0.22, green: 0.23, blue: 0.29, alpha: 1)
                color = UIColor(red: 1, green: 0.70, blue: 0.48, alpha: 1)
                ambientIntensity = 650; sunIntensity = 680
                glassMaterial.diffuse.contents = UIColor(red: 1.0, green: 0.78, blue: 0.44, alpha: 1)
            case .night:
                sky = UIColor(red: 0.035, green: 0.07, blue: 0.17, alpha: 1)
                floor = UIColor(red: 0.10, green: 0.14, blue: 0.23, alpha: 1)
                color = UIColor(red: 0.62, green: 0.76, blue: 1, alpha: 1)
                ambientIntensity = 460; sunIntensity = 350
                glassMaterial.diffuse.contents = UIColor(red: 1.0, green: 0.76, blue: 0.38, alpha: 1)
            }
            scene.background.contents = sky; scene.fogColor = sky
            material(ground, floor)
            ambient.light?.intensity = ambientIntensity
            sun.light?.intensity = sunIntensity; sun.light?.color = color
        }

        func update(leg: RehearsalLeg, progress: Double, mode: RehearsalCamera,
                    lighting: RehearsalLighting, showLandmarks: Bool, showBackdrop: Bool, look: RehearsalLook, playing: Bool,
                    guided: Bool = false, guideFraction: Double? = nil, quality: RehearsalQuality = .detailed,
                    reduceMotion: Bool = false, comparison: RehearsalAlignedPaths? = nil, scenarioActive: Bool = false,
                    scenarioKind: RehearsalScenario? = nil, viewportAspect: Double = 0.85) {
            let frame = FrameState(leg: leg, progress: progress, mode: mode, lighting: lighting,
                                   showLandmarks: showLandmarks, showBackdrop: showBackdrop, look: look, playing: playing,
                                   guided: guided, guideFraction: guideFraction, quality: quality, reduceMotion: reduceMotion,
                                   comparisonKey: comparison?.id, scenarioActive: scenarioActive, scenarioKind: scenarioKind,
                                   viewportAspect: viewportAspect)
            guard lastFrame != frame else { return }
            let previous = lastFrame
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = lastUpdateTime.map { now - $0 } ?? 0
            lastUpdateTime = now
            lastFrame = frame
            applyLighting(lighting)
            if currentQuality != quality {
                currentQuality = quality
                for node in windowNodes { node.isHidden = quality == .lite }
            }
            prepareComparison(comparison, leg: leg)
            let overview = mode == .overview
            let comparing = overview && comparison != nil
            overviewOut.isHidden = !overview || comparing || leg != .outbound
            overviewBack.isHidden = !overview || comparing || leg != .inbound
            comparisonRoot.isHidden = !comparing
            outwardBackdrop.isHidden = !showBackdrop || leg != .outbound
            returnBackdrop.isHidden = !showBackdrop || leg != .inbound
            outwardPOI.isHidden = !showLandmarks || leg != .outbound
            returnPOI.isHidden = !showLandmarks || leg != .inbound
            let path = leg == .outbound ? route.outbound : route.inbound
            outward.isHidden = overview || leg != .outbound
            returning.isHidden = overview || leg != .inbound
            let p = path.location(at: progress)
            let continuous = playing && previous?.playing == true && previous?.leg == leg && previous?.mode == mode &&
                previous?.look == look && progress >= (previous?.progress ?? progress) &&
                abs(progress - (previous?.progress ?? progress)) * path.length <= 3
            let facing = path.facing(at: progress)
            let dx = facing.to.x - facing.from.x, dz = facing.to.z - facing.from.z
            let length = max(0.0001, hypot(dx, dz))
            let x = dx / length, z = dz / length
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            avatar.position = SCNVector3(Float(p.x), 0, Float(p.z))
            avatar.eulerAngles.y = Float(avatarHeading.update(target: atan2(-x, -z), elapsed: elapsed, continuous: continuous))
            avatar.isHidden = mode == .eyes || overview
            focusHalo.position = SCNVector3(Float(p.x), 0.18, Float(p.z))
            focusHalo.isHidden = mode == .eyes || overview
            scenarioHalo.position = SCNVector3(Float(p.x), 0.26, Float(p.z))
            scenarioHalo.isHidden = !scenarioActive || overview
            for (kind, sign) in scenarioSigns {
                sign.isHidden = !scenarioActive || overview || scenarioKind != kind
                if !sign.isHidden { sign.position = SCNVector3(Float(p.x), 3.35, Float(p.z)) }
            }
            let markerSet = leg == .outbound ? route.outwardMarkers : route.returnMarkers
            if let fraction = guided ? guideFraction : path.nextMarker(at: progress, in: markerSet)?.fraction {
                let next = path.location(at: fraction)
                nextHalo.position = SCNVector3(Float(next.x), 0.18, Float(next.z))
                nextHalo.isHidden = overview
            } else { nextHalo.isHidden = true }
            let cycle = walkCycle.advance(elapsed: elapsed, walking: playing && !overview && !reduceMotion)
            avatarRig.position.y = Float(cycle.bob)
            for i in legs.indices {
                let swing = Float(i == 0 ? cycle.swing : -cycle.swing)
                legs[i].eulerAngles.x = swing
                arms[i].eulerAngles.x = -swing * 0.82
            }
            let reference = mode == .wide ? path.comfortFacing(at: progress) : facing
            let fx = reference.to.x - reference.from.x, fz = reference.to.z - reference.from.z
            let magnitude = max(0.0001, hypot(fx, fz))
            let desiredGaze = look.direction(for: .init(x: fx / magnitude, z: fz / magnitude))
            let heading = cameraHeading.update(target: atan2(desiredGaze.z, desiredGaze.x), elapsed: elapsed, continuous: continuous)
            let gaze = RehearsalPoint(x: cos(heading), z: sin(heading))
            let back: Double = mode == .wide ? 18 : mode == .follow ? 8 : 0
            let normalHeight: Double = mode == .wide ? min(19, max(8, 13 - look.slope * 12)) : mode == .follow ? 4.2 : 1.65
            let ahead: Double = mode == .wide ? 10 : 7.5
            var targetHeight = mode == .wide ? 1.2 : max(0.5, 1.55 + look.slope * (back + ahead))
            var eye = RehearsalPoint(x: p.x - gaze.x * back, z: p.z - gaze.z * back)
            var target = RehearsalPoint(x: p.x + gaze.x * ahead, z: p.z + gaze.z * ahead)
            var height = normalHeight
            var far = 250.0
            if overview {
                let bounds = comparisonFrame ?? (leg == .outbound ? route.outwardOverview : route.returnOverview)
                let azimuth = (45 + look.yaw) * Double.pi / 180
                let elevation = min(70, max(36, 51 + look.pitch * 0.65)) * Double.pi / 180
                target = bounds.center
                targetHeight = bounds.height * 0.28
                let distance = bounds.fittedDistance(azimuth: azimuth, elevation: elevation, aspect: viewportAspect)
                let horizontal = distance * cos(elevation)
                eye = .init(x: target.x + cos(azimuth) * horizontal, z: target.z + sin(azimuth) * horizontal)
                height = targetHeight + distance * sin(elevation)
                far = distance + bounds.radius * 3 + 150
            }
            // Keep a safe far plane during the travel from the distant overview to street level.
            let maxRadius = max(route.outwardOverview.radius, route.returnOverview.radius)
            camera.camera?.zFar = max(far, maxRadius * 7 + 150)
            // Only animate an explicit viewpoint change. The user's route coordinates never move.
            let transition = previous != nil && previous?.mode != mode && previous?.leg == leg && !reduceMotion
            SCNTransaction.begin()
            SCNTransaction.animationDuration = transition ? 0.44 : 0
            scene.fogStartDistance = overview ? CGFloat(far * 0.75) : 45
            scene.fogEndDistance = overview ? CGFloat(far) : 130
            camera.camera?.projectionDirection = .vertical
            camera.camera?.fieldOfView = overview ? CGFloat(RehearsalOverviewFrame.fieldOfView) : mode == .wide ? 62 : 68
            camera.position = SCNVector3(Float(eye.x), Float(height), Float(eye.z))
            // Explicit world-up prevents the camera from inheriting roll from the overview
            // orientation when transitioning to a pedestrian viewpoint or changing direction.
            camera.look(at: SCNVector3(Float(target.x), Float(targetHeight), Float(target.z)),
                        up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            SCNTransaction.commit()
            if showBackdrop {
                for i in volumes.indices where volumes[i].leg == leg {
                    // Cheap bounding-box rejection before polygon intersections. Keep the footprint on the ground.
                    let volume = volumes[i]
                    let blocked = !overview && ((volume.bounds.overlaps(eye, p) && RehearsalStreetGeometry.occludes(volume.ring, from: eye, to: p)) ||
                        (volume.bounds.overlaps(eye, target) && RehearsalStreetGeometry.occludes(volume.ring, from: eye, to: target)))
                    let hidden = volumes[i].hold.update(blocked: blocked, elapsed: elapsed, continuous: continuous && !overview)
                    if volume.node.isHidden != hidden { volume.node.isHidden = hidden }
                }
            }
            SCNTransaction.commit()
        }
    }
}
#endif
