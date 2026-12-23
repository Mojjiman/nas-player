import Foundation

final class ServerSettings: ObservableObject {
    private enum Key {
        static let smbAddress = "smbAddress"
        static let smbUser = "smbUser"
        static let stashAddress = "stashAddress"
    }

    @Published var smbAddress: String
    @Published var smbUser: String
    @Published var smbPassword: String
    @Published var stashAddress: String
    @Published var stashAPIKey: String
    @Published var error: String?

    init() {
        let defaults = UserDefaults.standard
        smbAddress = defaults.string(forKey: Key.smbAddress) ?? ""
        smbUser = defaults.string(forKey: Key.smbUser) ?? ""
        stashAddress = defaults.string(forKey: Key.stashAddress) ?? ""
        smbPassword = ""
        stashAPIKey = ""
        do {
            smbPassword = try KeychainStore.load(.smbPassword)
            stashAPIKey = try KeychainStore.load(.stashAPIKey)
        } catch {
            self.error = error.localizedDescription
            AppLog.shared.add("설정 읽기 실패: \(error.localizedDescription)")
        }
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(smbAddress, forKey: Key.smbAddress)
        defaults.set(smbUser, forKey: Key.smbUser)
        defaults.set(stashAddress, forKey: Key.stashAddress)
        do {
            try KeychainStore.save(smbPassword, for: .smbPassword)
            try KeychainStore.save(stashAPIKey, for: .stashAPIKey)
            error = nil
        } catch {
            self.error = error.localizedDescription
            AppLog.shared.add("설정 저장 실패: \(error.localizedDescription)")
        }
    }

    /// Pasted addresses can carry invisible direction marks (U+202A...U+202C), which make
    /// the server look for a folder that does not exist.
    private static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Accepts "host/share/folder", "smb://host/share" and "\\host\share".
    var smbRoot: URL? {
        var text = Self.clean(smbAddress).replacingOccurrences(of: "\\", with: "/")
        if text.lowercased().hasPrefix("smb://") { text = String(text.dropFirst(6)) }
        let parts = text.split(separator: "/").map(String.init)
        guard let host = parts.first else { return nil }
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        components.path = "/" + parts.dropFirst().joined(separator: "/")
        return components.url
    }

    var stashRoot: URL? {
        let text = Self.clean(stashAddress)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    var stashClient: StashClient? {
        stashRoot.map { StashClient(root: $0, apiKey: stashAPIKey) }
    }

    /// Rebuilds a playable item from a stored tag or the history; nil when that server is not set up.
    func playItem(source: VideoSource, title: String, lengthMs: Int32, start: PlayStart = .resume) -> PlayItem? {
        let url: URL?
        var pictureURL: URL?
        var options: [String: Any] = [:]
        switch source {
        case .smb(let path):
            var components = smbRoot.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            components?.path = path
            url = components?.url
            options = smbOptions
        case .stash(let id):
            url = stashClient?.streamURL(sceneID: id)
            pictureURL = stashClient?.screenshotURL(sceneID: id)
        }
        return url.map {
            PlayItem(
                title: title, url: $0, options: options, source: source, pictureURL: pictureURL,
                start: start, knownLengthMs: lengthMs)
        }
    }

    /// Passed as VLC options so the password never becomes part of a URL.
    var smbOptions: [String: Any] {
        var options: [String: Any] = [:]
        if !smbUser.isEmpty { options["smb-user"] = smbUser }
        if !smbPassword.isEmpty { options["smb-pwd"] = smbPassword }
        return options
    }
}
