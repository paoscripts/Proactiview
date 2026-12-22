import XCTest
import WebKit
@testable import Proactiview

final class LiveMediaTests: XCTestCase {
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
