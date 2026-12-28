import CoreLocation
import SwiftUI

/// 수집한 실제 장소를 조건에 맞는 순서로 보여준다.
struct CollectedPlacesView: View {
    @Binding var intent: VisitIntent
    @Binding var radius: Int
    @Binding var skippedIDs: [String]
    let places: [FoundPlace]
    let isLoading: Bool
    let appleSearchFailed: Bool
    let usedServer: Bool
    let originName: String
    let originCoordinate: CLLocationCoordinate2D
    let onRetry: () -> Void
    let onShowEngineDemo: () -> Void
    let onClose: () -> Void

    @Environment(\.openURL) private var openURL

    private let muted = Color.white.opacity(0.66)

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.white.opacity(0.25)).frame(width: 38, height: 5).padding(.top, 10).padding(.bottom, 12)
            titleBar
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    situationSection
                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("주변 장소를 모으는 중이에요").font(.system(size: 13)).foregroundStyle(muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 80)
                    } else {
                        if appleSearchFailed { failedNotice }
                        if !usedServer { serverNotice }
                        if places.isEmpty { emptyNotice }
                        ForEach(Array(places.enumerated()), id: \.element.id) { index, place in
                            row(place, isTop: index == 0)
                        }
                        if !places.isEmpty { unverifiedNotice }
                    }
                    Button(action: onShowEngineDemo) {
                        Text("검증된 정보로 추천하는 화면 미리보기 (가상 장소)").font(.system(size: 12, weight: .medium)).foregroundStyle(muted)
                            .frame(maxWidth: .infinity).frame(height: 40)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.bottom, 22)
            }
            .frame(maxHeight: 470)
        }
        .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
        .shadow(color: .black.opacity(0.12), radius: 22, y: -8)
    }

    private var titleBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 21, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("\(originName) 출발 · \(radius)m 안 · \(intent.summary)").font(.system(size: 12)).foregroundStyle(muted).lineLimit(2)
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

    private func row(_ place: FoundPlace, isTop: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: place.kind.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(place.kind.tint)
                    .frame(width: 40, height: 40).background(place.kind.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    if isTop { Text("조건에 가장 가까워요").font(.system(size: 10, weight: .bold)).foregroundStyle(.teal) }
                    Text(place.name).font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                    Text("\(place.kind.title) · 걸어서 약 \(place.walkMinutes)분 · 직선 \(place.distance)m").font(.system(size: 12)).foregroundStyle(muted)
                    if intent.hasTimeLimit { Text(stayText(place)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.white.opacity(0.9)) }
                    if let address = place.address { Text(address).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                smallButton("길찾기", symbol: "figure.walk") { if let url = directionsURL(place) { openURL(url) } }
                smallButton("정보 확인", symbol: "magnifyingglass") { if let url = infoURL(place) { openURL(url) } }
                smallButton("여긴 못 가요", symbol: "nosign") { skippedIDs.append(place.id) }
            }
        }
        .padding(12)
        .background(Color.white.opacity(isTop ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(isTop ? Color.teal.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
    }

    private func stayText(_ place: FoundPlace) -> String {
        "최대 \(VisitIntent.durationText(place.stayMinutes(within: intent.maxMinutes))) 머물 수 있어요"
    }

    private func directionsURL(_ place: FoundPlace) -> URL? {
        var parts = URLComponents(string: "https://maps.apple.com/")
        parts?.queryItems = [
            URLQueryItem(name: "saddr", value: "\(originCoordinate.latitude),\(originCoordinate.longitude)"),
            URLQueryItem(name: "daddr", value: "\(place.latitude),\(place.longitude)"),
            URLQueryItem(name: "dirflg", value: "w")
        ]
        return parts?.url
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
        Text("도보 시간은 직선거리로 추정했어요. 영업 여부·가격·실제로 조용한지는 확인하지 않았으니 가기 전에 '정보 확인'을 눌러 주세요.\n장소: Apple 지도, 소상공인시장진흥공단 상가(상권)정보")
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
