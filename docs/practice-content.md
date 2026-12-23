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

## 演奏时怎么处理记号

都在时间轴里算好（`Timeline`），两端一致；谱上写的仍是一个音，也只按一个音判定。

- **颤音、波音、回音**：`PerfNote.strokes` 是实际要弹的每一下。从主音开始，颤音停在主音，后面有倚音就在倚音前收住。
  相邻的音先看记号自带的升降号，再看本小节前面的升降，最后看调号。自己弹时来回弹到的音不算错。
- **力度**：两个记号之间不变，渐强渐弱里匀速变化；`cresc.`、`dim.` 只写字的管到下一个记号，最多四小节。`sfz` 只管一个音，`fp` 之后变轻。
- **同一个音**：两个声部同时写到同一个键，合成一次。踏板前后重叠时，后一段踩下前一段就结束。
- **哪只手弹**：声部号按“每行四个”编排的 MusicXML 按声部号算，所以画在另一行谱上的音不会换手；其余按画的位置算。
- **手势演示**按 `strokes` 来，倚音只有标了手指的才示范。

## 两边次序不固定的地方

安卓端有两处用 HashSet 存放，每次运行先后可能不同，导出时排过序：等待模式里还没按对的音、同一个音上的多个装饰记号。
Swift 里前者按音高从低到高，后者按 `Artic` 的书写次序。
