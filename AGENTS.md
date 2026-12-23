# AGENTS.md — Piano Master（macOS）

钢琴学习应用 Piano Master 的桌面端。安卓端在 `/Users/xvan/Project/08_Android/piano-master`。
定位（2026-12-23 用户定）：平板应用的**完整桌面版**，并与平板用 Bonjour 配对同步、替平板识谱。

现状：识谱与核对、曲库、与平板的配对同步、完整练习功能（课程、分步学曲、跟拍评分、识谱练习、练习记录）都已完成。

纯 AppKit，xcodegen 管理工程（`PianoMaster.xcodeproj` 由 `project.yml` 生成，不要手改），macOS 14+，Swift 5 语言模式，没有第三方 Swift 包。

## 构建 / 测试 / 运行

```sh
scripts/build.sh                    # Debug。识谱用 engine/.venv，不复制引擎
scripts/test.sh                     # 曲谱、同步、练习逻辑（Swift）与引擎（Python）的单元测试，并行；PM_REAL_SCORES=<目录> 加测真实曲谱
scripts/selftest.sh 照片 [目录]      # 走完整流程并截图；窗口在最底层，不抢焦点
scripts/synctest.sh [照片]           # 与安卓端真正对接：配对、同步、传文件、识谱（只走本机回环地址）
scripts/practicetest.sh 输出目录      # 各页面截图，并用虚拟琴从等待弹到跟拍，检查成绩和进度
scripts/libtest.sh 数据目录 输出目录 [曲谱目录]  # 曲库和平板窗口的截图与修改、删除检查；给了曲谱目录就逐份导入（只读）
scripts/coursetest.sh 输出目录        # 做课包、写讲解、排序、上课、导出、删除、再导入
scripts/handtest.sh 输出目录          # 手势演示各个角度的截图和流畅度
scripts/build-engine.sh             # 组装可分发的引擎到 build/engine（约 400 MB）
CONFIG=Release scripts/build.sh     # 正式版，引擎装进程序包
```

引擎开发环境：`cd engine && $(pyenv prefix)/bin/python -m venv .venv && uv pip install --python .venv/bin/python -e ".[dev]"`，
模型放 `engine/models`（来源见 `engine/README.md`）。这台机器 pyenv 的 3.13.11 缺 ssl 模块，pip 不能联网，所以用 uv 装包。

## 结构

```
Sources/ScoreKit/   纯逻辑，不许 import 界面框架：曲谱读写与修改、.mxl 包、透视几何、核对清单、试听事件
Sources/PracticeKit/ 练习的全部逻辑，与安卓端 score 模块逐项对应：曲谱解析（MuseScore / MusicXML / MIDI）、时间轴、判定、指法、分段学习、每日计划
Sources/SyncKit/    与平板的配对、加密、合并、服务端（Network.framework + CryptoKit），协议见 docs/sync-protocol.md
Sources/App/Main/     主窗口（今天、课程、曲库、识谱练习、自由弹奏、练习记录）、曲目主页、设置、连琴向导
Sources/App/Practice/ 练习窗口：控制器、采样钢琴、CoreMIDI、键盘与下落音符、课程和分步播放
Sources/App/        Store（曲库、进度、同步、替平板识谱的队列）；照片核对窗口：ScoreDocument（NSDocument）、照片画布、曲谱网页、检查器、引擎进程、系统文字识别
Resources/engraver/ Verovio 排版页面。`practice.js` / `practice.css` 与安卓端 `assets/engraver/engraver.*` 完全相同，改动时一起改
Resources/content/  课程和内置曲目，由安卓工程导出，不要手改，见 docs/practice-content.md
Resources/piano/    钢琴采样，与安卓端相同
Resources/hand/     手势演示的手和琴键模型（tools/hand/bake.py 生成），与安卓端相同
engine/pm_engine/   识谱引擎（Python），见 engine/README.md
tools/czerny599/    从制谱软件导出的 PDF 读谱、做课包；做新书或改这本，按 `.claude/skills/score-pdf-to-course` 的步骤来
engine/synth/       随机练习曲生成器（答案 + 仿真照片）    engine/eval/  评测脚本与标准答案
```

## 要点

- **练习逻辑以安卓端的 Kotlin 为准**。改 PracticeKit 时两边一起改，再用 `docs/practice-vectors` 核对（由安卓端导出）。
- 判定在 `practice` 队列里每 4 毫秒推进一次，界面只读 `PracticeController` 在主线程上的属性；MIDI 回调在 CoreMIDI 的线程上。
- 窗口被完全挡住时系统会暂停网页的动画回调，`practice.html` 里有定时后备；自检的窗口在最底层，另外关掉了遮挡检测。
- **课包**（`docs/course-format.md`，两个仓库各一份，保持一致）存在曲库里，扩展名 `pmcourse`，编号就是课包自己的 `id`；`Store.entries` 不含课包，课包在 `Store.courses`。课的编号是“课包:课”，曲子是“课包:曲谱键”。
- **手势演示**见 `docs/hand-motion.md`：动作在 `PracticeKit/Hand`，与安卓端逐行对应；画面用 Metal，着色器是资源文件、启动时编译（这台机器没装 Metal 工具链）。`Prefs` 新增的项要用可选值，否则旧的 `local.json` 会读不出来，配对信息就丢了。
- 音频回调里不分配内存、不等锁：只尝试加锁取指令，拿不到就下一周期再取。
- 练习窗口全程序只有一个，曲谱网页也只有一份（载入较慢），换内容时重复使用。
- 用户平时直接运行 `build/DerivedData/.../Release` 里的程序，**它在运行时不要重编 Release**，需要时换 `-derivedDataPath`。

- **协议和合并规则有两份实现**（这里的 SyncKit 和安卓仓库的 `sync/`），改一边必须同时改另一边和 `docs/sync-protocol.md`；
  `docs/sync-vectors` 由安卓端测试生成（`:sync:test -PwriteVectors`），生成后复制过来。
- **自检服务会自动同意配对，只能监听回环地址，绝不能向局域网广播**。真机配对必须由用户在两边确认。
- 日志、报错里不写对方的网络地址。`local.json` 里有配对密钥，权限 600，不进仓库。
- 曲库文件以编号命名，内容以 `state.json` 里的记录为准；改了文件要经过 `Store.saved` 才会同步。删除是一条带时间的记录，不是抹掉。

- **文件格式就是与平板交换的 `.mxl`**（`docs/score-format.md`，与安卓仓库里的那份保持一致）。只登记为 Alternate，不抢 MuseScore 的默认打开方式。
- **MusicXML 文档本身就是数据**：`Score` 直接改 DOM，没动过的内容原样保留。子元素次序有规定，插入一律用 `place` / `put`。
- 改一只手的时值后要同步改后面的 `<backup>`（`shiftBackup`），否则另一只手会错位。
- **所有修改都走 `ScoreDocument.edit`**，由它登记撤销。撤销管理器关掉了按事件合并（`groupsByEvent = false`），
  因为识别完成不在事件里，否则会和下一次修改并成一步，撤销一次就把整个识别结果撤掉。
- 引擎是常驻子进程，标准输入输出逐行 JSON。接收必须走主队列：结果分几块到达，用 `Task` 会乱序。
- 命令行参数里不要直接写文件路径，AppKit 会当成要打开的文档并弹窗；用 `-名称 值` 的写法。
- 音符位置（`positions`）存的是**原照片**上的比例坐标；引擎给的是拉正后图上的，经 `Quad` 换算。
