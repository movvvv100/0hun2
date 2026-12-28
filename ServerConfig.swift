import Foundation

/// 서버 주소. Info.plist의 LocalMateServerURL에서 읽는다.
enum ServerConfig {
    static var base: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "LocalMateServerURL") as? String else { return nil }
        return URL(string: text)
    }
}
