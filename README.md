# Desk Todo · 子弹日记

原生 macOS **子弹日记（Bullet Journal）**应用。用 Swift + AppKit 直接绘制，纯 Foundation 数据层，不依赖 Electron、WebView、第三方 UI 框架或后台服务；以普通应用窗口运行，显示在 Dock 与 `⌘Tab`，窗口可自由缩放，全局字体大小可在 75%–200% 间即时调节。

从日记的快速记录出发，用月日志、未来日志、合集、反思与自动索引把零散记录串成可回顾的笔记系统。旧版待办与周计划数据会在首次启动时无损迁入，并保留原文件和备份。

> 阶段 1 已在 `codex/cross-platform-core` 建立 Rust + Tauri 2 + React + TypeScript 工程骨架与只读预览；阶段 2.0 已在独立分支 `codex/cross-platform-ui` 完成业务写入安全基础（单实例 `JournalSession`、串行事务、进程间锁、NotLoaded/外部修改写保护、数据模式隔离、只读预览、契约与时区兼容测试），尚未开始界面数据编辑。不替换、不删除现有 Swift 应用，也不触碰 Swift 用户数据目录；详见下方「跨平台阶段 2.0」与 [docs/cross-platform-architecture.md](docs/cross-platform-architecture.md)。

![Desk Todo 日记](docs/journal-daily.png)

| 月日志 | 未来日志 |
| --- | --- |
| ![月日志](docs/journal-monthly.png) | ![未来日志](docs/journal-future.png) |

| 合集 | 索引 |
| --- | --- |
| ![合集](docs/collections.png) | ![索引](docs/index.png) |

## 快速开始

在项目目录运行：

```bash
./todo
```

首次运行会自动编译 release 版本（约十几秒），之后启动很快。终端会立刻回到提示符，应用在后台继续常驻，关闭终端窗口也不会退出。

应用以**普通 macOS 应用窗口**运行：启动后显示并激活窗口，出现在 Dock 与 `⌘Tab` 中，像其他应用一样正常叠放、参与窗口循环和调度中心，不再固定在桌面层。点击右上角 `×`、按 `⌘W` 或选择菜单「关闭窗口」只会关闭窗口，应用仍驻留 Dock 与菜单栏；点击 Dock 图标、左键点菜单栏的清单图标、按 `⌘N` 或再次运行 `./todo` 都可以重新打开并切到前台。右上角图钉可额外切换「始终置顶」。

查看状态、退出以及需要占用终端时前台运行：

```bash
./todo                 # 已在运行时再次执行：打开并激活应用窗口
./todo --status        # 查看当前是否在后台运行
./todo --stop          # 退出后台实例（也可右键菜单栏图标 →「退出 Desk Todo」）
./todo --foreground    # 前台运行，占用终端，按 Ctrl+C 退出
```

想先看带示例日志的演示（使用独立数据目录，不影响正式数据）：

```bash
./todo --demo          # 演示实例同样在后台运行
./todo --demo --stop   # 只退出演示实例，不影响正式日志
```

也可以用 `make run`、`make demo`、`make stop`、`make status`、`make test`、`make self-test`。

要求：macOS 13 及以上，已安装 Xcode 或 Swift 工具链。

## 跨平台阶段 2.0（业务写入安全基础）

阶段 1 已在 `codex/cross-platform-core` 完成 Rust 核心/存储/契约、共享跨语言兼容测试与 Tauri 只读预览；阶段 2.0 从该分支创建独立分支 `codex/cross-platform-ui`，保留 Swift 项目与 `main` 分支不变。

- `crates/desktodo-core`：条目/任务状态、日期/月份、快速记录解析、任务与事件归属、合集引用、迁移双链、日/月反思、索引搜索、旧版数据转换、月度反思冲突合并（业务规则唯一权威）；新增 `LocalTimeZone`（固定偏移、IANA 命名时区、系统时区），让历史时间转换、索引回退月份、合集删除迁移日期与旧版待办迁移按真实时区/DST 规则换算。
- `crates/desktodo-storage-json`：与 Swift 兼容的 `journal.json` 读取/原子保存、版本/未知字段/未知枚举/结构不兼容写保护、损坏备份、回滚、部分迁移重试、首次迁移失败锁与备份；新增应用级唯一 `JournalSession`（Mutex 串行加载/快照/写入/迁移），可写会话持有生命周期单实例锁 `instance.lock` 与每次操作进程间锁 `journal.lock`（`fs4`）；NotLoaded 拒绝写入；通过磁盘字节指纹检测外部修改，禁止使用过期内存状态覆盖新内容；只读预览不创建目录/锁/备份、不写入、不迁移。
- `packages/contracts`：Rust DTO 生成并校验 TypeScript 契约，新增 `JournalDataMode`、`readOnly`、`dataMode` 与写保护类型 `externalModification`，并以共享 fixture 校验字段/枚举表面。
- `apps/desktop`：Tauri 2 + React + TypeScript 当前仍只读展示；Tauri managed state 持有唯一 `Arc<JournalSession>`，按正式/Demo/测试/只读预览隔离目录与播种策略；当前只注册 `get_journal_snapshot`，没有正式数据修改命令、SQLite、云同步、账户、番茄钟、周期调度或移动端适配。

