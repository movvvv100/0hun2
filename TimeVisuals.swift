import Foundation

/// 서버가 정한 최소 체류·도보·마감 기준을 유지한다. 스크롤이나 슬라이더 이동은 서버를 부르지 않는다.
struct TimeMapData: Decodable {
    struct Place: Decodable, Identifiable {
        let id: String
        let name: String
        let lat, lon: Double
        let walk, back, required, stayCap: Int
        let hoursKnown: Bool

        func stay(_ minutes: Int, buffer: Int) -> Int {
            max(0, min(stayCap, minutes - walk - back - buffer))
        }
    }
    let places: [Place]
    let buffer: Int
    let partial: Bool

    func available(_ minutes: Int) -> [Place] {
        places.filter { $0.required <= minutes }
    }
}

/// 한 곳과 여러 곳에 같은 눈금을 쓴다. 남는 시간을 체류 시간으로 부풀리지 않는다.
struct Journey {
    enum Part: Int { case walk, stay, back, reserve }
    struct Slice {
        let part: Part
        let minutes: Int
    }
    let slices: [Slice]
    let budget: Int
    var stay: Int { slices.filter { $0.part == .stay }.reduce(0) { $0 + $1.minutes } }
    var walk: Int { slices.filter { $0.part == .walk }.reduce(0) { $0 + $1.minutes } }
    var back: Int { slices.first { $0.part == .back }?.minutes ?? 0 }
    var reserve: Int { budget - stay - walk - back }
    var leave: Int { walk + stay }

    init?(legs: [(Int, Int)], back: Int, budget: Int, buffer: Int) {
        guard !legs.isEmpty, back >= 0, buffer >= 0, budget > 0 else { return nil }
        var parts: [Slice] = []
        var remaining = budget - back
        for (walk, stay) in legs {
            guard walk >= 0, stay >= 0 else { return nil }
            parts.append(Slice(part: .walk, minutes: walk))
            parts.append(Slice(part: .stay, minutes: stay))
            remaining -= walk + stay
        }
        guard remaining >= buffer else { return nil }
        parts.append(Slice(part: .back, minutes: back))
        parts.append(Slice(part: .reserve, minutes: remaining))
        self.slices = parts
        self.budget = budget
    }
}

#if canImport(SwiftUI) && canImport(MapKit) && os(iOS)
import SwiftUI
import MapKit

private extension Journey.Part {
    var color: Color {
        switch self {
        case .walk: return .cyan
        case .stay: return .mint
        case .back: return .indigo
        case .reserve: return .orange
        }
    }
}

struct JourneyBar: View {
    let journey: Journey
    let start: Date
    var multiple = false

    private func time(_ minutes: Int) -> String {
        start.addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("\(time(journey.leave)) \(multiple ? "마지막 장소에서 출발" : "나서기")")
                    Spacer()
                    Text("\(time(journey.leave + journey.back)) 복귀 예상").foregroundStyle(.secondary)
                }
                Text("\(time(journey.leave)) 나서기 · \(time(journey.leave + journey.back)) 복귀 예상")
            }
            .font(.footnote.weight(.semibold)).monospacedDigit()
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(journey.slices.indices, id: \.self) { i in
                        let part = journey.slices[i]
                        Rectangle().fill(part.part.color)
                            .frame(width: geo.size.width * CGFloat(part.minutes) / CGFloat(journey.budget))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 9).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    label(.walk, "이동", journey.walk)
                    label(.stay, "체류", journey.stay)
                    label(.back, "복귀", journey.back)
                    label(.reserve, "여유", journey.reserve)
                }
                Text("이동 \(journey.walk)분 · 체류 \(journey.stay)분 · 복귀 \(journey.back)분 · 여유 \(journey.reserve)분")
            }
            .font(.caption).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func label(_ part: Journey.Part, _ text: String, _ value: Int) -> some View {
        HStack(spacing: 4) {
            Circle().fill(part.color).frame(width: 7, height: 7)
            Text("\(text) \(value)분")
        }
    }
}

struct ReplanComparison: View {
    let before: AgentReply
    let after: AgentReply

