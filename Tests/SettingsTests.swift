import Foundation

@MainActor
func testSettings() {
    let a = "192.168.1.15"
    let b = "192.168.1.20"
    let c = "192.168.1.25"

    var fields = SettingsForm(primary: "", secondary: "", dual: true)
    fields.fillEmptyHosts(from: [a, "http://\(a):80/", b])
    check(fields.primary == a && fields.secondary == b, "双机扫描应跳过重复的设备地址")
    fields.fillEmptyHosts(from: [b, c, a])
    check(fields.primary == a && fields.secondary == b, "扫描次序改变不应交换已配置的设备")
    fields.fillEmptyHosts(from: [b])
    check(fields.primary == a && fields.secondary == b, "仅发现副机时不能把主机地址覆盖成副机地址")
    check(!fields.select("http://\(b):80/status", for: .primary), "不能把副机重复选作主机")
    check(!fields.select(a, for: .secondary), "不能把主机重复选作副机")
    check(fields.primary == a && fields.secondary == b, "选择冲突时保留两个地址")
    check(fields.select(c, for: .secondary) && fields.primary == a && fields.secondary == c,
          "可从多台设备中单独选择副机")

    var partial = SettingsForm(primary: "", secondary: "http://\(a):80/", dual: true)
    partial.fillEmptyHosts(from: [a])
    check(partial.primary.isEmpty && partial.secondaryHost == a, "只有副机在线时应保留空的主机地址")
    partial.fillEmptyHosts(from: [a, b])
    check(partial.primary == b && partial.secondaryHost == a, "只补全空白主机地址")
    partial.secondary = ""
    partial.fillEmptyHosts(from: [b, c])
    check(partial.primary == b && partial.secondary == c, "只补全空白副机地址")

    var single = SettingsForm(primary: " \n", secondary: "", dual: false)
    single.fillEmptyHosts(from: [a, b])
    check(single.primary == a && single.secondary.isEmpty, "单机模式只自动填入主机")
    check(!single.select(b, for: .secondary), "单机模式不能选填副机")
    single.primary = "https://example.invalid"
    single.fillEmptyHosts(from: [a])
    check(single.primary == "https://example.invalid" && single.primaryHost == nil,
          "扫描保留手动输入，不能静默覆盖或降级不支持的地址")

    for raw in ["", "nan", "inf", "-inf", "4.9", "300.1", "1e9999", "0x10", "30 秒"] {
        check(SettingsForm.pollInterval(raw) == nil, "拒绝非法轮询间隔 \(raw)")
    }
    for value in [5.0, 10, 12.5, 300] {
        let text = SettingsForm.intervalText(value)
        check(SettingsForm.pollInterval(" \(text) ") == value, "轮询间隔 \(value) 重新打开后保持不变")
    }
    for raw in ["", "599", "5001", "1200.5", "abc", "9999999999999999999999"] {
        check(SettingsForm.threshold(raw) == nil, "拒绝非法 CO₂ 阈值 \(raw)")
    }
    check(SettingsForm.threshold(" 600 ") == 600 && SettingsForm.threshold("5000") == 5000,
          "允许有效的 CO₂ 阈值边界")
}