Tauri 应用的数据目录与 Swift 完全隔离：

- `production`（默认）：使用 Tauri 自己的应用数据目录（标识 `com.desktodo.tauri`，位于系统通用应用数据目录下，而非 `DeskTodo/`），只创建目录与锁文件，**从不播种测试样例**。
- `demo`：设置 `DESKTODO_TAURI_MODE=demo`，使用同级独立目录 `com.desktodo.tauri-demo`，仅在 `journal.json` 不存在时写入一次 `fixtures/journal/v1-full.json` 示例；不允许再用 `DESKTODO_TAURI_DATA_DIR` 重定向。
- `test`：设置 `DESKTODO_TAURI_MODE=test` 且必须提供显式 `DESKTODO_TAURI_DATA_DIR=/path/to/test-dir`（只提供 `DESKTODO_TAURI_DATA_DIR` 时自动视为 test），不播种示例。
- `readonly`：设置 `DESKTODO_TAURI_MODE=readonly` 且必须提供显式 `DESKTODO_TAURI_DATA_DIR=/path/to/preview-dir`；纯只读预览不创建目录、不创建锁文件、不写文件、不备份、不迁移，也不删除原文件。
- `production`/`demo` 模式与显式 `DESKTODO_TAURI_DATA_DIR` 混用会被拒绝；所有模式都不会读写 Swift 的 `~/Library/Application Support/DeskTodo/` 真实用户数据目录。
- 阶段 2.0 尚未注册任何正式数据修改命令；待写入安全回归测试通过并确认后，再在阶段 2.1+ 注册修改命令与迁移界面。

本地开发命令：

```bash
cargo test --workspace --all-targets
swift test
.build/debug/DeskTodo --self-test
pnpm install --frozen-lockfile
pnpm --filter desktop-sticky-note test
pnpm --filter desktop-sticky-note build
pnpm --filter desktop-sticky-note tauri:build:debug
# 纯只读预览（示例，不创建锁或备份）：
mkdir -p /tmp/desktodo-tauri-preview
cp fixtures/journal/v1-full.json /tmp/desktodo-tauri-preview/journal.json
DESKTODO_TAURI_MODE=readonly DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-tauri-preview target/debug/desktodo-desktop
```

阶段 2.0 只完成业务写入安全基础，界面交互迁移（阶段 2.1–2.6）尚未开始，待本阶段审查确认后按功能切片推进。

## 怎么用

窗口顶部有三个标签：**日志**（`⌘1`）、**合集**（`⌘2`）和 **索引**（`⌘3`）。三个页面共用同一窗口、主滚动区与全局字体/窗口设置，拖动、缩放、置顶与关闭行为完全一致。

### 日志 · 快速记录

「日志」内可切换 **日记 / 月日志 / 未来日志**。

快速记录输入条默认类型为任务 `•`，也可先点「事件 ○」或「笔记 –」切换类型；选择器旁/下方会随所选类型更新一行小字说明当前类型的用途。日记中选择「任务」或「事件」时会显示「记录日期」选择器（默认当前查看日期），可把新条目写入任意所选日期的日记；选择「笔记」时隐藏日期选择，仍记录在当前日记。新增任务、事件或笔记时还会显示可选「合集」选择器（默认「不加入合集」），选中活动合集后会为新条目建立引用；下拉菜单末尾的「＋ 新建合集」可在当前位置展开内联表单创建合集，校验名称并自动选中新合集。选择「任务」时还会显示可选「归属事件」选择器（默认「不归属事件」），可把任务归到任意已有事件下面；选择「事件」或「笔记」时自动隐藏，切换回任务立即恢复布局。直接输入文字按回车即可记录；也可以输入前缀强制指定类型：

