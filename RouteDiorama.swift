import Foundation

/// A schematic corridor, never a generated street or a claimed navigation surface.
struct DioramaBounds {
    let x0, x1, z0, z1: Double
    init(_ points: [RehearsalPoint], padding: Double) {
        x0 = (points.map(\.x).min() ?? 0) - padding
        x1 = (points.map(\.x).max() ?? 0) + padding
        z0 = (points.map(\.z).min() ?? 0) - padding
        z1 = (points.map(\.z).max() ?? 0) + padding
    }
    var corners: [RehearsalPoint] { [.init(x: x0, z: z0), .init(x: x1, z: z1)] }
    var perimeter: [RehearsalPoint] {
        [.init(x: x0, z: z0), .init(x: x1, z: z0), .init(x: x1, z: z1), .init(x: x0, z: z1), .init(x: x0, z: z0)]
    }
    func overlaps(_ points: [RehearsalPoint]) -> Bool {
        guard let a = points.map(\.x).min(), let b = points.map(\.x).max(),
              let c = points.map(\.z).min(), let d = points.map(\.z).max() else { return false }
        return a <= x1 && b >= x0 && c <= z1 && d >= z0
    }
    func intersection(_ other: Self) -> Self? {
        let a = max(x0, other.x0), b = min(x1, other.x1), c = max(z0, other.z0), d = min(z1, other.z1)
        guard a < b, c < d else { return nil }
        return .init([.init(x: a, z: c), .init(x: b, z: d)], padding: 0)
    }
    var width: Double { max(1, x1 - x0) }
    var depth: Double { max(1, z1 - z0) }
    var center: RehearsalPoint { .init(x: (x0 + x1) / 2, z: (z0 + z1) / 2) }
    func contains(_ p: RehearsalPoint) -> Bool { p.x >= x0 && p.x <= x1 && p.z >= z0 && p.z <= z1 }
    /// Clip reference roads only. Confirmed route vertices are never simplified or clipped.
    func clip(_ a: RehearsalPoint, _ b: RehearsalPoint) -> [RehearsalPoint]? {
        let dx = b.x - a.x, dz = b.z - a.z
        var lo = 0.0, hi = 1.0
        for (p, q) in [(-dx, a.x - x0), (dx, x1 - a.x), (-dz, a.z - z0), (dz, z1 - a.z)] {
            if abs(p) < 0.000001 { if q < 0 { return nil }; continue }
            if p < 0 { lo = max(lo, q / p) } else { hi = min(hi, q / p) }
            if lo > hi { return nil }
        }
        return [a.interpolated(to: b, at: lo), a.interpolated(to: b, at: hi)]
    }
}

struct DioramaCheckpoint: Identifiable {
    let id: Int
    let title, detail: String
    let point: RehearsalPoint
    let fraction: Double
    static func make(path: RehearsalPath, guide: [RehearsalGuideStop], end: String) -> [Self] {
        var chosen: [RehearsalGuideStop] = []
        // Avoid overlapping labels while prioritising sourced crossing/entrance/landmark references.
        let spacing = max(18, path.length * 0.12)
        for stop in guide.sorted(by: { ($0.kind.priority, $0.meters) < ($1.kind.priority, $1.meters) }) {
            guard stop.kind != .arrival, stop.meters >= spacing, path.length - stop.meters >= spacing,
                  chosen.allSatisfy({ abs($0.meters - stop.meters) >= spacing }), chosen.count < 3 else { continue }
            chosen.append(stop)
        }
        var result = [Self(id: 1, title: "출발", detail: "확인된 도보 경로의 출발 좌표", point: path.points[0], fraction: 0)]
        for item in chosen.sorted(by: { $0.meters < $1.meters }) {
            result.append(.init(id: result.count + 1, title: item.title,
                                detail: "\(item.source) · \(item.kind.prompt)", point: path.location(at: item.fraction), fraction: item.fraction))
        }
        result.append(.init(id: result.count + 1, title: end, detail: "도착 좌표 · 실제 출입구는 별도 확인", point: path.points.last!, fraction: 1))
        return result
    }
}

/// Same budget for every comparison; overflow is explicit, never compressed into fictitious spare time.
struct DioramaBudget {
    let out, waiting, stay, back, reserve, spare, overflow: Int
    init(assessment: VisitAssessment, cap: Int, minutes: Int, buffer: Int, closed: Bool) {
        out = assessment.out
        waiting = closed ? 0 : assessment.waiting
        stay = closed || assessment.missesOrder ? 0 : max(0, min(cap, assessment.usable))
        back = assessment.back
        reserve = max(0, buffer)
        let total = out + waiting + stay + back + reserve
        spare = max(0, minutes - total)
        overflow = max(0, total - minutes)
    }
}


/// A stable district extent around both plans, with actual source shapes only.
/// At board edges use clipped original outline segments instead of inventing a closed polygon.
struct DioramaDistrict {
    struct Footprint {
        let building: RehearsalStreetGeometry.Building
        let edges: [[RehearsalPoint]]
        let volume: Bool
    }
    let bounds: DioramaBounds
    let coverage: DioramaBounds?
    let footprints: [Footprint]
    let roads, paths: [[RehearsalPoint]]
    let routeWidth: Double
    let heightScale = 0.78
    var volumeCount: Int { footprints.filter(\.volume).count }

    init(routes: [RehearsalPath], geometry: RehearsalStreetGeometry, coverage source: [RehearsalPoint]) {
        let points = routes.flatMap(\.points)
        let extent = DioramaBounds(points, padding: 0)
        // More than the old 50 m corridor, bounded so a distant reference cannot shrink the scene.
        let padding = max(95, min(145, max(extent.width, extent.depth) * 0.18))
        let board = DioramaBounds(points, padding: padding)
        bounds = board
        coverage = source.count == 2 ? board.intersection(DioramaBounds(source, padding: 0)) : nil
        let lineWidth = max(3, min(15, max(board.width, board.depth) * 0.016))
        routeWidth = lineWidth
        footprints = geometry.buildings.compactMap { b in
            guard b.ring.count >= 3, board.overlaps(b.ring) else { return nil }
            let edges = RehearsalStreetGeometry.edges(b.ring, closed: true).compactMap { board.clip($0.0, $0.1) }
            guard !edges.isEmpty else { return nil }
            let intact = b.ring.allSatisfy(board.contains)
            let intersectsRoute = routes.contains {
                (RehearsalStreetGeometry.proximity(b.ring, closed: true, to: $0)?.gap ?? .infinity) <= lineWidth * 0.72
            }
            return Footprint(building: b, edges: edges, volume: intact && !b.outlineOnly && !intersectsRoute)
        }.sorted { $0.building.id < $1.building.id }
        func strips(_ reference: String) -> [[RehearsalPoint]] {
            geometry.lines.filter { $0.reference == reference && board.overlaps($0.points) }
                .flatMap { line in zip(line.points, line.points.dropFirst()).compactMap { board.clip($0, $1) } }
        }
        roads = strips("road")
        paths = strips("path")
    }
}

