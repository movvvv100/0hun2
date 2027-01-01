import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI
import UserNotifications

/// 서버 /v1/ask 의 답. 필드를 바꿀 때는 server/ask.py 와 함께 바꾼다.
struct AgentReply: Decodable {
    struct Intent: Decodable {
        let minMinutes: Int?
        let maxMinutes: Int?
        let maxWalkMinutes: Int?
        let minimumStay: Int?
        let maxRoundWalk: Int?
        let budgetKrw: Int?
        let quiet: Bool
        let kind: String
        let excludesCafe: Bool
        let keywords: [String]
        /// 이어서 들르는 코스를 원하면 그 목적 두셋
        let course: [String]?
        /// 문장에서 말한 취향 (애니, 캐릭터 등)
        let tastes: [String]?
        /// 못 먹거나 싫다고 한 음식
        let avoid: [String]?
    }
    struct Pick: Decodable, Identifiable, Equatable {
        let id: String
        let name: String
        let kind: String
        let lat: Double
        let lon: Double
        let address: String?
        /// 지금 있는 곳에서(코스의 둘째 곳이면 첫 곳에서) 걸어가는 시간
        let walkMinutes: Int
        /// 여기서 처음 출발점으로 돌아가는 시간
        let backMinutes: Int
        let stayMinutes: Int?
        let hoursToday: String?
        let hoursSource: String?
        let hoursChecked: String?
        let lastOrder: String?
        let open: Bool?
        let reason: String
        /// 셋 중에서 이곳이 어떤 선택인지 (추천, 가장 가까워요 등)
        let label: String
        /// 팝업이면 끝나는 날, 예약 안내, 기간을 확인한 글
        let until: String?
        let booking: String?
        let source: String?

        var sourceURL: URL? { source.flatMap { URL(string: $0) } }
        var isPopup: Bool { kind == "popup" }
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        /// 앱 목록에서 쓰는 번호
        var placeID: String { "server-\(id)" }
        var memoryPlace: MemoryPlace { .server(id: id, name: name, address: address) }
    }
    struct Course: Decodable {
        let stops: [Pick]
        let totalMinutes: Int
    }
    struct Way: Decodable {
        let label: String
        let say: String
    }
    /// 문장에서 말했지만 지금 출발점에서는 걸어갈 수 없는 동네
    struct Elsewhere: Decodable {
        let name: String
        let lat: Double
        let lon: Double
    }
    struct Step: Decodable {
        let tool: String
        let result: String
        let count: Int?
        var elapsedMs: Int? = nil
        var toolMs: Int? = nil
        var returnedError: Bool? = nil
    }

    let status: String
    let messageCode: String?
    /// "ai" 또는 "rules"
    let by: String?
    /// 서버에 AI가 연결되어 있는지. 그러면 규칙으로 먼저 받은 답을 AI에게 한 번 더 물어본다.
    let aiReady: Bool
    let intent: Intent
    let radius: Int
    let excluded: [String]
    let picks: [Pick]
    let course: Course?
    /// 찾던 것이 이 동네에 없을 때 알리는 말
    let note: String?
    let answered: Bool?       // note가 화면에 있는 곳에 대한 질문의 답일 때
    /// 추천을 바꿀 말이 아니었다("고마워", "두 번째는 언제까지야?"). 화면의 목록을 그대로 두고 note만 보여 준다.
    let hold: Bool?
    /// 방금 물어본 곳의 id. 다음에 "거기"라고 하면 이곳이다.
    let about: String?
    /// "두 번째로 할게"라고 한 곳의 id. 바로 길 안내를 시작한다.
    let go: String?
    /// "다음은?"이라고 했을 때. 코스의 다음 장소로 안내한다.
    let next: Bool?
    /// "취소"라고 했을 때. 가던 길 안내를 멈춘다.
    let stop: Bool?
    let elsewhere: Elsewhere?
    let ways: [Way]?          // 갈 곳이 없을 때 눌러서 보낼 말
    /// 상황이 바뀌어 달라진 것
    let changes: [String]
    let weather: String?
    let trace: [Step]

    var isFromAI: Bool { by == "ai" }
    /// 지도에 번호로 표시할 곳
    var places: [Pick] { (course?.stops ?? []) + picks }
}

/// 버튼 하나로 말하는 상황 변화
enum SituationEvent: String {
    case closed, other, closer, rain, refresh
    case lessTime = "less_time"

    static let buttons: [SituationEvent] = [.closed, .lessTime, .closer, .rain, .other]

    var title: String {
        switch self {
        case .closed: return "문 닫았어요"
        case .lessTime: return "시간이 줄었어요"
        case .closer: return "더 가까운 곳"
        case .rain: return "비가 와요"
        case .other: return "다른 곳"
        case .refresh: return "다시 찾기"
        }
    }
    var symbol: String {
        switch self {
        case .closed: return "door.left.hand.closed"
        case .lessTime: return "clock.badge.exclamationmark"
        case .closer: return "figure.walk"
        case .rain: return "cloud.rain"
        case .other: return "arrow.triangle.2.circlepath"
        case .refresh: return "arrow.clockwise"
        }
    }
}

/// 가기로 한 곳
struct Going: Equatable {
    let pick: AgentReply.Pick
    /// 이때 그곳에서 나와야 늦지 않는다. 시간을 정하지 않았으면 nil
    var leaveBy: Date?
    /// 코스에서 남은 장소. 들를 순서대로
    var rest: [AgentReply.Pick] = []
    var startedAt = Date()
    let visitID = UUID()

    var next: AgentReply.Pick? { rest.first }
}

