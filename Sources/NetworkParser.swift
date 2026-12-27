import Foundation
import Synchronization

enum ParseOutcome: Equatable {
    case matched(AirQualitySnapshot)
    case unmatched(rawJSON: String)
    case invalidJSON
}

/// 轻量、零依赖的 MessagePack 编解码器（兼容社区固件 v1.0.0+ 二进制接口）
enum MessagePackCodec {
    /// 固定编码 {"action":"status.get","params":{}}
    static let statusGetRequestBody: Data = {
        var bytes: [UInt8] = []
        bytes.append(0x82) // fixmap(2)
        appendString("action", to: &bytes)
        appendString("status.get", to: &bytes)
        appendString("params", to: &bytes)
        bytes.append(0x80) // fixmap(0)
        return Data(bytes)
    }()

    private static func appendString(_ str: String, to bytes: inout [UInt8]) {
        let utf8 = Array(str.utf8)
        let count = utf8.count
        if count <= 31 {
            bytes.append(0xa0 | UInt8(count))
        } else if count <= 0xff {
            bytes.append(0xd9)
            bytes.append(UInt8(count))
        } else if count <= 0xffff {
            bytes.append(0xda)
            bytes.append(UInt8((count >> 8) & 0xff))
            bytes.append(UInt8(count & 0xff))
        } else {
            bytes.append(0xdb)
            bytes.append(UInt8((count >> 24) & 0xff))
            bytes.append(UInt8((count >> 16) & 0xff))
            bytes.append(UInt8((count >> 8) & 0xff))
            bytes.append(UInt8(count & 0xff))
        }
        bytes.append(contentsOf: utf8)
    }

    static func decode(_ data: Data) -> Any? {
        var offset = 0
        let bytes = [UInt8](data)
        // 每次 HTTP 响应应恰好包含一个完整的 MessagePack 对象。
        guard let value = readValue(bytes, offset: &offset, depth: 0), offset == bytes.count else {
            return nil
        }
        return value
    }

