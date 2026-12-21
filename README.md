# Desk Todo

常驻 macOS 桌面的原生待办清单。第一版从终端启动，用 Swift + AppKit 直接绘制，不依赖 Electron、WebView 或常驻后台服务。

![Desk Todo 界面](docs/screenshot.png)

## 快速开始

在项目目录运行：

```bash
./todo
```

首次运行会自动编译 release 版本（约十几秒），之后启动很快。终端会立刻回到提示符，应用在后台继续常驻，关闭终端窗口也不会退出。

卡片默认贴在**桌面层**：位于壁纸和桌面图标之上、所有普通窗口之下，不置顶也不抢键盘焦点。显示桌面（F11）或把窗口移开就能看到。桌面露出时直接点一下卡片，它会像便签一样浮到其他窗口前面（其他窗口不会被最小化），切到其他应用或窗口后再自动回到桌面层。

**如果被窗口挡住或找不到卡片**：再运行一次 `./todo`（即使它已经在后台运行），或者左键点菜单栏的清单图标，卡片会临时浮到前台方便操作；切到其他应用后会自动回到桌面层。

查看状态、退出以及需要占用终端时前台运行：

```bash
./todo                 # 已在运行时再次执行：临时把卡片带到前台
./todo --status        # 查看当前是否在后台运行
./todo --stop          # 退出后台实例（也可右键菜单栏图标 →「退出 Desk Todo」）
./todo --foreground    # 前台运行，占用终端，按 Ctrl+C 退出
```

想先看带示例任务的演示（使用独立数据目录，不影响正式待办）：

```bash
./todo --demo          # 演示实例同样在后台运行
./todo --demo --stop   # 只退出演示实例，不影响正式待办
```

也可以用 `make run`、`make demo`、`make stop`、`make status`、`make test`、`make self-test`。

要求：macOS 13 及以上，已安装 Xcode 或 Swift 工具链。本机在 macOS 26.7 + Swift 6.4（Apple Silicon）上构建并验证。

## 怎么用

| 操作 | 效果 |
| --- | --- |
| 在顶部输入条输入后按 `Return` | 添加任务到待办最上方，输入框清空并保持焦点；纯空白不会创建 |
| 点击任务前的方框 | 标记完成并移入「已完成」；再点一次取消完成，回到待办中的原位置 |
| 双击任务文字 | 行内编辑；`Return` 或点击别处保存，`Esc` 取消，改成空白会恢复原文 |
| 鼠标悬停在任务上 | 右侧出现垃圾桶按钮，点击删除 |
| 右键点击任务 | 菜单：编辑 / 标记已完成或未完成 / 删除 |
| 点击「清除已完成」 | 删除全部已完成任务 |
| 在卡片顶部空白处按住拖动 | 移动卡片位置 |
| 拖动右下角的斜线标记 | 调整卡片大小（最小 320×380，最大 560×900，默认 376×620） |
| 点击卡片（桌面层模式下） | 像点便签一样立即浮到普通窗口之上，不最小化其他窗口；切到其他应用或窗口后回到桌面层 |
| 点击右上角图钉 | 切换「桌面层（默认，不置顶）」与「始终置顶」（见下） |
| 点击右上角 `×` | 隐藏到菜单栏；再点菜单栏图标可重新显示 |
| 左键点击菜单栏图标 | 显示 / 隐藏卡片；桌面层模式下会先把卡片临时带到前台，切到其他应用后回到桌面 |
| 再次运行 `./todo`（应用已在运行时） | 临时把卡片带到前台；点击其他应用后回到桌面层 |
| 右键点击菜单栏图标 | 菜单：显示/隐藏、始终置顶、回到屏幕右上角、退出 |
| `⌘N`（应用在前台时） | 新建待办：显示卡片并把光标放到输入框 |
| `⌘W` | 隐藏到菜单栏 |
| `⌘Q` / 菜单栏「退出」/ `./todo --stop` | 退出应用（所有改动已即时保存）；`Ctrl+C` 只在前台模式（`--foreground`）下生效 |

### 桌面层与始终置顶

- **桌面层（默认，不置顶）**：卡片贴在桌面壁纸和桌面图标之上、所有普通窗口之下，存在每个桌面（Space）；不遮挡其他应用，启动时也不会抢键盘焦点。被窗口挡住时，显示桌面（F11）或点菜单栏图标即可看到。点一下桌面上的卡片，它会像便签一样来到其他窗口前面——其他窗口保持原样、不会被最小化；切到其他应用或窗口后，卡片自动回到桌面层。
- **始终置顶（可选）**：点右上角图钉后，卡片浮在所有普通窗口之上，切换到其他应用、其他桌面（Space）或全屏应用时仍然可见。再点一次图钉会放回桌面层并释放焦点；如果桌面正被窗口挡住，显示桌面即可看到。
- **临时唤出**：在桌面层模式下点击卡片本身、再次运行 `./todo`、左键点菜单栏图标或右键菜单「显示待办」，卡片都会临时浮到前台方便操作；切换到其他应用后自动回到桌面层（除非右键菜单里勾选了「始终置顶」）。应用已经在前台时，`⌘N` 也可以新建待办。

卡片位置、大小和始终置顶偏好会写入 `settings.json`，下次启动还原。保存的位置如果因为拔掉外接显示器而离屏，会自动回到当前屏幕并保持默认尺寸；也可以用右键菜单的「回到屏幕右上角」复位。

