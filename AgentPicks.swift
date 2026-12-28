import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications

/// 서버 /v1/ask 의 답. 필드를 바꿀 때는 server/ask.py 와 함께 바꾼다.
struct AgentReply: Decodable {
    struct Intent: Decodable {
        let minMinutes: Int?
        let maxMinutes: Int?
        let budgetKrw: Int?
        let quiet: Bool
        let kind: String
        let excludesCafe: Bool
        let keywords: [String]
    }
    struct Pick: Decodable, Identifiable, Equatable {
        let id: String
        let name: String
        let kind: String
        let lat: Double
        let lon: Double
        let address: String?
        let walkMinutes: Int
        let stayMinutes: Int?
        let hoursToday: String?
        let reason: String
        /// 셋 중에서 이곳이 어떤 선택인지 (추천, 가장 가까워요 등)
        let label: String

        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        /// 앱 목록에서 쓰는 번호
        var placeID: String { "server-\(id)" }
    }
    struct Step: Decodable {
        let tool: String
        let result: String
        let count: Int?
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
    /// 상황이 바뀌어 달라진 것
    let changes: [String]
    let weather: String?
    let trace: [Step]

    var isFromAI: Bool { by == "ai" }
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
    let leaveBy: Date?
}

/// 상황을 서버에 보내고 답을 보관한다. 규칙으로 고른 답을 바로 보여 주고, AI가 연결되어 있으면 AI가 고른 답으로 바꾼다.
@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var isAsking = false
    /// 먼저 고른 곳을 보여 준 채로 AI의 답을 기다리는 중
    @Published private(set) var isThinking = false
    @Published private(set) var reply: AgentReply?
    @Published private(set) var isUnreachable = false
    @Published private(set) var going: Going?
    /// 새로 물은 것에 답이 올 때마다 바뀐다. 목록을 맨 위로 올리는 데 쓴다.
    @Published private(set) var answerID = UUID()
    /// 돌아와야 하는 시각. 다시 물을 때 남은 시간을 저절로 줄이는 데 쓴다.
    @Published private(set) var deadline: Date?
    /// 이 답이 맞는 조건. 사용자가 조건을 직접 바꾸면 달라진다.
    private(set) var appliedIntent: VisitIntent?
    private(set) var appliedRadius: Int?
    private var deadlineMinutes: Int?
    private var token = UUID()

    static let bufferMinutes = 7
    private static let noticeIDs = ["leave-soon", "leave-now"]

    func reset() {
        token = UUID()
        isAsking = false
        isThinking = false
        isUnreachable = false
        reply = nil
        appliedIntent = nil
        appliedRadius = nil
        deadline = nil
        deadlineMinutes = nil
        stopGoing()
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
        isAsking = true
        isThinking = false
        isUnreachable = false

        let limit = intent.hasTimeLimit ? intent.maxMinutes : nil
        if limit != deadlineMinutes {
            deadline = limit.map { Date().addingTimeInterval(Double($0) * 60) }
            deadlineMinutes = limit
        }
        var remaining = limit
        var spent = 0
        if let limit, let deadline {
            let left = max(10, Int((deadline.timeIntervalSinceNow / 60).rounded(.up)))
            if limit - left >= 3 {
                spent = limit - left
                remaining = left
            }
        }

        var body = Body(text: String(question.text.prefix(300)), lat: center.latitude, lon: center.longitude)
        if question.isFollowUp {
            body.before = Body.Before(minMinutes: spent > 0 ? nil : intent.minMinutes, maxMinutes: remaining, budgetKrw: intent.budgetKRW, quiet: intent.quiet,
                                      kind: intent.kind.rawValue, excludesCafe: intent.excludesCafe, radiusM: radius, keywords: intent.keywords,
                                      excludePlaceIds: skippedIDs.compactMap { FoundPlace.serverID(from: $0) })
            body.shown = (reply?.picks ?? []).map { Body.Shown(id: $0.id, name: $0.name) }
            body.event = question.event?.rawValue
            body.target = question.target ?? (question.event == .closed ? going?.pick.id : nil)
            body.spentMinutes = spent
        } else {
            // 문장을 읽은 값에서 달라진 것만 '사용자가 직접 고른 것'으로 보고 그대로 지킨다.
            var parsed = VisitIntent()
            IntentParser.apply(question.text, to: &parsed)
            body.fixedMinutes = intent.maxMinutes != parsed.maxMinutes && intent.hasTimeLimit ? intent.maxMinutes : nil
            body.fixedKind = intent.kind != parsed.kind ? intent.kind.rawValue : nil
        }

        body.mode = "fast"
        var first = await Self.send(body, timeout: 14)
        // 처음 가 보는 동네는 서버가 가게 목록을 받는 데 시간이 걸린다.
        var tries = 0
        while token == mine, tries < 4, let waiting = first, waiting.status == "unavailable", waiting.messageCode == "STILL_LOADING" {
            tries += 1
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard token == mine else { return }
            first = await Self.send(body, timeout: 14)
        }
        guard token == mine else { return }
        isAsking = false
        guard let quick = first else {
            isUnreachable = true
            return
        }
        accept(quick, over: intent, sent: remaining, isFollowUp: question.isFollowUp, apply: apply)

        guard quick.aiReady, quick.status != "unavailable" else { return }
        isThinking = true
        body.mode = "ai"
        let answer = await Self.send(body, timeout: 60)
        guard token == mine else { return }
        isThinking = false
        if let answer, answer.isFromAI {
            accept(answer, over: intent, sent: remaining, isFollowUp: question.isFollowUp, apply: apply)
        }
    }

