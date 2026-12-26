# SB：Ubuntu 24.04 单机 sing-box 一键部署

`sb.sh` 面向一台只有公网 IPv4 的 Ubuntu 24.04 LTS VPS（root + systemd）。它部署 sing-box 1.14.11 服务端，同时生成 sing-box、FlClash 和 Shadowrocket 三类客户端配置，由 Caddy 在指定 HTTP 端口提供订阅和客户端规则集。

项目不购买域名，不使用公开管理面板，不修改 SSH 配置，不操作云安全组。`sb.sh` 会安装为 `/usr/local/bin/sb`。

## 项目功能与边界

部署后会同时启用：

| 服务 | 协议与用途 | 默认端口 |
|---|---|---:|
| sing-box | VLESS + REALITY + `xtls-rprx-vision` | TCP 443 |
| sing-box | Hysteria2，自签证书并使用固定值校验 | UDP 8443 |
| Caddy | 纯 HTTP 订阅与规则集文件服务 | TCP 18080 |

生成的订阅为：

- `sing-box.json`：供 SFA（Android）和 SFW（Windows）导入；默认模式为 `Rule`。
- `mihomo.yaml`：供 FlClash 导入；默认 `mode: rule`。
- `shadowrocket.txt`：只含一条 VLESS + REALITY 节点的 base64 订阅，不含 Hysteria2。

固定组件来源：

- sing-box 固定为官方 SagerNet 1.14.11 发布包，amd64 与 arm64 均校验 SHA256。
- Caddy、jq、Python、PyYAML、UFW 等来自 Ubuntu 24.04 软件源。
- 规则集由 VPS 从 MetaCubeX 下载并托管：
  - 下载源优先 `testingcf.jsdelivr.net`，失败时回退 `raw.githubusercontent.com`。
  - 下载并校验 `.srs` 后保存在 `/var/lib/sb/rules`。
  - 客户端订阅中的规则集 URL 指向本机 `http://<公网IP>:<订阅端口>/rules/<tag>.srs`，不再直接访问 jsDelivr。
  - 规则集（2 个）：`geosite-cn`、`geoip-cn`。
  - `geosite-cn` / `geoip-cn` 使用 MetaCubeX 大列表（约 10 万条域名后缀），避免 SagerNet 版本里 Google CDN 正则把 Google Play 误判为直连；显式 Google/Telegram 域名规则放在 CN 规则之前。
  - 规则集带来源版本标记；旧服务器上已有旧的 `geosite-cn` / `geoip-cn` 时，更新脚本会自动判定需要重新下载，不会继续使用旧 SagerNet 数据。
  - `sb-rules.timer` 每天自动刷新，也可执行 `sudo sb rules refresh`。

服务端不部署 TUN、公共 API、CDN、WebSocket、mux 或 HTTP 伪装；SFA/SFW 客户端分流模板参考成熟多协议配置移植了规则模式，显式处理 Google/Telegram、采用 MetaCubeX 大 CN 列表、fake-IP 和 QUIC 拒绝，包含仅监听 `127.0.0.1:9090` 的本地 API。FlClash YAML 仍不写 DNS/TUN，由 App 管理。Hysteria2 使用 sing-box 生成的 RSA/ECDSA 自签证书，不使用 Ed25519 证书。

## 环境要求

- Ubuntu 24.04 LTS。
- `amd64` 或 `arm64`。
- root 权限。
- 正常运行的系统与 systemd。
- 节点至少有可用的公网 IPv4。脚本仅配置 IPv4，并关闭系统 IPv6。
- 到 GitHub、Ubuntu 软件源、AWS IMDS 或公网 IPv4 查询服务所需的出站网络。
- AWS 安全组由你手动配置，脚本不会调用 AWS API，也不会保存 AWS 密钥。

支持以下安装环境变量：

| 变量 | 作用 |
|---|---|
| `SB_PUBLIC_IP=203.0.113.10` | 直接指定公网 IPv4，跳过 IMDS 和查询服务 |
| `SB_TARGET=www.microsoft.com` | 指定 REALITY 握手目标站 |
| `SB_HY2_SNI=www.apple.com` | 指定 Hysteria2 自签证书的 SNI |
| `SB_FORCE=1` | 跳过显式指定目标站的 TLS 1.3 + ALPN h2 连通测试；仅在明确知道结果时使用 |

