# Sing-box 多协议定制部署脚本（`/etc/s-box/` 架构）

基于 `yonggekkk/sing-box-yg` 架构定制修改的 sing-box 服务端管理脚本与配置归档，使用 `/usr/bin/sb` 作为统一管理入口，搭配独立 `busybox httpd` 静态订阅服务托管节点订阅与本地 `.srs` 规则库。

> **安全提示**：本仓库仅用于归档脚本与配置模板，请勿提交 `private.key`、`subtoken.log`、`sb.json`、`sbox.json`、`clmi.yaml`、`jhsub.txt`、`server_ip*.log` 及任何 `backup-*` 目录。若服务器曾部署过厂商镜像自带的网络初始化脚本（如 `/usr/local/bin/setup-*.sh`、`apply-policy-route.sh`），也不应放入本仓库或跨云厂商复用。

---

## 支持协议

| 协议 | 对应节点导出文件 | 说明 |
| --- | --- | --- |
| **VLESS (Reality)** | `/etc/s-box/vl_reality.txt` | 依赖 `public.key` / `private.key`，轮换凭据后需同步客户端 |
| **VMess (WS)** | `/etc/s-box/vm_ws.txt` | WebSocket 路径须以 `/` 开头 |
| **Hysteria2** | `/etc/s-box/hy2.txt` | 支持端口跳跃（使用 `server_ports` 时需移除冲突的 `server_port`） |
| **TUIC5** | `/etc/s-box/tuic5.txt` | 基于 QUIC 的多路复用入站 |
| **AnyTLS** | `/etc/s-box/an.txt` | TLS 伪装入站 |

---

## 主要定制与改动

- **目录与脚本保留**：沿用 `/etc/s-box/` 目录结构，管理脚本部署在 `/usr/bin/sb`（同步保留副本 `/etc/s-box/sb.custom.bak`）。
- **Hysteria2 参数修复**：清理启用端口跳跃时与 `server_ports` 并存的多余 `server_port` 字段，避免配置冲突。
- **VMess WS 路径校验**：确保 WebSocket path 始终以斜杠 `/` 开头。
- **独立订阅与规则服务**：通过 `sbox-sub.service`（`busybox httpd` 监听 `10681` 端口）托管 `/root/websbox/` 下的静态订阅目录与 `/opt/srs` 软链接规则库（`geoip-cn.srs`、`geosite-cn.srs`）。
- **自动备份习惯**：同步订阅、轮换凭据和升级内核时，在 `/etc/s-box/` 下保留时间戳备份目录（`backup-sync-*`、`backup-rotate-creds-*`、`backup-core-*`）与 `sb.json.bak*`。

---

## 运行环境

- **已验证系统**：Ubuntu 24.04.5 LTS（`x86_64`）
- **运行权限**：`root`
- **关键服务端口**：各协议入站监听端口（以 `/etc/s-box/sb.json` 为准）及订阅 HTTP 端口 `10681`（按需在防火墙/安全组放行）

---

## 安装与恢复脚本

将本仓库中的 `sb` 脚本放置到服务器后，赋予执行权限并保留备份：

```bash
install -m 755 sb /usr/bin/sb
mkdir -p /etc/s-box
cp -f /usr/bin/sb /etc/s-box/sb.custom.bak
```

运行管理菜单：

```bash
sb
```

### systemd 服务单元参考

#### `/etc/systemd/system/sing-box.service`

```ini
[Unit]
After=network.target nss-lookup.target

[Service]
User=root
WorkingDirectory=/root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
ExecStart=/etc/s-box/sing-box run -c /etc/s-box/sb.json
ExecReload=/bin/kill -HUP $MAINPID
Restart=on-failure
RestartSec=10
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
```

#### `/etc/systemd/system/sbox-sub.service`

```ini
[Unit]
Description=Sing-box subscription HTTP server
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/busybox httpd -f -p 10681 -h /root/websbox
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
```

修改或新建 service 文件后执行：

```bash
systemctl daemon-reload
systemctl enable --now sing-box sbox-sub
```

> 若订阅端口改为非 `10681`，需同步更新 `sbox-sub.service` 中的 `-p` 参数以及 `/etc/s-box/subport.log`。

---

## 目录结构

