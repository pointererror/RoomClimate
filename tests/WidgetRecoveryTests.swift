import Foundation
import Darwin

let widgetKind = "WidgetRecoveryTest"

@main
struct WidgetRecoveryTests {
    static func main() throws {
        if CommandLine.arguments.contains("--fixture") {
            print("ready")
            fflush(stdout)
            sleep(30)
            return
        }
        let manager = FileManager.default
        let root = URL(fileURLWithPath:manager.currentDirectoryPath).appendingPathComponent(".local/" + UUID().uuidString)
        let app = root.appendingPathComponent("Test.app")
        let cache = root.appendingPathComponent("Installation")
        let target = WidgetRecovery(app:app,installation:cache)
        let executable = "Contents/PlugIns/ClimateWidget.appex/Contents/MacOS/ClimateWidget"
        var children: [Process] = []
        defer {
            for child in children where child.isRunning { child.terminate(); child.waitUntilExit() }
            try? manager.removeItem(at:root)
        }

        // 子进程只等待退出，使用本轮测试的独立目录，不读取实际应用或桌面数据。
        func launch(_ bundle: URL) throws -> Process {
            let path = bundle.appendingPathComponent(executable)
            try manager.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
            try manager.copyItem(at:URL(fileURLWithPath:CommandLine.arguments[0]),to:path)
            let child = Process()
            let pipe = Pipe()
            child.executableURL = path
            child.arguments = ["--fixture"]
            child.standardOutput = pipe
            try child.run()
            children.append(child)
            precondition(!pipe.fileHandleForReading.availableData.isEmpty)
            return child
        }

        let old = try launch(app)
        let other = try launch(cache.appendingPathComponent("a/b/Other.app"))
        let unrelated = try launch(root.appendingPathComponent("Installation-other/a/b/Test.app"))
        precondition(target.stopObsoleteWidgets() == 0)
        let moved = cache.appendingPathComponent("a/b/Test.app")
        try manager.moveItem(at:app,to:moved)
        precondition(target.stopObsoleteWidgets() == 0)
        let current = try launch(app)
        // 复现 Sparkle 已清理旧文件，但对应进程仍存活的情况。
        try manager.removeItem(at:moved)
        let count = target.stopObsoleteWidgets()
        guard count == 1 else { throw NSError(domain:"WidgetRecoveryTest",code:count) }
        old.waitUntilExit()
        precondition(old.terminationReason == .uncaughtSignal && old.terminationStatus == SIGTERM)
        precondition(current.isRunning && other.isRunning && unrelated.isRunning)
        precondition(target.stopObsoleteWidgets() == 0)
        print("Widget recovery: stale process stopped; current and unrelated processes preserved")
    }
}
