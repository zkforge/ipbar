import SwiftUI
import Network
import ServiceManagement

struct Verdict {
    enum Level { case good, warning, unknown }
    let level: Level
    let text: String
    var isWarning: Bool { level == .warning }
}

enum CheckUpdate {
    case exit(CheckState<ExitInfo>)
    case metadata(CheckState<IPMetadata>)
    case claude(CheckState<TraceInfo>)
    case chatGPT(CheckState<TraceInfo>)
    case ipv6(CheckState<IPv6Info>)
    case domestic(CheckState<DomesticInfo>)
    case dns(CheckState<DNSInfo>)
    case googleSTUN(CheckState<STUNResult>)
    case cloudflareSTUN(CheckState<STUNResult>)
    case local(CheckState<LocalInfo>)
}

@MainActor
final class IPBarModel: ObservableObject {
    @Published var exitInfo: CheckState<ExitInfo> = .loading
    @Published var metadata: CheckState<IPMetadata> = .loading
    @Published var claude: CheckState<TraceInfo> = .loading
    @Published var chatGPT: CheckState<TraceInfo> = .loading
    @Published var ipv6: CheckState<IPv6Info> = .loading
    @Published var domestic: CheckState<DomesticInfo> = .loading
    @Published var dns: CheckState<DNSInfo> = .loading
    @Published var googleSTUN: CheckState<STUNResult> = .loading
    @Published var cloudflareSTUN: CheckState<STUNResult> = .loading
    @Published var local: CheckState<LocalInfo> = .loading
    @Published var refreshing = false
    @Published var lastUpdated: Date?
    @Published var loginEnabled = false
    @Published var loginNeedsApproval = false
    @Published var loginError: String?
    @Published private var lastExit: ExitInfo?

    private let monitor = NWPathMonitor()
    private var debounce: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var pendingNetworkRefresh = false
    private var started = false
    private var hasSeenInitialPath = false

