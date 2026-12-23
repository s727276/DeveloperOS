import Foundation
import CoreGraphics

/// Reads real boot signals from the engine for the hidden Mac: Apple's boot progress bar in the
/// kernel boot framebuffer, and whether macOS graphics have started.
///
/// The boot framebuffer holds only the progress bar on this virtual Mac (the app draws its own
/// Apple logo). When the bar is found, its filled part gives a real 0...1 fraction. When it is
/// not found yet, the caller uses boot stages and time as a fallback.
enum VibeBootProgress {
    struct Sample {
        /// macOS graphics (WindowServer or the login screen) has started drawing.
        let graphicsStarted: Bool
        /// Apple's own boot progress bar, 0...1, when it can be measured.
        let barFraction: Double?
    }

    /// Cheap check: has macOS started drawing through its GPU driver?
    static var graphicsStarted: Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        return henge_vm_snapshot(&pixel, 1, 1) == 0
    }

    /// One sample, at most about once a second from the caller. Returns nil when the kernel has
    /// not published its boot framebuffer yet.
    static func sample() -> Sample? {
        if graphicsStarted { return Sample(graphicsStarted: true, barFraction: nil) }
        var pixels: UnsafePointer<UInt8>?
        var width: Int32 = 0, height: Int32 = 0, stride: Int32 = 0
        guard henge_vm_boot_display(&pixels, &width, &height, &stride) == 0, let pixels else { return nil }
        defer { henge_vm_free_display(pixels) }
        let fraction = measureBar(pixels: pixels, width: Int(width), height: Int(height), stride: Int(stride))
        return Sample(graphicsStarted: false, barFraction: fraction)
    }

    /// Finds the long, centred horizontal progress bar in the boot framebuffer and measures how
    /// much of it is filled. BGRA pixels. Returns nil when the frame does not look like the boot
    /// screen or the bar has no visible fill yet.
    static func measureBar(pixels: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int) -> Double? {
        // A frame with a bad size or stride is ignored, never read past its end.
        guard width >= 320, height >= 200, width <= 8192, height <= 8192, stride >= width * 4 else { return nil }

        // The boot screen is nearly all black. A busy frame is a desktop or login screen.
        let step = max(1, (width * height) / 4096)
        var lit = 0, total = 0
        var index = 0
        while index < width * height {
            let x = index % width, y = index / width
            let p = pixels + y * stride + x * 4
            let l = (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
            if l > 40 { lit += 1 }
            total += 1
            index += step
        }
        if total > 0, Double(lit) / Double(total) > 0.25 { return nil }

        // The bar sits below the middle. Find the widest lit run on any row there.
        let top = height * 35 / 100
        let bottom = height * 92 / 100
        var bestRun = 0, bestStart = 0, bestEnd = 0, bestRow = 0
        var y = top
        while y < bottom {
            let row = pixels + y * stride
            var runStart = -1
            var lastLit = -1000
            for x in 0..<width {
                let p = row + x * 4
                let l = (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
                if l > 14 {
                    if runStart < 0 { runStart = x }
                    lastLit = x
                    let run = x - runStart + 1
                    if run > bestRun {
                        bestRun = run
                        bestStart = runStart
                        bestEnd = x
                        bestRow = y
                    }
                } else if x - lastLit > 3 {
                    // Small gaps (rounded caps, pixel noise) do not end the bar.
                    runStart = -1
                }
            }
            y += 2
        }

        guard bestRun >= width * 14 / 100, bestRun <= width * 80 / 100 else { return nil }
        guard abs((bestStart + bestEnd) / 2 - width / 2) <= width * 10 / 100 else { return nil }

        // The filled part is brighter than the empty track.
        let row = pixels + bestRow * stride
        var minL = 255, maxL = 0
        for x in bestStart...bestEnd {
            let p = row + x * 4
            let l = (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
            if l < minL { minL = l }
            if l > maxL { maxL = l }
        }
        guard maxL - minL >= 30 else { return nil }
        let threshold = (minL + maxL) / 2
        var filled = 0
        for x in bestStart...bestEnd {
            let p = row + x * 4
            let l = (Int(p[0]) + Int(p[1]) + Int(p[2])) / 3
            if l >= threshold { filled += 1 }
        }
        return min(max(Double(filled) / Double(bestRun), 0), 1)
    }
}
