import AVFoundation
import Combine
import Foundation
import UIKit

/// Keeps the app alive while the iPhone is locked. Info.plist already declares the `audio` background
/// mode. While the keep-awake switch is on and the Mac is running, a silent audio loop plays, so iOS
/// keeps the hidden Mac running and the web remote reachable. When the Mac is off or the switch is
/// off, the silent playback stops.
final class VibeKeepAwake: ObservableObject {
    static let shared = VibeKeepAwake()

    @Published private(set) var playing = false

    private var player: AVAudioPlayer?
    private var macRunning = false

    private init() {}

    var isEnabled: Bool { VibeSettings.keepAwake }

    /// Call when the Mac starts or stops. The loop only plays while the Mac is running.
    func setMacRunning(_ running: Bool) {
        guard running != macRunning else { return }
        macRunning = running
        update()
    }

    /// Call when the Settings switch changes.
    func refresh() {
        update()
    }

    func setEnabled(_ on: Bool) {
        VibeSettings.keepAwake = on
        update()
    }

    private func update() {
        let shouldPlay = VibeSettings.keepAwake && macRunning
        if shouldPlay {
            if !playing { start() }
        } else if playing {
            stop()
        }
    }

    private func start() {
        guard let data = Self.silentWAV() else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            let audio = try AVAudioPlayer(data: data)
            audio.numberOfLoops = -1
            audio.volume = 0
            audio.prepareToPlay()
            guard audio.play() else { return }
            player = audio
            playing = true
        } catch {
            playing = false
        }
    }

    private func stop() {
        player?.stop()
        player = nil
        playing = false
    }

    /// One second of silent 16-bit mono PCM in a WAV container. No file is written to disk.
    private static func silentWAV() -> Data? {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let sampleCount = Int(sampleRate)
        let dataSize = UInt32(sampleCount * Int(channels) * Int(bits / 8))
        var data = Data()
        func append(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append("RIFF")
        append32(36 + dataSize)
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1) // PCM
        append16(channels)
        append32(sampleRate)
        append32(sampleRate * UInt32(channels) * UInt32(bits / 8))
        append16(channels * (bits / 8))
        append16(bits)
        append("data")
        append32(dataSize)
        data.append(Data(count: Int(dataSize))) // all zero samples: silence
        return data
    }
}
