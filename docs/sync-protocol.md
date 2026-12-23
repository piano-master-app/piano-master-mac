# 平板与 Mac 的配对同步

两端实现必须逐条一致。安卓：`sync/`；Mac：`Sources/SyncKit/`（仓库 `piano-master-mac`）。
`docs/sync-vectors/` 是两端单元测试共用的数据，由安卓端的测试生成。

Mac 是服务端，平板是客户端。只在局域网内使用，不经过任何服务器。

## 发现

Mac 发布 Bonjour 服务 `_pianomaster._tcp`，实例名是用户在 Mac 上填的名称，TXT 记录：`v=1`、`id=<Mac 的设备编号>`。
设备编号是首次运行时随机生成的 UUID，不含任何硬件信息。

## 传输

TCP，整数一律大端。每一帧：4 字节长度 + 内容，长度上限 64 MiB。

记号：`str(x)` = 4 字节长度 + UTF-8 内容；`|` 为字节拼接；公钥是 P-256 的 65 字节未压缩格式；随机数 32 字节；JSON 里的二进制用标准 Base64。
收到公钥必须检查点在曲线上。

### 配对（明文帧，JSON）

只有 Mac 打开配对窗口时才接受，一次一台。

1. 平板 → Mac：`{"v":1,"mode":"pair","id":…,"name":…,"commit":SHA256(公钥c | 随机数c)}`
2. Mac → 平板：`{"id":…,"name":…,"pub":公钥s,"nonce":随机数s}`
3. 平板 → Mac：`{"pub":公钥c,"nonce":随机数c}`，Mac 核对 commit

双方计算：

- `T = SHA256("pm-pair-1" | str(idc) | str(ids) | 公钥c | 公钥s | 随机数c | 随机数s)`
- `K = HKDF-SHA256(ECDH, salt = T, info = "pair")`，32 字节，即长期密钥
- 核对码 = `SHA256("pm-code-1" | T)` 前 4 字节 mod 1000000，补足 6 位

两边各自显示核对码，**用户在两边都确认一致后**才继续：

4. 平板 → Mac：`{"confirm":HMAC(K, "client" | T)}`
5. Mac → 平板：`{"confirm":HMAC(K, "server" | T)}`

验证对方的 confirm 后才保存 K。任何一边取消就发 `{"error":"rejected"}` 并断开。
第 1 步先交出承诺，中间人就无法挑选公钥去凑出相同的 6 位码。

### 会话

1. 平板 → Mac：`{"v":1,"mode":"session","id":idc,"pub":临时公钥c,"nonce":随机数c}`
2. Mac → 平板：`{"pub":临时公钥s,"nonce":随机数s,"mac":HMAC(K, "server" | T)}`；没配对过则 `{"error":"unknownDevice"}`
3. 平板 → Mac：`{"mac":HMAC(K, "client" | T)}`

- `T = SHA256("pm-session-1" | str(idc) | str(ids) | 临时公钥c | 临时公钥s | 随机数c | 随机数s)`
- 平板发送用 `HKDF(ECDH | K, salt = T, info = "c2s")`，Mac 发送用 `info = "s2c"`

此后每帧内容为 AES-256-GCM 密文（末尾带 16 字节校验），nonce = 4 个零字节 + 8 字节计数，两个方向各自从 0 开始。
解密后：`4 字节 JSON 长度 | JSON | 附件`。收到 `unknownDevice` 时只提示，不自动删除本机的配对。

## 消息

请求 `{"id":n,"op":…,"body":…}`；回复 `{"id":n,"ok":true,"body":…}` 或 `{"id":n,"ok":false,"error":…}`；Mac 主动通知 `{"event":…,"body":…}`。

| op | body | 附件 | 回复 |
|---|---|---|---|
| `sync` | 本机的 SyncState | | `{"state":合并后的 SyncState,"want":[缺的文件 sha…]}` |
| `get` | `{"sha":…}` | | 附件为文件内容 |
| `put` | `{"sha":…}` | 文件内容 | `{}`，内容和 sha 不符则拒绝 |
| `recognize` | `{"job":…,"name":…,"pages":[{"sha":…,"quad":[[x,y]×4] 或 null}…]}` | | `{}`，照片要先 `put` |
| `cancel` | `{"job":…}` | | `{}` |

通知：

- `changed`：Mac 上的数据变了，平板应再同步一次
- `job`：`{"job":…,"state":"working"|"done"|"failed","page":0,"pages":1,"stage":…,"value":0.5,"error":…}`

识别完成后，结果作为曲谱进入 Mac 的曲库，**曲谱编号就是 job**，平板通过同步得到它；中途断开也不会丢。
重复发送同一个 job 不会重复识别，只回报当前状态。

## 数据与合并

`SyncState`（字段见 `State.kt`）包含曲谱记录、练习进度、共用设置。同步时交换完整状态，各自合并；合并满足交换律，重复合并结果不变。

一台 Mac 可以同时连几台平板，平板之间不直接通信，都经过 Mac 合并。一台平板带来了新曲谱（或新内容）而文件还没传到 Mac 时，Mac 回给其他平板的状态里先不含这一条，文件到了再发 `changed`；平板没在状态里看到某一条，不代表它被删了，删除一定有删除标记。

| 内容 | 规则 |
|---|---|
| 曲谱记录（课包也是一条，扩展名 `pmcourse`，见 `course-format.md`）、删除标记 | 以 `updatedAt` 较新的为准；删除也是一种修改，不会被旧记录复活 |
| 每日练习时长、每首累计时长 | 按设备分开记，同一设备取较大值，显示时相加 |
| 最好成绩 | 准确率 × min(速度, 1) 较高者 |
| 分步学习的台阶 | 各台阶取较高成绩；任何一边全部学完就算学完 |
| 各小节最近成绩、上次速度 | 以最近弹过的一边为准，另一边独有的小节保留 |
| 课程 | “学会 / 跳过 / 复习轮次”与“停在第几步”分开记时间，各取较新的 |
| 今天的计划 | 取较新的日期；同一天取较晚生成的，已完成的项合并 |
| 共用设置 | 整组以较新的为准。延迟补偿、音量、所用的琴等只属于某台设备，不同步 |

`updatedAt` 等时间用毫秒；修改时取 `max(现在, 旧值 + 1)`，避免两台设备时钟不准时丢掉修改。
