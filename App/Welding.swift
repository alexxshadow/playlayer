import RealityKit
import SwiftUI
import Metal

struct WallTarget: Component {
    let id: UUID
    var isGrip = false
    var isObject = false
}

struct LayerMove {
    let layerID: UUID
    let sourceID: UUID?
    let grabOffset: V2
    var wallID: UUID?
    var pose: Matrix
    var canDrop = false
    var scale: Float?
    var pinch: ObjectPinch?
}

struct ObjectPinch {
    let initial: Transform
    let center: V3
    let gain: Float
    let pullGain: Float
    let liftGain: Float
    let towardViewer: V3
    let reach: Float
    let eye: V3
    let startingHand: V3
    let heading: Float
    private var initialSpan: V3?
    let restingHeight: Float?
    private(set) var adjustingBase = false
    private var flatAngle: Float?
    private var adjustment: Transform?

    private var lastTurn: Float = 0

    // Project forward onto the floor so looking up at a shelf never rolls
    // the model or swings it over the wearer’s head.
    static func yaw(_ head: Matrix) -> Float? {
        let back = head.columns.2.xyz
        guard back.x * back.x + back.z * back.z > 0.012 else { return nil }
        return atan2(back.x, back.z)
    }

    init(initial: Transform, center: V3, gain: Float, viewer: V3, hand: V3, heading: Float = 0,
         restingHeight: Float? = nil) {
        self.restingHeight = restingHeight
        self.eye = viewer
        startingHand = hand
        self.heading = heading
        self.initial = initial
        self.center = center
        self.gain = gain
        let pivot = initial.translation + initial.rotation.act(initial.scale * center)
        // Keep lift independent of depth. Grabbing from the floor or
        // reaching for a high shelf must not pull the object into the face.
        let offset = V3(viewer.x - pivot.x, 0, viewer.z - pivot.z)
        reach = length(offset)
        towardViewer = reach > 0.01 ? offset / reach : [0,0,1]
        // A remote pinch starts much closer to the wearer than the model.
        // Map an arm-length pull to the available reach, and keep near grabs 1:1.
        let indirect = distance(hand, pivot) > 0.30
        liftGain = indirect ? max(gain, 2.5) : 1
        pullGain = indirect ? min(7, max(gain, (reach - 0.38) / 0.28)) : 1
    }

    // A second pinch on a resting model edits the pose at pickup. Keeping
    // that reference ignores first-hand drift while the second pinch forms.
    private mutating func adjustOnSurface(_ span: V3?) -> Transform {
        adjustingBase = true
        let start = adjustment ?? initial
        guard let span, length(span) > 0.025 else { return start }
        if initialSpan == nil { initialSpan = span }
        guard let first = initialSpan else { return start }
        var next = start
        let size = min(4, max(0.15, start.scale.x * length(span) / length(first)))
        next.scale = .init(repeating: size)
        let flat = V2(span.x, span.z)
        if length(flat) > 0.035 {
            let angle = atan2(flat.y,flat.x)
            if flatAngle == nil { flatAngle = angle }
            lastTurn = (flatAngle ?? angle) - angle
        }
        let heading = Self.yaw(start.matrix) ?? 0
        next.rotation = simd_quatf(angle: heading + lastTurn, axis: [0,1,0])
        let pivot = start.translation + start.rotation.act(start.scale * center)
        next.translation = pivot - next.rotation.act(next.scale * center)
        return next
    }

    mutating func finishAdjustment(at pose: Transform) {
        // Keep the model pinned while the last hand is opening. A subsequent
        // second pinch can start a fresh adjustment without a scale jump.
        adjustment = pose
        initialSpan = nil
        flatAngle = nil
        lastTurn = 0
    }

    mutating func transform(delta: V3, span: V3?, head: Matrix? = nil) -> Transform {
        if restingHeight != nil && (span != nil || adjustingBase) {
            return adjustOnSurface(span)
        }
        if let head, let current = Self.yaw(head) { lastTurn = current - heading }
        let yaw = simd_quatf(angle: lastTurn, axis: [0,1,0])
        let location = head?.columns.3.xyz ?? eye
        let pivot = initial.translation + initial.rotation.act(initial.scale * center)
        var next = initial
        // Subtract the turn and the wearer's walk from the hand movement
        // before applying reach gain. The room-space pivot follows them once.
        var motion = yaw.inverse.act(startingHand + delta - location) - (startingHand - eye)
        if let span = span.map({ yaw.inverse.act($0) }), length(span) > 0.025 {
            if initialSpan == nil { initialSpan = span }
            if let first = initialSpan {
                motion += (span - first) / 2
                let factor = min(4, max(0.15, initial.scale.x * length(span) / length(first)))
                next.scale = .init(repeating: factor)
                let turn = simd_quatf(from: normalize(first), to: normalize(span))
                next.rotation = turn * initial.rotation
            }
        }
        let depth = dot(motion, towardViewer)
        var lateral = (motion - depth * towardViewer) * gain
        lateral.y = motion.y * liftGain
        let pull = min(depth * pullGain, max(0, reach - 0.32))
        let carried = pivot - eye + lateral + pull * towardViewer
        next.rotation = yaw * next.rotation
        next.translation = location + yaw.act(carried) - next.rotation.act(next.scale * center)
        return next
    }
}

