import Foundation
import Darwin
import ImageIO
import UniformTypeIdentifiers

enum MacAddress {
    static let defaultName = ""

    static func isPrivate(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { UInt8($0) }
        guard parts.count == 4, bytes.count == 4, bytes.map(String.init).joined(separator: ".") == value else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
               (bytes[0] == 192 && bytes[1] == 168)
    }

    static func valid(_ name: String) -> Bool {
        isPrivate(name) || name.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}\.local$"#, options: .regularExpression) != nil
    }

    static func resolve(_ name: String) throws -> String {
        if isPrivate(name) { return name }
        #if targetEnvironment(simulator)
        if name == "127.0.0.1" { return name }
        #endif
        guard valid(name) else { throw URLError(.badURL) }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &result) == 0, let first = result else { throw URLError(.cannotFindHost) }
        defer { freeaddrinfo(first) }
        var item = result
        while let entry = item?.pointee {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(entry.ai_addr, entry.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if isPrivate(ip) { return ip }
            }
            item = entry.ai_next
        }
        throw URLError(.cannotFindHost)
    }
}

private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct MacRelay {
    let name: String
    enum Source {
        case solid(Sculpture?)
        case html(String)
        case photo(URL)
    }
    enum Reference {
        case photo(URL)
        case page(String)
        case model(Sculpture)

        var title: String {
            switch self {
            case .photo: return "Previous image"
            case .page: return "Previous page"
            case .model: return "Previous model"
            }
        }
    }

    private static func encodedPhoto(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= 1_048_576 else { throw URLError(.dataLengthExceedsMaximum) }
        try validateJPEG(data)
        return data.base64EncodedString()
    }

    enum Output {
        case solid(Sculpture)
        case html(String)
        case image(Data)
    }

    private func fetch(_ prompt: String? = nil, refining source: Source? = nil, reference: Reference? = nil) async throws -> (data: Data, image: Bool) {
        let ip = try await Task.detached { try MacAddress.resolve(name) }.value
        try Task.checkCancellation()
        let path: String
        if case .solid = source { path = "solid" }
        else { path = prompt == nil ? "health" : source == nil ? "layer" : "refine" }
        #if targetEnvironment(simulator)
        let port = ip == "127.0.0.1" ? (path == "solid" ? 44824 : 44823) : 44821
        #else
        let port = 44821
        #endif
        guard let url = URL(string: "http://\(ip):\(port)/\(path)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("1", forHTTPHeaderField: "X-Playlayer")
        if let prompt {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String:Any] = ["prompt": prompt]
            switch source {
            case .solid(let sculpture):
                if let sculpture {
                    guard sculpture.valid else { throw URLError(.cannotParseResponse) }
                    body["parts"] = sculpture.parts
                }
            case .html(let html):
                guard !html.isEmpty, html.utf8.count <= 16_384 else { throw URLError(.dataLengthExceedsMaximum) }
                body["html"] = html
            case .photo(let file):
                body["jpeg"] = try Self.encodedPhoto(file)
            case nil: break
            }
            if let reference {
                guard case .solid(nil) = source else { throw URLError(.badURL) }
                switch reference {
                case .photo(let url):
                    body["reference"] = ["jpeg":try Self.encodedPhoto(url)]
                case .page(let html):
                    guard !html.isEmpty, html.utf8.count <= 16_384 else { throw URLError(.dataLengthExceedsMaximum) }
                    body["reference"] = ["html":html]
                case .model(let model):
                    guard model.valid else { throw URLError(.cannotParseResponse) }
                    body["reference"] = ["parts":model.parts]
                }
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = prompt == nil ? 3 : path == "solid" ? 95 : 65
        config.timeoutIntervalForResource = config.timeoutIntervalForRequest
        config.allowsCellularAccess = false
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 { throw URLError(.resourceUnavailable) }
        if http.statusCode == 504 { throw URLError(.timedOut) }
        if http.statusCode == 422 { throw URLError(.cannotParseResponse) }
        if source != nil && http.statusCode == 404 { throw URLError(.unsupportedURL) }
        let image = prompt != nil && response.mimeType == "image/jpeg"
        if case .photo = source, !image { throw URLError(.cannotDecodeContentData) }
        if case .html = source, image { throw URLError(.cannotDecodeContentData) }
        guard http.statusCode == 200, image || response.mimeType == "application/json" else {
            throw URLError(.badServerResponse)
        }
        let limit = image ? 1_048_576 : 24_576
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, image)
    }

    func check() async -> Bool {
        guard let result = try? await fetch(), let status = try? JSONDecoder().decode([String: Int].self, from: result.data)
        else { return false }
        return status["playlayer"] == 1
    }

    func create(_ prompt: String, refining source: Source? = nil, reference: Reference? = nil) async throws -> Output {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-composer-test") {
            if ProcessInfo.processInfo.arguments.contains("-refine-test") {
                guard case .html("<p>Before</p>") = source, prompt == "An amber moon" else { throw URLError(.badURL) }
                return .html("<p>Refined</p>")
            }
            switch prompt {
            case "An amber moon": return .html("<p>Moon</p>")
            case "clock":
                try await Task.sleep(for: .seconds(2))
                return .html("<p>Time</p>")
            default: throw URLError(.badServerResponse)
            }
        }
        #endif
        let reply = try await fetch(prompt, refining: source, reference: reference)
        if case .solid = source {
            guard !reply.image, let sculpture = try? JSONDecoder().decode(Sculpture.self, from: reply.data),
                  sculpture.valid else { throw URLError(.cannotParseResponse) }
            return .solid(sculpture)
        }
        if reply.image {
            try Self.validateJPEG(reply.data)
            return .image(reply.data)
        }
        struct Response: Decodable { let html: String }
        let result = try JSONDecoder().decode(Response.self, from: reply.data)
        guard result.html.utf8.count <= 16384, result.html.hasPrefix("<"), result.html.hasSuffix(">") else {
            throw URLError(.cannotParseResponse)
        }
        return .html(result.html)
    }

    private static func validateJPEG(_ data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (1...2048).contains(width),
              let height = info[kCGImagePropertyPixelHeight] as? Int, (1...2048).contains(height),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw URLError(.cannotDecodeContentData)
        }
    }
}
