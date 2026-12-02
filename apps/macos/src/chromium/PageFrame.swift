import AppKit
import SwiftUI

private struct WindowSpaceBackground: View {
    @ObservedObject var model: ChromiumSidebarModel
    @ObservedObject var fade: SpaceSwipeFade
    var canvasSize: CGSize? = nil

    var body: some View {
        ZStack {
            SidebarBackground(theme: model.outgoingTheme,
                              style: model.isIncognito ? SpaceStyle() : model.outgoingSpace?.style ?? SpaceStyle(),
                              canvasSize: canvasSize)
            ForEach([CGFloat(-1), 1], id: \.self) { direction in
                ZStack {
                    if let neighbor = model.swipePage(in: direction) {
                        SidebarBackground(theme: neighbor.themeValue, style: neighbor.style, canvasSize: canvasSize)
                            .transition(.identity)
                    }
                }.opacity(min(1, max(0, direction * fade.offset / max(1, model.snapshot.panelWidth))))
            }
        }
    }
}

/// The hover panel has one rounded backdrop for the caption and sidebar.
struct SidebarBackdropView: View {
    @ObservedObject var model: ChromiumSidebarModel
    var canvasSize: CGSize? = nil
    @Environment(\.colorScheme) private var scheme

    // Matches the native host's extra room for the floating panel's shadow.
    static let shadowMargin: CGFloat = 24

    var body: some View {
        WindowSpaceBackground(model: model, fade: model.swipeFade, canvasSize: canvasSize)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(scheme == .dark ? Color.white.opacity(0.26) : Color.black.opacity(0.18), lineWidth: 0.5)
                    .padding(0.5)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.24), radius: 10, x: 4, y: 3)
            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
            .padding(Self.shadowMargin)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor final class SidebarBackdropHostingView: NSHostingView<SidebarBackdropView> {
    init(model: ChromiumSidebarModel) {
        super.init(rootView: SidebarBackdropView(model: model))
        sizingOptions = []
        if #available(macOS 13.3, *) { safeAreaRegions = [] }
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init(rootView: SidebarBackdropView) { fatalError() }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var safeAreaRect: NSRect { bounds }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setCanvasSize(_ size: CGSize) {
        if rootView.canvasSize != size { rootView.canvasSize = size }
    }
}

@_cdecl("BarkSwiftSidebarBackdropSetCanvasSize")
@MainActor func barkSwiftSidebarBackdropSetCanvasSize(_ handle: UnsafeMutableRawPointer, _ width: Double, _ height: Double) {
    Unmanaged<SidebarBackdropHostingView>.fromOpaque(handle).takeUnretainedValue()
        .setCanvasSize(CGSize(width: width, height: height))
}

@_cdecl("BarkSwiftSidebarBackdropDestroy")
@MainActor func barkSwiftSidebarBackdropDestroy(_ handle: UnsafeMutableRawPointer) {
    _ = Unmanaged<SidebarBackdropHostingView>.fromOpaque(handle).takeRetainedValue()
}

/// Geometry comes from Chromium after layout, including both split panes and
/// docked DevTools. The frame paints only space reserved by that layout.
@MainActor final class PageFrameGeometry: ObservableObject {
    struct Rect: Decodable, Equatable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }
    struct State: Decodable, Equatable {
        let bounds: Rect
        let panes: [Rect]
        var contentBounds: CGRect? { panes.map(\.cgRect).reduce(nil) { $0?.union($1) ?? $1 } }
    }
    @Published var state: State?

    func update(_ json: String) {
        guard let data = json.data(using: .utf8),
              let next = try? JSONDecoder().decode(State.self, from: data), next != state else { return }
        state = next
    }
}

/// One window-wide surface joins the docked sidebar and page frame without
/// restarting the gradient at their boundary. The even-odd cutouts leave web
/// surfaces transparent; Chromium's native WebView clips the page corners.
private struct PageFrameMask: Shape {
    let state: PageFrameGeometry.State
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        for pane in state.panes {
            path.addRoundedRect(in: pane.cgRect, cornerSize: CGSize(width: 10, height: 10))
        }
        return path
    }
}

