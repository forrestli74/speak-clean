import AppKit
import SwiftUI

/// Pure state machine driving a press-to-record shortcut capture gesture.
/// Separated from SwiftUI / `NSEvent` monitors so every interaction
/// (single modifier tap, modifier+modifier chord, modifier+key combo,
/// bare alphanumeric rejection, reserved system shortcut rejection,
/// duplicate rejection, Escape cancel, and post-key modifier release guard)
/// is unit-testable.
struct ShortcutCaptureSession: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case none
        case cancelled
        case committed(Shortcut)
        case rejected(ShortcutValidationError)
    }

    /// Peak modifiers observed in the current press gesture.
    private(set) var peakModifiers: Set<ModifierKey> = []
    /// Non-modifier key pressed during the current gesture (waiting for release).
    private(set) var capturedKey: ShortcutKey?
    /// Last validation error, cleared as soon as the user begins a new press.
    private(set) var error: ShortcutValidationError?
    /// After a non-modifier key or mouse button finishes a gesture while modifiers
    /// are still held, ignore trailing modifier releases until all modifiers are up
    /// so releasing `Left Cmd` after `Left Cmd + S` doesn't commit `[Left Cmd]`.
    private var waitingForAllModifiersRelease = false

    /// Keycap labels to preview live inside the recorder box while keys are held.
    var livePreviewLabels: [String] {
        guard !peakModifiers.isEmpty || capturedKey != nil else { return [] }
        return Shortcut(modifiers: Array(peakModifiers), key: capturedKey).keycapLabels
    }

    mutating func reset(clearError: Bool = true) {
        peakModifiers = []
        capturedKey = nil
        waitingForAllModifiersRelease = false
        if clearError {
            error = nil
        }
    }

    /// Process a `.flagsChanged` event during capture.
    mutating func handleFlagsChanged(
        modifierFlags: NSEvent.ModifierFlags,
        existingShortcuts: [Shortcut]
    ) -> Outcome {
        let held = ModifierKey.activeModifiers(from: modifierFlags)

        if waitingForAllModifiersRelease {
            if held.isEmpty {
                waitingForAllModifiersRelease = false
            }
            return .none
        }

        // If a regular key was already pressed in this gesture, wait for its keyUp
        // rather than treating modifier release as a modifier-only shortcut.
        if capturedKey != nil {
            return .none
        }

        if !held.isEmpty {
            error = nil
            peakModifiers.formUnion(held)
            return .none
        }

        // All modifiers released — finalize modifier-only shortcut if any were held.
        guard !peakModifiers.isEmpty else { return .none }
        let candidate = Shortcut(modifiers: Array(peakModifiers), key: nil)
        peakModifiers = []
        return validate(candidate, against: existingShortcuts)
    }

    /// Process a `.keyDown` event during capture.
    mutating func handleKeyDown(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        isRepeat: Bool
    ) -> Outcome {
        guard !isRepeat else { return .none }

        let key = ShortcutKey.key(keyCode)
        // Only strip implicit `.function` if `.fn` wasn't already explicitly pressed
        // before this keyDown (so `Fn + F5` still preserves `Fn`, while bare `F5` doesn't).
        let explicitFnHeld = peakModifiers.contains(.fn)
        let ignoreFn = key.setsImplicitFnFlag && !explicitFnHeld
        let held = ModifierKey.activeModifiers(from: modifierFlags, ignoreImplicitFn: ignoreFn)

        // Plain Escape cancels recording.
        if keyCode == 53 && held.isEmpty && peakModifiers.isEmpty {
            reset()
            return .cancelled
        }

        error = nil
        waitingForAllModifiersRelease = false
        // Preserve exact modifiers held at the moment the key is struck.
        peakModifiers = held
        capturedKey = key
        return .none
    }

    /// Process a `.keyUp` event during capture.
    mutating func handleKeyUp(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        existingShortcuts: [Shortcut]
    ) -> Outcome {
        guard capturedKey == .key(keyCode) else { return .none }
        let candidate = Shortcut(modifiers: Array(peakModifiers), key: capturedKey)
        peakModifiers = []
        capturedKey = nil

        let stillHeld = ModifierKey.activeModifiers(from: modifierFlags)
        if !stillHeld.isEmpty {
            waitingForAllModifiersRelease = true
        }

        return validate(candidate, against: existingShortcuts)
    }

    /// Process an `.otherMouseDown` event (middle / side mouse buttons) during capture.
    mutating func handleOtherMouseDown(
        buttonNumber: Int,
        modifierFlags: NSEvent.ModifierFlags,
        existingShortcuts: [Shortcut]
    ) -> Outcome {
        guard buttonNumber >= 2 else { return .none }

        let held = ModifierKey.activeModifiers(from: modifierFlags)
        let candidate = Shortcut(modifiers: Array(held), key: .mouseButton(buttonNumber))
        peakModifiers = []
        capturedKey = nil
        if !held.isEmpty {
            waitingForAllModifiersRelease = true
        }

        return validate(candidate, against: existingShortcuts)
    }

    private mutating func validate(
        _ candidate: Shortcut,
        against existing: [Shortcut]
    ) -> Outcome {
        if let validationError = candidate.validate(against: existing) {
            error = validationError
            return .rejected(validationError)
        }
        error = nil
        return .committed(candidate)
    }
}