    private func summary(_ reply: AgentReply, title: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.bold)).foregroundStyle(tint)
            Text(reply.intent.maxMinutes.map(VisitIntent.durationText) ?? "시간 무관")
                .font(.system(.headline, design: .rounded)).monospacedDigit()
            if let course = reply.course {
                Text("\(course.stops.count)곳 코스")
                Text(course.stops.map(\.name).joined(separator: " → ")).lineLimit(2)
            } else if let first = reply.picks.first {
                Text("한 곳 방문").foregroundStyle(.secondary)
                Text(first.name).lineLimit(2)
            } else {
                Text("후보 없음")
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            summary(before, title: "변경 전", tint: .gray)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).padding(.top, 24)
            summary(after, title: "지금", tint: .mint)
        }
    }
}

struct TimeMapInput: Identifiable {
    let id = UUID()
    let request: URLRequest
    let start, home: CLLocationCoordinate2D
    let originName, purpose: String
    let radius: Int
    let initial: Int
    let original: Int?
    let fixedWalk: Int?
    let separateStart: Bool
    let reference = Date()
}

struct TimeMapView: View {
    let input: TimeMapInput
    let apply: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var data: TimeMapData?
    @State private var failed = false
    @State private var retry = 0
    @State private var minutes: Double
    @State private var selectedID: String?
    @State private var camera: MapCameraPosition

    init(input: TimeMapInput, apply: @escaping (Int) -> Void) {
        self.input = input
        self.apply = apply
        _minutes = State(initialValue: Double(input.initial))
        _camera = State(initialValue: .region(Self.region(input)))
    }

    private static func region(_ input: TimeMapInput) -> MKCoordinateRegion {
        let middle = CLLocationCoordinate2D(latitude: (input.start.latitude + input.home.latitude) / 2,
                                           longitude: (input.start.longitude + input.home.longitude) / 2)
        let span = Double(input.radius) * 2.5 + MKMapPoint(input.home).distance(to: MKMapPoint(input.start))
        return MKCoordinateRegion(center: middle, latitudinalMeters: span, longitudinalMeters: span)
    }

