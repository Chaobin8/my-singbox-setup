# my-singbox-setup

自用脱敏 sing-box 一键部署。安装时自动生成 UUID、密码、Reality 密钥和证书，并写出：

- 服务端 `sb.json`
- SFA / SFW 客户端 `sbox.json`
- Clash Meta `clmi.yaml`
- 小火箭订阅 `jhsub.txt`

默认内核：**sing-box 1.14.11**。

## 先看这个

- 需要 root。下面命令按已经是 root 来写，不加 `sudo`。`sudo` 自己加。
- 不要用 `bash <(curl ...)`。那种写法会报 `/dev/fd/63: No such file or directory`，脚本不会执行。
- 不是 root 时脚本直接退出，不会装任何东西。现在机器上能用，不代表这次一键装成功过。
- GitHub 主页就是仓库根目录的这个 `README.md`。只上传 zip 不会出现命令，要把文件解开，让 `README.md` 在仓库根目录。

## 一键安装

新机器：

```bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | bash
```

没有 curl 时先装：

```bash
apt-get update -qq && apt-get install -y -qq curl
```

安装会做这些事：

- 下载并安装 sing-box。
- 生成各协议凭据、Reality 密钥、EC P-256 叶子证书。
- 测伪装域名，写服务端配置和客户端订阅。
- 开订阅服务、端口跳跃、定时更新规则集。

## 可选参数

新机器不用加。不写就用默认值。写在 `bash` 前面。

| 参数 | 作用 | 不写时 |
|------|------|--------|
| `VPS_IP` | 指定这台机器的公网 IPv4，写进客户端配置和订阅链接 | 自动探测。探测失败才需要填 |
| `SUB_PORT` | 订阅服务端口 | `10681` |
| `FORCE=1` | `/etc/s-box` 已存在时强制重装，旧目录先备份 | 已有目录就停止，不覆盖 |
| `SB_VERSION` | 要装的 sing-box 版本 | `1.14.11` |
| `REALITY_SNI` | 指定 Reality 伪装域名，跳过 10 轮测速 | 当场测 8 个域名，选丢包最少、延迟最低的 |

```bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | VPS_IP=1.2.3.4 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | SUB_PORT=10681 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | FORCE=1 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | SB_VERSION=1.14.11 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | REALITY_SNI=<你的伪装域名> bash
```

## 伪装域名什么时候测

只测两次机会，不是每次生成都测。

- 新装时测。对 8 个冷门域名各连 10 次，必须是 TLS 1.3。先选丢包最少的，丢包相同再优先 HTTP/2，最后按延迟最低排序；全失败才用 `<你的备用伪装域名>`。
- 装好后要重测：`sb`，选 `6`，输入 `auto`。

8 个候选：

- `<你的备用伪装域名>`（示例：`updates.cdn-apple.com`）
- `swdist.apple.com`
- `mesu.apple.com`
- `appldnld.apple.com`
- `xp.apple.com`
- `configuration.apple.com`
- `software.download.prss.microsoft.com`
- `dl.delivery.mp.microsoft.com`

## 一键生成 SFA / SFW / Clash / 小火箭

```bash
sb --sync
```

用现有服务端配置重新生成 `sbox.json`、`clmi.yaml`、`jhsub.txt`。看订阅链接用 `sb --check`。

**一键生成不测伪装域名，也不改服务端。** 它只按现在的 `sb.json` 刷新客户端文件。

生成位置：

```text
/etc/s-box/sbox.json
/etc/s-box/clmi.yaml
/etc/s-box/jhsub.txt
/root/websbox/<订阅路径>/sbox.json
/root/websbox/<订阅路径>/clmi.yaml
/root/websbox/<订阅路径>/jhsub.txt
```

## 装好之后

```bash
sb
```

| 命令 | 作用 |
|------|------|
| `sb` | 打开菜单 |
| `sb --check` | 体检，并显示订阅链接 |
| `sb --sync` | 用服务端配置重新生成客户端订阅。不测伪装域名 |
| `sb --update-srs` | 立刻更新 geosite / geoip |

菜单：

| 编号 | 作用 |
|------|------|
| 1 | 体检，看订阅链接 |
| 2 | 一键生成 `sbox.json`、`clmi.yaml`、`jhsub.txt`。不测伪装域名 |
| 3 | 改 Hysteria2 跳跃间隔 |
| 4 | 改自动选择：均衡 / 纯 TCP / 锁节点 / 测速周期 |
| 5 | 改协议端口和 Hy2 跳跃范围 |
| 6 | 改 Reality 伪装域名。输入 `auto` 才测 10 轮 |
| 7 | 轮换全部凭据和订阅路径 |
| 8 | 重启、停止、看日志 |
| 9 | 更新 sing-box 内核，不改配置 |
| 10 | 更新分流规则集 |
| 11 | 从备份恢复 |
| 0 | 退出 |

## 常用维护

```bash
systemctl status sing-box sbox-sub --no-pager
systemctl restart sing-box sbox-sub
journalctl -u sing-box -n 50 --no-pager
tail -n 30 /var/log/update-srs.log
/etc/s-box/sing-box check -c /etc/s-box/sb.json
/etc/s-box/sing-box check -c /etc/s-box/sbox.json
iptables -t nat -S PREROUTING
crontab -l
openssl x509 -in /etc/s-box/cert.pem -noout -enddate
```

只重做系统调优，或卸载：

```bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/bbr.sh | bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/uninstall.sh | bash
```

## 要放行的端口

| 用途 | 端口 | 协议 |
|------|------|------|
| VLESS Reality | 443 | TCP |
| VMess WS | 2095 | TCP |
| AnyTLS | 50805 | TCP |
| 订阅 | 10681 | TCP |
| Hysteria2 | 8443，以及 20000–40000 | UDP |
| TUIC | 52878 | UDP |

安全组要放行上面这些。只开 8443 不够，跳跃端口也要开。

## 默认行为

- 只监听 IPv4，并关掉系统 IPv6。
- Hysteria2 用 salamander 混淆，跳跃 `20000:40000`。不用 `bbr_profile: aggressive`。
- SFA：`strict_route` 关闭；自动选择 5 分钟一次，容差 150ms；DNS 超时 5 秒。
- VLESS、AnyTLS、VMess 开启 TCP 探活：空闲 15 秒后开始，间隔 5 秒。
- AnyTLS 空闲会话检查 10 秒，超时 20 秒。
- 证书是 EC P-256 叶子证书。

## 目录

```text
install.sh
README.md                     主页，GitHub 直接显示这份
commands.md                   同一份命令的短表
config/meta.json              版本、端口、伪装域名候选
config/srs-sources.json
templates/sb.json.tpl         服务端
templates/sbox.json.tpl       SFA / SFW
templates/clmi.yaml.tpl       Clash Meta
scripts/sb                    管理菜单
scripts/pick_sni.py           伪装域名测速
scripts/bbr.sh
scripts/uninstall.sh
scripts/sub-server.py
scripts/update-srs.py
systemd/
```
