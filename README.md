# my-singbox-setup

自用脱敏 `sing-box` 一键部署模板仓库（不含真实 IP、UUID、密码、私钥或 Token）。部署时自动在新 VPS 生成全新独立凭据与 EC P-256 自签证书。

## 一键命令（Public 公开仓库）

### 新 VPS 一键部署
```bash
bash <(curl -fsSL [https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh](https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh))
```
常用可选参数（放在 `bash` 前面）：
- 手动指定 IP：`VPS_IP=你的IP`
- 自定义订阅端口：`SUB_PORT=10681`
- 强行重装（自动备份）：`FORCE=1`

### 单独开启 BBR+fq 与 16MB UDP 缓冲
```bash
bash <(curl -fsSL [https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/bbr.sh](https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/bbr.sh))
```

### 一键安全卸载
```bash
bash <(curl -fsSL [https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/uninstall.sh](https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/scripts/uninstall.sh))
```

## 常用管理命令
- `sb`：打开 11 项定制管理菜单
- `sb --check`：只读体检与查看订阅链接
- `sb --sync`：同步 `sb.json` 到客户端配置并校验
- `sb --update-srs`：手动立即更新 `geosite-cn` / `geoip-cn`
- `systemctl status sing-box sbox-sub`：查看服务状态
- `tail -n 20 /var/log/update-srs.log`：查看每日 04:17 自动更新日志
