import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI

enum PlaceKind: String, CaseIterable {
    case study, library, cafe, bakery, restaurant, culture, park

    var title: String {
        switch self {
        case .study: return "스터디카페"
        case .library: return "도서관"
        case .cafe: return "카페"
        case .bakery: return "빵·디저트"
        case .restaurant: return "식당"
        case .culture: return "전시·공연"
        case .park: return "공원"
        }
    }
    var symbol: String {
        switch self {
        case .study: return "laptopcomputer"
        case .library: return "books.vertical.fill"
        case .cafe: return "cup.and.saucer.fill"
        case .bakery: return "birthday.cake.fill"
        case .restaurant: return "fork.knife"
        case .culture: return "theatermasks.fill"
        case .park: return "tree.fill"
        }
    }
    var tint: Color {
        switch self {
        case .study, .library: return .teal
        case .cafe: return .brown
        case .bakery: return .yellow
        case .restaurant: return .orange
        case .culture: return .purple
        case .park: return .green
        }
    }
}

struct FoundPlace: Identifiable, Equatable {
    enum Source: Equatable { case appleMaps, publicData }

    let id: String
    let name: String
    let kind: PlaceKind
    let latitude: Double
    let longitude: Double
    let address: String?
    let distance: Int       // 출발점에서 직선거리(m)
    let source: Source

    /// 직선거리에 1.3을 곱하고 시속 4km로 나눈 추정값. 실제 길찾기 시간이 아니다.
    var walkMinutes: Int { max(1, Int((Double(distance) * 1.3 / 67).rounded(.up))) }

    /// 왕복 도보와 여유 7분을 뺀, 머물 수 있는 시간
    func stayMinutes(within minutes: Int) -> Int { minutes - walkMinutes * 2 - 7 }
}

/// 출발점 1km 안의 실제 장소를 모은다. Apple 지도 검색에 서버의 전국 공공데이터 가게 목록을 더한다.
/// 서버에 연결하지 못하면 앱에 넣어 둔 용산구 목록을 비상용으로 쓴다.
@MainActor
final class PlaceFinder: ObservableObject {
    static let maxRadius = 1000

    @Published private(set) var places: [FoundPlace] = []
    @Published private(set) var isLoading = false
    @Published private(set) var appleSearchFailed = false
    /// 서버의 전국 가게 목록을 받았는지
    @Published private(set) var usedServer = false
    @Published private(set) var version = UUID()

    private var raw: [FoundPlace] = []
    private var rawKey = ""
    private var token = UUID()
    private var loadedOrigin: UUID?
    private var loadedIntent: VisitIntent?

    /// 지금 조건으로 찾은 결과가 준비됐는지
    func isReady(originKey: UUID, intent: VisitIntent) -> Bool {
        !isLoading && loadedOrigin == originKey && loadedIntent == intent
    }

    /// 다시 찾으면 더 나아질 수 있는지
    var needsRetry: Bool { appleSearchFailed || !usedServer }

    func load(center: CLLocationCoordinate2D, originKey: UUID, intent: VisitIntent, force: Bool = false) async {
        let current = UUID()
        token = current
        let key = "\(originKey.uuidString)|\(intent.kind.rawValue)"
        if force || key != rawKey {
            isLoading = true
            places = []
            async let appleResult = Self.appleMaps(center: center, kind: intent.kind)
            async let serverResult = Self.serverPlaces(center: center, kind: intent.kind)
            let apple = await appleResult
            let server = await serverResult
            guard token == current else { return }
            appleSearchFailed = apple == nil
            usedServer = server != nil
            raw = Self.merge(apple ?? [], server ?? Self.publicShops(near: center))
            // 실패한 검색은 다음에 다시 시도한다.
            rawKey = apple == nil ? "" : key
        }
        places = Self.choose(from: raw, intent: intent)
        loadedOrigin = originKey
        loadedIntent = intent
        isLoading = false
        version = UUID()
    }

    // MARK: - 고르기

