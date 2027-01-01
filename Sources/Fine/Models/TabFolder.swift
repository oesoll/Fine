import Foundation

struct TabFolder: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var isCollapsed = false
}

enum TabColor: String, CaseIterable {
    case red, orange, yellow, green, blue, purple, pink
}
