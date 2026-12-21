import Foundation

enum ParseOutcome: Equatable {
    case matched(AirQualitySnapshot)
    case unmatched(rawJSON: String)
    case invalidJSON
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
        guard let rawText = String(data: data, encoding: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = jsonObject as? [String: Any] else {
            return .invalidJSON
        }

        // 兼容 POST /api/v1/command（外层带 data）和 GET /api/v1/status（无 data 包裹）
        let payload: [String: Any]
        if let dataObj = root["data"] as? [String: Any] {
            payload = dataObj
        } else {
            payload = root
        }

        let sensorsDict = (payload["sensors"] as? [String: Any]) ?? payload
        var parsedReadings: [MetricKey: SensorReading] = [:]

        for (metricKey, aliases) in keyAliases {
            guard let rawField = findFirstValue(in: sensorsDict, keys: aliases) else {
                continue
            }
            if let reading = parseSensorField(key: metricKey, raw: rawField) {
                parsedReadings[metricKey] = reading
            }
        }

        // 至少匹配到一个有效传感器字段，或识别出 sensors 字典且包含已知传感器键但均无效时区分处理：
        // 若整个 JSON 中完全没有匹配到任何已知传感器键或全部不可解析，返回 unmatched ("Air: ?")
        let hasAnyKnownSensorKey = !parsedReadings.isEmpty
        let hasUsableReading = parsedReadings.values.contains { $0.isUsable }
        let isExplicitSensorsPayload = (payload["sensors"] as? [String: Any]) != nil

        guard hasUsableReading || (isExplicitSensorsPayload && hasAnyKnownSensorKey) else {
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
            formaldehydePresent: parseBool(payload["formaldehyde_present"]),
            readings: parsedReadings,
            rawJSON: rawText
        )
        return .matched(snapshot)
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
        // 标准结构：{"unit":"ppm","valid":true,"received":true,"value":1173,"age_ms":3496}
        if let dict = raw as? [String: Any] {
            let valid = parseBool(dict["valid"]) ?? true
            let received = parseBool(dict["received"]) ?? true
            let unit = (dict["unit"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key.defaultUnit
            let ageMs = parseInt(dict["age_ms"])
            let numericValue = parseDouble(dict["value"])

            return SensorReading(
                key: key,
                value: numericValue,
                valid: valid,
                received: received,
                unit: unit,
                ageMs: ageMs
            )
        }

        // 兼容简写：直接为数字、数字字符串或 null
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

        if let numericValue = parseDouble(raw) {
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

    private static func parseDouble(_ raw: Any?) -> Double? {
        guard let raw = raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber {
            // 防止 JSON 布尔值被桥接为 NSNumber (0/1)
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
        return Int(d.rounded())
    }

    private static func parseBool(_ raw: Any?) -> Bool? {
        guard let raw = raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        if let boolVal = raw as? Bool {
            return boolVal
        }
        return nil
    }
}

enum SensorEndpoint: String {
    case commandPost = "POST /api/v1/command"
    case statusGet = "GET /api/v1/status"

    func buildRequest(host: String) -> URLRequest? {
        switch self {
        case .commandPost:
            guard let url = URL(string: "http://\(host)/api/v1/command") else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.httpBody = Data("{\"action\":\"status.get\",\"params\":{}}".utf8)
            return req
        case .statusGet:
            guard let url = URL(string: "http://\(host)/api/v1/status") else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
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

final class SensorAPIClient {
    private let session: URLSession
    private var currentTask: URLSessionDataTask?
    private var preferredEndpointByHost: [String: SensorEndpoint] = [:]
    private let lock = NSLock()
    private var isFetchingFlag = false

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        config.waitsForConnectivity = false
        // 强制绕过本机 HTTP/SOCKS 代理
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    var isFetching: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isFetchingFlag
    }

    func cancelInFlight() {
        lock.lock()
        let task = currentTask
        currentTask = nil
        isFetchingFlag = false
        lock.unlock()
        task?.cancel()
    }

    func fetchStatus(host: String, completion: @escaping (FetchOutcome) -> Void) {
        let cleanedHost = AppSettings.cleanHost(host)

        lock.lock()
        if isFetchingFlag {
            lock.unlock()
            return
        }
        isFetchingFlag = true
        let primary = preferredEndpointByHost[cleanedHost] ?? .commandPost
        let fallback: SensorEndpoint = (primary == .commandPost) ? .statusGet : .commandPost
        lock.unlock()

        execute(endpoint: primary, host: cleanedHost) { [weak self] outcome, shouldFallback in
            guard let self = self else { return }
            if shouldFallback {
                self.execute(endpoint: fallback, host: cleanedHost) { fallbackOutcome, _ in
                    self.finishFetch(host: cleanedHost, endpoint: fallback, outcome: fallbackOutcome, completion: completion)
                }
            } else {
                self.finishFetch(host: cleanedHost, endpoint: primary, outcome: outcome, completion: completion)
            }
        }
    }

    private func finishFetch(
        host: String,
        endpoint: SensorEndpoint,
        outcome: FetchOutcome,
        completion: @escaping (FetchOutcome) -> Void
    ) {
        lock.lock()
        currentTask = nil
        isFetchingFlag = false
        if case .snapshot = outcome {
            preferredEndpointByHost[host] = endpoint
        }
        lock.unlock()
        completion(outcome)
    }

    private func execute(
        endpoint: SensorEndpoint,
        host: String,
        completion: @escaping (FetchOutcome, Bool) -> Void
    ) {
        guard let request = endpoint.buildRequest(host: host) else {
            completion(.failure(reason: "无效的设备地址：\(host)"), false)
            return
        }

        let task = session.dataTask(with: request) { data, response, error in
            if let error = error as NSError? {
                if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
                    return
                }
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
            if status == 401 || status == 403 {
                completion(.authRequired(statusCode: status, endpoint: endpoint.rawValue), false)
                return
            }

            if status == 404 || status == 405 {
                completion(.failure(reason: "接口不存在（HTTP \(status)）"), true)
                return
            }

            guard (200...299).contains(status), let data = data, !data.isEmpty else {
                completion(.failure(reason: "HTTP \(status)"), false)
                return
            }

            switch SensorParser.parse(data: data, endpoint: endpoint.rawValue, host: host) {
            case .matched(let snapshot):
                completion(.snapshot(snapshot), false)
            case .unmatched(let rawJSON):
                completion(.unmatched(endpoint: endpoint.rawValue, rawJSON: rawJSON), false)
            case .invalidJSON:
                completion(.failure(reason: "响应不是有效 JSON"), true)
            }
        }

        lock.lock()
        currentTask = task
        lock.unlock()
        task.resume()
    }
}
