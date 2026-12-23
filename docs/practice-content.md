# 课程、内置曲目与核对数据

课程和内置曲目只在安卓工程里维护（`score/src/main/kotlin/.../content/`），桌面端用导出的文件，不要手改。
练习逻辑两边各有一份：安卓 `score/`（Kotlin），桌面 `Sources/PracticeKit/`（Swift），文件一一对应。改一边必须同时改另一边，再按下面的步骤核对。

## 重新导出

在安卓工程目录里运行（`JAVA_HOME` 指向 Android Studio 自带的 jbr）：

```sh
./gradlew :score:test --tests '*DesktopExportTest*' -PexportDesktop=<桌面端仓库路径> --rerun -q
```

会覆盖：

| 位置 | 内容 |
|---|---|
| `Resources/content/lessons.json` | 单元、课、步骤；步骤用 `type` 区分种类，`score` 是曲谱文件名（不带扩展名） |
| `Resources/content/songs.json` | 内置曲目的编号、曲名、作者、难度、书架、曲谱文件名 |
| `Resources/content/scores/*.musicxml` | 曲目和弹奏步骤的曲谱，相同的只存一份。比排版用的 MusicXML 多了曲名和作者 |
| `docs/practice-vectors/*.json` | 安卓端算出的结果，供 Swift 测试逐项比较 |

核对数据分四份：`pieces`（时间轴、指法、难度、学习路径）、`importers`（自编的各种格式小样和坏文件）、
`sessions`（固定按键动作和对应的全部事件）、`logic`（建议、每日计划、反复展开、和弦名、音名等）。

## 核对

```sh
xcodegen generate
xcodebuild -project PianoMaster.xcodeproj -scheme PracticeKit -derivedDataPath build/dd-kit test
```

## 用真实曲谱核对

导出时加 `-PscoreDir=<曲谱目录>`，安卓端的结果写到 `build/real-vectors/`（不进仓库）；再给 Swift 测试加上环境变量
`TEST_RUNNER_PM_REAL_SCORES=<同一目录>`。曲谱目录只读，曲谱和由它生成的数据都不要放进仓库。

## 两边次序不固定的地方

安卓端有两处用 HashSet 存放，每次运行先后可能不同，导出时排过序：等待模式里还没按对的音、同一个音上的多个装饰记号。
Swift 里前者按音高从低到高，后者按 `Artic` 的书写次序。
