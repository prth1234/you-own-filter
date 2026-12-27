import CryptoKit
import Foundation
import Security

struct Entry: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case image, link, note, pdf
        var label: String {
            switch self {
            case .image: "Images"
            case .link: "Links / Reels"
            case .note: "Notes"
            case .pdf: "PDFs"
            }
        }
    }
    var id: String { uid }
    let uid: String
    let reference: String
    let kind: Kind
    let category: String
    let text: String
    let url: String?
    let fileName: String?
    let objectPath: String?
    let createdAt: String
    let album: String?
    let sourceOrder: Int?
    enum CodingKeys: String, CodingKey {
        case uid, reference = "id", kind, category, text, url, album
        case fileName = "file_name", objectPath = "object_path", createdAt = "created_at", sourceOrder = "source_order"
    }

    var date: Date {
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? fractional.parse(createdAt)) ?? (try? Date.ISO8601FormatStyle().parse(createdAt)) ?? .distantPast
    }
    var day: String { date.formatted(Self.dayFormat) }
    var time: String { date.formatted(Self.timeFormat) }
    private static var dayFormat: Date.FormatStyle {
        Date.FormatStyle(date: .abbreviated, time: .omitted)
    }
    private static var timeFormat: Date.FormatStyle {
        Date.FormatStyle(date: .omitted, time: .shortened)
    }

    func matches(_ value: String) -> Bool {
        let term = value.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if term.isEmpty { return true }
        if term.range(of: #"^[a-z]{2}\s*-\s*\d+$"#, options: .regularExpression) != nil {
            return reference.lowercased() == term.replacingOccurrences(of: " ", with: "")
        }
        let haystack = [reference, text, url ?? "", fileName ?? "", ArchiveCategories.name(category)].joined(separator: " ")
        if haystack.localizedCaseInsensitiveContains(term) { return true }
        if term.range(of: #"^\+?[\d ()-]{7,}$"#, options: .regularExpression) != nil {
            return text.filter(\.isNumber).contains(term.filter(\.isNumber))
        }
        return false
    }

    static func grouped(_ entries: [Self]) -> [[Self]] {
        var groups: [[Self]] = []
        for entry in entries {
            if let group = groups.last, let first = group.first, let last = group.last,
               entry.kind == .image, first.kind == .image, group.count < 12, first.day == entry.day,
               (entry.album != nil ? entry.album == first.album :
                first.album == nil && first.category == entry.category && first.text == entry.text
                && entry.date.timeIntervalSince(last.date) <= 3 && entry.date.timeIntervalSince(first.date) <= 12) {
                groups[groups.count - 1].append(entry)
            } else {
                groups.append([entry])
            }
        }
        return groups
    }
}

enum ArchiveCategories {
    static let order = "WK LE ID TS SH TR FD PE FN HL DC ME GN".split(separator: " ").map(String.init)
    private static let names: [String: String] = {
        guard let url = Bundle.main.url(forResource: "categories", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()
    static func name(_ code: String) -> String { names[code] ?? code }
    private struct KeywordRule: Decodable {
        let category: String
        let pattern: String
    }

    private static let keywordRules: [KeywordRule] = {
        guard let url = Bundle.main.url(forResource: "keyword-rules", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([KeywordRule].self, from: data)) ?? []
    }()

    static func suggested(_ text: String) -> String {
        keywordRules.first {
            text.range(of: $0.pattern, options: [.caseInsensitive, .regularExpression]) != nil
        }?.category ?? "GN"
    }
}

enum ArchiveError: LocalizedError {
    case address, session, invalidResponse, message(String)
    var errorDescription: String? {
        switch self {
        case .address: "Enter the HTTPS address for your Your Own Filter website."
        case .session: "Your session expired. Sign in again."
        case .invalidResponse: "The server did not return the expected archive response."
        case .message(let text): text
        }
    }
}

enum EntriesDiskCache {
    private static func fileURL(for base: URL) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let digest = SHA256.hash(data: Data(base.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return caches.appendingPathComponent("entries-cache-\(digest.prefix(16)).json")
    }

    static func read(for base: URL) -> [Entry]? {
        guard let url = fileURL(for: base), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Entry].self, from: data)
    }

    static func write(_ entries: [Entry], for base: URL) {
        guard let url = fileURL(for: base), let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clear(for base: URL) {
        guard let url = fileURL(for: base) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

enum MediaDiskCache {
    private static var directory: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return caches.appendingPathComponent("ArchiveMediaCache", isDirectory: true)
    }

    private static func fileURL(for key: String) -> URL? {
        guard let dir = directory else { return nil }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(digest + ".bin")
    }

    static func read(_ key: String) -> Data? {
        guard let url = fileURL(for: key) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func write(_ data: Data, for key: String) {
        guard let dir = directory, let url = fileURL(for: key) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func clear() {
        guard let dir = directory else { return }
        try? FileManager.default.removeItem(at: dir)
    }
}

private class ArchiveRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let destination = request.url, let original = task.originalRequest?.url else {
            completionHandler(nil)
            return
        }
        if destination.scheme == original.scheme && destination.host == original.host && destination.port == original.port {
            completionHandler(request)
        } else if destination.scheme == "https" && task.originalRequest?.httpMethod == "GET"
                    && original.path.hasPrefix("/api/media/") {
            var safe = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
            safe.httpMethod = "GET"
            completionHandler(safe)
        } else {
            completionHandler(nil)
        }
    }
}

private final class UploadProgressDelegate: ArchiveRedirects, @unchecked Sendable {
    let onProgress: @Sendable (Int64, Int64) -> Void
    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onProgress(totalBytesSent, totalBytesExpectedToSend)
    }
}

struct ArchiveClient {
    let base: URL
    var token: String?
    let cookieName = "archive_session"
    private static let network: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config, delegate: ArchiveRedirects(), delegateQueue: nil)
    }()

