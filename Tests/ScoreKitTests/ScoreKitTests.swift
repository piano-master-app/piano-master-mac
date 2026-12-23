import XCTest
@testable import ScoreKit

final class ScoreKitTests: XCTestCase {
    /// 两小节 2/4：右手 C5 八分 ×2、D5 四分 | E5 二分；左手 C3 二分 | 和弦 C3 E3 G3 二分。
    static let xml = """
        <score-partwise version="4.0"><part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list><part id="P1">
        <measure number="1"><attributes><divisions>2</divisions><key><fifths>0</fifths></key><time><beats>2</beats><beat-type>4</beat-type></time><staves>2</staves><clef number="1"><sign>G</sign><line>2</line></clef><clef number="2"><sign>F</sign><line>4</line></clef></attributes>
        <note id="a"><pitch><step>C</step><octave>5</octave></pitch><duration>1</duration><voice>1</voice><type>eighth</type><staff>1</staff><beam number="1">begin</beam><notations><slur type="start" number="1"/></notations></note>
        <note id="b"><pitch><step>F</step><octave>5</octave></pitch><duration>1</duration><voice>1</voice><type>eighth</type><staff>1</staff><beam number="1">end</beam></note>
        <note id="c"><pitch><step>D</step><octave>5</octave></pitch><duration>2</duration><voice>1</voice><type>quarter</type><staff>1</staff><notations><slur type="stop" number="1"/></notations></note>
        <backup><duration>4</duration></backup>
        <note id="d"><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><voice>5</voice><type>half</type><staff>2</staff></note></measure>
        <measure number="2"><note id="e"><pitch><step>E</step><octave>5</octave></pitch><duration>4</duration><voice>1</voice><type>half</type><staff>1</staff></note>
        <backup><duration>4</duration></backup>
        <note id="f"><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><voice>5</voice><type>half</type><staff>2</staff></note>
        <note id="g"><chord/><pitch><step>E</step><octave>3</octave></pitch><duration>4</duration><voice>5</voice><type>half</type><staff>2</staff></note>
        <note id="h"><chord/><pitch><step>G</step><octave>3</octave></pitch><duration>4</duration><voice>5</voice><type>half</type><staff>2</staff></note></measure>
        </part></score-partwise>
        """

    func make() throws -> Score { try Score(xml: Data(Self.xml.utf8)) }

    /// 存出去再读回来，内容不变。
    func same(_ s: Score, file: StaticString = #filePath, line: UInt = #line) throws {
        let again = try Score(xml: s.data())
        XCTAssertEqual(again.notes, s.notes, file: file, line: line)
        XCTAssertEqual(again.measures, s.measures, file: file, line: line)
    }

    func testReadsNotes() throws {
        let s = try make()
        XCTAssertEqual(s.notes.map(\.id), ["a", "b", "c", "d", "e", "f", "g", "h"])
        XCTAssertEqual(s.note("b")?.onset, 0.5)
        XCTAssertEqual(s.note("d")?.onset, 0)
        XCTAssertEqual(s.note("h")?.onset, 0)
        XCTAssertEqual(s.measures[1].actual, [1: 2, 2: 2])
        XCTAssertTrue(s.issues(doubts: []).isEmpty)
        try same(s)
    }

    func testMoveFollowsKeyAndWritesAccidental() throws {
        let s = try make()
        s.setKey(1)
        XCTAssertEqual(s.note("b")?.pitch?.name, "F♯5", "没写临时记号的音跟着新调号走")
        XCTAssertNil(s.element("b")?.child("accidental"))
        s.setAlter("b", 0)
        XCTAssertEqual(s.element("b")?.text("accidental"), "natural")
        s.move("b", by: 1)
        XCTAssertEqual(s.note("b")?.pitch?.name, "G5")
        XCTAssertNil(s.element("b")?.child("accidental"))
        s.setKey(-2)
        XCTAssertEqual(s.note("e")?.pitch?.name, "E♭5")
        s.setKey(0)
        XCTAssertEqual(s.note("e")?.pitch?.name, "E5")
        try same(s)
    }

    func testLengthChangeKeepsOtherHand() throws {
        let s = try make()
        s.setLength("c", type: "eighth", dots: 0)
        XCTAssertEqual(s.measures[0].actual[1], 1.5)
        XCTAssertEqual(s.note("d")?.onset, 0, "左手不应错位")
        XCTAssertEqual(s.issues(doubts: []).map(\.text), ["第 1 小节右手少了 1/2 拍"])
        s.setLength("c", type: "quarter", dots: 1)
        XCTAssertEqual(s.note("c")?.beats, 1.5)
        XCTAssertEqual(s.issues(doubts: []).map(\.text), ["第 1 小节右手多了 1/2 拍"])
        s.setLength("f", type: "quarter", dots: 0)
        XCTAssertEqual(["f", "g", "h"].map { s.note($0)!.beats }, [1, 1, 1], "和弦一起改")
        try same(s)
    }

