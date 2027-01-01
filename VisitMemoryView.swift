import SwiftUI

/// 기기 저장소만 쓴다. 추천 서버, AI 요청, 위치 권한과는 독립이다.
@MainActor
final class VisitMemoryStore: ObservableObject {
    @Published private(set) var data: VisitMemoryData
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        data = VisitMemoryPersistence.load(defaults)
    }

    private func update(_ change: (inout VisitMemoryData) -> Void) {
        var next = data
        change(&next)
        if VisitMemoryPersistence.save(next, to: defaults) { data = next }
    }

    func toggle(_ place: MemoryPlace) { update { $0.toggle(place) } }
    func record(id: UUID, place: MemoryPlace, purpose: String, feedback: VisitFeedback) {
        update { $0.record(id: id, place: place, purpose: purpose, feedback: feedback) }
    }
    func removeSaved(_ id: String) { update { $0.removeSaved(id) } }
    func removeVisit(_ id: UUID) { update { $0.removeVisit(id) } }
    func clear() { update { $0.clear() } }

    func label(for id: String) -> String? {
        var labels: [String] = []
        if data.isSaved(id) { labels.append("저장한 곳") }
        if let visit = data.latestVisit(placeID: id) {
            labels.append("지난 방문 · \(visit.feedback == .unrated ? "기록 있음" : visit.feedback.title)")
        }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }
}

