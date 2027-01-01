import simd
import XCTest
import WebKit
@testable import Playlayer

// The isolated test world reports only the child frame handle. Release has no message handlers.
@MainActor
private final class Probe: NSObject, WKScriptMessageHandler {
    var frame: WKFrameInfo?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if !message.frameInfo.isMainFrame { frame = message.frameInfo }
    }
}

@MainActor
final class WebTests: XCTestCase {
    private func inspect(_ content: LayerContent, _ verify: (WKWebView, WKFrameInfo) async throws -> Void) async throws {
        await WebGuard.shared.prewarm()
        let web = WebGuard.shared.takeView()
        for _ in 0..<800 where web.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        let probe = Probe()
        let controller = web.configuration.userContentController
        controller.add(probe, contentWorld: .defaultClient, name: "ready")
        controller.addUserScript(WKUserScript(source: "webkit.messageHandlers.ready.postMessage(1)",
                                              injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)
        web.frame = CGRect(x: 0, y: 0, width: 530, height: 365)
        window.addSubview(web)
        defer { web.removeFromSuperview() }
        let start = ContinuousClock.now
        try await WebGuard.shared.load(content, in: web)
        for _ in 0..<1600 {
            if let frame = probe.frame {
                print("WK child ready", start.duration(to: .now))
                try await verify(web, frame)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Sandbox child missing")
    }

    func testCustomControl() async throws {
        let fragment = #"<button onclick="this.textContent='Done'">Tap</button>"#
        try await inspect(.custom(fragment)) { web, frame in
            let result = try await web.evaluateJavaScript("""
            const button = document.querySelector('button');
            button.click();
            button.textContent
            """, in: frame, contentWorld: .page)
            XCTAssertEqual(result as? String, "Done")
        }
    }

    func testIsolation() async throws {
        let fragment = #"""
        <div>"&quot;></iframe><script>window.child=true</script></div>
        <img src="http://127.0.0.1:44822/probe"><script>try{top.location='https://invalid.example/'}catch(e){}</script>
        """#
        try await inspect(.custom(fragment)) { web, frame in
            let result = try await web.callAsyncJavaScript("""
            let failures=0;
            try {parent.document.title='changed'} catch(e){failures++}
            try {localStorage.x='x'} catch(e){failures++}
            try {await fetch('http://127.0.0.1:44822/probe',{mode:'no-cors'})} catch(e){failures++}
            return failures===3 && self.origin==='null' && window.child && !window.RTCPeerConnection;
            """, arguments: [:], in: frame, contentWorld: .page)
            XCTAssertEqual(result as? Bool, true)
            let parent = try await web.evaluateJavaScript("document.querySelectorAll('iframe').length===1 && !window.child && document.title===''")
            XCTAssertEqual(parent as? Bool, true)
        }
    }

    func testThreeSceneInIsolatedFrame() async throws {
        let scene = """
        <script>
        playScene(scene => {
          const sphere = new THREE.Mesh(new THREE.SphereGeometry(), new THREE.MeshStandardMaterial());
          scene.add(sphere);
          return time => { sphere.rotation.y = time; document.body.dataset.rendered = 'yes' };
        });
        </script>
        """
        try await inspect(.custom(scene)) { web, frame in
            let result = try await web.callAsyncJavaScript("""
            for (let i=0; i<100 && !document.body.dataset.rendered; i++)
              await new Promise(resolve => setTimeout(resolve, 25));
            return [self.origin, THREE.REVISION, !!document.querySelector('canvas'), document.body.dataset.rendered].join('/');
            """, arguments: [:], in: frame, contentWorld: .page)
            XCTAssertEqual(result as? String, "null/188/true/yes")
            let parent = try await web.evaluateJavaScript("typeof window.THREE")
            XCTAssertEqual(parent as? String, "undefined")
        }
    }

    #if targetEnvironment(simulator)
    func testSolidRequestAndRefinementKeepNativeGeometry() async throws {
        let relay = MacRelay(name:"127.0.0.1")
        guard await relay.check() else { throw XCTSkip("Start the loopback fixture.") }
        guard case .solid(let first) = try await relay.create("A scarlet moon", refining:.solid(nil)),
              case .solid(let second) = try await relay.create("Make it blue", refining:.solid(first)) else {
            return XCTFail("Expected native parts")
        }
        XCTAssertEqual(first.parts.first?.last,16711680)
        XCTAssertEqual(second.parts.first?.last,255)
    }

    func testSolidUsesLatestSuccessfulPageAndPreservesRefinementTarget() async throws {
        let relay = MacRelay(name:"127.0.0.1")
        guard await relay.check() else { throw XCTSkip("Start the loopback fixture.") }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let archive = Archive(folder:folder)
        let room = Room(archive:archive)
        let original = room.mac
        defer { room.mac = original; room.stop() }
        room.mac = relay.name
        await room.run()
        func newLayer(depth: Float? = nil) throws -> Layer {
            let existing = Set(room.layers.keys)
            room.preview(room.frontID,from:[-0.6,-0.34,0],to:[0.6,0.34,0])
            if depth != nil {
                XCTAssertTrue(room.beginPull(at:[0,1,-0.45]))
                room.pull(to:[0,1,-0.18])
            }
            room.endPinch()
            return try XCTUnwrap(room.layers.values.first { !existing.contains($0.id) })
        }
        let page = try newLayer()
        room.display(.custom("<div>Teal robot</div>"),on: page)
        let box = try newLayer(depth:0.3)
        box.prompt = "Now make this in 3D"
        room.submit(box)
        await box.task?.value
        guard case .solid(let result) = box.record.content else { return XCTFail(box.message) }
        XCTAssertEqual(result.parts.first?.last,1122867)
        guard case .custom = page.record.content else { return XCTFail("Source changed") }
        room.stop()
        await room.run()
        let drawing = try newLayer(depth:0.3)
        guard case .model(let model) = room.reference(for:drawing) else { return XCTFail("Lost model after relaunch") }
        XCTAssertEqual(model.parts,result.parts)
        drawing.usePrevious = false
        XCTAssertNil(room.reference(for:drawing))
        drawing.usePrevious = true
        room.remove(box.id)
        guard case .page(let html) = room.reference(for:drawing) else { return XCTFail("Expected surviving page") }
        XCTAssertEqual(html,"<div>Teal robot</div>")
        room.edit(drawing, listen:false)
        drawing.refining = true
        XCTAssertNil(room.reference(for:drawing))
    }

    func testPromptRetryUsesRelayForFormerPreset() async throws {
        let relay = MacRelay(name: "127.0.0.1")
        guard await relay.check() else { throw XCTSkip("Start the private test fixture on loopback.") }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = Room(archive: Archive(folder: folder))
        let original = room.mac
        defer { room.mac = original }
        room.mac = "127.0.0.1"
        let wall = Wall(pose: matrix_identity_float4x4, size: [2,2])
        room.setWall(wall)
        room.preview(wall.id, from: .zero, to: [1,1,0])
        room.finish(wall.id, to: [1,1,0])
        let layer = try XCTUnwrap(room.layers.values.first)
        layer.prompt = "No relay response"
        room.submit(layer)
        await layer.task?.value
        XCTAssertTrue(layer.editing)
        XCTAssertFalse(layer.generating)
        XCTAssertFalse(layer.message.isEmpty)
        layer.prompt = "graphic equalizer"
        room.submit(layer)
        await layer.task?.value
        let content = try XCTUnwrap(layer.record.content)
        try await inspect(content) { web, frame in
            let svg = try await web.evaluateJavaScript("document.querySelector('svg')?.getAttribute('aria-label')",
                                                        in: frame, contentWorld: .page)
            XCTAssertEqual(svg as? String, "Violet planet with copper rings and glowing stars")
        }
        room.stop()
    }

    func testImagePromptSavesAndReplacesPhoto() async throws {
        let relay = MacRelay(name: "127.0.0.1")
        guard await relay.check() else { throw XCTSkip("Start the private test fixture on loopback.") }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = Archive(folder: folder)
        let room = Room(archive: archive)
        let original = room.mac
        defer { room.mac = original; room.stop() }
        room.mac = relay.name
        let wall = Wall(pose: matrix_identity_float4x4, size: [2,2])
        room.setWall(wall)
        room.preview(wall.id, from: .zero, to: [1,1,0])
        room.finish(wall.id, to: [1,1,0])
        let layer = try XCTUnwrap(room.layers.values.first)
        layer.prompt = "A photo of the coast at dusk"
        room.submit(layer)
        room.preview(wall.id, from: [-1,-1,0], to: .zero)
        room.finish(wall.id, to: .zero)
        let second = try XCTUnwrap(room.layers.values.first { $0.id != layer.id })
        room.display(.custom("<p>Night sky</p>"), on: second)
        room.edit(second, listen: false)
        second.prompt = "Add stars"
        room.submit(second)
        await second.task?.value
        XCTAssertTrue(second.record.content?.html?.contains("Violet planet") == true)
        let saved = try archive.load().first { $0.id == layer.id }
        guard case .image(let id) = saved?.content else { return XCTFail(layer.message) }
        let file = archive.imageURL(id)
        XCTAssertNotNil(UIImage(contentsOfFile: file.path))
        room.stop()
        await room.run()
        let restored = try XCTUnwrap(room.layers[layer.id])
        room.edit(restored, listen: false)
        restored.prompt = "Make it brighter"
        room.submit(restored)
        await restored.task?.value
        guard case .image(let replacement) = restored.record.content else { return XCTFail(restored.message) }
        XCTAssertNotEqual(replacement, id)
        XCTAssertNotNil(UIImage(contentsOfFile: archive.imageURL(replacement).path))
        XCTAssertFalse(restored.refining)
        guard case .solid(let volume) = try await relay.create("Now make this in 3D",
            refining:.solid(nil),reference:.photo(archive.imageURL(replacement))) else {
            return XCTFail("Expected a model from the saved photo")
        }
        XCTAssertEqual(volume.parts.first?.last,1193046)

        XCTAssertEqual(restored.record.position, saved?.position)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let corrupt = folder.appending(path: "bad.jpg")
        try Data("invalid".utf8).write(to: corrupt)
        do {
            _ = try await relay.create("An invalid photo", refining: .photo(corrupt))
            XCTFail("Invalid JPEG accepted")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cannotDecodeContentData)
        }
    }
    #endif
}
