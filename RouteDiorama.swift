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
    @State private var delays: DelayAssumptions
    @State private var closed = false
    @State private var focus: Int?
    @State private var angle = 0
    @State private var comparison: Comparison?
    @State private var lookup: String?
    @State private var lookupTask: Task<Void, Never>?
    @State private var error: String?
    @State private var pairs: [String: WalkPair]
    @State private var routes: [String: RehearsalRoute]

    private struct Comparison {
        let place: TimeMapData.Place
        let pair: WalkPair
        let paths: RehearsalAlignedPaths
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
    }
    private var assessment: VisitAssessment {
        VisitAssessment(place: session.place, window: session.window, buffer: session.buffer, route: session.pair, delays: delays)
    }
    private var budget: DioramaBudget {
        .init(assessment: assessment, cap: session.place.stayCap, minutes: session.window.minutes, buffer: session.buffer, closed: closed)
    }
    private var stops: [DioramaCheckpoint] {
        mode == .back
        ? DioramaCheckpoint.make(path: session.route.inbound, guide: session.route.returnGuide, end: "복귀 지점")
        : DioramaCheckpoint.make(path: session.route.outbound, guide: session.route.outwardGuide, end: session.place.name)
    }
    private var options: [RehearsalAlternative] {
        RehearsalAlternative.options(current: session.place.id, candidates: session.candidates, window: session.window,
                                     buffer: session.buffer, routes: pairs, delays: delays)
            .filter { min($0.place.stayCap, $0.assessment.usable) >= $0.assessment.needed }
    }
    private var buildings: [RehearsalStreetGeometry.Building] {
        var result: [String: RehearsalStreetGeometry.Building] = [:]
        for b in session.route.outwardGeometry.buildings + session.route.returnGeometry.buildings {
            var building = b
            building.outlineOnly = b.outlineOnly || (result[b.id]?.outlineOnly ?? false)
            result[b.id] = building
        }
        return result.values.sorted { $0.id < $1.id }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                model
                timeCard
                scenario
                alternatives
                VStack(alignment: .leading, spacing: 5) {
                    Text("Apple 도보 안내선 · 참고 건물·도로선은 OpenStreetMap")
                    Link("© OpenStreetMap contributors · ODbL", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    Text("실측 3D가 아닙니다. 건물 높이는 참고값·추정값이며, 빈 공간은 자료 미확인 구역입니다. 도로 폭, 층, 입구, 공사, 혼잡은 알 수 없습니다. 실제 이동은 지도 앱에서 확인하세요.")
                }.font(.caption).foregroundStyle(DioramaPalette.muted)
            }.padding(16)
        }
        .background(DioramaPalette.paper.ignoresSafeArea())
        .foregroundStyle(DioramaPalette.ink)
        .preferredColorScheme(.light)
        .onDisappear { lookupTask?.cancel() }
        .onChange(of: mode) { _, _ in focus = nil }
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
    private var model: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("동선 방향", selection: $mode) {
                ForEach(DioramaMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("diorama.mode")
            ZStack(alignment: .topLeading) {
                GeometryReader { geometry in
                    DioramaScene(route: session.route, buildings: buildings, mode: mode, checkpoints: stops,
                                 focus: focus, quarter: angle, comparison: comparison?.paths,
                                 aspect: Double(geometry.size.width / max(1, geometry.size.height)))
                        .id(comparison?.place.id ?? "base")
                }.frame(height: 315)
                    .accessibilityLabel("입체 경로 모형, 번호별 구간 확대와 동선 방향을 아래 버튼으로 선택")
                VStack(alignment: .leading, spacing: 3) {
                    Text(focus == nil ? "전체 모형" : "구간 확대").font(.caption.bold())
                    Text("\(buildings.count)개 참고 건물 · 외관 미확인").font(.caption2)
                }.padding(9).background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 10)).padding(9)
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        HStack(spacing: 0) {
                            Button { angle = (angle + 1) % 4 } label: {
                                Image(systemName: "arrow.clockwise").font(.title3).frame(width: 46, height: 44)
                            }.accessibilityLabel("모형 90도 회전")
                            Button { focus = nil; angle = 0 } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.title3).frame(width: 46, height: 44)
                            }.accessibilityLabel("전체 모형으로")
                        }.buttonStyle(.plain).foregroundStyle(DioramaPalette.ink)
                            .background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 12))
                    }.padding(9)
                }
            }.clipShape(RoundedRectangle(cornerRadius: 18))
            HStack(spacing: 12) {
                legend("가는 길", DioramaPalette.teal)
                legend("복귀 점선", DioramaPalette.purple, dashed: true)
                if comparison != nil { legend("대안", DioramaPalette.amber) }
                Spacer(minLength: 0)
            }.font(.caption)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Button { focus = nil } label: { chip("전체", selected: focus == nil) }
                    ForEach(stops) { stop in
                        Button { focus = stop.id } label: { chip("\(stop.id)  \(stop.title)", selected: focus == stop.id) }
                    }
                }.buttonStyle(.plain)
            }
            if let stop = stops.first(where: { $0.id == focus }) {
                Text(stop.detail).font(.caption).foregroundStyle(DioramaPalette.muted)
            }
            HStack {
                Label("안내선", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                Spacer()
                Text("편도 \(Int((mode == .back ? session.route.inbound.length : session.route.outbound.length).rounded()))m")
                    .monospacedDigit()
            }.font(.caption).foregroundStyle(DioramaPalette.muted)
        }.padding(12).background(.white, in: RoundedRectangle(cornerRadius: 21))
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
    private func budgetBar(_ b: DioramaBudget) -> some View {
        let values: [(String, Int, Color)] = [
            ("가기", b.out, DioramaPalette.teal), ("대기", b.waiting, DioramaPalette.amber),
            ("체류", b.stay, Color.green.opacity(0.72)), ("복귀", b.back, DioramaPalette.purple),
            ("여유 확보", b.reserve, Color.gray.opacity(0.65)), ("남음", b.spare, Color.gray.opacity(0.23))
        ]
        return VStack(alignment: .leading, spacing: 7) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(values.indices, id: \.self) { i in
                        if values[i].1 > 0 {
                            Rectangle().fill(values[i].2).frame(width: proxy.size.width * CGFloat(values[i].1) / CGFloat(max(1, session.window.minutes + b.overflow)))
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 6))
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
                incident("휴무", "방문 불가 가정", "door.left.hand.closed", $closed)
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
                Text("플랜 B").font(.headline)
                Spacer()
                if comparison != nil { Button("비교 해제") { comparison = nil; focus = nil }.font(.caption).tint(DioramaPalette.teal) }
            }
            if let c = comparison {
                let a = VisitAssessment(place: c.place, window: session.window, buffer: session.buffer, route: c.pair, delays: delays)
                let b = DioramaBudget(assessment: a, cap: c.place.stayCap, minutes: session.window.minutes, buffer: session.buffer, closed: false)
                Text(c.place.name).font(.subheadline.bold()).foregroundStyle(DioramaPalette.amber)
                budgetBar(b)
                Text("왕복 \(a.out + a.back)분 · 체류 \(b.stay)분 · \(a.fits && b.stay >= a.needed ? "시간 조건 충족" : "조건 미충족")")
                    .font(.caption).foregroundStyle(DioramaPalette.muted)
                Text("주황색은 확인된 대안 동선입니다. 원래 장소 주변 참고 건물만 표시되며, 대안 주변은 불완전할 수 있습니다.").font(.caption).foregroundStyle(DioramaPalette.muted)
                if let chooseAlternative, a.fits && b.stay >= a.needed {
                    Button { chooseAlternative(c.place.id, delays); dismiss() } label: {
                        Label("이 대안으로 시간 지도 열기", systemImage: "arrow.right.circle.fill").font(.subheadline.bold())
                    }.tint(DioramaPalette.teal)
                }
                Divider()
            }
            if options.isEmpty { Text("현재 가정에 맞는 기존 후보가 없습니다.").font(.subheadline).foregroundStyle(DioramaPalette.muted) }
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
            if let error { Text(error).font(.caption).foregroundStyle(DioramaPalette.amber) }
            Text("출발 전 대체 목적지 비교입니다. 이동 중 현재 위치에서의 재탐색이 아닙니다.").font(.caption).foregroundStyle(DioramaPalette.muted)
        }.padding(15).background(.white, in: RoundedRectangle(cornerRadius: 20))
    }
    private func compare(_ place: TimeMapData.Place) {
        guard lookup == nil else { return }
        error = nil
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
                    error = "왕복 위치 정보를 확인하지 못했습니다. 추정 경로는 표시하지 않습니다."; return
                }
                routes[place.id] = route
                let check = VisitAssessment(place: place, window: session.window, buffer: session.buffer, route: pair, delays: delays)
                guard check.fits, min(place.stayCap, check.usable) >= check.needed else {
                    error = "실제 도보 시간으로 다시 계산하니 현재 조건에 맞지 않습니다."; return
                }
                focus = nil
                mode = .both
                comparison = .init(place: place, pair: pair, paths: aligned)
            } catch is CancellationError { }
            catch { self.error = "도보 경로 조회 실패 · 연결을 확인하고 다시 시도해 주세요." }
        }
    }
}

