import Foundation
import Network

/// A small HTTP server for sharing the library on the local network (and the web remote).
/// Only private/link-local/loopback peers are served; everything else is dropped on connect.
public final class ShareServer: @unchecked Sendable {
    public let router: ShareRouter
    private let queue = DispatchQueue(label: "glir.share")
    private var listener: NWListener?
    private let lock = NSLock()
    private var _port: UInt16 = 0
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    /// Called on the server queue when the listener's state changes ("ready", "failed: …").
    public var onState: (@Sendable (String) -> Void)?
    public var onLog: (@Sendable (String) -> Void)?
    /// When true, connections from any address are served (used by tests that connect over loopback only; never by the app).
    private let advertise: Bool
    private let serverID: String

    public var port: UInt16 { lock.lock(); defer { lock.unlock() }; return _port }

    public init(router: ShareRouter, advertise: Bool, serverID: String) {
        self.router = router; self.advertise = advertise; self.serverID = serverID
    }

    /// Starts listening on `preferredPort` (0 = any), falling back to any port if it's taken.
    /// Calls `ready` with the actual port, or nil on failure.
    public func start(preferredPort: UInt16, ready: @escaping @Sendable (UInt16?) -> Void) {
        start(port: preferredPort, allowFallback: preferredPort != 0, ready: ready)
    }

    private func start(port: UInt16, allowFallback: Bool, ready: @escaping @Sendable (UInt16?) -> Void) {
        let params = NWParameters.tcp
        params.acceptLocalOnly = true
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!) else {
            if allowFallback { start(port: 0, allowFallback: false, ready: ready) } else { ready(nil) }
            return
        }
        if advertise {
            let txt = NWTXTRecord(["id": serverID, "v": String(ShareProtocol.version),
                                   "pw": router.config.password.isEmpty ? "0" : "1", "name": router.config.name])
            l.service = NWListener.Service(name: router.config.name, type: ShareProtocol.bonjourType, txtRecord: txt)
        }
        var fired = false
        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self else { return }
            switch state {
            case .ready:
                let p = l?.port?.rawValue ?? 0
                self.lock.lock(); self._port = p; self.lock.unlock()
                self.onState?("ready")
                if !fired { fired = true; ready(p) }
            case .failed(let e):
                self.onState?("failed: \(e)")
                l?.cancel()
                if !fired {
                    fired = true
                    if allowFallback { self.start(port: 0, allowFallback: false, ready: ready) } else { ready(nil) }
                }
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener = l
        l.start(queue: queue)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        lock.lock()
        let cs = connections.values
        connections.removeAll()
        _port = 0
        lock.unlock()
        for c in cs { c.cancel() }
    }

    // MARK: Connections

    private func accept(_ c: NWConnection) {
        guard Self.isLocalPeer(c.endpoint) else { onLog?("share: refused non-local peer \(c.endpoint)"); c.cancel(); return }
        onLog?("share: connection from \(c.endpoint)")
        let key = ObjectIdentifier(c)
        lock.lock(); connections[key] = c; lock.unlock()
        c.stateUpdateHandler = { [weak self] s in
            switch s {
            case .cancelled, .failed:
                self?.lock.lock(); self?.connections[key] = nil; self?.lock.unlock()
            default: break
            }
        }
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    static func isLocalPeer(_ e: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = e else { return false }
        switch host {
        case .ipv4(let a): return LocalNetwork.isPrivateIPv4(Array(a.rawValue))
        case .ipv6(let a): return LocalNetwork.isLocalIPv6(Array(a.rawValue))
        default: return false
        }
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            switch HTTPParser.parse(buf) {
            case .needMore:
                if error != nil || done { c.cancel() } else { self.receive(c, buffer: buf) }
            case .bad:
                self.send(HTTPResponse.text("Bad request", status: 400), on: c, head: false)
            case .request(let req, _):
                self.send(self.router.handle(req), on: c, head: req.method == "HEAD")
            }
        }
    }

    private func send(_ r: HTTPResponse, on c: NWConnection, head: Bool) {
        var response = r
        let headBytes = response.headData()
        if head { response.body = .none }   // HEAD: headers only (Content-Length still describes the full body)
        c.send(content: headBytes, completion: .contentProcessed { [weak self] err in
            guard err == nil else { c.cancel(); return }
            switch response.body {
            case .none: self?.finish(c)
            case .data(let d): c.send(content: d, completion: .contentProcessed { _ in self?.finish(c) })
            case .file(let url, let off, let len): self?.stream(url, offset: off, remaining: len, to: c)
            }
        })
    }

    private func stream(_ url: URL, offset: Int64, remaining: Int64, to c: NWConnection) {
        guard let h = try? FileHandle(forReadingFrom: url) else { c.cancel(); return }
        func next(_ pos: Int64, _ left: Int64) {
            guard left > 0 else { try? h.close(); finish(c); return }
            let n = Int(min(256 * 1024, left))
            try? h.seek(toOffset: UInt64(pos))
            guard let d = try? h.read(upToCount: n), !d.isEmpty else { try? h.close(); c.cancel(); return }
            c.send(content: d, completion: .contentProcessed { [weak self] err in
                guard let self, err == nil else { try? h.close(); c.cancel(); return }
                self.queue.async { next(pos + Int64(d.count), left - Int64(d.count)) }
            })
        }
        next(offset, remaining)
    }

    private func finish(_ c: NWConnection) {
        c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}
