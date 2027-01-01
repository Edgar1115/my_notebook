# Desk Todo · 子弹日记

原生 macOS **子弹日记（Bullet Journal）**应用。用 Swift + AppKit 直接绘制，纯 Foundation 数据层，不依赖 Electron、WebView、第三方 UI 框架或后台服务；以普通应用窗口运行，显示在 Dock 与 `⌘Tab`，窗口可自由缩放，全局字体大小可在 75%–200% 间即时调节。

从日记的快速记录出发，用月日志、未来日志、合集、反思与自动索引把零散记录串成可回顾的笔记系统。旧版待办与周计划数据会在首次启动时无损迁入，并保留原文件和备份。

> 阶段 1 已在 `codex/cross-platform-core` 建立 Rust + Tauri 2 + React + TypeScript 工程骨架与只读预览；阶段 2.0 已在独立分支 `codex/cross-platform-ui` 完成业务写入安全基础（单实例 `JournalSession`、事务与修订号、进程间锁、写保护、数据模式隔离、只读预览、契约与时区兼容测试）；阶段 2.1 已完成紧凑主窗口、导航、日记快速记录与条目操作，并完成统一界面状态、同锁快照、启动迁移检查与反馈、跨午夜日期刷新和路径校验收尾；阶段 2.2 已完成月日志（月历、月度待办、批量迁移）与未来日志（六个月份卡片、范围管理），以及日记/月日志/未来日志共用的行内迁移、计划、移动、完成/取消/重开状态流转。阶段 2.2 审查收尾已独立提交 `a1cc4dc`，补齐迁移历史记录只读限制、部分迁移失败后的可写重试、异步快照顺序与午夜失败重试、异步页面滚动恢复及真实 Tauri WebView 冒烟；阶段 2.3 已完成合集管理与索引迁移（合集创建/重命名/归档/恢复/删除与确认、合集详情快速记录与行内编辑、日志条目引用合集与内联原子批量编辑、移出引用保留原记录、索引自动汇总与关键词搜索及同窗口多目标跳转），其审查收尾已独立提交 `e2cdf30`，补齐编辑基准版本/原始字段冲突检测、迁移链类型保护、删除迁移目标后的历史状态与双向关联修复、合集详情引用面板及列表/详情独立滚动位置。阶段 2.4 已完成日反思与月度反思编辑（按日期/月份保留草稿、保存失败保留草稿重试、放弃草稿、未修改提示、旧版月度复盘保留、保存后同步刷新月历与索引），其审查收尾已独立提交，修复月度反思首次编辑只基于单个字段初始化导致另一字段丢失、为日/月反思增加基准修订号与原始字段冲突保护、清空带 `legacyDetail` 的历史迁移月度反思时保留原始资料，并放行合法迁移目标与普通未来计划任务的事件归属/合集引用而继续限制迁移历史来源；阶段 2.4 还完成日记/月日志/未来日志/合集详情统一的完整行内条目编辑（确认/取消/Enter/Esc/失焦保存/中文输入法组合态保护与失败重试）、快速记录的合集与事件选择器（任务专属归属事件、合集选择器内联创建新合集）以及已存在任务的归属事件行内面板（改归属、取消归属、删除事件自动解除且保留关联任务，分组即时更新）；全部业务校验与关联修改由 Rust 完成。阶段 2.5 已完成跨平台桌面系统交互，并作为独立提交保留：窗口自由拖动与水平/垂直独立缩放、多显示器/DPI/可用工作区恢复、默认窗口大小与位置恢复、75%–200% 全局字体缩放（5% 步进、即时预览、默认恢复）、始终置顶、Tauri 2 系统托盘与后台运行、关闭窗口与退出的区分、单实例激活、macOS Cmd / Windows·Linux Ctrl 快捷键，以及与 `journal.json` 分离的原子设置持久化；不替换、不删除现有 Swift 应用，也不触碰真实 Swift 用户数据目录。阶段 2.5 审查收尾已独立提交 `d32b09a`；阶段 2.6 已完成全量对照验收并作为独立提交保留（详见下方「跨平台阶段 2.6」）；阶段 2.6 审查收尾已修复只读预览零写入、重复启动激活结果确认、首次并发启动目录竞争与窗口重置异步几何确认四项 P1，以及设置保存反馈、外观交叉乱序、单实例通信时限与布局验收记录等 P2（详见下方「阶段 2.6 审查收尾」）；阶段 2.6 第二轮收尾已修复没有安全运行目录时只读预览安全降级、退出交接同时协调运行锁/日记锁/激活回执，以及 Linux 几何确认期间保持 UI 事件循环可运行三项 P1（详见下方「阶段 2.6 第二轮收尾（三项 P1）」）；阶段 2.6 第三轮收尾已修复 Windows/Linux 只读预览 WebView 默认存储落在预览范围内的问题（建窗前解析存储策略并显式选择安全存储或非持久化）以及离屏窗口实际回到有效工作区后才向次实例回执的问题（详见下方「阶段 2.6 第三轮收尾（两项 P1）」）；阶段 2.6 第四轮收尾已修复 Windows 只读预览校验 WebView2 实际生效数据目录（环境变量/适用注册表策略）以及激活成功后旧几何任务不得再改变已确认位置的问题（详见下方「阶段 2.6 第四轮收尾（两项 P1）」）；阶段 2.6 第五轮收尾已修正 Windows 注册表预定义句柄的 64 位符号扩展、统一生产路径函数对普通 UNC 与扩展 UNC 的路径身份校验，并区分旧几何原生请求已确认与仅到达等待上限，未确认旧请求时不再返回激活成功（详见下方「阶段 2.6 第五轮收尾（两项 P1）」）；阶段 2.6 第六轮收尾已修复 P1-2 剩余两条生产路径：恢复请求未独立确认时不得清除记录或回执成功，以及 Moved／Resized 与关闭／退出同步保存纳入请求状态和事件代次校验，晚到旧读回不得覆盖已确认设置（详见下方「阶段 2.6 第六轮收尾（P1-2 生产路径）」）；阶段 2.6 第七轮收尾已修复新请求确认时保留未确认旧请求（不再按较小请求 ID 或新生效结果越权清除旧请求），以及部分旧几何（新位置＋旧尺寸、旧位置＋新尺寸、旧 DPI）在挂起旧请求存在时被拒绝，同时移除按历史坐标永久判旧的逻辑以保留合法手动拖回／缩放回历史几何（详见下方「阶段 2.6 第七轮收尾（P1-2 剩余两条问题）」）；阶段 2.6 第八轮收尾已修复同一实际帧被重复轮询／重复事件读取时不能为同目标或容差重叠的旧请求充当第二个独立完成证据，并将轴级旧几何防护延伸到请求移出待确认列表之后（新位置＋旧尺寸、旧位置＋新尺寸与旧 DPI 均被拒绝，合法手动移开后再拖回／缩放回历史几何仍可保存）（详见下方「阶段 2.6 第八轮收尾（P1-2 剩余两条问题）」）；阶段 2.6 第九轮收尾已修复仅 DPI 变化不能为同目标或容差重叠旧请求充当独立完成证据，将合法移动 C 后的旧请求轴级／DPI 围栏继续保留（延迟保存与关闭／退出强制刷新仍拒绝混合旧几何），并区分真实手动直接返回历史单轴与旧原生读回（直接拖回历史位置或缩放回历史尺寸可保存并重启恢复）（详见下方「阶段 2.6 第九轮收尾（P1-2 剩余三条路径）」）；阶段 2.6 第十轮收尾已修复合法移动 C 已入队但尚未落盘时，晚到旧混合几何／旧 DPI 会因全局事件代次失效而覆盖 C 的问题（保存队列按帧授权和可信度选择性淘汰无效样本，最新合法 C 在延迟、Flush、Stop 与关闭／退出刷新中均保留），并以生产事件路径的平台用户操作来源（鼠标按住证据）取代首次命中／调用顺序判断，使真实拖回历史位置或缩回历史尺寸可一次保存，而无新用户操作的重复旧读回始终按旧请求拒绝（详见下方「阶段 2.6 第十轮收尾（P1-2 两项）」）；阶段 2.6 第十一轮已完成 macOS 窗口几何原生手势来源；阶段 2.6 第十二轮收尾已修复 macOS 同一窗口程序更新被误判为手动拖动、松手旧快照作为最终帧及授权跨操作残留两项 P1（详见下方「阶段 2.6 第十二轮收尾（macOS 两项 P1）」）；阶段 3 安装包与移动端尚未开始。详见下方「跨平台阶段 2.2」至「跨平台阶段 2.6」及 [docs/cross-platform-architecture.md](docs/cross-platform-architecture.md)。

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
- `crates/desktodo-storage-json`：与 Swift 兼容的 `journal.json` 读取/原子保存、版本/未知字段/未知枚举/结构不兼容写保护、损坏备份、回滚、部分迁移重试、首次迁移失败锁与备份；新增应用级唯一 `JournalSession`（Mutex 串行加载/快照/写入/迁移），可写会话持有生命周期单实例锁 `instance.lock` 与每次操作进程间锁 `journal.lock`（`fs4`）；NotLoaded 拒绝写入；通过磁盘字节指纹检测外部修改，禁止使用过期内存状态覆盖新内容；保存成功后的指纹直接取本次实际写入字节，并在原子替换前再次核对磁盘；损坏恢复前同样核对并备份观察到的原始字节；新增单调数据修订号校验拒绝过期界面提交，以及单次写入/`batch` 批量事务边界（一次提交、任一失败整体回滚）；只读预览不创建目录/锁/备份、不写入、不迁移。
- `packages/contracts`：Rust DTO 生成并校验 TypeScript 契约，新增 `JournalDataMode`、`readOnly`、`dataMode` 与写保护类型 `externalModification`，并以共享 fixture 校验字段/枚举表面。
- `apps/desktop`：Tauri 2 + React + TypeScript；阶段 2.0 仅只读展示，阶段 2.1 注册日记快速记录/完成/删除与日期切换命令；Tauri managed state 持有唯一 `Arc<JournalSession>`，按正式/Demo/测试/只读预览隔离目录与播种策略；不包含 SQLite、云同步、账户、番茄钟、周期调度或移动端适配。

Tauri 应用的数据目录与 Swift 完全隔离：

- `production`（默认）：使用 Tauri 自己的应用数据目录（标识 `com.desktodo.tauri`，位于系统通用应用数据目录下，而非 `DeskTodo/`），只创建目录与锁文件，**从不播种测试样例**。
- `demo`：设置 `DESKTODO_TAURI_MODE=demo`，使用同级独立目录 `com.desktodo.tauri-demo`，仅在 `journal.json` 不存在时写入一次 `fixtures/journal/v1-full.json` 示例；不允许再用 `DESKTODO_TAURI_DATA_DIR` 重定向；样例播种在可写会话取得 `instance.lock` 之后执行。
- `test`：设置 `DESKTODO_TAURI_MODE=test` 且必须提供显式 `DESKTODO_TAURI_DATA_DIR=/path/to/test-dir`（只提供 `DESKTODO_TAURI_DATA_DIR` 时自动视为 test），不播种示例；拒绝指向 Swift `DeskTodo`/`DeskTodo-Demo` 或 Tauri `production`/`demo` 数据目录及其子目录（含 `..`/符号链接归一化与大小写差异）。
- `readonly`：设置 `DESKTODO_TAURI_MODE=readonly` 且必须提供显式 `DESKTODO_TAURI_DATA_DIR=/path/to/preview-dir`；纯只读预览不创建目录、不创建锁文件、不写文件、不备份、不迁移，也不删除原文件。
- `production`/`demo` 模式与显式 `DESKTODO_TAURI_DATA_DIR` 混用会被拒绝；所有模式都不会读写 Swift 的 `~/Library/Application Support/DeskTodo/` 真实用户数据目录。
- 阶段 2.0 当时只注册只读 `get_journal_snapshot`；阶段 2.1 起按功能切片注册带修订号校验的正式命令，未迁移页面继续占位。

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

## 跨平台阶段 2.1（主界面与快速记录）

阶段 2.1 以现有 Swift AppKit 应用为设计及功能对照，在同一个 Tauri 主窗口内迁移第一阶段界面；业务规则全部由 Rust 核心与会话处理，React 不直接读写 `journal.json`。

- **主窗口与壳层**：默认窗口尺寸与 Swift 一致为 `376×620`（最小 `320×380`），暖纸色 `#F6F4EE` 点阵背景、大号衬线日期数字、星期/月份/今日状态与钴蓝强调色；顶部一级标签「日志 / 合集 / 索引」（`⌘/Ctrl+1/2/3` 切换），页脚摘要与快捷键提示。所有页面在同一窗口内切换，不打开额外窗口。
- **日志二级导航**：日记 / 月日志 / 未来日志三个胶囊标签；月日志与未来日志本阶段显示占位页，合集与索引显示占位页，不提前迁移后续界面。
- **日记页**：标题「日记」、快速记录图例、长日期、`‹ 前一天 / 今天 / 后一天 ›`、日期选择器与当前条目数；空白日记提示。日期切换调用 Rust `shift_local_date`（含跨月/跨年/闰日校验与中文星期/长日期格式）。
- **快速记录**：`• 任务 / ○ 事件 / – 笔记` 类型选择与动态说明；任务/事件可显示「记录日期」选择器（默认当前查看日期，笔记隐藏且固定记录到当前日期）。提交的是原始输入文本，前缀符号（`•`/`○`/`–`、`- [ ] `、`o `、`#` 等规则见 Rust `parse_rapid_log`）、空白校验、空白压缩与类型判定全部在 Rust；输入框支持 macOS/Windows/Linux 中文输入法组合态（`compositionstart/end`、`isComposing`、`keyCode 229` 时 Enter 不提交），保存失败时保留草稿并显示反馈。
- **日记条目列表**：按原始顺序显示当天条目；事件在上、归属该事件的任务作为二级条目缩进显示并带强调边框，详情显示合集引用、归属事件、迁移来源/去向、旧版摘要；任务行提供「完成 / 重开」与「删除」，删除需行内二次确认（取消保留、确认删除）。
- **写保护与失败反馈**：持久化横幅显示 `title：message`，按 `canRetryMigration` 提供「重新尝试迁移」或「重新载入」；写保护或只读预览下禁用快速记录、完成/重开与删除，但日期切换和页签导航仍可用；命令失败显示红色反馈并重新读取最新快照（如过期修订号），过期提交不会写入磁盘。
- **Rust 命令层**（均通过修订号校验与 `JournalSession` 串行化/原子持久化）：
  - `get_journal_snapshot`：返回 `revision`、`today` 日期视图、`writable`、写保护与条目/合集/反思。
  - `add_rapid_entry`：解析原始文本、规范化、按页面/记录日期新增条目并返回新快照。
  - `toggle_task_completion`、`delete_entry`：按条目 ID 修改并返回新快照；无效 ID、过期修订号与写保护均拒绝且不改盘。
  - `reload_journal`、`retry_migration`：对应写保护横幅两个动作。
  - `shift_local_date`：纯 Rust 日期运算与中文星期/长日期标签。
- **全局字体缩放与外观接口预留**：`apps/desktop/src/app/appearance.ts` 提供 `--font-scale`（默认 1，范围 0.75–2.0、步进 0.05，与 Swift `FontScale` 一致）和 `data-appearance` 接口及 React Hook，页面尺寸统一使用 `rem`/CSS 变量；本阶段不新增设置面板。
- **阶段 2.1 当时未迁移（后续阶段已补齐）**：合集页、索引页、月日志、未来日志、行内编辑/迁移/计划/合集/归属事件面板与反思编辑已在阶段 2.2–2.4 完成；置顶/托盘/自定义窗口控制留待阶段 2.5 及以后；Swift 原应用保持不变。

本地开发命令：

```bash
cargo test --workspace --all-targets
swift test
.build/debug/DeskTodo --self-test
pnpm --filter desktop-sticky-note test
pnpm --filter desktop-sticky-note build
pnpm --filter desktop-sticky-note tauri:build:debug
```

阶段 2.1 已完成，其收尾修复已作为独立提交；阶段 2.2–2.6 已完成并分别独立提交（阶段 2.5 审查收尾为 `d32b09a`，阶段 2.6 为全量对照验收），阶段 3 尚未开始，不提前开发。

## 跨平台阶段 2.2（月日志与未来日志）

阶段 2.2 继续以 Swift AppKit 版本为功能和布局对照，所有页面、行内面板与状态流转仍在同一 Tauri 主窗口内完成；业务规则、日期/月份运算、批量事务与持久化全部留在 Rust 与 `JournalSession`。

- **月日志页**：标题「月日志」、图例「月历中高亮日期已有记录，点击日期可进入当天日记。」、月份标题「yyyy年M月 · 月日志」、`‹ 上个月 / 本月 / 下个月 ›`（经 Rust `get_month_calendar` 做月份偏移）；月历卡片显示周一至周日表头、前导空格、有记录日期高亮与圆点、仅反思日期浅色高亮、今日描边；点击日期在同一窗口跳转到当天日记。月份选择与草稿在页面切换后保留。
- **月日志快速记录**：快速记录面板（类型 `• / ○ / –`、无记录日期）占位「添加月日志条目…」，原始文本经 Rust 解析后写入所属月份；失败保留草稿并显示反馈。
- **月度待办与批量迁移**：显示「月志记录（N）」与「本月日记未完成任务（N）」，待办行附带「日记 yyyy-MM-dd」；非空时显示「全部迁移到下月」，调用 Rust `migrate_month_open_tasks` 的 `batch` 事务，把本月每天日记的未完成任务一次提交迁移到下月月日志，整体成功或整体回滚；失败保留列表并反馈错误。
- **未来日志页**：标题「未来日志」、图例、范围标题「yyyy年M月 – yyyy年M月」、`‹ 前六个月 / 回到本月 / 后六个月 ›`（Rust `get_future_range` 月份运算）；六张未来月份卡片，显示月份标题、条目数「N 条」或「这个月还没有安排。」；每张卡片带独立快速记录输入（占位「在 yyyy年M月 记录…」、按钮「添加到本月」），草稿按月份保存在统一界面状态层。
- **行内任务操作面板**：日记、月日志与未来日志复用行内面板（不弹独立窗口，紧贴所点条目下方）：迁移/计划/移到标题与提示、目标日期选择（默认值由 Rust `get_task_action_options` 计算：日记为后一天、月日志为下月首日、未来日志为范围首月首日）、目标月份下拉（参考月份起六个月，默认第二项）以及「迁移到所选日期/移到所选日期」「迁移到该月月日志/移到该月月日志」「迁移到该月未来日志/计划到未来日志/移到该月未来日志」与「取消」；计划隐藏日期与月日志目标。保存失败保留面板目标日期与目标月份，成功后才关闭。
- **状态流转与双向关联**：打开任务行可完成、取消、迁移、计划（未来行另有移到）；已完成任务重开、已取消任务恢复；迁移来源与目标维护 `migratedFromId`/`migratedToId` 双向链接并向目标位置新建开放任务，计划到未来时将来源标记为已计划（`<`），移到只改位置并保留 id；列表详情展示「来自 …」「已迁移到 …」。
- **阶段 2.1 收尾**：快速记录草稿/页面日期与月份/滚动位置统一由 `app/uiState.ts` 管理；所有修改命令与结果快照在同一锁边界完成；Tauri 启动先检查并迁移独立目录旧数据，启动报告与重试报告处理错误、部分失败、待迁移文件与备份；界面显示 `loadIssue`、损坏备份名、迁移报告与写保护；窗口重新激活与本地午夜刷新当前日期时保留正在浏览的历史日期，并修正历史日期记录标题；Test 模式路径校验修复符号链接与 `..` 混合绕过并增加回归测试。
- **Rust 命令与契约**：新增 `get_startup_migration_report`、`add_monthly_entry`、`add_future_entry`、`cancel_entry`、`reopen_entry`、`migrate_entry`、`move_entry`、`migrate_month_open_tasks`、`get_month_calendar`、`get_future_range`、`get_task_action_options`；全部写入命令校验 `expectedRevision`，共享契约 `MigrationReportView`/合并结果与月历/未来范围/行内目标 DTO 由 `generate_ts` 生成 TypeScript。
- **阶段边界**：合集页、合集/归属事件行内选择、索引页与反思维度已在阶段 2.3 及后续审查中补齐；其后的阶段 2.4 已补齐反思编辑、完整行内条目编辑与事件归属交互；置顶/托盘/自定义窗口控制等留待阶段 2.5 及以后，未提前开发；Swift 原应用保持不变。

