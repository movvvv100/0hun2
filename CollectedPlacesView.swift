import CoreLocation
import SwiftUI

/// 수집한 실제 장소를 조건에 맞는 순서로 보여준다.
struct CollectedPlacesView: View {
    @Binding var intent: VisitIntent
    @Binding var radius: Int
    @Binding var skippedIDs: [String]
    @ObservedObject var memory: PlaceMemory
    @ObservedObject var saved: SavedPlaces
    /// Apple 지도의 도보 길로 잰 시간. 없으면 직선거리로 추정한다.
    let walkMinutes: [String: Int]
    let picks: [PickedPlace]
    let agentPhase: AgentStore.Phase
    let onAsk: (String) -> Void
    let courses: [Course]
    let isCourseLoading: Bool
    let courseFailed: Bool
    let onStartCourse: (Course) -> Void
    let places: [FoundPlace]
    let isLoading: Bool
    let appleSearchFailed: Bool
    let usedServer: Bool
    let isServerPreparing: Bool
    let isUpdating: Bool
    let usesSavedCopy: Bool
    let weather: String?
    let originName: String
    let originCoordinate: CLLocationCoordinate2D
    let onRetry: () -> Void
    let onStart: (FoundPlace, Int) -> Void
    let onClose: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var question = ""
    @State private var sort = SortOrder.best
    @State private var limit = CollectedPlacesView.pageSize
    @FocusState private var isAsking: Bool

    private let muted = Color.white.opacity(0.66)
    private static let pageSize = 8

