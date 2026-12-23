import CryptoKit
import Foundation
import Network

public struct PairedDevice: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var key: Data
    public var pairedAt: Date
    public var lastSeen: Date?
}

/// 等用户核对数字的配对请求。
public struct PairRequest {
    public let name: String
    public let code: String
    public let answer: (Bool) -> Void
    public init(name: String, code: String, answer: @escaping (Bool) -> Void) { self.name = name; self.code = code; self.answer = answer }
}

/// 一次请求：操作名、内容、附件。返回内容和附件；抛出的错误文字会显示在平板上。
public typealias SyncHandler = @MainActor (_ device: PairedDevice, _ op: String, _ body: JSONValue, _ blob: Data) async throws -> (JSONValue, Data)

/// Mac 这一侧：发布 Bonjour 服务，接受配对和已配对设备的连接。
/// 日志里不写对方的地址。
@MainActor
public final class SyncServer {
    public static let type = "_pianomaster._tcp"
    static let maxFrame = 64 << 20

    public let deviceID: String
    public private(set) var name: String
    public private(set) var paired: [PairedDevice]
    /// 只有打开配对窗口时才接受新设备。
    public var acceptsPairing = false { didSet { if !acceptsPairing { pending?.answer(false); pending = nil } } }
    public private(set) var online: Set<String> = []
    public private(set) var port: UInt16?
    public private(set) var problem: String?

    public var onChange: () -> Void = {}
    public var onPairRequest: (PairRequest?) -> Void = { _ in }
    public var savePaired: ([PairedDevice]) -> Void = { _ in }
    private let handler: SyncHandler

    private var listener: NWListener?
    private var channels: [ObjectIdentifier: (device: String, channel: Channel)] = [:]
    private var strangers = 0
    private var pending: PairRequest?
    private var advertises = true

    public init(deviceID: String, name: String, paired: [PairedDevice], handler: @escaping SyncHandler) {
        self.deviceID = deviceID; self.name = name; self.paired = paired; self.handler = handler
    }

    /// - port: 自检时用固定端口；平时由系统分配
    public func start(port fixed: UInt16? = nil, advertise: Bool = true) {
        stop()
        advertises = advertise
        let options = NWProtocolTCP.Options()
        options.noDelay = true; options.enableKeepalive = true; options.keepaliveIdle = 30
        let p = NWParameters(tls: nil, tcp: options)
        p.includePeerToPeer = false
        if !advertise { p.requiredInterfaceType = .loopback }
        do {
            let l = try NWListener(using: p, on: fixed.flatMap(NWEndpoint.Port.init) ?? .any)
            if advertise { l.service = NWListener.Service(name: name, type: Self.type, txtRecord: NWTXTRecord(["v": "1", "id": deviceID])) }
            l.stateUpdateHandler = { [weak self] s in Task { @MainActor in self?.changed(s) } }
            l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
            l.start(queue: .main)
            listener = l
        } catch { problem = "无法开始监听：\(error.localizedDescription)"; onChange() }
    }

    public func stop() {
        listener?.cancel(); listener = nil; port = nil
        channels.values.forEach { $0.channel.close() }
        channels = [:]; online = []
        onChange()
    }

    public func rename(_ s: String) { name = s; if listener != nil { start(advertise: advertises) } }

    public func forget(_ id: String) {
        paired.removeAll { $0.id == id }
        savePaired(paired)
        for (k, v) in channels where v.device == id { v.channel.close(); channels[k] = nil }
        refreshOnline()
    }

    /// 通知所有在线的平板。
    public func broadcast(_ event: String, _ body: JSONValue = .object([:]), except: String? = nil) {
        for v in channels.values where v.device != except { Task { try? await v.channel.send(["event": .string(event), "body": body]) } }
    }

    private func changed(_ s: NWListener.State) {
        switch s {
        case .ready: port = listener?.port?.rawValue; problem = nil
        case .failed(let e), .waiting(let e):
            // -65570：没有“本地网络”权限
            if case .dns(let c) = e, c == -65570 { problem = "没有“本地网络”权限，平板找不到这台 Mac。请在 系统设置 › 隐私与安全性 › 本地网络 里允许 Piano Master" } else { problem = "暂时无法接受连接：\(e.localizedDescription)" }
        default: break
        }
        onChange()
    }

    private func refreshOnline() { online = Set(channels.values.map(\.device)); onChange() }

