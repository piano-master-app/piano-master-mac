import CryptoKit
import XCTest
@testable import SyncKit

final class SyncKitTests: XCTestCase {
    private struct MergeCase: Decodable { let a: SyncState, b: SyncState, merged: SyncState }
    private struct CryptoCase: Decodable { let idC, idS, pubC, pubS, nonceC, nonceS, shared, pairKey, code, proof: String; let sealed: [String] }

    private func vectors<T: Decodable>(_ name: String) throws -> [T] {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/sync-vectors")
        return try JSONDecoder().decode([T].self, from: Data(contentsOf: dir.appendingPathComponent(name)))
    }
    private func un(_ h: String) -> Data { Data(stride(from: 0, to: h.count, by: 2).map { i in let s = h.index(h.startIndex, offsetBy: i); return UInt8(h[s..<h.index(s, offsetBy: 2)], radix: 16)! }) }

    /// 安卓端生成的数据：合并结果必须逐字相同，且与次序无关。
    func testMergeMatchesAndroid() throws {
        let cases: [MergeCase] = try vectors("merge.json")
        XCTAssertGreaterThan(cases.count, 50)
        for c in cases {
            XCTAssertEqual(c.a.merged(c.b), c.merged); XCTAssertEqual(c.b.merged(c.a), c.merged); XCTAssertEqual(c.merged.merged(c.a), c.merged)
            XCTAssertEqual(try JSONDecoder().decode(SyncState.self, from: JSONEncoder().encode(c.merged)), c.merged)
        }
    }

    func testCryptoMatchesAndroid() throws {
        for c in try vectors("crypto.json") as [CryptoCase] {
            let t = Transcript("pm-pair-1", idC: c.idC, idS: c.idS, pubC: un(c.pubC), pubS: un(c.pubS), nonceC: un(c.nonceC), nonceS: un(c.nonceS))
            let key = Handshake.hkdf(un(c.shared), salt: t.hash, info: "pair")
            XCTAssertEqual(key, un(c.pairKey)); XCTAssertEqual(t.code, c.code); XCTAssertEqual(t.proof(key, "client"), un(c.proof))
            var open = Sealer(key), seal = Sealer(key)
            for (text, sealed) in zip(["你好", "第二帧"], c.sealed) {
                XCTAssertEqual(try open.open(un(sealed)), Data(text.utf8)); XCTAssertEqual(try seal.seal(Data(text.utf8)), un(sealed))
            }
        }
    }

    func testRejectsBadKeyAndTampering() throws {
        let mine = P256.KeyAgreement.PrivateKey()
        var bad = P256.KeyAgreement.PrivateKey().publicKey.x963Representation; bad[40] &+= 1
        XCTAssertThrowsError(try Handshake.agree(mine, bad))
        var seal = Sealer(Data(repeating: 7, count: 32)), open = seal
        var d = try seal.seal(Data("a".utf8)); d[0] ^= 1
        XCTAssertThrowsError(try open.open(d))
        XCTAssertThrowsError(try open.open(Data([1, 2])))
    }
}