struct DioramaComparisonMetrics {
    let a, b: DioramaBudget
    let minutes: Int
    var scale: Int { max(1, minutes + max(a.overflow, b.overflow)) }
    var walkDelta: Int { (b.out + b.back) - (a.out + a.back) }
    var stayDelta: Int { b.stay - a.stay }
    func slack(_ budget: DioramaBudget) -> Int { minutes - budget.out - budget.waiting - budget.stay - budget.back }
    var slackDelta: Int { slack(b) - slack(a) }
}


/// Avoid sending users to three nearly identical indoor destinations. Keep the existing time-map
/// ranking within each walking-time band, but diversify the actual options on screen.
enum DioramaAlternatives {
    static func choose(_ ranked: [RehearsalAlternative], excluding unavailable: Set<String>,
                       verifiedGeometry: Set<String>, limit: Int) -> [RehearsalAlternative] {
        guard limit > 0 else { return [] }
        let eligible = ranked.filter { !unavailable.contains($0.id) }
        var result: [RehearsalAlternative] = []
        func add(_ option: RehearsalAlternative) {
            if result.count < limit && !result.contains(where: { $0.id == option.id }) { result.append(option) }
        }
        for item in eligible where verifiedGeometry.contains(item.id) { add(item) }
        for band in [0...4, 5...12, 13...22, 23...Int.max] {
            guard !result.contains(where: { band.contains($0.assessment.out + $0.assessment.back) }) else { continue }
            if let item = eligible.first(where: { candidate in
                band.contains(candidate.assessment.out + candidate.assessment.back) && !result.contains(where: { existing in existing.id == candidate.id })
            }) { add(item) }
        }
        for item in eligible { add(item) }
        return result
    }
}

/// Dashed strokes preserve each actual polyline vertex. Dash phase continues across bends.
enum DioramaStroke {
    static func dashed(_ points: [RehearsalPoint], unit: Double) -> [[RehearsalPoint]] {
        guard unit.isFinite, unit > 0 else { return [] }
        var phase = 0.0
        var output: [[RehearsalPoint]] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let length = a.distance(to: b)
            guard length.isFinite, length > 0.001 else { continue }
            var cursor = 0.0
            while cursor < length - 0.000001 {
                let on = phase < unit
                let remaining = (on ? unit : 2 * unit) - phase
                let step = min(remaining, length - cursor)
                if on { output.append([a.interpolated(to: b, at: cursor / length), a.interpolated(to: b, at: (cursor + step) / length)]) }
                cursor += step
                phase += step
                if phase >= 2 * unit - 0.000001 { phase = 0 }
                else if abs(phase - unit) < 0.000001 { phase = unit }
            }
        }
        return output
    }
}

#if canImport(SwiftUI) && canImport(MapKit) && os(iOS)
import SwiftUI
import SceneKit
import UIKit

private enum DioramaMode: String, CaseIterable {
    case both = "왕복", out = "가는 길", back = "복귀"
}

private enum DioramaPlan: String, CaseIterable {
    case overlay = "A+B", primary = "A 원래 경로", alternative = "B 대안 경로"
}
private enum DioramaPalette {
    static let ink = Color(red: 0.10, green: 0.18, blue: 0.22)
    static let muted = Color(red: 0.34, green: 0.41, blue: 0.43)
    static let teal = Color(red: 0.00, green: 0.44, blue: 0.48)
    static let purple = Color(red: 0.36, green: 0.27, blue: 0.72)
    static let amber = Color(red: 0.75, green: 0.33, blue: 0.10)
    static let paper = Color(red: 0.95, green: 0.95, blue: 0.92)
}

