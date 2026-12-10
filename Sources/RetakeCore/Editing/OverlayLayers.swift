import AppKit
import AVFoundation
import QuartzCore

/// What's drawn over a video's picture, as Core Animation layers timed on the video's clock, which
/// `ClipsCompositor` draws over each clip's picture. Blurs aren't layers: the export draws them on
/// each frame.
public struct OverlayLayers: @unchecked Sendable {
    /// The whole canvas, holding what's drawn over the picture, and nothing under it.
    public let parent: CALayer
    /// Each of `parent`'s layers, with the clip it's drawn for and the clip whose end it lasts to,
    /// as `Overlays` says, for the compositor to leave out of one side of a cross-fade.
    public let parts: [Part]

    public struct Part {
        public let layer: CALayer
        public let clip: Int
        public let endsWithClip: Int?
    }

    /// The layers for `overlays` on a canvas of `spec`'s size, `stills` being each still's frame,
    /// in the order of `overlays.stills`.
    public init(_ overlays: Overlays, spec: PreviewSpec, stills: [CGImage] = []) {
        let canvas = spec.size
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: canvas)
        // Top-down, as the canvas's positions are.
        parent.isGeometryFlipped = true

        var parts: [Part] = []
        func add(_ layers: [CALayer], clip: Int, endsWithClip: Int? = nil) {
            for layer in layers {
                parent.addSublayer(layer)
                parts.append(Part(layer: layer, clip: clip, endsWithClip: endsWithClip))
            }
        }
        for background in overlays.stillsBackgrounds {
            add([Self.stillsBackground(background, canvas: canvas)], clip: background.clip, endsWithClip: background.endsWithClip)
        }
        for (still, image) in zip(overlays.stills, stills) {
            add([Self.still(still, image: image.cropping(to: still.crop.integral) ?? image, canvas: canvas)], clip: still.clip, endsWithClip: still.endsWithClip)
        }
        for touch in overlays.touches { add(Self.touch(touch), clip: touch.clip) }
        for spotlight in overlays.spotlights {
            add(Self.spotlight(spotlight, canvas: canvas), clip: spotlight.clip, endsWithClip: spotlight.endsWithClip)
        }
        for card in overlays.cards { add([Self.card(card, canvas: canvas)], clip: card.clip, endsWithClip: card.endsWithClip) }
        for caption in overlays.captions { add([Self.caption(caption, canvas: canvas)], clip: caption.clip, endsWithClip: caption.endsWithClip) }
        self.parent = parent
        self.parts = parts
        // Commits the layers on this thread, where they were made, for drawing them on another.
        CATransaction.flush()
    }

    // MARK: Touches

    /// A dot where the touch landed, pressed and let go, or for a drag, moving with it.
    static let touchDiameter = 92.0
    /// A drag's circle while it moves, as a share of a tap's: a fingertip pressed and sliding.
    static let draggingScale = 0.75
    /// How long each of a drag's tail circles takes to shrink away.
    static let tailLife = 0.25
    static let tailRate = 30.0

    /// A tap pops in and fades out as it's lifted. A drag goes down and comes up where and when the
    /// finger did, shrinking while it moves and leaving a short tail of circles that shrink away
    /// where it passed.
    static func touch(_ touch: Overlays.Touch) -> [CALayer] {
        let dot = circle(touch.color, at: touch.from)
        guard let to = touch.to else {
            dot.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: [0, 0.08, 0.12, 0.42], at: touch.start), forKey: "opacity")
            dot.add(animation("transform.scale", values: [0.6, 1, 1, 1.25], keyTimes: [0, 0.12, 0.12, 0.42], at: touch.start), forKey: "scale")
            return [dot]
        }
        let moving = max(touch.duration, 0.001)
        let lifted = moving + 0.3
        dot.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: [0, min(0.06, moving), moving, lifted], at: touch.start), forKey: "opacity")
        dot.add(animation(
            "transform.scale", values: [1, draggingScale, draggingScale, 1.25],
            keyTimes: [0, min(0.08, moving), moving, lifted], at: touch.start,
        ), forKey: "scale")
        dot.add(animation(
            "position", values: [NSValue(point: touch.from), NSValue(point: to), NSValue(point: to)],
            keyTimes: [0, moving, lifted], at: touch.start,
        ), forKey: "position")

        let count = Int(moving * tailRate)
        let tail = (1 ..< max(count, 1)).map { index -> CALayer in
            let share = Double(index) / Double(count)
            let point = CGPoint(x: touch.from.x + (to.x - touch.from.x) * share, y: touch.from.y + (to.y - touch.from.y) * share)
            let ghost = circle(touch.color, at: point, shadow: false)
            let at = touch.start + moving * share
            ghost.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: [0, 0.001, tailLife * 0.8, tailLife], at: at), forKey: "opacity")
            ghost.add(animation("transform.scale", values: [draggingScale, 0.1], keyTimes: [0, tailLife], at: at), forKey: "scale")
            return ghost
        }
        return tail + [dot]
    }

    static func circle(_ color: Color, at point: CGPoint, shadow: Bool = true) -> CALayer {
        let circle = CALayer()
        circle.bounds = CGRect(x: 0, y: 0, width: touchDiameter, height: touchDiameter)
        circle.position = point
        circle.cornerRadius = touchDiameter / 2
        circle.backgroundColor = cgColor(color, alpha: 0.45 * color.alpha)
        circle.borderColor = cgColor(color, alpha: 0.9 * color.alpha)
        circle.borderWidth = 5
        if shadow {
            circle.shadowOpacity = 0.25
            circle.shadowRadius = 8
            circle.shadowOffset = .zero
        }
        circle.opacity = 0
        return circle
    }

    // MARK: Spotlights

    /// The rest of the canvas dimmed, and a ring pulsing around what's spotlit.
    static func spotlight(_ spotlight: Overlays.Spotlight, canvas: CGSize) -> [CALayer] {
        let frame = spotlight.rect
        let cornerRadius = min(frame.height / 2, 40)
        let dim = CAShapeLayer()
        let dimPath = CGMutablePath()
        dimPath.addRect(CGRect(origin: .zero, size: canvas))
        dimPath.addPath(CGPath(roundedRect: frame, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
        dim.path = dimPath
        dim.fillRule = .evenOdd
        dim.fillColor = NSColor.black.withAlphaComponent(0.45).cgColor
        dim.opacity = 0

        let color = cgColor(spotlight.color)
        let ring = CAShapeLayer()
        ring.frame = frame
        ring.path = CGPath(roundedRect: CGRect(origin: .zero, size: frame.size), cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color
        ring.lineWidth = 8
        ring.shadowColor = color
        ring.shadowOpacity = 0.8
        ring.shadowRadius = 16
        ring.shadowOffset = .zero
        ring.opacity = 0

        let fade = animation("opacity", values: [0, 1, 1, 0], keyTimes: spotlightOpacity(spotlight), at: spotlight.start)
        dim.add(fade, forKey: "opacity")
        ring.add(fade, forKey: "opacity")
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 1
        pulse.toValue = 1.08
        pulse.duration = 0.45
        pulse.autoreverses = true
        pulse.repeatCount = .greatestFiniteMagnitude
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pulse.beginTime = AVCoreAnimationBeginTimeAtZero + spotlight.start
        pulse.isRemovedOnCompletion = false
        ring.add(pulse, forKey: "pulse")
        return [dim, ring]
    }

    /// When a spotlight has come up, starts to fade out and has gone, in seconds from its start.
    static func spotlightOpacity(_ spotlight: Overlays.Spotlight) -> [Double] {
        let length = spotlight.end - spotlight.start
        let rise = min(0.2, length / 3)
        return [0, rise, spotlight.fadeOut.map { length - $0 } ?? max(length - 0.2, length * 2 / 3), length]
    }

    // MARK: Stills

    /// How long a clip's stillsBackground takes to fade in.
    static let stillsBackgroundFade = 0.25

    /// The canvas filled with a color, fading in, under the stills and what's drawn over them.
    static func stillsBackground(_ background: Overlays.StillsBackground, canvas: CGSize) -> CALayer {
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: canvas)
        layer.backgroundColor = cgColor(background.color, alpha: background.color.alpha)
        layer.opacity = 0
        layer.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: stillsBackgroundOpacity(background), at: background.start), forKey: "opacity")
        return layer
    }

    /// When a stills background has faded in, and when it has gone, at its end, in seconds from its
    /// start.
    static func stillsBackgroundOpacity(_ background: Overlays.StillsBackground) -> [Double] {
        let length = background.end - background.start
        return [0, min(stillsBackgroundFade, length), length, length]
    }

    // MARK: Cards

    /// The canvas filled with a color, fading in and out, over everything but the captions.
    static func card(_ card: Overlays.Card, canvas: CGSize) -> CALayer {
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: canvas)
        layer.backgroundColor = cgColor(card.color, alpha: card.color.alpha)
        layer.opacity = 0
        let length = card.end - card.start
        layer.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: [0, card.fadeIn, length - card.fadeOut, length], at: card.start), forKey: "opacity")
        return layer
    }

    /// The least space around and between stills, in canvas pixels.
    static let stillsSpacing = 48.0

    /// Where each of `count` stills of `aspect` (height over width) goes on `canvas`: as big as
    /// they fit with at least `stillsSpacing` around and between them, and what's left over shared
    /// equally above, between and below them, and likewise across. A short last row is centered.
    static func stillsGrid(count: Int, aspect: Double, canvas: CGSize) -> [CGRect] {
        let columns = count > 4 ? 3 : min(count, 2)
        let rows = (count + columns - 1) / columns
        let width = min(
            (canvas.width - stillsSpacing * Double(columns + 1)) / Double(columns),
            (canvas.height - stillsSpacing * Double(rows + 1)) / Double(rows) / aspect,
        )
        let height = width * aspect
        let across = (canvas.width - width * Double(columns)) / Double(columns + 1)
        let down = (canvas.height - height * Double(rows)) / Double(rows + 1)
        return (0 ..< count).map { index in
            let row = index / columns, column = index % columns
            let inRow = row == rows - 1 ? count - row * columns : columns
            let left = (canvas.width - width * Double(inRow) - across * Double(inRow - 1)) / 2
            return CGRect(x: left + Double(column) * (width + across), y: down + Double(row) * (height + down), width: width, height: height)
        }
    }

    /// One of a grid of rounded frames, popping in on a spring.
    static func still(_ still: Overlays.Still, image: CGImage, canvas: CGSize) -> CALayer {
        let frame = stillsGrid(count: still.count, aspect: Double(image.height) / Double(image.width), canvas: canvas)[still.index]

        let screen = CALayer()
        screen.bounds = CGRect(origin: .zero, size: frame.size)
        screen.position = CGPoint(x: frame.midX, y: frame.midY)
        screen.contents = image
        screen.contentsGravity = .resizeAspectFill
        screen.cornerRadius = 30
        screen.masksToBounds = true
        screen.borderColor = NSColor.white.cgColor
        screen.borderWidth = 6

        // The shadow is drawn by a holder, since the frame masks to its rounded corners.
        let holder = CALayer()
        holder.frame = CGRect(origin: .zero, size: canvas)
        holder.shadowOpacity = 0.3
        holder.shadowRadius = 18
        holder.shadowOffset = CGSize(width: 0, height: 8)
        holder.addSublayer(screen)

        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0
        pop.toValue = 1
        pop.mass = 1
        pop.stiffness = 220
        pop.damping = 14
        pop.duration = pop.settlingDuration
        pop.beginTime = AVCoreAnimationBeginTimeAtZero + still.start
        pop.fillMode = .both
        pop.isRemovedOnCompletion = false
        screen.add(pop, forKey: "pop")
        screen.opacity = 0
        let length = still.end - still.start
        guard still.popsOut else {
            screen.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: stillOpacity(still), at: still.start), forKey: "opacity")
            return holder
        }
        // Shrinks away, as it popped in, and stays gone.
        screen.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: [0, 0.05, length - 0.02, length], at: still.start), forKey: "opacity")
        let out = CABasicAnimation(keyPath: "transform.scale")
        out.fromValue = 1
        out.toValue = 0
        out.duration = stillPopOut
        out.beginTime = AVCoreAnimationBeginTimeAtZero + still.end - stillPopOut
        out.timingFunction = CAMediaTimingFunction(name: .easeIn)
        out.fillMode = .forwards
        out.isRemovedOnCompletion = false
        screen.add(out, forKey: "popOut")
        return holder
    }

    /// Seconds a still takes to pop out.
    static let stillPopOut = 0.25
    /// Seconds a still that doesn't pop out takes to fade out, when no cross-fade says.
    static let stillFadeOut = 0.15

    /// When a still that stays to its clip's end has come up, starts to fade out and has gone, in
    /// seconds from its start.
    static func stillOpacity(_ still: Overlays.Still) -> [Double] {
        let length = still.end - still.start
        return [0, 0.05, max(0.05, length - (still.fadeOut ?? stillFadeOut)), length]
    }

    // MARK: Captions

    /// The size of a caption's text, unless it's too wide for the canvas.
    static let captionSize = 54.0
    /// The least space each side of a caption.
    static let captionMargin = 48.0

    /// The caption's text on a pill of its color, across the canvas's center at its `y`, with its
    /// symbol before the text, turning as its animation says.
    static func caption(_ caption: Overlays.Caption, canvas: CGSize) -> CALayer {
        // A caption too wide for the canvas, with `captionMargin` each side, is set smaller.
        let padding = CGSize(width: 40, height: 22)
        func laidOut(_ size: Double) -> (font: NSFont, text: NSAttributedString, symbol: (image: CGImage, size: CGSize)?, width: Double) {
            let font = NSFont.systemFont(ofSize: size, weight: .heavy).rounded
            let ink = NSColor(cgColor: cgColor(caption.textColor)) ?? .white
            // Each line centered, under the widest.
            let lines = NSMutableParagraphStyle()
            lines.alignment = .center
            let text = NSAttributedString(string: caption.text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: lines])
            let symbol = caption.symbol.flatMap { symbolImage($0.name, font: font, color: ink) }
            return (font, text, symbol, (symbol.map { ceil($0.size.width) + 20 } ?? 0) + ceil(text.size().width) + padding.width * 2)
        }
        var size = captionSize
        var layout = laidOut(size)
        let room = canvas.width - captionMargin * 2
        // The symbol's gap doesn't shrink with the text, so it takes a step or two to fit.
        while layout.width > room, size > 8 {
            size = max(8, (size * (room - padding.width * 2) / (layout.width - padding.width * 2)).rounded(.down) - 0.5)
            layout = laidOut(size)
        }
        let (font, text, symbol) = (layout.font, layout.text, layout.symbol)
        let textSize = text.size()
        let symbolWidth = symbol.map { ceil($0.size.width) + 20 } ?? 0

        let pill = CALayer()
        pill.bounds = CGRect(x: 0, y: 0, width: symbolWidth + ceil(textSize.width) + padding.width * 2, height: ceil(textSize.height) + padding.height * 2)
        pill.position = CGPoint(x: canvas.width / 2, y: caption.y * canvas.height)
        pill.cornerRadius = pill.bounds.height / 2
        pill.backgroundColor = cgColor(caption.color, alpha: 0.88)
        pill.shadowOpacity = 0.25
        pill.shadowRadius = 14
        pill.shadowOffset = CGSize(width: 0, height: 6)

        // Drawn into an image, since a CATextLayer renders nothing in an export.
        let label = CALayer()
        label.frame = CGRect(x: padding.width + symbolWidth, y: padding.height, width: ceil(textSize.width), height: ceil(textSize.height))
        label.contents = image(of: text, size: label.frame.size)
        pill.addSublayer(label)
        if let symbol {
            let glyph = CALayer()
            glyph.bounds = CGRect(origin: .zero, size: symbol.size)
            glyph.position = CGPoint(x: padding.width + symbol.size.width / 2, y: pill.bounds.midY)
            glyph.contents = symbol.image
            pill.addSublayer(glyph)
            if let rotation = caption.symbol?.rotation {
                // Clockwise when positive, as the canvas runs top-down.
                let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                turn.fromValue = 0
                turn.toValue = rotation.degrees * .pi / 180
                turn.duration = rotation.duration
                turn.beginTime = AVCoreAnimationBeginTimeAtZero + caption.start
                turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                turn.fillMode = .both
                turn.isRemovedOnCompletion = false
                glyph.add(turn, forKey: "turn")
            }
        }
        pill.opacity = 0
        let opacity = captionOpacity(caption)
        let (rise, fall, length) = (opacity[1], opacity[2], opacity[3])
        pill.add(animation("opacity", values: [0, 1, 1, 0], keyTimes: opacity, at: caption.start), forKey: "opacity")
        pill.add(animation("transform.scale", values: [0.85, 1.04, 1, 1], keyTimes: [0, rise, min(rise * 1.6, fall), length], at: caption.start), forKey: "scale")
        return pill
    }

    /// When a caption has come up, starts to fade out and has gone, in seconds from its start: it
    /// rises quickly, and falls as quickly unless its clip's cross-fade out fades it.
    static func captionOpacity(_ caption: Overlays.Caption) -> [Double] {
        let length = caption.end - caption.start
        let rise = min(0.2, length / 3)
        return [0, rise, max(rise, length - (caption.fadeOut ?? rise)), length]
    }

    /// An SF Symbol in `color`, sized to sit beside text in `font`.
    static func symbolImage(_ name: String, font: NSFont, color: NSColor) -> (image: CGImage, size: CGSize)? {
        let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .heavy)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return nil }
        let size = symbol.size
        guard let image = draw(size: size, { symbol.draw(in: CGRect(origin: .zero, size: size)) }) else { return nil }
        return (image, size)
    }

    /// `text` drawn across `size`, so its lines are aligned within it as its paragraph style says.
    static func image(of text: NSAttributedString, size: CGSize) -> CGImage? {
        draw(size: size) { text.draw(with: CGRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin]) }
    }

    /// Draws at twice the size, for a sharp image when scaled.
    static func draw(size: CGSize, _ body: () -> Void) -> CGImage? {
        let scale = 2.0
        guard size.width > 0, size.height > 0, let context = CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        body()
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    // MARK: Timing

    /// A keyframe animation on the video's clock; `keyTimes` are seconds after `time`. Ending on
    /// two keyframes at once, as a hold to the end does, it ends on the last: Core Animation would
    /// hold the one before, so that one comes a millisecond earlier.
    static func animation(_ keyPath: String, values: [Any], keyTimes: [Double], at time: Double) -> CAKeyframeAnimation {
        var keyTimes = keyTimes
        if keyTimes.count > 2, keyTimes[keyTimes.count - 2] >= keyTimes[keyTimes.count - 1] {
            keyTimes[keyTimes.count - 2] = max(keyTimes[keyTimes.count - 1] - 0.001, keyTimes[keyTimes.count - 3])
        }
        let duration = max(keyTimes.last ?? 0, 0.001)
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = keyTimes.map { NSNumber(value: $0 / duration) }
        animation.duration = duration
        animation.beginTime = AVCoreAnimationBeginTimeAtZero + time
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        return animation
    }

    static func cgColor(_ color: Color, alpha: Double? = nil) -> CGColor {
        CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: alpha ?? color.alpha)
    }
}

private extension NSFont {
    var rounded: NSFont {
        fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: pointSize) } ?? self
    }
}
