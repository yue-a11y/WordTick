# WordTick · 四级高频词桌面卡片

屏幕右上角一张卡片，显示一个四级高频词（单词 / 音标 / 中文释义 / 语料库词频排名），**每 60 秒换一个**。可拖动；右上角「暂停」冻结换词、「退出 ✕」退出，一眼可见。

![在线状态](docs/01-online.png)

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

- `%LOCALAPPDATA%\WordTick\state.json` 存 `next_index`，**每次换词后立即原子写入**（临时文件 + 覆盖）。
- 关闭时再写一次；重开时从 `next_index` 开始，**不是回到第一个词**。
- 词表条数变化时按取模处理，不会越界。

实测：22:34:43 在 `#4 expose` 退出 → 22:35:05 重开显示 `#5 rural`。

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
- **不抢焦点、不占任务栏**：暂停按钮 `Focusable=False`、`IsTabStop=False`，不新增窗口，不调用 `Activate()`；`Topmost` / `ShowActivated=False` / `ShowInTaskbar=False` 均未改。实测另一个窗口在前台时点「暂停」，前台窗口不被抢走。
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

## 交互

- **拖动**：在卡片任意空白处按住左键拖（光标是四向箭头）。
- **暂停 / 继续**：右上角「暂停」；再按「▶ 继续」按剩余时间接着走。
- **退出**：右上角「退出 ✕」；或右键卡片 →「退出 WordTick」；或窗口有焦点时按 `Esc`。
- **置顶**：`Topmost`，始终在最前面，不抢焦点（`ShowActivated=False`），不占任务栏。

---

## 文件

```
app/WordTick.ps1     主程序（WPF 卡片 / 网络 / 持久化 / 定时）
app/Launcher.cs      启动器源码，编译成 WordTick.exe（无控制台窗口）
app/WordTick.ico     程序图标（编译进 exe，桌面快捷方式也用它）
install.ps1          安装：构建 → 装进固定目录 → 建桌面快捷方式（回读校验）
start.sh             WSL 一键（安装 + 启动）
verify/win.ps1       验收辅助：DPI-aware 截图 / 找窗口 / 拖动 / 点击 / 暂停 / 退出
verify/pause-accept.log  暂停验收的日志摘录（在线 / 离线 / 暂停中退出（✕/Esc/右键）重开）
docs/*.png           本机实测截图
```

运行时数据（`%LOCALAPPDATA%\WordTick\`）：

```
wordlist.json        最近一次成功获取的词表（离线兜底）
wordlist.meta.json   来源 URL、获取时间、字节数
state.json           下一个词的下标（换词进度；不含暂停状态）
runtime.json         当前状态快照（pid / 词 / 序号 / 窗口位置；不含暂停状态）
wordtick.log         时间戳日志：fetch、换词、pause/resume、退出、异常
```

暂停状态只在内存；上述文件照常更新，但都不含暂停字段。重启后一律按运行状态换词。

可调参数（都有默认值）：

```powershell
WordTick.exe -IntervalSeconds 60 -MinFrequencyRank 2000
WordTick.exe -SourceUrl "https://..." -MirrorUrl "https://..." -FallbackUrl "https://..."
WordTick.exe -DataDir "C:\some\dir"      # 换数据目录（也便于隔离测试）
```

---

## 验收记录（本机实测：功能 2026-11-17，暂停 2026-11-18，桌面入口 2026-11-18）

环境：Windows 11 10.0.26300，PowerShell 5.1，屏幕 2560×1600 @150%；全程从 WSL 用 `verify/win.ps1`（DPI 感知的物理像素截图 + 合成鼠标）操作，日志与截图可复核。

> `docs/02`–`docs/08` 是加入暂停功能之前的历史验收截图；当前卡片 UI 以 `docs/01`、`docs/10`–`docs/14` 为准。

| 验收项 | 结果 | 证据 |
| --- | --- | --- |
| 冷启动自动出现右上角 | ✅ 无需任何操作；约 6 秒词表就绪 | `docs/01-online.png`；窗口 DIP `left=1325, top=2`（右上角）；日志 `words ready from network: 2832 条` |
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

## 已知限制

- 词表源是一个个人 GitHub 仓库（内容由 ECDICT 的 MIT 数据生成，生成脚本公开）。如果这个文件哪天被删，卡片会进入「离线」状态而不会崩；换源只要改 URL 参数即可。
- 本机网络对 GitHub/CDN 抖动明显（实测有的请求 2 秒，有的 20 秒超时），冷启动偶尔会先看到「离线 · 缓存」横幅，30 秒内自动恢复——这是网络问题，卡片本身状态是准确的。三路并行 + gzip 就是为了把这个窗口压到最小。
- 卡片固定在主屏工作区右上角；多显示器、多 DPI 混用没有专门适配（本机单屏 150%）。
- 拖动后的位置不记忆（需求只要求启动时在右上角，重开一律回右上角）。
- 暂停按钮刻意 `Focusable=False`（不抢键盘焦点），所以没有键盘快捷键；这是为了避免顶置卡片抢走前台输入。
