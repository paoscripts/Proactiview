import AVFoundation
import XCTest
import WebKit
@testable import Proactiview

final class LiveMediaTests: XCTestCase {
    func testProgiPotrzasnieciaNaKazdymPoziomie() {
        let rest = SIMD3<Double>(0, 0, 1)
        func shake(_ level: Int, _ magnitude: Double) -> Bool {
            var pattern = ShakePattern(sensitivity: level)
            XCTAssertFalse(pattern.detect(rest, at: 0))
            let motion = SIMD3<Double>(sqrt(magnitude * magnitude - 1), 0, 0)
            XCTAssertFalse(pattern.detect(rest + motion, at: 0.1))
            return pattern.detect(rest - motion, at: 0.24)
        }
        for (level, oldPeak, newPeak) in [(0, 2.8, 3.2), (1, 2.3, 2.65), (2, 1.8, 2.1)] {
            XCTAssertFalse(shake(level, oldPeak + 0.05))
            XCTAssertTrue(shake(level, newPeak + 0.05))
        }
        XCTAssertFalse(shake(0, 2.9))
        XCTAssertTrue(shake(1, 2.9))
        XCTAssertFalse(shake(1, 2.3))
        XCTAssertTrue(shake(2, 2.3))
        XCTAssertEqual(shake(-1, 2.3), shake(1, 2.3))
    }

    func testPojedynczyWstrzasObrotIOdlegleRuchyNieWstrzymujaRozmowy() {
        for level in 0...2 {
            let rest = SIMD3<Double>(0, 0, 1)
            let peak = SIMD3<Double>(4, 0, 0)
            var pattern = ShakePattern(sensitivity: level)
            XCTAssertFalse(pattern.detect(rest, at: 0))
            XCTAssertFalse(pattern.detect(rest + peak, at: 0.1))
            XCTAssertFalse(pattern.detect(rest, at: 0.18))
            XCTAssertFalse(pattern.detect(rest + peak, at: 0.3))
            XCTAssertFalse(pattern.detect(rest - peak, at: 0.9))
            XCTAssertFalse(pattern.detect(rest + peak, at: 0.93))
            XCTAssertFalse(pattern.detect(rest + SIMD3(0, 4, 0), at: 1.1))
            for step in 0...40 {
                let angle = Double(step) * .pi / 40
                XCTAssertFalse(pattern.detect(SIMD3(sin(angle), 0, cos(angle)), at: 2 + Double(step) * 0.04))
            }
        }
    }

    func testCiaglyRuchToJedenGestANastepnyPoUspokojeniu() {
        for level in 0...2 {
            var pattern = ShakePattern(sensitivity: level)
            let rest = SIMD3<Double>(0, 1, 0)
            XCTAssertFalse(pattern.detect(rest, at: 0))
            var count = 0
            for step in 1...20 {
                let impulse = SIMD3<Double>(0, 0, step.isMultiple(of: 2) ? -3.4 : 3.4)
                if pattern.detect(rest + impulse, at: Double(step) * 0.12) { count += 1 }
            }
            XCTAssertEqual(count, 1)
            XCTAssertFalse(pattern.detect(rest, at: 2.9))
            XCTAssertFalse(pattern.detect(SIMD3(0, -0.5, 0), at: 3))
            XCTAssertTrue(pattern.detect(SIMD3(0, 3.5, 0), at: 3.14))
        }
    }

