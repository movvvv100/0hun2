import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI

enum PlaceKind: String, CaseIterable {
    case study, library, cafe, bakery, restaurant, culture, park, market, book

    var title: String {
        switch self {
        case .study: return "스터디카페"
        case .library: return "도서관"
        case .cafe: return "카페"
        case .bakery: return "빵·디저트"
        case .restaurant: return "식당"
        case .culture: return "전시·공연"
        case .park: return "공원"
        case .market: return "시장"
        case .book: return "서점"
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
        case .market: return "basket.fill"
        case .book: return "book.fill"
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
        case .market: return .pink
        case .book: return .indigo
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
    /// 업종 이름 (예: 일식 면 요리). 모르면 빈 문자열
    let category: String
    /// OpenStreetMap에 적힌 영업시간으로 본 지금 상태. 모르면 nil
    let isOpen: Bool?
    let hoursToday: String?
    /// 문 닫을 때까지 남은 분. 모르거나 24시간이면 nil
    let closesIn: Int?
    /// 서버가 계산한 값. 목적마다 맞는 정도(이름과 업종으로 판단), 지금 시각과 날씨 때문에 뺄 점수, 이용하는 데 드는 최소 시간, 체인 이름
    var fits: [String: Double]?
    var cut = 0.0
    var needMinutes = 10
    var chain: String?
    /// 한 사람이 보통 쓰는 돈의 어림값. 예산을 넘기 쉬운 업종을 뒤로 보내는 데만 쓰고 화면에는 적지 않는다.
    var usualCost: Int?
    /// 영업시간은 모르지만 이런 가게가 보통 닫는 시각인지
    var isLikelyClosed = false

    /// 서버(공공데이터)에서 받은 가게의 원래 번호. 다른 곳에서 온 장소면 nil
    var serverID: String? { Self.serverID(from: id) }

    static func serverID(from id: String) -> String? {
        id.hasPrefix("server-") ? String(id.dropFirst("server-".count)) : nil
    }

    init(id: String, name: String, kind: PlaceKind, latitude: Double, longitude: Double, address: String?, distance: Int, source: Source,
         category: String = "", isOpen: Bool? = nil, hoursToday: String? = nil, closesIn: Int? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
        self.distance = distance
        self.source = source
        self.category = category
        self.isOpen = isOpen
        self.hoursToday = hoursToday
        self.closesIn = closesIn
    }

    /// AI가 고른 곳. 거리는 앱에서 다시 잰다.
    init?(pick: AgentPick, from center: CLLocationCoordinate2D) {
        guard let kind = PlaceKind(rawValue: pick.kind) else { return nil }
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        self.init(id: "server-\(pick.id)", name: pick.name, kind: kind, latitude: pick.lat, longitude: pick.lon, address: pick.address,
                  distance: Int(origin.distance(from: CLLocation(latitude: pick.lat, longitude: pick.lon))), source: .publicData,
                  category: pick.category ?? "", isOpen: pick.isOpen, hoursToday: pick.hoursToday)
        isLikelyClosed = pick.likelyClosed ?? false
    }

    /// 직선거리에 1.3을 곱하고 설정한 걷는 속도로 나눈 추정값. 실제 길찾기 시간이 아니다.
    var walkMinutes: Int { max(1, Int((Double(distance) * 1.3 / Double(WalkSettings.pace)).rounded(.up))) }

    /// 왕복 도보와 여유 시간을 뺀, 머물 수 있는 시간
    func stayMinutes(within minutes: Int) -> Int { stayMinutes(within: minutes, walk: walkMinutes) }

    /// 문 닫는 시각을 알면 그 전까지만 센다.
    func stayMinutes(within minutes: Int, walk: Int) -> Int {
        let stay = minutes - walk * 2 - WalkSettings.buffer
        guard let closesIn else { return stay }
        return min(stay, closesIn - walk)
    }

    /// 찾는 메뉴나 종류가 이름이나 업종에 들어 있는지
    func matches(_ keywords: [String]) -> Bool {
        if keywords.isEmpty { return true }
        let text = Self.plain(name + category)
        return keywords.contains { text.contains(Self.plain($0)) }
    }

    static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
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
    /// 서버가 가게 목록을 아직 받고 있는지. 준비되면 저절로 더해진다.
    @Published private(set) var isServerPreparing = false
    /// 인터넷이 안 돼서 전에 받아 둔 목록을 쓰고 있는지
    @Published private(set) var usesSavedCopy = false
    /// 출발점의 지금 날씨. 모르면 nil
    @Published private(set) var weather: String?
    @Published private(set) var version = UUID()

    /// 이미 보여 준 목록에 더할 결과를 기다리는 중인지
    @Published private(set) var isUpdating = false

    private var raw: [FoundPlace] = []
    private var lastApple: [FoundPlace] = []
    private var lastServer: [FoundPlace] = []
    private var wanted = VisitIntent()
    private var pendingKey = ""
    /// 서버 목록은 출발점마다 한 번만 받는다. 목적을 바꿀 때는 받은 목록에서 고른다.
    private var serverAll: (key: UUID, answer: ServerAnswer, at: Date)?
    /// 영업 중인지가 바뀔 수 있어서 이 시간이 지나면 다시 받는다.
    private static let serverListLife: TimeInterval = 600
    private var rawKey = ""
    private var token = UUID()
    private var loadedOrigin: UUID?
    private var loadedIntent: VisitIntent?

    /// 지금 조건으로 찾은 결과가 준비됐는지
    func isReady(originKey: UUID, intent: VisitIntent) -> Bool {
        !isLoading && loadedOrigin == originKey && loadedIntent == intent
    }

    /// 다시 찾으면 더 나아질 수 있는지
    var needsRetry: Bool { !isUpdating && (appleSearchFailed || (!usedServer && !isServerPreparing)) }

    /// 가진 것부터 바로 보여 주고, Apple 지도와 서버 결과는 도착하는 대로 더한다.
    func load(center: CLLocationCoordinate2D, originKey: UUID, intent: VisitIntent, force: Bool = false) async {
        wanted = intent
        let key = "\(originKey.uuidString)|\(intent.kind.rawValue)"
        // 같은 검색이 진행 중이면 새로 시작하지 않고 조건만 바꿔 다시 고른다.
        if !force && key == pendingKey {
            publish(originKey)
            return
        }
        let current = UUID()
        token = current
        if force || key != rawKey {
            pendingKey = key
            rawKey = ""
            isUpdating = true
            if loadedOrigin != originKey {
                lastApple = []
                lastServer = []
                usedServer = false
                usesSavedCopy = false
                isServerPreparing = false
                weather = nil
            }
            var needsServer = true
            if !force, let all = serverAll, all.key == originKey, Date().timeIntervalSince(all.at) < Self.serverListLife {
                lastServer = all.answer.places
                usedServer = true
                usesSavedCopy = false
                isServerPreparing = false
                needsServer = false
            } else if lastServer.isEmpty {
                let copy = Self.savedCopy(near: center)
                lastServer = copy.isSavedCopy ? copy.places : Self.publicShops(near: center)
            }
            publish(originKey)

            let kind = intent.kind
            let asksServer = needsServer
            async let apple: Void = addApple(center: center, kind: kind, originKey: originKey, key: current)
            async let server: Void = addServer(center: center, isNeeded: asksServer, originKey: originKey, key: current)
            _ = await (apple, server)
            guard token == current else { return }
            pendingKey = ""
            isUpdating = false
            // 실패한 검색은 다음에 다시 시도한다.
            rawKey = appleSearchFailed ? "" : key
        }
        publish(originKey)
        if isServerPreparing { Task { await waitForServer(center: center, originKey: originKey, key: current) } }
    }

    private func addApple(center: CLLocationCoordinate2D, kind: VisitKind, originKey: UUID, key: UUID) async {
        let found = await Self.appleMaps(center: center, kind: kind)
        guard token == key else { return }
        appleSearchFailed = found == nil
        if let found { lastApple = found }
        publish(originKey)
    }

    private func addServer(center: CLLocationCoordinate2D, isNeeded: Bool, originKey: UUID, key: UUID) async {
        guard isNeeded else { return }
        let answer = await Self.serverPlaces(center: center)
        guard token == key else { return }
        if answer.isComplete { serverAll = (originKey, answer, Date()) }
        usedServer = answer.isComplete
        usesSavedCopy = answer.isSavedCopy
        isServerPreparing = answer.isPreparing
        weather = answer.weather ?? weather
        if answer.isComplete || answer.isSavedCopy {
            lastServer = answer.places
        } else if !answer.places.isEmpty {
            lastServer = answer.places + Self.publicShops(near: center)
        }
        publish(originKey)
    }

    /// 지금까지 모은 것에서 골라 화면에 올린다. 아직 하나도 없고 더 올 것이 있을 때만 '모으는 중'으로 둔다.
    private func publish(_ originKey: UUID) {
        raw = Self.merge(lastApple, lastServer)
        let chosen = Self.choose(from: raw, intent: wanted)
        places = chosen
        isLoading = chosen.isEmpty && isUpdating
        loadedOrigin = originKey
        loadedIntent = wanted
        version = UUID()
    }

    /// 서버가 뒤에서 받고 있는 가게 목록을 몇 번 더 물어보고, 오면 지금 목록에 더한다.
    private func waitForServer(center: CLLocationCoordinate2D, originKey: UUID, key: UUID) async {
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard token == key else { return }
            let answer = await Self.serverPlaces(center: center)
            guard token == key else { return }
            if answer.isComplete {
                serverAll = (originKey, answer, Date())
                lastServer = answer.places
                usedServer = true
                isServerPreparing = false
                publish(originKey)
                return
            }
            if !answer.isPreparing { break }
        }
        if token == key { isServerPreparing = false }
    }

    // MARK: - 고르기

    /// 목적에 맞는 정도(0이면 제외). 이름과 종류로만 판단하며, 실제로 조용한지는 알 수 없다.
    static func fit(_ place: FoundPlace, _ intent: VisitIntent) -> Double {
        let general = fit(place.kind, intent)
        guard general > 0, let known = place.fits?[intent.kind.rawValue] else {
            return general > 0 ? max(0.05, general - place.cut) : 0
        }
        guard known > 0 else { return 0 }
        let bonus = intent.quiet && [.study, .library, .park, .book].contains(place.kind) ? 0.2 : 0
        let isTight = intent.hasTimeLimit && place.stayMinutes(within: intent.maxMinutes) < place.needMinutes
        var isCostly = false
        if let budget = intent.budgetKRW, let cost = place.usualCost { isCostly = cost > budget }
        return max(0.05, known - place.cut) + bonus - (isTight ? 0.4 : 0) - (isCostly ? 0.35 : 0)
    }

    private static func isCandidate(_ place: FoundPlace, _ intent: VisitIntent, minimumStay: Int) -> Bool {
        guard fit(place.kind, intent) > 0, place.matches(intent.keywords), hasTime(for: place, intent) else { return false }
        if let known = place.fits?[intent.kind.rawValue], known <= 0 { return false }
        return place.stayMinutes(within: intent.maxMinutes) >= minimumStay
    }

    /// 영화관처럼 오래 걸리는 곳은 시간이 모자라면 아예 뺀다.
    private static func hasTime(for place: FoundPlace, _ intent: VisitIntent) -> Bool {
        guard intent.hasTimeLimit, place.needMinutes >= 60 else { return true }
        return place.stayMinutes(within: intent.maxMinutes) >= place.needMinutes
    }

    private static func fit(_ kind: PlaceKind, _ intent: VisitIntent) -> Double {
        if intent.excludesCafe && kind == .cafe { return 0 }
        let table: [PlaceKind: Double]
        switch intent.kind {
        case .work: table = [.study: 1, .library: 1, .cafe: 0.75]
        case .meal: table = [.restaurant: 1, .bakery: 0.4]
        case .coffee: table = [.cafe: 1, .bakery: 0.8]
        case .see: table = [.culture: 1, .park: 0.9, .market: 0.8, .book: 0.6, .library: 0.3]
        case .any: table = [.culture: 0.9, .cafe: 0.8, .restaurant: 0.8, .park: 0.8, .market: 0.7, .bakery: 0.6, .book: 0.6, .library: 0.5, .study: 0.2]
        }
        let base = table[kind] ?? 0
        guard base > 0, intent.quiet else { return base }
        return [.study, .library, .park, .book].contains(kind) ? base + 0.2 : base
    }

    static func score(_ place: FoundPlace, _ intent: VisitIntent) -> Double {
        0.6 * fit(place, intent) + 0.4 * exp(-Double(place.distance) / 600) + (place.source == .appleMaps ? 0.03 : 0) - (place.isOpen == false ? 1 : 0)
    }

    /// 200m, 500m, 1km 구간에서 골고루 골라, 넓게 찾을수록 새 장소가 더해지게 한다.
    static func choose(from raw: [FoundPlace], intent: VisitIntent) -> [FoundPlace] {
        let minimumStay = max(10, (intent.minMinutes ?? 0) / 2)
        let ranked = raw
            .filter { isCandidate($0, intent, minimumStay: minimumStay) }
            .map { (place: $0, score: score($0, intent)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.place.id < $1.place.id }
            .map { $0.place }
        // 큰 건물 하나가 목록을 다 차지하지 않게, 같은 자리에서는 3곳, 같은 체인은 2곳까지만 앞에 둔다.
        var perSpot: [String: Int] = [:]
        var perChain: [String: Int] = [:]
        var front: [FoundPlace] = []
        var rest: [FoundPlace] = []
        for place in ranked {
            let spot = "\(Int((place.latitude * 10_000).rounded()))|\(Int((place.longitude * 10_000).rounded()))"
            perSpot[spot, default: 0] += 1
            let chain = place.chain ?? place.id
            perChain[chain, default: 0] += 1
            if perSpot[spot, default: 0] <= 3 && (perChain[chain, default: 0] <= 2 || !intent.keywords.isEmpty) { front.append(place) } else { rest.append(place) }
        }
        let usable = front + rest
        var chosen: [FoundPlace] = []
        for (low, high) in [(-1, 200), (200, 500), (500, maxRadius)] {
            chosen += usable.filter { $0.distance > low && $0.distance <= high }.prefix(8)
        }
        let ids = Set(chosen.map { $0.id })
        return usable.filter { ids.contains($0.id) }
    }

    // MARK: - 모으기

    private static func merge(_ apple: [FoundPlace], _ shops: [FoundPlace]) -> [FoundPlace] {
        func plain(_ name: String) -> String { FoundPlace.plain(name) }
        // 같은 가게면 공공데이터 쪽을 남긴다. AI가 고르거나 뺄 수 있는 것은 공공데이터 가게뿐이다.
        let known = shops.map { (name: plain($0.name), distance: $0.distance) }.filter { !$0.name.isEmpty }
        // Apple 지도 장소에는 시각과 날씨 점수가 없다. 같은 종류의 서버 가게가 모두 깎였으면 똑같이 깎는다.
        var cuts: [PlaceKind: Double] = [:]
        for shop in shops where shop.fits != nil { cuts[shop.kind] = min(cuts[shop.kind] ?? 1, shop.cut) }
        let timed = apple.map { place -> FoundPlace in
            var place = place
            place.cut = place.isOpen == nil ? (cuts[place.kind] ?? 0) : 0
            place.isLikelyClosed = place.cut >= 0.45
            return place
        }
        return shops + timed.filter { place in
            let name = plain(place.name)
            return !known.contains { abs($0.distance - place.distance) < 150 && ($0.name.contains(name) || name.contains($0.name)) }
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

        // 검색 셋을 한꺼번에 보낸다. 차례로 기다리면 느린 곳에서 12초까지 걸린다.
        let nearby = MKLocalPointsOfInterestRequest(center: center, radius: CLLocationDistance(maxRadius))
        nearby.pointOfInterestFilter = MKPointOfInterestFilter(including: categories)
        async let nearbyItems = run(MKLocalSearch(request: nearby))
        async let firstItems = search(words.first, near: center)
        async let secondItems = search(words.count > 1 ? words[1] : nil, near: center)
        for found in await [nearbyItems, firstItems, secondItems] {
            guard let found else { continue }
            items += found
            succeeded = true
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

    private static func search(_ word: String?, near center: CLLocationCoordinate2D) async -> [MKMapItem]? {
        guard let word else { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = word
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: 2000, longitudinalMeters: 2000)
        return await run(MKLocalSearch(request: request))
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
            let category: String?
            let open: Bool?
            let hoursToday: String?
            let closesIn: Int?
            let fits: [String: Double]?
            let cut: Double?
            let needMinutes: Int?
            let chain: String?
            let usualCost: Int?
            let likelyClosed: Bool?

            enum CodingKeys: String, CodingKey {
                case id, name, kind, lat, lon, address, category, open, fits, cut, chain
                case needMinutes = "need_min"
                case usualCost = "usual_cost"
                case likelyClosed = "likely_closed"
                case hoursToday = "hours_today"
                case closesIn = "closes_in"
            }
        }
        struct Weather: Decodable {
            let temperature: Int
            let sky: String
            enum CodingKeys: String, CodingKey {
                case temperature = "temperature_c"
                case sky
            }
        }
        let places: [Item]?
        let weather: Weather?
        let messageCode: String?

        enum CodingKeys: String, CodingKey {
            case places, weather
            case messageCode = "message_code"
        }
    }

    private struct ServerAnswer {
        var places: [FoundPlace] = []
        var isComplete = false
        var isPreparing = false
        var isSavedCopy = false
        var weather: String?
    }

    /// 주소는 ServerConfig에서 읽는다. 연결하지 못하면 nil
    private static func serverPlaces(center: CLLocationCoordinate2D) async -> ServerAnswer {
        guard let base = ServerConfig.base,
              var parts = URLComponents(url: base.appendingPathComponent("v1/places"), resolvingAgainstBaseURL: false) else { return ServerAnswer() }
        parts.queryItems = [
            URLQueryItem(name: "lat", value: String(center.latitude)),
            URLQueryItem(name: "lon", value: String(center.longitude)),
            URLQueryItem(name: "radius", value: String(maxRadius)),
            URLQueryItem(name: "kind", value: VisitKind.any.rawValue)
        ]
        guard let url = parts.url else { return ServerAnswer() }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 14)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode,
              let reply = try? JSONDecoder().decode(ServerReply.self, from: data) else { return savedCopy(near: center) }
        if status == 200 { saveCopy(data, center: center) }
        return ServerAnswer(places: places(in: reply, from: center), isComplete: status == 200, isPreparing: reply.messageCode == "STILL_LOADING",
                            weather: reply.weather.map { "\($0.temperature)°C \($0.sky)" })
    }

    // 마지막으로 받은 목록. 지하철처럼 연결이 끊기는 곳에서 쓴다. 출발점이 300m 넘게 달라졌으면 쓰지 않는다.
    private static var copyURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("last_places.json")
    }

    private static func saveCopy(_ data: Data, center: CLLocationCoordinate2D) {
        guard let copyURL, (try? data.write(to: copyURL, options: .atomic)) != nil else { return }
        UserDefaults.standard.set([center.latitude, center.longitude], forKey: "lastPlacesCenter")
    }

    private static func savedCopy(near center: CLLocationCoordinate2D) -> ServerAnswer {
        guard let copyURL, let at = UserDefaults.standard.array(forKey: "lastPlacesCenter") as? [Double], at.count == 2,
              CLLocation(latitude: at[0], longitude: at[1]).distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude)) < 300,
              let data = try? Data(contentsOf: copyURL),
              let reply = try? JSONDecoder().decode(ServerReply.self, from: data) else { return ServerAnswer() }
        // 영업 중인지는 받은 때의 값이라 믿을 수 없으므로 뺀다.
        return ServerAnswer(places: places(in: reply, from: center, keepsHours: false), isSavedCopy: true)
    }

    private static func places(in reply: ServerReply, from center: CLLocationCoordinate2D, keepsHours: Bool = true) -> [FoundPlace] {
        let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
        return (reply.places ?? []).compactMap { item -> FoundPlace? in
            guard let placeKind = PlaceKind(rawValue: item.kind) else { return nil }
            let distance = Int(origin.distance(from: CLLocation(latitude: item.lat, longitude: item.lon)))
            guard distance <= maxRadius else { return nil }
            var place = FoundPlace(id: "server-\(item.id)", name: item.name, kind: placeKind, latitude: item.lat, longitude: item.lon,
                              address: item.address, distance: distance, source: .publicData,
                              category: item.category ?? "", isOpen: keepsHours ? item.open : nil, hoursToday: item.hoursToday, closesIn: keepsHours ? item.closesIn : nil)
            place.fits = item.fits
            place.needMinutes = item.needMinutes ?? 10
            place.chain = item.chain
            place.usualCost = item.usualCost
            if keepsHours {
                place.cut = item.cut ?? 0
                place.isLikelyClosed = item.likelyClosed ?? false
            }
            return place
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
