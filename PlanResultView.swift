import CoreLocation
import SwiftUI

struct PlanResultView: View {
    @ObservedObject var store: PlanStore
    let originName: String
    let originCoordinate: CLLocationCoordinate2D
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.gray.opacity(0.25)).frame(width: 38, height: 5).padding(.top, 10).padding(.bottom, 12)
            titleBar
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    switch store.phase {
                    case .loading: loadingView
                    case .failed: failedView
                    case .loaded(let response): loadedView(response)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 22)
            }
            .frame(maxHeight: .infinity)
        }
        .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
        .shadow(color: .black.opacity(0.12), radius: 22, y: -8)
    }

    private var titleBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(store.request.availableMinutes)분 안에 다녀오기").font(.system(size: 21, weight: .bold, design: .rounded))
                Text(conditionText).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.66))
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.white.opacity(0.66))
                    .frame(width: 32, height: 32).background(Color.white.opacity(0.08), in: Circle())
            }
            .accessibilityLabel("결과 닫기")
        }
        .padding(.horizontal, 20).padding(.bottom, 14)
    }

    private var conditionText: String {
        let budget = store.request.budgetKRW == nil ? "예산 제한 없음" : "\(PlanStore.budgetText(store.request.budgetKRW)) 이하"
        let mood = store.request.mood == "calm" ? " · 차분하게" : ""
        return "\(originName) 출발 · 반경 \(store.request.radiusM)m · \(budget)\(mood)"
    }

    private var loadingView: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("조건에 맞는 곳을 확인하는 중이에요").font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.66))
        }
        .frame(maxWidth: .infinity, minHeight: 90)
    }

    private var failedView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("장소 정보를 불러오지 못했어요", systemImage: "wifi.exclamationmark").font(.system(size: 15, weight: .bold))
            Text("조건에 맞는 곳이 없는 게 아니라 연결에 문제가 생겼어요. 조건은 그대로 남아 있어요.")
                .font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true)
            actionButton("다시 시도", symbol: "arrow.clockwise", prominent: true) { store.retry() }
            if store.canUndo { undoButton }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func loadedView(_ response: PlanResponse) -> some View {
        if response.dataMode == "replay" { replayBadge }
        if let change = response.changeReason { changeBanner(change) }
        if response.scenes.isEmpty {
            emptyView
        } else {
            ForEach(response.scenes) { scene in
                PlanCard(
                    scene: scene,
                    isSelected: store.selectedPlaceID == scene.placeId,
                    isReplay: response.dataMode == "replay",
                    originName: originName,
                    originCoordinate: originCoordinate,
                    onSelect: { store.selectedPlaceID = scene.placeId },
                    onSkip: { store.skip(scene) }
                )
            }
        }
        situationSection
        if store.canUndo { undoButton }
        toolTraceView(response.toolTrace)
    }

    /// 무엇이 바뀌든 여기서 바꾼다. 바꾼 것 하나만 달라지고 나머지 조건은 그대로 둔다.
    private var situationSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("상황이 바뀌었나요?").font(.system(size: 14, weight: .bold))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                Menu {
                    ForEach(PlanStore.minuteChoices.filter { $0 != store.request.availableMinutes }, id: \.self) { value in
                        Button("\(value)분") { store.changeMinutes(value) }
                    }
                } label: { situationChip("남은 시간", value: "\(store.request.availableMinutes)분", symbol: "clock") }
                Menu {
                    ForEach(PlanStore.budgetChoices.filter { $0 != store.request.budgetKRW }, id: \.self) { value in
                        Button(PlanStore.budgetText(value)) { store.changeBudget(value) }
                    }
                } label: { situationChip("예산", value: PlanStore.budgetText(store.request.budgetKRW), symbol: "wonsign.circle") }
                Menu {
                    ForEach(PlanStore.radiusChoices.filter { $0 != store.request.radiusM }, id: \.self) { value in
                        Button("\(value)m 안에서") { store.changeRadius(value) }
                    }
                } label: { situationChip("거리", value: "\(store.request.radiusM)m", symbol: "figure.walk") }
                Button { store.toggleCalm() } label: {
                    situationChip("분위기", value: store.request.mood == nil ? "상관없음" : "차분하게", symbol: "leaf")
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private func situationChip(_ title: String, value: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.teal).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.66))
                Text(value).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.66))
        }
        .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 46)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
        .contentShape(Rectangle())
    }

    private var undoButton: some View {
        actionButton("바꾸기 전으로 되돌리기", symbol: "arrow.uturn.backward", prominent: false) { store.undo() }
    }

    private var replayBadge: some View {
        Menu {
            Button("연결 오류 화면 보기") { store.simulateFailure() }
        } label: {
            Label("시연용 재생 · 가상 장소 · 월요일 14:00 기준", systemImage: "play.rectangle.fill")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.yellow)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.yellow.opacity(0.12), in: Capsule())
        }
    }

    private func changeBanner(_ change: ChangeReason) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(store.changeSummary ?? "조건 변경").font(.system(size: 15, weight: .bold))
            Text(changeText(change)).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true)
            Text("나머지 조건은 그대로예요").font(.system(size: 11, weight: .medium)).foregroundStyle(.teal)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.teal.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private func changeText(_ change: ChangeReason) -> String {
        switch change.code {
        case .kept: return "고른 곳은 바뀐 상황에서도 갈 수 있어서 그대로 두었어요."
        case .changed:
            guard change.previousPlaceId != nil else { return "바뀐 상황에 맞춰 다시 골랐어요." }
            return "\(dropText(change.droppedBy)) 지금 갈 수 있는 곳으로 바꿨어요."
        case .noAlternative: return "\(dropText(change.droppedBy)) 대신할 곳도 찾지 못했어요."
        }
    }

    private func dropText(_ code: String?) -> String {
        switch code {
        case "OVER_TIME": return "고른 곳은 남은 시간 안에 다녀올 수 없어요."
        case "OVER_BUDGET": return "고른 곳은 예산을 넘어요."
        case "OUT_OF_RADIUS": return "고른 곳은 정한 거리보다 멀어요."
        case "CLOSED": return "고른 곳은 영업시간이 맞지 않아요."
        case "EXCLUDED": return "못 가게 된 곳은 뺐어요."
        case "NOT_TOP_CHOICE": return "바뀐 조건에 더 맞는 곳이 있어요."
        default: return "바뀐 상황으로 다시 확인했어요."
        }
    }

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("현재 확인한 후보 중 이 조건의 계획을 만들 수 없어요", systemImage: "magnifyingglass")
                .font(.system(size: 14, weight: .bold)).fixedSize(horizontal: false, vertical: true)
            Text("조건은 마음대로 바꾸지 않아요. 아래에서 시간·예산·거리 중 하나를 넓혀 보세요.").font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
    }

    private func toolTraceView(_ steps: [ToolStep]) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(steps) { step in
                    Text("\(step.tool) · \(step.purpose) · \(step.count)곳 · \(step.ms)ms").font(.system(size: 11, design: .monospaced))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        } label: {
            Text("도구 호출 기록").font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(Color.white.opacity(0.66)).tint(Color.secondary)
    }

    private func actionButton(_ title: String, symbol: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 14, weight: .bold))
                .foregroundStyle(prominent ? Color.black : Color.white)
                .frame(maxWidth: .infinity).frame(height: 48)
                .background(prominent ? Color.teal : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
    }
}

