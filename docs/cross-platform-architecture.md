# 跨平台迁移准备与架构设计

> 状态：阶段 0 数据安全修复已完成并推送 `codex/cross-platform-prep`（`9029e4f`）；阶段 1 已完成并推送 `codex/cross-platform-core`（`99b7b25`）；阶段 2.0 已在 `codex/cross-platform-ui` 完成写入安全基础并补充审查收尾提交（`f9ce42c`）；阶段 2.1 已完成主窗口、壳层导航、日记日期切换、快速记录、条目列表、完成任务/删除、写保护与失败反馈、修订号校验与命令层注册，其收尾修复已独立提交 `14c34a9`；阶段 2.2 已完成月日志、月度日历、月度查询与任务展示、未来日志月份卡片/范围管理、行内任务操作面板、批量迁移与双向关联，其审查收尾修复已独立提交 `a1cc4dc`；阶段 2.3 已完成合集管理与索引迁移（合集 CRUD/归档/删除确认、详情快速记录与行内编辑、引用与原子内联编辑、移出引用保留原记录、索引搜索与同窗口跳转、状态保留），其审查收尾已独立提交 `e2cdf30`（编辑基准冲突检测、迁移链类型与删除目标保护、合集详情引用面板与独立滚动）；阶段 2.4 已完成日/月反思编辑、统一完整行内条目编辑、快速记录合集/事件选择与内联创建合集、任务归属事件行内面板及删除事件解除归属，并作为独立提交保留；阶段 2.4 审查收尾已独立提交（`b5668e3`），补齐月度反思完整字段基准、日/月反思同字段冲突检测与重载重试、旧版 `legacyDetail` 清空保护，以及迁移目标/普通计划任务的事件与合集操作放行；阶段 2.5 已完成跨平台桌面系统交互（窗口几何/多显示器/DPI、全局字体与外观设置、始终置顶、Tauri 2 托盘与后台行为、单实例、跨平台快捷键及独立设置持久化）并作为独立提交保留；阶段 2.5 审查收尾已独立提交 `d32b09a`（几何实际读回、Linux 托盘降级、只读预览设置隔离、设置错误/重试、前端 revision 裁决、Tauri 运行时快捷键去重与单实例私有协议）；阶段 2.6 已完成全量对照验收并作为独立提交保留（功能矩阵、数据安全回归、312 项真实窗口布局审计与平台矩阵见 6.2.2）；阶段 3 及以后尚未开始。
>
> 保留现有 Swift 项目完整可运行；不直接修改 `main`；不引入 SQLite、云同步、账户系统或移动端适配；不恢复已移除的番茄钟/周期任务/分类统计业务；不覆盖 Swift 原始用户数据目录。
>
> 目标技术栈：Tauri 2 + React + TypeScript + Rust；桌面优先 macOS / Windows / Linux，移动端后续单独适配触屏与响应式布局。

## 1. 当前架构分析

### 1.1 现有模块

| 层 | 路径 | 职责 |
| --- | --- | --- |
| 纯逻辑核心 | `Sources/DeskTodoCore/BulletJournal.swift` | 月/日期模型、条目（任务/事件/笔记）、状态（未完成/完成/取消/迁移/计划）、位置（日记/月日志/未来日志/合集）、合集、日/月反思、旧版详情、校验与规范化 |
| 存储与业务状态 | `Sources/DeskTodoCore/BulletJournalStore.swift` | 同步加载/保存 `journal.json`，查询，所有条目/合集/反思变更，任务归属事件、状态流转、迁移关联、合集引用、快照回滚 |
| 快速记录解析 | `Sources/DeskTodoCore/RapidLogParser.swift` | `•` 任务、`○` 事件、`–` 笔记前缀解析 |
| 旧数据迁移 | `Sources/DeskTodoCore/JournalMigration.swift` | 读取 `todos.json` / `weekly-plans.json`，备份、转换、保留旧记录为只读 `legacyDetail`、记录迁移状态 |
| 旧模型 | `Sources/DeskTodoCore/TodoItem.swift`、`WeeklyPlan.swift` | 仅用于旧数据解码的待办、分类、周期任务/模板/执行/计时/周复盘/例外模型；以及 `LocalDate` 等基础类型 |
| 窗口布局纯逻辑 | `Sources/DeskTodoCore/DisplayLayout.swift` | 窗口尺寸限制、缩放、屏幕可见范围、字体缩放规则 |
| macOS 应用壳 | `Sources/DeskTodo/App/*` | 启动顺序、路径、单实例、设置、后台启动、菜单、置顶、托盘、快捷键、自测入口 |
| AppKit 界面 | `Sources/DeskTodo/UI/*` | 顶部标签、日记/月日志/未来日志、合集、索引、快速记录输入、行内操作面板、标题行内编辑、反思、外观/字体缩放、拖拽调整窗口 |

现有设计已经是“纯 Foundation 核心 + AppKit 表现层”的分层，业务规则集中在 `BulletJournalStore` 与 `BulletJournal`，这对迁移到 Rust 核心是有利的。主要迁移难点是：当前 Store 同时承担业务规则和 JSON 持久化，AppKit 视图同时负责交互状态与部分展示规则。

### 1.2 数据流与持久化

1. 启动时取得数据目录与单实例锁，创建设置存储与 `BulletJournalStore`。
2. `store.load()` 读取 `journal.json`：JSON 语法损坏进入损坏恢复；语法合法但版本不符进入 `.unsupportedVersion`、未知字段进入 `.unknownField`、未知枚举字符串进入 `.unknownEnumValue`、缺少必要字段/字段类型不兼容/嵌套字段值不合法进入 `.incompatibleStructure`。后四者进入写保护，原文件字节保持不变且不生成损坏备份。
3. 仅在“确实全新、没有旧版文件”的数据目录显式创建空 `journal.json`。
4. `JournalMigration.migrateIfNeeded` 读取旧文件：重试前若磁盘上已出现 `journal.json`（包括用户恢复的数据），先重新载入磁盘状态，禁止用旧内存状态覆盖；再备份本次尝试的旧文件，解析并合并，写入 `journal.json`，把失败来源记录到 `migrationState.pendingSources`。首次迁移备份失败且尚无迁移状态时，不创建 `journal.json`，通过 `blockWritesForMigrationFailure` 锁定所有普通业务写入，重启后仍可继续重试迁移。
5. 每次变更基于当前快照修改内存状态，然后同步原子写入 `journal.json`；普通提交若处于写保护、写入失败或回滚条件满足，恢复内存状态并保留错误信息；只有重试迁移的 `installMigration` 可写入并在成功后解除首次迁移失败锁。
6. 写保护时界面顶部持续显示 `WriteProtectionBanner` 的标题、原因与「重新尝试迁移 / 重新载入」入口，并禁用所有不可执行的业务修改控件；窗口控制、页签导航、索引查看与外观设置保持可用。
7. 退出或窗口变化时保存 `settings.json`（独立于 `journal.json`）。

### 1.3 本次修复的问题

| 问题 | 修复前 | 修复后 |
| --- | --- | --- |
| 加载缺失文件时隐式创建空日志 | `load()` 在文件不存在时直接 `persist()` 创建空 `journal.json`，迁移中止后会阻断后续重试 | `load()` 对缺失文件只进入 `.missing`；`initializeEmptyJournalIfNeeded()` 只允许在真正全新目录显式调用 |
| 不支持版本与损坏混为一谈 | 版本不符抛出普通错误，被损坏恢复流程捕获，可能备份后覆盖原文件 | 先探测 `version`：版本不符进入 `.unsupportedVersion`，禁止写入、不备份/不改写/不替换原文件；未知字段进入 `.unknownField` 同样保护 |
| 未知枚举值被当作损坏恢复 | 合法 JSON 中不认识的类型/状态/位置字符串解码失败，进入损坏恢复路径并可能生成备份 | 读取前扫描 `entries[].kind`、`entries[].state`、`entries[].location.kind`，未知枚举字符串进入 `.unknownEnumValue` 兼容性写保护：禁止写入、不生成损坏备份、原文件字节不变，与 JSON 语法损坏分开 |
| 结构不兼容被当作 JSON 损坏 | 语法合法但缺少必要字段、字段类型错误或嵌套值不合法时，`JSONDecoder` 抛错被损坏恢复捕获，备份后可能覆盖原文件 | 先做 JSON 语法解析；语法合法后对根结构、version 类型、未知字段/枚举及 Codable 解码错误统一分类，结构问题进入 `.incompatibleStructure` 写保护：原字节不变、无损坏备份、普通写入被拒绝 |
| 迁移重试使用过期内存状态 | 首次迁移失败后，重试直接按内存空状态重新安装，可能覆盖用户刚恢复的 `journal.json` | 迁移重试前调用 `reloadJournalFromDiskIfPresent()` 重新检查磁盘；若有效日志已出现则重新载入并停止覆盖迁移，保护恢复数据 |
| 首次迁移失败后仍可写入空日志 | 备份/安装失败后没有迁移状态，普通新增操作可创建或修改 `journal.json` | 仅在 `migrationState == nil && isEmptyJournal` 的首次迁移失败时设置迁移失败写保护；普通 `commit` 全部拒绝且不触碰磁盘，重启后 `migrateIfNeeded` 仍可重试并在成功安装后解除写保护 |
| 部分迁移失败后不再重试 | 只要 `journal.json` 存在就直接返回，失败来源没有持久记录 | 新增 `pendingSources`，记录失败文件、错误与尝试时间；下次启动只重试待处理文件，已成功来源不重复导入；旧状态文件和旧版空占位也能推断/恢复 |
| 损坏备份可能覆盖旧备份 | 同名备份存在时先删除再复制 | 使用 `journal.corrupt-<epoch>[-n].json` 唯一命名，不删除已有备份；备份失败则禁止写入 |
| 未知字段会被静默丢弃 | 合成 `Codable` 读取后再次保存会丢掉不认识的字段 | v1 读取前校验允许的字段集合；不认识的字段拒绝写入并保留原文件；旧版记录 `rawJSON` 优先序列化原始 JSON，保留旧模型未识别的字段 |
| 备份失败后启动流程仍写空文件 | 迁移失败后启动流程接着调用 `load()` 创建空文件 | 启动改为先 `load()`，仅全新无旧数据时初始化；备份失败时保持没有 `journal.json`，原旧文件和备份均保留，并通过写保护横幅提示重试迁移 |
| 新增周的月度反思覆盖/重复 | 同月已有用户月度反思时直接追加新条目，导致同月多条记录或历史周复盘丢失 | 按月份查找唯一月度反思并原地合并：保留用户当前回顾与下月目标开头，在 `【旧版周复盘·迁移合并】`/`【旧版周目标·迁移合并】` 标记后追加历史周复盘/目标；`legacyDetail` 保留完整原始周 JSON；通过来源与 rawJSON 相等以及文本去重保证重复重试不重复追加 |

### 1.4 备份、原子写入与回滚审查

- `journal.json` 写入使用 `Data.write(options: [.atomic])`：先写临时文件再替换，避免读到半截 JSON。
- 每次变更在内存快照之后执行；`commit` 失败会恢复条目、合集、反思、迁移状态与迁移失败锁到变更前，并调用 `onError`、更新 `lastSaveError`；存在 `writeProtection` 时普通 `commit` 在写盘前直接拒绝。
- 损坏日志（仅 JSON 语法无法解析）会先复制为独立备份；备份失败则进入写保护（`writesBlocked`），不覆盖原文件。版本不支持、未知字段、未知枚举值、结构不兼容均不生成损坏备份，原文件字节保持不变。
- 旧文件迁移只读原文件，备份文件名带时间戳并在冲突时追加随机后缀，不删除旧备份；首次迁移失败后的重试是唯一允许在迁移失败锁下写入的路径，安装成功即清除迁移失败消息。
- 仍需在跨平台阶段注意：当前权限 `chmod 0600` 是尽力而为；Windows 的原子替换/权限语义与 POSIX 不同；`settings.json` 目前仍是独立、未版本化的宽松设置文件，未纳入本次 journal 写保护范围。迁移时应把设置文件也纳入版本/备份策略，或保持与业务数据隔离且失败时可回退默认值。

### 1.5 已移除功能与历史数据处置

| 旧功能 | 当前状态 | 历史数据 |
| --- | --- | --- |
| 番茄钟 / 计时器 | 新界面不再提供计时器、底栏和运行态调度；不会恢复任何旧计时器 | 旧 `WeeklyTaskTimer`、执行记录与快照仍被迁移解码；条目 `legacyDetail.rawJSON` 保留；摘要注明“保留旧计时快照（不继续运行）” |
| 实际任务时间记录 | 不再进行新的计时统计 | `actualMinutes`、`manualActualMinutes`、`actualMinutesMigration`、`executions` 保留在原始 JSON 与摘要中 |
| 分类统计 | 原分类统计/时间统计页面和专用 store 已移除 | `TaskCategory` 迁移为合集（保留 UUID、名称、颜色），来源周计划的分类归属转为合集引用；原统计不重新启用 |
| 周期任务 / 模板 | 不恢复模板调度或自动生成 | 模板归档到「旧版周期模板」合集作为笔记条目；周期任务实例迁入对应日期日记；含例外但没有复盘的周归入「旧版周计划归档」合集，原始周 JSON 保留 |
| 周复盘 | 不恢复周计划页面 | 同月周复盘合并进该月唯一月度反思：保留用户已有内容并加合并标记追加旧复盘/目标，保留完整原始周数据作为只读 `legacyDetail`，重复重试不重复追加 |

本次没有恢复或删除这些功能的原始历史文件/字段；原文件保持原样，迁移只写入新日志中的只读历史详情。

### 1.6 阶段 2.0 业务写入安全实现

- **唯一 Store 与会话串行化**：`JournalSession` 持有唯一 `JournalStore`（`Mutex` 串行化所有 `load`/`snapshot`/`write`/`migrate`）；Tauri `AppState` 由 managed state 统一持有 `Arc<JournalSession>`，不允许界面各自创建 Store 或直接读写 `journal.json`。
- **进程间锁与单实例**：可写会话在数据目录打开并在生命周期内持有 `instance.lock` 独占锁（第二个可写会话返回 `InstanceAlreadyRunning`）；每次操作另取 `journal.lock` 独占锁（竞争返回 `OperationLocked`）后围绕磁盘加载/保存/迁移执行。锁通过 `fs4` 跨 macOS/Windows/Linux；只读预览不创建、不持有任何锁文件。
- **NotLoaded 写保护**：`JournalStore` 在 `NotLoaded` 状态拒绝所有业务修改、空日志初始化和直接持久化，内存修改在提交失败时回滚；已有 `journal.json` 字节保持不变。
- **外部修改检测**：每次成功 `load`/保存记录磁盘字节指纹（长度 + FNV-1a 内容哈希，含 Missing/Unreadable 状态）；后续写入前比较当前磁盘，若不同则设置 `WriteProtectionKind::ExternalModification` 并拒绝过期内存提交，保留磁盘新字节；保存成功后的指纹直接取本次实际写入字节，并在 `NamedTempFile::persist` 原子替换前再次核对磁盘（失败保持外部字节并清理临时文件）；损坏日志恢复前再次核对并备份先前观察到的原始字节，外部已变化则拒绝写入/备份；只读损坏保留观察指纹且不写盘；读取快照或迁移前若发现外部变化/未加载则先重新载入，禁止把旧内存状态写回。
- **修订号与事务边界**：`JournalStore::revision` 在每次加载/重载和成功提交时递增；会话快照暴露修订号，编辑命令必须携带预期修订号，过期返回 `StaleRevision` 且不执行修改。`JournalSession::write(expected_revision, ...)` 对应单次写入；`JournalSession::batch(expected_revision, ...)` 在锁内对工作副本执行多项核心业务规则，仅一次原子提交、一次修订号递增，闭包错误/写保护/外部修改/保存失败均整体回滚数据与修订号。
- **只读预览隔离**：`DataMode::ReadOnlyPreview` / `JournalStore::with_read_only(true)` 不创建目录/锁/临时文件/备份，不写入、不清空、不删除、不迁移；损坏日志只报告读取提示，不复制损坏备份。
- **数据模式隔离**：Tauri `DataPlan` 分离 `production`（Tauri 专属应用数据目录、不播种样例）、`demo`（同级 `-demo` 目录、仅首次播种示例）、`test`（必须显式 `DESKTODO_TAURI_DATA_DIR`、不播种，并拒绝指向 Swift `DeskTodo`/`DeskTodo-Demo` 或 Tauri `production`/`demo` 目录及其子目录，经词法归一化、现有祖先 `canonicalize` 与 Windows 大小写规则比较）、`readonly`（显式目录只读预览、不创建目录/文件）；正式与 Demo 模式拒绝数据目录重定向，Demo 样例在可写会话取得实例锁后播种，任何模式不读写 Swift `DeskTodo` 目录。
- **契约与时区**：`JournalDataMode`、`readOnly`、`dataMode` 与 `WriteProtectionKind::externalModification` 同步生成 TypeScript 并以 fixture 表面测试约束；`LocalTimeZone` 支持固定偏移、IANA 命名时区与系统时区，旧版待办迁移、合集删除迁移日期、索引回退月份与时间戳月判断按真实 DST 规则换算，Swift 与 Rust 共用午夜/跨日/DST 测试场景。
- **命令边界**：阶段 2.0 当时只注册只读 `get_journal_snapshot`；阶段 2.1 在审查通过后注册带 `expectedRevision` 校验的日记读写命令，未迁移页面保持占位。

### 1.7 阶段 2.1 主界面与快速记录实现

- **同一窗口壳层**：`apps/desktop/src/App.tsx` 使用紧凑纸面布局（`styles.css`），登录后显示大号日期 masthead、今日/合集/索引状态、一级标签「日志/合集/索引」（`⌘`/`Ctrl+1/2/3`）与页脚摘要；所有页面在当前窗口内切换，无额外窗口。阶段 2.1 当时合集、索引、月日志、未来日志仅显示占位页，后续阶段 2.2–2.4 已完成迁移。
- **日记页**：`features/journal/DailyLog.tsx` 显示「日记」、图例、长日期、`‹ 前一天 / 今天 / 后一天 ›` 与 date 输入；日期切换调用 Rust `shift_local_date` 返回校验后的日期、星期与长日期标签。`groupDailyEntries` 复刻 Swift 的事件分组（事件顶层、归属任务二级缩进并带强调边框），详情显示合集引用、归属事件、迁移双向关联、旧版摘要与事件归属任务汇总。
- **快速记录**：`RapidLogPanel.tsx` 选择默认类型（任务/事件/笔记）、动态说明与可选记录日期（笔记隐藏并固定记录到当前日记）；提交原始文本给 Rust `add_rapid_entry`，由 `parse_rapid_log` 完成前缀/符号解析、空白规范化和空内容拒绝；任务/事件可按记录日期写入其他日记。输入框监听 `compositionstart/end`，Enter 在 `isComposing`/`keyCode 229` 时忽略，避免 macOS/Windows/Linux 中文输入法确认候选时误提交；失败保留草稿并显示红色反馈，成功清空。
- **条目操作**：任务行提供「完成/重开」与「删除」，删除使用行内二次确认（`删除这条记录？` + `「文本」删除后无法恢复。`，取消/删除按钮）。写保护或只读预览时 `snapshot.writable=false`，上述按钮、快速记录输入与类型/日期选择禁用；写保护横幅展示 `title：message`，按 `canRetryMigration` 调用 `retry_migration` 或 `reload_journal`。
- **命令层与契约**：`commands/journal.rs` 注册 `get_journal_snapshot`、`reload_journal`、`retry_migration`、`add_rapid_entry`、`toggle_task_completion`、`delete_entry`、`shift_local_date`；写入命令全部先经 `JournalSession::write(expected_revision, ...)` 的修订号/写保护/外部修改校验，单次原子提交并返回含新 `revision` 的快照。契约新增 `LocalDateView`、`AddRapidEntryRequest`、`ToggleTaskCompletionRequest`、`DeleteEntryRequest`、`ShiftLocalDateRequest` 与快照 `revision`/`today`/`writable` 字段；生成 TS 由 Rust 测试校验。
- **前端桥接与反馈**：`bridge/journal.ts` 是唯一 Tauri invoke 入口，React 不直接读盘也不复制业务解析；任何修改失败后保留输入并调用 `load_snapshot` 刷新最新修订号与写保护状态（过期修订号重试使用新修订号）。`app/appearance.ts` 预留全局 `--font-scale`（0.75–2.0、步进 0.05）与 `data-appearance` 设置接口及 Hook，页面尺寸统一基于缩放。
- **验证边界**：本阶段聚焦 macOS 本地执行的 Rust/Swift/前端/构建与临时目录冒烟；Windows/Linux 及真实三平台运行结果以 GitHub Actions 当前提交的实际记录为准，未做人工像素级全平台验收。

### 1.7.1 阶段 2.1 收尾修复（独立提交 `14c34a9`）

- **统一界面状态**：快速记录草稿、各页日期/月份/锚点、一级/二级页签与滚动位置提升到 `app/uiState.ts` 的 reducer；切换页面与保存失败均保留草稿，成功时仅当当前草稿仍等于已提交文本才清空（`clearDraftIfSubmitted`），避免覆盖新输入。
- **同锁快照与迁移**：`JournalSession::{write_with_snapshot, batch_with_snapshot, migrate_with_snapshot, load_with_snapshot}` 在操作锁内提交并构建结果快照，修复修改成功但独立取快照失败被误报为保存失败、重试重复写入的问题。Tauri 启动 `bootstrap` 在播种 Demo 或空初始化前检查旧数据，存在待迁移数据时跳过播种并执行迁移；迁移错误、部分失败、待重试来源和损坏备份文件名通过 `get_startup_migration_report` / `retry_migration` 的 `MigrationOutcomeView` 返回界面。
- **界面反馈与日期刷新**：`loadIssue`、损坏备份恢复、迁移错误/部分失败、写保护分别展示在 `SystemNotices`；跨午夜与窗口重新激活/可见性变化时由 `app/dateRefresh.ts` 重新获取快照，仅当用户仍在“今天”时更新当前日期，保留正在浏览的历史日期；历史日期日记页标题显示该日期 `记录（N）`。
- **路径安全回归**：`normalize_path` 自左向右逐组件归一化并规范化已有前缀，修复 Test 模式符号链接与 `..` 混合路径绕过受保护目录检查的问题，并在 Unix 下加入回归测试。

### 1.8 阶段 2.2 月日志与未来日志实现

- **核心与命令层**：Rust core 增加 `JournalMonth::checked_adding_months`、`LocalDate::weekday_index_from_monday` 与 `JournalData::open_tasks_in_month`（仅统计该月日记内未完成任务）。`commands/planning.rs` 注册 `add_monthly_entry`、`add_future_entry`、`cancel_entry`、`reopen_entry`、`migrate_entry`、`move_entry`、`migrate_month_open_tasks`、`get_month_calendar`、`get_future_range`、`get_task_action_options`；所有写入校验 `expectedRevision`，任务状态流转、迁移来源/目标双向关联、月/未来记录按日期归属由 Rust 规则完成。批量迁移使用 Rust `batch_with_snapshot` 事务，一次修订号递增，失败整体回滚。
- **契约与桥接**：`packages/contracts` 增加阶段 2.2 请求/视图 DTO 与命令常量并生成 TypeScript；`bridge/journal.ts` 仅作为 invoke 封装，React 不读写 `journal.json` 也不复制业务规则。
- **月日志**：`MonthlyLog.tsx` 通过 `get_month_calendar` 按偏移切换月份并展示月份标题、图例、`MonthCalendar`（周一起始、活动圆点/计数、今天高亮、日期按钮）与月份快速记录；月日志条目列表与“该月日记未完成任务”列表均可行内完成/取消/重开/迁移/计划/移到未来/删除，批量按钮“全部迁移到下月”仅在存在待办时显示并调用 Rust 批量事务。
- **未来日志**：`FutureLog.tsx` 通过 `get_future_range` 以六张 `.future-month-card` 月份卡片展示范围（数量、空态、条目），支持范围前后切换、每张卡片内快速记录，以及卡片内任务行内操作面板；月份切换保留各页面日期、月份、锚点、草稿和滚动位置。
- **行内操作面板**：`useInlinePalette.ts` 按任务状态从 Rust `get_task_action_options` 获取可执行动作；`InlineActionPanel.tsx` 在条目下方行内展开，支持迁移目标、计划日期/月份、移到未来月份、移除计划，默认目标由 options 直接推导，不弹出独立窗口；失败保留面板与草稿并显示反馈。
- **条目操作与关联展示**：`JournalEntryRow.tsx` 按状态提供完成/取消/重开/迁移/计划/移到未来/删除，详情展示合集、事件、嵌套任务、迁移来源与迁移目标，验证迁移双向关联；`useInlinePalette` 与 `JournalInlinePalette` 文案、按钮与空态对照 Swift `MonthlyLogView` / `FutureLogView` / `JournalInlinePalette`。
- **验证边界**：本地 macOS 实际通过 Rust workspace 测试、clippy、React Vitest/构建与 Tauri debug 构建及独立临时目录冒烟；Windows/Linux 与三平台完整结果以 GitHub Actions 对阶段 2.2 提交的实际记录为准。

### 1.9 阶段 2.2 审查收尾与阶段 2.3 合集和索引实现