| 前缀 | 类型 |
| --- | --- |
| `•`、`·`、`* `、`- [ ] ` | 任务（默认） |
| `○`、`◯`、`o `、`O ` | 事件 |
| `–`、`—`、`- ` | 笔记 |

纯空白输入会被拒绝，输入框保留内容；记录成功后输入框清空。新条目按快速记录的原始顺序追加到当前日记，文字自动换行，不会截断。

任务符号与状态：

| 符号 | 含义 | 说明 |
| --- | --- | --- |
| `•` | 未完成 | 新建任务的默认状态 |
| `×` | 已完成 | 点击「完成」；可点「重开」恢复未完成 |
| `~` | 已取消 | 未完成任务可点「取消」；可恢复 |
| `>` | 已迁移 | 迁移到某一天或月日志后，原任务保留并标记 |
| `<` | 已计划 | 计划到未来日志后，原任务保留并标记 |

任务行提供完成、取消/恢复、重开、迁移、计划、合集、归属事件、移到、删除等操作，随可用宽度自动换行排列。所有行内操作面板（归属事件、合集、迁移、计划、移到）都会紧贴所点击条目的正下方展开——二级任务的面板也保持同样的二级缩进，打开或收起面板时保持当前页面滚动位置不变，不再跳到页面顶部；未来日志的面板由该条目所属月份卡片就地承载。点「归属事件」可在内联面板把已有任务归到某个事件、改归属或选择「不归属事件」取消；任务行显示「归属事件：○ …」，事件行汇总显示归属任务及完成状态。删除事件或把事件改为其他类型时会自动解除任务归属，不会删除任务。

- **迁移**：点「迁移」展开内联面板，可选日期（创建关联的日记任务）、某月月日志或未来日志；原条目不会被删除，新条目记录 `migratedFromId`，原条目记录 `migratedToId`，两边都显示来源/去向。
- **计划**：点「计划」只列出未来日志月份，原任务标记为已计划 `<`，并在该月的未来日志生成开放任务。
- **行内编辑**：不再单独显示「编辑」按钮；直接点击条目的名称文字即进入编辑。编辑时名称框最右侧显示「×」和「✓」：点「✓」保存修改，点「×」放弃修改并恢复原文；点击编辑框以外的任意区域也会直接退出编辑并保存有效修改，空白或未改动仍恢复原文（同样支持 `Return` 保存、`Esc` 取消）。编辑期间标题字号、详情说明、下方操作按钮行与任务框高度全部保持原样，仅名称变为可输入，右侧出现「× / ✓」。
- **删除**：需要二次确认；取消则记录原样保留。
- **旧版详情**：从旧数据迁入的条目会在行下方显示只读来源说明和摘要（例如旧版完成时间、计时执行记录数量等）。

### 日记

- 顶部显示完整日期与星期，`前一天 / 今天 / 后一天` 切换日期。
- 日期切换保留每个日期各自的内容。
- **今日记录按事件分组**：每个事件 `○` 作为顶层分组，归属该事件的任务 `•` 作为二级条目缩进排列在事件下方（左侧带强调标记）；未归属任务、笔记仍为顶层条目，归属事件不在今日记录中的任务也保留在顶层并显示「归属事件：○ …」。完成后、取消归属或改归属时分组即时更新，任务数仍计入今日记录总数。
- 每个日期有**日反思**编辑区：可写当天感受、卡点或值得记住的事。
  - 鼠标位于反思框内时，若文字未超出编辑区，滚轮/触控板滑动会继续滚动外层页面，不会被文本框吞掉；文字超出时优先在框内滚动。
  - 「保存反思」写入数据层；未改动再次保存显示「内容未更改」。
  - 修改后未保存的草稿会在切换日期、切换子页面、切换顶部标签再返回时保留，并提示已恢复草稿。
  - 保存失败时（例如数据文件不可写）草稿不会丢，状态区提示失败原因与「草稿已保留，可重试或放弃草稿」；可以重试保存或点击「放弃草稿」恢复为已保存内容。

### 月日志

- `上个月 / 本月 / 下个月` 切换月份，标题显示月份。
- 月历以周一开头，标记已有记录的活动日期（圆点与浅底），今天有描边高亮；点击任意日期直接跳到该日的日记。
- 月志快速记录与日记相同，可添加任务、事件、笔记，并提供可选「合集」与「归属事件」选择器（月日志不显示记录日期，条目写入当前月日志）。
- 「本月日记未完成任务」列出该月日记中仍未完成的任务，支持逐条迁移，也可点击「全部迁移到下月」一次性在**下月月日志**创建对应开放任务并保留原任务为已迁移。
- 月度反思包含「本月回顾」与「下月重点」两块文本区，同样支持草稿保留、保存、未改动提示、失败保留重试与放弃草稿。草稿按月份分别保留。

