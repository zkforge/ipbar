import SwiftUI

/// The info block at the top of the status menu. Every row is one line of fixed height,
/// so the menu never has to resize while it is open.
@MainActor
struct InfoPanel: View {
    @ObservedObject var model: IPBarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().padding(.top, 10).padding(.bottom, 6)
            sectionTitle("分流")
            traceRow("Claude", model.claude, warnRestricted: true)
            traceRow("ChatGPT", model.chatGPT)
            domesticRow
            sectionTitle("泄露检测").padding(.top, 6)
            dnsRow
            webRTCRow
            ipv6Row
            tunRow
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .frame(width: 300, alignment: .leading)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(model.exitInfo.value.map { flag($0.country) } ?? "🌐").font(.system(size: 26))
            VStack(alignment: .leading, spacing: 3) {
                Text(headline)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(model.exitInfo.isFailure ? Color.red : Color.primary)
                HStack(spacing: 6) {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                    if let kind = model.metadata.value?.kind, kind != "未知" {
                        Text(kind == "住宅/普通" ? "住宅" : kind)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(kind == "机房" ? Color.orange : Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.primary.opacity(0.08)))
                    }
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if model.refreshing {
                ProgressView().controlSize(.small)
            } else if let last = model.lastUpdated {
                // Ticks once a minute from the last update, so the text never jumps per second.
                TimelineView(.periodic(from: last, by: 60)) { context in
                    let minutes = max(0, Int(context.date.timeIntervalSince(last)) / 60)
                    Text(minutes == 0 ? "刚刚更新" : minutes < 60 ? "\(minutes) 分钟前" : "\(minutes / 60) 小时前")
                }
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headline: String {
        switch model.exitInfo {
        case .success(let info): return info.ip
        case .loading: return "检查中…"
        case .failure: return "出口获取失败"
        }
    }

    private var subtitle: String {
        guard let info = model.exitInfo.value else { return " " }
        var parts = [Locale(identifier: "zh_CN").localizedString(forRegionCode: info.country) ?? info.country]
        if let org = info.org {
            // "AS10753 Level 3 Parent, LLC" -> "Level 3"
            var name = org.split(separator: " ").dropFirst(org.hasPrefix("AS") ? 1 : 0).joined(separator: " ")
            for suffix in [" Parent", ", LLC", ", Inc.", " Inc.", " LLC", " Ltd.", " Limited", " Co.", " Communications"] {
                name = name.replacingOccurrences(of: suffix, with: "")
            }
            parts.append(name)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Rows

    private func traceRow(_ title: String, _ state: CheckState<TraceInfo>, warnRestricted: Bool = false) -> some View {
        guard let trace = state.value else { return pendingRow(title, state.isFailure) }
        if warnRestricted && trace.restricted { return row(title, .bad, "受限地区", detail: trace.loc) }
        if trace.ip == model.exitInfo.value?.ip { return row(title, .good, "同出口", detail: "\(trace.colo) 节点") }
        return row(title, .warn, trace.ip, detail: trace.loc, mono: true)
    }

    private var domesticRow: some View {
        guard let info = model.domestic.value else { return pendingRow("国内直连", model.domestic.isFailure) }
        return row("国内直连", .good, info.data.ip, detail: info.data.location.last(where: { !$0.isEmpty }), mono: true)
    }

    private var dnsRow: some View {
        guard let info = model.dns.value else { return pendingRow("DNS", model.dns.isFailure) }
        let verdict = model.dnsVerdict
        let countries = Array(Set(info.servers.map(\.country))).sorted().joined(separator: "/")
        switch verdict.level {
        case .good: return row("DNS", .good, "未泄露", detail: countries)
        case .warning: return row("DNS", .warn, "可能泄露", detail: countries)
        case .unknown: return row("DNS", .neutral, "无法判断")
        }
    }

    private var webRTCRow: some View {
        let results = [model.googleSTUN, model.cloudflareSTUN]
        let mapped = results.compactMap { state -> String? in
            if case .success(.address(let ip)) = state { return ip }
            return nil
        }
        let exit = model.exitInfo.value?.ip
        if mapped.isEmpty && results.contains(where: \.isLoading) { return pendingRow("WebRTC", false) }
        if let exit, let leak = mapped.first(where: { $0 != exit }) { return row("WebRTC", .warn, leak, detail: "可能泄露", mono: true) }
        if !mapped.isEmpty { return row("WebRTC", .good, "同出口") }
        if results.allSatisfy({ $0.value == .timeout }) { return row("WebRTC", .good, "已阻断", detail: "UDP") }
        return row("WebRTC", .neutral, "检测失败")
    }

    private var ipv6Row: some View {
        switch model.ipv6 {
        case .success(.address(let address)): return row("IPv6", .warn, address, mono: true)
        case .success(.unavailable): return row("IPv6", .good, "无")
        case .failure: return pendingRow("IPv6", true)
        case .loading: return pendingRow("IPv6", false)
        }
    }

    private var tunRow: some View {
        guard let info = model.local.value else { return pendingRow("TUN 模式", model.local.isFailure) }
        if let tun = info.addresses.first(where: { $0.name.hasPrefix("utun") }) {
            return row("TUN 模式", .good, "已启用", detail: tun.name)
        }
        return row("TUN 模式", .neutral, "未启用")
    }

    // MARK: Building blocks

    private enum Tone { case good, warn, bad, neutral }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).frame(height: 20)
    }

    private func row(_ title: String, _ tone: Tone, _ value: String, detail: String? = nil, mono: Bool = false) -> AnyView {
        let color: Color = switch tone {
        case .good: .green
        case .warn: .orange
        case .bad: .red
        case .neutral: Color.secondary.opacity(0.5)
        }
        return AnyView(HStack(spacing: 8) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title)
            Spacer(minLength: 8)
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary) }
            Text(value)
                .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 13))
                .foregroundStyle(tone == .warn || tone == .bad ? color : Color.primary)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .frame(height: 24))
    }

    private func pendingRow(_ title: String, _ failed: Bool) -> AnyView {
        AnyView(HStack(spacing: 8) {
            Circle().fill(failed ? Color.red : Color.secondary.opacity(0.3)).frame(width: 6, height: 6)
            Text(title)
            Spacer(minLength: 8)
            Text(failed ? "失败" : "检查中…").foregroundStyle(.secondary)
        }
        .font(.system(size: 13))
        .frame(height: 24))
    }
}

/// "刷新" drawn as a custom menu row: clicking a view-backed menu item doesn't close the menu,
/// so the panel above stays visible and updates in place.
@MainActor
struct RefreshRow: View {
    @ObservedObject var model: IPBarModel
    @State private var hovered = false

    var body: some View {
        HStack {
            Text(model.refreshing ? "正在刷新…" : "刷新")
            Spacer()
            Text("⌘R").foregroundStyle(hovered ? Color.white.opacity(0.8) : Color.secondary.opacity(0.6))
        }
        .font(.system(size: 13))
        .foregroundStyle(hovered ? Color.white : Color.primary)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovered ? Color.accentColor : .clear))
        .padding(.horizontal, 5)
        .frame(width: 300)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { Task { await model.refresh() } }
    }
}
