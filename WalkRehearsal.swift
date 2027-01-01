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
        guard let end = cumulative.firstIndex(where: { $0 >= target }), end > 0 else { return points[0] }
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
    }
}

struct RehearsalSession: Identifiable {
    let id = UUID()
    let route: RehearsalRoute
    let pair: WalkPair
    let place: TimeMapData.Place
    let window: VisitWindow
    let buffer: Int
}

private enum RehearsalLeg: String, CaseIterable {
    case outbound = "가는 길"
    case inbound = "돌아오는 길"
}

private enum RehearsalIncident: String, CaseIterable {
    case none = "평소"
    case slow = "천천히 걷기"
    case detour = "길 찾기 +3분"
    case queue = "대기 +5분"

    var assumptions: DelayAssumptions {
        var value = DelayAssumptions()
        switch self {
        case .none: break
        case .slow: value.slow = true
        case .detour: value.detour = true
        case .queue: value.order = true
        }
        return value
    }
}

struct WalkRehearsalView: View {
    let session: RehearsalSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var leg = RehearsalLeg.outbound
    @State private var incident = RehearsalIncident.none
    @State private var progress = 0.0
    @State private var playing = false
    @State private var checkpointShown = false
    @State private var checkpointOpen = false

    private var accent: Color { Color(red: 0.42, green: 0.89, blue: 0.81) }
    private var assessment: VisitAssessment {
        VisitAssessment(place: session.place, window: session.window, buffer: session.buffer,
                        route: session.pair, delays: incident.assumptions)
    }
    private var route: RehearsalPath { leg == .outbound ? session.route.outbound : session.route.inbound }
    private var travelMinutes: Int { leg == .outbound ? assessment.out : assessment.back }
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
                        RehearsalScene(route: session.route, leg: leg, progress: progress)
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
                        Slider(value: $progress, in: 0...1, onEditingChanged: { if $0 { playing = false } })
                            .tint(accent)
                            .accessibilityLabel("경로 진행 위치")
                            .accessibilityValue("\(Int(progress * 100))퍼센트")
                        Button {
                            playing = false
                            progress = min(1, progress + 0.25)
                        } label: {
                            Image(systemName: "forward.end.fill").frame(width: 44, height: 44)
                        }.accessibilityLabel("다음 구간")
                    }
                    Text("\(leg.rawValue) 예상 \(travelMinutes)분 · 압축 재생 · 중간 상황 점검")
                        .font(.caption).foregroundStyle(.secondary)
                    if checkpointOpen {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("상황 점검 · 가상 상황", systemImage: "exclamationmark.bubble")
                                .font(.subheadline.bold()).foregroundStyle(.orange)
                            Text("길 찾기에 3분 더 걸린다면? 복귀 시간을 먼저 확인해 보세요.")
                                .font(.caption)
                            HStack {
                                Button("3분 지연 가정") {
                                    incident = .detour
                                    checkpointOpen = false
                                }.buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                                Button("가정 없이 계속") {
                                    checkpointOpen = false
                                    playing = !reduceMotion
                                }.buttonStyle(.bordered)
                            }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    }
                    Text("만약 늦어진다면?").font(.headline)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { incidentButtons }
                        VStack(spacing: 6) { incidentButtons }
                    }
                    HStack(spacing: 8) {
                        stat("가는 길", assessment.out, .cyan)
                        stat("가능 체류", assessment.usable, assessment.fits ? accent : .orange)
                        stat("복귀", assessment.back, .yellow)
                        stat("복귀 여유", session.buffer, .secondary)
                    }
                    budgetBar
                    Label(explanation, systemImage: assessment.fits ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.subheadline.bold()).foregroundStyle(assessment.fits ? accent : .orange)
                    if !assessment.fits {
                        Text("실제 출발 전 시간 지도에서 더 가까운 후보를 확인하세요. 리허설은 추천 조건을 바꾸지 않아요.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("시간 지도로 돌아가기") { dismiss() }
                            .frame(minHeight: 44).buttonStyle(.bordered)
                    }
                    Text("리허설 시작 시점 시간 예산 \(session.window.minutes)분 기준 · 건물·보행 장애물·혼잡도는 재현하지 않아요. 지연은 선택한 가정이며 실제 예측이 아닙니다.\(session.place.hoursKnown ? "" : " 영업시간 미확인 장소입니다.")")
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
                progress = min(1, progress + 1.0 / 240)
                if leg == .outbound && progress >= 0.5 && !checkpointShown {
                    checkpointShown = true
                    checkpointOpen = true
                    break
                }
            }
            playing = false
        }
        .onChange(of: reduceMotion) { _, value in if value { playing = false } }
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
            Button { incident = item } label: {
                Text(item.rawValue).font(.caption.bold())
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 4)
                    .background(item == incident ? accent.opacity(0.22) : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(item == incident ? accent : .white)
            }.buttonStyle(.plain).accessibilityAddTraits(item == incident ? .isSelected : [])
        }
    }

    private func stat(_ name: String, _ minutes: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text("\(minutes)분").font(.headline.monospacedDigit()).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small, original three-dimensional route stage; not an imitation of a street or a map.
private struct RehearsalScene: UIViewRepresentable {
    let route: RehearsalRoute
    let leg: RehearsalLeg
    let progress: Double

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
        context.coordinator.update(leg: leg, progress: progress)
    }

    final class Stage {
        let scene = SCNScene()
        let camera = SCNNode()
        private let avatar = SCNNode()
        private let route: RehearsalRoute
        private let outward = SCNNode()
        private let returning = SCNNode()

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

            draw(route.outbound, into: outward, tint: UIColor.systemTeal)
            draw(route.inbound, into: returning, tint: UIColor.systemOrange)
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
            }
            scene.rootNode.addChildNode(avatar)
            update(leg: .outbound, progress: 0)
        }

        private func material(_ geometry: SCNGeometry, _ color: UIColor) {
            let m = SCNMaterial()
            m.diffuse.contents = color
            m.roughness.contents = 0.8
            geometry.materials = [m]
        }

        private func draw(_ path: RehearsalPath, into group: SCNNode, tint: UIColor) {
            let points = path.displayPoints
            for (a, b) in zip(points, points.dropFirst()) {
                let distance = a.distance(to: b)
                guard distance > 0 else { continue }
                let strip = SCNBox(width: 1.25, height: 0.09, length: CGFloat(distance + 0.08), chamferRadius: 0.03)
                material(strip, tint)
                let node = SCNNode(geometry: strip)
                node.position = SCNVector3(Float((a.x + b.x) / 2), 0.055, Float((a.z + b.z) / 2))
                node.eulerAngles.y = Float(atan2(b.x - a.x, b.z - a.z))
                group.addChildNode(node)
            }
            // Abstract guide posts only, not actual physical objects or buildings.
            let count = min(100, max(2, Int(path.length / 12)))
            for i in 0...count {
                let f = Double(i) / Double(count)
                let p = path.location(at: f)
                let edge = i == 0 || i == count
                let shape = SCNCylinder(radius: edge ? 0.48 : 0.13, height: edge ? 3.4 : 1.0)
                material(shape, edge ? .white : tint)
                let post = SCNNode(geometry: shape)
                post.position = SCNVector3(Float(p.x), edge ? 1.7 : 0.5, Float(p.z))
                group.addChildNode(post)
            }
        }

        func update(leg: RehearsalLeg, progress: Double) {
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
            camera.position = SCNVector3(Float(p.x - x * 7), 4.2, Float(p.z - z * 7))
            camera.look(at: SCNVector3(Float(p.x + x * 9), 1.25, Float(p.z + z * 9)))
            SCNTransaction.commit()
        }
    }
}
#endif
