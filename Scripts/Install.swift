// Swap whole, signed bundles on the same volume. A failed install leaves the old application in place.
import AppKit
import Darwin

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else { fail("需要提供已签名的应用和安装路径。") }
let staged = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let identifier = "local.airmenubar.app"
let expected = URL.homeDirectory.appending(path: "Applications/AirMenuBar.app", directoryHint: .isDirectory)
guard destination.standardizedFileURL.path == expected.standardizedFileURL.path,
      (try? staged.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
      staged.lastPathComponent == destination.lastPathComponent,
      Bundle(url: staged)?.bundleIdentifier == identifier else {
    fail("安装目标或应用标识不匹配，已停止。")
}

let replacing = FileManager.default.fileExists(atPath: destination.path)
if replacing {
    guard (try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
          Bundle(url: destination)?.bundleIdentifier == identifier else {
        fail("目标位置并非现有的 AirMenuBar，已停止。")
    }
}
guard NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else {
    fail("请先退出正在运行的 AirMenuBar，再重新构建。")
}
let mode = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
guard renamex_np(staged.path, destination.path, mode) == 0 else {
    fail("安装失败，原应用未替换。\(String(cString: strerror(errno)))")
}
