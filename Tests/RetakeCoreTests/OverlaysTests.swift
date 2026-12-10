import CoreGraphics
import QuartzCore
import Foundation
@testable import RetakeCore
import Testing

/// What's drawn over the picture, placed in time and on the canvas.
struct OverlaysTests {
    let spec = PreviewSpec.of(.ipad)
    /// Points to pixels: the iPad's 834 points across its 1200-pixel capture, the 3:4 window filling
    /// the 1200×1600 canvas.
    let scale = 1200.0 / 834

    /// The `TakeTimelineTests` take, its screen recorded, step `a` a tap at (100, 200).
    func timeline(screen: CGSize = CGSize(width: 834, height: 1194)) -> TakeTimeline {
        var log = TakeTimelineTests.timeline().log
        log.screen = screen
        log.steps[0].touch = Point(x: 100, y: 200)
        log.width = 1200
        log.height = 1718
        return TakeTimeline(log)
    }

    func overlays(_ clips: String, edit: String = "", screen: CGSize = CGSize(width: 834, height: 1194)) throws -> Overlays {
        let reader = JSONReader(file: "edits/video.json")
        let video = try #require(EditFile.read(#"{"devices": ["ipad"], \#(edit)"clips": [\#(clips)]}"#, with: reader)?.videos[.ipad], "\(reader.problems)")
        let timelines = ["walk": timeline(screen: screen)]
        let plan = try CutPlan.make(video, timelines: timelines)
        let framing = ClipFraming.framing(spec.size, stored: CGSize(width: 1200, height: 1718), turned: 0, aspect: .init(portrait: .init(width: 3, height: 4)), turns: .letterboxed, screen: screen)
        return try Overlays.make(video, plan: plan, framings: plan.placements.map { [($0.start, framing)] }, timelines: timelines)
    }

