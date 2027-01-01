import ARKit
import Metal
import RealityKit
import SwiftUI

@Observable @MainActor
final class Layer: Identifiable {
    let id: UUID
    var record: Record
    var prompt = ""
    var message = ""
    let speech = Dictation()
    var editing: Bool
    var refining = false
    var usePrevious = true
    var generating = false
    var waiting = false
    var revision = 0
    var pendingCelebration = false
    var task: Task<Void, Never>?
    var saved = true
    init(_ record: Record) {
        self.record = record
        id = record.id
        editing = record.content == nil
    }

    func cancel() {
        speech.stop()
        task?.cancel()
        task = nil
        generating = false
        waiting = false
    }
}

@Observable @MainActor
final class Room {
    var opened = false
    var launching = false
    var error = ""
    var feedback = ""
    var layers: [UUID: Layer] = [:]
    var mac = UserDefaults.standard.string(forKey: "mac") ?? MacAddress.defaultName {
        didSet { UserDefaults.standard.set(mac, forKey: "mac") }
    }
    let root = Entity()
    let archive: Archive
    private var retiredImages = Set<UUID>()
    #if targetEnvironment(simulator)
    static let frontSize = V2(3.6, 2.5)
    let frontID = UUID()
    #endif
    private var walls: [UUID: Wall] = [:]
    private var surfaces: [UUID: Wall] = [:]
    private func supportPlane(_ id: UUID?) -> Wall? {
        guard let id else { return nil }
        return walls[id] ?? surfaces[id]
    }
    var hasWall: Bool { !walls.isEmpty }
    private var targets: [UUID: Entity] = [:]
    private var targetTasks: [UUID: Task<Void, Never>] = [:]
    private var targetShapes: [UUID: ShapeResource] = [:]
    var readyCount: Int { targetShapes.count }
    private var waitingForScan = Set<UUID>()
    var needsSurface: Bool { !waitingForScan.isEmpty }
    var scanStatus: String {
        if needsSurface { return "Look beneath the object to scan a desk or floor" }
        let bases = surfaces.isEmpty ? "Look down to scan the floor or desk" :
            (surfaces.count == 1 ? "1 horizontal surface" : "\(surfaces.count) horizontal surfaces")
        guard readyCount > 0 else { return "Scan a wall · " + bases }
        let count = readyCount == 1 ? "1 wall" : "\(readyCount) walls"
        return count + " · " + bases + (facingID == nil ? " · Look at a grid" : "")
    }
    private var facingID: UUID?
    private var effects: [UUID: Entity] = [:]
    private var pendingTargets = Set<UUID>()
    private(set) var addingLayer = false
    private var panels: [UUID: Entity] = [:]
    private var move: LayerMove?
    @ObservationIgnored private var drops: [UUID: Task<Void,Never>] = [:]
    private var relocating = false
    private var weld: Weld?
    private var depthPull: PullDepth?
    var pulling: Bool { depthPull != nil }
    private var seam: Seam?
    private var toolbar: Entity?
    private var trackedPanels: [UUID: Matrix] = [:]
    private var strokeBlocked = false
    #if targetEnvironment(simulator)
    var simulatedHead = Transform(translation:[0,1.45,0]).matrix
    #endif
    private var devicePose: Matrix? {
        #if targetEnvironment(simulator)
        return simulatedHead
        #else
        guard let tracking, tracking.state == .running,
              let head = tracking.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()), head.isTracked else { return nil }
        return head.originFromAnchorTransform
        #endif
    }
    private var viewer: V3? { devicePose?.columns.3.xyz }
    private var session: ARKitSession?
    private var tracking: WorldTrackingProvider?
    private var ready = Set<UUID>()
    private var pendingRemoval = Set<UUID>()
    private var archiveReadable = true
    private var lastGeneration: Task<Void, Never>?

    init(archive: Archive = Archive()) {
        self.archive = archive
    }

    func addToolbar(exit: @escaping () -> Void) {
        let entity = Entity()
        entity.components.set(ViewAttachmentComponent(rootView: Tools(room: self, exit: exit)))
        entity.position = [0, 1.21, -1.12]
        root.addChild(entity)
        toolbar = entity
    }

    func run() async {
        opened = true
        error = ""
        do {
            for (index, var item) in try archive.load().enumerated() {
                if item.completionOrder == nil, item.content != nil { item.completionOrder = index }
                if case .local = item.content {
                    pendingRemoval.insert(item.anchorID)
                    continue
                }
                layers[item.id] = Layer(item)
                ready.insert(item.id)
            }
        } catch {
            archiveReadable = false
            self.error = "Couldn’t open saved layers. Changes won’t be saved."
        }
        #if targetEnvironment(simulator)
        for layer in layers.values { trackedPanels[layer.id] = layer.record.pose }
        var front = matrix_identity_float4x4
        front.columns.3 = [0, 1.45, -1.85, 1]
        setWall(Wall(id: frontID, pose: front, size: Self.frontSize))
        var side = Matrix(simd_quatf(angle: -.pi / 2, axis: [0, 1, 0]))
        side.columns.3 = [1.85, 1.45, -0.25, 1]
        setWall(Wall(pose: side, size: [3, 2.5]))
        #else
        await trackRoom()
        #endif
    }

    private func trackRoom() async {
        let ar = ARKitSession()
        let world = WorldTrackingProvider()
        let planes = PlaneDetectionProvider(alignments: [.vertical, .horizontal])
        guard WorldTrackingProvider.isSupported && PlaneDetectionProvider.isSupported else {
            error = "Wall tracking isn’t available."
            return
        }
        session = ar
        tracking = world
        let permissions = await ar.requestAuthorization(for: [.worldSensing])
        guard !Task.isCancelled, permissions[.worldSensing] == .allowed else {
            error = "Allow World Sensing in Settings to draw on walls."
            return
        }
        do {
            try await ar.run([world, planes])
            // Subscribe before positioning the toolbar. A slow first headset
            // pose must not delay receiving the other walls in the room.
            if viewer != nil {
                for anchor in planes.allAnchors { updatePlane(anchor) }
            }
            async let watchdog: Void = monitor(planes)
            async let anchors: Void = followAnchors(world)
            async let surfaces: Void = followPlanes(planes)
            for _ in 0..<25 {
                if let head = world.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()) {
                    let pose = head.originFromAnchorTransform
                    let forward = simd_normalize(V3(-pose.columns.2.x, 0, -pose.columns.2.z))
                    toolbar?.position = pose.columns.3.xyz + forward * 1.12 - V3(0, 0.33, 0)
                    toolbar?.orientation = simd_quatf(angle: atan2(-forward.x, -forward.z), axis: [0, 1, 0])
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            for await event in ar.events {
                if Task.isCancelled { break }
                if case .dataProviderStateChanged(_, let state, let failure) = event,
                   state == .stopped || failure != nil {
                    error = "Tracking stopped. Leave and reopen the room."
                    clearSurfaces()
                    ar.stop()
                    break
                }
            }
            _ = await (anchors, surfaces, watchdog)
        } catch {
            if !Task.isCancelled { self.error = "Couldn’t start tracking. Try reopening the room." }
        }
    }

    private func clearSurfaces() {
        for id in Array(walls.keys) + Array(surfaces.keys) { loseWall(id) }
        for entity in panels.values { entity.isEnabled = false }
    }

    private func monitor(_ planes: PlaneDetectionProvider) async {
        var interrupted = true
        var nextSweep = 0.0
        while !Task.isCancelled && planes.state != .stopped {
            if planes.state != .running || viewer == nil {
                if !interrupted || hasWall || !surfaces.isEmpty { clearSurfaces() }
                interrupted = true
            } else if interrupted || CACurrentMediaTime() >= nextSweep {
                interrupted = false
                // Recover missed additions and removals, including updates that
                // arrived while a head pose was unavailable during a turn.
                let live = planes.allAnchors
                let ids = Set(live.map(\.id))
                for id in Array(walls.keys) + Array(surfaces.keys) where !ids.contains(id) { loseWall(id) }
                for plane in live where supportPlane(plane.id) == nil { updatePlane(plane) }
                nextSweep = CACurrentMediaTime() + 0.75
            }
            if let tracking, tracking.state == .running,
               let head = tracking.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()), head.isTracked {
                let pose = head.originFromAnchorTransform
                lookToward(from: pose.columns.3.xyz, through: pose.columns.3.xyz - pose.columns.2.xyz)
            }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
    }

    private func followPlanes(_ planes: PlaneDetectionProvider) async {
        for await update in planes.anchorUpdates {
            guard !Task.isCancelled else { break }
            if update.event == .removed || planes.state != .running { loseWall(update.anchor.id) }
            else { updatePlane(update.anchor) }
        }
    }

    private func updatePlane(_ plane: PlaneAnchor) {
        guard let viewer,
              let wall = Wall(plane: plane, viewer: viewer),
              (wall.horizontal || wall.accepts(plane.surfaceClassification)) else {
            loseWall(plane.id)
            return
        }
        setWall(wall)
    }

    private func followAnchors(_ world: WorldTrackingProvider) async {
        for await update in world.anchorUpdates {
            guard !Task.isCancelled else { break }
            let anchor = update.anchor
            guard let layer = layers.values.first(where: { $0.record.anchorID == anchor.id }) else {
                if pendingRemoval.contains(anchor.id), update.event != .removed { removeAnchor(anchor.id) }
                continue
            }
            if update.event == .removed || !anchor.isTracked {
                trackedPanels.removeValue(forKey: layer.id)
                hide(layer)
            } else {
                trackedPanels[layer.id] = anchor.originFromAnchorTransform
                refreshPanel(layer, at: anchor.originFromAnchorTransform)
            }
        }
    }

    func setWall(_ wall: Wall) {
        if wall.horizontal {
            surfaces[wall.id] = wall
            refreshPanels()
            return
        }
        if let old = weld, old.wall.id == wall.id {
            let change = wall.pose.inverse * old.wall.pose
            let a = (change * SIMD4(old.start.x,old.start.y,0,1)).xyz
            let b = (change * SIMD4(old.end.x,old.end.y,0,1)).xyz
            if abs(a.z) > 0.025 || abs(b.z) > 0.025 || change.columns.2.z < 0.995 || !wall.contains(a.xy) {
                rejectStroke()
            } else {
                weld = Weld(wall: wall, from: a, to: b)
                if let weld {
                    seam?.draw(weld)
                    if let depthPull { seam?.extrude(weld, depth: depthPull.depth) }
                }
            }
        }
        let target = targets[wall.id] ?? Entity()
        if target.parent == nil {
            target.components.set(WallTarget(id: wall.id))
            target.components.set(InputTargetComponent(allowedInputTypes: [.indirect]))
            targets[wall.id] = target
            root.addChild(target)
        }
        target.transform = Transform(matrix: wall.pose)
        let changed = walls[wall.id]?.vertices != wall.vertices || walls[wall.id]?.indices != wall.indices
        if changed {
            if weld?.wall.id == wall.id {
                pendingTargets.insert(wall.id)
                DiscoveryGrid.update(wall, on: target)
            } else {
                fitTarget(target, to: wall)
            }
        }
        walls[wall.id] = wall
        refreshPanels()
    }

    private func fitTarget(_ target: Entity, to wall: Wall) {
        // A rectangular collider can intercept pinches on another wall
        // through a notch. Keep the mesh and input footprint identical.
        let id = wall.id
        targetTasks.removeValue(forKey: id)?.cancel()
        guard wall.vertices.count <= 65536, wall.indices.count.isMultiple(of: 3),
              !wall.indices.isEmpty, wall.indices.allSatisfy({ Int($0) < wall.vertices.count }) else { return }
        let points = wall.vertices.map { V3($0, 0) }
        var faces = wall.indices.map { UInt16($0) }
        for i in stride(from: 0, to: faces.count, by: 3) {
            let a = wall.vertices[Int(faces[i])]
            let b = wall.vertices[Int(faces[i+1])] - a
            let c = wall.vertices[Int(faces[i+2])] - a
            if b.x * c.y < b.y * c.x { faces.swapAt(i+1, i+2) }
        }
        targetTasks[id] = Task { [weak self, weak target] in
            do {
                let shape = try await ShapeResource.generateStaticMesh(positions: points, faceIndices: faces)
                guard !Task.isCancelled, let self, let target, targets[id] === target,
                      let latest = walls[id] else { return }
                if weld?.wall.id == id {
                    pendingTargets.insert(id)
                    targetTasks[id] = nil
                    return
                }
                targetShapes[id] = shape
                updateTarget(target, shape)
                DiscoveryGrid.update(latest, on: target)
                highlight(id)
                targetTasks[id] = nil
            } catch {
                guard !Task.isCancelled, let self, let target, targets[id] === target else { return }
                targetTasks[id] = nil
                loseWall(id)
            }
        }
    }

    private func updateTarget(_ target: Entity, _ mesh: ShapeResource) {
        let shape = addingLayer ? mesh.offsetBy(translation: [0, 0, 0.025]) : mesh
        target.components.set(CollisionComponent(shapes: [shape], isStatic: true))
    }

    // Test the actual triangles along the targeting ray. Keep RealityKit's
    // target as the tie-breaker for overlapping scans of the same surface.
    func pickWall(from eye: V3, through point: V3, preferred: UUID? = nil) -> (id: UUID, point: V3)? {
        var best: (id: UUID, point: V3)?
        var nearest = Float.infinity
        for id in targetShapes.keys {
            guard let wall = walls[id], let hit = wall.project(viewer: eye, through: point),
                  wall.contains(hit.xy) else { continue }
            let world = (wall.pose * SIMD4(hit,1)).xyz
            let depth = distance(eye, world) - (id == preferred ? 0.01 : 0)
            if depth < nearest {
                nearest = depth
                best = (id,world)
            }
        }
        return best
    }

    func lookToward(from eye: V3, through point: V3) {
        let current = pickWall(from: eye, through: point)?.id
        guard current != facingID else { return }
        let old = facingID
        facingID = current
        if let old { highlight(old) }
        if let current { highlight(current) }
    }

    func strokePoint(on id: UUID, origin: V3, initial: V3, point: V3) -> V3 {
        guard let wall = walls[id], let viewer,
              let a = wall.project(viewer: viewer, through: initial),
              let b = wall.project(viewer: viewer, through: point) else {
            return origin + (point - initial)
        }
        return origin + (wall.pose * SIMD4(b - a,0)).xyz
    }

    private func highlight(_ id: UUID) {
        guard let target = targets[id] else { return }
        target.components.set(OpacityComponent(opacity: addingLayer || facingID == id ? 1 : 0.38))
    }

    func setAddingLayer(_ active: Bool) {
        guard active != addingLayer else { return }
        resetGesture()
        addingLayer = active
        for layer in layers.values {
            if active { layer.speech.stop() }
            updateGrip(layer)
        }
        for (id, shape) in targetShapes {
            highlight(id)
            if let target = targets[id] { updateTarget(target, shape) }
        }
    }

    func loseWall(_ id: UUID) {
        let lostSurface = surfaces.removeValue(forKey: id) != nil
        if facingID == id { facingID = nil }
        pendingTargets.remove(id)
        targetTasks.removeValue(forKey: id)?.cancel()
        targetShapes.removeValue(forKey: id)
        if weld?.wall.id == id { rejectStroke() }
        if move?.wallID == id || move?.sourceID == id {
            cancelMove()
            strokeBlocked = true
        }
        targets.removeValue(forKey: id)?.removeFromParent()
        guard walls.removeValue(forKey: id) != nil || lostSurface else { return }
        refreshPanels()
    }

    private func rejectStroke() {
        cancel()
        strokeBlocked = true
        feedback = "Release and try again inside the wall"
    }

    func resetGesture() {
        cancel()
        if !relocating { cancelMove() }
        strokeBlocked = false
        feedback = ""
    }

    // Both the last spatial event and the SwiftUI gesture can report release.
    // Consume the displayed draft once. The hand may already have recoiled
    // by the time the final event reaches the app.
    func beginPull(at hand: V3) -> Bool {
        guard !strokeBlocked, let viewer, let weld, weld.valid,
              walls[weld.wall.id] != nil, depthPull == nil else { return false }
        let draft = PullDepth(origin: hand, weld: weld, eye: viewer)
        guard draft.limit >= 0.06 else { return false }
        depthPull = draft
        pull(to: hand)
        return true
    }

    func pull(to point: V3) {
        guard var draft = depthPull, let weld else { return }
        draft.pull(to: point)
        depthPull = draft
        seam?.extrude(weld, depth: draft.depth)
        feedback = "\(weld.feedback) × \(Int(draft.depth*100)) cm · Release both to finish"
    }

    func endPinch(cancelled: Bool = false) {
        guard !cancelled, !strokeBlocked, viewer != nil else { resetGesture(); return }
        if let draft = weld, walls[draft.wall.id] != nil {
            strokeBlocked = false
            place(draft, depth: depthPull?.depth)
        } else if let draft = move, !relocating, let layer = layers[draft.layerID] {
            if draft.pinch != nil && draft.pinch?.adjustingBase != true {
                drop(draft, layer: layer)
            } else if draft.canDrop {
                commitMove(draft, layer: layer)
            }
            resetGesture()
        } else if weld != nil || move != nil {
            resetGesture()
        }
    }

    func drag(_ id: UUID, start: V3, point: V3, ended: Bool) {
        // A short pinch may begin and end in one input update.
        defer { if ended { resetGesture() } }
        guard !strokeBlocked, let viewer else { rejectStroke(); return }
        let wallID = weld?.wall.id ?? id
        guard let wall = walls[wallID],
              let end = wall.project(viewer: viewer, through: point) else { rejectStroke(); return }
        let first: V3
        if let weld {
            first = V3(weld.start,0)
        } else {
            guard !ended, let hit = wall.project(viewer: viewer, through: start),
                  wall.contains(hit.xy) else { rejectStroke(); return }
            first = hit
        }
        if pulling { return }
        if ended { finish(wallID, to: end) }
        else { preview(wallID, from: first, to: end) }
    }

    func preview(_ id: UUID, from: V3, to: V3) {
        guard let wall = walls[id], weld == nil || weld?.wall.id == id else { return }
        if seam == nil {
            let outline = Seam()
            root.addChild(outline.root)
            seam = outline
        }
        let draft = Weld(wall: wall, from: from, to: to)
        weld = draft
        feedback = draft.valid ? "\(draft.feedback) · Pinch and pull with your other hand for 3D" : draft.feedback
        seam?.draw(draft)
    }

    func cancel() {
        depthPull = nil
        guard let id = weld?.wall.id else { return }
        weld = nil
        if pendingTargets.remove(id) != nil, let wall = walls[id], let target = targets[id] {
            fitTarget(target, to: wall)
        }
        seam?.root.removeFromParent()
        seam = nil
        feedback = ""

    }

    func finish(_ id: UUID, to: V3) {
        guard let draft = weld, draft.wall.id == id else { return }
        let final = Weld(wall: draft.wall, from: V3(draft.start, 0), to: to)
        place(final)
    }

    private func place(_ final: Weld, depth: Float? = nil) {
        cancel()
        guard final.valid else { feedback = "Draw at least 36 × 25 cm"; return }
        setAddingLayer(false)
        let anchor = WorldAnchor(originFromAnchorTransform: final.pose)
        var record = Record(id: anchor.id, weld: final)
        record.depth = depth
        let layer = Layer(record)
        layers[anchor.id] = layer
        trackedPanels[layer.id] = final.pose
        refreshPanel(layer, at: final.pose)
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-dictation-test") { listen(to: layer) }
        ready.insert(layer.id)
        save()
        #else
        listen(to: layer)
        guard let tracking else { layer.saved = false; return }
        layer.saved = false
        Task {
            do {
                try await tracking.addAnchor(anchor)
                guard layers[layer.id] === layer else { try await tracking.removeAnchor(anchor); return }
                layer.saved = true
                ready.insert(layer.id)
                save()
            } catch {
                if layers[layer.id] === layer { self.error = "New layer is available for this session only." }
            }
        }
        #endif
    }

    // A remembered WorldAnchor alone is not proof of a wall. Refit its
    // footprint to a matching current plane before displaying the layer.
    private func refreshPanels() {
        for (id, pose) in trackedPanels {
            if let layer = layers[id] { refreshPanel(layer, at: pose) }
        }
    }

    private func refreshPanel(_ layer: Layer, at pose: Matrix) {
        if drops[layer.id] != nil { return }
        if let move, move.layerID == layer.id {
            if move.scale != nil { return }
            if let wall = supportPlane(move.wallID), wall.supports(move.pose, size: layer.record.size, depth: layer.record.depth),
               supportPlane(move.sourceID)?.supports(pose, size: layer.record.size) == true {
                return
            }
            self.move = nil
            strokeBlocked = true
        }
        if let scale = layer.record.spatialScale, case .solid = layer.record.content {
            show(layer, at: pose, horizontal: false)
            panels[layer.id]?.scale = .init(repeating: scale)
            return
        }
        var best: (gap: Float, pose: Matrix, horizontal: Bool)?
        for plane in Array(walls.values) + Array(surfaces.values) {
            let local = plane.pose.inverse * pose
            let gap = abs(local.columns.3.z - 0.004)
            guard gap < (best?.0 ?? .infinity),
                  plane.supports(pose, size: layer.record.size, depth: layer.record.depth) else { continue }
            var fitted = pose
            fitted.columns.3 = plane.transform(at: local.columns.3.xyz.xy).columns.3
            best = (gap, plane.displayPose(at: fitted, size: layer.record.size, depth: layer.record.depth), plane.horizontal)
        }
        if let best { show(layer, at: best.pose, horizontal: best.horizontal) }
        else { hide(layer) }
    }

    private func hide(_ layer: Layer) {
        cancelDrop(layer.id)
        if move?.layerID == layer.id {
            move = nil
            strokeBlocked = true
        }
        if layer.speech.busy { layer.speech.stop() }
        panels[layer.id]?.isEnabled = false
    }

    private func show(_ layer: Layer, at pose: Matrix, horizontal: Bool) {
        let entity = panels[layer.id] ?? Entity()
        if entity.parent == nil {
            entity.name = layer.id.uuidString
            let display = Entity()
            display.name = "Controls"
            display.components.set(ViewAttachmentComponent(rootView: Panel(room: self, layer: layer)))
            entity.addChild(display)
            entity.addChild(makeGrip(for: layer))
            root.addChild(entity)
            panels[layer.id] = entity
            if case .solid(let model) = layer.record.content, let depth = layer.record.depth,
               let object = SculptureRenderer.make(model, size: layer.record.size, depth: depth) {
                entity.addChild(object)
            }
            updateGrip(layer)
        }
        seatObject(on: entity, for: layer, horizontal: horizontal)
        entity.transform = Transform(matrix: pose)
        entity.isEnabled = true
    }

    private func seatObject(on panel: Entity, for layer: Layer, horizontal: Bool) {
        guard let object = panel.findEntity(named: "Sculpture") else { return }
        let bounds = object.visualBounds(relativeTo: panel)
        let base = -layer.record.size.y / 2
        object.position.y += horizontal ? base - bounds.min.y : -bounds.center.y
    }

    func listen(to layer: Layer) {
        guard !layer.generating else { return }
        for other in layers.values where other !== layer && other.speech.busy { other.speech.stop() }
        layer.message = ""
        layer.speech.start { [weak self, weak layer] transcript, submit in
            guard let self, let layer, layer.editing else { return }
            layer.prompt = transcript
            if submit { self.submit(layer) }
        }
    }

    func edit(_ layer: Layer, listen: Bool = true, refining: Bool = true) {
        guard !layer.generating else { return }
        layer.refining = refining && layer.record.content != nil
        layer.editing = true
        updateGrip(layer)
        if listen { self.listen(to: layer) }
    }

    func closeComposer(_ layer: Layer) {
        guard layer.record.content != nil else { remove(layer.id); return }
        layer.cancel()
        layer.editing = false
        layer.refining = false
        layer.message = ""
        layer.prompt = ""
        updateGrip(layer)
    }

    // Read the latest successful output after any preceding queued job.
    // Drafts, cancellations, and room-anchor updates never win this selection.
    func reference(for layer: Layer) -> MacRelay.Reference? {
        guard layer.record.depth != nil, !layer.refining, layer.usePrevious,
              let latest = layers.values.filter({ $0.id != layer.id && $0.record.content != nil })
                .max(by: { ($0.record.completionOrder ?? -1) < ($1.record.completionOrder ?? -1) }) else { return nil }
        switch latest.record.content {
        case .image(let id): return .photo(archive.imageURL(id))
        case .custom(let html): return .page(html)
        case .solid(let object): return .model(object)
        default: return nil
        }
    }

    func submit(_ layer: Layer) {
        let prompt = layer.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !layer.generating, layer.editing else { return }
        let promptLimit = layer.record.depth == nil ? 360 : 2048
        guard prompt.utf16.count <= promptLimit else { layer.message = "Use up to \(promptLimit) characters."; return }
        let source: MacRelay.Source?
        if layer.record.depth != nil {
            if layer.refining, case .solid(let previous) = layer.record.content {
                source = .solid(previous)
            } else {
                source = .solid(nil)
            }
        } else if layer.refining {
            switch layer.record.content {
            case .custom(let html): source = .html(html)
            case .image(let id): source = .photo(archive.imageURL(id))
            default:
                layer.message = "Couldn’t open the original. Try starting over."
                return
            }
        } else { source = nil }
        // The Mac accepts one request per headset at a time. A second panel
        // can be placed and described while the first one is still rendering.
        let previous = lastGeneration
        let relay = MacRelay(name: mac)
        layer.generating = true
        layer.message = ""
        layer.waiting = previous != nil
        layer.task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            layer.waiting = false
            do {
                let reference = self.reference(for: layer)
                let result = try await relay.create(prompt, refining: source, reference: reference)
                try Task.checkCancellation()
                switch result {
                case .solid(let model): display(.solid(model), on: layer)
                case .html(let html): display(.custom(html), on: layer)
                case .image(let data): display(try archive.storeImage(data), on: layer)
                }
            } catch {
                if !Task.isCancelled {
                    layer.generating = false
                    switch (error as? URLError)?.code {
                    case .unsupportedURL where layer.refining:
                        layer.message = "Update Playlayer on your Mac to refine."
                    case .resourceUnavailable: layer.message = "Your Mac is busy. Try again in a moment."
                    case .timedOut: layer.message = "That took too long. Tap to retry."
                    case .cannotParseResponse: layer.message = "The build didn’t finish. Tap Create to retry."
                    case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet:
                        layer.message = "Can’t reach your Mac. Check the connection and retry."
                    default: layer.message = layer.refining ? "Couldn’t refine this. Try again." : "Couldn’t create this layer. Try again."
                    }
                }
            }
        }
        lastGeneration = layer.task
    }

    func display(_ content: LayerContent, on layer: Layer) {
        if case .solid(let model) = content {
            guard let depth = layer.record.depth,
                  let object = SculptureRenderer.make(model, size: layer.record.size, depth: depth) else {
                layer.cancel()
                layer.message = "The model couldn’t open. Tap Create to retry."
                return
            }
            if let panel = panels[layer.id] {
                panel.findEntity(named: "Sculpture")?.removeFromParent()
                panel.addChild(object)
                seatObject(on: panel, for: layer, horizontal: layer.record.spatialScale == nil && layer.record.pose.columns.2.y > 0.995)
            }
        }
        layer.cancel()
        if case .image(let id) = layer.record.content { retiredImages.insert(id) }
        let last = layers.values.compactMap { $0.record.completionOrder }.max() ?? 0
        layer.record.completionOrder = last + 1
        layer.record.content = content
        layer.revision += 1
        layer.pendingCelebration = true
        layer.editing = false
        layer.refining = false
        updateGrip(layer)
        layer.prompt = ""
        layer.message = ""
        save()
        if case .solid = content { revealed(layer, revision: layer.revision) }
    }

    func revealed(_ layer: Layer, revision: Int) {
        guard layer.pendingCelebration, revision == layer.revision, !layer.editing,
              layers[layer.id] === layer, let panel = panels[layer.id], panel.isEnabled else { return }
        layer.pendingCelebration = false
        effects[layer.id]?.removeFromParent()
        let burst = Confetti.launch(at: panel.transform.matrix, size: layer.record.size, in: root)
        effects[layer.id] = burst
        Task { [weak self, weak layer, weak burst] in
            try? await Task.sleep(for: .seconds(2.3))
            guard let self, let layer, let burst, effects[layer.id] === burst else { return }
            effects[layer.id] = nil
            burst.removeFromParent()
        }
    }

    func remove(_ id: UUID) {
        cancelDrop(id)
        effects.removeValue(forKey: id)?.removeFromParent()
        guard let layer = layers.removeValue(forKey: id) else { return }
        if move?.layerID == id { move = nil }
        layer.cancel()
        if case .image(let imageID) = layer.record.content { retiredImages.insert(imageID) }
        panels.removeValue(forKey: id)?.removeFromParent()
        trackedPanels.removeValue(forKey: id)
        if layers.isEmpty { setAddingLayer(false) }
        ready.remove(id)
        save()
        removeAnchor(layer.record.anchorID)
    }

    private func removeAnchor(_ id: UUID) {
        guard let tracking else { return }
        pendingRemoval.insert(id)
        Task {
            do {
                try await tracking.removeAnchor(forID: id)
                pendingRemoval.remove(id)
            } catch { self.error = "Layer cleared. Couldn’t remove its tracking point." }
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard archiveReadable else { return false }
        do {
            try archive.save(layers.values.filter { ready.contains($0.id) }.map(\.record))
        } catch {
            self.error = "Couldn’t save layers on this device."
            return false
        }
        do {
            for id in retiredImages {
                let file = archive.imageURL(id)
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                retiredImages.remove(id)
            }
        }
        catch { self.error = "Couldn’t remove an old image." }
        return true
    }

    func stop() {
        cancel()
        session?.stop()
        session = nil
        tracking = nil
        for task in drops.values { task.cancel() }
        drops.removeAll()
        waitingForScan.removeAll()
        for layer in layers.values { layer.cancel() }
        lastGeneration = nil
        layers.removeAll()
        ready.removeAll()
        trackedPanels.removeAll()
        strokeBlocked = false
        move = nil
        relocating = false
        panels.removeAll()
        for task in targetTasks.values { task.cancel() }
        targetTasks.removeAll()
        targetShapes.removeAll()
        effects.removeAll()
        facingID = nil
        pendingTargets.removeAll()
        targets.removeAll()
        surfaces.removeAll()
        walls.removeAll()
        addingLayer = false
        root.children.removeAll()
        toolbar = nil
        feedback = ""
        opened = false
    }
}