    private func accept(_ c: NWConnection) {
        // 没通过验证的连接最多同时 8 个，15 秒内必须完成握手，免得被人占满
        guard strangers < 8 else { c.cancel(); return }
        strangers += 1
        c.start(queue: .main)
        let wire = Wire(c)
        let timer = Task { try await Task.sleep(nanoseconds: 15_000_000_000); wire.close() }
        var counted = true
        let greeted = { [weak self] in timer.cancel(); if counted { counted = false; self?.strangers -= 1 } }
        Task {
            defer { greeted() }
            do {
                let hello = try await wire.receive()
                guard hello["v"]?.int == 1 else { throw SyncError("version", "") }
                switch hello["mode"]?.string {
                case "pair": try await pair(wire, hello, greeted: greeted)
                case "session":
                    let (device, channel) = try await open(wire, hello)
                    greeted()
                    await serve(device, channel)
                default: throw SyncError("badFrame", "")
                }
            } catch {
                if let e = error as? SyncError { try? await wire.send(["error": .string(e.code)]) }
                wire.close()
            }
        }
    }

    // MARK: 配对

    private func pair(_ wire: Wire, _ hello: JSONValue, greeted: () -> Void) async throws {
        guard acceptsPairing else { throw SyncError("notPairing", "") }
        guard pending == nil else { throw SyncError("busy", "") }
        guard let id = hello["id"]?.string, !id.isEmpty, id.count <= 64, let commit = hello["commit"]?.data else { throw SyncError("badFrame", "") }
        let mine = P256.KeyAgreement.PrivateKey(), nonce = Handshake.nonce(), pub = mine.publicKey.x963Representation
        try await wire.send(["id": .string(deviceID), "name": .string(name), "pub": .data(pub), "nonce": .data(nonce)])
        let r = try await wire.receive()
        guard let theirs = r["pub"]?.data, let theirNonce = r["nonce"]?.data, theirNonce.count == 32, Handshake.same(Handshake.sha256(theirs, theirNonce), commit) else { throw SyncError("badProof", "") }
        let shared = try Handshake.agree(mine, theirs)
        let t = Transcript("pm-pair-1", idC: id, idS: deviceID, pubC: theirs, pubS: pub, nonceC: theirNonce, nonceS: nonce)
        let key = Handshake.hkdf(shared, salt: t.hash, info: "pair")
        guard acceptsPairing, pending == nil else { throw SyncError("busy", "") }
        greeted()
        // 等用户在两边都确认；平板那边先到先等
        let decision = Decision()
        let request = PairRequest(name: Self.tidy(hello["name"]?.string ?? ""), code: t.code) { decision.set($0) }
        pending = request; onPairRequest(request)
        var showing = true
        let finish = { [weak self] in if showing { showing = false; self?.pending = nil; self?.onPairRequest(nil) } }
        defer { finish() }
        let timeout = Task { try await Task.sleep(nanoseconds: 120_000_000_000); decision.set(false) }
        defer { timeout.cancel() }
        // 平板取消或断开时立即收起窗口
        let confirm = Task { () -> Data? in
            do {
                let c = try await wire.receive()
                guard let proof = c["confirm"]?.data else { decision.set(false); return nil }
                return proof
            } catch { decision.set(false); return nil }
        }
        guard await decision.value else { confirm.cancel(); throw SyncError("rejected", "") }
        guard let proof = await confirm.value, Handshake.same(proof, t.proof(key, "client")) else { throw SyncError("badProof", "") }
        try await wire.send(["confirm": .data(t.proof(key, "server"))])
        paired.removeAll { $0.id == id }
        paired.append(PairedDevice(id: id, name: request.name, key: key, pairedAt: Date()))
        savePaired(paired)
        finish(); onChange()
        // 留一点时间让最后一帧发出去再断开
        try? await Task.sleep(nanoseconds: 300_000_000)
        wire.close()
    }

    /// 设备名来自对方，只当普通文字显示。
    static func tidy(_ s: String) -> String {
        let t = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "未命名设备" : String(t.prefix(40))
    }

    // MARK: 会话

    private func open(_ wire: Wire, _ hello: JSONValue) async throws -> (PairedDevice, Channel) {
        guard let id = hello["id"]?.string, let i = paired.firstIndex(where: { $0.id == id }) else { throw SyncError("unknownDevice", "") }
        guard let theirs = hello["pub"]?.data, let theirNonce = hello["nonce"]?.data else { throw SyncError("badFrame", "") }
        let device = paired[i], mine = P256.KeyAgreement.PrivateKey(), nonce = Handshake.nonce(), pub = mine.publicKey.x963Representation
        let secret = try Handshake.agree(mine, theirs) + device.key
        let t = Transcript("pm-session-1", idC: id, idS: deviceID, pubC: theirs, pubS: pub, nonceC: theirNonce, nonceS: nonce)
        try await wire.send(["pub": .data(pub), "nonce": .data(nonce), "mac": .data(t.proof(device.key, "server"))])
        let r = try await wire.receive()
        guard let mac = r["mac"]?.data, Handshake.same(mac, t.proof(device.key, "client")) else { throw SyncError("badProof", "") }
        paired[i].lastSeen = Date(); savePaired(paired)
        return (device, Channel(wire, send: Handshake.hkdf(secret, salt: t.hash, info: "s2c"), receive: Handshake.hkdf(secret, salt: t.hash, info: "c2s")))
    }