/// 상황을 서버에 보내고 답을 보관한다. 규칙으로 고른 답을 바로 보여 주고, AI가 연결되어 있으면 AI가 고른 답으로 바꾼다.
@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var isAsking = false
    /// 먼저 고른 곳을 보여 준 채로 AI의 답을 기다리는 중
    @Published private(set) var isThinking = false
    @Published private(set) var reply: AgentReply?
    @Published private(set) var previousReply: AgentReply?
    @Published private(set) var isUnreachable = false
    @Published private(set) var going: Going?
    /// 새로 물은 것에 답이 올 때마다 바뀐다. 목록을 맨 위로 올리는 데 쓴다.
    @Published private(set) var answerID = UUID()
    /// 목록은 그대로이고 말로 답했을 때 새 값이 된다. 화면은 답이 보이게 맨 위로 올린다.
    @Published private(set) var noteID = UUID()
    /// 목록을 바꾸지 않고 말로만 한 답
    struct Spoken: Equatable { let text: String; let isAnswer: Bool }
    @Published private(set) var spoken: Spoken?
    /// 방금 물어본 곳
    private var focusID: String?
    private var lastCenter: CLLocationCoordinate2D?
    /// 답을 받은 시각. 코스에서 몇 시에 도착하는지 셈하는 데 쓴다.
    @Published private(set) var answeredAt = Date()
    /// 돌아와야 하는 시각. 다시 물을 때 남은 시간을 저절로 줄이는 데 쓴다.
    @Published private(set) var deadline: Date?
    /// 걸어가는 실제 길. Apple 지도에서 받지 못하면 nil
    @Published private(set) var route: MKRoute?
    /// 가게 앞까지 갔다가 다시 찾는 중이면 그 자리. 처음 출발점이면 nil
    @Published private(set) var here: Here?
    /// 이 답이 맞는 조건. 사용자가 조건을 직접 바꾸면 달라진다.
    private(set) var appliedIntent: VisitIntent?
    private(set) var appliedRadius: Int?
    private var deadlineMinutes: Int?
    private var token = UUID()
    /// 서버에 닿지 못했을 때 같은 질문을 다시 보낸다
    private var again: (() async -> Void)?

    struct Here: Encodable, Equatable {
        let lat: Double
        let lon: Double
        let name: String
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    }

    static let bufferMinutes = 7
    private static let noticeIDs = ["leave-soon", "leave-now"]

    func reset() {
        token = UUID()
        isAsking = false
        isThinking = false
        isUnreachable = false
        previousReply = nil
        reply = nil
        spoken = nil
        focusID = nil
        again = nil
        appliedIntent = nil
        appliedRadius = nil
        deadline = nil
        deadlineMinutes = nil
        here = nil
        stopGoing()
    }

    #if DEBUG
    /// 서버가 꺼졌을 때의 화면을 찍는 데 쓴다.
    func showUnreachable() {
        reset()
        isUnreachable = true
    }
    #endif

    func retry() {
        guard let again, !isAsking else { return }
        Task { await again() }
    }

    struct Question {
        var text = ""
        var event: SituationEvent?
        var target: String?
        /// 결과를 본 뒤에 하는 말인지. 처음 하는 말이면 앞의 조건을 보내지 않는다.
        var isFollowUp = false
    }

    func ask(_ question: Question, center: CLLocationCoordinate2D, intent: VisitIntent, radius: Int, skippedIDs: [String],
             apply: @escaping (AgentReply, VisitIntent) -> Void) async {
        token = UUID()
        let mine = token
        again = { [weak self] in
            await self?.ask(question, center: center, intent: intent, radius: radius, skippedIDs: skippedIDs, apply: apply)
        }
        isAsking = true
        isThinking = false
        isUnreachable = false
        lastCenter = center

        let limit = intent.hasTimeLimit ? intent.maxMinutes : nil
        if limit != deadlineMinutes {
            deadline = limit.map { Date().addingTimeInterval(Double($0) * 60) }
            deadlineMinutes = limit
        }
        var remaining = limit
        var spent = 0
        if let limit, let deadline {
            let left = max(1, Int((deadline.timeIntervalSinceNow / 60).rounded(.up)))
            if limit - left >= 3 {
                spent = limit - left
                remaining = left
            }
        }

        var body = Body(text: String(question.text.prefix(300)), lat: center.latitude, lon: center.longitude)
        if question.isFollowUp {
            // 문이 닫혔다고 했거나 도착했을 만큼 시간이 지났으면, 처음 출발점이 아니라 그 가게 앞에서부터 찾는다.
            if let going, question.event == .closed || Date().timeIntervalSince(going.startedAt) > Double(going.pick.walkMinutes) * 45 {
                here = Here(lat: going.pick.lat, lon: going.pick.lon, name: going.pick.name)
            }
            body.here = here
            body.before = Body.Before(minMinutes: spent > 0 ? nil : intent.minMinutes, maxMinutes: remaining, maxWalkMinutes: intent.maxWalkMinutes,
                                      minimumStay: intent.minimumStay, maxRoundWalk: intent.maxRoundWalk, budgetKrw: intent.budgetKRW, quiet: intent.quiet,
                                      kind: intent.kind.rawValue, excludesCafe: intent.excludesCafe, radiusM: radius, keywords: intent.keywords,
                                      course: intent.kind == appliedIntent?.kind ? reply?.intent.course : nil, tastes: reply?.intent.tastes, avoid: reply?.intent.avoid,
                                      excludePlaceIds: skippedIDs.compactMap { FoundPlace.serverID(from: $0) })
            body.shown = (reply?.places ?? []).map { Body.Shown(id: $0.id, name: $0.name) }
            body.event = question.event?.rawValue
            body.target = question.target ?? (question.event == .closed || question.event == nil ? going?.pick.id ?? focusID : nil)
            body.spentMinutes = spent
        } else {
            // 문장을 읽은 값에서 달라진 것만 '사용자가 직접 고른 것'으로 보고 그대로 지킨다.
            var parsed = VisitIntent()
            IntentParser.apply(question.text, to: &parsed)
            body.fixedMinutes = intent.maxMinutes != parsed.maxMinutes && intent.hasTimeLimit ? intent.maxMinutes : nil
            body.fixedKind = intent.kind != parsed.kind ? intent.kind.rawValue : nil
        }

        body.mode = "fast"
        let sentAt = Date()
        var first = await Self.send(body, timeout: 14)
        // 와이파이가 바뀌는 순간처럼 바로 끊긴 것은 한 번 더 보내 본다.
        if first == nil, token == mine, Date().timeIntervalSince(sentAt) < 3 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard token == mine else { return }
            first = await Self.send(body, timeout: 14)
        }
        // 처음 가 보는 동네는 서버가 가게 목록을 받는 데 시간이 걸린다.
        var tries = 0
        while token == mine, tries < 8, let waiting = first, waiting.status == "unavailable", waiting.messageCode == "STILL_LOADING" {
            tries += 1
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard token == mine else { return }
            first = await Self.send(body, timeout: 14)
        }
        guard token == mine else { return }
        isAsking = false
        guard let quick = first else {
            isUnreachable = true
            return
        }
        // 규칙 답과 뒤늦게 도착한 AI 답 모두 같은 이전 추천과 비교한다.
        let baseline = question.isFollowUp ? reply : nil
        accept(quick, over: intent, sent: remaining, baseline: baseline, isFollowUp: question.isFollowUp, apply: apply)

        guard quick.aiReady, quick.answered != true, quick.status != "unavailable" else { return }
        isThinking = true
        body.mode = "ai"
        let answer = await Self.send(body, timeout: 60)
        guard token == mine else { return }
        isThinking = false
        if let answer, answer.isFromAI {
            accept(answer, over: intent, sent: remaining, baseline: baseline, isFollowUp: question.isFollowUp, apply: apply)
        }
    }

    private func accept(_ answer: AgentReply, over current: VisitIntent, sent: Int?, baseline: AgentReply?, isFollowUp: Bool, apply: (AgentReply, VisitIntent) -> Void) {
        // AI가 고른 목록이 떠 있는데 규칙으로 다시 고른 것으로 바꾸거나, 가던 길 안내를 끊지 않는다.
        if answer.hold == true, isFollowUp, let kept = reply, !kept.places.isEmpty || going != nil {
            spoken = answer.note.map { Spoken(text: $0, isAnswer: answer.answered == true) }
            focusID = answer.about ?? answer.go ?? focusID
            noteID = UUID()
            if answer.stop == true { stopGoing() }
            if answer.next == true, let center = lastCenter {
                if going?.next != nil {
                    goNext()
                } else if going == nil, let course = kept.course {
                    go(on: course, from: center)
                } else {
                    spoken = Spoken(text: "코스의 마지막 장소예요.", isAnswer: true)
                }
            }
            if let id = answer.go, let center = lastCenter {
                if let course = kept.course, course.stops.first?.id == id {
                    go(on: course, from: center)
                } else if let pick = kept.places.first(where: { $0.id == id }) {
                    go(to: pick, from: center)
                }
                spoken = nil
            }
            return
        }
        var next = current
        next.minMinutes = answer.intent.minMinutes
        next.maxWalkMinutes = answer.intent.maxWalkMinutes
        next.minimumStay = answer.intent.minimumStay
        next.maxRoundWalk = answer.intent.maxRoundWalk
        next.maxMinutes = answer.intent.maxMinutes ?? VisitIntent.noTimeLimit
        next.kind = VisitKind(rawValue: answer.intent.kind) ?? current.kind
        next.keywords = answer.intent.keywords
        // 처음 하는 말에는 사용자가 화면에서 고른 예산과 분위기를 보내지 않았으므로 지우지 않는다.
        next.budgetKRW = answer.intent.budgetKrw ?? (isFollowUp ? nil : current.budgetKRW)
        next.quiet = answer.intent.quiet || (!isFollowUp && current.quiet)
        next.excludesCafe = answer.intent.excludesCafe || (!isFollowUp && current.excludesCafe)
        if answer.intent.maxMinutes != sent || deadline == nil {
            deadline = answer.intent.maxMinutes.map { Date().addingTimeInterval(Double($0) * 60) }
        }
        deadlineMinutes = answer.intent.maxMinutes
        if answer.status != "unavailable" { stopGoing() }
        previousReply = baseline
        reply = answer
        spoken = nil
        if let id = focusID, !answer.places.contains(where: { $0.id == id }) { focusID = nil }          // 새 목록에도 있으면 "거기"는 그대로 그곳이다
        answeredAt = Date()
        if !answer.isFromAI { answerID = UUID() }
        appliedIntent = next
        appliedRadius = answer.radius
        apply(answer, next)
    }

    // MARK: - 가기로 했을 때

    func go(to pick: AgentReply.Pick, from origin: CLLocationCoordinate2D) {
        start(Going(pick: pick, leaveBy: lastLeave(from: pick)), from: here?.coordinate ?? origin)
    }

    func go(on course: AgentReply.Course, from origin: CLLocationCoordinate2D) {
        guard let first = course.stops.first else { return }
        let leaveBy = Date().addingTimeInterval(Double(first.walkMinutes + (first.stayMinutes ?? 40)) * 60)
        start(Going(pick: first, leaveBy: leaveBy, rest: Array(course.stops.dropFirst())), from: here?.coordinate ?? origin)
    }

    /// 코스의 다음 장소로
    func goNext() {
        guard let done = going, let next = done.next else { return }
        here = Here(lat: done.pick.lat, lon: done.pick.lon, name: done.pick.name)
        let planned = Date().addingTimeInterval(Double(next.walkMinutes + (next.stayMinutes ?? 40)) * 60)
        let rest = Array(done.rest.dropFirst())
        // 뒤에 갈 곳이 남았으면 계획한 만큼만 머물고, 마지막이면 돌아갈 시각까지 있어도 된다.
        start(Going(pick: next, leaveBy: rest.isEmpty ? lastLeave(from: next) ?? planned : planned, rest: rest), from: done.pick.coordinate)
    }

    func stopGoing() {
        going = nil
        route = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Self.noticeIDs)
    }

    /// 돌아가는 길과 여유 시간을 빼고, 여기서 나서야 하는 마지막 시각
    private func lastLeave(from pick: AgentReply.Pick, walking: Int? = nil) -> Date? {
        deadline.map { $0.addingTimeInterval(-Double((walking ?? pick.backMinutes) + Self.bufferMinutes) * 60) }
    }

    private func start(_ new: Going, from start: CLLocationCoordinate2D) {
        token = UUID()          // 가기로 한 뒤에 AI의 답이 와서 목록이 바뀌지 않게 한다
        isAsking = false
        isThinking = false
        stopGoing()
        spoken = nil
        going = new
        answerID = UUID()
        Task {
            await findRoute(for: new, from: start)
            if let going, going.pick == new.pick { await schedule(going) }
        }
    }

    /// 실제 길과 걸리는 시간을 받아, 어림한 것보다 오래 걸리면 나설 시각을 앞당긴다.
    private func findRoute(for target: Going, from start: CLLocationCoordinate2D) async {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: target.pick.coordinate))
        request.transportType = .walking
        guard let found = try? await MKDirections(request: request).calculate().routes.first, going?.pick == target.pick else { return }
        route = found
        let minutes = routeMinutes ?? 0
        if here == nil, target.next == nil, minutes > target.pick.backMinutes { going?.leaveBy = lastLeave(from: target.pick, walking: minutes) }
    }

    var routeMinutes: Int? { route.map { max(1, Int(($0.expectedTravelTime / 60).rounded(.up))) } }

    private func schedule(_ target: Going) async {
        guard let leaveBy = target.leaveBy else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "demo") { return }       // 화면을 찍을 때 허락 창이 가리지 않게
        #endif
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        guard allowed, going == target else { return }
        for (id, date, title) in [(Self.noticeIDs[0], leaveBy.addingTimeInterval(-300), "5분 뒤에 나서야 해요"), (Self.noticeIDs[1], leaveBy, "지금 나서야 해요")] {
            let wait = date.timeIntervalSinceNow
            guard wait > 20, going == target else { continue }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = target.next.map { "다음은 \($0.name), 걸어서 약 \($0.walkMinutes)분이에요." } ?? "\(target.pick.name)에서 돌아가는 데 약 \(target.pick.backMinutes)분 걸려요."
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
        // 예약하는 사이에 그만뒀으면 알림도 지운다.
        if going != target { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Self.noticeIDs) }
    }

    // MARK: - 서버

    private struct Body: Encodable {
        struct Before: Encodable {
            let minMinutes: Int?
            let maxMinutes: Int?
            let maxWalkMinutes: Int?
            let minimumStay: Int?
            let maxRoundWalk: Int?
            let budgetKrw: Int?
            let quiet: Bool
            let kind: String
            let excludesCafe: Bool
            let radiusM: Int
            let keywords: [String]
            let course: [String]?
            let tastes: [String]?
            let avoid: [String]?
            let excludePlaceIds: [String]
        }
        struct Shown: Encodable {
            let id: String
            let name: String
        }

        var text: String
        var lat: Double
        var lon: Double
        var mode = "fast"
        var fixedMinutes: Int?
        var fixedKind: String?
        var before: Before?
        var shown: [Shown] = []
        var event: String?
        var target: String?
        var spentMinutes = 0
        var here: Here?

        enum CodingKeys: String, CodingKey {
            case text, lat, lon, mode, fixedMinutes, fixedKind, before, shown, event, target, spentMinutes, here
        }

        // fixed 둘은 값이 없어도 null로 보내야 한다.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(text, forKey: .text)
            try container.encode(lat, forKey: .lat)
            try container.encode(lon, forKey: .lon)
            try container.encode(mode, forKey: .mode)
            try container.encode(fixedMinutes, forKey: .fixedMinutes)
            try container.encode(fixedKind, forKey: .fixedKind)
            try container.encodeIfPresent(before, forKey: .before)
            try container.encode(shown, forKey: .shown)
            try container.encodeIfPresent(event, forKey: .event)
            try container.encodeIfPresent(target, forKey: .target)
            try container.encode(spentMinutes, forKey: .spentMinutes)
            try container.encodeIfPresent(here, forKey: .here)
        }
    }

    /// 같은 장소·취향·제외 조건에서 한 곳만 다녀오는 경우를 미리 본다.
    func timeMapInput(origin: CLLocationCoordinate2D, name: String, intent: VisitIntent,
                      radius: Int, skipped: [String]) -> TimeMapInput? {
        guard let base = ServerConfig.base else { return nil }
        let original = intent.hasTimeLimit ? intent.maxMinutes : nil
        var body = Body(text: "", lat: origin.latitude, lon: origin.longitude)
        body.event = "refresh"
        body.here = here
        body.before = Body.Before(minMinutes: nil, maxMinutes: original, maxWalkMinutes: intent.maxWalkMinutes,
                                  minimumStay: intent.minimumStay, maxRoundWalk: intent.maxRoundWalk,
                                  budgetKrw: intent.budgetKRW, quiet: intent.quiet, kind: intent.kind.rawValue,
                                  excludesCafe: intent.excludesCafe, radiusM: radius, keywords: intent.keywords,
                                  course: nil, tastes: reply?.intent.tastes, avoid: reply?.intent.avoid,
                                  excludePlaceIds: skipped.compactMap { FoundPlace.serverID(from: $0) })
        var request = URLRequest(url: base.appendingPathComponent("v1/time-map"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 16)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try? encoder.encode(body)
        let initial = deadline.map { max(1, Int(ceil($0.timeIntervalSinceNow / 60))) } ?? original ?? 60
        return TimeMapInput(request: request, start: here?.coordinate ?? origin, home: origin, originName: name,
                            purpose: intent.kind.title, radius: radius, initial: initial, original: original,
                            fixedWalk: intent.maxWalkMinutes, initialStay: intent.minimumStay ?? 0,
                            roundWalk: intent.maxRoundWalk, separateStart: here != nil)
    }

    /// AI가 늦게 응답해도 원래 복귀 시각을 지나도록 타임라인을 밀지 않는다.
    var timelineStart: Date {
        guard let deadline, let minutes = reply?.intent.maxMinutes else { return answeredAt }
        return min(answeredAt, deadline.addingTimeInterval(-Double(minutes) * 60))
    }

    struct Reading: Decodable {
        let understood: Bool
        let summary: String
    }

    /// 적는 동안 서버가 무엇으로 이해했는지 묻는다. 서버가 없으면 nil이고, 그때는 앱 안의 규칙이 대신한다.
    static func read(_ text: String) async -> Reading? {
        guard let base = ServerConfig.base else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("v1/understand"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["text": text])
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Reading.self, from: data)
    }

    private static func send(_ body: Body, timeout: TimeInterval) async -> AgentReply? {
        guard let base = ServerConfig.base else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("v1/ask"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try? encoder.encode(body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(AgentReply.self, from: data)
    }
}

enum MapLinks {
    /// Apple 지도 도보 길찾기. 출발지를 주지 않으면 지금 있는 곳에서 출발한다.
    static func walking(to end: CLLocationCoordinate2D) -> URL? {
        var parts = URLComponents(string: "https://maps.apple.com/")
        parts?.queryItems = [URLQueryItem(name: "daddr", value: "\(end.latitude),\(end.longitude)"), URLQueryItem(name: "dirflg", value: "w")]
        return parts?.url
    }

    /// 요즘 분위기와 줄을 직접 보도록 인스타그램 검색을 연다. 앱에서 글을 가져오지는 않는다.
    static func instagram(name: String) -> URL? {
        var parts = URLComponents(string: "https://www.instagram.com/explore/search/keyword/")
        parts?.queryItems = [URLQueryItem(name: "q", value: name)]
        return parts?.url
    }

    /// 영업시간과 가격을 직접 확인하도록 네이버 지도 검색을 연다.
    static func info(name: String, address: String?) -> URL? {
        let words = (address ?? "").split(separator: " ").filter { $0 != "대한민국" && !$0.contains(",") && Int($0) == nil }
        let query = "\(words.prefix(2).joined(separator: " ")) \(name)".trimmingCharacters(in: .whitespaces)
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) else { return nil }
        return URL(string: "https://map.naver.com/p/search/\(encoded)")
    }
}