extension Room {
    private func updateGrip(_ layer: Layer) {
        if let depth = layer.record.depth, let panel = panels[layer.id] {
            panel.findEntity(named: "Controls")?.position.z = depth + 0.006
            panel.findEntity(named: "Move")?.position.z = depth + 0.018
            if let object = panel.findEntity(named: "Sculpture") {
                object.isEnabled = !layer.editing
                if addingLayer || layer.editing {
                    object.components.remove(InputTargetComponent.self)
                } else {
                    object.components.set(WallTarget(id: layer.id, isObject: true))
                    object.components.set(InputTargetComponent())
                }
            }
        }
        panels[layer.id]?.findEntity(named: "Move")?.isEnabled =
            !addingLayer && !layer.editing && layer.record.content != nil
    }

    func transferGrip(_ id: UUID, to hand: V3) {
        guard let move, move.layerID == id, move.pinch != nil, !relocating else { return }
        if move.pinch?.adjustingBase == true, let panel = panels[id] {
            self.move?.pinch?.finishAdjustment(at: panel.transform)
            return
        }
        self.move = nil
        manipulate(id, from: hand, to: hand)
    }

    // A model drag follows the hand in room coordinates, including depth.
    // Always derive the preview from the original pose to avoid accumulating
    // rounding errors and to allow lifting a snapped model off the desk.
    func manipulate(_ id: UUID, from start: V3, to hand: V3, second: V3? = nil) {
        guard !relocating, !strokeBlocked, !addingLayer, let head = devicePose,
              let layer = layers[id], !layer.editing, case .solid = layer.record.content,
              let panel = panels[id], panel.isEnabled, let original = trackedPanels[id],
              let object = panel.findEntity(named: "Sculpture") else { return }
        let viewer = head.columns.3.xyz
        if move == nil {
            let bounds = object.visualBounds(relativeTo: panel)
            let reach = distance(viewer, panel.convert(position: bounds.center, to: root))
            // A saved 3D placement is already seated, including after
            // relocalisation while ARKit is still rediscovering the floor.
            let seated = drops[id] == nil && (layer.record.spatialScale != nil || original.columns.2.y > 0.995)
            let baseY = seated ? object.visualBounds(relativeTo: root).min.y : nil
            cancelDrop(id)
            let gain = distance(viewer, start) >= reach - 0.25 ? 1 : min(3, max(1,reach / 0.65))
            // A seated model can be lower than its original drawing box.
            // Recenter its local origin without moving it in the room.
            var initial = panel.transform
            initial.translation += initial.rotation.act(initial.scale * V3(0,bounds.center.y,0))
            let center = V3(bounds.center.x, 0, bounds.center.z)
            move = LayerMove(layerID: id, sourceID: nil, grabOffset: .zero, wallID: nil,
                             pose: original, scale: layer.record.spatialScale ?? 1,
                             pinch: ObjectPinch(initial: initial, center: center, gain: gain, viewer: viewer, hand: start,
                                                heading: ObjectPinch.yaw(head) ?? 0, restingHeight: baseY))
        }
        guard var draft = move, draft.layerID == id, var pinch = draft.pinch else { return }
        let preview = pinch.transform(delta: hand - start, span: second.map { $0 - hand }, head: head)
        draft.pinch = pinch
        panel.transform = preview
        seatObject(on: panel, for: layer, horizontal: false)
        let bounds = object.visualBounds(relativeTo: root)
        let base = V3(bounds.center.x, bounds.min.y, bounds.center.z)
        if pinch.adjustingBase, let height = pinch.restingHeight {
            panel.position.y += height - base.y
            feedback = ""
        } else if let height = landing(below: base) {
            // Prevent sinking into a surface, but keep upward travel direct.
            if height > base.y { panel.position.y += height - base.y }
            feedback = height >= base.y - 0.04 ? "Release to set down" : ""
        } else {
            feedback = "Look down to scan a desk or floor"
        }
        draft.scale = preview.scale.x
        draft.pose = Matrix(preview.rotation)
        draft.pose.columns.3 = SIMD4(panel.position, 1)
        draft.canDrop = true
        move = draft
    }