### 未来日志

- 默认显示从当前月份开始的连续 6 个月，可用 `前六个月 / 回到本月 / 后六个月` 浏览。
- 每月是一张独立卡片，显示当月条目数量和空状态，可直接在卡片内输入快速记录或带前缀记录，自动归入该月；卡片内同样提供可选「合集」与「归属事件」选择器。
- 未来条目可点「移到」选择某一天、月日志或另一个未来月份：目录位置改变但不复制记录，移回日记后恢复为开放状态。
- 未来条目同样支持完成、取消、迁移、计划、编辑、合集与删除。

### 合集

「合集」用于把相关的任务、事件和笔记汇聚到一起。

- 合集页默认收起新建表单，只显示「新建合集」入口；点击后展开名称输入栏并隐藏该入口，创建成功或点击「取消新建」后收起。输入名称回车或点「创建合集」；名称不能为空、不能与已有合集重名，校验失败在表单下方内联提示并保留输入。重命名同样校验空白与重名，可取消退出编辑。
- 合集列表显示颜色圆点、名称、记录数量；支持**打开、重命名、归档/恢复、删除**。已归档合集单独列在列表下方，不参与新建引用选择。
- 删除合集需要确认；合集内**直接创建**的条目不会被删除，而是移到合集创建当天的日记，引用关系自动清除。
- 在合集详情内可直接快速记录（任务/事件/笔记），条目归属于当前合集，并可通过「合集」选择器额外引用其他活动合集、通过「归属事件」选择器把任务归到某个事件下；同样支持完成、恢复、取消、编辑、迁移、计划与删除。
- 也可以从日记、月日志、未来日志或合集详情点击条目的「合集」按钮，批量编辑活动合集引用：面板会为已加入的合集显示「✓」标记，点击合集可勾选或取消勾选；点击「完成」或点击面板外才保存本次编辑，点击「取消」则丢弃尚未完成的改动。加入时只建立引用，不复制内容。被引用的条目在合集详情显示「来自 日记 …」，点击「移出合集」只取消引用，原日志条目保持不变。

### 索引

索引由日志、合集与反思实时派生，不需要手动维护：

- 汇总全部日记、月日志、未来日志、合集条目、日反思与月度反思，按月份与时间倒序分组展示。
- 顶部搜索框输入关键字即时过滤（不区分大小写），清空后恢复全部；摘要显示总数或搜索结果数量，无结果时显示空状态。
- 点击任意索引项的「打开」直接跳到对应位置：日反思 → 该日日记；月度反思 → 该月月日志；未来条目 → 对应月份的未来日志；合集/合集条目 → 对应合集详情。
- 跳转时目标页面滚动到顶部；返回原标签时恢复原页面的滚动位置与状态。

### 滚动、窗口与快捷操作

- 日志与合集/索引共用主窗口的**单一外层滚动区**；页面内容超出窗口高度时可滚动，切换子页面、月份、标签、索引跳转前后会保留页面状态与各自滚动位置（日期/月份选择、未保存反思草稿等）。
- 窗口顶部空白处按住拖动可移动位置；右下角斜线拖动可自由调整宽高（水平/垂直独立，最大跟随当前屏幕可用区域）。
- 最小窗口尺寸随字体比例动态适配，在 75%–200% 字体与不同窗口宽高下，页面文字自动换行、按钮自动换行，不重叠不截断。
- 默认为普通窗口层级，可被其他应用窗口遮挡；点击右上角图钉可切换「始终置顶」/普通窗口，置顶偏好写入设置。
- 点击右上角 `×`（或 `⌘W`）关闭窗口，应用继续驻留 Dock 与菜单栏；点击 Dock 图标、菜单栏图标、按 `⌘N` 或再次运行 `./todo` 可重新显示并激活窗口。

## 外观设置与快捷键

