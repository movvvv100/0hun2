import Foundation

/// 서버가 정한 최소 체류·도보·마감 기준을 유지한다. 스크롤이나 슬라이더 이동은 서버를 부르지 않는다.
struct TimeMapData: Decodable {
    struct Place: Decodable, Identifiable {
        let id: String
        let name: String
        let lat, lon: Double
        let walk, back, required, stayCap: Int
        let hoursKnown: Bool
        var closesIn: Int? = nil
        var address: String? = nil
        var hoursSource: String? = nil
        var hoursChecked: String? = nil
        var orderClosesIn: Int? = nil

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
    // 이전 서버 응답에도 호환된다. 없으면 지도에서 넘겨받은 후보부터만 집계한다.
    var selectionCounts: SelectionCounts? = nil

    struct SelectionCounts: Decodable {
        let collected, scope, query, walkSearch: Int
    }

    func available(_ minutes: Int) -> [Place] {
        places.filter { $0.required <= minutes }
    }
}

/// 남은 시간과 실제로 머무를 시간을 별개로 둔다. 0은 업종별 최소 시간만 적용한다.
struct VisitWindow: Equatable {
    var minutes: Int
    var minimum = 0
    var walkLimit: Int?
    var roundWalk: Int?

    func accepts(_ p: TimeMapData.Place, buffer: Int) -> Bool {
        p.required <= minutes && p.walk + p.back <= (roundWalk ?? Int.max) && p.longestWalk <= (walkLimit ?? Int.max)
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
    let longestStay: Int?
    let excluded: [Place]
    let alternatives: [Option]

    init(_ data: TimeMapData, _ window: VisitWindow) {
        let all = (data.places + (data.extra ?? [])).filter { $0.walk + $0.back <= (window.roundWalk ?? Int.max) }
        let inside = all.filter { $0.longestWalk <= (window.walkLimit ?? Int.max) }
        let matches = inside.filter { window.accepts($0, buffer: data.buffer) }
        eligible = matches
        // 지도에 표시되는 핀이나 카드 한 곳이 아닌 현재 유효한 후보 전체의 최댓값이다.
        longestStay = matches.lazy.map { $0.stay(window.minutes, buffer: data.buffer) }.max()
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

/// 시간 지도와 동일한 자료·조건으로만 설명한다. 영업시간 미확인은 별도 속성이며 탈락 사유가 아니다.
struct DecisionAnalysis {
    typealias Place = TimeMapData.Place
    struct Stage: Identifiable {
        let id, title, explanation: String
        let count: Int
    }
    struct Bin: Identifiable {
        let id, title: String
        var passed = 0
        var excluded = 0
        var total: Int { passed + excluded }
    }

    let stages: [Stage]
    let bins: [Bin]
    let walking: [Place]
    let eligible: [Place]
    let officialHours, otherHours, unknownHours: Int

    init(data: TimeMapData, window: VisitWindow) {
        let base = data.places + (data.extra ?? [])
        walking = base.filter { $0.longestWalk <= (window.walkLimit ?? Int.max)
            && $0.walk + $0.back <= (window.roundWalk ?? Int.max) }
        let industry = walking.filter { $0.required <= window.minutes }
        eligible = walking.filter { window.accepts($0, buffer: data.buffer) }
        var steps: [Stage] = []
        // 전체 서버 단계 집계가 없거나 일관되지 않는 경우에는 추정하지 않는다.
        if let a = data.selectionCounts,
           a.collected >= a.scope, a.scope >= a.query, a.query >= a.walkSearch,
           a.walkSearch >= base.count {
            steps += [
                Stage(id: "collected", title: "수집한 장소", explanation: "이번 응답에 사용한 장소와 기간이 맞는 팝업을 ID 기준으로 집계했어요. 지역 내 모든 상점을 뜻하지 않아요.", count: a.collected),
                Stage(id: "scope", title: "반경·업종 1차", explanation: "검색 반경과 미리 분류한 업종 조건을 통과한 자료예요.", count: a.scope),
                Stage(id: "query", title: "검색 조건", explanation: "제외한 장소, 키워드, 카페 제외, 피하는 음식 등의 조건을 적용했어요.", count: a.query),
                Stage(id: "walkSearch", title: "도보 탐색 범위", explanation: "왕복 한도와 대안 탐색용 편도 한도까지 적용했어요. 현재 선택한 도보 한도와는 달라요.", count: a.walkSearch)
            ]
        }
        steps += [
            Stage(id: "base", title: "지도 기초 후보", explanation: "도착 시각의 시간표·주문 마감, 목적 적합성, 방문 가능성, 업종 기준 등을 확인했어요. 영업시간을 모르는 후보도 포함해요.", count: base.count),
            Stage(id: "walking", title: "현재 도보 한도", explanation: "지금 선택한 편도·왕복 도보 한도 안의 후보예요.", count: walking.count),
            Stage(id: "industry", title: "시간 예산 충족", explanation: "왕복 이동, 기본 복귀 여유, 업종별 최소 체류를 충족했어요.", count: industry.count),
            Stage(id: "eligible", title: "최소 체류 충족", explanation: "선택한 최소 체류시간까지 충족했어요. 실제 추천에 선택되지 않아도 방문 후보로 남아요.", count: eligible.count)
        ]
        stages = steps
        var groups = ["0–4", "5–9", "10–14", "15–19", "20–29", "30–59", "60+"].enumerated().map {
            Bin(id: String($0.offset), title: $0.element)
        }
        for p in walking {
            let stay = p.stay(window.minutes, buffer: data.buffer)
            let i = stay < 5 ? 0 : stay < 10 ? 1 : stay < 15 ? 2 : stay < 20 ? 3 : stay < 30 ? 4 : stay < 60 ? 5 : 6
            if window.accepts(p, buffer: data.buffer) { groups[i].passed += 1 }
            else { groups[i].excluded += 1 }
        }
        bins = groups
        officialHours = eligible.filter { $0.hoursKnown && $0.hoursSource != nil && $0.hoursChecked != nil }.count
        otherHours = eligible.filter(\.hoursKnown).count - officialHours
        unknownHours = eligible.count - officialHours - otherHours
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

/// 초 단위 표시는 마감에서 직접 뺀다. 서버에 보낼 분 단위 값은 앱의 기존 올림 기준을 따른다.
struct ReturnClock {
    let deadline: Date

    func seconds(at now: Date) -> Int {
        max(0, Int(ceil(deadline.timeIntervalSince(now))))
    }

    func minutes(at now: Date) -> Int { (seconds(at: now) + 59) / 60 }

    func label(at now: Date) -> String {
        let value = seconds(at: now)
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

/// 출발을 미룬 시간만큼 총 예산이 줄어든다. 도중에 다시 검색해도 최초 복귀 시각은 유지한다.
struct DepartureScenario: Identifiable {
    let id = UUID()
    let window: VisitWindow
    let preferred: TimeMapData.Place?
    let deadline: Date

    func remaining(at now: Date) -> Int {
        min(window.minutes, ReturnClock(deadline: deadline).minutes(at: now))
    }

    func payload(_ source: Data, minutes: Int, excluded: [String], here: TimeMapData.Place?,
                 selected: String?, backup: Bool) throws -> Data {
        guard minutes > 0, var body = try JSONSerialization.jsonObject(with: source) as? [String: Any],
              var before = body["before"] as? [String: Any] else { throw URLError(.badURL) }
        var omitted = before["exclude_place_ids"] as? [String] ?? []
        for id in excluded where !omitted.contains(id) { omitted.append(id) }
        guard omitted.count <= 100 else { throw URLError(.dataLengthExceedsMaximum) }
        before["exclude_place_ids"] = omitted
        before["max_walk_minutes"] = window.walkLimit
        body["before"] = before
        body["fixed_minutes"] = minutes
        body["minimum_stay"] = window.minimum
        body["mode"] = backup ? "ai" : "fast"
        body["simulation"] = !backup
        body["target"] = selected
        // 처음 잡은 lat/lon은 복귀 지점이다. 도착을 직접 알린 경우에만 출발점을 바꾼다.
        if let here { body["here"] = ["lat": here.lat, "lon": here.lon, "name": here.name] }
        return try JSONSerialization.data(withJSONObject: body)
    }
}

struct DepartureForecast: Decodable {
    struct Frame: Decodable, Identifiable {
        let delay, count: Int
        let places: [TimeMapData.Place]
        var hoursKnownCount: Int? = nil
        var id: Int { delay }

        func fraction(of peak: Int) -> Double {
            guard peak > 0 else { return 0 }
            return min(1, max(0, Double(count) / Double(peak)))
        }

        func first(_ target: String?) -> TimeMapData.Place? {
            places.first { $0.id == target } ?? places.first
        }

        func backup(for primary: String, advice: MapAdvice?) -> TimeMapData.Place? {
            let others = places.filter { $0.id != primary }
            return advice?.matches(in: others).first ?? others.first
        }
    }

    let frames: [Frame]
    let minutes, buffer: Int
    let aiReady, partial: Bool

    /// 서버가 이미 계산한 미래 시점을 현재로 옮긴다. 유효한 자료가 없으면 새로 요청한다.
    func advanced(to remaining: Int) -> DepartureForecast? {
        guard remaining > 0, remaining < minutes else { return nil }
        let elapsed = minutes - remaining
        let moved = frames.dropFirst(elapsed).map {
            Frame(delay: $0.delay - elapsed, count: $0.count, places: $0.places)
        }
        guard moved.count >= 2 else { return nil }
        return DepartureForecast(frames: moved, minutes: remaining, buffer: buffer, aiReady: aiReady, partial: partial)
    }

    var warning: String? {
        guard let initial = frames.first?.count else { return nil }
        if initial == 0 {
            if let opening = frames.first(where: { $0.count > 0 }) {
                return "\(opening.delay)분 뒤 출발하면 \(opening.count)곳이 가능해요."
            }
            return "이 시간대에 조건을 충족하는 곳이 없어요."
        }
        if let drop = frames.first(where: { $0.count * 2 <= initial }) {
            return "\(drop.delay)분 뒤 출발하면 \(initial)곳에서 \(drop.count)곳으로 줄어요."
        }
        return nil
    }
}

struct WalkPair: Equatable {
    let out, back: Int
}

/// 속도가 20% 감소하면 소요 시간은 1/0.8배다. 각 방향을 따로 올림한다.
struct DelayAssumptions: Equatable {
    var slow = false
    var order = false
    var rain = false
    var detour = false

    func walking(_ minutes: Int) -> Int { slow ? (minutes * 5 + 3) / 4 : minutes }
    var beforeArrival: Int { (rain ? 3 : 0) + (detour ? 3 : 0) }
    var waiting: Int { order ? 5 : 0 }
    var active: Bool { slow || order || rain || detour }
}

/// 값이 음수이면 그만큼 시간이 모자란다. 마감·왕복·최소 체류·편도 한도를 동시에 지킨다.
struct VisitAssessment {
    let out, back, waiting, needed, usable, margin: Int
    let limitedByClosing: Bool
    let exceedsWalk: Bool
    let exceedsRoundWalk: Bool
    let missesOrder: Bool
    var fits: Bool { !exceedsWalk && !exceedsRoundWalk && !missesOrder && margin >= 0 }

    init(place: TimeMapData.Place, window: VisitWindow, buffer: Int,
         route: WalkPair?, delays: DelayAssumptions) {
        let outbound = delays.walking(route?.out ?? place.walk) + delays.beforeArrival
        let inbound = delays.walking(route?.back ?? place.back)
        out = outbound
        back = inbound
        waiting = delays.waiting
        missesOrder = place.orderClosesIn.map { outbound + delays.waiting >= $0 } ?? false
        let minimum = max(window.minimum, place.required - place.walk - place.back - buffer)
        needed = minimum
        let leave = window.minutes - buffer - inbound
        let close = place.closesIn ?? Int.max
        let available = min(leave, close) - outbound - delays.waiting
        usable = max(0, available)
        margin = available - minimum
        limitedByClosing = close < leave
        exceedsRoundWalk = outbound + inbound > (window.roundWalk ?? Int.max)
        exceedsWalk = max(outbound, inbound) > (window.walkLimit ?? Int.max)
    }
}

/// Pre-departure alternatives only: candidates and route times from the existing time map.
struct RehearsalAlternative: Identifiable {
    let place: TimeMapData.Place
    let assessment: VisitAssessment
    let confirmed: Bool
    var id: String { place.id }

    static func options(current: String, candidates: [TimeMapData.Place], window: VisitWindow,
                        buffer: Int, routes: [String: WalkPair], delays: DelayAssumptions,
                        limit: Int = 3) -> [Self] {
        var seen: Set<String> = [current]
        var result: [Self] = []
        for place in candidates {
            guard seen.insert(place.id).inserted, window.accepts(place, buffer: buffer) else { continue }
            let route = routes[place.id]
            let check = VisitAssessment(place: place, window: window, buffer: buffer,
                                        route: route, delays: delays)
            guard check.fits else { continue }
            result.append(Self(place: place, assessment: check, confirmed: route != nil))
        }
        result.sort { a, b in
            if a.confirmed != b.confirmed { return a.confirmed }
            if a.place.hoursKnown != b.place.hoursKnown { return a.place.hoursKnown }
            if a.assessment.margin != b.assessment.margin { return a.assessment.margin > b.assessment.margin }
            let aWalk = a.assessment.out + a.assessment.back
            let bWalk = b.assessment.out + b.assessment.back
            if aWalk != bWalk { return aWalk < bWalk }
            return a.id < b.id
        }
        return Array(result.prefix(max(0, limit)))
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

private enum TimeTheme {
    static let background = Color(red: 0.039, green: 0.070, blue: 0.100)
    static let panel = Color(red: 0.084, green: 0.125, blue: 0.158)
    static let accent = Color(red: 0.36, green: 0.91, blue: 0.78)
    static let muted = Color(red: 0.69, green: 0.77, blue: 0.81)
    static let amber = Color(red: 1, green: 0.75, blue: 0.42)
    static let line = Color.white.opacity(0.105)
}

private extension View {
    func timePanel() -> some View {
        padding(15)
            .background(TimeTheme.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(TimeTheme.line, lineWidth: 1).allowsHitTesting(false))
    }

    func timeIcon() -> some View {
        font(.system(size: 14, weight: .semibold))
            .frame(width: 34, height: 34).background(Color.white.opacity(0.09), in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

/// 가로 화면에서는 지도를 옆에, 큰 글씨에서는 내용과 함께 스크롤할 수 있게 둔다.
private struct MapAndDetails<MapContent: View, Details: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let map: MapContent
    let details: Details

    init(@ViewBuilder map: () -> MapContent, @ViewBuilder details: () -> Details) {
        self.map = map()
        self.details = details()
    }

    var body: some View {
        GeometryReader { space in
            if space.size.width > space.size.height && space.size.width >= 600 {
                HStack(spacing: 0) {
                    map.frame(width: space.size.width * 0.43)
                    ScrollView { details }
                }
            } else if typeSize.isAccessibilitySize || space.size.height < 390 {
                ScrollView {
                    VStack(spacing: 0) {
                        map.frame(height: 190)
                        details
                    }
                }
            } else {
                VStack(spacing: 0) {
                    map.frame(height: min(360, max(148, space.size.height * 0.355)))
                    ScrollView { details }
                }
            }
        }
    }
}

private extension Journey.Part {
    var color: Color {
        switch self {
        case .walk: return .cyan
        case .stay: return TimeTheme.accent
        case .back: return Color(red: 0.68, green: 0.62, blue: 1)
        case .reserve: return TimeTheme.amber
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
    @Environment(\.dynamicTypeSize) private var typeSize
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
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                summary(before, title: "변경 전", tint: TimeTheme.muted)
                Divider()
                summary(after, title: "지금", tint: TimeTheme.accent)
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                summary(before, title: "변경 전", tint: TimeTheme.muted)
                Image(systemName: "arrow.right").foregroundStyle(.secondary).padding(.top, 24).accessibilityHidden(true)
                summary(after, title: "지금", tint: TimeTheme.accent)
            }
        }
    }
}

private extension StayBand {
    var tint: Color {
        switch self {
        case .long: return TimeTheme.accent
        case .medium: return .yellow
        case .short: return TimeTheme.amber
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
                    .padding(.horizontal, 11).padding(.vertical, 7)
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
    let initialStay: Int
    let roundWalk: Int?
    let separateStart: Bool
    let reference = Date()
}

/// 한 방향만 성공했을 때는 기존 추정치와 섞지 않는다.
private enum WalkingRoute {
    private static func walk(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async throws -> MKRoute {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        request.transportType = .walking
        let response = try await MKDirections(request: request).calculate()
        guard let route = response.routes.first, route.expectedTravelTime.isFinite, route.expectedTravelTime > 0 else {
            throw URLError(.badServerResponse)
        }
        return route
    }

    static func pair(_ place: TimeMapData.Place, from start: CLLocationCoordinate2D,
                     to home: CLLocationCoordinate2D) async throws -> (WalkPair, RehearsalRoute?) {
        let destination = CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon)
        let out = try await walk(from: start, to: destination)
        try Task.checkCancellation()
        let back = try await walk(from: destination, to: home)
        try Task.checkCancellation()
        return (WalkPair(out: max(1, Int(ceil(out.expectedTravelTime / 60))),
                         back: max(1, Int(ceil(back.expectedTravelTime / 60)))),
                RehearsalRoute(outbound: out.polyline, inbound: back.polyline))
    }
}

struct TimeMapView: View {
    let input: TimeMapInput
    @ObservedObject var memory: VisitMemoryStore
    let apply: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var data: TimeMapData?
    @State private var failed = false
    @State private var retry = 0
    @State private var window: VisitWindow
    @State private var scenario: DepartureScenario?
    @State private var deadline: Date
    @State private var adjusted = false
    @State private var editingTime = false
    @State private var showingDecision = false
    @State private var showingMemoryMatches = false
    @State private var showingLegend = false
    @State private var requested: VisitWindow?
    @State private var advice: MapAdvice?
    @State private var routes: [String: WalkPair] = [:]
    @State private var rehearsalRoutes: [String: RehearsalRoute] = [:]
    @State private var routeFailures: Set<String> = []
    @State private var checkingList = false
    @State private var adviceFailed = false
    @State private var selectedID: String?
    @State private var rehearsalHandoff: (id: String, delays: DelayAssumptions)?
    @State private var rehearsalNotice: String?
    @State private var camera: MapCameraPosition

    init(input: TimeMapInput, memory: VisitMemoryStore, openMemory: Bool = false, apply: @escaping (Int) -> Void) {
        self.input = input
        self.memory = memory
        _showingMemoryMatches = State(initialValue: openMemory)
        self.apply = apply
        _window = State(initialValue: VisitWindow(minutes: input.initial, minimum: input.initialStay, walkLimit: input.fixedWalk, roundWalk: input.roundWalk))
        _deadline = State(initialValue: input.reference.addingTimeInterval(Double(input.initial) * 60))
        _camera = State(initialValue: .region(Self.region(input)))
    }

    private static func region(_ input: TimeMapInput) -> MKCoordinateRegion {
        let middle = CLLocationCoordinate2D(latitude: (input.start.latitude + input.home.latitude) / 2,
                                           longitude: (input.start.longitude + input.home.longitude) / 2)
        let span = Double(input.radius) * 2.5 + MKMapPoint(input.home).distance(to: MKMapPoint(input.start))
        return MKCoordinateRegion(center: middle, latitudinalMeters: span, longitudinalMeters: span)
    }

    private var limit: Int { window.minutes }
    private var maximum: Int { max(240, input.initial, input.initialStay) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("시간 지도").font(.system(.title3, design: .rounded).bold())
                    Text("\(input.originName) · \(deadline.formatted(date: .omitted, time: .shortened)) 복귀 · \(input.purpose) \(input.radius)m")
                        .font(.caption).foregroundStyle(TimeTheme.muted).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button { showingLegend.toggle() } label: {
                    Image(systemName: "info.circle").timeIcon()
                }
                .accessibilityLabel("지도 기호와 계산 기준")
                .popover(isPresented: $showingLegend) {
                    legend.padding(20).presentationCompactAdaptation(.popover)
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark").timeIcon()
                }.accessibilityLabel("시간 지도 닫기")
            }.buttonStyle(.plain).padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 6)
            if let data {
                let choices = TimeChoices(data, window)
                let places = choices.eligible
                let choice = places.first { $0.id == selectedID } ?? places.first
                LiveCountdown(deadline: deadline, assumed: adjusted || input.original == nil,
                              tick: synchronize, count: places.count, longestStay: choices.longestStay)
                ScrollViewReader { scroll in
                    MapAndDetails {
                        map(choices, choice: choice, buffer: data.buffer)
                    } details: {
                        controls(data, choices: choices, choice: choice)
                            .padding(.horizontal, 16).padding(.vertical, 14)
                    }
                    .onChange(of: showingDecision) { _, open in
                        if open {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                scroll.scrollTo("decisionEntry", anchor: .top)
                            }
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
        .foregroundStyle(.white).tint(TimeTheme.accent)
        .background(TimeTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $scenario, onDismiss: {
            synchronize(ReturnClock(deadline: deadline).minutes(at: Date()))
        }) { plan in
            DepartureSimulator(input: input, plan: plan)
        }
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

    private func synchronize(_ left: Int) {
        guard scenario == nil, left < limit else { return }
        var next = window
        next.minutes = left
        change(next, elapsed: true)
        if left > 0 { retry += 1 }
    }

    private func change(_ next: VisitWindow, elapsed: Bool = false) {
        guard next != window else { return }
        if next.minutes != limit && !elapsed {
            adjusted = true
            deadline = Date().addingTimeInterval(Double(next.minutes) * 60)
        }
        checkingList = false
        requested = nil
        advice = nil
        adviceFailed = false
        window = next
        if let data, let id = selectedID,
           let p = (data.places + (data.extra ?? [])).first(where: { $0.id == id }),
           !next.accepts(p, buffer: data.buffer) {
            selectedID = nil
            rehearsalHandoff = nil
            rehearsalNotice = nil
            camera = .region(Self.region(input))
        }
    }

    private func select(_ place: TimeMapData.Place) {
        if selectedID != place.id {
            rehearsalHandoff = nil
            rehearsalNotice = nil
        }
        selectedID = place.id
        camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon),
                                            latitudinalMeters: 700, longitudinalMeters: 700))
    }

    /// Revalidate against current map data, not the rehearsal's earlier snapshot.
    private func chooseRehearsalAlternative(_ id: String, delays: DelayAssumptions) {
        let live = min(window.minutes, ReturnClock(deadline: deadline).minutes(at: Date()))
        guard live > 0, live == window.minutes else {
            synchronize(live)
            rehearsalNotice = "복귀까지 남은 시간이 달라졌어요. 갱신되는 시간 지도에서 후보를 다시 확인하세요."
            return
        }
        guard let data,
              let target = TimeChoices(data, window).eligible.first(where: { $0.id == id }),
              VisitAssessment(place: target, window: window, buffer: data.buffer,
                              route: routes[id], delays: delays).fits else {
            rehearsalNotice = "시간 또는 후보 자료가 달라져 플랜 B를 적용하지 못했어요. 현재 조건을 다시 확인하세요."
            return
        }
        select(target)
        rehearsalHandoff = (id, delays)
        rehearsalNotice = "플랜 B를 선택했어요. 지연 가정은 이 장소의 상세 카드에만 적용됩니다."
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
            actions(choice: choice)
            if editingTime {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("남은 시간").font(.subheadline.bold())
                        Spacer()
                        Text("\(limit)분").bold().monospacedDigit().foregroundStyle(TimeTheme.accent)
                    }
                    timeControls
                    Divider()
                    minimumControls
                    if window.walkLimit != input.fixedWalk {
                        Button("기존 편도 한도로 복원") {
                            var next = window
                            next.walkLimit = input.fixedWalk
                            change(next)
                        }.frame(minHeight: 44)
                    }
                }.timePanel()
            }
            HStack(spacing: 5) {
                Text(window.minimum == 0 ? "업종별 최소 체류" : "최소 체류 \(window.minimum)분")
                if let walk = window.walkLimit { Text("· 편도 \(walk)분 이내") }
                Spacer(minLength: 0)
                if data.partial || failed { Text("일부 자료").foregroundStyle(TimeTheme.amber) }
            }.font(.caption).foregroundStyle(TimeTheme.muted)
            if let round = window.roundWalk {
                Text("왕복 도보 \(round)분 이내").font(.caption).foregroundStyle(TimeTheme.muted)
            }
            HoursSummary(total: places.count, known: places.filter(\.hoursKnown).count)
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showingDecision.toggle() }
            } label: {
                HStack {
                    Image(systemName: "chart.bar.xaxis")
                        .foregroundStyle(TimeTheme.accent)
                    Text(showingDecision ? "추천 분석 접기" : "추천 분석")
                        .font(.subheadline.bold())
                    Spacer()
                    Text(showingDecision ? "" : "선별 · 분포 · 비교")
                        .font(.caption).foregroundStyle(TimeTheme.muted)
                    Image(systemName: showingDecision ? "chevron.up" : "chevron.down")
                }.padding(.horizontal, 13).frame(minHeight: 48)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
            }.buttonStyle(.plain).accessibilityIdentifier("timeMap.decisionAnalysis").id("decisionEntry")
            if showingDecision {
                DecisionDetails(data: data, window: window, selected: choice?.id, advice: advice,
                                stale: failed, select: select)
            }
            memoryMatches(places, data: data)
            if let rehearsalNotice {
                Text(rehearsalNotice).font(.caption).foregroundStyle(TimeTheme.amber)
                    .accessibilityIdentifier("timeMap.rehearsalNotice")
            }
            if let p = choice, let index = places.firstIndex(where: { $0.id == p.id }) {
                detail(p, index: index, places: places, buffer: data.buffer)
            } else {
                Text(limit == 0 ? "지도 기준 복귀 시각이 지났어요" : "지금 조건으로는 들를 곳이 없어요").font(.headline)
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
            if failed { Text("장소 정보를 갱신하지 못해 이전 자료를 표시해요.").font(.caption).foregroundStyle(.orange) }
            Text("거리 기준 예상 · 복귀 여유 \(data.buffer)분 포함")
                .font(.caption).foregroundStyle(TimeTheme.muted)
            if places.count + choices.excluded.count > 100 {
                Text("지도에는 후보를 우선해 최대 100곳을 표시해요. 화살표로 모든 방문 후보를 볼 수 있어요.").font(.caption)
            }
            if window.minimum == input.initialStay && window.walkLimit == input.fixedWalk {
                if (adjusted || input.original == nil) && limit != input.original && limit >= 10 {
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
                Text("변경한 최소 체류와 편도 한도는 시간 지도에서만 적용돼요. 닫으면 원래 추천이 유지돼요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func actions(choice: TimeMapData.Place?) -> some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { editingTime.toggle() }
            } label: {
                Label(editingTime ? "설정 접기" : "시간 조정", systemImage: editingTime ? "chevron.up" : "slider.horizontal.3")
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 15))
            }
            .accessibilityIdentifier("timeMap.adjustTime")
            Button {
                scenario = DepartureScenario(window: window, preferred: choice, deadline: deadline)
            } label: {
                Label("출발 지연 · 플랜 B", systemImage: "clock.arrow.circlepath")
                    .minimumScaleFactor(0.82)
                    .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(.black).background(TimeTheme.accent, in: RoundedRectangle(cornerRadius: 15))
            }
            .accessibilityIdentifier("timeMap.openSimulation")
            .disabled(limit == 0).opacity(limit == 0 ? 0.45 : 1)
        }
        .font(.subheadline.bold()).buttonStyle(.plain)
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("지도에서 보는 체류 시간").font(.headline)
            Label("20분 이상", systemImage: StayBand.long.symbol).foregroundStyle(StayBand.long.tint)
            Label("15~19분", systemImage: StayBand.medium.symbol).foregroundStyle(StayBand.medium.tint)
            Label("15분 미만", systemImage: StayBand.short.symbol).foregroundStyle(StayBand.short.tint)
            Divider()
            Text("회색 점은 시간 부족, 점선은 영업시간 미확인을 뜻해요.")
            Text("최대 체류는 현재 조건에 맞는 모든 후보 중 가장 긴 시간이에요. 직선거리로 왕복 도보 시간을 추정하고 복귀 여유와 영업 마감을 반영해요.")
                .foregroundStyle(.secondary)
        }
        .font(.subheadline).fixedSize(horizontal: false, vertical: true).frame(idealWidth: 252, maxWidth: 268)
    }

    private var timeControls: some View {
        VStack(spacing: 5) {
            Slider(value: Binding(get: { Double(max(1, limit)) }, set: { amount in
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
                .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, minHeight: 44)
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
                                .bold().monospacedDigit().foregroundStyle(TimeTheme.accent)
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
            let results = Array(advice.matches(in: places).prefix(3))
            if results.isEmpty {
                Button("후보 정보가 바뀌었어요 · 다시 불러오기") { dataReload() }
            } else {
                Text(advice.by == "ai" ? "AI가 고른 곳" : "조건에 맞춰 고른 곳").font(.headline)
                ForEach(results) { p in
                    routeRow(p, buffer: data.buffer)
                }
                if checkingList {
                    HStack {
                        ProgressView()
                        Text("왕복 도보 경로 확인 중")
                        Spacer()
                        Button("취소") { checkingList = false }
                    }
                } else if results.contains(where: { routes[$0.id] == nil }) {
                    Button { checkingList = true } label: {
                        Label("Apple 지도에서 추천 \(results.count)곳 왕복 비교", systemImage: "figure.walk")
                            .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                Text("왕복 경로를 확인한 곳은 경로 기준으로 표시해요. 지도 핀과 전체 숫자는 거리 추정치예요.")
                    .font(.caption).foregroundStyle(TimeTheme.muted)
                    .task(id: checkingList) {
                        guard checkingList else { return }
                        for p in results where routes[p.id] == nil {
                            guard !Task.isCancelled else { return }
                            do {
                                let (pair, rehearsal) = try await WalkingRoute.pair(p, from: input.start, to: input.home)
                                routes[p.id] = pair
                                rehearsalRoutes[p.id] = rehearsal
                                routeFailures.remove(p.id)
                            } catch {
                                guard !Task.isCancelled else { return }
                                routeFailures.insert(p.id)
                            }
                        }
                        if !Task.isCancelled { checkingList = false }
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
                    .foregroundStyle(.black).background(TimeTheme.accent, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func routeRow(_ p: TimeMapData.Place, buffer: Int) -> some View {
        let pair = routes[p.id]
        let check = VisitAssessment(place: p, window: window, buffer: buffer, route: pair, delays: DelayAssumptions())
        let source = pair != nil ? "Apple 지도" : routeFailures.contains(p.id) ? "경로 조회 실패 · 거리 추정" : "거리 추정"
        return Button { select(p) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(p.name).font(.subheadline.bold())
                    Spacer()
                    Image(systemName: "scope")
                }
                Text("\(source) · 갈 때 \(check.out)분 · 복귀 \(check.back)분")
                    .foregroundStyle(TimeTheme.muted)
                Text(check.fits ? "예상 체류 \(check.usable)분" :
                     check.missesOrder ? "주문 마감" :
                     check.exceedsWalk || check.exceedsRoundWalk ? "도보 한도 초과" : "체류 시간 \(-check.margin)분 부족")
                    .font(.subheadline.bold()).foregroundStyle(check.fits ? TimeTheme.accent : TimeTheme.amber)
                Text(p.hoursKnown ? "영업시간표 있음" : "영업시간 미확인")
                    .foregroundStyle(p.hoursKnown ? TimeTheme.muted : TimeTheme.amber)
            }.font(.caption).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func dataReload() {
        checkingList = false
        requested = nil
        advice = nil
        adviceFailed = false
        selectedID = nil
        data = nil
        retry += 1
    }

    /// 오늘의 시간·목적·도보·마감 필터를 통과한 전체 후보에서만 내 장소를 찾아 보여준다.
    @ViewBuilder
    private func memoryMatches(_ places: [TimeMapData.Place], data: TimeMapData) -> some View {
        let remembered = memory.data.revisitIDs
        if !remembered.isEmpty {
            let matching = places.filter { remembered.contains("server-\($0.id)") }
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    showingMemoryMatches.toggle()
                } label: {
                    HStack {
                        Label("내 장소 다시 찾기", systemImage: "bookmark")
                            .font(.subheadline.bold()).foregroundStyle(TimeTheme.accent)
                        Spacer()
                        Text("\(matching.count)곳").font(.subheadline.bold()).monospacedDigit()
                        Image(systemName: showingMemoryMatches ? "chevron.up" : "chevron.down")
                    }.frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityIdentifier("timeMap.memoryMatches")
                Text(failed ? "이전 조회 자료 기준이에요." : data.partial ? "일부 조회 자료 중 현재 시간 조건에 맞는 내 장소예요." : "현재 시간 조건을 통과한 저장 장소·최근에 좋았던 방문이에요.")
                    .font(.caption).foregroundStyle(TimeTheme.muted)
                if showingMemoryMatches {
                    if matching.isEmpty {
                        Text("일치하는 장소가 없어요. 반경·시간·영업조건 밖이거나 이번 목록에 없는 곳일 수 있어요.")
                            .font(.caption).foregroundStyle(TimeTheme.muted)
                    }
                    ForEach(matching) { p in
                        Button {
                            select(p)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.name).font(.subheadline.bold())
                                    MemoryHint(store: memory, id: "server-\(p.id)")
                                    Text(p.hoursKnown ? "영업시간표 있음" : "영업시간 미확인").font(.caption).foregroundStyle(p.hoursKnown ? TimeTheme.muted : TimeTheme.amber)
                                }
                                Spacer()
                                Text("최대 \(p.stay(limit, buffer: data.buffer))분").font(.caption.bold()).monospacedDigit()
                                Image(systemName: "chevron.right").font(.caption)
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                if !matching.isEmpty { Text("추천 순위는 그대로예요. 누르면 지도에서 해당 후보를 확인할 수 있어요.").font(.caption).foregroundStyle(TimeTheme.muted) }
            }.timePanel()
        }
    }

    private func detail(_ p: TimeMapData.Place, index: Int, places: [TimeMapData.Place], buffer: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("선택한 장소 · \(index + 1) / \(places.count)").font(.caption.weight(.medium)).foregroundStyle(TimeTheme.muted)
                    Text(p.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    MemoryHint(store: memory, id: "server-\(p.id)")
                }
                Spacer()
                MemoryBookmark(store: memory, place: .server(id: p.id, name: p.name, address: p.address))
                ForEach([-1, 1], id: \.self) { offset in
                    Button {
                        let other = places[(index + offset + places.count) % places.count]
                        select(other)
                    } label: {
                        Image(systemName: offset < 0 ? "chevron.left" : "chevron.right").timeIcon()
                    }
                    .accessibilityLabel(offset < 0 ? "이전 후보" : "다음 후보")
                    .disabled(places.count < 2)
                }
            }
            TripEvidence(place: p, start: input.start, home: input.home,
                         window: window, buffer: buffer, deadline: deadline,
                         sharedRoute: routes[p.id], sharedRehearsal: rehearsalRoutes[p.id], onRoute: { pair, rehearsal in
                             routes[p.id] = pair
                             rehearsalRoutes[p.id] = rehearsal
                             routeFailures.remove(p.id)
                         }, rehearsalCandidates: places, confirmedPairs: routes,
                         alternativeRoutes: rehearsalRoutes, rehearsalPartial: data?.partial == true || failed,
                         transferredDelays: rehearsalHandoff?.id == p.id ? rehearsalHandoff?.delays : nil,
                         chooseAlternative: chooseRehearsalAlternative).id(p.id)
        }
        .timePanel()
    }
}

/// 추천을 가로막지 않는 상세 분석. 시간 조정과 같은 지도 자료만 읽고 추가 검색/AI 호출을 하지 않는다.
private struct DecisionDetails: View {
    enum Mode: String, CaseIterable { case funnel = "선별", distribution = "분포", compare = "비교" }
    let data: TimeMapData
    let window: VisitWindow
    let selected: String?
    let advice: MapAdvice?
    let stale: Bool
    let select: (TimeMapData.Place) -> Void
    @State private var mode: Mode = .funnel
    @State private var chosenStage = "eligible"
    @State private var compareIDs: [String] = []
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let analysis = DecisionAnalysis(data: data, window: window)
        return VStack(alignment: .leading, spacing: 13) {
            Picker("추천 분석 보기", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
                .accessibilityIdentifier("decision.mode")
            if data.partial || stale {
                Label(stale ? "갱신 실패 · 이전 자료 기준" : "일부 수집 자료 기준", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(TimeTheme.amber)
            }
            switch mode {
            case .funnel: funnel(analysis)
            case .distribution: distribution(analysis)
            case .compare: comparison(analysis)
            }
        }.timePanel()
        .onAppear { resetCompare(analysis) }
        .onChange(of: analysis.eligible.map(\.id)) { _, ids in
            // 시간 감소로 제외된 곳은 비교 대상에서 함께 빠진다.
            let valid = Set(ids)
            compareIDs.removeAll { !valid.contains($0) }
        }
    }

    private func funnel(_ a: DecisionAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("조건을 통과한 장소").font(.headline)
            Text("단계를 누르면 집계 기준이 보여요. 막대는 첫 단계와 같은 눈금을 사용해요.")
                .font(.caption).foregroundStyle(TimeTheme.muted)
            let peak = max(1, a.stages.first?.count ?? 0)
            ForEach(Array(a.stages.enumerated()), id: \.element.id) { i, stage in
                let active = chosenStage == stage.id
                let lost = i > 0 ? a.stages[i - 1].count - stage.count : 0
                Button {
                    chosenStage = stage.id
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(stage.title).font(.subheadline.weight(active ? .bold : .medium))
                            Spacer(minLength: 4)
                            if lost > 0 {
                                Text("−\(lost.formatted())").font(.caption)
                                    .foregroundStyle(TimeTheme.amber)
                            }
                            Text("\(stage.count.formatted())곳").font(.subheadline.bold()).monospacedDigit()
                        }
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.09))
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(active ? TimeTheme.accent : TimeTheme.accent.opacity(0.42))
                                        .frame(width: g.size.width * CGFloat(stage.count) / CGFloat(peak))
                                }
                        }.frame(height: 7).accessibilityHidden(true)
                    }.padding(8)
                    .background(active ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(stage.title), \(stage.count)곳\(lost > 0 ? ", 이전보다 \(lost)곳 감소" : "")")
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("decision.stage.\(stage.id)")
            }
            if let current = a.stages.first(where: { $0.id == chosenStage }) ?? a.stages.last {
                Text(current.explanation).font(.footnote).foregroundStyle(TimeTheme.muted)
                if current.id == "eligible" && !a.eligible.isEmpty {
                    ForEach(Array(a.eligible.prefix(3))) { place in
                        Button { select(place) } label: {
                            HStack {
                                Text(place.name).lineLimit(1)
                                Spacer()
                                Text("\(place.stay(window.minutes, buffer: data.buffer))분").monospacedDigit()
                                Image(systemName: "scope")
                            }.font(.caption).foregroundStyle(TimeTheme.accent).frame(minHeight: 44)
                        }.buttonStyle(.plain)
                    }
                    if a.eligible.count > 3 {
                        Text("앞 3곳 미리보기 · 전체 후보는 지도에서 확인").font(.caption2).foregroundStyle(TimeTheme.muted)
                    }
                }
            }
            if let advice {
                let matched = advice.matches(in: a.eligible)
                Label("\(advice.by == "ai" ? "AI" : "규칙") 추천 중 현재 지도 조건에 맞는 곳 \(matched.count)곳",
                      systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(TimeTheme.accent)
            }
            Divider()
            evidence(a)
        }
    }

    private func evidence(_ a: DecisionAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("영업시간표 출처 · 체류 충족 \(a.eligible.count.formatted())곳").font(.subheadline.bold())
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(Array([a.officialHours, a.otherHours, a.unknownHours].enumerated()), id: \.offset) { i, count in
                        Rectangle().fill([TimeTheme.accent, Color.cyan.opacity(0.65), TimeTheme.amber.opacity(0.65)][i])
                            .frame(width: g.size.width * CGFloat(count) / CGFloat(max(1, a.eligible.count)))
                    }
                }.background(Color.white.opacity(0.08)).clipShape(Capsule())
            }.frame(height: 8).accessibilityHidden(true)
            sourceLine("공식 안내·확인일 있음", a.officialHours, TimeTheme.accent)
            sourceLine("기타 시간표", a.otherHours, .cyan)
            sourceLine("미확인", a.unknownHours, TimeTheme.amber)
            Text("미확인은 영업 중이라는 뜻이 아니에요. 시간표 역시 임시 휴무와 혼잡을 보장하지 않아요.")
                .font(.caption).foregroundStyle(TimeTheme.muted)
        }
    }

    private func sourceLine(_ title: String, _ value: Int, _ tint: Color) -> some View {
        HStack {
            Circle().fill(tint).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(title)
            Spacer()
            Text("\(value.formatted())곳").monospacedDigit().bold()
        }.font(.caption)
    }

    private func distribution(_ a: DecisionAnalysis) -> some View {
        let peak = max(1, a.bins.map(\.total).max() ?? 0)
        return VStack(alignment: .leading, spacing: 10) {
            Text("체류 가능 시간 분포").font(.headline)
            Text("현재 도보 한도 안의 \(a.walking.count.formatted())곳 · 최대 체류시간(분)")
                .font(.caption).foregroundStyle(TimeTheme.muted)
            if a.walking.isEmpty {
                Text("도보 조건에 맞는 자료가 없어요.").font(.footnote)
            } else if typeSize.isAccessibilitySize {
                ForEach(a.bins) { bin in
                    Text("\(bin.title)분 · \(bin.total)곳, 조건 충족 \(bin.passed)곳").font(.footnote)
                }
            } else {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(a.bins) { bin in
                        VStack(spacing: 3) {
                            Text(bin.total.formatted()).font(.caption2.bold()).monospacedDigit()
                            GeometryReader { g in
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    Rectangle().fill(Color.gray.opacity(0.6))
                                        .frame(height: g.size.height * CGFloat(bin.excluded) / CGFloat(peak))
                                    Rectangle().fill(TimeTheme.accent)
                                        .frame(height: g.size.height * CGFloat(bin.passed) / CGFloat(peak))
                                }.clipShape(RoundedRectangle(cornerRadius: 3))
                            }.frame(height: 100)
                            Text(bin.title).font(.caption2).minimumScaleFactor(0.7).lineLimit(1)
                        }.frame(maxWidth: .infinity)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(bin.title)분, \(bin.total)곳, 조건 충족 \(bin.passed)곳")
                    }
                }
            }
            sourceLine("전체 시간 조건 충족", a.eligible.count, TimeTheme.accent)
            sourceLine("시간 조건 미충족", a.walking.count - a.eligible.count, .gray)
            Text("막대 위 숫자는 장소 수예요. 시간 설정을 바꾸면 함께 갱신됩니다. 업종별 최소 체류 및 영업 마감도 반영한 거리 기준 추정치예요.")
                .font(.caption).foregroundStyle(TimeTheme.muted)
        }
    }

    private func resetCompare(_ a: DecisionAnalysis) {
        var ids = a.eligible.filter { $0.id == selected }.map(\.id)
        for p in a.eligible where !ids.contains(p.id) && ids.count < 3 { ids.append(p.id) }
        compareIDs = ids
    }

    private func comparison(_ a: DecisionAnalysis) -> some View {
        let indexed = Dictionary(a.eligible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chosen = compareIDs.compactMap { indexed[$0] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = a.eligible.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || ($0.address ?? "").localizedCaseInsensitiveContains(term)
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("후보 최대 3곳 비교").font(.headline)
            Text("총 \(window.minutes)분 · 모든 장소를 같은 거리 추정 눈금으로 비교해요. 개별 Apple 지도 경로는 장소 상세에서 확인해요.")
                .font(.caption).foregroundStyle(TimeTheme.muted)
            if chosen.isEmpty { Text("아래에서 비교할 장소를 선택하세요.").font(.footnote) }
            ForEach(chosen) { p in
                let stay = p.stay(window.minutes, buffer: data.buffer)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(p.name).font(.subheadline.bold())
                        Spacer()
                        Text("\(stay)분 체류").font(.caption.bold()).foregroundStyle(TimeTheme.accent)
                        Button { compareIDs.removeAll { $0 == p.id } } label: {
                            Image(systemName: "minus.circle").frame(width: 44, height: 44)
                        }.accessibilityLabel("\(p.name) 비교에서 제거")
                    }
                    if let trip = Journey(legs: [(p.walk, stay)], back: p.back, budget: window.minutes, buffer: data.buffer) {
                        GeometryReader { g in
                            HStack(spacing: 0) {
                                ForEach(trip.slices.indices, id: \.self) { i in
                                    let part = trip.slices[i]
                                    Rectangle().fill(part.part.color)
                                        .frame(width: g.size.width * CGFloat(part.minutes) / CGFloat(trip.budget))
                                }
                            }.clipShape(Capsule())
                        }.frame(height: 11).accessibilityHidden(true)
                        Text("이동 \(trip.walk)분 · 체류 \(trip.stay)분 · 복귀 \(trip.back)분 · 여유 \(trip.reserve)분")
                            .font(.caption).monospacedDigit()
                    }
                    Text(!p.hoursKnown ? "영업시간 미확인" : p.hoursSource != nil && p.hoursChecked != nil ? "공식 시간표 · \(p.hoursChecked ?? "") 확인" : "기타 영업시간표")
                        .font(.caption).foregroundStyle(p.hoursKnown ? TimeTheme.muted : TimeTheme.amber)
                    Button { select(p) } label: {
                        Label("지도에서 선택", systemImage: "scope").font(.caption.bold()).frame(minHeight: 44)
                    }.buttonStyle(.plain).foregroundStyle(TimeTheme.accent)
                }.padding(10).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Text("비교할 장소 · \(chosen.count)/3").font(.subheadline.bold())
                Spacer()
                Button("처음 3곳") { resetCompare(a) }.font(.caption.bold()).frame(minHeight: 44)
            }
            TextField("이름 또는 주소로 찾기", text: $query)
                .textFieldStyle(.roundedBorder).font(.subheadline)
                .accessibilityIdentifier("decision.compareSearch")
            if matches.isEmpty { Text("검색 결과가 없어요.").font(.caption) }
            ForEach(Array(matches.prefix(8))) { p in
                let checked = compareIDs.contains(p.id)
                Button {
                    if checked { compareIDs.removeAll { $0 == p.id } }
                    else if chosen.count < 3 { compareIDs.append(p.id) }
                } label: {
                    HStack {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(checked ? TimeTheme.accent : TimeTheme.muted)
                        Text(p.name).lineLimit(2)
                        Spacer()
                        Text("\(p.stay(window.minutes, buffer: data.buffer))분").monospacedDigit()
                    }.font(.footnote).frame(minHeight: 44)
                }.buttonStyle(.plain).disabled(!checked && chosen.count >= 3)
                    .accessibilityAddTraits(checked ? .isSelected : [])
            }
            if matches.count > 8 {
                Text("앞 8곳 표시 · 검색어로 전체 후보에서 찾을 수 있어요.").font(.caption).foregroundStyle(TimeTheme.muted)
            }
            Text("체류는 최대 가능 시간이며 실제 이용이나 영업 여부를 보장하지 않아요.")
                .font(.caption).foregroundStyle(TimeTheme.muted)
        }
    }
}

/// 선택한 장소와 추천 목록은 같은 왕복 경로를 사용한다. 지연 가정은 이 카드에만 적용한다.
private struct TripEvidence: View {
    let place: TimeMapData.Place
    let start, home: CLLocationCoordinate2D
    let window: VisitWindow
    let buffer: Int
    let deadline: Date
    @State private var delays = DelayAssumptions()
    var sharedRoute: WalkPair? = nil
    var sharedRehearsal: RehearsalRoute? = nil
    var onRoute: ((WalkPair, RehearsalRoute?) -> Void)? = nil
    var rehearsalCandidates: [TimeMapData.Place] = []
    var confirmedPairs: [String: WalkPair] = [:]
    var alternativeRoutes: [String: RehearsalRoute] = [:]
    var rehearsalPartial = false
    var transferredDelays: DelayAssumptions? = nil
    var chooseAlternative: ((String, DelayAssumptions) -> Void)? = nil
    @State private var localRoute: WalkPair?
    @State private var localRehearsal: RehearsalRoute?
    @State private var rehearsalSession: RehearsalSession?
    @State private var wantsRehearsal = false
    @State private var rehearsalUnavailable = false
    @State private var hasAppliedTransfer = false
    private var route: WalkPair? { sharedRoute ?? localRoute }
    @State private var checking = false
    @State private var failed = false
    @State private var expanded = false
    @State private var showRoute = false

    private var assessment: VisitAssessment {
        VisitAssessment(place: place, window: window, buffer: buffer, route: route, delays: delays)
    }

    var body: some View {
        let check = assessment
        return VStack(alignment: .leading, spacing: 9) {
            if check.fits && !delays.active,
               let trip = Journey(legs: [(check.out, check.usable)], back: check.back,
                                  budget: window.minutes, buffer: buffer) {
                JourneyBar(journey: trip, start: deadline.addingTimeInterval(-Double(window.minutes) * 60))
            }
            status(check)
            if !place.hoursKnown {
                Label("영업시간 미확인 · 방문 전 확인하세요", systemImage: "clock.badge.questionmark")
                    .foregroundStyle(TimeTheme.amber)
                if let url = MapLinks.info(name: place.name, address: place.address) {
                    Link(destination: url) {
                        Label("네이버 지도에서 영업시간 확인", systemImage: "arrow.up.right.square")
                            .frame(minHeight: 44)
                    }
                }
            } else if let close = place.closesIn {
                Label("출발 후 약 \(close)분 뒤 영업 마감", systemImage: "clock")
                    .foregroundStyle(TimeTheme.muted)
            } else {
                Label("영업시간 자료 있음", systemImage: "clock").foregroundStyle(TimeTheme.muted)
            }
            if let order = place.orderClosesIn {
                Text("출발 후 약 \(order)분 뒤 주문 마감").foregroundStyle(TimeTheme.amber)
            }
            if let date = place.hoursChecked, let raw = place.hoursSource, let url = URL(string: raw), url.scheme == "https" {
                Link("공식 영업시간표 · \(date) 확인 ↗", destination: url)
                    .frame(minHeight: 44)
            }
            if route != nil || delays.active {
                Text("지도와 전체 후보 수는 거리 기준이에요. 지연 가정은 이 카드에만 적용돼요.")
                    .foregroundStyle(TimeTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button {
                if let pair = route, let preview = sharedRehearsal ?? localRehearsal {
                    openRehearsal(pair, preview)
                } else {
                    wantsRehearsal = true
                    rehearsalUnavailable = false
                    checking = true
                }
            } label: {
                HStack {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.title3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(checking && wantsRehearsal ? "동선 확인 중…" : "입체 동선").font(.subheadline.bold())
                        Text("왕복 · 시간 · 대안 비교").font(.caption)
                    }
                    Spacer()
                    if checking && wantsRehearsal { ProgressView() }
                    else { Image(systemName: "chevron.right") }
                }.padding(10).frame(minHeight: 54)
                    .background(TimeTheme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(TimeTheme.accent)
            }.buttonStyle(.plain).disabled(checking)
                .accessibilityIdentifier("timeMap.walkRehearsal")
            if rehearsalUnavailable {
                Text("도보 경로의 위치 정보를 확인하지 못했어요. 가상 경로로 대체하지 않아요.")
                    .foregroundStyle(TimeTheme.amber)
            }
            Divider()
            DisclosureGroup(isExpanded: $showRoute) {
                routeDetails
            } label: {
                Label(route == nil ? "왕복 경로 확인" : "왕복 경로 조회 완료", systemImage: "figure.walk")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 34)
            }
            Divider()
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("걷는 속도 20% 감소", isOn: $delays.slow)
                    Toggle("주문 대기 5분", isOn: $delays.order)
                    Toggle("비 대비 3분", isOn: $delays.rain)
                    Toggle("길 찾기 3분", isOn: $delays.detour)
                    Text("비와 길 찾기는 가는 길에, 주문 대기는 도착 후에 더해요. 각 항목은 직접 선택한 가정이에요.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if delays.active {
                        Button("지연 가정 초기화") { delays = DelayAssumptions() }
                            .frame(minHeight: 38).foregroundStyle(TimeTheme.accent)
                    }
                }.padding(.top, 8)
            } label: {
                Label(delays.active ? "지연 가정 적용 중" : "늦어지면 얼마나 머물 수 있을까?", systemImage: "timer")
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 34)
            }
        }
        .font(.caption).tint(TimeTheme.accent)
        .task(id: checking) {
            if checking { await verifyRoutes() }
        }
        .fullScreenCover(item: $rehearsalSession) { session in
            RouteDioramaView(session: session, confirmAlternative: { candidate in
                try await WalkingRoute.pair(candidate, from: start, to: home)
            }, chooseAlternative: chooseAlternative)
        }
        .onAppear {
            if !hasAppliedTransfer, let transferredDelays {
                delays = transferredDelays
                hasAppliedTransfer = true
            }
        }
        .onChange(of: transferredDelays) { _, value in
            if let value {
                delays = value
                hasAppliedTransfer = true
            }
        }
        .onChange(of: checking) { _, value in
            if !value { wantsRehearsal = false }
        }
    }

    private func openRehearsal(_ pair: WalkPair, _ preview: RehearsalRoute) {
        rehearsalSession = RehearsalSession(route: preview, pair: pair, place: place, window: window, buffer: buffer,
                                           initialDelays: delays, candidates: rehearsalCandidates,
                                           confirmedPairs: confirmedPairs, alternativeRoutes: alternativeRoutes, partial: rehearsalPartial)
    }

    private var routeDetails: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(route == nil ? "직선거리 기반 추정" : "Apple 지도 도보 경로", systemImage: "map")
                .foregroundStyle(route == nil ? TimeTheme.muted : TimeTheme.accent)
            Text("혼잡도 미확인 · 복귀 여유 \(buffer)분 반영").foregroundStyle(TimeTheme.muted)
            if checking {
                HStack {
                    ProgressView()
                    Text("왕복 도보 경로 확인 중")
                    Spacer()
                    Button("취소") { checking = false }
                }
            } else if route == nil {
                Button { checking = true } label: {
                    Label(failed ? "경로 다시 확인" : "Apple 지도에서 왕복 시간 확인", systemImage: "figure.walk")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(TimeTheme.accent)
                        .background(TimeTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
                if failed {
                    Text("왕복 경로를 모두 확인하지 못해 거리 추정치를 유지해요.").foregroundStyle(TimeTheme.amber)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }

    private func status(_ check: VisitAssessment) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !check.fits || delays.active {
                Text("갈 때 \(check.out)분 · 체류 \(check.usable)분 · 복귀 \(check.back)분")
                    .font(.subheadline.bold()).foregroundStyle(.white)
            }
            if check.missesOrder {
                Label("도착과 주문 대기 시간을 합치면 주문 마감에 걸려요.", systemImage: "clock.badge.exclamationmark")
            }
            if check.exceedsRoundWalk {
                Label("왕복 도보 \(window.roundWalk ?? 0)분 한도 초과", systemImage: "exclamationmark.triangle.fill")
            }
            if check.exceedsWalk {
                Label("편도 \(window.walkLimit ?? 0)분 한도 초과", systemImage: "exclamationmark.triangle.fill")
            }
            if check.margin < 0 {
                Text("\(check.limitedByClosing ? "영업 마감" : "복귀 여유")을 고려하면 최소 체류 \(check.needed)분에 \(-check.margin)분 부족해요.")
            } else if check.fits {
                Label(check.margin == 0 ? "체류 \(check.usable)분 · 최소 조건에 딱 맞아요" :
                      "체류 \(check.usable)분 · 최소 조건보다 \(check.margin)분 여유",
                      systemImage: check.margin == 0 ? "clock.fill" : "checkmark.circle.fill")
            }
            if delays.waiting > 0 { Text("주문 대기 \(delays.waiting)분은 체류에서 뺐어요.") }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(check.fits && check.margin > 0 ? TimeTheme.accent : TimeTheme.amber)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func verifyRoutes() async {
        failed = false
        do {
            let (pair, preview) = try await WalkingRoute.pair(place, from: start, to: home)
            guard !Task.isCancelled else { return }
            localRoute = pair
            localRehearsal = preview
            onRoute?(pair, preview)
            if wantsRehearsal {
                if let preview { openRehearsal(pair, preview) }
                else { rehearsalUnavailable = true }
            }
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
            if wantsRehearsal { rehearsalUnavailable = true }
        }
        checking = false
    }
}

private struct HoursSummary: View {
    let total: Int
    let known: Int?

    var body: some View {
        if total > 0 {
            Group {
                if let known, (0...total).contains(known) {
                    Text("영업시간표 있음 \(known)곳 · 미확인 \(total - known)곳")
                        .foregroundStyle(known < total ? TimeTheme.amber : TimeTheme.muted)
                } else {
                    Text("영업시간은 각 장소에서 확인하세요").foregroundStyle(TimeTheme.muted)
                }
            }
            .font(.caption).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("timeMap.hoursSummary")
        }
    }
}

private struct LiveCountdown: View {
    let deadline: Date
    let assumed: Bool
    let tick: (Int) -> Void
    var count: Int? = nil
    var longestStay: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let clock = ReturnClock(deadline: deadline)
            let left = clock.minutes(at: context.date)
            let value = left == 0 ? "마감" : clock.label(at: context.date)
            let tint = left <= 10 ? TimeTheme.amber : TimeTheme.accent
            Group {
                if let count {
                    HStack(spacing: 0) {
                        metric(assumed ? "지도 남은 시간" : "남은 시간", value, tint)
                            .accessibilityLabel("남은 시간 \(left)분")
                        separator
                        metric("시간 조건 충족", "\(count)곳", count == 0 ? TimeTheme.amber : .white)
                            .accessibilityIdentifier("timeMap.count")
                        separator
                        metric("최대 체류", longestStay.map { "\($0)분" } ?? "—", .white)
                            .accessibilityLabel(longestStay.map { "후보 중 최대 체류 \($0)분" } ?? "최대 체류, 후보 없음")
                            .accessibilityIdentifier("timeMap.longestStay")
                    }
                    .padding(.vertical, 11)
                    .background(TimeTheme.panel, in: RoundedRectangle(cornerRadius: 17))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: count)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "timer").foregroundStyle(tint)
                        Text("현재 남은 시간").foregroundStyle(TimeTheme.muted)
                        Spacer()
                        Text(value).font(.system(.headline, design: .rounded)).monospacedDigit()
                            .foregroundStyle(tint).accessibilityLabel("현재 남은 시간 \(left)분")
                    }.font(.subheadline)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
            .onChange(of: left, initial: true) { _, minute in tick(minute) }
        }
    }

    private var separator: some View {
        Rectangle().fill(TimeTheme.line).frame(width: 1, height: 32).accessibilityHidden(true)
    }

    private func metric(_ name: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(name).font(.caption.weight(.medium)).foregroundStyle(TimeTheme.muted)
            Text(value).font(.system(.title2, design: .rounded).weight(.bold))
                .monospacedDigit().foregroundStyle(color).contentTransition(.numericText())
        }
        .lineLimit(1).minimumScaleFactor(0.62)
        .padding(.horizontal, 5).frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct DepartureSimulator: View {
    typealias Place = TimeMapData.Place
    typealias Frame = DepartureForecast.Frame
    let input: TimeMapInput
    let plan: DepartureScenario
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var forecast: DepartureForecast?
    @State private var index = 0
    @State private var playing = false
    @State private var target: String?
    @State private var here: Place?
    @State private var rejected: [String] = []
    @State private var revision = 0
    @State private var automatic = false
    @State private var failed = false
    @State private var expired = false
    @State private var advice: MapAdvice?
    @State private var checking = false
    @State private var previous: String?

    private var start: CLLocationCoordinate2D {
        guard let here else { return input.start }
        return CLLocationCoordinate2D(latitude: here.lat, longitude: here.lon)
    }

    private var region: MKCoordinateRegion {
        let middle = CLLocationCoordinate2D(latitude: (start.latitude + input.home.latitude) / 2,
                                            longitude: (start.longitude + input.home.longitude) / 2)
        let span = Double(input.radius) * 2.8 + MKMapPoint(input.home).distance(to: MKMapPoint(start))
        return MKCoordinateRegion(center: middle, latitudinalMeters: span, longitudinalMeters: span)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").timeIcon()
                }.accessibilityLabel("시간 지도로 돌아가기")
                VStack(alignment: .leading, spacing: 3) {
                    Text("출발 지연 · 플랜 B").font(.headline)
                    Text("\(input.originName) 복귀 · \(plan.deadline.formatted(date: .omitted, time: .shortened))까지")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { refresh() } label: {
                    Image(systemName: "arrow.clockwise").timeIcon()
                }.accessibilityLabel("남은 시간 다시 계산")
            }.padding(.horizontal, 8).padding(.vertical, 4)
            LiveCountdown(deadline: plan.deadline, assumed: true, tick: synchronize)
            if let forecast, forecast.frames.indices.contains(index) {
                presentation(forecast, frame: forecast.frames[index])
            } else if expired {
                ContentUnavailableView("복귀 시각이 지났어요", systemImage: "clock.badge.exclamationmark",
                                       description: Text("시간 지도로 돌아가 남은 시간을 확인해 주세요."))
            } else if failed {
                ContentUnavailableView("시뮬레이션을 불러오지 못했어요", systemImage: "wifi.exclamationmark",
                                       description: Text("연결과 서버 버전을 확인한 뒤 다시 시도해 주세요."))
                Button("다시 시도") { refresh() }.buttonStyle(.bordered)
                Spacer()
            } else {
                Spacer()
                ProgressView("출발 시각별로 갈 수 있는 곳을 계산하고 있어요")
                Spacer()
            }
        }
        .foregroundStyle(.white).tint(TimeTheme.accent)
        .background(TimeTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task(id: revision) { await load(revision) }
        .task(id: playing) {
            guard playing else { return }
            while index + 1 < (forecast?.frames.count ?? 0) {
                do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
                guard playing, !Task.isCancelled else { return }
                guard index + 1 < (forecast?.frames.count ?? 0) else { break }
                index += 1
            }
            playing = false
        }
        .onChange(of: phase) { _, value in
            if value != .active { playing = false }
            else { synchronize(plan.remaining(at: Date())) }
        }
    }

    private func presentation(_ result: DepartureForecast, frame: Frame) -> some View {
        let primary = frame.first(target)
        let remaining = result.minutes - frame.delay
        return MapAndDetails {
            simulationMap(frame, primary: primary, remaining: remaining, buffer: result.buffer)
        } details: {
            VStack(alignment: .leading, spacing: 14) {
                delayChart(result, frame: frame)
                if let previous {
                    Text("\(previous) 제외 · \(here.map { $0.name + " 앞에서 다시 출발" } ?? "출발점 유지")")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let primary {
                    plans(result, frame: frame, primary: primary, remaining: remaining)
                } else {
                    Label("이때 출발하면 조건에 맞는 장소가 없어요.", systemImage: "clock.badge.exclamationmark")
                        .font(.subheadline.bold()).foregroundStyle(.orange)
                    if index > 0 { Button("지금 출발로 되돌리기") { seek(0) } }
                    else { Button("시간 지도에서 조건 바꾸기") { dismiss() } }
                }
                if result.partial {
                    Text("일부 장소만 불러왔어요. 상단 새로 고침으로 다시 확인하세요.").foregroundStyle(.orange)
                }
                Text("조회 시점의 날씨와 예상 도보 시간으로 계산해요. 영업은 방문 전 확인하세요. 지도의 표시는 최대 100곳이며 숫자는 전체 후보 수예요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
    }

    private func simulationMap(_ frame: Frame, primary: Place?, remaining: Int, buffer: Int) -> some View {
        Map(initialPosition: .region(region)) {
            MapCircle(center: start, radius: Double(input.radius)).foregroundStyle(Color.teal.opacity(0.06))
                .stroke(Color.teal.opacity(0.55), lineWidth: 1)
            Marker("복귀", systemImage: "flag.checkered", coordinate: input.home).tint(.orange)
            if here != nil || input.separateStart {
                Marker("출발", systemImage: "location.fill", coordinate: start).tint(.blue)
            }
            ForEach(frame.places) { p in
                Annotation(p.name, coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)) {
                    StayPin(place: p, stay: p.stay(remaining, buffer: buffer), selected: p.id == primary?.id) {
                        choose(p)
                    }
                }.annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: frame.delay)
    }

    private func delayChart(_ result: DepartureForecast, frame: Frame) -> some View {
        let peak = max(1, result.frames.map(\.count).max() ?? 1)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(frame.delay == 0 ? "지금 출발" : "\(frame.delay)분 뒤 출발")
                        .font(.system(.title3, design: .rounded).bold())
                    Text("출발 시 남은 시간 \(result.minutes - frame.delay)분")
                        .font(.caption).foregroundStyle(TimeTheme.muted)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text("시간 조건 충족").font(.caption).foregroundStyle(TimeTheme.muted)
                    Text("\(frame.count)곳").font(.system(.title, design: .rounded).bold())
                        .foregroundStyle(frame.count == 0 ? TimeTheme.amber : TimeTheme.accent)
                        .lineLimit(1).minimumScaleFactor(0.65).contentTransition(.numericText())
                }
            }.monospacedDigit()
            HoursSummary(total: frame.count, known: frame.hoursKnownCount)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(result.frames) { step in
                    delayBar(step, peak: peak)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: index)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("출발을 늦춘 시간별 방문 후보 수")
            HStack(spacing: 12) {
                Button {
                    if !playing && index == result.frames.count - 1 { index = 0 }
                    playing.toggle()
                } label: {
                    Label(playing ? "정지" : "재생", systemImage: playing ? "pause.fill" : "play.fill")
                        .font(.subheadline.bold()).padding(.horizontal, 15).frame(minHeight: 44)
                        .foregroundStyle(.black).background(TimeTheme.accent, in: Capsule())
                }
                Slider(value: Binding(get: { Double(index) }, set: { seek(Int($0.rounded())) }),
                       in: 0...Double(max(1, result.frames.count - 1)), step: 1)
                    .accessibilityLabel("출발 지연").accessibilityValue("\(index)분")
                Button { seek(0) } label: {
                    Image(systemName: "backward.end.fill").timeIcon()
                }.accessibilityLabel("지금 출발")
            }
            if let text = result.warning {
                Label(text, systemImage: "clock.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(TimeTheme.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(TimeTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            }
            Text("출발 기준 \(plan.deadline.addingTimeInterval(-Double(result.minutes) * 60).formatted(date: .omitted, time: .shortened)) · \(plan.window.minimum == 0 ? "업종별 체류 기준" : "최소 체류 \(plan.window.minimum)분")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func delayBar(_ frame: Frame, peak: Int) -> some View {
        let active = frame.delay == index
        let tint = frame.count == 0 ? TimeTheme.amber : TimeTheme.accent
        return Button { seek(frame.delay) } label: {
            VStack(spacing: 6) {
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 9)).foregroundStyle(tint).opacity(active ? 1 : 0)
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.055))
                    if frame.count == 0 {
                        Text("0").font(.caption2.bold()).foregroundStyle(tint).padding(.bottom, 3)
                    } else {
                        RoundedRectangle(cornerRadius: 5).fill(tint.opacity(active ? 1 : 0.45))
                            .frame(height: max(1, CGFloat(frame.fraction(of: peak)) * 60))
                    }
                }
                .frame(height: 60)
                Text(frame.delay == 0 ? "지금" : "+\(frame.delay)")
                    .font(.caption2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.62)
                    .foregroundStyle(active ? tint : TimeTheme.muted)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(frame.delay == 0 ? "지금" : "\(frame.delay)분 뒤") 출발, 후보 \(frame.count)곳")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func plans(_ result: DepartureForecast, frame: Frame, primary: Place, remaining: Int) -> some View {
        let backup = frame.backup(for: primary.id, advice: advice)
        return VStack(alignment: .leading, spacing: 11) {
            if let target, primary.id != target {
                Text("선택한 장소는 이때 들를 수 없어 다른 곳을 표시했어요.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("선택한 장소").font(.caption.bold()).foregroundStyle(TimeTheme.muted)
            Text(primary.name).font(.headline)
            TripEvidence(place: primary, start: start, home: input.home,
                         window: VisitWindow(minutes: remaining, minimum: plan.window.minimum,
                                             walkLimit: plan.window.walkLimit, roundWalk: plan.window.roundWalk),
                         buffer: result.buffer, deadline: plan.deadline).id(primary.id)
            Divider()
            if let backup {
                let fromAI = advice?.by == "ai" && advice?.ids.contains(backup.id) == true
                Button { choose(backup) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(fromAI ? "플랜 B · AI 선택" : "플랜 B · 조건 기준").foregroundStyle(TimeTheme.accent).font(.caption.bold())
                            Text(backup.name).font(.subheadline.bold())
                            Text("도보 \(backup.walk)분 · 체류 \(backup.stay(remaining, buffer: result.buffer))분 · \(backup.hoursKnown ? "영업시간 자료 있음" : "영업시간 미확인")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.arrow.down").foregroundStyle(TimeTheme.accent)
                    }
                    .padding(12).background(TimeTheme.accent.opacity(0.075), in: RoundedRectangle(cornerRadius: 13))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("이 장소를 우선 후보로 선택합니다.")
                if checking { Text("AI가 대체 장소를 확인하고 있어요.").font(.caption) }
            } else {
                Text("같은 조건으로 갈 수 있는 다른 장소가 없어요.").font(.subheadline)
            }
            if index == 0 && !playing {
                Button { reject(primary, arrived: false) } label: {
                    Label("여긴 못 가요 · 출발 전", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(.black)
                        .background(TimeTheme.accent, in: RoundedRectangle(cornerRadius: 12))
                }
                Button { reject(primary, arrived: true) } label: {
                    Label("도착했는데 닫혔어요 · 여기서 다시 찾기", systemImage: "storefront")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }
                Text("이 화면에서만 장소를 제외하고 현재 남은 시간으로 다시 계산해요.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button("지금 출발로 돌아가 다시 찾기") { seek(0) }.frame(minHeight: 40)
            }
        }
        .font(.subheadline).timePanel()
    }

    private func seek(_ delay: Int) {
        playing = false
        index = delay
    }

    private func choose(_ place: Place) {
        playing = false
        target = place.id
    }

    private func reject(_ place: Place, arrived: Bool) {
        rejected.append(place.id)
        previous = place.name
        if arrived { here = place }
        target = arrived ? nil : forecast?.frames.first?.backup(for: place.id, advice: advice)?.id
        refresh()
    }

    private func synchronize(_ left: Int) {
        if left == 0 {
            guard !expired else { return }
            expired = true
            refresh(automatic: true)
            return
        }
        guard let current = forecast, left < current.minutes else { return }
        // 자동 갱신은 기존 시점을 우선 사용한다. 이전 분에 받은 추천은 지운다.
        if let moved = current.advanced(to: left) {
            forecast = moved
            index = min(index, moved.frames.count - 1)
            checking = false
            advice = nil
        } else {
            refresh(automatic: true)
        }
    }

    private func refresh(automatic: Bool = false) {
        self.automatic = automatic
        seek(0)
        forecast = nil
        advice = nil
        failed = false
        checking = false
        revision += 1
    }

    private func fetch(_ minutes: Int, excluding: [String], selection: String?, backup: Bool) async throws -> Data {
        var request = input.request
        guard let source = request.httpBody else { throw URLError(.badURL) }
        request.httpBody = try plan.payload(source, minutes: minutes, excluded: excluding,
                                           here: here, selected: selection, backup: backup)
        request.timeoutInterval = backup ? 60 : 20
        let (bytes, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return bytes
    }

    private func load(_ version: Int) async {
        let remaining = plan.remaining(at: Date())
        guard remaining > 0 else { expired = true; return }
        let preferred = target ?? (rejected.isEmpty ? plan.preferred?.id : nil)
        do {
            let bytes = try await fetch(remaining, excluding: rejected, selection: preferred, backup: false)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let result = try decoder.decode(DepartureForecast.self, from: bytes)
            guard result.minutes == remaining, result.frames.count == min(10, remaining) + 1,
                  result.frames.enumerated().allSatisfy({ $0.offset == $0.element.delay }) else {
                throw URLError(.cannotParseResponse)
            }
            guard !Task.isCancelled, version == revision else { return }
            let primary = result.frames.first?.first(preferred)
            target = preferred ?? primary?.id
            forecast = result
            let current = plan.remaining(at: Date())
            guard current == remaining else { synchronize(current); return }
            guard !automatic, result.aiReady, let primary, result.frames[0].count > 1 else { return }
            checking = true
            // 규칙으로 먼저 표시하고 AI가 고른 ID도 현재 시점에 가능한 후보 안에서만 사용한다.
            let reply = try await fetch(remaining, excluding: rejected + [primary.id], selection: nil, backup: true)
            guard !Task.isCancelled, version == revision else { return }
            checking = false
            if plan.remaining(at: Date()) == remaining {
                advice = try decoder.decode(MapAdvice.self, from: reply)
            }
        } catch {
            guard !Task.isCancelled, version == revision else { return }
            checking = false
            failed = forecast == nil
        }
    }
}
#endif
