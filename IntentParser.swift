import Foundation

enum VisitKind: String, CaseIterable, Identifiable {
    case any, work, meal, coffee, see

    var id: String { rawValue }
    var title: String {
        switch self {
        case .any: return "아무거나"
        case .work: return "작업"
        case .meal: return "식사"
        case .coffee: return "카페"
        case .see: return "구경"
        }
    }
    var symbol: String {
        switch self {
        case .any: return "sparkles"
        case .work: return "laptopcomputer"
        case .meal: return "fork.knife"
        case .coffee: return "cup.and.saucer.fill"
        case .see: return "figure.walk"
        }
    }
}

struct VisitIntent: Equatable {
    /// 시간을 말하지 않았을 때. 임의로 60분이라고 가정하지 않는다.
    static let noTimeLimit = 9999
    static let timeChoices = [20, 30, 45, 60, 90, 120, 180, noTimeLimit]

    var minMinutes: Int?
    var maxMinutes = VisitIntent.noTimeLimit
    var maxWalkMinutes: Int?
    var minimumStay: Int?
    var maxRoundWalk: Int?
    var budgetKRW: Int?     // nil = 제한 없음
    var quiet = false
    var kind = VisitKind.any
    var excludesCafe = false
    /// 찾는 메뉴나 가게 종류 (예: 라멘). 비어 있으면 가리지 않는다.
    var keywords: [String] = []

    var timeText: String {
        if let minMinutes, minMinutes < maxMinutes {
            if minMinutes % 60 == 0 && maxMinutes % 60 == 0 { return "\(minMinutes / 60)~\(maxMinutes / 60)시간" }
            return "\(minMinutes)~\(maxMinutes)분"
        }
        return Self.durationText(maxMinutes)
    }

    var summary: String {
        var parts = [timeText, kind == .any ? "어떤 곳이든" : kind.title]
        if let minimumStay { parts.append("최소 체류 \(minimumStay)분") }
        if let maxRoundWalk { parts.append("왕복 도보 \(maxRoundWalk)분 이내") }
        if let maxWalkMinutes { parts.append("편도 \(maxWalkMinutes)분 이내") }
        if quiet { parts.append("조용한 곳") }
        if excludesCafe { parts.append("카페 제외") }
        if let first = keywords.first { parts.append(first) }
        if let budgetKRW { parts.append("\(budgetKRW.formatted())원 이하") }
        return parts.joined(separator: " · ")
    }

    var hasTimeLimit: Bool { maxMinutes < Self.noTimeLimit }

    static func durationText(_ minutes: Int) -> String {
        if minutes >= noTimeLimit { return "시간 무관" }
        if minutes < 60 { return "\(minutes)분" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60)시간" : "\(minutes / 60)시간 \(rest)분"
    }
}

