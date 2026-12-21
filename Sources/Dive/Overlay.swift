import AppKit
import SwiftUI

/// The on-screen layer for the video: a pill at the bottom centre (live transcript, then the current
/// step's narration, a step counter and elapsed time, then how the run ended), a ripple where each click
/// lands, and while the agent is in control a soft glow around the screen edge and Dive's own pointer
/// (the logo's triangle) in place of the system one.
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

struct OverlayView: View {
    let model: AppModel

    /// The agent is in control: show the edge glow (not while you speak, when it is paused).
    private var inControl: Bool { model.isRunning && !model.isListening }

    private var showsPill: Bool {
        model.isRunning || model.agentState != .idle || model.notice != nil
    }

    var body: some View {
        ZStack {
            if inControl {
                EdgeGlow().transition(.opacity)
            }

            // Ripple points are global screen points; on the main display they equal view coordinates.
            ForEach(model.ripples) { ripple in
                RippleView().position(ripple.point)
            }

            if inControl {
                AgentPointer(presses: model.pointerPresses)
            }

            VStack {
                Spacer()
                if showsPill {
                    pill
                        .frame(maxWidth: 640)  // after the background: the capsule hugs short text, long text wraps
                        .transition(.opacity.combined(with: .offset(y: 12)))
                }
            }
            .padding(.bottom, 96)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.2), value: showsPill)
        .animation(.easeOut(duration: 0.4), value: inControl)
        .environment(\.colorScheme, .dark)

    }

    // MARK: - Pill

    private var pill: some View {
        HStack(spacing: 12) {
            icon.frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(model.notice != nil ? 3 : 2)
                    .truncationMode(.head)  // a long live transcript keeps its newest words
                if model.isRunning && !model.isListening, let started = model.runStarted {
                    TimelineView(.periodic(from: started, by: 1)) { context in
                        Text("Step \(max(model.step, 1)) of \(model.settings.maxSteps) · \(elapsed(since: started, now: context.date))")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .fixedSize(horizontal: false, vertical: true)
        // Solid and dark rather than a blur material: a material in a non-activating panel renders as
        // flat light grey over bright windows, and the text must read on any screen.
        .background(Color(white: 0.11), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
        .animation(.easeOut(duration: 0.15), value: headline)
    }

    /// One line saying what is happening, in this order: speaking, running, just finished.
    private var headline: String {
        if model.isListening { return model.transcript.isEmpty ? "Listening…" : model.transcript }
        if model.isRunning || model.agentState != .idle { return model.narration ?? "Thinking…" }
        return model.notice?.text ?? ""
    }

    @ViewBuilder private var icon: some View {
        if model.isListening {
            Image(systemName: "mic.fill").foregroundStyle(accent)
        } else if model.isRunning || model.agentState != .idle {
            if model.agentState == .acting {
                Image(systemName: "cursorarrow.rays").foregroundStyle(accent)
            } else {
                ProgressView().controlSize(.small)
            }
        } else if let notice = model.notice {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.isError ? Color.orange : accent)
        }
    }

    private func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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
    /// The agent's mouse presses so far: each new one presses the pointer.
    let presses: Int
    /// The tip pressed to the screen: the body tilts up toward the viewer about the tip, then settles.
    @State private var pressed = false

    /// The logo's triangle in its 100-unit box (see assets/logo); the first corner is the tip.
    private static let tip = CGPoint(x: 24, y: 22)
    private static let corners = [tip, CGPoint(x: 80, y: 50), CGPoint(x: 50, y: 80)]
    /// Points per logo unit: about the size of the system arrow.
    private static let scale = 0.36

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation) { _ in
                // Global coordinates, bottom-left origin; the panel covers the main display from (0, 0).
                let location = NSEvent.mouseLocation
                let point = CGPoint(x: location.x, y: geometry.size.height - location.y)
                shape
                    // Tilted in depth about a line through the tip, across the tip-to-body direction
                    // (down-right), so the tip stays put and the body lifts toward the viewer.
                    .rotation3DEffect(.degrees(pressed ? 30 : 0), axis: (x: 1, y: -1, z: 0),
                                      anchor: UnitPoint(x: Self.tip.x / 100, y: Self.tip.y / 100), perspective: 1)
                    .offset(x: point.x - Self.tip.x * Self.scale, y: point.y - Self.tip.y * Self.scale)
            }
        }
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