```text
/usr/bin/sb                       # 自定义管理脚本主入口
/etc/s-box/
├── sing-box                      # sing-box 核心二进制
├── sb.custom.bak                 # /usr/bin/sb 备份副本
├── sb.json                       # 服务端核心配置（含私钥与入站，勿公开）
├── sbox.json                     # sing-box 客户端订阅配置（勿公开）
├── clmi.yaml                     # Clash / Mihomo 订阅配置（勿公开）
├── jhsub.txt                     # 聚合订阅文件（勿公开）
├── vl_reality.txt                # VLESS Reality 节点链接（勿公开）
├── vm_ws.txt                     # VMess WS 节点链接（勿公开）
├── hy2.txt                       # Hysteria2 节点链接（勿公开）
├── tuic5.txt                     # TUIC5 节点链接（勿公开）
├── an.txt                        # AnyTLS 节点链接（勿公开）
├── cert.pem                      # TLS 证书
├── private.key                   # 私钥（严禁提交到仓库）
├── public.key                    # Reality 公钥
├── server_ip.log / server_ipcl.log
├── subport.log                   # 订阅服务端口记录
├── subtoken.log                  # 订阅路径令牌（严禁提交到仓库）
├── v / SHA256.txt                # 版本与校验信息
└── backup-*/                     # 同步、轮换凭据、核心升级前的自动备份

/root/websbox/
├── <subtoken>/                   # 对外静态订阅目录（对应 subtoken.log）
└── srs -> /opt/srs               # 本地规则库软链接

/opt/srs/
├── geoip-cn.srs                  # 中国 IP 规则库
└── geosite-cn.srs                # 中国域名规则库
```

---

## 常用运维与排查命令

### 管理入口

```bash
sb                                # 调出交互式管理菜单
```

### 服务状态与日志

```bash
systemctl status sing-box sbox-sub
systemctl restart sing-box sbox-sub
systemctl reload sing-box
journalctl -u sing-box -n 100 --no-pager
journalctl -u sing-box -f
journalctl -u sbox-sub -n 50 --no-pager
```

### 配置校验与内核版本

```bash
/etc/s-box/sing-box version
/etc/s-box/sing-box check -c /etc/s-box/sb.json
```

### 监听端口、规则库与防火墙检查

```bash
ss -tulnp | grep -E 'sing-box|busybox'
ls -lh /opt/srs /root/websbox
iptables -t nat -S 2>/dev/null
nft list ruleset 2>/dev/null
```

### 配置备份与回滚

```bash
# 查看现有配置备份
ls -lt /etc/s-box/sb.json.bak* /etc/s-box/backup-*

# 校验后重启（示例：用选定备份文件覆盖前先做好当前备份）
cp /etc/s-box/sb.json /etc/s-box/sb.json.manual.$(date +%Y%m%d%H%M%S)
/etc/s-box/sing-box check -c /etc/s-box/sb.json && systemctl restart sing-box
```

---

## 常见问题排查

- **测速消失或反复断连（REALITY 握手错误）**：通常是密钥轮换或订阅同步后，客户端与服务端的 VLESS Reality 参数未对齐。重新同步订阅并检查 `/etc/s-box/public.key` 与客户端 `pbk`、`sid` 是否一致。
- **Hysteria2 端口跳跃异常**：检查客户端与服务端配置是否同时存在冲突的 `server_port` 与 `server_ports`，并核对宿主机 `iptables` / `nftables` 的 NAT 转发规则。
- **VMess WS 无法连接**：检查节点链接和服务端配置中的 WS 路径是否以 `/` 开头，以及 TLS 设置是否与客户端一致。
- **规则加载异常或订阅打不开**：确认 `/opt/srs/` 下存在 `geoip-cn.srs` 和 `geosite-cn.srs`，`/root/websbox/srs` 软链接有效，且 `sbox-sub.service` 正在监听 `10681` 端口。

---

## 公开仓库提交前检查清单（建议加入 `.gitignore`）

```gitignore
*.key
*.pem
*.log
sb.json
sb.json.bak*
sbox.json
sbox.json.bak*
clmi.yaml
jhsub.txt
vl_reality.txt
vm_ws.txt
hy2.txt
tuic5.txt
an.txt
backup-*/
sg_export*/
*.tar.gz
```

---

## 致谢与说明

- 本脚本基于 [yonggekkk/sing-box-yg](https://github.com/yonggekkk/sing-box-yg) 的 `/etc/s-box/` 架构修改而来。
- 仅用于个人服务器环境归档与学习交流。