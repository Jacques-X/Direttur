import AppKit
import SwiftUI

/// A brief message in the lower middle of the display under the pointer, like the volume display:
/// "Paused", "Window pinned", "This window can't be resized". It ignores clicks, never takes focus,
/// springs in, and shrinks away after a moment; a new message replaces the current one's text in place,
/// in the same capsule.
/// Safe to call from any thread: the work always happens on the main actor.
final class Toast: @unchecked Sendable {

    static let shared = Toast()

    /// Whether messages are shown (General › "Show brief on-screen messages").
    var isEnabled: @MainActor () -> Bool = { PreferencesStore.shared.config.general.showToasts }

    private var panel: NSPanel?
    private var model: ToastModel?
    private var hideWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?

    private static let visibleFor: TimeInterval = 0.9
    /// The window is larger than the message, so the message can grow and cast its shadow inside it.
    private static let canvas = CGSize(width: 640, height: 120)

    /// - Parameter symbol: an SF Symbol name shown before the text.
    func show(_ text: String, symbol: String? = nil) {
        Task { @MainActor in self.present(text, symbol: symbol) }
    }

    @MainActor
    private func present(_ text: String, symbol: String?) {
        guard isEnabled() else { return }
        let (panel, model) = ensurePanel()

        // A quarter of the way up the display under the pointer.
        let mouse = NSEvent.mouseLocation
        let screen = ScreenHelper.screen(containing: mouse) ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let size = Self.canvas
        let frame = CGRect(x: area.midX - size.width / 2, y: area.minY + area.height * 0.22 - size.height / 2 + 22,
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }

        hideWork?.cancel()
        orderOutWork?.cancel()
        panel.orderFrontRegardless()
        // A message that replaces another changes the text inside the same capsule, which resizes to fit.
        withAnimation(model.message == nil ? Motion.open : Motion.resize) {
            model.message = ToastModel.Message(text: text, symbol: symbol)
        }

        let work = DispatchWorkItem { [weak self] in
            withAnimation(Motion.close) { model.message = nil }
            let orderOut = DispatchWorkItem { panel.orderOut(nil) }
            self?.orderOutWork = orderOut
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.settleTime, execute: orderOut)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleFor, execute: work)
    }

    @MainActor
    private func ensurePanel() -> (NSPanel, ToastModel) {
        if let panel, let model { return (panel, model) }
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.canvas),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The message draws its own shadow, which follows it as it grows and shrinks.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let model = ToastModel()
        let host = StableHostingView(rootView: ToastView(model: model))
        host.sizingOptions = []
        // Inside a plain container, not as the content view, so SwiftUI never manages the window's size
        // (the same layout loop that crashed the shelf).
        let container = NSView(frame: CGRect(origin: .zero, size: Self.canvas))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        self.panel = panel
        self.model = model
        return (panel, model)
    }
}

final class ToastModel: ObservableObject {
    struct Message: Equatable {
        let id = UUID()
        let text: String
        let symbol: String?
    }

    @Published var message: Message?
}

/// A Liquid Glass capsule, or the HUD material with a shadow where glass is not available.
private struct ToastSurface: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if LiquidGlass.isAvailable {
            content.glassSurface(in: Capsule())
        } else {
            content
                .background(
                    VisualEffectView(material: .hudWindow, blending: .behindWindow, state: .active)
                        .clipShape(Capsule())
                )
                .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
        }
    }
}

struct ToastView: View {
    @ObservedObject var model: ToastModel

    var body: some View {
        ZStack {
            if let message = model.message {
                // The capsule stays while messages replace each other; only the label crossfades.
                // Its own transitions play when the first message arrives and the last one leaves.
                ZStack {
                    HStack(spacing: 8) {
                        if let symbol = message.symbol {
                            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                        }
                        Text(message.text)
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                    }
                    .id(message.id)
                    .transition(.opacity)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .modifier(ToastSurface())
                .transition(.asymmetric(
                    insertion: Motion.transition(.scale(scale: 0.86).combined(with: .opacity)),
                    removal: Motion.transition(.scale(scale: 0.94).combined(with: .opacity))
                ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
