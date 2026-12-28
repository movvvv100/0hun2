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
    var phase: TagPhase = .idle
    var flightStartedAt: Double = 0

    var id: String { place.id }
}

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var origin = OriginStore()
    @StateObject private var finder = PlaceFinder()
    @StateObject private var agent = AgentStore()
    @StateObject private var courses = CourseStore()
    @StateObject private var memory = PlaceMemory()
    @StateObject private var saved = SavedPlaces()
    @AppStorage(WalkSettings.paceKey) private var pace = WalkSettings.normalPace
    @AppStorage(WalkSettings.bufferKey) private var buffer = 7
    @StateObject private var walkTimes = WalkTimes()
    @StateObject private var visits = VisitStore()
    @State private var pendingReply: AgentReply?
    /// 시간 조건을 정한 시각. 돌아올 시각은 여기서부터 센다.
    @State private var timeSetAt = Date()
    @State private var leftAppAt: Date?
    @State private var intent = VisitIntent()
    @State private var skippedIDs: [String] = []
    @State private var tagsVersion: UUID?
    @StateObject private var speech = SpeechInputModel()
    @StateObject private var haptics = AbsorbHaptics()
    @State private var lastAbsorbedAt = 0.0
    @State private var lastAbsorbedTint = Color.teal
    @State private var showPrompt = false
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
    @State private var selectedSituation: String? = nil
    @State private var tags: [PlaceTag] = []
    @State private var animationNow = Date().timeIntervalSinceReferenceDate
    @State private var pressTask: Task<Void, Never>?
    @State private var mapPosition: MapCameraPosition = .region(
        MKCoordinateRegion(center: OriginStore.pilotCoordinate, span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008))
    )

    private let situations = ["플랜 B", "혼자 1~2시간", "지인과 1·2차", "동네 구경"]
    /// 결과에 보여줄 곳. 수집한 장소 중 반경 안이고 못 간다고 하지 않은 곳
    private var visiblePlaces: [FoundPlace] {
        finder.places.filter { $0.distance <= radius && !skippedIDs.contains($0.id) && !memory.hiddenIDs.contains($0.id) }
    }

    /// 실제 도보 시간을 잴 곳. AI가 고른 곳과 목록 위쪽만
    private var placesToMeasure: [FoundPlace] {
        guard showResults else { return [] }
        let picked = activePicks.map { $0.place }
        let ids = Set(picked.map { $0.id })
        return picked + Array(visiblePlaces.filter { !ids.contains($0.id) }.prefix(6))
    }

    private var screen: some View {
        ZStack(alignment: .bottom) {
            mapLayer

            VStack(spacing: 10) {
                header
                briefingPanel
                Spacer()
                if showResults {
                    resultsPanel
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let visit = visits.visit, !isSearching {
                    visitCard(visit)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 24)
                } else {
                    searchControl
                        .padding(.horizontal, 22)
                        .padding(.bottom, 24)
                }
            }
        }
    }

    var body: some View {
        screen
        .preferredColorScheme(.dark)
        .onAppear {
            guard !didAskLocation else { return }
            didAskLocation = true
            if let visit = visits.visit {
                origin.restore(name: visit.originName, coordinate: CLLocationCoordinate2D(latitude: visit.originLatitude, longitude: visit.originLongitude))
            } else {
                reloadPlaces()
                origin.useCurrentLocation()
            }
            wakeServer()
        }
        .onChange(of: scenePhase) { _, phase in handle(phase) }
        .task(id: placesToMeasure.map { $0.id }) {
            await walkTimes.load(placesToMeasure, from: origin.coordinate, originKey: origin.version)
        }
        .onChange(of: intent) { old, new in
            if old.maxMinutes != new.maxMinutes { timeSetAt = Date() }
            reloadPlaces()
            if showResults && courses.isActive { loadCourses() }
        }
        .onChange(of: showResults) { _, isShown in
            if isShown, let reply = pendingReply { apply(reply) }
        }
        .onChange(of: [pace, buffer]) { _, _ in walkSettingsChanged() }
        .onChange(of: finder.version) { _, _ in
            if !isSearching && !showResults { rebuildTags() }
        }
        .onChange(of: radius) { _, newRadius in
            if showResults { updateMapCamera(for: newRadius) }
        }
        .onChange(of: origin.version) { _, _ in resetForNewOrigin() }
        .sheet(isPresented: $showPrompt) {
            VisitPromptSheet(context: $visitContext, intent: $intent, speech: speech, origin: origin, memory: memory, saved: saved) { text, locked in
                selectedSituation = nil
                exploreNearby(quick: true)
                if !text.isEmpty { askAgent(text, locked: locked) }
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
            if showResults {
                ForEach(visiblePlaces) { place in
                    Marker(place.name, systemImage: place.kind.symbol, coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)).tint(place.kind.tint)
                }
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
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(showResults ? visiblePlaces.count : collectedCount)곳 수집").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText()).animation(.snappy(duration: 0.2), value: collectedCount)
                ProgressView(value: max(0, min(1, Double(radius - 200) / 800))).tint(Color(red: 0.27, green: 0.82, blue: 0.76)).frame(width: 88)
                Text("반경 \(radius)m / 1km").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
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

    private var briefingPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(Color.teal).frame(width: 7, height: 7).shadow(color: .teal, radius: 4)
                Text("지금 조건").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(red: 0.60, green: 0.93, blue: 0.88))
                Spacer()
                Text("눌러서 말하거나 적기").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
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
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(situations, id: \.self) { situation in
                    Button { selectSituation(situation) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: situationSymbol(situation)).font(.system(size: 15))
                            Text(situation).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(selectedSituation == situation ? Color.black : Color.white.opacity(0.9))
                        .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 42)
                        .background(selectedSituation == situation ? Color.white : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(selectedSituation == situation ? 0.9 : 0.1), lineWidth: 1))
                    }
                }
            }
            conditionRow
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
                            Text("\(kind.title) \(count)").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.9)).padding(.horizontal, 8).padding(.vertical, 5).background(Color.white.opacity(0.08), in: Capsule())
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
        case "혼자 1~2시간": intent = VisitIntent(minMinutes: 60, maxMinutes: 120, quiet: true, kind: .coffee)
        case "지인과 1·2차": intent = VisitIntent(maxMinutes: 120, kind: .meal)
        case "동네 구경": intent = VisitIntent(maxMinutes: 90, kind: .see)
        default: intent = VisitIntent()
        }
    }

    // MARK: - AI

    /// AI가 고른 곳. 그 뒤에 조건을 직접 바꿨으면 더 이상 맞지 않으므로 숨긴다.
    private var activePicks: [PickedPlace] {
        guard case .answered(let reply) = agent.phase, reply.conditions.intent == intent else { return [] }
        let hidden = memory.hiddenIDs
        return reply.picks.compactMap { pick in
            guard let place = FoundPlace(pick: pick, from: origin.coordinate),
                  place.distance <= radius, !skippedIDs.contains(place.id), !hidden.contains(place.id) else { return nil }
            return PickedPlace(place: place, reasons: pick.reasons, onMap: pick.onMap, mapURL: pick.mapURL)
        }
    }

    /// 상황을 AI에게 묻는다. AI를 못 쓰면 앱의 규칙으로 문장을 읽는다.
    private func askAgent(_ text: String, locked: Bool) {
        let isFollowUp = showResults
        let shown = isFollowUp ? activePicks.map { $0.place } + visiblePlaces : []
        let center = origin.coordinate
        // 이어서 물을 때는 그 사이 지나간 시간을 뺀다.
        let current = isFollowUp ? intentWithTimeLeft : intent
        let skipped = Array(memory.hiddenIDs) + skippedIDs
        let reach = isFollowUp ? radius : PlaceFinder.maxRadius
        pendingReply = nil
        Task {
            if let reply = await agent.ask(text, center: center, intent: current, radius: reach, skipped: skipped, locked: locked, shown: shown) {
                if showResults { apply(reply) } else { pendingReply = reply }
            } else if isFollowUp, case .failed = agent.phase {
                var next = current
                if IntentParser.apply(text, to: &next) { intent = next }
            }
        }
    }

    private func apply(_ reply: AgentReply) {
        pendingReply = nil
        let hidden = memory.hiddenIDs
        for id in reply.conditions.excludePlaceIDs.map({ "server-\($0)" }) where !skippedIDs.contains(id) && !hidden.contains(id) {
            skippedIDs.append(id)
        }
        radius = reply.conditions.radiusM
        intent = reply.conditions.intent
    }

    private var intentWithTimeLeft: VisitIntent {
        guard intent.hasTimeLimit else { return intent }
        let passed = Int(Date().timeIntervalSince(timeSetAt) / 60)
        guard passed >= 3 else { return intent }
        var next = intent
        next.maxMinutes = max(10, intent.maxMinutes - passed)
        if let minimum = next.minMinutes, minimum >= next.maxMinutes { next.minMinutes = nil }
        return next
    }

    // MARK: - 코스

    private var wantsCourse: Bool { selectedSituation == "지인과 1·2차" && intent.kind == .meal }

    private func loadCourses() {
        guard wantsCourse else { return courses.reset() }
        let center = origin.coordinate
        let minutes = intent.hasTimeLimit ? intent.maxMinutes : nil
        let excluded = (Array(memory.hiddenIDs) + skippedIDs).compactMap { FoundPlace.serverID(from: $0) }
        Task { await courses.load(center: center, maxMinutes: minutes, excluded: excluded) }
    }

    private func startCourse(_ course: Course) {
        guard course.stops.count == 2 else { return }
        let first = course.stops[0]
        let second = course.stops[1]
        let next = NextStop(placeID: "server-\(second.id)", name: second.name, latitude: second.lat, longitude: second.lon,
                            stayMinutes: second.stayMinutes, backMinutes: course.backMinutes)
        visits.start(ActiveVisit(
            placeID: "server-\(first.id)", placeName: first.name, latitude: first.lat, longitude: first.lon, walkMinutes: second.walkMinutes,
            originName: visitOriginName, originLatitude: origin.coordinate.latitude, originLongitude: origin.coordinate.longitude,
            startedAt: Date(), returnBy: returnTime,
            plannedLeave: Date().addingTimeInterval(Double(first.walkMinutes + first.stayMinutes) * 60), next: next
        ))
        closeResults()
        openWalking(to: first.coordinate)
    }

    private func moveOn(from visit: ActiveVisit, to next: NextStop) {
        visits.start(ActiveVisit(
            placeID: next.placeID, placeName: next.name, latitude: next.latitude, longitude: next.longitude, walkMinutes: next.backMinutes,
            originName: visit.originName, originLatitude: visit.originLatitude, originLongitude: visit.originLongitude,
            startedAt: Date(), returnBy: visit.returnBy
        ))
        openWalking(to: CLLocationCoordinate2D(latitude: next.latitude, longitude: next.longitude))
    }

    private var visitOriginName: String { origin.name == "현재 위치" ? "출발한 곳" : origin.name }

    private var returnTime: Date? {
        intent.hasTimeLimit ? timeSetAt.addingTimeInterval(Double(intent.maxMinutes) * 60) : nil
    }

    // MARK: - 방문

    private func startVisit(_ place: FoundPlace, walk: Int) {
        visits.start(ActiveVisit(
            placeID: place.id, placeName: place.name, latitude: place.latitude, longitude: place.longitude, walkMinutes: walk,
            originName: visitOriginName,
            originLatitude: origin.coordinate.latitude, originLongitude: origin.coordinate.longitude,
            startedAt: Date(), returnBy: returnTime
        ))
        closeResults()
        openWalking(to: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude))
    }

    private func openWalking(to end: CLLocationCoordinate2D) {
        if let url = MapLinks.walking(to: end) { openURL(url) }
    }

    private func visitCard(_ visit: ActiveVisit) -> some View {
        ActiveVisitCard(
            visit: visit,
            notificationsOff: visits.notificationsOff,
            onGo: { openWalking(to: CLLocationCoordinate2D(latitude: visit.latitude, longitude: visit.longitude)) },
            onReturn: { openWalking(to: CLLocationCoordinate2D(latitude: visit.originLatitude, longitude: visit.originLongitude)) },
            onNext: { next in moveOn(from: visit, to: next) },
            onReplan: { reason in replan(visit, reason: reason) },
            onEnd: { visits.end() }
        )
    }

    /// 가 보니 닫혔거나 마음이 바뀌었을 때. 남은 시간으로 다시 찾는다.
    private func replan(_ visit: ActiveVisit, reason: PlaceMemory.Reason?) {
        if let reason { memory.mark(id: visit.placeID, name: visit.placeName, reason: reason) }
        visits.end()
        if let returnBy = visit.returnBy {
            var next = intent
            next.minMinutes = nil
            next.maxMinutes = max(10, Int(returnBy.timeIntervalSinceNow / 60))
            intent = next
        }
        selectedSituation = nil
        exploreNearby()
        if reason == nil { skippedIDs = [visit.placeID] }
    }

    // MARK: - 앱 상태

    /// 쉬고 있던 클라우드 서버를 미리 깨운다. 첫 검색이 서버 없이 끝났으면 다시 찾는다.
    private func wakeServer() {
        Task {
            guard let base = ServerConfig.base, await ServerConfig.health(at: base) != nil else { return }
            if !finder.usedServer && !finder.isLoading && !isSearching && !showResults { reloadPlaces(force: true) }
        }
    }

    /// 오래 나갔다 돌아왔으면 현재 위치를 다시 읽는다.
    private func handle(_ phase: ScenePhase) {
        if phase == .background { leftAppAt = Date() }
        guard phase == .active, let left = leftAppAt else { return }
        leftAppAt = nil
        guard Date().timeIntervalSince(left) > 600 else { return }
        wakeServer()
        if origin.name == "현재 위치" && !showResults && !isSearching && visits.visit == nil { origin.useCurrentLocation() }
    }

    /// 걷는 속도나 여유 시간을 바꾸면 갈 수 있는 곳이 달라진다.
    private func walkSettingsChanged() {
        walkTimes.reset()
        courses.reset()
        if showResults { loadCourses() }
        reloadPlaces()
    }

    private func closeResults() {
        showResults = false
        radius = 200
        collectedCount = 0
        rebuildTags()
        updateMapCamera(for: 200)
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
        let hidden = memory.hiddenIDs
        return places.filter { !hidden.contains($0.id) }.enumerated().map { index, place in
            let north = place.latitude - origin.coordinate.latitude
            let east = (place.longitude - origin.coordinate.longitude) * latitudeScale
            // 같은 건물에 모인 곳은 이름이 겹치므로 화면에서만 둥글게 벌려 놓는다.
            let isTooClose = place.distance < 80
            return PlaceTag(
                place: place,
                displayDistance: isTooClose ? 90 + Double(index % 3) * 30 : Double(place.distance),
                angle: isTooClose ? Double(index) * 2.4 : atan2(east, north),
                spin: index % 2 == 0 ? 1 : -1
            )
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
        case "혼자 1~2시간": return "cup.and.saucer.fill"
        case "지인과 1·2차": return "person.2.fill"
        default: return "figure.walk"
        }
    }

    private func isTagVisible(_ item: PlaceTag) -> Bool {
        if showResults || item.phase == .done { return false }
        return item.phase == .flying || item.place.distance <= radius + 300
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

    private var resultsPanel: some View {
        CollectedPlacesView(
            intent: $intent,
            radius: $radius,
            skippedIDs: $skippedIDs,
            memory: memory,
            saved: saved,
            walkMinutes: walkTimes.minutes,
            picks: activePicks,
            agentPhase: agent.phase,
            onAsk: { askAgent($0, locked: false) },
            courses: courses.courses,
            isCourseLoading: courses.isLoading,
            courseFailed: courses.failed,
            onStartCourse: { startCourse($0) },
            places: visiblePlaces,
            isLoading: finder.isLoading,
            appleSearchFailed: finder.appleSearchFailed,
            usedServer: finder.usedServer,
            isServerPreparing: finder.isServerPreparing,
            isUpdating: finder.isUpdating,
            usesSavedCopy: finder.usesSavedCopy,
            weather: finder.weather,
            originName: origin.name,
            originCoordinate: origin.coordinate,
            onRetry: { reloadPlaces(force: true) },
            onStart: { place, walk in startVisit(place, walk: walk) },
            onClose: { closeResults() }
        )
    }

    /// 출발점이 바뀌면 이전 동네의 수집과 결과를 버린다.
    private func resetForNewOrigin() {
        pressTask?.cancel()
        sessionID = UUID()
        isSearching = false
        isHolding = false
        showResults = false
        collectedCount = 0
        skippedIDs = []
        pendingReply = nil
        agent.reset()
        courses.reset()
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
        timeSetAt = Date()
        pendingReply = nil
        agent.reset()
        loadCourses()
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
                showResults = true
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
    @ObservedObject var memory: PlaceMemory
    @ObservedObject var saved: SavedPlaces
    /// 적은 문장과, 조건을 직접 골랐는지
    let onApply: (String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var regionQuery = ""
    @State private var edited = VisitIntent()
    @State private var understood = true
    /// 문장에서 읽어낸 조건. 이것과 달라졌으면 사용자가 직접 고른 것이다.
    @State private var parsed: VisitIntent?

    private let times = VisitIntent.timeChoices
    private let budgets = [0, 10000, 15000, 20000, 30000, 50000]

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 17) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("오늘 어떤 곳을 찾고 있어요?").font(.system(size: 22, weight: .bold, design: .rounded))
                            Text("편하게 적으면 시간·목적·분위기를 찾아서 바로 모아 드려요.").font(.system(size: 14)).foregroundStyle(.secondary)
                            Text("문장은 AI(Google Gemini)로 보내니 이름이나 전화번호는 적지 마세요.").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
                        }
                        originSection
                        ZStack(alignment: .topLeading) {
                            if draft.isEmpty { Text("예: 기차 전까지 1~2시간 정도 조용히 작업할 공간이 필요해").font(.system(size: 14)).foregroundStyle(.tertiary).padding(.horizontal, 8).padding(.vertical, 10) }
                            TextEditor(text: $draft).font(.system(size: 15)).scrollContentBackground(.hidden).frame(minHeight: 92, maxHeight: 120)
                        }
                        .padding(8)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                        HStack(spacing: 12) {
                            Button { speech.toggleRecording() } label: {
                                Label(speech.isRecording ? "듣고 있어요…" : "말로 입력", systemImage: speech.isRecording ? "waveform" : "mic.fill")
                                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(speech.isRecording ? .white : .teal)
                                    .padding(.horizontal, 15).frame(height: 42)
                                    .background(speech.isRecording ? Color.teal : Color.teal.opacity(0.12), in: Capsule())
                            }
                            if speech.isRecording { Button("녹음 끝내기") { speech.stopRecording() }.font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary) }
                            Spacer()
                        }
                        if let error = speech.errorMessage { Text(error).font(.system(size: 12)).foregroundStyle(.red) }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("이렇게 이해했어요").font(.system(size: 13, weight: .bold))
                            Text(edited.summary).font(.system(size: 15, weight: .semibold)).foregroundStyle(.teal)
                            if !draft.isEmpty && !understood {
                                Text("문장에서 시간이나 목적을 찾지 못했어요. 아래에서 골라 주세요.").font(.system(size: 12)).foregroundStyle(.orange)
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
                        Text("가격 정보가 아직 없어서 예산은 목록을 거르는 데 쓰지 못해요.").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
                    }
                    .padding(.horizontal, 20).padding(.vertical, 18)
                }
                Button {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isLocked = parsed.map { $0 != edited } ?? !text.isEmpty
                    context = text
                    intent = edited
                    speech.stopRecording()
                    dismiss()
                    onApply(text, isLocked)
                } label: {
                    Text("이 조건으로 바로 찾기").font(.system(size: 16, weight: .bold)).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 54).background(Color.teal, in: RoundedRectangle(cornerRadius: 17))
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        SettingsView(memory: memory, saved: saved, origin: origin, originName: origin.name, originCoordinate: origin.coordinate)
                    } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("설정")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("닫기") { speech.stopRecording(); dismiss() } }
            }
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
                parsed = edited
            }
            .onDisappear { if speech.isRecording { speech.stopRecording() } }
            .onChange(of: speech.transcript) { _, latest in if speech.isRecording { draft = latest } }
        }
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
                    .textFieldStyle(.roundedBorder).submitLabel(.search)
                    .onSubmit { searchRegion() }
                Button("검색") { searchRegion() }
                    .buttonStyle(.borderedProminent).tint(.teal)
                    .disabled(origin.isBusy || regionQuery.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 7) {
                Button { origin.useCurrentLocation() } label: { chipLabel("현재 위치", selected: origin.name == "현재 위치") }
                Button { origin.usePilot() } label: { chipLabel("용산역", selected: origin.isPilot) }
            }
            .buttonStyle(.plain)
            if !origin.recents.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(origin.recents) { recent in
                            Button {
                                origin.restore(name: recent.name, coordinate: CLLocationCoordinate2D(latitude: recent.latitude, longitude: recent.longitude))
                            } label: { chipLabel(recent.name, selected: origin.name == recent.name).fixedSize() }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if let message = origin.message { Text(message).font(.system(size: 11)).foregroundStyle(.orange) }
        }
    }

    private func searchRegion() {
        let query = regionQuery
        Task { await origin.search(query) }
    }

    private func chipLabel(_ text: String, selected: Bool) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            .foregroundStyle(selected ? Color.black : Color.white.opacity(0.85))
            .padding(.horizontal, 9).padding(.vertical, 8).frame(maxWidth: .infinity)
            .background(selected ? Color.teal : Color.white.opacity(0.07), in: Capsule())
            .overlay(Capsule().stroke(selected ? Color.teal : Color.white.opacity(0.1), lineWidth: 1))
    }

    private func settingChip(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}