公网 IP 的获取顺序是：`SB_PUBLIC_IP`、AWS IMDSv2、公网 IPv4 查询服务。查询结果必须是公网 IPv4；全部失败时安装会中止，不会写出带错误 IP 的订阅。

未设置 `SB_TARGET` 时，安装依次测试 `www.microsoft.com`、`www.apple.com`、`www.amazon.com`、`www.cloudflare.com`、`dl.google.com`、`www.bing.com`，选择第一个实际支持 TLS 1.3 且协商出 ALPN h2 的站点。

## AWS 安全组端口

在能访问 VPS 前，AWS 安全组至少应放行以下入站规则。最终端口以 `sb links` 和 `sb client show` 为准。

| 协议 | 默认端口 | 来源建议 | 用途 |
|---|---:|---|---|
| TCP | 22，以及 `sshd -T` 列出的其他 SSH 端口 | 仅你的管理 IP | SSH 管理 |
| TCP | 443 | 客户端使用的网络 | VLESS + REALITY |
| UDP | 8443 | 客户端使用的网络 | Hysteria2 |
| TCP | 18080 | 客户端使用的网络 | Caddy HTTP 订阅与规则集 |

脚本还会允许当前 `SSH_CONNECTION` 中的服务器端口。AWS 安全组必须另行放行：UFW 和 AWS 安全组是两道独立过滤，脚本不能替你修改安全组。

## 一键安装

把 `sb.sh` 上传到一台**一次性、非生产** Ubuntu 24.04 VPS，在该文件所在目录执行：

```bash
sudo bash sb.sh install
```

不要在普通 Windows 或 macOS 主系统上运行安装命令。完整安装会安装 apt 包、改时区、改 sysctl、写 UFW 规则、安装 systemd 服务并启动监听端口。

安装流程包括：

1. 检查 Ubuntu 24.04、root、systemd 和架构。
2. 在 apt 或任何 SB 写配置之前，一次性备份机器原有的 `/etc/caddy/Caddyfile` 与整个 `/etc/sing-box`；即使两者原本不存在，也会记录一份“不存在”的清单。
3. 安装 `curl ca-certificates jq ufw caddy openssl tar gzip python3 python3-yaml iproute2`。
4. 下载并校验官方 sing-box 1.14.11，安装到 `/usr/local/bin/sing-box`。
5. 设置 `Asia/Shanghai`，开启 systemd NTP。
6. 启用 `fq` 与 BBR，持久关闭 `all/default/lo` 的 IPv6。
7. 先追加 SSH 的 UFW 允许规则，再追加三个 SB 服务端口；不重置现有 UFW 规则。
8. 初始化凭据、REALITY 密钥、Hysteria2 证书和状态文件。
9. 安装并启用 sing-box systemd 服务。
10. 校验并发布服务端、客户端、Caddy 与订阅文件；VPS 下载并校验规则集到 `/var/lib/sb/rules`，检查两个服务和本地 HTTP URL。
11. 写入并启用 `sb-rules.timer`，每天自动刷新客户端规则集。
12. 把脚本自身安装到 `/usr/local/bin/sb`。

安装可安全重跑。已有 `state.json` 时会保留现有凭据；已有成功发布版本时会走快照发布流程。首次发布失败不会写出 `applied-state.json`，脚本会保留 `state.json` 并明确失败；修复环境后重新运行同一条 `install` 命令即可恢复。

安装成功后的输出含三条带 token 的真实订阅链接。不要粘贴到工单、聊天群或公开日志中。

## 管理与 8 项菜单

直接运行：

```bash
sudo sb
```

菜单固定提供 8 项功能：

1. 状态。
2. 服务端配置展示；UUID、密码、short_id、private key 均隐藏。
3. 三条订阅链接。
4. 发布与回滚。
5. 目标站测试。
6. 凭据与安全：明确查看凭据，以及轮换 token、UUID、Hysteria2 密码和证书。
7. 日志与诊断。
8. 帮助。

查看真实凭据需要显式执行 `sudo sb creds` 或在菜单选择“查看凭据”。普通状态、错误信息和 systemd 日志不会主动输出这些值。Shell 不会开启 `set -x`，随机凭据也不会放在命令行参数中交给 `sed` 或 `jq`。

