import Foundation

/// 서버가 정한 최소 체류·도보·마감 기준을 유지한다. 스크롤이나 슬라이더 이동은 서버를 부르지 않는다.
struct TimeMapData: Decodable {
    struct Place: Decodable, Identifiable {
        let id: String
        let name: String
        let lat, lon: Double
        let walk, back, required, stayCap: Int
        let hoursKnown: Bool

        var longestWalk: Int { max(walk, back) }

        func stay(_ minutes: Int, buffer: Int) -> Int {
            max(0, min(stayCap, minutes - walk - back - buffer))
        }
    }
    let places: [Place]
    let buffer: Int
    let partial: Bool
    let extra: [Place]?
    let aiReady: Bool?

    func available(_ minutes: Int) -> [Place] {
        places.filter { $0.required <= minutes }
    }
}

/// 남은 시간과 실제로 머무를 시간을 별개로 둔다. 0은 업종별 최소 시간만 적용한다.
struct VisitWindow: Equatable {
    var minutes: Int
    var minimum = 0
    var walkLimit: Int?

    func accepts(_ p: TimeMapData.Place, buffer: Int) -> Bool {
        p.required <= minutes && p.longestWalk <= (walkLimit ?? Int.max)
            && p.stay(minutes, buffer: buffer) >= minimum
    }
}

enum StayBand: Int {
    case short, medium, long
    init(minutes: Int) {
        self = minutes >= 20 ? .long : minutes >= 15 ? .medium : .short
    }
}

struct TimeChoices {
    typealias Place = TimeMapData.Place
    struct Option: Identifiable {
        let label: String
        let window: VisitWindow
        let count: Int
        var id: String { label }
    }
    let eligible: [Place]
    let excluded: [Place]
    let alternatives: [Option]

    init(_ data: TimeMapData, _ window: VisitWindow) {
        let all = data.places + (data.extra ?? [])
        let inside = all.filter { $0.longestWalk <= (window.walkLimit ?? Int.max) }
        let matches = inside.filter { window.accepts($0, buffer: data.buffer) }
        eligible = matches
        excluded = inside.filter { !window.accepts($0, buffer: data.buffer) }

        // 한 번에 조건 하나만 바꾼다. 후보가 실제로 늘어나는 대안만 표시한다.
        var options: [Option] = []
        let viable = inside.filter { $0.required <= window.minutes }
        if window.minimum > 0 {
            let stays = viable.map { $0.stay(window.minutes, buffer: data.buffer) }
            if let best = stays.filter({ $0 < window.minimum }).max() {
                let target = best >= 10 ? (best / 5) * 5 : best
                var next = window
                next.minimum = target
                options.append(Option(label: "최소 체류 \(target)분", window: next,
                                      count: stays.filter { $0 >= target }.count))
            }
        }
        if let cap = window.walkLimit {
            let longer = all.filter { $0.longestWalk > cap && $0.required <= window.minutes
                && $0.stay(window.minutes, buffer: data.buffer) >= window.minimum }
            if let first = longer.map(\.longestWalk).min() {
                var next = window
                next.walkLimit = first
                options.append(Option(label: "편도 \(first)분 이내", window: next,
                                      count: matches.count + longer.filter { $0.longestWalk == first }.count))
            }
        }
        if matches.isEmpty {
            let required = inside.filter { $0.stayCap >= window.minimum }.map {
                max($0.required, $0.walk + $0.back + data.buffer + window.minimum)
            }
            if let first = required.min(), first > window.minutes, first <= 240 {
                var next = window
                next.minutes = first
                options.append(Option(label: "총 \(first)분 가정", window: next,
                                      count: required.filter { $0 == first }.count))
            }
        }
        alternatives = options
    }
}

struct MapAdvice: Decodable {
    let by: String
    let ids: [String]