// MARK: - Keycap Pill

/// Single rounded key badge (e.g. `Fn`, `Left Cmd`, `Left Option`, `Space`).
struct KeycapPill: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
            )
    }
}

// MARK: - Recorder Field

/// Click-and-press shortcut capture control.
///
/// - Idle: renders the current shortcut as keycap pills; hover shows
///   `"Change shortcut"`; clicking enters capture mode.
/// - Recording: highlights border, previews held keys live as keycap pills,
///   swallows all keyboard & extra mouse events via a temporary local
///   `NSEvent` monitor, validates on release (alphanumeric-only, reserved
///   system shortcuts, duplicates), and provides a `↺` button (and `Esc`)
///   to cancel.
@MainActor
struct ShortcutRecorderField: View {
    /// Current saved shortcut, or `nil` while recording a freshly added slot.
    let shortcut: Shortcut?
    /// Other shortcuts already configured (for duplicate detection).
    let otherShortcuts: [Shortcut]
    /// Whether this recorder field is currently capturing input.
    let isRecording: Bool
    /// Whether a remove (`×`) button should be shown when idle.
    let canRemove: Bool
    /// Invoked when the user clicks the idle box to start recording.
    let onStartRecording: () -> Void
    /// Invoked when a valid shortcut is captured.
    let onCommit: (Shortcut) -> Void
    /// Invoked when recording is cancelled (`Esc`, `↺`, or resign focus).
    let onCancel: () -> Void
    /// Invoked when the user removes this shortcut slot.
    let onRemove: () -> Void

    @State private var session = ShortcutCaptureSession()
    @State private var isHovering = false
    @State private var localMonitor: Any?

    private var displayedLabels: [String] {
        if isRecording {
            return session.livePreviewLabels
        }
        return shortcut?.keycapLabels ?? []
    }

    private var borderColor: Color {
        if isRecording {
            return session.error != nil ? .red : Color.primary.opacity(0.65)
        }
        return isHovering ? Color.primary.opacity(0.35) : Color.primary.opacity(0.18)
    }

    private var borderWidth: CGFloat {
        isRecording ? 1.5 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if displayedLabels.isEmpty {
                    Text("Press key or mouse button")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 5) {
                        ForEach(Array(displayedLabels.enumerated()), id: \.offset) { _, label in
                            KeycapPill(label: label)
                        }
                    }
                }

                Spacer(minLength: 4)

                if !isRecording && canRemove && isHovering {
                    Button {
                        onRemove()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Remove shortcut")
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onTapGesture {
                if !isRecording {
                    onStartRecording()
                }
            }
            .onHover { hovering in
                guard hovering != isHovering else { return }
                isHovering = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .help(isRecording ? "Press a shortcut, or Esc to cancel" : "Change shortcut")

            if isRecording {
                HStack(alignment: .top, spacing: 8) {
                    if let error = session.error {
                        Text(error.message)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button {
                        onCancel()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Cancel")
                }
            }
        }
        .onChange(of: isRecording) { _, recording in
            if recording {
                startCaptureMonitor()
            } else {
                stopCaptureMonitor()
            }
        }
        .onAppear {
            if isRecording {
                startCaptureMonitor()
            }
        }
        .onDisappear {
            stopCaptureMonitor()
            if isHovering {
                isHovering = false
                NSCursor.pop()
            }
        }
    }

    private func startCaptureMonitor() {
        stopCaptureMonitor()
        session.reset()

        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            let outcome: ShortcutCaptureSession.Outcome
            switch event.type {
            case .flagsChanged:
                outcome = session.handleFlagsChanged(
                    modifierFlags: event.modifierFlags,
                    existingShortcuts: otherShortcuts
                )
            case .keyDown:
                outcome = session.handleKeyDown(
                    keyCode: event.keyCode,
                    modifierFlags: event.modifierFlags,
                    isRepeat: event.isARepeat
                )
            case .keyUp:
                outcome = session.handleKeyUp(
                    keyCode: event.keyCode,
                    modifierFlags: event.modifierFlags,
                    existingShortcuts: otherShortcuts
                )
            case .otherMouseDown:
                outcome = session.handleOtherMouseDown(
                    buttonNumber: event.buttonNumber,
                    modifierFlags: event.modifierFlags,
                    existingShortcuts: otherShortcuts
                )
            default:
                return event
            }

            switch outcome {
            case .none, .rejected:
                break
            case .cancelled:
                onCancel()
            case .committed(let captured):
                onCommit(captured)
            }

            // Swallow keyDown/keyUp/otherMouseDown while recording so system beeps
            // and menu shortcuts (Cmd+S, Cmd+W, Cmd+Q) don't fire. Keep flagsChanged
            // flowing so AppKit's modifier state stays consistent.
            if event.type == .flagsChanged {
                return event
            }
            return nil
        }
    }

    private func stopCaptureMonitor() {
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
        session.reset()
    }
}
