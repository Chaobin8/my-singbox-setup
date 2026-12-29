# SB：Ubuntu 24.04 sing-box 一键部署

适用于一台只运行本项目的专用 Ubuntu 24.04 VPS。部署 VLESS + REALITY、Hysteria2、Caddy 订阅与规则集，并生成 SFA/SFW、FlClash、Shadowrocket 订阅。

仓库：<https://github.com/Chaobin8/my-singbox-setup>

## 一键安装 / 生成

首次安装并生成配置、订阅和规则集：

```bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/sb.sh -o /tmp/sb.sh && sudo bash /tmp/sb.sh install
```

安装完成后，`sudo sb links` 会显示三条带 token 的订阅地址。订阅地址由服务器 IP、端口和 token 动态生成，不能在 README 里写死。

GitHub raw 打不开时，把上面命令里的脚本地址换成：

```text
https://testingcf.jsdelivr.net/gh/Chaobin8/my-singbox-setup@main/sb.sh
```

## 端口

| 端口 | 协议 | 用途 |
|---|---|---|
| 22 | TCP | SSH，实际以 sshd 配置为准 |
| 443 | TCP | VLESS + REALITY |
| 8443 | UDP | Hysteria2 |
| 18080 | TCP | Caddy 订阅和规则集 |

脚本会自动关闭 UFW（如已安装），不再写入 UFW 端口规则；**端口由 AWS 安全组控制，需要你自己放行上述端口**。SSH 建议只允许自己的 IP。

新安装默认使用 Reality TCP 443。已经部署过且曾通过菜单修改过端口的 VPS 会在重新安装时保留现有端口；要恢复标准端口，可执行 `sudo sb client set reality-port 443`，并确保云安全组已放行 TCP 443。Hysteria2 新安装默认使用 UDP 8443。

## 常用命令

| 用途 | 命令 |
|---|---|
| 重新生成客户端配置（本地） | `sudo sb apply` |
| 查看订阅地址 | `sudo sb links` |
| 更新分流模式（刷新规则集） | `sudo sb rules refresh` |
| 从 GitHub 同步最新 sb.sh（可选） | `sudo sb sync` |
| 一键卸载 | `sudo sb uninstall` |
| 卸载不二次确认 | `sudo sb uninstall --yes` |
| 查看状态 | `sudo sb status` |
| 重启 sing-box 内核 | `sudo sb restart` |
| 诊断 | `sudo sb doctor` |
| 帮助 | `sudo sb help` |

`sudo sb links` 会显示包含 token 的订阅链接，不要公开分享。

`sudo sb` 打开 12 项菜单，菜单里的 **8) 更新分流模式**、**9) 重新生成客户端配置**、**10) 修改端口** 和 **11) 重启 sing-box 内核** 对应上面的功能。

**9) 重新生成客户端配置**只使用当前 VPS 已安装的 `sb.sh` 和 `/etc/sb/state.json`，重新生成并发布客户端配置，不连接 GitHub；token 和订阅地址不变，客户端刷新订阅即可。

更新分流模式只刷新 SFA 的 2 个 MetaCubeX 规则文件；FlClash 的 CN/GeoIP 数据由 App 内置规则提供。更新分流模式后，SFA 可能还需要刷新订阅或清理规则缓存，才会立刻拿到新规则。

**10) 修改端口**可以修改 Reality TCP、Hysteria2 UDP 和订阅 TCP 端口。修改后会立即重新生成并发布；修改订阅端口后，需要使用菜单 3 查看新的订阅链接。Reality 建议保持 TCP 443。新端口必须在 AWS/Lightsail 安全组放行；脚本只关闭 UFW，不修改云安全组。

**11) 重启 sing-box 内核**会先校验服务端配置，再重启 `sing-box.service`；不会修改端口或重新生成订阅，代理会短暂中断。

如果确实要更新 `sb.sh` 代码本身，先上传新版并运行 `install`，或者单独执行 `sudo sb sync`；`sync` 才会访问 GitHub。

