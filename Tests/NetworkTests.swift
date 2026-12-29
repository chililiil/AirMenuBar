import Foundation
import Synchronization

// URLProtocol 拦截全部请求。所有地址使用 .invalid，测试不枚举本机网卡。
private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let seen = Mutex<[String: [String]]>([:])

    static func requests(_ host: String) -> [String] {
        seen.withLock { $0[host] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let host = url.host!
        let kind = request.value(forHTTPHeaderField: "Content-Type") ?? request.httpMethod!
        Self.seen.withLock { $0[host, default: []].append(kind) }
        let code: Int
        let data: Data
        switch host {
        case "binary.invalid":
            code = kind == "application/msgpack" ? 200 : 415
            data = Data([0x81, 0xa4, 0x70, 0x6d, 0x32, 0x35, 0])
        case "get.invalid":
            code = kind == "GET" ? 200 : 405
            data = Data(#"{"co2":701, "pm25":0}"#.utf8)
        case "auth.invalid":
            code = 401
            data = Data()
        case "error.invalid":
            code = 503
            data = Data(#"{"code":"unavailable"}"#.utf8)
        case "unsupported.invalid":
            code = 404
            data = Data()
        case "html.invalid":
            code = 200
            data = Data(repeating: 0x61, count: 7000)
        case "partial.invalid" where kind == "application/json":
            code = 405
            data = Data()
        case "partial.invalid", "timeout.invalid":
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        case "busy.invalid":
            code = 200
            data = Data(#"{"code":"busy","data":{"co2":999}}"#.utf8)
        case "waiting.invalid":
            return // 仅在取消时结束，模拟所有并发槽位都被占用。
        default:
            code = 200
            data = Data(#"{"data":{"sensors":{"pm25":{"value":1,"valid":true}}}}"#.utf8)
        }
        let reply = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func fixtureSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FixtureProtocol.self]
    config.urlCache = nil
    return URLSession(configuration: config)
}

func processUntil(_ ready: () -> Bool, timeout: TimeInterval = 4) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !ready() && Date() < deadline {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    return ready()
}

@MainActor
func testNetwork() {
    let session = fixtureSession()
    defer { session.invalidateAndCancel() }
    let api = SensorAPIClient(session: session)
    func fetch(_ host: String) -> FetchOutcome? {
        let outcome = Mutex<FetchOutcome?>(nil)
        api.fetchStatus(host: host) { result in
            outcome.withLock { $0 = result }
        }
        check(processUntil { outcome.withLock { $0 != nil } }, "请求未结束 \(host)")
        return outcome.withLock { $0 }
    }

    if case .snapshot(let snap) = fetch("binary.invalid") {
        check(snap.usableValue(for: .pm25) == 0, "HTTP 415 后读到 MessagePack 零值")
    } else { check(false, "应回退到二进制接口") }
    _ = fetch("binary.invalid")
    check(FixtureProtocol.requests("binary.invalid") == ["application/json", "application/msgpack", "application/msgpack"],
          "成功协议在同一主机上应优先使用")
    if case .authRequired(401, _) = fetch("auth.invalid") {
        check(FixtureProtocol.requests("auth.invalid") == ["application/json"], "需要鉴权时停止并区分不同主机")
    } else { check(false, "HTTP 401 应呈现鉴权状态") }
    if case .unmatched(_, let raw) = fetch("busy.invalid") {
        check(raw.contains("busy"), "设备错误保持原始响应，不能当作成功读数")
    } else { check(false, "busy 响应不应成功") }
    for (host, status, count) in [("error.invalid", "503", 1), ("unsupported.invalid", "404", 4),
                                  ("html.invalid", "200", 4), ("partial.invalid", "405", 2)] {
        if case .unmatched(let endpoint, let body) = fetch(host) {
            check(endpoint.contains("HTTP \(status)") && FixtureProtocol.requests(host).count == count,
                  "有 HTTP 响应不能触发断线提醒 \(host)")
            check(body.utf8.count <= 4096, "诊断信息限制长度")
        } else { check(false, "响应错误被误判为断线 \(host)") }
    }
    if case .failure(let reason) = fetch("timeout.invalid") {
        check(reason.contains("超时"), "真正的连接超时才进入离线状态")
    } else { check(false, "应识别真正的连接超时") }
    if case .snapshot(let snap) = fetch("get.invalid") {
        check(snap.endpointPath == SensorEndpoint.statusGet.rawValue, "POST 均不适用时回退到 GET")
    } else { check(false, "应兼容仅提供 GET 的设备") }

    let oldCallback = Mutex(false)
    api.fetchStatus(host: "waiting.invalid") { _ in oldCallback.withLock { $0 = true } }
    check(processUntil { FixtureProtocol.requests("waiting.invalid").count == 1 }, "让旧请求处于等待中")
    api.cancelInFlight()
    if case .snapshot(let snap) = fetch("next.invalid") {
        check(snap.deviceHost == "next.invalid" && !oldCallback.withLock { $0 }, "旧取消回调不能清空新请求")
    } else { check(false, "取消后新请求应成功") }

    let scanner = DeviceScanner(session: fixtureSession())
    var results: [DiscoveredSensorDevice]?
    scanner.scan(targets: ["get.invalid", "binary.invalid", "auth.invalid"], onProgress: { _, _ in }) {
        results = $1 ? [] : $0
    }
    check(processUntil { results != nil }, "模拟发现任务结束")
    check(results?.map(\.ip) == ["binary.invalid", "get.invalid"] && results?.last?.pm25 == 0,
          "仅手动与自动连接都可读取的有效设备入选")
    check(results?.first?.model == "未知型号", "不为未知设备虚构大金型号")

    let blocked = DeviceScanner(session: fixtureSession())
    var cancelled: Bool?
    blocked.scan(targets: Array(repeating: "waiting.invalid", count: 30), onProgress: { _, _ in }) {
        cancelled = $1
    }
    check(processUntil { FixtureProtocol.requests("waiting.invalid").count >= 25 }, "占满扫描槽位后取消")
    blocked.cancel()
    check(processUntil { cancelled != nil } && cancelled == true, "停止后不能向失效会话创建新任务或死锁")
    check(DeviceScanner.hostRange(ip: UInt32.max, mask: UInt32.max).isEmpty, "/32 边界不溢出")
    check(DeviceScanner.isPrivateIPv4(0xAC10_0001) && !DeviceScanner.isPrivateIPv4(0xAC20_0001)
          && !DeviceScanner.isPrivateIPv4(0xCB00_7101), "避免在非私有网段自动发现")
}
