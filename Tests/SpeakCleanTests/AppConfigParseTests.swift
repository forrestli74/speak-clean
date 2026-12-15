import Testing
import AppKit
@testable import speak_clean

@Suite("AppConfig.parse")
@MainActor
struct AppConfigParseTests {

    @Test func validBasic() {
        let r = AppConfig.parse("option+space")
        #expect(r?.modifierFlags == .option)
        #expect(r?.key == .key(49))
        #expect(r?.keycapLabels == ["Option", "Space"])
    }

    @Test func uppercaseNormalized() {
        let r = AppConfig.parse("OPTION+SPACE")
        #expect(r?.modifierFlags == .option)
        #expect(r?.key == .key(49))
    }

    @Test func whitespaceAroundTokens() {
        let r = AppConfig.parse("option + space")
        #expect(r?.modifierFlags == .option)
        #expect(r?.key == .key(49))
    }

    @Test func multipleModifiers() {
        let r = AppConfig.parse("cmd+shift+d")
        #expect(r?.modifierFlags == [.command, .shift])
        #expect(r?.key == .key(2))
    }

    @Test func aliasesAccepted() {
        #expect(AppConfig.parse("alt+space")?.modifierFlags == .option)
        #expect(AppConfig.parse("ctrl+space")?.modifierFlags == .control)
        #expect(AppConfig.parse("command+space")?.modifierFlags == .command)
    }

    @Test func fnAndSideSpecificModifiers() {
        let fn = AppConfig.parse("fn")
        #expect(fn == Shortcut(modifiers: [.fn], key: nil))
        #expect(fn?.keycapLabels == ["Fn"])

        let leftCmd = AppConfig.parse("left_cmd")
        #expect(leftCmd == Shortcut(modifiers: [.leftCommand], key: nil))
        #expect(leftCmd?.keycapLabels == ["Left Cmd"])

        let chord = AppConfig.parse("fn+left_option")
        #expect(chord == Shortcut(modifiers: [.fn, .leftOption], key: nil))
        #expect(chord?.keycapLabels == ["Fn", "Left Option"])
    }

    @Test func standaloneFunctionKeysAndMouseButtons() {
        let f5 = AppConfig.parse("f5")
        #expect(f5 == Shortcut(modifiers: [], key: .key(96)))
        #expect(f5?.keycapLabels == ["F5"])

        let mouse4 = AppConfig.parse("mouse4")
        #expect(mouse4 == Shortcut(modifiers: [], key: .mouseButton(3)))
        #expect(mouse4?.keycapLabels == ["Mouse 4"])
    }

    @Test func rejectsNoModifierForPlainKeys() {
        #expect(AppConfig.parse("space") == nil)
        #expect(AppConfig.parse("a") == nil)
    }

    @Test func rejectsUnknownModifier() {
        #expect(AppConfig.parse("super+space") == nil)
    }

    @Test func rejectsUnknownKey() {
        #expect(AppConfig.parse("option+foo") == nil)
    }

    @Test func rejectsEmpty() {
        #expect(AppConfig.parse("") == nil)
    }

    @Test func rejectsTrailingPlus() {
        #expect(AppConfig.parse("option+") == nil)
    }

    @Test func defaultShortcutParses() {
        #expect(AppConfig.parse(AppConfig.defaultShortcut) != nil)
    }
}
