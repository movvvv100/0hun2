import Foundation

struct ServerHealth: Decodable {
    let hasKey: Bool
    let hasAIKey: Bool

    enum CodingKeys: String, CodingKey {
        case hasKey = "has_key"
        case hasAIKey = "has_ai_key"
    }
}

/// 서버 주소. 설정 화면에서 바꾼 주소가 있으면 그것을, 없으면 Info.plist의 주소를 쓴다.
enum ServerConfig {
    static let storageKey = "serverURL"

    static var defaultAddress: String {
        Bundle.main.object(forInfoDictionaryKey: "LocalMateServerURL") as? String ?? ""
    }

    static var base: URL? {
        url(from: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? url(from: defaultAddress)
    }

    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty else { return nil }
        return parts.url
    }

    /// 무료 클라우드 서버는 쉬고 있으면 켜지는 데 1분쯤 걸린다. 그래서 오래 기다린다.
    static func health(at base: URL) async -> ServerHealth? {
        let request = URLRequest(url: base.appendingPathComponent("health"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 75)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(ServerHealth.self, from: data)
    }
}