    private var limit: Int { Int(minutes.rounded()) }
    private var maximum: Int { max(240, input.initial) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("시간 지도").font(.title3.bold())
                    Text("\(input.originName) 복귀 · \(input.purpose) · 반경 \(input.radius)m")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel("시간 지도 닫기")
            }.padding(.horizontal, 18).padding(.vertical, 5)
            if let data {
                let places = data.available(limit)
                let choice = places.first { $0.id == selectedID } ?? places.first
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        map(places, choice: choice, buffer: data.buffer)
                            .frame(height: max(145, geo.size.height * 0.39))
                        ScrollView {
                            controls(data, places: places, choice: choice)
                                .padding(.horizontal, 19).padding(.vertical, 14)
                        }
                    }
                }
            } else if failed {
                Spacer()
                ContentUnavailableView("시간 지도를 열지 못했어요", systemImage: "wifi.exclamationmark",
                                       description: Text("연결과 서버 버전을 확인해 주세요. 이전 추천은 그대로 있어요."))
                Button("다시 불러오기") { retry += 1 }.buttonStyle(.borderedProminent)
                Spacer()
            } else {
                Spacer()
                ProgressView("주변 장소와 돌아오는 길을 계산하고 있어요")
                Spacer()
            }
        }
        .foregroundStyle(.white).tint(.mint)
        .background(Color(red: 0.045, green: 0.075, blue: 0.105).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: retry) { await load() }
    }

    private func load() async {
        failed = false
        do {
            let (bytes, response) = try await URLSession.shared.data(for: input.request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let next = try decoder.decode(TimeMapData.self, from: bytes)
            guard !Task.isCancelled else { return }
            data = next
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func map(_ places: [TimeMapData.Place], choice: TimeMapData.Place?, buffer: Int) -> some View {
        Map(position: $camera) {
            MapCircle(center: input.start, radius: Double(input.radius))
                .foregroundStyle(Color.teal.opacity(0.05)).stroke(Color.teal.opacity(0.45), lineWidth: 1)
            if input.separateStart {
                Marker("지금 위치", systemImage: "location.fill", coordinate: input.start).tint(.blue)
            }
            Marker("복귀", systemImage: "flag.checkered", coordinate: input.home).tint(.orange)
            ForEach(Array(places.prefix(100))) { p in
                if p.id != choice?.id {
                    Annotation(p.name, coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)) {
                        Button { selectedID = p.id } label: {
                            Circle().fill(Color.mint)
                                .frame(width: 9, height: 9).overlay(Circle().stroke(.black, lineWidth: 1))
                                .frame(width: 25, height: 25).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(p.name) 체류 \(p.stay(limit, buffer: buffer))분")
                    }.annotationTitles(.hidden)
                }
            }
            if let p = choice {
                Annotation(p.name, coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), anchor: .bottom) {
                    VStack(spacing: 1) {
                        Text("체류 \(p.stay(limit, buffer: buffer))분")
                            .font(.caption.bold()).monospacedDigit().foregroundStyle(.black)
                            .padding(.horizontal, 9).padding(.vertical, 6).background(Color.mint, in: Capsule())
                        Image(systemName: "arrowtriangle.down.fill").font(.caption2).foregroundStyle(.mint)
                    }
                }.annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .overlay(alignment: .bottomTrailing) {
            Button { camera = .region(Self.region(input)) } label: {
                Image(systemName: "scope").frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
            }
            .padding(10).accessibilityLabel("지도 범위 초기화")
        }
    }

    private func controls(_ data: TimeMapData, places: [TimeMapData.Place], choice: TimeMapData.Place?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(limit)분").font(.system(size: 30, weight: .bold, design: .rounded))
                Spacer()
                Text("한 곳 방문 후보 \(places.count)곳").font(.subheadline.bold()).foregroundStyle(.mint)
            }
            .monospacedDigit().contentTransition(.numericText())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: places.count)
            Slider(value: $minutes, in: 1...Double(maximum), step: 1)
                .accessibilityLabel("남은 시간").accessibilityValue("\(limit)분")
            HStack(spacing: 5) {
                ForEach([18, 20, 25, 30, 60, 90], id: \.self) { m in
                    Button {
                        minutes = Double(m)
                    } label: {
                        Text("\(m)분").font(.caption.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(m == limit ? Color.black : Color.white)
                            .background(m == limit ? Color.mint : Color.white.opacity(0.1), in: Capsule())
                    }
                }
            }.buttonStyle(.plain)
            if let p = choice, let index = places.firstIndex(where: { $0.id == p.id }) {
                detail(p, index: index, places: places, buffer: data.buffer)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("지금 조건으로는 들를 곳이 없어요").font(.headline)
                    if let next = data.places.map(\.required).min(), next <= maximum {
                        Button("\(next)분일 때 후보 보기") { minutes = Double(next) }.foregroundStyle(.mint)
                    } else {
                        Text("검색 반경이나 목적을 바꿔 보세요.").font(.subheadline)
                    }
                }.padding(.vertical, 8)
            }
            if let walk = input.fixedWalk {
                Text("편도 \(walk)분 이내로 제한했어요.").font(.caption)
            }
            if data.partial {
                Button("일부 자료만 도착했어요 · 다시 확인") { dataReload() }.font(.caption.bold())
            }
            Text("지도를 연 시점에 한 곳만 다녀오는 예상입니다. 직선거리로 걷는 시간을 추정하고 여유 \(data.buffer)분을 남겨요. 영업 여부는 방문 전 확인하세요.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if places.count > 100 {
                Text("지도에는 100곳까지 표시해요. 화살표로 전체 후보를 볼 수 있어요.").font(.caption)
            }
            Button {
                dismiss()
                apply(limit)
            } label: {
                Text("\(limit)분으로 다시 추천받기")
                    .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(.black).background(Color.mint, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(limit == input.original || limit < 10)
            .opacity(limit == input.original || limit < 10 ? 0.42 : 1)
            Text("다시 추천받으면 기존 시간 조건이 바뀌고, 코스와 반경도 달라질 수 있어요.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func dataReload() {
        data = nil
        retry += 1
    }

    private func detail(_ p: TimeMapData.Place, index: Int, places: [TimeMapData.Place], buffer: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.name).font(.headline).lineLimit(2)
                    Text("도보 약 \(p.walk)분 · \(p.hoursKnown ? "영업시간 자료 있음" : "영업시간 미확인")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                ForEach([-1, 1], id: \.self) { offset in
                    Button {
                        let other = places[(index + offset + places.count) % places.count]
                        selectedID = other.id
                        camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: other.lat, longitude: other.lon),
                                                            latitudinalMeters: 700, longitudinalMeters: 700))
                    } label: {
                        Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                            .frame(width: 34, height: 40).background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .accessibilityLabel(offset < 0 ? "이전 후보" : "다음 후보")
                    .disabled(places.count < 2)
                }
            }
            if let j = Journey(legs: [(p.walk, p.stay(limit, buffer: buffer))], back: p.back, budget: limit, buffer: buffer) {
                JourneyBar(journey: j, start: input.reference)
            }
        }
        .padding(13).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
    }
}
#endif
