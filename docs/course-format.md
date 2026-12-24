# 课包格式

一个课包是一个 `.pmcourse` 文件：若干课，每课有讲解和要弹的曲谱。两端实现必须一致：
安卓 `score/.../content/CoursePack.kt`，Mac `Sources/PracticeKit/CoursePack.swift`（仓库 `piano-master-mac`）。

## 文件结构（zip）

| 条目 | 必需 | 内容 |
|---|---|---|
| `mimetype` | 写入时有 | 第一项，不压缩，内容为 `application/vnd.pianomaster.course+zip` |
| `course.json` | 是 | 课程内容，UTF-8 |
| `scores/*` | 是 | 曲谱，应用能导入的格式都可以（mxl、musicxml、mscz、mscx、mid） |

## course.json

```json
{
  "format": 1,
  "id": "6f0d8a52-3c1b-4f7e-8a90-2b7c5d1e4f36",
  "title": "车尔尼 599",
  "author": "车尔尼",
  "about": "一句话简介",
  "credits": "曲谱来源和授权",
  "generator": "Piano Master Android",
  "units": [
    { "title": "一个八度以内", "lessons": [
      { "id": "36", "title": "第 36 条", "goal": "右手跑动时保持均匀", "steps": [
        { "type": "info", "title": "讲解", "text": "第一段\n\n第二段", "score": "36", "measures": [1, 4] },
        { "type": "play", "title": "右手", "text": "提示", "score": "36", "hands": ["RIGHT"], "mode": "WAIT", "passPercent": 85 },
        { "type": "play", "title": "跟拍 70%", "text": "提示", "score": "36", "mode": "TEMPO", "speed": 0.7, "measures": [5, 8] }
      ] }
    ] }
  ],
  "scores": { "36": { "file": "scores/36.mxl", "title": "车尔尼 599 第 36 条", "composer": "车尔尼", "part": 0 } },
  "language": "zh",
  "translations": { "en": { "车尔尼 599": "Czerny Op. 599", "第 36 条": "No. 36", "右手跑动时保持均匀": "Keep the right-hand runs even" } }
}
```

- `format`：目前为 1。只有旧版本读不了时才加 1；加字段、加步骤类型不用改。
- `id`：小写 UUID，课包的身份。**改内容时不要换**：再次导入同一个 `id` 会更新原来的课包，学习进度保留。
- 课的 `id`：在课包内唯一，只含字母、数字、`.`、`_`、`-`，不超过 40 个字符。进度按它记录，也不要改。
- `units`：章节；只有一章时标题可以为空。
- `scores`：键的规则与课的 `id` 相同。`title`、`composer` 优先于曲谱文件里的；`part` 是曲谱里的第几个声部，从 0 起。

- `language`、`translations`：见下面的“多语言”，都可以没有。

## 多语言

课包里的文字用一种语言写，`language` 说明是哪种（`zh`、`en`……，只写主语言）。
`translations` 是译文：语言 → 原文 → 译文。应用显示某一句时，按当前语言拿**原文整句**去查，查不到就显示原文。

- 课包、章节、课、步骤里会显示的文字都可以翻：`title`、`about`、`author`、`credits`、`goal`、`text`、`checks`、`prompts` 的 `text`、`keys` 的 `label`，还有曲谱的 `title`、`composer`。同一句只写一次。
- 讲解的 `text` 整段作为一句，分段的空行也要一样。
- 自动生成的步骤名和提示（听一遍、右手、双手慢合……）应用自己有译文，不用写。
- 改了原文，那一句的译文就对不上了。应用保存课包时会去掉没用的译文。
- 旧版应用不认识这两个字段，会忽略，照常显示原文，所以 `format` 不用加。

## 步骤

没写的字段用括号里的默认值。不认识的步骤类型跳过，不认识的字段忽略。

| `type` | 字段 |
|---|---|
| `info` 讲解 | `title`、`text`（空行分段）、`score` 旁边显示的曲谱（不显示）、`measures` 要标出来的小节号 `[起, 止]`、`keys` 键盘提示 `[{"midi":60,"label":"C","hand":"RIGHT"}]`、`staff` 五线谱上的音 `[60,62]`、`picture` 内置插图名、`checks` 自己确认的动作 `["手腕放平"]` |
| `tryKeys` 随便按 | `title`、`text`、`count`（6） |
| `findKeys` 找琴键 | `title`、`prompts` `[{"text":"D","midi":62,"anyOctave":true}]` |
| `readNotes` 看谱找键 | `title`、`pool` 至少两个不同的音、`count`（10）、`hints`（false） |
| `play` 弹一段 | `title`、`text`、`score`、`hands`（两只手）、`mode` `LISTEN`/`WAIT`/`TEMPO`（`WAIT`）、`speed`（1，范围 0.25–2）、`passPercent`（80）、`view` `STAFF`/`FALL`/`BOTH`（`STAFF`）、`anyPitch`（false）、`measures` 曲谱上标的小节号 `[起, 止]`（整首） |

`picture`：`POSTURE`、`HAND_SHAPE`、`RIGHT_FINGERS`、`LEFT_FINGERS`、`BOTH_HANDS`、`NOTE_VALUES`、`EIGHTHS`、`DOTTED`、`GRAND_STAFF`。

## 读写约定

1. 课包来自外部，读取时逐项检查：文件不超过 40 MB，解压后不超过 160 MB，课不超过 1000 节；不按条目名往磁盘写文件。
2. 导入时把每份曲谱都解析一遍，有一份读不了就整个拒绝，并说明是哪一份。
3. 从曲库做课包时，`.mxl` 里的照片和核对位置会去掉，只留曲谱。
4. 编辑课包时，不认识的步骤和字段原样保留。

## 在应用里

- 课包存在曲库目录，同步时就是一条扩展名为 `pmcourse` 的曲谱记录，记录编号等于课包 `id`，`measures` 存课的节数。
- 课的进度编号是 `课包id:课id`，课包里曲谱的练习进度编号是 `课包id:曲谱键`。
- 内置的入门课程可以导出，但不能再导入回来。
