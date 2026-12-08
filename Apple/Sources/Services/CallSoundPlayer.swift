import AudioToolbox
import Foundation

@MainActor
final class CallSoundPlayer {
    enum Cue: String {
        case connect, disconnect, enable, disable, shakeoff, shakeon, photo
    }

    private var queue: [Cue] = []
    private var playing = false
    private var soundIDs: [Cue: SystemSoundID] = [:]

    deinit {
        for id in soundIDs.values { AudioServicesDisposeSystemSoundID(id) }
    }

    func play(_ cue: Cue) {
        queue.append(cue)
        playNextIfNeeded()
    }

    func cancelPendingConnectionCue() {
        queue.removeAll { $0 == .connect || $0 == .shakeoff || $0 == .shakeon }
    }

    private func playNextIfNeeded() {
        guard !playing, !queue.isEmpty else { return }
        let cue = queue.removeFirst()
        guard let id = soundID(for: cue) else {
            playNextIfNeeded()
            return
        }
        playing = true
        AudioServicesPlaySystemSoundWithCompletion(id) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.playing = false
                self.playNextIfNeeded()
            }
        }
    }

    private func soundID(for cue: Cue) -> SystemSoundID? {
        if let existing = soundIDs[cue] { return existing }
        let url = Bundle.main.url(forResource: cue.rawValue, withExtension: "caf", subdirectory: "Sounds")
            ?? Bundle.main.url(forResource: cue.rawValue, withExtension: "caf")
        guard let url else { return nil }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else { return nil }
        soundIDs[cue] = id
        return id
    }
}
