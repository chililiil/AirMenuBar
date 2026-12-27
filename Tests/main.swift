import Foundation

private var checks = 0
private var failures = 0

@MainActor
func check(_ condition: Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL \(file):\(line) \(message)")
    }
}

@MainActor
private func run(_ title: String, _ suite: () -> Void) {
    let start = checks
    let previous = failures
    suite()
    print("\(title)  \(checks - start) 项，\(failures - previous) 项失败")
}

if CommandLine.arguments.contains("--benchmark") {
    run("历史记录负载测试", benchmarkHistory)
    if !CommandLine.arguments.contains("--ui") { exit(failures == 0 ? 0 : 1) }
}
run("JSON / MessagePack", testParser)
run("设置与扫描填充", testSettings)
run("监控和通知", testMonitor)
run("智能提醒", testSmartAlerts)
run("新鲜度与提醒输入", testFreshness)
run("地址与趋势", testModels)
run("低写入历史与导出", testHistory)
run("每日报告", testDailyReport)
run("通风与双机差值", testVentilation)
run("菜单栏", testStatus)
run("网络会话（内存模拟）", testNetwork)
if CommandLine.arguments.contains("--ui") {
    run("AppKit 离屏界面", testInterface)
    run("启动与提醒界面", testSettingsInterface)
    run("每日报告界面", testDailyReportInterface)
    run("通风与双机界面", testAnalysisComparisonsUI)
    run("分析窗口集成", testAnalysisWindow)
}
print("合计 \(checks) 项，\(failures) 项失败")
if failures > 0 { exit(1) }
