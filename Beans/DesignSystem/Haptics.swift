import SwiftUI
import UIKit

// MARK: - 工具

func beansSongCountText(_ count: Int) -> String {
    "\(count) 首"
}

func beansTimeString(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "0:00" }
    let total = max(0, Int(seconds.rounded(.down)))
    return String(format: "%d:%02d", total / 60, total % 60)
}

// MARK: - 触感反馈（复用生成器实例，避免每次点击创建新对象造成额外开销/发热）

enum BeansHaptics {
    static let enabledKey = AppSettings.Key.hapticsEnabled

    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let notification = UINotificationFeedbackGenerator()
    private static let selection = UISelectionFeedbackGenerator()

    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    static func prepare() {
        guard isEnabled else { return }
        onMain {
            lightImpact.prepare()
            mediumImpact.prepare()
            selection.prepare()
        }
    }

    static func tap() {
        guard isEnabled else { return }
        onMain { lightImpact.impactOccurred() }
    }

    static func medium() {
        guard isEnabled else { return }
        onMain { mediumImpact.impactOccurred() }
    }

    static func success() {
        guard isEnabled else { return }
        onMain { notification.notificationOccurred(.success) }
    }

    static func select() {
        guard isEnabled else { return }
        onMain { selection.selectionChanged() }
    }
}