/// 결과 맨 위에 놓는 추천. 고른 곳과 이유, 바뀐 점, 가기로 한 곳을 보여 준다.
struct AgentPicksView: View {
    @ObservedObject var agent: AgentStore
    @ObservedObject var memory: VisitMemoryStore
    @State private var pendingVisit: Going?
    @State private var confirmVisit = false
    let onEvent: (SituationEvent, String?) -> Void
    let onSay: (String) -> Void
    let onMove: (AgentReply.Elsewhere) -> Void
    let origin: CLLocationCoordinate2D
    let originName: String

    @Environment(\.openURL) private var openURL
    private let muted = Color.white.opacity(0.66)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let going = agent.going {
                if agent.isAsking { progress("확인하고 있어요") }
                spokenRow
                goingCard(going)
            } else {
                if agent.isAsking { progress("상황에 맞는 곳을 고르고 있어요") }
                if let reply = agent.reply {
                    VStack(alignment: .leading, spacing: 10) { picksSection(reply) }
                        .opacity(agent.isAsking ? 0.45 : 1)          // 새로 고르는 동안 앞의 답은 흐리게
                }
                if agent.isUnreachable {
                    hint("추천 서버에 연결하지 못했어요. 서버가 켜져 있고 같은 와이파이인지 확인해 주세요. 그동안 아래 목록에서 고를 수 있어요.")
                    button("다시 연결하기", isMain: true) { agent.retry() }
                }
            }
        }
        .animation(nil, value: agent.isAsking)          // 글자가 겹쳐 보이지 않게 바로 바꾼다
        .confirmationDialog("다녀온 곳을 기록할까요?", isPresented: $confirmVisit, titleVisibility: .visible, presenting: pendingVisit) { target in
            Button("다녀왔어요 · 좋았어요") { recordVisit(target, feedback: .good) }
            Button("다녀왔어요 · 아쉬웠어요") { recordVisit(target, feedback: .notGood) }
            Button("다녀왔어요 · 평가 없이") { recordVisit(target, feedback: .unrated) }
            Button("취소", role: .cancel) {}
        } message: { target in
            Text("\(target.pick.name) · 실제 방문 후 직접 남겨 주세요.")
        }
    }

    // MARK: - 추천

    /// 서버가 기억하고 있는 조건. 누르면 그 조건을 푸는 말을 대신 보낸다.
    private func remembered(_ intent: AgentReply.Intent) -> [(label: String, say: String)] {
        var out = (intent.avoid ?? []).map { (label: "\($0) 빼기", say: "\($0)도 괜찮아") }
        if let stay = intent.minimumStay { out.append((label: "최소 체류 \(stay)분", say: "최소 체류 해제")) }
        if let round = intent.maxRoundWalk { out.append((label: "왕복 도보 \(round)분 이내", say: "왕복 한도 해제")) }
        if let walk = intent.maxWalkMinutes { out.append((label: "편도 \(walk)분 이내", say: "멀어도 괜찮아")) }
        if let budget = intent.budgetKrw { out.append((label: "\(budget.formatted())원", say: "예산은 상관없어")) }
        if let menu = intent.keywords.first, isSinglePlace(intent) { out.append((label: "\(menu) 찾기", say: "메뉴는 상관없어")) }
        return out
    }

    /// 코스에서는 찾는 말이 여러 곳에 걸쳐 있어 따로 풀지 않는다.
    private func isSinglePlace(_ intent: AgentReply.Intent) -> Bool { intent.course == nil }

    @ViewBuilder
    private func rememberedRow(_ intent: AgentReply.Intent) -> some View {
        let items = remembered(intent)
        if !items.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(items, id: \.label) { item in
                        Button { onSay(item.say) } label: {
                            HStack(spacing: 5) {
                                Text(item.label).font(.system(size: 12, weight: .semibold))
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(muted)
                            }
                            .foregroundStyle(.white).padding(.horizontal, 12).frame(height: 32).background(Color.white.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain).disabled(agent.isAsking).accessibilityLabel("\(item.label) 조건 풀기")
                    }
                }
            }
        }
    }

    /// "성수에서 2시간"이라고 했는데 출발점이 용산일 때. 멋대로 옮기지 않고 묻는다.
    private func moveRow(_ place: AgentReply.Elsewhere) -> some View {
        Button { onMove(place) } label: {
            HStack(spacing: 10) {
                Image(systemName: "location.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(place.name)으로 옮겨서 찾기").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text("지금은 \(originName) 주변을 보여 드리고 있어요").font(.system(size: 12)).foregroundStyle(muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.teal)
            }
            .padding(13).background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).disabled(agent.isAsking)
    }

    /// 갈 곳이 없을 때 무엇을 바꾸면 되는지. 누르면 그대로 말한 것과 같다.
    @ViewBuilder
    private func waysRow(_ ways: [AgentReply.Way]) -> some View {
        ForEach(ways, id: \.say) { way in
            Button { onSay(way.say) } label: {
                HStack {
                    Text(way.label).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.teal)
                }
                .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 46).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain).disabled(agent.isAsking)
        }
    }

    @ViewBuilder
    private func picksSection(_ reply: AgentReply) -> some View {
        if let place = reply.elsewhere, place.name != originName { moveRow(place) }
        if !reply.changes.isEmpty || (agent.previousReply != nil && agent.previousReply?.intent.maxMinutes != reply.intent.maxMinutes) {
            changesCard(reply)
        }
        spokenRow
        if let note = reply.note {
            if reply.answered == true { answer(note) } else { hint(note) }
        }
        rememberedRow(reply.intent)
        if reply.status == "unavailable" {
            hint(reply.messageCode == "STILL_LOADING" ? "이 동네 가게 목록을 아직 받고 있어요. 잠시 뒤 다시 눌러 주세요." : "가게 목록을 불러오지 못했어요. Mac의 서버 화면을 확인해 주세요.")
        } else if let course = reply.course {
            heading(reply)
            courseCard(course)
            if !reply.picks.isEmpty {
                Text("한 곳만 간다면").font(.system(size: 13, weight: .bold)).foregroundStyle(.white).padding(.top, 6)
                ForEach(Array(reply.picks.enumerated()), id: \.element.id) { index, pick in
                    pickCard(pick, number: course.stops.count + index + 1, showsLabel: false)
                }
            }
        } else if reply.picks.isEmpty {
            if agent.isThinking { progress("AI가 다른 방법으로 찾아보고 있어요") }
            waysRow(reply.ways ?? [])
            if reply.note == nil { hint("지금 조건에 맞으면서 열려 있을 만한 곳을 찾지 못했어요. 시간이나 목적을 바꿔 보세요.") }
        } else {
            heading(reply)
            ForEach(Array(reply.picks.enumerated()), id: \.element.id) { index, pick in
                pickCard(pick, number: index + 1)
            }
        }
        if !reply.trace.isEmpty {
            AgentProcessView(reply: reply)
                .id(reply.trace.map { "\($0.tool)|\($0.result)|\($0.count ?? -1)|\($0.elapsedMs ?? -1)|\($0.returnedError ?? false)" }.joined(separator: ";") + (reply.by ?? ""))
        } else if reply.messageCode == "AI_ERROR" {
            hint("AI가 도구 실행을 기록하지 못했어요. 규칙 기반 결과를 확인해 주세요.")
        }
    }

    private func heading(_ reply: AgentReply) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            headline(reply)
            if agent.isThinking { progress("AI가 한 번 더 살펴보고 있어요") }
        }
    }

    private func headline(_ reply: AgentReply) -> some View {
        HStack(spacing: 6) {
            Label(reply.isFromAI ? "AI가 고른 곳" : "지금 상황에 맞는 곳", systemImage: reply.isFromAI ? "sparkles" : "checkmark.circle.fill")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(.teal)
            Spacer()
            if let weather = reply.weather { Text(weather).font(.system(size: 11)).foregroundStyle(muted) }
        }
    }

    private func courseCard(_ course: AgentReply.Course) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("모두 \(VisitIntent.durationText(course.totalMinutes))").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Spacer()
                Button { agent.go(on: course, from: origin) } label: {
                    Text("이 코스로 갈게요").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 16).frame(height: 38).background(Color.teal, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 8)
            if let last = course.stops.last, course.stops.allSatisfy({ $0.stayMinutes != nil }),
               let trip = Journey(legs: course.stops.map { ($0.walkMinutes, $0.stayMinutes ?? 0) },
                                  back: last.backMinutes, budget: agent.reply?.intent.maxMinutes ?? course.totalMinutes,
                                  buffer: AgentStore.bufferMinutes) {
                JourneyBar(journey: trip, start: agent.timelineStart, multiple: true).padding(.bottom, 10)
            }
            ForEach(Array(course.stops.enumerated()), id: \.element.id) { index, stop in
                HStack(alignment: .top, spacing: 11) {
                    VStack(spacing: 0) {
                        Text("\(index + 1)").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(.black)
                            .frame(width: 30, height: 30).background(Color.teal, in: Circle())
                        Rectangle().fill(Color.teal.opacity(0.4)).frame(width: 2).frame(minHeight: 26)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(stop.name).font(.system(size: 16, weight: .bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            clock(arrival(at: index, in: course))
                            MemoryBookmark(store: memory, place: stop.memoryPlace)
                        }
                        MemoryHint(store: memory, id: stop.placeID)
                        Text(stop.reason).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                        facts(stop)
                        links(stop, canSkip: true)
                    }
                    .padding(.top, 5).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 11) {
                Image(systemName: "flag.checkered").font(.system(size: 13)).foregroundStyle(.white).frame(width: 30, height: 30).background(Color.white.opacity(0.14), in: Circle())
                Text("\(originName)까지 걸어서 \(course.stops.last?.backMinutes ?? 0)분").font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.85))
                Spacer(minLength: 0)
                clock(arrival(at: course.stops.count, in: course))
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.teal.opacity(0.6), lineWidth: 1))
    }

    /// 코스의 index번째 곳에 닿는 시각. 마지막 다음은 처음 자리로 돌아온 시각이다.
    private func arrival(at index: Int, in course: AgentReply.Course) -> Date {
        var minutes = 0
        for stop in course.stops.prefix(index) { minutes += stop.walkMinutes + (stop.stayMinutes ?? 0) }
        minutes += index < course.stops.count ? course.stops[index].walkMinutes : (course.stops.last?.backMinutes ?? 0)
        return agent.answeredAt.addingTimeInterval(Double(minutes) * 60)
    }

    private func clock(_ date: Date) -> some View {
        Text(date.formatted(date: .omitted, time: .shortened)).font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(.teal).fixedSize()
    }

    /// 끝나는 날과 예약 안내. 팝업에만 있다.
    @ViewBuilder
    private func facts(_ pick: AgentReply.Pick) -> some View {
        if let until = pick.until { Text("\(until) 열려요").font(.system(size: 12, weight: .semibold)).foregroundStyle(.teal) }
        if let booking = pick.booking { Text(booking).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
    }

    /// 가기 전에 직접 확인하는 곳
    private func links(_ pick: AgentReply.Pick, canSkip: Bool = false) -> some View {
        HStack(spacing: 14) {
            link("인스타", MapLinks.instagram(name: pick.name))
            link("지도", MapLinks.info(name: pick.name, address: pick.address))
            if pick.isPopup { link("안내 글", pick.sourceURL) }
            if canSkip { textButton("못 가요") { onEvent(.closed, pick.id) }.disabled(agent.isAsking) }
        }
    }

    @ViewBuilder
    private func link(_ title: String, _ url: URL?) -> some View {
        if let url {
            textButton(title) { openURL(url) }
        }
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .medium)).underline().foregroundStyle(Color.white.opacity(0.78)).frame(minWidth: 30, minHeight: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pickCard(_ pick: AgentReply.Pick, number: Int, showsLabel: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 11) {
                Text("\(number)").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(number == 1 ? Color.black : Color.white)
                    .frame(width: 30, height: 30).background(number == 1 ? Color.teal : Color.white.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    if showsLabel { Text(pick.label).font(.system(size: 11, weight: .bold)).foregroundStyle(.teal) }
                    Text(pick.name).font(.system(size: 16, weight: .bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                    MemoryHint(store: memory, id: pick.placeID)
                    Text(pick.reason).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                    if pick.open == true {
                        Text(pick.hoursToday.map { "영업시간표 · \($0)" } ?? "영업시간표 기준 영업")
                            .font(.caption).foregroundStyle(muted)
                        if let order = pick.lastOrder { Text("주문 마감 \(order)").font(.caption).foregroundStyle(.orange) }
                        if let date = pick.hoursChecked, let raw = pick.hoursSource, let url = URL(string: raw), url.scheme == "https" {
                            Link("공식 영업시간표 · \(date) 확인 ↗", destination: url).font(.caption)
                        }
                    } else {
                        Text(pick.open == false ? "영업시간표 기준 영업 종료" : "영업시간 미확인 · 방문 전 확인하세요")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    facts(pick)
                    links(pick)
                }
                Spacer(minLength: 0)
                MemoryBookmark(store: memory, place: pick.memoryPlace)
            }
            if let stay = pick.stayMinutes, let budget = agent.reply?.intent.maxMinutes,
               let trip = Journey(legs: [(pick.walkMinutes, stay)], back: pick.backMinutes,
                                  budget: budget, buffer: AgentStore.bufferMinutes) {
                JourneyBar(journey: trip, start: agent.timelineStart)
            }
            HStack(spacing: 8) {
                button("여기로 갈게요", isMain: number == 1) { agent.go(to: pick, from: origin) }
                button("못 가요") { onEvent(.closed, pick.id) }
            }
        }
        .padding(12)
        .background(Color.white.opacity(number == 1 ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(number == 1 ? Color.teal.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
    }

    private func changesCard(_ reply: AgentReply) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("바뀐 상황에 맞춰 다시 골랐어요").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            if let before = agent.previousReply { ReplanComparison(before: before, after: reply) }
            if !reply.changes.isEmpty {
                Text(reply.changes.joined(separator: "\n")).font(.system(size: 13)).lineSpacing(2).foregroundStyle(Color.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.teal.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 가는 중

    private func recordVisit(_ target: Going, feedback: VisitFeedback) {
        // 화면에서 다른 장소로 바뀌거나 이미 기록한 방문이면 이전 선택을 적용하지 않는다.
        guard agent.going?.visitID == target.visitID else { return }
        let purpose = agent.reply.flatMap { VisitKind(rawValue: $0.intent.kind) }?.title ?? "장소 방문"
        memory.record(id: target.visitID, place: target.pick.memoryPlace, purpose: purpose, feedback: feedback)
    }

    private func goingCard(_ going: Going) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(going.pick.name).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                    Text("걸어서 약 \(agent.routeMinutes ?? going.pick.walkMinutes)분").font(.system(size: 13)).foregroundStyle(muted)
                    MemoryHint(store: memory, id: going.pick.placeID)
                }
                Spacer(minLength: 0)
                MemoryBookmark(store: memory, place: going.pick.memoryPlace)
            }
            if let leaveBy = going.leaveBy {
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    let left = Int((leaveBy.timeIntervalSince(context.date) / 60).rounded(.up))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(leaveBy.formatted(date: .omitted, time: .shortened))에는 나서세요").font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundStyle(left > 5 ? Color.teal : Color.orange)
                        ProgressView(value: progress(until: leaveBy, since: going.startedAt, now: context.date)).tint(left > 5 ? Color.teal : Color.orange)
                        Text(left > 0 ? "\(VisitIntent.durationText(left)) 남았어요" : "지금 나서야 늦지 않아요").font(.system(size: 13)).foregroundStyle(muted)
                    }
                }
            }
            if let next = going.next {
                Text("다음은 \(next.name), 걸어서 약 \(next.walkMinutes)분").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                button("다음 장소로", isMain: true) { agent.goNext() }
            }
            HStack(spacing: 8) {
                button("길찾기", isMain: going.next == nil) { if let url = MapLinks.walking(to: going.pick.coordinate) { openURL(url) } }
                button("영업 확인") { if let url = MapLinks.info(name: going.pick.name, address: going.pick.address) { openURL(url) } }
                ShareLink(item: message(going)) { buttonLabel("보내기", isMain: false) }.buttonStyle(.plain)
            }
            if memory.data.hasVisit(going.visitID) {
                Label("방문 기록을 남겼어요", systemImage: "checkmark.circle.fill")
                    .font(.subheadline).foregroundStyle(.mint)
            } else {
                button("다녀왔어요 · 방문 기록") {
                    pendingVisit = going
                    confirmVisit = true
                }.accessibilityIdentifier("memory.confirmVisit")
            }
            Button("그만하기") { agent.stopGoing() }.font(.system(size: 13)).foregroundStyle(muted).frame(minHeight: 32)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.teal, lineWidth: 1.5))
    }

    private func progress(until end: Date, since start: Date, now: Date) -> Double {
        let whole = end.timeIntervalSince(start)
        return whole > 0 ? min(1, max(0, now.timeIntervalSince(start) / whole)) : 1
    }

    /// 친구에게 보내는 글
    private func message(_ going: Going) -> String {
        var lines = ["지금 \(going.pick.name)에 가요."]
        if let leaveBy = going.leaveBy { lines.append("\(leaveBy.formatted(date: .omitted, time: .shortened))까지 있을 거예요.") }
        if let next = going.next { lines.append("다음은 \(next.name)이에요.") }
        if let url = MapLinks.info(name: going.pick.name, address: going.pick.address) { lines.append(url.absoluteString) }
        return lines.joined(separator: "\n")
    }

    // MARK: - 조각

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(muted)
        }
        .frame(minHeight: 32)
    }

    @ViewBuilder
    private var spokenRow: some View {
        if let spoken = agent.spoken {
            if spoken.isAnswer { answer(spoken.text) } else { hint(spoken.text) }
        }
    }

    /// "두 번째 거 언제까지야?" 같은 질문의 답
    private func answer(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble.fill").font(.system(size: 13)).foregroundStyle(.teal).padding(.top, 2)
            Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(13).background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { buttonLabel(title, isMain: isMain) }.buttonStyle(.plain)
    }

    private func buttonLabel(_ title: String, isMain: Bool) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(isMain ? Color.black : Color.white)
            .frame(maxWidth: .infinity).frame(height: 40)
            .background(isMain ? Color.teal : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// 결과 아래에 늘 보이는 줄. 상황이 바뀌면 버튼이나 말로 알려 다시 추천받는다.
struct SituationBar: View {
    @ObservedObject var agent: AgentStore
    @ObservedObject var speech: SpeechInputModel
    let onEvent: (SituationEvent, String?) -> Void
    let onSay: (String) -> Void

    @State private var question = ""
    @FocusState private var isTyping: Bool
    @State private var isListening = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("상황이 바뀌었나요?").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(SituationEvent.buttons, id: \.self) { event in
                        Button { onEvent(event, nil) } label: {
                            Label(event.title, systemImage: event.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 13).frame(height: 40).background(Color.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain).disabled(agent.isAsking)
                    }
                }
            }
            HStack(spacing: 8) {
                Button {
                    isListening = true
                    speech.toggleRecording()
                } label: {
                    Image(systemName: speech.isRecording ? "stop.fill" : "mic.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(speech.isRecording ? Color.black : Color.teal)
                        .frame(width: 44, height: 44).background(speech.isRecording ? Color.teal : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain).disabled(agent.isAsking).accessibilityLabel(speech.isRecording ? "말하기 끝내기" : "바뀐 상황 말하기")
                TextField("예: 배고파졌어, 두 번째는 언제까지 해?", text: $question)
                    .font(.system(size: 14)).foregroundStyle(.white).submitLabel(.send).focused($isTyping)
                    .onSubmit { send() }
                    .padding(.horizontal, 13).frame(height: 44)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
                Button { send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 44, height: 44).background(Color.teal.opacity(canSend ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain).disabled(!canSend).accessibilityLabel("바뀐 상황 보내기")
            }
        }
        .onChange(of: speech.transcript) { _, text in if isListening { question = text } }
        .onChange(of: speech.isRecording) { _, isRecording in
            guard isListening, !isRecording else { return }
            isListening = false
            send()
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
    }

    private var canSend: Bool { !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !agent.isAsking }

    private func send() {
        guard canSend else { return }
        onSay(question.trimmingCharacters(in: .whitespacesAndNewlines))
        question = ""
        isTyping = false
    }
}

/// 서버가 기록한 도구 호출을 순서대로 재생한다. 모형의 사고 과정이나 가상의 시간은 만들지 않는다.
private struct AgentProcessView: View {
    let reply: AgentReply
    @State private var expanded = false
    @State private var shown: Int
    @State private var playing = false

    init(reply: AgentReply) {
        self.reply = reply
        _shown = State(initialValue: reply.trace.count)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 9) {
                Text(reply.isFromAI ? "AI Agent 결과" : "AI 시도 기록 · 최종 결과는 규칙 기반")
                    .font(.subheadline.bold()).foregroundStyle(reply.isFromAI ? Color.mint : Color.orange)
                HStack {
                    Text("도구 단계 \(shown)/\(reply.trace.count)").monospacedDigit().bold()
                    Spacer()
                    if shown > 0, let time = reply.trace[shown - 1].elapsedMs {
                        Text("마지막 표시 시점 \(duration(time))").monospacedDigit()
                    }
                }.font(.caption)
                Slider(value: Binding(get: { Double(shown) }, set: {
                    playing = false
                    shown = Int($0.rounded())
                }), in: 0...Double(max(1, reply.trace.count)), step: 1)
                .accessibilityLabel("기록 재생 단계")
                .accessibilityValue("\(shown) / \(reply.trace.count)")
                HStack {
                    Button {
                        playing = false
                        shown = 0
                    } label: {
                        Label("처음", systemImage: "backward.end").frame(minHeight: 44)
                    }
                    Spacer()
                    Button {
                        if playing { playing = false }
                        else {
                            if shown >= reply.trace.count { shown = 0 }
                            playing = true
                        }
                    } label: {
                        Label(playing ? "일시 정지" : "재생", systemImage: playing ? "pause.fill" : "play.fill")
                            .frame(minHeight: 44)
                    }
                    Spacer()
                    Button {
                        playing = false
                        shown = reply.trace.count
                    } label: {
                        Label("끝", systemImage: "forward.end").frame(minHeight: 44)
                    }
                }.font(.caption.bold()).buttonStyle(.plain).foregroundStyle(.mint)
                ForEach(Array(reply.trace.enumerated()), id: \.offset) { index, step in
                    let revealed = index < shown
                    let ok = step.result == "ok" && step.returnedError != true
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: !revealed ? "circle.dotted" : ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(!revealed ? Color.secondary : ok ? .mint : .orange)
                            .frame(width: 19)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(revealed ? toolTitle(step) : "다음 기록 대기")
                                .font(.footnote.weight(.semibold))
                            if revealed {
                                HStack(spacing: 4) {
                                    Text(resultTitle(step))
                                    if let count = step.count { Text("· \(count)개") }
                                    if let ms = step.toolMs, !["blocked", "no_progress"].contains(step.result) {
                                        Text("· 도구 \(duration(ms))")
                                    }
                                }.font(.caption).foregroundStyle(ok ? Color.secondary : Color.orange)
                            }
                        }
                        Spacer(minLength: 0)
                        if revealed, let ms = step.elapsedMs {
                            Text("+\(duration(ms))").font(.caption2).monospacedDigit()
                        }
                    }.padding(8).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityElement(children: .combine)
                }
                Text("실제 도구 실행 순서예요. 재생 속도는 일정하며 표시된 완료 시점은 모델 대기를 포함한 Agent 반복 시작 기준입니다. 전체 서버 처리 시간은 아니에요.")
                    .font(.caption)
                if !reply.trace.allSatisfy({ $0.elapsedMs != nil }) {
                    Text("이 기록에는 측정 시간이 없어서 단계만 재생해요.").font(.caption).foregroundStyle(.orange)
                }
            }.padding(.vertical, 6)
        } label: {
            Label("AI가 한 일 · \(reply.trace.count)단계", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.subheadline.weight(.semibold))
        }
        .tint(.mint)
        .accessibilityIdentifier("agent.process")
        .task(id: playing) {
            guard playing else { return }
            while shown < reply.trace.count {
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                guard !Task.isCancelled else { return }
                shown += 1
            }
            playing = false
        }
        .onChange(of: expanded) { _, open in if !open { playing = false } }
    }

    private func duration(_ ms: Int) -> String {
        if ms == 0 { return "1ms 미만" }
        if ms < 1000 { return "\(ms)ms" }
        return String(format: "%.2f초", Double(ms) / 1000)
    }

    private func toolTitle(_ step: AgentReply.Step) -> String {
        switch step.tool {
        case "finish": return "후보 선택"
        case "check_weather": return "날씨 확인"
        case "find_new_popups": return "팝업 검색"
        case "plan_course": return "코스 계산"
        case "search_places": return "장소 검색"
        default: return "기타 도구"
        }
    }

    private func resultTitle(_ step: AgentReply.Step) -> String {
        switch step.result {
        case "ok": return step.returnedError == true ? "자료 또는 응답 없음" : "완료"
        case "blocked": return "허용되지 않은 도구 차단"
        case "no_progress": return "같은 요청 반복 차단"
        case "error": return "요청 오류"
        default: return "완료되지 않음"
        }
    }
}