- **迁移链与历史记录**：`JournalEntry::is_open_task` 排除存在 `migratedToId` 的记录；`set_task_state`/`toggle_task_completion`/`migrate_entry`/`move_entry` 拒绝重新激活历史迁移记录（`is_migration_history`），连续迁移保留 `migratedFromId`/`migratedToId` 双向链；前端 `JournalEntryRow.tsx` 同步隐藏重开、移到、迁移按钮；回归测试覆盖连续迁移、重复迁移、历史记录移动与跨重启恢复且不修改既有用户数据。
- **部分迁移重试**：`JournalMigrationState::needs_retry()`（`pendingSources` 非空或问题包含“迁移失败”）与写保护 `canRetryMigration` 共同生成快照 `canRetryMigration`（只读预览恒为 false）；`SystemNotices` 在可写且无持久写保护时显示「重新尝试迁移」；重试仍调用 `retry_migration` 通过 `migrate_with_snapshot` 同锁返回快照和报告，失败/成功均幂等保护用户新增条目。
- **异步快照与滚动**：`app/snapshotOrder.ts` 的 `shouldApplySnapshot` 以 revision 为主、请求序号为平局裁决，`App.tsx` 所有加载/刷新/写入结果统一走 `applySnapshot`；午夜刷新失败后在 `BACKGROUND_REFRESH_RETRY_MS` 后重试并保留历史日期草稿。月日志/未来日志通过 `useLayoutEffect` 在异步内容布局完成后调用 `onContentReady`，App 在等待期间清除截断滚动并忽略恢复阶段/程序化滚动事件，真实 Tauri WebView 冒烟验证通过。
- **合集命令与规则**：`crates/desktodo-core` 新增 `JournalData::set_entry_collections`：校验条目存在、忽略归属合集、去重、拒绝不存在/已归档目标，保留已有归档引用，在修改前完成全部校验并在无变化时返回 `Ok(false)`。`commands/collections.rs` 注册 `create_collection`、`update_collection`、`archive_collection`、`delete_collection`、`add_collection_entry`、`update_entry`、`update_entry_collections`、`remove_entry_from_collection`、`get_index`；每个写入都校验 `expectedRevision` 并由 `JournalSession::write_with_snapshot` 或 `batch_with_snapshot` 原子提交（批量引用编辑整体成功或回滚），删除合集按 `LocalTimeZone` 把自有条目移到创建当天日记并清除引用。
- **合集界面**：`features/journal/Collections.tsx` 实现列表/详情、名称校验、行内确认删除、归档恢复、详情快速记录、行内标题编辑（叉/勾、Enter/Esc、失焦提交、失败保留草稿）与引用移出；`JournalEntryRow.tsx` 增加「合集」「移出合集」操作；`InlineActionPanel.tsx` 增加合集勾选面板与框外保存，`useInlinePalette.ts` 对合集动作跳过目标日期选项加载；`uiState.ts` 保存合集选中项、表单草稿、合集快速记录草稿与索引查询。
- **索引**：`IndexView::from_data` 映射 Rust Core `JournalIndexItem`，`IndexTargetView` 支持 daily/monthly/future/collection（`collectionId` camelCase）；`IndexPage.tsx` 跟踪已加载查询避免旧结果配新摘要，按月份分组展示，`App.tsx` 的 `jumpToIndexTarget` 在同一窗口设置目标日期/月份/合集并把目标页滚动归零，同时保留其他页面独立状态。
- **验证**：本地 `cargo fmt`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets`（84 项）、Swift `swift test`（49 项）、`.build/debug/DeskTodo --self-test`（351 项）、前端 `vitest`（45 项）与 Vite 构建、Tauri debug 构建、独立临时目录启动及真实 Tauri WebView 合集/索引冒烟均通过；Windows/Linux 与三平台最终结果以本次 `codex/cross-platform-ui` 推送的 GitHub Actions 实际记录为准。

### 1.10 阶段 2.3 审查收尾与阶段 2.4 反思、完整行内编辑、快速记录与事件归属

- **阶段 2.3 审查收尾（`e2cdf30`）**：
  - 契约 `UpdateEntryRequest`/`UpdateEntryCollectionsRequest`/`UpdateCollectionRequest` 增加 `baseRevision` 与原始字段（`originalText`/`originalCollectionIds`/`originalName`/`originalColorHex`）；Rust 命令在 `JournalSession` 锁内比较当前值与基准原始字段检测同字段外部修改并返回「编辑冲突」，无关字段与外部颜色变化安全合并；前后端在外部修改或后台刷新时设置冲突状态并提供「重新载入」（重放基准并保留草稿）与「重试」。
  - `JournalData::update_entry` 对迁移链（`is_migration_history` 或 `migrated_from_id`）拒绝类型修改；`delete_entry` 清理指向被删目标的 `migrated_to_id` 并把历史任务归一为 `Migrated`，同时清除反向链接与任务事件关联；核心与命令层回归覆盖链一致性、跨重启与合法未来移动。
  - 合集详情接入引用编辑面板（排除归属合集自身、保留已归档历史引用、原子事务）并区分「移出合集」与「删除原始记录」；`uiState.ts` 统一保存条目标题编辑草稿、合集引用草稿、重命名表单基准/冲突、日/月反思草稿及合集列表与每个详情独立滚动键。
- **反思命令与模型**：新增 `commands/reflections.rs`，注册 `save_daily_reflection`、`save_monthly_reflection`；请求携带 `expectedRevision`，响应 `ReflectionSaveView { snapshot, outcome: "saved" | "unchanged" }`。日反思按日期保存/清空；月度反思在同一 Rust 调用提交 `review` 与 `nextFocus`，两项全空时移除记录，编辑已有月度记录时保留 `legacyDetail`，保存失败回滚且修订号不变；前端 `ReflectionEditors.tsx` 按日期/月份从 `uiState` 恢复未保存草稿，展示已保存/内容未更改/失败（草稿已保留）/放弃/写保护等状态，保存后快照刷新月历活动标记与索引。
- **完整行内条目编辑**：`JournalEntryRow.tsx` 完全由 `entryEdits` 草稿控制，日记、月日志、未来日志、合集详情统一支持点击标题编辑、叉/勾确认取消、Enter 保存、Esc 取消、失焦保存、IME 组合态保护及失败/冲突重试；保存仍调用 Rust `update_entry` 并由核心执行迁移历史限制。
- **快速记录选择器与内联建合集**：`RapidLogPanel.tsx` 新增「合集」与任务专属「归属事件」选择器；合集下拉仅活动合集并含「＋ 新建合集」内联表单（调用 Rust `create_collection`，失败保留名称与错误，成功自动选中新合集）；事件下拉由 `eventOptions.ts` 生成 Swift 一致标题（`○ 文本 · M月D日/年月月志/年月未来志/合集「…」`），事件/笔记隐藏选择器。`RapidLogPanel` 提交 `collectionIds` 与 `eventId`；日记 `add_rapid_entry`、月/未来 `add_calendar_entry_with`、合集详情 `add_collection_entry_with` 均在 Rust 校验合集存在且未归档、事件存在且仅任务可归属，并原子写入引用与事件归属；成功反馈按 Swift 组合提示。
- **任务归属事件面板**：`InlineActionPanel.tsx` 增加 `assignEvent` 分支（当前归属提示、事件列表、取消归属、空事件/取消按钮），`JournalEntryRow.tsx` 在非迁移历史/非已计划任务上显示「归属事件」；新增 `set_task_event_with` 与契约 `SetTaskEventRequest`，核心 `JournalData::set_task_event` 拒绝非任务、迁移历史/迁移链与已计划任务并校验目标事件存在；前端相同归属作为无操作提示，改归属/取消归属成功反馈并关闭面板；删除事件时核心解除任务 `eventId` 且保留任务，`DailyLog` 分组与详情即时更新。
- **阶段 2.4 审查收尾（独立提交）**：
  - 月度反思单字段编辑：`MonthlyReflectionDraft` 首次创建时从当前快照复制 `review` 与 `nextFocus` 完整已保存内容，并保存 `baseRevision`、`originalReview`、`originalNextFocus`、`conflict`；`setMonthlyReflectionDraft` 仅覆盖用户改动字段，区分未修改字段与主动清空字段；回归覆盖双字段已有内容、仅改一项、仅清空一项、跨月份切换与保存后重启。
  - 反思冲突保护：`SaveDailyReflectionRequest` 增加 `baseRevision` 与 `originalText`，`SaveMonthlyReflectionRequest` 增加 `baseRevision`、`originalReview`、`originalNextFocus`；Rust 命令层在 `JournalSession` 写事务锁内按字段比较当前值与原始字段：未修改草稿直接 `unchanged` 且不覆盖外部值；同字段外部修改且与提交不同时返回「编辑冲突」，不拿最新修订号静默覆盖；月度未修改字段保留外部新值（无关字段修改安全合并）。成功或 `unchanged` 后 reducer 仅清除与提交内容匹配的草稿；请求执行期间新增的字段/内容保留并重设基准与原始字段；冲突时保留草稿并提供「重新载入」（更新基准、保留草稿）与「重试」；写保护与切换页面/日期/月份不丢草稿。
  - 旧版反思资料保护：`JournalData::save_monthly_reflection` 清空字段时若存在 `legacy_detail` 则保留记录并清空正文、更新 `updated_at`，原始 `legacy_detail` 不变；普通月度反思仍删除空记录。命令层/存储回归覆盖历史迁移反思清空、重新加载与再次迁移（原 `legacyDetail` 匹配时不会重复合并或覆盖用户清空结果，旧版文件字节不变）。
  - 事件归属与合集限制：`JournalData::set_task_event` 仅要求 `kind == Task && !is_migration_history()`，不再因 `migrated_from_id` 或普通 `Scheduled` 拒绝；`set_entry_collections` 拒绝真实迁移历史来源（`migrated_to_id` 或 `migrated`）但允许迁移目标与普通未来计划任务；事件归属只修改 `event_id`/`updated_at`，保留 `migrated_from`/`migrated_to`、状态、位置、合集引用与反向链接；前端 `JournalEntryRow` 采用相同 `isMigrationHistory` 判定，有效任务继续显示「合集」「归属事件」。
- **验证**：本地 macOS `cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`（103 项）、前端 `tsc --noEmit`、Vitest（62 项）、Vite 构建、Tauri debug 构建、`swift test`（49 项）、`--self-test`（351 项）均通过；独立 `/tmp` 数据目录真实 Tauri WebView 冒烟 `ok=true`，覆盖日/月反思保存与写失败重试、跨日期/月份草稿恢复与放弃、内联创建合集、快速记录合集/事件选择、任务归属/取消与删除事件解除归属、外部编辑冲突重新载入/重试、合集列表 `180→180` 与详情 `320→320` 独立滚动恢复、合集详情引用其他活动合集，并校验 `journal.json` 持久化与旧版 `legacyDetail` 保留；Windows/Linux 与三平台 CI 以推送后 GitHub Actions 记录为准。

### 1.11 阶段 2.5 跨平台桌面系统交互实现

- **窗口几何（纯逻辑与运行时分离）**：`apps/desktop/src-tauri/src/window_layout.rs` 以物理像素实现窗口几何：默认 `376×620`、最小 `320×380`（逻辑像素，固定不随字体比例变化，满足窗口大小与字体大小解耦）、默认位置右上角 28/8 逻辑像素边距、显示器工作区夹紧、`64×64` 逻辑像素最小可见交集判定、跨 DPI 按目标比例重算宽高、外接显示器断开/离屏时回到主显示器默认位置或中心并夹紧、保留位置重置大小、保留大小重置位置；`desktop.rs` 负责读取 Tauri `available_monitors`/`primary_monitor`/`work_area` 并应用物理 `set_size`/`set_position`，在 `ScaleFactorChanged` 和 1.5 秒显示器签名轮询时重新适配。几何保存经去抖线程写 `settings.json`，隐藏/退出前同步刷新；初始化与重新显示后再次应用目标 frame 与置顶状态，避免 macOS AppKit 在窗口首次显示或隐藏后重新置前时改写 frame/层级。重置大小/位置、重新显示与屏幕变化统一由 `apply_and_confirm_rect` / `confirm_geometry_with` 在 450ms 内结合 `Moved`/`Resized`/`ScaleFactorChanged` 窗口事件（`DesktopState.geometry_event` 条件变量）与 20ms 轮询、450ms 上限等待窗口管理器实际应用；`apply_rect_parts` 收集大小/位置两轴各自失败原因，只有匹配请求轴的有效实际读回（有限坐标、正宽高、scaleFactor 0.25–8）才持久化，目标被忽略时明确报错并保留已生效轴实际值，窗口管理器始终不应用或最终读回无效时保留最后确认的 `settings.json` frame 并反馈失败。原生标题栏负责窗口拖动和系统按钮，页面顶部 `.window-actions` 只放置顶/外观设置/关闭按钮，不定义自定义拖动区域；窗口可水平、垂直独立缩放，无比例约束，也不随字体缩放改变最小尺寸或几何。
- **全局外观与字体**：`settings.rs` 定义 `75%–200%`、步进 `5%`、默认 `100%` 的字体比例常量与规范化；`App.tsx` 通过 `useAppearanceSettings` 设置根 `--font-scale` 与 `data-appearance`，`AppearanceSettingsDialog.tsx` 提供滑块、实时百分比、预览、恢复默认字体、外观模式「纸面/跟随系统/深色」、恢复默认窗口大小/位置、退出与关闭提示，并在设置未持久化时显示错误与重试入口。所有页面与行内面板均以 rem 排版；`styles.css` 增加暗色/跟随系统变量、固定外观面板与滚动约束（`.top-chrome` 可滚动、主滚动区独立、按钮/标签/输入可换行），在最小窗口与 200% 字体下不横向溢出、不裁切、不重叠。`update_appearance_with` 仅更新字体/外观字段，绝不改动窗口 frame 或置顶状态。
- **始终置顶**：主窗口图钉按钮、托盘复选项与应用设置共享 `pinned`；`set_pinned` 先调用实际窗口 `set_always_on_top`，成功后才更新设置、托盘勾选、tooltip 并发送 `desktop-settings-changed`；`show_main_window` 在重新显示后再次应用持久化的置顶状态。UI 用 `DesktopSettingsArbiter` 做乐观更新并按请求令牌回滚，失败时显示错误。
- **托盘、后台与退出**：`build_tray` 使用 Tauri 2 `tray-icon` 创建 ID 为 `desktodo-tray` 的托盘，菜单含显示窗口、隐藏窗口、始终置顶（`CheckMenuItem`）、恢复默认位置、外观设置…、恢复默认窗口大小、退出 Desk Todo；macOS 使用 `icon_templated`，其他平台使用普通图标，左键显示菜单。`handle_menu_event` 统一处理应用菜单与托盘事件（显示/隐藏/置顶/重置/外观/退出/快速记录/页签/字体/关闭窗口），应用菜单同时注册 `CmdOrCtrl+Q/N/1/2/3/W/,/=/-/0` 及系统编辑菜单项。关闭窗口事件 `prevent_close` 并调用 `hide_main_window`；`hide_strategy(target_os, tray_available)` 决定行为：Linux 始终最小化到任务栏（不把「托盘构建成功」当作可操作恢复入口），macOS/Windows 仅当 `tray_available` 为真时 `hide()`，否则也降级 `minimize()` 并置 `trayAvailable=false`，界面说明当前降级行为；隐藏或最小化后均可通过任务栏/Dock、可用托盘或再次启动经单实例激活恢复。退出只能通过菜单/托盘/界面「退出」触发 `quit_app`（持久化 frame、关闭几何线程、`app.exit(0)`），与隐藏窗口明确区分。
- **单实例与模式隔离**：`single_instance.rs`（v2）以「数据模式 + 规范化数据目录」的哈希作为独立键，在当前用户私有目录（`secure_fs`：Unix 下目录 0700、文件 0600，Windows 位于当前用户 `LOCALAPPDATA`，拒绝符号链接）持有 `fs4` 文件锁。`ensure_private_dir` 遇到 `AlreadyExists` 时重新校验目录类型与权限（拒绝普通文件、符号链接与不可访问目录，过宽权限收紧到 0700 后复核），因此首次并发启动时多个进程竞争创建同一不存在的运行时目录，只有合法目录进入锁竞争并由 `try_lock` 选出一个主实例，其余进入正常副实例激活。运行时目录按候选列表选取，若与只读预览范围重合则跳过并改用安全候选（见 `paths.rs`/`secure_fs.rs`）。主实例启动随机 token 的 `127.0.0.1` 监听并原子写入 `{token, port}` 信息文件；每个连接由独立有界线程处理，通信采用上限 256 字节的单行帧 `activate <token>`，每次读取按剩余截止时间限时（`read_limited_line_until`），连接/读写与整个激活尝试均有明确截止时间，部分帧按完整帧累积、超长/错误令牌/半包超时返回拒绝，慢激活回调超时不会阻塞后续正常激活。副实例在读取任何日志前连接主实例并在一次激活尝试总时限内有界重试（覆盖启动/退出竞态、陈旧标记、主线程入队失败、窗口未就绪、显示/取消最小化失败）；主实例经激活门与主线程队列（`lib.rs` 320ms 上限）调用 `show_main_window_checked`，依次取消最小化、显示、检查可见且未最小化、重应用置顶与几何并聚焦，返回 `ActivationReport`，只有确认窗口可见且未最小化才响应成功，副实例收到成功后才退出 0，失败/超时以非零退出并记录；`focused=false` 单独记录以兼容平台不允许抢焦点的情形。主实例退出时通过激活门串行化在途激活与 `InstanceGuard::release`（`quit_app`/`RunEvent::Exit` 主动释放），删除信息标记并保留锁文件以避免 inode 竞争。原有 `JournalSession`、`journal.lock`、写保护与四种数据模式目录/播种隔离保持不变。
- **快捷键与输入保护**：Tauri 桌面壳中由原生**应用菜单加速键**独占非 Escape 快捷键，`desktopRuntime.ts` 的 `isTauriRuntime()` 为真时 WebView `keydown` 直接返回，避免原生菜单与页面层重复触发；浏览器预览/jsdom 才使用 `keydown` 回退。`App.tsx` 的按键处理忽略 `isComposing`/`keyCode 229`，仅接受 `metaKey || ctrlKey`（排除 Alt，Shift 仅用于加减号），`Escape` 仅关闭已打开的外观设置；普通文字输入不 `preventDefault`。macOS 提示符为 `⌘`，其余平台为 `Ctrl`；字体快捷键单次只调整 5%，以绝对值请求避免重入叠加。这些快捷键只在应用聚焦时生效，不是操作系统级全局热键。`focusRapidLog` 切到日志/日记/今天、重置滚动并递增 `rapidFocusSignal`，`RapidLogPanel` 聚焦并滚动到快速记录输入框。
- **设置持久化**：`DataPlan.settings_path` 与 `journal.json` 分离：可写模式位于对应数据目录 `settings.json`，`ReadOnlyPreview`（`Option<PathBuf>`）使用用户私有只读预览目录中按规范化预览路径哈希命名的 `readonly-preview-settings-<hash>.json`；候选设置路径由左到右跟随符号链接的路径解析与根目录安全的 `is_same_or_inside` 判定，若与预览目录重合/父子/别名重合或最终项为符号链接则跳过，全部不安全时为 `None`（仅内存），不向预览目录写入设置，不同预览实例互不覆盖；`DataPlan::preview_scope` 也约束单实例运行时目录候选。`SettingsStore` 读取缺失/损坏/非对象文件回退默认值且不写回，合法兄弟字段可保留，非法 frame（非有限、非正宽高、scaleFactor 越界）回退 `None`；保存前校验最终文件名与符号链接、按实际创建临时文件的目录（必要时 `ensure_private_dir` 校验/收紧权限）复核规范目录与预览范围，在最终 `rename` 前再次复核目录与最终项非符号链接；临时文件 `.{name}.tmp-{pid}-{uuid}` 独占创建、`write_all`、`sync_all`、原子 `rename`、Unix 目录尽力同步并在失败时清理临时文件。写入失败保留新内存值并记录 `last_error`，`Inner.revision` 仅在实际变更或错误变化时递增；`DesktopSettingsView` 暴露 `revision` 与 `settingsError`，`retry_settings_save` 通过一次无变更更新重试写入并在成功后清除错误；`GeometrySaver` 在后台几何保存错误状态出现/恢复时通过通知器发出设置变更事件，界面横幅即时刷新。读取默认值不创建文件；损坏/写保护均不触碰 `journal.json`。前端 `app/desktopSettingsOrder.ts` 的 `DesktopSettingsArbiter` 按 `revision` 丢弃旧快照，并以独立令牌分别管理字体比例、外观模式与置顶乐观覆盖，字体与外观互不清除未确认预览，同字段以最新令牌为准，防止乱序响应、旧失败或旧事件覆盖最新操作。
- **命令与契约**：`commands/desktop.rs` 注册 `get_desktop_settings`、`update_appearance`、`set_always_on_top`、`reset_window_size`、`reset_window_position`、`retry_settings_save`、`hide_main_window`、`quit_app`；`packages/contracts` 定义 `AppearanceMode`、`WindowFrameState`、`DesktopSettingsView`（含 `revision`、`settingsError`）、`UpdateAppearanceRequest`、`SetAlwaysOnTopRequest`、桌面事件与命令常量并生成 TypeScript，React 通过 `bridge/journal.ts` 的 `subscribeDesktopEvents` 订阅。

- **阶段 2.6 验收修复**：最小窗口 200% 字体下压缩月历内边距/列间距消除日期裁切；`.rapid-input-bar` 换行与 `.rapid-picker`/`.rapid-select` 窄宽换行使未来日志输入不再被压到 11px；`.app-shell` 改为 `overflow-x: hidden; overflow-y: auto` 并将 `.notice` 高度上限设为 `min(8.5rem, 30vh)`，避免极端高度下设置错误横幅与重试按钮被裁出视口；托盘置顶失败时回写勾选并广播设置；新增长中文草稿/行内编辑 IME 回归测试（Vitest 78 项）。
- **阶段 2.6 审查收尾**：修复只读预览全目录零写入（根/别名/实际临时目录与最终项校验、运行时目录安全候选）、重复启动成功以窗口可见且未最小化为准（有界激活回调与重试、退出门与清理）、首次并发启动 `AlreadyExists` 目录复核后进入锁竞争、窗口重置有界等待实际几何并保留最后确认 frame；补齐后台几何保存错误/恢复事件、字体/外观独立待定令牌、单实例完整帧/激活截止时间；布局验收补跑设置错误状态全 6 档字体，4 尺寸 × 6 字体 × 13 状态共 312 条 0 问题；Rust 153 项、Vitest 83 项（详见 6.2.3）。
- **阶段 2.6 第二轮收尾**：只读预览在没有安全运行目录时返回 `Claim::SkippedPreview` 并继续打开（设置路径独立选择，安全时树外持久化、全覆盖时仅内存）；`JournalSession::open_with_instance_wait` 有界等待日记锁，`InstanceGuard::begin_exit`/`response_gate` 将退出状态与 `ok` 回执串行化，退出先到时次实例接手、持续失败退出码 1；几何确认改为非阻塞 `GeometryConfirmation`/`ActualReadbackConfirmation` 状态机，由后台 worker 驱动，重置命令、菜单/托盘与启动/显示恢复不在 GTK 主线程阻塞等待。详见 6.2.4 与 README「阶段 2.6 第二轮收尾（三项 P1）」。
- **阶段 2.6 第三轮收尾（`90232b4` 基线，两项 P1）**：主窗口声明 `create: false`，`.setup` 在创建 WebView 前解析数据模式、预览范围与 WebView 存储策略；只读预览在 Windows/Linux 选择经过双向包含/别名检查的安全显式目录并启用 incognito，所有候选被覆盖时在窗口/写入前失败；macOS 使用 nonPersistent incognito。激活改为主线程快速阶段 + 离屏后台有界恢复确认：屏内窗口保留快速路径（含预显示可达 frame 的异步恢复），过期离屏坐标不再重投，只有可见、未最小化且实际读回几何进入当前显示器可用工作区才回执成功，几何代次取消过期任务并只保存实际读回/DPI。详见 6.2.5 与 README「阶段 2.6 第三轮收尾（两项 P1）」。
- **阶段 2.6 第四轮收尾（`a0109ba` 基线，两项 P1）**：Windows 只读预览在创建 WebView2 前按 Runtime 优先级解析 `WEBVIEW2_USER_DATA_FOLDER` 与适用的 HKLM/HKCU 策略（AUMID 后 exe 名），对实际生效目录执行卷根/大小写/别名/双向包含校验，安全覆盖直接使用，重叠或无法确认时在建窗与写入前拒绝且不修改用户环境/策略；Linux、macOS 与可写模式保持原有行为。几何同步引入 `geometry_gate` 与活跃任务计数：快速激活以非阻塞方式采纳实际几何并使旧代次失效，已提交旧任务在有界 settle 内释放且不再持久化，必要时由后台协调线程等待旧请求、重新确认可达性并只保存实际读回 frame/DPI。详见 6.2.6 与 README「阶段 2.6 第四轮收尾（两项 P1）」。
- **阶段 2.6 第五轮收尾（`f82e2c9` 基线，两项 P1）**：Windows 预定义注册表句柄按 WinSDK 在 64 位符号扩展；生产 `path_key_checked` 以共享 Windows 词法键和严格宿主规范化统一普通/扩展 UNC、共享根、缺失尾段、大小写与目录别名，并在路径身份无法确认时于创建 WebView2 前拒绝且失败关闭。几何提交新增原生请求跟踪器，旧 worker 到达 300ms 等待上限退出不等于旧请求已确认；后台激活协调在 600ms 内等待请求被实际读回匹配、同步取消或后续已确认操作覆盖，否则明确失败且不落盘。详见 6.2.7 与 README「阶段 2.6 第五轮收尾（两项 P1）」。
- **阶段 2.6 第六轮收尾（`432b0fa` 基线，P1-2 剩余两条生产路径）**：恢复协调器与 `confirm_activation_recovery` 不再把窗口位于其他可达位置当作恢复请求已确认，只有请求从 tracker 被实际读回/取消/覆盖清除后才持久化并回执，期限耗尽明确失败且保留挂起记录；Moved/Resized 与关闭/退出同步保存统一经挂起请求、陈旧目标/读回与事件代次校验，延迟保存和强制刷新再次验证代次，受信确认持久化保持正常保存手动移动/缩放。详见 6.2.8 与 README「阶段 2.6 第六轮收尾（P1-2 生产路径）」。
- **阶段 2.6 第七轮收尾（`62b51e7` 基线，P1-2 剩余两条问题）**：请求确认只移除与本次实际读回完整匹配的单个请求，不再因较小 ID 或较新 B 已确认而清除未确认 A；A 挂起时激活继续有界等待并在全部请求结束后重新确认实际可达几何。挂起旧请求存在时，Moved/Resized 与关闭/退出刷新拒绝混合位置/尺寸及旧 DPI 部分读回并递增事件代次丢弃已排队旧帧；短期重复抑制样本在合法手动几何被接受后清空，使手动拖回历史请求几何仍可保存。详见 6.2.9 与 README「阶段 2.6 第七轮收尾（P1-2 剩余两条问题）」。
- **阶段 2.6 第八轮收尾（`c23890f` 基线，P1-2 剩余两条问题）**：`resolve_native_geometry_requests` 消费观察并拒绝同一实际帧对同目标／容差重叠旧请求的二次确认，仅独立新观察、取消或原生顺序可清除挂起记录；`CompletedGeometryFence` 在请求移出待确认列表后继续按轴与旧 DPI 拦截晚到部分几何，拒绝事件递增代次使排队旧帧在延迟／Flush／Stop 与关闭退出强制刷新时丢弃，合法新手动几何建立新边界后才清除围栏并保留手动返回历史几何。详见 6.2.10 与 README「阶段 2.6 第八轮收尾（P1-2 剩余两条问题）」。
- **阶段 2.6 第九轮收尾（`fbe59e1` 基线，P1-2 剩余三条路径）**：完成证据仅按观察到的位置／尺寸去重，DPI 单独变化不能确认同目标／重叠旧请求；合法移动 C 只清短期重复样本、保留已完成请求的轴级／DPI 围栏，延迟保存与关闭退出刷新继续拒绝混合旧几何；手动边界与 `direct_return_accepted` 区分首次直接返回历史单轴的真实手动几何与旧原生读回。详见 6.2.11 与 README「阶段 2.6 第九轮收尾（P1-2 剩余三条路径）」。
- **阶段 2.6 第十轮收尾（`f9c2974` 基线，P1-2 两项）**：`GeometrySaver` 使用授权 token 与有序待存帧，拒绝晚到旧帧只淘汰未授权旧样本并保留已入队未落盘的合法 C，延迟／Flush／Stop／关闭退出刷新最终均保存 C；生产事件入口改用平台用户操作来源（鼠标按住证据）区分真实拖回历史单轴与旧读回，重复旧读回与无来源相同帧始终拒绝。详见 6.2.12 与 README「阶段 2.6 第十轮收尾（P1-2 两项）」。

## 2. 数据兼容方案

### 2.1 权威格式

- 当前日志文件：`journal.json`，版本 `1`。
- 顶层字段：`version`、`entries`、`collections`、`dailyReflections`、`monthlyReflections`、`migrationState`。
- 时间约定：封装日期为 UTC ISO-8601（带毫秒）；`LocalDate` 为 `yyyy-MM-dd`；`JournalMonth` 为 `{year, month}`；UUID 原样保留。
- 必须保留：任务/事件/笔记、条目状态与位置、合集归属与额外引用、任务归属事件 `eventId`、条目迁移双向关联 `migratedFromId`/`migratedToId`、创建/更新时间、旧版详情 `legacyDetail`（来源、摘要、原始 JSON）、日/月反思、迁移状态（来源、备份、问题、待重试来源）。
- 不引入 SQLite；仍以本地 JSON 为权威文件。不增加云同步。

### 2.2 版本与未知数据规则

1. **读取前探测版本**：
   - 版本等于当前版本：进入字段与模型校验。
   - 版本不同：返回“不支持的版本”，禁止写入；原文件不备份、不改写、不覆盖。
2. **当前版本未知字段与未知枚举值**：
   - 不允许静默丢弃。当前 Swift 实现会对不认识的字段返回 `.unknownField`（未知字段写保护），对合法 JSON 字符串但不在 v1 枚举集合内的 `entries[].kind`、`entries[].state`、`entries[].location.kind` 返回 `.unknownEnumValue`（兼容性写保护）；对语法合法但缺少必要字段、字段类型不兼容、枚举字段值不是字符串或嵌套日期/UUID 等无法解码的情况返回 `.incompatibleStructure`（结构不兼容写保护）。它们均禁止写入、不生成损坏备份、原文件字节保持不变。
   - 未知枚举值与 JSON 语法错误必须分流：只有无法解析的 JSON 进入 `.recoveredFromCorruption` 备份恢复路径；语法合法但语义超出版本的日志必须保留原文件等待兼容版本或人工修复。
   - 后续 Rust 实现可使用“保留未知字段的原始 JSON 映射”策略，但必须满足：保存后未知字段仍存在；否则同样拒绝写入。无论采用哪种策略，TypeScript 前端不得参与数据重写。
3. **JSON 损坏（无法解析）**：
   - 与版本不兼容、未知字段/枚举或结构不兼容分开处理：只有 JSON 语法无法解析才复制到唯一损坏备份，再以空内存状态启动；若备份失败则禁止写入。语法合法但结构不兼容的日志必须进入写保护并保留原字节。不得删除旧备份。
4. **版本升级规则**：
   - 只有破坏性或需要转换的结构变更才增加 `version`；每次升级提供显式 `vN → vN+1` 迁移函数。
   - 升级前先备份原文件；转换失败保持原文件和备份不动，不写半成品。
   - 新版本写入后不允许旧版本静默读写；旧版本应拒绝并保护原文件。
   - 所有版本共享同一份兼容样例和验收断言。
5. **旧文件迁移规则**：
   - 只读旧文件，不改写、不删除；备份使用唯一文件名。
   - 重试前必须重新检查磁盘 `journal.json`：如果用户已恢复或放入有效日志，先重新载入，不能在旧内存状态上继续安装迁移结果；该规则同样适用于首次迁移失败后的重试和部分迁移 `pendingSources` 重试。
   - 先备份本次所有待尝试旧文件；任一备份失败则中止且不写 `journal.json`。首次迁移尚未建立状态时，普通业务写入（新增条目、合集、反思等）全部被拒绝且不会隐式创建 `journal.json`；该失败状态在重启后仍可继续迁移，重试安装成功后解除写保护。
   - 分来源独立导入：成功来源写入 `sources`；失败来源写入 `pendingSources`（含错误和尝试时间）。
   - 重试只处理 `pendingSources`（旧状态无该字段时按“有旧文件但不在 sources 中”推断），合并到当前日志且不重复导入已成功来源。
   - 同月周复盘与已有用户月度反思冲突时采用原地合并：保留用户回顾/目标作为开头，在 `【旧版周复盘·迁移合并】`/`【旧版周目标·迁移合并】` 标记后追加旧版内容，原始周计划保留在 `legacyDetail.rawJSON`，每月仅保留一条月度反思且重复重试不重复追加标记或历史文本。
   - 旧版空占位只有在“日志为空且没有迁移状态”时才允许恢复导入；有用户内容的日志绝不猜测合并。
   - 原始旧记录的 `rawJSON` 保留未识别字段和旧计时/例外明细；UUID、时间、归属关系、迁移关联均保持。
   - 不支持的日志版本、未知结构/枚举或损坏备份失败时，不执行旧数据迁移，避免覆盖。

### 2.3 共享测试样例

`fixtures/` 是 Swift 当前实现与未来 Rust/TypeScript 共用的唯一测试数据目录，不按技术栈复制分叉：

- `fixtures/journal/v1-full.json`：完整 v1 日志（任务/事件/笔记、迁移对、未来计划任务、合集任务、事件归属、合集引用、日/月反思、旧版详情）。
- `fixtures/journal/v1-pending-migration.json`：部分迁移失败状态，验证只重试待处理来源。
- `fixtures/journal/v1-unknown-field.json`：同版本未知字段，验证 `.unknownField` 拒绝写入、原字节不变且无损坏备份。
- `fixtures/journal/v1-unknown-kind.json`、`v1-unknown-state.json`、`v1-unknown-location.json`：同版本分别出现未知任务类型、未知任务状态、未知位置类型枚举值，验证 `.unknownEnumValue` 兼容性写保护（非损坏恢复）、原字节不变且无损坏备份。
- `fixtures/journal/v1-missing-field.json`、`v1-type-mismatch.json`、`v1-missing-entry-field.json`：语法合法但分别缺少顶层必要字段、字段类型不兼容、缺少嵌套必要字段，验证 `.incompatibleStructure` 写保护、原字节不变且无损坏备份。
- `fixtures/journal/unsupported-v99.json`：未来版本，验证版本拒绝且原字节不变、无备份。
- `fixtures/journal/corrupt.json`：损坏 JSON，验证唯一备份和恢复。
- `fixtures/legacy/todos-v1.json`、`weekly-plans-v1.json`：旧版数据及未识别旧字段，验证无损迁移、归档、计时/实际时长/例外保留；若目标月已有用户月度反思，还需验证冲突合并标记、唯一月度反思与重复重试不重复追加。
- `fixtures/compat/cross-language-v1.json`：跨语言共享预期 manifest，被 Swift `CrossLanguageCompatibilityTests.swift` 与 Rust `cross_language_compat.rs` 同时读取；包含 `v1-full.json` 的 UUID/时间戳/状态/合集引用/事件归属/迁移关联/反思/历史原始数据摘要、legacy fixture 迁移摘要，以及所有成功与失败（版本/未知字段/未知枚举/结构不兼容/损坏备份）fixture 的状态与写保护分类。

## 3. 新旧模块对应关系

### 3.1 业务逻辑唯一权威

未来以 **Rust `desktodo-core`** 作为业务规则唯一权威实现：

- 模型、校验、状态机、日期/月运算、快速记录解析、索引派生、迁移转换、合集/反思规则全部在 Rust core。
- Rust 持久化层只负责编码/解码、版本检查、备份、原子写入、锁与恢复。
- Tauri 命令层只做参数转换、错误映射、调用 core/storage 服务，不重复写业务判断。
- React 仅负责界面、交互暂时态（展开面板、草稿、滚动位置、焦点、选中态）与展示，不自行判断“能否完成/取消/迁移/归属事件/加入合集/重名”等规则；所有数据修改都调用 Rust 命令。前端若需要校验提示，应使用 Rust 返回的结构化错误，而不是维护第二套规则。
- TypeScript 类型由 Rust DTO/契约生成或校验，避免手写漂移。

### 3.2 模块映射表

| 当前 Swift 模块 | 新 Rust 模块 / 适配层 | 新 React 模块 | 说明 |
| --- | --- | --- | --- |
| `BulletJournal.swift` | `crates/desktodo-core/src/model.rs`、`validation.rs`、`rapid_log.rs`、`legacy.rs`（对外经 `lib.rs` 重导出） | 仅消费生成的 DTO 类型 | 模型字段、状态、位置、UUID、时间与原格式一一对应 |
| `BulletJournalStore.swift`（查询/变更规则） | `crates/desktodo-core/src/service.rs`（纯状态与操作） | 无对应业务实现 | 状态流转、迁移关联、事件归属、合集引用、反思逻辑只实现一次 |
| `BulletJournalStore.swift`（加载/保存/回滚） | `crates/desktodo-storage-json/src/lib.rs`（版本探测、未知字段/枚举策略、写保护与首次迁移失败锁、原子写、回滚） | 无文件系统访问；写保护横幅由 React 根据结构化状态展示并禁用修改入口 | 前端不直接读写磁盘 |
| `RapidLogParser.swift` | `crates/desktodo-core/src/rapid_log.rs` | 输入框展示解析结果 | 符号/前缀语义由 Rust 权威解析 |
| `JournalMigration.swift` | `crates/desktodo-core/src/legacy.rs`（纯转换） + `crates/desktodo-storage-json/src/migration.rs`（备份/状态读写/重试） + `src-tauri/src/commands/`（阶段 2.1+ 命令） | 迁移提示条/详情展示 | `pendingSources`、唯一备份、幂等重试保持一致；2.0 已加入只读/外部修改拒绝 |
| `TodoItem.swift`、`WeeklyPlan.swift` | `crates/desktodo-core/src/legacy.rs`（旧版只读解码模型） | 无 | 只负责旧文件解码与原始 JSON 保留 |
| `DisplayLayout.swift` | `apps/desktop/src-tauri/src/window_layout.rs`（物理像素几何/多显示器/DPI/工作区/默认帧）、`commands/desktop.rs` | `apps/desktop/src/app/appearance.ts` + CSS `--font-scale` / 响应式布局、`AppearanceSettingsDialog.tsx` | 阶段 2.5 已实现 75%–200% 字体缩放（与窗口几何解耦）及完整窗口几何/多显示器/DPI 行为 |
| `AppPaths.swift` | `src-tauri/src/adapters/paths.rs` + `desktodo-storage-json/src/session.rs` + `src-tauri/src/single_instance.rs` | 无 | Tauri 独立目录与四种数据模式隔离、会话/进程间锁、Test 目录保护；设置文件与日志分离；进程级单实例按模式+规范化目录隔离并支持重复启动激活 |
| `AppSettings.swift` | `src-tauri/src/settings.rs` + `commands/desktop.rs` | `AppearanceSettingsDialog.tsx` + `bridge/journal.ts` | 独立 `settings.json` 保存窗口几何、字体比例、外观与置顶；字段级损坏回退默认值、原子写入、写失败保留内存值并重试 |
| `AppDelegate.swift`、`TodoPanel.swift`、`WindowGeometry.swift`、`BackgroundLauncher.swift` | `src-tauri/src/desktop.rs`、`window_layout.rs`、`single_instance.rs`、`commands/desktop.rs` | `src/App.tsx` 窗口工具条/快捷键/事件订阅、`bridge/journal.ts` | 原生标题栏拖动、自由缩放、置顶、托盘菜单/降级、关闭隐藏与退出区分、Dock/重复启动激活、应用菜单快捷键与设置事件同步 |
| `UI/RootView.swift`、`JournalView.swift` | 无业务对应 | `src/features/navigation/*` | 顶部标签：日记、月日志、未来日志、合集、索引 |
| `UI/DailyLogView.swift`、`MonthlyLogView.swift`、`FutureLogView.swift` | 无业务对应 | `src/features/journal/{daily,monthly,future}/*` | 子页面内标签切换，不用多余弹窗；保留滚动/草稿行为 |
| `UI/CollectionsView.swift`、`IndexView.swift` | 无业务对应 | `src/features/collections/*`、`src/features/index/*` | 合集列表/详情、索引搜索与跳转 |
| `UI/JournalEntryRowView.swift`、`JournalControls.swift`、`JournalInlinePalette.swift` | 命令 DTO | `src/features/entries/*`、`src/components/*` | 点击标题行内编辑、✓/×、点击外部提交、行内操作面板、再次点击收起、悬停态 |
| `UI/JournalUIHelpers.swift`、`SheetSupport.swift`、`AppearanceSettingsView.swift` | 设置命令 `get_desktop_settings`/`update_appearance`/`set_always_on_top`/`reset_window_*` | `src/features/journal/ReflectionEditors.tsx`、`src/app/AppearanceSettingsDialog.tsx` | 反思草稿/滚动位置、外观与字体缩放设置面板 |
| `App/SelfTest.swift` | Rust 单元/集成/契约测试 | 组件测试 + E2E | 覆盖交互与布局验收，不能替代真实平台手工验收 |

## 4. 当前项目目录结构（阶段 2.5 更新，保留阶段 2.0 基线）

```text
desktop-stickyNote/
├── Package.swift / Sources/ / Tests/        # 保留现有 Swift 实现，继续可构建/运行
│   └── Tests/DeskTodoCoreTests/
│       ├── BulletJournalCoreTests.swift     # 原有核心/迁移/存储测试
│       ├── CrossLanguageCompatibilityTests.swift # Swift 侧共享 compat manifest 测试
│       ├── TimeZoneCompatibilityTests.swift # Swift 侧午夜/跨日/DST 时区兼容测试
│       └── DisplayLayoutTests.swift
├── fixtures/                                # Swift/Rust 共用兼容样例
│   ├── journal/                             # v1-full、pending、未知字段/枚举、结构不兼容、损坏、版本
│   ├── legacy/                              # todos-v1.json / weekly-plans-v1.json
│   └── compat/cross-language-v1.json        # 双语言共享预期摘要与失败分类
├── Cargo.toml / Cargo.lock                  # Rust workspace 与锁定依赖
├── pnpm-workspace.yaml / pnpm-lock.yaml / package.json
├── crates/
│   ├── desktodo-core/
│   │   ├── Cargo.toml
│   │   ├── src/{lib.rs,model.rs,validation.rs,rapid_log.rs,service.rs,legacy.rs}
│   │   └── tests/{core_rules.rs,timezone_compat.rs}
│   └── desktodo-storage-json/
│       ├── Cargo.toml
│       ├── src/{lib.rs,migration.rs,session.rs}
│       └── tests/{storage_fixtures.rs,cross_language_compat.rs,safety_regressions.rs,session_safety.rs}
├── packages/
│   └── contracts/
│       ├── Cargo.toml
│       ├── package.json
│       └── src/{lib.rs,bin/generate_ts.rs,index.ts}
├── apps/
│   └── desktop/
│       ├── package.json / index.html / tsconfig.json / vite.config.ts / vitest.config.ts
│       ├── src/
│       │   ├── main.tsx / App.tsx / App.test.tsx / styles.css
│       │   ├── app/{appearance.ts,AppearanceSettingsDialog.tsx} # 全局字体/外观与设置面板
│       │   ├── features/journal/{DailyLog,RapidLogPanel,JournalEntryRow,types}.tsx/ts
│       │   └── bridge/journal.ts            # 唯一 Tauri invoke/桌面事件入口
│       └── src-tauri/
│           ├── Cargo.toml / build.rs / tauri.conf.json
│           ├── capabilities/default.json
│           ├── icons/icon.png / icon.ico
│           └── src/{main.rs,lib.rs,desktop.rs,settings.rs,single_instance.rs,window_layout.rs,commands/,adapters/}
├── .github/workflows/ci.yml                 # macOS/Windows/Linux CI
└── docs/cross-platform-architecture.md
```

阶段 2.0 继续使用紧凑模块文件（`model.rs`/`service.rs`/`legacy.rs`/`session.rs` 等）保持可审查性；阶段 2.1 按当前界面切片新增 `app/appearance.ts` 与 `features/journal/` 下的日记组件，未为后续未实现 UI 建空目录。职责边界保持如下：

- `desktodo-core` 不依赖 Tauri、不直接读写磁盘、不访问系统 API；所有操作接收显式 `now` 时间，便于确定性测试；`LocalTimeZone` 统一时区/DST 换算规则（`chrono-tz`/系统时区）。
- `desktodo-storage-json` 不包含界面或平台窗口逻辑；负责加载分类、写保护、外部修改指纹、只读预览、备份/恢复、原子写入、回滚、迁移编排，以及唯一 `JournalSession` 的进程内 Mutex 串行化与 `fs4` 文件锁、共享 fixture 兼容测试。
- `src-tauri` 的 `commands/journal.rs` 提供快照、重载、迁移重试、快速记录、任务完成切换、删除与本地日期切换命令；`adapters/paths.rs` 解析独立 Tauri 数据目录与 `production`/`demo`/`test`/`readonly` 模式，`AppState` 由 Tauri managed state 持有唯一 `Arc<JournalSession>`，不读取或写入 Swift `DeskTodo` 目录。阶段 2.5 新增 `desktop.rs`（窗口生命周期/菜单/托盘/命令事件）、`window_layout.rs`（纯几何）、`settings.rs`（独立设置存储）、`single_instance.rs`（模式+目录级单实例）与 `commands/desktop.rs`。
- `packages/contracts` 由 Rust DTO 生成 `src/index.ts`，测试校验生成文件与磁盘内容一致；React `bridge` 是前端唯一数据入口，不实现业务规则，也不直接访问文件系统。
- 移动端未来复用 `desktodo-core` 与 `storage-json`，单独实现触屏/响应式界面与移动平台适配层。

## 5. 分阶段迁移路线

### 阶段 0：审查与数据安全（已完成）
- 保留 Swift 应用与 `main` 分支；在 `codex/cross-platform-prep` 修复数据安全问题并推送独立提交 `9029e4f`。
- 已完成共享 fixtures、Swift 回归测试、架构文档。
- 已完成首次迁移失败写保护与重试横幅、月度反思冲突合并、未知枚举值兼容性写保护及全界面只读禁用；收尾补充迁移重试前磁盘重载、语法合法但结构不兼容的写保护区分、对应 Swift 单元与 AppKit 交互自测。
- 未修改 `main`，未写 Tauri 业务代码。

### 阶段 1：兼容核心与骨架（已完成，待审查）
1. 已从 `9029e4f` 创建 `codex/cross-platform-core`，建立 Cargo workspace、`desktodo-core`、`desktodo-storage-json`、`packages/contracts` 与 Tauri 2 + React + TS 最小只读应用骨架；Cargo 与 pnpm 依赖均固定版本并提交锁文件。
2. 以 Swift 为业务规则参考，Rust 实现 v1 模型、校验、快速记录解析、日期/月运算、状态机、任务/事件归属、合集引用、迁移双链、日/月反思、月度冲突合并、索引与搜索、旧版数据解码/迁移；业务规则不在 TypeScript 重复实现。
3. 已实现版本探测、未知字段/枚举保护、结构不兼容写保护、首次迁移失败写保护、备份、原子写、保存失败回滚、`pendingSources` 部分重试、迁移重试前磁盘重载与共享 `fixtures`。
4. Swift 与 Rust 测试共用 `fixtures/`，并共同读取 `fixtures/compat/cross-language-v1.json` 对同一成功/失败样本断言等价语义与字节保护。
5. Tauri 仅提供 `get_journal_snapshot` 只读命令与测试日志展示；独立应用数据目录 `com.desktodo.tauri`（测试可覆盖 `DESKTODO_TAURI_DATA_DIR`），不读写 Swift `DeskTodo` 用户数据目录。
6. 已配置 `.github/workflows/ci.yml` 的 macOS/Windows/Linux 任务；本地实际执行仅限 macOS，详见 6.1/6.2。

### 阶段 2.0：业务写入安全（已完成，待审查）
- 基于 `codex/cross-platform-core` 提交 `99b7b25` 创建独立分支 `codex/cross-platform-ui`，保留 Swift 原项目与 `main` 不变。
- 已完成应用级唯一 `JournalSession`（Tauri managed state 持有 `Arc<JournalSession>`）；Mutex 串行加载/快照/写入/迁移；可写会话持有 `instance.lock` 单实例锁与操作级 `journal.lock` 进程间锁（`fs4`）；只读预览不创建/持有任何锁。
- 已完成 NotLoaded 拒绝修改、磁盘指纹外部修改检测与过期内存写拒绝、迁移/写入前重载保护、只读预览不创建/不写入/不备份/不迁移、正式/Demo/测试/只读预览目录与播种隔离；正式应用不自动导入样例。
- 已完成 Rust DTO/TS 契约 `JournalDataMode`/`readOnly`/`dataMode`/`externalModification` 与 fixture 表面一致性测试；完成 `LocalTimeZone` 午夜/跨日/DST 兼容及 Swift/Rust 同场景测试。
- 已补齐 `safety_regressions` 与 `session_safety` 自动化回归并通过本地验证；尚未注册正式数据修改命令，待本阶段审查确认后进入界面迁移。

### 阶段 2.1：主界面与快速记录（已完成，等待审查）
- 已完成紧凑主窗口、纸面视觉、一级/二级导航（合集/索引/月日志/未来日志占位）、日记日期切换、快速记录类型与前缀解析、记录日期、事件分组条目列表、完成/重开、删除二次确认、写保护横幅、失败反馈、中文输入法 Enter 防护、命令层修订号校验与全局字体缩放/外观接口预留。
- 已完成 Rust 命令层/契约/前端回归测试，本地 macOS 通过；收尾修复已独立提交 `14c34a9`。

### 阶段 2.2：月日志与未来日志（已完成，等待审查）
- 已完成月日志与月份切换、月度日历及日期跳转、月日志快速记录、月度待办查询、批量迁移事务；未来日志月份卡片、范围切换与快速记录；行内任务操作面板、完成/取消/重开/迁移/计划/移到未来，及迁移来源/目标双向关联维护。
- 所有写入校验 `expectedRevision`；切换页面保留日期/月份/锚点/草稿/滚动位置；保存失败保留草稿与操作状态；不提前开发阶段 2.3 完整合集管理。

### 阶段 2.3–2.6：后续界面交互迁移与验收
按功能切片迁移，每个切片独立提交，先补契约测试再迁移 UI：
1. 合集页、合集内联批量编辑、合集引用、索引搜索与目标跳转（阶段 2.3，已完成并含 `e2cdf30` 审查收尾）。
2. 日/月度反思编辑、统一完整行内条目编辑、快速记录合集/事件选择与内联建合集、任务归属事件与删除事件解除归属（阶段 2.4，已完成并作为独立提交保留，其审查收尾为 `b5668e3`）。
3. 窗口自由缩放/多显示器几何、75%–200% 全局字体缩放、始终置顶、托盘、快捷键、单实例、后台行为与独立设置持久化（阶段 2.5，已完成并作为独立提交保留）。
4. 阶段 2.6 全量对照验收已完成并作为独立提交保留；在获得明确审查批准前不提前开发阶段 3 安装包或移动端，也不替换 Swift 应用作为默认入口；Swift 应用继续保留为回归参照。

### 阶段 3：三平台构建、打包与切换
- 完成 Windows/Linux 适配层与手工验收。
- 建立 macOS/Windows/Linux CI、安装包与自动更新策略评估（更新不属于本阶段实现）。
- 真正迁移旧数据前默认先做备份演练与只读校验；任何转换失败保留原文件。

### 阶段 4：移动端（后续）
- 复用 Rust core，单独做触屏长按/滑动操作面板、响应式布局和移动平台适配；不在桌面迁移阶段提前实现。

## 6. 测试及验收标准

### 6.1 当前 Swift 自动化验证（本地 macOS 已实际执行）

```bash
swift build
swift test
.build/debug/DeskTodo --self-test
```

- `swift test`：共 49 项通过（26 项核心/迁移/持久化/共享兼容 manifest 测试 + 20 项布局几何 + 3 项时区/DST 兼容测试）。覆盖空日志不隐式创建、版本不支持/未知字段/未知枚举值/结构不兼容写保护及原文件字节不变、未知枚举和结构不兼容不进入损坏备份、损坏唯一备份、首次迁移备份失败禁止写入且重启/重试后解除保护、迁移重试前重新载入磁盘上用户恢复的日志避免覆盖、备份失败不写空日志、部分迁移只重试失败来源且不重复、同月月度反思冲突合并保留用户内容及重复重试不重复追加、旧空占位恢复、共享样例完整加载、共享跨语言 manifest 摘要与失败分类、旧版字段 raw 保留、原子写失败回滚、窗口几何、命名时区午夜/跨日/DST 偏移、旧版待办迁移时区、合集索引/删除时区等。
- `--self-test`：351 项真实 AppKit 视图交互与布局检查通过，包含写保护横幅持续显示、重新载入/重新尝试迁移入口、保护状态下快速记录/反思/合集/未来日志修改控件禁用而窗口/页签仍可操作、原文件字节不变及结构不兼容写保护，验证界面交互未受影响。
- 上述结果仅代表 macOS 本机 Swift 实现验证，不代表 Windows/Linux 或 Tauri 实现通过。

### 6.2 共享契约、跨语言、时区与阶段 2.1/2.2 验收（本地 macOS 已实际执行）

- 共享 `fixtures/` 与 `fixtures/compat/cross-language-v1.json`：
  - Swift `CrossLanguageCompatibilityTests`（3 项）与 Rust `cross_language_compat.rs`（3 项）解码同一 manifest，分别断言：`v1-full.json` 的 UUID、毫秒 UTC 时间戳、任务/笔记/事件状态、合集引用、事件归属、迁移双链、日/月反思与 `legacyDetail.rawJSON` 历史内容完全一致；`todos-v1.json` + `weekly-plans-v1.json` 的导入数量、合集名称、迁移条目状态/位置/引用/只读摘要与原始 JSON 摘要一致；9 个失败/恢复样本（版本、未知字段、3 个未知枚举、3 个结构不兼容、损坏语法）的加载状态、`lastLoadIssue`、写保护类型、普通写入拒绝、原字节不变/损坏唯一备份一致。
  - 更细的往返、部分迁移重试、首次迁移失败锁、磁盘恢复重载、月度反思冲突合并与幂等测试同时存在于 Swift 与 Rust 各自测试中，读取同一组 fixture。
- 契约：`desktodo-contracts` 的 9 项 Rust 测试校验提交的 `packages/contracts/src/index.ts` 与 Rust DTO 生成的 TypeScript 一致，验证 `JournalSnapshot` camelCase、`readOnly`/`dataMode`/`writable`/`revision`/`today`/`corruptBackupFileName`、`JournalDataMode`、`externalModification`、全部枚举、阶段 2.1–2.5 请求/视图/桌面设置 DTO（含编辑基准字段、反思保存与状态、任务事件归属、快速记录合集/事件）、批量/迁移结果 DTO 与共享 fixture 字段表面。
- 前端：78 项 Vitest 测试覆盖主窗口/标签与快捷键、日记条目分组、快速记录提交/类型/记录日期/失败保留/过期修订号刷新重试、IME 组合态 Enter 防护、完成任务/重开/取消/迁移/计划/移到未来、删除确认与取消、日期切换、月日志月份切换与日历、未来日志月份卡片与范围切换、行内操作面板（迁移目标、计划日期、移到未来、失败保留）、批量迁移、草稿与页面状态保持、写保护/只读禁用、迁移错误/部分失败/损坏备份/loadIssue 提示、跨午夜/激活日期刷新保留历史日期、迁移重试/重载、加载失败重试与字体缩放/外观接口；`bridge/journal.ts` 只调用 Rust 命令，React 不含快速记录解析等业务规则副本。
- 阶段 2.1–2.5 命令层与前端验证（仅 macOS 本地）：Rust workspace 合计 137 项（`desktodo-desktop` 73 项，含阶段 2.1 符号解析/空白规范化/类型覆盖/记录日期、过期修订号拒绝、重启恢复、写保护拒绝、外部修改与重载恢复、只读拒绝、迁移重试、日期跨月跨年闰日；阶段 2.2 月/未来快速记录与修订号校验、取消/重开/迁移/移到未来状态流转与双向关联、批量任务迁移单次提交/过期拒绝/整体回滚、月历/未来范围/任务操作选项；阶段 2.3 合集 CRUD/归档/删除、引用原子编辑、编辑冲突与迁移历史保护、事件删除解除归属；阶段 2.4 日/月反思保存/未修改/清空/过期版本/旧版保留/单字段编辑与冲突合并/旧版清空保留、快速记录合集与事件校验、任务事件归属/取消/历史限制/删除事件保留任务；`desktodo-storage-json` 38 项含同锁 `write/batch` 快照与锁保持回归；`desktodo-core` 17 项含迁移历史、事件归属与旧版月度复盘回归；`desktodo-contracts` 9 项；Unix 专属权限测试在 Windows 跳过；阶段 2.5 另覆盖设置规范化/损坏回退/原子写与写失败重试、窗口布局/多显示器/DPI/离屏恢复与重置、单实例激活与模式/目录隔离、字体步进与外观更新不改几何）；`cargo fmt`、`cargo clippy --workspace --all-targets -- -D warnings`、前端 77 项 Vitest、TypeScript 检查、Vite 生产构建与 `tauri:build:debug` 通过；使用独立临时目录 `DESKTODO_TAURI_MODE=test` 启动确认紧凑主窗口渲染且仅产生 `journal.json`、`instance.lock`、`journal.lock`，不触碰 Swift 用户数据；阶段 2.4 真实 Tauri WebView 冒烟报告 `ok=true`，验证反思草稿恢复与写失败重试、内联建合集、事件归属/删除解除、外部编辑冲突、列表/详情独立滚动 `180/320` 恢复与合集详情引用。`swift test`（49 项）与 `--self-test`（351 项）在 Swift 实现未改动的前提下继续执行通过；Windows/Linux 与三平台完整结果以 GitHub Actions 对当前提交的实际记录为准，不在本地预先标记通过。

### 6.2.1 阶段 2.5 桌面系统交互验证（本地 macOS 已实际执行）

- **自动化（含审查收尾）**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`（137 项，其中 `desktodo-desktop` 73 项）、`tsc --noEmit`、Vitest（78 项）、Vite 生产构建、`pnpm tauri:build:debug`、`swift test`（49 项）与 `.build/debug/DeskTodo --self-test`（351 项）全部通过；Swift 实现未改动。审查收尾新增覆盖：几何实际读回与部分调整失败提示、Linux 托盘降级策略、只读预览设置哈希路径/父子/别名隔离与仅内存退路、设置 `revision`/`settingsError`/重试不碰 journal、单实例私有文件权限/定长帧部分读取/超长与坏令牌拒绝/陈旧标记/并发启动/激活失败与退出竞态、前端乱序响应与事件/连续置顶/旧失败忽略/错误横幅与重试、Tauri 运行时禁用重复 keydown 与字体单次 5% 步进/IME 保护。
- **真实窗口验证**（独立 `/tmp` 数据目录，`DESKTODO_TAURI_MODE=test`，真实 Tauri WebView；不读写 Swift 用户数据）：
  - 字体 75%/100%/150%/200% × 默认 `376×620`、最小 `320×380`、宽 `760×508`、高 `400×768` 四档窗口尺寸：页面无横向溢出、无按钮裁切或重叠、无控件越界；顶部区域与外观面板、主滚动区可滚动；检查各组合真实窗口截图。
  - 保存 frame 精确保留；恢复默认位置回到主屏右上角，恢复默认大小回到 `376×620`；离屏保存位置自动回到主屏默认位置；1x 保存 frame 在 2x 显示器重算为 `800×1300`；第二显示器 frame 恢复并在该显示器上执行恢复位置/大小；真实 pin 按钮、菜单命令及窗口 `is_always_on_top` 同步。
  - 关闭按钮与 `⌘W` 隐藏窗口后，捆绑应用经 LaunchServices 重新打开两次均显示并聚焦，进程数保持 1，原位置/大小/置顶/外观保留；重复启动第二进程约 0.25 秒退出并激活隐藏的主窗口，主窗口保持原 frame 与置顶。
  - 损坏设置文件启动后回退默认值且 `journal.json` SHA-256 不变；日志写保护（目录只读导致反思保存失败）下字体/外观/图钉/重置窗口控件仍可用，`journal.json` 哈希不变；恢复写权限后设置写入成功并在重启后恢复 150%、深色、置顶及窗口 frame。
  - 审查收尾真实窗口冒烟（`review25`）：Tauri 运行时 DOM `keydown` 快捷键不触发任何对话框/切页/隐藏/退出或设置变化；外观面板滑块在目录只读时即时显示 150%，面板与主窗口先后显示「设置尚未持久化」与重试按钮，视图 `revision=1`、`settingsError` 含 `Permission denied`，磁盘设置保持 125% 且 `journal.json` SHA-256 不变；恢复权限后点击重试清除错误并写入 150%、`journal.json` 哈希不变；快速双击置顶回到原值且窗口层级一致；重启恢复 150%/深色/置顶。
  - 限制：本机辅助功能授权未开启，未能自动点击菜单栏托盘菜单项（已验证 `trayAvailable=true` 与托盘构建成功；托盘菜单事件处理由命令/事件/单元/前端测试覆盖，真实托盘鼠标点击仍待人工验收）；无法物理拔除外接显示器，未执行真实热插拔；Windows/Linux 真实桌面交互与 Apple Silicon 运行器待 CI 或人工验收，不预先标记通过。

### 6.2.2 阶段 2.6 全量对照验收（本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与数据隔离**：保持 JSON v1 业务格式不变、Swift 原实现不变、`main` 不变、不接触真实用户数据、不发布安装包、不引入新依赖。全部自动化测试仅用 `fixtures/` 与临时目录；真实窗口验收使用独立 `/tmp/desktodo-25-smoke` 与 `/tmp/desktodo-26-fixture`（由 `fixtures/journal/v1-full.json` 扩充长中文条目生成，未纳入仓库），未读写 `~/Library/Application Support/DeskTodo*`。
- **验收修复**：最小窗口 200% 字体月历日期按钮裁切（`max-width: 360px` 压缩内边距/列间距）；未来日志快速记录输入被压到 11px 与选择器溢出（`.rapid-input-bar` 换行、`.rapid-picker` 换行、`.rapid-select` `8rem` 基准）；极端高度下设置错误横幅/重试按钮被 `overflow: hidden` 裁出视口（外层纵向可滚动 + `.notice` `min(8.5rem, 30vh)` 高度上限）；托盘置顶失败重新同步勾选并广播设置事件；新增长中文草稿跨视图保留与行内编辑 IME 组合态回车保护测试。
- **功能对照（Swift → Tauri）**：快速记录（Rust 前缀解析、日期/合集/事件归属、真实 `ui26` 长中文提交与 IME 回车忽略）、日记（日期切换、事件分组、滚动 140→140 恢复）、月日志与月历（活动日期/今日描边、跳转当天、草稿、批量迁移）、未来日志（六月卡片、范围导航、移到）、任务状态（完成/取消/重开/恢复/迁移/计划/移到，真实 `ui26` 完成→重开）、双向迁移链（`migratedFromId`/`migratedToId`、迁移历史限制与目标删除保护）、批量迁移（单次事务/过期拒绝/回滚）、合集（CRUD/归档/删除确认、详情快速记录、引用编辑、移出保留原记录、独立滚动）、索引（自动汇总、关键词搜索、同窗口跳转、`ui26` 搜索“跨平台” 5 条结果）、事件归属（改归属/取消/删除事件保留任务，`ui26` 持久化 `eventId`）、日反思（按日期草稿、保存/未改动/失败重试/放弃、基准冲突重载）、月反思（双字段完整基准、旧版 `legacyDetail` 保留、清空保护）、行内编辑（点击标题、✓/×、Enter/Esc/失焦保存、IME 保护、冲突重试，`ui26` 自动聚焦/取消恢复/长中文保存）。全部状态：**已验证**。
- **数据安全回归**：旧版迁移 `legacy_fixtures_migrate_losslessly_and_idempotently` + Swift 共享测试；部分迁移重试 `pending_migration_fixture_resumes_only_failed_source`、`first_migration_failure_blocks_writes_and_retry_unlocks`、`partial_migration_merges_monthly_reflection_and_retry_is_idempotent`；未知字段/枚举/未来版本/结构不兼容 `unsupported_unknown_and_incompatible_files_keep_original_bytes`、`structurally_invalid_values_are_not_treated_as_syntax_corruption`、跨语言 manifest 9 样本；损坏文件备份 `corrupt_fixture_uses_unique_backup_without_deleting_older_backup`、`corrupt_recovery_blocks_when_external_modification_precedes_backup`；外部修改 `external_modification_blocks_stale_store_saves_and_keeps_new_bytes`、`external_creation_or_deletion_blocks_stale_missing_and_loaded_stores`；过期修订号 `revisions_reject_stale_submissions_and_advance_on_load_and_commit` 与批处理回滚；写保护 `write_protected_loaded_journal_rejects_session_writes`、只读预览不创建/不改写、真实 `review25` 只读目录写设置失败保留内存值且 `journal.json` 哈希不变；原子保存 `updates_persist_atomically_and_reload_after_restart`、同目录独占临时文件+`sync_all`+重命名+目录同步；失败回滚 `failed_save_rolls_back_memory_state`、`failed_save_reports_command_error_and_rolls_back_memory_and_revision`、设置写失败回滚/重试；旧版 `legacyDetail` `v1_full_fixture_round_trip_preserves_semantics`、`clearing_legacy_reflection_keeps_detail_across_reload_and_remigration`；模式/路径隔离 `production_uses_dedicated_directory_without_sample_import`、`demo_uses_separate_directory_and_seeds_sample_once`、`test_mode_requires_explicit_directory_and_does_not_seed`、`readonly_preview_never_creates_or_modifies_files`、`test_mode_rejects_symlink_with_parent_traversal_aliasing_protected_directory`、单实例模式/目录别名隔离、只读预览设置重合/父子/别名隔离。全部 **已验证**。
- **真实窗口功能交互（`ui26`）**：单一 OS 主窗口与 `.app-shell`；长中文快速草稿在中文组合态按 Enter 不提交、提交后清空并持久化渲染；草稿跨月日志/日记与合集/日志切换保留；行内编辑自动聚焦、Esc 恢复原文、Enter 保存长中文标题并持久化；滚动 140→140；归属事件面板持久化 `eventId`；任务完成→重开回到 `open`；索引搜索 5 条结果同窗口展示。
- **真实窗口布局矩阵**：4 种窗口尺寸（默认 `376×620`、最小 `320×380`、宽 `760×508`、高 `400×768` 逻辑像素）× 6 档字体（75/100/125/150/175/200%）× 13 个状态（日记、日迁移面板、月日志、月归属面板、未来日志、未来移到面板、合集列表、合集详情、合集迁移面板、索引、外观设置、设置错误对话框、主窗口设置错误横幅）= **312 次审计，0 项问题**（文档/主滚动区横向溢出、外层纵向裁切、按钮裁切/重叠/越界、控件过小/越界、文本裁切/横向溢出、对话框溢出）；四份报告各 78 条，设置错误对话框与主窗口错误横幅在全部 6 档字体均执行审计（2026-12-25 重新运行确认）。`min`/`tall` 200% 字体下各 8 个关键状态存有真实窗口截图（`/tmp/desktodo-25-smoke/shots/ui26-*`，16 张 gate 均 `ok`）；极端高度下设置错误横幅位于可滚动外层（`scrollHeight 772 > clientHeight 348`，`overflow-y: auto`），重试按钮可通过外层滚动到达。
- **其他真实窗口回归（当前代码）**：`review25` 最终复跑通过（Tauri 运行时 DOM 快捷键不触发；只读目录下 150% 内存生效、`desktop.revision=1`、`settingsError=Permission denied`、磁盘保持 125%、`journal.json` 哈希不变；点击重试清除错误并写入 150%、日志哈希仍不变、重启恢复 150% 深色置顶）；`geometry` 重置位置/大小与三次置顶同步；`offscreen` 离屏恢复主屏默认；`dpi_restore` 1x 保存 frame 在 2x 重算为 `752×1240` 并持久化实际读回；`multimonitor` 真实双显示器恢复与重置（副屏 `-2200,2300` → `-808,2282`）；`duplicate_primary` 第二进程约 250ms 退出、0.25s 内激活隐藏主窗口且 frame 保持 `3032,116`；`bundle_hide_reopen` 最新代码捆绑应用关闭按钮两次隐藏、LaunchServices 重新打开均显示并聚焦（约 0.77s/0.88s），位置/大小/置顶保留；`corrupt`/`after_corrupt` 损坏设置回退默认、日志哈希不变、写入 125% 重启恢复。
- **最终自动化（阶段 2.6 审查收尾后）**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **153** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 38、`desktodo-desktop` 89，0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建、`pnpm --filter desktop-sticky-note tauri:build:debug` 通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。
- **平台矩阵**：

| 平台 | 自动化测试与构建 | 真实窗口自动验收 | 真实桌面人工项 | 状态 |
| --- | --- | --- | --- | --- |
| macOS Apple Silicon | 本地 Apple M4（arm64，macOS 26.7.2）：Swift 49/self-test 351、Rust 153（desktop 89）、Vitest 83、Tauri debug 构建全部通过 | 已验证：几何/离屏/DPI 帧恢复/真实双显示器/重复启动/LaunchServices 隐藏重开/损坏设置/`review25`/`ui26`/312 项布局审计；本轮 `review26_reset`、`review26_error_banner`、只读预览零写入、隐藏主窗口重复启动、首次并发启动 | 托盘鼠标点击、原生菜单物理键盘加速、物理热插拔、跨物理 DPI 显示器拖拽、真实鼠标关闭/最小化、真实最小化后重复启动 → **未执行（待人工验收）**（`AXIsProcessTrusted=false`，无 AX/CG 事件权限） | 自动化与隐藏重复启动通过；人工项未执行 |
| macOS Intel | CI `macos-15-intel`：Swift build/test/self-test、Rust、前端、Tauri debug 构建（三平台 CI 结果见交付记录/最新 GitHub Actions） | 无 Intel 真机会话 → **未执行（待实机验收）** | 同 macOS Apple Silicon → **未执行（待实机验收）** | CI 结果见交付记录；实机未执行 |
| Windows | CI `windows-latest`：Rust workspace 测试、前端测试/构建、Tauri debug 构建（三平台 CI 结果见交付记录/最新 GitHub Actions） | 无 Windows 真机 → **未执行（待实机验收）** | 托盘点击、置顶、隐藏/重新激活、重复启动（含最小化）、退出、缩放、多显示器、跨 DPI、热插拔、文件替换/权限语义 → **未执行（待实机验收）** | CI 结果见交付记录；实机未执行 |
| Linux | CI `ubuntu-latest`：Rust workspace 测试、前端测试/构建、Tauri debug 构建；`hide_strategy` 单元测试覆盖 Linux 始终最小化降级（三平台 CI 结果见交付记录/最新 GitHub Actions） | 无 Linux 桌面会话 → **未执行（待实机验收）** | 真实无托盘桌面最小化降级、托盘点击、快捷键、隐藏/重新激活、重复启动（含最小化）、退出、缩放、多显示器、跨 DPI、热插拔 → **未执行（待实机验收）** | CI 结果见交付记录；实机未执行 |

- **未解决问题/限制**：本机辅助功能未授权，托盘菜单鼠标点击、原生菜单物理按键、真实鼠标关闭/最小化、真实最小化后重复启动无法自动执行；物理热插拔与跨物理 DPI 拖拽未实际执行（离屏/1x→2x/双显示器自动用例通过）；Windows/Linux 与 macOS Intel 真机交互未执行，均标记「未执行/待实机验收」，不以 CI 或单元测试替代；Apple Silicon CI 运行器不可用，CI 固定 macOS Intel 运行器；移动端/安装包/云同步/SQLite/番茄钟等按范围限制未开始。推送后的三平台 CI 实际结果与运行地址在交付说明中列出。各待人工项的可执行步骤见 README「待实机验收记录与可执行步骤」与下方 6.2.3。

### 6.2.3 阶段 2.6 审查收尾（四项 P1 与 P2，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围**：保持 JSON v1 格式、Swift 原实现、现有业务写保护与真实 Swift 用户数据不变；未引入依赖；未进入阶段 3、未打包/发布安装包、未合并 `main`。全部自动化测试只用 `fixtures/` 与临时目录；真实窗口使用 `/tmp/desktodo-25-smoke` harness 与 `/tmp/desktodo-26-preview`、`/tmp/desktodo-26-first` 等独立临时目录。
- **P1-1 只读预览全预览目录零写入**：`adapters/paths.rs` 的 `normalize_path` 改为左到右跟随符号链接的路径解析（`Prefix`/`Root`/`Parent`/`Normal`，最多 40 跳，缺失/悬空最终项可解析），`path_key`/`is_same_or_inside` 根目录安全；`directory_path_is_outside_preview` 与 `settings_path_is_outside_preview` 判定卷根、父/子目录、符号链接别名与缺失路径。`settings.rs` 的 `SettingsStore::load_scoped` 只接受安全路径；`write_atomic` 以实际创建临时文件的目录（必要时 `ensure_private_dir` 校验）和最终替换目录项校验预览范围，拒绝最终项符号链接，最终 `rename` 前再次复核规范目录与最终项。`DataPlan::preview_scope` 同时约束单实例运行时目录候选，`single_instance::select_runtime_dir_from` 跳过与预览范围重合的候选并选择安全候选；全部不可用时明确报错。回归：`readonly_settings_path_selection_handles_roots_same_dir_all_covered_aliases_and_missing_paths`、`readonly_settings_avoid_overlapping_aliased_and_ancestor_preview_paths`、`scoped_store_persists_safe_path_after_restart_and_stays_memory_only_inside_preview`、`settings_symlink_path_is_preserved_for_scoped_and_unscoped_stores`、`settings_write_checks_actual_temp_directory_and_final_entry_not_preview`、`readonly_preview_desktop_state_never_writes_inside_preview_tree`、`preview_overlap_rejects_runtime_writes_and_selects_safe_candidate`。真实冒烟：预览 `HOME`/数据目录含候选 runtime 与 readonly-settings 目录、`journal.json`、`marker.txt` 和指向树外 `outside-target.txt` 的符号链接，独立 `TMPDIR` 与安全候选位于预览树外；readonly 启动后更新外观（1.25 深色）并重置大小/位置，退出前后 `before.json`/`after1.json`/`after2.json` 完全一致（路径、SHA-256、权限、符号链接目标），树外目标内容保持 `outside target original`；设置写入预览树外安全目录（`.../readonly-settings/readonly-preview-settings-78c52df546132d5d.json`）并清理运行时信息标记（仅留 0600 锁），`review26_preview_restart` 恢复 1.25 深色与实际 frame。所有设置候选均被覆盖时仅内存生效由 `scoped_store_persists_safe_path_after_restart_and_stays_memory_only_inside_preview` 与 `readonly_settings_path_selection_handles_roots_same_dir_all_covered_aliases_and_missing_paths` 覆盖；运行时目录无安全候选时报错由 `preview_overlap_rejects_runtime_writes_and_selects_safe_candidate` 覆盖。
- **P1-2 重复启动成功对应主窗口恢复**：`single_instance.rs` 定义 `ActivationReport { focused }` 与 `ActivationResult`；`desktop.rs` 的 `show_and_confirm_reachable`/`show_main_window_checked` 检查 `is_minimized` 后取消最小化、显示、`is_visible` 且未最小化，缺失主 WebView 返回「主窗口尚未就绪」，聚焦失败单独记录为 `focused=false`；`lib.rs` 通过主线程 `run_on_main_thread` 与 `sync_channel` 等待结果，上限 `MAIN_THREAD_ACTIVATION_TIMEOUT=320ms`，映射入队失败/超时。`claim_in_with_preview` 对一次激活尝试计算总截止时间，`notify_primary`/`send_activation` 在每个连接截止时间内重试，`handle_connection` 仅在回调 `Ok` 时回复成功；`invoke_activation_bounded` 以独立线程与超时等待回调并在 stop 时拒绝。`InstanceGuard::release` 抢激活门后停止监听、删除信息文件；`quit_app` 与 `RunEvent::Exit` 调用 `release_instance_guard`，锁文件保留。回归：`activation_requires_confirmed_visible_window_for_hidden_minimized_and_failures`（隐藏、最小化、入队/窗口未就绪/显示/取消最小化失败）、`activation_retries_injected_failures_until_reachable_and_reports_bounded_failure`（注入失败后恢复成功、持续失败在时限内返回失败）、`exit_during_inflight_activation_hands_off_lock_and_cleans_markers`（退出竞态由副实例接管且信息文件清理）、`concurrent_launches_elect_exactly_one_primary_and_activate_it`。真实冒烟：`duplicate_primary` 隐藏主窗口（`visible=false`）后第二进程退出码 0、约 1.1s 完成，主窗口恢复 `visible=true`、frame 保持 `3032,116`、`752×1240`，无残留进程；真实最小化场景因本机无 AX/CG 权限未自动执行，列入人工表。
- **P1-3 首次并发启动进入正常单实例选举**：`secure_fs::ensure_private_dir` 在 `AlreadyExists` 后 `validate_private_dir` 重新检查是否为普通目录（拒绝符号链接/普通文件/非目录）并校验权限：Unix 所有者需要 rwx（`mode & 0o700 == 0o700`，否则 `PermissionDenied`），过宽权限（如 0755）收紧到 0700 后复核，不可访问目录（如 000）报错；通过后 `claim` 继续 `try_lock` 竞争。回归：`runtime_directory_race_without_existing_dir_elects_one_primary_repeatedly`（5 轮 × 6 线程、初始无 runtime 目录，恰好一个主实例，其余走正常激活）、`only_valid_existing_runtime_directories_enter_lock_contention`（合法目录、同名普通文件、符号链接、0755 收紧、000 拒绝）、`private_directory_is_created_and_isolated_on_unix`、`symlink_markers_are_rejected`。真实冒烟：`review26_first_launch` 全新 `HOME` 与临时目录，启动前 runtime 目录不存在；两个进程同时启动（A=58996、B=58997），`lsof` 显示仅 A 持锁且仅 A 存活，A 报告窗口可见，两个进程均退出 0，退出后运行时目录 0700 仅剩 0600 锁文件、信息 `.json` 已清理，数据目录仅 `instance.lock`/`journal.lock`/`settings.json`/`journal.json`，仅一个 `review26_first_launch` 事件。
- **P1-4 窗口重置等待实际几何结果**：`desktop.rs` 的 `apply_and_confirm_rect`/`confirm_geometry_with` 在 450ms 上限、20ms 轮询内等待实际几何匹配期望轴，并接收 `Moved`/`Resized`/`ScaleFactorChanged` 事件条件变量通知；测试注入「第一次读回仍为旧值，随后变化事件到达」，最终确认成功并保存最终实际位置/尺寸/DPI。`apply_rect_parts` 分别尝试大小与位置并汇总各轴错误；`geometry_outcome_with_apply` 对未应用轴报告明确错误、保留已生效轴实际值，窗口管理器始终不应用时错误包含目标/实际值；最终读回无效时 `persist_geometry_outcome` 不保存新 frame，保留最后确认的设置。中心回退 `reset_window_position` 使用 `confirm_actual_readback` 等待首次稳定读回。回归：`geometry_confirmation_waits_for_delayed_actual_size_position_and_dpi`、`geometry_confirmation_reports_unapplied_request_and_partial_success`（仅大小、仅位置、系统不应用、部分应用）、`geometry_final_readback_failure_preserves_last_confirmed_settings_frame`、`geometry_apply_reports_failures_and_never_persists_unconfirmed_targets`、`apply_rect_with_attempts_both_axes_and_collects_errors`。真实冒烟：`review26_reset` 预置 `900×1000 @ (200,200)`，重置大小后实际 `752×1240 @ (200,200)`（revision 1），重置位置后 `752×1240 @ (3032,116)`（revision 2），桌面视图/设置/重启一致，`journal.json` SHA-256 `8541fbf8…c0418` 不变。
- **P2 设置保存反馈**：`GeometrySaver` 在后台保存前后比较 `last_error`，状态变化时通过 `GeometryNotifier`（`AppHandle` 发出 `desktop-settings-changed`）通知前端；`desktopSettingsOrder` 与 `App.tsx` 展示/清除横幅。回归：`background_geometry_save_failure_and_recovery_notify_frontend_and_persist`（Unix 权限失败→恢复，检查通知、重启读取、`journal.json` 字节哈希不变）、前端 `shows and clears the persistence banner from background geometry failure/recovery events without touching the journal`。真实冒烟：`review26_error_banner` 只读数据目录下重置大小触发错误（revision 1、`Permission denied (os error 13)`、横幅可见），恢复权限后重置位置成功（revision 2、错误 null、横幅消失、磁盘保存实际 frame、日志哈希不变）；`review26_after_error` 重启读取实际 frame 且无错误。
- **P2 外观请求交叉**：`app/desktopSettingsOrder.ts` 用 `pendingFontScale` 与 `pendingAppearance` 独立令牌；`beginAppearance` 只为出现的字段设置待定值，`settleAppearance` 按令牌分别清除，`resolve` 逐字段覆盖；`App.test.tsx` 新增 5 项回归：字体未返回时切换主题、主题未返回时切换字体、乱序成功、单字段失败只回滚该字段、同字段连续主题最新值胜出，以及后台保存横幅测试（Vitest 78→83）。
- **P2 单实例通信时限**：`read_limited_line_until` 每次读取采用剩余截止时间，`handle_connection` 的每个连接线程与 `send_activation` 使用连接/尝试截止时间，`invoke_activation_bounded` 对回调单独限时；保留半包、超长帧、错误 token、陈旧标记与退出交接测试，新增 `partial_frame_timeout_and_slow_activation_do_not_block_later_activation` 验证半包超时和慢激活超时后后续正常激活成功。
- **P2 布局验收记录**：修复 harness `smoke.js` 仅在 200% 字体执行设置错误对话框/横幅审计的问题，使 13 个状态在 6 档字体均执行；重新生成四份 `report26-ui26layout-{min,default,tall,wide}.json`（2026-12-25），每份 6×13=78 条、合计 **312 条、0 问题**，`min`/`tall` 16 张截图 gate 均 `ok`。README 同步更新该覆盖说明与记录。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过（Rust **153**：contracts 9、core 17、storage-json 38、desktop 89；0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83**、Vite 生产构建、`pnpm --filter desktop-sticky-note tauri:build:debug` 通过；Swift 原实现未改动，`swift test` **49**、`.build/debug/DeskTodo --self-test` **351** 通过。
- **本地真实窗口/人工验收表**：

| 验证项 | 系统与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 4 尺寸 × 6 字体 × 13 状态布局审计（312 条） | macOS Apple Silicon，macOS 26.7.2，独立临时数据目录，真实 Tauri WebView | **通过** | 4 份 `report26-ui26layout-*.json` 各 78 条、0 问题；16 张 gate 截图 `ok` |
| 重置默认大小/位置并持久化 | macOS Apple Silicon，同上 | **通过** | `out26-review26_reset.out`：实际 frame 与设置/重启一致，日志哈希不变 |
| 只读预览全目录零写入 | macOS Apple Silicon，同上，`readonly` 模式，独立 `HOME`/`TMPDIR` | **通过** | `before/after1/after2.json` 完全一致，含候选 runtime/readonly-settings/符号链接/树外目标；重启恢复 1.25 深色 |
| 隐藏主窗口后重复启动 | macOS Apple Silicon，同上 | **通过** | `out26-duplicate_review26_final.out`：第二进程退出 0、窗口恢复可见、frame 保持、无残留进程 |
| 最小化主窗口后重复启动 | macOS Apple Silicon，同上 | **未执行** | 本机无 AX/CG 权限；`activation_requires_confirmed_visible_window...` 单元测试覆盖，真实鼠标最小化待人工 |
| 设置后台保存失败/恢复横幅 | macOS Apple Silicon，同上，数据目录 `chmod 555` → `755` | **通过** | `out26-review26_error_banner.out`、`out26-review26_after_error.out`：revision 1/2、横幅出现/消失、磁盘与重启恢复、日志哈希不变 |
| 首次并发启动（runtime 不存在） | macOS Apple Silicon，全新 `HOME` 与临时数据目录 | **通过** | `out26-review26_first_launch.out`：仅 A(58996) 持锁并存活，B 正常激活退出 0，两进程均退出 0，信息标记清理、仅留 0600 锁 |
| 托盘鼠标点击、原生菜单物理快捷键、真实鼠标关闭/最小化、物理拖动、物理热插拔、跨物理 DPI 拖拽 | macOS Apple Silicon，桌面会话；`AXIsProcessTrusted=false`、`CGPreflightPostEventAccess=false`、`CGPreflightListenEventAccess=false` | **未执行** | 无辅助功能/事件权限，无法模拟真实鼠标键盘与物理热插拔；自动逻辑由单元/前端/`review25` 覆盖 |
| 真实窗口/人工项与布局矩阵 | macOS Intel，待指定 Intel 真机与桌面会话 | **未执行** | CI 只验证构建与自动化测试（以推送后记录为准），不作为真机人工验收 |
| 真实窗口/人工项与布局矩阵 | Windows，待指定 Windows 10/11 桌面会话（WebView2） | **未执行** | 同上 |
| 真实窗口/人工项与布局矩阵 | Linux，待指定带桌面会话发行版（含无托盘桌面与 WebKitGTK） | **未执行** | 同上 |

- **可执行人工步骤**：详见 README「待实机验收记录与可执行步骤」（macOS Apple Silicon/Intel、Windows PowerShell、Linux 图形会话、三平台只读预览专项），包含构建命令、独立临时数据目录命令及逐项预期结果；硬件/授权就绪后在目标机执行并记录结果，不把 CI 或单元测试当作真机人工验收通过。

### 6.2.4 阶段 2.6 第二轮收尾（三项 P1，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `f310bf5` 为基线，仅收尾 P1-1/P1-2/P1-4；保持 JSON v1、Swift 实现、业务写入保护、真实 Swift 用户数据与 `main` 不变；测试仅用 `fixtures/` 与 `/tmp/desktodo-27/*` 独立临时目录及既有 `/tmp/desktodo-25-smoke` harness。
- **P1-1 无安全运行目录时只读预览安全降级**：`single_instance.rs` 的 `select_runtime_dir_from` 在预览覆盖全部候选时返回 `None`，`claim_from_candidates_with_timing` 返回 `Claim::SkippedPreview`（`preview_overlap_rejects_runtime_writes_and_selects_safe_candidate` 覆盖）；`lib.rs` 的 `startup_with` 统一启动入口在生产/Demo/Test 继续强制单实例，只读预览 `guard=None` 时继续 bootstrap；设置路径仍由 `DataPlan`/`SettingsStore::load_scoped` 独立判定。回归：`startup_preview_skips_disk_runtime_when_scope_covers_all_candidates_and_keeps_tree_untouched`、`startup_preview_with_covered_runtime_candidates_persists_outside_safe_settings`，既有卷根/别名/符号链接/缺失路径测试保留。
- **P1-2 退出交接协调运行锁、日记锁与激活回执**：`crates/desktodo-storage-json/src/session.rs` 的 `open_with_instance_wait` 以 20ms 间隔有界重试 `instance.lock`；`lib.rs` 的 `STARTUP_JOURNAL_LOCK_WAIT=3s` 在运行锁取得后等待旧 `JournalSession` 释放日记锁。`single_instance.rs` 的 `InstanceGuard` 以共享 `stop` 与 `response_gate` 串行化退出状态与实际 `ok` 写入：`begin_exit` 先到则待发回执变 `denied`、次实例继续等待接手；`secondary_exit_status` 将未激活失败映射为退出码 1；退出清理实例信息并保持锁文件可被后续实例取得。回归：`session_safety.rs` 的 `open_with_instance_wait_handoff_waits_for_release_without_dual_writers`；`lib.rs` 的 `exit_handoff_processes_coordinate_runtime_lock_journal_lock_and_ack_cleanup`（真实双进程）、`continuous_secondary_failure_maps_to_nonzero_exit_status`；`single_instance.rs` 的 `exit_begun_after_confirmation_before_ack_denies_and_secondary_takes_over`、`exit_begun_before_ack_denies_activation_and_secondary_becomes_primary`。
- **P1-4 几何确认不阻塞 UI 事件循环**：`desktop.rs` 的 `GeometryConfirmation::poll` 与 `ActualReadbackConfirmation::poll` 均为非阻塞状态机（每次至多一次读回，不 sleep/等待条件变量）；`confirm_geometry_on_worker` 在后台 worker 驱动并经 `DesktopState.wait_geometry_event` 等事件；`apply_and_confirm_rect_locked` 只在后台 worker/阻塞线程池调用。`commands/desktop.rs` 的 `reset_window_size`/`reset_window_position` 改为 async + `spawn_blocking`；`spawn_reset_window_size`/`spawn_reset_window_position` 供外观面板、原生菜单与托盘统一复用；启动恢复、重新显示、显示器变化与可见性修复均 spawn worker；部分应用返回失败轴并保留实际生效几何，最终读回失败保留上次确认值。回归：`geometry_confirmation_polls_without_blocking_ui_loop_and_persists_delayed_actual_frame`、`geometry_confirmation_partial_unapplied_and_final_failure_persist_consistent_settings`、`actual_readback_confirmation_polls_without_blocking_and_reports_timeout`。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **164** 项（contracts 9、core 17、storage-json 39、desktop 99；0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建、`pnpm --filter desktop-sticky-note tauri:build:debug` 通过；Swift 49 项与 self-test 351 项通过。
- **本地真实窗口验收记录（macOS Apple Silicon / macOS 26.7.2，独立临时目录）**：

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 只读预览全部候选被覆盖：正常打开、字体/主题调整、树不变 | macOS Apple Silicon，真实 Tauri WebView | **通过** | `/tmp/desktodo-27/p1_1_all/before.json` 与 `after.json` 14 项完全一致（含符号链接/树外目标）；`review26_preview` 1.25/深色生效、退出码 0 |
| 只读预览运行候选全覆盖但安全设置树外：重启恢复 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-27/p1_1_safe_settings/after1.json`/`after2.json` 预览树 9 项均不变；树外 `readonly-preview-settings-1f3e624925d64e3d.json` 写入并在 `review26_preview_restart` 恢复 1.25/深色 |
| 隐藏主窗口后重复启动激活 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-27/p1_2_duplicate`：次进程退出 0（约 305ms），主窗口恢复可见，运行锁可取得、`.json` 清理、日志哈希不变 |
| 无退出竞争连续重复启动（3 轮） | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-27/p1_2_duplicate_batch`：3 轮均退出 0、窗口恢复、单实例，日志字节不变 |
| 退出后立即启动 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-27/p1_2_exit_restart`：A/B 均退出 0 且可见，`instance.lock`/`journal.lock`/运行锁可取得，信息清理、日志不变 |
| 持续激活失败返回非零 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-27/p1_2_continuous_failure`：约 3.26s 退出码 1，138 次激活尝试被拒 |
| 重置默认大小/位置（命令与外观面板按钮） | macOS Apple Silicon，同上 | **通过** | `review26_reset`、`review27_ui_reset`：`700×900 @ (1500,300)` → `752×1240 @ (3032,116)`，视图、实际窗口、`settings.json` 一致，无错误反馈 |
| 设置保存失败横幅/恢复与重启 | macOS Apple Silicon，同上，数据目录 `chmod 555` → `755` | **通过** | `/tmp/desktodo-27/review26_error_banner`：revision 1 错误横幅；revision 2 清除；重启恢复实际 frame、日志 SHA-256 不变 |
| 受控双进程“运行锁释放、日记锁仍持”、确认后未发回执退出 | 自动化进程测试（macOS Apple Silicon，`cargo test`） | **通过** | `exit_handoff_processes_coordinate_runtime_lock_journal_lock_and_ack_cleanup`、`exit_begun_after_confirmation_before_ack_denies_and_secondary_takes_over` 等 |
| macOS Intel / Windows / Linux 真机桌面与 Linux 图形会话外观面板/原生菜单/托盘实测 | 各平台待指定真机 | **未执行** | 本机仅 macOS Apple Silicon；CI 只覆盖自动化与构建，以推送后三平台 CI 记录为准 |

### 6.2.5 阶段 2.6 第三轮收尾（两项 P1，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `90232b4` 为基线，仅处理 P1-1（Windows/Linux 只读预览覆盖 WebView 自身写入）与 P1-2（离屏窗口实际恢复后次实例才收到成功回执）；保持 JSON v1、Swift 实现、真实 Swift 用户数据、`main`、阶段 3/打包/发布不变，不引入新依赖。验证均使用 `fixtures/`、`/tmp/desktodo-25-smoke` harness（不纳入仓库）与独立临时目录 `/tmp/desktodo-29-final/*`。
- **P1-1 建窗前解析 WebView 存储**：`apps/desktop/src-tauri/tauri.conf.json` 主窗口声明新增 `"create": false`，`lib.rs` `.setup` 在 `create_main_window` 前先解析 `DataPlan`、`preview_scope`、`app_local_data_dir` 并调用 `resolve_webview_storage_plan`；可写模式返回 `WebViewStoragePlan::Default`，既有生产/Demo/Test 启动与数据目录不变。`adapters/paths.rs` 对只读预览在 Windows/Linux 检查平台默认目录、`secure_fs::user_private_root()/webview-readonly/preview-<fnv1a64(path_key(preview))>`、`secure_fs::user_private_temp_root()/webview-readonly/preview-<hash>`：`webview_candidate_is_safe` 以 `path_key`（跟随符号链接/目录别名）拒绝候选位于预览内或预览位于候选内（覆盖 WebView 自身子目录与缓存），最终项为符号链接时必须指向已有目录、普通项需为目录或不存在；首个安全候选返回 `Explicit { data_directory, incognito: true }`，缺失默认目录不会被创建。全部候选不安全时返回明确错误并在建窗、运行注册、设置写入前失败。macOS 返回 `IncognitoDefault` 并设置 `incognito(true)`（`WKWebsiteDataStore.nonPersistentDataStore`）；`desktop::create_main_window` 从配置读取主窗口并应用 `data_directory`/`incognito` 后构建。WebView、设置、单实例运行目录分别判定：运行候选全覆盖时 `SkippedPreview` 继续打开，设置按安全候选树外持久化或内存生效。回归：`readonly_webview_storage_selects_safe_directory_when_default_is_inside_preview`、`readonly_webview_storage_rejects_existing_and_aliased_paths_inside_preview`、`readonly_webview_storage_fails_before_creating_when_every_candidate_is_covered`、`readonly_webview_storage_uses_verified_platform_policy_and_writable_keeps_default`、`startup_preview_without_safe_webview_storage_fails_before_preview_writes`，以及既有 `startup_preview_*` 测试。
- **P1-2 离屏恢复实际几何确认**：`desktop.rs` 将激活拆为 `ActivationStart::{Ready, Pending}`；`show_and_confirm_reachable` 显示前捕获 `intended`，显示后 `decide_post_show_activation` 区分：预显示 frame 可达且实际 frame 相同/DPI 不变（`Keep`）、平台重排后需异步恢复单一可达目标（`RestoreIntended`）、过期离屏预显示 frame 被 OS 自动移入工作区或 DPI 变化时保存实际读回（`PersistActual`）、仍不可达时进入后台恢复（`Recover`）。`confirm_activation_recovery` 在独立线程持 `geometry_operation` 仅应用一次目标，`activation_reachability_poll` 在 `ACTIVATION_RECOVERY_TIMEOUT=600ms` 内轮询 `is_visible`/`is_minimized`/实际 `current_rect`/`monitor_areas_with_primary`，只有可见、未最小化、几何有效且 `best_monitor_index` 落入当前显示器可用工作区才 `flush_frame` 实际读回与 DPI 并返回成功；否则截止时返回包含可见/最小化/工作区/当前坐标与 DPI/应用错误细节的错误，`focused` 独立记录。`DesktopState` 新增 `geometry_generation: AtomicU64` 与 `activation_recovery_active`：每次几何操作/恢复递增代次，`apply_and_confirm_rect_cancellable` 在等待期间及时取消旧目标，`apply_and_persist_rect_off_main`/`perform_reset_window_*`/`confirm_activation_recovery` 只在代次仍当前且未退出时持久化，`activation_recovery_active` 期间 `ensure_window_visible` 不因 `Focused(true)` 再提交竞争修正；退出即中止恢复。`lib.rs` 通过主线程队列等待快速阶段（320ms）与恢复结果（900ms）；`single_instance.rs` `DEFAULT_CLAIM_TIMING` 调整为 total 3s / attempt 1.2s / socket 1.1s，保留已通过复审的退出状态、回执门控、运行锁与日记锁交接。回归：`activation_post_show_restores_onscreen_geometry_and_accepts_actual_os_moves`、`activation_recovery_waits_for_delayed_actual_work_area_frame`、`activation_recovery_fails_in_deadline_when_window_stays_offscreen`、`activation_recovery_persists_actual_os_moved_frame_and_dpi_not_stale_target`、`activation_recovery_aborts_during_exit_and_generation_cancels_stale_tasks`，既有 `activation_requires_confirmed_visible_window_for_hidden_minimized_and_failures`、`exit_during_inflight_activation_hands_off_lock_and_cleans_markers`、`concurrent_launches_elect_exactly_one_primary_and_activate_it` 等保留并通过。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **174** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 109；0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 预览树含初始不存在的默认 WebView 目录且全部运行/设置候选被覆盖：正常入口打开、调整外观、关闭、重启 | macOS Apple Silicon，真实 Tauri WebView | **通过** | `/tmp/desktodo-29-final/p1_1_absent_default`：默认目录 `home/Library/Application Support/com.desktodo.tauri` 始终不存在；树 6 项快照 before/after/restart 完全一致（权限/哈希/链接目标）；`review26_preview` 1.25/深色生效，restart 回默认值，日志「只读预览 WebView 使用非持久化存储」 |
| 默认 WebView 目录已存在（空目录） | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-29-final/p1_1_existing_default`：树 7 项启动/重启均不变，默认目录仍为空 |
| 目录别名落入预览范围 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-29-final/p1_1_alias_default`：`alias-home -> real-preview/home`，树 7 项启动/重启均不变，默认目录未创建，别名目标未变，树外目标不变 |
| 运行候选全覆盖但设置树外安全路径：重启恢复 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-29-final/p1_1_safe_settings`：写入 `readonly-preview-settings-15d76ea17df477c2.json`，重启恢复 1.25/深色/frame `(3032,116,752,1240,@2)`，树 6 项两次不变 |
| 隐藏后重复启动（屏内快速路径） | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-29-final/p1_2_duplicate` / `p1_2_duplicate_warm`：次进程退出 0（冷 1343ms / 热 268ms），实际 `outer=(3032,116)`、`inner=752×1240`、`revision=1`，日志空 |
| 隐藏→重复启动连续 3 轮 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-29-final/p1_2_duplicate_batch`：550/412/307ms 退出 0，3 轮位置均保持 `(3032,116)`，gate ok，最终单实例 |
| 退出后立即启动 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-29-final/p1_2_exit_restart`：A/B 均退出 0 且可见，`instance.lock`/`journal.lock` 可取得，实例 `.json` 清理，仅剩运行 `.lock`，日志空 |
| 受控持续拒绝激活退出非零 | macOS Apple Silicon，真实子进程 + 受控拒绝监听 | **通过** | `/tmp/desktodo-29-final/p1_2_continuous_failure`：3321ms 退出码 1，140 次合法激活帧被拒，stderr 明确失败 |
| 可写模式生产/Demo/Test 启动回归 | macOS Apple Silicon，同上 | **通过** | `/tmp/desktodo-29-final/writable_production`、`writable_demo`、`p1_2_exit_restart`：WebView 可见加载、数据与锁位于 `Application Support/com.desktodo.tauri`、`-demo` 与测试目录，运行锁正常 |
| 真实鼠标最小化后重复启动、托盘、物理快捷键、跨 DPI 拖动、物理热插拔/副屏断开 | macOS Apple Silicon 桌面会话 | **未执行** | 本机无辅助功能/屏幕事件授权；`core:default` 不授予 `core:window:allow-minimize`，无法脚本触发真实最小化；最小化路径由 Rust 隐藏/最小化测试覆盖，人工步骤见 README |
| Windows 普通账户 WebView2 默认目录落入临时预览树全过程零写入、ACL/路径别名/文件替换；离屏/副屏断开/最小化重复启动与退出交接 | Windows 10/11 桌面会话 | **未执行** | 无 Windows 真机；解析/别名/覆盖/提前失败由 Rust 跨平台逻辑单测覆盖，ACI/路径别名/文件替换为正式分发门槛；三平台 CI 只作自动化/构建证据 |
| Linux WebKitGTK 默认目录落入临时预览树零写入；外观面板与原生菜单重置、无托盘任务栏恢复、最小化/离屏后重复启动、退出交接 | Linux 图形桌面会话（X11/Wayland，含无托盘） | **未执行** | 无 Linux 桌面会话；三平台 CI 只作自动化/构建证据；步骤见 README |
| macOS Intel 真机副屏断开、跨 DPI、Dock/托盘/物理快捷键与最小化恢复 | macOS Intel 桌面会话 | **未执行** | 本机仅 Apple Silicon；CI `macos-15-intel` 仅自动化/构建证据 |

- **未解决问题/限制**：本机辅助功能与屏幕事件权限未授权，真实鼠标/托盘/物理快捷键/物理热插拔与最小化后重复启动无法自动执行，已按上表标为未执行并给出人工步骤；Windows/Linux/macOS Intel 真机项未执行，不以 CI 或单元测试替代；当前仍停在阶段 2.6 等待复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.6 阶段 2.6 第四轮收尾（两项 P1，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `a0109ba8142f644f94789de09b54eade4a5babad` 为基线，仅处理 P1-1（Windows 只读预览校验 WebView2 实际生效数据目录）与 P1-2（激活成功后旧几何任务不能再改变已确认位置）；保持 JSON v1、Swift 实现、真实 Swift 用户数据、`main`、阶段 3/打包/发布不变，不引入新的 Rust/Cargo 依赖。验证使用 `fixtures/`、`/tmp/desktodo-25-smoke` harness（不纳入仓库）与独立临时目录 `/tmp/desktodo-31-final/*`。
- **P1-1 WebView2 实际数据目录校验**：`apps/desktop/src-tauri/src/adapters/paths.rs` 新增 `WebViewPlatform::{Windows,Linux,MacOs}`、`WindowsRegistryRoot`、`WindowsWebView2OverrideSource` 与 `lookup_windows_webview2_override`。只读预览在 Windows（或注入测试）先检查 5 个覆盖环境变量是否存在：存在任一时跳过注册表，若存在 `WEBVIEW2_USER_DATA_FOLDER` 则以其解析后的绝对路径作为生效覆盖，否则继续使用常规候选；均不存在时按 Root `HKLM` 后 `HKCU`、AppId 显式 AUMID 后 exe 文件名查询 `Software\Policies\Microsoft\Edge\WebView2\UserDataFolder`（不查 `*`），空值、读取错误、缺少 exe 名称、相对路径无法解析或非绝对均返回无法确认并拒绝。`resolve_windows_override_path` 接受绝对路径（含 Windows drive/UNC，即使测试运行在 macOS）并以 exe 目录解析相对路径；`windows_path_key`（测试与注入源路径键）统一 `/`→`\`、`\\?\C:\`、`\\?\UNC\`、UNC 共享根、驱动器根、大小写、`.`/`..` 和尾随分隔符。`webview_candidate_is_safe_with_keys` 双向拒绝互相包含；安全覆盖直接作为 `WebViewStoragePlan::Explicit { data_directory, incognito: true }` 返回，使 WebView2 使用已校验目录且不落入预览树；不安全覆盖返回包含来源标签与实际路径的明确错误并在建窗前失败。`SystemWindowsWebView2OverrideSource`（`#[cfg(target_os = "windows")]`）通过 `advapi32`/`shell32`/`ole32` 直接 FFI 读取注册表与 `GetCurrentProcessExplicitAppUserModelID`，只读、不改写环境或策略；非 Windows 宿主不启用系统读取，Linux 与 macOS 原有路径不变，可写生产/Demo/Test 仍返回 `Default`。`lib.rs` 仅测试平台枚举由 `WindowsLinux` 改为 `Linux`。回归：`windows_readonly_webview2_accepts_safe_env_override_and_keeps_preview_untouched`、`windows_readonly_webview2_rejects_unsafe_direct_and_aliased_overrides_before_writes`、`windows_readonly_webview2_applies_policy_priority_and_unconfirmed_failure`、`windows_webview2_path_key_handles_volume_roots_case_and_aliases`，全部使用 `MockWindowsOverrides` 注入并在每次断言目录树快照不变；Windows 专属 FFI 本地未编译，以推送后 Windows CI 编译结果为准。
- **P1-2 激活后旧几何任务失效与协调**：`apps/desktop/src-tauri/src/desktop.rs` 新增 `geometry_gate: Mutex<()>`、`geometry_active_tasks: AtomicU64`、`register_geometry_task`/`GeometryTaskActivity` 与 `GEOMETRY_SUPERSEDED_SETTLE_TIMEOUT=300ms`。`apply_and_confirm_geometry_with` 在同一 gate 临界区内检查退出/代次并提交原生窗口操作；若期间被取代，已提交旧任务通过 `GeometryConfirmation` 继续轮询至旧目标就绪或 300ms settle/原截止后返回 `None`，不持久化。`queue_geometry_frame_if_current`、`persist_geometry_outcome_if_current`、`persist_activation_frame_if_current` 只在代次当前且未退出时入队并写设置；重置窗口与后台几何任务均经 `register_geometry_task` 并在结束时释放活动计数。`try_adopt_geometry_for_activation` 以 `try_lock` 尝试 gate：无活跃旧任务时立即把实际 frame 入队（`Fast`），否则返回 `Coordinate` 由 `spawn_activation_geometry_coordination` 启动 `desktodo-activation-geometry` 后台线程处理，主线程永不阻塞。`run_activation_geometry_coordination` 等待 `geometry_operation` 使旧提交完成有界 settle，再在 `geometry_gate` 内采纳并 `persist_activation_frame_if_current` 实际读回；若需恢复则只有一个 fallback/refit 目标经 `ActivationGeometryIo` 提交一次，并由 `activation_reachability_poll` 在 600ms 内确认可见、未最小化、实际 frame 位于当前可用工作区后保存实际 frame 与 DPI；协调期间 `activation_recovery_active`、退出门控、运行锁/日记锁交接、`ACTIVATION_RECOVERY_TIMEOUT` 与快速路径 `Keep`/`RestoreIntended`/`PersistActual`/`Recover`/`Fail` 的分类保持原语义。回归：`activation_adoption_invalidates_queued_old_task_before_it_applies_or_persists`、`activation_adoption_waits_for_submitted_old_request_and_persists_final_actual_dpi`、`activation_adoption_does_not_block_ui_while_old_geometry_gate_is_held`，以及既有离屏/隐藏/最小化/退出交接/并发激活与几何测试。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，Rust **181** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 116；0 failed/ignored）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| Windows 只读预览无覆盖、安全覆盖、不安全（直接/别名）覆盖、策略优先级与无法确认：目录树零写入、生效目录与拒绝时机（注入配置） | 本地自动化（非 Windows 宿主注入），目标逻辑 Windows WebView2 | **通过（注入单测）** | `windows_readonly_webview2_accepts_safe_env_override_and_keeps_preview_untouched`、`windows_readonly_webview2_rejects_unsafe_direct_and_aliased_overrides_before_writes`、`windows_readonly_webview2_applies_policy_priority_and_unconfirmed_failure`：每次前后目录树快照相同，安全覆盖被选为 `Explicit`，不安全/无法确认在写入前返回明确错误 |
| Windows 真实 WebView2 无覆盖/安全覆盖/不安全覆盖零写入、真实环境变量与注册表策略、ACL/路径别名/文件替换 | Windows 10/11 普通账户桌面会话 | **未执行** | 无 Windows 真机；Windows 专属 FFI 待 Windows CI 编译；真实生效目录、启动前后目录树/哈希/链接目标、策略保留与恢复按 README 第四轮步骤记录 |
| P1-2 旧任务提交前排队、提交后晚到、UI 非阻塞与最终实际 DPI（注入 IO） | 本地自动化（macOS Apple Silicon） | **通过** | `activation_adoption_invalidates_queued_old_task_before_it_applies_or_persists`、`activation_adoption_waits_for_submitted_old_request_and_persists_final_actual_dpi`（回执晚于晚到旧请求且只保存 safe_rect @1.5 DPI）、`activation_adoption_does_not_block_ui_while_old_geometry_gate_is_held` |
| 只读预览 macOS 默认目录缺失/写入恢复/树外设置重启 | macOS Apple Silicon 桌面会话，真实 Tauri WebView | **通过** | `/tmp/desktodo-31-final/p1_1_absent_default`、`p1_1_restart_memory`：树 6 项快照一致、默认目录不存在、默认值重启恢复；`p1_1_safe_settings`：树外设置保存并重启恢复 1.25/深色/frame `(3032,116,752,1240,@2)`，树 6 项两次不变 |
| 隐藏后重复启动、3 轮批量重复启动、退出后立即启动、持续拒绝激活、可写生产/Demo 回归 | macOS Apple Silicon 桌面会话，真实 Tauri WebView | **通过** | `/tmp/desktodo-31-final/duplicate_primary`（次进程 exit 0，冷 1094ms，`outer=(3032,116)`、`inner=752×1240`、revision 1、frame `@2`）；`review27_duplicate_batch`（346/259/281ms exit 0，位置/revision 一致）；`p1_2_exit_restart`（A/B exit 0，锁可取得，仅剩解锁 `.lock`）；`p1_2_continuous_failure`（3372ms exit 1，135 次合法激活帧被拒）；`writable_production`/`writable_demo` 可见、无错误 |
| 真实鼠标最小化恢复、物理断开副屏后再次启动、跨 DPI 拖动、托盘点击、物理快捷键 | macOS Apple Silicon 桌面会话 | **未执行** | 本机 `AXIsProcessTrusted=false`、无 CG 事件权限；最小化/离屏路径由自动化测试及隐藏入口覆盖，人工步骤见 README |
| Linux 真实 WebKitGTK 默认数据目录落在预览树零写入；外观面板与原生菜单重置、无托盘任务栏恢复、最小化/拔屏后重复启动 | Linux 图形桌面会话（X11/Wayland，含无托盘） | **未执行** | 无 Linux 桌面会话；三平台 CI 仅自动化/构建证据；步骤见 README |
| macOS Intel 真机物理副屏断开/跨 DPI/鼠标最小化恢复/托盘/物理快捷键 | macOS Intel 桌面会话 | **未执行** | 本机仅 Apple Silicon；CI `macos-15-intel` 仅自动化/构建证据 |

- **未解决问题/限制**：Windows 真实 WebView2 与真实环境变量/注册表策略、Linux 桌面会话、macOS Intel 真机与需要辅助功能/屏幕录制授权的鼠标/托盘/物理快捷键仍未执行；ACL、路径别名、文件替换仍是 Windows 正式分发门槛；Windows FFI 首次编译以推送后 CI 为准。当前停在阶段 2.6 等待复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.7 阶段 2.6 第五轮收尾（两项 P1，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `f82e2c9347d503b33cd95fd7ae16efc3cb8a636a` 为基线，仅处理 P1-1（Windows 注册表句柄与生产 UNC 路径校验）与 P1-2（旧原生几何请求未确认时不能激活成功）；保持 JSON v1、Swift 实现、真实 Swift 用户数据、`main`、阶段 3/打包/发布不变，不引入新依赖。验证使用 `fixtures/`、`/tmp/desktodo-25-smoke` harness 与独立临时目录 `/tmp/desktodo-32-final/*`。
- **P1-1 句柄与 UNC 路径身份**：`adapters/paths.rs` 中 `HKEY_LOCAL_MACHINE`/`HKEY_CURRENT_USER` 改为 `0x8000_0002u32 as i32 as isize as Hkey` / `0x8000_0001u32 as i32 as isize as Hkey`，符合 WinSDK `(HKEY)(ULONG_PTR)(LONG)0x8000000x` 的 64 位符号扩展；只读 FFI 与覆盖优先级保持不变。`path_key_checked` 在 Windows 先调用共享的 `windows_path_key` 做绝对路径形式校验，再通过 `normalize_host_path_checked` 逐组件解析已有符号链接/junction/canonical path，随后再次以同一 Windows 词法键规范化：普通 `\\server\share` 与扩展 `\\?\UNC\server\share`（共享根、已存在子目录、缺失末级、大小写、别名）得到同一身份；设备路径、不完整 UNC、相对/根相对/驱动器相对、读取或规范化失败返回错误。`resolve_webview_storage_plan` 对预览键、覆盖路径和所有候选使用 checked 结果，任一无法确认或落入/包含预览树都在创建 WebView2 前返回明确错误；`windows_override_is_safe`、`directory_path_is_outside_preview`、设置与 test 保护判定均失败关闭；可写模式、Linux 与 macOS 原有行为不变。回归：`windows_readonly_webview2_unifies_unc_and_extended_unc_aliases_before_writes`、`windows_registry_ffi_reads_both_predefined_roots_and_distinguishes_missing`（Windows-only，由 Windows CI 实跑）、扩展 `windows_webview2_path_key_handles_volume_roots_case_and_aliases`，并保留既有注入配置测试。
- **P1-2 原生请求确认状态机**：`desktop.rs` 新增 `NativeGeometryRequestTracker`/`PendingNativeGeometryRequest` 与 `DesktopState::native_geometry_requests`。在 `geometry_gate` 内提交原生操作后登记带期望轴的请求；读回样本匹配期望轴才将对应请求及更早请求移除（后续已确认操作覆盖旧请求），同步取消（无期望轴）不登记；旧 worker 在 300ms `GEOMETRY_SUPERSEDED_SETTLE_TIMEOUT` 后退出但未匹配时不删除挂起请求。`try_adopt_geometry_for_activation` 将未确认请求与活跃任务一并视为需要后台协调；`wait_for_pending_native_geometry_requests` 在 `ACTIVATION_RECOVERY_TIMEOUT=600ms` 内等待事件并重读，只有挂起请求清空且未超过期限才允许 `AdoptActual`（直接采纳或单一 fallback 恢复）或 `ApplyTarget`；短暂屏内坐标不会清除挂起请求，期限耗尽是明确 `Err` 且不保存。`run_activation_geometry_coordination`/`confirm_activation_recovery` 自身恢复请求同样登记并在成功确认后完成；退出轮询、UI 非阻塞、实际 frame/DPI 持久化与代次门控保持。回归：`activation_adoption_refuses_success_until_late_old_request_after_settle_cap_finishes`、`activation_adoption_fails_if_old_request_never_confirms_and_late_event_keeps_settings`，以及既有五项激活 adoption/确认测试和离屏/隐藏/最小化/退出交接测试。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **184** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 119；0 failed/ignored；Windows-only 单测本地未编译，Windows CI 结果以推送后记录为准）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 生产 UNC/扩展 UNC 路径身份、别名、缺失尾段、双向包含与无法确认拒绝（注入配置） | 本地自动化（macOS Apple Silicon 交叉验证共享词法键）；Windows CI 编译 | **通过（注入单测）** | `windows_readonly_webview2_unifies_unc_and_extended_unc_aliases_before_writes`、`windows_webview2_path_key_handles_volume_roots_case_and_aliases`：共享根/子目录/缺失尾段/大小写/别名重叠均拒绝，独立路径接受，设备路径无法确认；前后目录树快照不变 |
| 真实 FFI HKLM/HKCU 读取与缺失策略区分 | Windows CI 运行器（自动化，非人工实机） | **以推送后 CI 为准** | `windows_registry_ffi_reads_both_predefined_roots_and_distinguishes_missing`：使用真实 `advapi32` FFI 对两个预定义根读取唯一 AppId，确认返回 `Ok(None)` 而非无效句柄错误 |
| 真实 Windows WebView2 无/安全/不安全覆盖、真实 HKLM/HKCU 策略、真实 UNC 共享、ACL/路径别名/文件替换 | Windows 10/11 普通账户桌面会话 | **未执行** | 无 Windows 真机；按 README 第五轮步骤记录实际生效目录、目录树/哈希/链接目标与零写入证据；ACL/别名/文件替换为正式分发门槛 |
| 旧请求在 300ms 等待上限之后才生效，短暂屏内不得成功，最终按实际几何/DPI 成功 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `activation_adoption_refuses_success_until_late_old_request_after_settle_cap_finishes`：旧 worker 到达 300ms 上限退出后窗口仍屏内但结果未返回、未落盘；晚到旧目标与 `@1.0` 生效后经恢复仅保存实际 safe frame `@1.5`，applied 仅 `[safe_rect]` |
| 旧请求始终未确认，窗口短暂可达必须有界失败；失败后晚到旧事件不覆盖设置 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `activation_adoption_fails_if_old_request_never_confirms_and_late_event_keeps_settings`：约 600ms 内返回含「旧的窗口几何请求」错误，内存与落盘设置均保持 initial；交付晚到旧事件后设置仍为 initial |
| 已有激活路径回归：未提交旧任务取消、已提交旧请求及时完成、UI 不阻塞 | 本地自动化（macOS Apple Silicon） | **通过** | `activation_adoption_invalidates_queued_old_task_before_it_applies_or_persists`、`activation_adoption_waits_for_submitted_old_request_and_persists_final_actual_dpi`、`activation_adoption_does_not_block_ui_while_old_geometry_gate_is_held` 及既有离屏/隐藏/最小化/退出测试 |
| 只读预览默认缺失/内存恢复/树外设置重启 | macOS Apple Silicon 桌面会话，真实 Tauri WebView | **通过** | `/tmp/desktodo-32-final/p1_1_absent_default`、`p1_1_restart_memory`、`p1_1_safe_settings`：默认目录不存在，树 6 项前后/重启一致，外观 1.25/dark/frame `(3032,116,752,1240,@2)` 保存并重启恢复，日志「只读预览 WebView 使用非持久化存储」 |
| 隐藏后重复启动、3 轮重复启动、退出后立即启动、持续拒绝激活 | macOS Apple Silicon 桌面会话，真实 Tauri WebView | **通过** | `/tmp/desktodo-32-final/duplicate_primary`（exit 0，1109ms，outer `(3032,116)`、inner `752×1240`、frame `@2`）；`review27_duplicate_batch`（305/251/249ms exit 0）；`p1_2_exit_restart`（A/B exit 0，锁 acquirable，仅剩解锁 `.lock`）；`p1_2_continuous_failure`（3349ms exit 1，139 次合法帧被拒） |
| 真实鼠标最小化恢复、物理拔屏后再次启动、跨 DPI 拖动、托盘点击、物理快捷键 | macOS Apple Silicon 桌面会话 | **未执行** | 本机无辅助功能/屏幕事件权限；最小化/离屏路径由自动化测试与隐藏入口覆盖 |
| Linux 真实 WebKitGTK 零写入、外观面板/原生菜单重置、无托盘任务栏恢复、最小化与拔屏重复启动 | Linux 图形桌面会话 | **未执行** | 无 Linux 桌面会话；CI 仅自动化/构建证据 |
| macOS Intel 真机项 | macOS Intel 桌面会话 | **未执行** | 本机仅 Apple Silicon；CI 仅自动化/构建证据 |

- **未解决问题/限制**：Windows 真实 WebView2/策略/UNC/ACL 与 Linux 桌面、macOS Intel、需辅助功能授权的交互仍未执行；ACL、路径别名、文件替换是正式分发门槛；当前停在阶段 2.6 等待复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.8 阶段 2.6 第六轮收尾（P1-2 剩余两条生产路径，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `432b0fa529c43bf51066643e6208bb08cdbf4fa6` 为基线；P1-1 的 Windows 注册表句柄与生产 UNC 校验保持不变，Windows 实机仍待验证。本轮仅修复恢复请求确认与晚到窗口事件保存两条生产路径，保持 JSON v1、Swift 实现、真实 Swift 用户数据、`main`、阶段 3/打包/发布不变，不新增依赖。
- **恢复请求独立确认**：`desktop.rs` 删除按可达直接清除请求的 `complete_native_geometry_request`，新增 `is_native_geometry_request_pending`。`run_activation_geometry_coordination` 的 `AdoptActual` 恢复循环与 `ApplyTarget` 成功分支，以及 `confirm_activation_recovery` 成功分支，均在提交恢复请求后检查该请求是否仍挂起：窗口处于另一有效位置 B 仅满足可达性，不解除请求待确认状态，不持久化也不回执；循环在有界期限内等待几何事件并重复读取实际位置/大小/DPI，只有请求经实际读回匹配、同步取消或后续已确认结果覆盖后清除，才保存最终实际 frame/DPI 并返回成功；期限耗尽返回 `RECOVERY_REQUEST_UNCONFIRMED`（主窗口恢复请求未在时限内确认完成，无法确认最终窗口几何）。失败后挂起记录保留，后续 `try_adopt_geometry_for_activation` 因挂起请求返回 `Coordinate`。激活/协调 worker 失败、入口激活失败、旧任务被代次取代、存在旧挂起时新提交请求及 `try_adopt` 进入协调分支均递增几何事件代次。回归：`recovery_request_waits_at_alternate_reachable_frame_until_target_is_confirmed`、`recovery_request_never_confirmed_fails_bounded_and_blocks_fast_activation`，既有五项旧请求/非阻塞测试保留。
- **生产 Moved/Resized 保存校验**：`GeometryMessage::Frame` 携带可选 `event_epoch`；`GeometrySaver` 持有共享 `geometry_event_epoch`，在接受队列时、250ms 延迟到期、`Flush` 与 `Stop` 时均重新验证，过期帧丢弃且不覆盖较早有效待保存帧。`NativeGeometryRequestTracker` 新增有界 32 条 `stale_samples`：每个被清除/覆盖的请求目标以不限 DPI 形式记录，实际匹配样本连同旧 DPI 精确记录。`queue_window_frame`（生产 Moved/Resized 入口）与 `persist_window_frame_sync`（隐藏/关闭/退出/ExitRequested 同步刷新）统一调用 `validated_event_geometry`/`sync_persist_geometry_sample`：匹配挂起请求的读回先确认请求并抑制事件持久化；仍存在挂起请求、`activation_recovery_active` 或命中陈旧样本时拒绝入队；合法手动移动/缩放按当前事件代次入队并在延迟/强制刷新时再次校验；受信确认持久化（激活成功、几何结果与启动恢复）绕过事件代次并保持正常保存。回归：`late_window_events_after_failure_do_not_overwrite_confirmed_settings_but_manual_saves`、`superseded_request_target_late_event_cannot_overwrite_newer_confirmed_frame`。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **188** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 123；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 恢复请求提交后窗口先到另一可达位置 B，目标 A 后生效 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `recovery_request_waits_at_alternate_reachable_frame_until_target_is_confirmed`：B 可达期间请求保持挂起、结果未返回、设置仍为 initial；A 实际生效 `@1.25` 读回后成功并保存最终 frame/DPI |
| 窗口持续停在可达 B、恢复请求始终无法确认 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `recovery_request_never_confirmed_fails_bounded_and_blocks_fast_activation`：约 600ms 内返回含「恢复请求未在时限内确认完成」错误，挂起请求保留，后续 `try_adopt` 返回 `Coordinate` |
| 失败后晚到 Moved/Resized 与旧 DPI、旧读回已排队、关闭/退出强制刷新、正常手动保存 | 本地自动化（macOS Apple Silicon） | **通过** | `late_window_events_after_failure_do_not_overwrite_confirmed_settings_but_manual_saves`：旧事件与旧排队帧经延迟/强制刷新均不写内存或 `settings.json`；合法手动移动延迟保存、手动缩放同步保存并可重启读回 |
| 旧请求目标被新确认覆盖后的晚到旧事件 | 本地自动化（macOS Apple Silicon） | **通过** | `superseded_request_target_late_event_cannot_overwrite_newer_confirmed_frame`：新确认保存后旧目标/旧 DPI 事件与同步刷新均被拒绝 |
| 正常屏内激活、隐藏后重复启动、3 轮重复启动、退出后立即启动、持续拒绝激活、只读预览默认目录/树外设置 | macOS Apple Silicon 桌面会话，真实 Tauri WebView | **通过** | `/tmp/desktodo-33-final`：`duplicate_primary` exit 0（744ms，frame `(3032,116,752,1240,@2)`）；`review27_duplicate_batch` 813/664/780ms exit 0；`p1_2_exit_restart` A/B exit 0、锁 acquirable、仅剩解锁 `.lock`；`p1_2_continuous_failure` 4949ms exit 1、139 合法帧被拒；`p1_1_absent_default`/`restart_memory`/`safe_settings` 树 6 项一致、默认目录不存在、树外 `readonly-preview-settings-872c2b07d514a7e5.json` 重启恢复 1.25/dark/frame `(3032,116,752,1240,@2)` |
| Windows 真实 FFI 单测与 UNC 注入测试（自动化） | Windows CI 运行器 | **以推送后 CI 为准** | 沿用第五轮测试，无代码变更；Windows-only `windows_registry_ffi_reads_both_predefined_roots_and_distinguishes_missing` 与 UNC 测试由 Windows CI 执行 |
| Windows 普通账户真实 WebView2／策略／真实 UNC／ACL／路径别名／文件替换／最小化与拔屏重复启动 | Windows 10/11 桌面会话 | **未执行** | 无 Windows 真机；实机步骤见 README 第四／五轮 |
| Linux 真实 WebKitGTK 零写入与桌面交互；macOS Intel 真机；macOS 真实鼠标最小化/物理拔屏/跨 DPI/托盘/物理快捷键 | Linux 图形桌面、macOS Intel／Apple Silicon 桌面会话 | **未执行** | 无 Linux 桌面、无 Intel 真机；本机无辅助功能/屏幕事件授权，人工步骤保留 |

- **未解决问题/限制**：Windows 真实 WebView2 与策略/UNC/ACL 实机、Linux 桌面会话、macOS Intel 与需辅助功能授权的真实鼠标/托盘/物理快捷键仍未执行；ACL、路径别名、文件替换是正式分发门槛；当前停在阶段 2.6 等待复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.9 阶段 2.6 第七轮收尾（P1-2 剩余两条问题，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `62b51e785a932b81dfe76cf6a571c7fde9718323` 为基线；P1-1 不改代码，Windows 实机待验。本轮仅修复新请求确认时保留未确认旧请求，以及部分旧几何拦截同时保留正常手动保存，保持 JSON v1、Swift 实现、真实 Swift 用户数据、`main`、阶段 3/打包/发布不变，不新增依赖。
- **逐请求确认与激活等待**：`desktop.rs` 的 `resolve_native_geometry_requests` 仅移除与本次实际读回完整匹配期望轴的单个请求（多个候选取最新 ID），不再用 `id <= completed_id` 覆盖较旧请求；被移除请求的目标（不限 DPI）与本次观察样本（含 DPI）进入有界短期重复抑制列表。登记任意原生请求、成功确认请求以及任何被拒绝的窗口事件读回都会递增共享几何事件代次。`try_adopt_geometry_for_activation` 在存在任何挂起请求或活跃任务时保持 `Coordinate`；`wait_for_pending_native_geometry_requests` 在 600ms 内等待挂起请求清空（B 确认不清 A），之后协调器重新读回、恢复并确认最终窗口可见、未最小化、位于有效工作区后才保存实际 frame/DPI；A 永不确认则在期限耗尽明确失败并保留记录。双轴 API 错误同步取消的请求不登记，自身读回确认的请求被移除后可正常走快速路径。回归：`newer_request_confirmation_keeps_older_pending_and_saves_only_final_reachable_frame`、`older_request_never_confirmed_fails_activation_even_after_newer_confirms_and_window_reachable`、`cancelled_or_confirmed_request_does_not_block_normal_activation`，并保留既有旧请求 >300ms 后生效、持续离屏失败、非阻塞与退出交接测试。
- **部分旧几何与历史几何保存**：`validated_event_geometry` 仍在存在挂起请求、激活恢复中或命中短期重复样本时拒绝事件入队，并递增事件代次让已排队帧在 `GeometrySaver` 延迟到期、`Flush`、`Stop` 时丢弃；挂起旧请求使「新位置＋旧尺寸」「旧位置＋新尺寸」和旧 DPI 读回均无法入队或通过关闭／退出强制刷新写入。新合法手动读回被接受时清空短期重复抑制列表，历史坐标本身不再永久判旧，因此手动拖回／缩放回先前原生请求确认过的几何能正常延迟保存并可重启恢复。回归：`partial_late_old_geometry_is_rejected_while_old_request_pending_and_on_close`、`manual_move_away_and_back_to_historical_requested_geometry_is_saved`。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **192** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 127；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项、Vite 生产构建通过；Swift 原实现未改动，`swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项通过。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| B 先确认、A 仍挂起；A 晚到移出并带旧 DPI 后恢复 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `newer_request_confirmation_keeps_older_pending_and_saves_only_final_reachable_frame`：B 确认后 A 仍挂起、80ms 无成功回执且设置 initial；A 晚到后经恢复保存最终实际 fallback `(700×900,@1.5)`，窗口、内存设置与 `SettingsStore::load` 一致 |
| B 已确认且窗口可达但 A 永不确认 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `older_request_never_confirmed_fails_activation_even_after_newer_confirms_and_window_reachable`：约 600ms 明确失败，A 保持挂起，后续 `try_adopt` 为 `Coordinate`，几何未应用未落盘 |
| A 同步取消／自身读回确认后正常激活 | 本地自动化（macOS Apple Silicon） | **通过** | `cancelled_or_confirmed_request_does_not_block_normal_activation`：双轴失败不登记；确认后清除并 `try_adopt` 返回 `Fast`，取消路径协调器 200ms 内成功 |
| 部分旧几何（B 位置＋A 尺寸、A 位置＋B 尺寸、旧 DPI）与关闭／退出强制刷新；完整 A 重复事件 | 本地自动化（macOS Apple Silicon） | **通过** | `partial_late_old_geometry_is_rejected_while_old_request_pending_and_on_close`：延迟 320ms 与强制刷新后内存/`settings.json` 均保持 B；完整 A 读回清除请求，重复事件和同步刷新仍不能覆盖 B |
| 手动移开后再拖回／缩放回历史请求几何 | 本地自动化（macOS Apple Silicon） | **通过** | `manual_move_away_and_back_to_historical_requested_geometry_is_saved`：历史 A→保存移动 C→手动返回 A 经 320ms 延迟保存，内存与重启读回均为历史 frame |
| 真实 Tauri WebView 正常激活／隐藏重复启动／退出接力／持续拒绝／只读预览 | macOS Apple Silicon 桌面会话，macOS 26.7.2 | **通过** | `/tmp/desktodo-34-final`：`duplicate_primary` exit 0（1169ms，frame `(3032,116,752,1240,@2)`）；`review27_duplicate_batch` 219/268/266ms exit 0 且 frame 一致；`p1_2_exit_restart` A/B exit 0、锁 acquirable、仅剩解锁 `desktodo-tauri-instance-v2-55cb17643bbbc1b3.lock`；`p1_2_continuous_failure` 3386ms exit 1、139 次合法帧被拒；`p1_1_absent_default`/`restart_memory`/`safe_settings` 树 6 项一致、树外 `readonly-preview-settings-1de5f9a6deead6bc.json` 重启恢复 1.25/dark/frame `(3032,116,752,1240,@2)` |
| Windows 真实 FFI／UNC 自动化（P1-1 沿用） | Windows CI 运行器 | **以推送后 CI 为准** | 本轮未改 `paths.rs`；Windows job 继续编译并运行 Windows-only FFI 与 UNC 测试 |
| Windows 普通账户真实 WebView2／策略／真实 UNC／ACL／路径别名／文件替换／最小化与拔屏后重复启动；Linux 真实 WebKitGTK 与桌面交互；macOS Intel；macOS 真实鼠标最小化／物理拔屏／跨 DPI／托盘／物理快捷键 | Windows 10/11、Linux 图形桌面、macOS Intel／Apple Silicon 桌面会话 | **未执行** | 无对应真机／桌面会话；本机无辅助功能与屏幕事件授权；ACL、路径别名、文件替换仍是正式分发门槛，实机步骤见 README |

- **未解决问题/限制**：Windows 真实 WebView2／策略／UNC／ACL 实机、Linux 桌面、macOS Intel 及需辅助功能授权的交互仍未执行；当前停在阶段 2.6 等待复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.10 阶段 2.6 第八轮收尾（P1-2 剩余两条问题，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `c23890fc22f86b97f7024e3b0b12fe2203ca1dd3` 为基线；P1-1 不改代码，Windows 实机待验。本轮仅修复重复读取同一帧不得确认另一个同目标／容差重叠旧请求，以及请求确认并移出待确认列表后晚到的部分旧几何仍需拦截，保持 JSON v1、Swift 原实现、真实用户数据、阶段 3 与发布行为不变。
- **重复帧只消费一次**：`desktop.rs` 的 `NativeGeometryRequestTracker` 增加 `consumed_observation: Option<(PixelRect, f64, u64)>`。一次实际读回确认一个待确认请求后记录其完整帧与请求 ID；之后轮询或事件处理器再次读到相同矩形／DPI 时，仅可确认提交于该证据之后（ID 更大）的新请求，目标相同或容差重叠的较旧挂起请求保持不变。只有读到与已消耗帧不同（`observations_equal` 之外）的实际帧才清除该边界，旧请求的独立后续证据才可确认；超时仍由原 `wait_for_pending_native_geometry_requests`／协调器明确失败，成功前继续重新读取实际可达窗口并保存其位置、大小与 DPI。
- **轴级围栏与确认边界**：`resolve_native_geometry_requests` 为每个完成请求记录 `CompletedGeometryFence { target, expected_position, expected_size, observed }`（有界 32 条）。`validated_event_geometry` 读取当前已持久化 `settings` frame 作为基线：即使待确认列表已空，也拒绝与旧请求目标位置轴相同而尺寸取当前基线、位置取当前基线而尺寸取旧目标、完整旧目标，以及当前矩形伴随旧请求观察 DPI 的读回；读取基线本身的重复事件是无操作并保留围栏。拒绝分支递增 `geometry_event_epoch`，因此已用旧 epoch 入队的帧在 `GeometrySaver` 250ms 延迟到期、`Flush`、`Stop` 以及关闭／退出 `sync_persist_geometry_sample` 强制刷新时全部丢弃。只有通过校验的新手动几何才清空 `stale_samples` 与 `completed_fences`，以操作顺序建立新的确认边界，手动移开后拖回／缩放回历史坐标、尺寸与 DPI 仍可保存并重启恢复。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **196** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 131；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项保持。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 同目标／容差重叠 A、B：只送 B 完成帧后重复轮询与重复事件 | 本地自动化（macOS Apple Silicon） | **通过** | `repeated_same_frame_with_same_or_overlapping_targets_confirms_only_one_request`：B 可结束、A 保持挂起；相同帧重复 `resolve` 与事件均不确认 A；不同实际帧后 A 才可确认 |
| 同目标旧请求仅重复读到新帧：次实例不得成功并在限期失败 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `activation_fails_when_shared_target_older_request_only_repeats_newer_frame`：B 结束、A 保持挂起，80ms 无成功回执；约 600ms 内返回含「旧的窗口几何请求」错误，内存／`SettingsStore::load` 保持 initial，窗口未应用几何 |
| 同目标旧请求收到独立读回并最终重新可达 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `shared_target_activation_succeeds_after_independent_readback_and_reachability`：移动到不同实际帧再返回后 A 才确认；随后离屏窗口恢复至可达目标 `@1.5` 并保存，窗口、内存与落盘 frame/DPI 一致 |
| A、B 均已移出待确认列表并保存 B 后的混合旧几何／旧 DPI、延迟与关闭退出刷新 | 本地自动化（macOS Apple Silicon） | **通过** | `partial_late_old_geometry_after_requests_completed_is_rejected_and_manual_return_still_saves`：B 位置＋A 尺寸、A 位置＋B 尺寸、B 矩形配旧 DPI 经事件校验均拒绝；已排队旧帧经 320ms 延迟与 `sync_persist_geometry_sample` 强制刷新均不覆盖内存／`settings.json` |
| 新手动确认边界后返回历史位置、尺寸与旧 DPI | 本地自动化（macOS Apple Silicon） | **通过** | 同上测试及 `manual_move_away_and_back_to_historical_requested_geometry_is_saved`：手动移开 C 保存后拖回历史几何经延迟 320ms 与重启读回均为历史 frame |
| 既有 A 挂起期间部分旧帧与完整 A 重复事件回归 | 本地自动化（macOS Apple Silicon） | **通过** | `partial_late_old_geometry_is_rejected_while_old_request_pending_and_on_close`、`newer_request_confirmation_keeps_older_pending_and_saves_only_final_reachable_frame`、`older_request_never_confirmed_fails_activation_even_after_newer_confirms_and_window_reachable`、`late_window_events_after_failure_do_not_overwrite_confirmed_settings_but_manual_saves` 等全部通过 |
| 真实 Tauri WebView 重复启动／退出接力／持续拒绝／只读预览回归 | macOS Apple Silicon 桌面会话，macOS 26.7.2，真实 Tauri WebView，`/tmp/desktodo-35-final` | **通过** | `duplicate_primary` exit 0（1167ms，frame `(3032,116,752,1240,@2)`）；`review27_duplicate_batch` 258/235/229ms 全 exit 0 且 frame 保持；`exit_restart` A/B 均 exit 0 可见、locks acquirable、runtime 仅解锁 lock；`continuous_failure` exit 1（3325ms，136 合法帧被拒）；只读预览树 6 项零写入、默认目录不存在、safe settings dark/1.25/frame 重启一致 |
| Windows 普通账户真实 WebView2／策略／UNC／ACL／路径别名／文件替换／最小化与拔屏重复启动；Linux 真实图形桌面；macOS Intel；macOS 真实鼠标最小化／物理拔屏／跨 DPI 拖动／托盘／物理快捷键 | Windows 10/11、Linux 图形会话（X11/Wayland，含无托盘）、macOS Intel 与 macOS 桌面会话 | **未执行** | 无对应真机或桌面会话／辅助功能授权；本轮只改 `desktop.rs`，P1-1 Windows FFI／UNC 由三平台 CI 编译执行但不等同实机验证；交付后停阶段 2.6 待复审 |

- **未解决问题/限制**：Windows 真实 WebView2／策略／真实 UNC／ACL、Linux 桌面、macOS Intel 及需辅助功能授权的交互仍未执行；本轮未修改 `paths.rs`，P1-1 保持代码复审通过；当前停在阶段 2.6 等待复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.11 阶段 2.6 第九轮收尾（P1-2 剩余三条路径，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `fbe59e12a2cdc3423c545a1fd64b0b1e2475bfe4` 为基线；P1-1 不改代码，Windows 实机待验。本轮仅修复仅 DPI 变化不得确认旧请求、合法移动 C 后仍需拦截晚到部分旧几何／旧 DPI，以及真实手动直接返回历史单轴与旧原生读回的区分，保持 JSON v1、Swift 原实现、真实用户数据、阶段 3 与发布行为不变。
- **DPI 与位置／尺寸证据分离**：`NativeGeometryRequestTracker` 的 `consumed_observation` 改为 `(PixelRect, completed_id)`，`resolve_native_geometry_requests` 用 `geometry_axes_equal` 只比较观察到的位置与尺寸；相同矩形仅 DPI 从 2.0 变为 1.5 时仍视为同一已消耗观察，不能为较早的同目标或容差重叠请求充当独立完成证据。新的位置／尺寸观察、对应取消或可靠原生顺序才清除边界；`wait_for_pending_native_geometry_requests`／协调器的有界等待、超时明确失败、屏内快速激活、退出回执门控与重新确认实际可达 DPI 保持不变。
- **移动 C 后保留围栏**：`validated_event_geometry` 接受合法手动几何时只清空 `stale_samples`，不再清空 `completed_fences`，并在围栏存在时设置 `manual_boundary_after_fence`。`CompletedGeometryFence::sample_is_stale` 继续以当前持久化 frame 为基线拒绝混合位置／尺寸、完整旧目标和当前矩形配旧 DPI；拒绝时递增 `geometry_event_epoch`，已入队旧帧在 250ms 延迟、`Flush`／`Stop` 和关闭／退出 `sync_persist_geometry_sample` 强制刷新时丢弃，C 的内存设置与 `settings.json` 不被覆盖。
- **真实手动直接返回历史单轴**：`baseline_is_native_fence` 判断当前基线是否仍等于某个已完成原生请求目标／观察；非原生基线且尚未建立手动边界时，`sample_returns_one_historical_axis` 允许首次回到历史位置并保持当前尺寸，或回到历史尺寸并保持当前位置，保存组合并标记该围栏 `direct_return_accepted`，同时保留所有围栏阻止后续旧轴／旧 DPI。`manual_full_return_allowed` 保留手动移开 C 后完整返回历史几何（基线不重用旧轴时）。旧原生读回若命中挂起请求期望轴，走 `matched_pending` 确认请求但抑制设置写入；随后相同几何作为新手动事件可通过直接返回边界落盘，体现生产来源／顺序差异。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **202** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 137；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项保持。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 同目标／容差重叠 A、B：只确认 B 后保持位置尺寸不变仅 DPI 2.0→1.5，重复轮询与重复事件 | 本地自动化（macOS Apple Silicon） | **通过** | `dpi_only_updates_do_not_confirm_same_or_overlapping_older_requests`：`resolve` 与 `validated_event_geometry` 在 1.5／1.25／2.0 重复读取均不清除 A；不同位置／尺寸观察后 A 才可确认 |
| 仅 DPI 变化时次实例不得成功并在限期失败；A 后续独立完成时保存实际 DPI | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `activation_fails_when_only_dpi_changes_after_shared_target_newer_confirmation`：B 结束、DPI 改 1.5 后 A 挂起、90ms 无回执、约 600ms 返回「旧的窗口几何请求」、设置仍 initial；`dpi_only_update_does_not_confirm_older_request_but_later_evidence_saves_actual_dpi`：不同位置观察后回到目标 @1.5，A 确认且保存实际 `@1.5` frame |
| 确认 A、B 后接受并保存合法移动 C，再送入混合旧几何与旧 DPI；延迟 320ms 与关闭退出强制刷新 | 本地自动化（macOS Apple Silicon） | **通过** | `legal_move_c_keeps_old_request_fences_for_partial_late_geometry_and_old_dpi`：C 位置＋A 尺寸、A 位置＋C 尺寸、C 矩形 @旧 1.0 均被拒绝；已排队旧帧经延迟与 `sync_persist_geometry_sample` 后内存／`settings.json` 仍为 C |
| 已完成旧请求记录存在时手动直接回到历史位置（保持当前尺寸）及对称回到历史尺寸 | 本地自动化（macOS Apple Silicon） | **通过** | `direct_manual_return_to_historical_axis_saves_with_completed_request_fences`：无中间接受帧，位置返回与尺寸返回均经 320ms 延迟保存并可重启读回 |
| 相同混合几何：旧原生读回被抑制／真实新手动操作保存 | 本地自动化（macOS Apple Silicon） | **通过** | `old_native_readback_of_same_mixed_geometry_is_suppressed_while_fresh_manual_return_saves`：位置轴与尺寸轴对称测试，挂起请求匹配读回经 `matched_pending` 不写设置；随后相同几何的新手动事件经确认边界保存 |
| 既有回归：完全相同帧重复、旧请求 >300ms 生效、无中间移动部分旧帧、手动移开再拖回、超时失败 | 本地自动化（macOS Apple Silicon） | **通过** | `repeated_same_frame_...`、`activation_adoption_refuses_success_until_late_old_request_after_settle_cap_finishes`、`partial_late_old_geometry_after_requests_completed_...`、`manual_move_away_and_back_...`、`older_request_never_confirmed_...` 等全部通过 |
| 真实 Tauri WebView 重复启动／退出接力／持续拒绝／只读预览回归 | macOS Apple Silicon 桌面会话，macOS 26.7.2，真实 Tauri WebView，`/tmp/desktodo-36-final` | **通过** | `duplicate_primary` exit 0（1098ms，frame `(3032,116,752,1240,@2)`）；`review27_duplicate_batch` 285/239/273ms 全 exit 0 且 frame 保持；`exit_restart` A/B 均 exit 0 可见、locks acquirable、runtime 仅解锁 lock、gap 1440ms；`continuous_failure` exit 1（3326ms，138 合法帧被拒）；只读预览树 6 项零写入、默认目录不存在、safe settings dark/1.25/frame 重启一致 |
| Windows 普通账户真实 WebView2／策略／UNC／ACL／路径别名／文件替换／跨 DPI／最小化／拔屏后重复启动／直接拖回；Linux 真实图形桌面；macOS Intel；macOS 真实鼠标最小化／物理拔屏／跨 DPI 拖动／直接拖回／托盘／物理快捷键 | Windows 10/11、Linux 图形会话（X11/Wayland，含无托盘）、macOS Intel 与 macOS 桌面会话 | **未执行** | 无对应真机或桌面会话／辅助功能授权；本轮只改 `desktop.rs`，P1-1 Windows FFI／UNC 由三平台 CI 编译执行但不等同实机验证；交付后停阶段 2.6 待独立复审 |

- **未解决问题/限制**：Windows 真实 WebView2／策略／真实 UNC／ACL、Linux 桌面、macOS Intel 及需辅助功能授权的交互仍未执行；本轮未修改 `paths.rs`，P1-1 保持代码复审通过；当前停在阶段 2.6 等待独立复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.12 阶段 2.6 第十轮收尾（P1-2 两项，本地 macOS Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `f9c2974ae0be21815f2654a43cc32013ae76ef7c` 为基线；P1-1 不改代码，Windows 实机待验。本轮修复合法 C 已入队未落盘时被晚到旧几何覆盖，以及真实手动直接返回历史单轴与旧重复读回的来源区分，保持 JSON v1、Swift 原实现、真实用户数据、阶段 3 与发布行为不变。
- **保存队列选择性淘汰与最新合法基线**：`GeometrySaver` 将 `pending` 改为有界有序帧列表；校验接受时生成带 `GEOMETRY_GRANT_MARKER` 的授权 token（当前全局事件 epoch＋单调序号），未授权测试／旧 epoch 帧保持原始数值。校验拒绝时不再调用全局 `invalidate_geometry_event_frames`，只发送 `DiscardUntrusted` 清除没有授权标记的排队样本，保留已接受 C 的授权帧；`save_pending` 从后向前选择最新仍有效帧保存，覆盖延迟到期、`Flush`、`Stop` 以及关闭／退出 `sync_persist_geometry_sample` 的强制刷新路径。`validated_event_geometry` 的当前基线优先取 `NativeGeometryRequestTracker.accepted_geometry`（C 通过事件接受并排队时即更新），其次才是已落盘 `settings`；可信队列路径同步记录最新接受几何。
- **生产事件用户来源证据**：移除第九轮基于 `manual_boundary_after_fence`／`direct_return_accepted`／首次命中的放宽逻辑。生产 `queue_window_frame` 改调 `validated_window_event_geometry`，仅当平台原生指针状态确认鼠标按键按下（macOS `CoreGraphics::CGEventSourceButtonState`、Windows `user32::GetAsyncKeyState`、Linux `Xlib::XQueryPointer`；测试通过同一入口注入标志）时，才将帧视为可验证用户操作：在无挂起请求和激活恢复时允许直接拖回历史位置保持当前尺寸、缩回历史尺寸保持当前位置以及相同矩形／DPI 的正向对照，保存后仍保留 `completed_fences` 供之后无来源旧事件拒绝。`validated_event_geometry`（原生读回、关闭／退出同步刷新）保持严格：重复旧读回、无来源相同帧和旧轴混合均不入队。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **205** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 140；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项保持。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| 合法 C 已排队未落盘、磁盘仍 B 时注入 C 位置＋A 旧尺寸；延迟保存 | 本地自动化（macOS Apple Silicon） | **通过** | `queued_legal_move_c_survives_late_mixed_geometry_and_old_dpi`：`sync_pending` 同步点确认磁盘／内存仍 B；旧混合经生产事件入口被拒，未授权排队旧帧被淘汰，延迟到期后（轮询等待后台落盘）内存、`settings.json` 与重新加载均为 C |
| 对称 A 旧位置＋C 尺寸、C 矩形＋旧 DPI；Flush、Stop 与关闭／退出同步刷新恰读旧混合帧 | 本地自动化（macOS Apple Silicon） | **通过** | 同上测试循环三类旧样本，分别验证延迟、`flush`、`shutdown`（Stop）与 `sync_persist_geometry_sample` 强制刷新后均保留 C |
| 从已确认保存的原生 B 与事件移动保存的 C 出发，真实用户操作一次拖回历史位置／缩回历史尺寸 | 本地自动化（macOS Apple Silicon） | **通过** | `verified_user_gesture_saves_direct_historical_axis_from_native_and_moved_baselines`：B、C 两种基线 × 位置／尺寸两轴共 4 组均经生产入口在来源证据下接受，延迟到期后（轮询等待后台落盘）内存、落盘与重新加载正确 |
| 旧请求首次读回完成确认后重复完全相同读回，无新用户操作；相同矩形／DPI 在验证来源下正向保存 | 本地自动化（macOS Apple Silicon） | **通过** | `duplicate_old_readback_never_enqueues_without_user_source_but_verified_source_saves`：重复生产事件、严格校验与关闭／退出刷新均不入队且设置保持原值；同一矩形／DPI 开启验证用户来源后落盘 |
| 保留 DPI 回归：同目标／容差重叠仅 DPI 2.0→1.5；有界失败与实际 DPI 成功 | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `dpi_only_updates_do_not_confirm_same_or_overlapping_older_requests`、`activation_fails_when_only_dpi_changes_after_shared_target_newer_confirmation`、`dpi_only_update_does_not_confirm_older_request_but_later_evidence_saves_actual_dpi` 全部通过 |
| 保留既有旧帧回归：C 已落盘后拒晚到旧帧、手动移开再返回、>300ms 生效、等待退出 | 本地自动化（macOS Apple Silicon） | **通过** | `partial_late_old_geometry_after_requests_completed_...`、`manual_move_away_and_back_...`、`activation_adoption_refuses_success_until_late_old_request_after_settle_cap_finishes` 等全部通过 |
| 真实 Tauri WebView 重复启动／退出接力／持续拒绝／只读预览回归 | macOS Apple Silicon 桌面会话，macOS 26.7.2，真实 Tauri WebView，`/tmp/desktodo-37-final` | **通过** | `duplicate_primary` exit 0（1147ms，恢复 2445ms，frame `(3032,116,752,1240,@2)`）；`review27_duplicate_batch` 305/344/450ms 全 exit 0 且 frame 保持；`exit_restart` A/B exit 0 可见、locks acquirable、runtime 仅解锁 lock、gap 1724ms；`continuous_failure` exit 1（3275ms，140 合法帧被拒）；只读预览树 6 项零写入、默认目录不存在、safe settings dark/1.25/frame 重启一致 |
| Windows P1-1 真实 WebView2／策略／UNC／ACL／路径别名／文件替换；Windows P1-2 真实鼠标最小化后重复启动／拔屏恢复／跨 DPI／直接历史单轴／退出重启；Linux 真实图形桌面；macOS Intel；macOS 真实鼠标最小化／物理拔屏／跨 DPI／直接拖回／托盘／物理快捷键 | Windows 10/11、Linux 图形会话（X11/Wayland，含无托盘）、macOS Intel 与 macOS 桌面会话 | **未执行** | 无对应真机或桌面会话／辅助功能授权；三平台 CI 仅自动化与构建证据；交付后停阶段 2.6 待独立复审 |

- **未解决问题/限制**：Windows 真实 WebView2／策略／真实 UNC／ACL、Linux 桌面、macOS Intel 及需辅助功能授权的交互仍未执行；本轮未修改 `paths.rs`，P1-1 保持代码复审通过；当前停在阶段 2.6 等待独立复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.13 阶段 2.6 第十一轮收尾（macOS 窗口几何原生手势来源，本地 Apple Silicon 已实际执行；CI 以推送后记录为准）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `13eab44738ba68a1174a4451441b834b95795ca8` 为基线，修复提交 `42e60d28741a44dfa2851d280fa553836e4b61c7`。本轮只收尾 macOS 窗口几何保存；Windows/Linux 暂不纳入本轮修复与验收，P1-1、Intel Mac 真机待验；保持 JSON v1、Swift 原实现、真实 Swift 用户数据、阶段 3、打包、发布与 `main` 不变。
- **主窗口原生手势来源**：新增 `macos_geometry_gesture.rs` 并在 `initialize` 主窗口创建后安装 AppKit 通知观察者：`NSWindowWillMoveNotification` 启动 Move、`NSWindowWillStartLiveResizeNotification` 启动 Resize；`NSWindowDidMoveNotification`／`NSWindowDidResizeNotification`／`NSWindowDidChangeBackingPropertiesNotification` 更新主窗口最新物理 frame 与 DPI（`NSWindow.frame`、contentView `NSView.frame`、`backingScaleFactor`、主屏高度，与 Tao `outer_position`／`inner_size`／`scale_factor` 对齐）；`NSWindowDidEndLiveResizeNotification`、本地 `LeftMouseUp`／`MouseCancelled` 监视器和 `complete_released_gesture_if_needed` 兜底（仅对已由 AppKit 启动且主窗口号匹配的 active 手势、在按键全松开时用同一窗口实际 frame 完成）负责结束。所有采样与完成均按 `windowNumber` 过滤，其他窗口/别处鼠标事件不会启动或授权。移除 macOS `CGEventSourceButtonState`，Windows/Linux 原有全局按键实现不改。
- **验证与一次性放行**：`UserWindowGestureTracker` 活动阶段仅接受与最新原生 frame `observations_equal` 的样本，存在 active 或已释放待投递 final 时非匹配样本直接判为冲突；冲突在生产与严格刷新入口都拒绝，不落入“novel strict event”接受分支。松键时若最终帧已在活动期接受过则不保留释放放行；否则只保留一个 completed final，成功校验并接受后才记录 `last_authorized` 或消费 completed（被 pending 请求匹配、被围栏拒绝或恢复中都不消费）。消费后重复相同矩形／DPI 仍由 `stale_samples`、`completed_fences` 与基线拒绝。第十轮 `GeometrySaver` 的授权 token、`DiscardUntrusted`、`accepted_geometry` 基线与 `sync_persist_geometry_sample` 强制刷新路径保持，活动拖动期间旧事件拒绝不会丢弃已入队 C。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **209** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 144；0 failed/ignored；Windows-only FFI 单测由 Windows CI 实跑）；前端 `tsc --noEmit`、Vitest **83** 项与正常非注入 Vite／Tauri debug 构建通过；Swift 原实现未改动，此前 `swift test` **49** 项、`.build/debug/DeskTodo --self-test` **351** 项保持。

| 验证项 | 平台与桌面环境 | 结果 | 证据 |
| --- | --- | --- | --- |
| C 已入队、磁盘仍 B（同步点确认），注入 C 位置＋A 旧尺寸／A 旧位置＋C 尺寸／C 矩形＋A 旧 DPI；活动主窗口 Move 与 Resize；延迟保存、Flush、Stop、关闭/退出同步刷新 | 本地自动化（macOS Apple Silicon） | **通过** | `queued_legal_move_c_survives_late_mixed_geometry_during_active_main_gesture`：Move/Resize × 三类旧样本 × 四类保存路径，拒绝后内存／`settings.json`／重新加载均保留 C；`queued_legal_move_c_survives_late_mixed_geometry_and_old_dpi` 继续通过 |
| 无关鼠标／其他窗口、主窗口真实拖动或缩放进行中晚到旧原生读回；旧帧不得保存；旧请求已确认后重复相同矩形和 DPI 不入队 | 本地自动化（macOS Apple Silicon） | **通过** | `native_main_window_gesture_rejects_unrelated_and_overlapping_old_readbacks`：其他窗口手势不启动主窗口；主窗口 Move/Resize 活动期旧完整/混合/旧 DPI/无关样本在生产及严格入口均拒绝，当前帧入队并在旧拒绝后保留；消费后重复 C 与 A 均拒绝 |
| 一次拖回历史位置或缩回历史尺寸，最终帧在松键后到达；B（原生恢复）与 C（手动移动）两基线共四组 | 本地自动化（macOS Apple Silicon） | **通过** | `released_native_gesture_final_frame_saves_historical_axis_from_native_and_moved_baselines`：中间帧后松键，生产入口接受一次最终帧；另一轴保持，内存／`settings.json`／重新加载一致，重复投递被拒；`released_native_final_saves_once_via_close_refresh_and_rejects_active_old_refresh` 覆盖严格同步刷新的一次性消费 |
| 保留仅 DPI 变化回归：同目标／容差重叠只改 DPI 不确认 A；A 未确认时激活有界失败；独立位置／尺寸证据后保存实际 DPI | 本地自动化（注入 IO，macOS Apple Silicon） | **通过** | `dpi_only_updates_do_not_confirm_same_or_overlapping_older_requests`、`activation_fails_when_only_dpi_changes_after_shared_target_newer_confirmation`、`dpi_only_update_does_not_confirm_older_request_but_later_evidence_saves_actual_dpi` 全部通过 |
| 既有回归：活动/非活动返回历史轴、手动移开返回、旧请求 >300ms 生效、重复 C 正向对照与旧重复读回 | 本地自动化（macOS Apple Silicon） | **通过** | `verified_user_gesture_saves_direct_historical_axis_from_native_and_moved_baselines`、`direct_manual_return_to_historical_axis_saves_with_completed_request_fences`、`manual_move_away_and_back_...`、`duplicate_old_readback_...` 等全部通过 |
| 正常非注入构建启动与重启读回 | macOS Apple Silicon（26.7.2 / 25G332，Apple M4 arm64），独立测试数据目录 `/tmp/desktodo-38-final/normal-commit/data` | **通过（补充记录）** | `pnpm --filter desktop-sticky-note tauri:build:debug`，二进制 SHA-256 `68b99e01ff12a7a21d72323ac565ff5c6530747bbf4f2cc35f9b63f2389d5ed1`；首次启动 CGWindow bounds `(X=1516,Y=58,W=376,H=620)`（点）对应 physical `(3032,116,752,1240,@2)`，`settings.json` 一致；重启一致；可见时重复启动次进程 exit 0（223ms）主进程存活 |
| Apple Silicon 真实鼠标一次拖回历史位置／缩回历史尺寸 | macOS 桌面会话（Mi Monitor 主屏 1920×1080@60 逻辑 / 2.0 backing；Color LCD Retina backing 2.0） | **待验** | 缺少真实鼠标操作及辅助功能／事件发布权限：`AXIsProcessTrusted=false`、`CGPreflightPostEventAccess=false`、System Events UI elements enabled=false；未执行真实标题栏拖动或边缘缩放 |
| Apple Silicon 真实鼠标最小化后重复启动 | 同上 | **待验** | 缺少真实鼠标最小化与辅助功能授权；仅完成可见状态重复启动补充记录，不能替代该行 |
| Apple Silicon 物理拔屏后恢复 | 同上（Mi Monitor 外接、Color LCD 内建） | **待验** | 需要人工物理拔掉外接屏后再启动；当前未执行物理拔屏 |
| Apple Silicon 跨物理 DPI 拖动 | 同上 | **待验** | 当前两块显示器 backing scale 均为 2.0，缺少不同缩放比例物理显示器，且缺少真实鼠标拖动能力 |
| Apple Silicon 托盘与物理快捷键 | 同上 | **待验** | 缺少真实鼠标／物理键盘及辅助功能、事件发布权限；未执行真实托盘点击与物理按键测试 |
| Windows / Linux 本轮验收、macOS Intel 真机 | 对应平台 | **未执行** | Windows/Linux 本轮明确不纳入；Intel Mac CI 已通过、真机待验 |

- **未解决问题/限制**：五项 Apple Silicon 实机交互因缺少真实输入/辅助功能权限、物理拔屏操作或不同 DPI 显示器均标待验，辅助性正常构建启动/重启记录不等同于真实鼠标验收；Windows/Linux 不改不验收，P1-1 保持代码复审状态；当前停在阶段 2.6 等待独立复审，阶段 3、打包、发布与合并 `main` 待用户另行批准。

### 6.2.14 阶段 2.6 第十二轮收尾（macOS 两项 P1，自动化已执行；实机验收待独立复审后安排）

- **范围与基线**：以 `codex/cross-platform-ui` 的 `ce7e1032e777126fa330f23c0ebacd790b41d71f` 为基线，修复提交 `3df4a04af9d0138af417b7a9006e53a0ab8a1e42`。只修复 macOS P1-1／P1-2，Windows/Linux 不改不验收；保持 JSON v1、Swift 原实现、真实 Swift 用户数据、阶段 3、打包、发布与 `main` 不变；自动化与隔离启动仅用 `fixtures/`／独立临时目录。
- **P1-1 来源绑定**：`macos_geometry_gesture.rs` 使用 `MainThreadMarker` 与 `NSApplication::sharedApplication(mtm).currentEvent()`，仅在当前事件为 `NSEventType::LeftMouseDragged` 且 `windowNumber` 等于主窗口号时，把本主窗口的 `DidMove`／`DidResize`／`DidChangeBackingProperties` 采样归为 `UserDragInput`；nil 或 AppKitDefined 等程序更新通知归为 `ProgrammaticWindowUpdate`。`UserWindowGestureTracker::note_frame` 只用 `UserDragInput` 更新 active 的 `latest_verified_frame`；程序更新在手势 active/completed 期间不会改最新帧，并将不匹配样本记入 `denied_frames`（上限 32）令其读回判 `Conflict`。Cargo 仅增加 `objc2-app-kit` feature `NSApplication`、`NSResponder`，未新增 crate；`Cargo.lock` 无变化。
- **P1-2 结束证据与残留清理**：`UserWindowGestureEndSource::{MouseRelease, LiveResizeEnd, ReleaseFallback}` 只结束当前手势，`LiveResizeEnd` 不结束 Move；最终候选仅取本次手势的 `latest_verified_frame`，释放快照仅用于拒绝（若与已验证帧不同则加入 `denied_frames`），不得创建或替代最终帧。最终帧已在 active 被接受则无 completed 授权，否则保留一次性 completed；`mark_authorized` 成功后才消费。`cancel_user_window_gesture`、同类型 `begin` 替代、`register_native_geometry_request` 新原生请求，以及激活协调/恢复各入口（`try_adopt_geometry_for_activation` 的 WouldBlock 与 pending/task 分支、`spawn_activation_geometry_coordination`、`run_activation_geometry_coordination`、`confirm_activation_recovery`、`Recover` worker 启动）均调用清理逻辑，把 active 的 latest/last_authorized 与 completed final 记入有界拒绝表并清空；被拒旧帧无法经生产入口、严格刷新或 novel strict 分支重新入队，新真实手势命中 active 时可重新授权。本地 `LeftMouseUp`／`MouseCancelled` 监视器与 `pressedMouseButtons()==0` 兜底均按上述语义处理。
- **自动化结果**：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --all-targets` 通过，本地 Rust **211** 项（`desktodo-contracts` 9、`desktodo-core` 17、`desktodo-storage-json` 39、`desktodo-desktop` 146，0 failed/ignored；Windows-only FFI 单测由 Windows CI 执行）；desktop 146 项连续 3 轮通过；`tsc --noEmit`、Vitest **83** 项、Vite 生产构建与 `pnpm --filter desktop-sticky-note tauri:build:debug` 通过（`target/debug/desktodo-desktop` arm64，SHA-256 `9e2262e88fab6315c7989998a36cfe9c2726fb5c22d103d7169ae341618fd640`）。Swift 原实现未改动，此前 `swift test` 49／`--self-test` 351 记录保持。
- **回归覆盖**：
  - P1-1：`queued_legal_move_c_survives_programmatic_main_notifications_during_active_gesture` — B 落盘后接受并排队 C、`sync_pending` 确认磁盘仍 B；Move/Resize × 三类旧混合样本（C 位置＋旧尺寸、旧位置＋C 尺寸、C 矩形＋旧 DPI）均先以 `ProgrammaticWindowUpdate` 走主窗口通知路径再读回，断言旧读回不入队、C 不丢失，延迟保存／`Flush`／`Stop`／关闭退出同步刷新后内存、`settings.json`、重新加载均为 C；另验证后续真实 `UserDragInput` 帧可保存。
  - P1-2-1：`release_hooks_never_promote_old_mixed_snapshot_and_queued_c_survives_close` — C 已入队，鼠标释放／缩放结束／松键兜底分别读到三类旧混合快照，不授予最终帧，关闭退出同步刷新仍保存 C。
  - P1-2-2：`cancel_replacement_request_and_recovery_clear_residual_gesture_authorization` — 未消费最终帧在活动取消、已完成后取消、同类型替代、新原生请求 D 确认并保存后投递旧 A、恢复协调开始时被清理并拒绝；新请求设置保持 D；真实后续手势仍可保存。
  - P1-2-3：`released_native_gesture_final_frame_saves_historical_axis_from_native_and_moved_baselines` 与 `released_native_final_saves_once_via_close_refresh_and_rejects_active_old_refresh` — B（原生恢复）与 C（用户手动）基线上各做位置／尺寸回历史共 4 组，最终帧由本次拖动通知记录、松手后读回保存一次，另一组几何不变，内存／文件／重载一致，重复投递不再入队。
  - P1-2-4：保留并全部通过 `dpi_only_updates_do_not_confirm_same_or_overlapping_older_requests`、`activation_fails_when_only_dpi_changes_after_shared_target_newer_confirmation`、`dpi_only_update_does_not_confirm_older_request_but_later_evidence_saves_actual_dpi`。
- **实机与隔离启动**：本轮未执行 Apple Silicon 实机交互（按要求等独立复审通过后由用户配合）；五项验收保持待验：真实鼠标一次拖回历史位置、一次缩回历史尺寸；最小化后重复启动；物理拔屏后恢复；不同 backing scale 显示器间跨 DPI 拖动；托盘点击与现有快捷键。隔离启动：`pnpm --filter desktop-sticky-note tauri:build:debug` 后以 `HOME=/tmp/desktodo-r12-isolated/home TMPDIR=/tmp/desktodo-r12-isolated/tmp DESKTODO_TAURI_MODE=test DESKTODO_TAURI_DATA_DIR=/tmp/desktodo-r12-isolated/data ./target/debug/desktodo-desktop`（数据目录仅放 `fixtures/` 副本），不读写真实 Swift 数据。macOS Intel 保持 CI 已通过、真机待验；Windows/Linux 未改不验收；停在阶段 2.6 等独立复审，阶段 3、打包、发布与合并 `main` 待另行批准。

### 6.2.15 阶段 2.6 macOS 实机收尾

本次在 Apple M4 arm64、macOS 26.7.2（25G332）上使用本地 Tauri debug 构建、独立 `HOME`／`TMPDIR` 和 fixture 日记数据测试。屏幕为 Mi Monitor（1920 × 1080 点）和内建 Retina（1470 × 956 点），backing scale 均为 `2.0`。下表窗口位置和尺寸使用屏幕点，`settings.json` 帧使用物理像素。

Mac 修复与回归测试提交为 `f6890429e2bbba7c0794b0187d5b93bdd3df2221`。远程构建结果见该提交的 [GitHub Checks](https://github.com/Edgar1115/my_notebook/commit/f6890429e2bbba7c0794b0187d5b93bdd3df2221/checks)。

macOS 主窗口移动从本次标题栏按下或 AppKit 的移动开始通知建立跟踪，再用同一次 Quartz 按下、拖动与释放序列，以及跟随指针的窗口帧验证移动。松手后的 Tauri 读回若早于对应的原生几何通知，会等待可验证的最终帧，旧快照保持拒绝。新的手势、几何请求和快速激活会清理上一轮授权。实时缩放继续用 AppKit 的拖动事件和抓取边缘校验。

本地验证包括格式检查、Rust workspace **217 项通过**（desktop **152 项**）、Clippy、前端 TypeScript/Vite 构建和 Apple Silicon Tauri debug 构建。回归覆盖松手后原生移动、提前读回、旧快照、快速激活后的旧授权、历史尺寸和仅 DPI 变化。

| Apple Silicon 实机项 | 结果 | 记录 |
| --- | --- | --- |
| 一次拖回历史位置 | **通过** | 修复前实际拖回 `(1516, 58)`，设置与重启仍为移开后的 `(489, 78)`。修复版从 `(780, 246)` 拖回 `(1515, 59)`，距历史位置每轴 1 点（2 物理像素，在容差内）。尺寸保持 376 × 504，保存帧为 `(3030, 118, 752, 1008, @2)`。正常退出与重启均读回该帧，实际窗口一致。原始记录 `position-restart.json`。 |
| 一次缩回历史尺寸 | **通过（上一版真机，本次回归通过）** | 高度从 833 缩回 619，历史高度为 620，相差 1 点。位置 `(489, 78)`、宽度 376 保持不变，保存帧为 `(978, 156, 752, 1238, @2)`，正常重启一致。原始记录 `size-restart.json`。 |
| 鼠标最小化后重复启动 | **通过** | 实际点击黄色按钮后，在同一隔离目录启动次进程，316 ms 后退出码为 0。同一主窗口恢复可见，位置 `(1515, 59)` 和尺寸 376 × 504 保持一致。原始记录 `minimize-relaunch.json`。 |
| 物理拔屏后恢复 | **通过** | 隔离版正常退出后物理拔掉 Mi Monitor，系统仅剩内屏。原窗口位置已离屏。启动后窗口完整落在内屏 `(1066, 61)`，尺寸 376 × 620，保存帧为 `(2132, 122, 752, 1240, @2)`。再次正常重启后实际窗口与保存帧一致。原始记录 `unplug-recovery.json`。 |
| 托盘隐藏与显示 | **通过** | 内屏菜单栏空间不足，接回外屏后鼠标点击「隐藏窗口」和「显示窗口」。同一进程持续运行，窗口恢复到隐藏前的 `(532, 164)`、978 × 779，设置文件中的帧保持一致。原始记录 `tray-roundtrip.json`。 |
| 物理键盘 `⌘W` | **通过** | 按键后窗口隐藏，进程继续运行。再次启动次进程返回 0，原窗口恢复到 `(532, 164)`、978 × 779，设置文件中的帧保持一致。原始记录 `shortcut-command-w.json`。 |
| 跨物理 DPI 拖动 | **待验** | 两块屏幕的 backing scale 都是 `2.0`。使用不同 backing scale 的屏幕时，验证松手后实际位置、尺寸、DPI、落盘与重启读回。 |

窗口可见性和屏幕点坐标取自系统窗口列表，持久化帧取自隔离目录的 `settings.json`。以上关键读数保存在本节，原始 JSON 文件来自临时测试目录。Intel Mac 真机仍待验。Windows 和 Linux 的实机状态沿用此前记录，阶段 3 等待单独批准。

### 6.3 界面验收清单

- 保留日记、月日志、未来日志、合集、索引；页面内标签切换不弹多余窗口。
- 快速记录 `•`/`○`/`–` 解析、类型说明、日期选择和可选合集选择。
- 任务归属事件、按事件分组显示、完成/取消/重开/迁移及双向关联。
- 点击标题行内编辑与 ✓/×，点击外部提交；输入文字垂直居中；高度/字号不跳变。
- 所有行内操作面板在条目下方展开，再次点击关闭；悬停离开按钮不残留高亮；合集批量编辑以完成或外部点击提交、取消丢弃。
- 反思草稿/保存失败重试；日/月/反思滚动位置保存恢复；滚轮透传可用。
- 窗口自由缩放、多显示器、75%–200% 字体缩放无裁切/重叠/溢出（阶段 2.5 审计四档字体×四种尺寸；阶段 2.6 扩展为 4 尺寸 × 6 档字体 × 13 状态 = 312 次真实窗口审计，设置错误横幅/对话框在全部 6 档字体均审计并包含纵向滚动检查，0 项问题；Windows/Linux 待真实验收）。
- 始终置顶、托盘菜单、全局快捷键、单实例与后台常驻在 macOS/Windows/Linux 分别手工验收（阶段 2.5 已在本机 macOS 验证窗口/快捷键命令/重复启动/设置重启恢复；托盘真实鼠标点击与 Windows/Linux 真实桌面交互待人工验收）。
- 移动端阶段另行定义触屏手势与布局验收，不把桌面 hover/右键测试当移动验收。

### 6.4 三平台构建与测试流程

**macOS（当前本地已执行）**

```bash
swift build
swift test
.build/debug/DeskTodo --self-test
cargo test --workspace --all-targets
pnpm install --frozen-lockfile
pnpm --filter desktop-sticky-note test
pnpm --filter desktop-sticky-note build
pnpm --filter desktop-sticky-note tauri:build:debug
```

**Windows（流程已写入 CI，结果以远程运行记录为准）**

- 前置：Rust MSVC toolchain、Visual Studio Build Tools、WebView2 Runtime、Node.js 24/pnpm 11。
- PowerShell / CI 流程：
  - `cargo test --workspace --all-targets`
  - `pnpm install --frozen-lockfile`
  - `pnpm --filter desktop-sticky-note test`
  - `pnpm --filter desktop-sticky-note build`
  - `pnpm --filter desktop-sticky-note tauri:build:debug`
  - 运行生成的 `.exe` 做文件锁、原子替换、路径、托盘、快捷键、窗口、缩放/字体手工验收。

**Linux（流程已写入 CI，结果以远程运行记录为准）**

- 前置：Rust、Node/pnpm、WebKitGTK 4.1、GTK、librsvg、patchelf、appindicator/ayatana 等 Tauri 2 依赖。
- 流程：
  - `cargo test --workspace --all-targets`
  - `pnpm install --frozen-lockfile`
  - `pnpm --filter desktop-sticky-note test`
  - `pnpm --filter desktop-sticky-note build`
  - `pnpm --filter desktop-sticky-note tauri:build:debug`
  - 无显示环境 E2E 使用 `xvfb-run` 运行；托盘/快捷键在真实桌面会话手工验收。

**CI 工作流（`.github/workflows/ci.yml` 已建立，运行结果以 GitHub Actions 记录为准）**

- `macos-15-intel`（Intel 运行器；Apple Silicon 运行器暂不可用，相关结果待验收、不标记通过）：Swift build/test/self-test + Rust workspace 测试 + React 测试/构建 + Tauri debug 构建。
- `windows-latest`：Rust workspace 测试 + React 测试/构建 + Tauri debug 构建（真实桌面托盘/快捷键/多显示器/DPI 交互待人工验收）。
- `ubuntu-latest`：安装 WebKitGTK 4.1 等依赖后运行 Rust workspace 测试 + React 测试/构建 + Tauri debug 构建（真实桌面托盘/快捷键/多显示器/DPI 交互与无托盘降级待人工验收）。
- 本地开发会话仅能直接运行 macOS 命令；远程运行器结果以 GitHub Actions 实际记录为准，本地不将未执行的平台标记为通过。阶段 2.5/2.6 的真实窗口冒烟仅在本地 macOS 执行，未作为三平台桌面交互验收；平台专属 UI 冒烟、托盘/快捷键/多显示器/DPI 自动交互保留后续真实桌面人工验收（步骤见 README 与 6.2.3）。阶段 2.6 第十轮收尾后的本地自动化结果：Rust 205 项（desktop 140，另有 Windows-only FFI 单测由 Windows CI 执行）、Vitest 83 项、Swift 49/self-test 351；三平台 CI 以推送后 GitHub Actions 记录为准。

## 7. 潜在风险

1. **双实现漂移**：Swift 与 Rust 在过渡期并存，规则容易分叉。缓解：`desktodo-core` 唯一权威、共享 fixtures、Swift 冻结业务变更、切换前做差分测试。
2. **未知字段策略不一致**：Rust 若采用“读写保留未知字段”而 Swift 采用“拒绝写入”，旧版本会保护文件但无法编辑新文件。缓解：版本升级必须 bump `version`，或让保留策略在 v1 约定中统一并加契约测试。
3. **旧版原始 JSON 细节**：旧数据含计时器、执行记录、手动/实际时长、例外与旧周期模板。已改为保留原始对象 JSON（含未识别字段），但未来 Rust 解析不能在序列化时丢掉这些字段或改变数值语义。
4. **Windows 文件系统语义**：原子替换、只读文件、杀毒软件占用、路径长度/权限与 macOS 不同；需要专门测试备份失败、写入失败回滚和唯一命名。
5. **Linux WebView 差异**：WebKitGTK 版本、输入法、字体渲染、透明窗口/托盘支持可能影响行内编辑、字体缩放和置顶/托盘行为；需要锁定依赖版本并做真实桌面验收。
6. **交互细节回归**：hover 指针残留、点击外部提交、面板再点收起、滚轮透传、草稿和滚动恢复在 Web 技术栈中事件模型不同；需要 E2E + 手工对照 Swift 应用。
7. **字体缩放与响应式**：75%–200% 字体加窗口缩放可能导致溢出或重叠；必须保留最小窗口/换行/滚动策略测试，移动端再单独设计触屏布局。
8. **迁移切换风险**：新应用首次打开旧数据目录可能触发备份/导入。缓解：切换前演练、失败不覆盖、默认保留 Swift 原文件与备份、禁止并行两个应用同时写同一数据目录（沿用单实例锁思路）。
9. **`settings.json` 加固边界**：阶段 2.5 已把设置与 `journal.json` 分离，损坏/非法字段回退默认值、原子写入、写失败保留内存值并重试；设置文件仍不写入业务日志，也不记录历史版本备份，后续若扩展设置字段应继续遵守容错读取与未知字段安全忽略策略。
10. **范围控制**：不在方案确认前启动大重写；不引入云同步/SQLite；不恢复番茄钟/周期调度/分类统计业务。移动端交互后续单独设计与验收。
