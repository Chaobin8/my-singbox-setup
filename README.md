# SB：Ubuntu 24.04 sing-box 一键部署

适用于一台只运行本项目的专用 Ubuntu 24.04 VPS。部署 VLESS + REALITY、Hysteria2、Caddy 订阅与规则集，并生成 SFA/SFW、FlClash、Shadowrocket 订阅。

仓库：<https://github.com/Chaobin8/my-singbox-setup>

## 版本基线与协议说明

> 以下协议实现、指纹和网络环境判断属于版本相关的经验说明，具体行为会随 sing-box/Xray 版本、地区和运营商变化，请以实际测试为准。

- 当前脚本版本：`SB 1.2.5`，锁定官方稳定版 `sing-box 1.14.11`（校验 amd64 / arm64 SHA256），不自动追 `1.15.0-beta.*`。
- 保持纯 IPv4（服务端与 Caddy 监听 `0.0.0.0`、`dns.strategy: ipv4_only`、sysctl 禁用 IPv6）且不部署公网明文面板。部分国内家宽 IPv4 NAT 可能存在并发连接数限制（具体数值因网络而异）；本项目为避免 IPv6 泄露及 IPv6 443 封锁风险，仍默认彻底禁用 IPv6。SFA 客户端会额外建立 IPv6 TUN 路由并在 Rule/Global 模式下拒绝 IPv6，防止手机 IPv6 流量绕过 VPN。
- **VLESS + REALITY + Vision**：严禁叠加 `multiplex` / `smux` / `mux`，脚本会在生成校验和 `doctor` 中强校验。
- **uTLS 指纹差异与单变量排查**：新安装默认指纹已改为 `firefox`（已部署的 VPS 保留原 `state.json`，需手动执行 `sudo sb client set fingerprint firefox` 切换）。据当前版本资料，`sing-box 1.14.11` 的 `chrome` 指纹仍映射 **Chrome 133**（含 `X25519MLKEM768` 两段 ClientHello，与 Xray `26.12.22` 默认 **Chrome 155** 不同）；`firefox`、`safari`、`edge`、`ios`、`qq` 在两边一致。遇到握手后卡顿或间歇断流时，建议**一次只改一个变量**测试（`firefox` / `safari` / `ios`）。其中 `ios` / `edge` / `qq` 这种单包小指纹兼容本项目的 sing-box 服务端，但**不要照搬到 Xray `26.9.8+` 服务端**（无 ML-KEM 会被拒收）。
- **Hysteria2 定位**：定位为备用/高吞吐加速，不建议作为手机唯一主力（部分国内网络环境可能出现 UDP 限速或端口封锁）。本脚本生成单端口 UDP 8443（不含端口跳跃与 salamander 混淆），默认不开启 Chrome QUIC 伪装（固定 30 秒空闲超时且不兼容 Ed25519），也不包含未发布的 `hopOnTimeout`。遇 UDP 限速可改用 `reality` 或通过菜单 `10)` 更换端口。
- **未集成组件**：不包含 Xray、XHTTP、XDRIVE、FinalMask、VLESS Encryption、VLESS Seed（未合并）、Tsubasa、SUDOKU、NaiveProxy（若在其他地方自用 Xray 客户端，注意 `v26.12.22` 已移除 VLESS 出站 `settings.vnext`；本项目纯 sing-box 不受影响）。QUIC/SNI 分片同样不是永久免疫方案。

## 一键安装 / 生成

首次安装并生成配置、订阅和规则集：

