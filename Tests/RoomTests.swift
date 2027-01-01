import XCTest
import simd
import RealityKit
import SwiftUI
import ARKit
@testable import Playlayer

final class RoomTests: XCTestCase {
    let front = Wall(pose: matrix_identity_float4x4, size: [3, 2])

    func testLegacyRelocationSurvivesArchiveUpgrade() throws {
        let folder = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let archive = Archive(folder:folder)
        let initial = Record(id:UUID(),weld:Weld(wall:front, from:.zero,to:[1,1,0]))
        try archive.save([initial])
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:archive.url)) as? [[String:Any]])
        let placement = UUID()
        rows[0]["legacyAnchorID"] = placement.uuidString
        try JSONSerialization.data(withJSONObject:rows).write(to:archive.url)
        let restored = try XCTUnwrap(archive.load().first)
        XCTAssertEqual(restored.anchorID,placement)
        try archive.save([restored])
        XCTAssertEqual(try archive.load().first?.anchorID,placement)
    }

    func testEarlyVerticalSurfaces() {
        XCTAssertTrue(front.accepts(.none))
        XCTAssertTrue(front.accepts(.wall))
        for label: SurfaceClassification in [.ceiling,.floor,.window,.door,.seat,.cabinet,.table,.tv] {
            XCTAssertFalse(front.accepts(label))
        }
        let small = Wall(pose: matrix_identity_float4x4, size: [0.42,0.31])
        XCTAssertTrue(small.accepts(.wall))
        XCTAssertFalse(small.accepts(.none))
        let strip = Wall(pose: matrix_identity_float4x4, size: [3,2],
                         vertices: [[-1,-1],[-0.95,-1],[-0.95,1],[-1,1]])
        XCTAssertFalse(strip.accepts(.none))
    }

    func testCorners() {
        for x: Float in [-1, 1] {
            for y: Float in [-1, 1] {
                let w = Weld(wall: front, from: [x, y, 0.8], to: [-x, -y, -0.4])
                XCTAssertEqual(w.size, [2, 2])
                XCTAssertEqual(w.center, .zero)
                XCTAssertTrue(w.valid)
                XCTAssertEqual(w.pose.columns.3, [0, 0, 0.004, 1])
            }
        }
        XCTAssertFalse(Weld(wall: front, from: .zero, to: [0.3, 0.3, 0]).valid)
        XCTAssertEqual(Weld(wall: front, from: [-4, 5, 0], to: [2, -3, 0]).size, front.size)
    }

    @MainActor
    func testHighestScannedContactAndGravity() throws {
        let room = Room()
        var desk = Matrix(simd_quatf(angle: -.pi/2, axis: [1,0,0]))
        desk.columns.3 = [0,0.79,-1,1]
        room.setWall(Wall(pose:desk,size:[1,0.8]))
        XCTAssertTrue(room.scanStatus.contains("1 horizontal"))
        XCTAssertNil(room.landing(below:[1,1.2,-1]))
        desk.columns.3.y = 0
        room.setWall(Wall(pose:desk,size:[4,4]))
        XCTAssertEqual(try XCTUnwrap(room.landing(below:[0,1.2,-1])),0.794,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(room.landing(below:[1,1.2,-1])),0.004,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(room.landing(below:[0,0.5,-1])),0.004,accuracy:0.001)
        let fall = ObjectDrop(base:[0,1.2,-1], started:5)
        XCTAssertEqual(fall.height(at:5.2,landing:0.794),1.0038,accuracy:0.001)
        XCTAssertEqual(fall.height(at:6,landing:0.794),0.794,accuracy:0.001)
    }

    func testRemoteGrabDepthAndIndependentLateralTravel() {
        let transform = Transform(translation:[0,1.4,-2])
        var pinch = ObjectPinch(initial:transform, center:.zero, gain:2, viewer:[0,1.4,0], hand:[0,1.2,-0.5])
        let pull = pinch.transform(delta:[0.18,0,0.24],span:nil)
        XCTAssertEqual(pull.translation.x,0.36,accuracy:0.001)
        XCTAssertGreaterThan(pull.translation.z,-0.8)
        let push = pinch.transform(delta:[-0.2,0,-0.10],span:nil)
        XCTAssertEqual(push.translation.x,-0.40,accuracy:0.001)
        XCTAssertLessThan(push.translation.z,-2)
        var near = ObjectPinch(initial:transform, center:.zero, gain:1, viewer:[0,1.4,0], hand:[0,1.4,-2])
        XCTAssertEqual(near.transform(delta:[0.1,0,0.1],span:nil).translation.z,-1.9,accuracy:0.001)
    }

    func testCarryAroundWearerWithWalkingAndTwoHandScale() {
        let eye = V3(0,1.4,0)
        let start = V3(0.12,1.2,-0.6)
        let offset = V3(0,0,0.25)
        let initial = Transform(translation: [0,1.4,-2.25])
        var hold = ObjectPinch(initial:initial, center:offset, gain:3, viewer:eye, hand:start)
        let span = V3(0.3,0,0)
        _ = hold.transform(delta:.zero, span:span)
        let walk = V3(0.45,0.2,-0.3)
        for degrees in [45,90,135,179,180,181,225,270,315,360] {
            let rotation = simd_quatf(angle:Float(degrees) * .pi/180, axis:[0,1,0])
            let head = Transform(rotation:rotation,translation:eye + walk)
            let hand = eye + walk + rotation.act(start - eye)
            let pose = hold.transform(delta: hand - start, span:rotation.act(span), head:head.matrix)
            let center = pose.translation + pose.rotation.act(pose.scale * offset)
            let expected = eye + walk + rotation.act([0,0,-2])
            XCTAssertEqual(distance(center, expected),0,accuracy:0.001)
            XCTAssertEqual(pose.scale.x,1,accuracy:0.001)
            XCTAssertEqual(distance(pose.rotation.act([0,1,0]),V3(0,1,0)),0,accuracy:0.001)
        }
        let back = Transform(rotation:simd_quatf(angle:.pi,axis:[0,1,0]), translation:eye)
        let hand = eye + back.rotation.act(start - eye + V3(0.2,0.3,0))
        let preview = hold.transform(delta:hand-start,span:nil,head:back.matrix)
        let pivot = preview.translation + preview.rotation.act(offset)
        XCTAssertEqual(pivot.x,-0.6,accuracy:0.001)
        XCTAssertEqual(pivot.y,2.3,accuracy:0.001)
        XCTAssertEqual(pivot.z,2,accuracy:0.001)
    }

    func testGroundedPinchesKeepOffCenterPivotAndIgnoreHeadAndHandDrift() {
        let initial = Transform(rotation:simd_quatf(angle:0.32,axis:[0,1,0]),translation:[-1,0.3,2])
        let offset = V3(0.06,0,0.3)
        let center = initial.translation + initial.rotation.act(offset)
        var hold = ObjectPinch(initial: initial, center: offset, gain: 3, viewer:[0,1.5,0],
                               hand:[0,1.2,-0.45], restingHeight:0.004)
        let head = Transform(rotation:simd_quatf(angle:1.8, axis:[0,1,0]), translation:[0.6,1.8,-0.3])
        let first = hold.transform(delta:[0.035,0.04,0.07], span:[0.30,0,0])
        XCTAssertEqual(distance(first.translation,initial.translation),0,accuracy:0.0001)
        let turned = hold.transform(delta:[0.4,0.25,0.3], span:[0,0.27,-0.36],head:head.matrix)
        XCTAssertEqual(turned.scale.x,1.5,accuracy:0.001)
        XCTAssertEqual(distance(turned.translation + turned.rotation.act(turned.scale * offset),center),0,accuracy:0.001)
        XCTAssertEqual(distance(turned.rotation.act([0,1,0]),V3(0,1,0)),0,accuracy:0.001)
        XCTAssertEqual(distance(turned.rotation.act([1,0,0]),initial.rotation.act([0,0,-1])),0,accuracy:0.001)
        let vertical = hold.transform(delta:.zero, span:[0,0.45,0])
        XCTAssertEqual(distance(vertical.translation,turned.translation),0,accuracy:0.001)
        hold.finishAdjustment(at:turned)
        let oneHand = hold.transform(delta:[0.3,0.6,0.3], span:nil)
        XCTAssertEqual(distance(oneHand.translation,turned.translation),0,accuracy:0.001)
        let next = hold.transform(delta:.zero, span:[-0.4,0,0])
        XCTAssertEqual(distance(next.translation,turned.translation),0,accuracy:0.001)
    }

    func testVerticalSurface() throws {
        var extent = Matrix(simd_quatf(angle: .pi / 2, axis: [0,0,1]))
        extent.columns.3 = [2,1,1,1]
        let wall = try XCTUnwrap(Wall(id: UUID(), anchor: extent,
            points: [[-0.5,0,-1.5],[0.5,0,-1.5],[0.5,0,1.5],[-0.5,0,1.5]],
            triangles: [0,1,2,0,2,3], viewer: .zero))
        XCTAssertEqual(wall.size.x, 3, accuracy: 0.001)
        XCTAssertEqual(wall.size.y, 1, accuracy: 0.001)
        XCTAssertLessThan(distance(wall.pose.columns.1.xyz, [0,1,0]), 0.000001)
        XCTAssertEqual(wall.pose.columns.2.x, -1, accuracy: 0.001)
        XCTAssertEqual(wall.transform(at: [0.4, 0.2]).columns.3.z, 1.4, accuracy: 0.001)
    }

    @MainActor
    func testIndependentLayersPersistenceAndLoss() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = Archive(folder: folder)
        let room = Room(archive: archive)
        room.setWall(front)
        room.preview(front.id, from: .zero, to: [1,1,0])
        room.loseWall(front.id)
        room.finish(front.id, to: [1,1,0])
        XCTAssertTrue(room.layers.isEmpty)
        room.setWall(front)
        room.preview(front.id, from: [-1,1,0], to: .zero)
        room.finish(front.id, to: .zero)
        let first = try XCTUnwrap(room.layers.values.first)
        room.display(.custom("<p>First</p>"), on: first)
        let before = first.record.pose
        var right = Matrix(simd_quatf(angle: -.pi / 2, axis: [0,1,0]))
        right.columns.3 = [1.8,1.4,0,1]
        let second = Wall(pose: right, size: [3,2])
        room.setWall(second)
        room.preview(second.id, from: .zero, to: [0.8,0.9,0])
        room.finish(second.id, to: [0.8,0.9,0])
        room.loseWall(front.id)
        XCTAssertEqual(room.layers.count, 2)
        XCTAssertEqual(first.record.pose.columns.3, before.columns.3)
        room.stop()
        let restored = Room(archive: archive)
        await restored.run()
        XCTAssertEqual(restored.layers.count, 2)
        XCTAssertEqual(restored.layers[first.id]?.record.content?.html, "<p>First</p>")
        XCTAssertEqual(restored.layers[first.id]?.record.pose.columns.3, before.columns.3)
        restored.remove(first.id)
        XCTAssertEqual(try archive.load().count, 1)
        restored.stop()
    }

    func testRayProjectionAndBackface() throws {
        let eye = V3(0,0,2)
        let hit = try XCTUnwrap(front.project(viewer: eye, through: [0.25,-0.15,1]))
        XCTAssertEqual(hit,[0.5,-0.3,0])
        XCTAssertNil(front.project(viewer: eye, through: [0,0,3]))
        XCTAssertNil(front.project(viewer: [0,0,-1], through: .zero))
        XCTAssertNil(front.project(viewer: eye, through: [1,1,2]))
    }

    func testNotchBetweenSupportedCorners() {
        let wall = Wall(pose: matrix_identity_float4x4, size: [4,4],
            vertices: [[-2,-2],[2,-2],[2,2],[1,2],[1,0],[-1,0],[-1,2],[-2,2]],
            indices: [0,1,4,0,4,5,1,2,3,1,3,4,0,5,6,0,6,7])
        XCTAssertFalse(wall.contains([0,1]))
        XCTAssertFalse(wall.covers([-1.5,-1],[1.5,1]))
        let draft = Weld(wall: wall, from: [-1.5,-1,0], to: [1.5,1,0])
        XCTAssertEqual(draft.end.y, 0, accuracy: 0.001)
        XCTAssertTrue(draft.valid)
    }

    @MainActor
    func testLossReacquireAndRefinementRejectStaleGesture() {
        let room = Room()
        var pose = matrix_identity_float4x4
        pose.columns.3 = [0,1.45,-2,1]
        let wall = Wall(pose: pose, size: [2,2])
        let start = V3(-0.5,1,-2), end = V3(0.5,2,-2)
        room.setWall(wall)
        room.drag(wall.id,start: start,point: end,ended: false)
        XCTAssertFalse(room.feedback.isEmpty)
        room.loseWall(wall.id)
        room.setWall(wall)
        room.drag(wall.id,start: start,point: end,ended: true)
        XCTAssertTrue(room.layers.isEmpty)
        room.resetGesture()
        room.drag(wall.id,start: start,point: end,ended: false)
        pose.columns.3.z = -1
        room.setWall(Wall(id: wall.id,pose: pose,size: [2,2]))
        room.drag(wall.id,start: start,point: end,ended: true)
        XCTAssertTrue(room.layers.isEmpty)
        room.stop()
    }

    func testRelayAddresses() {
        for value in ["8.8.8.8", "10.0.0.1:9000", "demo.local.attacker", "1.2.3.4@demo.local", "127.0.0.1", "10.01.1.1"] {
            XCTAssertFalse(MacAddress.valid(value))
        }
        XCTAssertTrue(MacAddress.valid("demo.local"))
        XCTAssertTrue(MacAddress.valid("192.168.10.12"))
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testPinchPullRelayAndRoomReentry() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let archive = Archive(folder:dir)
        let room = Room(archive: archive)
        await room.run()
        defer { room.stop() }
        let left = V3(-0.2,1.35,-0.7)
        room.preview(room.frontID, from:[-0.44,-0.25,0], to:[0.44,0.25,0])
        XCTAssertTrue(room.beginPull(at:left))
        XCTAssertTrue(room.layers.isEmpty)
        XCTAssertTrue(room.pulling)
        XCTAssertFalse(room.beginPull(at:left + [0,0,0.18]))
        room.drag(room.frontID, start:[-0.44,1.2,-1.85], point:[0.7,2,-1.85], ended:false)
        room.pull(to:left + [0,0,0.42])
        XCTAssertTrue(room.layers.isEmpty)
        room.endPinch()
        room.endPinch()
        let layer = try XCTUnwrap(room.layers.values.first)
        XCTAssertEqual(room.layers.count,1)
        XCTAssertEqual(layer.record.size.x,0.88,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(layer.record.depth),0.48,accuracy:0.001)
        XCTAssertTrue(layer.editing)
        let previousMac = UserDefaults.standard.string(forKey: "mac")
        defer { UserDefaults.standard.set(previousMac, forKey: "mac") }
        room.mac = "127.0.0.1"
        layer.prompt = "Create me a teapot"
        room.submit(layer)
        XCTAssertTrue(layer.generating)
        await layer.task?.value
        XCTAssertFalse(layer.editing)
        guard case .solid(let model) = layer.record.content else { return XCTFail("Expected native model") }
        XCTAssertTrue(model.valid)
        XCTAssertEqual(model.parts.first?.last,13532626)
        let object = try XCTUnwrap(room.root.findEntity(named:"Sculpture"))
        let box = object.visualBounds(relativeTo: object.parent)
        XCTAssertGreaterThan(box.min.z,0)
        XCTAssertLessThan(box.max.z,0.48)
        XCTAssertGreaterThan(box.extents.x,0.65)
        XCTAssertGreaterThan(box.extents.z,0.32)
        var table = Matrix(simd_quatf(angle: -.pi/2, axis: [1,0,0]))
        table.columns.3 = [0,0.75,-0.95,1]
        let surface = Wall(pose: table, size: [3,3])
        let wallPose = layer.record.anchorID
        let hand = V3(0,1.2,-0.55)
        room.manipulate(layer.id, from: hand, to: hand)
        room.manipulate(layer.id, from: hand, to: hand + [0,0,0.2], second:hand + [0.3,0,0.2])
        room.manipulate(layer.id, from: hand, to: hand + [0,0,0.2], second:hand + [0,0,0.65])
        let released = object.visualBounds(relativeTo: room.root).min.y
        XCTAssertGreaterThan(released,0.9)
        room.endPinch()
        try await Task.sleep(for:.milliseconds(30))
        XCTAssertTrue(room.needsSurface)
        XCTAssertEqual(object.visualBounds(relativeTo:room.root).min.y,released,accuracy:0.002)
        room.setWall(surface)
        XCTAssertEqual(layer.record.anchorID,wallPose)
        for _ in 0..<100 where layer.record.anchorID == wallPose { try await Task.sleep(for:.milliseconds(12)) }
        XCTAssertNotEqual(layer.record.anchorID,wallPose)
        XCTAssertFalse(room.needsSurface)
        XCTAssertEqual(object.visualBounds(relativeTo: room.root).min.y,0.754,accuracy:0.002)
        XCTAssertEqual(try XCTUnwrap(layer.record.spatialScale),1.5,accuracy:0.001)
        XCTAssertEqual(layer.record.pose.columns.0.z,1,accuracy:0.001)
        XCTAssertGreaterThan(layer.record.position.z,-1.4)
        room.loseWall(room.frontID)
        XCTAssertTrue(object.parent?.isEnabled == true)
        room.stop()
        await room.run()
        let floating = try XCTUnwrap(room.root.findEntity(named:"Sculpture"))
        XCTAssertEqual(try XCTUnwrap(floating.parent).scale.x,1.5,accuracy:0.001)
        let current = try XCTUnwrap(room.layers[layer.id])
        room.setWall(surface)
        let grip = WallTarget(id: layer.id, isGrip: true)
        let start = V3(0,1.23,-1.36)
        let before = current.record.anchorID
        room.handleDrag(grip,start:start,point:start,ended:false)
        room.handleDrag(grip,start:start,point:start + [-0.05,0.12,0.03],ended:false)
        let lifted = floating.visualBounds(relativeTo: room.root)
        XCTAssertGreaterThan(lifted.min.y,0.84)
        XCTAssertLessThan(lifted.center.x,-0.02)
        room.endPinch()
        for _ in 0..<100 where current.record.anchorID == before { try await Task.sleep(for:.milliseconds(12)) }
        let placed = floating.visualBounds(relativeTo: room.root)
        XCTAssertEqual(placed.min.y,0.754,accuracy:0.002)
        XCTAssertTrue(floating.parent?.isEnabled == true)
        XCTAssertEqual(try XCTUnwrap(current.record.spatialScale),1.5,accuracy:0.001)
        XCTAssertEqual(current.record.pose.columns.0.z,1,accuracy:0.001)
        room.stop()
        await room.run()
        let restored = try XCTUnwrap(room.root.findEntity(named:"Sculpture"))
        XCTAssertEqual(restored.visualBounds(relativeTo: room.root).min.y,0.754,accuracy:0.002)
        XCTAssertEqual(room.layers[layer.id]?.record.depth,layer.record.depth)
        let base = V3(0,0.78,-0.71)
        room.manipulate(layer.id,from:base,to:base)
        room.manipulate(layer.id,from:base,to:base + [0,0.3,0])
        XCTAssertGreaterThan(restored.visualBounds(relativeTo: room.root).min.y,1.0)
        room.endPinch(cancelled:true)
        XCTAssertEqual(restored.visualBounds(relativeTo: room.root).min.y,0.754,accuracy:0.002)
        room.setWall(surface)
        var ground = table
        ground.columns.3.y = 0
        room.setWall(Wall(pose:ground, size:[10,10]))
        let beforeDrop = try XCTUnwrap(room.layers[layer.id]).record.anchorID
        room.manipulate(layer.id,from:base,to:base + [0.2,0.2,0])
        room.endPinch()
        room.loseWall(surface.id)
        // A falling model can pass within a centimetre of the ground a
        // frame before contact. Wait for the landing anchor to be saved.
        for _ in 0..<100 where room.layers[layer.id]?.record.anchorID == beforeDrop {
            try await Task.sleep(for:.milliseconds(12))
        }
        XCTAssertNotEqual(room.layers[layer.id]?.record.anchorID,beforeDrop)
        XCTAssertEqual(restored.visualBounds(relativeTo: room.root).min.y,0.004,accuracy:0.002)

        // Move both hands together, lift one, rotate, scale, then open
        // one hand early. The base must stay put throughout and after saving.
        let settled = restored.visualBounds(relativeTo: room.root)
        let modelPanel = try XCTUnwrap(restored.parent)
        let oldSize = modelPanel.scale.x
        let firstHand = V3(-0.15,1.05,-0.65)
        room.manipulate(layer.id,from:firstHand,to:firstHand)
        room.manipulate(layer.id,from:firstHand,to:firstHand + [0.02,0.02,0.02])
        room.manipulate(layer.id,from:firstHand,to:firstHand,second:firstHand + [0.4,0,0])
        let drift = firstHand + V3(-0.31,0.32,0.29)
        room.manipulate(layer.id,from:firstHand,to:drift,second:drift + [0,0.24,-0.32])
        let rotated = restored.visualBounds(relativeTo:room.root)
        XCTAssertEqual(rotated.min.y,settled.min.y,accuracy:0.001)
        XCTAssertEqual(rotated.center.x,settled.center.x,accuracy:0.001)
        XCTAssertEqual(rotated.center.z,settled.center.z,accuracy:0.001)
        XCTAssertEqual(modelPanel.scale.x,oldSize,accuracy:0.001)
        XCTAssertEqual(modelPanel.orientation.act([0,1,0]).y,1,accuracy:0.001)
        room.manipulate(layer.id,from:firstHand,to:drift,second:drift + [0,0.15,-0.20])
        let resized = restored.visualBounds(relativeTo:room.root)
        XCTAssertEqual(resized.min.y,settled.min.y,accuracy:0.001)
        XCTAssertEqual(resized.center.x,settled.center.x,accuracy:0.001)
        XCTAssertEqual(resized.center.z,settled.center.z,accuracy:0.001)
        XCTAssertEqual(modelPanel.scale.x,oldSize * 0.625,accuracy:0.001)
        room.transferGrip(layer.id,to:drift)
        room.manipulate(layer.id,from:drift,to:drift + [0.3,0.35,0.1])
        room.endPinch()
        XCTAssertEqual(distance(restored.visualBounds(relativeTo:room.root).center,resized.center),0,accuracy:0.001)
        let saved = try XCTUnwrap(archive.load().first)
        XCTAssertEqual(saved.pose.columns.1.y,1,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(saved.spatialScale),oldSize * 0.625,accuracy:0.001)
        // Carry the same object from the floor to a shelf behind the original seat.
        let beforeCarry = restored.visualBounds(relativeTo:room.root).center
        let here = try XCTUnwrap(room.layers[layer.id])
        let previousAnchor = here.record.anchorID
        let eye = room.simulatedHead.columns.3.xyz
        var shelf = table
        shelf.columns.3 = [-beforeCarry.x,0.92,-beforeCarry.z,1]
        room.setWall(Wall(pose:shelf,size:[1.5,1.5]))
        let primary = eye + V3(0, -0.18,-0.6)
        room.manipulate(here.id,from:primary,to:primary)
        let halfTurn = simd_quatf(angle:.pi, axis:[0,1,0])
        room.simulatedHead = Transform(rotation:halfTurn,translation:eye).matrix
        let behind = eye + halfTurn.act(primary-eye + V3(0,0.55,0))
        room.manipulate(here.id,from:primary,to:behind)
        let held = restored.visualBounds(relativeTo:room.root)
        XCTAssertGreaterThan(held.center.z,0)
        XCTAssertGreaterThan(held.min.y,0.92)
        room.transferGrip(here.id,to:behind)
        XCTAssertEqual(distance(restored.visualBounds(relativeTo:room.root).center,held.center),0,accuracy:0.002)
        room.endPinch()
        room.simulatedHead = Transform(translation:eye).matrix
        for _ in 0..<100 where here.record.anchorID == previousAnchor { try await Task.sleep(for:.milliseconds(12)) }
        XCTAssertNotEqual(here.record.anchorID,previousAnchor)
        let landed = restored.visualBounds(relativeTo:room.root)
        XCTAssertEqual(landed.min.y,0.924,accuracy:0.002)
        XCTAssertEqual(landed.center.z,held.center.z,accuracy:0.002)
    }

    @MainActor
    func testPullProjectsOntoSideWallAndCancelsCleanly() async throws {
        let folder = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let room = Room(archive: Archive(folder:folder))
        defer { room.stop() }
        var pose = Matrix(simd_quatf(angle: -.pi/2, axis: [0,1,0]))
        pose.columns.3 = [1,1.45,0,1]
        let wall = Wall(pose:pose,size:[2,2])
        room.setWall(wall)
        let draft = Weld(wall:wall,from:.zero,to:[0.6,0.45,0])
        var depth = PullDepth(origin:.zero,weld:draft,eye:[0,1.45,0])
        depth.pull(to:[0,1,1])
        XCTAssertEqual(depth.depth,0.06,accuracy:0.001)
        depth.pull(to:[-0.3,1,0])
        XCTAssertEqual(depth.depth,0.36,accuracy:0.001)
        depth.pull(to:[-2,1,0])
        XCTAssertLessThan(depth.depth,0.81)
        room.preview(wall.id, from:.zero, to:[0.7,0.5,0])
        XCTAssertTrue(room.beginPull(at:.zero))
        room.endPinch(cancelled:true)
        XCTAssertTrue(room.layers.isEmpty)
        room.preview(wall.id, from:.zero, to:[0.7,0.5,0])
        room.endPinch()
        XCTAssertNil(try XCTUnwrap(room.layers.values.first).record.depth)
    }

    @MainActor
    func testSolidBoundsAndInvalidGeometry() throws {
        for kind in 0...4 {
            let model = Sculpture(parts:[[Float(kind),0,0,0,1,1,1,0,0,0,12648430]])
            let result = try XCTUnwrap(SculptureRenderer.make(model,size:[0.7,0.55],depth:0.45))
            XCTAssertFalse(result.children.isEmpty)
            XCTAssertTrue(result.components.has(CollisionComponent.self))
        }
        XCTAssertFalse(Sculpture(parts:[[0,0,0,0,1,1,1,0,0,0,Float.nan]]).valid)
        XCTAssertFalse(Sculpture(parts:[[0,0,0,0,0,1,1,0,0,0,0]]).valid)
    }
    @MainActor
    func testReleaseWithoutFinalPointShowsOneComposer() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = Room(archive: Archive(folder: folder))
        defer { room.stop() }
        var pose = matrix_identity_float4x4
        pose.columns.3 = [0,1.45,-2,1]
        let wall = Wall(pose: pose, size: [3,2])
        room.setWall(wall)
        let target = WallTarget(id: wall.id)
        let a = V3(-0.6,1.8,-2), b = V3(0.3,1.2,-2)
        room.handleDrag(target, start: a, point: a, ended: false)
        room.handleDrag(target, start: a, point: b, ended: false)
        room.endPinch()
        room.endPinch()
        let layer = try XCTUnwrap(room.layers.values.first)
        XCTAssertEqual(room.layers.count, 1)
        XCTAssertTrue(layer.editing)
        XCTAssertNil(layer.record.content)
        XCTAssertEqual(layer.record.size.x, 0.9, accuracy: 0.001)
        XCTAssertEqual(layer.record.size.y, 0.6, accuracy: 0.001)
        let panel = try XCTUnwrap(room.root.findEntity(named: layer.id.uuidString))
        XCTAssertTrue(panel.isEnabled)
        XCTAssertTrue(panel.children.contains { $0.components.has(ViewAttachmentComponent.self) })
        XCTAssertEqual(try room.archive.load().count, 1)
    }

    @MainActor
    func testCancelledLostOrTinyStrokeDoesNotOpenComposer() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = Room(archive: Archive(folder: folder))
        defer { room.stop() }
        var pose = matrix_identity_float4x4
        pose.columns.3 = [0,1.45,-2,1]
        let wall = Wall(pose: pose,size: [3,2])
        room.setWall(wall)
        let a = V3(-0.6,1.8,-2), b = V3(0.3,1.2,-2)
        room.drag(wall.id,start: a,point: b,ended: false)
        room.endPinch(cancelled: true)
        room.endPinch()
        room.drag(wall.id,start: a,point: b,ended: false)
        room.loseWall(wall.id)
        room.setWall(wall)
        room.endPinch()
        room.drag(wall.id,start: a,point: a+[0.1,0.1,0],ended: false)
        room.endPinch()
        XCTAssertTrue(room.layers.isEmpty)
        XCTAssertTrue(room.feedback.contains("36"))
        room.drag(wall.id,start: a,point: b,ended: false)
        room.endPinch()
        XCTAssertEqual(room.layers.count,1)
    }

    @MainActor
    func testDrawingAfterQuarterTurnsAndChangingGestureTargets() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = Room(archive: Archive(folder: folder))
        defer { room.stop() }
        var surfaces: [Wall] = []
        let eye = V3(0,1.45,0)
        for i in 0..<4 {
            var pose = Matrix(simd_quatf(angle: Float(i) * .pi / 2, axis: [0,1,0]))
            pose.columns.3 = SIMD4(eye - pose.columns.2.xyz * 2, 1)
            let wall = Wall(pose: pose, size: [4, 2.6])
            room.setWall(wall)
            surfaces.append(wall)
        }
        for _ in 0..<150 {
            if room.root.children.filter({ $0.components.has(CollisionComponent.self) }).count == 4 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(room.root.children.filter({ $0.components.has(CollisionComponent.self) }).count, 4)
        for (i,wall) in surfaces.enumerated() {
            let a = (wall.pose * SIMD4<Float>(-0.6,0.35,0,1)).xyz
            let b = (wall.pose * SIMD4<Float>(0.1,-0.25,0,1)).xyz
            room.drag(wall.id, start: a, point: a, ended: false)
            var updated = wall.pose
            updated.columns.3 += wall.pose.columns.0 * 0.02
            room.setWall(Wall(id: wall.id, pose: updated, size: [4.04,2.6]))
            let neighbour = surfaces[(i+1)%4].id
            room.drag(neighbour, start: a, point: b, ended: false)
            room.drag(neighbour, start: a, point: b, ended: true)
            XCTAssertEqual(room.layers.count, i+1)
            let center = (a+b)/2 + wall.pose.columns.2.xyz * 0.004
            XCTAssertTrue(room.layers.values.contains { distance($0.record.position, center) < 0.001 })
        }
        XCTAssertEqual(try room.archive.load().count, 4)
    }

    @MainActor
    func testCancelRefinementKeepsOriginal() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = Room(archive: Archive(folder: folder))
        await room.run()
        defer { room.stop() }
        room.preview(room.frontID, from: .zero, to: [0.8, 0.5, 0])
        room.finish(room.frontID, to: [0.8, 0.5, 0])
        let layer = try XCTUnwrap(room.layers.values.first)
        room.display(.custom("<p>Original</p>"), on: layer)
        let id = layer.record.anchorID
        room.edit(layer, listen: false)
        XCTAssertTrue(layer.refining)
        layer.prompt = "Change the colour"
        room.closeComposer(layer)
        XCTAssertFalse(layer.refining)
        XCTAssertFalse(layer.editing)
        XCTAssertEqual(layer.record.anchorID, id)
        XCTAssertEqual(layer.revision, 1)
        XCTAssertEqual(layer.prompt, "")
        XCTAssertEqual(try room.archive.load().first?.content?.html, "<p>Original</p>")
        room.edit(layer, listen: false, refining: false)
        XCTAssertFalse(layer.refining)
    }

    @MainActor
    func testGripMovesSameAttachmentBetweenWallsAndRestoresOnlyCustomLayers() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = Archive(folder: folder)
        let room = Room(archive: archive)
        await room.run()
        room.preview(room.frontID, from: [-0.4,-0.3,0], to: [0.4,0.3,0])
        room.finish(room.frontID, to: [0.4,0.3,0])
        let layer = try XCTUnwrap(room.layers.values.first)
        room.display(.custom("<p>Hello</p>"), on: layer)
        let panel = try XCTUnwrap(room.root.findEntity(named: layer.id.uuidString))
        let handle = try XCTUnwrap(panel.findEntity(named: "Move"))
        let grip = try XCTUnwrap(handle.components[WallTarget.self])
        XCTAssertTrue(grip.isGrip)
        let start = V3(0, 1.18, -1.85)
        let edge = V3(1.78, 1.18, -1.85)
        room.handleDrag(grip, start: start, point: edge, ended: false)
        XCTAssertEqual(panel.position.x, 1.4, accuracy: 0.001)
        room.resetGesture()
        XCTAssertEqual(panel.position.x, 0, accuracy: 0.001)
        let right = V3(1.85, 1.18, -0.25)
        room.handleDrag(grip, start: start, point: right, ended: false)
        room.handleDrag(grip, start: start, point: right, ended: true)
        XCTAssertTrue(panel === room.root.findEntity(named: layer.id.uuidString))
        XCTAssertEqual(layer.revision, 1)
        XCTAssertNotEqual(layer.id, layer.record.anchorID)
        XCTAssertEqual(layer.record.position.x, 1.846, accuracy: 0.001)
        XCTAssertEqual(layer.record.position.y, 1.45, accuracy: 0.001)
        XCTAssertEqual(layer.record.position.z, -0.25, accuracy: 0.001)
        room.stop()
        var legacy = Record(id: UUID(), weld: Weld(wall: front, from: .zero, to: [1,1,0]))
        legacy.content = .local("Drift")
        try archive.save(try archive.load() + [legacy])
        await room.run()
        XCTAssertEqual(room.layers.count, 1)
        let restored = try XCTUnwrap(room.layers[layer.id])
        XCTAssertEqual(restored.record.content?.html, "<p>Hello</p>")
        XCTAssertEqual(restored.record.anchorID, layer.record.anchorID)
        XCTAssertEqual(restored.record.position, layer.record.position)
        XCTAssertEqual(room.root.findEntity(named: layer.id.uuidString)?.isEnabled, true)
        room.stop()
    }

    @MainActor
    func testInterruptedMoveKeepsSavedPose() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = Room(archive: Archive(folder: folder))
        await room.run()
        defer { room.stop() }
        room.preview(room.frontID, from: [-0.4,-0.3,0], to: [0.4,0.3,0])
        room.finish(room.frontID, to: [0.4,0.3,0])
        let layer = try XCTUnwrap(room.layers.values.first)
        room.display(.custom("<div>Test</div>"), on: layer)
        let grip = WallTarget(id: layer.id, isGrip: true)
        let start = V3(0, 1.18, -1.85), end = V3(0.5, 1.18, -1.85)
        room.handleDrag(grip, start: start, point: end, ended: false)
        room.loseWall(room.frontID)
        room.handleDrag(grip, start: start, point: end, ended: true)
        XCTAssertEqual(try room.archive.load().first?.position.x, 0)
        XCTAssertEqual(layer.id, layer.record.anchorID)
        XCTAssertEqual(room.root.findEntity(named: layer.id.uuidString)?.isEnabled, false)
    }

    @MainActor
    func testReadyGridsPersistAndRepeatedPlacementRecovers() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = Archive(folder: folder)
        let room = Room(archive: archive)
        defer { room.stop() }
        var pose = matrix_identity_float4x4
        pose.columns.3 = [0, 1.45, -2, 1]
        let wall = Wall(pose: pose, size: [4, 3])
        room.setWall(wall)
        let target = try XCTUnwrap(room.root.children.first)
        for _ in 0..<150 where !target.components.has(CollisionComponent.self) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(target.components.has(ModelComponent.self))
        try await Task.sleep(for: .seconds(2))
        room.setWall(Wall(id: wall.id, pose: pose, size: [4.1, 3]))
        XCTAssertTrue(target.components.has(ModelComponent.self))
        XCTAssertTrue(target.components.has(CollisionComponent.self))
        XCTAssertTrue(target.components.has(InputTargetComponent.self))

        // A rejected pinch can finish without a separate GestureState reset.
        let outside = V3(4, 1, -2)
        room.drag(wall.id, start: outside, point: outside, ended: false)
        room.drag(wall.id, start: outside, point: outside, ended: true)
        for i in 0..<12 {
            if i == 1 { room.setAddingLayer(true) }
            let start = V3(-1.8 + Float(i % 4) * 0.9, 0.3 + Float(i / 4) * 0.7, -2)
            let end = start + V3(0.6, 0.45, 0)
            room.drag(wall.id, start: start, point: end, ended: false)
            room.drag(wall.id, start: start, point: end, ended: true)
            XCTAssertEqual(room.layers.count, i + 1)
            XCTAssertFalse(room.addingLayer)
        }
        XCTAssertEqual(try archive.load().count, 12)
        room.loseWall(wall.id)
        room.setWall(wall)
        for _ in 0..<150 where room.readyCount == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(room.root.children.contains { $0.components.has(ModelComponent.self) })
    }

    @MainActor
    func testRayPicksAroundRoomAndConfettiOnlyOnReveal() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let room = Room(archive: Archive(folder: folder))
        defer { room.stop() }
        let head = V3(0,1.45,0)
        let surfaces = (0..<4).map { i in
            var pose = Matrix(simd_quatf(angle: .pi * Float(i)/2, axis: [0,1,0]))
            pose.columns.3 = SIMD4(head - pose.columns.2.xyz * 2, 1)
            return Wall(pose: pose, size: [4,2.5])
        }
        for wall in surfaces { room.setWall(wall) }
        for _ in 0..<150 where room.readyCount < 4 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(room.readyCount,4)
        for (index, wall) in surfaces.enumerated() {
            let distant = surfaces[(index+2)%4]
            let a = (wall.pose * SIMD4<Float>(-0.45,0.28,0,1)).xyz
            let b = (wall.pose * SIMD4<Float>(0.45,-0.28,0,1)).xyz
            room.lookToward(from: head, through: a)
            let hit = try XCTUnwrap(room.pickWall(from: head, through: head + (a-head)*0.4, preferred: distant.id))
            XCTAssertEqual(hit.id,wall.id)
            XCTAssertLessThan(distance(hit.point,a),0.001)
            let offset = wall.pose.columns.0.xyz * 0.07
            let initial = head + (a + offset - head)*0.4
            let point = head + (b + offset - head)*0.4
            let corrected = room.strokePoint(on: hit.id, origin: hit.point, initial: initial, point: point)
            XCTAssertLessThan(distance(corrected,b),0.001)
            room.handleDrag(WallTarget(id: hit.id), start: hit.point, point: hit.point, ended: false)
            room.handleDrag(WallTarget(id: hit.id), start: hit.point, point: corrected, ended: true)
            XCTAssertEqual(room.layers.count,index+1)
        }
        let layer = try XCTUnwrap(room.layers.values.first)
        room.display(.custom("<b>Done</b>"),on: layer)
        room.revealed(layer, revision: 0)
        XCTAssertNil(room.root.findEntity(named: "Confetti"))
        room.revealed(layer, revision: layer.revision)
        let burst = try XCTUnwrap(room.root.findEntity(named: "Confetti"))
        XCTAssertTrue(burst.parent === room.root)
        XCTAssertGreaterThanOrEqual(burst.children.count,10)
        let bit = try XCTUnwrap(burst.children.first)
        let before = bit.position
        try await Task.sleep(for: .milliseconds(110))
        XCTAssertGreaterThan(bit.position.z, before.z)
        XCTAssertGreaterThan(bit.position.y, before.y)
        room.revealed(layer, revision: layer.revision)
        XCTAssertTrue(room.root.findEntity(named: "Confetti") === burst)
        room.remove(layer.id)
        XCTAssertNil(burst.parent)
        room.loseWall(surfaces[1].id)
        XCTAssertEqual(room.readyCount,3)
        XCTAssertNil(room.pickWall(from: head, through: surfaces[1].pose.columns.3.xyz))
    }
    #endif
}