    func landing(below base: V3) -> Float? {
        surfaces.values.compactMap { $0.landingHeight(below: base) }.max()
    }

    private func cancelDrop(_ id: UUID) {
        drops.removeValue(forKey: id)?.cancel()
        waitingForScan.remove(id)
    }

    private func drop(_ draft: LayerMove, layer: Layer) {
        let id = layer.id
        guard let panel = panels[id], let object = panel.findEntity(named: "Sculpture") else { return }
        let bounds = object.visualBounds(relativeTo: root)
        let base = V3(bounds.center.x, bounds.min.y, bounds.center.z)
        let initialY = panel.position.y
        move = nil
        // Store only the supported pose. A new grab cancels this task and
        // continues from the visible pose, even halfway through the fall.
        drops[id] = Task { [weak self, weak panel, weak layer] in
            var fall: ObjectDrop?
            while !Task.isCancelled {
                guard let self, let layer, let panel, self.layers[id] === layer,
                      panel.isEnabled, self.viewer != nil else { break }
                if let contact = self.landing(below: base) {
                    let now = CACurrentMediaTime()
                    if fall == nil {
                        self.waitingForScan.remove(id)
                        fall = ObjectDrop(base: base, started: now)
                    }
                    guard let fall else { break }
                    let y = fall.height(at: now, landing: contact)
                    panel.position.y = initialY + y - base.y
                    if y <= contact && self.move == nil && !self.relocating {
                        var settled = draft
                        settled.pose.columns.3 = SIMD4(panel.position, 1)
                        self.drops[id] = nil
                        self.move = settled
                        self.commitMove(settled, layer: layer)
                        if !self.relocating { self.cancelMove() }
                        return
                    }
                } else {
                    // Wait for sensing instead of dropping into unmapped space.
                    self.waitingForScan.insert(id)
                    fall = nil
                }
                do { try await Task.sleep(for: .milliseconds(fall == nil ? 150 : 11)) }
                catch { return }
            }
            if !Task.isCancelled {
                self?.waitingForScan.remove(id)
                self?.drops[id] = nil
            }
        }
    }