## 三条客户端订阅的导入

先运行：

```bash
sudo sb links
```

得到三条地址。链接中的 token 是访问凭据；点号、换行或聊天软件自动改写链接都可能使导入失败。

### SFA / SFW：`sing-box.json`

在 sing-box 官方客户端中通过远程订阅 URL 导入，也可以从受信设备下载后作为本地配置导入。配置包含：

- VLESS + REALITY + Vision，使用 XUDP 和目标站指定的 SNI。
- Hysteria2，使用公网 IP、默认 `www.apple.com` SNI 和 `certificate_public_key_sha256` 固定值。
- 采用移植后的 SFA sing-box 规则模式：
  - `♻️ 自动选择`：在 `reality`、`hysteria2` 之间 URL-test。
  - `✈️ Proxy` 选择器只包含自动选择和两个节点，不包含直连，避免显式代理规则误走直连。
- TUN 使用 IPv4 地址 `172.19.0.1/30`、`auto_route`、`strict_route` 和平台 HTTP 代理；另监听本地 `127.0.0.1:7890` mixed 入站。SFA 文档说明其不实现 `strict_route`，该字段会被忽略。
- DNS 使用 `dns-cn`（UDP `223.5.5.5`）、经 `✈️ Proxy` 的 `dns-proxy`（`8.8.8.8` HTTPS）和 fake-IP；Google/Telegram 的 A/AAAA 走 fake-IP，本地/内网域名走 `dns-cn`。
- 路由顺序：模式分流/私网/服务器 IP/NTP → Google QUIC 拒绝 → Google 显式代理 → Telegram 显式代理与 IP 段 → CN 域名/CN IP 直连 → 非 CN QUIC 拒绝 → `✈️ Proxy`。
- 2 个 rule-set 的 URL 指向 VPS 的 `http://<公网IP>:<订阅端口>/rules/<tag>.srs`；SFA 从 VPS 下载并缓存，不再直接访问 jsDelivr。
- `geosite-cn` / `geoip-cn` 采用 MetaCubeX 大列表；显式 Google/Telegram 规则放在 CN 之前，避免 `googleapis.cn` 等域名被 MetaCubeX 大列表误判为直连；QUIC 拒绝、Telegram IP 段和 `dns-cn`/`dns-proxy` 分流均按参考配置移植。
- 移除了客户端 `ntp` 段，避免直连 `time.apple.com` 的 UDP 123 超时日志。
- 本地 Clash API 监听 `127.0.0.1:9090`，没有对公网开放。

默认使用 `Rule`。导入后 SFA/SFW 的模式卡片应包含 `Rule`、`Global`、`Direct`，默认卡片为 `Rule`：

- `Rule`：Google/Telegram 规则显式走代理，CN 域名/CN IP 直连，其余非 CN 走 `✈️ Proxy`。
- `Global`：路由到 `✈️ Proxy`。
- `Direct`：直连。

> 这份订阅仍然按“每条连接的域名/IP”分流。要固定某个 App 是否走 VPN，请使用 SFA 的 Per-App Proxy；它是 SFA 客户端层的应用开关，不是本订阅的一部分。Play 商店版 SFA 的 Per-App Proxy 可能要求 Shizuku 或 Root。

配置中有本地 `clash_api.default_mode` 和 `external_controller`（`127.0.0.1:9090`），不会监听公网 API。客户端自身的本地 Clash API 可通过 `GET /configs` 查看 `mode` 和 `mode-list`。

### FlClash：`mihomo.yaml`

在 FlClash 中新建远程订阅或导入本地 YAML。配置文件包含 `SB-Reality`、`SB-Hysteria2`、`Proxy` 手动选择组、`Auto` URL-test 组以及 `AI`、`YouTube`、`Netflix`、`Telegram` 服务组；默认规则最后一条是 `MATCH,Proxy`。

默认 `mode: rule`，App 中可以手动切换代理组内的节点或切换模式。`mihomo.yaml` 明确不写 `dns`，也不写 `tun`；DNS 和 TUN 由 FlClash App 自身管理。

