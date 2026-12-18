// Collegamento a OpenRouter con OAuth PKCE ("Collega OpenRouter").
// Solo Foundation, Network e CryptoKit: lo compila anche tests/swift/run.sh.
// Il flusso: verifier e nonce casuali -> listener a colpo singolo su loopback -> l'app apre il browser sull'URL di
// autorizzazione -> OpenRouter reindirizza su http://localhost:<porta>/callback/<nonce>?code=... -> scambio del codice
// con la chiave. Codice, verifier e chiave restano solo in memoria e non vengono mai loggati.

import Foundation
import Network
import CryptoKit

// MARK: Esito del parse della richiesta

enum OpenRouterCallback: Equatable {
    case code(String)
    case denied
    case notFound
}

/// Errore dello scambio del codice: lo stato HTTP della risposta non riuscita.
enum OpenRouterExchangeError: Error, Equatable {
    case status(Int)
}

// MARK: Listener a colpo singolo

/// Server HTTP minimo su loopback (porta casuale) che accetta una sola richiesta valida
/// "GET /callback/<nonce>?code=...". Tutto lo stato è confinato alla coda seriale.
final class OpenRouterCallbackServer: @unchecked Sendable {
    enum Outcome: Equatable { case code(String), denied, timeout, failed, cancelled }

    private let nonce: String
    private let queue = DispatchQueue(label: "krites.openrouter.callback")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var outcome: Outcome?
    private var waiter: CheckedContinuation<Outcome, Never>?

    init(nonce: String) { self.nonce = nonce }

    static let successPage = "<!doctype html><html lang=\"it\"><head><meta charset=\"utf-8\"><title>Krites</title></head><body style=\"font-family:-apple-system,sans-serif;text-align:center;margin-top:20vh\"><h2>Collegamento riuscito</h2><p>Puoi tornare a Krites.</p></body></html>"
    static let deniedPage = "<!doctype html><html lang=\"it\"><head><meta charset=\"utf-8\"><title>Krites</title></head><body style=\"font-family:-apple-system,sans-serif;text-align:center;margin-top:20vh\"><h2>Collegamento non riuscito</h2><p>Puoi tornare a Krites e riprovare.</p></body></html>"

    /// Avvia il listener; restituisce la porta, o nil se non parte.
    func start() async -> UInt16? {
        await withCheckedContinuation { (cont: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                let params = NWParameters.tcp
                params.requiredInterfaceType = .loopback
                guard let l = try? NWListener(using: params) else { cont.resume(returning: nil); return }
                // Già annullato prima che il listener partisse: non lasciare una porta aperta.
                if self.outcome != nil { l.cancel(); cont.resume(returning: nil); return }
                self.listener = l
                // Letto e scritto solo sulla coda seriale `queue` (handler del listener): nessuna corsa.
                nonisolated(unsafe) var resumed = false
                l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
                l.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        if !resumed { resumed = true; cont.resume(returning: l.port?.rawValue) }
                    case .failed, .cancelled:
                        if !resumed { resumed = true; cont.resume(returning: nil) }
                        else { self?.finish(.failed) }
                    default: break
                    }
                }
                l.start(queue: self.queue)
            }
        }
    }

    /// Attende l'esito (codice, rifiuto, timeout o annullo). Chiude sempre il listener.
    func wait(timeout: TimeInterval) async -> Outcome {
        await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            queue.async {
                if let o = self.outcome { cont.resume(returning: o); return }
                self.waiter = cont
                self.queue.asyncAfter(deadline: .now() + timeout) { self.finish(.timeout) }
            }
        }
    }

    func stop() { queue.async { self.finish(.cancelled) } }

    // Sulla coda.
    private func finish(_ o: Outcome) {
        guard outcome == nil else { return }
        outcome = o
        listener?.cancel(); listener = nil
        for c in connections.values { c.cancel() }
        connections.removeAll()
        waiter?.resume(returning: o); waiter = nil
    }

    private func accept(_ conn: NWConnection) {
        guard outcome == nil else { conn.cancel(); return }
        let id = ObjectIdentifier(conn)
        connections[id] = conn
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in // connessione muta: non resta aperta
            if self?.connections.removeValue(forKey: id) != nil { conn.cancel() }
        }
        receive(conn, id: id, buffer: Data())
    }

    private func receive(_ conn: NWConnection, id: ObjectIdentifier, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let nl = buf.firstIndex(of: 0x0A) {
                let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                self.handle(line: line, conn: conn, id: id)
            } else if buf.count >= 8192 || isComplete || error != nil {
                self.respond(conn, id: id, status: "404 Not Found", body: "", then: nil)
            } else {
                self.receive(conn, id: id, buffer: buf)
            }
        }
    }

    private func handle(line: String, conn: NWConnection, id: ObjectIdentifier) {
        switch OpenRouterConnect.parseCallback(requestLine: line, expectedNonce: nonce) {
        case .code(let c):
            respond(conn, id: id, status: "200 OK", body: Self.successPage) { self.finish(.code(c)) }
        case .denied:
            respond(conn, id: id, status: "400 Bad Request", body: Self.deniedPage) { self.finish(.denied) }
        case .notFound:
            respond(conn, id: id, status: "404 Not Found", body: "", then: nil)
        }
    }

    private func respond(_ conn: NWConnection, id: ObjectIdentifier, status: String, body: String, then: (@Sendable () -> Void)?) {
        let payload = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + payload, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { [weak self] _ in
            conn.cancel()
            self?.connections.removeValue(forKey: id)
            then?()
        })
    }
}