    func handleDrag(_ target: WallTarget, start: V3, point: V3, ended: Bool) {
        if target.isObject || (target.isGrip && layers[target.id]?.record.depth != nil) {
            manipulate(target.id, from: start, to: point)
            if ended { endPinch() }
            return
        }
        guard target.isGrip else {
            drag(target.id, start: start, point: point, ended: ended)
            return
        }
        defer { if ended { resetGesture() } }
        guard !relocating, !strokeBlocked, !addingLayer, let viewer,
              let layer = layers[target.id], !layer.editing, let panel = panels[target.id],
              panel.isEnabled, trackedPanels[target.id] != nil else { return }
        let size = layer.record.size
        if move == nil {
            guard !ended, let pose = trackedPanels[layer.id],
                  let wall = walls.values.first(where: { $0.supports(pose, size: size) }),
                  let grab = wall.project(viewer: viewer, through: start) else { return }
            let center = (wall.pose.inverse * pose).columns.3.xyz.xy
            move = LayerMove(layerID: layer.id, sourceID: wall.id, grabOffset: grab.xy - center,
                             wallID: wall.id, pose: pose)
        }
        guard var draft = move, draft.layerID == layer.id else { return }
        var nearest: (wall: Wall, hit: V2, distance: Float)?
        for wall in walls.values {
            guard let hit = wall.project(viewer: viewer, through: point), wall.contains(hit.xy) else { continue }
            let distance = simd_distance_squared(viewer, (wall.pose * SIMD4(hit, 1)).xyz)
            if distance < (nearest?.distance ?? .infinity) { nearest = (wall, hit.xy, distance) }
        }
        move?.canDrop = false
        guard let nearest else {
            feedback = "Aim at a scanned surface"
            return
        }
        let plane = nearest.wall
        guard let center = plane.movedCenter(nearest.hit - draft.grabOffset, size: size) else {
            feedback = "Keep the whole layer on a wall"
            return
        }
        feedback = ""
        draft.canDrop = true
        draft.wallID = plane.id
        draft.pose = plane.transform(at: center)
        move = draft
        panel.transform = Transform(matrix: draft.pose)
        if ended { commitMove(draft, layer: layer) }
    }