    func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
    }

    @Test func captionsAreUpFromTheirFromToTheirToOrOnIntoALaterClip() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "b"}, "captions": [
              {"text": "Whole clip", "y": 0.1, "color": "#000000"},
              {"text": "Runs on", "y": 0.9, "color": "#1F6FEB", "from": {"step": "a", "offset": 0.25, "edge": "end"}, "to": {"clip": "later", "step": "end", "offset": -1}}
            ]},
            {"id": "later", "take": "walk", "from": {"step": "b"}, "to": {"step": "end"}, "crossfade": 0.5}
            """#)
        // The first clip plays 1–2 s of the take as 0–1 s; the later one 2–6 s from 0.5 s, fading in
        // over it until 1 s. The whole clip's caption lasts to its end, held for the cross-fade to
        // fade out with the clip; the other, ending at a step, fades quickly.
        #expect(placed.captions.map(\.start) == [0, 0.75])
        #expect(placed.captions.map(\.end) == [1, 3.5])
        #expect(placed.captions.map(\.fadeOut) == [0, nil] && placed.captions.map(\.endsWithClip) == [0, nil])
        #expect(placed.captions[1].y == 0.9 && placed.captions[1].color == Color(hex: "#1F6FEB"))
    }

    @Test func aCaptionThatDoesntSayWhenComesUpAfterItsCrossfadeAndGoesWithTheNext() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "b"}},
            {"id": "middle", "take": "walk", "from": {"step": "b"}, "to": {"step": "end"}, "crossfade": 0.5, "captions": [
              {"text": "This clip", "y": 0.8, "color": "#000000"},
              {"text": "Runs on", "y": 0.8, "color": "#000000", "to": {"clip": "last"}}
            ]},
            {"id": "last", "take": "walk", "from": {"step": "a"}, "to": {"step": "b"}, "crossfade": 0.25},
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "b"}, "crossfade": 0.25}
            """#)
        // The middle clip fades in over 0.5–1 s and plays to 4.5 s; the last fades in over 4.25–4.5 s,
        // plays to 5.25 s, and the one after it fades in over 5–5.25 s.
        #expect(placed.captions.map(\.start) == [1, 1])
        #expect(placed.captions.map(\.end) == [4.5, 5.25])
        #expect(placed.captions.map(\.endsWithClip) == [1, 2] && placed.captions.map(\.clip) == [1, 1])
    }

    /// Seconds into the video each of `keyTimes`, from `start`, falls; to a microsecond.
    func at(_ start: Double, _ keyTimes: [Double]) -> [Double] {
        keyTimes.map { (($0 + start) * 1e6).rounded() / 1e6 }
    }

    @Test func whatLastsToItsClipsEndIsHeldForTheCrossfadeOrFadesQuicklyWithoutOne() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "end"}, "stillsBackground": "#F4F1EA",
             "stills": [{"take": "walk", "at": 1}, {"take": "walk", "at": 2}], "captions": [{"text": "Montage", "y": 0.1, "color": "#000000"}],
             "spotlight": {"rect": {"x": 0, "y": 0, "width": 10, "height": 10}}},
            {"take": "walk", "from": {"step": "b"}, "to": {"step": "end"}, "crossfade": 0.8,
             "stills": [{"take": "walk", "at": 1}], "captions": [{"text": "No cross-fade after", "y": 0.1, "color": "#000000"}]},
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "b"}, "crossfade": 0}
            """#)
        // The first clip plays to 5 s; the second fades in over it from 4.2 s, plays to 8.2 s, and
        // the third cuts in there. What lasts to the first's end is up, whole, to its end, for the
        // cross-fade to fade out with its picture.
        let (montage, cut) = (placed.captions[0], placed.captions[1])
        #expect(montage.end == 5 && montage.fadeOut == 0)
        #expect(at(montage.start, OverlayLayers.captionOpacity(montage)) == [0, 0.2, 5, 5])
        #expect(at(placed.stills[0].start, OverlayLayers.stillOpacity(placed.stills[0])) == [0.35, 0.4, 5, 5])
        #expect(at(placed.stills[1].start, OverlayLayers.stillOpacity(placed.stills[1])) == [0.57, 0.62, 5, 5])
        let background = placed.stillsBackgrounds[0]
        #expect(at(background.start, OverlayLayers.stillsBackgroundOpacity(background)) == [0.1, 0.35, 5, 5])
        #expect(at(0, OverlayLayers.spotlightOpacity(placed.spotlights[0])) == [0, 0.2, 5, 5])
        #expect(([montage.endsWithClip, background.endsWithClip, placed.spotlights[0].endsWithClip] + placed.stills.prefix(2).map(\.endsWithClip)).allSatisfy { $0 == 0 })
        // With no cross-fade after, the quick fades.
        #expect(cut.end == 8.2 && cut.fadeOut == nil && placed.stills[2].fadeOut == nil)
        #expect(at(cut.start, OverlayLayers.captionOpacity(cut)) == [5, 5.2, 8, 8.2])
        #expect(at(placed.stills[2].start, OverlayLayers.stillOpacity(placed.stills[2])) == [4.55, 4.6, 8.05, 8.2])
    }

    @Test func aTouchIsDrawnWhereItLandedAndASpotlightAroundItsElement() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "start"}, "to": {"step": "end"}, "touches": true,
             "spotlight": {"element": {"label": "Share"}, "from": {"step": "b", "offset": 0.1, "edge": "end"}},
             "blurs": [{"rect": {"x": 0, "y": 834, "width": 834, "height": 100}, "from": {"step": "a"}, "to": {"step": "b"}}]}
            """#)
        #expect(placed.touches.count == 1)
        #expect(abs(placed.touches[0].from.x - 100 * scale) < 0.01 && abs(placed.touches[0].from.y - 200 * scale) < 0.01)
        #expect(placed.touches[0].start == 1 && placed.touches[0].to == nil)
        // The Share button, 44 points square at (10, 20), padded 8 points all round.
        #expect(close(placed.spotlights[0].rect, CGRect(x: 2 * scale, y: 12 * scale, width: 60 * scale, height: 60 * scale)))
        #expect(abs(placed.spotlights[0].start - 3.1) < 1e-9 && placed.spotlights[0].end == 6)
        #expect(close(placed.blurs[0].rect, CGRect(x: 0, y: 834 * scale, width: 1200, height: 100 * scale)))
        #expect(placed.blurs[0].start == 1 && placed.blurs[0].end == 2)
    }

    @Test func aRegionCanBePartOfAnElementOrSharesOfTheScreen() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "b"}, "to": {"step": "end"},
             "spotlight": {"rect": {"x": "10%", "y": "50%", "width": "50%", "height": 100}, "padding": 0},
             "blurs": [{"element": {"label": "Share"}, "part": {"x": "50%", "width": "50%", "y": 4, "height": 10}, "from": {"step": "b", "offset": 0.1, "edge": "end"}}]}
            """#)
        // A tenth of the 834-point screen across, half its 1194 down; and the right half of the
        // Share button, 44 points square at (10, 20), from 4 points down its side for 10.
        #expect(close(placed.spotlights[0].rect, CGRect(x: 83.4 * scale, y: 597 * scale, width: 417 * scale, height: 100 * scale)))
        #expect(close(placed.blurs[0].rect, CGRect(x: 32 * scale, y: 24 * scale, width: 22 * scale, height: 10 * scale)))
    }

    @Test func touchesAreDrawnUnlessAClipTurnsThemOff() throws {
        let drawn = try overlays(#"{"take": "walk", "from": {"step": "start"}, "to": {"step": "end"}}"#)
        let hidden = try overlays(#"{"take": "walk", "from": {"step": "start"}, "to": {"step": "end"}, "touches": false}"#)
        #expect(drawn.touches.count == 1)
        #expect(hidden.touches.isEmpty)
    }

    @Test func aTouchsColorIsItsStepsOverItsClipsOverTheEdits() throws {
        let walk = #""take": "walk", "from": {"step": "start"}, "to": {"step": "end"}"#
        let red = Color(hex: "#FF0000")!, green = Color(hex: "#00FF00")!, blue = Color(hex: "#0000FF80")!
        #expect(try overlays("{\(walk)}").touches.map(\.color) == [.white])
        #expect(try overlays("{\(walk)}", edit: ##""touchColor": "#FF0000", "##).touches.map(\.color) == [red])
        let clipColor = try overlays(##"{\##(walk), "touchColor": "#00FF00"}"##, edit: ##""touchColor": "#FF0000", "##)
        #expect(clipColor.touches.map(\.color) == [green])
        let stepColor = try overlays(##"{\##(walk), "touchColor": "#00FF00", "touchColors": [{"step": "a", "color": "#0000FF80"}]}"##)
        #expect(stepColor.touches.map(\.color) == [blue])
    }

    @Test func aTouchColorForAStepThatDoesntTouchSaysSo() {
        let error = #expect(throws: RetakeError.self) {
            try overlays(##"{"take": "walk", "from": {"step": "start"}, "to": {"step": "end"}, "touchColors": [{"step": "b", "color": "#000000"}]}"##)
        }
        #expect(error?.message == "clips[0].touchColors[0].step: it doesn't touch the screen within the clip.")
    }

    @Test func aSpotlightOnAnElementNotOnScreenSaysWhy() throws {
        do {
            _ = try overlays(#"{"take": "walk", "from": {"step": "a"}, "to": {"step": "end"}, "spotlight": {"element": {"label": "Send"}, "from": {"step": "b", "offset": 0.1, "edge": "end"}}}"#)
            Issue.record("placed it")
        } catch {
            #expect((error as? RetakeError)?.message == #"clips[0].spotlight.element: "Send" isn't on screen after step 2, at 3 s."#)
        }
    }

    @Test func aStillsBackgroundHasFadedInAsTheFirstStillPopsInAndStaysToTheClipsEnd() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "end"}, "stillsBackground": "#F4F1EA",
             "stills": [{"take": "walk", "at": 1}, {"take": "walk", "at": 2}]}
            """#)
        // The clip plays 1–6 s of the take as 0–5 s.
        let background = try #require(placed.stillsBackgrounds.first)
        #expect(placed.stillsBackgrounds.count == 1 && background.color == Color(hex: "#F4F1EA"))
        #expect(abs(background.start + OverlayLayers.stillsBackgroundFade - placed.stills[0].start) < 1e-9 && background.end == 5)
        let layers = OverlayLayers(placed, spec: spec, stills: [Self.pixel, Self.pixel])
        #expect(layers.parent.sublayers?[0].backgroundColor != nil, "under the stills")
    }

    @Test func aCardComesAndGoesWithItsClipOrFadesQuicklyOverAStretchOfItsOwn() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "b"}},
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "end"}, "crossfade": 0.5, "card": {"color": "#FFD43B"},
             "captions": [{"text": "On the card", "y": 0.5, "color": "#1B2A4E"}]},
            {"take": "walk", "from": {"step": "b"}, "to": {"step": "end"}, "crossfade": 0.4, "card": {"color": "#000000", "from": {"step": "b", "offset": 1, "edge": "end"}}}
            """#)
        // 1–2 s of the take as 0–1 s; 1–6 s as 0.5–5.5 s; 2–6 s as 5.1–9.1 s, b ending at 3 s.
        let whole = placed.cards[0], own = placed.cards[1]
        // Over the whole clip, drawn with its picture, which the cross-fades fade in and out.
        #expect(whole.start == 0.5 && whole.end == 5.5 && whole.fadeIn == 0 && whole.fadeOut == 0 && whole.clip == 1 && whole.endsWithClip == 1)
        #expect(abs(own.start - 7.1) < 1e-9 && abs(own.end - 9.1) < 1e-9 && own.fadeIn == Overlays.cardFade && own.fadeOut == 0, "to the video's end: \(own)")
        let layers = OverlayLayers(placed, spec: spec)
        #expect(layers.parent.sublayers?.last?.cornerRadius ?? 0 > 0, "the caption, a pill, over the cards")
    }

    @Test func stillsPopOutOneAfterAnotherInTheOrderTheyPoppedIn() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "end"}, "stillsOut": {"step": "b", "offset": 0.5, "edge": "end"},
             "stills": [{"take": "walk", "at": 1}, {"take": "walk", "at": 2}, {"take": "walk", "at": 3}]}
            """#)
        // The clip plays 1–6 s of the take as 0–5 s; b ends at 3 s in the take, 2 s in the video.
        let ends = placed.stills.map { ($0.end * 1000).rounded() / 1000 }
        #expect(ends == [2.5, 2.72, 2.94] && placed.stills.allSatisfy { $0.popsOut && $0.fadeOut == nil })
        #expect(throws: RetakeError.self, "before they've popped in") {
            try overlays(#"{"take": "walk", "from": {"step": "a"}, "to": {"step": "end"}, "stillsOut": {"step": "a"}, "stills": [{"take": "walk", "at": 1}]}"#)
        }
    }

    @Test func aBlursRadiusIsInScreenPointsScaledToTheCanvasAsItsRectangleIs() throws {
        let reader = JSONReader(file: "edits/video.json")
        let edit = try #require(EditFile.read(#"""
            {"devices": ["iphone", "ipad"], "clips": [{"take": "walk", "from": {"step": "a"}, "to": {"step": "end"},
              "blurs": [{"rect": {"x": 10, "y": 20, "width": 100, "height": 50}}, {"rect": {"x": 0, "y": 0, "width": 10, "height": 10}, "radius": 4}]}]}
            """#, with: reader), "\(reader.problems)")
        let timelines = ["walk": timeline()]
        func blurs(_ type: DeviceType, stored: CGSize, screen: CGSize) throws -> [Overlays.Blur] {
            let video = try #require(edit.videos[type])
            let plan = try CutPlan.make(video, timelines: timelines)
            let framing = ClipFraming.framing(PreviewSpec.of(type).size, stored: stored, turned: 0, aspect: nil, turns: .letterboxed, screen: screen)
            return try Overlays.make(video, plan: plan, framings: plan.placements.map { [($0.start, framing)] }, timelines: timelines).blurs
        }
        // A 6.1-inch iPhone's 393 points across its 1179-pixel capture, filling the 886-pixel-wide
        // canvas; the iPad's 834 across 1200, filling 1200.
        let iphone = try blurs(.iphone, stored: CGSize(width: 1179, height: 2556), screen: CGSize(width: 393, height: 852))
        let ipad = try blurs(.ipad, stored: CGSize(width: 1200, height: 1718), screen: CGSize(width: 834, height: 1194))
        let iphoneScale = 886.0 / 393
        #expect(abs(iphone[0].sigma - Edit.Blur.defaultRadius * iphoneScale) < 1e-9 && abs(iphone[0].rect.width - 100 * iphoneScale) < 1e-9)
        #expect(abs(iphone[0].sigma - 20) < 0.5, "the default looks as 20 canvas pixels did")
        #expect(abs(ipad[0].sigma - Edit.Blur.defaultRadius * scale) < 1e-9 && abs(ipad[1].sigma - 4 * scale) < 1e-9)
    }

    @Test func stillsInMovesWhenTheStillsPopInAndTheirBackgroundWithThem() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "end"}, "stillsIn": {"step": "b", "offset": 0.5, "edge": "end"},
             "stillsBackground": "#F4F1EA", "stills": [{"take": "walk", "at": 1}, {"take": "walk", "at": 2}, {"take": "walk", "at": 3}]}
            """#)
        // The clip plays 1–6 s of the take as 0–5 s; 0.5 s after b ends is 3.5 s in the take.
        let starts = placed.stills.map { ($0.start * 1000).rounded() / 1000 }
        #expect(starts == [2.5, 2.72, 2.94] && placed.stills.allSatisfy { $0.end == 5 })
        #expect(abs(placed.stillsBackgrounds[0].start - (2.5 - OverlayLayers.stillsBackgroundFade)) < 1e-9)
    }

    @Test func stillsFitTheCanvasWithTheSameSpaceAboveBetweenAndBelow() {
        let canvas = CGSize(width: 1200, height: 1600)
        let grid = OverlayLayers.stillsGrid(count: 4, aspect: 4.0 / 3, canvas: canvas)
        let above = grid[0].minY, between = grid[2].minY - grid[0].maxY, below = canvas.height - grid[2].maxY
        #expect(abs(above - between) < 1e-9 && abs(between - below) < 1e-9 && above >= OverlayLayers.stillsSpacing)
        let left = grid[0].minX, across = grid[1].minX - grid[0].maxX, right = canvas.width - grid[1].maxX
        #expect(abs(left - across) < 1e-9 && abs(across - right) < 1e-9)
        let short = OverlayLayers.stillsGrid(count: 3, aspect: 4.0 / 3, canvas: canvas)
        #expect(abs(short[2].midX - canvas.width / 2) < 1e-9, "a short last row is centered")
        let wide = OverlayLayers.stillsGrid(count: 2, aspect: 2, canvas: CGSize(width: 1600, height: 900))
        #expect(wide.allSatisfy { $0.minY >= OverlayLayers.stillsSpacing && $0.maxY <= 900 - OverlayLayers.stillsSpacing }, "fits a short canvas by its height")
    }

    @Test func aCaptionTooWideForTheCanvasIsSetSmallerToFit() {
        let short = OverlayLayers.caption(.init(text: "Hi", color: .black, y: 0.5, symbol: nil, start: 0, end: 1), canvas: spec.size)
        let long = OverlayLayers.caption(
            .init(text: "https://github.com/justinseanmartin/Retake", color: .black, y: 0.5, symbol: Edit.Symbol(name: "link"), start: 0, end: 1), canvas: spec.size,
        )
        #expect(long.bounds.width <= spec.size.width - OverlayLayers.captionMargin * 2 + 1 && long.bounds.width > spec.size.width * 0.8)
        #expect(long.bounds.height < short.bounds.height, "its text smaller")
    }

    @Test func captionTextIsWhiteUnlessItsPillIsTooLightForWhiteToRead() {
        #expect(abs(Color.white.contrast(with: .black) - 21) < 1e-9)
        // A mid blue, and an orange, that white reads on at about 4:1 and 3:1, and a yellow it
        // doesn't, at 1.4:1.
        #expect(Color.text(on: Color(hex: "#1D7FD9")!) == .white && Color.text(on: Color(hex: "#F76707")!) == .white)
        #expect(Color.text(on: Color(hex: "#FFD633")!) == .black && Color.text(on: .white) == .black)
    }

    @Test func aCaptionsTextIsTheColorItSaysOrOneThatReadsOnItsPill() throws {
        let placed = try overlays(#"""
            {"take": "walk", "from": {"step": "a"}, "to": {"step": "b"}, "captions": [
              {"text": "Said", "y": 0.1, "color": "#FFD633", "textColor": "#1B2A4E"},
              {"text": "Light", "y": 0.5, "color": "#FFD633"},
              {"text": "Dark", "y": 0.9, "color": "#1B2A4E"}
            ]}
            """#)
        #expect(placed.captions.map(\.textColor) == [Color(hex: "#1B2A4E")!, .black, .white])
    }

    /// The color of the most opaque pixel `layer`'s image has, its alpha undone.
    func ink(of layer: CALayer) throws -> Color {
        let image = try #require(layer.contents.map { $0 as! CGImage })
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let at = stride(from: 0, to: pixels.count, by: 4).max { pixels[$0 + 3] < pixels[$1 + 3] }!
        let alpha = Double(pixels[at + 3])
        return Color(red: Double(pixels[at]) / alpha, green: Double(pixels[at + 1]) / alpha, blue: Double(pixels[at + 2]) / alpha)
    }

    @Test func aCaptionsTextAndSymbolAreDrawnInItsTextColor() throws {
        let caption = OverlayLayers.caption(
            .init(text: "Hi", color: .white, textColor: Color(hex: "#FF0000")!, y: 0.5, symbol: Edit.Symbol(name: "star.fill"), start: 0, end: 1), canvas: spec.size,
        )
        for layer in try #require(caption.sublayers) {
            let ink = try ink(of: layer)
            #expect(ink.red > 0.9 && ink.green < 0.1 && ink.blue < 0.1, "\(ink)")
        }
    }

    @Test func eachLineOfACaptionIsCenteredOnItsOwn() throws {
        let caption = OverlayLayers.caption(.init(text: "A much wider first line\nshort", color: .black, y: 0.5, symbol: nil, start: 0, end: 1), canvas: spec.size)
        let image = try #require(caption.sublayers?.first?.contents.map { $0 as! CGImage })
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // Where each half's ink runs across, the halves being the two lines.
        func inked(rows: Range<Int>) -> ClosedRange<Int> {
            let columns = rows.flatMap { row in (0..<image.width).filter { pixels[(row * image.width + $0) * 4 + 3] > 64 } }
            return columns.min()!...columns.max()!
        }
        let middle = Double(image.width) / 2
        for half in [0..<image.height / 2, image.height / 2..<image.height] {
            let ink = inked(rows: half)
            #expect(abs(Double(ink.lowerBound + ink.upperBound) / 2 - middle) < Double(image.width) * 0.03, "\(ink) of \(image.width)")
        }
    }

    /// A one-pixel image, standing in for a still's frame.
    static let pixel: CGImage = {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }()

    @Test func eachIsALayerOverThePicture() {
        var overlays = Overlays()
        overlays.captions = [.init(text: "Hi", color: .black, y: 0.25, symbol: Edit.Symbol(name: "rotate.right", rotation: .init(degrees: 90, duration: 0.4)), start: 0, end: 1)]
        overlays.touches = [.init(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 50), start: 0.5, duration: 0.4)]
        overlays.spotlights = [.init(rect: CGRect(x: 10, y: 10, width: 20, height: 20), color: .white, start: 0, end: 1)]
        let layers = OverlayLayers(overlays, spec: spec)
        // The drag's tail, a circle every thirtieth of a second it moves bar the first, and its own
        // circle; a spotlight's dimming and ring; and a caption, in that order.
        let expected = 11 + 1 + 2 + 1
        #expect(layers.parent.sublayers?.count == expected && layers.parts.map(\.layer) == layers.parent.sublayers)
        let caption = layers.parent.sublayers!.last!
        #expect(caption.position == CGPoint(x: 600, y: 400) && caption.sublayers?.count == 2, "its text and its symbol")
    }
}
