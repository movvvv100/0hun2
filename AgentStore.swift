import Combine
import CoreLocation
import Foundation

struct AgentPick: Decodable, Identifiable {
    let id: String
    let name: String
    let kind: String
    let lat: Double
    let lon: Double
    let address: String
    let reasons: [String]
    let category: String?
    let isOpen: Bool?
    let hoursToday: String?
    /// 카카오맵 확인 결과: found, not_found, unavailable. 확인하지 않았으면 nil
    let onMap: String?
    let mapURL: String?
    let likelyClosed: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, kind, lat, lon, address, reasons, category
        case likelyClosed = "likely_closed"
        case isOpen = "open"
        case hoursToday = "hours_today"
        case onMap = "on_map"
        case mapURL = "map_url"
    }
}

/// 화면에 보여줄 AI 추천 한 곳
struct PickedPlace: Identifiable {
    let place: FoundPlace
    let reasons: [String]
    let onMap: String?
    let mapURL: String?
    var id: String { place.id }
}

struct AgentConditions: Codable {
    let kind: String
    let minMinutes: Int?
    let maxMinutes: Int?
    let budgetKRW: Int?
    let quiet: Bool
    let excludesCafe: Bool
    let radiusM: Int
    let keywords: [String]
    let pace: Int?
    let bufferMinutes: Int?
    let excludePlaceIDs: [String]

    enum CodingKeys: String, CodingKey {
        case kind
        case minMinutes = "min_minutes"
        case maxMinutes = "max_minutes"
        case budgetKRW = "budget_krw"
        case quiet
        case excludesCafe = "excludes_cafe"
        case radiusM = "radius_m"
        case keywords, pace
        case bufferMinutes = "buffer_min"
        case excludePlaceIDs = "exclude_place_ids"
    }

    init(intent: VisitIntent, radius: Int, excluded: [String]) {
        kind = intent.kind.rawValue
        minMinutes = intent.minMinutes
        maxMinutes = intent.hasTimeLimit ? intent.maxMinutes : nil
        budgetKRW = intent.budgetKRW
        quiet = intent.quiet
        excludesCafe = intent.excludesCafe
        radiusM = radius
        keywords = intent.keywords
        pace = WalkSettings.pace
        bufferMinutes = WalkSettings.buffer
        excludePlaceIDs = excluded
    }

    var intent: VisitIntent {
        VisitIntent(minMinutes: minMinutes, maxMinutes: maxMinutes ?? VisitIntent.noTimeLimit, budgetKRW: budgetKRW,
                    quiet: quiet, kind: VisitKind(rawValue: kind) ?? .any, excludesCafe: excludesCafe, keywords: keywords)
    }
}

struct AgentStep: Decodable {
    let tool: String
    let purpose: String
    let count: Int
    let ms: Int
    let why: String?

    var text: String {
        switch tool {
        case "check_weather": return "날씨 확인 · \(ms)ms"
        case "verify_places": return "카카오맵에 있는지 확인 · \(count)곳 있음 · \(ms)ms"
        case "plan_course": return "1차 → 2차 코스 계산 · \(count)개 · \(ms)ms"
        default: return "가게 검색 · \(VisitKind(rawValue: purpose)?.title ?? purpose) \(count)곳 · \(ms)ms"
        }
    }
}

struct AgentReply: Decodable {
    let conditions: AgentConditions
    let picks: [AgentPick]
    let course: Course?
    let weather: String?
    let toolTrace: [AgentStep]
    let model: String?
    /// AI 대신 규칙으로 답했으면 그 이유. AI가 답했으면 nil
    let fallback: String?
    /// 규칙이 문장에서 조건을 하나라도 찾았는지
    let understood: Bool?

    var isFromAI: Bool { model != nil }

    enum CodingKeys: String, CodingKey {
        case conditions, picks, course, weather, model, fallback, understood
        case toolTrace = "tool_trace"
    }
}

/// 서버의 AI 에이전트에게 묻는다. 실패하면 앱은 AI 없이 그대로 동작한다.
@MainActor
final class AgentStore: ObservableObject {
    enum Phase {
        case idle
        case thinking
        case answered(AgentReply)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    private var token = UUID()

    private struct Body: Encodable {
        struct Shown: Encodable {
            let id: String
            let name: String
        }
        let text: String
        let lat: Double
        let lon: Double
        let conditions: AgentConditions
        let locked: Bool
        let shown: [Shown]
    }

    private struct Failure: Decodable {
        let messageCode: String
        enum CodingKeys: String, CodingKey { case messageCode = "message_code" }
    }

    func reset() {
        token = UUID()
        phase = .idle
    }

    /// 답을 받으면 돌려주고, 실패했거나 그 사이 새 질문이 시작됐으면 nil
    func ask(_ text: String, center: CLLocationCoordinate2D, intent: VisitIntent, radius: Int, skipped: [String],
             locked: Bool, shown: [FoundPlace]) async -> AgentReply? {
        let current = UUID()
        token = current
        phase = .thinking
        // 공공데이터로 찾은 가게만 보낸다. Apple 지도의 결과는 다른 회사 AI에 넘기지 않는다.
        let candidates = shown.compactMap { place in place.serverID.map { Body.Shown(id: $0, name: String(place.name.prefix(80))) } }
        let excluded = Array(skipped.compactMap { FoundPlace.serverID(from: $0) }.suffix(100))
        let body = Body(
            text: String(text.prefix(500)),
            lat: center.latitude,
            lon: center.longitude,
            conditions: AgentConditions(intent: intent, radius: radius, excluded: excluded),
            locked: locked,
            shown: Array(candidates.prefix(30))
        )
        let result = await Self.send(body)
        guard token == current else { return nil }
        switch result {
        case .success(let reply):
            phase = .answered(reply)
            return reply
        case .failure(let error):
            phase = .failed(error.text)
            return nil
        }
    }

    private struct SendError: Error { let text: String }

    private static func send(_ body: Body) async -> Result<AgentReply, SendError> {
        guard let url = ServerConfig.base?.appendingPathComponent("v1/agent"),
              let data = try? JSONEncoder().encode(body) else { return .failure(SendError(text: "서버 주소를 확인해 주세요.")) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        guard let (reply, response) = try? await URLSession.shared.data(for: request) else {
            return .failure(SendError(text: "서버에 연결하지 못했어요."))
        }
        if (response as? HTTPURLResponse)?.statusCode == 200, let answer = try? JSONDecoder().decode(AgentReply.self, from: reply) {
            return .success(answer)
        }
        let code = (try? JSONDecoder().decode(Failure.self, from: reply))?.messageCode ?? ""
        return .failure(SendError(text: explain(code)))
    }

    static func explain(_ code: String) -> String {
        switch code {
        case "NO_AI_KEY": return "서버에 Gemini 키가 아직 없어요."
        case "AI_KEY_REJECTED": return "Gemini 키를 확인해 주세요."
        case "AI_QUOTA": return "AI 사용 한도를 넘었어요. 잠시 뒤 다시 물어봐 주세요."
        case "TOO_MANY_REQUESTS": return "지금은 요청이 많아요. 1분 뒤 다시 물어봐 주세요."
        case "AI_TIMEOUT": return "AI 답이 너무 늦어요."
        case "STILL_LOADING": return "가게 목록을 아직 받고 있어요. 조금 뒤 다시 물어봐 주세요."
        case "PROVIDER_ERROR": return "공공데이터 서버가 응답하지 않아요."
        default: return "AI에게 물어보지 못했어요."
        }
    }
}