    private func cancelMove() {
        guard let draft = move else { return }
        move = nil
        if let layer = layers[draft.layerID], let original = trackedPanels[draft.layerID] {
            refreshPanel(layer, at: original)
        }
    }

    private func commitMove(_ draft: LayerMove, layer: Layer) {
        guard let original = trackedPanels[layer.id],
              draft.scale != nil || distance(original.columns.3.xyz, draft.pose.columns.3.xyz) > 0.002 else { return }
        let anchor = WorldAnchor(originFromAnchorTransform: draft.pose)
        #if targetEnvironment(simulator)
        _ = saveMove(layer, anchor: anchor)
        #else
        guard let tracking, ready.contains(layer.id) else {
            error = "Couldn’t move this layer yet. Try again."
            return
        }
        relocating = true
        Task {
            do {
                try await tracking.addAnchor(anchor)
                guard self.tracking === tracking, layers[layer.id] === layer,
                      move?.layerID == layer.id, viewer != nil,
                      draft.scale != nil || supportPlane(draft.wallID)?.supports(draft.pose, size: layer.record.size, depth: layer.record.depth) == true,
                      saveMove(layer, anchor: anchor) else {
                    try await tracking.removeAnchor(anchor)
                    if self.tracking === tracking { relocating = false; cancelMove() }
                    return
                }
                relocating = false
            } catch {
                guard self.tracking === tracking else { return }
                relocating = false
                cancelMove()
                self.error = "Couldn’t move the layer. Try again."
            }
        }
        #endif
    }

