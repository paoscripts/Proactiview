import Foundation

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum AccessibilityAnnouncer {
    @MainActor
    static func announce(_ message: String, queued: Bool = false) {
        #if os(iOS)
        guard UIAccessibility.isVoiceOverRunning else { return }
        if queued {
            let attributed = NSAttributedString(
                string: message,
                attributes: [.accessibilitySpeechQueueAnnouncement: true]
            )
            UIAccessibility.post(notification: .announcement, argument: attributed)
        } else {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        #elseif os(macOS)
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: queued
                    ? NSAccessibilityPriorityLevel.medium.rawValue
                    : NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
        #endif
    }
}
