import Foundation
import simd

typealias V2 = SIMD2<Float>
typealias V3 = SIMD3<Float>
typealias Matrix = simd_float4x4

struct Wall {
    let id: UUID
    let pose: Matrix
    let size: V2

    let vertices: [V2]
    let indices: [UInt32]
    let boundary: [(V2, V2)]

    // ARKit mesh vertices are anchor-local, NOT extent-local. Keep the actual
    // surface normal, including any tilt, and project gravity onto the surface.
    init?(id: UUID, anchor: Matrix, points: [V3], triangles: [UInt32], viewer: V3, horizontal: Bool = false) {
        guard points.count >= 3, triangles.count >= 3, triangles.count % 3 == 0,
              triangles.allSatisfy({ Int($0) < points.count }) else { return nil }
        var normal = normalize(anchor.columns.1.xyz)
        let origin = anchor.columns.3.xyz
        let side = dot(viewer - origin, normal)
        guard abs(side) > 0.05 else { return nil }
        if horizontal {
            guard viewer.y > origin.y, abs(normal.y) > 0.995 else { return nil }
        } else if abs(normal.y) >= 0.25 { return nil }
        if side < 0 { normal = -normal }
        let right = horizontal ? normalize(anchor.columns.0.xyz) : normalize(cross(V3(0,1,0), normal))
        let up = cross(normal, right)
        var frame = Matrix(columns: (.init(right,0), .init(up,0), .init(normal,0), .init(origin,1)))
        let local = frame.inverse * anchor
        let positions = points.map { (local * SIMD4($0,1)).xyz }
        guard positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.z) < 0.01 }) else { return nil }
        let xy = positions.map { $0.xy }
        let low = xy.reduce(xy[0], simd_min), high = xy.reduce(xy[0], simd_max)
        let mid = (low + high) / 2
        frame.columns.3 = frame * SIMD4(mid.x,mid.y,0,1)
        self.init(id: id, pose: frame, size: high - low, vertices: xy.map { $0 - mid }, indices: triangles)
        guard !boundary.isEmpty else { return nil }
    }

    init(id: UUID = UUID(), pose: Matrix, size: V2, vertices: [V2]? = nil,
         indices: [UInt32] = [0,1,2,0,2,3]) {
        self.id = id
        self.pose = pose
        self.size = size
        let h = size / 2
        let v = vertices ?? [-h, V2(h.x,-h.y), h, V2(-h.x,h.y)]
        self.vertices = v
        self.indices = indices
        var edges = Set<SIMD2<UInt32>>()
        for i in indices.indices {
            let a = indices[i], b = indices[i % 3 == 2 ? i - 2 : i + 1]
            let edge = SIMD2(min(a,b),max(a,b))
            if !edges.insert(edge).inserted { edges.remove(edge) }
        }
        boundary = edges.map { (v[Int($0.x)], v[Int($0.y)]) }
    }

    func contains(_ p: V2) -> Bool {
        var inside = false
        for (a,b) in boundary {
            let d = b - a
            let t = min(1,max(0,dot(p-a,d) / max(1e-12,length_squared(d))))
            if distance_squared(p,a+t*d) < 1e-10 { return true }
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y-a.y)*d.x/d.y { inside.toggle() }
        }
        return inside
    }

    // Intersect a vertical line with the scanned triangles, including holes.
    // The base centre must be supported. A model may overhang the table edge.
    func landingHeight(below base: V3) -> Float? {
        guard horizontal else { return nil }
        let normal = pose.columns.2.xyz
        var hit = base
        hit.y += dot(pose.columns.3.xyz - base, normal) / normal.y
        let local = (pose.inverse * SIMD4(hit,1)).xyz
        guard hit.y <= base.y + 0.10, contains(local.xy) else { return nil }
        return hit.y + 0.004
    }

    // All corners plus no boundary crossing the interior (including holes).
    func covers(_ a: V2, _ b: V2) -> Bool {
        let low = simd_min(a,b), high = simd_max(a,b)
        guard contains(a), contains(b), contains([a.x,b.y]), contains([b.x,a.y]) else { return false }
        for (p,q) in boundary {
            var enter: Float = 0, leave: Float = 1
            for axis in 0..<2 {
                let d = q[axis]-p[axis]
                let lo = low[axis]+0.00001, hi = high[axis]-0.00001
                if abs(d) < 1e-8 {
                    if p[axis] <= lo || p[axis] >= hi { leave = -1; break }
                } else {
                    let u = (lo-p[axis])/d, v = (hi-p[axis])/d
                    enter = max(enter,min(u,v))
                    leave = min(leave,max(u,v))
                }
            }
            if enter < leave { return false }
        }
        return true
    }

    func clamp(_ point: V3) -> V2 { simd_clamp(point.xy, -size / 2, size / 2) }

    func limit(from start: V2, to point: V3) -> V2 {
        let end = clamp(point)
        if covers(start,end) { return end }
        var lo: Float = 0, hi: Float = 1
        for _ in 0..<15 {
            let t = (lo+hi)/2
            if covers(start,start+t*(end-start)) { lo = t } else { hi = t }
        }
        return start+lo*(end-start)
    }

    // Head position plus the system-targeted gesture location, not raw gaze.
    func project(viewer: V3, through point: V3) -> V3? {
        let inverse = pose.inverse
        let eye = (inverse * SIMD4(viewer,1)).xyz
        let ray = (inverse * SIMD4(point-viewer,0)).xyz
        guard eye.z > 0.05, ray.z < -0.001 else { return nil }
        let hit = eye - ray * (eye.z/ray.z)
        guard hit.x.isFinite, hit.y.isFinite else { return nil }
        return V3(hit.xy,0)
    }

    func transform(at point: V2) -> Matrix {
        var transform = pose
        transform.columns.3 = pose * SIMD4(point.x, point.y, 0.004, 1)
        return transform
    }

    var horizontal: Bool { pose.columns.2.y > 0.995 }

    // The anchor lies on the supporting mesh. Rotate the display upright
    // around its base so its front faces the person placing it.
    func displayPose(at anchor: Matrix, size: V2, depth: Float?) -> Matrix {
        guard horizontal, let depth else { return anchor }
        let upright = anchor * Matrix(simd_quatf(angle: .pi/2, axis: [1,0,0]))
        var display = upright
        display.columns.3 = upright * SIMD4(0, size.y/2, -depth/2, 1)
        return display
    }

    func footprint(size: V2, depth: Float?, at anchor: Matrix) -> V2? {
        guard horizontal else { return size }
        guard let depth else { return nil }
        let local = pose.inverse * anchor
        return abs(local.columns.0.xyz.xy) * size.x + abs(local.columns.1.xyz.xy) * depth
    }

    func supports(_ pose: Matrix, size: V2, depth: Float? = nil) -> Bool {
        guard let size = footprint(size: size, depth: depth, at: pose) else { return false }
        let local = self.pose.inverse * pose
        let center = local.columns.3.xyz
        let half = size / 2
        return local.columns.2.z > 0.995 && abs(center.z - 0.004) < 0.03 &&
            covers(center.xy - half, center.xy + half)
    }

    func movedCenter(_ proposed: V2, size: V2) -> V2? {
        let limit = (self.size - size) / 2
        guard limit.x >= 0, limit.y >= 0 else { return nil }
        let center = simd_clamp(proposed, -limit, limit)
        let half = size / 2
        return covers(center - half, center + half) ? center : nil
    }
}

