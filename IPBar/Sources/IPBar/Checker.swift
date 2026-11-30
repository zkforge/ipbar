import Foundation
import Darwin

// A failure belongs to its own source, so a failed geolocation service cannot
// hide an otherwise successful exit, trace, or UDP check.
enum CheckState<Value> {
    case loading
    case success(Value)
    case failure(String)

    var value: Value? {
        if case .success(let value) = self { return value }
        return nil
    }
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

struct ExitInfo: Decodable {
    let ip: String
    let city: String?
    let region: String?
    let country: String
    let org: String?
    let timezone: String?

    var location: String {
        let countryName = Locale(identifier: "zh_CN").localizedString(forRegionCode: country) ?? country
        return "\(flag(country)) " + [countryName, region, city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct IPMetadata: Decodable {
    let status: String
    let message: String?
    let query: String?
    let isp: String?
    let `as`: String?
    let asname: String?
    let proxy: Bool?
    let hosting: Bool?
    let mobile: Bool?
    let countryCode: String?

    var kind: String {
        guard let hosting, let mobile else { return "未知" }
        return hosting ? "机房" : mobile ? "移动网络" : "住宅/普通"
    }
}

struct TraceInfo {
    let ip: String
    let loc: String
    let colo: String
    let warp: String
    var restricted: Bool { ["CN", "HK", "MO", "RU", "IR", "KP", "CU", "SY", "BY"].contains(loc) }
}

struct DomesticInfo: Decodable {
    let ret: String
    let data: Address
    struct Address: Decodable {
        let ip: String
        let location: [String]
    }
}

struct DNSRecord: Decodable {
    let ip: String
    let country: String
    let country_name: String
    let asn: String
    let type: String

    enum CodingKeys: String, CodingKey { case ip, country, country_name, asn, type }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decode(String.self, forKey: .type)
        ip = try values.decodeIfPresent(String.self, forKey: .ip) ?? ""
        country = (try values.decodeIfPresent(String.self, forKey: .country) ?? "").uppercased()
        country_name = try values.decodeIfPresent(String.self, forKey: .country_name) ?? "未知"
        if let text = try? values.decode(String.self, forKey: .asn) {
            asn = text
        } else if let number = try? values.decode(Int.self, forKey: .asn) {
            asn = "AS\(number)"
        } else { asn = "未知 ASN" }
    }
}

struct DNSInfo {
    let servers: [DNSRecord]
    let observedExit: DNSRecord?
    let resolvedCount: Int
}

enum IPv6Info {
    case address(String)
    case unavailable(String)
}

struct LocalInfo {
    let addresses: [(name: String, ip: String)]
    var hasTUN: Bool { addresses.contains { $0.name.hasPrefix("utun") } }
}

func flag(_ country: String) -> String {
    let letters = Array(country.uppercased().unicodeScalars)
    guard letters.count == 2, letters.allSatisfy({ (65...90).contains($0.value) }) else { return "🌐" }
    return String(String.UnicodeScalarView(letters.compactMap { UnicodeScalar(127397 + $0.value) }))
}

func isIPAddress(_ value: String, family: Int32 = AF_UNSPEC) -> Bool {
    var v4 = in_addr()
    var v6 = in6_addr()
    return (family != AF_INET6 && inet_pton(AF_INET, value, &v4) == 1)
        || (family != AF_INET && inet_pton(AF_INET6, value, &v6) == 1)
}

struct Checker {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 8
        configuration.httpAdditionalHeaders = ["Cache-Control": "no-cache", "Accept": "application/json, text/plain, */*"]
        // Deliberately leave connectionProxyDictionary alone: use macOS proxies.
        return URLSession(configuration: configuration)
    }()

    func finish() {
        session.finishTasksAndInvalidate()
    }

    static func shortError(_ error: Error) -> String {
        if let error = error as? CheckError { return error.message }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return "请求超时"
            case .notConnectedToInternet: return "网络未连接"
            case .cannotFindHost, .dnsLookupFailed: return "域名解析失败"
            case .cannotConnectToHost: return "无法连接服务器"
            case .networkConnectionLost: return "连接中断"
            case .secureConnectionFailed, .serverCertificateUntrusted: return "TLS 连接失败"
            case .cancelled: return "请求已取消"
            default: return "网络错误 \(error.code.rawValue)"
            }
        }
        if error is DecodingError { return "数据格式不符" }
        return String(error.localizedDescription.prefix(100))
    }

    static func capture<T>(_ operation: () async throws -> T) async -> CheckState<T> {
        do { return .success(try await operation()) }
        catch { return .failure(shortError(error)) }
    }

