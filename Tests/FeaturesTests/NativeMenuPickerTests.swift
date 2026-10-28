import AppKit
import Testing
@testable import UI

@MainActor @Suite("Native agent menu keyboard input")
struct NativeMenuPickerTests {
    private final class ButtonSpy: MenuPickerButton {
        var menuOpens = 0
        override func performClick(_ sender: Any?) { menuOpens += 1 }
    }

    @Test("Space, Return and arrows open the native menu; Tab advances to the question")
    func nativeMenuKeyboardRouting() throws {
        let button = ButtonSpy(frame: .zero, pullsDown: false)
        var advances = 0
        button.onNext = { advances += 1 }
        for code: UInt16 in [49, 36, 125, 126, 48] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: code == 48 ? "\t" : " ", charactersIgnoringModifiers: " ",
                isARepeat: false, keyCode: code))
            button.keyDown(with: event)
        }
        #expect(button.acceptsFirstResponder && button.menuOpens == 4 && advances == 1)
    }
}
