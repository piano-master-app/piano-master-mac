import CryptoKit
import Foundation

public struct SyncError: LocalizedError, Equatable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
    public var errorDescription: String? { message }
}

/// 握手用到的计算，见 docs/sync-protocol.md。只用系统自带的 CryptoKit。
enum Handshake {
    static func nonce() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func sha256(_ parts: Data...) -> Data {
        var h = SHA256()
        parts.forEach { h.update(data: $0) }
        return Data(h.finalize())
    }

    static func str(_ s: String) -> Data { let d = Data(s.utf8); return int(d.count) + d }
    static func int(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }

    static func hkdf(_ input: Data, salt: Data, info: String) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input), salt: salt, info: Data(info.utf8), outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    /// CryptoKit 载入公钥时会检查点在曲线上。
    static func agree(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: Data) throws -> Data {
        guard theirs.count == 65, let key = try? P256.KeyAgreement.PublicKey(x963Representation: theirs) else { throw SyncError("badKey", "对方的公钥无效") }
        return try mine.sharedSecretFromKeyAgreement(with: key).withUnsafeBytes { Data($0) }
    }

    static func same(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

struct Transcript {
    let hash: Data
    init(_ label: String, idC: String, idS: String, pubC: Data, pubS: Data, nonceC: Data, nonceS: Data) {
        hash = Handshake.sha256(Data(label.utf8), Handshake.str(idC), Handshake.str(idS), pubC, pubS, nonceC, nonceS)
    }
    /// 两边各自显示的 6 位核对码。
    var code: String {
        let n = Handshake.sha256(Data("pm-code-1".utf8), hash).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return String(format: "%06d", n % 1_000_000)
    }
    func proof(_ key: Data, _ side: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(side.utf8) + hash, using: SymmetricKey(data: key))) }
}

/// 一个方向的加密或解密，计数器保证同一个 nonce 不会用两次。
struct Sealer {
    let key: SymmetricKey
    private var count: UInt64 = 0
    init(_ key: Data) { self.key = SymmetricKey(data: key) }

    private mutating func next() throws -> AES.GCM.Nonce {
        defer { count += 1 }
        return try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.bigEndian) { Data($0) })
    }
    mutating func seal(_ d: Data) throws -> Data { let b = try AES.GCM.seal(d, using: key, nonce: next()); return Data(b.ciphertext) + b.tag }  // 转成独立的 Data，下标才从 0 开始
    mutating func open(_ d: Data) throws -> Data {
        guard d.count >= 16 else { throw SyncError("badFrame", "收到的数据不完整") }
        return try AES.GCM.open(.init(nonce: next(), ciphertext: d.dropLast(16), tag: d.suffix(16)), using: key)
    }
}

public func sha256Hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
