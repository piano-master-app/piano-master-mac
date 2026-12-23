# Piano Master（macOS）

钢琴学习应用 [Piano Master](https://github.com/piano-master-app/piano-master) 的桌面端。免费、开源，没有账号，没有广告；识谱在本机完成，不联网。

*The macOS companion to [Piano Master](https://github.com/piano-master-app/piano-master), a free, open-source piano learning app: guided courses, MIDI practice, a 3D hand demo, optical music recognition from photos, and encrypted local sync with the Android app. The interface is in Chinese.*

![手势演示](docs/images/lesson.png)
![课包](docs/images/course.png)

**下载**：[最新安装包](https://github.com/piano-master-app/piano-master-mac/releases/latest)（macOS 14 以上，Apple 芯片）· [课包](https://github.com/piano-master-app/piano-master-courses)

目前是早期版本：课程讲解和手势还没有请钢琴老师审过，识谱用真实照片测得也不多。

**练琴**

- **课程**：8 个单元 23 课，从坐姿、手型到双手合奏；学会后按间隔安排复习；
- **学一首曲子**：自动分段，每段按“听、右手、左手、双手慢合、跟拍”逐步过关，再连成整首；没弹好时给一条具体建议；
- **课包**：把一本教材做成一课一课的，[现成的课包](https://github.com/piano-master-app/piano-master-courses)下载后导入就能学，也能用自己的曲谱做；
- **自由练习**：试听、等待（弹对才往下走）、跟拍（按时机评分）；分手练、变速、选段循环、节拍器、推荐指法；五线谱和下落音符；
- **曲谱**：可以导入 MuseScore、MusicXML 和 MIDI，也有内置曲目；制谱软件导出的 PDF 直接读成曲谱，几秒钟读完整份；照片和扫描的 PDF 会打开识谱窗口；
- **琴**：USB 或蓝牙 MIDI 琴插上即用；没有琴时用鼠标或电脑键盘弹（A 行是白键，上面一行是黑键，Z / X 换八度，空格播放或暂停）；
- **每天**：按设定的时长安排当天练什么，记录练习时长和连续天数。

**照片和 PDF 变成能练习的曲谱**

MuseScore 这类软件导出的 PDF，拖进来就自动读完，指法、连线、力度、踏板都在，不用框选。照片和扫描件要识别：

1. 拖入照片（JPG、PNG、HEIC 或扫描的 PDF，可多页），自动找纸边，也可以手动框出其中一首；
2. 识别音符、节奏、指法数字、曲名和速度，自动去掉背面透过来的字；
3. 左边照片、右边曲谱对照着核对，可疑的地方列成清单，用键盘就能改，也可以试听；
4. 自动收进曲库；导出的 `.mxl` 可以用 MuseScore 打开。

**和平板互通**

- 在“平板”窗口点“配对新平板”，平板上选这台 Mac，两边核对 6 位数字并确认；
- 之后曲谱、练习记录、课程进度自动同步，平板拍的谱子由这台 Mac 识别；
- 可以配对多台平板，几台的进度和曲谱经过 Mac 合在一起；
- 只在同一个局域网内直接传输，全程加密，不经过服务器。关掉窗口后程序留在程序坞，平板才能随时连上来。

识别全部在本机完成，不联网。

## 快捷键（核对曲谱时）

| 键 | 作用 | 键 | 作用 |
|---|---|---|---|
| ← → | 前后换音 | 1–5 / 0 | 标指法 / 去掉指法 |
| ↑ ↓ | 高低一级（⇧ 八度，⌥ 半音） | [ ] | 时值减半 / 加倍 |
| 回车 | 后面插入一个音 | . | 附点 |
| ⌫ | 删除 | T | 延音线 |
| Tab | 下一处可疑 | 空格 | 试听 / 停止 |

## 从源码编译

需要 macOS 14 以上、Xcode、[XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
scripts/build.sh        # 编译到 build/DerivedData
open build/DerivedData/Build/Products/Debug/PianoMaster.app
```

这样编译出来的可以练琴、导入曲谱、和平板同步。要用照片识谱，再运行 `scripts/setup-engine.sh` 装识谱引擎（会下载约 170 MB 模型），见 [engine/README.md](engine/README.md)。

更多脚本、目录结构和改代码时要注意的地方见 [AGENTS.md](AGENTS.md)。

## 参与

见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可

Copyright (C) 2026 xVanTuring。以 [GPL-3.0](LICENSE) 或更新版本发布，不提供任何担保。

Uses homr (https://github.com/liebharc/homr), licensed under AGPL-3.0.
它和本程序的其余部分一起分发时，要同时遵守 AGPL-3.0；模型权重是 CC BY-SA 4.0。

用到的全部第三方作品见 [NOTICE.txt](Resources/licenses/NOTICE.txt)，程序里在“帮助 → 开源许可”也能看到。
你用本程序制作或导出的曲谱、课包归你自己，不受本许可证约束。