    private func accept(_ answer: AgentReply, over current: VisitIntent, sent: Int?, isFollowUp: Bool, apply: (AgentReply, VisitIntent) -> Void) {
        var next = current
        next.minMinutes = answer.intent.minMinutes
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
        reply = answer
        if !answer.isFromAI { answerID = UUID() }
        appliedIntent = next
        appliedRadius = answer.radius
        apply(answer, next)
    }

    // MARK: - 가기로 했을 때

    func go(to pick: AgentReply.Pick) {
        token = UUID()          // 가기로 한 뒤에 AI의 답이 와서 목록이 바뀌지 않게 한다
        isAsking = false
        isThinking = false
        let leaveBy = deadline.map { $0.addingTimeInterval(-Double(pick.walkMinutes + Self.bufferMinutes) * 60) }
        let new = Going(pick: pick, leaveBy: leaveBy)
        going = new
        answerID = UUID()
        Task { await schedule(new) }
    }

    func stopGoing() {
        going = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Self.noticeIDs)
    }

    private func schedule(_ target: Going) async {
        guard let leaveBy = target.leaveBy else { return }
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        guard allowed, going == target else { return }
        for (id, date, title) in [(Self.noticeIDs[0], leaveBy.addingTimeInterval(-300), "5분 뒤에 나서야 해요"), (Self.noticeIDs[1], leaveBy, "지금 나서야 해요")] {
            let wait = date.timeIntervalSinceNow
            guard wait > 20, going == target else { continue }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = "\(target.pick.name)에서 돌아가는 데 약 \(target.pick.walkMinutes)분 걸려요."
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
            let budgetKrw: Int?
            let quiet: Bool
            let kind: String
            let excludesCafe: Bool
            let radiusM: Int
            let keywords: [String]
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

        enum CodingKeys: String, CodingKey {
            case text, lat, lon, mode, fixedMinutes, fixedKind, before, shown, event, target, spentMinutes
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
        }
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
    let onEvent: (SituationEvent, String?) -> Void

    @Environment(\.openURL) private var openURL
    private let muted = Color.white.opacity(0.66)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let going = agent.going {
                goingCard(going)
            } else {
                if agent.isAsking { progress("상황에 맞는 곳을 고르고 있어요") }
                if let reply = agent.reply { picksSection(reply) }
                if agent.isUnreachable { hint("추천 서버에 연결하지 못했어요. 아래 목록에서 골라 주세요.") }
            }
        }
    }

    // MARK: - 추천

    @ViewBuilder
    private func picksSection(_ reply: AgentReply) -> some View {
        if !reply.changes.isEmpty { changesCard(reply.changes) }
        if reply.status == "unavailable" {
            hint(reply.messageCode == "STILL_LOADING" ? "이 동네 가게 목록을 아직 받고 있어요. 잠시 뒤 다시 눌러 주세요." : "가게 목록을 불러오지 못했어요. Mac의 서버 화면을 확인해 주세요.")
        } else if reply.picks.isEmpty {
            hint("지금 조건에 맞으면서 열려 있을 만한 곳을 찾지 못했어요. 시간이나 목적을 바꿔 보세요.")
        } else {
            HStack(spacing: 6) {
                Label(reply.isFromAI ? "AI가 고른 곳" : "지금 상황에 맞는 곳", systemImage: reply.isFromAI ? "sparkles" : "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(.teal)
                Spacer()
                if let weather = reply.weather { Text(weather).font(.system(size: 11)).foregroundStyle(muted) }
            }
            ForEach(Array(reply.picks.enumerated()), id: \.element.id) { index, pick in
                pickCard(pick, number: index + 1)
            }
        }
        if agent.isThinking { progress("AI가 한 번 더 살펴보고 있어요") }
        if reply.isFromAI { Text(steps(reply)).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5)) }
    }

    private func pickCard(_ pick: AgentReply.Pick, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 11) {
                Text("\(number)").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(number == 1 ? Color.black : Color.white)
                    .frame(width: 30, height: 30).background(number == 1 ? Color.teal : Color.white.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(pick.label).font(.system(size: 11, weight: .bold)).foregroundStyle(.teal)
                    Text(pick.name).font(.system(size: 16, weight: .bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                    Text(pick.reason).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                    if let hours = pick.hoursToday { Text("오늘 \(hours)").font(.system(size: 11)).foregroundStyle(muted) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                button("여기로 갈게요", isMain: number == 1) { agent.go(to: pick) }
                button("영업 확인") { if let url = MapLinks.info(name: pick.name, address: pick.address) { openURL(url) } }
                button("못 가요") { onEvent(.closed, pick.id) }
            }
        }
        .padding(12)
        .background(Color.white.opacity(number == 1 ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(number == 1 ? Color.teal.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
    }

    private func changesCard(_ changes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("바뀐 상황에 맞춰 다시 골랐어요").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            ForEach(changes, id: \.self) { change in
                Text(change).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.teal.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 가는 중

    private func goingCard(_ going: Going) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(going.pick.name).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            if let leaveBy = going.leaveBy {
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    let left = Int((leaveBy.timeIntervalSince(context.date) / 60).rounded(.up))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(leaveBy.formatted(date: .omitted, time: .shortened))에는 나서세요").font(.system(size: 22, weight: .bold, design: .rounded))
                            .foregroundStyle(left > 5 ? Color.teal : Color.orange)
                        Text(left > 0 ? "\(VisitIntent.durationText(left)) 남았어요. 돌아가는 길 약 \(going.pick.walkMinutes)분과 여유 \(AgentStore.bufferMinutes)분을 뺀 시각이에요." : "지금 나서야 늦지 않아요.")
                            .font(.system(size: 13)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("걸어서 약 \(going.pick.walkMinutes)분 걸려요.").font(.system(size: 13)).foregroundStyle(muted)
            }
            HStack(spacing: 8) {
                button("길찾기", isMain: true) { if let url = MapLinks.walking(to: going.pick.coordinate) { openURL(url) } }
                button("영업 확인") { if let url = MapLinks.info(name: going.pick.name, address: going.pick.address) { openURL(url) } }
                button("그만하기") { agent.stopGoing() }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.teal, lineWidth: 1.5))
    }

    // MARK: - 조각

    private func steps(_ reply: AgentReply) -> String {
        let parts = reply.trace.map { step -> String in
            if step.result != "ok" { return "고쳐서 다시" }
            switch step.tool {
            case "finish": return "\(step.count ?? 0)곳 고름"
            case "check_weather": return "날씨 확인"
            default: return "\(step.count ?? 0)곳 검색"
            }
        }
        return "AI가 한 일: " + parts.joined(separator: " → ")
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(muted)
        }
        .frame(minHeight: 32)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(isMain ? Color.black : Color.white)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(isMain ? Color.teal : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

/// 결과 아래에 늘 보이는 줄. 상황이 바뀌면 버튼이나 말로 알려 다시 추천받는다.
struct SituationBar: View {
    @ObservedObject var agent: AgentStore
    let onEvent: (SituationEvent, String?) -> Void
    let onSay: (String) -> Void

    @State private var question = ""
    @FocusState private var isTyping: Bool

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
                TextField("예: 배고파졌어, 30분밖에 없어", text: $question)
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
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 18)
    }

    private var canSend: Bool { !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !agent.isAsking }

    private func send() {
        guard canSend else { return }
        onSay(question.trimmingCharacters(in: .whitespacesAndNewlines))
        question = ""
        isTyping = false
    }
}