// MARK: Flusso

@MainActor
@Observable
final class OpenRouterConnect {
    enum Failure: Equatable { case timeout, denied, exchange(Int), network, listener }
    enum State: Equatable { case idle, waiting, failed(Failure) }

    private(set) var state: State = .idle

    private let authBase: URL
    private let exchange: (_ code: String, _ verifier: String) async throws -> String
    private let timeout: TimeInterval
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var server: OpenRouterCallbackServer?
    @ObservationIgnored private var attempt = 0

    init(authBase: URL = URL(string: "https://openrouter.ai/auth")!,
         exchange: ((_ code: String, _ verifier: String) async throws -> String)? = nil,
         timeout: TimeInterval = 300) {
        self.authBase = authBase
        self.exchange = exchange ?? OpenRouterConnect.exchangeOverNetwork
        self.timeout = timeout
    }

    /// Avvia il collegamento: chiama open(URL di autorizzazione) quando il listener è pronto; alla fine chiama
    /// onKey(chiave) e torna idle. Un nuovo start annulla il tentativo in corso.
    func start(open: @escaping (URL) -> Void, onKey: @escaping (String) async -> Void) {
        cancel()
        attempt += 1
        let me = attempt
        state = .waiting
        let verifier = Self.randomURLSafe(bytes: 32)
        let nonce = Self.randomURLSafe(bytes: 16)
        let server = OpenRouterCallbackServer(nonce: nonce)
        self.server = server
        let base = authBase, timeout = timeout, exchange = exchange
        task = Task { [weak self] in
            guard let port = await server.start() else {
                self?.finish(me, .failed(.listener)); return
            }
            guard let self, self.attempt == me, self.state == .waiting else { server.stop(); return }
            guard let url = Self.authorizationURL(base: base, port: port, nonce: nonce, verifier: verifier) else {
                server.stop(); self.finish(me, .failed(.listener)); return
            }
            open(url)
            let outcome = await server.wait(timeout: timeout)
            let code: String
            switch outcome {
            case .code(let c): code = c
            case .cancelled: return
            case .timeout: self.finish(me, .failed(.timeout)); return
            case .denied: self.finish(me, .failed(.denied)); return
            case .failed: self.finish(me, .failed(.listener)); return
            }
            do {
                let key = try await exchange(code, verifier)
                guard self.attempt == me, !Task.isCancelled else { return }
                guard !key.isEmpty else { self.finish(me, .failed(.exchange(200))); return }
                await onKey(key)
                self.finish(me, .idle)
            } catch let OpenRouterExchangeError.status(code) {
                self.finish(me, .failed(.exchange(code)))
            } catch {
                self.finish(me, .failed(.network))
            }
        }
    }

    /// Annulla il tentativo in corso e chiude il listener.
    func cancel() {
        attempt += 1
        task?.cancel(); task = nil
        server?.stop(); server = nil
        if state != .idle { state = .idle }
    }

    private func finish(_ me: Int, _ s: State) {
        guard attempt == me else { return }
        server?.stop(); server = nil
        task = nil
        state = s
    }

    // MARK: Funzioni pure

    nonisolated static func randomURLSafe(bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()
        let data = Data((0..<bytes).map { _ in UInt8.random(in: 0...255, using: &g) })
        return base64URL(data)
    }

    nonisolated static func codeChallenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    nonisolated private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Prima riga di una richiesta HTTP -> esito. Solo "GET /callback/<nonce>?code=..." valido dà .code.
    nonisolated static func parseCallback(requestLine: String, expectedNonce: String) -> OpenRouterCallback {
        let parts = requestLine.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "GET",
              let comps = URLComponents(string: String(parts[1])),
              comps.path == "/callback/" + expectedNonce else { return .notFound }
        let items = comps.queryItems ?? []
        if items.contains(where: { $0.name == "error" }) { return .denied }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return .denied }
        return .code(code)
    }

    nonisolated static func authorizationURL(base: URL, port: UInt16, nonce: String, verifier: String) -> URL? {
        let callback = "http://localhost:\(port)/callback/\(nonce)"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let enc = callback.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: base.absoluteString + "?callback_url=\(enc)&code_challenge=\(codeChallenge(for: verifier))&code_challenge_method=S256")
    }

    /// Scambio vero: POST su OpenRouter con una sessione dedicata (mai URLSession.shared).
    nonisolated static func exchangeOverNetwork(code: String, verifier: String) async throws -> String {
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/auth/keys")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code, "code_verifier": verifier, "code_challenge_method": "S256",
        ])
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw OpenRouterExchangeError.status(status) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = obj["key"] as? String, !key.isEmpty else { throw OpenRouterExchangeError.status(status) }
        return key
    }
}