    /// 목적에 맞는 정도(0이면 제외). 이름과 종류로만 판단하며, 실제로 조용한지는 알 수 없다.
    static func fit(_ kind: PlaceKind, _ intent: VisitIntent) -> Double {
        if intent.excludesCafe && kind == .cafe { return 0 }
        let table: [PlaceKind: Double]
        switch intent.kind {
        case .work: table = [.study: 1, .library: 1, .cafe: 0.75]
        case .meal: table = [.restaurant: 1, .bakery: 0.4]
        case .coffee: table = [.cafe: 1, .bakery: 0.8]
        case .see: table = [.culture: 1, .park: 0.9, .library: 0.3]
        case .any: table = [.culture: 0.9, .cafe: 0.8, .restaurant: 0.8, .park: 0.8, .bakery: 0.6, .library: 0.5, .study: 0.2]
        }
        let base = table[kind] ?? 0
        guard base > 0, intent.quiet else { return base }
        return [.study, .library, .park].contains(kind) ? base + 0.2 : base
    }

    static func score(_ place: FoundPlace, _ intent: VisitIntent) -> Double {
        0.6 * fit(place.kind, intent) + 0.4 * exp(-Double(place.distance) / 600) + (place.source == .appleMaps ? 0.03 : 0)
    }

    /// 200m, 500m, 1km 구간에서 골고루 골라, 넓게 찾을수록 새 장소가 더해지게 한다.
    static func choose(from raw: [FoundPlace], intent: VisitIntent) -> [FoundPlace] {
        let minimumStay = max(10, (intent.minMinutes ?? 0) / 2)
        let usable = raw
            .filter { fit($0.kind, intent) > 0 && $0.stayMinutes(within: intent.maxMinutes) >= minimumStay }
            .map { (place: $0, score: score($0, intent)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.place.id < $1.place.id }
            .map { $0.place }
        var chosen: [FoundPlace] = []
        for (low, high) in [(-1, 200), (200, 500), (500, maxRadius)] {
            chosen += usable.filter { $0.distance > low && $0.distance <= high }.prefix(8)
        }
        let ids = Set(chosen.map { $0.id })
        return usable.filter { ids.contains($0.id) }
    }

    // MARK: - 모으기

    private static func merge(_ apple: [FoundPlace], _ shops: [FoundPlace]) -> [FoundPlace] {
        func plain(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }
        let known = apple.map { (name: plain($0.name), distance: $0.distance) }
        return apple + shops.filter { shop in
            let name = plain(shop.name)
            return !known.contains { abs($0.distance - shop.distance) < 150 && ($0.name.contains(name) || name.contains($0.name)) }
        }
    }

    private static func appleMaps(center: CLLocationCoordinate2D, kind: VisitKind) async -> [FoundPlace]? {
        let categories: [MKPointOfInterestCategory]
        let words: [String]
        switch kind {
        case .work:
            categories = [.cafe, .library]
            words = ["스터디카페", "카페"]
        case .meal:
            categories = [.restaurant, .bakery]
            words = ["음식점"]
        case .coffee:
            categories = [.cafe, .bakery]
            words = ["카페"]
        case .see:
            categories = [.museum, .theater, .movieTheater, .park]
            words = ["전시", "공원"]
        case .any:
            categories = [.cafe, .restaurant, .bakery, .museum, .theater, .movieTheater, .park, .library]
            words = ["카페", "음식점"]
        }
        var items: [MKMapItem] = []
        var succeeded = false

        let nearby = MKLocalPointsOfInterestRequest(center: center, radius: CLLocationDistance(maxRadius))
        nearby.pointOfInterestFilter = MKPointOfInterestFilter(including: categories)
        if let found = await run(MKLocalSearch(request: nearby)) {
            items += found
            succeeded = true
        }
        for word in words {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = word
            request.resultTypes = .pointOfInterest
            request.region = MKCoordinateRegion(center: center, latitudinalMeters: 2000, longitudinalMeters: 2000)
            if let found = await run(MKLocalSearch(request: request)) {
                items += found
                succeeded = true
            }
        }
        guard succeeded else { return nil }

        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        var seen = Set<String>()
        return items.compactMap { item in
            guard let name = item.name, let placeKind = kindOf(item, name: name) else { return nil }
            let coordinate = item.placemark.coordinate
            let distance = Int(origin.distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)))
            let id = "apple-\(name)-\(Int(coordinate.latitude * 10000))-\(Int(coordinate.longitude * 10000))"
            guard distance <= maxRadius, seen.insert(id).inserted else { return nil }
            return FoundPlace(id: id, name: name, kind: placeKind, latitude: coordinate.latitude, longitude: coordinate.longitude,
                              address: item.placemark.title, distance: distance, source: .appleMaps)
        }
    }

    /// 검색 하나를 4초까지만 기다린다. 결과가 0건이면 빈 배열, 연결 실패면 nil
    private static func run(_ search: MKLocalSearch) async -> [MKMapItem]? {
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { search.cancel() }
        }
        defer { timeout.cancel() }
        do {
            return try await search.start().mapItems
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        } catch {
            return nil
        }
    }

    private static func kindOf(_ item: MKMapItem, name: String) -> PlaceKind? {
        if name.contains("스터디") || name.contains("독서실") { return .study }
        switch item.pointOfInterestCategory {
        case .some(.cafe): return .cafe
        case .some(.library): return .library
        case .some(.bakery): return .bakery
        case .some(.restaurant): return .restaurant
        case .some(.museum), .some(.theater), .some(.movieTheater): return .culture
        case .some(.park): return .park
        default: return nil
        }
    }

    // MARK: - 서버 (전국 공공데이터)

    private struct ServerReply: Decodable {
        struct Item: Decodable {
            let id: String
            let name: String
            let kind: String
            let lat: Double
            let lon: Double
            let address: String
        }
        let places: [Item]
    }

    /// 서버 주소는 Info.plist의 LocalMateServerURL에서 읽는다. 연결하지 못하면 nil
    private static func serverPlaces(center: CLLocationCoordinate2D, kind: VisitKind) async -> [FoundPlace]? {
        guard let base = Bundle.main.object(forInfoDictionaryKey: "LocalMateServerURL") as? String,
              var parts = URLComponents(string: base) else { return nil }
        parts.path = "/v1/places"
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(center.latitude)),
            URLQueryItem(name: "lon", value: String(center.longitude)),
            URLQueryItem(name: "radius", value: String(maxRadius)),
            URLQueryItem(name: "kind", value: kind.rawValue)
        ]
        guard let url = parts.url else { return nil }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try? JSONDecoder().decode(ServerReply.self, from: data) else { return nil }
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        return reply.places.compactMap { item in
            guard let placeKind = PlaceKind(rawValue: item.kind) else { return nil }
            let distance = Int(origin.distance(from: CLLocation(latitude: item.lat, longitude: item.lon)))
            guard distance <= maxRadius else { return nil }
            return FoundPlace(id: "server-\(item.id)", name: item.name, kind: placeKind, latitude: item.lat, longitude: item.lon,
                              address: item.address, distance: distance, source: .publicData)
        }
    }

    // MARK: - 비상용 공공데이터 (소상공인시장진흥공단 상가정보 2026년 9월, 용산구)

    private struct Shop {
        let name: String
        let kind: PlaceKind
        let latitude: Double
        let longitude: Double
        let address: String
    }

    private static let shops: [Shop] = {
        guard let url = Bundle.main.url(forResource: "yongsan_shops", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["shops"] as? [[Any]] else { return [] }
        return rows.compactMap { row in
            guard row.count == 5, let name = row[0] as? String, let kindName = row[1] as? String, let kind = PlaceKind(rawValue: kindName),
                  let latitude = row[2] as? Double, let longitude = row[3] as? Double, let address = row[4] as? String else { return nil }
            return Shop(name: name, kind: kind, latitude: latitude, longitude: longitude, address: address)
        }
    }()

    private static func publicShops(near center: CLLocationCoordinate2D) -> [FoundPlace] {
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        var seen = Set<String>()
        return shops.compactMap { shop in
            let distance = Int(origin.distance(from: CLLocation(latitude: shop.latitude, longitude: shop.longitude)))
            let id = "shop-\(shop.name)-\(shop.address)"
            guard distance <= maxRadius, seen.insert(id).inserted else { return nil }
            return FoundPlace(id: id, name: shop.name, kind: shop.kind, latitude: shop.latitude, longitude: shop.longitude,
                              address: shop.address, distance: distance, source: .publicData)
        }
    }
}
