# WordTick · 四级高频词桌面卡片

屏幕右上角一张卡片，显示一个四级高频词（单词 / 音标 / 中文释义 / 语料库词频排名），**每 60 秒换一个**。可拖动；右上角「放大镜」搜索任意英文单词、「◀ / ▶」切换上一个 / 下一个四级词、「暂停」冻结换词、「退出 ✕」退出，一眼可见。

![当前卡片](docs/15-card-controls.png)

> `docs/01`–`docs/14` 是加入搜索 / 前后切换之前的历史验收截图；当前 UI 以 `docs/15`–`docs/29` 为准。

---

## 安装（Windows + WSL，一条命令）

```bash
git clone https://github.com/yue-a11y/WordTick.git
cd WordTick && ./start.sh          # 编译启动器 → 装进 %USERPROFILE%\WordTick → 建桌面快捷方式 → 启动
```

没有 WSL 也可以在 PowerShell 里直接跑：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Start
```

装完以后日常只用双击桌面上的 `WordTick`，不用再开终端。

---

## 一句话启动

**双击桌面上的 `WordTick` 图标**（`C:\Users\<you>\Desktop\WordTick.lnk`），卡片直接出现在右上角——不用开终端、不用开 IDE、不用再点别的东西。

要重新安装或更新版本时，才需要在 WSL 里跑：

```bash
cd /path/to/WordTick && ./start.sh
```

启动后不需要任何手动操作，卡片自己出现在**主屏工作区右上角**（本机 2560×1600 @150%，卡片距右边/上边各 20 px）。

运行时：Windows 11（10.0.26300）+ PowerShell 5.1 + .NET Framework 自带 `csc`，**不装任何第三方依赖**。`WordTick.exe` 只是一个隐藏控制台的启动壳（`app/Launcher.cs`，安装时用系统自带 csc 编译）。

## 桌面入口与固定目录

程序的可执行文件和它依赖的文件都放在**固定目录**，桌面图标只指向这里：

| 项 | 绝对路径 |
| --- | --- |
| 固定目录 | `C:\Users\<you>\WordTick` |
| 可执行文件（图标目标） | `C:\Users\<you>\WordTick\WordTick.exe` |
| 依赖文件 | `C:\Users\<you>\WordTick\WordTick.ps1`、`C:\Users\<you>\WordTick\WordTick.ico` |
| 桌面快捷方式 | `C:\Users\<you>\Desktop\WordTick.lnk` |
| 构建输出目录（可随时删） | `C:\Users\<you>\AppData\Local\Temp\WordTick-build` |

- `install.ps1` 用 `WScript.Shell` 创建快捷方式后会**回读校验**：`TargetPath` 必须等于固定目录里的 `WordTick.exe`，`WorkingDirectory` 为固定目录，图标取自 exe 内嵌的 `WordTick.ico`；不一致直接报错，不会留一个指向构建目录/临时目录的入口。
- 构建输出目录只用来跑一次 `csc`；装完后程序运行时**只读固定目录**，把 `WordTick-build` 整个删掉也不影响双击启动（已实测）。
- 双击后实际在跑的是 `C:\Users\<you>\WordTick\WordTick.exe` → `powershell.exe -File C:\Users\<you>\WordTick\WordTick.ps1`，与快捷方式目标同一目录。

![桌面图标](docs/09-desktop-shortcut.png)

---

## 词表来源：联网获取

| 顺序 | URL | 说明 |
| --- | --- | --- |
| 主 | `https://cdn.jsdelivr.net/gh/ericffu/cihua-story-cards@main/assets/vocabulary/cet4.json` | jsDelivr CDN |
| 镜像 | `https://gcore.jsdelivr.net/gh/ericffu/cihua-story-cards@main/assets/vocabulary/cet4.json` | jsDelivr 另一个 CDN 节点 |
| 直连 | `https://raw.githubusercontent.com/ericffu/cihua-story-cards/main/assets/vocabulary/cet4.json` | GitHub 仓库原始文件 |

- 三个 URL 是**同一个文件**：429,507 字节，SHA-256 `215efe7fbb0c65410498c9b41d8aab747fa1a843c52768b5dbb81d2f1804735e`（已逐一比对一致）。
- 启动时**三路并行请求、gzip 压缩传输，谁先成功用谁**，其余两路取消；本次实测通常 2–6 秒就绪，日志里会记下实际用的是哪一路。
- 只请求一个 JSON，不抓网页、不需要 API key、不写任何账号信息。

## 凭什么算「四级高频」

