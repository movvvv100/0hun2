import Foundation

/// 장소의 과거 스냅샷. 출발점, 현재 위치, 사용자의 원문, 이전 영업시간/도보 시간은 보관하지 않는다.
struct MemoryPlace: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let address: String?

    static func server(id: String, name: String, address: String?) -> Self {
        Self(id: "server-\(id)", name: name, address: address)
    }
}

enum VisitFeedback: String, Codable, CaseIterable {
    case good, notGood, unrated

    var title: String {
        switch self {
        case .good: return "좋았어요"
        case .notGood: return "아쉬웠어요"
        case .unrated: return "평가 없음"
        }
    }
}

struct SavedMemoryPlace: Codable, Identifiable, Equatable {
    let place: MemoryPlace
    let savedAt: Date
    var id: String { place.id }
}

/// 실제 GPS 방문을 추정하지 않는다. 사용자가 직접 확인한 방문만 남긴다.
struct VisitMemoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let place: MemoryPlace
    let confirmedAt: Date
    let purpose: String
    let feedback: VisitFeedback
}

struct VisitMemoryData: Codable, Equatable {
    private(set) var saved: [SavedMemoryPlace] = []
    private(set) var visits: [VisitMemoryEntry] = []

    var savedIDs: Set<String> { Set(saved.map(\.id)) }

    func isSaved(_ id: String) -> Bool { saved.contains { $0.id == id } }
    func hasVisit(_ id: UUID) -> Bool { visits.contains { $0.id == id } }

    @discardableResult
    mutating func toggle(_ place: MemoryPlace, at date: Date = Date()) -> Bool {
        if isSaved(place.id) {
            removeSaved(place.id)
            return false
        }
        saved.insert(SavedMemoryPlace(place: place, savedAt: date), at: 0)
        return true
    }

    @discardableResult
    mutating func record(id: UUID, place: MemoryPlace, at date: Date = Date(),
                         purpose: String, feedback: VisitFeedback) -> Bool {
        guard !hasVisit(id) else { return false }
        visits.insert(VisitMemoryEntry(id: id, place: place, confirmedAt: date, purpose: purpose, feedback: feedback), at: 0)
        return true
    }

    mutating func removeSaved(_ id: String) { saved.removeAll { $0.id == id } }
    mutating func removeVisit(_ id: UUID) { visits.removeAll { $0.id == id } }

    func latestVisit(placeID: String) -> VisitMemoryEntry? {
        visits.filter { $0.place.id == placeID }.max { $0.confirmedAt < $1.confirmedAt }
    }

    /// 과거 긍정 평가가 있어도 최근 평가는 덮어쓰지 않는다.
    /// 현재 후보로 다시 검증된 ID에 한해서만 사용한다. 서버/AI의 순위나 안전 조건을 바꾸지 않는다.
    var revisitIDs: Set<String> {
        var latest: [String: VisitMemoryEntry] = [:]
        for visit in visits {
            if latest[visit.place.id].map({ $0.confirmedAt >= visit.confirmedAt }) != true { latest[visit.place.id] = visit }
        }
        return savedIDs.union(latest.values.filter { $0.feedback == .good }.map { $0.place.id })
    }

    func monthVisits(at date: Date = Date(), calendar: Calendar = .current) -> [VisitMemoryEntry] {
        visits.filter { calendar.isDate($0.confirmedAt, equalTo: date, toGranularity: .month) }
    }

    /// 저장 장소와 실제 방문 기록은 서로 독립이다.
    mutating func clear() { self = Self() }
}

enum VisitMemoryPersistence {
    static let key = "localmate.visitMemory.v1"

    static func load(_ defaults: UserDefaults) -> VisitMemoryData {
        guard let bytes = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(VisitMemoryData.self, from: bytes) else { return VisitMemoryData() }
        return value
    }

    @discardableResult
    static func save(_ value: VisitMemoryData, to defaults: UserDefaults) -> Bool {
        guard let bytes = try? JSONEncoder().encode(value) else { return false }
        defaults.set(bytes, forKey: key)
        return true
    }
}
