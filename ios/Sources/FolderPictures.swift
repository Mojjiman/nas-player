import Foundation

/// Which picture stands for a folder. Plain data, so it can be tested without a phone.
struct FolderPick: Codable, Equatable {
    /// nil when the folder holds no video.
    var videoPath: String?
    var title = ""
}

enum FolderChoice: Codable, Equatable {
    case video(path: String, title: String)
    /// A picture from the photo library, as a file name beside the list of choices.
    case photo(file: String)
}

/// Pictures the user chose, by the path of the folder.
struct FolderChoices: Codable, Equatable {
    var version = 1
    var byFolder: [String: FolderChoice] = [:]
}

enum NewestFirst {
    /// Digits of the first YYYYMMDD[_HHMM[SS]] in a name, filled up to seconds. VLC's folder listing
    /// has no dates, but recordings carry theirs in the name.
    static func date(in name: String) -> String? {
        let pattern = #"(?<!\d)(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?:_\d{4}(?:\d{2})?)?(?!\d)"#
        guard let found = name.range(of: pattern, options: .regularExpression) else { return nil }
        return name[found].replacingOccurrences(of: "_", with: "").padding(toLength: 14, withPad: "0", startingAt: 0)
    }

    /// Names with a date come first. Without one the last name counts as the newest, as with numbered parts.
    static func sorted<Item>(_ items: [Item], name: (Item) -> String) -> [Item] {
        items.map { (item: $0, name: name($0), date: date(in: name($0)) ?? "") }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.name.localizedStandardCompare($1.name) == .orderedDescending
            }
            .map(\.item)
    }
}
