// Accesso al motore Node: token e richieste HTTP autenticate (`Engine`), eventi SSE (`SSEEvent`), consegna sul
// main thread dal run loop (`MainRunLoop`) e processo del motore (`ServerController`: avvio, porta, arresto).

import AppKit
import Security

enum Engine {
    /// Segreto di questa sessione dell'app, mandato al motore sullo stdin (mai nell'ambiente):
    /// senza, il motore risponde 401 a qualunque altro processo o pagina web.
    static let token: String = {
        // Solo nelle prove (cartella dati alternativa): token scelto da chi lancia l'app, per
        // poter avviare un dibattito via API e guardarlo nell'interfaccia.
        let env = ProcessInfo.processInfo.environment
        if !(env["COUNCIL_DATA"] ?? "").isEmpty, let t = env["COUNCIL_TEST_TOKEN"], t.count >= 32 { return t }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            fatalError("Generatore casuale di sistema non disponibile")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }()

    /// Richiesta al motore già autenticata.
    static func request(_ url: URL, timeout: TimeInterval = 60) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return req
    }

    static func url(_ port: Int, _ path: String) -> URL? {
        port > 0 ? URL(string: "http://127.0.0.1:\(port)\(path)") : nil
    }

    /// Chiamata all'API del motore. Una risposta ≥ 400 diventa un errore con il messaggio del motore.
    static func call(_ port: Int, _ method: String, _ path: String, body: Data? = nil, timeout: TimeInterval = 60) async throws -> Data {
        guard let u = url(port, path) else { throw URLError(.cannotConnectToHost) }
        var req = request(u, timeout: timeout)
        req.httpMethod = method
        // Il motore accetta le richieste che cambiano stato solo come JSON, anche senza corpo.
        if method != "GET" { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        req.httpBody = body
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 {
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let raw = obj?["error"] as? String
            // Codici stabili del motore (additivi): testo tradotto, con ripiego su quello italiano.
            let msg = raw.map { HTTPErrorText.text(code: obj?["error_code"] as? String, args: obj?["error_args"] as? [String], raw: $0) }
            throw NSError(domain: "council", code: h.statusCode, userInfo: [NSLocalizedDescriptionKey: msg ?? String(format: L("errore %d"), h.statusCode)])
        }
        return data
    }

    /// Configurazione comune: effimera (niente cache né cookie su disco: domande, verdetti e allegati
    /// non devono uscire dalla cartella dati 0700) e senza cache in memoria.
    private static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        return c
    }

    /// Chiamate all'API (JSON): limite di connessioni predefinito.
    static let session = URLSession(configuration: configuration())

    /// Flussi SSE: sessione separata, così le connessioni lunghe (dibattito mostrato più quelli seguiti
    /// in background) non occupano le 6 connessioni per host delle chiamate, che altrimenti restano in
    /// coda fino al timeout. Ogni sessione ha il suo insieme di connessioni.
    static let streamSession: URLSession = {
        let c = configuration()
        c.httpMaximumConnectionsPerHost = 64
        c.timeoutIntervalForRequest = 3600
        return URLSession(configuration: c, delegate: nil, delegateQueue: nil)
    }()

    /// Fino alla 0.5.4 le risposte del motore passavano da `URLSession.shared`, che le salvava nella
    /// cache HTTP dell'app (`~/Library/Caches`): la si svuota una volta.
    static func purgeLegacyCache() {
        let key = "purgedEngineHTTPCache1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        URLCache.shared.removeAllCachedResponses()
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Log dei tipi di evento SSE ricevuti, solo con `COUNCIL_DEBUG_SSE=1` (su stderr).
    static let debugSSE = ProcessInfo.processInfo.environment["COUNCIL_DEBUG_SSE"] == "1"
    static func logSSE(_ text: @autoclosure () -> String) {
        guard debugSSE else { return }
        FileHandle.standardError.write(Data("[sse] \(text())\n".utf8))
    }
}

/// Evento SSE decodificato: passa dal thread di lettura al main actor.
struct SSEEvent: @unchecked Sendable {
    let fields: [String: Any]

    /// Riga `data: {...}` del flusso; i commenti (`: ping`) e le righe vuote danno nil.
    /// `only`: tipi da tenere; le altre righe si scartano senza decodificarle.
    static func parse(_ line: String, only: Set<String>? = nil) -> SSEEvent? {
        guard line.hasPrefix("data: ") else { return nil }
        if let only, !only.contains(where: { line.contains("\"type\":\"\($0)\"") }) { return nil }
        guard let d = line.dropFirst(6).data(using: .utf8),
              let f = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return SSEEvent(fields: f)
    }

