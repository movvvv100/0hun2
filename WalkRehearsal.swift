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

    /// Bound geometry complexity; the original route remains intact for interpolation.
    var displayPoints: [RehearsalPoint] {
        if points.count <= 320 { return points }
        return (0...320).map { location(at: Double($0) / 320) }
    }
}

#if canImport(SwiftUI) && canImport(MapKit) && os(iOS)
import SwiftUI
import MapKit
import SceneKit
import UIKit

struct RehearsalRoute {
    let outbound, inbound: RehearsalPath
    let outwardMarkers, returnMarkers: [RehearsalPath.Marker]

    init?(outbound: MKPolyline, inbound: MKPolyline) {
        guard outbound.pointCount >= 2, inbound.pointCount >= 2 else { return nil }
        let origin = outbound.points()[0]
        let scale = MKMapPointsPerMeterAtLatitude(origin.coordinate.latitude)
        guard scale.isFinite, scale > 0 else { return nil }
        func path(_ line: MKPolyline) -> RehearsalPath? {
            RehearsalPath((0..<line.pointCount).map { index in
                let p = line.points()[index]
                return RehearsalPoint(x: (p.x - origin.x) / scale, z: (p.y - origin.y) / scale)
            })
        }
        guard let a = path(outbound), let b = path(inbound) else { return nil }
        self.outbound = a
        self.inbound = b
        outwardMarkers = a.markers()
        returnMarkers = b.markers()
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
    var partial = false
}

private enum RehearsalLeg: String, CaseIterable {
    case outbound = "가는 길"
    case inbound = "돌아오는 길"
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
    case follow = "따라 걷기"
    case eyes = "눈높이"
}

struct WalkRehearsalView: View {
    let session: RehearsalSession
    var chooseAlternative: ((String, DelayAssumptions) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var leg = RehearsalLeg.outbound
    @State private var camera = RehearsalCamera.follow
    @State private var delays: DelayAssumptions
    @State private var progress = 0.0
    @State private var playing = false
    @State private var checkpointShown = false
    @State private var checkpointOpen = false

    init(session: RehearsalSession, chooseAlternative: ((String, DelayAssumptions) -> Void)? = nil) {
        self.session = session
        self.chooseAlternative = chooseAlternative
        _delays = State(initialValue: session.initialDelays)
    }

    private var accent: Color { Color(red: 0.42, green: 0.89, blue: 0.81) }
    private var assessment: VisitAssessment {
        VisitAssessment(place: session.place, window: session.window, buffer: session.buffer,
                        route: session.pair, delays: delays)
    }
    private var baseline: VisitAssessment {
        VisitAssessment(place: session.place, window: session.window, buffer: session.buffer,
                        route: session.pair, delays: DelayAssumptions())
    }
    private var route: RehearsalPath { leg == .outbound ? session.route.outbound : session.route.inbound }
    private var markers: [RehearsalPath.Marker] {
        leg == .outbound ? session.route.outwardMarkers : session.route.returnMarkers
    }
    private var nextMarker: RehearsalPath.Marker? { route.nextMarker(at: progress, in: markers) }
    private var priorMarker: RehearsalPath.Marker? { route.previousMarker(at: progress, in: markers) }
    private var situationPoint: Double {
        session.route.outwardMarkers.filter { $0.fraction >= 0.25 && $0.fraction <= 0.75 }
            .min { abs($0.fraction - 0.5) < abs($1.fraction - 0.5) }?.fraction ?? 0.5
    }
    private var travelMinutes: Int { leg == .outbound ? assessment.out : assessment.back }
    private var planB: [RehearsalAlternative] {
        RehearsalAlternative.options(current: session.place.id, candidates: session.candidates,
                                     window: session.window, buffer: session.buffer,
                                     routes: session.confirmedPairs, delays: delays)
    }
    private var explanation: String {
        if assessment.missesOrder { return "주문 마감 조건에 맞지 않아요." }
        if assessment.exceedsWalk || assessment.exceedsRoundWalk { return "선택한 도보 한도를 넘어요." }
        if assessment.margin < 0 { return "최소 체류에 \(-assessment.margin)분 부족해요." }
        return assessment.margin == 0 ? "최소 체류와 복귀 여유를 딱 충족해요." : "최소 체류 뒤 여유 \(assessment.margin)분"
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("미리 걷기").font(.title2.bold())
                            Text(session.place.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                                .background(.white.opacity(0.1), in: Circle())
                        }.accessibilityLabel("리허설 닫기")
                    }
                    ZStack(alignment: .topLeading) {
                        RehearsalScene(route: session.route, leg: leg, progress: progress, cameraMode: camera)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Label("3D 동선 리허설", systemImage: "figure.walk")
                                .font(.caption.bold())
                            Text("실제 경로 · 가상 무대").font(.caption2)
                        }.padding(9).background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
                            .padding(12)
                    }
                    .frame(height: min(440, max(255, geometry.size.height * 0.45)))
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 5) {
                            Circle().fill(accent).frame(width: 8, height: 8)
                            Text(progress >= 1 ? (leg == .outbound ? "장소 도착" : "복귀 지점 도착") :
                                 leg == .outbound ? "장소로 이동" : "복귀 지점으로 이동")
                            Spacer()
                            Text("약 \(Int((route.length * progress).rounded())) / \(Int(route.length.rounded()))m")
                                .monospacedDigit()
                        }.font(.caption.bold()).padding(12).background(.black.opacity(0.78))
                            .clipShape(RoundedRectangle(cornerRadius: 10)).padding(9)
                    }
                    Picker("시점", selection: $camera) {
                        ForEach(RehearsalCamera.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("rehearsal.camera")
                    routeOverview
                    Picker("동선", selection: $leg) {
                        ForEach(RehearsalLeg.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    .onChange(of: leg) { _, _ in
                        playing = false; progress = 0; checkpointShown = false; checkpointOpen = false
                    }
                    HStack(spacing: 12) {
                        Button {
                            if progress >= 1 { progress = 0; checkpointShown = false }
                            checkpointOpen = false
                            playing.toggle()
                        } label: {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .font(.title3).frame(width: 44, height: 44)
                                .background(accent, in: Circle()).foregroundStyle(.black)
                        }
                        .disabled(reduceMotion)
                        .accessibilityLabel(playing ? "일시 정지" : "동선 재생")
                        Button {
                            playing = false; checkpointOpen = false
                            progress = priorMarker?.fraction ?? 0
                        } label: {
                            Image(systemName: "backward.end.fill").frame(width: 44, height: 44)
                        }.disabled(priorMarker == nil).accessibilityLabel("이전 진행 지점")
                        Slider(value: $progress, in: 0...1, onEditingChanged: {
                            if $0 { playing = false; checkpointOpen = false }
                        })
                            .tint(accent)
                            .accessibilityLabel("경로 진행 위치")
                            .accessibilityValue("\(Int(progress * 100))퍼센트")
                        Button {
                            playing = false; checkpointOpen = false
                            progress = nextMarker?.fraction ?? 1
                        } label: {
                            Image(systemName: "forward.end.fill").frame(width: 44, height: 44)
                        }.disabled(nextMarker == nil).accessibilityLabel("다음 진행 지점")
                    }
                    Text("\(leg.rawValue) 예상 \(travelMinutes)분 · 압축 재생 · 중간 상황 점검")
                        .font(.caption).foregroundStyle(.secondary)
                    if checkpointOpen {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("상황 점검 · 가상 상황", systemImage: "exclamationmark.bubble")
                                .font(.subheadline.bold()).foregroundStyle(.orange)
                            Text(delays.detour ? "길 찾기 3분 지연을 이미 포함했어요. 복귀 시간을 확인해 보세요." :
                                 "길 찾기에 3분 더 걸린다면? 복귀 시간을 먼저 확인해 보세요.")
                                .font(.caption)
                            HStack {
                                Button(delays.detour ? "가정 확인" : "3분 지연 가정") {
                                    delays.detour = true
                                    checkpointOpen = false
                                }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                                Button("현재 가정으로 계속") {
                                    checkpointOpen = false
                                    playing = !reduceMotion
                                }.buttonStyle(.bordered)
                            }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    }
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
                    if delays.active || !assessment.fits {
                        alternativePanel
                    }
                    Text("리허설 시작 시점 시간 예산 \(session.window.minutes)분 기준 · 굽이는 경로 형상에서 계산한 참고 지점이에요. 실제 도로·건물·횡단보도·장애물·혼잡도는 재현하지 않아요. 지연은 선택한 가정이며 실제 예측이 아닙니다.\(session.place.hoursKnown ? "" : " 영업시간 미확인 장소입니다.")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
            }
        }
        .background(Color(red: 0.035, green: 0.07, blue: 0.10).ignoresSafeArea())
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .task(id: playing) {
            guard playing, !reduceMotion else { return }
            while !Task.isCancelled && progress < 1 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                let previous = progress
                progress = min(1, progress + 1.0 / 240)
                if leg == .outbound && previous < situationPoint && progress >= situationPoint && !checkpointShown {
                    checkpointShown = true
                    checkpointOpen = true
                    break
                }
            }
            playing = false
        }
        .onChange(of: reduceMotion) { _, value in if value { playing = false } }
    }

    private var routeOverview: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: nextMarker?.kind.symbol ?? "flag.checkered")
                    .font(.title3.bold()).foregroundStyle(accent).frame(width: 34, height: 34)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(nextMarker?.kind.title ?? (leg == .outbound ? "장소 도착" : "복귀 지점 도착"))
                        .font(.subheadline.bold())
                    if let marker = nextMarker {
                        Text("약 \(max(0, Int((marker.meters - progress * route.length).rounded())))m 후 · 경로 형상 기준")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else { Text("이번 구간 완료").font(.caption2).foregroundStyle(.secondary) }
                }
                Spacer()
                Text("\(Int(progress * 100))%").font(.title3.monospacedDigit().bold()).foregroundStyle(accent)
            }
            RouteOverview(path: route, markers: markers, progress: progress, accent: accent)
                .frame(height: 82)
                .accessibilityHidden(true)
            HStack {
                Label("출발", systemImage: "location.fill")
                Spacer()
                Text("방향 전환 \(markers.filter { [.left, .right, .turnaround].contains($0.kind) }.count)곳 표시")
                Spacer()
                Label("도착", systemImage: "flag.checkered")
            }.font(.caption2).foregroundStyle(.secondary)
        }.padding(12).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private var alternativePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("출발 전 플랜 B", systemImage: "arrow.triangle.branch").font(.headline)
            Text("출발점과 복귀점이 같은 기존 후보를 지연 가정으로 다시 계산했어요. 현재 걷는 위치에서의 길 찾기는 아니에요.")
                .font(.caption).foregroundStyle(.secondary)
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
            }
            Button(chooseAlternative == nil ? "리허설 닫기" : "시간 지도로 돌아가기") { dismiss() }
                .frame(minHeight: 44).buttonStyle(.bordered)
        }.padding(12).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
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

    private func stat(_ name: String, _ minutes: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text("\(minutes)분").font(.headline.monospacedDigit()).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RouteOverview: View {
    let path: RehearsalPath
    let markers: [RehearsalPath.Marker]
    let progress: Double
    let accent: Color

    var body: some View {
        Canvas { context, size in
            let points = path.displayPoints
            let minX = path.points.map(\.x).min() ?? 0, maxX = path.points.map(\.x).max() ?? 0
            let minZ = path.points.map(\.z).min() ?? 0, maxZ = path.points.map(\.z).max() ?? 0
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
            let currentDistance = path.length * progress
            let passed: [CGPoint]
            if path.points.count <= 320 {
                passed = path.points.indices.prefix { path.cumulative[$0] < currentDistance }.map { project(path.points[$0]) }
            } else {
                let count = max(1, Int(progress * 320))
                passed = (0...count).map { project(path.location(at: progress * Double($0) / Double(count))) }
            }
            if let first = passed.first {
                walked.move(to: first)
                for point in passed.dropFirst() { walked.addLine(to: point) }
                walked.addLine(to: project(path.location(at: progress)))
                context.stroke(walked, with: .color(accent), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            for marker in markers {
                let point = project(path.location(at: marker.fraction))
                dot(point, marker.kind == .start || marker.kind == .end ? 4 : 2.5,
                    marker.fraction <= progress ? accent : .white.opacity(0.72))
            }
            let current = project(path.location(at: progress))
            dot(current, 7, .white)
            dot(current, 4, accent)
        }.background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// A small, original three-dimensional route stage; not an imitation of a street or a map.
private struct RehearsalScene: UIViewRepresentable {
    let route: RehearsalRoute
    let leg: RehearsalLeg
    let progress: Double
    let cameraMode: RehearsalCamera

    func makeCoordinator() -> Stage { Stage(route: route) }
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 30
        view.allowsCameraControl = false
        return view
    }
    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.update(leg: leg, progress: progress, mode: cameraMode)
    }

    final class Stage {
        let scene = SCNScene()
        let camera = SCNNode()
        private let avatar = SCNNode()
        private let route: RehearsalRoute
        private let outward = SCNNode()
        private let returning = SCNNode()
        private var feet: [SCNNode] = []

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
            let ground = SCNFloor()
            ground.reflectivity = 0
            material(ground, UIColor(red: 0.10, green: 0.17, blue: 0.22, alpha: 1))
            scene.rootNode.addChildNode(SCNNode(geometry: ground))
            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 850
            scene.rootNode.addChildNode(ambient)
            let sun = SCNNode()
            sun.light = SCNLight()
            sun.light?.type = .directional
            sun.light?.intensity = 650
            sun.eulerAngles = SCNVector3(-0.8, 0.5, 0)
            scene.rootNode.addChildNode(sun)

            draw(route.outbound, markers: route.outwardMarkers, into: outward, tint: UIColor.systemTeal)
            draw(route.inbound, markers: route.returnMarkers, into: returning, tint: UIColor.systemOrange)
            scene.rootNode.addChildNode(outward)
            scene.rootNode.addChildNode(returning)
            let body = SCNCapsule(capRadius: 0.33, height: 1.05)
            material(body, .systemTeal)
            let torso = SCNNode(geometry: body); torso.position.y = 0.83
            avatar.addChildNode(torso)
            let head = SCNSphere(radius: 0.23)
            material(head, UIColor(red: 0.87, green: 0.93, blue: 0.95, alpha: 1))
            let face = SCNNode(geometry: head); face.position.y = 1.56
            avatar.addChildNode(face)
            let pack = SCNBox(width: 0.48, height: 0.55, length: 0.23, chamferRadius: 0.07)
            material(pack, .systemOrange)
            let back = SCNNode(geometry: pack); back.position = SCNVector3(0, 0.98, 0.36)
            avatar.addChildNode(back)
            for x: Float in [-0.22, 0.22] {
                let foot = SCNBox(width: 0.23, height: 0.25, length: 0.38, chamferRadius: 0.05)
                material(foot, .white)
                let node = SCNNode(geometry: foot); node.position = SCNVector3(x, 0.14, -0.06)
                avatar.addChildNode(node)
                feet.append(node)
            }
            scene.rootNode.addChildNode(avatar)
            update(leg: .outbound, progress: 0, mode: .follow)
        }

        private func material(_ geometry: SCNGeometry, _ color: UIColor) {
            let m = SCNMaterial()
            m.diffuse.contents = color
            m.roughness.contents = 0.8
            geometry.materials = [m]
        }

        private func draw(_ path: RehearsalPath, markers: [RehearsalPath.Marker], into group: SCNNode, tint: UIColor) {
            let points = path.displayPoints
            for (a, b) in zip(points, points.dropFirst()) {
                let distance = a.distance(to: b)
                guard distance > 0 else { continue }
                let trail = SCNBox(width: 2.4, height: 0.08, length: CGFloat(distance + 0.10), chamferRadius: 0.02)
                material(trail, tint.withAlphaComponent(0.38))
                let node = SCNNode(geometry: trail)
                node.position = SCNVector3(Float((a.x + b.x) / 2), 0.045, Float((a.z + b.z) / 2))
                node.eulerAngles.y = Float(atan2(b.x - a.x, b.z - a.z))
                group.addChildNode(node)
                let strip = SCNBox(width: 0.18, height: 0.035, length: CGFloat(distance + 0.10), chamferRadius: 0.01)
                material(strip, tint)
                let stripe = SCNNode(geometry: strip)
                stripe.position.y = 0.06
                node.addChildNode(stripe)
            }
            // Offset abstract path guide lights from the center; never pose them as actual street furniture.
            let count = min(75, max(1, Int(path.length / 9)))
            for i in 0...count {
                let f = Double(i) / Double(count)
                let p = path.location(at: f)
                let facing = path.facing(at: f)
                let dx = facing.to.x - facing.from.x, dz = facing.to.z - facing.from.z
                let length = max(0.0001, hypot(dx, dz))
                for side in [-1.0, 1.0] {
                    let shape = SCNCylinder(radius: 0.085, height: 0.65)
                    material(shape, tint)
                    let post = SCNNode(geometry: shape)
                    post.position = SCNVector3(Float(p.x - side * dz / length * 1.45), 0.325,
                                               Float(p.z + side * dx / length * 1.45))
                    group.addChildNode(post)
                }
            }
            for (index, marker) in markers.enumerated() {
                let p = path.location(at: marker.fraction)
                let facing = path.facing(at: marker.fraction)
                let gate = SCNNode()
                gate.position = SCNVector3(Float(p.x), 0, Float(p.z))
                gate.eulerAngles.y = Float(atan2(facing.to.x - facing.from.x, facing.to.z - facing.from.z))
                let edge = marker.kind == .start || marker.kind == .end
                let color = edge ? UIColor.white : tint
                for side: Float in [-1.65, 1.65] {
                    let post = SCNBox(width: 0.19, height: 2.8, length: 0.19, chamferRadius: 0.04)
                    material(post, color)
                    let node = SCNNode(geometry: post)
                    node.position = SCNVector3(side, 1.4, 0)
                    gate.addChildNode(node)
                }
                let bar = SCNBox(width: 3.45, height: 0.15, length: 0.22, chamferRadius: 0.04)
                material(bar, color)
                let header = SCNNode(geometry: bar); header.position.y = 2.8
                gate.addChildNode(header)
                let badge = SCNPlane(width: 0.75, height: 0.75)
                let image = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128)).image { ctx in
                    color.setFill()
                    ctx.cgContext.fillEllipse(in: CGRect(x: 4, y: 4, width: 120, height: 120))
                    let label = marker.kind == .start ? "S" : marker.kind == .end ? "F" : String(index)
                    let font = UIFont.monospacedDigitSystemFont(ofSize: 57, weight: .heavy)
                    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
                    let textSize = (label as NSString).size(withAttributes: attrs)
                    (label as NSString).draw(at: CGPoint(x: (128 - textSize.width) / 2,
                                                        y: (128 - textSize.height) / 2), withAttributes: attrs)
                }
                let m = SCNMaterial(); m.diffuse.contents = image; m.isDoubleSided = true
                m.lightingModel = .constant
                badge.materials = [m]
                let sign = SCNNode(geometry: badge); sign.position.y = 3.25
                sign.constraints = [SCNBillboardConstraint()]
                gate.addChildNode(sign)
                group.addChildNode(gate)
            }
        }

        func update(leg: RehearsalLeg, progress: Double, mode: RehearsalCamera) {
            let path = leg == .outbound ? route.outbound : route.inbound
            outward.isHidden = leg != .outbound
            returning.isHidden = leg != .inbound
            let p = path.location(at: progress)
            let facing = path.facing(at: progress)
            let dx = facing.to.x - facing.from.x, dz = facing.to.z - facing.from.z
            let length = max(0.0001, hypot(dx, dz))
            let x = dx / length, z = dz / length
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            avatar.position = SCNVector3(Float(p.x), 0, Float(p.z))
            avatar.eulerAngles.y = Float(atan2(-x, -z))
            avatar.isHidden = mode == .eyes
            let stride = sin(path.length * progress * 2 * .pi / 1.4)
            for (index, foot) in feet.enumerated() {
                let phase = index == 0 ? stride : -stride
                foot.position.z = Float(phase * 0.16 - 0.06)
                foot.position.y = Float(0.14 + max(0, phase) * 0.09)
            }
            if mode == .eyes {
                camera.position = SCNVector3(Float(p.x), 1.65, Float(p.z))
                camera.look(at: SCNVector3(Float(p.x + x * 9), 1.55, Float(p.z + z * 9)))
            } else {
                camera.position = SCNVector3(Float(p.x - x * 7), 4.2, Float(p.z - z * 7))
                camera.look(at: SCNVector3(Float(p.x + x * 9), 1.25, Float(p.z + z * 9)))
            }
            SCNTransaction.commit()
        }
    }
}
#endif