struct PageFrameView: View {
    @ObservedObject var model: ChromiumSidebarModel
    @ObservedObject var geometry: PageFrameGeometry
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let state = geometry.state {
            ZStack(alignment: .topLeading) {
                WindowSpaceBackground(model: model, fade: model.swipeFade)
                ForEach(Array(state.panes.enumerated()), id: \.offset) { _, pane in
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(scheme == .dark ? 0.22 : 0.12))
                        .frame(width: pane.width, height: pane.height)
                        .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.12), radius: 3, y: 1)
                        .position(x: pane.x + pane.width / 2, y: pane.y + pane.height / 2)
                }
            }
            .mask(PageFrameMask(state: state).fill(style: FillStyle(eoFill: true)))
            .overlay(alignment: .topLeading) {
                if model.activeTabLoading {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(state.panes.enumerated()), id: \.offset) { _, pane in
                            PageLoadingLine()
                                .frame(width: pane.width, height: pane.height)
                                .position(x: pane.x + pane.width / 2, y: pane.y + pane.height / 2)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: model.activeTabLoading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// A thin line on the page's top edge while the active tab loads: a soft
/// pulse with a highlight sweeping across. It follows the page's rounded
/// corners. Reduce Motion keeps only a slow pulse.
///
/// Core Animation runs it in the render server. A per-frame SwiftUI timeline
/// here re-rendered on the main thread, which also delivers the page's scroll
/// events, for as long as a page loaded.
private struct PageLoadingLine: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeNSView(context: Context) -> PageLoadingLineView { PageLoadingLineView() }
    func updateNSView(_ view: PageLoadingLineView, context: Context) { view.reduceMotion = reduceMotion }
}

@MainActor final class PageLoadingLineView: NSView {
    private static let thickness: CGFloat = 2
    private static let radius: CGFloat = 10
    private static let sweep: CFTimeInterval = 1.3
    private let strip = CALayer()
    private let stripMask = CAShapeLayer()
    private let base = CALayer()
    private let highlight = CAGradientLayer()
    private var configured: (size: CGSize, dark: Bool, reduceMotion: Bool)?
    var reduceMotion = false { didSet { if reduceMotion != oldValue { needsLayout = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        strip.mask = stripMask
        highlight.startPoint = CGPoint(x: 0, y: 0.5)
        highlight.endPoint = CGPoint(x: 1, y: 0.5)
        strip.addSublayer(base)
        strip.addSublayer(highlight)
        layer?.addSublayer(strip)
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = bounds.size
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if let configured, configured.size == size, configured.dark == dark, configured.reduceMotion == reduceMotion { return }
        configured = (size, dark, reduceMotion)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let thickness = Self.thickness
        // Sublayer coordinates follow the backing layer's flipping.
        let flipped = layer?.isGeometryFlipped == true
        strip.frame = CGRect(x: 0, y: flipped ? 0 : size.height - thickness, width: size.width, height: thickness)
        // Clip the strip to the page's rounded top corners.
        let page = CGRect(x: 0, y: flipped ? 0 : thickness - size.height, width: size.width, height: size.height)
        let radius = min(Self.radius, size.width / 2, size.height / 2)
        stripMask.path = radius > 0 ? CGPath(roundedRect: page, cornerWidth: radius, cornerHeight: radius, transform: nil) : nil
        let tint: NSColor = dark ? .white : .black
        let low = Float(dark ? 0.16 : 0.12)
        base.frame = strip.bounds
        base.backgroundColor = tint.cgColor
        base.opacity = low
        base.removeAllAnimations()
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = low
        pulse.toValue = low + 0.14
        pulse.duration = (reduceMotion ? 1.6 : 1.1) / 2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        base.add(pulse, forKey: "pulse")
        highlight.removeAllAnimations()
        highlight.isHidden = reduceMotion
        guard !reduceMotion, size.width > 0 else { return }
        let width = max(80, size.width * 0.3)
        highlight.colors = [NSColor.clear.cgColor, tint.withAlphaComponent(dark ? 0.7 : 0.55).cgColor, NSColor.clear.cgColor]
        highlight.bounds = CGRect(x: 0, y: 0, width: width, height: thickness)
        highlight.position = CGPoint(x: -width / 2, y: thickness / 2)
        let travel = CABasicAnimation(keyPath: "position.x")
        travel.fromValue = -width / 2
        travel.toValue = size.width + width / 2
        travel.duration = Self.sweep
        travel.repeatCount = .infinity
        highlight.add(travel, forKey: "sweep")
    }
}

@MainActor final class PageFrameHostingView: NSHostingView<PageFrameView> {
    let geometry = PageFrameGeometry()
    init(model: ChromiumSidebarModel) {
        super.init(rootView: PageFrameView(model: model, geometry: geometry))
        sizingOptions = []
        if #available(macOS 13.3, *) { safeAreaRegions = [] }
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init(rootView: PageFrameView) { fatalError() }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func pageRect(in window: NSWindow) -> NSRect? {
        func find(_ view: NSView) -> PageFrameHostingView? {
            if let frame = view as? PageFrameHostingView { return frame }
            for child in view.subviews { if let frame = find(child) { return frame } }
            return nil
        }
        guard let frame = window.contentView.flatMap(find), !frame.isHidden,
              let bounds = frame.geometry.state?.contentBounds else { return nil }
        return window.convertToScreen(frame.convert(bounds, to: nil))
    }
}

@_cdecl("BarkSwiftPageFrameUpdate")
@MainActor func barkSwiftPageFrameUpdate(_ handle: UnsafeMutableRawPointer, _ json: UnsafePointer<CChar>) {
    Unmanaged<PageFrameHostingView>.fromOpaque(handle).takeUnretainedValue().geometry.update(String(cString: json))
}

@_cdecl("BarkSwiftPageFrameDestroy")
@MainActor func barkSwiftPageFrameDestroy(_ handle: UnsafeMutableRawPointer) {
    _ = Unmanaged<PageFrameHostingView>.fromOpaque(handle).takeRetainedValue()
}
