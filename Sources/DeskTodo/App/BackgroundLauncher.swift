import Foundation
import Darwin

/// Detaches the GUI process from the invoking terminal: the terminal returns
/// to its prompt immediately while the app keeps running in the background
/// and writes its output to `<data dir>/app.log`.
enum BackgroundLauncher {
    static func launch(options: LaunchOptions) -> Int32 {
        let directory = AppPaths.dataDirectory(demo: options.demo)
        let stopCommand = options.demo ? "./todo --demo --stop" : "./todo --stop"

        if let pid = RunningInstance.pid(in: directory) {
            let alreadyPinned = savedPinned(in: directory)
            if kill(pid, SIGUSR1) == 0 {
                print("Desk Todo 已在后台运行（PID \(pid)），已把它带到前台。")
                print(
                    alreadyPinned
                        ? "  模式    始终置顶"
                        : "  模式    桌面层（临时浮到前台，点到其他应用后自动回桌面）"
                )
            } else {
                print("Desk Todo 已经在后台运行（PID \(pid)）。")
            }
            print("  数据    \(AppPaths.displayPath(directory.appendingPathComponent("todos.json")))")
            print("  退出    右键菜单栏图标 →「退出 Desk Todo」，或运行 \(stopCommand)")
            return 0
        }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            fputs("Desk Todo: 无法创建数据目录 \(directory.path)：\(error.localizedDescription)\n", stderr)
            return 1
        }

        let logURL = directory.appendingPathComponent("app.log")
        if !fileManager.fileExists(atPath: logURL.path) {
            guard fileManager.createFile(
                atPath: logURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                fputs("Desk Todo: 无法创建日志文件 \(logURL.path)\n", stderr)
                return 1
            }
        }
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            fputs("Desk Todo: 无法打开日志文件 \(logURL.path)\n", stderr)
            return 1
        }
        defer { try? logHandle.close() }
        _ = try? logHandle.seekToEnd()

        let process = Process()
        process.executableURL = currentExecutableURL()
        process.arguments = childArguments(from: Array(CommandLine.arguments.dropFirst()))
        process.currentDirectoryURL = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle
        var environment = ProcessInfo.processInfo.environment
        environment["DESKTODO_DATA_DIR"] = directory.path
        process.environment = environment

        do {
            try process.run()
        } catch {
            fputs("Desk Todo: 后台启动失败：\(error.localizedDescription)\n", stderr)
            return 1
        }

        // Wait briefly for the child to take the instance lock. That confirms
        // the app really started before we hand the prompt back to the user.
        var runningPID: Int32?
        for _ in 0..<60 {
            if let pid = RunningInstance.pid(in: directory) {
                runningPID = pid
                break
            }
            if !process.isRunning { break }
            usleep(50_000)
        }

        guard let pid = runningPID else {
            fputs(
                "Desk Todo: 后台进程没有成功启动，请查看日志：\(AppPaths.displayPath(logURL))\n",
                stderr
            )
            return 1
        }

        let mode = savedPinned(in: directory)
            ? "始终置顶"
            : "桌面层（不置顶，显示桌面即可看到）"
        print("Desk Todo 已在后台启动（PID \(pid)）。")
        print("  模式    \(mode)")
        print("  数据    \(AppPaths.displayPath(directory.appendingPathComponent("todos.json")))")
        print("  日志    \(AppPaths.displayPath(logURL))")
        print("  退出    右键菜单栏图标 →「退出 Desk Todo」，或运行 \(stopCommand)")
        return 0
    }

    /// Mirrors the persisted preference so the launch summary matches the app.
    private static func savedPinned(in directory: URL) -> Bool {
        let url = directory.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pinned = object["pinned"] as? Bool else {
            return false
        }
        return pinned
    }

    private static func currentExecutableURL() -> URL {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buffer, &size) == 0 {
                return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
            }
        }
        return Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    }

    /// Rebuilds the child's arguments: drop foreground/control flags and mark
    /// the process as the detached child so it does not spawn another copy.
    private static func childArguments(from original: [String]) -> [String] {
        var result: [String] = []
        for argument in original {
            switch argument {
            case "--foreground", "--fg", "--stop", "--status", "--daemon-child":
                continue
            default:
                result.append(argument)
            }
        }
        result.append("--daemon-child")
        return result
    }
}
