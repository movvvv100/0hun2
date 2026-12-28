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
    var budgetKRW: Int?     // nil = 제한 없음
    var quiet = false
    var kind = VisitKind.any
    var excludesCafe = false

    var timeText: String {
        if let minMinutes, minMinutes < maxMinutes {
            if minMinutes % 60 == 0 && maxMinutes % 60 == 0 { return "\(minMinutes / 60)~\(maxMinutes / 60)시간" }
            return "\(minMinutes)~\(maxMinutes)분"
        }
        return Self.durationText(maxMinutes)
    }

    var summary: String {
        var parts = [timeText, kind == .any ? "어떤 곳이든" : kind.title]
        if quiet { parts.append("조용한 곳") }
        if excludesCafe { parts.append("카페 제외") }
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
    static let walkPattern = #"(?:걸어서|도보)\s*(?:로\s*)?\d+\s*분|\d+\s*분\s*(?:거리|정도\s*거리)"#
    static let hourPairPattern = #"(한\s*두|두\s*세|두세|서너)\s*시간"#
    static let hourRangePattern = #"(\d+|한|두|세)\s*(?:시간)?\s*(?:~|-|–|∼|에서)\s*(\d+|두|세|네)\s*시간"#
    static let minuteRangePattern = #"(\d+)\s*분?\s*(?:~|-|–|∼|에서)\s*(\d+)\s*분"#
    static let hourPattern = #"(\d+(?:\.\d+)?|한|두|세|네)\s*시간(?:\s*(반)|\s*(\d+)\s*분)?"#
    static let minutePattern = #"(\d+)\s*분"#
    static let manPattern = #"(\d+(?:\.\d+)?)?\s*만\s*(?:(\d+)\s*천|(\d{4}))?\s*원"#
    static let cheonPattern = #"(\d+)\s*천\s*원"#
    static let wonPattern = #"(\d{1,3}(?:,\d{3})+|\d{4,6})\s*원"#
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
        if let budget = budget(in: text) {
            intent.budgetKRW = budget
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
        if let kind = kind(in: text) {
            intent.kind = kind
            understood = true
        }
        return understood
    }

    static func kind(in text: String) -> VisitKind? {
        if contains(workPattern, text) { return .work }
        if contains(mealPattern, text) { return .meal }
        if contains(seePattern, text) { return .see }
        if contains(coffeePattern, text) && !contains(noCafePattern, text) { return .coffee }
        return nil
    }

    static func minutes(in original: String) -> (min: Int?, max: Int)? {
        let text = original.replacingOccurrences(of: walkPattern, with: " ", options: .regularExpression)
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

    private static func clamp(_ minutes: Double) -> Int { min(240, max(10, Int(minutes))) }

    private static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        let words: [String: Double] = ["한": 1, "두": 2, "세": 3, "네": 4]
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
