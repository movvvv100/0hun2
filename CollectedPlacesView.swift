import CoreLocation
import SwiftUI

/// 수집한 실제 장소를 조건에 맞는 순서로 보여준다.
struct CollectedPlacesView: View {
    @Binding var intent: VisitIntent
    @Binding var radius: Int
    @Binding var skippedIDs: [String]
    @ObservedObject var agent: AgentStore
    @ObservedObject var memory: VisitMemoryStore
    let speech: SpeechInputModel
    let onEvent: (SituationEvent, String?) -> Void
    let onSay: (String) -> Void
    let onMove: (AgentReply.Elsewhere) -> Void
    let places: [FoundPlace]
    let isLoading: Bool
    let appleSearchFailed: Bool
    let usedServer: Bool
    let isServerPreparing: Bool
    let isUpdating: Bool
    let usesSavedCopy: Bool
    let originName: String
    let originCoordinate: CLLocationCoordinate2D
    let onRetry: () -> Void
    let onShowEngineDemo: () -> Void
    let onClose: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var limit = 6
    @State private var timeMap: TimeMapInput?
    @Binding var isExpanded: Bool

    /// 접었을 때 목록 높이. 작은 아이폰에서는 지도가 보이도록 줄인다.
    static var listHeight: CGFloat { min(340, UIScreen.main.bounds.height - 440) }
    /// 펼치면 위쪽 막대 바로 아래까지 올라온다.
    static var fullListHeight: CGFloat { max(listHeight, UIScreen.main.bounds.height - 405) }