    private static func readValue(_ bytes: [UInt8], offset: inout Int, depth: Int) -> Any? {
        guard depth < 32, offset < bytes.count else { return nil }
        let b = bytes[offset]
        offset += 1

        // positive fixint 0x00 - 0x7f
        if b <= 0x7f {
            return Int(b)
        }
        // fixmap 0x80 - 0x8f
        if b >= 0x80 && b <= 0x8f {
            return readMap(bytes, offset: &offset, count: Int(b & 0x0f), depth: depth + 1)
        }
        // fixarray 0x90 - 0x9f
        if b >= 0x90 && b <= 0x9f {
            return readArray(bytes, offset: &offset, count: Int(b & 0x0f), depth: depth + 1)
        }
        // fixstr 0xa0 - 0xbf
        if b >= 0xa0 && b <= 0xbf {
            return readString(bytes, offset: &offset, count: Int(b & 0x1f))
        }
        // negative fixint 0xe0 - 0xff
        if b >= 0xe0 {
            return Int(Int8(bitPattern: b))
        }

        switch b {
        case 0xc0:
            return NSNull()
        case 0xc2:
            return false
        case 0xc3:
            return true
        case 0xc4:
            guard let len = readUInt8(bytes, offset: &offset) else { return nil }
            return readBinaryAsBase64(bytes, offset: &offset, count: Int(len))
        case 0xc5:
            guard let len = readUInt16(bytes, offset: &offset) else { return nil }
            return readBinaryAsBase64(bytes, offset: &offset, count: Int(len))
        case 0xc6:
            guard let len = readUInt32(bytes, offset: &offset) else { return nil }
            return readBinaryAsBase64(bytes, offset: &offset, count: Int(len))
        case 0xc7:
            guard let len = readUInt8(bytes, offset: &offset) else { return nil }
            return skipBytes(bytes, offset: &offset, count: 1 + Int(len))
        case 0xc8:
            guard let len = readUInt16(bytes, offset: &offset) else { return nil }
            return skipBytes(bytes, offset: &offset, count: 1 + Int(len))
        case 0xc9:
            guard let len = readUInt32(bytes, offset: &offset) else { return nil }
            return skipBytes(bytes, offset: &offset, count: 1 + Int(len))
        case 0xca:
            guard let raw = readUInt32(bytes, offset: &offset) else { return nil }
            let val = Double(Float(bitPattern: raw))
            return val.isFinite ? val : NSNull()
        case 0xcb:
            guard let raw = readUInt64(bytes, offset: &offset) else { return nil }
            let val = Double(bitPattern: raw)
            return val.isFinite ? val : NSNull()
        case 0xcc:
            guard let v = readUInt8(bytes, offset: &offset) else { return nil }
            return Int(v)
        case 0xcd:
            guard let v = readUInt16(bytes, offset: &offset) else { return nil }
            return Int(v)
        case 0xce:
            guard let v = readUInt32(bytes, offset: &offset) else { return nil }
            return Int(v)
        case 0xcf:
            guard let v = readUInt64(bytes, offset: &offset) else { return nil }
            return NSNumber(value: v)
        case 0xd0:
            guard let v = readUInt8(bytes, offset: &offset) else { return nil }
            return Int(Int8(bitPattern: v))
        case 0xd1:
            guard let v = readUInt16(bytes, offset: &offset) else { return nil }
            return Int(Int16(bitPattern: v))
        case 0xd2:
            guard let v = readUInt32(bytes, offset: &offset) else { return nil }
            return Int(Int32(bitPattern: v))
        case 0xd3:
            guard let v = readUInt64(bytes, offset: &offset) else { return nil }
            return NSNumber(value: Int64(bitPattern: v))
        case 0xd4:
            return skipBytes(bytes, offset: &offset, count: 2)
        case 0xd5:
            return skipBytes(bytes, offset: &offset, count: 3)
        case 0xd6:
            return skipBytes(bytes, offset: &offset, count: 5)
        case 0xd7:
            return skipBytes(bytes, offset: &offset, count: 9)
        case 0xd8:
            return skipBytes(bytes, offset: &offset, count: 17)
        case 0xd9:
            guard let len = readUInt8(bytes, offset: &offset) else { return nil }
            return readString(bytes, offset: &offset, count: Int(len))
        case 0xda:
            guard let len = readUInt16(bytes, offset: &offset) else { return nil }
            return readString(bytes, offset: &offset, count: Int(len))
        case 0xdb:
            guard let len = readUInt32(bytes, offset: &offset) else { return nil }
            return readString(bytes, offset: &offset, count: Int(len))
        case 0xdc:
            guard let count = readUInt16(bytes, offset: &offset) else { return nil }
            return readArray(bytes, offset: &offset, count: Int(count), depth: depth + 1)
        case 0xdd:
            guard let count = readUInt32(bytes, offset: &offset) else { return nil }
            return readArray(bytes, offset: &offset, count: Int(count), depth: depth + 1)
        case 0xde:
            guard let count = readUInt16(bytes, offset: &offset) else { return nil }
            return readMap(bytes, offset: &offset, count: Int(count), depth: depth + 1)
        case 0xdf:
            guard let count = readUInt32(bytes, offset: &offset) else { return nil }
            return readMap(bytes, offset: &offset, count: Int(count), depth: depth + 1)
        default:
            return nil
        }
    }

    private static func readUInt8(_ bytes: [UInt8], offset: inout Int) -> UInt8? {
        guard offset + 1 <= bytes.count else { return nil }
        let v = bytes[offset]
        offset += 1
        return v
    }

    private static func readUInt16(_ bytes: [UInt8], offset: inout Int) -> UInt16? {
        guard offset + 2 <= bytes.count else { return nil }
        let v = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
        offset += 2
        return v
    }

