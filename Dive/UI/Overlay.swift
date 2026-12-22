import AppKit
import SwiftUI

/// The on-screen layer for the video, split by who has the mouse:
/// - Conversation (listening and the final answer/error notice) sits in a calm pill at the bottom
///   centre while you have control.
/// - Work (thinking and step narration) sits in a compact single-line pill tucked cleanly off the
///   back edge of Dive's own pointer (the logo's triangle), alongside click ripples and a soft glow.
///
/// It is one transparent, click-through panel covering the main display. Screen captures leave out
/// every window of our app (see ScreenCapture), so the model never sees it.
@MainActor
final class OverlayController {
    private let panel: NSPanel

    init(model: AppModel) {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true  // clicks, ours and the user's, go through to the apps below
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)  // AppKit-backed controls (the spinner) follow this, not SwiftUI's colorScheme

        let hosting = NSHostingView(rootView: OverlayView(model: model))
        hosting.sizingOptions = []  // the panel is sized to the screen; the view must not resize it
        panel.contentView = hosting

        place()
        panel.orderFrontRegardless()

        // Follow display changes (resolution, arrangement, main display).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
    }

    /// Covers the main display, the one the agent captures and acts on.
    /// `NSScreen.screens.first` is the display with the menu bar, whose frame starts at (0, 0).
    private func place() {
        guard let screen = NSScreen.screens.first else { return }
        panel.setFrame(screen.frame, display: true)
    }
}

/// Sky blue, the one accent colour: the light shade inside the dark pill, the deeper one for the
/// glow and ripples, which sit on top of (mostly light) app windows.
private let accent = Color(red: 0x38 / 255, green: 0xbd / 255, blue: 0xf8 / 255)
private let accentOnScreen = Color(red: 0x0e / 255, green: 0xa5 / 255, blue: 0xe9 / 255)

/// Computes where the compact working pill sits next to Dive's pointer, aligned along its 45°
/// diagonal back edge and kept inside the display bounds. All coordinates use top-left-origin points.
enum PillPlacement {
    static let maxWidth: CGFloat = 280
    /// Symmetric diagonal offset from the pointer tip so the pill's rounded top-left corner sits
    /// equidistant from both legs of Dive's triangle, with clean air gap even during the click tilt.
    static let offsetX: CGFloat = 24
    static let belowOffsetY: CGFloat = 24
    /// Extra downward clearance when horizontal clamping slides the pill underneath the pointer's
    /// bottom wing (which reaches ~25 pt below the tip).
    static let clampedExtraY: CGFloat = 6
    /// Gap above the pointer tip when flipped upward near the bottom edge of the display.
    static let aboveGapY: CGFloat = 10
    /// Minimum breathing room from the edges of the display.
    static let margin: CGFloat = 16

    static func origin(pointer: CGPoint, pillSize: CGSize, bounds: CGSize) -> CGPoint {
        let idealX = pointer.x + offsetX
        let maxX = max(margin, bounds.width - margin - pillSize.width)
        let x = min(max(idealX, margin), maxX)

        // Smoothly step down as right-edge clamping slides the pill under the pointer's bottom leg.
        let underPointer = min(max((idealX - x) / clampedExtraY, 0), 1)
        let belowY = pointer.y + belowOffsetY + underPointer * clampedExtraY

        let maxY = max(margin, bounds.height - margin - pillSize.height)
        let y: CGFloat
        if belowY + pillSize.height <= bounds.height - margin {
            y = min(max(belowY, margin), maxY)
        } else {
            let aboveY = pointer.y - aboveGapY - pillSize.height
            y = min(max(aboveY, margin), maxY)
        }
        return CGPoint(x: x, y: y)
    }
}

struct OverlayView: View {
    let model: AppModel
    @State private var pointerPillSize = CGSize(width: 30, height: 28)

