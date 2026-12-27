import SwiftUI
import UIKit

/// The user's light/dark choice (设置 → 外观). Applied to every window so sheets and UIKit views follow it too.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    private var style: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    static var current: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// Pushes this choice onto every connected window.
    @MainActor
    func apply() {
        #if DEBUG
        // Screenshot runs pin the appearance with `-naiwaDemoAppearance`; don't fight it.
        if UserDefaults.standard.string(forKey: "naiwaDemoAppearance") != nil { return }
        #endif
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.windows.forEach { $0.overrideUserInterfaceStyle = style }
        }
    }
}
