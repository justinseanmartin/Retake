import AVFoundation
import CoreImage
import Metal
import QuartzCore

/// What a stretch of the video shows: one clip, or, through a cross-fade, the clip going out and
/// the one coming in over it, each drawn with what's drawn for it, and blended whole.
final class ClipsInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    /// A clip's picture: its track, and where on the canvas its frames go, from when in the video.
    struct Clip {
        let index: Int
        let track: CMPersistentTrackID
        let framings: [(at: Double, framing: ClipFraming)]

        func framing(at time: Double) -> ClipFraming {
            framings.last { $0.at <= time + 1e-9 }?.framing ?? framings[0].framing
        }
    }

    let timeRange: CMTimeRange
    let outgoing: Clip
    /// The clip cross-fading in over `outgoing`, from none at the stretch's start to all at its end.
    let incoming: Clip?
    let background: CGColor
    /// What's drawn over the picture, when there's any.
    let overlays: OverlayRenderer?

    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    var requiredSourceTrackIDs: [NSValue]? {
        ([outgoing] + (incoming.map { [$0] } ?? [])).map { NSNumber(value: $0.track) }
    }

    init(timeRange: CMTimeRange, outgoing: Clip, incoming: Clip?, background: CGColor, overlays: OverlayRenderer?) {
        self.timeRange = timeRange
        self.outgoing = outgoing
        self.incoming = incoming
        self.background = background
        self.overlays = overlays
    }

    func with(_ overlays: OverlayRenderer?) -> ClipsInstruction {
        ClipsInstruction(timeRange: timeRange, outgoing: outgoing, incoming: incoming, background: background, overlays: overlays)
    }

    /// How far through the cross-fade `time` is, from 0 to 1.
    func mix(at time: Double) -> Double {
        let duration = timeRange.duration.seconds
        guard incoming != nil, duration > 0 else { return 0 }
        return min(max((time - timeRange.start.seconds) / duration, 0), 1)
    }
}

/// Draws each frame of the video: each clip's picture framed on the canvas, over the background,
/// with the overlays drawn for it; through a cross-fade, the clip going out and the one coming in,
/// each so drawn, blended as wholes, so what's drawn over a clip comes and goes with it.
final class ClipsCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let queue = DispatchQueue(label: "ClipsCompositor")
    /// Without color management, as the frames and the overlays are drawn in the same space.
    let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
    var cancelled = false

    /// Each request brings its render context, so a change needs nothing.
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            guard !cancelled else { return request.finishCancelledRequest() }
            guard let instruction = request.videoCompositionInstruction as? ClipsInstruction,
                  let output = request.renderContext.newPixelBuffer() else {
                return request.finish(with: RetakeError(.failed, "Couldn't draw the frame at \(request.compositionTime.seconds) s."))
            }
            let time = request.compositionTime.seconds
            let frame = Self.frame(instruction, at: time, canvas: request.renderContext.size) { request.sourceFrame(byTrackID: $0) }
            context.render(frame, to: output, bounds: CGRect(origin: .zero, size: request.renderContext.size), colorSpace: nil)
            request.finish(withComposedVideoFrame: output)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        queue.sync { cancelled = true }
        queue.async { [self] in cancelled = false }
    }

    /// The frame `instruction` draws at `time` on a canvas of `canvas`'s size, from each track's
    /// frame as `source` gives it.
    static func frame(_ instruction: ClipsInstruction, at time: Double, canvas: CGSize, source: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage {
        let ground = CIImage(color: CIColor(cgColor: instruction.background)).cropped(to: CGRect(origin: .zero, size: canvas))
        func picture(_ clip: ClipsInstruction.Clip) -> CIImage {
            guard let pixels = source(clip.track) else { return ground }
            return place(CIImage(cvPixelBuffer: pixels), clip.framing(at: time), canvas: canvas).composited(over: ground)
        }
        guard let incoming = instruction.incoming else {
            let shown = picture(instruction.outgoing)
            return instruction.overlays?.draw(at: time, over: shown) { _ in true } ?? shown
        }
        let going = instruction.outgoing.index
        var out = picture(instruction.outgoing)
        var into = picture(incoming)
        if let overlays = instruction.overlays {
            out = overlays.draw(at: time, over: out) { $0.clip <= going }
            into = overlays.draw(at: time, over: into) { $0.endsWithClip != going }
        }
        return into.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: out, kCIInputTimeKey: 1 - instruction.mix(at: time)])
            .cropped(to: CGRect(origin: .zero, size: canvas))
    }

    /// `image`, a frame of a take, cropped and placed on the canvas as `framing` says. The framing is
    /// top-down, as the take's pixels and the canvas are; Core Image's origin is at the bottom.
    static func place(_ image: CIImage, _ framing: ClipFraming, canvas: CGSize) -> CIImage {
        let height = image.extent.height
        let crop = framing.cropRect
        let cropped = image.cropped(to: CGRect(x: crop.minX, y: height - crop.maxY, width: crop.width, height: crop.height))
        let toTopDown = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        let toBottomUp = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.height)
        return cropped.transformed(by: toTopDown.concatenating(framing.transform).concatenating(toBottomUp), highQualityDownsample: true)
    }
}

/// Draws a video's overlay layers at a moment, some of them left out, with Core Animation's
/// renderer, one frame at a time.
final class OverlayRenderer: @unchecked Sendable {
    let layers: OverlayLayers
    let queue: MTLCommandQueue
    let lock = NSLock()
    /// A layer tree draws through one renderer only, into its one texture.
    let renderer: CARenderer
    let canvas: MTLTexture
    /// Where each drawing is copied to, one for each side of a cross-fade, so both are drawn before
    /// either is read.
    var copies: [MTLTexture] = []
    var next = 0

    init(_ layers: OverlayLayers, size: CGSize) throws(RetakeError) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw RetakeError(.failed, "There's no Metal device here to draw the overlays with.")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let textures = (0..<3).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        guard textures.count == 3 else { throw RetakeError(.failed, "Couldn't make a texture to draw the overlays in.") }
        self.layers = layers
        self.queue = queue
        canvas = textures[0]
        copies = Array(textures[1...])
        renderer = CARenderer(mtlTexture: canvas, options: [kCARendererMetalCommandQueue: queue])
        renderer.layer = layers.parent
        renderer.bounds = CGRect(origin: .zero, size: size)
        CATransaction.flush()
    }

    /// `picture` with the layers that `shows` keeps drawn over it, as they are at `time` in the
    /// video. The image is read later, from one of two copies, alternately, so a frame's two sides
    /// are both drawn before the next frame's.
    func draw(at time: Double, over picture: CIImage, where shows: (OverlayLayers.Part) -> Bool) -> CIImage {
        lock.lock()
        defer { lock.unlock() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for part in layers.parts { part.layer.isHidden = !shows(part) }
        CATransaction.commit()
        CATransaction.flush()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = canvas
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        if let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
            buffer.commit()
        }
        renderer.beginFrame(atTime: time, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let copy = copies[next]
        next = (next + 1) % copies.count
        // The renderer's commands are queued on the same queue, so the copy follows them; the
        // copy is read once it's done.
        guard let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return picture }
        blit.copy(from: canvas, to: copy)
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        guard let drawn = CIImage(mtlTexture: copy, options: [.colorSpace: NSNull()]) else { return picture }
        return drawn.composited(over: picture)
    }
}
