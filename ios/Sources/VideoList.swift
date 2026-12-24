import Foundation

enum VideoOrder: String, CaseIterable, Identifiable {
    case name
    /// By the date in the name; VLC's folder listing has no other.
    case newest

    var id: Self { self }
    var title: String { self == .name ? "이름순" : "최신순" }
}

/// Which videos of a folder are shown, and in which order. Plain data, so it can be tested without a phone.
struct VideoListRules: Equatable {
    var order = VideoOrder.name
    var hidesWatched = false

    /// `items` come sorted by name. The one being watched stays, so that there is a place to go on from.
    func arranged<Item>(_ items: [Item], name: (Item) -> String, isWatched: (Item) -> Bool, isCurrent: (Item) -> Bool) -> [Item] {
        let shown = hidesWatched ? items.filter { isCurrent($0) || !isWatched($0) } : items
        return order == .newest ? NewestFirst.sorted(shown, name: name) : shown
    }
}