private struct PlanCard: View {
    let scene: PlanScene
    let isSelected: Bool
    let isReplay: Bool
    let originName: String
    let originCoordinate: CLLocationCoordinate2D
    let onSelect: () -> Void
    let onSkip: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var showEvidence = false

    private var tint: Color { scene.scene == .practical ? .orange : .teal }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(scene.scene == .practical ? "실용 · 가장 빨리 다녀오는 곳" : "무드 · 차분함을 확인한 곳",
                              systemImage: scene.scene == .practical ? "clock.fill" : "leaf.fill")
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
                        Spacer()
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").foregroundStyle(isSelected ? tint : Color.white.opacity(0.66))
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text(scene.label).font(.system(size: 17, weight: .bold))
                        Spacer()
                        Text("총 \(scene.planMinutes)분").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                    }
                    Text("\(scene.category) · \(costText)").font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.66))
                    HStack(spacing: 6) {
                        timePart("가기", scene.timingBreakdown.outboundMin)
                        timePart("체류", scene.timingBreakdown.dwellMin)
                        timePart("오기", scene.timingBreakdown.returnMin)
                        timePart("여유", scene.timingBreakdown.bufferMin)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            HStack(spacing: 8) {
                smallButton(showEvidence ? "접기" : "근거", symbol: "doc.text.magnifyingglass") { showEvidence.toggle() }
                smallButton("여긴 못 가요", symbol: "nosign", action: onSkip)
                smallButton("지도", symbol: "map.fill") { if let url = mapURL { openURL(url) } }
            }
            if showEvidence { evidenceView }
        }
        .padding(14)
        .background(isSelected ? tint.opacity(0.12) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(isSelected ? tint.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
    }

    private var costText: String {
        let price = scene.costKrw == 0 ? "무료" : "\(scene.costKrw.formatted())원"
        guard let scope = scene.costScope, !scope.isEmpty else { return price }
        return "\(price)(\(scope))"
    }

    private var evidenceView: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(scene.evidence) { item in
                HStack(alignment: .top) {
                    Text(evidenceName(item.kind)).font(.system(size: 12, weight: .semibold)).frame(width: 64, alignment: .leading)
                    Text("\(item.sourceRef ?? "출처 없음") · \(item.checkedAt ?? "날짜 없음") 확인").font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.66))
                }
            }
            Text("체류 시간과 여유 7분은 계획을 위한 가정이에요.").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func evidenceName(_ kind: String) -> String {
        switch kind {
        case "hours": return "영업시간"
        case "cost": return "비용"
        case "route": return "도보 왕복"
        case "calm": return "차분함"
        default: return kind
        }
    }

    /// 가상 장소는 실제로 없으므로 출발점을 연다.
    private var mapURL: URL? {
        if !isReplay, let source = scene.sourceUrl, let url = URL(string: source) { return url }
        var parts = URLComponents(string: "https://maps.apple.com/")
        let point = "\(originCoordinate.latitude),\(originCoordinate.longitude)"
        parts?.queryItems = [
            URLQueryItem(name: "q", value: isReplay ? originName : scene.label),
            URLQueryItem(name: isReplay ? "ll" : "sll", value: point)
        ]
        return parts?.url
    }

    private func timePart(_ title: String, _ minutes: Int) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.66))
            Text("\(minutes)분").font(.system(size: 13, weight: .semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity).padding(.vertical, 6)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func smallButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity).frame(height: 36)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
    }
}
