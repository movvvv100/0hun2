import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications

/// 코스에서 다음에 갈 곳
struct NextStop: Codable, Equatable {
    let placeID: String
    let name: String
    let latitude: Double
    let longitude: Double
    let stayMinutes: Int
    /// 여기서 출발점까지 돌아가는 시간
    let backMinutes: Int
}

/// 지금 가 있는 곳. 앱을 껐다 켜도 남는다.
struct ActiveVisit: Codable, Equatable {
    let placeID: String
    let placeName: String
    let latitude: Double
    let longitude: Double
    /// 여기서 다음 목적지(코스면 2차, 아니면 출발점)까지 걷는 시간
    let walkMinutes: Int
    let originName: String
    let originLatitude: Double
    let originLongitude: Double
    let startedAt: Date
    /// 출발점에 돌아와 있어야 하는 시각. 시간을 정하지 않았으면 nil
    let returnBy: Date?
    /// 코스의 1차에서 일어날 시각. 코스가 아니면 nil
    var plannedLeave: Date?
    var next: NextStop?
    /// 출발할 때 정해 둔 여유 시간. 나중에 설정을 바꿔도 이미 예약한 알림과 어긋나지 않는다.
    var buffer: Int? = WalkSettings.buffer

    /// 나서야 하는 시각. 마지막 장소에서는 정해 둔 여유 시간을 뺀다.
    var leaveBy: Date? { plannedLeave ?? returnBy?.addingTimeInterval(-Double(walkMinutes + (buffer ?? 7)) * 60) }
    var headingTo: String { next?.name ?? originName }
    var isOver: Bool { (returnBy?.addingTimeInterval(3600) ?? startedAt.addingTimeInterval(12 * 3600)) < Date() }
}

/// 고른 곳에 가 있는 동안 나설 시각을 알려 준다.
@MainActor
final class VisitStore: ObservableObject {
    @Published private(set) var visit: ActiveVisit?
    @Published private(set) var notificationsOff = false

    private let storageKey = "activeVisit"
    private let notificationIDs = ["leave-soon", "leave-now"]

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey), let saved = try? JSONDecoder().decode(ActiveVisit.self, from: data), !saved.isOver {
            visit = saved
        }
    }

    func start(_ newVisit: ActiveVisit) {
        clearNotifications()
        visit = newVisit
        notificationsOff = false
        if let data = try? JSONEncoder().encode(newVisit) { UserDefaults.standard.set(data, forKey: storageKey) }
        if newVisit.leaveBy != nil { Task { await schedule(newVisit) } }
    }

    func end() {
        clearNotifications()
        visit = nil
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    private func clearNotifications() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: notificationIDs)
    }

    private func schedule(_ target: ActiveVisit) async {
        guard let leaveBy = target.leaveBy else { return }
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        guard visit == target else { return }
        guard allowed else {
            notificationsOff = true
            return
        }
        await add(notificationIDs[0], at: leaveBy.addingTimeInterval(-300), title: "5분 뒤에 나서야 해요", target: target)
        await add(notificationIDs[1], at: leaveBy, title: "지금 나서야 해요", target: target)
        // 예약하는 사이에 방문을 끝냈으면 알림도 지운다.
        if visit == nil { clearNotifications() }
    }

    private func add(_ id: String, at date: Date, title: String, target: ActiveVisit) async {
        let wait = date.timeIntervalSinceNow
        guard wait > 20, visit == target else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "\(target.placeName)에서 \(target.headingTo)까지 걸어서 약 \(target.walkMinutes)분이에요."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

/// 지도 아래에 보이는 방문 중 카드
struct ActiveVisitCard: View {
    let visit: ActiveVisit
    let notificationsOff: Bool
    let onGo: () -> Void
    let onReturn: () -> Void
    let onNext: (NextStop) -> Void
    let onReplan: (PlaceMemory.Reason?) -> Void
    let onEnd: () -> Void

    var body: some View {
        TimelineView(.periodic(from: visit.startedAt, by: 15)) { timeline in
            VStack(alignment: .leading, spacing: 12) {
                texts(now: timeline.date)
                HStack(spacing: 8) {
                    actionButton("가는 길", symbol: "figure.walk", action: onGo)
                    if let next = visit.next {
                        actionButton("2차로 이동", symbol: "arrow.right.circle.fill", action: { onNext(next) })
                    } else {
                        actionButton("돌아가는 길", symbol: "arrow.uturn.backward", action: onReturn)
                    }
                }
                HStack(spacing: 8) {
                    Menu {
                        Button("오늘 문 닫았어요") { onReplan(.closedToday) }
                        Button("없어진 가게예요") { onReplan(.gone) }
                        Button("다른 곳에 가고 싶어요") { onReplan(nil) }
                    } label: { actionLabel("다시 찾기", symbol: "arrow.triangle.2.circlepath") }
                    actionButton("끝내기", symbol: "checkmark", action: onEnd)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.teal.opacity(0.4), lineWidth: 1))
        }
    }

    private func texts(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(visit.placeName).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(1)
            Text(headline(now: now)).font(.system(size: 21, weight: .bold, design: .rounded))
                .foregroundStyle(isLate(now: now) ? Color.orange : Color.white).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            if notificationsOff {
                Text("알림이 꺼져 있어요. 설정 앱에서 LOCALMATE 알림을 켜면 나설 시각을 알려드려요.")
                    .font(.system(size: 11)).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func isLate(now: Date) -> Bool {
        guard let leaveBy = visit.leaveBy else { return false }
        return leaveBy <= now
    }

    private func headline(now: Date) -> String {
        guard let leaveBy = visit.leaveBy else { return "편하게 있다 오세요" }
        let left = Int((leaveBy.timeIntervalSince(now) / 60).rounded(.up))
        if left <= 0 { return "지금 나서야 해요" }
        return "\(clock(leaveBy))에 나서세요 · \(VisitIntent.durationText(left)) 남음"
    }

    private var detail: String {
        if let next = visit.next { return "다음은 \(next.name) · 걸어서 약 \(visit.walkMinutes)분" }
        guard let returnBy = visit.returnBy else { return "\(visit.originName)까지 걸어서 약 \(visit.walkMinutes)분" }
        return "걸어서 약 \(visit.walkMinutes)분 + 여유 \(visit.buffer ?? 7)분 → \(clock(returnBy))까지 \(visit.originName)"
    }

    private func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { actionLabel(title, symbol: symbol) }.buttonStyle(.plain)
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(Color.white)
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
    }
}
