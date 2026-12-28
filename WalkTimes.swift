import Combine
import CoreLocation
import Foundation
import MapKit

/// 위쪽에 보이는 몇 곳만 Apple 지도의 도보 길로 다시 잰다. 받지 못하면 직선거리로 추정한 값을 그대로 쓴다.
@MainActor
final class WalkTimes: ObservableObject {
    @Published private(set) var minutes: [String: Int] = [:]
    private var asked = Set<String>()
    private var originKey: UUID?

    func reset() {
        minutes = [:]
        asked = []
    }

    func load(_ places: [FoundPlace], from origin: CLLocationCoordinate2D, originKey key: UUID) async {
        if originKey != key {
            originKey = key
            minutes = [:]
            asked = []
        }
        var failures = 0
        for place in places where !asked.contains(place.id) {
            guard !Task.isCancelled, originKey == key, failures < 2 else { return }
            asked.insert(place.id)
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)))
            request.transportType = .walking
            do {
                let answer = try await MKDirections(request: request).calculateETA()
                guard originKey == key else { return }
                let value = max(1, Int((answer.expectedTravelTime / 60 * Double(WalkSettings.normalPace) / Double(WalkSettings.pace)).rounded(.up)))
                // 직선으로 가도 분당 120m를 넘어야 하는 값이면 도보 시간이 아니므로 버린다.
                if Double(place.distance) / Double(value) <= 120 { minutes[place.id] = value }
            } catch {
                asked.remove(place.id)
                failures += 1
            }
        }
    }
}
