import SwiftUI
import MapKit
import CoreLocation
import Speech
import AVFoundation
import UIKit

private enum TagPhase: Equatable { case idle, queued, flying, done }

/// 지도 위에서 빨려 들어가는 이름표. 실제로 찾은 장소 하나와 짝을 이룬다.
private struct PlaceTag: Identifiable {
    let place: FoundPlace
    let displayDistance: Double
    let angle: Double
    let spin: Double
    /// 이름이 다른 이름표와 겹치는지. 겹치면 빨려 들어올 때만 보여 준다.
    let isCrowded: Bool
    var phase: TagPhase = .idle
    var flightStartedAt: Double = 0

    var id: String { place.id }
}

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var plan = PlanStore()
    @StateObject private var origin = OriginStore()
    @StateObject private var finder = PlaceFinder()
    @StateObject private var agent = AgentStore()
    @State private var intent = VisitIntent()
    @State private var skippedIDs: [String] = []
    @State private var showEngineDemo = false
    @State private var tagsVersion: UUID?
    @StateObject private var speech = SpeechInputModel()
    @StateObject private var haptics = AbsorbHaptics()
    @State private var lastAbsorbedAt = 0.0
    @State private var lastAbsorbedTint = Color.teal
    @State private var showPrompt = false
    @State private var showQuickShop = false
    @State private var didAskLocation = false
    @State private var visitContext = ""
    @State private var locationPressTask: Task<Void, Never>?
    @State private var locationIsPressed = false
    @State private var locationDidLongPress = false
    @State private var radius = 200
    @State private var collectedCount = 0
    @State private var holdStartedAt: Double?
    /// 손을 뗀 시각. 여기서부터 1초 안에 결과를 연다.
    @State private var releasedAt: Double?
    /// 글로 찾을 때는 넓히는 연출을 줄이고 바로 보여 준다.
    @State private var isQuickSearch = false
    @State private var sessionID = UUID()
    @State private var isSearching = false
    @State private var isHolding = false
    @State private var showResults = false
    @State private var isPanelExpanded = false
    @State private var selectedSituation: String? = nil
    @State private var tags: [PlaceTag] = []
    @State private var animationNow = Date().timeIntervalSinceReferenceDate
    @State private var pressTask: Task<Void, Never>?
    @State private var mapPosition: MapCameraPosition = .region(
        MKCoordinateRegion(center: OriginStore.pilotCoordinate, span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008))
    )

    private let situations = ["플랜 B", "쉴 곳", "1·2차", "동네 구경", "팝업", "데이트"]
    /// 결과에 보여줄 곳. 수집한 장소 중 반경 안이고 못 간다고 하지 않은 곳
    private var visiblePlaces: [FoundPlace] {
        finder.places.filter { $0.distance <= radius && !skippedIDs.contains($0.id) }
    }
    /// 추천에 이미 나온 곳을 뺀 나머지
    private var otherPlaces: [FoundPlace] {
        let picked = Set((agent.reply?.places ?? []).map { $0.placeID })
        return visiblePlaces.filter { !picked.contains($0.id) }
    }

    /// 지도에는 추천을 가리지 않게 가까운 곳부터 조금만 올린다. 아래 목록에는 모두 나온다.
    private var mapPlaces: [FoundPlace] {
        let picked = agent.reply?.places ?? []
        return Array(otherPlaces.filter { place in !picked.contains { abs($0.lat - place.latitude) < 0.0003 && abs($0.lon - place.longitude) < 0.0004 } }.prefix(picked.isEmpty ? 40 : 12))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            mapLayer

            VStack(spacing: 10) {
                header
                if !showResults { briefingPanel }
                Spacer()
                if showResults {
                    resultsPanel
                        .layoutPriority(1)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    searchControl
                        .padding(.horizontal, 22)
                        .padding(.bottom, 24)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            guard !didAskLocation else { return }
            didAskLocation = true
            reloadPlaces()
            origin.useCurrentLocation()
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "demo") { Task { await playDemo() } }
            #endif
        }
        .sheet(isPresented: $showEngineDemo) {
            PlanResultView(store: plan, originName: origin.name, originCoordinate: origin.coordinate, onClose: { showEngineDemo = false })
                .preferredColorScheme(.dark)
        }
        .onChange(of: intent) { _, _ in
            reloadPlaces()
            refreshPicksIfNeeded()
        }
        .onChange(of: finder.version) { _, _ in
            if !isSearching && !showResults { rebuildTags() }
        }
        .onChange(of: radius) { _, newRadius in
            if showResults {
                refreshPicksIfNeeded()
            }
        }
        .onChange(of: origin.version) { _, _ in resetForNewOrigin() }
        .onChange(of: agent.route) { _, route in if route != nil { focusMap() } }
        .onChange(of: agent.answerID) { _, _ in
            guard showResults else { return }
            isPanelExpanded = false       // 새로 고른 곳을 지도에서도 보게 한다
            focusMap()
        }
        .sheet(isPresented: $showQuickShop) {
            QuickShopSheet(center: origin.coordinate, originName: origin.name, minutes: intent.hasTimeLimit ? intent.maxMinutes : nil)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showPrompt) {
            VisitPromptSheet(context: $visitContext, intent: $intent, speech: speech, origin: origin) {
                exploreNearby(quick: !visitContext.isEmpty)
                if !visitContext.isEmpty { ask(AgentStore.Question(text: visitContext)) }
            }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.88), value: showResults)
    }

    private var mapLayer: some View {
        Map(position: $mapPosition) {
            ForEach(tags) { item in
                let progress = flightProgress(for: item)
                if isTagVisible(item) {
                    Annotation(item.place.name, coordinate: placeCoordinate(item), anchor: .center) {
                        placeTagView(item)
                            .opacity(tagOpacity(item, progress: progress))
                            .scaleEffect(CGFloat(item.phase == .flying ? max(0.22, 1 - progress * 0.72) : 1))
                            .rotationEffect(.degrees(reduceMotion ? 0 : item.spin * progress * progress * 50))
                    }
                }
            }
            .annotationTitles(.hidden)
            if showResults {
                ForEach(Array((agent.reply?.places ?? []).enumerated()), id: \.element.id) { index, pick in
                    Marker(pick.name, monogram: Text("\(index + 1)"), coordinate: spread(pick, index)).tint(.teal)
                }
                ForEach(mapPlaces) { place in
                    let spot = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
                    if agent.reply?.places.isEmpty ?? true {
                        Marker(place.name, systemImage: place.kind.symbol, coordinate: spot).tint(place.kind.tint)
                    } else {          // 추천 번호를 가리지 않게 나머지는 점으로만 찍는다
                        Annotation(place.name, coordinate: spot, anchor: .center) {
                            Circle().fill(place.kind.tint).frame(width: 9, height: 9).overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1.2)).allowsHitTesting(false)
                        }
                        .annotationTitles(.hidden)
                    }
                }
            }
            if let route = agent.route {
                MapPolyline(route.polyline).stroke(.teal, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            Annotation(origin.name, coordinate: origin.coordinate, anchor: .center) {
                Button {
                    if locationDidLongPress {
                        locationDidLongPress = false
                    } else {
                        showPrompt = true
                    }
                } label: {
                    Group {
                        if isSearching {
                            BlackHoleCore(reduceMotion: reduceMotion, absorbedCount: collectedCount, lastAbsorbedAt: lastAbsorbedAt, pulseTint: lastAbsorbedTint)
                        } else {
                            ZStack {
                                Circle().fill(Color.teal.opacity(0.12)).frame(width: 48, height: 48)
                                Circle().stroke(Color.teal.opacity(0.48), lineWidth: 1.5).frame(width: 34, height: 34)
                                Circle().fill(.white).frame(width: 18, height: 18).shadow(color: .teal, radius: 8)
                                Circle().fill(Color.teal).frame(width: 10, height: 10)
                            }
                            .frame(width: 110, height: 110)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("출발점: 짧게 눌러 요청 입력, 꾹 눌러 주변 수집")
                .accessibilityHint("수집을 시작한 뒤 손을 떼면 결과가 나옵니다")
                .accessibilityAction(.default) {
                    if isSearching { finishSearch() } else { beginSearch() }
                }
                .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 80, perform: {}, onPressingChanged: locationPressChanged)
            }
            MapCircle(center: origin.coordinate, radius: 500).foregroundStyle(.clear).stroke(.white.opacity(0.08), lineWidth: 1)
            MapCircle(center: origin.coordinate, radius: 1000).foregroundStyle(.clear).stroke(.white.opacity(0.08), lineWidth: 1)
            MapCircle(center: origin.coordinate, radius: CLLocationDistance(radius)).foregroundStyle(.teal.opacity(0.06)).stroke(.teal.opacity(0.75), lineWidth: 1.5)
        }
        .mapStyle(.standard(elevation: .flat))
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("출발점").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Button { showPrompt = true } label: {
                    HStack(spacing: 4) {
                        Text(origin.name).font(.system(size: 18, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
                        if origin.isBusy { ProgressView().controlSize(.mini) } else { Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)) }
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("출발점 \(origin.name), 눌러서 바꾸기")
            }
            Spacer()
            if showResults {
                answerStatus
            } else {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(collectedCount)곳 수집").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText()).animation(.snappy(duration: 0.2), value: collectedCount)
                    ProgressView(value: max(0, min(1, Double(radius - 200) / 800))).tint(Color(red: 0.27, green: 0.82, blue: 0.76)).frame(width: 88)
                    Text("반경 \(radius)m / 1km").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            Button { showPrompt = true } label: {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.teal).frame(width: 40, height: 40).background(.white.opacity(0.08), in: Circle())
            }.accessibilityLabel("방문 목적이나 원하는 장소 입력")
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.1), lineWidth: 1))
        .padding(.horizontal, 12).padding(.top, 8)
    }

    /// 결과를 보는 동안에는 모은 개수 대신 남은 시간을 보여 준다.
    @ViewBuilder
    private var answerStatus: some View {
        if let deadline = agent.deadline {
            TimelineView(.periodic(from: .now, by: 20)) { context in
                let left = Int((deadline.timeIntervalSince(context.date) / 60).rounded(.up))
                VStack(alignment: .trailing, spacing: 4) {
                    Text(left > 0 ? "\(VisitIntent.durationText(left)) 남음" : "돌아갈 시간이에요").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(left > 10 ? Color.white : Color.orange)
                    Text("\(deadline.formatted(date: .omitted, time: .shortened))까지").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } else if let count = agent.reply?.places.count, count > 0 {
            VStack(alignment: .trailing, spacing: 4) {
                Text("추천 \(count)곳").font(.system(size: 17, weight: .bold, design: .rounded))
                Text("\(radius)m 안").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
        }
    }

    private var briefingPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(Color.teal).frame(width: 7, height: 7).shadow(color: .teal, radius: 4)
                Text("지금 조건").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(red: 0.60, green: 0.93, blue: 0.88))
                Spacer()
                Text("눌러서 말하거나 적기").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            Text(briefingText).font(.system(size: 13, weight: .medium)).lineSpacing(3).foregroundStyle(.white.opacity(0.92)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.08), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .onTapGesture { showPrompt = true }
        .accessibilityAddTraits(.isButton)
        .padding(.horizontal, 12)
    }

    private var briefingText: String {
        visitContext.isEmpty ? intent.summary : "“\(visitContext)”\n→ \(intent.summary)"
    }

    private var searchControl: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(situations, id: \.self) { situation in
                    Button { selectSituation(situation) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: situationSymbol(situation)).font(.system(size: 15))
                            Text(situation).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(selectedSituation == situation ? Color.black : Color.white.opacity(0.9))
                        .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 42)
                        .background(selectedSituation == situation ? Color.white : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(selectedSituation == situation ? 0.9 : 0.1), lineWidth: 1))
                    }
                }
            }
            conditionRow
            Button { showQuickShop = true } label: {
                Label("근처 편의점 · 카페", systemImage: "basket.fill")
                    .font(.subheadline.bold()).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
            }
            .disabled(isSearching)
            Button { exploreNearby() } label: {
                Label("1km 주변 탐색", systemImage: "location.magnifyingglass")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(Color.teal.opacity(isSearching ? 0.4 : 1), in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(isSearching)
            HStack(spacing: 8) {
                Image(systemName: isSearching ? "arrow.down.to.line.compact" : "hand.tap.fill").foregroundStyle(Color(red: 0.60, green: 0.93, blue: 0.88))
                Text(isSearching ? (isHolding ? "빨아들이는 중 · 계속 누르면 더 넓게" : "손을 떼었어요 · 남은 장소를 모으는 중") : "지도 가운데를 꾹 누를수록 더 넓게 찾아요")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.teal.opacity(isSearching ? 0.45 : 0.15), lineWidth: 1))
            if isSearching {
                HStack(spacing: 6) {
                    ForEach(PlaceKind.allCases, id: \.self) { kind in
                        let count = tags.filter { $0.place.kind == kind && $0.phase == .done }.count
                        if count > 0 {
                            Text("\(kind.title) \(count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.9)).padding(.horizontal, 8).padding(.vertical, 5).background(Color.white.opacity(0.08), in: Capsule())
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.1), lineWidth: 1))
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private var conditionRow: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(VisitIntent.timeChoices, id: \.self) { value in
                    Button(VisitIntent.durationText(value)) {
                        intent.minMinutes = nil
                        intent.maxMinutes = value
                    }
                }
            } label: { conditionChip(intent.timeText, symbol: "clock", selected: false) }
            Menu {
                ForEach(VisitKind.allCases) { kind in Button(kind.title) { intent.kind = kind } }
            } label: { conditionChip(intent.kind.title, symbol: intent.kind.symbol, selected: false) }
            Button { intent.quiet.toggle() } label: { conditionChip("조용히", symbol: "leaf", selected: intent.quiet) }
        }
        .buttonStyle(.plain)
        .disabled(isSearching)
    }

    private func conditionChip(_ text: String, symbol: String, selected: Bool) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(selected ? Color.black : Color.white.opacity(0.9))
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(selected ? Color.teal : Color.white.opacity(0.10), in: Capsule())
    }

    /// 상황 칩은 시간·목적·분위기를 한 번에 채운다. 채운 값은 아래 조건 줄에서 바꿀 수 있다.
    private func selectSituation(_ situation: String) {
        guard selectedSituation != situation else { selectedSituation = nil; return }
        selectedSituation = situation
        visitContext = ""
        switch situation {
        case "쉴 곳": intent = VisitIntent(minMinutes: 60, maxMinutes: 120, quiet: true, kind: .coffee)
        case "1·2차":
            visitContext = "두 시간 동안 밥 먹고 카페까지"
            intent = VisitIntent(maxMinutes: 120, kind: .meal)
        case "동네 구경": intent = VisitIntent(maxMinutes: 90, kind: .see)
        case "팝업":
            visitContext = "지금 열린 팝업 구경하고 싶어"
            intent = VisitIntent(kind: .see)
        case "데이트":
            visitContext = "데이트 왔는데 3시간 정도 둘러볼 곳"
            intent = VisitIntent(maxMinutes: 180, kind: .see)
        default: intent = VisitIntent()
        }
    }

    /// 상황을 서버에 묻고, 답에 맞춰 화면의 조건을 바꾼다.
    /// 문장에서 말한 동네로 출발점을 옮기고 같은 문장으로 다시 찾는다.
    private func move(to place: AgentReply.Elsewhere) {
        let text = visitContext
        origin.use(OriginStore.Spot(name: place.name, latitude: place.lat, longitude: place.lon))
        Task {
            try? await Task.sleep(for: .milliseconds(250))          // 출발점이 바뀌면 이전 결과를 지운다. 그다음에 찾는다
            guard origin.name == place.name else { return }
            visitContext = text
            var next = VisitIntent()
            IntentParser.apply(text, to: &next)
            intent = next
            exploreNearby(quick: true)
            ask(AgentStore.Question(text: text))
        }
    }

    private func ask(_ question: AgentStore.Question) {
        let center = origin.coordinate
        let session = origin.version
        Task {
            await agent.ask(question, center: center, intent: intent, radius: radius, skippedIDs: skippedIDs) { reply, next in
                guard origin.version == session else { return }
                for id in reply.excluded.map({ "server-\($0)" }) where !skippedIDs.contains(id) { skippedIDs.append(id) }
                intent = next
                if showResults { radius = reply.radius }
            }
        }
    }

    #if DEBUG
    /// 화면을 자동으로 찍을 때 쓴다(server/tests/screens.sh). 실행 옵션 -demo 1 을 줬을 때만 움직인다.
    private func playDemo() async {
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        /// 답이 올 때까지(길어야 25초) 기다린 뒤 화면을 찍을 틈을 준다.
        func settle(_ seconds: Double = 8) async {
            await wait(1)
            for _ in 0..<50 where agent.isAsking || !showResults { await wait(0.5) }
            await wait(seconds)
        }
        /// 요청 창에 적고 찾기를 누른 것과 같다.
        func search(_ text: String) {
            visitContext = text
            var next = VisitIntent()
            IntentParser.apply(text, to: &next)
            exploreNearby(quick: true)
            intent = next
            ask(AgentStore.Question(text: text))
        }
        if UserDefaults.standard.bool(forKey: "timeMapDemo") {
            await wait(3)
            search("편도 5분 이내 30분 작업할 곳")
            return
        }
        await wait(9)
        search("여자친구랑 데이트 왔는데 예약했던 장소가 문을 닫아서 3시간 정도 둘러볼 곳 알려줘 애니 캐릭터 좋아해 팝업 추천 좀")
        await settle(9)
        isPanelExpanded = true
        await wait(7)
        isPanelExpanded = false
        await wait(3)
        ask(AgentStore.Question(event: .closed, isFollowUp: true))
        await settle()
        if let course = agent.reply?.course { agent.go(on: course, from: origin.coordinate) }
        await wait(10)
        ask(AgentStore.Question(text: "다 봤어 다음은?", isFollowUp: true))
        await wait(9)
        ask(AgentStore.Question(text: "취소", isFollowUp: true))
        await wait(6)
        search("기차 전까지 1시간 반 작업할 곳")
        await settle()
        ask(AgentStore.Question(text: "배고파졌어 국밥 먹을래", isFollowUp: true))
        await settle()
        if let pick = agent.reply?.picks.first { agent.go(to: pick, from: origin.coordinate) }
        await wait(6)
        search("노래방 가고 싶어")
        await settle(4)
        search("10분 남았어")
        await settle(6)
        if let way = agent.reply?.ways?.first { ask(AgentStore.Question(text: way.say, isFollowUp: true)) }
        await settle(5)
        search("해산물 못 먹는데 만 원으로 점심, 스타벅스 말고")
        await settle(7)
        ask(AgentStore.Question(text: "해산물도 괜찮아", isFollowUp: true))
        await settle(6)
        search("이 근처 팝업 추천해줘")
        await settle(4)
        ask(AgentStore.Question(text: "두 번째 거 언제까지야?", isFollowUp: true))
        await settle(6)
        ask(AgentStore.Question(text: "거기로 할게", isFollowUp: true))
        await settle(6)
        ask(AgentStore.Question(text: "여기 몇 시까지 해?", isFollowUp: true))
        await settle(6)
        search("성수에서 두 시간 놀래")
        await settle(6)
        if let place = agent.reply?.elsewhere { move(to: place) }
        await wait(1)
        await settle(8)
        origin.useCurrentLocation()
        await wait(3)
        search("콘센트 있는 카페")
        await settle()
        agent.showUnreachable()
        await wait(6)
        visitContext = ""
        showPrompt = true
        await wait(5)
        showPrompt = false
        await wait(2)
        intent = VisitIntent()
        visitContext = "약속이한시간미뤄졌어 해산물 못 먹는데 둘이 이만 원으로 간단히 한 끼"
        IntentParser.apply(visitContext, to: &intent)
        showPrompt = true
    }
    #endif

    /// 사용자가 조건을 직접 바꿨으면 추천도 그 조건으로 다시 고른다.
    private func refreshPicksIfNeeded() {
        // 문장으로 물은 답을 기다리는 중이면 끼어들지 않는다. 끼어들면 문장은 버려지고 조건만으로 고른 답이 남는다.
        guard showResults, !agent.isAsking, agent.appliedIntent != intent || agent.appliedRadius != radius else { return }
        ask(AgentStore.Question(event: .refresh, isFollowUp: true))
    }

    private func reloadPlaces(force: Bool = false) {
        let center = origin.coordinate
        let key = origin.version
        let wanted = intent
        Task { await finder.load(center: center, originKey: key, intent: wanted, force: force) }
    }

    private func rebuildTags() {
        tagsVersion = finder.version
        tags = makeTags(from: finder.places)
    }

    /// 모으는 도중에 결과가 더 오면, 이미 모은 것은 그대로 두고 새로 온 것만 더한다.
    private func addNewTags() {
        tagsVersion = finder.version
        let wanted = Set(finder.places.map { $0.id })
        tags.removeAll { $0.phase == .idle && !wanted.contains($0.id) }
        let ids = Set(tags.map { $0.id })
        let names = Set(tags.map { $0.place.name })
        tags += makeTags(from: finder.places.filter { !ids.contains($0.id) && !names.contains($0.name) })
    }

    private func makeTags(from places: [FoundPlace]) -> [PlaceTag] {
        let latitudeScale = cos(origin.coordinate.latitude * .pi / 180)
        var taken: [(north: Double, east: Double)] = []
        return places.enumerated().map { index, place in
            let north = place.latitude - origin.coordinate.latitude
            let east = (place.longitude - origin.coordinate.longitude) * latitudeScale
            // 같은 건물에 모인 곳은 이름이 겹치므로 화면에서만 둥글게 벌려 놓는다.
            let isTooClose = place.distance < 80
            let distance = isTooClose ? 90 + Double(index % 3) * 30 : Double(place.distance)
            let angle = isTooClose ? Double(index) * 2.4 : atan2(east, north)
            // 처음 화면에서는 2m가 대략 1포인트다. 이름표 크기만큼 떨어져 있어야 읽을 수 있다. 가운데 출발점도 비워 둔다.
            let spot = (north: cos(angle) * distance, east: sin(angle) * distance)
            let isCrowded = taken.contains { abs($0.north - spot.north) < 62 && abs($0.east - spot.east) < 300 } || (abs(spot.north) < 62 && abs(spot.east) < 170)
            if !isCrowded { taken.append(spot) }
            return PlaceTag(place: place, displayDistance: distance, angle: angle, spin: index % 2 == 0 ? 1 : -1, isCrowded: isCrowded)
        }
    }

    /// 꾹 누르기 대신 쓰는 버튼. 반경이 1km로 커질 때까지 기다렸다가 결과를 보여준다.
    /// 글로 적었을 때(quick)는 처음부터 1km를 찾아 바로 연다.
    private func exploreNearby(quick: Bool = false) {
        guard !isSearching else { return }
        beginSearch(quick: quick)
        let activeSession = sessionID
        Task {
            try? await Task.sleep(for: .milliseconds(quick ? 300 : 2700))
            if sessionID == activeSession { finishSearch() }
        }
    }

    private func locationPressChanged(_ pressing: Bool) {
        if pressing {
            locationIsPressed = true
            locationPressTask?.cancel()
            locationPressTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, locationIsPressed else { return }
                locationDidLongPress = true
                beginSearch()
            }
        } else {
            locationIsPressed = false
            locationPressTask?.cancel()
            if isSearching { finishSearch() }
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                locationDidLongPress = false
            }
        }
    }

    private func situationSymbol(_ situation: String) -> String {
        switch situation {
        case "플랜 B": return "arrow.uturn.backward.circle.fill"
        case "쉴 곳": return "cup.and.saucer.fill"
        case "1·2차": return "person.2.fill"
        case "팝업": return "sparkles"
        case "데이트": return "heart.fill"
        default: return "figure.walk"
        }
    }

    private func isTagVisible(_ item: PlaceTag) -> Bool {
        if showResults || item.phase == .done { return false }
        if item.phase == .flying { return true }
        return !item.isCrowded && item.place.distance <= radius + 300
    }

    private func tagOpacity(_ item: PlaceTag, progress: Double) -> Double {
        if item.phase == .flying { return max(0, 1 - progress * progress) }
        return item.place.distance <= radius ? 0.95 : 0.38
    }

    private func flightProgress(for item: PlaceTag) -> Double {
        guard item.phase == .flying else { return 0 }
        return min(1, max(0, (animationNow - item.flightStartedAt) / 0.78))
    }

    private func placeCoordinate(_ item: PlaceTag) -> CLLocationCoordinate2D {
        var distance = item.displayDistance
        var angle = item.angle
        if item.phase == .flying {
            let progress = flightProgress(for: item)
            distance *= pow(1 - progress, 1.7)
            angle += item.spin * pow(progress, 1.4) * 2.6
        }
        let north = cos(angle) * distance
        let east = sin(angle) * distance
        let latitude = origin.coordinate.latitude + north / 111_000
        let longitudeScale = max(0.2, cos(origin.coordinate.latitude * .pi / 180))
        let longitude = origin.coordinate.longitude + east / (111_000 * longitudeScale)
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    private func placeTagView(_ item: PlaceTag) -> some View {
        HStack(spacing: 6) {
            Circle().fill(item.place.kind.tint).frame(width: 6, height: 6).shadow(color: item.place.kind.tint, radius: 3)
            Text(item.place.name).font(.system(size: item.phase == .flying ? 11 : 10, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Color(red: 0.05, green: 0.08, blue: 0.12).opacity(0.92), in: Capsule())
        .overlay(Capsule().stroke(item.place.kind.tint.opacity(item.phase == .flying ? 0.9 : 0.42), lineWidth: 1))
        .shadow(color: item.place.kind.tint.opacity(item.phase == .flying ? 0.65 : 0.16), radius: item.phase == .flying ? 8 : 3)
    }

    private func updateMapCamera(for radius: Int) {
        let latitude = origin.coordinate.latitude
        let latitudeDelta = max(0.008, Double(radius) * 4.2 / 111_000)
        let longitudeDelta = latitudeDelta / max(0.2, cos(latitude * .pi / 180))
        withAnimation(.easeInOut(duration: 0.55)) {
            mapPosition = .region(MKCoordinateRegion(center: origin.coordinate, span: MKCoordinateSpan(latitudeDelta: latitudeDelta, longitudeDelta: longitudeDelta)))
        }
    }

    /// 결과 창 위로 남는 지도 부분에 출발점과 추천한 곳(또는 가는 길)이 모두 보이게 맞춘다.
    /// 한 건물에 여러 곳이 있으면 핀이 포개져 하나만 보인다. 뒤의 것을 옆으로 조금 옮겨 그린다(위치 계산에는 쓰지 않는다).
    private func spread(_ pick: AgentReply.Pick, _ index: Int) -> CLLocationCoordinate2D {
        let before = (agent.reply?.places ?? []).prefix(index).filter { abs($0.lat - pick.lat) < 0.00012 && abs($0.lon - pick.lon) < 0.00015 }.count
        guard before > 0 else { return pick.coordinate }
        let angle = Double(before) * 2.4
        return CLLocationCoordinate2D(latitude: pick.lat + 0.00042 * sin(angle), longitude: pick.lon + 0.00053 * cos(angle))
    }

    private func focusMap() {
        var rect = MKMapRect.null
        if let route = agent.route {
            rect = route.polyline.boundingMapRect
        } else {
            let places = agent.going.map { [$0.pick] } ?? agent.reply?.places ?? []
            for coordinate in [agent.here?.coordinate ?? origin.coordinate] + places.map({ $0.coordinate }) {
                rect = rect.union(MKMapRect(origin: MKMapPoint(coordinate), size: MKMapSize(width: 0, height: 0)))
            }
        }
        guard !rect.isNull else { return }
        let screen = UIScreen.main.bounds.size
        let edges = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets }.first ?? .zero
        let top = Double(edges.top) + 88        // 위쪽 막대 아래
        let bottom = max(top + 90, Double(screen.height) - Double(edges.bottom) - 226 - Double(CollectedPlacesView.listHeight))      // 결과 창이 시작하는 높이
        let smallest = 250 * MKMapPointsPerMeterAtLatitude(origin.coordinate.latitude)
        // 화면 1포인트에 지도 몇 칸을 담을지
        let scale = max(max(rect.width, smallest) / (Double(screen.width) - 110), max(rect.height, smallest * 0.4) / max(34, bottom - top - 64))
        let size = MKMapSize(width: Double(screen.width) * scale, height: Double(screen.height) * scale)
        let area = MKMapRect(x: rect.midX - size.width / 2, y: rect.midY - ((top + bottom) / 2 + 12) * scale, width: size.width, height: size.height)
        withAnimation(.easeInOut(duration: 0.55)) { mapPosition = .rect(area) }
    }

    private var resultsPanel: some View {
        CollectedPlacesView(
            intent: $intent,
            radius: $radius,
            skippedIDs: $skippedIDs,
            agent: agent,
            speech: speech,
            onEvent: { event, target in ask(AgentStore.Question(event: event, target: target, isFollowUp: true)) },
            onSay: { text in
                visitContext = text
                ask(AgentStore.Question(text: text, isFollowUp: true))
            },
            onMove: { move(to: $0) },
            places: otherPlaces,
            isLoading: finder.isLoading,
            appleSearchFailed: finder.appleSearchFailed,
            usedServer: finder.usedServer,
            isServerPreparing: finder.isServerPreparing,
            isUpdating: finder.isUpdating,
            usesSavedCopy: finder.usesSavedCopy,
            originName: origin.name,
            originCoordinate: origin.coordinate,
            onRetry: { reloadPlaces(force: true) },
            onShowEngineDemo: {
                plan.discover(PlanRequest(anchorID: "yongsan_pilot", radiusM: 1000, availableMinutes: 60, budgetKRW: 15000, mood: "calm"))
                showEngineDemo = true
            },
            onClose: {
                showResults = false
                isPanelExpanded = false
                agent.reset()
                radius = 200
                collectedCount = 0
                rebuildTags()
                updateMapCamera(for: 200)
            },
            isExpanded: $isPanelExpanded
        )
    }

    /// 출발점이 바뀌면 이전 동네의 수집과 결과를 버린다.
    private func resetForNewOrigin() {
        agent.reset()
        pressTask?.cancel()
        sessionID = UUID()
        isSearching = false
        isHolding = false
        showResults = false
        collectedCount = 0
        skippedIDs = []
        tags = []
        reloadPlaces()
        radius = 200
        updateMapCamera(for: 200)
    }

    private func beginSearch(quick: Bool = false) {
        guard !isSearching else { return }
        pressTask?.cancel()
        sessionID = UUID()
        isSearching = true
        isHolding = true
        showResults = false
        isQuickSearch = quick
        releasedAt = nil
        radius = quick ? PlaceFinder.maxRadius : 200
        skippedIDs = []
        agent.reset()
        holdStartedAt = Date().timeIntervalSinceReferenceDate
        collectedCount = 0
        if finder.isReady(originKey: origin.version, intent: intent) && !finder.needsRetry {
            rebuildTags()
        } else {
            tags = []
            tagsVersion = finder.version
            reloadPlaces(force: finder.needsRetry)
        }
        animationNow = Date().timeIntervalSinceReferenceDate
        lastAbsorbedAt = 0
        updateMapCamera(for: radius)
        haptics.begin()
        let activeSession = sessionID
        pressTask = Task { await collectPlacesWhileHeld(sessionID: activeSession) }
    }

    private func finishSearch() {
        guard isSearching, isHolding else { return }
        isHolding = false
        releasedAt = Date().timeIntervalSinceReferenceDate
    }

    private func collectPlacesWhileHeld(sessionID activeSession: UUID) async {
        var lastLaunch = 0.0
        while !Task.isCancelled && isSearching && sessionID == activeSession {
            let now = Date().timeIntervalSinceReferenceDate
            animationNow = now

            if isHolding && !isQuickSearch {
                let elapsed = now - (holdStartedAt ?? now)
                let nextRadius = elapsed < 1.2 ? 200 : (elapsed < 2.5 ? 500 : 1000)
                if nextRadius != radius {
                    radius = nextRadius
                    updateMapCamera(for: nextRadius)
                    haptics.expand()
                }
            }

            // 결과는 나뉘어 도착한다. 오는 대로 이어서 모은다.
            let isReady = finder.isReady(originKey: origin.version, intent: intent)
            if isReady, tagsVersion != finder.version {
                addNewTags()
            }

            for index in tags.indices where tags[index].phase == .idle {
                if tags[index].place.distance <= radius {
                    tags[index].phase = .queued
                }
            }

            if now - lastLaunch > (isHolding && !isQuickSearch ? 0.09 : 0.04),
               let next = tags.indices.filter({ tags[$0].phase == .queued }).min(by: { tags[$0].place.distance < tags[$1].place.distance }) {
                tags[next].phase = .flying
                tags[next].flightStartedAt = now
                lastLaunch = now
            }

            for index in tags.indices where tags[index].phase == .flying {
                if now - tags[index].flightStartedAt >= 0.78 {
                    tags[index].phase = .done
                    collectedCount += 1
                    lastAbsorbedAt = now
                    lastAbsorbedTint = tags[index].place.kind.tint
                    haptics.absorb(count: collectedCount)
                }
            }

            let hasPending = tags.contains { $0.phase == .queued || $0.phase == .flying }
            // 손을 뗀 뒤에는 연출이 남았어도 1초 안에 결과를 연다. 아직 하나도 없으면 3초 뒤에 열고 거기서 기다린다.
            let waited = releasedAt.map { now - $0 } ?? 0
            let isDone = isReady && !hasPending && !finder.isUpdating
            if !isHolding && (isDone || (isReady && waited > 1) || waited > 3) {
                isSearching = false
                if let asked = agent.appliedRadius { radius = asked }
                showResults = true
                focusMap()
                if agent.reply == nil && !agent.isAsking {
                    ask(visitContext.isEmpty ? AgentStore.Question(event: .refresh, isFollowUp: true) : AgentStore.Question(text: visitContext))
                }
                if collectedCount > 0 { haptics.finish() }
                break
            }
            try? await Task.sleep(for: .milliseconds(33))
        }
    }
}

#Preview { ContentView() }

/// 흡수 연출용 진동. 시뮬레이터에서는 울리지 않고 실제 아이폰에서만 느껴진다.
@MainActor
private final class AbsorbHaptics: ObservableObject {
    private let startImpact = UIImpactFeedbackGenerator(style: .medium)
    private let absorbImpact = UIImpactFeedbackGenerator(style: .rigid)
    private let expandImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let result = UINotificationFeedbackGenerator()

    func begin() {
        startImpact.impactOccurred()
        absorbImpact.prepare()
        expandImpact.prepare()
    }

    /// 많이 모일수록 진동이 조금씩 강해진다.
    func absorb(count: Int) {
        let strength = 0.4 + 0.5 * min(1, Double(count) / 12)
        absorbImpact.impactOccurred(intensity: CGFloat(strength))
        absorbImpact.prepare()
    }

    func expand() {
        expandImpact.impactOccurred()
        expandImpact.prepare()
    }

    func finish() { result.notificationOccurred(.success) }
}

private struct BlackHoleCore: View {
    let reduceMotion: Bool
    let absorbedCount: Int
    let lastAbsorbedAt: Double
    let pulseTint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let pulse: Double = reduceMotion ? 0 : max(0, min(1, 1 - (time - lastAbsorbedAt) / 0.4))
            let growth: Double = 1 + 0.25 * min(1, Double(absorbedCount) / 13)
            let breathing: Double = reduceMotion ? 1 : 0.94 + 0.08 * sin(time * 3)
            let coreScale: Double = growth * breathing + 0.18 * pulse
            ZStack {
                Circle()
                    .stroke(pulseTint.opacity(pulse * 0.9), lineWidth: 2.5)
                    .frame(width: CGFloat(40 + 66 * (1 - pulse)), height: CGFloat(40 + 66 * (1 - pulse)))

                Circle()
                    .stroke(AngularGradient(colors: [.clear, .teal.opacity(0.9), .white, .cyan.opacity(0.2), .clear], center: .center), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .frame(width: 84, height: 34)
                    .rotationEffect(.degrees(reduceMotion ? 0 : time * 170))
                    .shadow(color: .teal.opacity(0.8), radius: 8)

                Ellipse()
                    .stroke(AngularGradient(colors: [.clear, .cyan.opacity(0.85), .white.opacity(0.8), .clear], center: .center), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 72, height: 25)
                    .rotationEffect(.degrees(reduceMotion ? 0 : -time * 125))

                Circle()
                    .fill(RadialGradient(colors: [Color.black, Color.black, Color(red: 0.02, green: 0.13, blue: 0.16)], center: .center, startRadius: 1, endRadius: 25))
                    .frame(width: 36, height: 36)
                    .overlay(Circle().stroke(.teal.opacity(0.85), lineWidth: 1))
                    .shadow(color: .cyan.opacity(0.8), radius: 16)
                    .scaleEffect(CGFloat(coreScale))
                Circle().fill(.black).frame(width: 26, height: 26)
            }
            .frame(width: 110, height: 110)
        }
        .accessibilityHidden(true)
    }
}

