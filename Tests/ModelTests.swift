import AppKit

func sampleSnapshot(_ json: String, date: Date = Date(), host: String = "sensor.invalid") -> AirQualitySnapshot {
    let parsed = SensorParser.parse(data: Data(json.utf8), endpoint: "fixture", host: host, receivedAt: date)
    guard case .matched(let snap) = parsed else { fatalError("测试数据解析失败 \(json)") }
    return snap
}

@MainActor
func testModels() {
    for (input, expected) in [
        ("  http://Desk.Local.:80/ui/#wifi ", "desk.local"), ("Sensor:8080", "sensor:8080"),
        ("192.168.1.25:80?key=1", "192.168.1.25"), ("[::1]", "[::1]"),
        ("http://[0:0:0:0:0:0:0:1]:8000/", "[::1]:8000")
    ] {
        check(AppSettings.validatedHost(input) == expected, "地址规范化 \(input)")
    }
    for input in [
        "", "a b", "https://sensor.local", "ftp://a", "http://", "user:pw@foo", "http://@sensor.local",
        "sensor.local:0", "sensor.local:65536", "sensor.local:9999999999999999999999999", "host:",
        "199.300.0.1", "127.1", "a..b", "[example]", "http://1.2.3.4:abc", "10.0.1.2::-3", "010.11.0.1"
    ] {
        check(AppSettings.validatedHost(input) == nil, "拒绝地址 \(input)")
    }
    let domain = "AirMenuBar.model-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    var settings = AppSettings.load(from: defaults)
    check(settings.deviceHost.isEmpty && !settings.co2AlertEnabled, "初次运行不主动联网或推送")
    settings.deviceHost = "http://Desk.Local:80/"
    settings.dualSensorEnabled = true
    settings.secondaryHost = "desk.local"
    settings.pollInterval = .nan
    settings.save(to: defaults)
    let restored = AppSettings.load(from: defaults)
    check(!settings.isDualActive && !restored.dualSensorEnabled, "相同设备仅监测一次")
    check(restored.pollInterval == AppSettings.defaultPollInterval, "偏好设置中 NaN 安全降级")
    check(AppSettings.clampPollInterval(.infinity) == AppSettings.defaultPollInterval, "无穷间隔不能传给计时器")

    let now = Date()
    let history = HistoryRingBuffer(maxDuration: 3600, maxCapacity: 2)
    func add(age: TimeInterval, value: Int) {
        history.append(from: sampleSnapshot("{\"pm25\":\(value)}", date: now.addingTimeInterval(-age)))
    }
    add(age: 3600, value: 1)
    check(history.points(for: .pm25, referenceDate: now).count == 1, "保留时间窗口边界")
    check(history.points(for: .pm25, referenceDate: now.addingTimeInterval(1)).isEmpty, "即使无新读数也淘汰过期样本")
    add(age: 30, value: 2)
    add(age: 20, value: 3)
    add(age: 10, value: 4)
    check(history.points(for: .pm25).map(\.1) == [3, 4], "只保留容量内的新样本")
    add(age: 15, value: 5)
    check(history.points(for: .pm25).map(\.1) == [3, 5], "时钟回拨时不混入未来样本")

    // 用直接过滤的序列核对不同容量、回拨、跨过整段空档、绕回和重置。
    for capacity in [0, 1, 7, 23] {
        let ring = HistoryRingBuffer(maxDuration: 47, maxCapacity: capacity)
        var elapsed = 0
        var reference: [(Int, Double)] = []
        var matches = true
        for i in 0..<125 {
            elapsed += (i % 37 == 0 ? 75 : (i % 17 == 0 ? -9 : i % 6))
            if i % 63 == 0 { ring.clear(); reference.removeAll() }
            let timestamp = now.addingTimeInterval(Double(elapsed))
            ring.append(from: sampleSnapshot("{\"pm25\":\(i)}", date: timestamp))
            reference = reference.filter { $0.0 >= elapsed - 47 && $0.0 <= elapsed }
            reference.append((elapsed, Double(i)))
            reference = Array(reference.suffix(capacity))
            if ring.points(for: .pm25, referenceDate: timestamp).map(\.1) != reference.map(\.1)
                || ring.contains(.pm25, referenceDate: timestamp) != !reference.isEmpty
                || ring.contains(.formaldehyde, referenceDate: timestamp) { matches = false }
        }
        check(matches, "环形队列与参考序列一致，容量 \(capacity)")
    }

    for values in [[-10.0], [-9, -5, -2], [-1, 1], [-4, -3.9], [0, 0], [1.0, 20]] {
        let range = TrendScale.range(metric: .temperature, values: values)
        check(range.upperBound > range.lowerBound && values.allSatisfy(range.contains), "温度轴包含实际采样范围 \(values)")
    }
    for value in [Double.nan, .infinity, -.infinity, 1e40, -1e40, Double(Int.max)] {
        check(MetricKey.co2.formatValue(value) == "--" && MetricKey.pm25.formatForStatusBar(value) == "--"
              && MetricKey.tvoc.formatCompactNumber(value) == "--", "格式化异常数值不能崩溃 \(value)")
    }
}

@MainActor
func testStatus() {
    let domain = "AirMenuBar.status-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    var settings = AppSettings.load(from: defaults)
    let a = sampleSnapshot(#"{"co2":642,"pm25":0}"#)
    let b = sampleSnapshot(#"{"co2":815,"pm25":1}"#, host: "b.invalid")
    let offline = AirMonitorState.offline(reason: "断线", lastSnapshot: b, timestamp: Date())
    func title(_ p: AirMonitorState, _ s: AirMonitorState) -> String {
        StatusBarDisplay.title(settings: settings, primary: p, secondary: s).string
    }
    check(AppIdentity.displayName == "AirMenuBar" && AppIdentity.bundleIdentifier == "local.airmenubar.app",
          "正式版沿用原应用名称和标识")
    check(title(.loading, .loading) == "设置…", "未配置的应用提示设置")
    settings.deviceHost = a.deviceHost
    check(title(.connected(a), .loading) == "CO₂ 642 · PM 0", "显示有效零值并直接以指标开头")
    settings.secondaryHost = b.deviceHost
    settings.dualSensorEnabled = true
    settings.dualStatusBarMode = .both
    check(title(.connected(a), .connected(b)) == "CO₂ 642/815 · PM 0/1", "双机分别显示")
    check(title(.connected(a), offline) == "CO₂ 642/-- · PM 0/--", "离线状态不要重复上一次读数")
    settings.dualStatusBarMode = .average
    check(title(.connected(a), .connected(b)) == "均 CO₂ 729 · PM 1", "双机均值舍入")
    check(title(.connected(a), offline) == "均 --", "单机缺失时不能伪装为双机均值")
    let partial = sampleSnapshot(#"{"pm25":12,"co2":{"unit":"ppb","value":880}}"#)
    check(title(.connected(a), .connected(partial)) == "均 PM 6", "逐指标计算，排除单位不同的读数")
    settings.dualStatusBarMode = .primaryOnly
    check(title(offline, .connected(b)) == "Air: --", "仅主机时不能用副机填充")
}