    /// Legge il flusso fuori dal main actor e consegna ogni evento a `deliver` sul main thread, in ordine,
    /// passando dal run loop (`MainRunLoop`), non dalla coda principale (`false` = basta così).
    /// Ritorna quando il flusso finisce; lancia su annullamento o errore di rete.
    /// Con `COUNCIL_DEBUG_SSE=1` ogni evento scrive l'ora di lettura e di consegna (ms monotoni).
    nonisolated static func read(_ req: URLRequest, id: Int, label: String, only: Set<String>? = nil,
                                 deliver: @escaping @MainActor @Sendable (SSEEvent) -> Bool) async throws {
        let (bytes, resp) = try await Engine.streamSession.bytes(for: req)
        Engine.logSSE("\(label) \(id) aperto (\((resp as? HTTPURLResponse)?.statusCode ?? 0))")
        defer { Engine.logSSE("\(label) \(id) chiuso") }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let e = parse(line, only: only) else { continue }
            let readAt = MainRunLoop.nowMs()
            let more = await MainRunLoop.run { () -> Bool in
                if Engine.debugSSE {
                    let at = MainRunLoop.nowMs()
                    Engine.logSSE("\(label) \(id) \(e.fields["type"] as? String ?? "?") turno \(e.fields["turn"] as? Int ?? 0) letto \(readAt) consegnato \(at) (+\(at - readAt) ms)")
                }
                return deliver(e)
            }
            guard more else { return }
        }
    }
}

/// Lavoro da fare sul main thread passando dal run loop (modi comuni) invece che dalla coda principale
/// (`DispatchQueue.main`, `Task @MainActor`). Durante i dibattiti dal vivo AppKit può girare a lungo in
/// `stepIdle`/`CA::Context::synchronize` senza svuotare la coda principale (sample del 21 nov 2026: 0 campioni
/// in `_dispatch_main_queue_callback_4CF` per oltre 10 s), mentre i blocchi e i timer del run loop continuano a girare.
enum MainRunLoop {
    /// Millisecondi monotoni (tempo di attività del sistema), per misurare i ritardi di consegna.
    nonisolated static func nowMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    /// Accoda `body` al run loop principale, nei modi comuni (anche durante scorrimento e menu), e lo sveglia.
    nonisolated static func perform(_ body: @escaping @MainActor () -> Void) {
        let loop = CFRunLoopGetMain()
        // In Swift 6 una chiusura @MainActor è Sendable: si passa al run loop così com'è. Gira sul main thread,
        // ma il compilatore non sa che il blocco va sul main run loop: da qui `assumeIsolated`.
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { body() } }
        CFRunLoopWakeUp(loop)
    }

    /// Come `perform`, ma attende il risultato.
    nonisolated static func run<T>(_ body: @escaping @MainActor () -> T) async -> T {
        // `body` gira una sola volta, sul main thread, dentro `perform`.
        return await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            perform { c.resume(returning: body()) }
        }
    }

    /// Timer sul run loop principale nei modi comuni. Va creato e fermato sul main thread.
    @MainActor static func timer(after seconds: TimeInterval, repeats: Bool = false, _ body: @escaping @MainActor () -> Void) -> Timer {
        // `body` è isolato al main actor e il timer sta sul run loop principale (vedi `perform`).
        let t = Timer(timeInterval: seconds, repeats: repeats) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(t, forMode: .common)
        return t
    }
}

// MARK: - Motore Node

/// Stdin e registro del motore: scritti da altri thread (avvio, output del motore) e chiusi dal
/// main thread (stop). Il lock impedisce di scrivere su un handle già chiuso, che chiuderebbe l'app.
final class LockedHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ data: Data) {
        lock.withLock { try? handle?.write(contentsOf: data) }
    }

    func close() {
        lock.withLock {
            try? handle?.close()
            handle = nil
        }
    }
}

/// Isolato al main thread (stato, callback). Fa eccezione l'avvio in background (`start` → `launch`), che
/// tocca solo `launchLock` e `launching`/`liveGeneration` (sotto lock) e consegna il resto con `Engine.perform`.
@MainActor
final class ServerController {
    private var process: Process?
    private var stdin: LockedHandle?
    private var log: LockedHandle?
    /// Motore lanciato dal background e non ancora consegnato al main thread, con la generazione
    /// ancora valida: `stop()` lo chiude anche in quell'intervallo, così non girano mai due motori.
    nonisolated private let launchLock = NSLock()
    // nonisolated(unsafe): letti e scritti solo sotto `launchLock` (dal main thread e dal thread di avvio).
    nonisolated(unsafe) private var launching: Process?
    nonisolated(unsafe) private var liveGeneration = 0
    private var buffer = ""
    private var stopping = false
    private var output: Pipe?
    /// Porta già letta: il resto dell'output va solo nel registro.
    private var portFound = false
    /// Cambia a ogni start/stop: un avvio ancora in preparazione (lettura del PATH) superato da
    /// un riavvio non deve lanciare un secondo motore.
    private var generation = 0
    /// PATH letto l'ultima volta dalla shell di login: il motore parte subito con quello invece di
    /// aspettare `zsh -ilc` (~0,9 s), e la shell si rilegge in background una volta per sessione.
    /// Il PATH aggiornato vale dal prossimo avvio del motore (come per una nuova finestra di Terminale).
    nonisolated static let pathKey = "LoginShellPath"
    private var pathRefreshed = false

