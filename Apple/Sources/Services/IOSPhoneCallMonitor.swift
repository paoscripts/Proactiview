#if os(iOS)
import CallKit
import Foundation

final class IOSPhoneCallMonitor: NSObject, CXCallObserverDelegate, @unchecked Sendable {
    private let observer = CXCallObserver()
    private let onChange: @MainActor @Sendable (Bool) async -> Void
    private var wasActive = false

    init(onChange: @escaping @MainActor @Sendable (Bool) async -> Void) {
        self.onChange = onChange
        super.init()
        observer.setDelegate(self, queue: .main)
    }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let isActive = callObserver.calls.contains { !$0.hasEnded }
        guard isActive != wasActive else { return }
        wasActive = isActive
        Task { @MainActor in await onChange(isActive) }
    }

    func stop() {
        observer.setDelegate(nil, queue: nil)
    }
}
#endif