`SB-Hysteria2` 的 `fingerprint` 是证书 DER 的 SHA256 十六进制值，无冒号；`skip-cert-verify` 固定为 `false`。修改 Hysteria2 SNI 或轮换证书后，客户端必须重新获取这份订阅，旧的证书固定值不能继续使用。

### Shadowrocket：`shadowrocket.txt`

使用 Shadowrocket 的订阅导入功能导入远程 URL 或 base64 文件。解码后只有一条 `vless://` 节点：

- `encryption=none`
- `security=reality`
- `sni=REALITY 目标站`
- `fp=当前 uTLS 指纹`
- `pbk` 为 URL 编码的 REALITY 公钥
- `sid` 为 short_id
- `type=tcp`
- `flow=xtls-rprx-vision`

这份订阅不包含 Hysteria2，也不附带自定义 `.conf`、自定义规则或自定义 DNS。小火箭的全局路由请选择“配置”；Hysteria2 不在小火箭订阅里，如需 Hysteria2 请使用 SFA/SFW 或 FlClash。

## 常用命令

以下系统查询和变更命令需要 root：

```bash
sudo sb status
sudo sb links
sudo sb creds
sudo sb target test
sudo sb target test www.microsoft.com
sudo sb logs sing-box 200
sudo sb logs caddy 100
sudo sb rules refresh
sudo sb doctor
sudo sb client show
sudo sb apply
sudo sb rollback --list
sudo sb rollback
sudo sb rollback 20261226T120000Z-a1b2c3
sb help
sb version
```

`sb target test [host]` 可用非 root 用户执行，只做 DNS/TCP/TLS 探测并输出结果。

`sb status` 显示服务状态、端口、是否存在待发布修改以及快照数量，不显示 token 或密码。

## 客户端参数修改

支持的键：

| key | 含义 | 校验与特殊行为 |
|---|---|---|
| `target` | REALITY 握手目标站 | 修改前测试 TLS 1.3 + ALPN h2 |
| `hy2-sni` | Hysteria2 证书 SNI | 修改后只标记 `cert_pending`，下一次发布才生成证书 |
| `fingerprint` | 客户端 uTLS 指纹 | 仅接受 sing-box 支持的常见指纹名 |
| `reality-port` | REALITY TCP 端口 | 1..65535，三个 SB 端口不得相同 |
| `hy2-port` | Hysteria2 UDP 端口 | 1..65535，三个 SB 端口不得相同 |
| `subscription-port` | Caddy HTTP 端口 | 1..65535，三个 SB 端口不得相同 |
| `public-ip` | 写入订阅的公网 IPv4 | 必须是实际公网 IPv4 |
| `default-mode` | sing-box 客户端默认模式 | `Rule`、`Global` 或 `Direct`，大小写不敏感 |

例：

```bash
sudo sb client set fingerprint firefox
sudo sb client set default-mode Rule
sudo sb client set reality-port 443
sudo sb client set target www.apple.com
sudo sb client set hy2-sni www.microsoft.com --no-apply
sudo sb apply
```

默认行为是修改 `state.json` 后立即执行 `apply`。发布失败时自动恢复发布前服务和文件；`state.json` 保留为期望配置时，可以查看错误后重试。

`--no-apply` 只改 `state.json`，当前服务和订阅仍使用 `applied-state.json`。此时 `sb links`、`sb client show` 反映的是 state 中的目标值，不一定等于当前线上值；`sb status` 会提示两者不同。确认后运行 `sudo sb apply`。

显式修改 `target` 时，如果站点测试失败，不会写 state。只有清楚网络探测为何失败且确认站点支持 TLS 1.3/h2 时，才可使用：

```bash
sudo SB_FORCE=1 sb client set target www.microsoft.com
```

强制跳过不会跳过 sing-box 的最终配置校验。

## 凭据轮换

```bash
sudo sb client rotate uuid
sudo sb client rotate hy2-password
sudo sb client rotate token
sudo sb client rotate cert
sudo sb client rotate cert --no-apply
```

默认修改后立即发布；`--no-apply` 只更新 state。

