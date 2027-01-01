import Foundation

enum LayerContent: Codable {
    // Older archives used the preset's raw string. Recognise it during migration.
    case local(String)
    case custom(String)
    case image(UUID)
    case solid(Sculpture)

    var html: String? {
        if case .custom(let fragment) = self { return fragment }
        return nil
    }
}

// A small declarative model in local coordinates. Never interpret model code.
struct Sculpture: Codable {
    let parts: [[Float]]

    var valid: Bool {
        (1...40).contains(parts.count) && parts.allSatisfy { p in
            p.count == 11 && p.allSatisfy(\.isFinite) &&
            (0...4).contains(p[0]) && p[0].rounded() == p[0] &&
            p[1...3].allSatisfy { abs($0) <= 10 } &&
            p[4...6].allSatisfy { (0.005...10).contains($0) } &&
            p[7...9].allSatisfy { abs($0) <= 360 } &&
            (0...16777215).contains(p[10]) && p[10].rounded() == p[10]
        }
    }
}