@MainActor
final class SpeechInputModel: ObservableObject {
    @Published var isRecording = false
    @Published var transcript = ""
    @Published var errorMessage: String?

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    func toggleRecording() {
        if isRecording { stopRecording(); return }
        errorMessage = nil
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else { self.errorMessage = "음성 인식을 허용해야 말로 입력할 수 있어요."; return }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    Task { @MainActor in
                        guard granted else { self.errorMessage = "마이크 접근을 허용해야 녹음할 수 있어요."; return }
                        self.startRecording()
                    }
                }
            }
        }
    }

    private func startRecording() {
        guard let recognizer, recognizer.isAvailable else { errorMessage = "지금은 음성 인식을 사용할 수 없어요."; return }
        recognitionTask?.cancel()
        transcript = ""
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let newRequest = SFSpeechAudioBufferRecognitionRequest()
            newRequest.shouldReportPartialResults = true
            request = newRequest
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                newRequest.append(buffer)
            }
            engine.prepare()
            try engine.start()
            isRecording = true
            recognitionTask = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
                Task { @MainActor in
                    if let result { self?.transcript = result.bestTranscription.formattedString }
                    if error != nil, self?.isRecording == true { self?.stopRecording() }
                }
            }
        } catch {
            errorMessage = "녹음을 시작하지 못했어요. 다시 시도해 주세요."
            stopRecording()
        }
    }

    func stopRecording() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