| 操作 | 效果 |
| --- | --- |
| `⌘1` / `⌘2` / `⌘3` | 切换「日志」/「合集」/「索引」 |
| `⌘N` | 显示窗口并聚焦今天日记的快速记录输入框 |
| `⌘W` | 关闭窗口（应用仍驻留 Dock 与菜单栏） |
| `⌘+` / `⌘-` | 字体放大 / 缩小 5%（75%–200%） |
| `⌘0` | 恢复默认字体 100% |
| `⌘Q` | 退出应用 |
| 菜单栏图标左键 | 显示 / 隐藏窗口，并激活应用 |
| 菜单栏图标右键 | 显示/隐藏、始终置顶、回到默认位置、**外观设置…**、恢复默认窗口大小、退出 |
| Dock 图标 | 普通应用图标；点击可重新打开窗口并激活应用 |

「外观设置…」提供 75%–200% 字体滑块、实时百分比、即时预览、恢复默认字体（100%）与恢复默认窗口大小。字体大小即时应用到所有页面、内联操作面板、反思编辑区和外观设置本身，窗口大小独立保存，两者互不绑定。

## 数据与迁移

数据保存在：

```
~/Library/Application Support/DeskTodo/
├── journal.json     # 子弹日记主数据（版本化 JSON）
├── settings.json    # 窗口位置/大小、字体缩放、置顶偏好
├── app.log          # 后台运行日志
└── instance.lock    # 单实例锁
```

演示实例（`--demo`）使用独立的 `~/Library/Application Support/DeskTodo-Demo/`，不会触碰正式日志。也可用 `DESKTODO_DATA_DIR` 指定其他目录。

- `journal.json` 记录条目（类型、状态、文本、位置、合集引用、迁移关联、时间与只读旧版详情）、合集、日反思、月度反思与迁移标记。
- 写入采用临时文件原子替换并设置私有权限；一次操作（例如迁移生成的源/目标双向关联）失败时会回滚内存状态并向界面返回错误，不会留下半保存状态。
- 加载缺失文件不会隐式创建空日志；只有确实全新且没有旧数据需要迁移的目录才会初始化空 `journal.json`。
- 版本不受支持、v1 中出现当前版本无法识别的字段、未知枚举值，或结构合法但缺少必要字段/字段类型不兼容/嵌套字段值不合法时，会进入写保护并保留原文件字节不变，绝不备份后覆盖或静默丢弃数据。未知枚举值与数据结构不兼容都属于兼容性写保护，不会被当作 JSON 语法损坏而创建损坏备份；只有真正无法解析的 JSON 才会走损坏备份与恢复流程。
- 若 `journal.json` 损坏，会先复制到唯一的 `journal.corrupt-<epoch>[-n].json` 备份（不删除旧备份）再恢复安全状态；备份失败则禁止写入，避免静默丢数据。
- 写保护期间顶部持续显示原因横幅与「重新尝试迁移 / 重新载入」入口；快速记录、反思编辑与保存、条目/合集操作等所有不可执行的业务修改控件均被禁用，而窗口拖动/缩放、页签导航、索引查看与外观设置仍可正常使用。

### 旧版数据自动迁移

首次启动时（仅当 `journal.json` 尚不存在且目录中有旧文件），或检测到旧版迁移仍有待重试来源时，执行迁移：

- `todos.json`：每条待办迁入其创建日期的日记任务，保留 id、标题、完成状态、创建/完成时间；原始 JSON 保留在只读旧版详情中。
- `weekly-plans.json`：
  - 分类转为合集（保留 id、名称、颜色）；
  - 每周执行记录按日期迁入日记任务，保留标题、完成状态、分类归属、时间/时长说明、手动实际时长、旧版实际时长迁移信息、计时执行记录数量与旧计时快照说明，完整原始记录保留在只读详情中；
  - 旧周期模板归档到「旧版周期模板」合集，不再恢复运行任何旧计时器或调度；
  - 周复盘按月份合并迁入月度反思，原始周记录（含例外记录）保留在只读详情中；只有例外记录没有复盘的周归入「旧版周计划归档」合集。若目标月份已有用户填写的月度反思，保留用户当前回顾与下月重点作为开头，在明确标记「【旧版周复盘·迁移合并】」「【旧版周目标·迁移合并】」后追加旧版周复盘/目标，完整原始周计划 JSON 仍保存在 `legacyDetail` 中；同月只保留唯一一条月度反思，多次重试不会重复追加历史内容；
  - 已完成的旧周计划按周起始日期排序，重复启动不会重复导入。
