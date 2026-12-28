import Combine
import Foundation

// 서버와 약속한 JSON. 필드를 바꿀 때는 contracts/ 와 server/service.py 를 함께 바꾼다.

struct PlanRequest: Encodable, Equatable {
    var anchorID: String    // 실제 근거가 있는 출발점은 "yongsan_pilot" 하나다
    var radiusM: Int
    var availableMinutes: Int
    var budgetKRW: Int?     // nil = 예산 제한 없음
    var mood: String?       // "calm" 또는 nil

    enum CodingKeys: String, CodingKey {
        case anchorID = "anchor_id"
        case radiusM = "radius_m"
        case availableMinutes = "available_minutes"
        case budgetKRW = "budget_krw"
        case mood
    }

    // 서버는 값이 없어도 null로 필드를 받아야 한다.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(anchorID, forKey: .anchorID)
        try container.encode(radiusM, forKey: .radiusM)
        try container.encode(availableMinutes, forKey: .availableMinutes)
        try container.encode(budgetKRW, forKey: .budgetKRW)
        try container.encode(mood, forKey: .mood)
    }
}

struct PlanResponse: Decodable {
    enum Status: String, Decodable { case ok, empty, unavailable }

    let requestId: String
    let status: Status
    let dataMode: String
    let scenes: [PlanScene]
    let toolTrace: [ToolStep]
    let messageCode: String?
    let changeReason: ChangeReason?
}

struct PlanScene: Decodable, Identifiable {
    enum Kind: String, Decodable { case practical, mood }

    let scene: Kind
    let placeId: String
    let label: String
    let category: String
    let sourceUrl: String?
    let planMinutes: Int
    let timingBreakdown: Timing
    let costKrw: Int
    let costScope: String?
    let reasonCode: String
    let evidence: [PlanEvidence]

    var id: String { scene.rawValue + placeId }

    struct Timing: Decodable {
        let outboundMin: Int
        let dwellMin: Int
        let returnMin: Int
        let bufferMin: Int
    }
}

struct PlanEvidence: Decodable, Identifiable {
    let kind: String
    let sourceRef: String?
    let checkedAt: String?
    var id: String { kind }
}

struct ToolStep: Decodable, Identifiable {
    let tool: String
    let purpose: String
    let count: Int
    let ms: Int
    var id: String { tool }
}

struct ChangeReason: Decodable {
    enum Code: String, Decodable {
        case kept = "PLACE_KEPT"
        case changed = "PLACE_CHANGED"
        case noAlternative = "NO_ALTERNATIVE"
    }

    let code: Code
    let changedFields: [String]
    let previousPlaceId: String?
    let droppedBy: String?
}

/// 상황이 바뀐 뒤의 재추천 요청. 서버의 /v1/replan 과 같은 뜻이다.
struct ReplanRequest {
    let previous: PlanRequest
    let updated: PlanRequest
    let excludedPlaceIDs: [String]
    let selectedPlaceID: String?
}

protocol PlanClient {
    func discover(_ request: PlanRequest) async throws -> PlanResponse
    func replan(_ request: ReplanRequest) async throws -> PlanResponse
}

enum PlanClientError: Error { case replayFileMissing, conditionNotInReplay }

/// 시연용 재생. 가상 데이터를 서버 판정 엔진에 넣어 미리 계산한 결과를 읽는다.
/// 서버를 연결할 때는 PlanClient를 따르는 새 타입을 만들어 PlanStore에 넘긴다.
struct ReplayPlanClient: PlanClient {
    private struct Table: Decodable {
        let candidateCount: Int
        let cards: [String: PlanScene]
        let plans: [String: [String]]
        let verdicts: [String: [String: String]]
    }

    private static let table: Table? = {
        guard let url = Bundle.main.url(forResource: "replay_table", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Table.self, from: data)
    }()

    func discover(_ request: PlanRequest) async throws -> PlanResponse {
        try await response(for: request, excluding: [], change: nil)
    }

    func replan(_ request: ReplanRequest) async throws -> PlanResponse {
        try await response(for: request.updated, excluding: request.excludedPlaceIDs, change: request)
    }

    private func response(for request: PlanRequest, excluding excluded: [String], change: ReplanRequest?) async throws -> PlanResponse {
        try await Task.sleep(nanoseconds: 350_000_000)
        guard let table = Self.table else { throw PlanClientError.replayFileMissing }
        let budget = request.budgetKRW.map { String($0) } ?? "none"
        let condition = "\(request.radiusM)|\(request.availableMinutes)|\(budget)|\(request.mood ?? "none")"
        guard let ids = table.plans["\(condition)|\(excluded.sorted().joined(separator: ","))"] else {
            throw PlanClientError.conditionNotInReplay
        }
        let scenes = ids.compactMap { table.cards[$0] }
        var reason: ChangeReason?
        if let change {
            reason = changeReason(change, scenes: scenes, verdicts: table.verdicts[condition] ?? [:])
        }
        return PlanResponse(
            requestId: "replay",
            status: scenes.isEmpty ? .empty : .ok,
            dataMode: "replay",
            scenes: scenes,
            toolTrace: [
                ToolStep(tool: "search_places", purpose: "purpose_match", count: table.candidateCount, ms: 0),
                ToolStep(tool: "lookup_evidence", purpose: "verify_plan", count: table.candidateCount, ms: 0)
            ],
            messageCode: scenes.isEmpty ? "NO_PLAN_IN_CONDITIONS" : nil,
            changeReason: reason
        )
    }

