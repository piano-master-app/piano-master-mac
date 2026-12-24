# 手势演示

用 3D 双手示范怎么弹：看哪根手指按哪个键、什么时候提前准备、拇指怎么穿过去。两端都是原生绘制，不用网页，也不用第三方库。

| 部分 | 安卓 | Mac |
|---|---|---|
| 动作 | `score/.../hand/HandMotion.kt`、`HandShape.kt` | `Sources/PracticeKit/Hand/` |
| 绘制 | `app/.../practice/HandRenderer.kt`（OpenGL ES 3.0） | `Sources/App/Practice/HandRenderer.swift`、`Resources/hand/hand.metal`（Metal） |
| 界面 | `app/.../ui/HandDemo.kt` | `Sources/App/Practice/HandView.swift` |
| 模型 | `app/src/main/assets/hand/` | `Resources/hand/` |

## 动作怎么来

输入是时间轴和指法（曲谱标的优先，没标的用推荐指法），输出是任一时刻两只手每个关节的位置。只取决于时间，所以慢放、快进、循环都一样。

1. `HandShape.notes`：手指要换键就提前松开，离得越远松得越早；要换手位的，先松开才移得过去。
2. 每根手指：松开 → 抬起 → 平移到下一个键上方 → 悬停 → 落下。节奏都在 `Pace` 里，提前量是按初学者要看清楚来定的。
3. 手腕：够得着所有正按着的键，相邻的音互相照应，不会一个音拐一下。手离身体正前方越远转得越多，转的时候绕着指尖转，手腕往旁边让，手指仍对着各自的键。
4. 手指不交叉（拇指可以从下面过）、不互相穿过，两手靠近时互相让开，闲着的手指不碰键。
5. 闲着的手指一指对一键：和旁边的手指隔一个白键宽，不并在一起。弹白键时它们弯起来悬在白键上方，不伸到黑键中间；弹黑键时才跟着伸进去。
6. 由指尖反推三节手指各弯多少，骨头长度不变。最后在时间上抹平，只有正按着和快按下的手指保持精确。

动作算法的起点是 [OpenPiano](https://github.com/qiao/openpiano)（MIT），之后按教学需要改过，不再与它保持一致。手模型也来自它，原作是 Blender Studio Human Base Meshes 的 “Hand - Realistic”（CC0）。许可全文见应用的第三方声明。

## 改动时

- 两端的动作逐行对应，改一边必须同时改另一边。以 Mac 端为准生成核对数据，再复制到安卓仓库：
  `TEST_RUNNER_PM_WRITE_HAND=1 xcodebuild … -only-testing:PracticeKitTests/HandTests test` 写出 `docs/hand-vectors.json`，安卓跑 `HandMotionTest` 核对。
- `HandTests` 会检查每首内置曲目：指定的手指按在对的键上，别的手指不误碰、不交叉，骨头不变长。
- 模型文件由 Mac 仓库的 `tools/hand/bake.py` 生成，两端用同一份。
- 着色器两份各写各的（GLSL 和 Metal），颜色和光照要一起改。

## 什么时候显示

试听和慢练默认显示，跟拍默认不显示，可以随时开关，只属于这台设备、不同步。一直看着示范练，拿掉以后容易忘，所以跟拍时要靠自己。
等待你弹的时候，手停在键上方；停久了，每隔两秒多示范按一下。只练一只手时只画那只手。

还没有请钢琴老师看过，手型只经过程序检查。