- 每次迁移重试前都会重新检查磁盘上的 `journal.json`：如果用户已恢复或替换了有效日志文件，会先重新载入它再判断迁移步骤，绝不会用旧内存状态覆盖刚恢复的数据。
- 迁移前会把本次尝试的旧文件另存带时间戳的备份（如 `todos.backup-<epoch>.json`、`weekly-plans.backup-<epoch>.json`，冲突时追加后缀），**原文件保持原样不被改写**。
- 备份失败会中止迁移且不创建空 `journal.json`：首次迁移尚未建立状态时，普通新增记录、创建合集、保存反思等操作都会被拒绝，原旧文件保持不变；顶部持续提示失败原因并提供「重新尝试迁移」。应用重新启动后仍会继续尝试迁移，权限/磁盘问题排除后重试成功即正常解除写保护。
- 损坏或非法的单个旧文件会记录到 `migrationState.pendingSources`，其余可恢复文件照常迁入，下次启动只重试失败来源，不重复导入已成功数据，也不改写原文件和备份。
- 旧记录的原始 JSON 详情保留旧模型中未识别的字段、计时执行、手动/实际时长和例外记录，不会静默丢失；旧日志 `journal.json` 遇到不支持版本、未知字段或未知枚举值时保持原文件字节不变并拒绝写入。
- 迁移完成后只读写 `journal.json`，不再向旧文件写入。
- 跨平台数据安全修复、共享测试样例 `fixtures/` 与 Tauri 2 + React + TypeScript + Rust 迁移架构见 [docs/cross-platform-architecture.md](docs/cross-platform-architecture.md)。

## 命令行与快照

```text
./todo --help
./todo --demo
./todo --foreground
./todo --stop / --status
```

调试与文档用：

```bash
./.build/debug/DeskTodo --snapshot /tmp/daily.png --snapshot-only --snapshot-tab daily
```

`--snapshot-tab` 可取：`journal`、`daily`、`monthly`、`future`、`collections`、`index`。快照由应用自身绘制，不需要系统截屏权限。

## 项目结构

```text
Sources/DeskTodoCore/
├── BulletJournal.swift          # 子弹日记模型、位置、状态、校验与索引项
├── BulletJournalStore.swift     # 原子 JSON 存储、查询、状态流转、迁移关联、合集、反思
├── RapidLogParser.swift         # 快速记录符号/前缀解析
├── JournalMigration.swift       # 旧 todos.json / weekly-plans.json 无损迁移
├── DisplayLayout.swift          # 窗口缩放/几何约束（纯逻辑）
├── TodoItem.swift               # 旧版待办解码模型（仅迁移兼容）
└── WeeklyPlan.swift             # 旧版周计划/计时解码模型与日期基础类型

Sources/DeskTodo/
├── App/
│   ├── AppDelegate.swift        # 启动、数据加载/迁移提示、菜单、普通窗口/置顶、Dock 重开与设置
│   ├── AppPaths.swift           # 数据目录、单实例锁
│   ├── AppSettings.swift        # settings.json 持久化
│   ├── BackgroundLauncher.swift # 后台启动/停止/状态
│   ├── LaunchOptions.swift      # 命令行与帮助
│   ├── SelfTest.swift           # 真实控件交互与自适应布局自测
│   └── WindowGeometry.swift     # 窗口尺寸/恢复
├── UI/
│   ├── RootView.swift           # 顶部标签、日志/合集/索引共享滚动区、写保护横幅、外观与拖拽
│   ├── WriteProtectionBanner.swift # 写保护原因与重试/载入入口横幅
│   ├── JournalView.swift        # 日/月/未来子页面切换
│   ├── DailyLogView.swift       # 日记、快速记录、日反思
│   ├── MonthlyLogView.swift     # 月历、月志、批量迁移、月度反思
│   ├── FutureLogView.swift      # 未来 6 个月卡片
│   ├── CollectionsView.swift    # 合集列表与详情
│   ├── IndexView.swift          # 派生索引导航与搜索
│   ├── JournalEntryRowView.swift# 条目行与操作按钮
│   ├── JournalControls.swift    # 快速记录输入条与类型切换
│   ├── JournalInlinePalette.swift # 迁移/计划/移动/加入合集内联面板
│   ├── JournalUIHelpers.swift   # 反思编辑器、行/确认等辅助
│   ├── AppearanceSettingsView.swift # 外观设置弹窗
│   ├── SheetSupport.swift       # 设置弹窗外壳与共享样式
│   └── Controls.swift / Draw.swift / Palette.swift / Typography.swift / TodoPanel.swift
└── main.swift

Tests/
├── DeskTodoCoreTests/
│   ├── BulletJournalCoreTests.swift # 核心、迁移、版本/未知字段/未知枚举保护、失败备份与重试、月度反思合并
│   ├── CrossLanguageCompatibilityTests.swift # 读取共享 compat manifest，与 Rust 测试断言同一语义
│   └── DisplayLayoutTests.swift     # 字体/窗口几何

fixtures/                        # Swift 与 Rust 共用兼容样例与说明
├── journal/                     # v1 完整/部分迁移/未知字段/未知枚举/结构不兼容/损坏样本
├── legacy/                      # todos-v1.json / weekly-plans-v1.json
└── compat/cross-language-v1.json # 跨语言共享预期：完整日志摘要、迁移摘要、成功/失败分类

Cargo.toml / Cargo.lock          # Rust workspace（desktodo-core、desktodo-storage-json、contracts、Tauri app）
pnpm-workspace.yaml / pnpm-lock.yaml / package.json
crates/desktodo-core/            # Rust 业务规则唯一权威，不依赖 Tauri/磁盘
crates/desktodo-storage-json/    # JSON 兼容持久化、写保护、备份、回滚与迁移编排
packages/contracts/              # Rust DTO 与生成的 TS 契约（含一致性测试）
apps/desktop/                    # Tauri 2 + React + TypeScript 最小只读预览
├── src/                         # React 只读展示与 bridge/journal.ts
└── src-tauri/                   # Tauri 入口、独立数据目录与只读命令
.github/workflows/ci.yml         # macOS（Swift+Rust+前端+Tauri）、Windows/Linux（Rust+前端+Tauri）
docs/
└── cross-platform-architecture.md # 跨平台架构、数据兼容、迁移路线与验收
```