@MainActor
func makeGrip(for layer: Layer) -> Entity {
    let bar = ModelEntity(mesh: .generateBox(size: [0.116, 0.010, 0.010], cornerRadius: 0.005),
                          materials: [UnlitMaterial(color: .white)])
    bar.name = "Move"
    bar.position = [0, -layer.record.size.y / 2 + 0.026, 0.012]
    bar.components.set(WallTarget(id: layer.id, isGrip: true, isObject: layer.record.depth != nil))
    bar.components.set(InputTargetComponent())
    bar.components.set(CollisionComponent(shapes: [.generateBox(size: [0.17, 0.052, 0.012])]))
    bar.components.set(HoverEffectComponent())
    return bar
}

@MainActor
final class Seam {
    let root = Entity()
    private let edges: [ModelEntity]
    private let tip = Entity()
    private var lastPoint: V2?

    init() {
        let mesh = MeshResource.generateBox(size: 1)
        let hot = UnlitMaterial(color: UIColor(red: 1, green: 0.87, blue: 0.57, alpha: 1))
        let ember = UnlitMaterial(color: UIColor(red: 1, green: 0.33, blue: 0.05, alpha: 0.52))
        edges = (0..<8).map { ModelEntity(mesh: mesh, materials: [$0 < 4 ? ember : hot]) }
        for edge in edges { root.addChild(edge) }
        var emitter = ParticleEmitterComponent()
        emitter.emitterShape = .point
        emitter.birthDirection = .local
        emitter.emissionDirection = [0, 0.75, 0.7]
        emitter.particlesInheritTransform = false
        emitter.speed = 0.88
        emitter.speedVariation = 0.46
        emitter.mainEmitter.spreadingAngle = 2.6
        emitter.mainEmitter.birthRate = 145
        emitter.mainEmitter.lifeSpan = 0.46
        emitter.mainEmitter.size = 0.007
        emitter.mainEmitter.stretchFactor = 3.6
        emitter.mainEmitter.sizeMultiplierAtEndOfLifespan = 0
        emitter.mainEmitter.acceleration = [0, -4.4, 0]
        emitter.mainEmitter.color = .evolving(start: .single(.init(red: 1, green: 0.94, blue: 0.65, alpha: 1)),
                                               end: .single(.systemOrange))
        emitter.burstCount = 22
        tip.components.set(emitter)
        tip.addChild(ModelEntity(mesh: .generateSphere(radius: 0.007), materials: [hot]))
        root.addChild(tip)
    }

    private var extrusion: [ModelEntity] = []

    func extrude(_ weld: Weld, depth: Float) {
        if extrusion.isEmpty {
            let mesh = MeshResource.generateBox(size: 1)
            let cyan = UnlitMaterial(color: UIColor.cyan)
            for _ in 0..<8 {
                let edge = ModelEntity(mesh: mesh, materials: [cyan])
                root.addChild(edge)
                extrusion.append(edge)
            }
        }
        tip.isEnabled = false
        let half = weld.size/2, c = weld.center
        for i in 0..<4 {
            let x = c.x + (i.isMultiple(of: 2) ? -half.x : half.x)
            let y = c.y + (i < 2 ? -half.y : half.y)
            let post = extrusion[i], front = extrusion[i+4]
            post.position = [x,y,depth/2]
            post.scale = [0.005,0.005,depth]
            front.position = [i < 2 ? c.x : x, i < 2 ? y : c.y, depth]
            front.scale = i < 2 ? [weld.size.x,0.006,0.006] : [0.006,weld.size.y,0.006]
        }
    }

