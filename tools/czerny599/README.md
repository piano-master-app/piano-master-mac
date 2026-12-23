# 车尔尼 599 课包

把 IMSLP 856415（Yufan 2023 年制谱，CC0 1.0）的 PDF 直接读成曲谱，加上讲解，做成 `车尔尼599.pmcourse`。
这份 PDF 是制谱软件导出的，每个音头、指法、休止符都是带编码的字符，坐标精确，所以不用图像识别。

```sh
mutool trace czerny599.pdf 1-76 > all.xml
python3 read_pdf.py all.xml x          # 只检查：拍数、没有归属的符号
python3 build_pack.py all.xml 车尔尼599.pmcourse
```

PDF 和生成的文件不进仓库，放在 `build/czerny599/`。只用 Python 标准库。

| 文件 | 作用 |
|---|---|
| `read_pdf.py` | 分行、分小节，读出音高、时值、声部、指法、连线、力度、装饰音 |
| `write_xml.py` | 写成 MusicXML |
| `lessons_*.txt` | 讲解：`编号 | 标题 | 目标 | 难点小节 | 难点提示`，下面是正文；`==` 开头的是章节 |
| `build_pack.py` | 合成课包；课包编号写死在里面，不要改，学习进度按它记 |

## 怎样确认读对了

- 每个小节的拍数都等于拍号（弱起和反复处拆开的除外）。
- 印出来的 22720 个音头、7867 个指法数字、1160 个反复点、全部附点和升降号都恰好用到一次。
- 第 36 条与照片人工核对过的答案逐音一致。
- 识谱引擎独立读了一遍，不一致的小节抽查原图；查出的错误都已改掉。
- 两端导入后要弹的音逐个相同：安卓 `CourseFileTest`（`-PcourseFile=`），Mac `testCourseFile`（`PM_COURSE_FILE=`）。

讲解还没有请钢琴老师看过。