struct RouteDioramaView: View {
    let session: RehearsalSession
    let confirmAlternative: (TimeMapData.Place) async throws -> (WalkPair, RehearsalRoute?)
    var chooseAlternative: ((String, DelayAssumptions) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var mode: DioramaMode = .both
    @State private var plan: DioramaPlan = .overlay
    @State private var topDown = false
    @State private var delays: DelayAssumptions
    @State private var closed = false
    @State private var focus: Int?
    @State private var angle = 0
    @State private var comparison: Comparison?
    @State private var lookup: String?
    @State private var withoutGeometry: Set<String> = []
    @State private var timeOnlyCandidate: TimeMapData.Place?
    @State private var visibleAlternatives = 4
    @State private var lookupTask: Task<Void, Never>?
    @State private var error: String?
    @State private var pairs: [String: WalkPair]
    @State private var routes: [String: RehearsalRoute]
    @State private var district: DioramaDistrict
    private let baseDistrict: DioramaDistrict

    private struct Comparison {
        let place: TimeMapData.Place
        let pair: WalkPair
        let paths: RehearsalAlignedPaths?
        let route: RehearsalRoute?
    }
    init(session: RehearsalSession,
         confirmAlternative: @escaping (TimeMapData.Place) async throws -> (WalkPair, RehearsalRoute?),
         chooseAlternative: ((String, DelayAssumptions) -> Void)?) {
        self.session = session
        self.confirmAlternative = confirmAlternative
        self.chooseAlternative = chooseAlternative
        _delays = State(initialValue: session.initialDelays)
        _pairs = State(initialValue: session.confirmedPairs)
        _routes = State(initialValue: session.alternativeRoutes)
        let base = DioramaDistrict(routes: [session.route.outbound, session.route.inbound],
                                   geometry: session.route.districtGeometry, coverage: session.route.districtCoverage)
        baseDistrict = base
        _district = State(initialValue: base)
    }
    private var assessment: VisitAssessment {
        VisitAssessment(place: session.place, window: session.window, buffer: session.buffer, route: session.pair, delays: delays)
    }
    private var budget: DioramaBudget {
        .init(assessment: assessment, cap: session.place.stayCap, minutes: session.window.minutes, buffer: session.buffer, closed: closed)
    }
    private var activeB: Bool { comparison?.paths != nil && plan == .alternative }
    private var stops: [DioramaCheckpoint] {
        if activeB, let c = comparison, let aligned = c.paths, let route = c.route,
           let path = RehearsalPath(mode == .back ? aligned.inbound : aligned.outbound) {
            return DioramaCheckpoint.make(path: path,
                guide: mode == .back ? route.returnGuide : route.outwardGuide,
                end: mode == .back ? "복귀 지점" : c.place.name)
        }
        return mode == .back
            ? DioramaCheckpoint.make(path: session.route.inbound, guide: session.route.returnGuide, end: "복귀 지점")
            : DioramaCheckpoint.make(path: session.route.outbound, guide: session.route.outwardGuide, end: session.place.name)
    }
    private var comparisonAssessment: VisitAssessment? {
        comparison.map { VisitAssessment(place: $0.place, window: session.window, buffer: session.buffer, route: $0.pair, delays: delays) }
    }
    private var metrics: DioramaComparisonMetrics? {
        guard let c = comparison, let a = comparisonAssessment else { return nil }
        return .init(a: budget, b: .init(assessment: a, cap: c.place.stayCap, minutes: session.window.minutes, buffer: session.buffer, closed: false), minutes: session.window.minutes)
    }
    private var options: [RehearsalAlternative] {
        let ranked = RehearsalAlternative.options(current: session.place.id, candidates: session.candidates, window: session.window,
                                     buffer: session.buffer, routes: pairs, delays: delays, limit: session.candidates.count)
            .filter { min($0.place.stayCap, $0.assessment.usable) >= $0.assessment.needed }
        return DioramaAlternatives.choose(ranked, excluding: withoutGeometry, verifiedGeometry: Set(routes.keys), limit: visibleAlternatives)
    }
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header.id("diorama.top")
                    model(district, showTimes: {
                        withAnimation(.easeInOut(duration: 0.25)) { scroll.scrollTo("diorama.compare", anchor: .top) }
                    })
                    if let c = comparison, let m = metrics, let a = comparisonAssessment {
                        comparisonCard(c, m, a).id("diorama.compare")
                    } else {
                        timeCard
                        Button {
                            withAnimation(.easeInOut(duration: 0.25)) { scroll.scrollTo("diorama.alternatives", anchor: .top) }
                        } label: {
                            HStack {
                                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.title2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("플랜 B 비교").font(.headline)
                                    Text("대안 목적지의 왕복 경로와 시간 비교").font(.caption)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.foregroundStyle(.white).padding(15).background(DioramaPalette.ink, in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(.plain).accessibilityIdentifier("diorama.jumpAlternatives")
                    }
                    scenario
                    alternatives.id("diorama.alternatives")
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Apple 도보 안내선 · 참고 건물·도로선은 OpenStreetMap")
                        Link("© OpenStreetMap contributors · ODbL", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                        Text("실측 3D가 아닙니다. 높이는 참고·추정값이며 표현 축척은 78%입니다. 모형 경계에서 일부 건물은 윤곽만 표시됩니다. 빈 공간은 미확인 구역이고 도로 폭, 층, 입구, 공사, 혼잡은 알 수 없습니다.")
                    }.font(.caption).foregroundStyle(DioramaPalette.muted)
                }.padding(16)
            }
            .onChange(of: comparison?.place.id) { _, id in
                if id != nil { withAnimation(.easeInOut(duration: 0.3)) { scroll.scrollTo("diorama.top", anchor: .top) } }
            }
        }
        .background(DioramaPalette.paper.ignoresSafeArea())
        .foregroundStyle(DioramaPalette.ink)
        .preferredColorScheme(.light)
        .onDisappear { lookupTask?.cancel() }
        .onChange(of: mode) { _, _ in focus = nil }
        .onChange(of: plan) { _, _ in focus = nil }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { dismiss() } label: {
                    Label("시간 지도", systemImage: "chevron.left").font(.subheadline.weight(.semibold))
                }.tint(DioramaPalette.teal)
                Spacer()
                Text("\(session.window.minutes)분 일정").font(.subheadline.bold()).monospacedDigit()
            }
            Text("입체 동선").font(.largeTitle.bold())
            Text(session.place.name).font(.title3.weight(.semibold))
        }
    }
    private func model(_ district: DioramaDistrict, showTimes: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let c = comparison, c.paths != nil {
                HStack(alignment: .top, spacing: 10) {
                    planName("A", session.place.name, DioramaPalette.teal)
                    planName("B", c.place.name, DioramaPalette.amber)
                }
                if let m = metrics {
                    Button(action: showTimes) {
                        HStack(spacing: 5) {
                            Text("B 왕복 \(signed(m.walkDelta)) · 체류 \(signed(m.stayDelta))")
                                .font(.caption.weight(.semibold)).monospacedDigit()
                            Spacer(minLength: 1)
                            Image(systemName: "chevron.down").font(.caption.bold())
                        }.padding(9).foregroundStyle(DioramaPalette.ink).background(DioramaPalette.paper, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityLabel("A B 시간 비교 열기")
                }
                Picker("비교 경로", selection: $plan) {
                    ForEach(DioramaPlan.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("diorama.plan")
            }
            Picker("동선 방향", selection: $mode) {
                ForEach(DioramaMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("diorama.mode")
            ZStack(alignment: .topLeading) {
                GeometryReader { geometry in
                    DioramaScene(route: session.route, district: district, mode: mode, plan: comparison?.paths == nil ? .primary : plan, checkpoints: stops,
                                 focus: focus, quarter: angle, topDown: topDown, comparison: comparison?.paths,
                                 aspect: Double(geometry.size.width / max(1, geometry.size.height)))
                        .id(comparison?.place.id ?? "base")
                }.frame(height: 300)
                    .accessibilityLabel("입체 경로 모형, 번호별 구간 확대와 동선 방향을 아래 버튼으로 선택")
                VStack(alignment: .leading, spacing: 3) {
                    Text(focus == nil ? (topDown ? "위에서 보기" : "입체 모형") : "구간 확대").font(.caption.bold())
                    Text("참고 건물 \(district.footprints.count) · 입체 \(district.volumeCount)").font(.caption2)
                    Text("외관 미확인").font(.caption2).foregroundStyle(DioramaPalette.muted)
                }.padding(8).background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 10)).padding(8)
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        HStack(spacing: 0) {
                            Button { angle = (angle + 1) % 4 } label: {
                                Image(systemName: "arrow.clockwise").font(.title3).frame(width: 46, height: 44)
                            }.accessibilityLabel("모형 90도 회전")
                            Button { topDown.toggle() } label: {
                                Image(systemName: topDown ? "cube" : "square.stack.3d.up").font(.title3).frame(width: 46, height: 44)
                            }.accessibilityLabel(topDown ? "입체 모형 보기" : "위에서 보기")
                            Button { focus = nil; angle = 0; topDown = false } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.title3).frame(width: 46, height: 44)
                            }.accessibilityLabel("전체 모형으로")
                        }.buttonStyle(.plain).foregroundStyle(DioramaPalette.ink)
                            .background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 12))
                    }.padding(9)
                }
            }.clipShape(RoundedRectangle(cornerRadius: 18))
            HStack(spacing: 12) {
                if !activeB {
                    legend(comparison?.paths == nil ? "가는 길" : "A 가는 길", DioramaPalette.teal)
                    legend("복귀", DioramaPalette.purple, dashed: true)
                }
                if comparison?.paths != nil && plan != .primary {
                    legend(activeB ? "B 가는 길" : "B 동선", DioramaPalette.amber)
                    if activeB { legend("복귀", DioramaPalette.amber, dashed: true) }
                }
                Spacer(minLength: 0)
            }.font(.caption)
            if comparison?.paths != nil && plan == .overlay { Text("실선 가는 길 · 점선 복귀 · 경로 겹침은 A/B 전환으로 확인").font(.caption2).foregroundStyle(DioramaPalette.muted) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Button { focus = nil } label: { chip("전체", selected: focus == nil) }
                    ForEach(stops) { stop in
                        Button { focus = stop.id } label: { chip("\(stop.id)  \(stop.title)", selected: focus == stop.id) }
                    }
                }.buttonStyle(.plain)
            }
            if district.coverage == nil {
                Text("주변 참고 자료가 없습니다. 확인된 경로만 표시합니다.").font(.caption2).foregroundStyle(DioramaPalette.muted)
            }
            if let stop = stops.first(where: { $0.id == focus }) {
                Text(stop.detail).font(.caption).foregroundStyle(DioramaPalette.muted)
            }
            HStack {
                Label("안내선", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                Spacer()
                let a = Int((mode == .back ? session.route.inbound.length : session.route.outbound.length).rounded())
                if let route = comparison?.route {
                    let b = Int((mode == .back ? route.inbound.length : route.outbound.length).rounded())
                    Text(plan == .overlay ? "A \(a)m · B \(b)m" : "편도 \(activeB ? b : a)m").monospacedDigit()
                } else { Text("편도 \(a)m").monospacedDigit() }
            }.font(.caption).foregroundStyle(DioramaPalette.muted)
        }.padding(12).background(.white, in: RoundedRectangle(cornerRadius: 21))
    }
    private func planName(_ letter: String, _ name: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(letter).font(.caption.bold()).foregroundStyle(.white).frame(width: 24, height: 24).background(color, in: Circle())
            Text(name).font(.caption.weight(.semibold)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func chip(_ title: String, selected: Bool) -> some View {
        Text(title).font(.caption.weight(.semibold)).lineLimit(1).padding(.horizontal, 12).frame(height: 40)
            .foregroundStyle(selected ? .white : DioramaPalette.ink)
            .background(selected ? DioramaPalette.ink : DioramaPalette.paper, in: Capsule())
    }
    private func legend(_ title: String, _ color: Color, dashed: Bool = false) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                if dashed { ForEach(0..<3) { _ in Capsule().fill(color).frame(width: 5, height: 4) } }
                else { Capsule().fill(color).frame(width: 19, height: 4) }
            }
            Text(title)
        }
    }
    private func budgetBar(_ b: DioramaBudget, commonScale: Int? = nil) -> some View {
        let scale = commonScale ?? max(1, session.window.minutes + b.overflow)
        let values: [(String, Int, Color)] = [
            ("가기", b.out, DioramaPalette.teal), ("대기", b.waiting, DioramaPalette.amber),
            ("체류", b.stay, Color.green.opacity(0.72)), ("복귀", b.back, DioramaPalette.purple),
            ("여유 확보", b.reserve, Color.gray.opacity(0.65)), ("남음", b.spare, Color.gray.opacity(0.23))
        ]
        return VStack(alignment: .leading, spacing: 7) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).fill(DioramaPalette.paper)
                    HStack(spacing: 0) {
                        ForEach(values.indices, id: \.self) { i in
                            if values[i].1 > 0 {
                                Rectangle().fill(values[i].2).frame(width: proxy.size.width * CGFloat(values[i].1) / CGFloat(scale))
                            }
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 6))
                    if scale > session.window.minutes {
                        Rectangle().fill(DioramaPalette.ink).frame(width: 2)
                            .offset(x: proxy.size.width * CGFloat(session.window.minutes) / CGFloat(scale))
                    }
                }
            }.frame(height: 16)
            HStack(spacing: 8) {
                ForEach(values.indices, id: \.self) { i in
                    if values[i].1 > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(values[i].0).font(.caption2).foregroundStyle(DioramaPalette.muted)
                            Text("\(values[i].1)분").font(.caption.bold()).monospacedDigit()
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if b.overflow > 0 { Text("\(b.overflow)분 초과 · 여유 확보 불가").font(.caption.bold()).foregroundStyle(DioramaPalette.amber) }
        }
    }
    private func comparisonCard(_ c: Comparison, _ m: DioramaComparisonMetrics, _ check: VisitAssessment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("A · B 시간 비교").font(.headline)
                Spacer()
                Button("비교 해제") { clearComparison() }.font(.caption).tint(DioramaPalette.teal)
            }
            if c.paths == nil {
                Label("B는 도보 시간만 확인 · 경로 위치 미확인", systemImage: "info.circle")
                    .font(.caption.weight(.semibold)).foregroundStyle(DioramaPalette.amber)
            }
            HStack(spacing: 7) {
                deltaTile("왕복 이동", m.walkDelta, good: m.walkDelta < 0)
                deltaTile("체류", m.stayDelta, good: m.stayDelta > 0)
                deltaTile("복귀 후 여유", m.slackDelta, good: m.slackDelta > 0)
            }
            planBudget("A", session.place.name, budget: m.a, scale: m.scale, accent: DioramaPalette.teal,
                       status: closed ? "휴무 가정 · 방문 불가" : (assessment.fits && m.a.stay >= assessment.needed ? "시간 조건 충족" : "시간 조건 미충족"),
                       valid: !closed && assessment.fits && m.a.stay >= assessment.needed)
            Divider()
            planBudget("B", c.place.name, budget: m.b, scale: m.scale, accent: DioramaPalette.amber,
                       status: check.fits && m.b.stay >= check.needed ? "시간 조건 충족" : "시간 조건 미충족",
                       valid: check.fits && m.b.stay >= check.needed)
            HStack {
                Text("0분").font(.caption2)
                Spacer()
                Text(m.scale > m.minutes ? "세로선 = \(m.minutes)분 마감 · 공통 눈금 \(m.scale)분" : "공통 눈금 \(m.minutes)분").font(.caption2)
            }.foregroundStyle(DioramaPalette.muted)
            if !session.place.hoursKnown || !c.place.hoursKnown {
                Text("영업시간 미확인 장소가 있습니다. 실제 방문 전 확인하세요.").font(.caption).foregroundStyle(DioramaPalette.muted)
            }
            if let chooseAlternative, check.fits && m.b.stay >= check.needed {
                Button {
                    chooseAlternative(c.place.id, delays); dismiss()
                } label: {
                    HStack {
                        Text("B를 선택하고 시간 지도로").font(.subheadline.bold())
                        Spacer()
                        Image(systemName: "arrow.right")
                    }.padding(13).foregroundStyle(.white).background(DioramaPalette.ink, in: RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(.plain).accessibilityIdentifier("diorama.chooseAlternative")
            }
        }.padding(14).background(.white, in: RoundedRectangle(cornerRadius: 20))
    }
    private func signed(_ value: Int) -> String { value == 0 ? "동일" : "\(value > 0 ? "+" : "−")\(abs(value))분" }
    private func deltaTile(_ title: String, _ value: Int, good: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(DioramaPalette.muted).lineLimit(2)
            Text(signed(value))
                .font(.title3.bold()).monospacedDigit()
                .foregroundStyle(value == 0 ? DioramaPalette.muted : (good ? DioramaPalette.teal : DioramaPalette.amber))
        }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
            .background(DioramaPalette.paper, in: RoundedRectangle(cornerRadius: 10))
    }
    private func planBudget(_ letter: String, _ name: String, budget b: DioramaBudget, scale: Int,
                            accent: Color, status: String, valid: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            planName(letter, name, accent)
            budgetBar(b, commonScale: scale)
            HStack {
                Label(status, systemImage: valid ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.caption.weight(.semibold)).foregroundStyle(valid ? DioramaPalette.teal : DioramaPalette.amber)
                Spacer()
                let slack = session.window.minutes - b.out - b.waiting - b.stay - b.back
                Text(slack >= 0 ? "복귀 후 \(slack)분 여유" : "\(-slack)분 늦음")
                    .font(.caption).foregroundStyle(slack >= session.buffer ? DioramaPalette.muted : DioramaPalette.amber)
            }
        }
    }

    private var timeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("시간 배분").font(.headline)
                Spacer()
                Text("\(budget.stay)분").font(.title2.bold()).monospacedDigit()
                Text("체류 가능").font(.caption)
            }
            budgetBar(budget)
            Label(closed ? "휴무 가정 · 방문 불가" : (assessment.fits && budget.stay >= assessment.needed ? "설정한 시간 조건 충족" : "시간·보행·주문 조건 확인 필요"),
                  systemImage: !closed && assessment.fits && budget.stay >= assessment.needed ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(!closed && assessment.fits && budget.stay >= assessment.needed ? DioramaPalette.teal : DioramaPalette.amber)
            if !session.place.hoursKnown { Text("영업시간 미확인 · 방문 전 확인").font(.caption).foregroundStyle(DioramaPalette.muted) }
        }.padding(15).background(.white, in: RoundedRectangle(cornerRadius: 20))
    }
    private var scenario: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("상황 바꿔보기").font(.headline)
                Spacer()
                Button("초기화") { delays = .init(); closed = false }.font(.caption).tint(DioramaPalette.teal)
            }
            let columns = [GridItem(.flexible()), GridItem(.flexible())]
            LazyVGrid(columns: columns, spacing: 8) {
                incident("느린 걸음", "속도 −20%", "figure.walk", $delays.slow)
                incident("길 찾기", "+3분", "arrow.triangle.turn.up.right.diamond", $delays.detour)
                incident("주문 대기", "+5분", "clock", $delays.order)
                incident("비 대비", "+3분", "cloud.rain", $delays.rain)
                incident("휴무", "A 방문 불가 가정", "door.left.hand.closed", $closed)
            }
            Text("직접 선택한 출발 전 가정입니다. 실시간 상황 또는 길 변경을 뜻하지 않습니다.").font(.caption).foregroundStyle(DioramaPalette.muted)
        }.padding(15).background(.white, in: RoundedRectangle(cornerRadius: 20))
    }
    private func incident(_ title: String, _ subtitle: String, _ icon: String, _ value: Binding<Bool>) -> some View {
        Button { value.wrappedValue.toggle() } label: {
            HStack {
                Image(systemName: icon).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.bold())
                    Text(subtitle).font(.caption2)
                }
                Spacer(minLength: 0)
                if value.wrappedValue { Image(systemName: "checkmark.circle.fill").font(.caption) }
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 62)
                .background(value.wrappedValue ? DioramaPalette.teal.opacity(0.12) : DioramaPalette.paper, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(value.wrappedValue ? DioramaPalette.teal : DioramaPalette.ink)
        }.buttonStyle(.plain).accessibilityAddTraits(value.wrappedValue ? .isSelected : [])
    }
    private var alternatives: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("대안 목적지 선택").font(.headline)
                Spacer()
                if comparison != nil { Button("비교 해제") { clearComparison() }.font(.caption).tint(DioramaPalette.teal) }
            }
            if let c = comparison {
                Label("\(c.place.name) 비교 중", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(DioramaPalette.amber)
            }
            if let error { Text(error).font(.caption).foregroundStyle(DioramaPalette.amber) }
            if let candidate = timeOnlyCandidate, let pair = pairs[candidate.id] {
                Button {
                    showTimeOnly(candidate, pair: pair)
                } label: {
                    Label("\(candidate.name) 시간만 비교", systemImage: "clock")
                        .font(.caption.bold()).frame(minHeight: 44)
                }.tint(DioramaPalette.teal)
            }
            if options.isEmpty { Text("현재 확인 가능한 대안 후보가 없습니다.").font(.subheadline).foregroundStyle(DioramaPalette.muted) }
            ForEach(options) { option in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(option.place.name).font(.subheadline.bold())
                        Spacer()
                        Text(option.confirmed ? "시간 확인" : "거리 추정").font(.caption2).foregroundStyle(DioramaPalette.muted)
                    }
                    Text("왕복 \(option.assessment.out + option.assessment.back)분 · 체류 최대 \(max(0, min(option.place.stayCap, option.assessment.usable)))분")
                        .font(.caption).foregroundStyle(DioramaPalette.muted)
                    Button { compare(option.place) } label: {
                        HStack {
                            if lookup == option.id { ProgressView() }
                            else { Image(systemName: "point.topleft.down.to.point.bottomright.curvepath") }
                            Text(lookup == option.id ? "경로 확인 중…" : (comparison?.place.id == option.id ? "현재 비교 중" : "왕복 경로 확인·비교"))
                        }.font(.subheadline.weight(.semibold)).frame(minHeight: 42)
                    }.tint(DioramaPalette.teal).disabled(lookup != nil || comparison?.place.id == option.id)
                }
                Divider()
            }
            if options.count == visibleAlternatives && visibleAlternatives < 16 {
                Button("다른 거리 후보 더 보기") { visibleAlternatives += 4 }.font(.subheadline.weight(.semibold)).tint(DioramaPalette.teal)
            }
            if !withoutGeometry.isEmpty {
                Button("위치 미확인 후보 다시 시도") { withoutGeometry.removeAll(); error = nil; timeOnlyCandidate = nil }
                    .font(.caption).tint(DioramaPalette.teal)
            }
            Text("출발 전 대체 목적지 비교입니다. 이동 중 현재 위치에서의 재탐색이 아닙니다.").font(.caption).foregroundStyle(DioramaPalette.muted)
        }.padding(15).background(.white, in: RoundedRectangle(cornerRadius: 20))
    }
    private func showTimeOnly(_ place: TimeMapData.Place, pair: WalkPair) {
        let check = VisitAssessment(place: place, window: session.window, buffer: session.buffer, route: pair, delays: delays)
        guard check.fits, min(place.stayCap, check.usable) >= check.needed else {
            error = "현재 조건에 맞지 않아 시간 비교를 열 수 없습니다."; return
        }
        district = baseDistrict
        comparison = .init(place: place, pair: pair, paths: nil, route: nil)
        focus = nil; mode = .both; plan = .primary; topDown = false
    }

    private func clearComparison() {
        comparison = nil
        district = baseDistrict
        focus = nil
        plan = .overlay
    }
    private func compare(_ place: TimeMapData.Place) {
        guard lookup == nil else { return }
        error = nil
        timeOnlyCandidate = nil
        lookup = place.id
        lookupTask = Task { @MainActor in
            defer { lookup = nil }
            do {
                let pair: WalkPair
                let route: RehearsalRoute?
                if let cached = pairs[place.id], let geometry = routes[place.id] { pair = cached; route = geometry }
                else { (pair, route) = try await confirmAlternative(place) }
                try Task.checkCancellation()
                pairs[place.id] = pair
                guard let route, let aligned = session.route.aligned(route, id: place.id) else {
                    withoutGeometry.insert(place.id)
                    timeOnlyCandidate = place
                    error = "\(place.name) · 시간은 확인했지만 위치 정보가 없습니다. 다른 거리 후보를 확인하거나 시간만 비교하세요."; return
                }
                routes[place.id] = route
                let check = VisitAssessment(place: place, window: session.window, buffer: session.buffer, route: pair, delays: delays)
                guard check.fits, min(place.stayCap, check.usable) >= check.needed else {
                    error = "실제 도보 시간으로 다시 계산하니 현재 조건에 맞지 않습니다."; return
                }
                focus = nil
                mode = .both
                plan = .overlay
                topDown = false
                let paths = [session.route.outbound, session.route.inbound] + [aligned.outbound, aligned.inbound].compactMap(RehearsalPath.init)
                district = .init(routes: paths, geometry: session.route.districtGeometry, coverage: session.route.districtCoverage)
                comparison = .init(place: place, pair: pair, paths: aligned, route: route)
            } catch is CancellationError { }
            catch { self.error = "도보 경로 조회 실패 · 연결을 확인하고 다시 시도해 주세요." }
        }
    }
}