    static func address(_ input: String) throws -> URL {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let string = clean.contains("://") ? clean : "https://" + clean
        guard var parts = URLComponents(string: string), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw ArchiveError.address }
        if parts.scheme != "https" {
            #if targetEnvironment(simulator)
            guard parts.scheme == "http", ["127.0.0.1", "localhost"].contains(host) else { throw ArchiveError.address }
            #else
            throw ArchiveError.address
            #endif
        }
        parts.path = ""
        guard let url = parts.url else { throw ArchiveError.address }
        return url
    }

    func signIn(_ password: String) async throws -> String {
        var request = makeRequest("login", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["password": password])
        let (_, response) = try await fetch(request, login: true)
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, field in
            if let key = field.key as? String, let value = field.value as? String { result[key] = value }
        }
        guard let cookie = HTTPCookie.cookies(withResponseHeaderFields: headers, for: base).first(where: { $0.name == cookieName }),
              !cookie.value.isEmpty else { throw ArchiveError.invalidResponse }
        return cookie.value
    }

    func entries(recent: Bool) async throws -> [Entry] {
        let (data, _) = try await fetch(makeRequest("messages", query: recent ? "recent=1" : nil))
        return try JSONDecoder().decode([Entry].self, from: data)
    }

    func media(_ entry: Entry, thumbnail: Bool = false) async throws -> Data {
        guard let path = entry.objectPath else { throw ArchiveError.invalidResponse }
        let (data, _) = try await fetch(makeRequest("media/" + path, query: thumbnail ? "thumb=1" : nil))
        return data
    }

    func upload(_ data: Data, batch: String, position: Int,
                onProgress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
        let boundary = UUID().uuidString
        var request = makeRequest("upload", method: "POST")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (name, value) in [("batch", batch), ("index", String(position))] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"photo.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        let delegate = onProgress.map { UploadProgressDelegate(onProgress: $0) }
        _ = try await fetch(request, delegate: delegate)
    }

    struct Draft: Encodable {
        let batch: String
        let text: String
        let category: String
        let link: String?
        let files: [String]
        var album: String? = nil
    }
    func send(_ draft: Draft) async throws -> [Entry] {
        try await json("messages", method: "POST", body: draft, as: [Entry].self)
    }
    func edit(_ entry: Entry, text: String, category: String) async throws -> Entry {
        try await json("messages/" + entry.uid, method: "PATCH", body: ["text": text, "category": category], as: Entry.self)
    }
    func delete(_ entry: Entry) async throws {
        _ = try await fetch(makeRequest("messages/" + entry.uid, method: "DELETE"))
    }

    private func json<Body: Encodable, Result: Decodable>(
        _ path: String, method: String, body: Body, as: Result.Type
    ) async throws -> Result {
        var request = makeRequest(path, method: method)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, _) = try await fetch(request)
        return try JSONDecoder().decode(Result.self, from: data)
    }

    private func makeRequest(_ path: String, method: String = "GET", query: String? = nil) -> URLRequest {
        var endpoint = base.appending(path: "api")
        for component in path.split(separator: "/") { endpoint.append(path: String(component)) }
        if let query {
            var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
            parts?.percentEncodedQuery = query
            endpoint = parts?.url ?? endpoint
        }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        if method != "GET" { request.setValue(base.absoluteString, forHTTPHeaderField: "Origin") }
        if let token { request.setValue("\(cookieName)=\(token)", forHTTPHeaderField: "Cookie") }
        return request
    }

    private func fetch(_ request: URLRequest, login: Bool = false,
                       delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, HTTPURLResponse) {
        let (data, result) = try await Self.network.data(for: request, delegate: delegate)
        guard let response = result as? HTTPURLResponse else { throw ArchiveError.invalidResponse }
        if response.statusCode == 401 && !login { throw ArchiveError.session }
        if !(200..<300).contains(response.statusCode) {
            let error = try? JSONDecoder().decode([String: String].self, from: data)
            throw ArchiveError.message(error?["error"] ?? "The archive is unavailable (HTTP \(response.statusCode)).")
        }
        return (data, response)
    }
}

enum SavedSession {
    private static func query(server: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.yourownfilter.archive.session",
         kSecAttrAccount as String: server.absoluteString]
    }
    static func read(server: URL) -> String? {
        var request = query(server: server)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    static func set(_ token: String, server: URL) throws {
        var request = query(server: server)
        let value = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(request as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            request.merge(value) { _, latest in latest }
            request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(request as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw ArchiveError.message("Could not save your session securely (Keychain \(status)).")
        }
    }
    static func clear(server: URL) { SecItemDelete(query(server: server) as CFDictionary) }
}