    private func fetch(_ url: String) async throws -> Data {
        let (data, response) = try await session.data(from: URL(string: url)!)
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            throw CheckError(message: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return data
    }

    func exitInfo() async throws -> ExitInfo {
        let info = try JSONDecoder().decode(ExitInfo.self, from: await fetch("https://ipinfo.io/json"))
        guard isIPAddress(info.ip), info.country.count == 2 else { throw CheckError(message: "出口 IP 数据无效") }
        return info
    }

    func metadata() async throws -> IPMetadata {
        let info = try JSONDecoder().decode(IPMetadata.self, from: await fetch("http://ip-api.com/json/?fields=66846719"))
        guard info.status == "success" else { throw CheckError(message: info.message ?? "IP 分类查询失败") }
        guard let ip = info.query, isIPAddress(ip) else { throw CheckError(message: "分类数据缺少 IP") }
        return info
    }

    func trace(_ host: String) async throws -> TraceInfo {
        let text = String(decoding: try await fetch("https://\(host)/cdn-cgi/trace"), as: UTF8.self)
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { fields[String(pair[0])] = String(pair[1]).trimmingCharacters(in: .whitespaces) }
        }
        guard let ip = fields["ip"], isIPAddress(ip), let loc = fields["loc"], loc.count == 2,
              let colo = fields["colo"], !colo.isEmpty else { throw CheckError(message: "Trace 数据不完整") }
        return TraceInfo(ip: ip, loc: loc.uppercased(), colo: colo, warp: fields["warp"] ?? "未知")
    }

    func ipv6() async throws -> IPv6Info {
        let data: Data
        do { data = try await fetch("https://api6.ipify.org") }
        catch let error as URLError {
            return .unavailable(Self.shortError(error))
        }
        let ip = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isIPAddress(ip, family: AF_INET6) else { throw CheckError(message: "响应不是 IPv6 地址") }
        return .address(ip)
    }

    func domestic() async throws -> DomesticInfo {
        let info = try JSONDecoder().decode(DomesticInfo.self, from: await fetch("https://myip.ipip.net/json"))
        guard info.ret == "ok", isIPAddress(info.data.ip) else { throw CheckError(message: "国内 IP 数据无效") }
        return info
    }

    func dns() async throws -> DNSInfo {
        let id = String(decoding: try await fetch("https://bash.ws/id"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 64, id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else {
            throw CheckError(message: "DNS 测试编号无效")
        }
        let hosts = (1...5).map { "\($0).\(id).bash.ws" }
        // getaddrinfo always exercises the system resolver. HTTP probes also
        // exercise fake-ip/TUN routing, where an address lookup alone may never
        // reach bash.ws's authoritative DNS server. Both batches run together.
        async let resolved = Self.resolveSystem(hosts)
        await withTaskGroup(of: Void.self) { group in
            for host in hosts {
                group.addTask {
                    var request = URLRequest(url: URL(string: "http://\(host)/")!)
                    request.timeoutInterval = 4
                    _ = try? await session.data(for: request)
                }
            }
        }
        let resolvedCount = await resolved
        // Give the authoritative server a moment to aggregate the probe batch.
        try await Task.sleep(nanoseconds: 700_000_000)
        let records = try JSONDecoder().decode([DNSRecord].self, from: await fetch("https://bash.ws/dnsleak/test/\(id)?json"))
        var seen: Set<String> = []
        let servers = records.filter { $0.type == "dns" && seen.insert($0.ip).inserted }
        guard !servers.isEmpty else { throw CheckError(message: "未观测到 DNS 服务器，无法判断") }
        guard servers.allSatisfy({ isIPAddress($0.ip) }) else { throw CheckError(message: "DNS 服务器地址无效") }
        return DNSInfo(servers: servers, observedExit: records.first { $0.type == "ip" }, resolvedCount: resolvedCount)
    }

    static func resolveSystem(_ hosts: [String]) async -> Int {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "local.ipbar.resolver")
            var pending: CheckedContinuation<Int, Never>? = continuation
            var completed = 0
            var successful = 0
            for host in hosts {
                DispatchQueue.global(qos: .utility).async {
                    var hints = addrinfo()
                    hints.ai_family = AF_UNSPEC
                    hints.ai_socktype = SOCK_STREAM
                    var result: UnsafeMutablePointer<addrinfo>?
                    let status = getaddrinfo(host, nil, &hints, &result)
                    if let result { freeaddrinfo(result) }
                    queue.async {
                        completed += 1
                        if status == 0 { successful += 1 }
                        if completed == hosts.count {
                            pending?.resume(returning: successful)
                            pending = nil
                        }
                    }
                }
            }
            // getaddrinfo cannot be cancelled; bound our wait so a broken
            // resolver never holds the refresh/UI hostage.
            queue.asyncAfter(deadline: .now() + 6) {
                pending?.resume(returning: successful)
                pending = nil
            }
        }
    }

    static func local() throws -> LocalInfo {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { throw CheckError(message: "无法读取本机接口") }
        defer { freeifaddrs(head) }
        var addresses: [(name: String, ip: String)] = []
        var cursor = head
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let item = current.pointee
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append((String(cString: item.ifa_name), String(cString: buffer)))
            }
        }
        return LocalInfo(addresses: addresses.sorted { $0.name < $1.name })
    }
}
