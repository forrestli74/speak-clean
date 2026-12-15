import Testing
import AppKit
@testable import speak_clean

// Helpers for constructing device-specific NSEvent.ModifierFlags in tests.
private func flags(_ modifiers: ModifierKey...) -> NSEvent.ModifierFlags {
    var raw: UInt = 0
    for mod in modifiers {
        raw |= mod.modifierFlag.rawValue
        if let deviceMask = mod.deviceFlagMask {
            raw |= deviceMask
        }
    }
    return NSEvent.ModifierFlags(rawValue: raw)
}

@Suite("Shortcut validation")
struct ShortcutValidationTests {

    @Test func rejectsBareAlphanumericKey() {
        let bareA = Shortcut(modifiers: [], key: .key(0))
        #expect(bareA.validate(against: []) == .alphanumericOnly)

        let bareSpace = Shortcut(modifiers: [], key: .key(49))
        #expect(bareSpace.validate(against: []) == .alphanumericOnly)
    }

    @Test func allowsStandaloneFunctionKeysAndMouseButtons() {
        let f5 = Shortcut(modifiers: [], key: .key(96))
        #expect(f5.validate(against: []) == nil)

        let mouse4 = Shortcut(modifiers: [], key: .mouseButton(3))
        #expect(mouse4.validate(against: []) == nil)
    }

    @Test func rejectsSystemReservedShortcuts() {
        // Left Cmd + S (Save)
        let leftCmdS = Shortcut(modifiers: [.leftCommand], key: .key(1))
        #expect(leftCmdS.validate(against: []) == .reservedForSystem)

        // Right Cmd + V (Paste)
        let rightCmdV = Shortcut(modifiers: [.rightCommand], key: .key(9))
        #expect(rightCmdV.validate(against: []) == .reservedForSystem)

        // Cmd + Space (Spotlight)
        let cmdSpace = Shortcut(modifiers: [.leftCommand], key: .key(49))
        #expect(cmdSpace.validate(against: []) == .reservedForSystem)

        // Cmd + Shift + 5 (Screenshot toolbar)
        let cmdShift5 = Shortcut(modifiers: [.leftCommand, .leftShift], key: .key(23))
        #expect(cmdShift5.validate(against: []) == .reservedForSystem)
    }

    @Test func allowsNonReservedCombosAndModifierOnly() {
        #expect(Shortcut(modifiers: [.fn]).validate(against: []) == nil)
        #expect(Shortcut(modifiers: [.leftCommand]).validate(against: []) == nil)
        #expect(Shortcut(modifiers: [.fn, .leftOption]).validate(against: []) == nil)
        #expect(Shortcut(modifiers: [.leftOption], key: .key(49)).validate(against: []) == nil)
        #expect(Shortcut(modifiers: [.leftCommand, .leftShift], key: .key(2)).validate(against: []) == nil)
    }

    @Test func rejectsAlreadyInUseAndSideAgnosticOverlap() {
        let existing = [
            Shortcut(modifiers: [.fn]),
            Shortcut(modifiers: [.option], key: .key(49)),
        ]
        #expect(Shortcut(modifiers: [.fn]).validate(against: existing) == .alreadyInUse)
        // Left Option + Space overlaps legacy side-agnostic Option + Space.
        #expect(Shortcut(modifiers: [.leftOption], key: .key(49)).validate(against: existing) == .alreadyInUse)
        // Fn + Left Option does NOT conflict with bare Fn.
        #expect(Shortcut(modifiers: [.fn, .leftOption]).validate(against: existing) == nil)
    }

    @Test func storageRoundTrip() {
        let cases: [Shortcut] = [
            Shortcut(modifiers: [.fn]),
            Shortcut(modifiers: [.leftCommand]),
            Shortcut(modifiers: [.fn, .leftOption]),
            Shortcut(modifiers: [.leftOption], key: .key(49)),
            Shortcut(modifiers: [.leftCommand, .leftShift], key: .key(2)),
            Shortcut(modifiers: [], key: .key(96)),
            Shortcut(modifiers: [], key: .mouseButton(3)),
        ]
        for s in cases {
            #expect(Shortcut.parse(s.storageString) == s)
        }
    }
}

@Suite("ShortcutMatcher")
struct ShortcutMatcherTests {

    @Test func singleModifierFiresOnCleanTapRelease() {
        var matcher = ShortcutMatcher(shortcuts: [Shortcut(modifiers: [.leftCommand])])

        // Press Left Cmd — armed, not fired yet
        let r1 = matcher.handleFlagsChanged(modifierFlags: flags(.leftCommand))
        #expect(!r1)
        // Release Left Cmd — fires!
        let r2 = matcher.handleFlagsChanged(modifierFlags: [])
        #expect(r2)
    }