旧版待办清单页、周计划页、番茄钟/计时底栏、时间统计页及其专用 store、导入命令和测试已移除；仅保留旧数据迁移解码所需的模型定义与类型。

## 测试

```bash
swift test
.build/debug/DeskTodo --self-test
```

- 单元测试：49 项（26 项子弹日记核心、迁移与跨语言 manifest 兼容测试 + 20 项布局几何测试 + 3 项时区/DST 兼容测试），覆盖日期/月份模型、快速记录解析、状态与迁移、新增条目可选合集引用（忽略归属合集重复、拒绝无效或归档合集）、任务可选归属事件（仅任务可归到事件、校验无效/非事件目标、改归属与取消、迁移保留归属、改类型/删除事件自动解除、持久化往返）、合集引用/删除、反思、派生索引/搜索、失败回滚、共享 fixtures 完整加载与旧版未识别字段保留、旧数据迁移与备份/损坏文件、空日志不隐式创建、版本不支持/未知字段/未知枚举值/结构不兼容写保护及原文件字节不变、未知枚举和结构不兼容不进入损坏备份、损坏备份不覆盖旧备份、首次迁移备份失败禁止写入且重启/重试后解除保护、迁移重试前从磁盘重新载入用户恢复的日志而不覆盖、部分迁移只重试失败来源且不重复导入、同月月度反思冲突合并保留用户内容及重复重试不重复追加、旧版空占位恢复、重复迁移幂等、窗口几何。
- 交互自测：351 项真实视图/控件交互检查，覆盖写保护横幅持续显示、重新载入/重新尝试迁移入口、保护状态下快速记录/反思/合集/未来日志修改控件禁用而窗口与页签仍可操作、原文件字节不变、缺少必要字段的日志进入结构不兼容写保护且保留原文件，以及快速记录输入文字在输入框内上下居中、合集列表默认收起新建表单并点击展开与取消收起、快速记录与符号解析、日记任务/事件记录日期选择与笔记隐藏日期后即时重排、所有新增入口的可选合集选择与引用写入、合集下拉菜单「＋ 新建合集」内联表单（空名称/重名校验、创建并选中、取消与错误收起、未来日志月份卡片同步）、任务归属事件选择器（切换类型显隐、新建事件自动刷新、提交保存与反馈、今日记录按事件分组与二级任务缩进、未归属任务/笔记/跨日归属任务保持顶层、完成状态与取消归属后的分组同步、不归属选项、行内面板改归属与取消、日/月/未来/合集详情入口覆盖、全部行内操作面板紧贴所点条目下方展开并保持滚动位置不变，再次点击同一操作按钮可收起、合集面板勾选后点击完成或面板外才保存编辑、取消丢弃未完成改动、操作按钮悬停样式不会残留）、完成/取消/重开、点击标题直接行内编辑与叉/勾按钮确认/取消、点击编辑框外直接退出并保存有效修改、编辑时标题字号与操作按钮行及任务框高度保持不变、删除确认、迁移到日期/月日志/未来日志及双向关联、日/月反思草稿跨日期跨页面保留、保存失败重试/放弃、月历跳转与月度批量迁移、未来日志添加/移动/范围导航、合集创建校验/重命名/归档/删除/引用与移出、快速记录类型说明动态更新、索引搜索与多目标跳转、日记反思框内滚轮透传外层滚动、滚动位置恢复、旧版迁移条目只读详情展示、普通 App/Dock 激活策略、置顶/关闭/重新打开/字体快捷键与设置持久化，以及 75%–200% 字体、多种窗口宽高下全部页面与内联面板的布局重叠、溢出与文字截断检查。

