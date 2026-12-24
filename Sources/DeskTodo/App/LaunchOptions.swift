import Foundation

enum AppInfo {
    static let name = "Desk Todo"
    static let version = "0.2.0"
}

enum LaunchError: Error, CustomStringConvertible {
    case unknownArgument(String)
    case missingValue(String)

    var description: String {
        switch self {
        case .unknownArgument(let argument):
            return "未知参数：\(argument)"
        case .missingValue(let option):
            return "参数 \(option) 缺少取值"
        }
    }
}

struct LaunchOptions: Equatable {
    var demo = false
    var foreground = false
    var stop = false
    var status = false

    /// Internal flag set on the detached child process.
    var daemonChild = false

    var snapshotPath: String?
    var snapshotOnly = false
    var snapshotTab: String?
    var selfTest = false

    static let helpText = """
    Desk Todo \(AppInfo.version) — 原生 macOS 子弹日记应用（Bullet Journal）

    用法:
      ./todo                 后台启动应用，终端立即返回提示符
      ./todo                 已在运行时再次执行：把应用窗口带到前台
      ./todo --demo          用独立演示数据后台启动
      ./todo --foreground    在当前终端前台运行（按 Ctrl+C 退出）
      ./todo --stop          退出当前数据目录的后台实例
      ./todo --status        查看当前数据目录是否在后台运行

    选项:
      --demo                使用独立的演示数据（不影响正式日志）
      --foreground          前台运行，占用当前终端
      --stop                请求后台实例退出（可与 --demo 连用）
      --status              查看后台实例状态（可与 --demo 连用）
      -h, --help            显示此帮助
      -v, --version         显示版本号

    使用:
      · 窗口顶部空白处按住拖动可移动位置，右下角拖动可自由调整宽高（水平/垂直独立，最大跟随当前屏幕）
      · 顶部标签切换「日志」「合集」「索引」：⌘1 日志、⌘2 合集、⌘3 索引
      · 日志内切换「日记」「月日志」「未来日志」：快速记录任务 •、事件 ○、笔记 –；
        任务可完成 ×、取消 ~、迁移 > 或计划到未来日志 <
      · 日记选择任务/事件时可改「记录日期」（默认当前日期）；笔记不显示记录日期；
        新增任务、事件、笔记时都可选择合集（可选，默认不加入合集）；
        合集下拉菜单末尾可「＋ 新建合集」，在内联表单中创建并自动选中
      · 选择任务时可选择「归属事件」（可选，默认不归属事件），把任务归到某个事件下；
        任务行「归属事件」按钮可改归属或取消；今日记录按事件分组，归属任务作为
        缩进的二级条目排列在事件下方，未归属任务与笔记仍在顶层
      · 点击条目名称可直接行内编辑，右侧叉/勾用于取消或确认，编辑时框高度不变
      · 合集可新建/重命名/归档/删除，并从日记把条目引用加入合集
      · 索引自动汇总日志、合集与反思，支持搜索和点击跳转
      · 字体大小可即时调节 75%–200%：⌘+ 放大、⌘- 缩小、⌘0 恢复默认；
        主菜单/右键菜单栏图标「外观设置…」可拖动滑块、恢复默认字体与窗口大小
      · 旧版 todos.json 与 weekly-plans.json 首次启动会自动无损迁移到 journal.json，
        原文件保留并另做备份
      · 作为普通 macOS 应用窗口运行：显示在 Dock 与 ⌘Tab，正常叠放并参与窗口循环；
        点右上角图钉可切换「始终置顶」；关闭窗口后应用仍驻留 Dock 与菜单栏
      · 点击 Dock 图标、左键点菜单栏图标、按 ⌘N 或再次运行 ./todo 可重新显示窗口
      · 右键菜单栏图标含外观设置、恢复默认窗口大小与退出
      · 默认后台运行，关闭终端不会退出

    调试:
      --snapshot <路径>     启动后把卡片渲染为 PNG（应用内快照，不需截屏权限）
      --snapshot-only       渲染快照后退出（需配合 --snapshot）
      --snapshot-tab <名称> 快照前切换页面：journal、daily、monthly、future、collections 或 index
      --self-test           运行内置交互冒烟测试后退出
    """

    static func parse(_ arguments: [String]) throws -> LaunchOptions {
        var options = LaunchOptions()
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--demo":
                options.demo = true
            case "--foreground", "--fg":
                options.foreground = true
            case "--stop":
                options.stop = true
            case "--status":
                options.status = true
            case "--daemon-child":
                options.daemonChild = true
            case "--snapshot":
                guard index + 1 < arguments.count else {
                    throw LaunchError.missingValue("--snapshot")
                }
                index += 1
                options.snapshotPath = arguments[index]
            case "--snapshot-only":
                options.snapshotOnly = true
            case "--snapshot-tab":
                guard index + 1 < arguments.count else {
                    throw LaunchError.missingValue("--snapshot-tab")
                }
                index += 1
                options.snapshotTab = arguments[index]
            case "--self-test":
                options.selfTest = true
            case "--help", "-h":
                print(helpText)
                exit(0)
            case "--version", "-v":
                print("\(AppInfo.name) \(AppInfo.version)")
                exit(0)
            default:
                throw LaunchError.unknownArgument(argument)
            }
            index += 1
        }
        if options.snapshotOnly && options.snapshotPath == nil {
            throw LaunchError.missingValue("--snapshot")
        }
        return options
    }
}
