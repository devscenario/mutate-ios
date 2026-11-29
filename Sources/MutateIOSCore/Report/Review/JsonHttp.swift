import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The only HTTP in the tool: JSON requests to a review host or the dashboard. Tests stand in their own.
protocol JsonHttp {
    /// Sends [method] to [url]; returns the status and body. Throws only when nothing came back.
    func send(_ method: String, _ url: String, body: String?, headers: [String: String]) throws -> (status: Int, body: String)
}

extension JsonHttp {
    /// [send], failing unless the status is 2xx.
    @discardableResult
    func expect(_ method: String, _ url: String, body: String?, headers: [String: String]) throws -> String {
        let (status, text) = try send(method, url, body: body, headers: headers)
        guard (200..<300).contains(status) else {
            throw MutateError.message("\(method) \(url.split(separator: "?").first ?? "") answered \(status): \(text.prefix(300))")
        }
        return text
    }
}

struct URLSessionHttp: JsonHttp {
    func send(_ method: String, _ url: String, body: String?, headers: [String: String]) throws -> (status: Int, body: String) {
        guard let target = URL(string: url) else { throw MutateError.message("bad URL \(url)") }
        var request = URLRequest(url: target, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("mutate-ios/\(Version.current)", forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = body.map { Data($0.utf8) }
        final class Box: @unchecked Sendable { var result: Result<(Int, String), Error>? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { box.result = .failure(error) } else {
                box.result = .success(((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data ?? Data(), as: UTF8.self)))
            }
            done.signal()
        }.resume()
        done.wait()
        let (status, text) = try box.result!.get()
        return (status, text)
    }
}

enum JsonValue {
    static func parse(_ text: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) }
}