    func draw(_ weld: Weld) {
        root.transform = .init(matrix: weld.wall.pose)
        let s = weld.size, c = weld.center
        for (i, edge) in edges.enumerated() {
            let t: Float = i < 4 ? 0.010 : 0.003
            let sign: Float = i.isMultiple(of: 2) ? -1 : 1
            let horizontal = i % 4 < 2
            edge.scale = horizontal ? [s.x + t, t, 0.001] : [t, s.y + t, 0.001]
            edge.position = [c.x + (horizontal ? 0 : sign * s.x / 2),
                             c.y + (horizontal ? sign * s.y / 2 : 0), i < 4 ? 0.003 : 0.004]
        }
        tip.position = V3(weld.end.x, weld.end.y, 0.005)
        if lastPoint == nil || distance(weld.end, lastPoint!) > 0.038 {
            tip.components[ParticleEmitterComponent.self]?.burst()
            lastPoint = weld.end
        }
    }
}

struct RoomView: View {
    let room: Room
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissImmersiveSpace) private var dismiss

    var body: some View {
        RealityView { content in
            content.add(room.root)
            room.addToolbar {
                Task { await dismiss() }
            }
        }
        .modifier(WallGesture(room: room))
        .task { await WebGuard.shared.prewarm() }
        .task {
            await room.run()
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-rehearsal") {
                do {
                    try await room.rehearse()
                    await dismiss()
                } catch {
                    room.error = "Simulation interrupted"
                    print("Rehearsal stopped", (error as NSError).code)
                }
            }
            #endif
        }
        .onDisappear {
            room.stop()
            openWindow(id: "home")
        }
    }
}

struct WallGesture: ViewModifier {
    let room: Room
    @State private var active: SpatialEventCollection.Event.ID?
    @State private var origin = V3.zero
    @State private var target: WallTarget?
    @State private var initialPoint = V3.zero
    @State private var primaryHand: V3?
    @State private var secondHand: V3?
    @State private var support: SpatialEventCollection.Event.ID?

    func body(content: Content) -> some View {
        content
        .gesture(SpatialEventGesture(coordinateSpace: .local)
            .targetedToEntity(where: .has(WallTarget.self))
            .onChanged { value in
                if let hit = target ?? value.entity.components[WallTarget.self], hit.isObject {
                    let events = value.gestureValue
                    for event in events where event.phase == .active {
                        let hand = event.inputDevicePose.map {
                            value.convert($0.pose3D.position, from: .local, to: room.root) as V3
                        } ?? value.convert(event.location3D, from: .local, to: room.root)
                        if target == nil {
                            target = hit
                            active = event.id
                            origin = hand
                        }
                        if event.id == active {
                            primaryHand = hand
                        } else if support == nil || support == event.id {
                            support = event.id
                            secondHand = hand
                        }
                    }
                    let firstEnded = events.contains { $0.id == active && $0.phase != .active }
                    let otherEnded = events.contains { $0.id == support && $0.phase != .active }
                    if firstEnded || otherEnded {
                        let remaining = firstEnded ? secondHand : primaryHand
                        if support != nil, firstEnded != otherEnded, let remaining {
                            // Continue with the remaining pinch at the displayed
                            // size and orientation. Only the last release drops.
                            if firstEnded { active = support }
                            primaryHand = remaining
                            origin = remaining
                            secondHand = nil
                            support = nil
                            room.transferGrip(hit.id, to: remaining)
                        } else {
                            release(cancelled: events.contains { $0.phase == .cancelled })
                        }
                    } else if let primaryHand {
                        room.manipulate(hit.id, from: origin, to: primaryHand, second: secondHand)
                    }
                    return
                }
                // The first pinch owns the outline. Freeze it before processing
                // either hand's movement in the packet that starts the pull.
                let events = value.gestureValue
                if active != nil || support != nil, target?.isGrip == false,
                   let other = events.first(where: { event in
                       event.phase == .active && (support == nil ? event.id != active : event.id == support)
                   }) {
                    let position = other.inputDevicePose.map {
                        value.convert($0.pose3D.position, from: .local, to: room.root) as V3
                    } ?? value.convert(other.location3D, from: .local, to: room.root)
                    if support != nil {
                        room.pull(to: position)
                    } else if active != nil, !room.pulling, room.beginPull(at: position) {
                        support = other.id
                    }
                }
                if events.contains(where: { ($0.id == active || $0.id == support) && $0.phase == .cancelled }) {
                    release(cancelled: true)
                    return
                }
                if events.contains(where: { $0.id == active && $0.phase == .ended }) { active = nil }
                if events.contains(where: { $0.id == support && $0.phase == .ended }) { support = nil }
                if target != nil && active == nil && support == nil {
                    release()
                    return
                }
                guard !room.pulling, support == nil else { return }
                for event in events where event.phase == .active {
                    guard active == nil || active == event.id else { continue }
                    let point: V3 = value.convert(event.location3D, from: .local, to: room.root)
                    if active == nil {
                        guard let hit = value.entity.components[WallTarget.self] else { continue }
                        var first = point
                        if !hit.isGrip, let ray = event.selectionRay {
                            let eye: V3 = value.convert(ray.origin, from: .local, to: room.root)
                            let through: V3 = value.convert(ray.origin + ray.direction, from: .local, to: room.root)
                            if let picked = room.pickWall(from: eye, through: through, preferred: hit.id) {
                                first = picked.point
                                target = WallTarget(id: picked.id)
                            }
                        }
                        if target == nil { target = hit }
                        active = event.id
                        origin = first
                        initialPoint = point
                    }
                    guard let target else { continue }
                    // Indirect input can report a pinch point closer to the
                    // wearer than the wall. Keep the selection ray's starting
                    // hit and the movement in the same room coordinate space.
                    let current = target.isGrip ? point : room.strokePoint(on: target.id, origin: origin,
                                                                         initial: initialPoint, point: point)
                    room.handleDrag(target, start: origin, point: current, ended: false)
                }
            }
            .onEnded { value in
                // A final event can arrive only in onEnded. An empty final
                // collection is also a normal release of the last pinch.
                let cancelled = value.gestureValue.contains {
                    ($0.id == active || $0.id == support) && $0.phase == .cancelled
                }
                release(cancelled: cancelled)
            })
        .onDisappear { release(cancelled: true) }
    }