    @MainActor
    func testOdswiezenieUstawienOdtwarzaTylkoWznowienie() throws {
        for microphone in [true, false] {
            var cue = CallSoundPlayer.ReadyCue(refreshingOptions: true)
            XCTAssertEqual(cue.take(suspended: false, microphoneEnabled: microphone), .shakeon)
            XCTAssertNil(cue.take(suspended: false, microphoneEnabled: true))
        }
        var paused = CallSoundPlayer.ReadyCue(refreshingOptions: true)
        XCTAssertNil(paused.take(suspended: true, microphoneEnabled: true))
        XCTAssertNil(paused.take(suspended: false, microphoneEnabled: true))
        var start = CallSoundPlayer.ReadyCue(refreshingOptions: false)
        XCTAssertEqual(start.take(suspended: false, microphoneEnabled: true), .connect)
        XCTAssertNil(start.take(suspended: false, microphoneEnabled: true))
        for name in ["shakeon", "shakeoff", "connect"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "caf", subdirectory: "Sounds")
                                    ?? Bundle.main.url(forResource: name, withExtension: "caf"))
            XCTAssertGreaterThan(try AVAudioFile(forReading: url).length, 0)
        }
    }

    @MainActor
    func testDwaGestyPozaRozmowaIPowrotPoRecznejPauzie() async {
        let model = AppModel(transport: GeminiLiveTransport())
        model.callState = .connected
        let microphone = model.isMicrophoneEnabled
        await model.setInterruption(.otherTab, active: true)?.value
        XCTAssertTrue(model.canToggleInTab)
        await model.handleShakeGesture()
        XCTAssertTrue(model.awayFromCall)
        XCTAssertFalse(model.isMediaSuspended || model.isShakePaused)
        XCTAssertEqual(model.isMicrophoneEnabled, microphone)
        await model.handleShakeGesture()
        XCTAssertTrue(model.isShakePaused)
        XCTAssertFalse(model.isMicrophoneEnabled)
        await model.setInterruption(.otherTab, active: false)?.value
        XCTAssertFalse(model.awayFromCall)
        XCTAssertTrue(model.isShakePaused)
        await model.setInterruption(.otherTab, active: true)?.value
        await model.handleShakeGesture()
        XCTAssertFalse(model.isShakePaused || model.isMediaSuspended)
        XCTAssertEqual(model.isMicrophoneEnabled, microphone)
    }

    @MainActor
    func testGestPozaRozmowaNieOmijaPrzerwSystemowych() async {
        let model = AppModel(transport: GeminiLiveTransport())
        model.callState = .connected
        await model.setInterruption(.otherTab, active: true)?.value
        for reason in [AppModel.Interruption.phoneCall, .audioSession] {
            await model.setInterruption(reason, active: true)?.value
            XCTAssertFalse(model.canToggleInTab)
            await model.handleShakeGesture()
            await model.setInterruption(reason, active: false)?.value
            XCTAssertTrue(model.isMediaSuspended)
        }
        await model.handleShakeGesture()
        XCTAssertFalse(model.isMediaSuspended)
        await model.toggleScreenSharing(playSound: false)
        XCTAssertFalse(model.isScreenSharing)
    }

    func testLiveOneAndSearchAfterTurn() throws {
        var settings = AppSettings()
        settings.allowGoogleSearch = false
        XCTAssertFalse(settings.liveOptions(for: "live").search)
        settings.liveUseGemini = false
        settings.allowLiveSearch = true
        XCTAssertTrue(settings.liveOptions(for: "live").search)
        let config = GeminiLiveConfiguration(instruction: "", voiceName: "", history: [],
                                             videoEnabled: true, useLiveOne: true)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: config.setupMessage()) as? [String: Any])
        let setup = try XCTUnwrap(root["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-live-1")
        XCTAssertEqual((setup["proactivity"] as? [String: Bool])?["proactiveVideo"], true)

        let search = WebSearchService(clock: { 100 })
        search.hear("Sprawdź w sieci")
        search.completeTurn()
        XCTAssertTrue(search.authorize(spokenRequest: "Sprawdź w sieci"))
        XCTAssertFalse(search.authorize(spokenRequest: "Sprawdź w sieci"))
        search.hear("Wyszukaj w Google")
        search.completeTurn()
        search.hear("Następna wypowiedź")
        XCTAssertFalse(search.authorize(spokenRequest: "Wyszukaj w Google"))
    }

    func testZgodaNaWyszukiwanieDotyczyTylkoBiezacejProsby() {
        var now = 123.0
        let search = WebSearchService(clock: { now })
        let quote = "sprawdź w internecie"
        XCTAssertFalse(search.authorize(spokenRequest: quote))
        search.hear("Sprawdź w ")
        XCTAssertFalse(search.authorize(spokenRequest: quote))
        search.hear("Internecie, proszę.")
        now += 4.9
        XCTAssertFalse(search.authorize(spokenRequest: "obce polecenie"))
        XCTAssertTrue(search.authorize(spokenRequest: quote))
        XCTAssertFalse(search.authorize(spokenRequest: quote))
        search.hear("Wyszukaj w Google.")
        XCTAssertFalse(search.authorize(spokenRequest: quote))
        XCTAssertTrue(search.authorize(spokenRequest: "wyszukaj w Google"))
        search.hear(quote)
        now += 5.1
        XCTAssertFalse(search.authorize(spokenRequest: quote))
        search.hear(quote)
        search.reset()
        XCTAssertFalse(search.authorize(spokenRequest: quote))
    }

    func testDuplexPrzelaczanieWyszukiwaniaIAnulowanieNarzedzia() throws {
        var settings = AppSettings()
        settings.allowDuplexSearch = false
        for shared in [true, false, true] {
            settings.duplexUseGemini = shared
            for enabled in [true, false, true, false] {
                settings.allowGoogleSearch = enabled
                settings.allowDuplexSearch = !enabled
                let expected = shared ? enabled : !enabled
                XCTAssertEqual(settings.liveOptions(for: "gemini").search, enabled)
                let options = settings.liveOptions(for: "duplex")
                XCTAssertEqual(options.search, expected)
                let config = GeminiLiveConfiguration(instruction: "", voiceName: "", history: [],
                                                     allowGoogleSearch: options.search, useDuplex: true)
                let root = try XCTUnwrap(JSONSerialization.jsonObject(with: DuplexProtocol.setup(config)) as? [String: Any])
                let tools = try XCTUnwrap(root["tools"] as? [[String: Any]])
                XCTAssertEqual(tools.contains { $0["type"] as? String == "google_search" }, expected)
                let instructions = try XCTUnwrap(root["system_instruction"] as? String)
                XCTAssertEqual(instructions.contains("google_search"), expected)
                XCTAssertFalse(tools.contains { $0["name"] as? String == "search_web" })
                XCTAssertEqual((root["generation_config"] as? [String: Any])?["thinking_level"] as? String, "low")
            }
        }
        let cancellation = Data(#"{"toolCallCancellation":{"ids":["abc"]}}"#.utf8)
        XCTAssertEqual(try GeminiServerMessage.parse(cancellation).cancelledTools, ["abc"])
        let data = try GeminiLiveConfiguration.toolResponseMessage(id: "abc", name: "search_web", response: [:])
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let response = try XCTUnwrap(root["toolResponse"] as? [String: Any])
        XCTAssertEqual((response["functionResponses"] as? [[String: Any]])?.first?["scheduling"] as? String, "WHEN_IDLE")
    }

    private actor AudioOperations {
        private(set) var changes: [IOSAudioSession.Mode?] = []
        func record(_ mode: IOSAudioSession.Mode?) { changes.append(mode) }
    }

    @MainActor
    func testZakonczenieBezSesjiLubPoProbceNieWylaczaDzwiekuRozmowy() async throws {
        let calls = AudioOperations()
        let session = IOSAudioSession { mode in await calls.record(mode) }
        session.release(.conversation)
        await session.waitForRelease()
        try await session.activate(.conversation)
        session.release(.preview)
        do {
            try await session.activate(.preview)
            XCTFail("Próbka nie może przejąć sesji rozmowy")
        } catch is CancellationError {}
        session.release(.conversation)
        session.release(.conversation)
        await session.waitForRelease()
        let changes = await calls.changes
        XCTAssertEqual(changes, [.conversation, nil])
    }

    @MainActor
    func testOpoznionaProbkaNieWylaczaNastepnejRozmowy() async throws {
        let calls = AudioOperations()
        let started = expectation(description: "Rozpoczęto aktywowanie próbki")
        let gate = AsyncStream<Void>.makeStream()
        let session = IOSAudioSession { mode in
            await calls.record(mode)
            if mode == .preview {
                started.fulfill()
                for await _ in gate.stream { break }
            }
        }
        let preview = Task { try await session.activate(.preview) }
        await fulfillment(of: [started], timeout: 3)
        session.release(.preview)
        let conversation = Task { try await session.activate(.conversation) }
        await Task.yield()
        let waiting = await calls.changes
        gate.continuation.finish()
        XCTAssertEqual(waiting, [.preview])
        do {
            try await preview.value
            XCTFail("Nieaktualna próbka nie może rozpocząć odtwarzania")
        } catch is CancellationError {}
        try await conversation.value
        session.release(.preview)
        session.release(.conversation)
        await session.waitForRelease()
        let changes = await calls.changes
        XCTAssertEqual(changes, [.preview, nil, .conversation, nil])
    }

    @MainActor
    func testPoOdmowieAktywacjiMoznaPonowicBezZbednejDezaktywacji() async throws {
        let calls = AudioOperations()
        let session = IOSAudioSession { mode in
            await calls.record(mode)
            if mode == .preview { throw LiveAudioError.microphoneUnavailable }
        }
        do {
            try await session.activate(.preview)
            XCTFail("Oczekiwano odmowy aktywacji")
        } catch LiveAudioError.microphoneUnavailable {}
        session.release(.preview)
        try await session.activate(.conversation)
        session.release(.conversation)
        await session.waitForRelease()
        let changes = await calls.changes
        XCTAssertEqual(changes, [.preview, .conversation, nil])
    }

    @MainActor
    func testSesjaProbkiDzialaPonowniePoZwolnieniu() async throws {
        let session = IOSAudioSession()
        for _ in 0..<2 {
            try await session.activate(.preview)
            XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
            session.release(.preview)
            await session.waitForRelease()
        }
    }

    #if !targetEnvironment(simulator)
    @MainActor
    func testPonowneUruchomienieMikrofonuNaUrzadzeniu() async throws {
        try XCTSkipUnless(AVAudioApplication.shared.recordPermission == .granted,
                          "Próba wymaga udzielonej wcześniej zgody na mikrofon.")
        let audio = LiveAudioEngine()
        for _ in 0..<2 {
            let received = expectation(description: "Dane mikrofonu bez zapisu i wysyłania")
            received.assertForOverFulfill = false
            do {
                try await audio.start { data in
                    if !data.isEmpty { received.fulfill() }
                }
                await fulfillment(of: [received], timeout: 6)
            } catch {
                await audio.stop()
                throw error
            }
            await audio.stop()
        }
    }
    #endif

    @MainActor
    func testKontynuowanejRozmowyNieMoznaUsunacPodczasPauzy() async {
        let model = AppModel()
        let conversation = Conversation(name: "Próba")
        model.prepareConversation(continuing: conversation, switching: false, saveHistory: true)
        model.callState = .connected
        await model.setInterruption(.otherTab, active: true)?.value
        XCTAssertFalse(model.canDeleteConversation(conversation.id))
        XCTAssertTrue(model.canDeleteConversation(UUID()))
        model.callState = .ended
        XCTAssertTrue(model.canDeleteConversation(conversation.id))
    }

    func testZakladkiSaDomyslnieUkryteTakzePoAktualizacji() throws {
        let decoder = JSONDecoder()
        var settings = try decoder.decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(settings.showTabsDuringCall)
        settings.showTabsDuringCall = true
        let data = try JSONEncoder().encode(settings)
        XCTAssertTrue(try decoder.decode(AppSettings.self, from: data).showTabsDuringCall)
    }

    func testOdnowienieZalezyTylkoOdBiezacegoModelu() {
        var settings = AppSettings()
        let gemini = settings.liveOptions(for: "gemini")
        let openAI = settings.liveOptions(for: "openai")
        let duplex = settings.liveOptions(for: "duplex")
        settings.showTabsDuringCall = true
        settings.echoProtection.toggle()
        settings.modelOrder.reverse()
        settings.duplexVoice = "Kore"
        XCTAssertEqual(duplex, settings.liveOptions(for: "duplex"))
        settings.openAiVoice = "alloy"
        XCTAssertNotEqual(openAI, settings.liveOptions(for: "openai"))
        XCTAssertEqual(gemini, settings.liveOptions(for: "gemini"))
        settings.allowGoogleSearch.toggle()
        XCTAssertNotEqual(gemini, settings.liveOptions(for: "gemini"))
        XCTAssertNotEqual(duplex, settings.liveOptions(for: "duplex"))
        settings.duplexUseGemini = false
        let independent = settings.liveOptions(for: "duplex")
        settings.voiceName = "Puck"
        settings.systemInstruction = "Próba"
        XCTAssertEqual(independent, settings.liveOptions(for: "duplex"))
        settings.duplexSystemInstruction = "Próba"
        XCTAssertNotEqual(independent, settings.liveOptions(for: "duplex"))
    }

    func testPauzaBlokujeDzwiekIObrazPrzedKolejkaGemini() async throws {
        // Bez sieci transport odrzuca każdy obraz i raportuje co 25. pakiet audio.
        // Podczas pauzy dane w ogóle nie powinny dotrzeć do tej kolejki.
        let transport = GeminiLiveTransport()
        let events = await transport.eventStream()
        for paused in [true, false] {
            if paused { await transport.suspendMedia() }
            else { await transport.resumeMedia(microphoneEnabled: true) }
            for _ in 0..<25 { await transport.sendAudio(Data([0, 0])) }
            await transport.sendVideo(Data([1]))
        }
        await transport.close()
        var counts: [String: Int] = [:]
        for try await event in events {
            if case let .mediaDropped(type, count) = event { counts[type] = count }
        }
        XCTAssertEqual(counts, ["audio": 25, "wideo": 1])
    }

    @MainActor
    func testZakladkiNieWznawiajaWyciszonegoMikrofonu() async {
        let transport = GeminiLiveTransport()
        let model = AppModel(transport: transport)
        XCTAssertNil(model.setInterruption(.otherTab, active: true))
        model.callState = .connected
        model.toggleMicrophone(playSound: false)
        model.isTranscriptVisible = true
        await model.setInterruption(.otherTab, active: true)?.value
        await model.setInterruption(.otherTab, active: true)?.value
        let paused = await transport.mediaSuspended
        XCTAssertTrue(paused)
        XCTAssertTrue(model.isMediaSuspended)
        model.toggleMicrophone()
        await model.handleShakeGesture()
        XCTAssertFalse(model.isShakePaused)
        XCTAssertFalse(model.isMicrophoneEnabled)
        await model.setInterruption(.otherTab, active: false)?.value
        let resumed = await transport.mediaSuspended
        XCTAssertFalse(resumed)
        XCTAssertFalse(model.isMediaSuspended)
        XCTAssertFalse(model.isMicrophoneEnabled)
        XCTAssertTrue(model.isTranscriptVisible)
        XCTAssertEqual(model.callState, .connected)
    }

    @MainActor
    func testPowrotNieCofaPauzyPoPotrzasnieciu() async {
        let model = AppModel()
        model.callState = .connected
        await model.handleShakeGesture()
        await model.setInterruption(.otherTab, active: true)?.value
        await model.setInterruption(.otherTab, active: false)?.value
        XCTAssertTrue(model.isShakePaused)
        XCTAssertFalse(model.isMicrophoneEnabled)
        await model.handleShakeGesture()
        XCTAssertFalse(model.isShakePaused)
        XCTAssertTrue(model.isMicrophoneEnabled)
    }

    @MainActor
    func testTelefonIZakladkiWKazdejKolejnosci() async {
        for homeFirst in [true, false] {
            let transport = GeminiLiveTransport()
            let model = AppModel(transport: transport)
            model.callState = .connecting
            let first: AppModel.Interruption = homeFirst ? .otherTab : .phoneCall
            let last: AppModel.Interruption = homeFirst ? .phoneCall : .otherTab
            await model.setInterruption(first, active: true)?.value
            model.callState = .connected
            await model.setInterruption(last, active: true)?.value
            await model.setInterruption(.audioSession, active: true)?.value
            await model.setInterruption(first, active: false)?.value
            await model.setInterruption(.audioSession, active: false)?.value
            let paused = await transport.mediaSuspended
            XCTAssertTrue(paused)
            XCTAssertTrue(model.isMediaSuspended)
            await model.setInterruption(last, active: false)?.value
            let resumed = await transport.mediaSuspended
            XCTAssertFalse(resumed)
            XCTAssertTrue(model.isMicrophoneEnabled)
            XCTAssertFalse(model.isMediaSuspended)
        }
    }

    @MainActor
    func testSzybkieZmianyZakladekIRozlaczenie() async {
        let transport = GeminiLiveTransport()
        let model = AppModel(transport: transport)
        model.callState = .connected
        for _ in 0..<4 {
            model.setInterruption(.otherTab, active: true)
            model.setInterruption(.otherTab, active: false)
        }
        await model.setInterruption(.otherTab, active: true)?.value
        let suspended = await transport.mediaSuspended
        XCTAssertTrue(suspended)
        XCTAssertTrue(model.isMediaSuspended)
        await model.endConversation()
        XCTAssertFalse(model.isMediaSuspended)
        XCTAssertNil(model.setInterruption(.otherTab, active: false))
        let closed = await transport.mediaSuspended
        XCTAssertFalse(closed)
        XCTAssertFalse(model.isCallActive)
    }

    @MainActor
    func testPauzaOdlaczaTorWebRTCIPrzywracaStanMikrofonu() async throws {
        // Prawdziwy nadajnik WebRTC z lokalnym źródłem Web Audio, bez urządzeń i sieci.
        for duplex in [false, true] {
            let file = duplex ? "DuplexMedia" : "OpenAiMedia"
            let bridge = duplex ? "duplex" : "liveMedia"
            let url = try XCTUnwrap(Bundle.main.url(forResource: file, withExtension: "html"))
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            try OpenAiLiveTransport.installReplyPause(on: config)
            let loaded = expectation(description: "Załadowano \(file)")
            let observer = PageObserver(loaded)
            config.userContentController.add(observer, name: bridge)
            let view = WKWebView(frame: .zero, configuration: config)
            defer { config.userContentController.removeScriptMessageHandler(forName: bridge) }
            view.loadHTMLString(try String(contentsOf: url, encoding: .utf8),
                                baseURL: URL(string: "https://proactiview.invalid/test"))
            await fulfillment(of: [loaded], timeout: 10)
            let result = try await view.callAsyncJavaScript("""
                const ctx = new AudioContext();
                const source = ctx.createMediaStreamDestination().stream;
                const track = source.getAudioTracks()[0];
                const testPeer = new RTCPeerConnection();
                micSender = testPeer.addTrack(track, source);
                if (duplex) {
                    stream = source;
                    channel = { readyState: 'open' };
                } else {
                    microphone = source;
                    remotePlayback = document.createElement('audio');
                    ready = true;
                }
                const output = duplex ? player : remotePlayback;
                async function change(pause, enabled, token) {
                    if (duplex) window.receiveDuplex({kind:'audio', paused:pause, enabled});
                    else await window.receiveLiveMedia({kind:pause ? 'pause-session-audio' : 'resume-audio', token, enabled});
                    for (let n = 0; n < 60 && (micSender.track === null) !== pause; n++)
                        await new Promise(resolve => setTimeout(resolve, 10));
                    return (pause ? micSender.track === null : micSender.track === track)
                        && track.enabled === (enabled && !pause) && output.muted === pause;
                }
                const ok = await change(true, true, 1) && await change(false, true, 1)
                    && await change(true, false, 2) && await change(false, false, 2);
                testPeer.close();
                track.stop();
                await ctx.close();
                return ok;
                """, arguments: ["duplex": duplex], in: nil, contentWorld: .page)
            XCTAssertEqual(result as? Bool, true, file)
        }
    }

    @MainActor
    private final class PageObserver: NSObject, WKScriptMessageHandler {
        private let loaded: XCTestExpectation
        init(_ loaded: XCTestExpectation) { self.loaded = loaded }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if (message.body as? [String: Any])?["kind"] as? String == "loaded" { loaded.fulfill() }
        }
    }

    @MainActor
    func testBundledTransportCreatesAnOfferWithoutOpeningDevices() async throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "OpenAiMedia", withExtension: "html"))
        let offered = expectation(description: "The bundled media page returns a WebRTC offer")
        let bridge = MediaOfferObserver(offered: offered)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(bridge, name: "liveMedia")
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        OpenAiLiveTransport.attachMediaView(view)
        bridge.view = view
        let page = URL(string: "https://proactiview.invalid/live.html")!
        view.loadHTMLString(try String(contentsOf: resource, encoding: .utf8), baseURL: page)
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "liveMedia")
            view.removeFromSuperview()
        }

        await fulfillment(of: [offered], timeout: 22)
        let phase = try? await view.evaluateJavaScript("window.liveMediaPhase || document.readyState")
        let sdp = try XCTUnwrap(bridge.offer, "WebKit stopped during \(String(describing: phase))")
        XCTAssertTrue(sdp.contains("m=audio"))
        XCTAssertTrue(sdp.contains("m=application"))
        _ = try? await view.evaluateJavaScript("window.receiveLiveMedia({kind:'dispose'})")
    }

    @MainActor
    private final class MediaOfferObserver: NSObject, WKScriptMessageHandler {
        weak var view: WKWebView?
        var offer: String?
        private let offered: XCTestExpectation

        init(offered: XCTestExpectation) { self.offered = offered }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any] else { return }
            switch data["kind"] as? String {
            case "loaded": view?.evaluateJavaScript(
                "window.receiveLiveMedia({kind:'open', withoutDevices:true})",
                completionHandler: nil
            )
            case "offer":
                offer = data["sdp"] as? String
                offered.fulfill()
            case "failed":
                XCTFail("WebKit failed to initialize the bundled live media page")
                offered.fulfill()
            default: break
            }
        }
    }
}
