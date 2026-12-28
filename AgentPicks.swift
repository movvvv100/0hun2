import Combine
import CoreLocation
import Foundation
import SwiftUI

/// 서버 /v1/ask 의 답. 필드를 바꿀 때는 server/ask.py 와 함께 바꾼다.
struct AgentReply: Decodable {
    struct Intent: Decodable {
        let maxMinutes: Int?
        let budgetKrw: Int?
        let quiet: Bool
        let kind: String
        let excludesCafe: Bool
    }
    struct Pick: Decodable, Identifiable {
        let id: String
        let name: String
        let walkMinutes: Int
        let stayMinutes: Int?
        let reason: String
    }
    struct Step: Decodable {
        let tool: String
        let result: String
        let count: Int?
    }

    let status: String
    let messageCode: String?
    let intent: Intent?
    let picks: [Pick]
    let trace: [Step]
}

/// 서버의 AI Agent에게 문장을 보내고 답을 보관한다. 실패해도 앱은 기존 규칙(IntentParser) 결과로 계속 움직인다.
@MainActor
final class AgentStore: ObservableObject {
    @Published private(set) var isAsking = false
    @Published private(set) var reply: AgentReply?
    /// 이 답이 맞는 조건. 사용자가 조건을 바꾸면 카드를 감춘다.
    @Published private(set) var appliedIntent: VisitIntent?
    private var token = UUID()

    func reset() {
        token = UUID()
        isAsking = false
        reply = nil
        appliedIntent = nil
    }

    /// 돌려주는 값: AI가 이해한 조건. 쓸 수 없으면 nil
    func ask(_ text: String, center: CLLocationCoordinate2D, current: VisitIntent) async -> VisitIntent? {
        reset()
        let mine = token
        isAsking = true
        // 문장을 읽은 값에서 달라진 것만 '사용자가 직접 고른 것'으로 보고 그대로 지킨다.
        var parsed = VisitIntent()
        IntentParser.apply(text, to: &parsed)
        let fixedMinutes: Int? = current.maxMinutes != parsed.maxMinutes && current.hasTimeLimit ? current.maxMinutes : nil
        let fixedKind: String? = current.kind != parsed.kind ? current.kind.rawValue : nil

        let answer = await Self.send(text, center: center, fixedMinutes: fixedMinutes, fixedKind: fixedKind)
        guard token == mine else { return nil }
        isAsking = false
        reply = answer
        guard let answer, answer.status == "ok", let read = answer.intent else {
            appliedIntent = current
            return nil
        }
        var next = current
        next.maxMinutes = read.maxMinutes ?? VisitIntent.noTimeLimit
        if let low = next.minMinutes, low >= next.maxMinutes { next.minMinutes = nil }
        next.kind = VisitKind(rawValue: read.kind) ?? current.kind
        next.budgetKRW = read.budgetKrw ?? current.budgetKRW
        next.quiet = current.quiet || read.quiet
        next.excludesCafe = current.excludesCafe || read.excludesCafe
        appliedIntent = next
        return next
    }

    private struct Body: Encodable {
        let text: String
        let lat: Double
        let lon: Double
        let fixedMinutes: Int?
        let fixedKind: String?

        enum CodingKeys: String, CodingKey {
            case text, lat, lon
            case fixedMinutes = "fixed_minutes"
            case fixedKind = "fixed_kind"
        }

        // 서버는 값이 없어도 null로 필드를 받아야 한다.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(text, forKey: .text)
            try container.encode(lat, forKey: .lat)
            try container.encode(lon, forKey: .lon)
            try container.encode(fixedMinutes, forKey: .fixedMinutes)
            try container.encode(fixedKind, forKey: .fixedKind)
        }
    }

    private static func send(_ text: String, center: CLLocationCoordinate2D, fixedMinutes: Int?, fixedKind: String?) async -> AgentReply? {
        guard let base = Bundle.main.object(forInfoDictionaryKey: "LocalMateServerURL") as? String,
              var parts = URLComponents(string: base) else { return nil }
        parts.path = "/v1/ask"
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = Body(text: String(text.prefix(300)), lat: center.latitude, lon: center.longitude,
                        fixedMinutes: fixedMinutes, fixedKind: fixedKind)
        request.httpBody = try? JSONEncoder().encode(body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(AgentReply.self, from: data)
    }
}

/// 결과 목록 위에 붙는 작은 카드. AI가 고른 곳과 찾은 과정을 보여준다.
struct AgentPicksView: View {
    @ObservedObject var agent: AgentStore
    let intent: VisitIntent
    let skippedIDs: [String]

    var body: some View {
        if agent.isAsking {
            card {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("AI가 문장을 읽고 고르는 중이에요").font(.system(size: 13, weight: .medium))
                }
            }
        } else if let applied = agent.appliedIntent, applied == intent {
            if let reply = agent.reply, reply.status == "ok" {
                let picks = reply.picks.filter { !skippedIDs.contains("server-\($0.id)") }
                if !picks.isEmpty {
                    card {
                        Label("AI가 고른 곳", systemImage: "sparkles").font(.system(size: 13, weight: .bold)).foregroundStyle(.teal)
                        ForEach(picks) { pick in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(pick.name) · 걸어서 약 \(pick.walkMinutes)분").font(.system(size: 14, weight: .bold)).lineLimit(1)
                                Text(pick.reason).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.75)).lineLimit(2)
                            }
                        }
                        Text(steps(reply)).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55)).lineLimit(2)
                    }
                }
            } else {
                card {
                    Text("AI가 답하지 못해 기본 규칙으로 찾았어요").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white.opacity(0.75))
                }
            }
        }
    }

    private func steps(_ reply: AgentReply) -> String {
        let parts = reply.trace.map { step -> String in
            if step.result != "ok" { return "고쳐서 다시" }
            return step.tool == "finish" ? "\(step.count ?? 0)곳 고름" : "검색 \(step.count ?? 0)곳"
        }
        return "AI가 한 일: " + parts.joined(separator: " → ")
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.teal.opacity(0.5), lineWidth: 1))
            .padding(.horizontal, 12)
    }
}
