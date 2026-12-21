import Foundation

/// Real Mac sound for the web remote page (1.3.0). The engine already sends every sound the
/// hidden Mac makes, including Mac VoiceOver speech, through virtio-snd to the iPhone's audio
/// output (host/audio_mac.c). This tap listens to that same PCM without changing it, and converts
/// it to 24 kHz mono signed 16-bit little-endian PCM for the page. Nothing is faked: when the Mac
/// is silent or not running there is no sound.
private let audioTapNoop: @convention(c) (UnsafeRawPointer?, UInt32, UInt32, UInt32, UInt32) -> Void = { _, _, _, _, _ in }

final class VibeAudioTap {
    static let outputRate = 24000

    private var phase = 0.0
    private var previous = 0.0
    private var lastSourceRate: UInt32 = 0
    private var lastChannels: UInt32 = 0
    private var lastFormat: UInt32 = 0

    /// Turns the tap on or off in the audio output. Call on start and stop of a page stream.
    static func enable(_ on: Bool) {
        hv_audio_set_tap(on ? audioTapNoop : nil)
    }

    /// True when the Mac's sound output has started and the tap can deliver PCM.
    var isRunning: Bool {
        var channels: UInt32 = 0, format: UInt32 = 0, rate: UInt32 = 0
        return hv_audio_tap_format(&channels, &format, &rate) != 0 && rate > 0 && channels > 0
    }

    /// Takes the new PCM and returns 24 kHz mono 16-bit little-endian PCM, or nil when there is nothing.
    func nextChunk() -> Data? {
        var channels: UInt32 = 0, format: UInt32 = 0, rate: UInt32 = 0
        guard hv_audio_tap_format(&channels, &format, &rate) != 0, rate > 0, channels > 0 else { return nil }
        if rate != lastSourceRate || channels != lastChannels || format != lastFormat {
            lastSourceRate = rate
            lastChannels = channels
            lastFormat = format
            phase = 0
            previous = 0
        }
        let ch = Int(channels)
        let isFloat = format == UInt32(HV_VSND_FMT_FLOAT)
        let bps = format == UInt32(HV_VSND_FMT_S16) ? 2 : 4
        let frameBytes = bps * ch
        var raw = [UInt8](repeating: 0, count: 16384)
        let got = Int(raw.withUnsafeMutableBytes { hv_audio_tap_read($0.baseAddress, UInt32($0.count)) })
        let frames = got / frameBytes
        guard frames > 0 else { return nil }

        var mono = [Double](repeating: 0, count: frames)
        raw.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) in
            for f in 0..<frames {
                var sum = 0.0
                for c in 0..<ch {
                    let off = f * frameBytes + c * bps
                    let v: Double
                    if isFloat {
                        v = Double(ptr.loadUnaligned(fromByteOffset: off, as: Float32.self))
                    } else if bps == 2 {
                        v = Double(ptr.loadUnaligned(fromByteOffset: off, as: Int16.self)) / 32768.0
                    } else {
                        v = Double(ptr.loadUnaligned(fromByteOffset: off, as: Int32.self)) / 2147483648.0
                    }
                    sum += v
                }
                mono[f] = max(-1.0, min(1.0, sum / Double(ch)))
            }
        }

        // Linear resample from the Mac's rate to 24 kHz, so the page can play it as it arrives.
        let step = Double(rate) / Double(Self.outputRate)
        var out: [Int16] = []
        out.reserveCapacity(Int(Double(frames) / step) + 2)
        var pos = phase
        while pos < Double(frames) {
            let i = Int(pos)
            let frac = pos - Double(i)
            let a = i > 0 ? mono[i - 1] : previous
            let b = mono[min(i, frames - 1)]
            let v = a + (b - a) * frac
            out.append(Int16(max(-32767.0, min(32767.0, v * 32767.0))))
            pos += step
        }
        phase = pos - Double(frames)
        previous = mono[frames - 1]
        guard !out.isEmpty else { return nil }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
