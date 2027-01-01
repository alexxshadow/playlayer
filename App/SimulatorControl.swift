#if DEBUG && targetEnvironment(simulator)
import RealityKit
import simd
import SwiftUI

// Only enabled by UI tests. XCUI cannot address the children of an immersive
// attachment directly, so exercise the keyboard on the same composer in a window.
struct ComposerTest: View {
    let room: Room
    var body: some View {
        let refineTest = ProcessInfo.processInfo.arguments.contains("-refine-test")
        Group {
            if let layer = room.layers.values.first {
                if layer.record.content?.html == "<p>Before</p>" {
                    Panel(room: room, layer: layer)
                } else if let html = layer.record.content?.html {
                    Text(html)
                } else {
                    Composer(room: room, layer: layer)
                }
            } else {
                ProgressView()
            }
        }
        // A full wall attachment uses physical units. Keep its corner controls
        // inside the test window at the simulator's points-per-metre scale.
        .frame(width: refineTest ? 880 : 590, height: refineTest ? 580 : 400)
        .task {
            let wall = Wall(pose: matrix_identity_float4x4, size: [3, 2])
            room.setWall(wall)
            let end = V3(0.54, 0.34, 0)
            room.preview(wall.id, from: .zero, to: end)
            room.finish(wall.id, to: end)
            if refineTest, let layer = room.layers.values.first {
                room.display(.custom("<p>Before</p>"), on: layer)
            }
        }
    }
}

extension Room {
    // Deterministic wall-local samples exercise real entities, storage, routing and
    // WebKit inside the immersive scene. This cannot test hardware ray targeting.
    func rehearse() async throws {
        try await Task.sleep(for: .seconds(1))
        if ProcessInfo.processInfo.arguments.contains("-solid-preview") {
            try await previewSculptures()
            try await Task.sleep(for: .seconds(45))
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-photo-test") {
            try await previewPhotos()
            try await Task.sleep(for: .seconds(15))
            return
        }
        // Go through RealityKit's collision scene as well as the math used
        // by the app. Pinch targeting on hardware still needs a real room.
        for _ in 0..<100 where readyCount < 2 { try await Task.sleep(for: .milliseconds(25)) }
        guard let scene = root.scene else { throw URLError(.resourceUnavailable) }
        let head = V3(0,1.45,0)
        for aim: V3 in [[0,1.45,-1.85],[1.85,1.45,-0.25]] {
            let hits = scene.raycast(origin: head, direction: normalize(aim-head), length: 4,
                                     query: .nearest, mask: .all, relativeTo: root)
            print("Rehearsal wall", aim, readyCount, "collision hits", hits.count, hits.first?.position as Any)
            guard let hit = hits.first, let tag = hit.entity.components[WallTarget.self],
                  hit.entity.components.has(InputTargetComponent.self),
                  hit.entity.components.has(ModelComponent.self),
                  let pick = pickWall(from: head, through: aim), pick.id == tag.id,
                  distance(hit.position,aim) < 0.04 else { throw URLError(.cannotParseResponse) }
        }
        let first = try await trace(from: [-1.19,0.69,0], to: [-0.045,-0.06,0])
        if ProcessInfo.processInfo.arguments.contains("-release-preview") {
            guard layers.count == 1, first.editing,
                  root.findEntity(named: first.id.uuidString)?.isActive == true else {
                throw URLError(.resourceUnavailable)
            }
            print("Rehearsal composer active")
            try await Task.sleep(for: .seconds(55))
            return
        }
        display(.custom("<svg viewBox='0 0 100 60'><circle cx='50' cy='30' r='19' fill='#ffb26c'/></svg>"), on: first)
        print("Rehearsal first layer ready")
        for _ in 0..<400 where first.pendingCelebration { try await Task.sleep(for: .milliseconds(50)) }
        guard let burst = root.findEntity(named: "Confetti"), burst.parent === root else {
            print("Rehearsal burst check", first.pendingCelebration, first.revision, first.editing)
            throw URLError(.cannotDecodeContentData)
        }
        for _ in 0..<20 where !burst.isActive { try await Task.sleep(for: .milliseconds(20)) }
        guard burst.isActive else { throw URLError(.cannotDecodeContentData) }
        print("Rehearsal room confetti", burst.children.count)
        try await Task.sleep(for: .seconds(1))
        let grip = WallTarget(id: first.id, isGrip: true)
        let start = V3(-0.62, 1.42, -1.85)
        let end = start + V3(-0.15, -0.20, 0)
        handleDrag(grip, start: start, point: start, ended: false)
        handleDrag(grip, start: start, point: end, ended: true)
        let second = try await trace(from: [1.19,-0.06,0], to: [0.045,0.69,0])
        guard layers.count == 2, first.record.anchorID != first.id,
              let left = root.findEntity(named: first.id.uuidString), left.isActive,
              let right = root.findEntity(named: second.id.uuidString), right.isActive,
              left.position.x < -0.7, right.position.x > 0.6,
              right.children.contains(where: { $0.isActive && $0.components.has(ViewAttachmentComponent.self) })
        else { throw URLError(.cannotParseResponse) }
        try await Task.sleep(for: .seconds(10))
    }

