import Foundation
import DeskTodoCore

/// `./todo --import-weekly <file>`: applies a local plan template to the
/// selected data directory without starting the GUI. It takes the same
/// per-directory `InstanceLock` as the app and holds it for the whole import,
/// so the app and a concurrent import can never write the file at the same time.
enum WeeklyImportCommand {
    static func run(filePath: String, demo: Bool) -> Int32 {
        let directory = AppPaths.dataDirectory(demo: demo)
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            fputs("导入失败：无法创建数据目录 \(AppPaths.displayPath(directory))：\(error.localizedDescription)\n", stderr)
            return 1
        }

        switch InstanceLock.acquire(at: directory.appendingPathComponent("instance.lock")) {
        case .acquired(let lock):
            // Keep the lock alive until the import, including its save, returns.
            return withExtendedLifetime(lock) {
                performImport(filePath: filePath, directory: directory, demo: demo)
            }
        case .alreadyRunning:
            if let pid = RunningInstance.pid(in: directory) {
                let stopCommand = demo ? "./todo --demo --stop" : "./todo --stop"
                fputs(
                    "Desk Todo 正在运行或另一个导入正在进行（PID \(pid)），请先运行 \(stopCommand) 退出后再导入。\n",
                    stderr
                )
            } else {
                fputs("数据目录正被另一个 Desk Todo 进程占用，请先退出后再导入。\n", stderr)
            }
            return 1
        case .failed(let reason):
            fputs("导入失败：无法创建数据目录锁：\(reason)\n", stderr)
            return 1
        }
    }

    private static func performImport(filePath: String, directory: URL, demo: Bool) -> Int32 {
        let expanded = (filePath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        do {
            let plan = try WeeklyPlanImport.parse(fileURL: url)
            let store = WeeklyPlanStore(fileURL: directory.appendingPathComponent("weekly-plans.json"))
            store.onError = { message in
                fputs("Desk Todo: \(message)\n", stderr)
            }
            store.load()
            if let issue = store.lastLoadIssue {
                fputs("Desk Todo: \(issue)\n", stderr)
            }
            let result = try store.importPlan(plan)
            let file = AppPaths.displayPath(directory.appendingPathComponent("weekly-plans.json"))
            print("周计划模板已导入：\(file)")
            print("  分类      新增 \(result.categoriesAdded) · 更新 \(result.categoriesUpdated)")
            print("  周期任务  新增 \(result.templatesAdded) · 更新 \(result.templatesUpdated)")
            print("  本周      \(WeekFormat.compactRange(weekStart: result.weekStart)) · 共 \(result.currentWeekOccurrences) 项")
            let launchCommand = demo ? "./todo --demo" : "./todo"
            print("下一步    运行 \(launchCommand) 启动应用，切到「周计划」标签查看。")
            return 0
        } catch let error as WeeklyPlanImportError {
            fputs("导入失败：\(error.description)\n", stderr)
            return 1
        } catch {
            fputs("导入失败：\(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