/// A static architectural model, not a game engine. The camera only changes on explicit actions.
private struct DioramaScene: UIViewRepresentable {
    let route: RehearsalRoute
    let buildings: [RehearsalStreetGeometry.Building]
    let mode: DioramaMode
    let checkpoints: [DioramaCheckpoint]
    let focus: Int?
    let quarter: Int
    let comparison: RehearsalAlignedPaths?
    let aspect: Double
    func makeCoordinator() -> Stage { Stage(route: route, buildings: buildings, comparison: comparison) }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.backgroundColor = UIColor(red: 0.83, green: 0.88, blue: 0.89, alpha: 1)
        view.antialiasingMode = .multisampling2X
        view.allowsCameraControl = false
        view.rendersContinuously = false
        view.isPlaying = false
        return view
    }
    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.update(mode: mode, checkpoints: checkpoints, focus: focus, quarter: quarter,
                                   aspect: aspect)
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
        private static let teal = UIColor(red: 0.0, green: 0.49, blue: 0.52, alpha: 1)
        private static let purple = UIColor(red: 0.36, green: 0.22, blue: 0.79, alpha: 1)
        private static let orange = UIColor(red: 0.93, green: 0.40, blue: 0.12, alpha: 1)
        init(route: RehearsalRoute, buildings: [RehearsalStreetGeometry.Building], comparison: RehearsalAlignedPaths?) {
            let points = route.outbound.points + route.inbound.points + (comparison?.points ?? [])
            let start = route.outbound.points[0], end = route.outbound.points.last!
            // View the primary journey primarily across the screen, rather than along its depth.
            baseAzimuth = atan2(end.z - start.z, end.x - start.x) - .pi / 2
            let extent = DioramaBounds(points, padding: 0)
            let padding = max(24, min(70, max(extent.width, extent.depth) * 0.09))
            bounds = DioramaBounds(points + buildings.flatMap(\.ring), padding: padding)
            width = max(2.2, min(12, max(bounds.width, bounds.depth) * 0.014))
            baseHeight = max(4, min(17, max(bounds.width, bounds.depth) * 0.025))
            frame = RehearsalOverviewFrame(points: bounds.corners, buildingHeight: max(width * 4, buildings.filter { !$0.outlineOnly }.map(\.height).max() ?? 0))
            let board = SCNBox(width: bounds.width, height: baseHeight, length: bounds.depth, chamferRadius: min(4, baseHeight / 4))
            let edge = Self.material(UIColor(red: 0.52, green: 0.62, blue: 0.61, alpha: 1), lit: true)
            let top = Self.material(UIColor(red: 0.86, green: 0.86, blue: 0.80, alpha: 1), lit: true)
            board.materials = [edge, edge, edge, edge, top, edge]
            let slab = SCNNode(geometry: board)
            slab.position = SCNVector3(Float(bounds.center.x), Float(-baseHeight / 2 - 0.05), Float(bounds.center.z))
            scene.rootNode.addChildNode(slab)
            var lines: [String: RehearsalStreetGeometry.Line] = [:]
            for line in route.outwardGeometry.lines + route.returnGeometry.lines { lines[line.id] = line }
            let roads = lines.values.flatMap { line in
                zip(line.points, line.points.dropFirst()).compactMap { bounds.clip($0, $1) }
            }
            scene.rootNode.addChildNode(Self.stroke(roads, width: width * 0.22, y: 0.08, color: UIColor(red: 0.62, green: 0.65, blue: 0.63, alpha: 1)))
            for building in buildings {
                guard building.ring.count >= 3 else { continue }
                let ring = building.ring
                scene.rootNode.addChildNode(Self.stroke([ring + [ring[0]]], width: max(0.45, width * 0.11), y: 0.12, color: UIColor(red: 0.46, green: 0.55, blue: 0.54, alpha: 1)))
                let nearAlternate = [comparison?.outbound, comparison?.inbound].compactMap { $0 }.compactMap(RehearsalPath.init).contains {
                    (RehearsalStreetGeometry.proximity(ring, closed: true, to: $0)?.gap ?? .infinity) <= width
                }
                if building.outlineOnly || nearAlternate { continue }
                let x = ring.map(\.x).reduce(0, +) / Double(ring.count)
                let z = ring.map(\.z).reduce(0, +) / Double(ring.count)
                let polygon = UIBezierPath()
                polygon.move(to: CGPoint(x: ring[0].x - x, y: -(ring[0].z - z)))
                for p in ring.dropFirst() { polygon.addLine(to: CGPoint(x: p.x - x, y: -(p.z - z))) }
                polygon.close()
                let height = max(1, building.height)
                let shape = SCNShape(path: polygon, extrusionDepth: height)
                shape.materials = [Self.material(UIColor(red: 0.88, green: 0.90, blue: 0.85, alpha: 1), lit: true),
                                   Self.material(.lightGray, lit: true),
                                   Self.material(UIColor(red: 0.70, green: 0.77, blue: 0.75, alpha: 1), lit: true)]
                let node = SCNNode(geometry: shape)
                node.eulerAngles.x = -.pi / 2
                node.position = SCNVector3(Float(x), Float(height / 2), Float(z))
                scene.rootNode.addChildNode(node)
            }
            out.addChildNode(Self.stroke([route.outbound.points], width: width * 1.28, y: 0.19, color: .white))
            out.addChildNode(Self.stroke([route.outbound.points], width: width * 0.86, y: 0.23, color: Self.teal))
            let backDashes = DioramaStroke.dashed(route.inbound.points, unit: width * 1.4)
            back.addChildNode(Self.stroke(backDashes, width: width * 0.72, y: 0.29, color: .white))
            back.addChildNode(Self.stroke(backDashes, width: width * 0.48, y: 0.32, color: Self.purple))
            if let comparison {
                altOut.addChildNode(Self.stroke([comparison.outbound], width: width * 0.42, y: 0.38, color: Self.orange))
                altBack.addChildNode(Self.stroke(DioramaStroke.dashed(comparison.inbound, unit: width * 1.4), width: width * 0.23, y: 0.42, color: UIColor(red: 0.54, green: 0.23, blue: 0.06, alpha: 1)))
            }
            for node in [out, back, altOut, altBack, pins, camera] { scene.rootNode.addChildNode(node) }
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = RehearsalOverviewFrame.fieldOfView
            camera.camera?.zNear = 1
            camera.camera?.zFar = max(800, frame.radius * 14)
            let ambient = SCNNode()
            ambient.light = SCNLight(); ambient.light?.type = .ambient; ambient.light?.intensity = 420
            scene.rootNode.addChildNode(ambient)
            let sun = SCNNode()
            sun.light = SCNLight(); sun.light?.type = .directional; sun.light?.intensity = 780
            sun.eulerAngles = SCNVector3(-0.95, -0.7, 0)
            sun.light?.castsShadow = true
            sun.light?.shadowColor = UIColor.black.withAlphaComponent(0.25)
            sun.light?.shadowMapSize = CGSize(width: 1024, height: 1024)
            scene.rootNode.addChildNode(sun)
        }
        func update(mode: DioramaMode, checkpoints: [DioramaCheckpoint], focus: Int?, quarter: Int, aspect: Double) {
            out.isHidden = mode == .back; altOut.isHidden = mode == .back
            back.isHidden = mode == .out; altBack.isHidden = mode == .out
            let selected = checkpoints.first(where: { $0.id == focus })
            let local = selected.map { RehearsalOverviewFrame(points: DioramaBounds([$0.point], padding: max(55, width * 8)).corners, buildingHeight: max(15, min(60, frame.height))) } ?? frame
            let azimuth = baseAzimuth + Double(quarter) * .pi / 2
            let elevation = 58.0 * .pi / 180
            let d = local.fittedDistance(azimuth: azimuth, elevation: elevation, aspect: aspect) * (selected == nil ? 0.84 : 0.95)
            let y = local.height * 0.28
            let target = SCNVector3(Float(local.center.x), Float(y), Float(local.center.z))
            camera.position = SCNVector3(Float(local.center.x + d * cos(azimuth) * cos(elevation)),
                                         Float(y + d * sin(elevation)),
                                         Float(local.center.z + d * sin(azimuth) * cos(elevation)))
            camera.look(at: target, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            if lastMode != mode || lastFocus != focus {
                pins.childNodes.forEach { $0.removeFromParentNode() }
                for point in checkpoints {
                    // Pins are actual projected path positions; selected detail is a review point, not a turn instruction.
                    let size = selected == nil ? width * 4.6 : min(width * 3.0, 18)
                    let plane = SCNPlane(width: size, height: size)
                    let image = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128)).image { _ in
                        let circle = UIBezierPath(ovalIn: CGRect(x: 6, y: 6, width: 116, height: 116))
                        (point.id == focus ? Self.orange : (mode == .back ? Self.purple : Self.teal)).setFill()
                        circle.fill()
                        UIColor.white.setStroke(); circle.lineWidth = 7; circle.stroke()
                        let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 63, weight: .bold), .foregroundColor: UIColor.white]
                        let s = String(point.id) as NSString
                        let extent = s.size(withAttributes: style)
                        s.draw(at: CGPoint(x: (128 - extent.width) / 2, y: (128 - extent.height) / 2), withAttributes: style)
                    }
                    let m = SCNMaterial(); m.diffuse.contents = image; m.lightingModel = .constant
                    m.isDoubleSided = true; m.readsFromDepthBuffer = false; m.writesToDepthBuffer = false
                    plane.materials = [m]
                    let node = SCNNode(geometry: plane)
                    node.position = SCNVector3(Float(point.point.x), Float(size * 0.44), Float(point.point.z))
                    node.constraints = [SCNBillboardConstraint()]
                    node.renderingOrder = 20
                    pins.addChildNode(node)
                }
                lastMode = mode; lastFocus = focus
            }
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