    var body: some View {
        let mode = model.overlayMode
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ZStack {
                    if mode.inControl {
                        EdgeGlow().transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeOut(duration: 0.4), value: mode.inControl)

                // Ripple points are global screen points; on the main display they equal view coordinates.
                ForEach(model.ripples) { ripple in
                    RippleView().position(ripple.point)
                }

                // Ticks only while Dive is working; paused while idle, listening or showing a notice.
                TimelineView(.animation(paused: !mode.isWorking)) { _ in
                    let pointer = Self.pointerLocation(in: geometry.size)
                    let origin = PillPlacement.origin(pointer: pointer, pillSize: pointerPillSize, bounds: geometry.size)

                    ZStack(alignment: .topLeading) {
                        if case .working(let narration, let acting, _) = mode {
                            pointerPill(narration: narration, acting: acting)
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { pointerPillSize = $0 }
                                .frame(maxWidth: PillPlacement.maxWidth, alignment: .topLeading)
                                .offset(x: origin.x, y: origin.y)
                                .transition(.opacity)
                        }

                        if mode.inControl {
                            AgentPointer(point: pointer, presses: model.pointerPresses)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .animation(.easeOut(duration: 0.2), value: mode.isWorking)
                }

                // Conversation (you speaking, or Dive telling you how a run ended) stays at bottom centre.
                VStack {
                    Spacer()
                    if mode.isConversation {
                        conversationPill(for: mode)
                            .frame(maxWidth: 640)  // after the background: the capsule hugs short text, long text wraps
                            // Fades in place: sliding while the last words arrived showed old and new text
                            // apart. It stays a moment first, so the finished request can be read.
                            .transition(.asymmetric(
                                insertion: .opacity,
                                removal: .opacity.animation(.easeOut(duration: 0.25).delay(0.7))))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, 96)
                .animation(.easeOut(duration: 0.2), value: mode.isConversation)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .environment(\.colorScheme, .dark)
    }

    /// Global pointer location converted to the panel's top-left-origin display coordinates.
    private static func pointerLocation(in size: CGSize) -> CGPoint {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: size.height - location.y)
    }

    // MARK: - Pointer pill (working)

    private func pointerPill(narration: String?, acting: Bool) -> some View {
        HStack(spacing: 6) {
            Group {
                if acting {
                    Image(systemName: "cursorarrow.rays").font(.system(size: 13)).foregroundStyle(accent)
                } else {
                    ProgressView().controlSize(.small).scaleEffect(0.82)
                }
            }
            .frame(width: 16, height: 16)
            if let narration {
                Text(narration)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, narration == nil ? 7 : 12)
        .padding(.vertical, 6)
        .fixedSize(horizontal: false, vertical: true)
        // Solid elevated dark surface with a crisp rim rather than a blur material: a material in a
        // non-activating panel renders flat grey over bright windows, while too dark a surface fades
        // into dark-mode windows.
        .background(Color(white: 0.17), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        .animation(.easeOut(duration: 0.15), value: narration)
    }

    // MARK: - Conversation pill (listening / notice)

    private func conversationPill(for mode: AppModel.OverlayMode) -> some View {
        let headline = self.conversationHeadline(for: mode)
        let isNotice: Bool = if case .notice = mode { true } else { false }
        let isListening: Bool = if case .listening = mode { true } else { false }
        return HStack(spacing: 12) {
            conversationIcon(for: mode).frame(width: 20, height: 20)
            Text(headline)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(isNotice ? 3 : 2)
                .truncationMode(isListening ? .head : .tail)  // a long live transcript keeps its newest words
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(white: 0.17), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.30), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
        // New words appear at once: animating them cross-fades two versions of the text on top of each other.
        .animation(nil, value: headline)
    }

    private func conversationHeadline(for mode: AppModel.OverlayMode) -> String {
        switch mode {
        case .listening(let transcript): transcript.isEmpty ? "Listening…" : transcript
        case .notice(let notice): notice.text
        case .idle, .working: ""
        }
    }

    @ViewBuilder private func conversationIcon(for mode: AppModel.OverlayMode) -> some View {
        switch mode {
        case .listening:
            Image(systemName: "mic.fill").foregroundStyle(accent)
        case .notice(let notice):
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill"
                                             : notice.isHint ? "mic.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.isError ? Color.orange : accent)
        case .idle, .working:
            EmptyView()
        }
    }
}

/// A ring that grows and fades where a click lands. Sized and timed to read on video, not just on
/// screen: about 1 s long and up to about 160 pt across, with a white edge so it shows on both light
/// and dark windows. It grows quickly and fades late, so it stays visible for most of its second.
private struct RippleView: View {
    static let duration = 1.0
    @State private var expanded = false
    @State private var faded = false

    var body: some View {
        ZStack {
            // The white ring sits under the accent ring and is wider, so it shows as a thin edge on each side.
            Circle().strokeBorder(.white.opacity(0.9), lineWidth: 8)
            Circle().strokeBorder(accentOnScreen, lineWidth: 5).padding(1.5)
        }
        .frame(width: 120, height: 120)
        .scaleEffect(expanded ? 1.35 : 0.25)
        .opacity(faded ? 0 : 1)
        .overlay {
            Circle()
                .fill(accentOnScreen)
                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                .frame(width: 14, height: 14)
                .opacity(faded ? 0 : 1)
        }
        .onAppear {
            withAnimation(.easeOut(duration: Self.duration)) { expanded = true }
            withAnimation(.easeIn(duration: Self.duration)) { faded = true }
        }
    }
}

/// A soft, slowly breathing accent glow along the screen edges.
private struct EdgeGlow: View {
    var body: some View {
        Rectangle()
            .strokeBorder(accentOnScreen, lineWidth: 10)
            .blur(radius: 14)
            .phaseAnimator([0.6, 1]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 1.6)
            }
            .ignoresSafeArea()
    }
}

/// Dive's pointer while the agent is in control: the logo's triangle, in the accent colour with a
/// white edge like the system arrow's, tip at the pointer's hotspot. It follows the real pointer every
/// frame, so it moves with the agent's glides and with the user's hand alike, and tells at a glance
/// that the app has the mouse.
private struct AgentPointer: View {
    /// Current pointer position in the overlay's top-left-origin display coordinates.
    let point: CGPoint
    /// The agent's mouse presses so far: each new one presses the pointer.
    let presses: Int
    /// The tip pressed to the screen: the body tilts up toward the viewer about the tip, then settles.
    @State private var pressed = false

    /// The logo's triangle in its 100-unit box (see Resources/dive-mark.svg); the first corner is the tip.
    private static let tip = CGPoint(x: 24, y: 22)
    private static let corners = [tip, CGPoint(x: 80, y: 50), CGPoint(x: 50, y: 80)]
    /// Points per logo unit: about the size of the system arrow.
    private static let scale = 0.36

    var body: some View {
        shape
            // Tilted in depth about a line through the tip, across the tip-to-body direction
            // (down-right), so the tip stays put and the body lifts toward the viewer.
            .rotation3DEffect(.degrees(pressed ? 30 : 0), axis: (x: 1, y: -1, z: 0),
                              anchor: UnitPoint(x: Self.tip.x / 100, y: Self.tip.y / 100), perspective: 1)
            .offset(x: point.x - Self.tip.x * Self.scale, y: point.y - Self.tip.y * Self.scale)
        // A click brings the system pointer back on top of ours, so it's hidden again every frame
        // (a hide costs about 20 µs) as well as right after each of the agent's button events.
        .task {
            while !Task.isCancelled {
                SystemPointer.hide()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        .onDisappear { SystemPointer.show() }
        .onChange(of: presses) {
            // Down fast, held a moment, back up with a little spring: under half a second in all.
            withAnimation(.easeOut(duration: 0.08)) { pressed = true }
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation(.spring(duration: 0.3, bounce: 0.35)) { pressed = false }
            }
        }
    }

    private var shape: some View {
        let triangle = Path { path in
            path.addLines(Self.corners.map { CGPoint(x: $0.x * Self.scale, y: $0.y * Self.scale) })
            path.closeSubpath()
        }
        // Rounded corners come from a round-joined stroke, as in the logo; merged with the fill into one
        // outline, so no seam shows where the two meet.
        let stroke = triangle.cgPath.copy(strokingWithWidth: 14 * Self.scale, lineCap: .round, lineJoin: .round, miterLimit: 10)
        let rounded = Path(triangle.cgPath.union(stroke))
        return ZStack {
            rounded.stroke(.white, lineWidth: 3)
            rounded.fill(accentOnScreen)
        }
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        .frame(width: 100 * Self.scale, height: 100 * Self.scale, alignment: .topLeading)
    }
}

/// Hides and shows the system pointer from Dive, which is never the active app while the agent works.
/// The system pointer is drawn above every window, so Dive's own shows only with it hidden.
///
/// macOS lets only the active app hide the pointer, unless its connection to the window server sets
/// "SetsCursorInBackground" -- private, but unchanged for well over a decade and what pointer-hiding
/// utilities rely on. If the window server refuses it, hiding does nothing and the system arrow
/// simply shows on top of ours. A crash can't leave the pointer hidden: it reappears when the process ends.
@MainActor
enum SystemPointer {
    /// Hides not yet undone. The window server counts them, and a click shows the pointer again
    /// without resetting the count, so `hide` is called again and again and `show` undoes them all
    /// (thousands in a long run: about 50 ms).
    private static var hides = 0
    private static let allowedInBackground: Bool = {
        let connection = _CGSDefaultConnection()
        return CGSSetConnectionProperty(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()

    static func hide() {
        guard allowedInBackground else { return }
        _ = CGDisplayHideCursor(CGMainDisplayID())
        hides += 1
    }

    static func show() {
        for _ in 0..<hides { _ = CGDisplayShowCursor(CGMainDisplayID()) }
        hides = 0
    }
}

@_silgen_name("_CGSDefaultConnection") private func _CGSDefaultConnection() -> UInt32
@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(_ connection: UInt32, _ target: UInt32, _ key: CFString, _ value: CFTypeRef) -> Int32