这个 JSON 不是谁拍脑袋列的高频词表，它由 [ECDICT](https://github.com/skywind3000/ECDICT)（MIT）生成，生成脚本 `scripts/build_vocabulary_sources.py` 也是公开的，规则是：

1. **词条集合**：ECDICT 中 `tag` 含 `cet4` 的词条（ECDICT 按大学英语四级考试大纲标注），要求是单个英文词、有中文释义、去重 —— 共 **3,846** 条。
2. **频率**：每条带 `frequency_rank`，取自 ECDICT 的 `frq` 字段（ECDICT 文档原文「当代语料库词频顺序」，即 COCA 当代英语语料库排名；数字越小越常用），缺失时回退 `bnc`（英国国家语料库词频顺序）。
3. **排序**：按 `frequency_rank` 从小到大（数字越小越常用，所以越常用的词越靠前）。

所以「四级高频」= **四级大纲词（cet4 标签）∩ 真实语料库里的高频词（frq 排名靠前）**，两个字都有依据：`cet4` 管「四级」，`frq` 管「高频」。卡片底部会把排名亮出来（如 `COCA #2001`），任何一条都能自己核对。

**额外的一步取舍**：轮换跳过词频前 2,000 名的超基础词（`state`、`part`、`might`… 这些四级考生已经会了），从第 2,000 名之后开始，剩 **2,832** 条，冷启动第一个词是 `decline`（COCA #2000）。这个阈值是脚本参数 `-MinFrequencyRank`，设成 0 就是完整 3,846 条。

> 为什么不直接拉 ECDICT 原始 `ecdict.csv`？66 MB，每次启动下载不现实。上面这个 JSON 是同一来源、同一口径的 cet4 子集，脚本和字段都公开，文件哈希也记录在案，可复核。

---

## 在线查词来源（搜索表外词时用）

- 唯一 URL 模板（`<word>` 用 `Uri.EscapeDataString` 编码，查询前转小写）：
  `https://dict.youdao.com/jsonapi_s?dicts=%7B%22count%22%3A1%2C%22dicts%22%3A%5B%5B%22ec%22%5D%5D%7D&q=<word>`
- 域名：`dict.youdao.com`（有道词典）。**不需要 API key、不需要登录、不写账号信息**；只取 `ec` 词典（中文释义 + 音标），响应通常 < 1 KB。
- 这不是有道官方文档化的开放 API，是词典网页使用的只读 JSON 接口；如果哪天接口改结构或限流，表现是搜索失败 + 顶部 Banner 说明，本地词表和 60 秒轮换不受影响。
- **超时阈值 12 秒**（`System.Diagnostics.Stopwatch` 单调计时，不是墙钟差值）。超时 / 连接失败 / 空响应 / 未收录都走同一条失败路径：正文保留、搜索框不收起、Banner 出原因、放大镜可重试。
- 本机实测延迟（2026-11-19，WebClient + 系统代理；应用日志里的 `elapsed_ms` 是 Stopwatch）：
  - 成功：`quokka` 304 ms、`serendipity` 365 ms、`axolotl` 433 ms、`zyzzyva` 1499 ms、`quokka` 1864 ms、`zyzzyva` 1921 ms；多数 0.3–2 s。
  - 抖动：有一次 `zyzzyva` 8.9 s 才返回（仍是成功响应），所以超时阈值放在 12 s。
- 真实响应样例（`zyzzyva`，2026-11-19 实测，截取 `ec`）：

```json
{"ec":{"source":{"name":"有道词典"},"word":[{"trs":[{"tr":[{"l":{"i":["n. 象鼻虫"]}}]}],"phone":"'zizəvə","return-phrase":{"l":{"i":"zyzzyva"}}}]}}
```

  卡片上照实显示：单词 `zyzzyva`、音标 `/'zizəvə/`、释义 `n. 象鼻虫`。该词没有 COCA 排名，排名区沿用 `COCA 未收录`，不借用别的词的排名。
- **请求节流**：同一进程内成功 / 失败的查词结果都进内存缓存；正常路径下同一个词最多发一次请求（输入阶段 0 请求，只有 Enter 才查）。只有用户明确点放大镜或再按 Enter，才允许对失败词重试一次；不自动循环重试。
- **网络白名单**：只请求上面 3 个词表 CDN 域名 + `dict.youdao.com`。当前 `verify/search-accept.log` 和默认运行时 `wordtick.log` 里 `grep -oE 'https?://[^/ ]+' wordtick.log | sort -u` 的结果只有这四个域名；没有图片、统计、遥测等额外请求。历史 `verify/pause-accept.log` 里的 `http://127.0.0.1:9/...` 是旧版离线验收故意用的不可达源，不是当前版本的正常请求。

---

## 断网 / 来源失效时，卡片长什么样

**不允许静默空着，也不允许崩**——三种状态都在卡片上明说：

| 情形 | 卡片状态 | 行为 |
| --- | --- | --- |
| 正常 | 绿点「在线」 | 60 秒换词 |
| 有本地缓存，但来源不可达 | 橙点「离线 · 缓存」+ 橙色横幅：失败原因 + 用的是哪次缓存 | **照常 60 秒换词**（用缓存），每 30 秒重试联网 |
| 没有缓存，来源不可达 | 红点「离线 · 无词表」+ 红色横幅：失败原因 | 大字「离线」+ 说明，暂不换词，每 30 秒重试 |

![有缓存时离线](docs/03-offline-with-cache.png)

![无缓存时离线](docs/04-offline-no-cache.png)

- 失败原因会翻译成人话：`连接超时（20 秒无响应）` / `连接被拒绝` / `DNS 解析失败（无网络）` / `来源返回 404，文件已不存在` / `来源数据可用词条过少`。
- 恢复联网后，下一次 30 秒重试成功就会自动变回「在线」，横幅消失，词条继续往下走（实测 22:23:48 从「离线 · 缓存」自动恢复为「在线」）。
- 缓存文件：`%LOCALAPPDATA%\WordTick\wordlist.json`（最近一次成功获取的原始 JSON，不经过二次加工）。
- 程序对任何未处理异常都做了兜底（写日志 + 继续运行），启动阶段的致命错误会写日志并弹窗，不会静默消失。

---

## 换词进度：持久化

- `%LOCALAPPDATA%\WordTick\state.json` 存 `next_index`，**每次换词后立即原子写入**（临时文件 + `MoveFileEx` 原子改名；读者不会读到空 / 半写内容）。
- 关闭时再写一次；重开时从 `next_index` 开始，**不是回到第一个词**。
- 词表条数变化时按取模处理，不会越界。
- 现在内存里始终加载**完整 3,846 条**四级词表（搜索 / 上一个 / 下一个要覆盖全部词条）；自动轮换仍跳过词频前 2,000 名的超基础词，所以轮换序列仍是原来的 2,832 条、顺序不变。
- `next_index` 永远是**完整 3,846 条表**的下标，字段名和含义不变：
  - 自动换词：`next_index = 当前下标 + 1`（旧语义：重开显示下一个词）；
  - 手动「上一个 / 下一个」或搜索命中本地词：`next_index = 当前下标`（重开显示同一个词）；
  - 在线词：`next_index` 仍指向它背后的四级游标，在线词本身**不写进** `next_index`；重开回到这个四级词，60 秒后从它的下一个轮换词继续。
- **旧版索引只迁移一次**：旧 `state.json` 的 `next_index` 是 2,832 条轮换表的下标，新版按“轮换合格序列”映射到完整表。实测旧 `next_index=1364/2832`、`last_word=dam` 迁移为 `2378/3846 = preliminary`，正好是旧版 `dam` 的下一个词；日志会打印 `state migrate: ...`。

实测（同一隔离数据目录）：

```text
2026-11-19 22:10:37 INFO  next -> #1149 print index=1150 due=60s due_at=22:11:37
2026-11-19 22:10:40 INFO  exit at #1149 print
2026-11-19 22:10:44 INFO  start pid=29792 ... next_index=1149
2026-11-19 22:10:44 INFO  words ready from cache: 3846 条，resume-same 起点 #1150 = print
```

自动换词退出仍保留旧语义（退出时 `next_index` 指向下一个词，重开显示下一个）：

```text
2026-11-19 22:11:44 INFO  switch -> #1150 preserve
2026-11-19 22:11:45 INFO  exit at #1150 preserve
2026-11-19 22:11:49 INFO  start pid=30800 ... next_index=1151
2026-11-19 22:11:49 INFO  words ready from cache: 3846 条，continue-next 起点 #1152 = formal
```

## 定时：60 秒，且不看前台

- `DispatcherTimer` 每 250 ms 轮询，拿**墙钟时间**和 `due` 比较，不是累计 tick 数。
- 窗口不在前台、没被点击、被别的窗口挡住，WPF 消息循环照常跑，换词照常（实测三次切换间隔正好 60 秒，全程只截屏不点窗口）。
- 系统睡眠导致定时器停摆时，恢复后只前进一个词，不会一口气跳过一串。
- 每个词固定停留 60 秒；`-IntervalSeconds` 可改（测试用），默认 60。

## 暂停 / 继续

- **暂停**：点卡片右上角「暂停」，只冻结「60 秒换词」这一层，当前词和倒计时都停住；按钮变成「▶ 继续」。
- 词表还没就绪（无缓存且离线）时「暂停」为禁用状态；有词后自动可用。
- **一眼可辨**：暂停时卡片边框变琥珀色，底部出现「已暂停」标签，进度条变琥珀色并冻住，右侧倒计时显示「已暂停 · 剩 Ns」（N = 暂停时该词剩余的秒数）。
- **只冻结换词**：联网重试、状态点 / 横幅更新、缓存写入、`state.json` / `runtime.json` 写入照常进行。断网时暂停，仍会看到「离线 · 缓存」横幅和每 30 秒的 `retry cycle`。
- **恢复按剩余时间走**：暂停时剩 20 秒，恢复后再等 20 秒才换词，不是重新起一个完整间隔。日志里的 `resume ... remaining=Ns` 就是恢复后到下一次 `switch` 的间隔。
- **不跨重启**：暂停状态只在内存；`state.json` / `runtime.json` / 缓存照常更新，但里面没有暂停字段。日志只记录 `pause` / `resume` 事件行（验收用），重启时不会读取。关闭进程再开照常换词。
- **不抢焦点、不占任务栏**：暂停按钮 `Focusable=False`、`IsTabStop=False`，点它不会激活窗口、不会抢前台键盘焦点，不新增窗口；`Topmost` / `ShowActivated=False` / `ShowInTaskbar=False` 均未改。实测另一个窗口在前台时点「暂停」，前台窗口不被抢走。点输入框 / 正文会显式激活（见搜索一节），与暂停按钮无关。
- **不破坏既有交互**：暂停中仍可拖动卡片、点「退出 ✕」、右键菜单退出、按 `Esc` 退出；退出后进程消失。

> 下面截图用 `-IntervalSeconds 20` 缩短间隔（默认仍为 60），只为让暂停 / 恢复在几十秒内可复现。

| 运行 | 暂停（截图时已停 43 秒，>2 个间隔；本次共停 87 秒） |
| --- | --- |
| ![运行](docs/11-pause-before.png) | ![暂停](docs/12-pause-paused.png) |

恢复后同一个词从剩余 16.7 秒继续：

![恢复后继续](docs/13-pause-resumed.png)

按剩余时间换到下一个词（`resume` 后 17 秒）：

![恢复后按剩余时间换词](docs/14-pause-after-switch.png)

```text
2026-11-18 16:52:48 INFO  pause at #26 height remaining=16.7s
2026-11-18 16:54:15 INFO  resume at #26 height remaining=16.7s
2026-11-18 16:54:32 INFO  switch -> #27 physician
```

当前安装版（默认 60 秒）的 `%LOCALAPPDATA%\WordTick\wordtick.log` 里也有同一条链路；这次只停了 3 秒，恢复后仍然按剩余 54.7 秒等满才换词：

```text
2026-11-18 17:04:29 INFO  switch -> #1075 disk
2026-11-18 17:04:34 INFO  pause at #1075 disk remaining=54.7s
2026-11-18 17:04:37 INFO  resume at #1075 disk remaining=54.7s
2026-11-18 17:05:32 INFO  switch -> #1076 suspicion
```

完整验收日志摘录（在线暂停 / 离线暂停 / 暂停中退出（✕/Esc/右键）重开 / 安装版默认目录）见 [`verify/pause-accept.log`](verify/pause-accept.log)。

## 搜索 / 上一个 / 下一个

### 放大镜搜索

- 平时只露出放大镜；点一下在卡片内展开「输入框 + 结果区」，不新增窗口 / 进程、不加图片资源。
- **输入阶段只过滤内存里的 3,846 条四级表**（英文单词或中文释义子串，只作为候选），日志 0 条网络请求。
- **按 Enter 才查询**，顺序固定：
  1. 本地精确单词（不区分大小写）→ 直接接受，0 请求；
  2. 否则本地**词首前缀**（`stair` → `stair` / `stairc` → `staircase`）→ 接受最短候选，仍 0 请求；
  3. 否则本地释义子串（中文）→ 接受第一条，仍 0 请求；
  4. 词内子串只作为输入候选，不自动接受（`case` 不会命中 `staircase`）；英文单词走在线查词；否则提示只支持英文单词。
- 在线查词成功后**一次 Enter 直接把该词落到正文**（音标 / 释义来自在线词条），60 秒从接受时刻重算；失败时正文保留原词，搜索框不收起，显示「查询失败：原因」。
- **在线词不进轮换**：展示满 60 秒后回到接受时四级游标的下一个四级词；`next_index` 不会被写成在线词。排名区固定 `COCA 未收录 · 在线词`。
- **上一个 / 下一个**始终在完整 3,846 条四级表里按索引 ∓1 循环；手动点后 60 秒从点击时刻重算。当前展示在线词时，它们按背后的四级游标切换。
- **收起**：Esc 或再点放大镜。收起不调用 `Show-Word`，正文保持收起前的当前词（不是第一条结果）。实测展开 / 收起：物理矩形 `1987,3,2557,369 → 507 → 369`，`runtime.json` `left=1325 top=2`、高度 `244 → 336 → 244`，±0 px；正文 `exposure` 不变。
- **Esc 优先级**：输入框有焦点 → 只收起搜索；搜索展开、焦点在卡片 → 收起；搜索未展开且窗口有焦点 → 退出。退出仍可用 ✕ / 右键菜单。
- **失败 / 超时**：正文保留原词、搜索框不收起、顶部 Banner 出原因（见 `docs/23`）；放大镜或再按 Enter 可重试，不弹窗、不自动循环重试。
- **不抢前台 / 不抢键盘焦点**：三个新按钮 `Focusable=False`、`IsTabStop=False`，共用 `PauseButton` 样式；点击时 `WM_MOUSEACTIVATE` 返回 `MA_NOACTIVATE`，前台窗口不变。点输入框才激活卡片（否则打不了字）；点正文 / 空白会显式激活，保证 Esc 退出仍可用。
- **词表未就绪**（无缓存且离线）时，三个新控件与「暂停」一起禁用；词表就绪后一起启用。
- **图标全部 XAML 矢量**：放大镜 = 圆环 + 45° 斜向手柄；◀ / ▶ = 边长 10、底边高 8.660 的等边三角形，外接框同为 8.66×10，互为左右镜像。

| 慢敲 `case`（不回车，0 请求） | 回车后在线词直接落正文 | 本地精确 / 前缀 |
| --- | --- | --- |
| ![输入 case](docs/fix/case-typed.png) | ![case 在线](docs/fix/Case-enter.png) | ![stairc](docs/fix/stairc.png) |

> 2026-11-23 修复：`case` 不再被 `staircase` 的词内子串劫持；本地精确 > 词首前缀 > 释义子串，词内子串只作为候选。在线查词成功后一次 Enter 直接落正文。验收见 [`verify/search-fix.log`](verify/search-fix.log)。

| 展开搜索（正文仍是 `quote`，第一条结果却是 `drug`） | 收起后正文仍是 `quote`，矩形复原 |
| --- | --- |
| ![展开](docs/18-search-expanded.png) | ![收起](docs/19-search-collapsed.png) |

## 交互

- **搜索**：右上角放大镜 → 卡片内展开输入框 + 结果区；输入只过滤本地表（0 请求），Enter 查询 / 接受，Esc 或再点放大镜收起。
- **上一个 / 下一个**：右下角 ◀ / ▶，按完整 3,846 条四级表索引 ∓1 循环，倒计时从点击时刻重算。
- **拖动**：在卡片空白处（输入框 / 结果区 / 按钮以外）按住左键拖（光标是四向箭头）。
- **暂停 / 继续**：右上角「暂停」；再按「▶ 继续」按剩余时间接着走。
- **二次启动唤回**：卡片已在运行（同一 `-DataDir`）时再双击快捷方式，不静默退出；新进程会写 `restore.request`，已运行实例在下一个 tick 把最小化 / 被挡住的卡片恢复并置顶，日志 `restore requested by second launch`。验收见 [`verify/restore-fix.log`](verify/restore-fix.log)。
- **退出**：右上角「退出 ✕」；或右键卡片 →「退出 WordTick」；或搜索未展开且窗口有焦点时按 `Esc`。
- **置顶**：`Topmost`，始终在最前面；不占任务栏；三个新按钮点击不激活窗口（`ShowActivated=False` + `MA_NOACTIVATE`），点输入框 / 正文才激活。

---

## 文件

```
app/WordTick.ps1     主程序（WPF 卡片 / 搜索 / 在线查词 / 持久化 / 定时）
app/Launcher.cs      启动器源码，编译成 WordTick.exe（无控制台窗口）
app/WordTick.ico     程序图标（编译进 exe，桌面快捷方式也用它）
install.ps1          安装：构建 → 装进固定目录 → 建桌面快捷方式（回读校验）
start.sh             WSL 一键（安装 + 启动）
verify/win.ps1       验收辅助：DPI-aware 截图 / 找窗口 / 拖动 / 点击 / UIA / 键盘输入 / 前台 / 任务栏
verify/start.ps1     验收辅助：隔离实例启动（唯一 DataDir + -AllowMultiple；打印 pid / Path / CommandLine）
verify/proc.ps1      验收辅助：按 CommandLine + 唯一 Tag 确认身份后按 pid 停止
verify/pause-accept.log   暂停验收的日志摘录（在线 / 离线 / 暂停中退出（✕/Esc/右键）重开）
verify/search-accept.log  搜索 / 在线查词 / 前后切换 / 退出重开 / 迁移的日志摘录
verify/search-fix.log     查询修复验收（case 不被 staircase 劫持；一次 Enter 落正文）
verify/restore-fix.log    「双击打不开」诊断与二次启动唤回验收
docs/*.png           本机实测截图
```

运行时数据（`%LOCALAPPDATA%\WordTick\`）：

```
wordlist.json        最近一次成功获取的词表（离线兜底）
wordlist.meta.json   来源 URL、获取时间、字节数
state.json           完整 3846 条四级表的下标 next_index / words_count / last_word（next_index 不含在线词；last_word 可能是最近展示的词）
runtime.json         当前状态快照（pid / 词 / 序号 / 窗口位置；字段不变）
wordtick.log         时间戳日志：fetch、lookup request/ok/fail、search open/close、accept、换词、pause/resume、退出、异常
```

暂停状态只在内存；在线词也不写进 `next_index`（但可能出现在 `last_word` 里）。上述文件照常更新，但都不含暂停字段；重开时按 `next_index` 回到四级词（手动选中的词是同一个词，自动换词的下一个是下一个词）。

可调参数（都有默认值）：

```powershell
WordTick.exe -IntervalSeconds 60 -MinFrequencyRank 2000
WordTick.exe -SourceUrl "https://..." -MirrorUrl "https://..." -FallbackUrl "https://..."
WordTick.exe -DataDir "C:\some\dir"      # 换数据目录（也便于隔离测试）
```

---

## 验收记录（本机实测：功能 2026-11-17，暂停 2026-11-18，搜索 / 在线查词 / 前后切换 2026-11-19，桌面入口 2026-11-18）

环境：Windows 11 10.0.26300，PowerShell 5.1，屏幕 2560×1600 @150%；全程从 WSL 用 `verify/win.ps1`（DPI 感知的物理像素截图 + 合成鼠标 / 键盘 + UIA）操作，日志与截图可复核。

> `docs/01`–`docs/14` 是加入搜索 / 前后切换之前的历史验收截图；当前 UI 以 `docs/15`–`docs/29` 为准。老表格里的 `2832 条` 是旧版筛选后轮换表；当前内存表是完整 3846 条，自动轮换序列仍是同样的 2832 条、顺序不变。

| 验收项 | 结果 | 证据 |
| --- | --- | --- |
| 冷启动自动出现右上角 | ✅ 无需任何操作；约 2 秒词表就绪（完整 3846 条，自动轮换起点仍是 decline #1015） | `docs/15-card-controls.png`；窗口 DIP `left=1325, top=2`；日志 `words ready from network: 3846 条 ... 起点 #1015 = decline` |
| 拖动 | ✅ 窗口矩形 `1987,3 → 1487,553`（物理像素） | `docs/02-dragged.png`；`runtime.json` 同步为 `left=991 top=369` |
| 连续 >2 分钟不碰窗口 | ✅ `invest`(22:31:40) → `cable`(22:32:40) → `towards`(22:33:40) | 日志三条 `switch`，间隔 60.0 秒；截图 `docs/05-timer-t0.png` → `06-timer-t65.png` → `07-timer-t130.png` |
| 暂停期间不换词 | ✅ 20 秒间隔下暂停 87 秒（>4 个间隔），暂停截图时已停 43 秒；`pause ... remaining=16.7s` → `resume ... remaining=16.7s` 之间 0 条 `switch` | `docs/11-pause-before.png`、`docs/12-pause-paused.png`；`wordtick.log` |
| 恢复按剩余时间只换一次 | ✅ `resume` 16:54:15 `remaining=16.7s` → `switch -> #27 physician` 16:54:32（17 秒后），不是重新等一个间隔 | `docs/13-pause-resumed.png`、`docs/14-pause-after-switch.png`；`wordtick.log` |
| 暂停中状态更新照常 | ✅ 离线+缓存时暂停 35 秒：日志仍有 `retry cycle`、`fetch #2 start`、`fetch failed`；状态点保持「离线 · 缓存」；期间 0 条 `switch` | `wordtick.log`（16:36:59–16:37:02） |
| 暂停中退出 → 重开 | ✅ `✕` / `Esc` / 右键菜单三种退出都实测：`✕` 17:13:26 pause → 17:13:28 exit；`Esc` 16:57:47 pause → 16:57:50 exit；右键 17:18:03 pause → 17:18:06 exit。重开日志 `start ... next_index=1084` → `switch -> #1085 resume`；`%LOCALAPPDATA%\WordTick\state.json` / `runtime.json` 无暂停字段 | `wordtick.log`；`state.json`；`verify/pause-accept.log` |
| 暂停中拖动 / 置顶 / 不抢焦点 / 不占任务栏 | ✅ 拖动后窗口矩形变化、词不变；`WS_EX_TOPMOST`；UIA `暂停` 按钮 `IsKeyboardFocusable=False`；前台窗口点暂停不被抢走；任务栏无 WordTick | `runtime.json`；`verify/win.ps1` 验收 |
| 退出 | ✅ 点「退出 ✕」后日志 `exit at #4 expose`，进程消失 | 进程列表为空；`state.json` 写入 `next_index=5` |
| 关掉再开接着走 | ✅ 重开显示 `#5 rural`，不是第一个词 | `docs/08-restart.png`（`rural`，6/2832）；`runtime.json` `index=5` |
| 断网（有缓存） | ✅ 橙点「离线 · 缓存」+ 横幅说明；**词照常换**：`narrow`(22:36) → `#8 solid`(22:37:48) | `docs/03-offline-with-cache.png`；日志每 30 秒 `retry cycle` |
| 断网（无缓存） | ✅ 红点「离线 · 无词表」+ 横幅；不换词、不崩 | `docs/04-offline-no-cache.png`；3 轮重试后进程仍存活 |
| 恢复联网自动回在线 | ✅ 22:23:48 一次重试成功后从「离线 · 缓存」变「在线」 | 日志 `fetch ok`，横幅消失 |
| 桌面入口：双击即出卡片 | ✅ 删掉构建目录后双击 `WordTick.lnk`，卡片自行出现在右上角 | `docs/10-from-shortcut.png` |
| 图标指向本次实际在运行的那份 | ✅ 回读 `TargetPath = C:\Users\<you>\WordTick\WordTick.exe`；进程命令行 `-File C:\Users\<you>\WordTick\WordTick.ps1` | install 回读校验 + 运行日志 |
| 删构建目录后仍能双击启动 | ✅ `C:\Users\<you>\AppData\Local\Temp\WordTick-build` 不存在时正常出卡片 | 同上 |
| 入口不影响拖动 / 退出 / 进度 | ✅ 窗口 `1987,3 → 1487,403`；退出后进程消失，日志 `exit at #1044`；重开 `#1045` | `wordtick.log`、`runtime.json` |
| 三个新控件在词表未就绪时与暂停同步禁用 | ✅ 无缓存 + 死代理启动：UIA `BtnSearch/BtnPause/BtnPrev/BtnNext` 全部 `IsEnabled=False`；30 秒 retry 成功后四个一起变 `True` | `docs/27-disabled-loading.png`；`verify/search-accept.log` 第 7 段 |
| 放大镜展开 / 收起不改正文、不改 Left/Top、矩形复原 | ✅ 展开前/后物理 `1987,3,2557,369 → 507 → 369`，`runtime.json` `left=1325 top=2`，高度 `244→336→244`；正文 `exposure` 不变；截图 `quote` 同样展开/收起，第一条结果是 `drug` 但正文仍是 `quote` | `docs/18-search-expanded.png`、`docs/19-search-collapsed.png`；`verify/search-accept.log` 第 2 段 |
| 慢敲 `abandon` 逐字符期间 0 请求 | ✅ 7 个字符 × 400 ms；UIA `SearchBox value=abandon focused=true`，正文仍是 `decline`；日志 0 条 `lookup request` | `docs/16-search-typing.png`；`verify/search-accept.log` 第 1 段 |
| 搜表内词 `abandon` → 0 请求、正文命中 | ✅ `search submit q=abandon mode=local index=1136`；0 条 `lookup request`；正文 `abandon`，Meta `COCA #2182 · 1137/3846`；面板收起 | `docs/17-local-hit.png`；`verify/search-accept.log` 第 1 段 |
| 搜表外词 `zyzzyva` → 恰好 1 条请求、真实释义、COCA 未收录 | ✅ `lookup request #1 word=zyzzyva`；`lookup ok ... elapsed_ms=1921 phonetic='zizəvə translation=n. 象鼻虫`；正文 `zyzzyva`、音标 `/'zizəvə/`、释义 `n. 象鼻虫`，Meta `COCA 未收录 · 在线词`；点结果接受（旧版两步接受） | `docs/20-online-result.png`、`docs/21-online-accepted.png`；`verify/search-accept.log` 第 3 段 |
| 修复后：`case` 一次 Enter 落正文，不被 `staircase` 劫持；本地精确 / 前缀 0 请求 | ✅ `case`：`search submit q=case mode=online` → `lookup ok word=case` → 正文 `case`；`state` / `staircase` / `stair` → `mode=local`；`stairc` → `mode=local-prefix index=3162 = staircase`；输入 3 个字符期间 0 条 `lookup request` | `docs/fix/Case-enter.png`、`docs/fix/case-typed.png`、`docs/fix/state.png`、`docs/fix/staircase.png`、`docs/fix/stair.png`、`docs/fix/stairc.png`；`verify/search-fix.log` |
| 在线词 60 秒后回原游标的下一个四级词 | ✅ 接受 `zyzzyva` cursor=#1138 next=#1139，21:57:53 → `switch from-online -> #1138 tension` 21:58:53；日志时间差 **60.0 s**；正文 `tension`，Meta `#1139/3846` | `docs/22-online-after-60s.png`；`verify/search-accept.log` 第 3 段 |
| 断网查询：Banner 出原因、正文不变、放大镜可重试 | ✅ 系统代理临时指向 `127.0.0.1:9`：`lookup fail #2 ... reason=查词接口返回内容为空`，Banner 红字，搜索框不收起，正文仍 `saving`；恢复后点放大镜 `search retry` → `lookup ok #3 elapsed_ms=304`；再接受 `quokka` | `docs/23-offline-fail.png`、`docs/24-offline-retry.png`；`verify/search-accept.log` 第 4 段 |
| 连点下一个 10 次 + 上一个 10 次回到起始词 | ✅ UIA：起始 `bend` `COCA #2194 · 1145/3846` → 10 次 next 后 `atmosphere` `1155/3846` → 10 次 prev 后 `bend` `1145/3846`；日志 20 条 `next`/`prev` | `docs/25-prevnext-cycle.png`；`verify/search-accept.log` 第 5 段 |
| 手动点上一个 / 下一个后 60 秒重算 | ✅ 最后一次 `prev -> #1144 bend` 22:05:56 `due_at=22:06:56` → `switch -> #1145 desert` 22:06:56，日志时间差 **60.0 s** | `verify/search-accept.log` 第 5 段 |
| 三个新按钮不抢键盘焦点 / 前台不变 / 不占任务栏 | ✅ UIA `搜索/上一个/下一个`：`IsKeyboardFocusable=False`、`HasKeyboardFocus=False`；Windows Terminal 在前台点放大镜，前后 `foreground` 都是 `WindowsTerminal pid 9792`；Program Manager 在前台点下一个 / 上一个，前后都是 `explorer/Program Manager pid 11640`；`wordtick_in_taskbar=False` | `verify/search-accept.log` 第 8 段 |
| 图标几何：放大镜 / 两个等边三角形 | ✅ 放大镜 = 圆环 + 45° 手柄；◀ 与 ▶ 边长均为 10、底边高 8.660、外接框同为 8.66×10，互为左右镜像；全部 XAML 矢量，无图片资源 / 第三方依赖 / 新窗口 | `docs/15-card-controls.png`、`docs/28-icons-closeup.png`；代码 `IconSearch` / `IconPrev` / `IconNext` |
| 拖动仍可用且写 runtime.json | ✅ 从 `2200,140` 拖到 `1900,700`：窗口物理 `1987,3,2557,369 → 1687,563,2257,929`；`runtime.json` `window.left=1125 top=375` | `docs/26-dragged.png`；`verify/search-accept.log` 第 9 段 |
| 三种退出（✕ / Esc / 右键）后重开从同一个四级词续上 | ✅ `✕` exit `#1149 print` → `resume-same #1150 = print`；`Esc` exit `#1158 lock` → `resume-same #1159 = lock`；右键 exit `#1159 opposite` → `resume-same #1160 = opposite` | `verify/search-accept.log` 第 6 段；`state.json` 字段不变 |
| state / runtime 字段不变 + 旧版 2832 索引迁移 | ✅ 无新增字段；旧 `next_index=1364/2832, last_word=dam` 迁移为 `2378/3846 = preliminary`，正好是旧版 `dam` 的下一个；日志 `state migrate` | `docs/29-installed-migrated.png`；`verify/search-accept.log` 第 10 段 |
| 网络白名单只有 3 个 CDN + 查词域名 | ✅ 日志域名去重：`cdn.jsdelivr.net` / `gcore.jsdelivr.net` / `raw.githubusercontent.com` / `dict.youdao.com`；默认运行时日志只有 3 个 CDN | `verify/search-accept.log` 第 8 段、第 11(f) 段 |
| 进程清理按身份确认后按 pid 结束 | ✅ `verify/proc.ps1` 先打印每个候选的 pid / Path / CommandLine，确认 CommandLine 含本次唯一 Tag 后 `CONFIRMED` → `Stop-Process -Id`；未使用 runtime.json / win.ps1 / 前台窗口的 pid，未按进程名模糊匹配 | `verify/search-accept.log` 第 11 段 |

## 已知限制

- 词表源是一个个人 GitHub 仓库（内容由 ECDICT 的 MIT 数据生成，生成脚本公开）。如果这个文件哪天被删，卡片会进入「离线」状态而不会崩；换源只要改 URL 参数即可。
- 本机网络对 GitHub/CDN 抖动明显（实测有的请求 2 秒，有的 20 秒超时），冷启动偶尔会先看到「离线 · 缓存」横幅，30 秒内自动恢复——这是网络问题，卡片本身状态是准确的。三路并行 + gzip 就是为了把这个窗口压到最小。
- 在线查词用的是有道词典网页的只读 JSON 接口（`dict.youdao.com/jsonapi_s`），不是有道官方文档化的开放 API，也不保证长期稳定；接口改结构 / 限流时表现为搜索失败 + Banner，本地词表和 60 秒轮换不受影响。
- 在线词只在内存里展示，不写进 `next_index`（`last_word` 可能记录最近展示的在线词），也不跨重启；进程内成功 / 失败结果会缓存，重启后缓存清空。
- 在线词拿不到 COCA 排名，统一显示 `COCA 未收录 · 在线词`，不从别的词借用排名。
- 在线查词只接受单个英文单词（字母 / 连字符 / 撇号，≤ 40 字符）；中文只能搜本地 3,846 条释义子串。
- 放大镜点击本身不激活窗口（避免抢前台），要输入得再点一下输入框；这是「三个新按钮不抢前台」的取舍。
- 卡片固定在主屏工作区右上角；多显示器、多 DPI 混用没有专门适配（本机单屏 150%）。
- 拖动后的位置不记忆（需求只要求启动时在右上角，重开一律回右上角）。
- 暂停按钮刻意 `Focusable=False`（不抢键盘焦点），所以没有键盘快捷键；这是为了避免顶置卡片抢走前台输入。搜索框有焦点时 Esc 只收起搜索，不会退出。
- 旧版 2,832 条轮换表的 `next_index` 会在首次加载完整表时一次性迁移到 3,846 条下标（按轮换序列映射，不改变词序）；迁移后 `words_count` 写回 3846。