- 轮换 UUID：下次发布后 REALITY 客户端需要新配置。
- 轮换 Hysteria2 密码：下次发布后 Hysteria2 客户端需要新配置。
- 轮换 token：发布成功后新 token 目录生效，旧 token 目录被移出公开订阅根目录，旧链接失效。未发布时旧链接仍可用。
- 轮换证书：只在 state 标记 `cert_pending`；下一次发布生成新密钥与证书、计算新固定值，然后同时更新服务端和订阅。
- 修改 `hy2-sni`：同样只标记 `cert_pending`，不会在 `client set` 当下覆盖线上证书。

每次发布都从 state 重新渲染三类订阅，所以轮换后应让客户端重新拉取订阅。

## 状态、权限和唯一数据源

| 路径 | 权限/所有者 | 用途 |
|---|---|---|
| `/etc/sb/state.json` | `600 root:root` | 唯一期望状态，含凭据 |
| `/var/lib/sb/applied-state.json` | `600 root:root` | 最后一次成功发布的完整状态 |
| `/etc/sing-box/config.json` | `600 root:root` | 当前服务端配置 |
| `/etc/sing-box/hy2.crt` | `600 root:root` | Hysteria2 当前证书 |
| `/etc/sing-box/hy2.key` | `600 root:root` | Hysteria2 当前私钥 |
| `/var/lib/sb` | `750 root:caddy` | 订阅根目录的父目录 |
| `/var/lib/sb/sub` | `750 root:caddy` | 当前订阅根目录 |
| `/var/lib/sb/sub/<token>` | `750 root:caddy` | 当前 token 目录 |
| `/var/lib/sb/sub/<token>/*` | `640 root:caddy` | 三份订阅文件 |
| `/var/lib/sb/rules` | `750 root:caddy` | 2 个托管的 `.srs` 规则集 |
| `/var/lib/sb/rules/*.srs` | `640 root:caddy` | 公开规则集文件 |
| `/etc/caddy/Caddyfile` | `644 root:root` | 不含 token 或凭据的网站配置 |
| `/etc/systemd/system/sb-rules.timer` | `644 root:root` | 每日规则集刷新定时器 |
| `/usr/local/bin/sing-box` | root 所有的可执行文件 | 固定官方版本 |
| `/usr/local/bin/sb` | root 所有的可执行文件 | 本项目安装后的命令 |
| `/var/backups/sb` | `700 root:root` | 快照和首次安装前原始配置备份；Caddy 无访问权限 |
| `/var/backups/sb/original-config` | `700 root:root` | 首次安装前的 Caddyfile、`/etc/sing-box` 和存在性清单 |

Caddy 提供两个路径：`/rules/*` 公开托管规则集，`/<token>/*` 提供当前 token 的订阅。订阅路径仍只包含当前 token 目录；隐藏文件被 `hide .*` 排除，未开启 `browse`，目录请求和不存在路径不会生成目录列表。规则集是 MetaCubeX 的公开数据，不含 token 或用户凭据；任何人都可以下载 `/rules/*.srs`。

Caddy 配置使用 `http://:<端口>` 形式并显式 `bind 0.0.0.0`，不会误写成只匹配 `Host: 0.0.0.0` 的站点。全局日志为 `output discard`，站点没有 access log，且关闭 admin API。响应包含：

```text
Cache-Control: no-store
X-Content-Type-Options: nosniff
Referrer-Policy: no-referrer
X-Robots-Tag: noindex, nofollow
```

## 发布、快照与回滚

`sudo sb apply` 的执行顺序：

1. 校验 state 结构、权限和当前成功版本。
2. 如 `cert_pending` 为 true，先在私有临时目录生成证书并计算两个固定值；新 state 只在最终成功后写入。
3. 从新 state 渲染服务端、三类客户端订阅及 Caddyfile。
4. 用当前官方 sing-box 校验服务端与客户端，用 PyYAML 校验 Mihomo，用严格 base64 解码校验 Shadowrocket，用 Caddy 校验网站配置。
5. 如果 `/var/lib/sb/rules` 缺少规则集，VPS 下载、校验并安装；同时增加所需 UFW 规则。
6. 为已有成功版本创建快照：state、applied-state、服务端配置、Caddyfile、证书和整个订阅目录。
7. 暂存新订阅，再切换证书、配置和当前 token 目录。
8. 重启 sing-box 和 Caddy，等待 active，检查三条订阅和 2 个规则集的本地 HTTP URL 都返回 200。
9. 成功后才写 state 与 applied-state，删除旧 token 目录并裁剪快照；安装/刷新 `sb-rules.timer`。