## 数据与隐私

全部数据只保存在本机，不联网：

- 正式数据：`~/Library/Application Support/DeskTodo/todos.json`
- 窗口与置顶设置：`~/Library/Application Support/DeskTodo/settings.json`
- 后台运行日志：`~/Library/Application Support/DeskTodo/app.log`（启动信息与错误）
- 演示数据：`~/Library/Application Support/DeskTodo-Demo/`（`--demo`，不会混入正式待办）
- 环境变量 `DESKTODO_DATA_DIR` 可覆盖数据目录，便于测试和隔离运行

每次添加、勾选、编辑、删除都会立刻以原子写入方式保存到 `todos.json`（目录权限 `0700`，文件 `0600`）。如果数据文件损坏无法解析，会被重命名为 `todos.corrupt-<时间戳>.json` 备份，再从空列表开始，不会静默覆盖原文件。同一数据目录有文件锁保证只运行一个实例。

## 低内存是怎么做到的

- **原生 AppKit**：没有 Chromium / Node / WebView，没有随应用打包的运行时。
- **事件驱动**：没有轮询定时器、常驻后台服务或动画循环；不操作时完全休眠，悬停、输入和窗口变化才触发重绘。
- **轻量视图**：卡片背景、日期报头、页脚、复选框、任务文字都是 CoreGraphics / `NSAttributedString` 直接绘制；任务行只有复选框和删除按钮两个子视图，行内编辑框仅在编辑时创建。滚动列表由 `NSScrollView` 复用系统能力。

本机实测（release 构建，`--demo` 的 4 条待办 + 2 条已完成，空闲 16 秒后）：

| 指标 | 数值 |
| --- | --- |
| 物理内存 `phys_footprint` | **25 MB**（峰值 28 MB） |
| 常驻集 RSS | 约 95 MB（含大量共享系统框架映射，不等于独占物理内存） |
| 线程数 | 5 |
| 空闲 CPU | 0.0% |

测量命令：`footprint -p <pid>` 与 `ps -o pid,rss,%cpu,etime,comm -p <pid>`。不同系统版本、屏幕缩放和任务数量下数值会有差异。

## 开发与验证

```
Package.swift
todo                                  # 终端启动脚本：必要时自动编译 release，再启动应用
Makefile
Sources/
  DeskTodoCore/                       # 纯 Foundation 数据层：模型、JSON 持久化
    TodoItem.swift
    TodoStore.swift
  DeskTodo/
    main.swift
    App/                              # 命令行参数、后台启动器、单实例锁、窗口位置、菜单、自检
      AppDelegate.swift
      AppPaths.swift
      AppSettings.swift
      BackgroundLauncher.swift
      LaunchOptions.swift
      SelfTest.swift
      WindowGeometry.swift
    UI/                               # 自绘界面
      Palette.swift
      Typography.swift
      Draw.swift
      Controls.swift
      TodoRowView.swift
      ListView.swift
      RootView.swift
      TodoPanel.swift
Tests/
  DeskTodoCoreTests/TodoStoreTests.swift
docs/screenshot.png
```

常用命令：

```bash
./todo                          # 后台启动；已在运行时再次执行会临时唤出卡片
./todo --status                 # 查看后台实例（未运行时退出码为 1）
./todo --stop                   # 优雅退出后台实例
./todo --foreground             # 前台运行，占用终端（Ctrl+C 退出）
swift test                       # 10 个数据层单元测试
./todo --self-test               # 63 项内置交互冒烟测试（真实视图与控件，临时数据目录）
swift build -c release           # 只编译
./todo --help                    # 查看全部参数
```

后台启动器会等待子进程拿到单实例锁后再返回，并确认它的 PID；子进程脱离终端运行（父进程退出后由系统接管），忽略 `SIGHUP` 并关闭标准输入，输出写入 `app.log`。因此 `./todo` 通常不到 0.2 秒就返回提示符，关闭终端不会结束应用；`--stop` 通过锁文件里的 PID 发送 `SIGTERM`，等待应用保存并退出。若实例已在运行，再次执行 `./todo` 会发送 `SIGUSR1`，应用收到后把卡片临时浮到前台。

`--self-test` 会走真实的输入框、复选框、行内编辑、删除按钮、清除已完成按钮和图钉，并模拟鼠标点击卡片，验证视图刷新、窗口层级切换、切走后的回落与落盘结果，结束后自动清理临时目录并返回退出码。

界面快照由应用自己渲染 PNG，不需要系统截屏权限。例如：

```bash
DESKTODO_DATA_DIR=/tmp/desktodo-snapshot ./todo --demo --snapshot docs/screenshot.png --snapshot-only
```

其他调试参数：`--snapshot-hover`（悬停第一条待办，显示删除按钮）、`--snapshot-edit`（进入第一条待办的行内编辑状态）。

## 第一版边界

- 以终端命令启动，默认后台常驻（`./todo`），也保留前台模式（`./todo --foreground`）；尚未打包成可双击的 `.app`，也还没有开机自启动。
- 单一清单；暂不支持拖拽排序、提醒通知、重复任务、云同步或多设备同步。
- 数据会即时保存到本地；后台模式关闭终端不会退出，用 `./todo --stop` 或菜单栏「退出」停止；前台模式按 `Ctrl+C` 退出。

这些都可以在不改变现有数据层的前提下迭代。
