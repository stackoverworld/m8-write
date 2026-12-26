import AppKit

/// The menu bar icon. Its line waves for as long as a model works.
final class StatusIcon {
    private weak var button: NSStatusBarButton?
    private var timer: Timer?
    private var isWorking = false
    /// Position of the wave, in whole waves. The icon rests at whole numbers.
    private var position = 0.0
    private var last = Date.now
    private var glide: (from: Double, to: Double, start: Date)?

    private static let glideTime = 0.6
    private static let wavesPerSecond = 1.1

    init(button: NSStatusBarButton?) {
        self.button = button
        draw()
    }

    func setWorking(_ working: Bool) {
        guard working != isWorking else { return }
        isWorking = working
        glide = working ? nil : (position, position.rounded(.up) + 1, .now)
        run()
    }

    private func run() {
        guard !reducesMotion, timer == nil else { return }
        last = .now
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        // An open menu runs its own event loop, where ordinary timers stand still.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func step() {
        let now = Date.now
        if reducesMotion {
            rest()
        } else if isWorking {
            position += now.timeIntervalSince(last) * Self.wavesPerSecond
        } else if let glide {
            let t = min(1, now.timeIntervalSince(glide.start) / Self.glideTime)
            position = glide.from + (glide.to - glide.from) * (1 - pow(1 - t, 3))
            if t >= 1 { rest() }
        }
        last = now
        draw()
    }

    private func rest() {
        position = 0
        glide = nil
        timer?.invalidate()
        timer = nil
    }

    private func draw() {
        let phase = 0.5 + position.truncatingRemainder(dividingBy: 1)
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(cgPath: LogoMark(phase: phase).path(in: rect.insetBy(dx: 1.5, dy: 1.5)).cgPath).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "M8 Write"
        button?.image = image
    }
}
