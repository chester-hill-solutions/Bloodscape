import Foundation

/// The live Jev transport.
///
/// TypeSafe's own endpoint, not an OpenAI-compatible shim: the request is `{state, model, questions}`
/// and the answer is typed, so there is nothing to parse and nothing to prompt. A different carrier
/// (OpenRouter, Cloudflare, a gateway) is another `JevTransport` — the loop never learns which.
public struct JevHTTPTransport: JevTransport {
    public static let defaultEndpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!

    public let apiKey: String
    public let endpoint: URL
    public let session: URLSession
    /// Attribution headers a carrier asks for. OpenRouter uses them to name the app in its dashboard;
    /// they carry no authority and are omitted for every other carrier.
    public let extraHeaders: [String: String]

    public init(
        apiKey: String,
        endpoint: URL = JevHTTPTransport.defaultEndpoint,
        session: URLSession = .shared,
        extraHeaders: [String: String] = [:]
    ) {
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.session = session
        self.extraHeaders = extraHeaders
    }

    /// The carrier decides endpoint, key, model and headers; this keeps them together.
    public init(credentials: JevCredentials, session: URLSession = .shared) {
        self.init(
            apiKey: credentials.apiKey,
            endpoint: credentials.endpoint,
            session: session,
            extraHeaders: credentials.carrier == .openRouter
                ? ["HTTP-Referer": "https://github.com/jkudish/jev-browser", "X-Title": "CrabScape"]
                : [:]
        )
    }

    public func evaluate(
        state: String,
        questions: [String: JevQuestion],
        model: String
    ) async throws -> JevResponse {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (field, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpBody = try JSONEncoder().encode(Request(
            state: state,
            model: model,
            questions: questions.mapValues(\.payload)
        ))

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw JevError.invalidResponse(String(describing: error))
        }

        guard let http = response as? HTTPURLResponse else {
            throw JevError.invalidResponse("not an HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw JevError.http(
                status: http.statusCode,
                body: String(decoding: data.prefix(400), as: UTF8.self)
            )
        }
        do {
            return try JSONDecoder().decode(JevResponse.self, from: data)
        } catch {
            throw JevError.invalidResponse(String(describing: error))
        }
    }

    private struct Request: Encodable {
        var state: String
        var model: String
        var questions: [String: Payload]
    }

    struct Payload: Encodable {
        var type: String
        var instructions: String
        /// Present only for `choice`. Omitted rather than sent as `null`: the API distinguishes the
        /// two, and an explicit null on a Noul is a shape error waiting to happen.
        var criteria: [String: String]?

        enum CodingKeys: String, CodingKey { case type, instructions, criteria }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encode(instructions, forKey: .instructions)
            try container.encodeIfPresent(criteria, forKey: .criteria)
        }
    }
}

extension JevQuestion {
    var payload: JevHTTPTransport.Payload {
        switch self {
        case .choice(let instructions, let criteria):
            JevHTTPTransport.Payload(type: "choice", instructions: instructions, criteria: criteria)
        case .noul(let instructions):
            JevHTTPTransport.Payload(type: "noul", instructions: instructions, criteria: nil)
        }
    }
}