    func testDeleteMelodyNoteBecomesRest() throws {
        let s = try make()
        s.delete("a")
        XCTAssertNil(s.note("a")?.pitch)
        XCTAssertEqual(s.measures[0].actual[1], 2)
        XCTAssertFalse(String(decoding: s.data(), as: UTF8.self).contains("slur"), "连线少了一头要整条去掉")
        XCTAssertNil(s.element("b")?.child("beam"), "只剩一个八分音符，不该还有符杠")
        s.fill("a")
        XCTAssertEqual(s.note("a")?.pitch?.name, "B4")
        XCTAssertEqual(s.element("a")?.text("beam"), "begin")
        s.delete("a"); s.delete("a")
        XCTAssertNil(s.note("a"))
        XCTAssertEqual(s.note("b")?.onset, 0)
        try same(s)
    }

    func testChordEdits() throws {
        let s = try make()
        s.delete("f")
        XCTAssertEqual(s.note("g")?.isChordMember, false)
        XCTAssertEqual(s.chord(of: "h"), ["g", "h"])
        XCTAssertEqual(s.measures[1].actual[2], 2)
        let id = try XCTUnwrap(s.addToChord("g"))
        XCTAssertEqual(s.note(id)?.pitch?.name, "A3", "三度音已被占用，往上让一级")
        XCTAssertEqual(s.chord(of: id).count, 3)
        try same(s)
    }

    func testInsertNoteAndTie() throws {
        let s = try make()
        let id = try XCTUnwrap(s.insertAfter("c"))
        XCTAssertEqual(s.note(id)?.onset, 2)
        XCTAssertEqual(s.note("d")?.onset, 0)
        s.toggleTie("c")
        XCTAssertEqual(s.note("c")?.tiedToNext, true)
        XCTAssertEqual(s.note(id)?.tiedFromPrevious, true)
        XCTAssertEqual(s.sounds().first { $0.id == "c" }?.length, 2)
        s.move("c", by: 1)
        XCTAssertEqual(s.note(id)?.tiedFromPrevious, false, "改了音高，延音线要去掉")
        try same(s)
    }

    func testFingerKeepsOtherNotations() throws {
        let s = try make()
        s.setFinger("a", 3); s.setFinger("a", 2)
        XCTAssertEqual(s.note("a")?.finger, 2)
        XCTAssertTrue(s.element("a")!.xmlString.contains("slur"))
        s.setFinger("a", nil)
        XCTAssertNil(s.note("a")?.finger)
        s.setFinger("f", 1); s.setFinger("g", 1)
        XCTAssertEqual(s.issues(doubts: []).first?.kind, .sameFinger)
        try same(s)
    }

    func testMeasuresAndRepeats() throws {
        let s = try make()
        s.insertMeasure(after: 0)
        XCTAssertEqual(s.measures.map(\.number), ["1", "2", "3"])
        XCTAssertTrue(s.issues(doubts: []).isEmpty)
        s.deleteMeasure(0)
        XCTAssertEqual(s.measures.count, 2)
        XCTAssertEqual(s.measures[0].beats, 2, "拍号要挪到下一小节")
        s.setRepeat(1, start: false, on: true)
        XCTAssertTrue(s.measures[1].repeatEnd)
        s.setRepeat(1, start: false, on: false)
        XCTAssertFalse(s.measures[1].repeatEnd)
        try same(s)
    }

    func testAppendDropsRepeatedSigns() throws {
        let s = try make(), t = try make()
        s.append(t)
        XCTAssertEqual(s.measures.count, 4)
        XCTAssertEqual(Set(s.notes.map(\.id)).count, 16)
        XCTAssertEqual(s.notes.last?.beats, 2)
        XCTAssertEqual(String(decoding: s.data(), as: UTF8.self).components(separatedBy: "<clef").count - 1, 2)
        try same(s)
    }

    func testTempoAndTitle() throws {
        let s = try make()
        s.title = "练习"; s.composer = "车尔尼"
        s.tempo = ("Allegretto", 108)
        XCTAssertEqual(s.tempo.words, "Allegretto"); XCTAssertEqual(s.tempo.bpm, 108)
        s.tempo = ("", nil)
        XCTAssertNil(s.tempo.bpm)
        XCTAssertEqual(try Score(xml: s.data()).title, "练习")
    }

    func testQuadMapping() {
        let q = Quad([CGPoint(x: 0.1, y: 0.05), CGPoint(x: 0.9, y: 0.12), CGPoint(x: 0.95, y: 0.9), CGPoint(x: 0.02, y: 0.97)])
        XCTAssertTrue(q.isUsable)
        for (flat, photo) in zip(Quad.full.points, q.points) {
            XCTAssertEqual(q.toPhoto(flat).x, photo.x, accuracy: 1e-9); XCTAssertEqual(q.toPhoto(flat).y, photo.y, accuracy: 1e-9)
        }
        let p = CGPoint(x: 0.37, y: 0.61), back = q.toFlat(q.toPhoto(p))
        XCTAssertEqual(back.x, p.x, accuracy: 1e-9); XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
        XCTAssertFalse(Quad([CGPoint(x: 0, y: 0), CGPoint(x: 0.2, y: 0.9), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]).isUsable)
    }