    @Test func singleModifierDoesNotFireWhenCombinedWithKey() {
        var matcher = ShortcutMatcher(shortcuts: [Shortcut(modifiers: [.leftCommand])])

        // Hold Left Cmd, press C (Cmd+C), release Left Cmd
        let r1 = matcher.handleFlagsChanged(modifierFlags: flags(.leftCommand))
        let r2 = matcher.handleKeyDown(keyCode: 8, modifierFlags: flags(.leftCommand), isRepeat: false)
        let r3 = matcher.handleFlagsChanged(modifierFlags: [])
        #expect(!r1)
        #expect(!r2)
        #expect(!r3)
    }

    @Test func singleModifierRespectsLeftVsRight() {
        var matcher = ShortcutMatcher(shortcuts: [Shortcut(modifiers: [.leftCommand])])

        // Pressing Right Cmd should NOT trigger Left Cmd shortcut
        let r1 = matcher.handleFlagsChanged(modifierFlags: flags(.rightCommand))
        let r2 = matcher.handleFlagsChanged(modifierFlags: [])
        #expect(!r1)
        #expect(!r2)
    }

    @Test func modifierChordHandlesStaggeredPressAndRelease() {
        var matcher = ShortcutMatcher(shortcuts: [Shortcut(modifiers: [.fn, .leftOption])])

        // Press Fn, then add Left Option
        let r1 = matcher.handleFlagsChanged(modifierFlags: flags(.fn))
        let r2 = matcher.handleFlagsChanged(modifierFlags: flags(.fn, .leftOption))
        // Release Left Option first (Fn still down) — stays armed
        let r3 = matcher.handleFlagsChanged(modifierFlags: flags(.fn))
        // Release Fn — fires!
        let r4 = matcher.handleFlagsChanged(modifierFlags: [])
        #expect(!r1)
        #expect(!r2)
        #expect(!r3)
        #expect(r4)
    }

    @Test func unrelatedModifierTaintsGestureEvenOnStaggeredRelease() {
        var matcher = ShortcutMatcher(shortcuts: [Shortcut(modifiers: [.leftOption])])

        // Press Left Cmd, add Left Option, release Left Cmd, release Left Option
        let r1 = matcher.handleFlagsChanged(modifierFlags: flags(.leftCommand))
        let r2 = matcher.handleFlagsChanged(modifierFlags: flags(.leftCommand, .leftOption))
        let r3 = matcher.handleFlagsChanged(modifierFlags: flags(.leftOption))
        let r4 = matcher.handleFlagsChanged(modifierFlags: [])
        #expect(!r1 && !r2 && !r3 && !r4)

        // Next clean tap of Left Option still works
        let r5 = matcher.handleFlagsChanged(modifierFlags: flags(.leftOption))
        let r6 = matcher.handleFlagsChanged(modifierFlags: [])
        #expect(!r5)
        #expect(r6)
    }

    @Test func keyComboRequiresExactModifiersAndIgnoresRepeat() {
        var matcher = ShortcutMatcher(shortcuts: [Shortcut(modifiers: [.option], key: .key(49))])

        // Legacy side-agnostic `option+space` matches either Left or Right Option
        let leftMatch = matcher.handleKeyDown(keyCode: 49, modifierFlags: flags(.leftOption), isRepeat: false)
        let rightMatch = matcher.handleKeyDown(keyCode: 49, modifierFlags: flags(.rightOption), isRepeat: false)
        // Key repeat ignored
        let repeatMatch = matcher.handleKeyDown(keyCode: 49, modifierFlags: flags(.leftOption), isRepeat: true)
        // Extra modifier rejected (Cmd + Option + Space should NOT fire Option + Space)
        let extraModMatch = matcher.handleKeyDown(keyCode: 49, modifierFlags: flags(.leftCommand, .leftOption), isRepeat: false)

        #expect(leftMatch)
        #expect(rightMatch)
        #expect(!repeatMatch)
        #expect(!extraModMatch)
    }

    @Test func standaloneFunctionKeyIgnoresImplicitFnFlag() {
        var matcher = ShortcutMatcher(shortcuts: [Shortcut(modifiers: [], key: .key(96))]) // F5
        // macOS sets .function automatically on F5 keyDown
        let fired = matcher.handleKeyDown(keyCode: 96, modifierFlags: .function, isRepeat: false)
        #expect(fired)
    }

