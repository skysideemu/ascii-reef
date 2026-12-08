import AVFoundation
import QuartzCore

/// A video file played over and over without sound, read as one colour per cell of the grid.
final class VideoSource {
    private let player: AVPlayer
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    private var frame: CVPixelBuffer?
    private var looping: NSObjectProtocol?

    init?(path: String) {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        let item = AVPlayerItem(url: url)
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .none
        // a desktop picture plays on through sleep and wake, and the screen should still go to sleep
        player.preventsDisplaySleepDuringVideoPlayback = false
        looping = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak player] _ in player?.seek(to: .zero) }
        player.play()
    }

    deinit {
        if let looping = looping { NotificationCenter.default.removeObserver(looping) }
        player.pause()
    }

    /// The frame on screen now, `cols` by `rows` colours, cut to fill a grid of cells `cellAspect` times
    /// as tall as wide. Nil until the first frame is there.
    func colors(cols: Int, rows: Int, cellAspect: Float) -> [V3]? {
        let t = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: t), let pb = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
            frame = pb
        }
        guard let pb = frame, cols > 0, rows > 0 else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        guard w > 0, h > 0 else { return nil }

        // the middle of the video, as wide or as tall as the screen's shape allows
        let screen = Float(cols) / (Float(rows) * cellAspect)
        var sw = Float(w), sh = Float(h)
        if sw / sh > screen { sw = sh * screen } else { sh = sw / screen }
        let ox = (Float(w) - sw) / 2, oy = (Float(h) - sh) / 2
        let cw = sw / Float(cols), chh = sh / Float(rows)

        var out = [V3](repeating: .zero, count: cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                // four points spread over the cell, so a thin line in the video is not missed as often
                var sum = V3.zero
                for (fx, fy) in [(Float(0.25), Float(0.25)), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                    let x = min(Int(ox + (Float(c) + fx) * cw), w - 1)
                    let y = min(Int(oy + (Float(r) + fy) * chh), h - 1)
                    let p = base + y * row + x * 4
                    sum += V3(Float(p[2]), Float(p[1]), Float(p[0]))
                }
                out[r * cols + c] = sum * (1 / (4 * 255))
            }
        }
        return out
    }
}
