import AppKit
import Combine
import ServiceManagement
import SwiftUI

@main
struct IPBarEntry {
    @MainActor
    static func main() async {
        if CommandLine.arguments.contains("--check") {
            let model = IPBarModel()
            await model.refresh()
            print(model.report)
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// A native status item with an NSMenu: a SwiftUI info panel on top, standard menu items below.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = IPBarModel()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var observation: AnyCancellable?
    private let defaults = UserDefaults.standard
    private let intervals = [(0, "关闭"), (15, "每 15 秒"), (30, "每 30 秒"), (60, "每 60 秒"), (300, "每 5 分钟")]

    private var interval: Int {
        get { defaults.object(forKey: "refreshInterval") as? Int ?? 30 }
        set { defaults.set(newValue, forKey: "refreshInterval"); model.configureTimer(newValue) }
    }
    private var showIP: Bool {
        get { defaults.bool(forKey: "showIPInBar") }
        set { defaults.set(newValue, forKey: "showIPInBar"); updateTitle() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        observation = model.objectWillChange.sink { [weak self] _ in
            // objectWillChange fires before the value lands; read it on the next turn.
            DispatchQueue.main.async { self?.updateTitle() }
        }
        updateTitle()
        model.start(interval: interval)
    }

    private func updateTitle() {
        statusItem.button?.title = model.barLabel(showIP: showIP)
    }

    // Rebuild on every open so checkmarks and the details submenu are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let panel = NSMenuItem()
        let host = NSHostingView(rootView: InfoPanel(model: model))
        host.frame.size = host.fittingSize
        panel.view = host
        menu.addItem(panel)
        menu.addItem(.separator())

        let copy = item("复制 IP 地址", #selector(copyIP), key: "c")
        copy.isEnabled = model.exitInfo.value != nil
        menu.addItem(copy)
        // Clicking happens via the header button; this hidden item only keeps ⌘R working.
        let refresh = item("刷新", #selector(refresh), key: "r")
        refresh.isHidden = true
        refresh.allowsKeyEquivalentWhenHidden = true
        menu.addItem(refresh)
        menu.addItem(detailsItem())

        // Toggles live in a submenu: a checkmark at the top level would make AppKit
        // indent every item and break alignment with the info panel.
        let settings = NSMenuItem(title: "设置", action: nil, keyEquivalent: "")
        let settingsMenu = NSMenu()
        let auto = NSMenuItem(title: "自动刷新", action: nil, keyEquivalent: "")
        auto.submenu = NSMenu()
        for (seconds, title) in intervals {
            let option = item(title, #selector(setInterval(_:)))
            option.tag = seconds
            option.state = seconds == interval ? .on : .off
            auto.submenu?.addItem(option)
        }
        settingsMenu.addItem(auto)
        let showIPItem = item("在菜单栏显示 IP", #selector(toggleShowIP))
        showIPItem.state = showIP ? .on : .off
        settingsMenu.addItem(showIPItem)
        model.updateLoginStatus()
        let login = item(model.loginNeedsApproval ? "开机启动（需在系统设置中允许）" : "开机启动", #selector(toggleLogin))
        login.state = model.loginEnabled ? .on : .off
        settingsMenu.addItem(login)
        settings.submenu = settingsMenu
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(item("退出", #selector(quit), key: "q"))
    }

    func menuWillOpen(_ menu: NSMenu) {
        model.popoverOpened()
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// Everything the compact panel leaves out, as plain read-only lines.
    private func detailsItem() -> NSMenuItem {
        let details = NSMenuItem(title: "详细信息", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        func section(_ title: String, _ lines: [String]) {
            if sub.items.count > 0 { sub.addItem(.separator()) }
            sub.addItem(NSMenuItem.sectionHeader(title: title))
            for line in lines {
                let row = item(line, #selector(copyLine(_:)))
                row.representedObject = line
                sub.addItem(row)
            }
        }
        if let exit = model.exitInfo.value {
            var lines = [exit.ip, exit.location]
            if let org = exit.org { lines.append(org) }
            if let meta = model.metadata.value {
                if let isp = meta.isp { lines.append("ISP：\(isp)") }
                lines.append("类型：\(meta.kind)")
            }
            section("出口", lines)
        }
        for (title, state) in [("Claude", model.claude), ("ChatGPT", model.chatGPT)] {
            if let trace = state.value {
                section(title, [trace.ip, "地区 \(trace.loc) · Cloudflare 节点 \(trace.colo)" + (trace.warp == "off" ? "" : " · WARP \(trace.warp)")])
            }
        }
        if let domestic = model.domestic.value {
            section("国内直连", [domestic.data.ip, domestic.data.location.joined(separator: " · ")])
        }
        if let dns = model.dns.value {
            section("DNS 服务器", dns.servers.map { "\($0.ip)  \($0.country)  \($0.asn)" })
        }
        let stun = [("Google", model.googleSTUN), ("Cloudflare", model.cloudflareSTUN)].map { name, state -> String in
            switch state {
            case .success(.address(let ip)): return "\(name)：\(ip)"
            case .success(.timeout): return "\(name)：UDP 无响应"
            case .failure(let error): return "\(name)：失败 \(error)"
            case .loading: return "\(name)：检查中…"
            }
        }
        section("WebRTC / STUN", stun)
        if let local = model.local.value {
            section("本机网卡", local.addresses.map { "\($0.name)  \($0.ip)" })
        }
        details.submenu = sub
        return details
    }

    @objc private func copyIP() {
        guard let ip = model.exitInfo.value?.ip else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
    }

    @objc private func copyLine(_ sender: NSMenuItem) {
        guard let line = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
    }

    @objc private func refresh() { Task { await model.refresh() } }
    @objc private func setInterval(_ sender: NSMenuItem) { interval = sender.tag }
    @objc private func toggleShowIP() { showIP.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleLogin() {
        if model.loginNeedsApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            model.setLoginEnabled(!model.loginEnabled)
        }
    }
}
