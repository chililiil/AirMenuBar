import Darwin
import Foundation

struct DiscoveredSensorDevice: Equatable {
    let ip: String
    let name: String
    let model: String
    let co2: Int?
    let pm25: Int?

    var summaryLabel: String {
        var parts: [String] = [ip, name]
        if let co2 = co2 {
            parts.append("CO₂ \(co2) ppm")
        }
        if let pm25 = pm25 {
            parts.append("PM2.5 \(pm25)")
        }
        return parts.joined(separator: " · ")
    }
}

final class DeviceScanner {
    private let session: URLSession
    private let queue = DispatchQueue(label: "local.airmenubar.scanner", qos: .userInitiated)
    private let lock = NSLock()
    private var cancelled = false

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.2
        config.timeoutIntervalForResource = 2.0
        config.waitsForConnectivity = false
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        session.invalidateAndCancel()
    }

    func scan(
        targets: [String] = DeviceScanner.localCandidateIPs(),
        onProgress: @escaping (_ done: Int, _ total: Int) -> Void,
        completion: @escaping (_ devices: [DiscoveredSensorDevice], _ cancelled: Bool) -> Void
    ) {
        guard !targets.isEmpty else {
            DispatchQueue.main.async { completion([], false) }
            return
        }

        DispatchQueue.main.async {
            onProgress(0, targets.count)
        }

        queue.async { [weak self] in
            guard let self = self else { return }
            let group = DispatchGroup()
            let semaphore = DispatchSemaphore(value: 24)
            let resultLock = NSLock()
            var found: [DiscoveredSensorDevice] = []
            var done = 0
            let total = targets.count

            for ip in targets {
                semaphore.wait()
                self.lock.lock()
                let isCancelled = self.cancelled
                self.lock.unlock()
                if isCancelled {
                    // 这次 wait 没有启动任务，不能靠完成回调归还并发槽位。
                    semaphore.signal()
                    break
                }

                group.enter()
                self.probe(ip: ip) { device in
                    resultLock.lock()
                    done += 1
                    let currentDone = done
                    if let device = device {
                        found.append(device)
                    }
                    resultLock.unlock()

                    DispatchQueue.main.async {
                        onProgress(currentDone, total)
                    }
                    semaphore.signal()
                    group.leave()
                }
            }

            group.wait()

            self.lock.lock()
            let wasCancelled = self.cancelled
            self.lock.unlock()

            let sorted = found.sorted { $0.ip.compare($1.ip, options: .numeric) == .orderedAscending }
            DispatchQueue.main.async {
                completion(sorted, wasCancelled)
            }
        }
    }

    private func probe(ip: String, completion: @escaping (DiscoveredSensorDevice?) -> Void) {
        probeChain(ip: ip, endpoints: SensorEndpoint.allCases, index: 0, completion: completion)
    }

    private func probeChain(
        ip: String,
        endpoints: [SensorEndpoint],
        index: Int,
        completion: @escaping (DiscoveredSensorDevice?) -> Void
    ) {
        guard index < endpoints.count,
              let req = endpoints[index].buildRequest(host: ip) else {
            completion(nil)
            return
        }

        let endpoint = endpoints[index]
        // 初次和协议回退都必须在锁内确认会话仍有效，再创建任务。
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            completion(nil)
            return
        }
        let task = session.dataTask(with: req) { [weak self] data, response, error in
            guard error == nil, let http = response as? HTTPURLResponse else {
                completion(nil)
                return
            }

            if http.statusCode == 415 || http.statusCode == 404 || http.statusCode == 405 {
                if let self = self, index + 1 < endpoints.count {
                    self.probeChain(ip: ip, endpoints: endpoints, index: index + 1, completion: completion)
                } else {
                    completion(nil)
                }
                return
            }

            guard (200...299).contains(http.statusCode),
                  let data = data,
                  case .matched(let snap) = SensorParser.parse(
                    data: data,
                    endpoint: endpoint.rawValue,
                    host: ip
                  ) else {
                completion(nil)
                return
            }

            let device = DiscoveredSensorDevice(
                ip: ip,
                name: snap.deviceName ?? "Air Sensor",
                model: snap.hardwareModel ?? "未知型号",
                co2: snap.usableValue(for: .co2).flatMap { Int(exactly: $0.rounded()) },
                pm25: snap.usableValue(for: .pm25).flatMap { Int(exactly: $0.rounded()) }
            )
            completion(device)
        }
        lock.unlock()
        task.resume()
    }

    /// 枚举本机活跃 IPv4 网段（iPhone 热点 /28、安卓热点与家用路由器 /24；大于 /24 时收敛到本机所在 /24）
    static func localCandidateIPs() -> [String] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var candidates = Set<String>()
        var selfIPs = Set<String>()
        var ptr: UnsafeMutablePointer<ifaddrs>? = first

        while let current = ptr {
            let iface = current.pointee
            ptr = iface.ifa_next

            guard let addr = iface.ifa_addr,
                  let netmask = iface.ifa_netmask,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let flags = Int32(iface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) == 0 else { continue }

            let ipU32 = UInt32(bigEndian: addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            })
            let maskU32 = UInt32(bigEndian: netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            })

            let selfIP = formatIPv4(ipU32)
            guard isPrivateIPv4(ipU32) else { continue }
            selfIPs.insert(selfIP)

            for host in hostRange(ip: ipU32, mask: maskU32) {
                candidates.insert(formatIPv4(host))
            }
        }

        candidates.subtract(selfIPs)
        return candidates.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    // 自动发现仅限私有 IPv4 网段，避免从公网或点对点接口发出探测。
    static func isPrivateIPv4(_ ip: UInt32) -> Bool {
        (ip & 0xFF00_0000) == 0x0A00_0000 ||
        (ip & 0xFFF0_0000) == 0xAC10_0000 ||
        (ip & 0xFFFF_0000) == 0xC0A8_0000
    }

    static func hostRange(ip: UInt32, mask: UInt32) -> [UInt32] {
        let net = ip & mask
        let bcast = net | (~mask)
        guard bcast - net > 1 else { return [] }

        let totalHosts = bcast - net - 1
        let startIP: UInt32
        let endIP: UInt32
        if totalHosts > 254 {
            let slash24 = ip & 0xFFFF_FF00
            startIP = slash24 + 1
            endIP = slash24 + 254
        } else {
            startIP = net + 1
            endIP = bcast - 1
        }
        return Array(startIP...endIP)
    }

    static func formatIPv4(_ value: UInt32) -> String {
        "\((value >> 24) & 0xFF).\((value >> 16) & 0xFF).\((value >> 8) & 0xFF).\(value & 0xFF)"
    }
}