    private let muted = Color.white.opacity(0.66)

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Capsule().fill(Color.white.opacity(0.3)).frame(width: 38, height: 5).padding(.top, 10).padding(.bottom, 12)
                    .frame(maxWidth: .infinity).contentShape(Rectangle())
                    .onTapGesture { isExpanded.toggle() }
                    .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityLabel(isExpanded ? "결과 접기" : "결과 펼치기")
                    .accessibilityAction { isExpanded.toggle() }
                titleBar
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 12).onEnded { drag in
                if drag.translation.height < -24 { isExpanded = true }
                if drag.translation.height > 24 { isExpanded = false }
            })
            ScrollViewReader { scroller in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {          // 목록이 짧다. Lazy로 하면 위로 돌아갈 때 줄이 비어 보이기도 한다
                    AgentPicksView(agent: agent, memory: memory, onEvent: onEvent, onSay: onSay, onMove: onMove, origin: originCoordinate, originName: originName).id("top")
                    situationSection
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
                        if places.isEmpty && agent.reply == nil && !agent.isAsking { emptyNotice }
                        if !places.isEmpty { Text("그 밖에 모은 곳 \(places.count)곳").font(.system(size: 13, weight: .bold)).foregroundStyle(.white).padding(.top, 6) }
                        ForEach(places.prefix(limit)) { place in row(place) }
                        if places.count > limit {
                            smallButton("\(places.count - limit)곳 더 보기", symbol: "chevron.down") { limit += 12 }
                        }
                        if !places.isEmpty { unverifiedNotice }
                    }
                    #if DEBUG
                    // Xcode의 실행 옵션에 -enginePreview 1 을 넣었을 때만 보인다. 그냥 실행하면 발표 화면에 나오지 않는다.
                    if UserDefaults.standard.bool(forKey: "enginePreview") {
                        Button(action: onShowEngineDemo) {
                            Text("검증된 정보로 추천하는 화면 미리보기 (가상 장소)").font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
                                .frame(maxWidth: .infinity).frame(height: 40)
                        }
                        .buttonStyle(.plain)
                    }
                    #endif
                }
                .padding(.horizontal, 20).padding(.bottom, 22)
            }
            .frame(maxHeight: isExpanded ? Self.fullListHeight : Self.listHeight)
            .onChange(of: agent.answerID) { _, _ in withAnimation { scroller.scrollTo("top", anchor: .top) } }
            .onChange(of: agent.noteID) { _, _ in withAnimation { scroller.scrollTo("top", anchor: .top) } }
            }
            if agent.reply != nil || agent.going != nil {
                Divider().overlay(Color.white.opacity(0.12))
                SituationBar(agent: agent, speech: speech, onEvent: onEvent, onSay: onSay)
            }
        }
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28).fill(.regularMaterial).ignoresSafeArea(edges: .bottom)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.9), value: isExpanded)
        .shadow(color: .black.opacity(0.12), radius: 22, y: -8)
        #if DEBUG
        .onChange(of: agent.answerID) { _, _ in
            if UserDefaults.standard.bool(forKey: "timeMapDemo") { openTimeMap() }
        }
        #endif
        .fullScreenCover(item: $timeMap) { input in
            TimeMapView(input: input, memory: memory) { value in
                intent.minMinutes = nil
                intent.maxMinutes = value
            }
        }
    }

    private func openTimeMap() {
        timeMap = agent.timeMapInput(origin: originCoordinate, name: originName, intent: intent,
                                     radius: radius, skipped: skippedIDs)
    }

    private var titleBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 21, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("\(originName) 출발 · \(radius)m 안 · \(intent.summary)").font(.system(size: 12)).foregroundStyle(muted).lineLimit(2)
            }
            Spacer()
            if agent.going == nil && ServerConfig.base != nil {
                Button(action: openTimeMap) {
                    Label("시간 지도", systemImage: "map.fill").font(.caption.bold()).fixedSize()
                        .padding(.horizontal, 10).frame(height: 34)
                        .foregroundStyle(.mint).background(Color.mint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain).disabled(agent.isAsking)
            }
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
        if agent.going != nil { return "가는 중이에요" }
        if let course = agent.reply?.course { return "\(course.stops.count == 3 ? "세" : "두") 곳을 잇는 코스" }
        let what: String
        switch intent.kind {
        case .any: what = "들를 만한 곳"
        case .work: what = "작업할 만한 곳"
        case .meal: what = "식사할 곳"
        case .coffee: what = "카페"
        case .see: what = "구경할 곳"
        }
        let count = places.count + (agent.reply?.places.count ?? 0)
        if count == 0 { return agent.reply?.messageCode == "NOT_COVERED" ? "찾아 드릴 수 없는 곳이에요" : "갈 만한 곳이 없어요" }
        return "\(what) \(count)곳"
    }

    // MARK: - 장소 한 줄

    private func row(_ place: FoundPlace) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: place.kind.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(place.kind.tint)
                    .frame(width: 40, height: 40).background(place.kind.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(place.name).font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                    Text("\(place.category.isEmpty ? place.kind.title : place.category), 걸어서 약 \(place.walkMinutes)분").font(.system(size: 12)).foregroundStyle(muted)
                    if intent.hasTimeLimit { Text(stayText(place)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.white.opacity(0.9)) }
                    if place.isOpen == false { Text("지금은 닫혀 있다고 나와요").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange) } else if place.isLikelyClosed { Text("이 시간엔 닫는 곳이 많아요").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange) }
                    if let address = place.address { Text(address).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1) }
                    MemoryHint(store: memory, id: place.id)
                }
                Spacer(minLength: 0)
                MemoryBookmark(store: memory, place: MemoryPlace(id: place.id, name: place.name, address: place.address))
            }
            HStack(spacing: 8) {
                smallButton("길찾기", symbol: "figure.walk") { if let url = MapLinks.walking(to: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)) { openURL(url) } }
                smallButton("영업 확인", symbol: "magnifyingglass") { if let url = MapLinks.info(name: place.name, address: place.address) { openURL(url) } }
                smallButton("여긴 못 가요", symbol: "nosign") { skippedIDs.append(place.id) }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func stayText(_ place: FoundPlace) -> String {
        "최대 \(VisitIntent.durationText(place.stayMinutes(within: intent.maxMinutes))) 머물 수 있어요"
    }

    // MARK: - 상황 변경

    private var situationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("지금 조건 (눌러서 바꾸기)").font(.system(size: 12, weight: .semibold)).foregroundStyle(muted)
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
                Button {
                    skippedIDs.removeLast()
                    onEvent(.refresh, nil)
                } label: {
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
        Text("도보 시간은 직선거리로 추정했어요. 영업 여부·가격·실제로 조용한지는 확인하지 않았으니 가기 전에 '영업 확인'을 눌러 주세요.\n장소: Apple 지도, 소상공인시장진흥공단 상가(상권)정보, © OpenStreetMap contributors. 날씨: Open-Meteo")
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

    private var updatingNotice: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text("먼저 찾은 곳이에요. 더 찾는 중이에요.").font(.system(size: 12)).foregroundStyle(muted)
        }
        .frame(minHeight: 34)
    }

    private var preparingNotice: some View {
        notice("이 동네 가게 목록을 받고 있어요", "처음 찾는 동네는 1분쯤 걸려요. 오면 저절로 더해져요.", tint: .white)
    }

    private var savedCopyNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice("인터넷에 연결하지 못했어요", "이 근처에서 전에 받아 둔 가게 목록을 보여주고 있어요.", tint: .orange)
            smallButton("다시 시도", symbol: "arrow.clockwise", action: onRetry)
        }
    }

    private var serverNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice("전국 가게 목록 서버에 연결하지 못했어요", "Mac에서 서버가 켜져 있는지 확인해 주세요. 지금은 Apple 지도와 저장된 용산구 목록만 써요.", tint: .orange)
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
                .frame(maxWidth: .infinity).frame(height: 36)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
    }
}
