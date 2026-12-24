import UIKit
enum AppCatalog {
    static let all: [AppInfo] = []
    static func info(_ id: String) -> AppInfo? { all.first { $0.id == id } }
    static func app(for u: URL) -> String { "editor" }
}