/// 적거나 말한 문장에서 시간·예산·목적·분위기를 찾는다. 문장에 없는 조건은 바꾸지 않는다.
enum IntentParser {
    static let walkPattern = #"(?:편도|걸어서|도보)\s*(?:로\s*)?(\d+)\s*분|(\d+)\s*분\s*(?:(?:정도\s*)?거리|안쪽)"#
    static let roundWalkPattern = #"왕복\s*(?:도보\s*)?(\d{1,4})\s*분"#
    static let stayPattern = #"(?:최소(?:한)?|적어도|체류(?:\s*시간)?(?:은|는)?\s*(?:최소)?)\s*(\d{1,4})\s*분(?!\s*(?:전|뒤|남|거리|걸어|도보))|(?<=에서)\s*(\d{1,4})\s*분\s*정도\s*(?=쉬|쉴|머물|작업|공부)|(?<!\d)(\d{1,4})\s*분\s*(?:이상(?:은)?|은|만큼은)\s*(?=(?:카페에서\s*)?(?:작업|앉|머물|머무|체류|쉴|쉬|공부|식사|집중|있고|있을|있어))"#
    static let clearStayPattern = #"(?:최소\s*)?체류(?:\s*시간)?(?:은|는)?\s*(?:상관없|상관\s*없|제한\s*없|해제|취소|기본)"#
    static let digitalPattern = #"(?<![\d:])([01]?\d|2[0-3])(?:：|:)([0-5]\d)(?![\d:])"#
    static let earlyPattern = #"(?<!\d)(\d{1,3})\s*분\s*(?:전(?:에|에는|까지)?(?=\s|[.,!?]|$|도착|돌아|복귀)|여유\s*(?:를\s*)?두)"#
    /// "5시 20분", "오후 3시 반". "2시간"과 "2시부터"는 아니다.
    static let clockPattern = #"(오전|오후|아침|낮|저녁|밤)?\s*(?<!\d)(\d{1,2})\s*시(?!간)(?:\s*(\d{1,2})\s*분|\s*(반))?(?!\s*부터)"#
    static let hourPairPattern = #"(한\s*두|두\s*세|두세|서너)\s*시간"#
    static let hourRangePattern = #"(\d+|한|두|세)\s*(?:시간)?\s*(?:~|-|–|∼|에서)\s*(\d+|두|세|네)\s*시간"#
    static let minuteRangePattern = #"(\d+)\s*분?\s*(?:~|-|–|∼|에서)\s*(\d+)\s*분"#
    static let hourPattern = #"(\d+(?:\.\d+)?|한|두|세|네)\s*시간(?:\s*(반)|\s*(\d+)\s*분)?"#
    static let minutePattern = #"(\d+)\s*분"#
    static let manPattern = #"(?:(\d+(?:\.\d+)?|[일이삼사오육칠팔구])\s*|(?<![가-힣])|(?<=[한딱약총]))만\s*(?:(\d+|[일이삼사오육칠팔구])\s*천|(\d{4}))?\s*원(?!하|해|한|할|함)"#
    static let cheonPattern = #"(\d+|[일이삼사오육칠팔구])\s*천\s*원"#
    static let wonPattern = #"(\d{1,3}(?:,\d{3})+|\d{4,6})\s*원"#
    /// 메뉴를 말하면 이름이나 업종에 이 말이 들어 있는 곳만 찾는다.
    static let menus: [(pattern: String, keywords: [String])] = [
        ("라멘|라면", ["라멘", "일식 면"]), ("초밥|스시", ["초밥", "스시"]), ("(?<![가-힣])회(?=[를나]?\\s*(?:먹|한|$))|횟집|물회", ["횟집", "회/초밥", "수산"]), ("돈가스|돈까스|카츠", ["돈가스", "돈까스", "카츠"]),
        ("국밥|해장국", ["국밥", "해장", "국/탕"]), ("쌀국수|베트남", ["쌀국수", "베트남"]), ("칼국수|국수", ["국수"]), ("냉면|밀면", ["냉면", "밀면"]), ("파스타|스파게티", ["파스타"]),
        ("피자", ["피자"]), ("버거|햄버거", ["버거"]), ("김밥|분식|떡볶이|만두", ["김밥", "분식", "떡볶이", "만두"]), ("치킨", ["치킨", "통닭"]),
        ("곱창|막창", ["곱창", "막창"]), ("족발|보쌈", ["족발", "보쌈"]), ("닭갈비|찜닭|삼계탕", ["닭", "삼계탕"]), ("조개|해물|게장|대게", ["해산물", "조개", "해물", "대게"]),
        ("삼겹살|고기", ["고기", "삼겹", "구이"]), ("짜장|짬뽕|중국집|중식", ["중국집", "반점", "중화"]), ("마라탕|훠궈", ["마라", "훠궈"]),
        ("샌드위치|샐러드|토스트", ["샌드위치", "샐러드", "토스트"]), ("빵|베이커리", ["빵", "베이커리", "브레드"]),
        ("빙수|아이스크림", ["빙수", "아이스크림"]), ("전시", ["미술관", "갤러리", "박물관", "문화공간", "전시"]), ("영화", ["영화관", "시네마"]), ("산책|공원", ["공원", "정원", "전망"]),
        ("미술관|갤러리", ["미술관", "갤러리"]), ("박물관", ["박물관"]), ("서점|책방", ["서점", "책방", "문고"]), ("시장", ["시장"])
    ]
    static let quietPattern = #"조용|차분|한적|고요|집중"#
    static let noCafePattern = #"카페\s*(?:는|은)?\s*(?:말고|빼|제외|싫)"#
    static let workPattern = #"작업|노트북|공부|과제|업무|일할|일하|집중|스터디|회의"#
    static let mealPattern = #"밥|식사|점심|저녁\s*먹|아침\s*먹|배고|한\s*끼|먹을|먹고|맛집|식당"#
    static let seePattern = #"구경|산책|전시|둘러|볼거리|볼\s*만|미술관|박물관|공원"#
    static let coffeePattern = #"카페|커피|디저트|빵집|쉴|쉬고|쉬었"#

