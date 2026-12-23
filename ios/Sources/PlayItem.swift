import Foundation

struct PlayItem: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
    let options: [String: Any]
}
