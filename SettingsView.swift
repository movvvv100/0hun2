import CoreLocation
import SwiftUI

struct SettingsView: View {
    @ObservedObject var memory: PlaceMemory
    @ObservedObject var saved: SavedPlaces
    @ObservedObject var origin: OriginStore
    let originName: String
    let originCoordinate: CLLocationCoordinate2D

    @Environment(\.openURL) private var openURL
    @AppStorage(WalkSettings.paceKey) private var pace = WalkSettings.normalPace
    @AppStorage(WalkSettings.bufferKey) private var buffer = 7
    @AppStorage(ServerConfig.storageKey) private var savedAddress = ""
    @StateObject private var plan = PlanStore()
    @State private var address = ""
    @State private var isChecking = false
    @State private var checkMessage = ""
    @State private var checkPassed = false
    @State private var showEngineDemo = false

    var body: some View {
        Form {
            walkSection
            savedSection
            memorySection
            serverSection
            Section("개인정보") {
                Text("적은 문장과 주변 가게 이름은 Google Gemini로 보내요. 무료 등급에서는 Google 제품 개선에 쓰일 수 있으니 이름이나 전화번호는 적지 마세요. 내 위치는 가게와 날씨를 찾는 데만 쓰고 Gemini에는 보내지 않아요.")
                    .font(.footnote)
            }
            Section("데이터 출처") {
                Text("소상공인시장진흥공단 상가(상권)정보, Apple 지도, © OpenStreetMap contributors (공원·전시·영업시간), Open-Meteo.com 날씨. 서버에 키가 있으면 카카오맵 오픈 API로 가게가 있는지도 확인해요.")
                    .font(.footnote)
            }
            Section("개발용") {
                Button("검증된 정보로 추천하는 화면 미리보기 (가상 장소)") {
                    plan.discover(PlanRequest(anchorID: "yongsan_pilot", radiusM: 1000, availableMinutes: 60, budgetKRW: 15000, mood: "calm"))
                    showEngineDemo = true
                }
                .font(.footnote)
            }
        }
        .navigationTitle("설정")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { address = savedAddress }
        .sheet(isPresented: $showEngineDemo) {
            PlanResultView(store: plan, originName: originName, originCoordinate: originCoordinate, onClose: { showEngineDemo = false })
                .preferredColorScheme(.dark)
        }
    }

    private var walkSection: some View {
        Section {
            Picker("걷는 속도", selection: $pace) {
                Text("천천히").tag(50)
                Text("보통").tag(WalkSettings.normalPace)
                Text("빠르게").tag(80)
            }
            Picker("돌아올 때 여유 시간", selection: $buffer) {
                ForEach([3, 7, 10, 15, 20], id: \.self) { Text("\($0)분").tag($0) }
            }
        } header: {
            Text("시간 계산")
        } footer: {
            Text("짐이 있거나 아이와 함께면 '천천히'를 골라 주세요. 갈 수 있는 곳과 나설 시각이 함께 바뀌어요.")
        }
    }

    private var savedSection: some View {
        Section {
            if saved.places.isEmpty { Text("아직 없어요").foregroundStyle(.secondary) }
            ForEach(saved.places) { place in
                Button {
                    if let url = MapLinks.walking(to: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)) { openURL(url) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.name).foregroundStyle(.primary)
                        Text("\(place.kindTitle), \(place.foundFrom)에서 찾은 곳").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .swipeActions { Button("지우기", role: .destructive) { saved.remove(place.id) } }
            }
            if !origin.recents.isEmpty { Button("최근 출발점 지우기") { origin.clearRecents() }.font(.footnote) }
        } header: {
            Text("저장한 곳")
        } footer: {
            Text("누르면 길찾기가 열리고, 왼쪽으로 밀면 지워요. 이 아이폰에만 저장돼요.")
        }
    }

    private var serverSection: some View {
        Section {
            TextField(ServerConfig.defaultAddress, text: $address)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button(isChecking ? "확인하는 중…" : "저장하고 연결 확인") { check() }.disabled(isChecking)
            if !checkMessage.isEmpty {
                Text(checkMessage).font(.footnote).foregroundStyle(checkPassed ? Color.teal : Color.orange)
            }
        } header: {
            Text("서버 주소")
        } footer: {
            Text("비워 두면 기본 주소를 써요. 무료 서버는 쉬고 있으면 켜지는 데 1분쯤 걸려요.")
        }
    }

    private var memorySection: some View {
        Section {
            if memory.records.isEmpty { Text("아직 없어요").foregroundStyle(.secondary) }
            ForEach(memory.records) { record in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.name)
                        Text(record.reason == .gone ? "없어진 가게" : "오늘 문 닫음").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("되돌리기") { memory.remove(record.id) }.font(.footnote)
                }
            }
        } header: {
            Text("추천에서 뺀 곳")
        } footer: {
            Text("이 아이폰에만 저장해요. '오늘 문 닫음'은 내일이면 다시 나와요.")
        }
    }

    private func check() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty || ServerConfig.url(from: text) != nil else { return show("https://로 시작하는 주소를 넣어 주세요.", passed: false) }
        savedAddress = text
        guard let base = ServerConfig.base else { return show("서버 주소가 없어요.", passed: false) }
        isChecking = true
        checkMessage = ""
        Task {
            let answer = await ServerConfig.health(at: base)
            isChecking = false
            guard let health = answer else { return show("연결하지 못했어요. 주소와 서버가 켜져 있는지 확인해 주세요.", passed: false) }
            if !health.hasKey {
                show("연결됐지만 서버에 가게 검색 키가 없어요.", passed: false)
            } else if !health.hasAIKey {
                show("가게 검색은 돼요. AI 추천을 쓰려면 서버에 Gemini 키를 넣어 주세요.", passed: false)
            } else {
                show("잘 연결됐어요. 가게 검색과 AI 추천을 쓸 수 있어요.", passed: true)
            }
        }
    }

    private func show(_ text: String, passed: Bool) {
        checkMessage = text
        checkPassed = passed
    }
}
