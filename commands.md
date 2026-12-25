# 一键安装、一键生成、常用命令

命令按已经是 root 来写，不加 sudo。不要用 `bash <(curl ...)`。

## 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | bash
```

装完会自动生成服务端 `sb.json`，以及 SFA / SFW 的 `sbox.json`、Clash 的 `clmi.yaml`、小火箭的 `jhsub.txt`。

可选：

```bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | VPS_IP=1.2.3.4 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | SUB_PORT=10681 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | FORCE=1 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | SB_VERSION=1.14.11 bash
curl -fsSL https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/install.sh | REALITY_SNI=updates.cdn-apple.com bash
```

## 一键生成客户端配置

用服务端配置重新生成 SFA / SFW、Clash、小火箭订阅：

```bash
sb --sync
```

生成出来的文件：

```text
/etc/s-box/sbox.json
/etc/s-box/clmi.yaml
/etc/s-box/jhsub.txt
/root/websbox/<订阅路径>/sbox.json
/root/websbox/<订阅路径>/clmi.yaml
/root/websbox/<订阅路径>/jhsub.txt
```

看订阅链接：

```bash
sb --check
```

## 常用命令

```bash
sb
sb --check
sb --sync
sb --update-srs
systemctl status sing-box sbox-sub --no-pager
systemctl restart sing-box sbox-sub
journalctl -u sing-box -n 50 --no-pager
/etc/s-box/sing-box check -c /etc/s-box/sb.json
/etc/s-box/sing-box check -c /etc/s-box/sbox.json
iptables -t nat -S PREROUTING
crontab -l
openssl x509 -in /etc/s-box/cert.pem -noout -enddate
```

菜单：`sb` 后按编号。

| 编号 | 作用 |
|------|------|
| 1 | 体检，看订阅链接 |
| 2 | 一键生成 sbox.json、clmi.yaml、jhsub.txt |
| 3 | 改 Hysteria2 跳跃间隔 |
| 4 | 改自动选择 |
| 5 | 改端口 |
| 6 | 改 Reality 伪装域名，输入 auto 测速 |
| 7 | 轮换凭据和订阅路径 |
| 8 | 重启、停止、看日志 |
| 9 | 更新内核 |
| 10 | 更新分流规则 |
| 11 | 恢复备份 |
| 0 | 退出 |