## 跨平台阶段 2.3（合集与索引）

阶段 2.3 继续以 Swift `CollectionsView`、`IndexView`、`JournalInlinePalette` 为交互对照，全部界面仍在当前 Tauri 主窗口内切换，不新增独立弹窗；所有业务规则、校验、搜索与原子批量编辑都在 Rust Core / `JournalSession` 中完成。

- **阶段 2.2 审查收尾（已包含于 `a1cc4dc`）**：
  - 迁移记录链：`migratedToId` 或 `migrated` 状态视为历史迁移记录，核心拒绝再次移动、重开或迁移；双向关联（`migratedFromId`/`migratedToId`）在连续迁移中保持完整，合法未来日志任务仍可移动与恢复；前端同步隐藏不合法操作按钮；覆盖连续迁移、历史记录移动、重复迁移与跨重启恢复测试，未修改既有用户数据。
  - 部分迁移重试：快照新增 `canRetryMigration`，即使 `writable=true` 且无持久写保护，只要存在 `pendingSources` 或“迁移失败”问题就显示「重新尝试迁移」；重试继续在 `JournalSession` 同一锁范围内执行并返回快照与报告，重复重试幂等且不覆盖用户新增内容；只读预览禁止迁移写入。
  - 异步快照与日期刷新：按 `revision` 与请求序号选择最新快照，防止窗口聚焦、可见性、午夜刷新与写入乱序回退；午夜刷新失败后按有界延迟重试，并保留正在浏览的历史日期与草稿。
  - 异步滚动恢复：月日志、未来日志在异步日历/范围内容渲染并完成布局后恢复滚动位置；恢复期间忽略高度截断产生的滚动事件；在真实 Tauri WebView 中验证月志/未来志滚动位置保存与重复恢复，并确认 `scrollTop` 未被首次渲染高度截断覆盖。
- **合集管理**：支持创建、重命名、归档、恢复、删除与行内删除确认；名称空白与重复校验由 Rust `collection_name_issue` 判定，失败时保留表单与输入，未更改名称显示「内容未更改」。列表区分活动合集与「已归档」，显示颜色圆点、条目数与操作按钮；只读模式保持可查看但禁用写操作。
- **合集详情与引用**：详情支持行内快速记录（任务/事件/笔记）、条目完成/取消/重开/迁移/计划、行内标题编辑（叉/勾确认取消、回车保存、Esc 取消、点击框外保存有效修改、失败保留编辑草稿）、删除确认；被引用的日志条目显示「来自 日记/月日志/未来日志/合集」，点击「移出合集」只解除引用并保留原日志条目；合集自有条目删除合集时按原 Swift 规则移到创建当天日记且不删除记录。
- **内联合集批量编辑**：日志条目（日记、月日志、未来日志）的「合集」按钮展开行内面板，仅列出未归档合集并显示「✓」勾选状态；点击「完成」或面板外保存本次活动合集引用集合，点击「取消」丢弃尚未保存的改动；保存失败保留面板选中状态与反馈。写入通过 `update_entry_collections` 在 Rust `batch_with_snapshot` 原子事务中一次提交（单次修订号递增），无效目标整体拒绝且不产生部分引用；已归档合集的历史引用保留，不因编辑被误删。
- **索引**：`get_index` 从 Rust Core 自动汇总日记、月日志、未来日志、合集条目、日反思与月度反思，按月份与时间倒序返回；支持实时关键词搜索（标题、类型、状态、位置、归事件、旧版详情、反思正文）与搜索按钮重试；查询切换期间显示载入状态，不把旧查询结果误当作新查询匹配。结果按 `yyyy年M月（N）` 分组，点击「打开」在同一窗口跳转到对应日期日记、月份月日志、未来范围或合集详情；各页面独立草稿、合集选择状态、索引查询和滚动位置保持保留。
- **契约与测试**：新增 `create_collection`、`update_collection`、`archive_collection`、`delete_collection`、`add_collection_entry`、`update_entry`、`update_entry_collections`、`remove_entry_from_collection`、`get_index` 命令与请求/索引 DTO（`IndexTargetView` 使用 camelCase `collectionId`），经 `generate_ts` 生成并校验 TypeScript 契约；Rust 测试覆盖合集 CRUD/归档恢复/删除移动、引用原子编辑回滚、行内编辑、快速记录事件与校验、索引多来源搜索、只读拒绝写入；前端 Vitest 覆盖合集完整交互、详情草稿与行内编辑、引用面板失败重试/框外保存、索引搜索与四类目标跳转及状态保留、只读与查询切换竞态。

## 跨平台阶段 2.4（反思、完整行内编辑、快速记录合集/事件与事件归属）

阶段 2.4 继续以 Swift 日/月反思编辑器、`JournalEntryRow`、`JournalCollectionPicker`、`JournalEventPicker` 与归属事件行内面板为对照，全部界面仍在同一 Tauri 主窗口内完成；所有校验、草稿提交与关联修改都由 Rust Core / `JournalSession` 执行，沿用 JSON v1 格式，不静默转换或覆盖已有用户数据。

- **阶段 2.3 审查收尾（已包含于独立提交 `e2cdf30`）**：
  - 编辑冲突：打开条目编辑、合集引用编辑与合集重命名时记录基准 `baseRevision` 与原始字段；写入请求携带基准与原始内容，Rust 拒绝基于过期数据覆盖同字段的外部修改并返回「编辑冲突」；无关字段变化与外部颜色变化可安全合并。编辑期间外部修改或后台刷新会显示冲突提示、「重新载入」与「重试」，草稿始终保留。
  - 迁移历史保护：`update_entry` 禁止修改迁移历史来源/目标及迁移链记录的类型，允许文字编辑；删除迁移目标时解除双向链接并将原已计划来源归一为历史 `migrated` 状态，不再重新激活；核心测试与命令层跨重启回归覆盖迁移链、类型、状态与双向关联一致性，合法未来日志移动仍可编辑类型。前端同步隐藏迁移历史记录的合集/归属事件等不适用操作。
  - 合集详情操作：合集详情条目接入「合集」引用编辑面板，可将合集自有条目引用到其他活动合集并排除归属合集自身；保留已归档历史引用；「移出合集」只解除引用，「删除原始记录」二次确认永久删除，避免误删；继续通过 Rust 原子事务写入，不复制原条目。
  - 状态与滚动：`uiState.ts` 统一保存条目标题编辑草稿、合集勾选草稿、编辑冲突状态、未保存日/月反思草稿以及合集列表与每个合集详情的独立滚动位置；保存失败、切换页面或进入写保护都不丢失草稿，只有明确取消或保存成功后才清除。
- **日反思**：日记页面新增日反思编辑区（「日反思」标题、提示、正文输入框、「保存反思」「放弃草稿」），按日期分别保留未保存草稿；切换日期/页面/顶部标签不丢失草稿，返回时提示「已恢复未保存草稿」；未修改显示「内容未更改」，写保护时禁用编辑并保持「数据写保护中，无法保存反思」反馈；保存失败保留草稿并提示可重试或放弃；保存成功后同步刷新月历标记与索引。
- **月度反思**：月日志页面新增「月度反思」编辑区，包含同一 Rust 事务提交的「本月回顾」与「下月重点」两项正文；草稿按月份独立保存，跨月切换恢复并提示；保存失败保留两项草稿可重试；首次编辑草稿以当前已保存的两个字段完整内容初始化并区分未修改字段与主动清空字段，单独修改一项不会丢失另一项；普通月度反思清空两项后移除记录，含旧版周复盘 `legacyDetail` 的记录清空后仍保留空记录与原始 `legacyDetail` 不变（不删除、不改写旧版文件），编辑保存后完整保留并显示「含旧版周复盘记录，可编辑后保存」；保存后同步刷新索引。
- **完整日志条目编辑**：日记、月日志、未来日志与合集详情统一支持点击标题进入行内编辑；支持叉/勾确认取消、Enter 保存、Esc 取消、点击框外失焦保存、中文输入法组合态保护、保存失败保留草稿重试；对迁移历史记录执行与 Rust 一致的限制。
- **快速记录合集与事件**：
  - 日记、月日志、未来日志与合集详情的快速记录均提供「合集」选择器：默认「不加入合集」、仅列出活动合集、末尾「＋ 新建合集」在当前面板展开内联名称输入与「创建/取消」，创建失败保留输入与错误，成功自动选中新合集并返回选择器；合集详情排除归属合集自身。
  - 任务额外显示「归属事件」选择器：默认「不归属事件」，事件选项显示 `○ 事件文字 · 位置简称`（`M月D日`、`YYYY年M月月志`、`YYYY年M月未来志`、`合集「名称/已删除」`）；事件与笔记自动隐藏该选择器，切换回任务恢复；最终写入前由 Rust 再次校验类型、存在性与归档状态。
  - 快速记录成功反馈按 Swift 组合提示「已加入合集「…」」「已归属事件「…」」，并保留跨日记录提示。
- **任务归属事件面板**：有效任务（含带 `migratedFromId` 的迁移目标、以及无迁移链接的普通未来计划任务）提供「归属事件」与「合集」操作；只有迁移历史来源（`migratedToId` 或历史 `migrated` 状态）被排除；行内面板支持改归属、保持当前归属、取消归属与空事件提示，修改事件归属只更新事件链接而不改变迁移双向关联、任务状态或其他字段；相同归属点击作为无操作并提示，成功反馈「已归属事件「…」」/「已取消事件归属」；删除事件时 Rust 解除关联任务的事件归属但不删除任务，分组、缩进与行内详情即时更新。归属事件/合集创建与所有关联修改均由 Rust 校验并在同一 `JournalSession` 锁边界提交。
- **阶段 2.4 审查收尾（独立提交）**：
  - 月度反思单字段编辑：`uiState` 的月度草稿首次创建即复制已保存的本月回顾与下月重点，并记录 `baseRevision`、原始字段与冲突状态；未修改字段保持原值，用户主动清空字段与未修改字段可区分。
  - 反思编辑冲突：`SaveDailyReflectionRequest` / `SaveMonthlyReflectionRequest` 新增 `baseRevision` 与原始字段；Rust 命令层在锁内检测同字段外部修改并返回「编辑冲突」，不会使用最新修订号静默覆盖旧草稿；月度未修改字段与无关字段的外部修改安全合并保留；冲突时保留草稿并显示「重新载入」「重试」；保存成功或 `unchanged` 时仅清除本次提交的草稿内容，请求执行期间新增的草稿内容保留并重设基准；进入写保护或切换页面/日期/月份草稿不丢失。
  - 旧版反思资料保护：`JournalData::save_monthly_reflection` 清空字段时对含 `legacyDetail` 的记录保留空记录与原始资料，普通反思仍允许清空后删除；新增清空、重新加载与再次迁移回归，确认旧版文件和原始 `legacyDetail` 均不被改写。
  - 事件归属与合集限制：核心 `set_task_event` 与 `set_entry_collections` 仅在任务/迁移历史来源上限制，允许有效迁移目标与普通 `scheduled` 未来任务修改事件归属或合集引用；修改时保留 `migratedFromId`、`migratedToId`、状态、位置、其他字段及迁移反向链接；前端与 Rust 使用同一迁移历史来源判定。
- **验证摘要（本地 macOS 已实际执行）**：
  - Rust：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace` 全部通过；workspace 合计 103 项（`desktodo-core` 12+5、`desktodo-storage-json` 38、`desktodo-contracts` 8、`desktodo-desktop` 40）。新增回归覆盖日/月反思保存/未修改/清空/过期版本、月度单字段编辑与跨月/重启保留、日/月反思同字段冲突/重载重试/无关字段合并、`unchanged` 不覆盖外部修改、旧版月度复盘清空后保留 `legacyDetail` 并跨重新加载/再次迁移不变、快速记录合集与事件校验、迁移目标/普通计划任务可归属事件与合集引用、迁移历史来源受限、删除事件解除任务归属、编辑冲突与迁移历史限制。
  - 前端：TypeScript 检查通过，Vitest 62 项全部通过，覆盖日/月反思草稿恢复、保存失败重试、放弃草稿、旧版提示、月度首次编辑完整基准与未修改/主动清空区分、跨月/跨日草稿、保存后重启恢复、日/月反思冲突提示/重新载入/重试、请求执行期间新增草稿保留、写保护与页面切换保留草稿、完整行内编辑（月日志/未来日志/合集详情）、快速记录合集/事件选择、内联创建合集失败/成功、事件归属/取消/无操作、迁移目标与普通计划任务操作可用而迁移历史来源受限、滚动与既有阶段 2.1–2.3 回归；Vite 生产构建通过。
  - Tauri 与真实 WebView：debug 非打包构建通过；使用独立 `/tmp` 测试数据目录与 `DESKTODO_TAURI_MODE=test` 在真实 Tauri WebView 中完成冒烟，报告 `ok=true`：日反思保存、真实目录写失败（只读权限）后草稿保留并重试成功、按日期草稿恢复与放弃、月度两字段保存与按月份草稿恢复/放弃、快速记录选择设备合集及内联创建新合集、任务归属事件后嵌套分组、取消归属、删除事件后任务保留解除归属、外部修改 `journal.json` 触发编辑冲突后重新载入保留草稿并重试保存、合集列表滚动 `180→180` 与合集详情滚动 `320→320` 独立恢复、合集详情快速记录引用其他活动合集；最终检查 `journal.json` 中旧版月度复盘 `legacyDetail` 保留、日/月反思已持久化、新合集与条目引用正确、被删事件已移除且任务与冲突编辑结果正确。
  - Swift 与 CI：`swift test` 49 项通过，`.build/debug/DeskTodo --self-test` 351 项通过；Windows/Linux CI 与 macOS 结果以推送后 GitHub Actions 实际记录为准。

## 跨平台阶段 2.5（跨平台桌面系统交互）

阶段 2.5 对照原 Swift `DisplayLayout`、`AppSettings`、`WindowGeometry`、托盘/菜单/激活逻辑与跨平台架构文档实现，同时按本阶段要求把窗口尺寸与字体大小解耦：窗口可自由拖动、水平与垂直独立缩放，字体放大不会改变窗口几何，内容通过换行与必要滚动保持完整可用。业务数据仍只由 Rust Core / `JournalSession` 写入，JSON v1 格式不变。

- **窗口控制**：
  - 默认尺寸 `376×620`、最小 `320×380`（逻辑像素，固定不随字体比例放大）；原生标题栏负责拖动与系统按钮，页面顶部「窗口控制」工具条只承载置顶、外观设置与关闭按钮，不注册自定义拖动区域，因此标题栏、拖动区域和按钮不冲突。
  - `window_layout.rs` 以物理像素计算默认位置（主屏右上角，边距 28/8 逻辑像素）、显示可用工作区与 DPI 缩放；`DesktopState` 启动时按保存的 frame 恢复，匹配原显示器并夹紧到工作区，跨 DPI 时按目标显示器比例重算宽高，原位置不在任何显示器或外接显示器断开时恢复默认位置/可见区域；`ScaleFactorChanged` 与 1.5 秒显示器布局轮询都会触发重新适配。
  - 保存位置/尺寸经独立防抖线程原子写入 `settings.json`，隐藏/退出前同步刷新；恢复默认窗口大小与默认位置可从外观设置、应用菜单与托盘进入；重新打开窗口后会重新应用保存的层级与位置，避免 AppKit 在隐藏/重新激活后改写窗口 frame。
  - 几何写入以窗口管理器实际应用后的有界确认结果（坐标、尺寸与 `scaleFactor`）为准，绝不持久化未经确认的目标 frame：`confirm_geometry_with` 在 450ms 内结合 `Moved`/`Resized`/`ScaleFactorChanged` 窗口事件与 20ms 轮询等待真实几何；先读到旧值再等到变化事件时保存最终实际几何与 DPI。恢复默认大小/位置、离屏恢复、跨 DPI 适配、重新显示与屏幕变化都走同一确认；系统忽略或仅部分应用目标（例如只调整了大小时位置失败）时保留实际生效轴并提示失败轴原因，最终读回失败时保留最后确认的几何设置并明确反馈错误。
- **全局外观与字体**：
  - 根元素 `:root { font-size: calc(16px * var(--font-scale)) }` 与 `data-appearance` 统一驱动所有页面、合集详情、索引、快速记录、反思和行内面板；字体范围 75%–200%、每次 5%，提供滑块、实时百分比、预览区与「恢复默认字体（100%）」。
  - 外观模式保留「纸面 / 跟随系统 / 深色」，切换即时生效并持久化；字体设置只更新设置存储，不触碰窗口几何、置顶或日志数据。
  - 最小窗口与常用宽高在 75%/100%/150%/200% 下使用换行、顶部区域滚动与主内容独立滚动避免重叠、截断与横向溢出。
- **始终置顶**：主窗口顶部图钉按钮、托盘「始终置顶」复选项与应用内状态共享 `settings.json.pinned`；切换先调用真实窗口 `set_always_on_top`，成功后再持久化并同步图钉状态、托盘勾选和 tooltip；隐藏、重新打开或重启后仍保持，系统不支持或调用失败时不写入错误的置顶状态，界面回滚并显示反馈。
- **系统托盘与后台**：
  - Tauri 2 `tray-icon` 创建托盘/菜单栏入口，菜单包含显示窗口、隐藏窗口、始终置顶、恢复默认位置、外观设置…、恢复默认窗口大小与退出 Desk Todo；macOS 使用模板图标。
  - 点击关闭按钮、`⌘/Ctrl+W` 或关闭窗口事件只隐藏窗口（`prevent_close`），进程与日志会话继续运行；退出必须使用「退出 Desk Todo」/`⌘/Ctrl+Q`/托盘退出。Dock 重新打开（macOS `RunEvent::Reopen`）、再次启动或托盘「显示窗口」都会重新显示并聚焦主窗口。
  - 降级不把「托盘构建成功」当作唯一恢复入口：Linux 无论托盘是否创建成功，关闭窗口都最小化到任务栏；macOS/Windows 仅在托盘可用时隐藏到托盘，托盘不可用时也最小化；窗口被隐藏或最小化后，可通过任务栏/Dock、托盘「显示窗口」（可用时）或再次启动应用经单实例激活恢复，界面在托盘不可用时明确提示。托盘创建失败时 `trayAvailable=false`。
- **单实例与快捷键**：
  - `single_instance.rs`（v2）以「数据模式 + 规范化数据目录」为键，在**当前用户私有**的运行时目录（目录 0700、锁与信息文件 0600，拒绝符号链接）持有 `fs4` 文件锁并启动仅回环的激活监听；首次并发启动在运行时目录尚不存在时由 `AlreadyExists` 卷入目录类型/权限复核（拒绝普通文件、符号链接与不可访问目录；过宽权限收紧到 0700），只有合法目录进入锁竞争，仅一个主实例。运行时目录候选若与只读预览范围重合则跳过并选择安全候选。
  - 信息文件含随机 token 且原子写入，陈旧信息文件不会阻塞新主实例；每个连接由独立有界线程处理，完整单行帧（上限 256 字节）`activate <token>` 的每次读取与会话均受截止时间约束，令牌不匹配、超长、半包超时与慢回调超时均拒绝且不阻塞后续正常激活。主实例在截止时间内经主线程队列（320ms 上限）显示/取消最小化/聚焦并回传 `ActivationReport`；只有确认窗口可见且未最小化后才向第二实例返回成功并退出 0。主线程入队失败、窗口未就绪、显示/取消最小化失败或旧主实例正在退出时，第二实例在一次激活尝试总截止时间内重试恢复，超时/失败以非零退出并明确记录；平台不允许抢焦点时单独记录 `focused=false` 而不误判窗口恢复失败。主实例退出时用激活门串行化在途激活与释放清理，删除信息标记并保留锁文件。原有 `JournalSession` 与 `journal.lock` 数据保护保持不变。
  - 原生应用菜单快捷键与应用内快捷键统一处理：`1/2/3` 切换日志/合集/索引，`N` 打开并聚焦快速记录，`W` 关闭窗口（隐藏/最小化），`,` 打开外观设置，`=`/`+` 放大字体，`-` 缩小字体，`0` 恢复默认字体，`Q` 退出；macOS 显示并使用 Cmd（`⌘`），Windows/Linux 使用 Ctrl。Tauri 桌面壳中由原生应用菜单加速键独占处理，WebView `keydown` 不再重复触发（仅保留 `Escape` 关闭已打开的外观设置）；浏览器预览与 jsdom 测试保留 `keydown` 回退。输入法组合态（`isComposing`/`keyCode 229`）与未带修饰键的普通输入不拦截，字体快捷键单次只调整 5%。这些是**应用内/应用菜单快捷键**，只在应用聚焦时生效，不是操作系统级全局热键。
- **设置持久化与安全**：
  - 每个数据模式的 `settings.json` 与 `journal.json` 分离：`production`/`demo`/`test` 位于对应数据目录；`readonly` 预览把设置放到当前用户私有的只读预览设置目录，文件名由规范化预览路径哈希生成（`readonly-preview-settings-<hash>.json`），不同预览实例互不覆盖。路径隔离由左到右跟随符号链接解析的路径键与根目录安全的 `is_same_or_inside` 判定覆盖卷根、预览目录等于设置目录、全部候选被覆盖、父子目录、符号链接/路径别名与尚不存在的最终路径；设置写入以实际创建临时文件的目录与最终替换目录项校验预览范围（拒绝最终项符号链接，写入前复核规范目录与范围）；当所有安全候选路径都落在预览目录内时退化为仅内存设置（`settings_path=None`），不向预览目录写任何设置，外观修改仍在本次会话内存生效。
  - 保存窗口几何、字体比例、外观模式与置顶；写入使用同目录临时文件 + `sync_all` + 原子重命名并尽力同步目录。文件缺失、损坏、非对象或字段不合法时安全回退默认值（逐字段容忍非法兄弟字段），不会改写或影响 `journal.json`；不会因读取默认值而创建设置文件。
  - 写入失败（包括日志处于写保护时）不阻塞窗口控制与外观设置，新值先在内存生效并记录 `last_error`，状态视图携带单调递增 `revision` 与 `settingsError`；界面在外观面板和主窗口提示「设置尚未持久化」并提供「重试保存设置」（`retry_settings_save`），恢复写权限后重试可正常保存并清除错误，全程不触碰 `journal.json`。窗口几何后台保存失败或恢复时，`GeometrySaver` 在错误状态变化时发出设置变更事件，主窗口提示会即时出现/消失，无需重启或重读 `journal.json`。
  - 前端 `DesktopSettingsArbiter` 以 `revision` 裁决命令响应与 `desktop-settings-changed` 事件，忽略旧于当前权威快照的响应/事件；字体比例、外观模式与置顶的乐观修改按请求令牌分别追踪，字体与外观各自保留未确认预览值，互不覆盖，旧响应或旧失败不会清除/覆盖其他字段或最新待定操作，最新失败只回退对应字段到最后确认值并显示反馈。

### 阶段 2.5 验证摘要（本地 macOS 已实际执行）

- Rust（含审查收尾）：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace` 通过，共 **137** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 38、`desktodo-desktop` 73）；本阶段新增设置规范化/损坏回退/原子写与写失败重试（含仅内存模式、error 清除与 revision）、窗口布局/多显示器/DPI/离屏恢复与重置、几何实际读回/应用失败降级、Linux 托盘降级策略、只读预览设置哈希路径/父子与别名隔离、单实例激活/模式与目录隔离/token 校验/定长帧部分读取与超长拒绝/陈旧标记/并发启动/激活失败与退出竞态、字体步进与外观更新不改几何等回归测试。
- 前端（含审查收尾；阶段 2.6 新增 1 项长中文草稿/IME 回归后共 **78** 项）：`tsc --noEmit` 通过，Vitest **77** 项全部通过，Vite 生产构建通过；新增覆盖设置加载恢复、滑块即时预览/持久化/恢复默认/外观模式、快速连续拖动与乱序响应、连续置顶与旧失败忽略、菜单事件/响应乱序与旧 revision 忽略、保存失败保留内存值/面板和主窗口提示/重试清除错误、快捷键与输入法组合态保护、字体单次 5% 步进、Tauri 运行时禁用 WebView 重复快捷键而保留回退与 Escape、Cmd/Ctrl+N 聚焦快速记录、关闭与退出区分、图钉与托盘/命令同步及失败回滚、外观设置面板入口以及写保护下窗口/外观控件仍可用。
- Swift：原 Swift 实现未改动，`swift test` **49** 项与 `.build/debug/DeskTodo --self-test` **351** 项继续通过。
- Tauri 构建：`pnpm tauri:build:debug` 通过（非打包 debug 构建）。
- 真实窗口验证（独立 `/tmp/desktodo-25-smoke` 数据目录、`DESKTODO_TAURI_MODE=test`、真实 Tauri WebView 与真实 `journal.json`/`settings.json`）：
  - 字体 75%/100%/150%/200% × 默认 `376×620`、最小 `320×380`、宽 `760×508`、高 `400×768` 四种窗口：无横向溢出、无按钮裁切/重叠、无控件越界；顶部区域与外观设置面板、主滚动区按需滚动；同时检查四档字体真实窗口截图。
  - 保存 frame 精确恢复；恢复默认位置回到主屏右上角，恢复默认大小回到 `376×620`；离屏保存位置自动回到主屏默认位置；1x 保存 frame 在 2x 显示器重算为 `800×1300`；第二显示器保存位置恢复并在该显示器上执行恢复位置/大小。
  - 当前阶段（阶段 2.2–2.5 当时验收）关闭按钮与 `⌘W` 隐藏窗口后，通过应用包 LaunchServices 重新打开两次均显示并聚焦（进程数保持 1），保留原位置、大小、置顶与外观；阶段 2.6 当前代码改为关闭按钮两次隐藏后 LaunchServices 重新打开均显示并聚焦，原位置/大小/置顶/外观保留，重复启动第二个进程约 0.25 秒退出并激活隐藏窗口且 frame 不再漂移；原生菜单 `⌘W` 物理按键因辅助功能授权限制待人工验收。
  - 损坏设置文件启动后回退默认值且 `journal.json` SHA-256 不变；通过滑块与真实命令验证字体/外观/图钉/重置在日志写保护下仍可用，`journal.json` 哈希不变；恢复写权限后新值可写入并在重启后恢复（150%、深色、置顶、位置尺寸保持）。
  - 审查收尾真实窗口冒烟（`review25` 阶段，同一独立测试目录）：Tauri 运行时内派发 `, = - 0 n w q 1 2 3` DOM `keydown` 后无对话框、无切页、无隐藏/退出、设置 revision 不变；打开外观面板拖动到 150% 并令数据目录只读后，界面即时显示 150% 且面板/主窗口先后显示「设置尚未持久化」与重试按钮，`desktop` 视图 `revision=1`、`settingsError` 含 `Permission denied`，磁盘 `settings.json` 保持旧值 125%，`journal.json` SHA-256 不变；恢复目录权限后点击「重试保存设置」，错误清除、`settings.json` 写入 150%，`journal.json` 哈希仍不变；快速双击置顶两次后状态回到原值且窗口层级一致；重启后从 `settings.json` 恢复 150%、深色、置顶。
  - 限制与待验收：本机辅助功能授权未开启，无法自动点击菜单栏托盘菜单项（已确认 `trayAvailable=true`、托盘构建成功；托盘菜单项处理与界面/置顶同步由命令、事件及单元/前端测试覆盖，真实鼠标点击仍待人工验收）；无法物理断开外接显示器，改以离屏 frame 恢复、跨 DPI 帧恢复与布局单元测试验证；Windows/Linux 真实桌面交互与 Apple Silicon 运行器待 CI/人工验收，未预先标记通过。