struct MemoryBookmark: View {
    @ObservedObject var store: VisitMemoryStore
    let place: MemoryPlace
    var body: some View {
        let saved = store.data.isSaved(place.id)
        Button { store.toggle(place) } label: {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(saved ? Color.teal : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(saved ? "\(place.name) 저장 해제" : "\(place.name) 저장")
        .accessibilityAddTraits(saved ? .isSelected : [])
    }
}

struct MemoryHint: View {
    @ObservedObject var store: VisitMemoryStore
    let id: String
    var body: some View {
        if let label = store.label(for: id) {
            Label(label, systemImage: "clock.arrow.circlepath")
                .font(.caption).foregroundStyle(.mint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 읽기 쉬운 내 장소 목록. 날짜별 기록은 직접 확인한 방문만 집계한다.
struct VisitMemoryView: View {
    @ObservedObject var store: VisitMemoryStore
    let context: String
    let findNow: () -> TimeMapInput?
    let applyTime: (Int) -> Void
    let canFindNow: Bool
    @State private var currentMap: TimeMapInput?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var tab = Tab.saved
    @State private var clearPrompt = false
    @State private var search = ""

    private enum Tab: String, CaseIterable { case saved = "가고 싶은 곳", visited = "다녀온 곳" }

    private var month: [VisitMemoryEntry] { store.data.monthVisits() }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ place: MemoryPlace) -> Bool {
        query.isEmpty || place.name.localizedCaseInsensitiveContains(query) || (place.address?.localizedCaseInsensitiveContains(query) ?? false)
    }

    private var saved: [SavedMemoryPlace] {
        store.data.saved.filter { matches($0.place) }.sorted { $0.savedAt > $1.savedAt }
    }
    private var visits: [VisitMemoryEntry] {
        store.data.visits.filter { matches($0.place) }.sorted { $0.confirmedAt > $1.confirmedAt }
    }

    private var bodyContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                metric("저장한 곳", count: store.data.saved.count, unit: "곳")
                metric("이번 달 방문", count: month.count, unit: "회")
                metric("이달 좋았던 방문", count: month.filter { $0.feedback == .good }.count, unit: "회")
            }
            if !store.data.revisitIDs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        currentMap = findNow()
                    } label: {
                        HStack {
                            Label("지금 갈 수 있는 내 장소", systemImage: "map")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.font(.subheadline.bold()).padding(12).frame(minHeight: 48)
                            .foregroundStyle(.black).background(Color.teal, in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain).disabled(!canFindNow).opacity(canFindNow ? 1 : 0.45)
                        .accessibilityIdentifier("memory.findNow")
                    Text(context).font(.caption).foregroundStyle(.secondary)
                    if !canFindNow { Text("현재 안내를 마치거나 추천 서버에 연결한 뒤 확인할 수 있어요.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Picker("기록 종류", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            TextField("장소 이름 또는 주소 검색", text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("memory.search")
            if tab == .saved {
                if saved.isEmpty {
                    empty(store.data.saved.isEmpty ? "아직 저장한 장소가 없어요" : "일치하는 저장 장소가 없어요",
                          detail: store.data.saved.isEmpty ? "추천 카드나 시간 지도에서 북마크를 눌러 보세요." : "다른 검색어를 입력해 보세요.")
                }
                ForEach(saved) { entry in
                    placeRow(entry.place, subtitle: "\(entry.savedAt.formatted(date: .abbreviated, time: .omitted)) 저장", remove: { store.removeSaved(entry.id) })
                }
            } else {
                if visits.isEmpty {
                    empty(store.data.visits.isEmpty ? "아직 방문 기록이 없어요" : "일치하는 방문 기록이 없어요",
                          detail: store.data.visits.isEmpty ? "가기로 한 장소에서 실제로 다녀온 뒤 방문 기록을 남겨 보세요." : "다른 검색어를 입력해 보세요.")
                }
                ForEach(visits) { entry in
                    placeRow(entry.place, subtitle: "\(entry.confirmedAt.formatted(date: .abbreviated, time: .shortened)) · \(entry.purpose) · \(entry.feedback.title)", remove: { store.removeVisit(entry.id) })
                }
            }
            Text("방문은 직접 남긴 기록이며 위치로 자동 확인하지 않아요. 저장된 장소는 다음 시간 지도에서 현재 조건에 맞는 후보와 다시 대조해요. 이전 영업시간·도보 시간은 재사용하지 않아요.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("기기에만 저장하며 추천 서버나 AI로 전송하지 않아요.")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding(16)
    }

    var body: some View {
        NavigationStack {
            ScrollView { bodyContent }
                .navigationTitle("내 장소")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("닫기") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("모든 저장·방문 기록 지우기", role: .destructive) { clearPrompt = true }
                                .disabled(store.data.saved.isEmpty && store.data.visits.isEmpty)
                        } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("기록 관리") }
                    }
                }
                .confirmationDialog("기록을 모두 지울까요?", isPresented: $clearPrompt, titleVisibility: .visible) {
                    Button("모두 지우기", role: .destructive) { store.clear() }
                    Button("취소", role: .cancel) {}
                } message: { Text("이 기기의 저장 장소와 방문 기록이 모두 삭제됩니다.") }
        }
        .fullScreenCover(item: $currentMap) { input in
            TimeMapView(input: input, memory: store, openMemory: true, apply: applyTime)
        }
        .preferredColorScheme(.dark)
    }

    private func metric(_ label: String, count: Int, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text("\(count)\(unit)").font(.title2.bold()).monospacedDigit().foregroundStyle(.mint)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 15))
            .accessibilityElement(children: .combine)
    }

    private func empty(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: tab == .saved ? "bookmark" : "calendar").font(.title2).foregroundStyle(.mint)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }

    private func placeRow(_ place: MemoryPlace, subtitle: String, remove: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(place.name).font(.headline)
                if let address = place.address, !address.isEmpty { Text(address).font(.caption).foregroundStyle(.secondary) }
                Text(subtitle).font(.caption).foregroundStyle(.mint)
                if let url = MapLinks.info(name: place.name, address: place.address) {
                    Button("장소 정보 확인") { openURL(url) }
                        .font(.subheadline).buttonStyle(.plain)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(role: .destructive, action: remove) {
                Image(systemName: "trash").foregroundStyle(.secondary).frame(width: 44, height: 44)
            }.buttonStyle(.plain).accessibilityLabel("\(place.name) \(tab == .saved ? "저장 해제" : "방문 기록 삭제")")
        }.padding(13).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 15))
    }
}
