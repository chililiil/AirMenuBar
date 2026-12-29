import Foundation

@MainActor
func testParser() {
    func parse(_ data: Data) -> ParseOutcome {
        SensorParser.parse(data: data, endpoint: "fixture", host: "sensor.invalid")
    }

    func isUnmatched(_ data: Data) -> Bool {
        if case .unmatched = parse(data) { return true }
        return false
    }

    func snapshot(_ json: String) -> AirQualitySnapshot? {
        guard case .matched(let result) = parse(Data(json.utf8)) else {
            check(false, "应匹配 JSON 样本 \(json)")
            return nil
        }
        return result
    }

    let wrapped = snapshot(#"""
        {"data":{"co2_warmup_seconds_remaining":1,"sensors":{
          "pm25":{"value":0,"age_ms":1,"valid":true},"pm10":1,"tvoc":0.0,"humidity":1.0,
          "temp":" -2.5 ","CO2":450,"hcho":{"value":0,"valid":true}
        }}}
        """#)
    check(wrapped?.usableValue(for: .pm25) == 0 && wrapped?.usableValue(for: .pm10) == 1,
          "JSON 整数 0 和 1 都是读数")
    check(wrapped?.usableValue(for: .tvoc) == 0 && wrapped?.usableValue(for: .humidity) == 1,
          "JSON 浮点数 0.0 和 1.0 都是读数")
    check(wrapped?.reading(for: .pm25)?.ageMs == 1 && wrapped?.co2WarmupRemaining == 1,
          "保留数值为 1 的时间元数据")
    check(wrapped?.usableValue(for: .temperature) == -2.5 && wrapped?.reading(for: .co2)?.value == 450,
          "兼容旧固件的别名、负温度和字符串原始读数")
    check(wrapped?.usableValue(for: .co2) == nil, "预热时保留原始响应，排除 CO₂ 读数")
    check(wrapped?.usableValue(for: .formaldehyde) == 0, "明确有效的零甲醛读数应保留")

    for code in [#""ok""#, #""success""#, "0", "200", #""200""#] {
        let json = #"{"code":\#(code),"data":{"sensors":{"co2":480}}}"#
        check(snapshot(json)?.usableValue(for: .co2) == 480, "兼容成功状态 \(code)")
    }
    for code in [#""busy""#, #""unsupported""#, #""invalid_params""#, "503", "false"] {
        let json = #"{"code":\#(code),"data":{"sensors":{"co2":480}}}"#
        check(parse(Data(json.utf8)) == .unmatched(rawJSON: json), "忽略错误 \(code) 中的读数并保留响应")
    }

    let timed = snapshot(#"""
        {"code":"ok","data":{"sensors":{
          "co2":{"value":1500,"unit":"ppm","valid":true,"received":true,"age_ms":1001,"max_age_ms":1000},
          "pm25":{"value":4,"unit":"μg/m³","age_ms":1000,"max_age_ms":1000},
          "pm10":{"value":5,"unit":"ug/m3","age_ms":9000000},
          "tvoc":{"value":8,"unit":"mg/m³"},"temperature":{"value":70,"unit":"°F"},
          "humidity":{"value":51,"unit":"%RH","max_age_ms":1500}}}}
        """#)
    check(timed?.usableValue(for: .co2) == nil, "超过设备声明的 max_age_ms 时读数失效")
    check(timed?.usableValue(for: .pm25) == 4, "达到但未超过上限的读数仍有效")
    check(timed?.usableValue(for: .pm10) == 5 && timed?.usableValue(for: .humidity) == 51,
          "未同时报告 age_ms 和 max_age_ms 时沿用设备有效标志")
    check(timed?.usableValue(for: .tvoc) == nil && timed?.usableValue(for: .temperature) == nil,
          "不将不同单位的数值混入 ppb 和摄氏度数据")

    let flags = snapshot(#"""
        {"sensors":{"co2":{"value":700},"pm25":{"value":3,"valid":"false"},
          "pm10":{"value":4,"received":"0"},"tvoc":{"value":5,"valid":null},
          "temp":{"value":6,"received":"unknown"},"humidity":{"value":7,"valid":1,"received":true}}}
        """#)
    check(flags?.usableValue(for: .co2) == 700 && flags?.usableValue(for: .humidity) == 7,
          "核心指标兼容缺省有效标志和数字 1")
    for key in [MetricKey.pm25, .pm10, .tvoc, .temperature] {
        check(flags?.usableValue(for: key) == nil, "\(key) 的无效标志不能放行")
    }
    for json in [
        #"{"co2":400,"formaldehyde_present":false,"hcho":{"value":0.01,"valid":true}}"#,
        #"{"co2":400,"formaldehyde_present":true,"hcho":{"value":0.01}}"#,
        #"{"co2":400,"formaldehyde":{"value":0.01,"valid":true,"received":false}}"#,
        #"{"co2":400,"formaldehyde":0.01}"#
    ] {
        check(snapshot(json)?.usableValue(for: .formaldehyde) == nil, "不可用的可选模块应隐藏")
    }

    let badValues = snapshot(#"""
        {"rssi":1e40,"co2_warmup_seconds_remaining":"-1e40","sensors":{
          "co2":1e40,"pm25":{"value":"-1e40","age_ms":1e40},"pm10":true,"tvoc":false,
          "temperature":"NaN","humidity":50}}
        """#)
    check(badValues?.rssi == nil && badValues?.co2WarmupRemaining == nil &&
          badValues?.reading(for: .pm25)?.ageMs == nil, "忽略越界整数元数据")
    check(badValues?.usableValue(for: .humidity) == 50, "异常字段不应影响其他读数")
    for key in [MetricKey.co2, .pm25, .pm10, .tvoc, .temperature] {
        check(badValues?.usableValue(for: key) == nil, "\(key) 不能接受越界值、布尔值或 NaN")
    }

    // 固定 MessagePack map {"pm25": ...}，以相同字段对照两种协议。
    func packed(_ bytes: [UInt8]) -> Data {
        Data([0x81, 0xa4, 0x70, 0x6d, 0x32, 0x35] + bytes)
    }
    for (bytes, expected): ([UInt8], Double) in [
        ([0], 0), ([1], 1), ([0xcf, 0, 0, 0, 0, 0, 0, 0, 1], 1),
        ([0xca, 0x41, 0x48, 0, 0], 12.5)
    ] {
        guard case .matched(let result) = parse(packed(bytes)) else {
            check(false, "应识别 MessagePack 数值 \(bytes)")
            continue
        }
        check(result.usableValue(for: .pm25) == expected, "MessagePack 正确解码 \(bytes)")
    }
    for bytes: [UInt8] in [[0xc2], [0xc3], [0xcf, 255, 255, 255, 255, 255, 255, 255, 255]] {
        check(isUnmatched(packed(bytes)), "能解码 MessagePack，但不能把布尔值或超范围数值当作有效读数")
    }
    // {"pm25": {"valid": 0, "value": 12}} 里的 0 是 MessagePack 正整数，不是 false。
    let invalidFlag: [UInt8] = [0x82, 0xa5] + Array("valid".utf8) + [0, 0xa5] + Array("value".utf8) + [12]
    check(isUnmatched(packed(invalidFlag)), "MessagePack 的数字有效标志 0 不能视为可用")
    check(parse(packed([0xcd, 1])) == .invalidJSON, "拒绝截断的 MessagePack")
    check(parse(packed([1, 0xc1])) == .invalidJSON, "拒绝单帧后的多余字节")
    check(parse(packed([0xa1, 0xff])) == .invalidJSON, "拒绝无效的 UTF-8 字符串")
}