    // Keep the old anchor until the new location is durable. The layer and
    // its attachment stay alive so an interactive page keeps its state.
    private func saveMove(_ layer: Layer, anchor: WorldAnchor) -> Bool {
        let original = layer.record
        layer.record.spatialScale = move?.scale
        layer.record.relocate(to: anchor.originFromAnchorTransform, anchorID: anchor.id)
        guard save() else {
            layer.record = original
            return false
        }
        move = nil
        trackedPanels[layer.id] = layer.record.pose
        refreshPanel(layer, at: layer.record.pose)
        removeAnchor(original.anchorID)
        return true
    }
}

extension Wall {
    func accepts(_ classification: SurfaceClassification) -> Bool {
        guard size.x >= Weld.minimum.x && size.y >= Weld.minimum.y else { return false }
        switch classification {
        case .wall: return true
        case .none:
            // ARKit can deliver usable geometry before the semantic label.
            // Require a broad upright patch and a contiguous drawable area.
            guard size.x >= 0.6, size.y >= 0.6, abs(pose.columns.2.y) < 0.12 else { return false }
            let half = Weld.minimum / 2
            if covers(-half, half) { return true }
            for x: Float in [-0.25, 0, 0.25] {
                for y: Float in [-0.25, 0, 0.25] {
                    let center = size * V2(x,y)
                    if covers(center-half,center+half) { return true }
                }
            }
            return false
        default: return false
        }
    }
}

