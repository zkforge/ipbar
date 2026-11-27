# IPBar

macOS 菜单栏小工具：随时查看代理/VPN 之后的出口 IP，以及 DNS / UDP(WebRTC) 是否泄露。

## 显示内容
- 出口 IP、位置、ASN/ISP、IP 类型（ipinfo.io + ip-api.com）
- Claude / ChatGPT 出口（`/cdn-cgi/trace`：IP、地区、Cloudflare 节点；受限地区标红）
- IPv6、国内直连 IP（myip.ipip.net）
- DNS 泄露（bash.ws：DNS 服务器国家与出口国家对比）
- UDP / WebRTC 泄露（STUN 到 Google、Cloudflare：映射 IP 与出口对比）
- 本机网卡地址，以及是否有 utun（TUN 模式）

## 刷新
启动时刷新；按间隔自动刷新（默认 30 秒，可选关/15s/30s/60s/5min）；网络变化时立即刷新；打开面板时如果上次刷新超过 10 秒也会刷新；⌘R 或按钮手动刷新。点 IP 即可复制。

## 构建
```bash
./build.sh          # 生成 IPBar.app
open IPBar.app
IPBar.app/Contents/MacOS/IPBar --check   # 命令行跑一次全部检查
```

## 图标
`icon/make-icon.swift` 画出 `icon/AppIcon.png`，再用 `sips` + `iconutil` 打包成 `icon/AppIcon.icns`；`build.sh` 直接使用打包好的 `AppIcon.icns`。