extension V3 {
    var xy: V2 { V2(x, y) }
}
extension SIMD4 where Scalar == Float {
    var xyz: V3 { V3(x, y, z) }
}

struct Weld {
    let wall: Wall
    let start: V2
    let end: V2
    static let minimum = V2(0.36, 0.25)
    var size: V2 { abs(end - start) }
    var center: V2 { (start + end) / 2 }
    var valid: Bool { size.x >= Self.minimum.x && size.y >= Self.minimum.y && wall.covers(start,end) }
    var pose: Matrix { wall.transform(at: center) }
    var feedback: String {
        let dimensions = "\(Int(size.x * 100)) × \(Int(size.y * 100)) cm"
        return valid ? dimensions : dimensions + " · Draw at least 36 × 25 cm"
    }

    init(wall: Wall, from: V3, to: V3) {
        self.wall = wall
        start = wall.clamp(from)
        end = wall.limit(from: start, to: to)
    }
}

// Measured along the plane normal. The second pinch freezes the
// footprint and sets the origin while the first hand stays closed.
struct PullDepth {
    let origin: V3
    let normal: V3
    let limit: Float
    private(set) var depth: Float

    init(origin: V3, weld: Weld, eye: V3) {
        self.origin = origin
        normal = weld.pose.columns.2.xyz
        let clearance = dot(eye - weld.pose.columns.3.xyz, normal) - 0.20
        limit = max(0, min(1.20, clearance))
        depth = min(limit, 0.06)
    }