## 订阅

- SFA/SFW：`sing-box.json`
- FlClash：`mihomo.yaml`
- Shadowrocket：`shadowrocket.txt`

SFA 使用 2 个 MetaCubeX 规则集（`geosite-cn`、`geoip-cn`），显式处理 Google/Telegram，启用 fake-IP、DNS 分流和 QUIC 拒绝。`✈️ Proxy` 默认选择 `♻️ 自动选择`，每 2 分钟测速一次；也可以手动固定 `hysteria2` 或 `reality`。

FlClash 只保留 `Proxy`、`Auto` 两组，规则按同一模式精简；`Proxy` 默认选择 `Auto`，自动组每 2 分钟测速一次。TUN 仍由 FlClash App 管理，DNS 已写入 `mihomo.yaml`。

分流继续以实时更新的 `geosite-cn` 为主要依据，不会为了使用 `geoip-cn` 而把所有未分类域名先交给国内 DNS 解析。脚本的 `extra_cn_direct_domains` 列表提供显式国内直连入口，默认包含 `cn`；如果发现政务、银行、学校或国内 CDN 域名被错误送往代理，可把对应后缀加入仓库中的该列表，再用新版脚本重新运行 `install`（或执行 `sudo sb sync`）发布。Google 和 Telegram 的显式代理规则排在它前面；`googleapis.cn`、`google.cn`、`google.com.cn`、`g.cn` 也加入 Google 列表，因此不会被 `.cn` 直连规则误放行。

SFA 的 DNS 乐观缓存最长返回过期结果的时间已从 72 小时缩短为 12 小时；FakeIP 映射仍由 `store_fakeip` 持久化。Telegram IP 段已与 Telegram 官方 CIDR 列表同步，旧的 `95.161.64.0/20` 已移除。

FlClash 客户端还需设置：

- DNS 覆写：保持为空，否则会覆盖订阅里的 DNS；
- DNS 劫持：开启，否则 TUN 不一定使用订阅 DNS；
- MTU：改为 `1360`（当前 App 的 9000 太大）；
- TCP 拥塞控制：有 `bbr` 就选 `bbr` 测试，没有就保持 `cubic`；
- IPv6：关闭。

FlClash 的 DNS 使用规则模式 fake-ip-filter：Google/Telegram 使用 fake-IP，`geosite-cn` 和 `.cn` 使用真实本地解析，其余继续 fake-IP；国内域名走本地 DNS，海外域名回退到经 `Proxy` 的 DoH。

自动选择按延迟选择节点，可能选到 Reality，不代表吞吐量永远最高。大文件下载如果实测 Hysteria2 更快，可以手动固定 Hysteria2。如果客户端之前缓存过 Hysteria2/Reality 的选择，仅更新订阅不会覆盖客户端保存的手动选择，请先手动点一次 `✈️ 自动选择`/`Auto`，或清除订阅缓存。

SFA 和 FlClash 都没有广告过滤，也没有 AI/YouTube/Netflix/Telegram 分组。固定某个 App 是否走 VPN，仍用 SFA 的 Per-App Proxy。

## 一键卸载

已经安装过时：

```bash
sudo sb uninstall
```

不需要二次确认：

```bash
sudo sb uninstall --yes
```

如果 `/usr/local/bin/sb` 还是旧版，可以直接从仓库运行新版卸载：

```bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/sb.sh -o /tmp/sb.sh && sudo bash /tmp/sb.sh uninstall
```

会删除本项目生成的服务、配置、订阅、规则集和脚本；如果安装前备份了原始 Caddyfile 或 `/etc/sing-box`，会恢复原配置。

不会卸载 apt 软件包，不会删除旧 UFW 规则，也不会重新开启 UFW；不会恢复 sysctl、时区设置。原始 sing-box systemd 服务没有备份，需要时请自行恢复。只适合专用 VPS。