/// A static architectural model, not a game engine. The camera only changes on explicit actions.
private struct DioramaScene: UIViewRepresentable {
    let route: RehearsalRoute
    let district: DioramaDistrict
    let mode: DioramaMode
    let plan: DioramaPlan
    let checkpoints: [DioramaCheckpoint]
    let focus: Int?
    let quarter: Int
    let topDown: Bool
    let comparison: RehearsalAlignedPaths?
    let aspect: Double
    func makeCoordinator() -> Stage { Stage(route: route, district: district, comparison: comparison) }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.backgroundColor = UIColor(red: 0.82, green: 0.87, blue: 0.88, alpha: 1)
        view.antialiasingMode = .multisampling2X
        view.allowsCameraControl = false
        view.rendersContinuously = false
        view.isPlaying = false
        return view
    }
    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.update(mode: mode, plan: plan, checkpoints: checkpoints, focus: focus, quarter: quarter,
                                   topDown: topDown, aspect: aspect)
    }
    final class Stage {
        let scene = SCNScene()
        let camera = SCNNode()
        private let out = SCNNode(), back = SCNNode(), altOut = SCNNode(), altBack = SCNNode(), pins = SCNNode()
        private let bounds: DioramaBounds
        private let frame: RehearsalOverviewFrame
        private let width: Double
        private let baseHeight: Double
        private let baseAzimuth: Double
        private var lastMode: DioramaMode?
        private var lastFocus: Int?
        private var lastPlan: DioramaPlan?
        private let alternative: RehearsalAlignedPaths?
        private static let teal = UIColor(red: 0.0, green: 0.49, blue: 0.52, alpha: 1)
        private static let purple = UIColor(red: 0.36, green: 0.22, blue: 0.79, alpha: 1)
        private static let orange = UIColor(red: 0.93, green: 0.40, blue: 0.12, alpha: 1)
        init(route: RehearsalRoute, district: DioramaDistrict, comparison: RehearsalAlignedPaths?) {
            alternative = comparison
            let start = route.outbound.points[0], end = route.outbound.points.last!
            baseAzimuth = atan2(end.z - start.z, end.x - start.x) - .pi / 2 + .pi / 10
            bounds = district.bounds
            width = district.routeWidth
            baseHeight = max(10, min(22, max(bounds.width, bounds.depth) * 0.032))
            frame = RehearsalOverviewFrame(points: bounds.corners,
                                         buildingHeight: max(width * 4, (district.footprints.filter(\.volume).map { $0.building.height }.max() ?? 0) * district.heightScale))
            // Layered physical plinth with a softer contact shadow and recessed neutral model surface.
            let edge = Self.material(UIColor(red: 0.37, green: 0.48, blue: 0.49, alpha: 1), lit: true)
            let top = Self.material(UIColor(red: 0.83, green: 0.86, blue: 0.85, alpha: 1), lit: true)
            let board = SCNBox(width: bounds.width, height: baseHeight, length: bounds.depth, chamferRadius: min(3, baseHeight / 4))
            board.materials = [edge, edge, edge, edge, top, edge]
            let slab = SCNNode(geometry: board)
            slab.position = SCNVector3(Float(bounds.center.x), Float(-baseHeight / 2 - 0.05), Float(bounds.center.z))
            scene.rootNode.addChildNode(slab)
            let plinth = SCNBox(width: bounds.width + 8, height: 5, length: bounds.depth + 8, chamferRadius: 2)
            plinth.materials = [Self.material(UIColor(red: 0.25, green: 0.36, blue: 0.38, alpha: 1), lit: true)]
            let base = SCNNode(geometry: plinth)
            base.position = SCNVector3(Float(bounds.center.x), Float(-baseHeight - 2.5), Float(bounds.center.z))
            scene.rootNode.addChildNode(base)
            // The snapshot's geographic extent is distinguished from unobserved space.
            if let coverage = district.coverage {
                let plate = SCNBox(width: coverage.width, height: 0.12, length: coverage.depth, chamferRadius: 0)
                plate.materials = [Self.material(UIColor(red: 0.91, green: 0.90, blue: 0.84, alpha: 1), lit: true)]
                let node = SCNNode(geometry: plate)
                node.position = SCNVector3(Float(coverage.center.x), 0.04, Float(coverage.center.z))
                scene.rootNode.addChildNode(node)
            }
            // Lines are symbolic reference centerlines, not measured carriageways or sidewalks.
            scene.rootNode.addChildNode(Self.stroke(district.roads, width: width * 0.46, y: 0.16,
                color: UIColor(red: 0.66, green: 0.70, blue: 0.68, alpha: 1)))
            scene.rootNode.addChildNode(Self.stroke(district.roads, width: width * 0.28, y: 0.18,
                color: UIColor(red: 0.90, green: 0.91, blue: 0.87, alpha: 1)))
            scene.rootNode.addChildNode(Self.stroke(district.paths, width: width * 0.17, y: 0.20,
                color: UIColor(red: 0.57, green: 0.65, blue: 0.62, alpha: 1)))
            let outlines = district.footprints.flatMap(\.edges)
            scene.rootNode.addChildNode(Self.stroke(outlines, width: max(0.5, width * 0.055), y: 0.22,
                color: UIColor(red: 0.48, green: 0.56, blue: 0.54, alpha: 1)))
            let architecturalPalette: [UIColor] = [
                UIColor(red: 0.88, green: 0.86, blue: 0.79, alpha: 1),
                UIColor(red: 0.79, green: 0.84, blue: 0.82, alpha: 1),
                UIColor(red: 0.86, green: 0.85, blue: 0.80, alpha: 1),
                UIColor(red: 0.86, green: 0.81, blue: 0.73, alpha: 1),
                UIColor(red: 0.82, green: 0.85, blue: 0.87, alpha: 1)]
            for footprint in district.footprints where footprint.volume {
                let building = footprint.building, ring = building.ring
                let x = ring.map(\.x).reduce(0, +) / Double(ring.count)
                let z = ring.map(\.z).reduce(0, +) / Double(ring.count)
                let polygon = UIBezierPath()
                polygon.move(to: CGPoint(x: ring[0].x - x, y: -(ring[0].z - z)))
                for p in ring.dropFirst() { polygon.addLine(to: CGPoint(x: p.x - x, y: -(p.z - z))) }
                polygon.close()
                let height = max(1, building.height * district.heightScale)
                let shape = SCNShape(path: polygon, extrusionDepth: height)
                let wall = Self.material(architecturalPalette[RehearsalFacade.palette(building.id)], lit: true)
                let roof = Self.material(UIColor(red: 0.94, green: 0.93, blue: 0.87, alpha: 1), lit: true)
                shape.materials = [roof, roof, wall]
                let node = SCNNode(geometry: shape)
                node.eulerAngles.x = -.pi / 2
                node.position = SCNVector3(Float(x), Float(height / 2 + 0.14), Float(z))
                scene.rootNode.addChildNode(node)
                // A fine roof outline adds model-making detail without inventing façade features.
                scene.rootNode.addChildNode(Self.stroke([ring + [ring[0]]], width: max(0.30, width * 0.035),
                    y: height + 0.17, color: UIColor(red: 0.62, green: 0.66, blue: 0.63, alpha: 1)))
            }
            out.addChildNode(Self.stroke([route.outbound.points], width: width * 1.35, y: 0.32, color: .white))
            out.addChildNode(Self.stroke([route.outbound.points], width: width * 0.98, y: 0.36, color: Self.teal))
            let backDashes = DioramaStroke.dashed(route.inbound.points, unit: width * 1.4)
            back.addChildNode(Self.stroke(backDashes, width: width * 0.73, y: 0.40, color: .white))
            back.addChildNode(Self.stroke(backDashes, width: width * 0.48, y: 0.44, color: Self.purple))
            if let comparison {
                altOut.addChildNode(Self.stroke([comparison.outbound], width: width * 0.68, y: 0.48, color: Self.orange))
                let dashes = DioramaStroke.dashed(comparison.inbound, unit: width * 1.4)
                altBack.addChildNode(Self.stroke(dashes, width: width * 0.45, y: 0.52, color: .white))
                altBack.addChildNode(Self.stroke(dashes, width: width * 0.27, y: 0.56, color: UIColor(red: 0.54, green: 0.23, blue: 0.06, alpha: 1)))
            }
            for node in [out, back, altOut, altBack, pins, camera] { scene.rootNode.addChildNode(node) }
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = RehearsalOverviewFrame.fieldOfView
            camera.camera?.zNear = 1
            camera.camera?.zFar = max(800, frame.radius * 14)
            let ambient = SCNNode()
            ambient.light = SCNLight(); ambient.light?.type = .ambient; ambient.light?.intensity = 510
            scene.rootNode.addChildNode(ambient)
            let sun = SCNNode()
            sun.light = SCNLight(); sun.light?.type = .directional; sun.light?.intensity = 650
            sun.eulerAngles = SCNVector3(-0.95, -0.7, 0)
            sun.light?.castsShadow = true
            sun.light?.shadowColor = UIColor(red: 0.14, green: 0.24, blue: 0.26, alpha: 0.35)
            sun.light?.shadowRadius = 4
            sun.light?.shadowMapSize = CGSize(width: 2048, height: 2048)
            scene.rootNode.addChildNode(sun)
        }
        func update(mode: DioramaMode, plan: DioramaPlan, checkpoints: [DioramaCheckpoint], focus: Int?, quarter: Int, topDown: Bool, aspect: Double) {
            out.isHidden = mode == .back || plan == .alternative
            altOut.isHidden = mode == .back || plan == .primary
            back.isHidden = mode == .out || plan == .alternative
            altBack.isHidden = mode == .out || plan == .primary
            let selected = checkpoints.first(where: { $0.id == focus })
            let local = selected.map { RehearsalOverviewFrame(points: DioramaBounds([$0.point], padding: max(55, width * 8)).corners, buildingHeight: max(15, min(60, frame.height))) } ?? frame
            let azimuth = baseAzimuth + Double(quarter) * .pi / 2
            let elevation = (topDown ? 84.0 : 50.0) * .pi / 180
            let d = local.fittedDistance(azimuth: azimuth, elevation: elevation, aspect: aspect) * (selected == nil ? 0.84 : 0.95)
            let y = local.height * 0.28
            let target = SCNVector3(Float(local.center.x), Float(y), Float(local.center.z))
            camera.position = SCNVector3(Float(local.center.x + d * cos(azimuth) * cos(elevation)),
                                         Float(y + d * sin(elevation)),
                                         Float(local.center.z + d * sin(azimuth) * cos(elevation)))
            camera.look(at: target, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            if lastMode != mode || lastFocus != focus || lastPlan != plan {
                pins.childNodes.forEach { $0.removeFromParentNode() }
                for point in checkpoints {
                    // A+B overview prioritises the two destinations. The numbered chips still
                    // focus exact checkpoints, but don't crowd a nearby B destination marker.
                    let atStart = point.id == checkpoints.first?.id
                    let atEnd = point.id == checkpoints.last?.id
                    if plan == .overlay && !atStart && !atEnd && point.id != focus { continue }
                    let color = point.id == focus ? Self.orange : (plan == .alternative ? Self.orange : mode == .back ? Self.purple : Self.teal)
                    let size = selected == nil ? width * 4.3 : min(width * 2.6, 22)
                    let isDestination = mode == .back ? atStart : atEnd
                    let text = plan == .overlay && isDestination ? "A" : String(point.id)
                    addPin(point.point, text: text, size: size, color: color)
                }
                if plan == .overlay, let alt = alternative,
                   let end = mode == .back ? alt.inbound.first : alt.outbound.last {
                    addPin(end, text: "B", size: selected == nil ? width * 4.3 : min(width * 2.6, 22), color: Self.orange)
                }
                lastMode = mode; lastFocus = focus; lastPlan = plan
            }
        }
        private func addPin(_ point: RehearsalPoint, text: String, size: Double, color: UIColor) {
            let plane = SCNPlane(width: size, height: size)
            let image = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128)).image { _ in
                let circle = UIBezierPath(ovalIn: CGRect(x: 6, y: 6, width: 116, height: 116))
                color.setFill(); circle.fill()
                UIColor.white.setStroke(); circle.lineWidth = 7; circle.stroke()
                let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 63, weight: .bold), .foregroundColor: UIColor.white]
                let s = text as NSString
                let extent = s.size(withAttributes: style)
                s.draw(at: CGPoint(x: (128 - extent.width) / 2, y: (128 - extent.height) / 2), withAttributes: style)
            }
            let m = SCNMaterial(); m.diffuse.contents = image; m.lightingModel = .constant
            m.isDoubleSided = true; m.readsFromDepthBuffer = false; m.writesToDepthBuffer = false
            plane.materials = [m]
            let node = SCNNode(geometry: plane)
            node.position = SCNVector3(Float(point.x), Float(size * 0.44), Float(point.z))
            node.constraints = [SCNBillboardConstraint()]
            node.renderingOrder = 20
            pins.addChildNode(node)
        }
        private static func material(_ color: UIColor, lit: Bool) -> SCNMaterial {
            let m = SCNMaterial()
            m.diffuse.contents = color
            m.lightingModel = lit ? .lambert : .constant
            m.isDoubleSided = true
            return m
        }
        private static func stroke(_ strips: [[RehearsalPoint]], width: Double, y: Double, color: UIColor) -> SCNNode {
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
            for point in strips.flatMap({ $0 }) {
                let base = Int32(vertices.count)
                vertices.append(SCNVector3(Float(point.x), Float(y), Float(point.z)))
                for i in 0..<8 {
                    let theta = Double(i) * .pi / 4
                    vertices.append(SCNVector3(Float(point.x + cos(theta) * width / 2), Float(y), Float(point.z + sin(theta) * width / 2)))
                }
                for i in 0..<8 {
                    indices += [base, base + 1 + Int32(i), base + 1 + Int32((i + 1) % 8)]
                }
            }
            guard !vertices.isEmpty else { return SCNNode() }
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                       elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            geometry.materials = [material(color, lit: false)]
            return SCNNode(geometry: geometry)
        }
    }
}
#endif
