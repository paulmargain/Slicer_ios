import UIKit
import MetalKit
import SwiftUI

/// One series view. Input model (Apple Pencil edits, fingers never do):
/// - Apple Pencil: the active tool (paint, draw, erase, fill), pressure-sensitive.
/// - One finger drag up/down: scroll slices.
/// - Touch and hold, then drag: window/level (left/right = width, up/down = level).
/// - Two fingers: pinch to zoom, drag to pan.
/// - Tap: move the linked cursor here (the other series jump to the same place). Double tap: maximise/restore.
/// - Pencil double tap: toggle eraser.
final class SliceMTKView: MTKView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    let paneIndex: Int
    private weak var state: AppState?

    private let crosshairLayer = CAShapeLayer()
    private let referenceLayers = [CAShapeLayer(), CAShapeLayer()]
    private let brushLayer = CAShapeLayer()
    private let lassoLayer = CAShapeLayer()

    private var activeTouch: UITouch?
    private var scrollRemainder: CGFloat = 0
    private var windowStart: (width: Float, level: Float, point: CGPoint)?
    private var hoverPoint: CGPoint?

    private var pinch: UIPinchGestureRecognizer!
    private var twoFingerPan: UIPanGestureRecognizer!
    private var scrollPan: UIPanGestureRecognizer!
    private var windowPress: UILongPressGestureRecognizer!
    private var tap: UITapGestureRecognizer!
    private var doubleTap: UITapGestureRecognizer!

    init(state: AppState, paneIndex: Int) {
        self.state = state
        self.paneIndex = paneIndex
        super.init(frame: .zero, device: state.pane(paneIndex)?.renderer.device ?? MTLCreateSystemDefaultDevice())
        enableSetNeedsDisplay = true
        isPaused = true
        framebufferOnly = true
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0.035, green: 0.035, blue: 0.045, alpha: 1)
        preferredFramesPerSecond = 120
        isMultipleTouchEnabled = true
        backgroundColor = .black

        for l in referenceLayers + [crosshairLayer, lassoLayer, brushLayer] {
            l.fillColor = nil
            l.lineWidth = 1
            layer.addSublayer(l)
        }
        crosshairLayer.strokeColor = UIColor.white.withAlphaComponent(0.6).cgColor
        crosshairLayer.lineWidth = 1.5
        for l in referenceLayers { l.lineDashPattern = [6, 4]; l.lineWidth = 1.2 }
        brushLayer.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
        brushLayer.lineWidth = 1.5
        lassoLayer.strokeColor = UIColor.systemYellow.cgColor
        lassoLayer.lineWidth = 2

        setUpGestures()
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        state.register(self)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        state?.render(self)
        refreshOverlays()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for l in referenceLayers + [crosshairLayer, lassoLayer, brushLayer] { l.frame = bounds }
        setNeedsDisplay()
    }

    private var pane: SeriesPane? { state?.pane(paneIndex) }
    private var mapping: SliceMapping? { pane?.mapping }

    private var imageRect: CGRect {
        guard let p = pane else { return .zero }
        return p.viewport.imageRect(in: bounds.size, mapping: p.mapping)
    }

    /// Screen point → plane coordinates (voxel units, screen aligned).
    private func plane(_ p: CGPoint) -> CGPoint? {
        guard let m = mapping else { return nil }
        let r = imageRect
        guard r.width > 0 else { return nil }
        return CGPoint(x: (p.x - r.minX) / r.width * CGFloat(m.width),
                       y: (p.y - r.minY) / r.height * CGFloat(m.height))
    }

    private func screen(_ q: CGPoint) -> CGPoint {
        guard let m = mapping else { return .zero }
        let r = imageRect
        return CGPoint(x: r.minX + q.x / CGFloat(m.width) * r.width,
                       y: r.minY + q.y / CGFloat(m.height) * r.height)
    }

    private var pointsPerMM: CGFloat {
        guard let m = mapping, m.width > 0 else { return 1 }
        return imageRect.width / CGFloat(Double(m.width) * m.spacingH)
    }

    private func refreshOverlays() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let s = state, pane != nil else {
            crosshairLayer.path = nil; brushLayer.path = nil; lassoLayer.path = nil
            for l in referenceLayers { l.path = nil }
            return
        }
        if s.showCrosshair, let q = s.cursorPoint(in: paneIndex) {
            let c = screen(q)
            let path = UIBezierPath()
            let gap: CGFloat = 6, len: CGFloat = 16
            path.move(to: CGPoint(x: c.x - gap - len, y: c.y)); path.addLine(to: CGPoint(x: c.x - gap, y: c.y))
            path.move(to: CGPoint(x: c.x + gap, y: c.y)); path.addLine(to: CGPoint(x: c.x + gap + len, y: c.y))
            path.move(to: CGPoint(x: c.x, y: c.y - gap - len)); path.addLine(to: CGPoint(x: c.x, y: c.y - gap))
            path.move(to: CGPoint(x: c.x, y: c.y + gap)); path.addLine(to: CGPoint(x: c.x, y: c.y + gap + len))
            crosshairLayer.path = path.cgPath
        } else {
            crosshairLayer.path = nil
        }

        // Where the other series' current slices cut this one.
        let others = s.panes.map(\.id).filter { $0 != paneIndex }
        for (k, l) in referenceLayers.enumerated() {
            if s.showReferenceLines, k < others.count, let other = s.pane(others[k]),
               let (a, b) = s.referenceLine(in: paneIndex, from: other.id) {
                let path = UIBezierPath()
                path.move(to: screen(a)); path.addLine(to: screen(b))
                l.path = path.cgPath
                l.strokeColor = UIColor(other.tint).withAlphaComponent(0.7).cgColor
            } else {
                l.path = nil
            }
        }

        if s.lassoPane == paneIndex, s.lassoPoints.count > 1 {
            let path = UIBezierPath()
            path.move(to: screen(s.lassoPoints[0]))
            for q in s.lassoPoints.dropFirst() { path.addLine(to: screen(q)) }
            lassoLayer.path = path.cgPath
        } else {
            lassoLayer.path = nil
        }
        updateBrush()
    }

    private func updateBrush() {
        guard let s = state, let p = hoverPoint,
              s.tool == .paint || s.tool == .erase else {
            brushLayer.path = nil
            return
        }
        let r = CGFloat(s.radius(force: lastForce)) * pointsPerMM
        brushLayer.path = UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).cgPath
        brushLayer.strokeColor = (s.tool == .erase ? UIColor.systemPink : UIColor.white).withAlphaComponent(0.9).cgColor
    }

    private var lastForce: CGFloat?

    // MARK: Pencil

    private func isDrawingTouch(_ t: UITouch) -> Bool {
        #if targetEnvironment(simulator)
        // The simulator has no Pencil: SEGPAD_TOUCH_DRAWS=1 lets touches draw, for testing.
        if ProcessInfo.processInfo.environment["SEGPAD_TOUCH_DRAWS"] != nil { return true }
        #endif
        return t.type == .pencil
    }

    private func force(_ t: UITouch) -> CGFloat? {
        guard t.type == .pencil, t.maximumPossibleForce > 0 else { return nil }
        // A comfortable, medium press reaches the full brush size.
        return min(1, t.force / (t.maximumPossibleForce * 0.45))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let t = touches.first(where: isDrawingTouch), let s = state,
              let q = plane(t.location(in: self)) else { return }
        activeTouch = t
        lastForce = force(t)
        hoverPoint = t.location(in: self)
        s.beginStroke(paneIndex, at: q, force: lastForce)
        refreshOverlays()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t), let s = state else { return }
        for c in event?.coalescedTouches(for: t) ?? [t] {
            guard let q = plane(c.location(in: self)) else { continue }
            lastForce = force(c)
            s.continueStroke(at: q, force: lastForce)
        }
        hoverPoint = t.location(in: self)
        refreshOverlays()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        activeTouch = nil
        if t.type == .direct { hoverPoint = nil }
        state?.endStroke()
        refreshOverlays()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        activeTouch = nil
        hoverPoint = nil
        state?.cancelStroke()
        refreshOverlays()
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        state?.pencilDoubleTap()
    }

    // MARK: Finger gestures

    private func setUpGestures() {
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scrollPan.minimumNumberOfTouches = 1
        scrollPan.maximumNumberOfTouches = 1
        windowPress = UILongPressGestureRecognizer(target: self, action: #selector(handleWindow(_:)))
        windowPress.minimumPressDuration = 0.3
        windowPress.allowableMovement = 12
        doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.require(toFail: doubleTap)
        tap.require(toFail: windowPress)

        for g in [pinch, twoFingerPan, scrollPan, windowPress, doubleTap, tap] as [UIGestureRecognizer] {
            g.allowedTouchTypes = fingers
            g.delegate = self
            addGestureRecognizer(g)
        }

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        func pair(_ a: UIGestureRecognizer, _ b: UIGestureRecognizer) -> Bool {
            (g === a && other === b) || (g === b && other === a)
        }
        return pair(pinch, twoFingerPan) || pair(scrollPan, windowPress)
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        // A resting palm must not scroll or zoom while the Pencil is drawing.
        if activeTouch != nil { return false }
        if g === scrollPan { return windowStart == nil }
        return true
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard let p = pane, g.state == .began || g.state == .changed else { return }
        let vp = p.viewport
        let loc = g.location(in: self)
        let newZoom = min(max(vp.zoom * g.scale, 0.5), 60)
        let f = newZoom / vp.zoom
        g.scale = 1
        let b = CGPoint(x: bounds.midX, y: bounds.midY)
        // Keep the point under the fingers fixed.
        vp.pan = CGPoint(x: loc.x - (loc.x - b.x - vp.pan.x) * f - b.x,
                         y: loc.y - (loc.y - b.y - vp.pan.y) * f - b.y)
        vp.zoom = newZoom
        setNeedsDisplay()
    }

    @objc private func handleTwoFingerPan(_ g: UIPanGestureRecognizer) {
        guard let p = pane, g.state == .began || g.state == .changed else { return }
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let vp = p.viewport
        vp.pan.x += t.x
        vp.pan.y += t.y
        setNeedsDisplay()
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        guard let s = state, let m = mapping else { return }
        switch g.state {
        case .began:
            scrollRemainder = 0
        case .changed:
            let dy = g.translation(in: self).y
            g.setTranslation(.zero, in: self)
            // About one screen height scrolls through the whole stack, but never faster than 2 pt per slice.
            let perSlice = min(max(bounds.height * 1.1 / CGFloat(max(m.depth, 1)), 2), 14)
            scrollRemainder -= dy  // drag up = toward superior / anterior / left
            let steps = Int(scrollRemainder / perSlice)
            if steps != 0 {
                scrollRemainder -= CGFloat(steps) * perSlice
                s.scroll(paneIndex, by: steps)
            }
        default:
            break
        }
    }

    @objc private func handleWindow(_ g: UILongPressGestureRecognizer) {
        guard let s = state, let pn = pane else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            windowStart = (pn.windowWidth, pn.windowLevel, p)
            s.adjustingWindowPane = paneIndex
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .changed:
            guard let w0 = windowStart else { return }
            let k = s.windowSensitivity(paneIndex)
            s.setWindow(paneIndex, width: w0.width + Float(p.x - w0.point.x) * k * 2,
                        level: w0.level - Float(p.y - w0.point.y) * k)
        default:
            windowStart = nil
            s.adjustingWindowPane = nil
        }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard let s = state, let q = plane(g.location(in: self)) else { return }
        s.setCursor(paneIndex, plane: q)
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        state?.toggleMaximize(paneIndex)
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            hoverPoint = g.location(in: self)
        default:
            if activeTouch == nil { hoverPoint = nil }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateBrush()
        CATransaction.commit()
    }
}

/// SwiftUI wrapper.
struct SliceViewRepresentable: UIViewRepresentable {
    let state: AppState
    let paneIndex: Int

    func makeUIView(context: Context) -> SliceMTKView {
        SliceMTKView(state: state, paneIndex: paneIndex)
    }

    func updateUIView(_ view: SliceMTKView, context: Context) {
        view.setNeedsDisplay()
    }
}
