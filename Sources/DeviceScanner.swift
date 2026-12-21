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

    init() {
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
        onProgress: @escaping (_ done: Int, _ total: Int) -> Void,
        completion: @escaping (_ devices: [DiscoveredSensorDevice], _ cancelled: Bool) -> Void
    ) {
        let targets = Self.localCandidateIPs()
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
                self.lock.lock()
                let isCancelled = self.cancelled
                self.lock.unlock()
                if isCancelled { break }

                semaphore.wait()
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
        let candidates: [SensorEndpoint] = [.commandPost, .commandPostMsgPack, .commandPostXMsgPack]
        probeChain(ip: ip, endpoints: candidates, index: 0, completion: completion)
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
                model: snap.hardwareModel ?? "BRY88AX151K",
                co2: snap.usableValue(for: .co2).map { Int($0.rounded()) },
                pm25: snap.usableValue(for: .pm25).map { Int($0.rounded()) }
            )
            completion(device)
        }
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
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }

            let ipU32 = UInt32(bigEndian: addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            })
            let maskU32 = UInt32(bigEndian: netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            })

            let selfIP = formatIPv4(ipU32)
            if selfIP.hasPrefix("127.") || selfIP.hasPrefix("169.254.") { continue }
            selfIPs.insert(selfIP)

            for host in hostRange(ip: ipU32, mask: maskU32) {
                candidates.insert(formatIPv4(host))
            }
        }

        candidates.subtract(selfIPs)
        return candidates.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    static func hostRange(ip: UInt32, mask: UInt32) -> [UInt32] {
        let net = ip & mask
        let bcast = net | (~mask)
        guard bcast > net + 1 else { return [] }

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
