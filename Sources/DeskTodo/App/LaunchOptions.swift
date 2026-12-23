import Foundation

enum AppInfo {
    static let name = "Desk Todo"
    static let version = "0.1.0"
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
    var snapshotHover = false
    var snapshotEdit = false
    var snapshotTab: String?
    var snapshotWeekView = false
    var importWeeklyPath: String?
    var selfTest = false

    static let helpText = """
    Desk Todo \(AppInfo.version) — 常驻 macOS 桌面的原生待办清单

    用法:
      ./todo                 后台启动，终端立即返回提示符
      ./todo                 已在运行时再次执行：临时把卡片带到前台
      ./todo --demo          用独立演示数据后台启动
      ./todo --foreground    在当前终端前台运行（按 Ctrl+C 退出）
      ./todo --stop          退出当前数据目录的后台实例
      ./todo --status        查看当前数据目录是否在后台运行
      ./todo --import-weekly <文件>
                             导入本地周计划模板（应用需先停止；可与 --demo 连用）

    选项:
      --demo           使用独立的演示数据（不影响正式待办）
      --foreground     前台运行，占用当前终端
      --stop           请求后台实例退出（可与 --demo 连用）
      --status         查看后台实例状态（可与 --demo 连用）
      --import-weekly <文件>
                       导入周计划分类与周期任务模板到 weekly-plans.json
      -h, --help       显示此帮助
      -v, --version    显示版本号

    使用:
      · 卡片顶部空白处按住拖动可移动位置，右下角拖动可自由调整宽高（水平/垂直独立，最大跟随当前屏幕）
      · 顶部标签切换「待办」「周计划」「统计」：⌘1 待办、⌘2 周计划、⌘3 时间统计
      · 字体大小可即时调节 75%–200%：⌘+ 放大、⌘- 缩小、⌘0 恢复默认；右键菜单栏图标或主菜单「外观设置…」可拖动滑块、查看百分比并恢复默认字体/窗口大小
      · 周计划支持周期任务、单次任务、分类、当日/本周完成率、日/周视图，并在主窗口内切换周复盘、周期、分类子页面
      · 周计划任务可手动开始计时：倒计时、超时提醒、暂停/继续、完成记录与底部计时栏
      · 「统计」按日/周/月展示实际执行时长的分类环形图与任务明细（可切换历史周期）
      · 导入自己的周计划模板：./todo --import-weekly 模板.json（格式见 README）
      · 默认只在桌面层（不置顶、不遮普通窗口）；点一下卡片会像便签一样浮到其他窗口前面，
        切到其他应用后自动回桌面；点右上角图钉可切换「始终置顶」
      · 输入待办后按回车添加；双击任务文字可编辑
      · 鼠标移到任务上可点垃圾桶删除；右键任务可标记完成或删除
      · 左键点菜单栏图标显示/隐藏；右键菜单含外观设置、恢复默认窗口大小与退出
      · 看不见卡片时再次运行 ./todo：临时浮到前台，切到其他应用后回桌面
      · 默认后台运行，关闭终端不会退出

    调试:
      --snapshot <路径>   启动后把卡片渲染为 PNG（应用内快照，不需截屏权限）
      --snapshot-only     渲染快照后退出（需配合 --snapshot）
      --snapshot-hover    快照时模拟悬停第一条待办（显示删除按钮）
      --snapshot-edit     快照时进入第一条待办的编辑状态
      --snapshot-tab <名称> 快照前切换标签：todo、weekly 或 stats
      --snapshot-week-view 快照周计划时展开完整周视图（需配合 --snapshot-tab weekly）
      --self-test         运行内置交互冒烟测试后退出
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
            case "--snapshot-hover":
                options.snapshotHover = true
            case "--snapshot-edit":
                options.snapshotEdit = true
            case "--snapshot-tab":
                guard index + 1 < arguments.count else {
                    throw LaunchError.missingValue("--snapshot-tab")
                }
                index += 1
                options.snapshotTab = arguments[index]
            case "--snapshot-week-view":
                options.snapshotWeekView = true
            case "--import-weekly":
                guard index + 1 < arguments.count else {
                    throw LaunchError.missingValue("--import-weekly")
                }
                index += 1
                options.importWeeklyPath = arguments[index]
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