    func matches(in places: [TimeMapData.Place]) -> [TimeMapData.Place] {
        let indexed = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { indexed[$0] }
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

private extension StayBand {
    var tint: Color {
        switch self {
        case .long: return .green
        case .medium: return .yellow
        case .short: return .orange
        }
    }

    var symbol: String {
        switch self {
        case .long: return "circle.fill"
        case .medium: return "diamond.fill"
        case .short: return "triangle.fill"
        }
    }
}

private struct StayPin: View {
    let place: TimeMapData.Place
    let stay: Int
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        let band = StayBand(minutes: stay)
        Button(action: choose) {
            if selected {
                Label("체류 \(stay)분", systemImage: band.symbol)
                    .font(.caption.bold()).monospacedDigit().foregroundStyle(.black)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(band.tint, in: Capsule())
                    .overlay(Capsule().strokeBorder(.black, style: outline))
                    .shadow(radius: 3)
            } else {
                Image(systemName: band.symbol).font(.system(size: 10)).foregroundStyle(band.tint)
                    .frame(width: 18, height: 18).background(Color.black.opacity(0.86), in: Circle())
                    .overlay(Circle().strokeBorder(band.tint, style: outline))
                    .frame(width: 30, height: 30).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(place.name), 체류 \(stay)분, \(place.hoursKnown ? "영업시간 자료 있음" : "영업시간 미확인")")
    }

    private var outline: StrokeStyle {
        StrokeStyle(lineWidth: 1.5, dash: place.hoursKnown ? [] : [3, 2])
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
    @State private var window: VisitWindow
    @State private var requested: VisitWindow?
    @State private var advice: MapAdvice?
    @State private var adviceFailed = false
    @State private var selectedID: String?
    @State private var camera: MapCameraPosition

    init(input: TimeMapInput, apply: @escaping (Int) -> Void) {
        self.input = input
        self.apply = apply
        _window = State(initialValue: VisitWindow(minutes: input.initial, walkLimit: input.fixedWalk))
        _camera = State(initialValue: .region(Self.region(input)))
    }

    private static func region(_ input: TimeMapInput) -> MKCoordinateRegion {
        let middle = CLLocationCoordinate2D(latitude: (input.start.latitude + input.home.latitude) / 2,
                                           longitude: (input.start.longitude + input.home.longitude) / 2)
        let span = Double(input.radius) * 2.5 + MKMapPoint(input.home).distance(to: MKMapPoint(input.start))
        return MKCoordinateRegion(center: middle, latitudinalMeters: span, longitudinalMeters: span)
    }

    private var limit: Int { window.minutes }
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
                let choices = TimeChoices(data, window)
                let places = choices.eligible
                let choice = places.first { $0.id == selectedID } ?? places.first
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        map(choices, choice: choice, buffer: data.buffer)
                            .frame(height: max(145, geo.size.height * 0.35))
                        ScrollView {
                            controls(data, choices: choices, choice: choice)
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
        .task(id: requested) {
            if let requested { await recommend(requested) }
        }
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

    private func change(_ next: VisitWindow) {
        guard next != window else { return }
        requested = nil
        advice = nil
        adviceFailed = false
        window = next
        if let data, let id = selectedID,
           let p = (data.places + (data.extra ?? [])).first(where: { $0.id == id }),
           !next.accepts(p, buffer: data.buffer) {
            selectedID = nil
            camera = .region(Self.region(input))
        }
    }

    private func select(_ place: TimeMapData.Place) {
        selectedID = place.id
        camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon),
                                            latitudinalMeters: 700, longitudinalMeters: 700))
    }

    private func recommend(_ target: VisitWindow) async {
        guard let data else { return }
        do {
            var request = input.request
            guard let bytes = request.httpBody,
                  var body = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  var before = body["before"] as? [String: Any] else { throw URLError(.badURL) }
            before["max_walk_minutes"] = target.walkLimit
            body["before"] = before
            body["fixed_minutes"] = target.minutes
            body["minimum_stay"] = target.minimum
            body["mode"] = data.aiReady == true ? "ai" : "fast"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.timeoutInterval = 60
            let (responseData, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let result = try JSONDecoder().decode(MapAdvice.self, from: responseData)
            guard !Task.isCancelled, target == window else { return }
            advice = result
            if let first = result.matches(in: TimeChoices(data, target).eligible).first { select(first) }
        } catch {
            if !Task.isCancelled && target == window { adviceFailed = true }
        }
    }

    private func map(_ choices: TimeChoices, choice: TimeMapData.Place?, buffer: Int) -> some View {
        let pins = choices.eligible.filter { $0.id != choice?.id }.prefix(99)
        let faded = choices.excluded.prefix(max(0, 99 - pins.count))
        return Map(position: $camera) {
            MapCircle(center: input.start, radius: Double(input.radius))
                .foregroundStyle(Color.teal.opacity(0.05)).stroke(Color.teal.opacity(0.45), lineWidth: 1)
            if input.separateStart {
                Marker("지금 위치", systemImage: "location.fill", coordinate: input.start).tint(.blue)
            }
            Marker("복귀", systemImage: "flag.checkered", coordinate: input.home).tint(.orange)
            ForEach(faded) { p in
                Annotation(p.name, coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)) {
                    Circle().fill(Color.gray.opacity(0.65)).frame(width: 6, height: 6)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }.annotationTitles(.hidden)
            }
            ForEach(pins) { p in
                Annotation(p.name, coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)) {
                    StayPin(place: p, stay: p.stay(limit, buffer: buffer), selected: false) { selectedID = p.id }
                }.annotationTitles(.hidden)
            }
            if let p = choice {
                Annotation(p.name, coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)) {
                    StayPin(place: p, stay: p.stay(limit, buffer: buffer), selected: true) { select(p) }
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

    private func controls(_ data: TimeMapData, choices: TimeChoices, choice: TimeMapData.Place?) -> some View {
        let places = choices.eligible
        return VStack(alignment: .leading, spacing: 13) {
            legend
            HStack(alignment: .firstTextBaseline) {
                Text("총 \(limit)분").font(.system(size: 26, weight: .bold, design: .rounded))
                Spacer()
                Text("방문 후보 \(places.count)곳").font(.headline).foregroundStyle(.mint)
            }
            .monospacedDigit().contentTransition(.numericText())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: places.count)
            timeControls
            minimumControls
            if let walk = window.walkLimit {
                HStack {
                    Text("편도 \(walk)분 이내")
                    if walk != input.fixedWalk {
                        Button("원래 한도로") {
                            var next = window
                            next.walkLimit = input.fixedWalk
                            change(next)
                        }.foregroundStyle(.mint)
                    }
                }.font(.caption)
            }
            if let p = choice, let index = places.firstIndex(where: { $0.id == p.id }) {
                detail(p, index: index, places: places, buffer: data.buffer)
            } else {
                Text("지금 조건으로는 들를 곳이 없어요").font(.headline)
                if choices.alternatives.isEmpty {
                    Text("체류 시간을 줄이거나 검색 반경과 목적을 바꿔 보세요.").font(.subheadline)
                }
            }
            alternatives(choices)
            if !places.isEmpty {
                recommendations(data, places: places)
            }
            if data.partial {
                Button("일부 자료만 도착했어요 · 다시 확인") { dataReload() }.font(.caption.bold())
            }
            Text("지도를 연 시점에 한 곳만 다녀오는 예상입니다. 직선거리로 도보 시간을 추정하고 여유 \(data.buffer)분을 남겨요. 영업 여부는 방문 전 확인하세요.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if places.count + choices.excluded.count > 100 {
                Text("지도에는 후보를 우선해 최대 100곳을 표시해요. 화살표로 모든 방문 후보를 볼 수 있어요.").font(.caption)
            }
            if window.minimum == 0 && window.walkLimit == input.fixedWalk {
                if limit != input.original && limit >= 10 {
                    Button {
                        dismiss()
                        apply(limit)
                    } label: {
                        Text("기존 추천 시간도 \(limit)분으로 변경")
                            .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.35)))
                    }
                    Text("결과 화면에서 코스와 반경이 달라질 수 있어요.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("최소 체류와 변경한 편도 한도는 시간 지도에서만 적용돼요. 닫으면 원래 추천이 유지돼요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Label("20분 이상", systemImage: StayBand.long.symbol).foregroundStyle(StayBand.long.tint)
                Label("15~19분", systemImage: StayBand.medium.symbol).foregroundStyle(StayBand.medium.tint)
                Label("15분 미만", systemImage: StayBand.short.symbol).foregroundStyle(StayBand.short.tint)
            }.font(.caption.bold()).minimumScaleFactor(0.8)
            Text("체류 가능 시간 · 회색은 시간 부족 · 점선은 영업시간 미확인")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var timeControls: some View {
        VStack(spacing: 5) {
            Slider(value: Binding(get: { Double(limit) }, set: { amount in
                var next = window
                next.minutes = Int(amount.rounded())
                change(next)
            }), in: 1...Double(maximum), step: 1)
            .accessibilityLabel("남은 시간").accessibilityValue("\(limit)분")
            HStack(spacing: 5) {
                ForEach([18, 20, 25, 30, 60, 90], id: \.self) { m in
                    chip("\(m)분", active: m == limit) {
                        var next = window
                        next.minutes = m
                        change(next)
                    }
                }
            }
        }
    }

    private var minimumControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("최소 체류").font(.subheadline.bold())
                Spacer()
                Stepper(value: Binding(get: { window.minimum }, set: { value in
                    var next = window
                    next.minimum = value
                    change(next)
                }), in: 0...maximum) {
                    Text(window.minimum == 0 ? "업종 기준" : "\(window.minimum)분")
                        .font(.caption.bold()).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }.accessibilityLabel("최소 체류 시간")
            }
            HStack(spacing: 5) {
                ForEach([0, 10, 15, 20, 30, 45], id: \.self) { m in
                    chip(m == 0 ? "기본" : "\(m)분", active: m == window.minimum) {
                        var next = window
                        next.minimum = m
                        change(next)
                    }
                }
            }
        }
    }

    private func chip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, minHeight: 36)
                .foregroundStyle(active ? Color.black : Color.white)
                .background(active ? Color.mint : Color.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder
    private func alternatives(_ choices: TimeChoices) -> some View {
        if !choices.alternatives.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("조건 하나만 바꾸면").font(.subheadline.bold())
                ForEach(choices.alternatives) { option in
                    Button {
                        change(option.window)
                        camera = .region(Self.region(input))
                    } label: {
                        HStack {
                            Text(option.label)
                            Spacer()
                            Text("\(choices.eligible.count)곳 → \(option.count)곳")
                                .bold().monospacedDigit().foregroundStyle(.mint)
                            Image(systemName: "chevron.right").font(.caption)
                        }.frame(minHeight: 43).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .font(.subheadline).padding(.horizontal, 13).padding(.vertical, 9)
            .background(Color.mint.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    @ViewBuilder
    private func recommendations(_ data: TimeMapData, places: [TimeMapData.Place]) -> some View {
        if let advice {
            let results = advice.matches(in: places)
            if results.isEmpty {
                Button("후보 정보가 바뀌었어요 · 다시 불러오기") { dataReload() }
            } else {
                Text(advice.by == "ai" ? "AI가 고른 곳" : "조건에 맞춰 고른 곳").font(.headline)
                ForEach(results) { p in
                    Button { select(p) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.name).font(.subheadline.bold())
                                Text("도보 \(p.walk)분 · \(p.hoursKnown ? "영업시간 자료 있음" : "영업시간 미확인")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("체류 \(p.stay(limit, buffer: data.buffer))분").font(.subheadline.bold()).foregroundStyle(.mint)
                            Image(systemName: "scope")
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        } else if adviceFailed {
            Text("다시 확인하지 못했어요. 지도에서 후보를 계속 살펴볼 수 있어요.").font(.caption)
            Button("지도 새로 고침") { dataReload() }
        } else if requested != nil {
            HStack {
                ProgressView()
                Text("이 조건으로 한 곳씩 확인하고 있어요").font(.subheadline)
                Spacer()
                Button("취소") { requested = nil }
            }
        } else {
            Button { requested = window } label: {
                Label(data.aiReady == true ? "이 조건으로 AI 추천받기" : "이 조건으로 추천받기",
                      systemImage: data.aiReady == true ? "sparkles" : "checkmark.circle")
                    .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(.black).background(Color.mint, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func dataReload() {
        requested = nil
        advice = nil
        adviceFailed = false
        selectedID = nil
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
                        select(other)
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
