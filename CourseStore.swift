import Combine
import CoreLocation
import Foundation
import SwiftUI

struct CourseStop: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    let kind: String
    let category: String?
    let lat: Double
    let lon: Double
    /// 앞 장소(1차는 출발점)에서 걸어오는 시간
    let walkMinutes: Int
    let stayMinutes: Int
    let isOpen: Bool?
    let hoursToday: String?
    let onMap: String?
    /// 도착할 때쯤이면 보통 닫는 종류인지. 영업시간을 알면 false
    let likelyClosed: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, kind, category, lat, lon
        case walkMinutes = "walk_min"
        case stayMinutes = "stay_min"
        case isOpen = "open"
        case hoursToday = "hours_today"
        case onMap = "on_map"
        case likelyClosed = "likely_closed"
    }

    var placeKind: PlaceKind { PlaceKind(rawValue: kind) ?? .restaurant }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var label: String {
        if let category, !category.isEmpty { return category }
        return placeKind.title
    }
}

struct Course: Decodable, Equatable, Identifiable {
    let id: String
    let stops: [CourseStop]
    let backMinutes: Int
    let totalMinutes: Int

    enum CodingKeys: String, CodingKey {
        case id, stops
        case backMinutes = "back_min"
        case totalMinutes = "total_min"
    }
}

/// AI 없이 1차 → 2차 코스를 서버에서 받는다.
@MainActor
final class CourseStore: ObservableObject {
    @Published private(set) var courses: [Course] = []
    @Published private(set) var isLoading = false
    @Published private(set) var failed = false
    private var token = UUID()

    private struct Reply: Decodable { let courses: [Course] }

    var isActive: Bool { isLoading || failed || !courses.isEmpty }

    func reset() {
        token = UUID()
        courses = []
        isLoading = false
        failed = false
    }

    func load(center: CLLocationCoordinate2D, maxMinutes: Int?, excluded: [String]) async {
        let current = UUID()
        token = current
        isLoading = true
        failed = false
        let answer = await Self.fetch(center: center, maxMinutes: maxMinutes, excluded: excluded)
        guard token == current else { return }
        isLoading = false
        courses = answer ?? []
        failed = answer == nil
    }

    private static func fetch(center: CLLocationCoordinate2D, maxMinutes: Int?, excluded: [String]) async -> [Course]? {
        guard let base = ServerConfig.base,
              var parts = URLComponents(url: base.appendingPathComponent("v1/course"), resolvingAgainstBaseURL: false) else { return nil }
        var items = [
            URLQueryItem(name: "lat", value: String(center.latitude)),
            URLQueryItem(name: "lon", value: String(center.longitude)),
            URLQueryItem(name: "first", value: "meal"),
            URLQueryItem(name: "second", value: "coffee"),
            URLQueryItem(name: "pace", value: String(WalkSettings.pace)),
            URLQueryItem(name: "buffer_min", value: String(WalkSettings.buffer))
        ]
        if let maxMinutes { items.append(URLQueryItem(name: "max_minutes", value: String(maxMinutes))) }
        if !excluded.isEmpty { items.append(URLQueryItem(name: "exclude", value: excluded.prefix(60).joined(separator: ","))) }
        parts.queryItems = items
        guard let url = parts.url else { return nil }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.courses
    }
}

/// 1차 → 2차를 한 장으로 보여준다.
struct CourseCard: View {
    let course: Course
    let isPicked: Bool
    let onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isPicked ? "추천 코스" : "1차 → 2차").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.teal)
                Spacer()
                Text("모두 \(VisitIntent.durationText(course.totalMinutes))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.white.opacity(0.8))
            }
            ForEach(Array(course.stops.enumerated()), id: \.element.id) { index, stop in
                stopRow(stop, number: index + 1)
            }
            Text("돌아오는 길 약 \(course.backMinutes)분 · 여유 \(WalkSettings.buffer)분").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
            Button(action: onStart) {
                Text("이 코스로 갈게요").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity).frame(height: 42).background(Color.teal, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.teal.opacity(isPicked ? 0.6 : 0.25), lineWidth: 1))
    }

    private func stopRow(_ stop: CourseStop, number: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.black)
                .frame(width: 24, height: 24).background(stop.placeKind.tint, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.white).lineLimit(2)
                Text("걸어서 약 \(stop.walkMinutes)분 · \(stop.stayMinutes)분 머물기 · \(stop.label)").font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.66))
                if stop.likelyClosed == true { Text("이 시간엔 닫는 곳이 많아요").font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange) }
                if let hours = stop.hoursToday { Text("오늘 \(hours)").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.66)) }
                if stop.onMap == "not_found" {
                    Text("카카오맵에서 찾지 못했어요. 문을 닫았을 수 있어요.").font(.system(size: 11)).foregroundStyle(Color.orange)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