    private func previewSculptures() async throws {
        for (x,prompt): (Float,String) in [(-0.61,"A teal teapot"),(0.61,"A yellow robot")] {
            preview(frontID, from:[x-0.5,-0.28,0], to:[x+0.5,0.50,0])
            let pinch = V3(-0.2,1.32,-0.8)
            guard beginPull(at: pinch) else { throw URLError(.cannotParseResponse) }
            for tick in 0...36 {
                pull(to: pinch + V3(0,0,Float(tick)*0.018))
                try await Task.sleep(for: .milliseconds(45))
            }
            endPinch()
            guard let layer = layers.values.first(where: { $0.editing }) else { throw URLError(.cannotParseResponse) }
            try await Task.sleep(for: .milliseconds(600))
            layer.prompt = prompt
            submit(layer)
            await layer.task?.value
            guard case .solid = layer.record.content else { throw URLError(.cannotDecodeContentData) }
            print("Native sculpture ready", prompt)
        }
    }

    private func previewPhotos() async throws {
        // A square with contrasting bands makes stretching and side gutters visible.
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256)).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 128, width: 256, height: 128))
            UIColor.systemOrange.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 98, y: 98, width: 60, height: 60))
        }
        for (a, b): (V3,V3) in [([-1.32,-0.04,0], [0.21,0.63,0]), ([0.32,-0.38,0], [0.95,0.86,0])] {
            let layer = try await trace(from: a, to: b)
            display(try archive.storeImage(photo), on: layer)
        }
        try await Task.sleep(for: .seconds(1))
        // Keep the simulator compositor drawing while the two attachments settle.
        for step in 0..<60 {
            preview(frontID, from: [-1.1,-0.17,0], to: [-1.1 + Float(step) / 70,-0.48,0])
            try await Task.sleep(for: .milliseconds(35))
        }
        resetGesture()
    }

    private func trace(from: V3, to: V3) async throws -> Layer {
        let origin = V3(0,1.45,-1.85)
        let eye = V3(0,1.45,0)
        for i in 0...48 {
            let t = Float(i) / 48
            let point = from + (to - from) * V3(min(1, t * 2), max(0, t * 2 - 1), 0)
            drag(frontID, start: from+origin, point: eye + 0.8*(point+origin-eye), ended: false)
            try await Task.sleep(for: .milliseconds(55))
        }
        endPinch()
        endPinch()
        guard let placed = layers.values.first(where: { $0.editing }) else { throw URLError(.resourceUnavailable) }
        try await Task.sleep(for: .seconds(2))
        return placed
    }
}
#endif