private struct VisitPromptSheet: View {
    @Binding var context: String
    @Binding var intent: VisitIntent
    @ObservedObject var speech: SpeechInputModel
    @ObservedObject var origin: OriginStore
    let onApply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var regionQuery = ""
    @State private var edited = VisitIntent()
    @State private var understood = true
    @State private var reading: AgentStore.Reading?

    private static let examples = ["예약한 식당이 문을 닫았어, 근처 파스타집", "기차 전까지 1시간 반 작업할 곳", "애니 좋아해, 지금 열린 팝업 보여줘"]
    private let times = VisitIntent.timeChoices
    private let budgets = [0, 10000, 15000, 20000, 30000, 50000]

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 17) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("지금 어떤 상황이에요?").font(.system(size: 22, weight: .bold, design: .rounded))
                                Text("편하게 적거나 말하면 시간과 목적을 알아듣고 찾아요.").font(.system(size: 14)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button { speech.stopRecording(); dismiss() } label: {
                                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 32, height: 32).background(Color.white.opacity(0.10), in: Circle()).padding(6).contentShape(Circle())
                            }
                            .buttonStyle(.plain).padding(-6).accessibilityLabel("닫기")
                        }
                        writingBox
                        if let error = speech.errorMessage { Text(error).font(.system(size: 12)).foregroundStyle(.red) }
                        if draft.isEmpty {
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(Self.examples, id: \.self) { example in
                                    Button { draft = example } label: {
                                        Text(example).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.white.opacity(0.88)).multilineTextAlignment(.leading)
                                            .padding(.horizontal, 13).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
                                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        originSection

                        VStack(alignment: .leading, spacing: 5) {
                            Text("이렇게 이해했어요").font(.system(size: 13, weight: .bold))
                            Text(readingText).font(.system(size: 15, weight: .semibold)).foregroundStyle(.teal).fixedSize(horizontal: false, vertical: true)
                            if !draft.isEmpty && !(reading?.understood ?? understood) {
                                Text("적은 그대로 찾아볼게요. 시간이나 목적을 아래에서 골라 두면 더 잘 맞아요.").font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("무엇을 하러").font(.system(size: 13, weight: .bold))
                            HStack(spacing: 6) {
                                ForEach(VisitKind.allCases) { kind in
                                    Button { edited.kind = kind } label: { chipLabel(kind.title, selected: edited.kind == kind) }.buttonStyle(.plain)
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Menu {
                                ForEach(times, id: \.self) { value in
                                    Button(VisitIntent.durationText(value)) {
                                        edited.minMinutes = nil
                                        edited.maxMinutes = value
                                    }
                                }
                            } label: { settingChip("시간", value: edited.timeText) }
                            Menu {
                                ForEach(budgets, id: \.self) { value in
                                    Button(value == 0 ? "제한 없음" : "\(value.formatted())원") { edited.budgetKRW = value == 0 ? nil : value }
                                }
                            } label: { settingChip("예산", value: edited.budgetKRW.map { "\($0.formatted())원" } ?? "제한 없음") }
                            Button { edited.quiet.toggle() } label: { settingChip("분위기", value: edited.quiet ? "조용한 곳" : "상관없음") }.buttonStyle(.plain)
                        }
                        Text("가게마다의 가격은 자료에 없어요. 예산을 정하면 보통 그보다 비싼 업종을 뒤로 보내요.").font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.5))
                    }
                    .padding(.horizontal, 20).padding(.top, 30).padding(.bottom, 18)
                }
                .scrollDismissesKeyboard(.interactively)
                Button {
                    context = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    intent = edited
                    speech.stopRecording()
                    dismiss()
                    onApply()
                } label: {
                    Text("이 조건으로 바로 찾기").font(.system(size: 16, weight: .bold)).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 54).background(Color.teal, in: RoundedRectangle(cornerRadius: 17))
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                edited = intent
                draft = context
            }
            .onChange(of: draft) { old, new in
                // 시트를 열 때 채워지는 이전 문장은 다시 읽지 않는다. 그 사이 직접 바꾼 조건을 지키기 위해서다.
                guard !(old.isEmpty && new == context) else { return }
                var next = VisitIntent()
                understood = IntentParser.apply(new, to: &next)
                if understood { edited = next }
            }
            .task(id: draft) {
                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { reading = nil; return }
                try? await Task.sleep(for: .milliseconds(300))          // 글자마다 묻지 않는다
                guard !Task.isCancelled else { return }
                let answer = await AgentStore.read(text)
                if !Task.isCancelled { reading = answer }
            }
            .onDisappear { if speech.isRecording { speech.stopRecording() } }
            .onChange(of: speech.transcript) { _, latest in if speech.isRecording { draft = latest } }
        }
    }

    /// 아래에서 직접 고른 것이 있으면 그것을, 아니면 서버가 이해한 것을 보여 준다.
    private var readingText: String {
        var parsed = VisitIntent()
        IntentParser.apply(draft, to: &parsed)
        if let reading, reading.understood, !draft.isEmpty, edited == parsed { return reading.summary }
        return edited.summary
    }

    /// 적는 칸과 말하기 버튼
    private var writingBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                if draft.isEmpty { Text("예: 여자친구랑 왔는데 예약한 곳이 문을 닫았어. 3시간 둘러볼 곳 알려줘").font(.system(size: 15)).foregroundStyle(.tertiary).padding(.horizontal, 5).padding(.vertical, 8) }
                TextEditor(text: $draft).font(.system(size: 16)).scrollContentBackground(.hidden).frame(minHeight: 76, maxHeight: 120).accessibilityLabel("상황 적기")
            }
            HStack(spacing: 12) {
                Button { speech.toggleRecording() } label: {
                    Label(speech.isRecording ? "듣고 있어요. 다 말했으면 누르세요" : "말로 입력", systemImage: speech.isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(speech.isRecording ? Color.black : Color.teal)
                        .padding(.horizontal, 15).frame(height: 40)
                        .background(speech.isRecording ? Color.teal : Color.teal.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                if !draft.isEmpty && !speech.isRecording {
                    Button("지우기") { draft = "" }.font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).frame(minHeight: 40)
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(speech.isRecording ? Color.teal : Color.white.opacity(0.1), lineWidth: 1))
    }

    private var originSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("출발점").font(.system(size: 13, weight: .bold))
                Text(origin.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.teal).lineLimit(1)
                if origin.isBusy { ProgressView().controlSize(.mini) }
            }
            HStack(spacing: 8) {
                TextField("역이나 동네 이름 (예: 성수역)", text: $regionQuery)
                    .font(.system(size: 14)).submitLabel(.search)
                    .padding(.horizontal, 13).frame(height: 40).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .onSubmit { searchRegion() }
                Button("검색") { searchRegion() }
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.teal).frame(minWidth: 44, minHeight: 40)
                    .disabled(origin.isBusy || regionQuery.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 7) {
                Button { origin.useCurrentLocation() } label: { chipLabel("현재 위치", selected: origin.name == "현재 위치") }
                ForEach(OriginStore.spots, id: \.name) { spot in
                    Button { origin.use(spot) } label: { chipLabel(spot.name, selected: origin.name == spot.name) }
                }
                Button { origin.usePilot() } label: { chipLabel("용산역", selected: origin.isPilot) }
            }
            .buttonStyle(.plain)
            if let message = origin.message { Text(message).font(.system(size: 12)).foregroundStyle(.orange) }
        }
    }

    private func searchRegion() {
        let query = regionQuery
        Task { await origin.search(query) }
    }

    private func chipLabel(_ text: String, selected: Bool) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(selected ? Color.black : Color.white.opacity(0.85))
            .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 36)
            .background(selected ? Color.teal : Color.white.opacity(0.07), in: Capsule())
            .overlay(Capsule().stroke(selected ? Color.teal : Color.white.opacity(0.1), lineWidth: 1))
    }

    private func settingChip(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.6))
            Text(value).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.white).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// On-demand Apple Maps search. No business results are persisted or sent to the agent.
