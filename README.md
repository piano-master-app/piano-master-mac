# Piano Master（macOS）

钢琴学习应用 Piano Master 的桌面端。目前可以把曲谱照片变成能练习的曲谱：

1. 拖入照片（JPG、PNG、HEIC、PDF，可多页），自动找纸边，也可以手动框出其中一首；
2. 识别音符、节奏、指法数字、曲名和速度，自动去掉背面透过来的字；
3. 左边照片、右边曲谱对照着核对，可疑的地方列成清单，用键盘就能改，也可以试听；
4. 存成 `.mxl`，平板上的 Piano Master 和 MuseScore 都能直接打开。

识别全部在本机完成，不联网。

## 快捷键

| 键 | 作用 | 键 | 作用 |
|---|---|---|---|
| ← → | 前后换音 | 1–5 / 0 | 标指法 / 去掉指法 |
| ↑ ↓ | 高低一级（⇧ 八度，⌥ 半音） | [ ] | 时值减半 / 加倍 |
| 回车 | 后面插入一个音 | . | 附点 |
| ⌫ | 删除 | T | 延音线 |
| Tab | 下一处可疑 | 空格 | 试听 / 停止 |

## 开发

见 [AGENTS.md](AGENTS.md)。

Uses [homr](https://github.com/liebharc/homr)。排版使用 [Verovio](https://www.verovio.org)（LGPL-3.0），乐谱字体 Bravura（SIL OFL 1.1）。
