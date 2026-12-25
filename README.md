# my-singbox-setup

自用脱敏 `sing-box` 一键部署模板（不含真实凭据）。  
部署时自动生成全新 UUID、密码、Reality 密钥与 EC P-256 叶子证书，并输出：

- 服务端配置 `sb.json`
- SFA / SFW 客户端配置 `sbox.json`
- Clash Meta 配置 `clmi.yaml`
- 订阅文本 `jhsub.txt`

当前默认内核：**sing-box 1.14.11**

## 一键部署

### 新 VPS 一键安装
```bash
sudo bash <(curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh)
```

最小化系统缺少 `curl` 时先执行：
```bash
apt-get update -qq && apt-get install -y -qq curl
```

### 常用可选参数
```bash
# 指定公网 IP
VPS_IP=1.2.3.4 bash <(curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh)

# 自定义订阅端口
SUB_PORT=10681 bash <(curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh)

# 强制重装（自动备份旧目录）
FORCE=1 bash <(curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh)

# 指定内核版本
SB_VERSION=1.14.11 bash <(curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh)
```

### 单独开启 BBR + fq
```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/bbr.sh)
```

### 一键卸载
```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/uninstall.sh)
```

## 管理脚本 `sb`

安装完成后直接输入 `sb` 进入交互菜单，或使用以下快捷命令：

| 命令 | 作用 |
|------|------|
| `sb` | 打开完整管理菜单 |
| `sb --check` | 只读体检 + 显示订阅链接 |
| `sb --sync` | 将服务端配置同步到客户端并校验 |
| `sb --update-srs` | 立即更新 geosite/geoip 规则集 |

菜单主要功能：
1. 系统与服务状态、证书到期、配置校验
2. 修改 Hysteria2 端口跳跃间隔
3. 调整自动选择策略（TCP 优先 / 纯 TCP / 锁死某协议）
4. 修改各协议端口 / HY2 跳跃范围
5. 修改 Reality 伪装域名
6. 独立轮换全部凭据与订阅路径
7. 升级 / 更换 sing-box 内核

## 常用命令

```bash
# 服务状态
systemctl status sing-box sbox-sub

# 重启服务
systemctl restart sing-box sbox-sub

# 查看日志
journalctl -u sing-box -n 50 --no-pager
tail -n 30 /var/log/update-srs.log

# 配置校验
sing-box check -c /etc/s-box/sb.json
sing-box check -c /etc/s-box/sbox.json

# 查看端口跳跃规则
iptables -t nat -S PREROUTING

# 查看定时任务
crontab -l

# 查看证书到期
openssl x509 -in /etc/s-box/cert.pem -noout -enddate
```

## 默认端口

| 协议 | 端口 | 传输 |
|------|------|------|
| VLESS + Reality + Vision | 443 | TCP |
| VMess + WS | 2095 | TCP |
| Hysteria2 | 8443 | UDP（跳跃 20000:40000） |
| TUIC | 52878 | UDP |
| AnyTLS | 50805 | TCP |
| 订阅服务 | 10681 | TCP |

## 目录结构

```
.
├── install.sh              # 一键部署入口
├── config/
│   ├── meta.json           # 版本、端口、SNI、跳跃范围等
│   └── srs-sources.json    # 规则集源
├── templates/
│   ├── sb.json.tpl         # 服务端模板
│   ├── sbox.json.tpl       # SFA/SFW 客户端模板
│   └── clmi.yaml.tpl       # Clash Meta 模板
├── scripts/
│   ├── sb                  # 管理脚本
│   ├── bbr.sh              # BBR 优化
│   ├── uninstall.sh        # 卸载
│   ├── sub-server.py       # 订阅服务
│   └── update-srs.py       # 规则集更新
└── systemd/                # 服务单元文件
```

## 注意事项

- 仅支持 Linux x86_64 / arm64，需 root 权限。
- 默认已关闭 IPv6 监听。
- Hysteria2 使用 `salamander` 混淆 + `bbr_profile: aggressive` + 端口跳跃。
- 证书为 EC P-256 叶子证书（兼容 Chrome QUIC 指纹模拟）。
- 安全组需放行上述 TCP/UDP 端口及 HY2 跳跃范围。
