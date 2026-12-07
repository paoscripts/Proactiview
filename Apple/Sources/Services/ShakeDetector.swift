import Foundation

#if os(iOS)
import CoreMotion

@MainActor
final class ShakeDetector {
    private let motionManager = CMMotionManager()
    private var lastTrigger = Date.distantPast

    func start(sensitivity: Int, action: @escaping @MainActor () -> Void) {
        stop()
        guard motionManager.isAccelerometerAvailable else { return }
        let threshold: Double
        switch sensitivity {
        case 0: threshold = 2.8
        case 2: threshold = 1.8
        default: threshold = 2.3
        }
        motionManager.accelerometerUpdateInterval = 0.08
        motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let acceleration = data?.acceleration else { return }
            let magnitude = sqrt(
                acceleration.x * acceleration.x +
                acceleration.y * acceleration.y +
                acceleration.z * acceleration.z
            )
            guard magnitude >= threshold, Date().timeIntervalSince(lastTrigger) >= 1 else { return }
            lastTrigger = Date()
            action()
        }
    }

    func stop() {
        motionManager.stopAccelerometerUpdates()
    }
}
#endif