    /// 引擎直接读 PDF 的结果：没有谱的页是空的；节奏有歧义的小节要列进核对清单。
    func testPDFReading() throws {
        let xml = Self.xml.replacingOccurrences(of: "\n", with: "")
        let json: [String: Any] = ["title": "曲名", "composer": "", "pages": [NSNull(), ["xml": xml, "notes": [["id": "a", "at": [0.2, 0.3], "finger": NSNull()], ["id": "b", "at": [0.4, 0.3]]], "doubts": [["kind": "rhythm", "note": 1]], "staffs": []]]]
        let r = try JSONDecoder().decode(PDFReading.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(r.pages[0])
        let page = try RecognizedPage(XCTUnwrap(r.pages[1]), texts: [], quad: .full, page: 1)
        XCTAssertEqual(page.positions["b"], CGPoint(x: 0.4, y: 0.3))
        XCTAssertEqual(page.score.issues(doubts: page.doubts).map(\.text), ["第 1 小节：原谱上的节奏有歧义，请对照看一眼"])
    }

    /// 符杠跨两行谱时，一个声部的音分写在两行上，不能算哪只手少了拍子。
    func testVoiceAcrossStaves() throws {
        let note = { (d: Int, v: Int, s: Int) in "<note><pitch><step>C</step><octave>4</octave></pitch><duration>\(d)</duration><voice>\(v)</voice><type>quarter</type><staff>\(s)</staff></note>" }
        let s = try Score(xml: Data("""
            <score-partwise version="4.0"><part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list><part id="P1">
            <measure number="1"><attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time><staves>2</staves></attributes>
            \(note(2, 1, 1))\(note(1, 1, 2))\(note(1, 1, 1))<backup><duration>4</duration></backup>\(note(2, 5, 2))</measure>
            </part></score-partwise>
            """.utf8))
        XCTAssertEqual(s.measures[0].actual, [1: 4, 2: 4])
        XCTAssertTrue(s.issues(doubts: []).isEmpty)
    }

    func testPackageRoundTrip() throws {
        var p = ScorePackage()
        p.score = try make().data(); p.title = "第 36 条"; p.sourceName = "IMG_1.jpg"
        p.pages = [.init(file: "pianomaster/pages/1.jpg", width: 100, height: 80, quad: Quad([.zero, CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 1)]), recognized: true)]
        p.files["pianomaster/pages/1.jpg"] = Data([1, 2, 3])
        p.positions["a"] = .init(page: 0, point: CGPoint(x: 0.25, y: 0.5))
        p.doubts = [.init(kind: .noHead, note: "a")]
        p.extraManifest["future"] = 7
        p.extraEntries = [.init(name: "pianomaster/other.bin", data: Data("x".utf8))]
        let q = try ScorePackage(p.data())
        XCTAssertEqual(q.title, "第 36 条"); XCTAssertEqual(q.positions, p.positions); XCTAssertEqual(q.doubts, p.doubts)
        XCTAssertEqual(q.pages[0].quad, p.pages[0].quad); XCTAssertEqual(q.files, p.files)
        XCTAssertEqual(q.extraManifest["future"] as? Int, 7, "不认识的字段要原样保留")
        XCTAssertEqual(q.extraEntries, p.extraEntries)
        XCTAssertEqual(try Score(xml: q.score!).notes.count, 8)
    }

    func testZipRejectsDamage() throws {
        var d = Zip.write([.init(name: "mimetype", data: Data("m".utf8)), .init(name: "a.xml", data: Data(repeating: 65, count: 5000))])
        XCTAssertLessThan(d.count, 1000)
        XCTAssertEqual(try Zip.read(d)[1].data.count, 5000)
        d[78] ^= 0xFF  // 第二个文件的压缩内容
        XCTAssertThrowsError(try Zip.read(d))
        XCTAssertThrowsError(try Zip.read(Data("not a zip".utf8)))
    }

    /// 真实文件：环境变量 PM_SAMPLES 指向的目录里的 .mxl 都要能读、能存、内容不变。
    func testRealFiles() throws {
        guard let dir = ProcessInfo.processInfo.environment["PM_SAMPLES"], !dir.isEmpty else { throw XCTSkip("没有设置 PM_SAMPLES") }
        let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".mxl") }
        XCTAssertFalse(files.isEmpty)
        for f in files {
            let p = try ScorePackage(Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(f)))
            let s = try Score(xml: XCTUnwrap(p.score))
            XCTAssertFalse(s.notes.isEmpty, f)
            try same(s)
        }
    }
}