private struct QuickShopSheet: View {
    let center: CLLocationCoordinate2D
    let originName: String
    let minutes: Int?
    @Environment(\.dismiss) private var dismiss
    @State private var category = "편의점"
    @State private var items: [Shop] = []
    @State private var busy = false
    @State private var failed = false
    @State private var revision = 0

    private struct Shop: Identifiable {
        let id: String
        let item: MKMapItem
        let distance: Int
        var walk: Int { max(1, Int(ceil(Double(distance) * 1.3 / 67))) }
        var required: Int { walk * 2 + 5 + 7 }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("장소 종류", selection: $category) {
                        Text("편의점").tag("편의점")
                        Text("카페").tag("카페")
                    }.pickerStyle(.segmented)
                    Text("\(originName) 기준 1km · \(minutes.map { "남은 시간 \($0)분" } ?? "시간 제한 없음")")
                        .font(.subheadline)
                    Text("왕복 거리 추정 + 구매 5분 + 여유 7분. 영업·재고·가격·실제 경로는 방문 전 확인하세요.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if busy {
                    HStack { ProgressView(); Text("주변 장소를 찾고 있어요") }
                } else if failed {
                    Text("Apple 지도 검색에 실패했어요.")
                    Button("다시 검색") { revision += 1 }
                } else if items.isEmpty {
                    Text("1km 이내 검색 결과가 없어요.").foregroundStyle(.secondary)
                    Button("다시 검색") { revision += 1 }
                } else {
                    Section("가까운 순") {
                        ForEach(items) { shop in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(shop.item.name ?? category).font(.headline)
                                if let address = shop.item.placemark.title {
                                    Text(address).font(.caption).foregroundStyle(.secondary)
                                }
                                Text("직선 \(shop.distance)m · 편도 약 \(shop.walk)분")
                                    .font(.subheadline)
                                if let minutes {
                                    Text(shop.required <= minutes ? "시간상 가능(추정) · \(shop.required)분 필요" : "시간 부족(추정) · \(shop.required)분 필요")
                                        .font(.caption.bold()).foregroundStyle(shop.required <= minutes ? Color.teal : Color.orange)
                                }
                                Button("Apple 지도에서 길찾기") {
                                    shop.item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                                }.font(.subheadline)
                            }.padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("간편 주변 검색")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
            .task(id: "\(category)-\(revision)") { await search(category) }
        }
    }

