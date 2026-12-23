# 曲谱交换格式

手机 / 平板端与桌面端之间传递曲谱用的文件。**它就是标准的压缩 MusicXML（`.mxl`）**，MuseScore 等软件可以直接打开；
我们自己的附加信息放在 `pianomaster/` 目录里，其他软件会忽略。

实现：`score/src/main/kotlin/app/pianomaster/score/ScorePackage.kt`

## 文件结构（zip）

| 条目 | 必需 | 内容 |
|---|---|---|
| `mimetype` | 是 | 第一项，不压缩，内容为 `application/vnd.recordare.musicxml` |
| `META-INF/container.xml` | 是 | 指明主文件 `score.musicxml` |
| `score.musicxml` | 是 | MusicXML 4.0，`score-partwise`，UTF-8 |
| `pianomaster/manifest.json` | 是 | 附加信息，见下 |
| `pianomaster/pages/*.jpg` | 否 | 原始照片，来源是图片时附上 |

## manifest.json

```json
{
  "format": 1,
  "generator": "Piano Master Mac 1.0",
  "title": "车尔尼 599 第 36 条",
  "composer": "车尔尼",
  "createdAt": "2026-12-23T00:30:00Z",
  "source": { "kind": "photo", "name": "IMG_0001.jpg" },
  "pages": [ { "file": "pianomaster/pages/1.jpg", "width": 1276, "height": 957, "reviewed": true } ],
  "positions": { "n0": [0, 0.227, 0.286] }
}
```

- `format`：目前为 1。只有出现不兼容的改动时才加 1；增加字段不用改。
- `title`、`composer`：显示时优先于 MusicXML 里的同名内容。
- `source.kind`：`photo`、`musescore`、`musicxml`、`midi`、`builtin`。
- `pages[].reviewed`：识别结果是否已由人核对过。
- `positions`：音符 id → `[页序号, x, y]`。x、y 是占该页宽、高的比例，左上角为原点；位置是大致的，用于对照原图。

## 读写约定

1. **`pianomaster/` 下不认识的文件要原样保留**；读取时忽略 manifest 里不认识的字段。
2. 音符 id 写在 `<note id="…">` 上，全文件唯一，格式为字母开头、只含字母数字和 `_` `-`、不超过 41 个字符。改动曲谱时，没动过的音符保持原 id。
3. 钢琴谱写成一个 `part`、两行谱表（`<staves>2</staves>`），第 1 行右手，第 2 行左手。
4. 指法写成 `<technical><fingering>`，只用 1–5。
5. 反复、房子、D.C. / D.S. / Coda 用标准写法，并带上对应的 `<sound>` 属性，否则播放顺序会不对。
6. 解压时限制总大小；不按条目名往磁盘写文件，防止路径越界。

导出结果用 MusicXML 4.0 官方 XSD 校验过（43 份真实曲谱和全部内置曲目）。