    private func release(cancelled: Bool = false) {
        guard target != nil else { return }
        active = nil
        target = nil
        support = nil
        primaryHand = nil
        secondHand = nil
        room.endPinch(cancelled: cancelled)
    }
}

@MainActor
enum DiscoveryGrid {
    private static let material: UnlitMaterial? = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128), format: format).image { context in
            let canvas = context.cgContext
            canvas.setFillColor(UIColor(red: 0.20, green: 0.78, blue: 1, alpha: 0.54).cgColor)
            canvas.fill(CGRect(x: 63, y: 0, width: 2, height: 128))
            canvas.fill(CGRect(x: 0, y: 63, width: 128, height: 2))
            canvas.setFillColor(UIColor.cyan.withAlphaComponent(0.18).cgColor)
            canvas.fillEllipse(in: CGRect(x: 54, y: 54, width: 20, height: 20))
            canvas.setFillColor(UIColor.white.cgColor)
            canvas.fillEllipse(in: CGRect(x: 60, y: 60, width: 8, height: 8))
        }
        guard let image = tile.cgImage,
              let resource = try? TextureResource(image: image, options: .init(semantic: .color)) else { return nil }
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .repeat
        sampler.tAddressMode = .repeat
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        var grid = UnlitMaterial()
        grid.color = .init(texture: .init(resource, sampler: .init(sampler)))
        grid.faceCulling = .none
        grid.blending = .transparent(opacity: .init(floatLiteral: 0.9))
        return grid
    }()

    static func update(_ wall: Wall, on target: Entity) {
        guard let material else { return }
        var mesh = MeshDescriptor()
        mesh.positions = .init(wall.vertices.map { V3($0, 0.001) })
        mesh.textureCoordinates = .init(wall.vertices.map { $0 / 0.18 })
        mesh.primitives = .triangles(wall.indices)
        guard let resource = try? MeshResource.generate(from: [mesh]) else { return }
        target.components.set(ModelComponent(mesh: resource, materials: [material]))
    }
}

