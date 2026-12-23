"""直接读 PDF。样本和答案由 MuseScore 从同一份谱导出，都是本项目自己做的谱：

- all-marks：各种记号各来一处（跨两行谱的符杠、几房子、踏板、八度、琶音、换调换拍换谱号……）
- beyer-086、czerny-046：课包里的练习曲
- random：随机出的谱，双声部里混着三、五、六、七连音

名字带 -4 的由 MuseScore 4.7 导出，其余是 3.2；两个版本的字体和排版习惯不同。
"""

import json
import os
import subprocess
import sys
import xml.etree.ElementTree as ET
from fractions import Fraction as F
from pathlib import Path

import pytest

ROOT = Path(__file__).parent.parent
SAMPLES = Path(__file__).parent / "pdf"
sys.path.insert(0, str(ROOT / "eval"))

from pdf_check import compare  # noqa: E402

from pm_engine import pdf  # noqa: E402
from pm_engine.vector import NotExact  # noqa: E402


@pytest.mark.parametrize("name", ["all-marks", "beyer-086", "czerny-046"])
def test_everything_matches(name):
    r = compare(SAMPLES / f"{name}.pdf")
    assert r["小节"][0] == r["小节"][1]
    wrong = {k: v[3] for k, v in r["种类"].items() if v[1] or v[2]}
    assert not wrong
    assert set(r["提醒"]) == {"对，没提醒"}, "都读对了，就不该再请人看"


def test_musescore_4():
    r = compare(SAMPLES / "all-marks-4.pdf")
    # 渐强线的头画在两拍之间，版面上看不出算哪一拍
    assert not {k: v[3] for k, v in r["种类"].items() if (v[1] or v[2]) and k != "渐变"}


def test_hidden_rest_in_second_voice():
    """MuseScore 4：左手高声部开头的休止符没画出来，两个八分音符要从第二拍起，不能和低音排成同时"""
    r = compare(SAMPLES / "beyer-100-4.pdf")
    assert r["种类"]["音"][1:3] == (0, 0)


def test_dense_tuplets_and_voices():
    r = compare(SAMPLES / "random.pdf")
    assert r["种类"]["音"][:3] == (r["种类"]["音"][0], 0, 0)
    assert r["种类"]["音"][0] > 250


def test_heading_and_positions():
    r = pdf.read(str(SAMPLES / "all-marks.pdf"))
    assert (r["title"], r["composer"]) == ("All Marks", "Piano Master")
    page = r["pages"][0]
    root = ET.fromstring(page["xml"])
    ids = [n.get("id") for n in root.iter("note")]
    assert ids == [n["id"] for n in page["notes"]], "每个音都要有编号和在原图上的位置"
    assert all(0 < v < 1 for n in page["notes"] for v in n["at"])
    assert [s["upper"] for s in page["staffs"]] == [True, False] * (len(page["staffs"]) // 2)
    crossing = [n for n in root.iter("note") if int(n.findtext("staff")) != (int(n.findtext("voice")) - 1) // 4 + 1]
    assert len(crossing) == 1, "符杠跨两行谱时，写在另一行上的那个音仍属于同一个声部"


def test_other_pdfs_are_left_to_image_recognition(tmp_path):
    with pytest.raises(NotExact):
        pdf.read(str(SAMPLES / "one-staff.pdf"))
    import pypdfium2 as pdfium

    blank = pdfium.PdfDocument.new()
    blank.new_page(595, 842)
    blank.save(str(tmp_path / "blank.pdf"))
    with pytest.raises(NotExact):
        pdf.read(str(tmp_path / "blank.pdf"))


def test_worker_answers_pdf_requests(tmp_path):
    broken = tmp_path / "broken.pdf"
    broken.write_bytes(b"%PDF-1.4 oops")
    requests = "".join(json.dumps({"id": i, "pdf": str(p)}) + "\n" for i, p in enumerate((SAMPLES / "all-marks.pdf", SAMPLES / "one-staff.pdf", broken)))
    done = subprocess.run([sys.executable, "-m", "pm_engine.worker"], input=requests, capture_output=True, text=True, timeout=60, env={**os.environ, "PYTHONPATH": str(ROOT)})
    ends = {m["id"]: m for m in map(json.loads, done.stdout.splitlines()) if m["event"] in ("result", "error")}
    assert len(ends[0]["reading"]["pages"]) == 1
    assert ends[1]["code"] == ends[2]["code"] == "notExact"


def test_durations_are_whole_numbers():
    for name in ("random", "all-marks"):
        for page in pdf.read(str(SAMPLES / f"{name}.pdf"))["pages"]:
            for e in ET.fromstring(page["xml"]).iter("duration"):
                assert F(e.text).denominator == 1 and int(e.text) > 0
