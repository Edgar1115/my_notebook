import Foundation
import DeskTodoCore

/// `./todo --import-weekly <file>`: applies a local plan template to the
/// selected data directory without starting the GUI. The app must be stopped
/// so it cannot overwrite the imported file from memory.
enum WeeklyImportCommand {
    static func run(filePath: String, demo: Bool) -> Int32 {
        let directory = AppPaths.dataDirectory(demo: demo)
        if let pid = RunningInstance.pid(in: directory) {
            let stopCommand = demo ? "./todo --demo --stop" : "./todo --stop"
            fputs(
                "Desk Todo 正在运行（PID \(pid)），请先运行 \(stopCommand) 退出后再导入。\n",
                stderr
            )
            return 1
        }

        let expanded = (filePath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        do {
            let plan = try WeeklyPlanImport.parse(fileURL: url)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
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