    var onReady: ((Int) -> Void)?
    var onCrash: ((String) -> Void)?

    /// Le app avviate dal Finder non ereditano il PATH della shell (nvm, ~/.local/bin):
    /// lo si legge una volta dalla shell di login dell'utente.
    nonisolated private static func loginPath() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-ilc", "echo __PATH__$PATH"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do {
            try p.run()
            let deadline = Date().addingTimeInterval(8)
            while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if p.isRunning { p.terminate() }
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if let line = text.split(separator: "\n").last(where: { $0.hasPrefix("__PATH__") }) {
                let shell = String(line.dropFirst(8))
                UserDefaults.standard.set(shell, forKey: pathKey)
                return shell + ":" + fallbackPath()
            }
        } catch {}
        return fallbackPath()
    }

    /// Cartelle dove di solito stanno `node` e `claude`, rilette a ogni avvio (costa poco): con il
    /// PATH salvato si trova anche una CLI installata o spostata qui dopo l'ultima lettura della shell.
    nonisolated static func fallbackPath() -> String {
        let home = NSHomeDirectory()
        var fallback = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let nvm = URL(fileURLWithPath: "\(home)/.nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
            for v in versions.sorted(by: >) { fallback.insert("\(nvm.path)/\(v)/bin", at: 0) }
        }
        return fallback.joined(separator: ":")
    }

    /// PATH salvato della shell di login più le cartelle solite, senza rileggere la shell (primo avvio guidato).
    nonisolated static func searchPath() -> String {
        UserDefaults.standard.string(forKey: pathKey).map { $0 + ":" + fallbackPath() } ?? fallbackPath()
    }

    nonisolated static func find(_ name: String, in path: String) -> String? {
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    func start() {
        stopping = false
        buffer = ""
        portFound = false
        generation += 1
        let generation = generation
        launchLock.withLock { liveGeneration = generation }
        let saved = UserDefaults.standard.string(forKey: Self.pathKey)
        let refresh = saved != nil && !pathRefreshed
        if refresh { pathRefreshed = true }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var path = saved.map { $0 + ":" + Self.fallbackPath() } ?? Self.loginPath()
            // Le versioni scaricate (DMG) includono Node 24 in Contents/MacOS; in sviluppo si usa quello del PATH.
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/node").path
            var node = FileManager.default.isExecutableFile(atPath: bundled) ? bundled : Self.find("node", in: path)
            // Node tolto dalla cartella salvata (es. versione di nvm rimossa): si rilegge subito la shell.
            if node == nil, saved != nil {
                path = Self.loginPath()
                node = Self.find("node", in: path)
            }
            if refresh {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { _ = Self.loginPath() }
            }
            guard let node else {
                MainRunLoop.perform {
                    guard generation == self.generation else { return }
                    self.onCrash?(L("Node.js non trovato. Installalo (es. con nvm) e riapri l'app."))
                }
                return
            }
            // Il motore parte subito da qui, senza passare dal main thread: lì l'avvio aspettava la
            // costruzione e il primo disegno della finestra (secondi su un Mac lento).
            self.launch(node: node, path: path, generation: generation)
        }
    }

    /// In background. Lo stato (`process`, pipe, registro) si consegna al main thread solo se nel
    /// frattempo non c'è stato uno stop o un riavvio; altrimenti il processo appena nato si chiude.
    nonisolated private func launch(node: String, path: String, generation: Int) {
        FileManager.default.createFile(atPath: Paths.logFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let log = (try? FileHandle(forWritingTo: Paths.logFile)).map(LockedHandle.init)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: node)
        p.arguments = ["--disable-warning=ExperimentalWarning", Paths.serverDir.appendingPathComponent("src/server.ts").path]
        p.currentDirectoryURL = Paths.serverDir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        env["PORT"] = "0"
        env["COUNCIL_DATA"] = Paths.dataDir.path
        env["COUNCIL_PARENT"] = "app"
        env.removeValue(forKey: "ANTHROPIC_API_KEY")
        p.environment = env

        let input = Pipe()
        let output = Pipe()
        let stdin = LockedHandle(input.fileHandleForWriting)
        p.standardInput = input
        p.standardOutput = output
        p.standardError = output

        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            log?.write(data)
            guard let text = String(data: data, encoding: .utf8) else { return }
            MainRunLoop.perform {
                guard let self, generation == self.generation else { return }
                self.consume(text)
            }
        }
        p.terminationHandler = { [weak self] _ in
            MainRunLoop.perform {
                // Ignora la chiusura voluta (stop/riavvio, che cambiano `generation`) e quella di un processo ormai sostituito.
                guard let self, !self.stopping, generation == self.generation else { return }
                let tail = (try? String(contentsOf: Paths.logFile, encoding: .utf8))?
                    .split(separator: "\n").suffix(8).joined(separator: "\n") ?? ""
                self.onCrash?(String(format: L("Il motore si è fermato inaspettatamente.\n\n%@"), tail))
            }
        }

        let started: Bool
        do {
            // Sotto il lock: uno stop arrivato prima annulla l'avvio, uno arrivato dopo trova il processo.
            started = try launchLock.withLock {
                guard liveGeneration == generation else { return false }
                try p.run()
                launching = p
                return true
            }
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            log?.close()
            MainRunLoop.perform {
                guard generation == self.generation else { return }
                self.onCrash?(String(format: L("Impossibile avviare il motore: %@"), error.localizedDescription))
            }
            return
        }
        guard started else {
            output.fileHandleForReading.readabilityHandler = nil
            log?.close()
            return
        }
        MainRunLoop.perform {
            let mine = self.launchLock.withLock {
                guard self.launching === p else { return false }
                self.launching = nil
                return true
            }
            // Stop o riavvio arrivati mentre il motore partiva: lo ha già chiuso `stop()`.
            guard mine, generation == self.generation else {
                output.fileHandleForReading.readabilityHandler = nil
                stdin.close()
                log?.close()
                return
            }
            self.process = p
            self.stdin = stdin
            self.output = output
            self.log = log
        }
        // Prima riga dello stdin: il token dell'API e le chiavi dei provider dal Portachiavi
        // (vedi src/bootstrap.ts), mai nell'ambiente: altri processi lo leggerebbero. Poi lo
        // stdin resta aperto: quando l'app si chiude, il motore lo vede chiudersi e termina.
        // Le chiavi si leggono dopo l'avvio del processo: Node intanto si carica (la lettura
        // del Portachiavi costa 0,2–1 s) e la cache è già pronta quando servono alle Impostazioni.
        let keys = KeyStore.engineKeys()
        guard let hello = try? JSONSerialization.data(withJSONObject: ["token": Engine.token, "keys": keys]) else { return }
        stdin.write(hello + Data("\n".utf8))
    }

    private func consume(_ text: String) {
        guard !portFound else { return }
        buffer += text
        // Si attende il fine riga: un blocco letto dalla pipe può troncare il numero a metà.
        guard let range = buffer.range(of: #"COUNCIL_PORT=(\d+)\n"#, options: .regularExpression) else { return }
        let port = Int(buffer[range].split(separator: "=")[1].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        buffer = ""
        portFound = true
        if port > 0 { onReady?(port) }
    }

    func stop() {
        stopping = true
        generation += 1
        // Niente più scritture nel registro dopo la sua chiusura.
        output?.fileHandleForReading.readabilityHandler = nil
        output = nil
        stdin?.close()
        stdin = nil
        // Anche un motore appena lanciato e non ancora consegnato (vedi `launch`).
        let pending = launchLock.withLock {
            liveGeneration = 0
            defer { launching = nil }
            return launching
        }
        for p in [process, pending].compactMap({ $0 }) { Self.terminate(p) }
        process = nil
        log?.close()
    }

    /// SIGTERM (il motore annulla i dibattiti e ferma i processi `claude`), al massimo `stopGrace` secondi
    /// di attesa, poi SIGKILL: un motore bloccato non deve bloccare la chiusura o il riavvio dell'app.
    nonisolated static let stopGrace: TimeInterval = 3

    nonisolated private static func terminate(_ p: Process) {
        guard p.isRunning else { return }
        let exited = DispatchSemaphore(value: 0)
        // `waitUntilExit` gira il run loop del thread che lo chiama: lo si chiama su un thread a parte.
        Thread.detachNewThread {
            p.waitUntilExit()
            exited.signal()
        }
        p.terminate()
        guard exited.wait(timeout: .now() + stopGrace) == .timedOut else { return }
        NSLog("Krites: il motore non si è chiuso entro %.0f s, lo si termina con SIGKILL", stopGrace)
        // Prima i figli (processi `claude -p`): senza lo `shutdown` del motore continuerebbero a consumare l'abbonamento.
        let children = Process()
        children.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        children.arguments = ["-KILL", "-P", String(p.processIdentifier)]
        if (try? children.run()) != nil { children.waitUntilExit() }
        kill(p.processIdentifier, SIGKILL)
        _ = exited.wait(timeout: .now() + 2)
    }
}