    /// server/service.py replan()의 설명 규칙과 같다.
    private func changeReason(_ change: ReplanRequest, scenes: [PlanScene], verdicts: [String: String]) -> ChangeReason {
        let old = change.selectedPlaceID
        var fields: [String] = []
        if change.previous.availableMinutes != change.updated.availableMinutes { fields.append("available_minutes") }
        if change.previous.budgetKRW != change.updated.budgetKRW { fields.append("budget_krw") }
        if change.previous.mood != change.updated.mood { fields.append("mood") }
        if change.previous.radiusM != change.updated.radiusM { fields.append("radius_m") }
        if let old, scenes.contains(where: { $0.placeId == old }) {
            return ChangeReason(code: .kept, changedFields: fields, previousPlaceId: old, droppedBy: nil)
        }
        var droppedBy: String?
        if let old {
            if change.excludedPlaceIDs.contains(old) {
                droppedBy = "EXCLUDED"
            } else if let verdict = verdicts[old] {
                droppedBy = verdict == "OK" ? "NOT_TOP_CHOICE" : verdict
            }
        }
        return ChangeReason(code: scenes.isEmpty ? .noAlternative : .changed, changedFields: fields, previousPlaceId: old, droppedBy: droppedBy)
    }
}

@MainActor
final class PlanStore: ObservableObject {
    enum Phase {
        case loading
        case loaded(PlanResponse)
        case failed
    }

    private struct Snapshot {
        let request: PlanRequest
        let excludedPlaceIDs: [String]
        let selectedPlaceID: String?
        let summary: String?
        let response: PlanResponse
    }

    nonisolated static let minuteChoices = [20, 30, 45, 60, 90, 120]
    nonisolated static let budgetChoices: [Int?] = [nil, 10000, 15000, 30000, 50000]
    nonisolated static let radiusChoices = [200, 500, 1000]

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var request = PlanRequest(anchorID: "yongsan_pilot", radiusM: 1000, availableMinutes: 60, budgetKRW: 15000, mood: nil)
    @Published private(set) var changeSummary: String?
    @Published var selectedPlaceID: String?

    private let client: PlanClient
    private var excludedPlaceIDs: [String] = []
    private var history: [Snapshot] = []
    private var token = UUID()
    private var lastWork: (() async throws -> PlanResponse)?

    init(client: PlanClient = ReplayPlanClient()) {
        self.client = client
    }

    var canUndo: Bool { !history.isEmpty }

    func discover(_ newRequest: PlanRequest) {
        request = newRequest
        excludedPlaceIDs = []
        history = []
        changeSummary = nil
        selectedPlaceID = nil
        let client = self.client
        run { try await client.discover(newRequest) }
    }

    func changeMinutes(_ minutes: Int) {
        change(summary: "남은 시간 \(request.availableMinutes)분 → \(minutes)분") { $0.availableMinutes = minutes }
    }

    func changeBudget(_ budget: Int?) {
        change(summary: "예산 \(Self.budgetText(request.budgetKRW)) → \(Self.budgetText(budget))") { $0.budgetKRW = budget }
    }

    func changeRadius(_ radius: Int) {
        change(summary: "거리 \(request.radiusM)m → \(radius)m") { $0.radiusM = radius }
    }

    func toggleCalm() {
        let turnOn = request.mood == nil
        change(summary: turnOn ? "차분한 곳으로" : "분위기는 상관없이") { $0.mood = turnOn ? "calm" : nil }
    }

    /// 닫혔거나 줄이 길어서 못 가게 된 곳을 빼고 다시 찾는다.
    func skip(_ scene: PlanScene) {
        selectedPlaceID = scene.placeId
        change(summary: "'\(scene.label)'에 못 가게 됨", skipping: scene.placeId) { _ in }
    }

    /// 마지막 변경을 되돌린다. 이미 받은 결과를 다시 보여준다.
    func undo() {
        guard let last = history.popLast() else { return }
        token = UUID()
        request = last.request
        excludedPlaceIDs = last.excludedPlaceIDs
        selectedPlaceID = last.selectedPlaceID
        changeSummary = last.summary
        phase = .loaded(last.response)
    }

    func retry() {
        guard let lastWork else { return }
        run(lastWork)
    }

    /// 진행 중인 요청을 버린다. 늦게 도착한 응답은 화면에 쓰지 않는다.
    func cancel() { token = UUID() }

    func simulateFailure() {
        token = UUID()
        phase = .failed
    }

    static func budgetText(_ budget: Int?) -> String {
        budget.map { "\($0.formatted())원" } ?? "제한 없음"
    }

    private func change(summary: String, skipping placeID: String? = nil, _ edit: (inout PlanRequest) -> Void) {
        guard case .loaded(let response) = phase else { return }
        history.append(Snapshot(request: request, excludedPlaceIDs: excludedPlaceIDs, selectedPlaceID: selectedPlaceID, summary: changeSummary, response: response))
        let previous = request
        var updated = request
        edit(&updated)
        if let placeID, !excludedPlaceIDs.contains(placeID) { excludedPlaceIDs.append(placeID) }
        request = updated
        changeSummary = summary
        let replan = ReplanRequest(previous: previous, updated: updated, excludedPlaceIDs: excludedPlaceIDs, selectedPlaceID: selectedPlaceID)
        let client = self.client
        run { try await client.replan(replan) }
    }

    private func run(_ work: @escaping () async throws -> PlanResponse) {
        lastWork = work
        let current = UUID()
        token = current
        phase = .loading
        Task {
            do {
                let response = try await work()
                guard token == current else { return }
                if response.status == .unavailable {
                    phase = .failed
                } else {
                    if !response.scenes.contains(where: { $0.placeId == selectedPlaceID }) {
                        selectedPlaceID = response.scenes.first?.placeId
                    }
                    phase = .loaded(response)
                }
            } catch {
                guard token == current else { return }
                phase = .failed
            }
        }
    }
}
