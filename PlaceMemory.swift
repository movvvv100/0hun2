import Combine
import Foundation

/// 문을 닫았다고 알려 준 곳을 이 아이폰에 기억한다. 서버로 보내 다른 사람과 나누지는 않는다.
@MainActor
final class PlaceMemory: ObservableObject {
    enum Reason: String, Codable { case closedToday, gone }

    struct Record: Codable, Identifiable {
        let id: String
        let name: String
        let reason: Reason
        let savedAt: Date

        var isActive: Bool { reason == .gone || Calendar.current.isDateInToday(savedAt) }
    }

    @Published private(set) var records: [Record] = []
    private let storageKey = "placeMemory"

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey), let saved = try? JSONDecoder().decode([Record].self, from: data) {
            records = saved.filter { $0.isActive }
        }
    }

    var hiddenIDs: Set<String> { Set(records.filter { $0.isActive }.map { $0.id }) }

    func mark(id: String, name: String, reason: Reason) {
        records.removeAll { $0.id == id }
        records.append(Record(id: id, name: name, reason: reason, savedAt: Date()))
        save()
    }

    func remove(_ id: String) {
        records.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: storageKey) }
    }
}
