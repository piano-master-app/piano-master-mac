# 识谱引擎

照片 → MusicXML，另外给出每个音在照片上的位置、指法数字和可疑处。由桌面端作为子进程启动（`python -m pm_engine.worker`）。

## 安装

```sh
scripts/setup-engine.sh                      # 在仓库根目录运行：建 Python 环境、装依赖、下载模型
cd engine && .venv/bin/python -m pytest -q   # 确认能用
```

需要 Python 3.12 以上，或装有 [uv](https://docs.astral.sh/uv/)。模型约 170 MB。
Debug 版的程序直接用这里的环境；正式版用 `scripts/build-engine.sh` 组装一份装进程序包。

## 步骤

1. **去透字**（`clean.py`）：拉平光照，去掉背面透过来的字。按“够深 / 挨着浓墨 / 长直线”三路判断，结果只当遮罩，保留原灰度。
2. **homr**：找谱线、符头（分割网络），再逐行读成音符（识别网络）。没有改动它的代码。
3. **找指法**（`fingering.py`、`digits.py`）：单独成块、大小合适的墨迹交给一个 88 KB 的小分类器判断是不是 1–5；上下叠放的先合成一叠，再整叠配给和弦。
4. **对账与重读**（`recognize.py` 的 `_agreement`、`_variants`）：每行读完和图上的符头比较，对不上就换处理方式重读，取最吻合的。
   最有效的一种是先把指法数字擦掉，homr 常把它们当成三连音或 8va。

## 成绩（基线，2026-12-23）

指标见 `eval/score.py`：音符 = 音高和时值都对；指法 = 数字对且落在正确的音上。

| 题目 | 音符 | 指法 |
|---|---|---|
| 车尔尼 599 第 36 条，手机照片 | 99 / 99 | 26 / 27，多认 2 |
| 同一张照片：拍歪、透视、变暗、模糊、缩小、强压缩、三种裁剪 | 复测过的都是 99 / 99 | 模糊时最差，20 / 27 |
| 随机练习曲 12 页（种子 2，未参与调试） | 1281 / 1282，多认 1 | 475 / 506，多认 13 |

真实照片目前**只有一张**，随机练习曲的版式也比真书简单，所以这些数字不代表所有教材。需要更多真实页面。

```sh
.venv/bin/python synth/make.py ../build/synth2 --count 12 --seed 2 && eval/run_synth.sh ../build/synth2 12
eval/run_photo.sh eval/truth/czerny599-36.json 照片…
```

以后的端到端实验模型（图片 → 曲谱）用同一套题和指标比较，只要输出 MusicXML 即可：`eval/score.py 标准答案 结果.musicxml`。

已知不足：不认歌词、踏板、装饰音的演奏法；大谱表以外的编制（合唱、多声部分行）不做重读。

## 模型

`engine/models` 不进仓库。`scripts/get-models.sh` 从 homr 的发布页下载，并按 `models.sha256` 核对。

数字分类器重新训练（只用字体合成样本，约 40 秒）：`.venv/bin/python train/train_digits.py --bravura ../Resources/engraver/Bravura.otf`

## 许可

- homr：AGPL-3.0，附加条款允许与其他许可的代码组合分发，条件是在“关于”里写明 “Uses homr (https://github.com/liebharc/homr), licensed under AGPL-3.0”，并公开对它的修改（目前没有修改）。
- homr 模型权重：CC BY-SA 4.0，需署名。
