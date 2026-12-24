import CryptoKit
import Foundation

/// A local locator returned only by Zotero's authenticated, active-reader capture.
struct ResearchZoteroPDF: Decodable, Equatable, Sendable {
    struct Identity: Codable, Equatable, Sendable {
        let library: String
        let attachmentKey: String
        let attachmentID: Int
    }

    let library: String
    let attachmentKey: String
    let attachmentID: Int
    let path: String
    let bytes: Int64
    let modifiedMs: Int64

    var identity: Identity { Identity(library: library, attachmentKey: attachmentKey, attachmentID: attachmentID) }

    var localURL: URL? {
        guard path.hasPrefix("/"), path.utf16.count <= 4096, bytes > 0,
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        // macOS standardization can remove /private from an existing file's
        // spelling. Keep the exact locator returned by the authenticated reader.
        let url = URL(fileURLWithPath: path)
        return url.pathExtension.lowercased() == "pdf" && url.path == path ? url : nil
    }

    func matches(_ stamp: ResearchFileReference.FileStamp) -> Bool {
        guard bytes == stamp.size else { return false }
        let milliseconds = Double(stamp.modifiedSeconds) * 1_000 + Double(stamp.modifiedNanos / 1_000_000)
        return abs(milliseconds - Double(modifiedMs)) <= 1
    }
}

/// Uses the same owner-only local pairing as the existing DSH bridge. No library records are opened.
enum ResearchZoteroSelection {
    private struct Pairing: Decodable { let token: String; let endpoint: String? }
    private struct Reply: Decodable {
        struct Selection: Decodable {
            struct Capture: Decodable {
                let method: String
                let tabID: String
                let attachmentID: Int
                let attachmentKey: String
            }
            let requestId: String
            let text: String
            let title: String
            let capture: Capture?
            let location: ResearchZoteroLocation?
            let pdfFile: ResearchZoteroPDF?
        }
        let ok: Bool
        let error: String?
        let liveSelection: Selection?
    }
    // Redirects must never carry a local pairing proof to a different origin.
    private final class LocalOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    private static func pairing() throws -> Pairing {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Zotero")
        let ini = try String(contentsOf: root.appendingPathComponent("profiles.ini"), encoding: .utf8)
        let sections = ini.components(separatedBy: "[").filter { $0.hasPrefix("Profile") }.map { section in
            section.split(whereSeparator: \.isNewline).reduce(into: [String: String]()) { fields, line in
                let pair = line.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
            }
        }
        guard let profile = sections.first(where: { $0["Default"] == "1" }) ?? sections.first,
              let path = profile["Path"] else { throw SelectionCaptureError.zoteroBridge }
        let directory = profile["IsRelative"] == "0" ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        let url = directory.appendingPathComponent("dsh-companion-bridge/pairing.json")
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw SelectionCaptureError.zoteroBridge }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size <= 4096,
              let data = try file.read(upToCount: 4097), data.count <= 4096 else { throw SelectionCaptureError.zoteroBridge }
        let record = try JSONDecoder().decode(Pairing.self, from: data)
        guard record.token.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw SelectionCaptureError.zoteroBridge }
        return record
    }

    static func decode(_ data: Data, status: Int, requestID: UUID) throws -> ResearchMaterial {
        guard data.count <= 200_000, let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw SelectionCaptureError.zoteroBridge
        }
        guard status == 200, reply.ok, let selection = reply.liveSelection else {
            switch reply.error {
            case "NO_SELECTION": throw SelectionCaptureError.empty
            case "SELECTION_UNVERIFIED": throw SelectionCaptureError.zoteroUnverified
            case "NO_ACTIVE_PAPER", "SOURCE_CHANGED", "PAPER_CHANGED": throw SelectionCaptureError.sourceChanged
            case "SELECTION_TOO_LARGE": throw SelectionCaptureError.zoteroTooLarge
            case "UNSUPPORTED": throw SelectionCaptureError.unsupported
            case "PROTECTED_CONTENT": throw SelectionCaptureError.protectedContent
            default: throw SelectionCaptureError.zoteroBridge
            }
        }
        guard UUID(uuidString: selection.requestId) == requestID else { throw SelectionCaptureError.sourceChanged }
        guard let capture = selection.capture else { throw SelectionCaptureError.zoteroBridge }
        guard ["pdf-canvas", "pdf-native", "document-dom"].contains(capture.method),
              !capture.tabID.isEmpty, capture.tabID.utf16.count <= 256, capture.attachmentID > 0,
              capture.attachmentKey.range(of: "^[A-Z0-9]{8}$", options: .regularExpression) != nil else {
            throw SelectionCaptureError.zoteroUnverified
        }
        guard selection.text.utf16.count <= ResearchMaterial.maximumLength else { throw SelectionCaptureError.zoteroTooLarge }
        let title = ResearchMaterial.bounded(selection.title, limit: 512)
        var material = try ResearchSelectionCapture.exactSelection(selection.text, source: "Zotero", title: title.isEmpty ? "Zotero 选区" : title)
        if let location = selection.location, location.attachmentKey == capture.attachmentKey, location.url != nil {
            let pageIndex = capture.method == "document-dom" ? nil : location.physicalPage.map { $0 - 1 }
            let label = pageIndex == nil ? nil : location.pageLabel?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let verifiedLabel = label.flatMap { $0.isEmpty || $0.utf16.count > 128 ? nil : $0 }
            material.zoteroLocation = .init(library: location.library, attachmentKey: location.attachmentKey,
                                            pageIndex: pageIndex, pageLabel: verifiedLabel)
            material.page = verifiedLabel
            if capture.method != "document-dom", let file = selection.pdfFile,
               file.library == location.library, file.attachmentKey == capture.attachmentKey,
               file.attachmentID == capture.attachmentID, file.localURL != nil {
                material.zoteroPDF = file
            }
        }
        return material
    }

    static func localPort(for endpoint: String?) throws -> Int {
        guard let endpoint else { return 23119 }
        guard let port = URL(string: endpoint)?.port, (1...65535).contains(port),
              endpoint == "http://127.0.0.1:\(port)/dsh-companion/context" else {
            throw SelectionCaptureError.zoteroBridge
        }
        return port
    }

    static func read(requestID: UUID) async throws -> ResearchMaterial {
        let record: Pairing
        do { record = try pairing() } catch { throw SelectionCaptureError.zoteroBridge }
        let port = try localPort(for: record.endpoint)
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let proof = "\(Int64(Date().timeIntervalSince1970 * 1000)).\(nonce)"
        let signature = HMAC<SHA256>.authenticationCode(for: Data(proof.utf8), using: SymmetricKey(data: Data(record.token.utf8)))
            .map { String(format: "%02x", $0) }.joined()
        let url = URL(string: "http://127.0.0.1:\(port)/dsh-companion/context?selection=live&requestId=\(requestID.uuidString.lowercased())")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.setValue("Bearer " + proof + "." + signature, forHTTPHeaderField: "Authorization")
        request.setValue("1", forHTTPHeaderField: "X-Research-Companion-Local-PDF")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 2
        let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.expectedContentLength <= 200_000 else {
                throw SelectionCaptureError.zoteroBridge
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 200_000 else { throw SelectionCaptureError.zoteroBridge }
                data.append(byte)
            }
            return try decode(data, status: http.statusCode, requestID: requestID)
        } catch let error as URLError {
            if error.code == .timedOut { throw SelectionCaptureError.timedOut }
            if error.code == .cancelled { throw CancellationError() }
            throw SelectionCaptureError.zoteroBridge
        }
    }
}