    @Test func mouseButtonTriggersAndDisarmsModifierTap() {
        var matcher = ShortcutMatcher(shortcuts: [
            Shortcut(modifiers: [.leftCommand]),
            Shortcut(modifiers: [], key: .mouseButton(3)),
        ])

        // Mouse 4 fires cleanly
        let mouseFired = matcher.handleOtherMouseDown(buttonNumber: 3, modifierFlags: [])
        #expect(mouseFired)

        // Cmd + left click should disarm Left Cmd tap
        let armed = matcher.handleFlagsChanged(modifierFlags: flags(.leftCommand))
        matcher.handlePrimaryOrSecondaryMouseDown(modifierFlags: flags(.leftCommand))
        let releaseFired = matcher.handleFlagsChanged(modifierFlags: [])
        #expect(!armed)
        #expect(!releaseFired)
    }
}

@Suite("ShortcutCaptureSession")
struct ShortcutCaptureSessionTests {

    @Test func capturesSingleModifierOnRelease() {
        var session = ShortcutCaptureSession()
        let down = session.handleFlagsChanged(modifierFlags: flags(.leftCommand), existingShortcuts: [])
        #expect(down == .none)
        #expect(session.livePreviewLabels == ["Left Cmd"])

        let outcome = session.handleFlagsChanged(modifierFlags: [], existingShortcuts: [])
        #expect(outcome == .committed(Shortcut(modifiers: [.leftCommand])))
    }

    @Test func capturesModifierChordWithStaggeredRelease() {
        var session = ShortcutCaptureSession()
        let r1 = session.handleFlagsChanged(modifierFlags: flags(.fn), existingShortcuts: [])
        let r2 = session.handleFlagsChanged(modifierFlags: flags(.fn, .leftOption), existingShortcuts: [])
        #expect(r1 == .none)
        #expect(r2 == .none)
        #expect(session.livePreviewLabels == ["Fn", "Left Option"])

        // Release Left Option first; preview remains Fn + Left Option until all released
        let r3 = session.handleFlagsChanged(modifierFlags: flags(.fn), existingShortcuts: [])
        #expect(r3 == .none)
        let outcome = session.handleFlagsChanged(modifierFlags: [], existingShortcuts: [])
        #expect(outcome == .committed(Shortcut(modifiers: [.fn, .leftOption])))
    }

    @Test func rejectsReservedSystemShortcutAndDoesNotCommitModifierOnTrailingRelease() {
        var session = ShortcutCaptureSession()

        // Hold Left Cmd, press S, see preview ["Left Cmd", "S"]
        let r1 = session.handleFlagsChanged(modifierFlags: flags(.leftCommand), existingShortcuts: [])
        let r2 = session.handleKeyDown(keyCode: 1, modifierFlags: flags(.leftCommand), isRepeat: false)
        #expect(r1 == .none)
        #expect(r2 == .none)
        #expect(session.livePreviewLabels == ["Left Cmd", "S"])

        // Release S while still holding Left Cmd → rejected as reserved
        let upOutcome = session.handleKeyUp(keyCode: 1, modifierFlags: flags(.leftCommand), existingShortcuts: [])
        #expect(upOutcome == .rejected(.reservedForSystem))
        #expect(session.error == .reservedForSystem)

        // Now release Left Cmd → must NOT commit [Left Cmd]!
        let trailingRelease = session.handleFlagsChanged(modifierFlags: [], existingShortcuts: [])
        #expect(trailingRelease == .none)
        #expect(session.error == .reservedForSystem)

        // Next fresh tap of Left Cmd succeeds and clears error
        let r3 = session.handleFlagsChanged(modifierFlags: flags(.leftCommand), existingShortcuts: [])
        #expect(r3 == .none)
        #expect(session.error == nil)
        let r4 = session.handleFlagsChanged(modifierFlags: [], existingShortcuts: [])
        #expect(r4 == .committed(Shortcut(modifiers: [.leftCommand])))
    }

    @Test func rejectsBareAlphanumericKey() {
        var session = ShortcutCaptureSession()
        let down = session.handleKeyDown(keyCode: 0, modifierFlags: [], isRepeat: false)
        #expect(down == .none)
        let outcome = session.handleKeyUp(keyCode: 0, modifierFlags: [], existingShortcuts: [])
        #expect(outcome == .rejected(.alphanumericOnly))
    }

    @Test func rejectsDuplicateShortcut() {
        var session = ShortcutCaptureSession()
        let existing = [Shortcut(modifiers: [.fn])]

        let down = session.handleFlagsChanged(modifierFlags: flags(.fn), existingShortcuts: existing)
        #expect(down == .none)
        let outcome = session.handleFlagsChanged(modifierFlags: [], existingShortcuts: existing)
        #expect(outcome == .rejected(.alreadyInUse))
    }

    @Test func escapeCancelsCapture() {
        var session = ShortcutCaptureSession()
        let outcome = session.handleKeyDown(keyCode: 53, modifierFlags: [], isRepeat: false)
        #expect(outcome == .cancelled)
    }
}