任何部署或健康检查失败：

- 已有发布版本时自动恢复刚创建的快照，再重启、校验配置、检查 active 和 HTTP。
- 首次安装没有上一版时不会声称成功，也不写 applied-state；保留 state 并提示重跑 `install`。

可用快照：

```bash
sudo sb rollback --list
```

恢复最新快照：

```bash
sudo sb rollback
```

恢复指定快照：

```bash
sudo sb rollback 20261226T120000Z-a1b2c3
```

快照 `manifest.json` 记录每个文件的 SHA256。回滚前先检查清单、文件集合、哈希、必要文件、applied token 和三个订阅文件；损坏或不完整的快照不会被执行。真正恢复前会为当前版本另建一个仅本次事务可见的安全快照。恢复内容包括 state、applied-state、服务端配置、Caddyfile、两份证书文件及订阅目录；随后重新校验配置、重启服务、检查 active/端口/HTTP。规则集是独立缓存的公开数据，不随 `sb rollback` 回滚；旧版 Caddyfile 没有 `/rules` 路由时，回滚后的 HTTP 检查会跳过规则集。如果目标快照恢复后仍失败，就恢复事务前版本。

成功的自动发布快照最多保留 10 个，名称按 UTC 时间排序。备份目录不位于 Caddy 的站点根下。

### 首次安装前的原始配置备份

`install` 在调用 apt 和写入任何 SB 配置之前创建 `/var/backups/sb/original-config`。该目录只创建一次，后续重跑 `install` 或裁剪发布快照时不会覆盖、删除或计入“最近 10 个发布快照”：

- 原机存在 `/etc/caddy/Caddyfile` 时，原样保存在 `original-config/Caddyfile`。
- 原机存在 `/etc/sing-box` 时，整个路径原样保存在 `original-config/sing-box`。
- `original-config/original-manifest.json` 记录 `caddyfile_present` 和 `sing_box_path_present`，因此可区分“原本不存在”和“复制遗漏”。

备份目录整体为 `700`，其中文件不向 `caddy` 用户开放。若备份无法创建，安装会在 apt 之前中止。它不是发布快照，`sb rollback` 不会自动恢复原始系统配置；需要恢复原机配置时，应先停止相关服务、核对 `original-manifest.json`，再手工复制对应内容，避免把已有新配置误当成原始文件。

## 安全风险与已知限制

- **订阅是明文 HTTP。** token、客户端 UUID、Hysteria2 密码和 REALITY 公钥会出现在订阅响应中。公网链路、代理、浏览器或抓包者可能看到这些内容。HTTP 只适合过渡方案；高安全场景应自行增加受信网络、VPN 或 TLS 反向代理，但本项目明确不提供域名和 HTTPS 订阅。
- **token URL 就是访问凭据。** 泄露后，对方可以读取整套客户端配置并消耗流量。怀疑泄露时立即 `sudo sb client rotate token`；成功发布后旧链接失效。
- **托管的规则集是公开的。** `/rules/*` 不带 token，任何人都可以下载；托管的 MetaCubeX 规则集本身是公开数据，不含用户凭据。规则下载会暴露 VPS IP 和访问量；Caddy 不记录 access log。
- **Rule 模式的中国大陆规则是直连。** 访问国内站点时，目标站看到的是客户端自己的真实公网 IP，而不是 VPS IP。需要隐藏所有目标侧来源地址时请手动使用 `Global`，但这会改变流量路径和速度。
- **没有域名、正式证书、公开面板或 HTTPS 订阅。** Hysteria2 自签证书只通过固定值校验，不依赖公共 CA；这不会把订阅服务变成 HTTPS。
- **三个监听端口均可能被云安全组或网络封锁。** 修改端口后仍需在 AWS 安全组放行；脚本不会操作安全组。
- **UFW 只追加 SB 规则而不删除旧规则。** 这是为了绝不重置或删除用户已有规则。修改端口或回滚后，旧端口可能仍被 UFW 允许；确认不再需要后应手动审计 `sudo ufw status numbered`，只删除你确认属于旧 SB 实例的规则。
- **REALITY 目标站会变化。** CDN、TLS 配置或网络路径变化可能使目标不再支持 TLS 1.3 + ALPN h2。使用 `sudo sb target test` 和 `sudo sb doctor` 复查。
- **公网 IP 查询回退会访问第三方服务。** 如果不想让查询服务看到 VPS 地址，可在首次安装时设置 `SB_PUBLIC_IP`。
- **系统 IPv6 被持久关闭。** 这不适合还承载其他 IPv6 服务的机器；本项目只面向题目要求的单用途 IPv4 VPS。
- **日志不含访问日志，不等于没有日志。** systemd、云平台、内核和审计系统仍可能记录连接元数据。`sb logs` 查看的是 journald 中两个服务的日志。
- **没有真机端到端结论。** 本交付的离线检查不能替代真实 VPS 与真实手机测试。FlClash 对当前 Hysteria2 `fingerprint` 字段的实际处理、Shadowrocket 对 REALITY URI 的导入与路由行为，必须在目标 App 版本上真机确认。
- **项目验证范围。** 当前工作环境不是一次性 Ubuntu 24.04 VPS，未执行真实 `install`、BBR/IPv6 持久化、UFW、systemd、AWS IMDS、真实 IPv4 入站或手机连通性测试。首次真实部署应使用一次性测试机，不应直接用于生产。

