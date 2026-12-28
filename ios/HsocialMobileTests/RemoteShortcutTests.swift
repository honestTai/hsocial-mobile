import XCTest
@testable import hsocial

final class RemoteShortcutTests: XCTestCase {
    func testWindowsAndMacModifierPresentationMatchesNativeMapping() {
        // Windows native backend maps MetaLeft -> Ctrl, ControlLeft -> Win, AltLeft -> Alt
        XCTAssertEqual(RemoteModifierPresentation.label(code: "MetaLeft", platform: "darwin"), "⌘")
        XCTAssertEqual(RemoteModifierPresentation.label(code: "MetaLeft", platform: "win32"), "Ctrl")
        XCTAssertEqual(RemoteModifierPresentation.label(code: "ControlLeft", platform: "darwin"), "⌃")
        XCTAssertEqual(RemoteModifierPresentation.label(code: "ControlLeft", platform: "win32"), "Win")
        XCTAssertEqual(RemoteModifierPresentation.label(code: "AltLeft", platform: "win32"), "Alt")

        let switchWindow = RemoteShortcutCatalog.byId("switchWindow")
        XCTAssertEqual(switchWindow?.badge(for: "darwin"), "⌘`")
        XCTAssertEqual(switchWindow?.badge(for: "win32"), "Alt⎋")
    }

    func testRemoteTextChunkerEnforcesUnicodeScalarBudgetForWindowsRustBackend() {
        // Family emoji is 1 Swift Character but 7 Unicode scalars (matching Rust str::chars())
        let emoji = "👨‍👩‍👧‍👦"
        XCTAssertEqual(emoji.count, 1)
        XCTAssertEqual(emoji.unicodeScalars.count, 7)

        let repeated = String(repeating: emoji, count: 12) // 84 scalars, 12 Characters
        let chunks = RemoteTextChunker.prepareForRemoteInput(
            repeated,
            maxScalars: 35,
            maxUTF8Bytes: 1024,
            stripNewlines: true
        )
        XCTAssertGreaterThanOrEqual(chunks.count, 3)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.unicodeScalars.count, 35)
            // Must never split inside a grapheme cluster
            XCTAssertTrue(chunk.allSatisfy { $0 == Character(emoji) })
        }
        XCTAssertEqual(chunks.joined(), repeated)
    }

    @MainActor func testRemoteVoiceInputCancelResetsStateAndBlocksSendingWhenEmptyOrErrored() {
        let voice = RemoteVoiceInput()
        XCTAssertEqual(voice.state, .idle)
        XCTAssertFalse(voice.canSendTranscript)

        voice.transcript = "git status"
        XCTAssertTrue(voice.canSendTranscript)

        voice.cancel()
        XCTAssertEqual(voice.state, .idle)
        XCTAssertEqual(voice.transcript, "")
        XCTAssertNil(voice.errorMessage)
        XCTAssertFalse(voice.canSendTranscript)
    }
}