    func start(interval: Int) {
        guard !started else { return }
        started = true
        updateLoginStatus()
        configureTimer(interval)
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.hasSeenInitialPath {
                    self.hasSeenInitialPath = true
                    return // The launch refresh already covers the initial path.
                }
                self.debounce?.cancel()
                self.debounce = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 1_500_000_000) }
                    catch { return }
                    guard let self else { return }
                    if self.refreshing { self.pendingNetworkRefresh = true }
                    else { await self.refresh() }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "local.ipbar.path"))
        Task { await refresh() }
    }

    func configureTimer(_ seconds: Int) {
        timer?.cancel()
        guard [15, 30, 60, 300].contains(seconds) else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000) }
                catch { return }
                guard let self else { return }
                await self.refresh()
            }
        }
    }

    func popoverOpened() {
        updateLoginStatus()
        if lastUpdated.map({ Date().timeIntervalSince($0) > 10 }) ?? true {
            Task { await refresh() }
        }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        // A new session makes each refresh open connections on the current route.
        let checker = Checker()
        defer { checker.finish() }
        // Keep previous results on screen until each new one arrives.
        await withTaskGroup(of: CheckUpdate.self) { group in
            group.addTask { .exit(await Checker.capture { try await checker.exitInfo() }) }
            group.addTask { .metadata(await Checker.capture { try await checker.metadata() }) }
            group.addTask { .claude(await Checker.capture { try await checker.trace("claude.ai") }) }
            group.addTask { .chatGPT(await Checker.capture { try await checker.trace("chatgpt.com") }) }
            group.addTask { .ipv6(await Checker.capture { try await checker.ipv6() }) }
            group.addTask { .domestic(await Checker.capture { try await checker.domestic() }) }
            group.addTask { .dns(await Checker.capture { try await checker.dns() }) }
            group.addTask { .googleSTUN(await Checker.capture { try await STUNQuery(host: "stun.l.google.com", port: 19302).run() }) }
            group.addTask { .cloudflareSTUN(await Checker.capture { try await STUNQuery(host: "stun.cloudflare.com", port: 3478).run() }) }
            group.addTask { .local(await Checker.capture { try Checker.local() }) }
            for await update in group {
                switch update {
                case .exit(let value):
                    exitInfo = value
                    if let value = value.value { lastExit = value }
                case .metadata(let value): metadata = value
                case .claude(let value): claude = value
                case .chatGPT(let value): chatGPT = value
                case .ipv6(let value): ipv6 = value
                case .domestic(let value): domestic = value
                case .dns(let value): dns = value
                case .googleSTUN(let value): googleSTUN = value
                case .cloudflareSTUN(let value): cloudflareSTUN = value
                case .local(let value): local = value
                }
            }
        }
        lastUpdated = Date()
        refreshing = false
        if pendingNetworkRefresh {
            pendingNetworkRefresh = false
            Task { await refresh() }
        }
    }

    var dnsVerdict: Verdict {
        guard let dns = dns.value else { return Verdict(level: .unknown, text: "等待 DNS 检查") }
        let exitCountry = exitInfo.value?.country.uppercased() ?? dns.observedExit?.country
        let countries = dns.servers.map(\.country)
        if countries.contains("CN") {
            return Verdict(level: .warning, text: "⚠️ 可能泄露：检测到中国 DNS 服务器")
        }
        guard let exitCountry, exitCountry.count == 2 else {
            return Verdict(level: .unknown, text: "无法判断：出口国家未知")
        }
        let different = Set(countries.filter { $0.count == 2 && $0 != exitCountry }).sorted()
        if exitCountry != "CN", !different.isEmpty {
            return Verdict(level: .warning, text: "⚠️ 可能泄露：DNS 位于 \(different.joined(separator: "/"))，出口为 \(exitCountry)")
        }
        if countries.contains(where: { $0.count != 2 }) {
            return Verdict(level: .unknown, text: "无法完整判断：部分 DNS 国家未知")
        }
        return Verdict(level: .good, text: "✅ 未泄露（按 DNS 国家判断）")
    }

    func udpVerdict(_ result: STUNResult) -> Verdict {
        switch result {
        case .timeout:
            return Verdict(level: .unknown, text: "UDP 未响应（可能被阻断，本次未测到泄露）")
        case .address(let ip):
            guard let exit = exitInfo.value?.ip else { return Verdict(level: .unknown, text: "已测到 UDP 地址；出口未知，无法比较") }
            if ip == exit { return Verdict(level: .good, text: "✅ 与出口一致") }
            return Verdict(level: .warning, text: "⚠️ UDP 未走同一出口，浏览器 WebRTC 可能泄露真实 IP")
        }
    }

    func traceVerdict(_ trace: TraceInfo) -> Verdict {
        guard let exit = exitInfo.value?.ip else { return Verdict(level: .unknown, text: "出口未知，无法比较") }
        return trace.ip == exit
            ? Verdict(level: .good, text: "与出口一致")
            : Verdict(level: .warning, text: "与出口不同（可能为分流）")
    }

    var hasLeak: Bool {
        dnsVerdict.isWarning || [googleSTUN.value, cloudflareSTUN.value].compactMap { $0 }.contains { udpVerdict($0).isWarning }
    }

    func barLabel(showIP: Bool) -> String {
        guard let exit = exitInfo.value ?? lastExit else {
            return exitInfo.isLoading ? "…" : "⚠️ IPBar"
        }
        let failed: Bool
        if case .failure = exitInfo { failed = true } else { failed = false }
        return (hasLeak || failed ? "⚠️ " : "") + "\(flag(exit.country)) \(exit.country)" + (showIP ? " \(exit.ip)" : "")
    }

    func updateLoginStatus() {
        let status = SMAppService.mainApp.status
        loginEnabled = status == .enabled || status == .requiresApproval
        loginNeedsApproval = status == .requiresApproval
    }

    func setLoginEnabled(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { loginError = "开机启动设置失败：\(Checker.shortError(error))" }
        updateLoginStatus()
    }

    var report: String {
        var lines = ["IPBar 网络检查", "更新时间：\(lastUpdated?.formatted(date: .numeric, time: .standard) ?? "未完成")"]
        func append<T>(_ title: String, _ state: CheckState<T>, _ format: (T) -> [String]) {
            lines.append("\n【\(title)】")
            switch state {
            case .loading: lines.append("检查中…")
            case .failure(let error): lines.append("失败：\(error)")
            case .success(let value): lines.append(contentsOf: format(value))
            }
        }
        append("出口 IP · ipinfo.io", exitInfo) {
            ["IP：\($0.ip)", "位置：\($0.location)", "ASN/组织：\($0.org ?? "未知")", "时区：\($0.timezone ?? "未知")"]
        }
        append("IP 分类 · ip-api.com", metadata) {
            ["查询 IP：\($0.query ?? "未知")\($0.query == exitInfo.value?.ip ? "（与主出口一致）" : "（主出口不同或未知，分类仅适用于此 IP）")",
             "国家：\($0.countryCode ?? "未知")", "ASN：\($0.as ?? "未知")", "AS 名称：\($0.asname ?? "未知")",
             "ISP：\($0.isp ?? "未知")", "IP 类型：\($0.kind)", "代理标记：\($0.proxy.map { $0 ? "是" : "否" } ?? "未知")"]
        }
        for (title, result) in [("Claude 出口", claude), ("ChatGPT 出口", chatGPT)] {
            append(title, result) { trace in
                var text = ["IP：\(trace.ip)", "地区：\(trace.loc) · Cloudflare 节点：\(trace.colo) · WARP：\(trace.warp)", traceVerdict(trace).text]
                if title == "Claude 出口", trace.restricted { text.append("🔴 警告：Claude 出口位于受限地区（\(trace.loc)）") }
                return text
            }
        }
        append("IPv6", ipv6) {
            switch $0 {
            case .address(let ip): return [ip, "IPv6 存在时可能绕过代理；本检查使用系统代理路径，不能证明浏览器是否绕过。"]
            case .unavailable(let error): return ["无 IPv6（本次未测到）：\(error)"]
            }
        }
        append("国内直连 IP", domestic) { ["IP：\($0.data.ip)", $0.data.location.joined(separator: " · "), "国内站点看到的 IP（按当前分流规则）"] }
        append("DNS 泄露", dns) { info in
            ["系统解析成功：\(info.resolvedCount)/5", "bash.ws 观察出口：\(info.observedExit?.ip ?? "未知") / \(info.observedExit?.country ?? "未知")"]
            + info.servers.map { "\($0.ip) · \($0.country) / \($0.country_name) · \($0.asn)" }
            + [dnsVerdict.text, "系统解析 + HTTP 探针；fake-ip 时可能包含代理侧 DNS。国家差异仅作提示。"]
        }
        for (title, result) in [("UDP · Google :19302", googleSTUN), ("UDP · Cloudflare :3478", cloudflareSTUN)] {
            append(title, result) { result in
                var text: [String] = []
                if case .address(let ip) = result { text.append("映射 IP：\(ip)") }
                text.append(udpVerdict(result).text)
                return text
            }
        }
        lines.append("浏览器 WebRTC 还取决于浏览器设置；STUN 超时不能保证所有 UDP 都被阻断。")
        append("本机", local) { info in
            info.addresses.map { "\($0.name)：\($0.ip)" } + [info.hasTUN ? "VPN/TUN 已启用（utun IPv4）" : "未发现带 IPv4 的 utun 接口"]
        }
        return lines.joined(separator: "\n")
    }
}
