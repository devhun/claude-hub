import AppKit
import SwiftUI

/// 화면 모드: 시스템 설정을 따르거나 라이트·다크로 고정한다. 터미널도 따르며, Claude 는 auto 테마일 때 배경을 보고 색을 바꾼다
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "시스템"
        case .light: return "라이트"
        case .dark: return "다크"
        }
    }

    static let key = "appearance"
    /// 시험 실행은 실제 앱과 설정을 같이 쓰므로 고른 값을 저장하지 않고 이 실행에서만 쓴다
    private static var testValue: AppAppearance?

    static var current: AppAppearance {
        get {
            if Paths.isTest, let v = testValue { return v }
            return UserDefaults.standard.string(forKey: key).flatMap(AppAppearance.init) ?? .system
        }
        set {
            if Paths.isTest { testValue = newValue } else { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
            apply()
        }
    }

    static func apply() {
        switch current {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

struct AppearanceSetting: View {
    @State private var mode = AppAppearance.current

    var body: some View {
        SettingRow("화면 모드", "시스템을 고르면 macOS 설정을 따라요. 터미널도 이 모드를 따르니, Claude Code 테마(/theme)를 auto 로 두면 Claude 화면 색도 함께 바뀌어요.") {
            Picker("화면 모드", selection: $mode) {
                ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .onChange(of: mode) { AppAppearance.current = $0 }
    }
}
