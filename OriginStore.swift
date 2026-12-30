import Combine
import CoreLocation
import Foundation
import MapKit

/// 출발하고 돌아올 지점. 현재 위치, 검색한 동네, 용산역(실제 근거를 조사하는 곳) 중에서 고른다.
@MainActor
final class OriginStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let pilotCoordinate = CLLocationCoordinate2D(latitude: 37.5299, longitude: 126.9648)

    /// 한 번에 고르는 동네. 팝업 자료가 있는 곳이다.
    struct Spot { let name: String; let latitude: Double; let longitude: Double }
    static let spots = [Spot(name: "홍대입구역", latitude: 37.5572, longitude: 126.9245), Spot(name: "성수역", latitude: 37.5446, longitude: 127.0559)]

    @Published private(set) var name = "용산역"
    @Published private(set) var coordinate = OriginStore.pilotCoordinate
    @Published private(set) var isPilot = true
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    /// 출발점이 바뀔 때마다 새 값이 된다. 화면은 이 값을 보고 이전 결과를 닫는다.
    @Published private(set) var version = UUID()

    private let manager = CLLocationManager()
    private var isWaitingForLocation = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func useCurrentLocation() {
        message = nil
        switch manager.authorizationStatus {
        case .notDetermined:
            isWaitingForLocation = true
            isBusy = true
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            isWaitingForLocation = true
            isBusy = true
            manager.requestLocation()
        default:
            stopWaiting("위치 권한이 꺼져 있어요. 동네 이름으로 검색해 주세요.")
        }
    }

    func usePilot() {
        isWaitingForLocation = false
        isBusy = false
        message = nil
        change(name: "용산역", coordinate: Self.pilotCoordinate, isPilot: true)
    }

    func use(_ spot: Spot) {
        isWaitingForLocation = false
        isBusy = false
        message = nil
        change(name: spot.name, coordinate: CLLocationCoordinate2D(latitude: spot.latitude, longitude: spot.longitude), isPilot: false)
    }

    func search(_ query: String) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isWaitingForLocation = false
        isBusy = true
        message = nil
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        do {
            let response = try await MKLocalSearch(request: request).start()
            isBusy = false
            guard let item = response.mapItems.first else {
                message = "'\(text)'을(를) 찾지 못했어요. 역이나 동네 이름으로 다시 검색해 주세요."
                return
            }
            change(name: item.name ?? text, coordinate: item.placemark.coordinate, isPilot: false)
        } catch {
            isBusy = false
            message = "'\(text)'을(를) 찾지 못했어요. 이름이나 인터넷 연결을 확인해 주세요."
        }
    }

    private func change(name: String, coordinate: CLLocationCoordinate2D, isPilot: Bool) {
        self.name = name
        self.coordinate = coordinate
        self.isPilot = isPilot
        version = UUID()
    }

    private func stopWaiting(_ text: String) {
        isWaitingForLocation = false
        isBusy = false
        message = text
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard isWaitingForLocation else { return }
        switch manager.authorizationStatus {
        case .notDetermined: break
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        default: stopWaiting("위치 권한이 꺼져 있어요. 동네 이름으로 검색해 주세요.")
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isWaitingForLocation, let location = locations.last else { return }
        isWaitingForLocation = false
        isBusy = false
        change(name: "현재 위치", coordinate: location.coordinate, isPilot: false)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard isWaitingForLocation else { return }
        stopWaiting("현재 위치를 가져오지 못했어요. 동네 이름으로 검색해 주세요.")
    }
}
