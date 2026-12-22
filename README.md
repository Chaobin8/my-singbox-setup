# my-singbox-setup

自用脱敏 `sing-box` 一键部署模板仓库（不含真实 IP、UUID、密码、私钥或 Token）。部署时自动在新 VPS 生成全新独立凭据与 EC P-256 自签证书，完整复刻 `sb.json`、SFA `sbox.json`、Clash Verge `clmi.yaml` 及 `jhsub.txt` 订阅服务。

## 一键命令（Public 公开仓库）

### 新 VPS 一键部署
~~~bash
H="https"; R="raw.githubusercontent.com/Chaobin8/my-singbox-setup/main"; bash <(curl -fsSL "${H}://${R}/install.sh")
~~~

如系统提示缺少 `curl`（最小化安装的 Ubuntu），先执行：
~~~bash
apt-get update -qq && apt-get install -y -qq curl
~~~

可选参数（示例，可组合放在 `bash` 前面）：
- 手动指定公网 IPv4：`H="https"; R="raw.githubusercontent.com/Chaobin8/my-singbox-setup/main"; VPS_IP=你的IP bash <(curl -fsSL "${H}://${R}/install.sh")`
- 自定义订阅端口：`H="https"; R="raw.githubusercontent.com/Chaobin8/my-singbox-setup/main"; SUB_PORT=10681 bash <(curl -fsSL "${H}://${R}/install.sh")`
- 强制重装（自动备份旧 `/etc/s-box`）：`H="https"; R="raw.githubusercontent.com/Chaobin8/my-singbox-setup/main"; FORCE=1 bash <(curl -fsSL "${H}://${R}/install.sh")`
- 指定 `sing-box` 版本：`H="https"; R="raw.githubusercontent.com/Chaobin8/my-singbox-setup/main"; SB_VERSION=版本号 bash <(curl -fsSL "${H}://${R}/install.sh")`

### 单独开启 BBR+fq 与 16MB UDP 缓冲
~~~bash
H="https"; R="raw.githubusercontent.com/Chaobin8/my-singbox-setup/main"; bash <(curl -fsSL "${H}://${R}/scripts/bbr.sh")
~~~

### 一键安全卸载
~~~bash
H="https"; R="raw.githubusercontent.com/Chaobin8/my-singbox-setup/main"; bash <(curl -fsSL "${H}://${R}/scripts/uninstall.sh")
~~~

## 常用管理命令
- `sb`：打开 11 项定制管理菜单
- `sb --check`：只读体检与查看订阅链接
- `sb --sync`：同步 `sb.json` 到客户端配置并校验
- `sb --update-srs`：手动立即更新 `geosite-cn` / `geoip-cn`
- `systemctl status sing-box sbox-sub`：查看服务状态
- `tail -n 20 /var/log/update-srs.log && crontab -l`：查看每日 04:17 自动更新日志与定时任务
- `iptables -t nat -S PREROUTING`：查看 Hysteria2 端口跳跃规则
