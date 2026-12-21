import AppKit
import DeskTodoCore

let options: LaunchOptions
do {
    options = try LaunchOptions.parse(CommandLine.arguments)
} catch {
    fputs("错误：\(error)\n运行 ./todo --help 查看用法。\n", stderr)
    exit(2)
}

// Control commands that never start a GUI of their own.
if options.stop {
    exit(RunningInstance.stop(demo: options.demo))
}
if options.status {
    exit(RunningInstance.status(demo: options.demo))
}
if let importPath = options.importWeeklyPath {
    exit(WeeklyImportCommand.run(filePath: importPath, demo: options.demo))
}

// Default: detach and return the terminal immediately. Foreground and debug
// modes run the event loop directly in this process.
let runsDirectly = options.foreground
    || options.selfTest
    || options.snapshotPath != nil
    || options.daemonChild
if !runsDirectly {
    exit(BackgroundLauncher.launch(options: options))
}

if options.daemonChild {
    // The detached child must survive the terminal window being closed.
    signal(SIGHUP, SIG_IGN)
}

let application = NSApplication.shared
let delegate = AppDelegate(options: options)
application.delegate = delegate
_ = application.setActivationPolicy(.accessory)
application.run()