    /// 하나라도 알아들었으면 true
    @discardableResult
    static func apply(_ text: String, to intent: inout VisitIntent) -> Bool {
        var understood = false
        if let time = minutes(in: text) {
            intent.minMinutes = time.min
            intent.maxMinutes = time.max
            understood = true
        }
        if contains(clearStayPattern, text) {
            intent.minimumStay = nil
            understood = true
        } else if let stay = minimumStay(in: text) {
            intent.minimumStay = stay
            understood = true
        }
        if let round = roundWalkLimit(in: text) {
            intent.maxRoundWalk = round
            understood = true
        }
        if let walk = walkLimit(in: text) {
            intent.maxWalkMinutes = walk
            understood = true
        }
        if let budget = budget(in: text) {
            intent.budgetKRW = perPerson(budget, in: text)
            understood = true
        }
        if contains(quietPattern, text) {
            intent.quiet = true
            understood = true
        }
        if contains(noCafePattern, text) {
            intent.excludesCafe = true
            if intent.kind == .coffee { intent.kind = .any }
            understood = true
        }
        let menu = menus.first { contains($0.pattern, text) }
        if let kind = kind(in: text) {
            // 목적이 바뀌면 전에 찾던 메뉴는 더 이상 맞지 않는다.
            if kind != intent.kind { intent.keywords = [] }
            intent.kind = kind
            understood = true
        }
        if let menu {
            intent.keywords = menu.keywords
            if kind(in: text) == nil { intent.kind = kindOfMenu(menu.pattern) }
            understood = true
        }
        return understood
    }

    private static func kindOfMenu(_ pattern: String) -> VisitKind {
        if ["전시", "영화", "산책|공원", "미술관|갤러리", "박물관", "서점|책방", "시장"].contains(pattern) { return .see }
        return ["빵|베이커리", "빙수|아이스크림"].contains(pattern) ? .coffee : .meal
    }

    static func kind(in text: String) -> VisitKind? {
        if contains(workPattern, text) { return .work }
        if contains(mealPattern, text) { return .meal }
        if contains(seePattern, text) { return .see }
        if contains(coffeePattern, text) && !contains(noCafePattern, text) { return .coffee }
        return nil
    }

    private static func withoutClock(_ text: String) -> String {
        text.replacingOccurrences(of: digitalPattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: clockPattern, with: " ", options: .regularExpression)
    }

    static func roundWalkLimit(in text: String) -> Int? {
        guard let raw = match(roundWalkPattern, withoutClock(text))?[1], let value = Int(raw) else { return nil }
        return min(1440, max(1, value))
    }

    static func minimumStay(in text: String) -> Int? {
        let rest = withoutClock(text)
            .replacingOccurrences(of: roundWalkPattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: walkPattern, with: " ", options: .regularExpression)
        guard let found = match(stayPattern, rest), let raw = found[1] ?? found[2] ?? found[3],
              let value = Int(raw), value > 0 else { return nil }
        return min(1440, value)
    }

    static func walkLimit(in text: String) -> Int? {
        let rest = withoutClock(text).replacingOccurrences(of: roundWalkPattern, with: " ", options: .regularExpression)
        guard let found = match(walkPattern, rest), let raw = found[1] ?? found[2], let value = Int(raw) else { return nil }
        return min(1440, max(1, value))
    }

    static func minutes(in original: String, now: Date = Date()) -> (min: Int?, max: Int)? {
        let text = original.replacingOccurrences(of: digitalPattern, with: "$1시 $2분", options: .regularExpression)
        let left = minutesUntilClock(in: text, now: now)
        let rest = withoutClock(text)
            .replacingOccurrences(of: roundWalkPattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: walkPattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: stayPattern, with: " ", options: .regularExpression)
        if let left, let raw = match(earlyPattern, rest)?[1], let margin = Int(raw) {
            return (nil, max(1, left - margin))
        }
        if let spoken = duration(in: rest) { return spoken }
        return left.map { (nil, $0) }
    }

