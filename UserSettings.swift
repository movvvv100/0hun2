import Combine
import Foundation

/// 사람마다 다른 걷는 속도와 여유 시간. 설정 화면의 @AppStorage와 같은 이름으로 저장한다.
enum WalkSettings {
    static let paceKey = "walkPace"
    static let bufferKey = "returnBuffer"
    static let normalPace = 67      // 분당 미터

    static var pace: Int {
        let saved = UserDefaults.standard.integer(forKey: paceKey)
        return saved > 0 ? saved : normalPace
    }
    static var buffer: Int { UserDefaults.standard.object(forKey: bufferKey) as? Int ?? 7 }
}

struct SavedPlace: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let kindTitle: String
    let latitude: Double
    let longitude: Double
    let address: String
    let foundFrom: String
}

/// 나중에 가려고 저장한 곳. 이 아이폰에만 둔다.
@MainActor
final class SavedPlaces: ObservableObject {
    @Published private(set) var places: [SavedPlace] = []
    private let storageKey = "savedPlaces"

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey), let saved = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            places = saved
        }
    }

    func contains(_ id: String) -> Bool { places.contains { $0.id == id } }

    func toggle(_ place: FoundPlace, from originName: String) {
        if contains(place.id) {
            remove(place.id)
            return
        }
        let new = SavedPlace(id: place.id, name: place.name, kindTitle: place.category.isEmpty ? place.kind.title : place.category,
                             latitude: place.latitude, longitude: place.longitude, address: place.address ?? "", foundFrom: originName)
        places.insert(new, at: 0)
        places = Array(places.prefix(100))
        save()
    }

    func remove(_ id: String) {
        places.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(places) { UserDefaults.standard.set(data, forKey: storageKey) }
    }
}
