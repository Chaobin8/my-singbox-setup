mixed-port: 7890
allow-lan: false
mode: rule
log-level: warning
ipv6: false
unified-delay: true
tcp-concurrent: true
find-process-mode: 'off'
profile:
  store-selected: true
  store-fake-ip: true
sniffer:
  enable: true
  force-dns-mapping: true
  parse-pure-ip: true
  override-destination: false
  sniff:
    HTTP:
      ports:
      - 80
      override-destination: true
    TLS:
      ports:
      - 443
      - 8443
    QUIC:
      ports:
      - 443
      - 8443
  skip-domain:
  - Mijia Cloud
  - +.push.apple.com
dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
  - '*.lan'
  - '*.local'
  - '*.localhost'
  - time.*.com
  - ntp.*.com
  - +.ntp.org
  - +.msftconnecttest.com
  - +.msftncsi.com
  - localhost.ptlogin2.qq.com
  - +.market.xiaomi.com
  - geosite:private
  - geosite:cn
  respect-rules: true
  default-nameserver:
  - 223.5.5.5
  - 119.29.29.29
  proxy-server-nameserver:
  - 223.5.5.5
  - 119.29.29.29
  direct-nameserver:
  - 223.5.5.5
  - 119.29.29.29
  nameserver:
  - https://8.8.8.8/dns-query
  - https://1.1.1.1/dns-query
  nameserver-policy:
    +.googleapis.cn:
    - https://8.8.8.8/dns-query
    - https://1.1.1.1/dns-query
    +.gstatic.cn:
    - https://8.8.8.8/dns-query
    - https://1.1.1.1/dns-query
    +.ggpht.cn:
    - https://8.8.8.8/dns-query
    - https://1.1.1.1/dns-query
    +.gvt1-cn.com:
    - https://8.8.8.8/dns-query
    - https://1.1.1.1/dns-query
    +.gvt2-cn.com:
    - https://8.8.8.8/dns-query
    - https://1.1.1.1/dns-query
    +.gvt3-cn.com:
    - https://8.8.8.8/dns-query
    - https://1.1.1.1/dns-query
    +.xn--ngstr-cn-8za9o.com:
    - https://8.8.8.8/dns-query
    - https://1.1.1.1/dns-query
    geosite:private:
    - 223.5.5.5
    - 119.29.29.29
    geosite:cn:
    - 223.5.5.5
    - 119.29.29.29
proxies:
- name: 🇯🇵 Hysteria2
  type: hysteria2
  server: __VPS_IP__
  port: 8443
  ports: __HY2_HOP_RANGE_DASH__
  hop-interval: 30
  password: __HY2_PASSWORD__
  obfs: salamander
  obfs-password: __HY2_OBFS_PASSWORD__
  sni: www.bing.com
  skip-cert-verify: false
  fingerprint: __CERT_SHA256_FP__
  alpn:
  - h3
  udp: true
- name: 🇯🇵 VLESS
  type: vless
  server: __VPS_IP__
  port: 443
  uuid: __VLESS_UUID__
  network: tcp
  tls: true
  udp: true
  flow: xtls-rprx-vision
  servername: __REALITY_SNI__
  client-fingerprint: chrome
  reality-opts:
    public-key: __REALITY_PUBLIC_KEY__
    short-id: __REALITY_SHORT_ID__
- name: 🇯🇵 AnyTLS
  type: anytls
  server: __VPS_IP__
  port: 50805
  password: __ANYTLS_PASSWORD__
  client-fingerprint: chrome
  udp: true
  idle-session-check-interval: 10
  idle-session-timeout: 20
  min-idle-session: 1
  sni: www.bing.com
  skip-cert-verify: false
  fingerprint: __CERT_SHA256_FP__
- name: 🇯🇵 TUIC5
  type: tuic
  server: __VPS_IP__
  port: 52878
  uuid: __TUIC_UUID__
  password: __TUIC_PASSWORD__
  congestion-controller: bbr
  udp-relay-mode: native
  reduce-rtt: false
  heartbeat-interval: 10000
  sni: www.bing.com
  skip-cert-verify: false
  fingerprint: __CERT_SHA256_FP__
  alpn:
  - h3
  udp: true
- name: 🇯🇵 VMess
  type: vmess
  server: __VPS_IP__
  port: 2095
  uuid: __VMESS_UUID__
  alterId: 0
  cipher: auto
  udp: true
  tls: false
  network: ws
  ws-opts:
    path: __VMESS_WS_PATH__
proxy-groups:
- name: 节点选择
  type: select
  proxies:
  - 自动选择
  - 🇯🇵 Hysteria2
  - 🇯🇵 VLESS
  - 🇯🇵 AnyTLS
  - 🇯🇵 TUIC5
  - 🇯🇵 VMess
- name: 自动选择
  type: url-test
  proxies:
  - 🇯🇵 VLESS
  - 🇯🇵 AnyTLS
  - 🇯🇵 Hysteria2
  url: https://www.gstatic.com/generate_204
  interval: 300
  tolerance: 150
  lazy: true
  hidden: false
- name: GLOBAL
  type: select
  proxies:
  - 节点选择
  - 自动选择
  - 🇯🇵 Hysteria2
  - 🇯🇵 VLESS
  - 🇯🇵 AnyTLS
  - 🇯🇵 TUIC5
  - 🇯🇵 VMess
  - DIRECT
rules:
- DST-PORT,853,REJECT
- IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
- IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
- IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
- IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
- IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
- IP-CIDR,169.254.0.0/16,DIRECT,no-resolve
- GEOSITE,private,DIRECT
- IP-CIDR,__VPS_IP__/32,DIRECT,no-resolve
- AND,((NETWORK,UDP),(DST-PORT,123)),DIRECT
- AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,googleapis.cn)),REJECT
- AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,gstatic.cn)),REJECT
- AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,ggpht.cn)),REJECT
- AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,gvt1-cn.com)),REJECT
- AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,gvt2-cn.com)),REJECT
- AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,gvt3-cn.com)),REJECT
- AND,((NETWORK,UDP),(DST-PORT,443),(DOMAIN-SUFFIX,xn--ngstr-cn-8za9o.com)),REJECT
- DOMAIN-SUFFIX,googleapis.cn,节点选择
- DOMAIN-SUFFIX,gstatic.cn,节点选择
- DOMAIN-SUFFIX,ggpht.cn,节点选择
- DOMAIN-SUFFIX,gvt1-cn.com,节点选择
- DOMAIN-SUFFIX,gvt2-cn.com,节点选择
- DOMAIN-SUFFIX,gvt3-cn.com,节点选择
- DOMAIN-SUFFIX,xn--ngstr-cn-8za9o.com,节点选择
- IP-CIDR,91.108.4.0/22,节点选择,no-resolve
- IP-CIDR,91.108.8.0/22,节点选择,no-resolve
- IP-CIDR,91.108.12.0/22,节点选择,no-resolve
- IP-CIDR,91.108.16.0/22,节点选择,no-resolve
- IP-CIDR,91.108.20.0/22,节点选择,no-resolve
- IP-CIDR,91.108.56.0/22,节点选择,no-resolve
- IP-CIDR,149.154.160.0/20,节点选择,no-resolve
- IP-CIDR,91.105.192.0/23,节点选择,no-resolve
- IP-CIDR,185.76.151.0/24,节点选择,no-resolve
- IP-CIDR,95.161.64.0/20,节点选择,no-resolve
- GEOSITE,cn,DIRECT
- GEOIP,CN,DIRECT,no-resolve
- AND,((NETWORK,UDP),(DST-PORT,443)),REJECT
- MATCH,节点选择