    private func serve(_ device: PairedDevice, _ channel: Channel) async {
        let key = ObjectIdentifier(channel)
        channels[key] = (device.id, channel); refreshOnline()
        defer { channel.close(); channels[key] = nil; refreshOnline() }
        while let (message, blob) = try? await channel.receive() {
            guard let id = message["id"]?.int, let op = message["op"]?.string else { return }
            let body = message["body"] ?? .object([:]), handler = self.handler
            // 每个请求单独处理，识别这类慢任务不挡住后面的
            Task {
                do {
                    let (answer, attachment) = try await handler(device, op, body, blob)
                    try await channel.send(["id": .int(Int64(id)), "ok": .bool(true), "body": answer], attachment)
                } catch { try? await channel.send(["id": .int(Int64(id)), "ok": .bool(false), "error": .string(error.localizedDescription)]) }
            }
        }
    }
}

private final class Decision {
    private var result: Bool?
    private var waiting: CheckedContinuation<Bool, Never>?
    func set(_ v: Bool) { DispatchQueue.main.async { guard self.result == nil else { return }; self.result = v; self.waiting?.resume(returning: v); self.waiting = nil } }
    @MainActor var value: Bool { get async { if let result { return result }; return await withCheckedContinuation { waiting = $0 } } }
}

extension JSONValue {
    static func data(_ d: Data) -> JSONValue { .string(d.base64EncodedString()) }
    var data: Data? { string.flatMap { Data(base64Encoded: $0) } }
}

/// 按帧收发。回调都在主队列上。
@MainActor
final class Wire {
    private let connection: NWConnection
    init(_ c: NWConnection) { connection = c }
    nonisolated func close() { connection.cancel() }

    private func bytes(_ n: Int) async throws -> Data {
        if n == 0 { return Data() }
        return try await withCheckedThrowingContinuation { k in
            connection.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, e in
                if let d, d.count == n { k.resume(returning: d) } else { k.resume(throwing: e ?? SyncError("closed", "连接断开")) }
            }
        }
    }

    func frame(limit: Int) async throws -> Data {
        let n = try await bytes(4).reduce(0) { $0 << 8 | Int($1) }
        guard n <= limit else { throw SyncError("badFrame", "收到的数据太大") }
        return try await bytes(n)
    }

    func write(_ d: Data) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            connection.send(content: Handshake.int(d.count) + d, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } })
        }
    }

    /// 握手阶段的明文 JSON，限制在 16 KB 以内。
    func receive() async throws -> JSONValue {
        let v = try JSONDecoder().decode(JSONValue.self, from: await frame(limit: 16_384))
        if let e = v["error"]?.string { throw SyncError(e, "对方取消了") }
        return v
    }
    func send(_ o: [String: JSONValue]) async throws { try await write(JSONEncoder().encode(JSONValue.object(o))) }
}

@MainActor
final class Channel {
    private let wire: Wire
    private var sealer: Sealer, opener: Sealer
    init(_ w: Wire, send: Data, receive: Data) { wire = w; sealer = Sealer(send); opener = Sealer(receive) }
    nonisolated func close() { wire.close() }

    /// 加密和交给系统发送之间没有等待点，次序与计数一致。
    func send(_ o: [String: JSONValue], _ blob: Data = Data()) async throws {
        let j = try JSONEncoder().encode(JSONValue.object(o))
        try await wire.write(sealer.seal(Handshake.int(j.count) + j + blob))
    }

    func receive() async throws -> (JSONValue, Data) {
        let plain = try opener.open(await wire.frame(limit: SyncServer.maxFrame))
        guard plain.count >= 4 else { throw SyncError("badFrame", "") }
        let n = plain.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard n <= plain.count - 4 else { throw SyncError("badFrame", "") }
        return (try JSONDecoder().decode(JSONValue.self, from: Data(plain.dropFirst(4).prefix(n))), Data(plain.dropFirst(4 + n)))
    }
}
