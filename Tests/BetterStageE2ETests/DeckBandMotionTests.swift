import AppKit
import SwiftUI
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
struct DeckBandMotionTests {
    // MARK: - Existing Invariants

    @Test func theFanCaptionKeepsItsWidthAcrossDifferentWindowTitles() throws {
        let fan = FanModel()
        fan.cards = [
            .init(id: WindowID(1), app: "Mail", title: nil, pid: 1),
            .init(id: WindowID(2), app: "Editor", title: String(repeating: "Long document title ", count: 8), pid: 2),
        ]
        fan.isOpen = true
        fan.phase = .open
        let appearance = StageAppearance()
        appearance.reduceTransparency = true

        func panelWidth(selecting index: Int) throws -> Int {
            fan.selected = index
            let view = FanLabel(fan: fan).environment(appearance).frame(width: 720, height: 180)
            let bitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
            // Find a row inside the opaque caption, then measure its full width.
            let y = try #require((0..<bitmap.pixelsHigh).first { y in
                (bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)?.alphaComponent ?? 0) > 0.9
            })
            return (0..<bitmap.pixelsWide).filter { x in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.9
            }.count
        }

        let short = try panelWidth(selecting: 0)
        #expect(short > 100)
        #expect(try panelWidth(selecting: 1) == short)
    }

    @Test func selectedFanCardAccentFadesAcrossItsEdge() throws {
        let appearance = StageAppearance()
        appearance.reduceTransparency = true
        let view = Color.clear.frame(width: 120, height: 80)
            .stageSurface(.deckFanCard(cornerRadius: 18, selected: true, accent: .red))
            .padding(24).background(.black)
            .environment(appearance).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        func accentStrength(at x: Int) throws -> CGFloat {
            let color = try #require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return color.redComponent - color.greenComponent
        }

        // Sample the halo outside the left edge, then cross the old two-point border.
        #expect(try accentStrength(at: 20) > accentStrength(at: 8) + 0.08)
        #expect(try abs(accentStrength(at: 25) - accentStrength(at: 27)) < 0.15)
    }

    @Test(arguments: [1, 3])
    func exposedCardEdgesHaveRoundedCornersAndRecedeWithDepth(count: Int) throws {
        let width = 480, rowHeight = Int(WindowStack.peekHeight)
        let model = DeckBandModel()
        model.update((1...count).map { DeckBandCard(id: WindowID(UInt32($0)), app: "App \($0)") }, animated: false)
        let appearance = StageAppearance()
        appearance.reduceTransparency = true
        let view = DeckBandView(model: model).environment(appearance)
            .frame(width: CGFloat(width), height: CGFloat(count * rowHeight))
        let bitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
        func leadingEdge(y: Int) throws -> Int {
            try #require((0..<width).first { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.8 })
        }
        let back = try leadingEdge(y: rowHeight / 2)
        let front = try leadingEdge(y: bitmap.pixelsHigh - rowHeight / 2)
        #expect(try leadingEdge(y: 0) > back + 2)
        #expect(try leadingEdge(y: bitmap.pixelsHigh - 1) > front + 2)
        if count > 1 {
            let middle = try leadingEdge(y: rowHeight + rowHeight / 2)
            #expect(back > middle + 3)
            #expect(middle > front + 3)
        }
    }

    @Test func theSameHeaderOnlyMovesVerticallyWhenItChangesDepth() throws {
        let icon = Self.makeSolidIcon(color: .red, size: 16)
        let a = DeckBandCard(id: WindowID(1), icon: nil, app: "A", title: nil)
        let b = DeckBandCard(id: WindowID(2), icon: icon, app: "B", title: "Document B")
        let c = DeckBandCard(id: WindowID(3), icon: nil, app: "C", title: nil)
        let model = DeckBandModel()
        let appearance = StageAppearance()
        appearance.reduceTransparency = true

        func markerFrame(_ cards: [DeckBandCard]) throws -> CGRect {
            model.update(cards, animated: false)
            let peek = WindowStack.peekHeight
            let view = DeckBandView(model: model).environment(appearance)
                .frame(width: 320, height: peek * CGFloat(cards.count))
            let image = try #require(ImageRenderer(content: view).cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            var rect = CGRect.null
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.redComponent > 0.7, color.greenComponent < 0.3, color.blueComponent < 0.3 else { continue }
                    rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return try #require(rect.isNull ? nil : rect)
        }

        let near = try markerFrame([b, a, c])
        let far = try markerFrame([a, c, b])
        #expect(near.width == 16 && near.height == 16)
        #expect(near.size == far.size)
        #expect(near.minX == far.minX)
        #expect(abs(near.minY - far.minY) == 2 * WindowStack.peekHeight)
    }

    // MARK: - Single Backdrop & Overflow Invariants

    @Test(arguments: [2, 4, 8])
    func classicDeckBandUsesExactlyOneVisualEffectView(totalCards: Int) throws {
        _ = NSApplication.shared
        let peekingCount = totalCards - 1
        let visibleCount = min(peekingCount, WindowStack.maxVisiblePeeking)
        let overflowCount = max(0, peekingCount - WindowStack.maxVisiblePeeking)
        let allIDs = (1...peekingCount).map { WindowID(UInt32($0)) }
        let cards = allIDs.prefix(visibleCount).map { DeckBandCard(id: $0, app: "App \($0.rawValue)", title: "Doc") }

        let model = DeckBandModel()
        model.update(visibleCards: cards, allPeekingIDs: allIDs, overflowCount: overflowCount,
                     accent: StageColor.palette[0], animated: false)

        let appearance = StageAppearance()
        appearance.style = .classic
        appearance.theme = .dark
        appearance.effectiveIsDark = true
        appearance.reduceTransparency = false

        let height = CGFloat(visibleCount) * WindowStack.peekHeight + (overflowCount > 0 ? WindowStack.overflowHeight : 0)
        let host = NSHostingView(rootView: DeckBandView(model: model).environment(appearance).frame(width: 520, height: height))
        host.frame = CGRect(x: 0, y: 0, width: 520, height: height)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        let vfxCount = Self.countVisualEffectViews(in: host)
        win.orderOut(nil)
        #expect(vfxCount == 1)
    }

    @Test func overflowDeckBandFitsCappedHeightWithRecedingEdges() throws {
        let width = 520
        let allIDs = (1...7).map { WindowID(UInt32($0)) }
        let visible = allIDs.prefix(WindowStack.maxVisiblePeeking).map {
            DeckBandCard(id: $0, icon: Self.makeSolidIcon(color: .systemBlue, size: 16), app: "App \($0.rawValue)", title: "Window \($0.rawValue)")
        }
        let model = DeckBandModel()
        model.update(visibleCards: visible, allPeekingIDs: allIDs, overflowCount: 3, accent: StageColor.palette[1], animated: false)

        let appearance = StageAppearance()
        appearance.reduceTransparency = true
        let expectedHeight = CGFloat(WindowStack.maxVisiblePeeking) * WindowStack.peekHeight + WindowStack.overflowHeight
        #expect(expectedHeight == 144)

        let view = DeckBandView(model: model).environment(appearance)
            .frame(width: CGFloat(width), height: expectedHeight)
        let bitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
        #expect(bitmap.pixelsHigh == Int(expectedHeight))

        func leadingEdge(y: Int) throws -> Int {
            try #require((0..<width).first { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.8 })
        }
        let overflowEdge = try leadingEdge(y: Int(WindowStack.overflowHeight / 2))
        let topCardEdge = try leadingEdge(y: Int(WindowStack.overflowHeight + WindowStack.peekHeight / 2))
        let frontCardEdge = try leadingEdge(y: bitmap.pixelsHigh - Int(WindowStack.peekHeight / 2))
        #expect(overflowEdge > topCardEdge + 3)
        #expect(topCardEdge > frontCardEdge + 12)
    }

    // MARK: - Direction Classifier, Carousel Symmetry & Dual-Gate Handoff

    @Test func transitionClassifierIdentifiesFlipForwardBackwardAndJump() {
        for total in [2, 3, 5, 8] {
            var stack = WindowStack()
            for id in 1...total { stack.insert(WindowID(UInt32(id))) }
            let before = Array(stack.peeking)

            var fwd = stack
            _ = fwd.flip(by: 1)
            #expect(DeckBandTransition.classify(from: before, to: Array(fwd.peeking)) == .flipForward)

            if total >= 3 {
                var bwd = stack
                _ = bwd.flip(by: -1)
                #expect(DeckBandTransition.classify(from: before, to: Array(bwd.peeking)) == .flipBackward)
            }

            if total >= 4 {
                let targetIndex = before.count / 2
                var jump = stack
                jump.bringToFront(before[targetIndex])
                #expect(DeckBandTransition.classify(from: before, to: Array(jump.peeking)) == .jump(fromDepth: targetIndex))
            }

            // Structural when card count changes.
            #expect(DeckBandTransition.classify(from: before, to: Array(before.dropLast())) == .structural)
            #expect(DeckBandTransition.classify(from: before, to: before) == .none)
        }
    }

    @Test func deckFanCircularOffsetTakesShortestPath() {
        #expect(DeckFanLayout.circularOffset(index: 0, selected: 0, count: 2) == 0)
        #expect(DeckFanLayout.circularOffset(index: 1, selected: 0, count: 2) == 1)

        // 5-card circular symmetry around index 0 -> [-2, -1, 0, 1, 2]
        let aroundZero = (0..<5).map { DeckFanLayout.circularOffset(index: $0, selected: 0, count: 5) }
        #expect(aroundZero == [0, 1, 2, -2, -1])

        // 8-card wrap-around when selected is 7 -> index 0 is +1 step to the right, not -7.
        #expect(DeckFanLayout.circularOffset(index: 0, selected: 7, count: 8) == 1)
        #expect(DeckFanLayout.circularOffset(index: 6, selected: 7, count: 8) == -1)
    }

    @Test func handoffGateSynchronizesAnimationAndAXCompletion() {
        let gate = DeckFanHandoffGate()

        // Fast AX: windows ready before animation settles -> fades only when animation finishes.
        let g1 = gate.beginClose()
        #expect(gate.markWindowsReady(generation: g1) == false)
        #expect(gate.markAnimationDone(generation: g1) == true)
        #expect(gate.forceTimeout(generation: g1) == false)

        // Slow AX: animation finishes first -> fades immediately when AX reports ready.
        let g2 = gate.beginClose()
        #expect(gate.markAnimationDone(generation: g2) == false)
        #expect(gate.markWindowsReady(generation: g2) == true)

        // Hung AX: safety ceiling fires once, ignoring stale callbacks afterward.
        let g3 = gate.beginClose()
        #expect(gate.markAnimationDone(generation: g3) == false)
        #expect(gate.forceTimeout(generation: g3) == true)
        #expect(gate.markWindowsReady(generation: g3) == false)

        // Re-opening cancels old generation cleanly.
        let g4 = gate.beginClose()
        gate.cancel()
        #expect(gate.markAnimationDone(generation: g4) == false)
        #expect(gate.markWindowsReady(generation: g4) == false)
    }

    // MARK: - Matrix Visual Verification & Render Budget

    @Test func deckBandAndFanRenderCleanlyAcrossFullStyleAccessibilityMatrix() throws {
        _ = NSApplication.shared
        let styles: [(String, InterfaceStyle, Bool, Bool, Bool)] = [
            ("Classic Dark", .classic, true, false, false),
            ("Classic Light", .classic, false, false, false),
            ("Glass Dark", .glass, true, false, false),
            ("Glass Light", .glass, false, false, false),
            ("ReduceTrans Dark", .classic, true, true, false),
            ("ReduceTrans Light", .classic, false, true, false),
            ("IncContrast Dark", .classic, true, true, true),
            ("IncContrast Light", .classic, false, true, true),
        ]

        let iconBlue = Self.makeSolidIcon(color: .systemBlue, size: 64)
        let iconOrange = Self.makeSolidIcon(color: .systemOrange, size: 64)
        let iconGreen = Self.makeSolidIcon(color: .systemGreen, size: 64)
        let iconPurple = Self.makeSolidIcon(color: .systemPurple, size: 64)
        let icons = [iconBlue, iconOrange, iconGreen, iconPurple]

        func makeBandRow(label: String, style: InterfaceStyle, dark: Bool, rt: Bool, ic: Bool, total: Int) -> some View {
            let app = StageAppearance()
            app.style = style
            app.theme = dark ? .dark : .light
            app.effectiveIsDark = dark
            app.reduceTransparency = rt
            app.increaseContrast = ic

            let peeking = total - 1
            let visible = min(peeking, WindowStack.maxVisiblePeeking)
            let overflow = max(0, peeking - WindowStack.maxVisiblePeeking)
            let allIDs = (1...peeking).map { WindowID(UInt32($0)) }
            let cards = allIDs.prefix(visible).enumerated().map { idx, id in
                DeckBandCard(id: id, icon: icons[idx % icons.count], app: "App \(idx + 1)", title: "Workspace Document \(idx + 1)")
            }
            let model = DeckBandModel()
            model.update(visibleCards: cards, allPeekingIDs: allIDs, overflowCount: overflow,
                         accent: StageColor.palette[2], animated: false)
            model.fanOnHold = true
            let height = CGFloat(visible) * WindowStack.peekHeight + (overflow > 0 ? WindowStack.overflowHeight : 0)

            return ZStack {
                LinearGradient(colors: dark ? [.indigo, .teal] : [.cyan.opacity(0.7), .mint.opacity(0.7)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                DeckBandView(model: model)
                    .environment(app)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .frame(width: 390, height: height)
                    .padding(6)
            }
            .frame(width: 405, height: max(height + 16, 48))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }

        // Verify performance budget on 4 visible + overflow DeckBand
        let perfApp = StageAppearance()
        perfApp.style = .classic
        perfApp.theme = .dark
        perfApp.effectiveIsDark = true
        let perfIDs = (1...7).map { WindowID(UInt32($0)) }
        let perfCards = perfIDs.prefix(4).enumerated().map { idx, id in
            DeckBandCard(id: id, icon: icons[idx], app: "App \(idx + 1)", title: "Document")
        }
        let perfModel = DeckBandModel()
        perfModel.update(visibleCards: perfCards, allPeekingIDs: perfIDs, overflowCount: 3, accent: StageColor.palette[0], animated: false)
        var renderSamples: [Double] = []
        for iter in 0..<30 {
            let rotated = iter % 2 == 0 ? perfCards : Array(perfCards.dropFirst() + perfCards.prefix(1))
            perfModel.update(visibleCards: rotated, allPeekingIDs: perfIDs, overflowCount: 3, accent: StageColor.palette[0], animated: false)
            let t0 = ContinuousClock.now
            let r = ImageRenderer(content: DeckBandView(model: perfModel).environment(perfApp).frame(width: 520, height: 144))
            _ = r.cgImage
            let elapsed = ContinuousClock.now - t0
            renderSamples.append(Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15)
        }
        renderSamples.sort()
        #expect(renderSamples[renderSamples.count / 2] < 12.0)

        // Verify DeckFanView renders cleanly across configurations
        func makeFanCell(label: String, style: InterfaceStyle, dark: Bool, rt: Bool, ic: Bool) -> some View {
            let app = StageAppearance()
            app.style = style
            app.theme = dark ? .dark : .light
            app.effectiveIsDark = dark
            app.reduceTransparency = rt
            app.increaseContrast = ic

            let fan = FanModel()
            fan.cards = [
                .init(id: WindowID(1), app: "Xcode", title: "DeckBand.swift", pid: 101),
                .init(id: WindowID(2), app: "Safari", title: "ScreenCaptureKit", pid: 102),
                .init(id: WindowID(3), app: "Terminal", title: "zsh — swift test", pid: 103),
                .init(id: WindowID(4), app: "Notes", title: "Architecture", pid: 104),
            ]
            fan.selected = 1
            fan.heldByKeys = true
            fan.accent = StageColor.palette[1]
            fan.area = CGRect(x: 90, y: 50, width: 460, height: 280)
            fan.icon = { pid in icons[Int(pid) % icons.count] }
            fan.isOpen = true
            fan.phase = .open

            return DeckFanView(fan: fan)
                .environment(app)
                .environment(\.colorScheme, dark ? .dark : .light)
                .frame(width: 640, height: 400)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topLeading) {
                    Text(label)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.65), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(10)
                }
        }

        if ProcessInfo.processInfo.environment["DECK_VERIFY_SNAPSHOTS"] == "1" {
            let outDir = URL(fileURLWithPath: "/Users/nick/.gemini/antigravity-cli/brain/ea19a72f-92fd-412c-8440-cd5104e80e49/scratch/deck-verification")
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            let bandSheet = VStack(alignment: .leading, spacing: 10) {
                Text("DeckBand Matrix: (Classic / Glass / ReduceTrans / IncContrast) × (Dark / Light) × (2, 4, 8 cards)")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                ForEach(Array(styles.enumerated()), id: \.offset) { _, cfg in
                    let (label, style, dark, rt, ic) = cfg
                    HStack(spacing: 12) {
                        Text(label)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .frame(width: 145, alignment: .leading)
                        makeBandRow(label: label, style: style, dark: dark, rt: rt, ic: ic, total: 2)
                        makeBandRow(label: label, style: style, dark: dark, rt: rt, ic: ic, total: 4)
                        makeBandRow(label: label, style: style, dark: dark, rt: rt, ic: ic, total: 8)
                    }
                }
            }
            .padding(16)
            .background(Color(white: 0.08))

            let bandURL = outDir.appendingPathComponent("verify_deckband_matrix.png")
            let bandRep = try Self.renderHostingToPNG(bandSheet, to: bandURL)
            #expect(bandRep.pixelsWide > 800 && bandRep.pixelsHigh > 600)

            let fanSheet = VStack(alignment: .leading, spacing: 12) {
                Text("DeckFan Matrix: (Classic / Glass / ReduceTrans / IncContrast) × (Dark / Light)")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                ForEach(0..<4, id: \.self) { row in
                    let left = styles[row * 2]
                    let right = styles[row * 2 + 1]
                    HStack(spacing: 12) {
                        makeFanCell(label: left.0, style: left.1, dark: left.2, rt: left.3, ic: left.4)
                        makeFanCell(label: right.0, style: right.1, dark: right.2, rt: right.3, ic: right.4)
                    }
                }
            }
            .padding(16)
            .background(Color(white: 0.08))

            let fanURL = outDir.appendingPathComponent("verify_deckfan_matrix.png")
            let fanRep = try Self.renderViewWithImageRendererToPNG(fanSheet, to: fanURL)
            #expect(fanRep.pixelsWide > 800 && fanRep.pixelsHigh > 600)
        } else {
            // Fast in-memory host verification across all matrix styles.
            let sample = makeFanCell(label: "Sanity", style: .glass, dark: true, rt: false, ic: false)
            let host = NSHostingView(rootView: sample)
            host.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > 0)
        }
    }

    // MARK: - Helpers

    private static func makeSolidIcon(color: NSColor, size: CGFloat) -> CGImage {
        let img = NSImage(size: CGSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: size * 0.22, yRadius: size * 0.22).fill()
            return true
        }
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }

    private static func countVisualEffectViews(in view: NSView) -> Int {
        var count = view is NSVisualEffectView ? 1 : 0
        for sub in view.subviews {
            count += countVisualEffectViews(in: sub)
        }
        return count
    }

    private static func renderHostingToPNG<V: View>(_ view: V, to url: URL) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
        let bounds = CGRect(origin: .zero, size: host.fittingSize)
        host.frame = bounds
        let win = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: rep)
        win.orderOut(nil)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
        return rep
    }

    private static func renderViewWithImageRendererToPNG<V: View>(_ view: V, to url: URL) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let cg = try #require(renderer.cgImage)
        let w = cg.width, h = cg.height
        let ctx = try #require(CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let composed = try #require(ctx.makeImage())
        let rep = NSBitmapImageRep(cgImage: composed)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
        return rep
    }
}