### 跨平台工程（阶段 2.0，本地 macOS 已实际执行）

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace --all-targets
swift test
.build/debug/DeskTodo --self-test
pnpm --filter desktop-sticky-note test
pnpm --filter desktop-sticky-note build
pnpm --filter desktop-sticky-note tauri:build:debug
```

- Rust workspace：50 项测试通过（`desktodo-core` 核心 5 + 时区 5 = 10；`desktodo-storage-json` 基础 fixture 10 + 跨语言 manifest 3 + `safety_regressions` 9 + `session_safety` 9 = 31；`desktodo-contracts` 4；`desktodo-desktop` 数据路径模式 5），`cargo fmt` 与 Clippy `-D warnings` 通过。
- 写入安全回归覆盖：NotLoaded 拒绝所有直接修改并保留已有文件；只读预览对有效/损坏/缺失日志不创建目录、锁、备份且不写入、不迁移；磁盘外部修改/创建/删除后拒绝过期内存覆盖且保留新字节；迁移遇外部修改在创建备份前拒绝；单实例锁阻止第二个可写实例、释放后可重新打开；操作锁竞争阻止加载/快照/写入/迁移；4 线程并发写入 20 条合集无丢失；并发迁移仅执行一次；会话迁移重载外部日志；写保护日志拒绝会话写入。
- 时区兼容：`desktodo-core` 与 `desktodo-storage-json` 覆盖 UTC 日期跨日/跨年、午夜边界、纽约/柏林/悉尼的夏令时开始/结束偏移切换、固定偏移与命名时区差异、系统时区、旧版待办迁移、索引回退月份与合集删除日期；Swift `TimeZoneCompatibilityTests`（3 项）用 `Calendar.weeklyPlan(timeZone:)` 对同一批午夜/跨日/DST/旧版迁移/合集日期断言一致语义；`swift test` 共 49 项通过（23 项核心/迁移/跨语言 manifest + 20 项布局 + 3 项时区）。
- Swift `--self-test`：351 项真实 AppKit 视图交互与布局检查通过，确认原 Swift 界面未被破坏。
- 跨语言兼容：Swift 与 Rust 仍共同读取 `fixtures/compat/cross-language-v1.json`，对同一完整日志、旧版迁移结果与 9 个失败/恢复样本断言同等语义与字节保护。
- 契约与前端：`desktodo-contracts` 4 项测试校验生成的 `packages/contracts/src/index.ts`、`JournalSnapshot` camelCase 字段、`readOnly`/`dataMode`、全部枚举与 fixture 表面以及 `externalModification` 序列化；前端 4 项 Vitest 覆盖完整只读展示、未知枚举写保护、只读预览外部修改写保护与桥接失败，TypeScript 检查与 Vite 生产构建通过；`bridge/journal.ts` 只调用只读 `get_journal_snapshot`。
- Tauri：debug 非打包构建成功；使用独立临时目录和 `DESKTODO_TAURI_MODE=readonly` 启动冒烟，进程保持运行，`journal.json` SHA-256 前后不变，目录未产生锁文件或备份（仅保留测试重定向日志文件）。
- CI：`.github/workflows/ci.yml` 配置 macOS（Swift + Rust + 前端 + Tauri）、Windows（Rust + 前端 + Tauri）、Linux（Rust + 前端 + Tauri）。本会话本地只能直接执行 macOS 命令；Windows/Linux 运行结果以 GitHub Actions 对 `codex/cross-platform-ui` 当前提交的实际记录为准，不在本地预先标记通过。Tauri 交互界面仍只做只读快照展示，尚未进入真实窗口像素级人工验收。