## 本交付已执行的离线验证

交付前实际执行了：

- Bash 5 工具链下 `bash -n sb.sh`。
- ShellCheck 0.10.0：`shellcheck -x sb.sh`，无告警。
- 目标站判定函数的合成回归：使用 Ubuntu 24.04 / OpenSSL 3.0.13 只输出 `New, TLSv1.3, Cipher is ...`、ALPN h2 和验证成功、但没有 `Protocol:` 行的文本，能够判定成功；同时确认 ALPN 非 h2 或证书验证失败会拒绝。
- 在线执行 `bash sb.sh target test www.microsoft.com`，返回“支持 TLS 1.3 + ALPN h2”。
- 在隔离前缀中执行首次安装前备份函数：原 Caddyfile 和 `/etc/sing-box` 内容被保存，第二次执行不覆盖原备份。
- 用合成 state 执行 `bash sb.sh __render <state> <outdir>`。
- 用官方 sing-box 1.14.11 执行客户端 `sing-box check`。
- 服务端先由官方 1.14.11 生成临时 RSA 证书，再把校验副本的证书路径指向该临时证书，执行 `sing-box check`；服务端固定路径版本由同一渲染器和最终发布校验逻辑生成。
- PyYAML 6.0.2 解析 Mihomo YAML，确认无 `dns`、无 `tun`、存在证书 `fingerprint`。
- 严格 base64 解码 Shadowrocket，确认只有一条 `vless://` 且没有 Hysteria2。
- Caddy 2.6.2 校验 Caddyfile；隔离运行后确认订阅文件返回 200、四个规定响应头和根目录 404。
- 用官方 1.14.11 的隔离测试配置（移除主机的 TUN 入站和远程规则集，仅在回环地址临时开启 API）检查 Clash API：默认 `mode` 为 `Rule`，`mode-list` 为 `Rule`、`Global`、`Direct`。
- 用官方 1.14.11 实际生成 Hysteria2 密钥/证书并交叉复核两种证书固定值。
- 移植后的 SFA 分流：2 个 rule_set、MetaCubeX CN 大列表、fake-IP、显式 Google/Telegram + Telegram IP、QUIC 拒绝、`dns-cn`/`dns-proxy`、URL-test 通过 `sing-box check`。
- VPS 规则下载函数实际下载并校验 2 个 `.srs` 文件；SFA 订阅的规则 URL 指向 VPS `/rules/*.srs`。
- Caddy 2.6.2 隔离运行确认 `/rules/*`、token 订阅路径返回 200，目录请求返回 404。
- 修改后的 SFA Clash API 仍返回 `mode: Rule`、`mode-list: [Rule, Global, Direct]`。
- FlClash 保持保守增强（不写 DNS/TUN，无广告过滤、无 fake-IP）；SFA 的 Per-App Proxy 应用层开关需在客户端设置。

没有执行完整 Ubuntu 安装和真机客户端测试；相关信息以上述限制为准。
