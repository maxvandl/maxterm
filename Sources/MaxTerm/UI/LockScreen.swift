import SwiftUI
import AppKit

// MARK: - Lock screen

/// While locked, swallows every key press in the app except Return/Enter (the Unlock button) and ⌘Q,
/// so nothing can be typed into a shell or triggered through menu shortcuts under the overlay.
struct LockKeyMonitor: NSViewRepresentable {
    let store: SessionStore

    final class Coordinator {
        var monitor: Any?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak store] event in
            guard let store, store.locked else { return event }
            return Self.allowedWhileLocked(event) ? event : nil
        }
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func allowedWhileLocked(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if mods.isEmpty, event.keyCode == 36 || event.keyCode == 76 { return true }        // Return, keypad Enter
        return mods == .command && event.charactersIgnoringModifiers?.lowercased() == "q"
    }
}

struct LockOverlay: View {
    @EnvironmentObject var store: SessionStore

    var body: some View {
        ZStack {
            Theme.bg
            VStack(spacing: 14) {
                Image(systemName: "lock.fill").font(.system(size: 36)).foregroundStyle(Theme.muted)
                Text("Screen locked").font(Theme.font(14)).foregroundStyle(Theme.fg)
                Button("Unlock") { store.unlock() }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { store.unlock() }
    }
}