    @MainActor private func search(_ requested: String) async {
        busy = true; failed = false; items = []
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = requested
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: 2000, longitudinalMeters: 2000)
        request.resultTypes = .pointOfInterest
        if requested == "카페" { request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.cafe]) }
        let searcher = MKLocalSearch(request: request)
        do {
            let response = try await searcher.start()
            guard !Task.isCancelled, requested == category else { return }
            let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
            var seen = Set<String>()
            items = response.mapItems.compactMap { item in
                guard let name = item.name else { return nil }
                if requested == "편의점" {
                    let n = name.uppercased().replacingOccurrences(of: " ", with: "")
                    guard n.contains("편의점") || n.hasPrefix("CU") || n.hasPrefix("GS25") || n.hasPrefix("세븐일레븐") || n.hasPrefix("7-ELEVEN") || n.hasPrefix("이마트24") || n.hasPrefix("EMART24") else { return nil }
                }
                let c = item.placemark.coordinate
                let d = Int(origin.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)))
                let id = "\(name)-\(Int((c.latitude * 100000).rounded()))-\(Int((c.longitude * 100000).rounded()))"
                guard d <= 1000, seen.insert(id).inserted else { return nil }
                return Shop(id: id, item: item, distance: d)
            }.sorted { $0.distance == $1.distance ? $0.id < $1.id : $0.distance < $1.distance }
            busy = false
        } catch {
            guard !Task.isCancelled, requested == category else { return }
            busy = false; failed = true
        }
    }
}