    private static func readUInt32(_ bytes: [UInt8], offset: inout Int) -> UInt32? {
        guard offset + 4 <= bytes.count else { return nil }
        let v = (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
        offset += 4
        return v
    }

    private static func readUInt64(_ bytes: [UInt8], offset: inout Int) -> UInt64? {
        guard offset + 8 <= bytes.count else { return nil }
        var v: UInt64 = 0
        for i in 0..<8 {
            v = (v << 8) | UInt64(bytes[offset + i])
        }
        offset += 8
        return v
    }

    private static func readString(_ bytes: [UInt8], offset: inout Int, count: Int) -> String? {
        guard count >= 0, offset + count <= bytes.count else { return nil }
        let slice = bytes[offset..<(offset + count)]
        offset += count
        return String(bytes: slice, encoding: .utf8)
    }

    private static func readBinaryAsBase64(_ bytes: [UInt8], offset: inout Int, count: Int) -> String? {
        guard count >= 0, offset + count <= bytes.count else { return nil }
        let data = Data(bytes[offset..<(offset + count)])
        offset += count
        return data.base64EncodedString()
    }

    private static func skipBytes(_ bytes: [UInt8], offset: inout Int, count: Int) -> NSNull? {
        guard count >= 0, offset + count <= bytes.count else { return nil }
        offset += count
        return NSNull()
    }

    private static func readArray(_ bytes: [UInt8], offset: inout Int, count: Int, depth: Int) -> [Any]? {
        guard count >= 0, count <= 10_000 else { return nil }
        var result: [Any] = []
        result.reserveCapacity(min(count, 64))
        for _ in 0..<count {
            guard let item = readValue(bytes, offset: &offset, depth: depth) else { return nil }
            result.append(item)
        }
        return result
    }

    private static func readMap(_ bytes: [UInt8], offset: inout Int, count: Int, depth: Int) -> [String: Any]? {
        guard count >= 0, count <= 10_000 else { return nil }
        var dict: [String: Any] = [:]
        dict.reserveCapacity(min(count, 64))
        for _ in 0..<count {
            guard let rawKey = readValue(bytes, offset: &offset, depth: depth),
                  let val = readValue(bytes, offset: &offset, depth: depth) else {
                return nil
            }
            let key: String
            if let s = rawKey as? String {
                key = s
            } else {
                key = String(describing: rawKey)
            }
            dict[key] = val
        }
        return dict
    }
}

enum SensorParser {
    private static let keyAliases: [(MetricKey, [String])] = [
        (.co2, ["co2", "CO2"]),
        (.pm25, ["pm25", "pm2_5", "pm2.5"]),
        (.pm10, ["pm10", "pm_10"]),
        (.tvoc, ["tvoc", "voc"]),
        (.temperature, ["temperature", "temp"]),
        (.humidity, ["humidity", "humi"]),
        (.formaldehyde, ["formaldehyde", "hcho"])
    ]

    static func parse(
        data: Data,
        endpoint: String,
        host: String,
        receivedAt: Date = Date()
    ) -> ParseOutcome {
        let root: [String: Any]
        let rawText: String

        if let jsonObj = try? JSONSerialization.jsonObject(with: data, options: []),
           let jsonDict = jsonObj as? [String: Any],
           let utf8Text = String(data: data, encoding: .utf8) {
            root = jsonDict
            rawText = utf8Text
        } else if let mpObj = MessagePackCodec.decode(data),
                  let mpDict = mpObj as? [String: Any] {
            root = mpDict
            if JSONSerialization.isValidJSONObject(mpDict),
               let prettyData = try? JSONSerialization.data(withJSONObject: mpDict, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: prettyData, encoding: .utf8) {
                rawText = prettyStr
            } else {
                rawText = String(describing: mpDict)
            }
        } else {
            return .invalidJSON
        }

        // 兼容 POST /api/v1/command（外层带 data）和 GET /api/v1/status（无 data 包裹）
        let isCommandResponse = root["data"] != nil || endpoint.hasPrefix("POST ")
        if isCommandResponse, let code = root["code"], !isSuccessCode(code) {
            return .unmatched(rawJSON: rawText)
        }
        let payload = (root["data"] as? [String: Any]) ?? root
        let sensorsDict = (payload["sensors"] as? [String: Any]) ?? payload
        let formaldehydePresent = parseBool(payload["formaldehyde_present"])
        var parsedReadings: [MetricKey: SensorReading] = [:]

        for (metricKey, aliases) in keyAliases {
            if metricKey == .formaldehyde, payload["formaldehyde_present"] != nil, formaldehydePresent != true {
                continue
            }
            guard let rawField = findFirstValue(in: sensorsDict, keys: aliases) else {
                continue
            }
            if let reading = parseSensorField(key: metricKey, raw: rawField) {
                parsedReadings[metricKey] = reading
            }
        }

        let hasAnyKnownSensorKey = !parsedReadings.isEmpty
        let hasUsableReading = parsedReadings.values.contains { $0.isUsable }
        let isExplicitSensorsPayload = (payload["sensors"] as? [String: Any]) != nil

        let hasExpiredReading = parsedReadings.values.contains { $0.expired }
        guard hasUsableReading || hasExpiredReading || (isExplicitSensorsPayload && hasAnyKnownSensorKey) else {
            return .unmatched(rawJSON: rawText)
        }

        let snapshot = AirQualitySnapshot(
            timestamp: receivedAt,
            endpointPath: endpoint,
            deviceHost: host,
            deviceName: payload["name"] as? String,
            hardwareModel: payload["hardware_model"] as? String,
            firmwareVersion: payload["version"] as? String,
            rssi: parseInt(payload["rssi"]),
            co2WarmupRemaining: parseInt(payload["co2_warmup_seconds_remaining"]),
            formaldehydePresent: formaldehydePresent,
            readings: parsedReadings,
            rawJSON: rawText
        )
        return .matched(snapshot)
    }

