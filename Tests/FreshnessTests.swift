import Foundation

@MainActor
func testFreshness() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let snap = sampleSnapshot(#"""
      {"co2_warmup_seconds_remaining":10,"sensors":{
        "co2":1300,"pm25":{"value":0,"age_ms":1000,"max_age_ms":5000},
        "pm10":{"value":8,"age_ms":80000},"tvoc":{"value":321,"received":false},
        "temperature":{"value":40,"unit":"°F"},"humidity":{"value":64,"age_ms":-10}}}
    """#, date: now)
    func reason(_ key: MetricKey, _ delta: TimeInterval = 0, interval: TimeInterval = 10) -> ReadingFreshness {
        snap.freshness(for: key, at: now.addingTimeInterval(delta), pollInterval: interval)
    }
    check(reason(.co2) == .warmingUp && snap.usableValue(for: .co2) == nil, "CO₂ 预热时不使用上报数字")
    check(reason(.co2, 15) == .warmingUp, "预热时间到了但没收到新报文时不启用旧值")
    check(reason(.pm25, 4) == .fresh && reason(.pm25, 4.01) == .expired, "设备年龄与抵达后的实际时间共同决定过期")
    check(reason(.pm25, -5) == .expired, "回拨后不显示未来样本")
    check(reason(.pm10) == .expired && reason(.pm10, interval: 60) == .fresh,
          "仅提供 age_ms 时以轮询周期作为保守的超时参考")
    check(reason(.tvoc) == .notReceived && reason(.temperature) == .wrongUnit, "未收到和错误单位有明确理由")
    check(reason(.humidity) == .invalid && reason(.formaldehyde) == .missing, "时间元数据非法与缺测分开处理")
    check(snap.nextExpiry(after: now, pollInterval: 10) == now.addingTimeInterval(4), "下一次更新选择最先过期的指标")
    check(snap.nextExpiry(after: now.addingTimeInterval(31), pollInterval: 10) == nil, "无可用数据无需定时重绘")
    let checked = snap.checkedForMonitoring(at: now, pollInterval: 10)
    let raw = HistorySample(snapshot: checked)
    check(raw?.values[1] == 0 && raw?.values[0].isNaN == true && raw?.values[2].isNaN == true,
          "只保留当时有效的读数，不丢失同包中的零值")
    check(HistorySample(snapshot: snap.checkedForMonitoring(at: now.addingTimeInterval(6), pollInterval: 10)) == nil,
          "所有指标已失效时不写历史")
    let legacy = sampleSnapshot(#"{"co2":1200,"pm25":35}"#, date: now)
    check(legacy.freshValue(for: .co2, at: now.addingTimeInterval(30), pollInterval: 10) == 1200 &&
          legacy.freshValue(for: .co2, at: now.addingTimeInterval(31), pollInterval: 10) == nil,
          "兼容无时间元数据的旧固件，同时限制连接快照时长")
    let flat = sampleSnapshot(#"{"co2":{"value":1800,"age_ms":1001,"max_age_ms":1000}}"#, date: now)
    check(flat.freshness(for: .co2, at: now, pollInterval: 30) == .expired, "扁平报文读数过期时仍能识别设备")
    let dirty = sampleSnapshot(#"{"sensors":{"co2":{"value":1700,"age_ms":"inf"},"pm25":{"value":55,"max_age_ms":-1},"pm10":{"value":3,"age_ms":1e50}}}"#, date: now)
    check(HistorySample(snapshot: dirty) == nil, "非法、负数和超大时间属性不得产生读数")
    let namespace = "AirMenuBar.freshness-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: namespace)!
    defer { defaults.removePersistentDomain(forName: namespace) }
    var settings = AppSettings.load(from: defaults)
    settings.deviceHost = "sensor.invalid"
    settings.statusBarMetrics = [.co2]
    func status(_ snapshot: AirQualitySnapshot, delta: Double = 0) -> String {
        StatusBarDisplay.title(settings: settings, primary: .connected(snapshot), secondary: .loading,
                               at: now.addingTimeInterval(delta)).string
    }
    check(status(snap) == "β 预热中" && status(legacy, delta: 60) == "β 已过期", "菜单栏只显示当前有效读数")
    settings.statusBarMetrics = [.co2, .pm25]
    check(status(snap) == "β PM 0", "一项预热不影响另一项有效值")
    settings.dualSensorEnabled = true
    settings.secondaryHost = "two.invalid"
    settings.dualStatusBarMode = .average
    let average = StatusBarDisplay.title(settings: settings, primary: .connected(legacy), secondary: .connected(snap),
                                         at: now.addingTimeInterval(5)).string
    check(!average.contains("1200") && !average.contains("35") && !average.contains("均 "), "部分预热和部分超时时不发布双机均值")
    for value in ["", "0", "-1", "0.0001", "0.1234", "nan", "1e-2", "10.1"] {
        check(SettingsForm.alertThreshold(value, metric: .formaldehyde) == nil, "拒绝无效甲醛阈值 \(value)")
    }
    check(SettingsForm.alertThreshold("0.001", metric: .formaldehyde) == 0.001 &&
          SettingsForm.alertThreshold("10.000", metric: .formaldehyde) == 10, "接受合法的三位小数")
    check(SettingsForm.alertThreshold("20.5", metric: .pm25) == nil &&
          SettingsForm.alertThreshold("65536", metric: .tvoc) == nil, "约束不同指标的单位和精度")
    check(SettingsForm.alertMinutes("0") == 0 && SettingsForm.alertMinutes("0", offline: true) == nil &&
          SettingsForm.alertMinutes("60", offline: true) == 60 && SettingsForm.alertMinutes("61") == nil,
          "立即提醒与离线持续时长使用不同下限")
}