    mutating func pull(to point: V3) {
        let delta = dot(point-origin, normal)
        guard delta.isFinite else { return }
        depth = min(limit, max(0.06, 0.06 + delta))
    }
}

// Time-based gravity with continuous contact at the first support below
// the model. Dropped frames cannot carry a model through a thin desktop.
struct ObjectDrop {
    let base: V3
    let started: TimeInterval

    func height(at time: TimeInterval, landing: Float) -> Float {
        let seconds = Float(max(0, time - started))
        return max(landing, base.y - 0.5 * 9.81 * seconds * seconds)
    }
}

struct Record: Codable, Identifiable {
    let id: UUID
    let size: V2
    var depth: Float?
    // A scale marks an independently positioned object. Older records have
    // a plane-relative pose until the user picks up the model.
    var spatialScale: Float?
    private(set) var position: V3
    private(set) var orientation: SIMD4<Float>
    private var placementID: UUID?
    var anchorID: UUID { placementID ?? id }
    var content: LayerContent?
    // Completion order survives a move, relaunch and migration of older records.
    var completionOrder: Int?
    var pose: Matrix {
        var transform = Matrix(simd_quatf(vector: orientation))
        transform.columns.3 = SIMD4(position, 1)
        return transform
    }

    init(id: UUID, weld: Weld) {
        self.id = id
        size = weld.size
        position = weld.pose.columns.3.xyz
        orientation = simd_quatf(weld.pose).vector
    }

    mutating func relocate(to pose: Matrix, anchorID: UUID) {
        position = pose.columns.3.xyz
        orientation = simd_quatf(pose).vector
        placementID = anchorID
    }
}

struct Archive {
    let url: URL
    init(folder: URL = URL.applicationSupportDirectory) {
        url = folder.appending(path: "walls-v1.json")
    }
    private enum LegacyPlacementKey: String, CodingKey { case placementID }

    func load() throws -> [Record] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        // Version 1 named the optional relocation field with an AnchorID
        // suffix. Keep its placement when loading those older room records.
        decoder.keyDecodingStrategy = .custom { path in
            let key = path[path.count - 1]
            if path.count == 2, key.stringValue.hasSuffix("AnchorID") {
                return LegacyPlacementKey.placementID
            }
            return key
        }
        return try decoder.decode([Record].self, from: Data(contentsOf: url))
    }
    func save(_ items: [Record]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(items).write(to: url, options: [.atomic, .completeFileProtection])
    }
    func imageURL(_ id: UUID) -> URL {
        url.deletingLastPathComponent().appending(path: "Images/\(id.uuidString).jpg")
    }

    func storeImage(_ data: Data) throws -> LayerContent {
        let id = UUID()
        let file = imageURL(id)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        return .image(id)
    }
}