    private enum SortOrder: String, CaseIterable, Identifiable {
        case best = "추천순"
        case near = "가까운 순"
        case stay = "오래 머물 수 있는 순"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.white.opacity(0.25)).frame(width: 38, height: 5).padding(.top, 10).padding(.bottom, 12)
            titleBar
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    askSection
                    situationSection
                    agentSection
                    courseSection
                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("주변 장소를 모으는 중이에요").font(.system(size: 13)).foregroundStyle(muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 80)
                    } else {
                        if isUpdating {
                            updatingNotice
                        } else {
                            if appleSearchFailed { failedNotice }
                            if isServerPreparing { preparingNotice } else if usesSavedCopy { savedCopyNotice } else if !usedServer { serverNotice }
                        }
                        if places.isEmpty { emptyNotice }
                        if others.count > 1 { listHeader }
                        ForEach(Array(others.prefix(limit).enumerated()), id: \.element.id) { index, place in
                            row(place, isTop: index == 0 && picks.isEmpty && sort == .best)
                        }
                        if others.count > limit { moreButton }
                        if !places.isEmpty { unverifiedNotice }
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 22)
            }
            .frame(maxHeight: 470)
        }
        .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
        .shadow(color: .black.opacity(0.12), radius: 22, y: -8)
    }

    private var others: [FoundPlace] {
        let ids = Set(picks.map { $0.id })
        let rest = places.filter { !ids.contains($0.id) }
        switch sort {
        case .best: return rest
        case .near: return rest.sorted { $0.distance < $1.distance }
        case .stay: return rest.sorted { stay(at: $0) > stay(at: $1) }
        }
    }

    private func walk(to place: FoundPlace) -> Int { walkMinutes[place.id] ?? place.walkMinutes }
    private func stay(at place: FoundPlace) -> Int { place.stayMinutes(within: intent.maxMinutes, walk: walk(to: place)) }

    private var listHeader: some View {
        HStack {
            Text(picks.isEmpty ? "모은 곳" : "그 외 모은 곳").font(.system(size: 12, weight: .semibold)).foregroundStyle(muted)
            Spacer()
            Menu {
                ForEach(SortOrder.allCases) { order in
                    Button(order.rawValue) { sort = order }.disabled(order == .stay && !intent.hasTimeLimit)
                }
            } label: {
                Label(sort.rawValue, systemImage: "arrow.up.arrow.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(minHeight: 36)
            }
        }
    }

    private var moreButton: some View {
        Button { limit += 12 } label: {
            Text("\(others.count - limit)곳 더 보기").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 44).background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    // MARK: - AI

    private var askSection: some View {
        HStack(spacing: 8) {
            TextField("예: 거기 닫혔고 30분밖에 없어", text: $question)
                .font(.system(size: 14)).foregroundStyle(.white).submitLabel(.send).focused($isAsking)
                .onSubmit { send() }
                .padding(.horizontal, 13).frame(height: 44)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
            Button { send() } label: {
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                    .frame(width: 44, height: 44).background(Color.teal.opacity(canSend ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain).disabled(!canSend).accessibilityLabel("바뀐 상황 보내기")
        }
    }

    private var isThinking: Bool {
        if case .thinking = agentPhase { return true }
        return false
    }

    private var canSend: Bool { !isThinking && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard canSend else { return }
        onAsk(question.trimmingCharacters(in: .whitespacesAndNewlines))
        question = ""
        isAsking = false
    }

    @ViewBuilder
    private var agentSection: some View {
        switch agentPhase {
        case .idle:
            EmptyView()
        case .thinking:
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text("상황을 읽고 고르는 중이에요").font(.system(size: 12, weight: .semibold)).foregroundStyle(muted)
            }
            .frame(height: 34)
        case .failed(let reason):
            Text("\(reason) AI 없이 조건에 맞는 순서로 보여드려요.").font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        case .answered(let reply):
            if !picks.isEmpty || reply.course != nil {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Label(reply.isFromAI ? "AI가 고른 곳" : "말한 상황에 맞는 곳", systemImage: reply.isFromAI ? "sparkles" : "checkmark.circle").font(.system(size: 14, weight: .bold)).foregroundStyle(.teal)
                        Spacer()
                        if let weather = reply.weather { Text(weather).font(.system(size: 11, weight: .semibold)).foregroundStyle(muted) }
                    }
                    ForEach(picks) { pick in row(pick.place, isTop: true, pick: pick) }
                    if let course = reply.course { CourseCard(course: course, isPicked: true, onStart: { onStartCourse(course) }) }
                    traceSection(reply)
                }
            } else if !reply.isFromAI {
                Text(reply.understood == false ? "문장에서 시간이나 목적을 찾지 못했어요. 위에서 골라 주세요." : "지금 갈 만한 곳을 자신 있게 고르지 못했어요. 아래에서 영업 확인을 하고 골라 주세요.")
                    .font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var courseSection: some View {
        if isCourseLoading {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text("1차와 2차를 이어 보는 중이에요").font(.system(size: 12, weight: .semibold)).foregroundStyle(muted)
            }
            .frame(height: 34)
        } else if courseFailed {
            Text("코스를 만들지 못했어요. 아래에서 한 곳씩 골라 주세요.").font(.system(size: 12)).foregroundStyle(.orange)
        }
        ForEach(courses) { course in
            CourseCard(course: course, isPicked: false, onStart: { onStartCourse(course) })
        }
    }

    private func traceSection(_ reply: AgentReply) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(reply.toolTrace.enumerated()), id: \.offset) { _, step in
                    Text(step.text).font(.system(size: 11, weight: .semibold))
                    if let why = step.why, !why.isEmpty {
                        Text(why).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let reason = reply.fallback { Text("\(AgentStore.explain(reason)) 정해진 규칙으로 골랐어요.").font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
                if let model = reply.model { Text("모델 · \(model)").font(.system(size: 11)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
        } label: {
            Text(reply.isFromAI ? "AI가 쓴 도구 \(reply.toolTrace.count)번" : "AI 없이 찾은 방법").font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(muted).tint(Color.white.opacity(0.66))
    }

    private var titleBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 21, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("\(originName) 출발 · \(radius)m 안 · \(intent.summary)\(weather.map { " · " + $0 } ?? "")").font(.system(size: 12)).foregroundStyle(muted).lineLimit(2)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(Color.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("결과 닫기")
        }
        .padding(.horizontal, 20).padding(.bottom, 14)
    }

    private var title: String {
        if isLoading { return "찾는 중이에요" }
        let what: String
        switch intent.kind {
        case .any: what = "들를 만한 곳"
        case .work: what = "작업할 만한 곳"
        case .meal: what = "식사할 곳"
        case .coffee: what = "카페"
        case .see: what = "구경할 곳"
        }
        return "\(what) \(places.count)곳"
    }

    // MARK: - 장소 한 줄

    private func row(_ place: FoundPlace, isTop: Bool, pick: PickedPlace? = nil) -> some View {
        let measured = walkMinutes[place.id]
        let walk = self.walk(to: place)
        let stay = self.stay(at: place)
        let kindText = place.category.isEmpty ? place.kind.title : place.category
        let walkText = "\(kindText) · 걸어서 \(measured == nil ? "약 " : "")\(walk)분 · 직선 \(place.distance)m"
        let reasonText = (pick?.reasons ?? []).joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: place.kind.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(place.kind.tint)
                    .frame(width: 40, height: 40).background(place.kind.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    if isTop && pick == nil { Text("조건에 가장 가까워요").font(.system(size: 10, weight: .bold)).foregroundStyle(.teal) }
                    Text(place.name).font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                    Text(walkText).font(.system(size: 12)).foregroundStyle(muted)
                    if let hours = place.hoursToday { hoursText(hours, isOpen: place.isOpen) }
                    if place.isLikelyClosed { Text("이 시간엔 닫는 곳이 많아요. 영업 확인을 해 보세요.").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                    if intent.hasTimeLimit {
                        Text(stayText(stay)).font(.system(size: 12, weight: .semibold)).foregroundStyle(stay < 10 ? Color.orange : Color.white.opacity(0.9))
                    }
                    if !reasonText.isEmpty {
                        Text(reasonText).font(.system(size: 12)).foregroundStyle(.teal).fixedSize(horizontal: false, vertical: true)
                    }
                    mapStatus(pick?.onMap)
                    if let address = place.address, !address.isEmpty { Text(address).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button { onStart(place, walk) } label: {
                    Label("여기로 갈게요", systemImage: "figure.walk").font(.system(size: 12, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(isTop ? Color.black : Color.white).frame(maxWidth: .infinity).frame(height: 40)
                        .background(isTop ? Color.teal : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
                }
                .buttonStyle(.plain)
                smallButton("영업 확인", symbol: "clock") { openInfo(place, mapURL: pick?.mapURL) }
                moreMenu(place)
            }
        }
        .padding(12)
        .background(Color.white.opacity(isTop ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(isTop ? Color.teal.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
    }

    private func stayText(_ minutes: Int) -> String {
        minutes < 10 ? "다녀오기엔 시간이 빠듯해요" : "최대 \(VisitIntent.durationText(minutes)) 머물 수 있어요"
    }

    private func hoursText(_ hours: String, isOpen: Bool?) -> some View {
        let isClosed = isOpen == false
        return Text((isClosed ? "지금은 닫혀 있을 수 있어요" : "영업 중일 것으로 보여요") + " · 오늘 \(hours)")
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(isClosed ? Color.orange : Color.green)
    }

    @ViewBuilder
    private func mapStatus(_ status: String?) -> some View {
        if status == "found" {
            Text("카카오맵에 있는 곳이에요").font(.system(size: 11)).foregroundStyle(muted)
        } else if status == "not_found" {
            Text("카카오맵에서 찾지 못했어요. 문을 닫았을 수 있어요.").font(.system(size: 11)).foregroundStyle(.orange)
        }
    }

    private func moreMenu(_ place: FoundPlace) -> some View {
        Menu {
            Button("오늘 문 닫았어요") { memory.mark(id: place.id, name: place.name, reason: .closedToday) }
            Button("없어진 가게예요") { memory.mark(id: place.id, name: place.name, reason: .gone) }
            Button(saved.contains(place.id) ? "저장 취소" : "저장하기") { saved.toggle(place, from: originName) }
            Button("이번에만 뺄게요") { skippedIDs.append(place.id) }
            ShareLink("친구에게 보내기", item: shareText(place))
            Button("길찾기만 열기") {
                let end = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
                if let url = MapLinks.walking(from: originCoordinate, to: end) { openURL(url) }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                .frame(width: 44, height: 40).background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
        }
        .accessibilityLabel("\(place.name) 빼기와 길찾기")
    }

    private func shareText(_ place: FoundPlace) -> String {
        let link = infoURL(place)?.absoluteString ?? ""
        return "\(place.name) 어때? \(originName)에서 걸어서 약 \(place.walkMinutes)분이래.\n\(link)"
    }

    private func openInfo(_ place: FoundPlace, mapURL: String?) {
        if let mapURL, let url = URL(string: mapURL) {
            openURL(url)
        } else if let url = infoURL(place) {
            openURL(url)
        }
    }

    /// 영업시간과 가격을 직접 확인하도록 네이버 지도 검색을 연다.
    private func infoURL(_ place: FoundPlace) -> URL? {
        let words = (place.address ?? "").split(separator: " ").filter { $0 != "대한민국" && !$0.contains(",") && Int($0) == nil }
        let area = words.prefix(2).joined(separator: " ")
        let query = "\(area) \(place.name)".trimmingCharacters(in: .whitespaces)
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) else { return nil }
        return URL(string: "https://map.naver.com/p/search/\(encoded)")
    }

    // MARK: - 상황 변경

    private var situationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("상황이 바뀌면 여기서 바꾸세요").font(.system(size: 12, weight: .semibold)).foregroundStyle(muted)
            HStack(spacing: 7) {
                Menu {
                    ForEach(VisitIntent.timeChoices, id: \.self) { value in
                        Button(VisitIntent.durationText(value)) {
                            intent.minMinutes = nil
                            intent.maxMinutes = value
                        }
                    }
                } label: { chip(intent.timeText, symbol: "clock", isOn: false) }
                Menu {
                    ForEach(VisitKind.allCases) { kind in Button(kind.title) { intent.kind = kind } }
                } label: { chip(intent.kind.title, symbol: intent.kind.symbol, isOn: false) }
                Menu {
                    ForEach([200, 500, 1000], id: \.self) { value in Button("\(value)m 안") { radius = value } }
                } label: { chip("\(radius)m", symbol: "mappin.and.ellipse", isOn: false) }
                Button { intent.quiet.toggle() } label: { chip("조용히", symbol: "leaf", isOn: intent.quiet) }
            }
            .buttonStyle(.plain)
            if !skippedIDs.isEmpty {
                Button { skippedIDs.removeLast() } label: {
                    Label("못 간다고 한 \(skippedIDs.count)곳 뺐어요 · 하나 되돌리기", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.teal).frame(height: 30)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chip(_ text: String, symbol: String, isOn: Bool) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(isOn ? Color.black : Color.white)
            .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 38)
            .background(isOn ? Color.teal : Color.white.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
    }

    // MARK: - 안내

    private var unverifiedNotice: some View {
        Text("'약'이 붙은 도보 시간은 직선거리로 추정했어요. 영업시간은 OpenStreetMap에 적힌 내용이라 실제와 다를 수 있고, 안 보이면 모르는 곳이에요. 가격과 조용한 정도는 알 수 없으니 가기 전에 '영업 확인'을 눌러 주세요.\n장소: Apple 지도, 소상공인시장진흥공단 상가(상권)정보, © OpenStreetMap contributors")
            .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5)).fixedSize(horizontal: false, vertical: true)
    }

    private var emptyNotice: some View {
        notice("이 조건으로 찾은 곳이 없어요", "거리나 시간을 넓히거나 목적을 바꿔 보세요. 조건을 마음대로 바꾸지는 않아요.", tint: .white)
    }

    private var failedNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice("Apple 지도 검색에 연결하지 못했어요", places.isEmpty ? "인터넷 연결을 확인하고 다시 시도해 주세요." : "공공데이터 장소만 보여주고 있어요.", tint: .orange)
            smallButton("다시 시도", symbol: "arrow.clockwise", action: onRetry)
        }
    }

    private var preparingNotice: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text("이 동네 가게 목록을 받는 중이에요. 준비되면 저절로 더해져요.").font(.system(size: 12)).foregroundStyle(muted)
        }
        .frame(minHeight: 34)
    }

    private var updatingNotice: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text("먼저 찾은 곳이에요. 더 찾는 중이에요.").font(.system(size: 12)).foregroundStyle(muted)
        }
        .frame(minHeight: 34)
    }

    private var savedCopyNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice("인터넷에 연결하지 못했어요", "이 근처에서 전에 받아 둔 가게 목록을 보여주고 있어요.", tint: .orange)
            smallButton("다시 시도", symbol: "arrow.clockwise", action: onRetry)
        }
    }

    private var serverNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice("전국 가게 목록 서버에 연결하지 못했어요", "쉬고 있던 서버가 켜지는 데 1분쯤 걸릴 수 있어요. 지금은 Apple 지도와 저장된 용산구 목록만 써요.", tint: .orange)
            if !appleSearchFailed { smallButton("다시 시도", symbol: "arrow.clockwise", action: onRetry) }
        }
    }

    private func notice(_ title: String, _ text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(tint)
            Text(text).font(.system(size: 12)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private func smallButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
    }
}

enum MapLinks {
    /// Apple 지도 도보 길찾기. 출발지를 주지 않으면 지금 있는 곳에서 출발한다.
    static func walking(from start: CLLocationCoordinate2D? = nil, to end: CLLocationCoordinate2D) -> URL? {
        var parts = URLComponents(string: "https://maps.apple.com/")
        var items = [URLQueryItem(name: "daddr", value: "\(end.latitude),\(end.longitude)"), URLQueryItem(name: "dirflg", value: "w")]
        if let start { items.append(URLQueryItem(name: "saddr", value: "\(start.latitude),\(start.longitude)")) }
        parts?.queryItems = items
        return parts?.url
    }
}