    /// 문장 속 시각까지 남은 분. 오전·오후를 말하지 않았으면 다음에 오는 시각으로 본다. 10시간 넘게 남았으면 쓰지 않는다.
    static func minutesUntilClock(in text: String, now: Date = Date()) -> Int? {
        guard let found = match(clockPattern, text), let hourText = found[2], let hour = Int(hourText), hour <= 24 else { return nil }
        let minute = found[4] != nil ? 30 : (Int(found[3] ?? "0") ?? 0)
        guard minute < 60 else { return nil }
        let hours: [Int]
        switch found[1] ?? "" {
        case "": hours = hour <= 12 ? [hour % 12, hour % 12 + 12] : [hour]
        case "오전", "아침": hours = [hour % 12]
        case "밤": hours = [hour == 12 ? 0 : (hour < 12 ? hour + 12 : hour)]
        default: hours = [hour < 12 ? hour + 12 : hour]
        }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        let current = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let waits = hours.map { ($0 * 60 + minute - current + 2880) % 1440 }.filter { $0 > 0 }
        guard let left = waits.min(), left <= 600 else { return nil }
        return left
    }

    /// "1~2시간", "40분"처럼 길이로 말한 시간. "5시 20분"의 20분은 길이가 아니다.
    private static func duration(in text: String) -> (min: Int?, max: Int)? {
        if let found = match(hourPairPattern, text), let words = found[1] {
            if words.hasPrefix("한") { return (60, 120) }
            return words == "서너" ? (180, 240) : (120, 180)
        }
        if let found = match(hourRangePattern, text), let low = number(found[1]), let high = number(found[2]), low < high {
            return (clamp(low * 60), clamp(high * 60))
        }
        if let found = match(minuteRangePattern, text), let low = number(found[1]), let high = number(found[2]), low < high {
            return (clamp(low), clamp(high))
        }
        if let found = match(hourPattern, text), let hours = number(found[1]) {
            let extra = found[2] != nil ? 30 : (number(found[3]) ?? 0)
            return (nil, clamp(hours * 60 + extra))
        }
        if let found = match(minutePattern, text), let value = number(found[1]) { return (nil, clamp(value)) }
        return nil
    }

    static func budget(in text: String) -> Int? {
        if let found = match(manPattern, text) {
            let man = number(found[1]) ?? 1
            let rest = number(found[2]).map { $0 * 1000 } ?? number(found[3]) ?? 0
            return Int(man * 10000 + rest)
        }
        if let found = match(cheonPattern, text), let value = number(found[1]) { return Int(value * 1000) }
        if let found = match(wonPattern, text), let value = number(found[1]) { return Int(value) }
        return nil
    }

    /// "둘이서 2만 원"은 한 사람에 만 원이다. "인당", "각자"라고 하면 나누지 않는다. (서버의 rules.per_person과 같은 규칙)
    private static func perPerson(_ money: Int, in text: String) -> Int {
        guard !contains("인당|한\\s*사람\\s*(?:에|당)|각자|각각|1인", text),
              let found = match("(?<![가-힣])(둘|셋|넷|다섯)이(?:서|\\s)|(?<![가-힣\\d])(두|세|네|다섯|[2-9])\\s*(?:명|사람)", text),
              let said = found[1] ?? found[2] else { return money }
        let heads: [String: Int] = ["둘": 2, "셋": 3, "넷": 4, "두": 2, "세": 3, "네": 4, "다섯": 5]
        return money / (heads[said] ?? Int(said) ?? 1)
    }

    private static func clamp(_ minutes: Double) -> Int { min(240, max(10, Int(minutes))) }

    private static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        let words: [String: Double] = ["한": 1, "두": 2, "세": 3, "네": 4,
                                       "일": 1, "이": 2, "삼": 3, "사": 4, "오": 5, "육": 6, "칠": 7, "팔": 8, "구": 9]
        return words[text] ?? Double(text.replacingOccurrences(of: ",", with: ""))
    }

    private static func contains(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func match(_ pattern: String, _ text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let result = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<result.numberOfRanges).map { index in
            Range(result.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