    private static func isSuccessCode(_ code: Any) -> Bool {
        if let text = code as? String {
            let status = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["ok", "success", "0", "200"].contains(status)
        }
        guard let number = parseDouble(code) else { return false }
        return number == 0 || number == 200
    }

    private static func findFirstValue(in dict: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let val = dict[key] {
                return val
            }
        }
        return nil
    }

    private static func parseSensorField(key: MetricKey, raw: Any) -> SensorReading? {
        if let dict = raw as? [String: Any] {
            // 旧版核心指标可缺少标志。甲醛必须明确有效，畸形标志不能按缺省值放行。
            let valid = dict["valid"].map { parseBool($0) == true } ?? (key != .formaldehyde)
            let received = dict["received"].map { parseBool($0) == true } ?? true
            let unit = (dict["unit"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key.defaultUnit
            // 缺少时间元数据时兼容旧固件。存在但越界的时长不能作为新鲜读数使用。
            var invalidTiming = false
            func milliseconds(_ field: String) -> Int? {
                guard let raw = dict[field], !(raw is NSNull) else { return nil }
                guard let value = parseDouble(raw), value >= 0, let result = Int(exactly: value.rounded()) else {
                    invalidTiming = true
                    return nil
                }
                return result
            }
            let age = milliseconds("age_ms")
            let maxAge = milliseconds("max_age_ms")
            let numericValue = parseReadingValue(dict["value"])

            return SensorReading(
                key: key,
                value: numericValue,
                valid: valid,
                received: received,
                unit: unit,
                ageMs: age,
                maxAgeMs: maxAge,
                expired: (age ?? 0) > (maxAge ?? Int.max),
                invalidTiming: invalidTiming
            )
        }

        if raw is NSNull {
            return SensorReading(
                key: key,
                value: nil,
                valid: false,
                received: true,
                unit: key.defaultUnit,
                ageMs: nil
            )
        }

        if key != .formaldehyde, let numericValue = parseReadingValue(raw) {
            return SensorReading(
                key: key,
                value: numericValue,
                valid: true,
                received: true,
                unit: key.defaultUnit,
                ageMs: nil
            )
        }

        return nil
    }

    private static func parseReadingValue(_ raw: Any?) -> Double? {
        guard let value = parseDouble(raw), SensorReading.isRepresentable(value) else { return nil }
        return value
    }

    private static func parseDouble(_ raw: Any?) -> Double? {
        guard let raw = raw, !(raw is NSNull) else { return nil }
        // JSON 的 NSNumber(0/1) 也能桥接为 Bool，需按 CF 类型区分布尔值和数值。
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            let d = number.doubleValue
            return d.isFinite ? d : nil
        }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let d = Double(trimmed), d.isFinite else { return nil }
            return d
        }
        return nil
    }

