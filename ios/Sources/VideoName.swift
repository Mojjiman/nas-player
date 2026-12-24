import Foundation

/// A file name as people would write it. Only for showing: files, tags and the history keep the real name.
struct VideoName: Equatable {
    private(set) var title: String
    /// Channel and day of a recording.
    private(set) var detail: String?

    /// Recordings are named "[channel]_title_YYYYMMDD_HHMM.ts".
    init(_ fileName: String) {
        let name = Self.withoutExtension(fileName)
        title = name
        guard let parts = name.wholeMatch(of: #/\[([^\]]+)\][_ ]*(.*?)[_ ]*(\d{8})(?:_\d{4}(?:\d{2})?)?/#),
              let day = Self.day(parts.3) else { return }
        let channel = Self.trimmed(parts.1)
        let written = Self.trimmed(parts.2)
        title = written.isEmpty ? channel : written
        detail = written.isEmpty ? day : "\(channel) · \(day)"
    }

    private static func withoutExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex,
              AppConfig.videoExtensions.contains(name[name.index(after: dot)...].lowercased()) else { return name }
        return String(name[..<dot])
    }

    private static func trimmed(_ text: Substring) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "_").union(.whitespaces))
    }

    /// "20261009" as "2026. 10. 9."
    private static func day(_ digits: Substring) -> String? {
        guard let number = Int(digits) else { return nil }
        let month = number / 100 % 100, day = number % 100
        guard number / 10_000 >= 1900, (1...12).contains(month), (1...31).contains(day) else { return nil }
        return "\(number / 10_000). \(month). \(day)."
    }
}