private extension Wall {
    init?(plane: PlaneAnchor, viewer: V3) {
        let v = plane.geometry.meshVertices, f = plane.geometry.meshFaces
        guard v.format == .float3, v.stride >= 12, v.count >= 3, v.offset >= 0,
              v.offset + (v.count-1)*v.stride + 12 <= v.buffer.length,
              f.primitive == .triangle, [2,4].contains(f.bytesPerIndex),
              f.count*3*f.bytesPerIndex <= f.buffer.length else { return nil }
        let base = UnsafeRawPointer(v.buffer.contents()).advanced(by: v.offset)
        let points: [V3] = (0..<v.count).map { i in
            let p = base.advanced(by: i*v.stride)
            return V3(p.loadUnaligned(as: Float.self), p.loadUnaligned(fromByteOffset: 4, as: Float.self),
                      p.loadUnaligned(fromByteOffset: 8, as: Float.self))
        }
        let faces = UnsafeRawPointer(f.buffer.contents())
        let indices: [UInt32] = (0..<(f.count*3)).map { i in
            if f.bytesPerIndex == 2 { return UInt32(faces.loadUnaligned(fromByteOffset: i*2, as: UInt16.self)) }
            return faces.loadUnaligned(fromByteOffset: i*4, as: UInt32.self)
        }
        self.init(id: plane.id, anchor: plane.originFromAnchorTransform, points: points,
                  triangles: indices, viewer: viewer, horizontal: plane.alignment == .horizontal)
    }
}