```bash
tmp="$(mktemp)"; curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/sb.sh -o "$tmp" && sudo bash "$tmp" install; rm -f -- "$tmp"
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
| 查看客户端参数（不含秘密） | `sudo sb client show` |
| 多轮探测 Reality 目标站 | `sudo sb target test [host ...]` |
| 单变量切换 uTLS 指纹 | `sudo sb client set fingerprint <值>` |
| 仅轮换订阅 token（链接外泄） | `sudo sb client rotate token` |
| 轮换 Reality UUID（节点凭据泄露） | `sudo sb client rotate uuid` |
| 更新分流模式（刷新规则集） | `sudo sb rules refresh` |
| 从 GitHub 同步最新 sb.sh（可选） | `sudo sb sync` |
| 一键卸载 | `sudo sb uninstall` |
| 卸载不二次确认 | `sudo sb uninstall --yes` |
| 查看状态 | `sudo sb status` |
| 重启 sing-box 内核 | `sudo sb restart` |
| 诊断 | `sudo sb doctor` |
| 帮助 | `sudo sb help` |

`sudo sb links` 会显示包含 token 的订阅链接，不要公开分享。

`sudo sb` 打开 12 项管理菜单（编号保持兼容）：

- **5) 目标站测试与指纹切换**：支持从 VPS 本机对默认候选或自定义多个域名做 3 轮 IPv4 TCP+TLS 1.3+H2 探测（显示成功率与中位/波动延迟，按质量排序），并支持单变量切换 Reality 目标站或 uTLS 指纹。探测结果仅代表 VPS 到目标站的路径，冷门域名也不保证绝对安全，建议保留 2–3 个备选域名。
- **6) 凭据与安全**：区分 **轮换 UUID**（节点密钥疑似泄露；已导入客户端需刷新订阅）与 **轮换订阅 token**（链接外泄；仅使旧订阅 URL 失效，不会立即断开已导入节点）。
- **8) 更新分流模式（刷新规则集）**：只刷新 SFA 的 2 个 MetaCubeX 规则文件；FlClash 的 CN/GeoIP 数据由 App 内置规则提供。更新后 SFA 可能还需要刷新订阅或清理规则缓存，才会立刻拿到新规则。下载失败或回退到备用源时会在 stderr / `journalctl -u sb-rules.service` 输出警告。
- **9) 重新生成客户端配置（本地）**：只使用当前 VPS 已安装的 `sb.sh` 和 `/etc/sb/state.json`，重新生成并发布客户端配置，不连接 GitHub；token 和订阅地址不变，客户端刷新订阅即可。
- **10) 修改端口**：可以修改 Reality TCP、Hysteria2 UDP 和订阅 TCP 端口。修改后会立即重新生成并发布；修改订阅端口后，需要使用菜单 3 查看新的订阅链接。Reality 建议保持 TCP 443。新端口必须在 AWS/Lightsail 安全组放行；脚本只关闭 UFW，不修改云安全组。
- **11) 重启 sing-box 内核**：会先校验服务端配置，再重启 `sing-box.service`；不会修改端口或重新生成订阅，代理会短暂中断。

`sudo sb doctor` 除基础检查外，还会校验服务端纯 IPv4（`0.0.0.0` / `ipv4_only`）且未开启 `multiplex`、规则集是否超过 7 天未更新、目标站 3 轮探测稳定性，以及当前 uTLS 指纹提示。

如果确实要更新 `sb.sh` 代码本身，先上传新版并运行 `install`，或者单独执行 `sudo sb sync`（会显示 `旧版本 -> 新版本`，保持 `state.json` `schema: 1` 兼容）；`sync` 才会访问 GitHub。

## 订阅

- SFA/SFW：`sing-box.json`
- FlClash：`mihomo.yaml`
- Shadowrocket：`shadowrocket.txt`（仅含 Reality，不含 Hysteria2）

SFA 使用 2 个 MetaCubeX 规则集（`geosite-cn`、`geoip-cn`），显式处理 Google/Telegram，启用 fake-IP、DNS 分流和 QUIC 拒绝。SFA TUN 会捕获 IPv6 并在 Rule/Global 模式下拒绝，避免 App 通过 IPv6 绕过 VPN。`✈️ Proxy` 默认选择 `♻️ 自动选择`，每 1 分钟测速一次（容差 50ms，切节点时中断旧连接，降低换网后的死连接空窗）；也可以手动固定 `hysteria2` 或 `reality`（手动固定可减少跨协议周期测速请求）。

FlClash 只保留 `Proxy`、`Auto` 两组，规则按同一模式精简；`Proxy` 默认选择 `Auto`（节点顺序已与 SFA 对齐为 `SB-Reality` 在前），自动组每 1 分钟测速一次（容差 50ms）。TUN 仍由 FlClash App 管理，DNS 已写入 `mihomo.yaml`。

分流继续以实时更新的 `geosite-cn` 为主要依据，不会为了使用 `geoip-cn` 而把所有未分类域名先交给国内 DNS 解析。脚本的 `extra_cn_direct_domains` 列表提供显式国内直连入口，默认包含 `cn`（现已同步写入 SFA DNS/路由、FlClash 规则以及 FlClash `dns.fake-ip-filter`）；如果发现政务、银行、学校或国内 CDN 域名被错误送往代理，可把对应后缀加入仓库中的该列表，再用新版脚本重新运行 `install`（或执行 `sudo sb sync`）发布。Google 和 Telegram 的显式代理规则排在它前面；`googleapis.cn`、`google.cn`、`google.com.cn`、`g.cn` 也加入 Google 列表，因此不会被 `.cn` 直连规则误放行。

SFA 国内 DNS（`dns-cn`）已由纯 UDP 53 升级为 DoH（`https://223.5.5.5/dns-query`），`dns.timeout` 收紧为 `5s`，乐观缓存最长返回过期结果的时间缩短为 1 小时，并关闭 `store_dns`（保留 `store_fakeip`），减少切换 Wi-Fi / 基站后旧网络缓存拖慢恢复的概率。Telegram IP 段已与 Telegram 官方 CIDR 列表同步，旧的 `95.161.64.0/20` 已移除。