    private static func parseInt(_ raw: Any?) -> Int? {
        guard let d = parseDouble(raw) else { return nil }
        return Int(exactly: d.rounded())
    }

    private static func parseBool(_ raw: Any?) -> Bool? {
        if let number = raw as? NSNumber {
            switch number.doubleValue {
            case 0: return false
            case 1: return true
            default: return nil
            }
        }
        if let text = raw as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "false", "0": return false
            case "true", "1": return true
            default: return nil
            }
        }
        return nil
    }
}

enum SensorEndpoint: String, CaseIterable {
    case commandPost = "POST /api/v1/command"
    case commandPostMsgPack = "POST /api/v1/command (msgpack)"
    case commandPostXMsgPack = "POST /api/v1/command (x-msgpack)"
    case statusGet = "GET /api/v1/status"

    func buildRequest(host: String) -> URLRequest? {
        guard let host = AppSettings.validatedHost(host) else { return nil }
        switch self {
        case .commandPost:
            guard let url = URL(string: "http://\(host)/api/v1/command") else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.httpBody = Data("{\"action\":\"status.get\",\"params\":{}}".utf8)
            return req
        case .commandPostMsgPack:
            guard let url = URL(string: "http://\(host)/api/v1/command") else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/msgpack", forHTTPHeaderField: "Content-Type")
            req.setValue("application/msgpack, application/x-msgpack, application/json", forHTTPHeaderField: "Accept")
            req.httpBody = MessagePackCodec.statusGetRequestBody
            return req
        case .commandPostXMsgPack:
            guard let url = URL(string: "http://\(host)/api/v1/command") else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/x-msgpack", forHTTPHeaderField: "Content-Type")
            req.setValue("application/x-msgpack, application/msgpack, application/json", forHTTPHeaderField: "Accept")
            req.httpBody = MessagePackCodec.statusGetRequestBody
            return req
        case .statusGet:
            guard let url = URL(string: "http://\(host)/api/v1/status") else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("application/json, application/msgpack", forHTTPHeaderField: "Accept")
            return req
        }
    }
}

enum FetchOutcome {
    case snapshot(AirQualitySnapshot)
    case unmatched(endpoint: String, rawJSON: String)
    case authRequired(statusCode: Int, endpoint: String)
    case failure(reason: String)
}

final class SensorAPIClient: Sendable {
    private let session: URLSession
    // 任务、当前请求与成功协议必须同时更新，防止旧回退链干扰新设备。
    private struct RequestState {
        var currentTask: URLSessionDataTask?
        var preferredEndpointByHost: [String: SensorEndpoint] = [:]
        var activeFetch: UUID?
    }
    private let state = Mutex(RequestState())

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 5.0
        config.waitsForConnectivity = false
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    func cancelInFlight() {
        let task = state.withLock { state in
            let task = state.currentTask
            state.currentTask = nil
            state.activeFetch = nil
            return task
        }
        task?.cancel()
    }

    func fetchStatus(host: String, completion: @escaping @Sendable (FetchOutcome) -> Void) {
        guard let cleanedHost = AppSettings.validatedHost(host) else {
            completion(.failure(reason: "未配置有效的设备地址"))
            return
        }

        let fetchID = UUID()
        let ordered = state.withLock { state -> [SensorEndpoint] in
            guard state.activeFetch == nil else { return [] }
            state.activeFetch = fetchID
            let all = SensorEndpoint.allCases
            guard let preferred = state.preferredEndpointByHost[cleanedHost] else { return all }
            return [preferred] + all.filter { $0 != preferred }
        }
        guard !ordered.isEmpty else { return }
        executeChain(fetchID: fetchID, endpoints: ordered, index: 0, host: cleanedHost, completion: completion)
    }

