import XCTest
@testable import DeepwellNarration

/// The Listen row in iOS Settings: a listed voice reads by its short name; a custom voice shows its whole ID.
final class VoiceSummaryTests: XCTestCase {
    func testListedVoiceUsesShortNameAndModelName() {
        let n = NarrationSettings(model: "microsoft/mai-voice-2", voice: "en-US-Harper:MAI-Voice-2")
        XCTAssertFalse(n.isCustomVoice)
        XCTAssertEqual(n.summary, "en-US-Harper · MAI-Voice-2")
    }

    func testGeminiVoiceIsListed() {
        let n = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "Kore")
        XCTAssertFalse(n.isCustomVoice)
        XCTAssertEqual(n.summary, "Kore · Gemini 3.8 Flash TTS")
    }

    func testCustomVoiceWithColonKeepsWholeID() {
        let n = NarrationSettings(model: "microsoft/mai-voice-2", voice: "en-US-Aria:MAI-Voice-2")
        XCTAssertTrue(n.isCustomVoice)
        XCTAssertEqual(n.summary, "en-US-Aria:MAI-Voice-2 · MAI-Voice-2")
    }

    func testListedVoiceUnderOtherModelIsCustom() {
        let n = NarrationSettings(model: "gemini-3.8-flash-tts", voice: "en-US-Harper:MAI-Voice-2")
        XCTAssertTrue(n.isCustomVoice)
        XCTAssertEqual(n.summary, "en-US-Harper:MAI-Voice-2 · Gemini 3.8 Flash TTS")
    }

    func testUnknownModelShowsItsID() {
        let n = NarrationSettings(model: "acme/tts", voice: "bob")
        XCTAssertTrue(n.isCustomVoice)
        XCTAssertEqual(n.summary, "bob · acme/tts")
    }
}