FlClash 客户端还需设置：

- DNS 覆写：保持为空，否则会覆盖订阅里的 DNS；
- DNS 劫持：开启，否则 TUN 不一定使用订阅 DNS；
- MTU：改为 `1360`（App 默认 9000 太大）；
- TCP 拥塞控制：有 `bbr` 就选 `bbr` 测试，没有就保持 `cubic`；
- IPv6：关闭。

FlClash 的 DNS 使用规则模式 fake-ip-filter：Google/Telegram 使用 fake-IP，`geosite-cn` 和 `extra_cn_direct_domains` 使用真实本地解析，其余继续 fake-IP。默认 `nameserver` 使用经 `Proxy` 的 DoH；仅 CN、`.cn` 和本地域名通过 `nameserver-policy` 使用国内 DNS，不再以本地 DNS 作为海外域名的主解析。

自动选择按延迟选择节点，可能选到 Reality，不代表吞吐量永远最高。大文件下载如果实测 Hysteria2 更快，可以手动固定 Hysteria2。如果客户端之前缓存过 Hysteria2/Reality 的选择，仅更新订阅不会覆盖客户端保存的手动选择，请先手动点一次 `♻️ 自动选择` / `Auto`，或清除订阅缓存。

SFA 和 FlClash 都没有广告过滤，也没有 AI/YouTube/Netflix/Telegram 分组。固定某个 App 是否走 VPN，仍用 SFA 的 Per-App Proxy。SFA 若要覆盖全部 App，请关闭 Per-App Proxy，并关闭系统的“允许应用绕过 VPN”（Allow apps to bypass VPN）；这两个是 App 自身设置，订阅配置无法强制覆盖。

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
tmp="$(mktemp)"; curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/sb.sh -o "$tmp" && sudo bash "$tmp" uninstall; rm -f -- "$tmp"
```

会删除本项目生成的服务、配置、订阅、规则集和脚本；如果安装前备份了原始 Caddyfile 或 `/etc/sing-box`，会恢复原配置。

不会卸载 apt 软件包，不会删除旧 UFW 规则，也不会重新开启 UFW；不会恢复 sysctl、时区设置。原始 sing-box systemd 服务没有备份，需要时请自行恢复。只适合专用 VPS。
