import AVFoundation
import AudioToolbox

/// The phone's flashlight, for shelter mode.
enum Torch {
    static func set(_ on: Bool) {
        guard let d = AVCaptureDevice.default(for: .video), d.hasTorch, (try? d.lockForConfiguration()) != nil else { return }
        d.torchMode = on ? .on : .off
        d.unlockForConfiguration()
    }
}

/// Loud beeps so people can find you: a system alert sound and a buzz every second while it's on.
@MainActor final class Beeper {
    static let shared = Beeper()
    private var timer: Timer?
    func set(_ on: Bool) {
        timer?.invalidate(); timer = nil
        guard on else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            AudioServicesPlayAlertSound(1005)
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }
}