// A burst lives under the room root. Each piece has depth, angular velocity and
// a gravity arc in metres, independent of the attachment and its web content.
@MainActor
enum Confetti {
    static func launch(at pose: Matrix, size: V2, in room: Entity) -> Entity {
        let burst = Entity()
        burst.name = "Confetti"
        burst.transform = Transform(matrix: pose)
        room.addChild(burst)
        let palette: [UIColor] = [.systemPink, .systemYellow, .cyan, .systemOrange, .systemMint, .systemPurple]
        let paper = MeshResource.generateBox(size: [0.016,0.032,0.001])
        let materials = palette.map { UnlitMaterial(color: $0) }
        let count = UIAccessibility.isReduceMotionEnabled ? 10 : 64
        let pieces = (0..<count).map { i in
            let bit = ModelEntity(mesh: paper, materials: [materials[i % materials.count]])
            let side: Float = i.isMultiple(of: 2) ? -1 : 1
            let start = V3(side * (size.x/2 + 0.026), -size.y/2 + 0.04, 0.06)
            let velocity = V3(side * .random(in: -0.68...0.45), .random(in: 1.35...2.5), .random(in: 0.18...0.68))
            let axis = normalize(V3(Float.random(in: -1...1), 1, Float.random(in: -1...1)))
            bit.position = start
            burst.addChild(bit)
            return (bit, start, velocity, axis, Float.random(in: 5...14))
        }
        Task { [weak burst] in
            let startTime = CACurrentMediaTime()
            while burst?.parent != nil {
                let t = Float(CACurrentMediaTime() - startTime)
                if t >= 2.1 { break }
                for (bit, start, velocity, axis, spin) in pieces {
                    let drift = (1 - exp(-1.45*t)) / 1.45
                    bit.position = start + velocity * drift + V3(0,0.84*(drift-t),0)
                    bit.orientation = simd_quatf(angle: spin * t, axis: axis)
                    bit.scale = .init(repeating: min(1, max(0, (2.1-t)*2)))
                }
                try? await Task.sleep(for: .milliseconds(22))
            }
            burst?.removeFromParent()
        }
        return burst
    }
}

// RealityKit meshes use metres. Fit the actual rotated bounds to the pinched
// volume with a uniform scale so round objects remain round from every angle.
@MainActor
enum SculptureRenderer {
    private static let ring: MeshResource? = {
        var points: [V3] = [], normals: [V3] = [], faces: [UInt32] = []
        let n = 48, m = 16
        for i in 0..<n {
            let a = 2 * Float.pi * Float(i) / Float(n)
            let outward = V3(cos(a),0,sin(a))
            for j in 0..<m {
                let b = 2 * Float.pi * Float(j) / Float(m)
                let normal = outward * cos(b) + V3(0,sin(b),0)
                points.append(outward * 0.42 + normal * 0.08)
                normals.append(normal)
                let v = UInt32(i*m+j), next = UInt32(((i+1)%n)*m+j)
                let top = UInt32(i*m+(j+1)%m), corner = UInt32(((i+1)%n)*m+(j+1)%m)
                faces += [v,top,next, next,top,corner]
            }
        }
        var mesh = MeshDescriptor()
        mesh.positions = .init(points)
        mesh.normals = .init(normals)
        mesh.primitives = .triangles(faces)
        return try? MeshResource.generate(from: [mesh])
    }()

    static func make(_ model: Sculpture, size: V2, depth: Float) -> Entity? {
        guard model.valid, depth.isFinite, (0.06...1.2).contains(depth) else { return nil }
        let group = Entity()
        group.name = "Sculpture"
        var meshes: [Int:MeshResource] = [:]
        for p in model.parts {
            let kind = Int(p[0])
            if meshes[kind] == nil {
                switch kind {
                case 0: meshes[kind] = .generateBox(size: 1, cornerRadius: 0.055)
                case 1: meshes[kind] = .generateSphere(radius: 0.5)
                case 2: meshes[kind] = .generateCylinder(height: 1, radius: 0.5)
                case 3: meshes[kind] = .generateCone(height: 1, radius: 0.5)
                default: meshes[kind] = ring
                }
            }
            guard let mesh = meshes[kind] else { return nil }
            let rgb = Int(p[10])
            let tint = UIColor(red: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8) & 255)/255,
                               blue: CGFloat(rgb & 255)/255, alpha: 1)
            let part = ModelEntity(mesh: mesh, materials: [SimpleMaterial(color: tint, roughness: 0.37, isMetallic: false)])
            let degrees = Float.pi / 180
            let rx = simd_quatf(angle: p[7]*degrees, axis: [1,0,0])
            let ry = simd_quatf(angle: p[8]*degrees, axis: [0,1,0])
            let rz = simd_quatf(angle: p[9]*degrees, axis: [0,0,1])
            part.transform = Transform(scale: [p[4],p[5]*(kind == 4 ? 6.25 : 1),p[6]],
                                       rotation: rz * ry * rx, translation: [p[1],p[2],p[3]])
            group.addChild(part)
        }
        let bounds = group.visualBounds(relativeTo: group)
        let extent = bounds.extents
        let scale = simd_reduce_min(V3(size,depth) / extent) * 0.91
        guard scale.isFinite, scale > 0 else { return nil }
        group.components.set(CollisionComponent(shapes: [
            .generateBox(size: extent).offsetBy(translation: bounds.center)
        ]))
        group.components.set(HoverEffectComponent())
        group.scale = .init(repeating: scale)
        group.position = V3(0,0,depth/2) - bounds.center * scale
        return group
    }
}
