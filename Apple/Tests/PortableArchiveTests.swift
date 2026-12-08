import XCTest
@testable import Proactiview

final class PortableArchiveTests: XCTestCase {
    func testImportujeFormatProactiviewWersjaPierwsza() throws {
        let json = #"""
        {
          "format": "Proactiview",
          "version": 1,
          "settings": {
            "apiKey": "testowy-klucz",
            "voice": "Kore",
            "language": "pl",
            "windowsCameraId": "",
            "echoProtection": true,
            "prompts": {"pl": "Pomagaj zwięźle."}
          },
          "conversations": [{
            "id": "1BB447ED-1D39-4B8F-A708-B018FF9A7F87",
            "updatedAt": 1796515200000,
            "name": "Próba",
            "favorite": true,
            "transcript": [
              {"gemini": false, "text": "Co widzisz?"},
              {"gemini": true, "text": "Widzę drzwi."}
            ]
          }]
        }
        """#

        let archive = try JSONDecoder().decode(PortableArchive.self, from: Data(json.utf8))
        try archive.validate()

        XCTAssertEqual(archive.conversations.count, 1)
        XCTAssertEqual(archive.conversations[0].transcript.count, 2)
        XCTAssertEqual(archive.settings.language, "pl")
    }

    func testOdrzucaNieznanaWersje() throws {
        let archive = PortableArchive(
            format: "Proactiview",
            version: 2,
            settings: PortableSettings(),
            conversations: []
        )
        XCTAssertThrowsError(try archive.validate()) { error in
            XCTAssertEqual(error as? ArchiveError, .unsupportedVersion(2))
        }
    }

    func testStanPolaczeniaMaNazweDlaVoiceOver() {
        XCTAssertEqual(CallState.connected.accessibilityDescription, L("call.state_connected"))
        XCTAssertTrue(CallState.failed("brak sieci").accessibilityDescription.contains("brak sieci"))
    }

    func testKonfiguracjaGeminiDeklarujeTylkoDostepneFunkcje() throws {
        let configuration = GeminiLiveConfiguration(
            instruction: "Opisuj otoczenie.",
            voiceName: "Kore",
            history: []
        )
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: configuration.setupMessage()) as? [String: Any]
        )
        let setup = try XCTUnwrap(root["setup"] as? [String: Any])
        let proactivity = try XCTUnwrap(setup["proactivity"] as? [String: Any])
        let generation = try XCTUnwrap(setup["generationConfig"] as? [String: Any])

        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live")
        XCTAssertEqual(proactivity["proactiveAudio"] as? Bool, true)
        XCTAssertEqual(proactivity["proactiveVideo"] as? Bool, false)
        let tools = try XCTUnwrap(setup["tools"] as? [[String: Any]])
        let declarations = try XCTUnwrap(tools.first?["functionDeclarations"] as? [[String: Any]])
        XCTAssertEqual(declarations.compactMap { $0["name"] as? String }, ["end_call"])
        XCTAssertEqual(generation["responseModalities"] as? [String], ["AUDIO"])

        let cameraConfiguration = GeminiLiveConfiguration(
            instruction: "Opisuj otoczenie.",
            voiceName: "Kore",
            history: [],
            videoEnabled: true,
            lightControlEnabled: true
        )
        let cameraRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: cameraConfiguration.setupMessage()) as? [String: Any]
        )
        let cameraSetup = try XCTUnwrap(cameraRoot["setup"] as? [String: Any])
        let cameraProactivity = try XCTUnwrap(cameraSetup["proactivity"] as? [String: Any])
        XCTAssertEqual(cameraProactivity["proactiveVideo"] as? Bool, true)
        let cameraTools = try XCTUnwrap(cameraSetup["tools"] as? [[String: Any]])
        let cameraDeclarations = try XCTUnwrap(
            cameraTools.first?["functionDeclarations"] as? [[String: Any]]
        )
        XCTAssertEqual(
            cameraDeclarations.compactMap { $0["name"] as? String },
            ["set_device_light", "end_call"]
        )

        let photoConfiguration = GeminiLiveConfiguration(
            instruction: "Opisuj otoczenie.",
            voiceName: "Kore",
            history: [],
            videoEnabled: true,
            photoCaptureAvailable: true
        )
        let photoRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: photoConfiguration.setupMessage()) as? [String: Any]
        )
        let photoSetup = try XCTUnwrap(photoRoot["setup"] as? [String: Any])
        let photoTools = try XCTUnwrap(photoSetup["tools"] as? [[String: Any]])
        let photoDeclarations = try XCTUnwrap(
            photoTools.first?["functionDeclarations"] as? [[String: Any]]
        )
        XCTAssertEqual(
            photoDeclarations.compactMap { $0["name"] as? String },
            ["end_call", "take_photo"]
        )
    }

    func testParserOdczytujeTranskrypcjeAudioIWznowienie() throws {
        let audio = Data([1, 2, 3, 4])
        let json: [String: Any] = [
            "sessionResumptionUpdate": ["resumable": true, "newHandle": "uchwyt"],
            "serverContent": [
                "inputTranscription": ["text": "Pytanie"],
                "outputTranscription": ["text": "Odpowiedź"],
                "modelTurn": ["parts": [[
                    "inlineData": ["mimeType": "audio/pcm;rate=24000", "data": audio.base64EncodedString()]
                ]]],
                "turnComplete": true
            ]
        ]
        let parsed = try GeminiServerMessage.parse(JSONSerialization.data(withJSONObject: json))

        XCTAssertEqual(parsed.resumptionHandle, "uchwyt")
        XCTAssertEqual(parsed.inputTranscript, "Pytanie")
        XCTAssertEqual(parsed.outputTranscript, "Odpowiedź")
        XCTAssertEqual(parsed.audioChunks, [audio])
        XCTAssertTrue(parsed.turnComplete)
    }

    func testHistoriaJestOgraniczonaBezUszkadzaniaZnakow() {
        let longText = String(repeating: "ą", count: GeminiLiveConfiguration.historyCharacterLimit + 10)
        let configuration = GeminiLiveConfiguration(
            instruction: "",
            voiceName: "",
            history: [TranscriptEntry(gemini: false, text: longText)]
        )
        let turns = configuration.recentTurns()
        let parts = turns.first?["parts"] as? [[String: String]]

        XCTAssertEqual(parts?.first?["text"]?.count, GeminiLiveConfiguration.historyCharacterLimit)
    }

    func testFormatyAudioSaZgodneZGeminiLive() {
        XCTAssertEqual(LiveAudioEngine.inputSampleRate, 16_000)
        XCTAssertEqual(LiveAudioEngine.outputSampleRate, 24_000)
    }
}