    private func executeChain(
        fetchID: UUID,
        endpoints: [SensorEndpoint],
        index: Int,
        host: String,
        lastResponse: FetchOutcome? = nil,
        completion: @escaping @Sendable (FetchOutcome) -> Void
    ) {
        let endpoint = endpoints[index]
        execute(fetchID: fetchID, endpoint: endpoint, host: host) { [weak self] outcome, shouldFallback in
            guard let self = self else { return }
            if shouldFallback && index + 1 < endpoints.count {
                self.executeChain(fetchID: fetchID, endpoints: endpoints, index: index + 1, host: host,
                                  lastResponse: outcome, completion: completion)
            } else if case .failure = outcome, let lastResponse {
                // 回退链中已有 HTTP 响应时，不能因最后一个接口超时而触发设备断线提醒。
                self.finishFetch(fetchID: fetchID, host: host, endpoint: endpoint, outcome: lastResponse, completion: completion)
            } else {
                self.finishFetch(fetchID: fetchID, host: host, endpoint: endpoint, outcome: outcome, completion: completion)
            }
        }
    }

    private func finishFetch(
        fetchID: UUID,
        host: String,
        endpoint: SensorEndpoint,
        outcome: FetchOutcome,
        completion: @escaping @Sendable (FetchOutcome) -> Void
    ) {
        let isCurrent = state.withLock { state in
            guard state.activeFetch == fetchID else { return false }
            state.currentTask = nil
            state.activeFetch = nil
            if case .snapshot = outcome { state.preferredEndpointByHost[host] = endpoint }
            return true
        }
        if isCurrent { completion(outcome) }
    }

    private func execute(
        fetchID: UUID,
        endpoint: SensorEndpoint,
        host: String,
        completion: @escaping @Sendable (FetchOutcome, Bool) -> Void
    ) {
        guard let request = endpoint.buildRequest(host: host) else {
            completion(.failure(reason: "无效的设备地址：\(host)"), false)
            return
        }

        let handleResponse: @Sendable (Data?, URLResponse?, Error?) -> Void = { data, response, error in
            if let error = error as NSError?, !(response is HTTPURLResponse) {
                let reason: String
                switch error.code {
                case NSURLErrorTimedOut:
                    reason = "请求超时"
                case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost:
                    reason = "无法连接到 \(host)"
                case NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet:
                    reason = "网络连接不可用"
                default:
                    reason = "网络错误（\(error.code)）"
                }
                completion(.failure(reason: reason), false)
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                completion(.failure(reason: "未收到有效 HTTP 响应"), false)
                return
            }

            let status = httpResponse.statusCode
            // 设备能响应 HTTP 却不支持接口时，保留有限的诊断文本，避免持有整份网页。
            func unsupported(_ reason: String) -> FetchOutcome {
                let body = data.flatMap { String(data: $0.prefix(4096), encoding: .utf8) } ?? ""
                return .unmatched(endpoint: "\(endpoint.rawValue) · \(reason)", rawJSON: body)
            }
            if status == 401 || status == 403 {
                completion(.authRequired(statusCode: status, endpoint: endpoint.rawValue), false)
                return
            }

            if error != nil {
                completion(unsupported("HTTP \(status) · 响应不完整"), false)
                return
            }

            if status == 404 || status == 405 || status == 415 {
                completion(unsupported("HTTP \(status)"), true)
                return
            }

            guard (200...299).contains(status), let data = data, !data.isEmpty else {
                completion(unsupported("HTTP \(status)"), false)
                return
            }

            switch SensorParser.parse(data: data, endpoint: endpoint.rawValue, host: host) {
            case .matched(let snapshot):
                completion(.snapshot(snapshot), false)
            case .unmatched(let rawJSON):
                completion(.unmatched(endpoint: endpoint.rawValue, rawJSON: rawJSON), false)
            case .invalidJSON:
                completion(unsupported("HTTP \(status) · 响应无法解析"), true)
            }
        }

        let task = state.withLock { state -> URLSessionDataTask? in
            guard state.activeFetch == fetchID else { return nil }
            let task = session.dataTask(with: request, completionHandler: handleResponse)
            state.currentTask = task
            return task
        }
        task?.resume()
    }
}