## 跨平台阶段 2.6（全量对照验收）

阶段 2.6 不新增业务范围：保持 JSON v1 业务格式不变、保留 Swift 原实现、不修改 `main`、不接触真实 Swift 用户数据、不发布安装包、不开发移动端、不引入 SQLite/云同步/账户系统、不恢复番茄钟等新业务功能、不引入新依赖。所有测试仅使用 `fixtures/` 或独立临时目录（`/tmp/desktodo-25-smoke/data`、`/tmp/desktodo-26-fixture` 与 Rust 测试内 `tempfile` 临时目录）。阶段 2.6 真实窗口验收工作目录为独立临时 harness `/tmp/desktodo-25-smoke`（不纳入仓库）；自动化测试运行地址为本地仓库根目录与 GitHub Actions `https://github.com/Edgar1115/my_notebook/actions/workflows/ci.yml`。

### 发现并修复的问题

- **最小窗口 200% 字体月历裁切**：`320×380` 窗口 200% 字体时 7 列月历日期按钮两位数字宽度超出 2px；在 `max-width: 360px` 下压缩月历内边距、取消列间距并移除日期按钮左右内边距后，所有圆角/滚动条组合下日期完整显示。
- **最小窗口高字体快速记录不可用**：175%–200% 字体下未来日志卡片输入框被“添加到本月”按钮压到 11px，合集/归属事件选择器选中文本溢出；`.rapid-input-bar` 允许换行、输入框使用可换行 flex 基准并让提交按钮右对齐，`.rapid-picker` 允许换行且 `.rapid-select` 使用 `8rem` 基准，窄宽度时选择器落到下一行并完整显示。
- **极端高度下设置错误横幅不可达**：最小窗口 200% 字体同时存在迁移提示和设置错误时，`.app-shell { overflow: hidden }` 会把设置错误横幅及“重试保存设置”按钮裁出视口；改为 `overflow-x: hidden; overflow-y: auto`，`.notice` 高度上限改为 `min(8.5rem, 30vh)`，外层可滚动到完整横幅与重试按钮。
- **托盘置顶失败回滚**：托盘“始终置顶”调用真实窗口失败时重新同步托盘勾选为当前设置并广播设置事件，避免原生勾选与真实状态不一致。
- **回归测试补充**：新增前端测试覆盖长中文快速记录草稿跨月日志/日记切换保留、行内编辑自动聚焦与中文输入法组合态回车保护；Vitest 由 77 增至 **78** 项。

### 阶段 2.6 审查收尾（四项 P1 与 P2）

本轮保持 JSON v1 格式、Swift 原实现、现有业务写保护与真实用户数据不变，不引入新依赖。修复提交位于 `codex/cross-platform-ui`，详见下方自动化、真实窗口与三平台 CI 记录。

