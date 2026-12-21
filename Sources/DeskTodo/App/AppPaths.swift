import Foundation
import Darwin

enum AppPaths {
    /// `DESKTODO_DATA_DIR` overrides the location for tests and demos. `--demo`
    /// otherwise gets its own directory so sample tasks never touch real data.
    static func dataDirectory(
        demo: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["DESKTODO_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent(demo ? "DeskTodo-Demo" : "DeskTodo", isDirectory: true)
    }

    static func displayPath(_ url: URL) -> String {
        let home = NSHomeDirectory()
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

/// Advisory `flock` lock so two copies don't fight over the same data file.
final class InstanceLock {
    enum Result {
        case acquired(InstanceLock)
        case alreadyRunning
        case failed(String)
    }

    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        close(descriptor)
    }

    static func acquire(at url: URL) -> Result {
        let descriptor = url.path.withCString { open($0, O_CREAT | O_RDWR, 0o600) }
        guard descriptor >= 0 else {
            return .failed(String(cString: strerror(errno)))
        }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK {
                return .alreadyRunning
            }
            return .failed(String(cString: strerror(code)))
        }
        _ = ftruncate(descriptor, 0)
        let pid = "\(getpid())\n"
        _ = pid.withCString { write(descriptor, $0, strlen($0)) }
        return .acquired(InstanceLock(descriptor: descriptor))
    }
}

/// Finds and controls an already-running instance through the advisory lock.
/// The lock file also stores the owning PID, so no separate pid file is needed.
enum RunningInstance {
    /// PID of the process currently holding the data directory's lock, if any.
    static func pid(in directory: URL) -> Int32? {
        let url = directory.appendingPathComponent("instance.lock")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let descriptor = url.path.withCString { open($0, O_RDWR) }
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(descriptor, LOCK_UN)
            return nil
        }
        guard errno == EWOULDBLOCK || errno == EAGAIN else { return nil }

        guard let data = FileManager.default.contents(atPath: url.path),
              let text = String(data: data, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else {
            return nil
        }
        return pid
    }

    static func status(demo: Bool) -> Int32 {
        let directory = AppPaths.dataDirectory(demo: demo)
        if let pid = pid(in: directory) {
            print("Desk Todo 正在运行（PID \(pid)，数据目录：\(AppPaths.displayPath(directory))）。")
            return 0
        }
        print("Desk Todo 没有在运行（数据目录：\(AppPaths.displayPath(directory))）。")
        return 1
    }

    static func stop(demo: Bool) -> Int32 {
        let directory = AppPaths.dataDirectory(demo: demo)
        guard let pid = pid(in: directory) else {
            print("Desk Todo 当前没有在运行（数据目录：\(AppPaths.displayPath(directory))）。")
            return 0
        }
        if kill(pid, SIGTERM) != 0 {
            if errno == ESRCH {
                print("Desk Todo 已退出。")
                return 0
            }
            fputs(
                "无法停止 Desk Todo（PID \(pid)）：\(String(cString: strerror(errno)))\n",
                stderr
            )
            return 1
        }
        for _ in 0..<40 {
            usleep(50_000)
            if RunningInstance.pid(in: directory) == nil {
                print("Desk Todo 已退出（PID \(pid)）。")
                return 0
            }
        }
        print("已向 Desk Todo（PID \(pid)）发送退出请求，它正在保存数据。")
        return 0
    }
}