- **P1-1 只读预览全预览目录零写入**（`adapters/paths.rs`、`settings.rs`、`single_instance.rs`、`desktop.rs`）：路径解析改为左到右跟随符号链接并可处理缺失最终项、卷根与根目录；`directory_path_is_outside_preview` / `settings_path_is_outside_preview` 使用根目录安全的父子/重合/别名判定。`SettingsStore::load_scoped` 只接受安全候选路径，写入前按实际临时文件目录、规范目录及最终替换项目录项校验预览范围并拒绝最终项符号链接；`DataPlan::preview_scope` 传给设置与单实例运行时目录选择，运行时目录候选与预览重合时自动改用安全候选，不向预览树写任何文件。回归：`readonly_settings_path_selection_handles_roots_same_dir_all_covered_aliases_and_missing_paths`、`scoped_store_persists_safe_path_after_restart_and_stays_memory_only_inside_preview`、`settings_symlink_path_is_preserved_for_scoped_and_unscoped_stores`、`settings_write_checks_actual_temp_directory_and_final_entry_not_preview`、`readonly_preview_desktop_state_never_writes_inside_preview_tree`、`preview_overlap_rejects_runtime_writes_and_selects_safe_candidate`。
- **P1-2 重复启动成功必须对应主窗口恢复**（`single_instance.rs`、`desktop.rs`、`lib.rs`）：激活结果改为 `ActivationReport`，主实例经主线程队列（320ms 上限）执行 `show_main_window_checked`，依次取消最小化/显示/可见性复核/重新应用置顶与几何，只有窗口可见且未最小化才返回成功；应用菜单/托盘/重复启动共用该链。激活尝试有总截止时间，入队失败、窗口未就绪、显示/取消最小化失败或旧主实例退出时在截止时间内重试，失败由副实例以非零退出并记录；`focused` 单独记录以兼容平台不允许抢焦点。退出通过激活门与在途激活串行化，退出/`RunEvent::Exit` 释放实例守卫并删除信息标记。回归：`activation_requires_confirmed_visible_window_for_hidden_minimized_and_failures`、`activation_retries_injected_failures_until_reachable_and_reports_bounded_failure`、`exit_during_inflight_activation_hands_off_lock_and_cleans_markers`、`partial_frame_timeout_and_slow_activation_do_not_block_later_activation`。
- **P1-3 首次并发启动正常进入单实例选举**（`secure_fs.rs`、`single_instance.rs`）：`ensure_private_dir` 在 `AlreadyExists` 后重新检查目录类型与权限：普通文件/符号链接/非目录明确拒绝，所有者无访问权限（如 000）拒绝，过宽权限（如 0755）收紧到 0700 后复核；合法已有目录继续锁竞争，不再因首次创建竞争提前失败。回归：`runtime_directory_race_without_existing_dir_elects_one_primary_repeatedly`（5 轮 × 6 并发）、`only_valid_existing_runtime_directories_enter_lock_contention`。
- **P1-4 窗口重置等待实际几何结果**（`desktop.rs`）：重置大小/位置、重新显示与屏幕变化统一走 `apply_and_confirm_rect` / `confirm_geometry_with`：450ms 内结合 `Moved`/`Resized`/`ScaleFactorChanged` 条件变量通知与 20ms 轮询读取真实几何，等待窗口管理器异步应用；仅保存有效最终实际 frame。部分应用时保留生效轴的实际值并报告失败轴；窗口管理器始终不应用请求或最终读回无效时明确报错，读回无效保留最后确认设置。回归：`geometry_confirmation_waits_for_delayed_actual_size_position_and_dpi`、`geometry_confirmation_reports_unapplied_request_and_partial_success`、`geometry_final_readback_failure_preserves_last_confirmed_settings_frame`。
- **P2 设置保存反馈**（`desktop.rs`、`App.test.tsx`）：`GeometrySaver` 仅在后台保存错误状态变化时通过通知器发出设置变更事件；失败/恢复横幅即时显示与消失，重启读取最终保存值，`journal.json` SHA-256 不变。测试：`background_geometry_save_failure_and_recovery_notify_frontend_and_persist`、前端 `shows and clears the persistence banner from background geometry failure/recovery events without touching the journal`。
- **P2 字体/外观交叉乱序**（`app/desktopSettingsOrder.ts`、`App.test.tsx`）：`DesktopSettingsArbiter` 以独立 `pendingFontScale` 与 `pendingAppearance` 令牌管理未确认预览；字体未返回时切换主题、主题未返回时切换字体、乱序成功与单字段失败均只影响对应字段，同字段快速修改仍以最新值为准。新增 5 项前端测试（其中 4 项覆盖交叉字段/乱序/单字段失败，另 1 项覆盖后台保存横幅）。
- **P2 单实例通信与激活时限**（`single_instance.rs`）：完整帧读取按剩余截止时间限时，每个连接独立线程并受连接截止时间约束；激活回调线程与等待设置独立上限，整个激活尝试有明确总时限；保留半包、超长帧与退出交接测试，并验证半包超时/慢激活超时后后续正常激活仍成功。
- **P2 布局验收记录**（`smoke.js` 仅在 `/tmp` harness，文档）：修复设置错误对话框与主窗口错误横幅仅在 200% 字体审计的问题，改为 4 种窗口尺寸 × 6 档字体 × 13 个状态（含两类设置错误状态）= **312 次审计，0 项问题**；重新运行四份 `report26-ui26layout-*.json` 确认。
- **阶段 2.6 审查收尾自动化**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace` 通过，Rust **153** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 38、`desktodo-desktop` 89）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建、`pnpm --filter desktop-sticky-note tauri:build:debug` 通过；Swift 原实现未改动，`swift test` 49 项与 `.build/debug/DeskTodo --self-test` 351 项继续通过。

### 阶段 2.6 第二轮收尾（三项 P1）

本轮以 `f310bf5` 为基线，只收尾 P1-1、P1-2、P1-4；保持 JSON v1 业务格式、Swift 原实现、现有业务写入保护、真实 Swift 用户数据与 `main` 不变，不引入新依赖。真实窗口验证使用 `/tmp/desktodo-25-smoke` harness 与独立临时目录 `/tmp/desktodo-27/*`（均不纳入仓库）。

- **P1-1 没有安全运行目录时只读预览安全降级**（`single_instance.rs`、`lib.rs`、`desktop.rs`、`adapters/paths.rs`、`settings.rs`）：`Claim` 新增 `SkippedPreview`；`select_runtime_dir_from` 在预览范围内找不到安全运行目录时返回 `None`，`claim_from_candidates_with_timing` 将其转为 `SkippedPreview`，仅只读预览可跳过磁盘注册并继续打开；生产/Demo/Test 仍必须成功取得运行锁。统一启动入口 `startup_with` 供 `run` 与测试共用，`guard=None` 时 `DesktopState` 独立维护退出状态。设置路径继续独立选择：存在预览树外安全路径时保存到该路径并在重启恢复；所有设置候选均被覆盖时仅在内存生效。回归：`startup_preview_skips_disk_runtime_when_scope_covers_all_candidates_and_keeps_tree_untouched`、`startup_preview_with_covered_runtime_candidates_persists_outside_safe_settings`、更新后的 `preview_overlap_rejects_runtime_writes_and_selects_safe_candidate`，以及既有卷根/别名/符号链接/缺失路径判定测试。
- **P1-2 退出交接同时协调运行锁、日记锁与激活回执**（`session.rs`、`session_safety.rs`、`single_instance.rs`、`lib.rs`、`desktop.rs`）：`JournalSession::open_with_instance_wait` 以 20ms 间隔在给定时限内重试 `instance.lock`（等待期间不持锁，保持单写者），`lib.rs` 启动在取得运行锁后以 `STARTUP_JOURNAL_LOCK_WAIT=3s` 等待旧实例释放日记锁，超时报明确错误。`InstanceGuard` 新增短锁 `response_gate` 与共享 `stop` 标志，`begin_exit` 在门内记录退出；实际写 `ok` 回执前再次在门内检查退出状态，退出先到则回执改为 `denied`，次实例继续等待接手成为主实例；成功回执仍只在旧窗口已确认恢复可见后发送。退出后清理实例信息 `.json`，锁文件保留但可被后续实例取得；次实例失败经 `secondary_exit_status` 映射为退出码 1。回归：`open_with_instance_wait_handoff_waits_for_release_without_dual_writers`、`exit_handoff_processes_coordinate_runtime_lock_journal_lock_and_ack_cleanup`（真实双进程，旧实例持有 `JournalSession`，运行锁已释放而日记锁未释放时次实例等待接手，全程单写者、日志字节不变、退出后清理）、`exit_begun_after_confirmation_before_ack_denies_and_secondary_takes_over`、`exit_begun_before_ack_denies_activation_and_secondary_becomes_primary`、`continuous_secondary_failure_maps_to_nonzero_exit_status`。
- **P1-4 Linux 几何确认期间保持 UI 事件循环可运行**（`desktop.rs`、`commands/desktop.rs`）：`GeometryConfirmation` 与 `ActualReadbackConfirmation` 改为非阻塞 `poll` 状态机，每次 `poll` 至多读回一次并返回 Pending 等待或最终结果，不自行休眠/等待条件变量；后台 worker `confirm_geometry_on_worker`/`apply_and_confirm_rect_locked` 驱动确认并经 `DesktopState.geometry_event` 接收窗口事件通知。重置大小/位置命令改为 async 并通过 `tauri::async_runtime::spawn_blocking` 在阻塞线程池执行；`spawn_reset_window_size`/`spawn_reset_window_position` 供外观面板、原生菜单与托盘共用同一后台逻辑；启动恢复、重新显示、显示器变化与窗口可见性修复也改为后台 worker 执行，`persist_actual_window_frame` 仅非阻塞入队。部分应用反馈失败轴并保留生效几何，最终读回失败保留上次确认值。回归：`geometry_confirmation_polls_without_blocking_ui_loop_and_persists_delayed_actual_frame`、`geometry_confirmation_partial_unapplied_and_final_failure_persist_consistent_settings`、`actual_readback_confirmation_polls_without_blocking_and_reports_timeout`。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **164** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 99；0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；`pnpm --filter desktop-sticky-note tauri:build:debug` 通过；Swift 原实现未改动，`swift test` 49 项与 `.build/debug/DeskTodo --self-test` 351 项通过。
- **本轮真实窗口回归（本地 macOS Apple Silicon，独立临时目录）**：P1-1 全候选覆盖预览树（含候选 runtime/readonly-settings、符号链接与树外目标）`review26_preview` 启动正常、字体 1.25/深色生效、重置命令无错误，退出后树快照 14 项完全一致（路径/哈希/权限/符号链接目标及树外目标不变）；运行候选全覆盖但设置安全路径在树外的预览经 `review26_preview` + `review26_preview_restart` 写入树外 `readonly-preview-settings-*.json` 并恢复 1.25/深色与实际 frame，预览树快照 9 项两次均不变。P1-2 `duplicate_primary` 隐藏后次进程退出 0、主窗口恢复可见、frame 保持、退出后运行锁可取得且信息 `.json` 清理、日志 SHA-256 不变；`review27_duplicate_batch` 连续 3 轮隐藏→重复启动，每轮约 250–305ms 退出 0 且窗口恢复、最终单实例；退出后立即启动新进程退出 0 且可见，实例信息清理、`instance.lock`/`journal.lock`/运行锁均可取得、日志字节不变；受控“持续拒绝激活”真实进程约 3.26s 退出码 1（收到 138 次激活尝试）。P1-4 `review26_reset`、`review27_ui_reset`（外观设置对话框“恢复默认窗口大小/恢复默认位置”按钮，预置 `700×900 @ (1500,300)` 重置为 `752×1240 @ (3032,116)`，返回视图与 `settings.json`/实际窗口一致，无错误反馈）、`review26_error_banner`（数据目录只读时重置大小 `revision=1`、横幅显示 `Permission denied (os error 13)`；恢复后重置位置 `revision=2`、横幅消失、磁盘实际 frame 更新）及 `review26_after_error` 重启恢复均通过。
- **已执行平台范围**：仅本地 macOS Apple Silicon（macOS 26.7.2，真实 Tauri WebView，独立临时目录与 `fixtures/`）；macOS Intel、Windows、Linux 真实桌面与三平台 CI 以推送后记录为准。本机无辅助功能/屏幕事件授权（`AXIsProcessTrusted=false`），真实鼠标键盘与物理托盘/菜单/热插拔项仍标「未执行」，可执行步骤见下方「待实机验收记录与可执行步骤」与各平台人工清单。

#### 第二轮实机验收清单与可执行步骤

| 平台 / 桌面环境 | 验收项 | 结果 | 证据或执行要点 |
| --- | --- | --- | --- |
| macOS Apple Silicon / macOS 26.7.2 桌面 | 隐藏后重复启动（脚本化关闭按钮） | **通过** | `/tmp/desktodo-27/p1_2_duplicate*`：退出码 0、窗口恢复、frame 保持、单实例 |
| macOS Apple Silicon / 同上 | 真实鼠标点击关闭/最小化后经 Dock 或再次启动恢复；托盘点击；物理 `⌘` 快捷键；跨物理 DPI 拖动；显示器物理热插拔 | **未执行** | 本机 `AXIsProcessTrusted=false`、`CGPreflightPostEventAccess=false`；自动化由 `duplicate_primary`、`review27_duplicate_batch` 与 Rust/前端测试覆盖，人工步骤见下 |
| macOS Intel / Intel 真机桌面会话 | 隐藏/最小化后经 Dock 或再次启动、托盘点击、物理快捷键、跨 DPI 拖动、显示器热插拔、退出交接（含 `review27` 脚本化流程） | **未执行** | 本机仅 Apple Silicon；CI `macos-15-intel` 只作自动化/构建证据，不作真机验收 |
| Windows 10/11 桌面（WebView2，普通账户） | 关闭/最小化/退出交接与重复启动；运行目录与 `.lock`/`.json` 标记 ACL；路径别名；文件替换失败行为 | **未执行** | 无 Windows 真机；后三项为正式分发门槛，CI `windows-latest` 仅作自动化/构建证据，人工/脚本步骤见下 |
| Linux 图形桌面会话（GNOME/KDE 等 X11/Wayland，含无托盘环境） | 外观面板与原生菜单“恢复默认窗口大小/恢复默认位置”；有/无托盘关闭、任务栏恢复、重复启动；原生快捷键、中文输入法、多显示器 | **未执行** | 无 Linux 桌面会话；CI `ubuntu-latest` 仅作自动化/构建证据；步骤见下 |

1. **macOS（Apple Silicon/Intel）实机**：`pnpm install --frozen-lockfile && pnpm --filter desktop-sticky-note tauri:build:debug`。以独立目录运行 `HOME=/tmp/desktodo-manual/home TMPDIR=/tmp/desktodo-manual/tmp DESKTODO_TAURI_MODE=test DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-manual/data ./target/debug/desktodo-desktop`。逐项验证：① 真实鼠标点标题栏关闭按钮，确认隐藏；点 Dock 图标或再次运行同一命令，确认主窗口恢复且第二次启动进程退出码 0；② 真实鼠标点最小化，再从 Dock/任务栏或重复启动恢复；③ 点托盘图标逐项点击显示/隐藏/置顶/恢复默认位置/恢复默认窗口大小/外观设置/退出；④ 物理 `⌘W` 隐藏后恢复，`⌘1/2/3/N/,/=/−/0/Q`；⑤ 在 2x 与 1x 显示器间物理拖动窗口并确认保存/重启后落在正确 DPI 显示器，外接显示器热插拔后窗口仍可见；⑥ 退出应用后立即重新启动，确认只有一个实例、日志不变且在 3 秒内可见；⑦ 退出后检查 `runtime/*.json` 已删除、`runtime/*.lock` 仍存在但可被下一个实例取得。
2. **Windows（PowerShell，普通账户）**：`pnpm install --frozen-lockfile; pnpm --filter desktop-sticky-note tauri:build:debug`；设置 `$env:DESKTODO_TAURI_MODE='test'; $env:DESKTODO_TAURI_DATA_DIR="$env:TEMP\desktodo-manual-data"` 运行 `target\debug\desktodo-desktop.exe`。验证：① 关闭/最小化/退出交接与重复启动（含退出后立即启动、持续激活失败应以非零退出）；② 以 `icacls "$env:LOCALAPPDATA\DeskTodoTauri" /T /Q` 检查普通账户下 runtime 目录与 `.lock`/`.json` 标记仅当前用户可访问（拒绝符号链接/替换为链接）；③ 用 junction/别名路径指向同一数据目录启动，确认实例键与设置路径判定一致且不绕过写入保护；④ 在 `settings.json`/日志被外部进程占用或目标为只读时触发保存失败，确认明确反馈且不改写日志；后三项为 Windows 正式分发门槛。
3. **Linux 图形桌面（X11/Wayland；GNOME/KDE 等，另测无托盘会话）**：`pnpm install --frozen-lockfile && pnpm --filter desktop-sticky-note tauri:build:debug`；`HOME=/tmp/desktodo-manual/home TMPDIR=/tmp/desktodo-manual/tmp DESKTODO_TAURI_MODE=test DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-manual/data ./target/debug/desktodo-desktop`。验证：① 打开外观设置面板点击“恢复默认窗口大小”“恢复默认位置”，观察窗口变化与提示一致；从原生菜单（以及托盘菜单）执行同名恢复项；重启确认恢复已确认几何与设置；若桌面限制设置位置，记录实际行为并确认窗口仍在可达工作区；② 有托盘与无托盘桌面分别点击关闭/最小化，确认从任务栏或托盘恢复、重复启动能激活或接手；③ 验证 `Ctrl` 原生菜单快捷键、中文输入法在快速记录/行内编辑中的组合态不误提交，以及多显示器/跨 DPI 移动与拔插；④ 退出后立即启动并检查运行锁、日记锁与实例信息清理。
4. **受控交接/无安全运行目录自动化步骤（三平台）**：`cargo test --workspace --all-targets` 覆盖 `exit_handoff_processes_coordinate_runtime_lock_journal_lock_and_ack_cleanup`（真实双进程）与 `startup_preview_*`；真实窗口按 `docs/cross-platform-architecture.md` 6.2.4 与 harness `review26_preview`/`review26_preview_restart`、`review27_duplicate_batch`、`review27_ui_reset` 复现；所有操作使用独立临时目录，不接触真实数据。

### 阶段 2.6 第三轮收尾（两项 P1）

本轮以 `codex/cross-platform-ui` 的 `90232b4` 为基线，只处理 P1-1、P1-2；保持 JSON v1 业务格式、Swift 原实现、真实 Swift 用户数据、当前 `main`、阶段 3/打包/发布不变，不引入新依赖。真实窗口与目录验证使用 `/tmp/desktodo-25-smoke` harness（不纳入仓库）与独立临时目录 `/tmp/desktodo-29-final/*`，仅使用 `fixtures/` 与测试生成文件。

- **P1-1 只读预览在创建主 WebView 前确定存储策略**（`tauri.conf.json`、`adapters/paths.rs`、`lib.rs`、`desktop.rs`）：主窗口配置保留 label/尺寸/最小尺寸/可见性并新增 `"create": false`，由 `.setup` 在创建任何 WebView 前先解析 `DataPlan`、预览范围与 `resolve_webview_storage_plan`。可写模式（生产/Demo/Test）继续使用 `Default`；只读预览在 Windows/Linux 依次检查平台默认目录、用户私有目录下 `webview-readonly/preview-<scope-hash>`、临时目录下同名候选，使用 `path_key`（跟随符号链接与目录别名）做候选与预览根的双向互不包含判定，且最终项为符号链接时必须指向已有目录；缺失默认目录不会创建，已存在、别名落入或被预览祖先包含的候选均拒绝。首个安全候选以 `WebViewStoragePlan::Explicit { data_directory, incognito: true }` 创建，Windows/Linux 不把 WebView2 默认目录落入预览树；macOS 使用 `IncognitoDefault`（`WKWebsiteDataStore.nonPersistentDataStore`，零磁盘）。所有候选均不安全时在创建窗口、单实例注册、设置或运行目录写入前返回明确错误「只读预览无法安全创建 WebView…」。WebView、设置与单实例运行目录分别判定：运行候选全部被预览覆盖时仍可凭安全 WebView 方案打开预览，设置继续选择树外安全路径并在重启恢复，或被全覆盖时仅内存生效。回归：`readonly_webview_storage_selects_safe_directory_when_default_is_inside_preview`、`readonly_webview_storage_rejects_existing_and_aliased_paths_inside_preview`、`readonly_webview_storage_fails_before_creating_when_every_candidate_is_covered`、`readonly_webview_storage_uses_verified_platform_policy_and_writable_keeps_default`、`startup_preview_without_safe_webview_storage_fails_before_preview_writes` 及扩展的 `startup_preview_skips_disk_runtime_when_scope_covers_all_candidates_and_keeps_tree_untouched`、`startup_preview_with_covered_runtime_candidates_persists_outside_safe_settings`。
- **P1-2 离屏窗口实际可达后才向次实例回执**（`desktop.rs`、`lib.rs`、`single_instance.rs`）：激活拆为主线程快速阶段 `ActivationStart::{Ready, Pending}` 与后台恢复确认。打开显示前记录一次预显示 frame；调用 `is_visible`/`is_minimized`/`show` 后，`decide_post_show_activation` 对屏内可达的预显示 frame 保留快速路径（平台重新显示把窗口挪动时仅把该可达目标异步恢复，同一 frame/DPI 不写设置，DPI 变化保存实际读回）；预显示坐标为过期离屏坐标时绝不重投，若 OS 已把窗口自动移入有效工作区则采纳并保存实际几何；仍不可达时只选一个恢复目标交给 `confirm_activation_recovery` 后台 worker，在主线程之外有界等待（`ACTIVATION_RECOVERY_TIMEOUT=600ms`）可见、未最小化、实际读回的几何与当前显示器可用工作区重叠后才返回成功，并保存实际读回的 frame 与 DPI；窗口可见但持续离屏、不可见、最小化、无工作区或读几何失败均在期限内返回明确错误。每次恢复/几何操作递增 `geometry_generation`，旧目标等待期间或落盘前被新代次/退出取代即取消且不覆盖已确认可达位置；`activation_recovery_active` 防止 `Focused(true)` 在恢复期间另起竞态；焦点失败仍单独记录为 `focused=false`。单实例 `DEFAULT_CLAIM_TIMING` 调整为总时限 3s、每次尝试 1.2s、socket 1.1s，`lib.rs` 激活等待设主线程 320ms、恢复结果 900ms，保留既有退出状态、回执门控与运行锁/日记锁交接。回归：`activation_post_show_restores_onscreen_geometry_and_accepts_actual_os_moves`、`activation_recovery_waits_for_delayed_actual_work_area_frame`、`activation_recovery_fails_in_deadline_when_window_stays_offscreen`、`activation_recovery_persists_actual_os_moved_frame_and_dpi_not_stale_target`、`activation_recovery_aborts_during_exit_and_generation_cancels_stale_tasks`，以及既有隐藏/最小化/失败与退出交接测试。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **174** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 109；0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。
- **本轮真实窗口与目录回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录）**：
  - P1-1 `p1_1_absent_default`：预览树包含初始不存在的默认 WebView 数据目录 `home/Library/Application Support/com.desktodo.tauri` 与全部运行/设置候选；`review26_preview` 正常打开、字体 1.25/深色生效、restart 恢复内存外默认值，树 6 项 before/after 完全一致（权限/哈希/符号链接目标），默认目录始终未创建，日志输出「只读预览 WebView 使用非持久化存储」；`p1_1_existing_default` 预先创建空默认目录，启动/重启两阶段树 7 项均不变且目录仍为空；`p1_1_alias_default` 通过 `alias-home` 符号链接目录别名将默认目录落入预览范围，树 7 项两阶段均不变、默认目录未创建、别名目标不变；`p1_1_safe_settings` 覆盖全部运行候选且设置安全路径在预览树外，写入 `readonly-preview-settings-15d76ea17df477c2.json`，重启恢复 1.25/深色/frame `(3032,116,752,1240,@2)`，预览树 6 项两次不变且树外目标哈希/权限不变。
  - P1-2 `p1_2_duplicate` / `p1_2_duplicate_warm`：隐藏后重复启动次进程退出码 0（首次冷启动 1343ms、热态 268ms），主窗口从隐藏恢复可见，实际 `outer=(3032,116)`、`inner=752×1240`、`desktop.frame` 不变、`revision=1`，日志为空；`p1_2_duplicate_batch` 连续 3 轮隐藏→重复启动，每轮 550/412/307ms 退出 0、位置保持 `(3032,116)`、`revision=1`、最终单实例；`p1_2_exit_restart` 退出后立即启动 A/B 均退出 0 且可见，退出后 `instance.lock`/`journal.lock` 可取得、仅保留解锁的运行锁文件、实例 `.json` 已清理、日志为空；受控拒绝激活真实进程约 3321ms 退出码 1（140 次合法激活帧，stderr 为「DeskTodo 已有实例正在运行，但未能确认主窗口已恢复」）。正常可写模式：`writable_production`、`writable_demo` 新目录启动可见且无错误，数据/lock 分别落在 `Application Support/com.desktodo.tauri` 与 `-demo` 及运行锁目录，`test` 模式（重复/退出重启）数据与锁保持在 `DESKTODO_TAURI_DATA_DIR`。
  - **未执行/限制**：macOS 真实鼠标关闭/最小化与托盘/物理快捷键/跨 DPI 拖动/物理热插拔/副屏拔插仍因本机 `AXIsProcessTrusted=false`、`CGPreflightPostEventAccess=false` 无法自动执行（曾尝试用 WebView `window.minimize` 触发真实最小化，但应用能力 `core:default` 不授予 `core:window:allow-minimize`，属预期安全限制；最小化路径由 Rust 隐藏/最小化测试与 `review27_duplicate_batch` 的隐藏关闭路径覆盖，人工步骤见下）。Windows 普通账户 WebView2 默认目录落入临时预览树零写入、ACL/路径别名/文件替换，Linux WebKitGTK 默认目录零写入及拟支持桌面会话外观面板/原生菜单/无托盘任务栏/最小化与离屏重复启动，macOS Intel 独立真机（副屏断开、跨 DPI、Dock/托盘/物理快捷键）均为 **未执行**；CI 三平台仅作自动化/构建证据，正式分发前须按下方步骤完成实机验收。
- **待实机验收步骤补充（接第二轮步骤）**：Windows 普通账户将 `HOME/APPDATA/LOCALAPPDATA` 指向独立临时树（或按测试目录约定构造包含 `%LOCALAPPDATA%\com.desktodo.tauri`、运行目录与设置候选的预览树），以 `DESKTODO_TAURI_MODE=readonly` 正常入口启动并调整外观/关闭/重启，比对树快照与默认目录是否存在，再验证 ACL/junction/别名/文件替换边界；Linux 桌面会话同样构造包含 `~/.local/share/com.desktodo.tauri` 与 `XDG_DATA_HOME`/运行目录的预览树，完成 WebKitGTK 零写入与外观面板/原生菜单重置、无托盘任务栏最小化恢复、最小化和离屏后重复启动；两台平台均用 `DESKTODO_TAURI_MODE=test` 做生产/Demo/Test 可写启动回归。macOS Intel 按第一/二轮步骤执行并独立记录副屏断开重启、跨 DPI 拖动、Dock/托盘/物理快捷键与退出交接。

### 阶段 2.6 第四轮收尾（两项 P1）

本轮以 `codex/cross-platform-ui` 的 `a0109ba8142f644f94789de09b54eade4a5babad` 为基线，只处理 P1-1、P1-2；保持 JSON v1 业务格式、Swift 原实现、真实 Swift 用户数据、当前 `main`、阶段 3/打包/发布不变，不引入新的 Rust/Cargo 依赖。所有验证使用 `fixtures/`、`/tmp/desktodo-25-smoke` harness（不纳入仓库）与独立临时目录 `/tmp/desktodo-31-final/*`。

- **P1-1 Windows 只读预览校验 WebView2 实际生效的数据目录**（`adapters/paths.rs`、`lib.rs`）：`WebViewPlatform` 拆分为 `Windows`/`Linux`/`MacOs`（`CURRENT_WEBVIEW_PLATFORM` 按目标平台判定）；生产、Demo、Test 可写模式仍返回 `Default`，Linux 保持现有候选选择，macOS 保持 `IncognitoDefault`（nonPersistent），不修改用户环境变量或注册表策略。Windows 只读预览在创建 WebView2 前通过 `WindowsWebView2OverrideSource` 按 Microsoft Runtime 优先级解析最终生效用户数据目录：先检查 5 个覆盖环境变量（`WEBVIEW2_USER_DATA_FOLDER` 为最终目录，其它任一非空覆盖变量存在时不再查询注册表）；否则按注册表 `HKLM` 后 `HKCU`、`Application User Model ID` 后编译代码名（当前 exe 文件名）查询 `Software\Policies\Microsoft\Edge\WebView2\UserDataFolder`，不使用 `\*` 通配值。相对路径按 exe 目录解析，drive-relative/root-relative/空值/无法读取/无 exe 名称/非受支持类型都视为无法确认并拒绝建窗；路径比较沿用卷根、大小写、长路径/UNC 别名、`.`/`..` 与双向包含检查。安全覆盖路径作为 `WebViewStoragePlan::Explicit { data_directory, incognito: true }` 直接交给 WebView2，日志显示生效路径；覆盖路径直接或经别名/父目录落入预览树或无法确认时，在 `create_main_window` 前返回明确错误「只读预览无法安全创建 WebView：WebView2 实际生效的数据目录位于预览范围内或不可用…」，不创建 WebView2、不写预览树。标准 Windows 系统适配器通过 `advapi32`（`RegOpenKeyExW`/`RegQueryValueExW`/`RegCloseKey`）、`shell32`（`GetCurrentProcessExplicitAppUserModelID`）与 `ole32`（`CoTaskMemFree`）直接 FFI 读取，无新依赖。回归：`windows_readonly_webview2_accepts_safe_env_override_and_keeps_preview_untouched`、`windows_readonly_webview2_rejects_unsafe_direct_and_aliased_overrides_before_writes`、`windows_readonly_webview2_applies_policy_priority_and_unconfirmed_failure`（环境变量优先于策略、HKLM AUMID > HKLM exe > HKCU AUMID、`*` 忽略、策略别名拒绝、读取错误/其它覆盖变量跳过注册表、每次目录树快照不变）、`windows_webview2_path_key_handles_volume_roots_case_and_aliases`，以及既有 `readonly_webview_storage_*` 测试。
- **P1-2 激活成功后旧几何任务不能再改变已确认位置**（`desktop.rs`）：新增短锁 `geometry_gate` 与 `geometry_active_tasks` 计数。几何任务的代次注册、旧任务提交原生移动前的当前性检查、激活对实际几何的采纳、以及持久化入队都在 gate 内原子判定（`apply_and_confirm_geometry_with` 检查与提交同一临界区，`persist_geometry_outcome_if_current`/`persist_activation_frame_if_current` 仅在代次仍当前时入队并写设置）；`register_geometry_task` 递增代次并登记活动任务，任务结束由 RAII 减少计数。快速激活路径用 `try_adopt_geometry_for_activation` 以 `try_lock` 尝试采纳实际读回：无活跃旧任务时立即入队实际 frame（保持主线程不阻塞）；存在活跃旧任务或 gate 忙时返回 `Coordinate`，转到后台 `desktodo-activation-geometry` 线程协调，不阻塞 UI 事件循环。被取代但已提交给窗口系统的旧任务在提交后的有界 settle（`GEOMETRY_SUPERSEDED_SETTLE_TIMEOUT=300ms`，且不超过原确认截止）内完成确认/释放，且不再持久化；协调线程等待 `geometry_operation` 后用 `run_activation_geometry_coordination` 重新读回、只应用一次仍需的 fallback/refit 目标，并在 600ms 有界期限内重新确认窗口可见、未最小化且实际几何位于当前显示器可用工作区，最终只保存实际读回的 frame 与 DPI。退出标志、运行锁/日记锁交接、激活回执门控、离屏超时与最小化/隐藏处理保持原有行为。回归：`activation_adoption_invalidates_queued_old_task_before_it_applies_or_persists`（旧任务提交前暂停、拔屏后激活并释放旧任务：不再调用 apply、不写设置）、`activation_adoption_waits_for_submitted_old_request_and_persists_final_actual_dpi`（旧请求已提交并晚到、回执晚于最终可达性确认且不落旧 frame，保存实际 @1.5 DPI）、`activation_adoption_does_not_block_ui_while_old_geometry_gate_is_held`（gate 被持有时 100ms 内返回），以及既有离屏/最小化/退出交接/并发激活测试。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **181** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 116；0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。Windows 专属 FFI 在本地 macOS 未编译，以推送后 Windows CI 编译结果为准。
- **本轮真实窗口与目录回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录 `/tmp/desktodo-31-final`）**：
  - `p1_1_absent_default`：预览树含初始不存在的默认 WebView 候选与全部运行/设置候选，正常打开、调整外观、关闭并重启，预览树 6 项 before/after/restart 快照一致（权限/哈希/链接目标），默认目录始终未创建，日志「只读预览 WebView 使用非持久化存储」；`p1_1_restart_memory`：重启恢复内存默认值（字体 1/纸张色），树 6 项一致；`p1_1_safe_settings`：设置写入树外 `readonly-preview-settings-*.json`，重启恢复 1.25/深色/frame `(3032,116,752,1240,@2)`，树 6 项两次不变且树外目标未变。
  - `duplicate_primary`：隐藏后重复启动，次进程退出 0（冷启动 1094ms），窗口恢复可见，实际 `outer=(3032,116)`、`inner=752×1240`、`revision=1`、frame `(3032,116,752,1240,scaleFactor=2)`，日志空；`review27_duplicate_batch` 连续 3 轮隐藏→重复启动，触发/退出 346/259/281ms，3 轮均 shown、位置 `(3032,116)`、revision 1、frame 相同；`p1_2_exit_restart` A/B 均退出 0 且可见，退出后 `instance.lock`/`journal.lock` 可取得、实例 `.json` 清理、仅剩解锁 `.lock`，日志空；`p1_2_continuous_failure` 受控持续拒绝激活的真实进程 3372ms 退出码 1，135 次合法激活帧均被拒；`writable_production`/`writable_demo` 可写模式正常打开可见、无错误、日志空。
  - **未执行/限制**：Windows 普通账户真实 WebView2 无覆盖/安全覆盖/不安全覆盖零写入及真实环境变量/注册表策略验证、Linux 真实 WebKitGTK 零写入与桌面会话交互、macOS Intel 真机项均为 **未执行**；macOS 真实鼠标最小化、物理拔插/断开副屏后重复启动、跨 DPI 拖动、托盘点击与物理快捷键仍因本机无辅助功能/屏幕事件授权（`AXIsProcessTrusted=false`、无 CG 事件权限）无法自动执行，最小化/离屏路径由自动化测试与隐藏入口覆盖。ACL、路径别名、文件替换仍是 Windows 正式分发门槛。
- **待实机验收步骤补充（接第三轮步骤）**：Windows 普通账户以独立临时目录构造包含默认 WebView2 数据目录、运行与设置候选的复制式只读预览树（使用 `fixtures/` 复制的文件与硬链接/目录别名，不触碰真实数据），分别在未设置覆盖、设置树外安全 `WEBVIEW2_USER_DATA_FOLDER`、设置指向预览树或其 junction 别名的 `WEBVIEW2_USER_DATA_FOLDER`、以及仅设置适用的 HKLM/HKCU 策略（AUMID 或 exe 名，另比较两者优先级与环境变量优先）五种场景下启动正常入口：记录实际生效目录（应用日志与 WebView2 实际写入位置）、启动前/运行后/退出后的完整目录树（路径、类型、大小、哈希、权限与链接目标），确认安全覆盖可打开预览且写入只在树外，不安全/无法确认场景在建 WebView2 前拒绝且预览树无任何新增/缓存/锁/文件变化，并保留/恢复原环境变量与策略；另补物理断开副屏后再次启动、最小化恢复与退出交接。Linux 桌面会话构造含 `~/.local/share/com.desktodo.tauri` 与 `XDG_DATA_HOME`/运行目录的预览树，执行真实 WebKitGTK 零写入、外观面板与原生菜单窗口重置、无托盘任务栏恢复与最小化/拔屏后重复启动。macOS Apple Silicon/Intel 分别补物理断开副屏后再次启动、跨 DPI 拖动、鼠标最小化后从 Dock 或再次启动恢复、托盘点击与物理快捷键，Intel 单独记录。

### 阶段 2.6 第五轮收尾（两项 P1）

本轮以 `codex/cross-platform-ui` 的 `f82e2c9347d503b33cd95fd7ae16efc3cb8a636a` 为基线，只处理 P1-1、P1-2；保持 JSON v1 业务格式、Swift 原实现、真实 Swift 用户数据、当前 `main`、阶段 3/打包/发布不变，不引入新的 Rust/Cargo 依赖。验证使用 `fixtures/`、`/tmp/desktodo-25-smoke` harness（不纳入仓库）与独立临时目录 `/tmp/desktodo-32-final/*`。

- **P1-1 注册表句柄与生产 UNC 路径身份**（`adapters/paths.rs`）：`windows_registry_user_data_folder` 的预定义句柄改为 `0x8000_0002u32 as i32 as isize as Hkey` / `0x8000_0001u32 as i32 as isize as Hkey`，在 64 位 Windows 上按 WinSDK `(HKEY)(ULONG_PTR)(LONG)0x8000000x` 符号扩展为 `0xFFFF_FFFF_8000_000x`；保留手动只读 FFI（`RegOpenKeyExW`/`RegQueryValueExW`/`RegCloseKey`）及现有覆盖优先级，不新增依赖。生产路径函数拆为可失败的 `path_key_checked`：Windows 上先以共享的 `windows_path_key` 校验绝对 Windows 形式并归一化普通/扩展 UNC 共享根、`.`/`..`、大小写、分隔符与尾随分隔符，再经 `normalize_host_path_checked` 逐组件跟随符号链接/junction 并对既有组件 `fs::canonicalize`；缺失末级路径保留词法身份，读取/规范化失败、设备路径、相对/根相对/驱动器相对路径及不完整 UNC 均返回错误。普通 UNC 与 `\\?\UNC\server\share\…`（含共享根、已存在子目录、缺失末级、大小写和目录别名）统一为同一键；`windows_override_is_safe`、候选安全性、预览键及 `resolve_webview_storage_plan` 现在全部传播 `Result` 错误，在 `create_main_window` 前拒绝任何无法确认身份的预览或 WebView2 实际目录，并继续执行双向包含检查。`directory_path_is_outside_preview`、设置路径和 test 保护目录判定也改用 checked 路径身份并失败关闭；可写生产/Demo/Test 目录行为、Linux 候选与 macOS `nonPersistent` 行为不变。回归：新增 `windows_readonly_webview2_unifies_unc_and_extended_unc_aliases_before_writes`（普通/扩展 UNC 共享根、缺失尾段、别名、父目录覆盖、策略值、设备路径拒绝、安全独立路径接受）与 Windows 专属 `windows_registry_ffi_reads_both_predefined_roots_and_distinguishes_missing`（Windows CI 实际执行真实 HKLM/HKCU 读取），扩展 `windows_webview2_path_key_handles_volume_roots_case_and_aliases`，并保留既有注入测试。
- **P1-2 未确认旧原生几何请求时不得激活成功**（`desktop.rs`）：`DesktopState` 新增 `native_geometry_requests` 跟踪器；每次原生几何提交（gate 内执行后）登记带期望轴的请求 id。读回样本匹配请求期望轴时才将该请求及其之前的旧请求标记为完成/被后续操作覆盖并通知事件；旧 worker 到达 300ms `GEOMETRY_SUPERSEDED_SETTLE_TIMEOUT` 退出但请求未确认时，请求继续保留，释放 `geometry_operation` 不再等同于旧请求已结束。`try_adopt_geometry_for_activation` 只要存在活跃任务或未确认原生请求即进入后台协调。`wait_for_pending_native_geometry_requests` 在 `ACTIVATION_RECOVERY_TIMEOUT=600ms` 期限内有界轮询/等待事件，只有旧请求被确认（完成、同步取消或由更新的已确认操作覆盖）后才允许采纳实际几何或提交恢复目标；窗口短暂看起来可达不会清除未确认请求，期限耗尽返回明确错误「主窗口未在时限内确认旧的窗口几何请求已结束…」且不保存几何。协调器自身提交的恢复请求也纳入跟踪并在成功确认后完成；`confirm_activation_recovery` 同样先等待未确认旧请求。保留尚未提交任务的代次取消、退出回执门控、UI 事件循环不阻塞、实际 frame/DPI 保存以及运行锁/日记锁交接。回归：新增 `activation_adoption_refuses_success_until_late_old_request_after_settle_cap_finishes`（旧 worker 300ms 上限退出后窗口仍屏内但不得成功；随后晚到旧目标与 `@1.0` DPI 生效，仅在恢复为实际 safe frame `@1.5` 后成功并落盘）与 `activation_adoption_fails_if_old_request_never_confirms_and_late_event_keeps_settings`（旧请求始终不确认，窗口全程短暂可达，约 600ms 内明确失败且不落盘；失败后晚到旧事件不覆盖设置），并保留既有排队取消、及时完成、非阻塞与离屏/隐藏/最小化/退出交接测试。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **184** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 119；0 failed/ignored；Windows 专属 FFI 单测不在本地 macOS 编译，结果与 Windows CI 实跑以推送后记录为准）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。
- **本轮真实窗口回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录 `/tmp/desktodo-32-final`）**：`duplicate_primary` 隐藏后重复启动次进程 exit 0（1109ms），恢复可见，outer `(3032,116)`、inner `752×1240`、frame `(3032,116,752,1240,scaleFactor=2)`、revision 1、errors []；`review27_duplicate_batch` 3 轮次进程均 exit 0（305/251/249ms），每轮 shown、位置 `(3032,116)` 与 frame 一致；`p1_2_exit_restart` A/B 均 exit 0 且可见，`journal.lock`/`instance.lock` acquirable，运行目录仅剩解锁 `desktodo-tauri-instance-v2-4b739c5b24bc0095.lock`，日志空；`p1_2_continuous_failure` 受控拒绝激活 3349ms 退出码 1、139 次合法激活帧均被拒；`p1_1_absent_default` 预览树 6 项一致、默认目录不存在、日志「只读预览 WebView 使用非持久化存储」、外观 1.25/dark 生效，重启内存恢复默认 1/paper；`p1_1_safe_settings` 树外 `readonly-preview-settings-5a5709a6a43d2776.json` 保存并重启恢复 1.25/dark/frame `(3032,116,752,1240,@2)`，预览树两次 6 项一致。
- **未执行/限制**：Windows 普通账户真实 WebView2（无覆盖/安全覆盖/不安全覆盖、HKLM/HKCU 策略、真实 UNC 共享路径、ACL、路径别名、文件替换）无真机，**未执行**；Linux 真实 WebKitGTK 及桌面会话交互、macOS Intel 真机、macOS 真实鼠标最小化/物理拔屏/跨 DPI/托盘/物理快捷键均**未执行**（原因同第四轮，人工步骤保留在第三/四轮）。Windows 专属 FFI 单测由 Windows CI 编译执行，但不替代真实 WebView2/策略/UNC 实机验收；ACL、路径别名和文件替换仍是正式分发门槛。
- **待实机验收步骤补充（接第四轮步骤）**：Windows 普通账户运行 `cargo test --workspace --all-targets` 记录 `windows_registry_ffi_reads_both_predefined_roots_and_distinguishes_missing` 实跑结果；再用真实 WebView2 按第四轮五种环境变量/策略场景启动并记录生效目录与前后目录树/哈希/链接目标及零写入证据。另建本地共享 `\\server\share`（普通共享与扩展 `\\?\UNC\server\share`），分别把预览根设为其共享根或已存在子目录，覆盖新建/已存在/缺失末级子目录、大小写差异和目录别名（junction/共享映射），调用生产路径判定/正常只读入口验证重叠均拒绝且安全独立路径可打开，并保留服务器/共享配置前后状态；补物理断开副屏后再次启动、最小化后激活与退出交接。Linux 与 macOS 项按第四轮步骤执行，Intel 单独记录。

### 阶段 2.6 第六轮收尾（P1-2 生产路径）

本轮以 `codex/cross-platform-ui` 的 `432b0fa529c43bf51066643e6208bb08cdbf4fa6` 为基线；P1-1 保持不变（Windows 实机待验），只修 P1-2 剩余两条生产路径。保持 JSON v1、Swift 原实现、真实 Swift 用户数据、`main`、阶段 3/打包/发布不变，不引入新依赖。验证使用 `fixtures/`、`/tmp/desktodo-25-smoke` harness 与独立临时目录 `/tmp/desktodo-33-final/*`。

- **恢复请求未确认时不得清除记录或回执成功**（`desktop.rs`）：移除按窗口可达直接 `complete_native_geometry_request` 的捷径，新增 `is_native_geometry_request_pending`。`run_activation_geometry_coordination`（`AdoptActual` 与 `ApplyTarget`）及 `confirm_activation_recovery` 在提交恢复目标后，只有该请求经实际读回匹配目标、同步取消或被更新确认操作覆盖（从 tracker 移除）才允许持久化回执；窗口位于另一个可达位置 B 只表示可达，不确认恢复请求，循环继续后台有界等待并保持零成功回执、零设置写入；到 600ms 期限仍未确认时返回明确错误「主窗口恢复请求未在时限内确认完成，无法确认最终窗口几何」。失败后挂起请求保留，后续 `try_adopt_geometry_for_activation` 仍走 `Coordinate` 而不能快速成功。协调器和恢复线程失败、旧任务被代次取代及入口激活失败时递增几何事件代次；退出轮询、代次检查与运行锁/日记锁交接不变。回归：`recovery_request_waits_at_alternate_reachable_frame_until_target_is_confirmed`（恢复请求提交后可达到位置 B 不成功；目标 A 实际生效并读回后才成功并保存最终 frame `@1.25`）、`recovery_request_never_confirmed_fails_bounded_and_blocks_fast_activation`（窗口持续停在可达 B 仍约 600ms 明确失败、请求保持挂起、后续 `try_adopt` 为 `Coordinate`），以及既有五项旧请求/非阻塞测试。
- **晚到原生窗口事件不能覆盖已确认设置**（`desktop.rs`）：`GeometryMessage::Frame` 增加可选 `event_epoch`，`GeometrySaver` 持有共享 `geometry_event_epoch`，在接受入队、延迟 250ms 到期、`Flush` 与 `Stop` 时均重新校验代次，过期事件帧直接丢弃。`NativeGeometryRequestTracker` 新增 `stale_samples`：每个被确认/覆盖/清除的请求目标（不限 DPI）及实际读回样本（含旧 DPI）都记为陈旧样本（有界 32 条），新请求覆盖旧挂起请求时递增事件代次。生产 `Moved`／`Resized` 入口的 `queue_window_frame` 与隐藏/关闭/退出强制刷新的 `persist_window_frame_sync` 均统一调用 `validated_event_geometry`/`sync_persist_geometry_sample`：匹配挂起请求的读回先确认请求并抑制从事件保存（由拥有该请求的任务或协调器在成功时保存实际值）；仍有挂起请求、`activation_recovery_active` 或命中陈旧样本时拒绝入队；合法手动移动/缩放以当前事件代次入队，任务/激活确认的受信持久化（`persist_activation_frame_if_current`、`persist_geometry_outcome_if_current` 等）保持原样。回归：`late_window_events_after_failure_do_not_overwrite_confirmed_settings_but_manual_saves`（失败后晚到旧位置/旧 DPI 的 Moved/Resized、已排队旧帧经 320ms 延迟与关闭/退出强制刷新均不写 `settings.json`，随后合法手动移动延迟保存及手动缩放同步保存并可重启读回）、`superseded_request_target_late_event_cannot_overwrite_newer_confirmed_frame`（旧请求目标被新确认覆盖后的晚到旧位置/DPI 事件仍被拒绝）。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **188** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 123；0 failed/ignored；Windows-only FFI 单测仍由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。
- **本轮真实窗口回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录 `/tmp/desktodo-33-final`）**：`duplicate_primary` 重复启动次进程 exit 0（744ms），恢复可见，outer `(3032,116)`、inner `752×1240`、frame `(3032,116,752,1240,scaleFactor=2)`、errors []；`review27_duplicate_batch` 3 轮次进程均 exit 0（813/664/780ms）、shown true、每轮位置与 frame `(3032,116,752,1240,@2)` 一致；`p1_2_exit_restart` A/B 均 exit 0 且可见、`journal.lock`/`instance.lock` acquirable、运行目录仅剩解锁 `desktodo-tauri-instance-v2-29589ad3677cf590.lock`、日志空；`p1_2_continuous_failure` 4949ms 退出码 1、140 次尝试 139 次合法激活帧均被拒；`p1_1_absent_default` 预览树 6 项前后一致、默认目录不存在、日志「只读预览 WebView 使用非持久化存储」、外观 1.25/dark 生效，重启内存恢复默认 1/paper；`p1_1_safe_settings` 树外 `readonly-preview-settings-872c2b07d514a7e5.json` 保存并重启恢复 1.25/dark/frame `(3032,116,752,1240,@2)`，预览树两次 6 项一致。
- **未执行/限制**：Windows 普通账户真实 WebView2、真实 HKLM/HKCU 策略、真实 UNC 共享、ACL/路径别名/文件替换及最小化/拔屏重复启动 **未执行**；Linux 真实 WebKitGTK 与桌面交互 **未执行**；macOS Apple Silicon 真实鼠标最小化、物理拔屏、跨 DPI 拖动、托盘点击与物理快捷键因本机无辅助功能/屏幕事件授权 **未执行**；macOS Intel 真机 **未执行**。Windows CI 仅运行自动化与构建测试，不替代上述实机验收。阶段 3 待复审与关键实机验收后由用户决定。

### 阶段 2.6 第七轮收尾（P1-2 剩余两条问题）

本轮以 `codex/cross-platform-ui` 的 `62b51e785a932b81dfe76cf6a571c7fde9718323` 为基线；P1-1 保持代码复审通过、Windows 实机待验，只修 P1-2 剩余两条问题。保持 JSON v1、Swift 原实现、真实 Swift 用户数据、`main`、阶段 3/打包/发布不变，不引入新依赖。验证使用 `fixtures/`、`/tmp/desktodo-25-smoke` harness 与独立临时目录 `/tmp/desktodo-34-final/*`。

- **新请求确认时保留未确认旧请求**（`desktop.rs`）：`resolve_native_geometry_requests` 不再用较小 ID 或“较新请求已确认”推断旧请求已覆盖，每次只移除与本次实际读回完整匹配期望轴的**一个**请求（匹配多个时取最新 ID），其余 A 继续挂起；只有 A 自身读回匹配、同步取消（提交时无期望轴不登记）或未来可靠原生顺序才可清除。登记任意原生请求与每次成功确认都会递增几何事件代次。`wait_for_pending_native_geometry_requests` 继续在有界 600ms 内等待全部挂起请求清空；B 已确认、窗口可达而 A 未结束时协调器不成功、不保存，A 晚到后重新读回/恢复并确认最终实际窗口可达才以最终 frame/DPI 成功。回归：`newer_request_confirmation_keeps_older_pending_and_saves_only_final_reachable_frame`（B 先确认且窗口在 B 可达，A 仍挂起结果未返回；A 晚到移出并带旧 `@1.0` DPI，恢复后仅保存最终实际 fallback `@1.5` 并核对内存、`settings.json` 与重启读回）、`older_request_never_confirmed_fails_activation_even_after_newer_confirms_and_window_reachable`（B 已确认、窗口可达但 A 永不确认：限期内明确失败，A 保持挂起，后续 `try_adopt` 仍为 `Coordinate`）、`cancelled_or_confirmed_request_does_not_block_normal_activation`（双轴失败同步取消不登记；请求自身读回确认后清除，正常激活走快速路径不超时），并补跑既有超过 300ms 后生效、退出交接与离屏失败测试。
- **部分旧几何拦截与正常手动保存**（`desktop.rs`）：生产 `Moved`／`Resized` 与关闭／退出同步刷新继续统一经 `validated_event_geometry`/`sync_persist_geometry_sample`。只要仍有任何挂起旧请求，任何不完整匹配的晚到读回都不得入队或保存，覆盖「B 新位置＋A 旧尺寸」「A 旧位置＋B 新尺寸」和跨 DPI 的旧读回；任何被拒绝的读回都会递增事件代次，使已排队旧帧在 250ms 延迟保存、强制 `Flush` 与 `Stop` 时被丢弃。成功确认的请求只记录其目标与实际读回为短期重复抑制样本；一旦有新的合法手动几何被接受，立即清空该短期样本，历史坐标本身不再永久判旧，合法手动拖动／缩放回以前请求过的位置和尺寸会正常保存。回归：`partial_late_old_geometry_is_rejected_while_old_request_pending_and_on_close`（混合轴与旧 DPI 部分读回、已排队旧帧延迟与关闭／退出强制刷新均保持 B，完整 A 晚到确认及重复事件仍被抑制）、`manual_move_away_and_back_to_historical_requested_geometry_is_saved`（原生请求确认保存历史几何 A→手动移到 C 保存→手动拖回/缩放回 A 经 250ms 延迟保存可重启读回）。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **192** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 127；0 failed/ignored；Windows-only FFI 单测仍由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。
- **本轮真实窗口回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录 `/tmp/desktodo-34-final`）**：`duplicate_primary` 次进程 exit 0（1169ms），可见，outer `(3032,116)`、inner `752×1240`、frame `(3032,116,752,1240,scaleFactor=2)`、errors []；`review27_duplicate_batch` 3 轮 exit 0（219/268/266ms）、每轮位置与 frame 一致；`p1_2_exit_restart` A/B 均 exit 0 且可见、`journal.lock`/`instance.lock` acquirable、仅剩解锁 `desktodo-tauri-instance-v2-55cb17643bbbc1b3.lock`、日志空；`p1_2_continuous_failure` 3386ms exit 1、139 次合法激活帧均被拒；`p1_1_absent_default`/`restart_memory` 树 6 项一致、默认目录不存在、日志「只读预览 WebView 使用非持久化存储」、重启恢复默认 1/paper；`p1_1_safe_settings` 树外 `readonly-preview-settings-1de5f9a6deead6bc.json` 保存并重启恢复 1.25/dark/frame `(3032,116,752,1240,@2)`，预览树两次 6 项一致。
- **未执行/限制**：Windows 普通账户真实 WebView2、真实 HKLM/HKCU 策略、真实 UNC 共享、ACL／路径别名／文件替换及最小化／拔屏后重复启动 **未执行**；Linux 真实 WebKitGTK 与桌面交互 **未执行**；macOS 真实鼠标最小化、物理拔屏、跨 DPI 拖动、托盘点击、物理快捷键因无辅助功能／屏幕事件授权 **未执行**；macOS Intel 真机 **未执行**。Windows CI 仅自动化与构建证据，不替代实机验收；ACL、路径别名、文件替换仍是正式分发门槛。阶段 3 待复审与关键实机验收后由用户决定。

### 阶段 2.6 第八轮收尾（P1-2 剩余两条问题）

本轮以 `codex/cross-platform-ui` 的 `c23890fc22f86b97f7024e3b0b12fe2203ca1dd3` 为基线；P1-1 保持代码复审通过、Windows 实机待验，只修 P1-2 剩余两条路径。保持 JSON v1、Swift 原实现、真实 Swift 用户数据、`main`、阶段 3 与发布行为不变；所有验证仅使用 `fixtures/` 或独立临时目录。

- **同一帧不能重复确认多个请求**（`desktop.rs`）：`resolve_native_geometry_requests` 记录已消耗观察 `(rect, scale, completed_id)`；重复轮询或事件再次读到完全相同帧时只允许提交于该证据之后的较新请求使用当前帧，不能清除目标相同或匹配范围重叠的较旧请求。只有独立于该帧的新实际读回（或对应取消／原生顺序）才清除待确认记录；挂起 A 期间激活继续有界等待，超时明确失败，确认后重新确认窗口可达并存实际位置、大小与 DPI。
- **确认后的轴级旧几何防护**（`desktop.rs`）：每个完成请求在 `CompletedGeometryFence` 保留目标轴、期望轴与实际观察 DPI；`validated_event_geometry` 以当前已持久化设置为基线，即使请求已从待确认列表移除，也拒绝「B 位置＋A 尺寸」「A 位置＋B 尺寸」、完整旧目标以及当前矩形配旧 DPI 的部分晚到读回；拒绝时递增事件代次，使已入队旧帧在 250ms 延迟保存、`Flush`／`Stop` 与关闭／退出 `sync_persist_geometry_sample` 强制刷新时被丢弃。读取当前基线本身不清除围栏；只有新的合法手动几何被接受后才清除旧围栏，因此手动移开后拖回历史位置／尺寸／DPI 仍能经延迟保存和重启恢复。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **196** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 131；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` 49／`.build/debug/DeskTodo --self-test` 351 保持。
- **本轮新增回归**：`repeated_same_frame_with_same_or_overlapping_targets_confirms_only_one_request`、`activation_fails_when_shared_target_older_request_only_repeats_newer_frame`、`shared_target_activation_succeeds_after_independent_readback_and_reachability`、`partial_late_old_geometry_after_requests_completed_is_rejected_and_manual_return_still_saves`；并保留既有 A 挂起部分读回、手动往返回归、B 先确认 A 仍挂起、超时失败与退出路径测试。
- **本轮真实窗口回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录 `/tmp/desktodo-35-final`）**：`duplicate_primary` 次进程 exit 0（1167ms），可见，outer `(3032,116)`、inner `752×1240`、frame `(3032,116,752,1240,scaleFactor=2)`、revision 1、errors []；`review27_duplicate_batch` 3 轮次进程均 exit 0（258/235/229ms），每轮 shown、位置 `(3032,116)` 与 frame 一致；`p1_2_exit_restart` A/B 均 exit 0 且可见、errors []、`journal.lock`／`instance.lock` acquirable、runtime 仅 `desktodo-tauri-instance-v2-fd9144dd3cfad25e.lock`；`p1_2_continuous_failure` 受控拒绝 3325ms、退出码 1、136 次合法激活帧均被拒（stderr「DeskTodo 已有实例正在运行，但未能确认主窗口已恢复」）；`p1_1_absent_default` 预览树 6 项完全一致、默认目录不存在、日志「只读预览 WebView 使用非持久化存储」、外观 1.25/dark，重启恢复 1/paper；`p1_1_safe_settings` 预览树两次 6 项一致、树外 `readonly-preview-settings-fa4eb27251e131ab.json` 为 dark／1.25／frame `(3032,116,752,1240,@2)`，重启读回相同。测试后已恢复未注入 normal build，dist 与备份 `cmp` 一致。
- **未执行/限制**：Windows 普通账户真实 WebView2 与真实 HKLM/HKCU 策略／UNC／ACL／路径别名／文件替换、最小化／拔屏后重复启动与跨 DPI 恢复 **未执行**；Linux 真实 WebKitGTK／图形桌面交互 **未执行**；macOS 真实鼠标最小化、物理拔屏后重启、跨 DPI 拖动、托盘点击、物理快捷键及 macOS Intel **未执行**（需对应真机或辅助功能授权）。交付后停在阶段 2.6 等待复审；阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 阶段 2.6 第九轮收尾（P1-2 剩余三条路径）

本轮以 `codex/cross-platform-ui` 的 `fbe59e12a2cdc3423c545a1fd64b0b1e2475bfe4` 为基线；P1-1 保持代码复审通过、Windows 实机待验，只修 P1-2 剩余三条路径。保持 JSON v1、Swift 原实现、真实 Swift 用户数据、`main`、阶段 3 与发布行为不变；所有验证仅使用 `fixtures/` 或独立临时目录。

- **仅 DPI 变化不确认旧请求**（`desktop.rs`）：`consumed_observation` 只按观察到的位置／尺寸（`geometry_axes_equal`）识别已消耗帧，DPI 更新与位置／尺寸请求完成证据分开；坐标和尺寸相同、DPI 从 2.0 改为 1.5 时，轮询与窗口事件重复读取同一轴框仍不能确认较早的同目标／容差重叠 A。只有新的位置／尺寸观察、对应取消或可靠原生顺序才清除挂起记录；超时仍有界失败，成功前重新读回可达窗口并保存实际 DPI。
- **合法移动 C 后继续保留旧围栏**（`desktop.rs`）：接受新的合法手动几何只清空短期 `stale_samples`，不再清空 `completed_fences`，并记录手动边界；基线来自已完成原生请求时仍拒绝混合旧轴，移动 C 之后「C 位置＋A 旧尺寸」「A 旧位置＋C 尺寸」和当前矩形配旧 DPI 继续被拒绝。拒绝样本递增事件代次，已入队旧帧在 250ms 延迟保存、`Flush`／`Stop` 及关闭／退出 `sync_persist_geometry_sample` 强制刷新中全部丢弃，内存与 `settings.json` 保持 C。
- **手动直接返回历史单轴与旧原生读回区分**（`desktop.rs`）：`CompletedGeometryFence` 记录 `direct_return_accepted` 与手动边界。未建立手动边界且当前基线不是已完成原生请求基线时，首次沿单个历史轴（回到历史位置保持当前尺寸，或回到历史尺寸保持当前位置）的真实手动事件可保存，同时保留围栏；随后旧轴混合与旧 DPI 仍被拒绝。旧原生请求读回（含由挂起请求匹配并确认的原生读回）经 `validated_event_geometry`/`matched_pending` 抑制，不写入设置；相同几何随后作为新手动事件才可落盘。原有手动移开 C 后完整返回历史几何的回归继续通过。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **202** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 137；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` 49／`.build/debug/DeskTodo --self-test` 351 保持。
- **本轮新增回归**：`dpi_only_updates_do_not_confirm_same_or_overlapping_older_requests`、`activation_fails_when_only_dpi_changes_after_shared_target_newer_confirmation`、`dpi_only_update_does_not_confirm_older_request_but_later_evidence_saves_actual_dpi`、`legal_move_c_keeps_old_request_fences_for_partial_late_geometry_and_old_dpi`、`direct_manual_return_to_historical_axis_saves_with_completed_request_fences`、`old_native_readback_of_same_mixed_geometry_is_suppressed_while_fresh_manual_return_saves`；保留完全相同帧重复读取、旧请求超过 300ms 才生效、无中间移动时拒绝部分旧帧及手动移开再拖回等既有用例。
- **本轮真实窗口回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录 `/tmp/desktodo-36-final`）**：`duplicate_primary` 次进程 exit 0（1098ms），恢复后 shown、可见，outer `(3032,116)`、inner `752×1240`、frame `(3032,116,752,1240,scaleFactor=2)`、errors []；`review27_duplicate_batch` 3 轮次进程均 exit 0（285/239/273ms），每轮 frame 一致；`p1_2_exit_restart` A/B 均 exit 0 且可见、errors []、`journal.lock`／`instance.lock` acquirable、runtime 仅 `desktodo-tauri-instance-v2-9b5164c1be882339.lock`、间隙 1440ms、日志空；`p1_2_continuous_failure` 受控拒绝 3326ms、退出码 1、138 次合法激活帧均被拒；`p1_1_absent_default` 预览树 6 项完全一致、默认目录不存在、外观 1.25/dark，重启恢复默认 1/paper；`p1_1_safe_settings` 预览树两次 6 项一致、树外 `readonly-preview-settings-78c123808fe60802.json` 保存 dark／1.25／frame `(3032,116,752,1240,@2)` 并重启读回一致。测试后已恢复正常非注入构建，dist 与备份 `cmp` 一致。
- **未执行/限制**：Windows 普通账户真实 WebView2 与真实 HKLM/HKCU 策略／UNC／ACL／路径别名／文件替换、最小化／拔屏后重复启动、跨 DPI 与直接拖回历史位置 **未执行**；Linux 真实 WebKitGTK／图形桌面交互 **未执行**；macOS 真实鼠标最小化、物理拔屏后重启、跨 DPI 拖动、直接拖回历史位置、托盘点击、物理快捷键及 macOS Intel **未执行**（需对应真机或辅助功能授权）。交付后停在阶段 2.6 等待独立复审；阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 阶段 2.6 第十轮收尾（P1-2 两项）

本轮以 `codex/cross-platform-ui` 的 `f9c2974ae0be21815f2654a43cc32013ae76ef7c` 为基线；P1-1 保持代码复审通过、Windows 实机待验，只修 P1-2 两项。保持 JSON v1、Swift 原实现、真实 Swift 用户数据、`main`、阶段 3 与发布行为不变；所有验证仅使用 `fixtures/` 或独立临时目录。

- **合法 C 已入队时不被晚到旧几何覆盖**（`desktop.rs`）：`GeometrySaver` 待保存队列改为有序帧列表，事件帧携带带标记的授权 token（epoch＋序号）或未授权旧 epoch；校验接受时使用当前最新已接受合法几何（包括已入队未落盘的 C，`accepted_geometry`）作基线。拒绝晚到混合帧时不再递增全局事件代次，只丢弃未授权旧样本，保留已授权的 C；延迟保存、`Flush`、`Stop` 与关闭／退出 `sync_persist_geometry_sample` 均从仍有效帧中取最新合法帧写入，强制刷新读到旧混合帧时也仍保存 C。
- **可验证用户操作来源区分真实手动与旧读回**（`desktop.rs`）：移除上一轮以首次命中、调用顺序或历史坐标放宽的启发式规则。`validated_window_event_geometry` 为生产 `Moved`／`Resized` 入口，只在平台原生输入证据显示鼠标按键仍按下时（macOS `CGEventSourceButtonState`、Windows `GetAsyncKeyState`、Linux X11 `XQueryPointer`）才允许真实用户操作绕过历史轴／重复样本围栏；测试通过同一生产入口注入来源标志。`validated_event_geometry`（原生读回与关闭／退出同步刷新）保持严格，旧请求重复读回、无新用户操作的相同帧以及未授权晚到旧轴／旧 DPI 均不入队；已验证用户操作可直接拖回历史位置保持当前尺寸、或缩回历史尺寸保持当前位置并落盘。
- **本轮自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **205** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 140；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` 49／`.build/debug/DeskTodo --self-test` 351 保持。
- **本轮新增回归**：`queued_legal_move_c_survives_late_mixed_geometry_and_old_dpi`、`verified_user_gesture_saves_direct_historical_axis_from_native_and_moved_baselines`、`duplicate_old_readback_never_enqueues_without_user_source_but_verified_source_saves`；保留 DPI 同目标／容差重叠回归、旧请求 >300ms 生效、手动移开再返回历史、C 已落盘后拒绝晚到旧帧等既有用例。
- **本轮真实窗口回归（本地 macOS Apple Silicon / macOS 26.7.2，真实 Tauri WebView，独立临时目录 `/tmp/desktodo-37-final`）**：`duplicate_primary` 次进程 exit 0（1147ms），恢复后 shown、elapsedMs 2445、可见，outer `(3032,116)`、inner `752×1240`、frame `(3032,116,752,1240,scaleFactor=2)`、errors []；`review27_duplicate_batch` 3 轮次进程均 exit 0（305/344/450ms），各轮恢复 522/602/758ms，frame 一致；`p1_2_exit_restart` A/B 均 exit 0 且可见、errors []、`journal.lock`／`instance.lock` acquirable、runtime 仅 `desktodo-tauri-instance-v2-e27260e4f3ff9924.lock`、间隙 1724ms、日志空；`p1_2_continuous_failure` 受控拒绝 3275ms、退出码 1、140 次合法激活帧均被拒；`p1_1_absent_default` 预览树 6 项完全一致、默认目录不存在、外观 1.25/dark，重启恢复默认 1/paper；`p1_1_safe_settings` 预览树两次 6 项一致、树外 `readonly-preview-settings-f31221f1f559bf21.json` 保存 dark／1.25／frame `(3032,116,752,1240,@2)` 并重启读回一致。测试后已恢复正常非注入构建，dist 与备份 `cmp` 一致。
- **未执行/限制**：Windows 普通账户真实 WebView2 与真实 HKLM/HKCU 策略／UNC／ACL／路径别名／文件替换、真实鼠标最小化后重复启动／拔屏恢复／跨 DPI／历史单轴拖动／退出重启 **未执行**；Linux 真实 WebKitGTK／图形桌面交互 **未执行**；macOS 真实鼠标最小化、物理拔屏后重启、跨 DPI 拖动、直接拖回历史位置／缩回尺寸、托盘点击、物理快捷键及 macOS Intel **未执行**（需对应真机或辅助功能授权）。交付后停在阶段 2.6 等待独立复审；阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 阶段 2.6 第十一轮收尾（macOS 窗口几何原生手势来源）

本轮以 `codex/cross-platform-ui` 的 `13eab44738ba68a1174a4451441b834b95795ca8` 为基线，修复提交为 `42e60d28741a44dfa2851d280fa553836e4b61c7`。本轮只收尾 macOS 窗口几何保存；Windows/Linux 暂不纳入本轮修复与验收，P1-1、Intel Mac 真机、阶段 3、打包、发布与合并 `main` 保持原状态或待批。保持 JSON v1、Swift 原实现、真实 Swift 用户数据不变；自动化与实机启动只使用 `fixtures/` 或独立临时目录。

- **主窗口原生拖动/缩放来源**（新增 `apps/desktop/src-tauri/src/macos_geometry_gesture.rs`，接入 `desktop.rs`／`lib.rs`／`Cargo.toml`）：在主窗口 NSWindow 上观察 `NSWindowWillMoveNotification`、`NSWindowWillStartLiveResizeNotification` 建立本次 Move/Resize 操作；`DidMove`／`DidResize`／`DidChangeBackingProperties` 用主窗口 `NSWindow.frame`、contentView `NSView.frame`、`backingScaleFactor` 与主屏高度计算与 Tao/Tauri 一致的 physical frame 和 DPI；`DidEndLiveResize`、本地 `LeftMouseUp`／`MouseCancelled` 监视器以及仅针对已启动主窗口手势的松开兜底完成操作。所有事件按主窗口 `windowNumber` 过滤，其他窗口或无关鼠标操作既不启动也不推进、授权主窗口手势。macOS 移除 `CGEventSourceButtonState` 全局按键查询；Windows/Linux 原有来源未改。
- **严格匹配与一次性释放证据**：`UserWindowGestureTracker` 活动期间只接受与主窗口最新原生 frame 一致（`observations_equal`）的样本；活动或待投递最终帧期间，任何非匹配读回（旧目标、C 位置＋A 旧尺寸、A 旧位置＋C 尺寸、C 矩形＋旧 DPI、无关旧样本）在生产入口与严格刷新入口均被拒绝。最终帧若在松开前已被接受则不留释放放行；否则释放时只保留一个最终帧，并在成功接受后消费。放行标记只在通过挂起请求、围栏与恢复检查并真正接受后写入，不会因被拒读回或仅确认挂起请求而消耗；消费后重复投递相同矩形／DPI 仍由 `stale_samples`、`completed_fences` 与最新合法基线拒绝。
- **C 保护与历史单轴保存**：保留第十轮 `GeometrySaver` 授权 token、选择性淘汰与 `accepted_geometry` 最新合法基线；真实主窗口 Move/Resize 活动期间旧原生读回被拒也不会淘汰已入队 C，延迟保存、`Flush`、`Stop` 与关闭／退出同步刷新均保存 C。一次操作直接拖回历史位置（保留当前尺寸）或缩回历史尺寸（保留当前位置）在松开后才收到最终帧时仍能保存；旧请求移出挂起列表后重复相同读回不借用本次放行。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **209** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 144；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` 49／`.build/debug/DeskTodo --self-test` 351 保持。桌面 4 个新增回归：`queued_legal_move_c_survives_late_mixed_geometry_during_active_main_gesture`（Move/Resize × 三类混合旧帧 × 延迟／Flush／Stop／关闭退出同步，磁盘仍 B 的同步点）、`native_main_window_gesture_rejects_unrelated_and_overlapping_old_readbacks`（无关窗口、活动拖动/缩放、严格刷新、消费后重复拒绝）、`released_native_gesture_final_frame_saves_historical_axis_from_native_and_moved_baselines`（B/C 基线 × 位置/尺寸共 4 组，中间帧后松键、最终帧到达，校验另一轴、内存／`settings.json`／重载与重复拒绝）、`released_native_final_saves_once_via_close_refresh_and_rejects_active_old_refresh`；第十轮 `queued_legal_move_c_survives_late_mixed_geometry_and_old_dpi`、`verified_user_gesture_saves_direct_historical_axis_from_native_and_moved_baselines`、`duplicate_old_readback_never_enqueues_without_user_source_but_verified_source_saves` 与三项 DPI 回归全部通过。
- **Apple Silicon 实机环境与正常构建记录**：macOS 26.7.2（25G332），Apple M4 arm64；显示器 Mi Monitor（3840×2160，UI Looks like 1920×1080 @60Hz，主显示器，`CGDisplayPixelsWide/High=1920/1080`，backing 2.0）与内建 Color LCD（2560×1664 Retina，NSScreen frame `(-1470,-956,1470,956)`，backing 2.0）。以修复提交 `42e60d2` 执行 `pnpm --filter desktop-sticky-note tauri:build:debug`，正常非注入构建产物 `target/debug/desktodo-desktop`（arm64，SHA-256 `68b99e01ff12a7a21d72323ac565ff5c6530747bbf4f2cc35f9b63f2389d5ed1`），独立测试数据目录 `/tmp/desktodo-38-final/normal-commit/data`（`DESKTODO_TAURI_MODE=test`、隔离 HOME/TMPDIR、`fixtures/journal/v1-full.json`）。补充正常启动实测：首次启动实际 CGWindow bounds（点）`X=1516,Y=58,W=376,H=620` → physical `(3032,116,752,1240,@2)`，`settings.json` 读回 `{"frame":{"x":3032,"y":116,"width":752,"height":1240,"scaleFactor":2}}`；重启后窗口 bounds 与设置读回一致；主窗口可见时重复启动次进程退出码 0、223ms、主进程仍存活（此项不等同于真实鼠标最小化验收）。完整记录位于 `/tmp/desktodo-38-final/normal-commit/evidence.json`。
- **Apple Silicon 实机验收待验项与缺失条件**：
  - 一次拖回历史位置／缩回历史尺寸：**待验**；缺少真实鼠标操作与辅助功能/事件发布授权（`AXIsProcessTrusted=false`、`CGPreflightPostEventAccess=false`、System Events UI elements enabled=false），无法真实拖住标题栏或调整边缘。
  - 最小化后重复启动：**待验**；缺少真实鼠标最小化操作及辅助功能授权；补充的未最小化重复启动（exit 0／223ms）不能替代该行。
  - 物理拔屏后恢复：**待验**；需要人工物理断开外接 Mi Monitor 后再启动，当前未执行物理拔屏操作。
  - 跨物理 DPI 拖动：**待验**；当前两块显示器 backing scale 均为 2.0，缺少不同缩放比例的物理显示器，且缺少真实鼠标拖动能力。
  - 托盘与物理快捷键：**待验**；缺少真实鼠标/物理键盘操作与辅助功能、事件发布权限，未执行真实托盘点击和物理按键测试。
- **未执行/限制**：macOS Intel 为 CI 已通过、真机待验；Windows/Linux 本轮未改不验收。阶段 3、打包、发布与合并 `main` 待用户另行批准；交付后停在阶段 2.6 等待独立复审。

### 阶段 2.6 第十二轮收尾（macOS 两项 P1）

本轮以 `codex/cross-platform-ui` 的 `ce7e1032e777126fa330f23c0ebacd790b41d71f` 为基线，修复提交为 `3df4a04af9d0138af417b7a9006e53a0ab8a1e42`。本轮只修复 macOS P1-1（同一窗口程序更新被误判为手动拖动）与 P1-2（松手旧帧当最终帧、授权跨操作残留）；Windows/Linux 不变且不验收；阶段 3、打包、发布与合并 `main` 待批。保持 JSON v1、Swift 原实现和真实 Swift 用户数据不变；测试与隔离启动仅使用 `fixtures/` 或独立临时目录。

- **P1-1 程序更新不再获得手势授权**：`macos_geometry_gesture.rs` 通过 `NSApplication.currentEvent()` 判断主窗口原生通知来源，只有当前事件为指向本主窗口的 `NSEventType::LeftMouseDragged` 时，`DidMove`／`DidResize`／`DidChangeBackingProperties` 采样才标记为 `UserDragInput` 并更新本次手势已验证帧；其余程序更新统一标记为 `ProgrammaticWindowUpdate`，不更新最新手势帧，且在 active/completed 手势期间把不匹配样本记入有界拒绝表，后续读回直接判冲突。保留 `NSWindowWillMoveNotification`／`NSWindowWillStartLiveResizeNotification` 启动与 `windowNumber` 过滤；macOS 仅增加 `objc2-app-kit` 的 `NSApplication`、`NSResponder` feature，不新增 crate。真实拖动中的旧通知/旧读回仍被拦截，已接受未落盘的 C 保持在队列并最终保存。
- **P1-2 结束钩子不再授予释放快照**：鼠标释放（本地 `LeftMouseUp`）、实时缩放结束（`DidEndLiveResize`）和松键兜底（`pressedMouseButtons()==0`）分别以 `MouseRelease`／`LiveResizeEnd`／`ReleaseFallback` 仅结束当前手势；最终候选只能是本次拖动/缩放实际观察到的 `latest_verified_frame`。结束瞬间读取的窗口几何若与该帧不同会被记为拒绝样本而不会成为最终帧，相同也不会凭空创建授权；已接受最终帧不留下 completed 放行，未接受最终帧只保留一次待消费机会。本地监视器同时处理 `MouseCancelled` 取消，兜底使用独立入口且不会误结束 Resize 为 Move 的操作。
- **取消/替代/新请求/恢复清理残留**：`begin` 替代同类型手势、`cancel_user_window_gesture`、`register_native_geometry_request` 新原生请求，以及 `try_adopt_geometry_for_activation` 协调分支、`spawn_activation_geometry_coordination`、`run_activation_geometry_coordination`、`confirm_activation_recovery` 和恢复 worker 启动时，都会清空 active/completed 并把其已验证/已授权/最终帧加入有界 `denied_frames`；清除后的旧帧不能通过生产入口、严格刷新或“novel strict event”分支重新入队，新的真实手势命中 active 时可重新授权。`resolve_native_geometry_requests` 只确认请求，不误清仍在进行的当前手势。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **211** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 146；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑；desktop 146 连续重复 3 轮均通过）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建与 `pnpm --filter desktop-sticky-note tauri:build:debug` 通过（`target/debug/desktodo-desktop`，arm64，SHA-256 `9e2262e88fab6315c7989998a36cfe9c2726fb5c22d103d7169ae341618fd640`）；Swift 原实现未改动，此前 `swift test` 49／`.build/debug/DeskTodo --self-test` 351 记录保持。新增/扩展回归：`queued_legal_move_c_survives_programmatic_main_notifications_during_active_gesture`（B 已保存、C 已入队且同步点确认磁盘仍 B，Move/Resize ×「C 位置＋旧尺寸」「旧位置＋C 尺寸」「C 矩形＋旧 DPI」都先走主窗口程序更新通知路径再读回；延迟、Flush、Stop、关闭/退出同步刷新均保留 C，另验证后续真实拖动帧可保存）、`release_hooks_never_promote_old_mixed_snapshot_and_queued_c_survives_close`（三类结束钩子 × 三类旧混合释放快照，关闭/退出同步刷新仍保存 C）、`cancel_replacement_request_and_recovery_clear_residual_gesture_authorization`（活动取消、已完成后取消、同类型替代、新原生请求确认并保存 D 后投递旧 A、恢复协调开始清理残留）；`released_native_gesture_final_frame_saves_historical_axis_from_native_and_moved_baselines` 与 `released_native_final_saves_once_via_close_refresh_and_rejects_active_old_refresh` 改为在松手前由真实拖动通知记录最终帧、松手后送达读回，并保留重复投递拒绝；三项仅 DPI 回归与其余既有回归全部通过。
- **隔离测试环境启动方式（代码复审通过后再做 Apple Silicon 实机验收）**：先执行 `pnpm install --frozen-lockfile && pnpm --filter desktop-sticky-note tauri:build:debug`，再以独立目录和 fixture 启动：
  ```bash
  mkdir -p /tmp/desktodo-r12-isolated/home /tmp/desktodo-r12-isolated/tmp /tmp/desktodo-r12-isolated/data
  cp fixtures/journal/v1-full.json /tmp/desktodo-r12-isolated/data/journal.json
  HOME=/tmp/desktodo-r12-isolated/home TMPDIR=/tmp/desktodo-r12-isolated/tmp \
    DESKTODO_TAURI_MODE=test DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-r12-isolated/data \
    ./target/debug/desktodo-desktop
  ```
- **Apple Silicon 实机验收**：本轮按指示未执行真实鼠标/托盘/物理按键/物理拔屏或实机恢复操作，五项（历史位置与历史尺寸拖回、最小化后重复启动、物理拔屏恢复、跨物理 DPI、托盘与物理快捷键）保持 **待验**，等独立代码复审通过后由用户配合执行；当前环境仍为 Apple M4 arm64、macOS 26.7.2（25G332），两块显示器 backing scale 均为 2.0。macOS Intel 保持 CI 通过、真机待验；Windows/Linux 本轮未改不验收。交付后停在阶段 2.6 等待独立复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 阶段 2.6 macOS 实机收尾

Apple Silicon 隔离版已验证拖回历史位置、缩回历史尺寸、鼠标最小化后重复启动、物理拔屏恢复、托盘隐藏与显示、物理键盘 `⌘W`。跨 DPI 拖动待验，两块实测屏幕的 backing scale 均为 `2.0`。详细结果见 [macOS 修复与实机记录](docs/cross-platform-architecture.md#6215-阶段-26-macos-实机收尾)。

本次验收限 macOS。Intel Mac 真机、Windows 和 Linux 实机结果沿用现有待验状态，阶段 3 等待单独批准。

### 功能对照矩阵（原 Swift 基准 → Tauri 实现）

| 功能 | Tauri 实现与验证（自动化 + 真实 WebView） | 状态 |
| --- | --- | --- |
| 快速记录 | Rust `rapid_log` 前缀解析、类型/记录日期/合集/事件归属；前端 `RapidLogPanel` 与真实 `ui26` 长中文提交、IME 组合态回车不误提交、草稿跨页面保留 | 已验证 |
| 日记 | 日期切换（Rust `shift_local_date`）、按事件分组、行内操作、滚动 140→140 恢复、真实 `ui26` 同一主窗口 | 已验证 |
| 月日志与月历 | 月历活动日期/圆点/今日描边、跳转当天、月份切换与草稿、月志新增；真实 4 尺寸 × 6 字体布局审计 | 已验证 |
| 未来日志 | 6 个月份卡片、范围导航、卡片快速记录、移到与状态标记；真实布局审计（含最小窗口 200% 折行） | 已验证 |
| 任务状态 | 完成/取消/重开/恢复/迁移/计划/移到全部经 Rust 命令与修订号校验；真实 `ui26` 完成→重开状态一致 | 已验证 |
| 双向迁移链 | `migratedFromId`/`migratedToId` 双向关联、迁移历史不再激活/类型限制、目标删除保护；Core 与前端回归 | 已验证 |
| 批量迁移 | 月日志未完成日记任务「全部迁移到下月」单次事务批处理、过期修订号拒绝、整体回滚 | 已验证 |
| 合集 | 创建/重命名/归档/恢复/删除确认、详情快速记录、引用编辑、移出合集保留原记录、独立滚动；真实布局与搜索导航 | 已验证 |
| 索引 | 自动汇总日志/合集/反思、关键词搜索、同窗口多目标跳转、草稿/查询/滚动保持；真实 `ui26` 搜索“跨平台”得到 5 条结果 | 已验证 |
| 事件归属 | 任务归属/改归属/取消归属、按事件分组、删除事件解除归属且保留任务；真实 `ui26` 归属持久化 | 已验证 |
| 日反思 | 按日期草稿保留、保存/未改动/失败重试/放弃、基准修订号与冲突重载；真实 4 尺寸 × 6 字体布局 | 已验证 |
| 月反思 | 月度回顾 + 下月重点完整字段、按月份草稿、旧版 `legacyDetail` 保留、冲突/清空保护；布局与回归 | 已验证 |
| 行内编辑 | 标题行内编辑、✓/×、Enter/Esc/失焦保存、IME 组合态保护、外部编辑冲突重试；真实 `ui26` 自动聚焦/取消恢复/长中文保存 | 已验证 |

### 数据安全回归矩阵

| 项目 | 覆盖测试与结果 | 状态 |
| --- | --- | --- |
| 旧版迁移 | `legacy_fixtures_migrate_losslessly_and_idempotently`、Swift `testLegacyMigrationIsLosslessAndIdempotent`、共享 manifest | 已验证 |
| 部分迁移重试 | `pending_migration_fixture_resumes_only_failed_source`、`partial_migration_merges_monthly_reflection_and_retry_is_idempotent`、`first_migration_failure_blocks_writes_and_retry_unlocks` | 已验证 |
| 未知字段/枚举/未来版本/结构不兼容 | `unsupported_unknown_and_incompatible_files_keep_original_bytes`、`structurally_invalid_values_are_not_treated_as_syntax_corruption`、跨语言 manifest 9 个失败/恢复样本 | 已验证 |
| 损坏文件备份 | `corrupt_fixture_uses_unique_backup_without_deleting_older_backup`、`corrupt_recovery_blocks_when_external_modification_precedes_backup` | 已验证 |
| 外部修改 | `external_modification_blocks_stale_store_saves_and_keeps_new_bytes`、`external_creation_or_deletion_blocks_stale_missing_and_loaded_stores`、前端冲突重载/重试 | 已验证 |
| 过期修订号 | `revisions_reject_stale_submissions_and_advance_on_load_and_commit`、批处理过期拒绝、前端过期修订号刷新重试 | 已验证 |
| 写保护 | `write_protected_loaded_journal_rejects_session_writes`、首次迁移失败写保护、前端写保护禁用与只读预览、真实 `review25` 目录只读设置写失败不碰日志 | 已验证 |
| 原子保存 | 同目录独占临时文件 + `sync_all` + 原子重命名 + 目录同步、`updates_persist_atomically_and_reload_after_restart`、设置与日志分离持久化 | 已验证 |
| 失败回滚 | `failed_save_rolls_back_memory_state`、`batch_commits_multiple_changes_once_and_rolls_back_whole_batch`、`failed_save_reports_command_error_and_rolls_back_memory_and_revision`、设置错误保留内存值 | 已验证 |
| 旧版 `legacyDetail` | `v1_full_fixture_round_trip_preserves_semantics`、`clearing_legacy_reflection_keeps_detail_across_reload_and_remigration`、Swift 共享 fixture 测试 | 已验证 |
| 数据模式与路径隔离 | `production_uses_dedicated_directory_without_sample_import`、`demo_uses_separate_directory_and_seeds_sample_once`、`test_mode_requires_explicit_directory_and_does_not_seed`、`readonly_preview_never_creates_or_modifies_files`、`test_mode_rejects_symlink_with_parent_traversal_aliasing_protected_directory`、单实例模式/目录别名隔离、只读预览设置重合/父子/别名隔离 | 已验证 |
| 真实数据隔离 | 所有测试仅用 fixtures/临时目录；未读写 `~/Library/Application Support/DeskTodo*` | 已验证 |

### 界面验收（真实 Tauri WebView，本地 macOS Apple Silicon）

- **功能与交互流（`ui26`，独立临时数据目录，报告 `report26-ui26-final.json`）**：同一主窗口内完成一级/二级导航与操作；OS 层仅 1 个主窗口；快速记录填入长中文草稿后中文组合态回车被忽略、提交后输入框清空且完整文本持久化并渲染；草稿在月日志/日记与合集/日志切换后均保留；行内编辑自动聚焦、Esc 取消恢复原文、Enter 保存长中文标题并持久化；滚动位置 140→140 恢复；归属事件行内面板改归属后持久化 `eventId`；任务完成→重开状态回到 `open`；索引搜索“跨平台”得到 5 条结果且仍在同一窗口。
- **布局矩阵（`ui26layout:<size>`，报告 `report26-ui26layout-{min,default,wide,tall}.json`，重新运行于 2026-12-25 17:06）**：4 种窗口尺寸（默认 `376×620`、最小 `320×380`、宽 `760×508`、高 `400×768` 逻辑像素）× 6 档字体（75%/100%/125%/150%/175%/200%）× 13 个界面状态（日记、日迁移面板、月日志、月归属面板、未来日志、未来移到面板、合集列表、合集详情、合集迁移面板、索引、外观设置、设置错误对话框、主窗口设置错误横幅）= **312 次审计，0 项问题**；四份报告各 6 个字体组合 × 13 状态 = 78 条（合计 312），其中设置错误对话框与主窗口设置错误横幅在全部 6 档字体（不仅是 200%）均执行审计。检查项：文档/主滚动区横向溢出、外层纵向裁切、按钮裁切/重叠/越界、控件过小或越界、文本裁切/横向溢出、对话框溢出。`min`/`tall` 的 200% 字体下各 8 个关键状态保存真实窗口截图（`/tmp/desktodo-25-smoke/shots/ui26-*`，16 张 gate 均返回 `ok`）；极端情况下通过换行与纵向滚动保证完整可操作，无横向溢出。
- **设置错误状态**：最小窗口 200% 字体同时存在迁移提示时，设置错误横幅位于可滚动外层（`scrollHeight 772 > clientHeight 348`，`overflow-y: auto`），重试按钮可通过外层滚动到达；`review25` 最终复跑确认只读目录下 150% 内存生效、磁盘保持旧值、`journal.json` 哈希不变、重试后清除错误并写入 150% 且重启恢复。`review26_error_banner` 在只读数据目录下重置窗口大小触发几何写失败：`revision=1`、`settingsError=Permission denied (os error 13)`、横幅即时可见；恢复目录并重置位置后 `revision=2`、错误清除、横幅消失、`settings.json` 保存实际 frame，`journal.json` SHA-256 仍为 `8541fbf8…c0418`；重启 `review26_after_error` 恢复实际 frame 且错误为空。
- **本轮真实窗口回归（报告 `out26-review26_*.out`、`out26-duplicate_review26_final.out`，独立临时目录）**：`review26_reset` 从预置 `900×1000 @ (200,200)` 重置大小得到实际 `752×1240 @ (200,200)`（revision 1），再重置位置得到 `752×1240 @ (3032,116)`（revision 2），设置与重启恢复一致且日志哈希不变；`review26_preview` 以 `DESKTODO_TAURI_MODE=readonly`、`HOME`/数据目录=预览树、预览树内含候选 runtime/readonly-settings 目录与指向树外目标的符号链接，修改外观（1.25 深色）及重置大小/位置后退出，`before.json`/`after1.json`/`after2.json` 树快照逐字节相同（路径、哈希、权限、符号链接目标均未变，树外目标内容未变），设置写入预览树外的临时安全目录并在 `review26_preview_restart` 恢复 1.25 深色与实际 frame；`duplicate_primary` 关闭按钮隐藏（`visible=false`）后第二个进程约 1.1s 退出码 0，主窗口恢复 `visible=true`、frame 保持 `3032,116`、`752×1240`、无残留进程；`review26_first_launch` 全新 `HOME` 与临时目录启动前 runtime 不存在，同时启动两个进程（A=58996、B=58997），`lsof` 显示仅 A 持有锁且仅 A 存活，A 报告可见、B 经正常激活退出 0；退出后信息 `.json` 已清理、仅保留解锁的 0600 锁文件，仅一个 `review26_first_launch` 报告事件；`review26_error_banner` 见上。
- **其他真实窗口回归**（同一独立目录，报告 `report26-*.json`）：`review25` 最终复跑通过（Tauri 运行时 DOM 快捷键不触发；设置写失败/重试/日志哈希不变；快速双击置顶回原值且层一致）；`geometry`（重置位置/大小、三次置顶状态同步）、`offscreen`（离屏 frame 回主屏默认）、`dpi_restore`（1x 保存 frame 在 2x 重算为 `752×1240` 并持久化实际读回）、`multimonitor`（第二显示器恢复与重置）、`duplicate_primary`（旧版本 0.25s 退出、隐藏主窗口显示且 frame 保持 `3032,116`）、`bundle_hide_reopen`（最新代码捆绑应用关闭按钮隐藏两次、LaunchServices 重新打开均显示并聚焦、位置/大小/置顶保留）、`corrupt`/`after_corrupt`（损坏设置回退默认、日志哈希不变、写新值后重启恢复）。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **153** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 38、`desktodo-desktop` 89）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建、`pnpm --filter desktop-sticky-note tauri:build:debug` 通过；Swift 原实现未改动，`swift test` **49** 项与 `.build/debug/DeskTodo --self-test` **351** 项通过。

### 平台验收矩阵

| 平台 | 自动化测试与构建 | 真实窗口自动验收（本机 Tauri WebView） | 真实桌面人工项 | 状态 |
| --- | --- | --- | --- | --- |
| macOS Apple Silicon | 本机 Apple M4（arm64，macOS 26.7.2）：Swift 49 / self-test 351、Rust 153（desktop 89）、Vitest 83、Tauri debug 构建均通过 | 已验证：几何/离屏/跨 DPI 帧恢复/真实双显示器/重复启动/LaunchServices 隐藏重新打开/损坏设置/`review25`/`ui26`/312 项布局审计；本轮 `review26_reset`/`review26_error_banner`/`review26_preview` 零写入/隐藏主窗口重复启动/首次并发启动 | 托盘菜单鼠标点击、原生菜单物理键盘加速、物理拔插显示器与跨物理 DPI 显示器拖拽、真实鼠标点击关闭/最小化、真实最小化后重复启动 → **未执行（待人工验收）**（本机 `AXIsProcessTrusted=false`，无 AX/CG 事件权限） | 自动化与隐藏重复启动通过；人工项未执行 |
| macOS Intel | CI `macos-15-intel` 运行 Swift build/test/self-test、Rust workspace 测试、前端测试/构建与 Tauri debug 构建；三平台 CI 结果见交付记录/最新 GitHub Actions | 未在 Intel 真机执行 → **未执行（待实机验收）** | 同 macOS Apple Silicon 人工项 → **未执行（待实机验收）** | CI 结果见交付记录；实机项未执行 |
| Windows | CI `windows-latest` 运行 Rust workspace 测试、前端测试/构建与 Tauri debug 构建；三平台 CI 结果见交付记录/最新 GitHub Actions | 未执行（无 Windows 真机）→ **未执行（待实机验收）** | 托盘鼠标点击、置顶、关闭隐藏/重新激活、重复启动（含最小化）、退出、缩放、多显示器、跨 DPI、热插拔、Windows 原子替换/权限语义 → **未执行（待实机验收）** | CI 结果见交付记录；实机项未执行 |
| Linux | CI `ubuntu-latest` 运行 Rust workspace 测试、前端测试/构建与 Tauri debug 构建；`hide_strategy` 单元测试验证 Linux 始终最小化降级；三平台 CI 结果见交付记录/最新 GitHub Actions | 未执行（无 Linux 桌面会话）→ **未执行（待实机验收）** | 真实桌面（含无托盘环境最小化降级）、托盘鼠标点击、快捷键、隐藏/重新激活、重复启动（含最小化）、退出、缩放、多显示器、跨 DPI、热插拔 → **未执行（待实机验收）** | CI 结果见交付记录；实机项未执行 |

#### 待实机验收记录与可执行步骤

| 项目 | 平台 / 系统与桌面环境 | 结果 | 证据或说明 |
| --- | --- | --- | --- |
| 4 尺寸 × 6 字体 × 13 状态布局审计（312 条） | macOS Apple Silicon / macOS 26.7.2，独立临时数据目录，真实 Tauri WebView | **通过** | 4 份 `report26-ui26layout-*.json` 各 78 条、0 问题；设置错误对话框/横幅已覆盖全部 6 档字体；`min`/`tall` 200% 16 张 gate 截图均为 `ok` |
| 窗口重置大小/位置（异步确认与持久化） | macOS Apple Silicon / 同上 | **通过** | `out26-review26_reset.out`：`900×1000 @ (200,200)` → 重置大小 `752×1240 @ (200,200)` → 重置位置 `752×1240 @ (3032,116)`，`journal.json` 哈希不变 |
| 只读预览全目录零写入 | macOS Apple Silicon / 同上，`readonly` 模式与独立 `HOME`/`TMPDIR` | **通过** | `before.json`/`after1.json`/`after2.json` 完全一致（含候选 runtime/readonly-settings、符号链接与树外目标）；1.25 深色重启恢复 |
| 主窗口隐藏后重复启动 | macOS Apple Silicon / 同上 | **通过** | `out26-duplicate_review26_final.out`：隐藏后第二个进程退出 0、窗口恢复可见、frame 保持、无残留进程 |
| 主窗口最小化后重复启动 | macOS Apple Silicon / 同上 | **未执行** | 本机无 AX/CG 自动化权限；`activation_requires_confirmed_visible_window_for_hidden_minimized_and_failures` 单元测试覆盖最小化恢复与失败注入，真实鼠标最小化留待人工 |
| 主窗口设置保存失败/恢复横幅 | macOS Apple Silicon / 同上，数据目录 `chmod 555` → `755` | **通过** | `out26-review26_error_banner.out` 与 `out26-review26_after_error.out`：revision 1 错误横幅可见、revision 2 错误清除横幅消失、磁盘 frame 与重启一致、日志哈希不变 |
| 首次并发启动（运行目录初始不存在） | macOS Apple Silicon / 全新 `HOME`、临时数据目录 | **通过** | `out26-review26_first_launch.out`：两进程同时启动，仅 A(58996) 持锁并存活，B 正常激活退出 0，退出后仅剩 0600 锁文件，信息标记已清理 |
| 托盘点击、原生菜单物理快捷键、物理拖动/点击关闭最小化、物理热插拔/跨物理 DPI 拖拽 | macOS Apple Silicon / 桌面会话（本机 `AXIsProcessTrusted=false`） | **未执行** | 无辅助功能/屏幕事件授权，不能模拟真实鼠标键盘与物理热插拔；自动逻辑由单元/前端与 `review25` 覆盖 |
| 上述真实窗口/人工项、布局矩阵 | macOS Intel / 待指定 Intel 真机与 macOS 桌面会话 | **未执行** | CI 仅验证构建与自动化测试（以推送后 CI 记录为准），不作为真机人工验收 |
| 上述真实窗口/人工项、布局矩阵 | Windows / 待指定 Windows 10/11 桌面会话（含 WebView2） | **未执行** | CI 仅验证构建与自动化测试（以推送后 CI 记录为准） |
| 上述真实窗口/人工项、布局矩阵 | Linux / 待指定带桌面会话的发行版（含无托盘桌面与 WebKitGTK） | **未执行** | CI 仅验证构建与自动化测试（以推送后 CI 记录为准） |

以下步骤供硬件/授权就绪后在对应平台直接执行（每次使用独立临时数据目录，不接触真实用户数据）：

1. **macOS（Apple Silicon/Intel）**：`pnpm install --frozen-lockfile && pnpm --filter desktop-sticky-note tauri:build:debug`；启动 `DESKTODO_TAURI_MODE=test DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-manual-data ./target/debug/desktodo-desktop`（Intel 同样构建即可）。分别验证：① 拖动标题栏与四边缩放；② 点击托盘图标打开菜单并逐项点击「显示窗口/隐藏窗口/始终置顶/恢复默认位置/外观设置…/恢复默认窗口大小/退出」；③ 使用物理 `⌘W` 隐藏、再点 Dock 或再次启动恢复，物理 `⌘1/2/3/N/,/=/−/0/Q`；④ 真实鼠标点关闭与最小化，最小化后运行第二个 `desktodo-desktop` 进程确认恢复且旧进程退出 0；⑤ 系统设置切 75%/100%/125%/150%/175%/200% 并逐页/内联面板检查无横向滚动、无按钮裁切或重叠；⑥ 在数据目录只读（`chmod 555 /tmp/desktodo-manual-data`）下修改字体/重置窗口，确认错误横幅出现，恢复 `chmod 755` 后重试消失；⑦ 外接显示器拖拽窗口并拔插显示器后确认窗口仍可见；⑧ `swift test` 与 `.build/debug/DeskTodo --self-test`。
2. **Windows（PowerShell）**：`pnpm install --frozen-lockfile; pnpm --filter desktop-sticky-note tauri:build:debug`；设置 `$env:DESKTODO_TAURI_MODE='test'; $env:DESKTODO_TAURI_DATA_DIR="$env:TEMP\desktodo-manual-data"` 后运行 `target\debug\desktodo-desktop.exe`。重复与 macOS 相同的窗口拖动/缩放、托盘点击、隐藏/最小化后重复启动、`Ctrl+W/1/2/3/N/,/=/−/0/Q`、系统字体缩放、只读目录下设置错误横幅与重试、多显示器/跨 DPI 拖动及热插拔、退出清理；另确认原子替换与权限错误提示符合预期。
3. **Linux（图形会话；无托盘会话另测）**：`pnpm install --frozen-lockfile && pnpm --filter desktop-sticky-note tauri:build:debug`；`DESKTODO_TAURI_MODE=test DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-manual-data ./target/debug/desktodo-desktop`。验证窗口拖动/缩放、关闭窗口在无托盘时最小化到任务栏且可从任务栏恢复、有托盘时托盘菜单逐项点击、`Ctrl+W/...`、最小化/隐藏后重复启动、字体缩放 75%–200% 全页面与内联面板、只读目录下设置错误横幅/重试及重启恢复、多显示器/跨 DPI 与热插拔。
4. **只读预览专项（三平台）**：准备独立预览目录 `/tmp/desktodo-preview/home`（内含 `journal.json`、候选 `Library/Caches/com.desktodo.tauri/runtime`、候选 `readonly-settings` 目录与指向树外目标的符号链接）及独立 `TMPDIR`；以 `DESKTODO_TAURI_MODE=readonly`、`HOME=/tmp/desktodo-preview/home`、`DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-preview/home`、`TMPDIR=/tmp/desktodo-preview/tmp` 启动，修改字体/外观并重置窗口大小/位置后退出，确认预览树文件哈希、权限、符号链接目标未变；重启确认外观与实际 frame 从树外安全设置恢复；若所有设置候选都被预览范围覆盖，确认窗口仍可调整外观且在会话内存生效。

### 未解决问题与范围限制

- 本机未授予辅助功能权限，无法自动点击菜单栏托盘、原生菜单与模拟物理键盘/鼠标；这些真实桌面交互已明确标记「待人工验收」，不以 CI 构建或单元测试替代。
- 真实物理热插拔与跨不同 DPI 显示器的拖拽未在本机执行；已用离屏恢复、1x→2x 保存 frame 重算、真实双显示器放置/重置覆盖逻辑，剩余标记「待人工验收」。
- Windows/Linux 的真实桌面交互（含 Linux 无托盘降级）与 macOS Intel 真机交互未执行，标记「待人工验收」；Windows/Linux/macOS Intel 的自动测试与构建结果以推送后三平台 CI 实际记录为准。
- Apple Silicon GitHub Actions 运行器在当前账户下不可用，CI 固定 macOS Intel 运行器；本地 Apple Silicon 真机验证不能替代 Intel 真机验收。
- 移动端、安装包发布、SQLite/云同步/账户系统、番茄钟等业务功能按范围限制未开始。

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
apps/desktop/                    # Tauri 2 + React + TypeScript 阶段 2.1 桌面壳
├── src/                         # React 主窗口/日记页/快速记录、外观接口与 bridge/journal.ts
└── src-tauri/                   # Tauri 入口、独立数据目录、会话状态与命令层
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

### 跨平台工程历史记录（阶段 2.0–2.4，本地 macOS 已实际执行）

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

- 以下计数为阶段 2.0–2.4 当时记录；阶段 2.6 审查收尾后的最新自动化结果见「阶段 2.6 审查收尾」（Rust 153 项、Vitest 83 项）。Rust workspace：103 项测试通过（`desktodo-core` 核心规则 12 + 时区 5 = 17；`desktodo-storage-json` 基础 fixture 11 + 跨语言 manifest 3 + `safety_regressions` 9 + `session_safety` 12 + 写入基础收尾单元测试 3 = 38；`desktodo-contracts` 8；`desktodo-desktop` 8 项路径/启动 + 32 项命令层与启动 = 40），`cargo fmt` 与 Clippy `-D warnings` 通过；Windows 会跳过 Unix 专属符号链接/权限失败测试。
- 写入安全回归覆盖：NotLoaded 拒绝所有直接修改并保留已有文件；只读预览对有效/损坏/缺失日志不创建目录、锁、备份且不写入、不迁移；磁盘外部修改/创建/删除后拒绝过期内存覆盖且保留新字节；迁移遇外部修改在创建备份前拒绝；单实例锁阻止第二个可写实例、释放后可重新打开；操作锁竞争阻止加载/快照/写入/迁移；4 线程并发写入 20 条合集无丢失；并发迁移仅执行一次；会话迁移重载外部日志；写保护日志拒绝会话写入；保存指纹来自写入字节且替换前二次核对、损坏恢复前外部修改拒绝且不备份、只读损坏保留观察指纹；修订号拒绝过期提交并在加载/提交递增、批量事务一次提交与整体回滚；Test 模式拒绝 Swift/Tauri 目录、Demo 播种在实例锁之后。
- 时区兼容：`desktodo-core` 与 `desktodo-storage-json` 覆盖 UTC 日期跨日/跨年、午夜边界、纽约/柏林/悉尼的夏令时开始/结束偏移切换、固定偏移与命名时区差异、系统时区、旧版待办迁移、索引回退月份与合集删除日期；Swift `TimeZoneCompatibilityTests`（3 项）用 `Calendar.weeklyPlan(timeZone:)` 对同一批午夜/跨日/DST/旧版迁移/合集日期断言一致语义；`swift test` 共 49 项通过（23 项核心/迁移/跨语言 manifest + 20 项布局 + 3 项时区）。
- Swift `--self-test`：351 项真实 AppKit 视图交互与布局检查通过，确认原 Swift 界面未被破坏。
- 跨语言兼容：Swift 与 Rust 仍共同读取 `fixtures/compat/cross-language-v1.json`，对同一完整日志、旧版迁移结果与 9 个失败/恢复样本断言同等语义与字节保护。
- 阶段 2.1–2.4 命令层（`desktodo-desktop` 26 项）：快速记录符号解析/空白压缩/类型覆盖/记录日期规则、完成/删除/取消/重开/迁移/移到、跨重启持久化恢复、写保护/外部修改/只读拒绝、旧版迁移重试与启动迁移报告、日期与月份运算、月日志/未来日志添加、批量迁移一次提交与失败整体回滚（含 Unix 权限失败）、月历高亮/今日/反思标记、未来范围与行内目标默认日期；同锁快照会话测试验证提交与结果快照期间操作锁持续持有；路径测试覆盖符号链接与 `..` 混合绕过拒绝；启动测试覆盖旧数据先迁移、部分失败报告/待迁移与后续普通写入不阻断重试、Demo 遇旧数据不播种示例。
- 契约与前端：`desktodo-contracts` 8 项测试校验生成的 `packages/contracts/src/index.ts`、`JournalSnapshot` camelCase 字段（含损坏备份名、`canRetryMigration`）、迁移报告、`readOnly`/`dataMode`/`writable`/`revision`/`today`、全部枚举、阶段 2.1–2.4 新命令与请求/响应 DTO 及 fixture 表面；前端 62 项 Vitest 覆盖主窗口/导航/快捷键、日记快速记录与草稿/滚动/日期保留、保存失败与过期修订号刷新、IME 组合态 Enter 防护、写保护与只读、加载/迁移报告与损坏备份提示、焦点/午夜日期刷新及失败重试、异步快照乱序、月日志月历高亮与日期跳转、月份切换与每月草稿、月日志快速记录与失败保留、月度批量迁移成功/失败、未来日志六卡与范围导航、未来卡片添加/失败保留、行内迁移/计划/移到及失败保留目标状态、完成/取消/重开/恢复/双向关联详情、迁移历史操作限制、合集 CRUD/确认/行内编辑/引用移除/内联面板失败与框外保存、索引搜索（含查询切换载入态）与四类目标跳转及草稿/选择/滚动/查询保留、阶段 2.3 编辑冲突与迁移历史保护、合集详情引用面板与列表/详情独立滚动、阶段 2.4 日/月反思草稿与失败重试、旧版月度复盘提示、完整行内条目编辑、快速记录合集/事件选择与内联创建、事件归属/取消/无操作与删除事件解除归属；TypeScript 检查与 Vite 生产构建通过。
- Tauri：debug 非打包构建成功；使用独立临时目录与 `DESKTODO_TAURI_MODE=test` 启动冒烟，进程保持运行，目录仅新增会话锁文件且未触碰真实 Swift 数据目录；阶段 2.2 收尾已用真实 Tauri WebView 验证月志/未来志 `scrollTop` 保存与重复恢复（月志 `5273/332` 高度恢复 `420`，未来志 `3709/332` 高度恢复 `500`）；阶段 2.3 真实 Tauri WebView 冒烟验证合集创建、归档/恢复、合集详情快速记录 `4→5` 条、行内编辑、移出引用后原条保留、索引关键词搜索与集合/月日志/日记跳转，报告 `ok=true`；阶段 2.4 真实 Tauri WebView 冒烟使用独立 `/tmp` 测试目录验证日/月反思保存与失败重试、按日期/月份草稿恢复与放弃、快速记录合集/事件选择与内联创建合集、事件归属/取消/删除事件解除归属、外部修改触发编辑冲突及重新载入/重试、合集列表 `180→180` 与详情 `320→320` 滚动恢复与合集详情引用其他活动合集，报告 `ok=true` 且最终 `journal.json` 字段持久化正确。
- CI：`.github/workflows/ci.yml` 配置 macOS（Swift + Rust + 前端 + Tauri）、Windows（Rust + 前端 + Tauri）、Linux（Rust + 前端 + Tauri）。本会话本地只能直接执行 macOS 命令；Windows/Linux 运行结果以 GitHub Actions 对 `codex/cross-platform-ui` 当前提交的实际记录为准，不在本地预先标记通过。Tauri 阶段 2.1 已使用独立临时目录做真实窗口启动与视觉冒烟；Windows/Linux 真实窗口、输入法组合态与全界面像素级验收尚未完成。
