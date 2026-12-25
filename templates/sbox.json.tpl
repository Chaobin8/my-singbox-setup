{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "http_clients": [
    {
      "tag": "rule-set-direct"
    }
  ],
  "dns": {
    "servers": [
      {
        "type": "fakeip",
        "tag": "fakeip",
        "inet4_range": "198.18.0.0/15"
      },
      {
        "type": "udp",
        "tag": "dns-cn",
        "server": "223.5.5.5",
        "server_port": 53
      },
      {
        "type": "https",
        "tag": "dns-proxy",
        "server": "8.8.8.8",
        "detour": "节点选择"
      }
    ],
    "rules": [
      {
        "clash_mode": "Direct",
        "action": "route",
        "server": "dns-cn"
      },
      {
        "clash_mode": "Global",
        "query_type": [
          "A",
          "AAAA"
        ],
        "action": "route",
        "server": "fakeip"
      },
      {
        "clash_mode": "Global",
        "action": "route",
        "server": "dns-proxy"
      },
      {
        "domain_suffix": [
          "google.com",
          "googleplay.com",
          "googleapis.com",
          "googleapis.cn",
          "gstatic.com",
          "gstatic.cn",
          "googleusercontent.com",
          "ggpht.com",
          "ggpht.cn",
          "gvt1.com",
          "gvt2.com",
          "gvt3.com",
          "gvt1-cn.com",
          "gvt2-cn.com",
          "gvt3-cn.com",
          "xn--ngstr-lra8j.com",
          "xn--ngstr-cn-8za9o.com",
          "googlezip.net",
          "android.com",
          "1e100.net",
          "telegram.org",
          "t.me",
          "telegram.me",
          "telesco.pe",
          "telegra.ph",
          "tdesktop.com",
          "telegram.dog",
          "cdn-telegram.org"
        ],
        "query_type": [
          "A",
          "AAAA"
        ],
        "action": "route",
        "server": "fakeip"
      },
      {
        "domain_suffix": [
          "google.com",
          "googleplay.com",
          "googleapis.com",
          "googleapis.cn",
          "gstatic.com",
          "gstatic.cn",
          "googleusercontent.com",
          "ggpht.com",
          "ggpht.cn",
          "gvt1.com",
          "gvt2.com",
          "gvt3.com",
          "gvt1-cn.com",
          "gvt2-cn.com",
          "gvt3-cn.com",
          "xn--ngstr-lra8j.com",
          "xn--ngstr-cn-8za9o.com",
          "googlezip.net",
          "android.com",
          "1e100.net",
          "telegram.org",
          "t.me",
          "telegram.me",
          "telesco.pe",
          "telegra.ph",
          "tdesktop.com",
          "telegram.dog",
          "cdn-telegram.org"
        ],
        "action": "route",
        "server": "dns-proxy"
      },
      {
        "rule_set": [
          "geosite-cn"
        ],
        "action": "route",
        "server": "dns-cn"
      },
      {
        "domain_suffix": [
          "lan",
          "local",
          "localhost",
          "msftconnecttest.com",
          "msftncsi.com",
          "ptlogin2.qq.com",
          "market.xiaomi.com",
          "ntp.org",
          "time.apple.com",
          "time.windows.com",
          "ntp.aliyun.com",
          "ntp.tencent.com"
        ],
        "action": "route",
        "server": "dns-cn"
      },
      {
        "query_type": [
          "A",
          "AAAA"
        ],
        "action": "route",
        "server": "fakeip"
      }
    ],
    "final": "dns-proxy",
    "strategy": "ipv4_only",
    "cache_capacity": 4096,
    "optimistic": {
      "enabled": true,
      "timeout": "72h"
    },
    "timeout": "5s",
    "reverse_mapping": true
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "address": [
        "172.19.0.1/30"
      ],
      "auto_route": true,
      "strict_route": false,
      "mtu": 1360
    }
  ],
  "route": {
    "default_http_client": "rule-set-direct",
    "default_domain_resolver": "dns-cn",
    "auto_detect_interface": true,
    "rule_set": [
      {
        "tag": "geosite-cn",
        "type": "remote",
        "format": "binary",
        "url": "http://__VPS_IP__:__SUB_PORT__/srs/geosite-cn.srs",
        "update_interval": "168h"
      },
      {
        "tag": "geoip-cn",
        "type": "remote",
        "format": "binary",
        "url": "http://__VPS_IP__:__SUB_PORT__/srs/geoip-cn.srs",
        "update_interval": "168h"
      }
    ],
    "rules": [
      {
        "action": "sniff"
      },
      {
        "type": "logical",
        "mode": "or",
        "rules": [
          {
            "protocol": [
              "dns"
            ]
          },
          {
            "port": 53
          }
        ],
        "action": "hijack-dns"
      },
      {
        "network": [
          "tcp",
          "udp"
        ],
        "port": 853,
        "action": "reject"
      },
      {
        "ip_is_private": true,
        "action": "route",
        "outbound": "direct"
      },
      {
        "ip_cidr": [
          "__VPS_IP__/32"
        ],
        "action": "route",
        "outbound": "direct"
      },
      {
        "network": [
          "udp"
        ],
        "port": 123,
        "action": "route",
        "outbound": "direct"
      },
      {
        "clash_mode": "Global",
        "network": [
          "udp"
        ],
        "port": 443,
        "action": "reject"
      },
      {
        "clash_mode": "Global",
        "action": "route",
        "outbound": "节点选择"
      },
      {
        "clash_mode": "Direct",
        "action": "route",
        "outbound": "direct"
      },
      {
        "domain_suffix": [
          "google.com",
          "googleplay.com",
          "googleapis.com",
          "googleapis.cn",
          "gstatic.com",
          "gstatic.cn",
          "googleusercontent.com",
          "ggpht.com",
          "ggpht.cn",
          "gvt1.com",
          "gvt2.com",
          "gvt3.com",
          "gvt1-cn.com",
          "gvt2-cn.com",
          "gvt3-cn.com",
          "xn--ngstr-lra8j.com",
          "xn--ngstr-cn-8za9o.com",
          "googlezip.net",
          "android.com",
          "1e100.net"
        ],
        "network": [
          "udp"
        ],
        "port": 443,
        "action": "reject"
      },
      {
        "domain_suffix": [
          "google.com",
          "googleplay.com",
          "googleapis.com",
          "googleapis.cn",
          "gstatic.com",
          "gstatic.cn",
          "googleusercontent.com",
          "ggpht.com",
          "ggpht.cn",
          "gvt1.com",
          "gvt2.com",
          "gvt3.com",
          "gvt1-cn.com",
          "gvt2-cn.com",
          "gvt3-cn.com",
          "xn--ngstr-lra8j.com",
          "xn--ngstr-cn-8za9o.com",
          "googlezip.net",
          "android.com",
          "1e100.net",
          "telegram.org",
          "t.me",
          "telegram.me",
          "telesco.pe",
          "telegra.ph",
          "tdesktop.com",
          "telegram.dog",
          "cdn-telegram.org"
        ],
        "action": "route",
        "outbound": "节点选择"
      },
      {
        "ip_cidr": [
          "91.108.4.0/22",
          "91.108.8.0/22",
          "91.108.12.0/22",
          "91.108.16.0/22",
          "91.108.20.0/22",
          "91.108.56.0/22",
          "149.154.160.0/20",
          "91.105.192.0/23",
          "185.76.151.0/24",
          "95.161.64.0/20"
        ],
        "action": "route",
        "outbound": "节点选择"
      },
      {
        "rule_set": [
          "geosite-cn",
          "geoip-cn"
        ],
        "action": "route",
        "outbound": "direct"
      },
      {
        "network": [
          "udp"
        ],
        "port": 443,
        "action": "reject"
      }
    ],
    "final": "节点选择"
  },
  "experimental": {
    "cache_file": {
      "enabled": true,
      "store_dns": true,
      "store_fakeip": true
    },
    "clash_api": {
      "external_controller": "127.0.0.1:9090",
      "external_ui": "ui",
      "default_mode": "Rule"
    }
  },
  "outbounds": [
    {
      "tag": "节点选择",
      "type": "selector",
      "default": "自动选择",
      "outbounds": [
        "自动选择",
        "🇯🇵 Hysteria2",
        "🇯🇵 VLESS",
        "🇯🇵 AnyTLS",
        "🇯🇵 TUIC5",
        "🇯🇵 VMess"
      ]
    },
    {
      "tag": "自动选择",
      "type": "urltest",
      "outbounds": [
        "🇯🇵 VLESS",
        "🇯🇵 AnyTLS",
        "🇯🇵 Hysteria2"
      ],
      "url": "https://www.gstatic.com/generate_204",
      "interval": "5m",
      "tolerance": 150,
      "idle_timeout": "30m",
      "interrupt_exist_connections": false
    },
    {
      "type": "hysteria2",
      "tag": "🇯🇵 Hysteria2",
      "server": "__VPS_IP__",
      "server_port": 8443,
      "password": "__HY2_PASSWORD__",
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "insecure": false,
        "alpn": [
          "h3"
        ],
        "certificate": "__CERT_PEM_LINES__"
      },
      "obfs": {
        "type": "salamander",
        "password": "__HY2_OBFS_PASSWORD__"
      },
      "server_ports": [
        "__HY2_HOP_RANGE__"
      ],
      "hop_interval": "30s",
      "hop_interval_max": "90s"
    },
    {
      "type": "vless",
      "tag": "🇯🇵 VLESS",
      "server": "__VPS_IP__",
      "server_port": 443,
      "uuid": "__VLESS_UUID__",
      "flow": "xtls-rprx-vision",
      "tls": {
        "enabled": true,
        "server_name": "__REALITY_SNI__",
        "utls": {
          "enabled": true,
          "fingerprint": "chrome"
        },
        "reality": {
          "enabled": true,
          "public_key": "__REALITY_PUBLIC_KEY__",
          "short_id": "__REALITY_SHORT_ID__"
        }
      },
      "tcp_fast_open": false,
      "tcp_multi_path": false,
      "tcp_keep_alive": "15s",
      "tcp_keep_alive_interval": "5s"
    },
    {
      "type": "anytls",
      "tag": "🇯🇵 AnyTLS",
      "server": "__VPS_IP__",
      "server_port": 50805,
      "password": "__ANYTLS_PASSWORD__",
      "idle_session_check_interval": "10s",
      "idle_session_timeout": "20s",
      "tcp_keep_alive": "15s",
      "tcp_keep_alive_interval": "5s",
      "min_idle_session": 1,
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "insecure": false,
        "certificate": "__CERT_PEM_LINES__",
        "utls": {
          "enabled": true,
          "fingerprint": "chrome"
        }
      }
    },
    {
      "type": "tuic",
      "tag": "🇯🇵 TUIC5",
      "server": "__VPS_IP__",
      "server_port": 52878,
      "uuid": "__TUIC_UUID__",
      "password": "__TUIC_PASSWORD__",
      "congestion_control": "bbr",
      "udp_relay_mode": "native",
      "udp_over_stream": false,
      "zero_rtt_handshake": false,
      "heartbeat": "10s",
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "insecure": false,
        "alpn": [
          "h3"
        ],
        "certificate": "__CERT_PEM_LINES__"
      }
    },
    {
      "type": "vmess",
      "tag": "🇯🇵 VMess",
      "server": "__VPS_IP__",
      "server_port": 2095,
      "uuid": "__VMESS_UUID__",
      "security": "auto",
      "alter_id": 0,
      "transport": {
        "type": "ws",
        "path": "__VMESS_WS_PATH__"
      },
      "tcp_keep_alive": "15s",
      "tcp_keep_alive_interval": "5s"
    },
    {
      "type": "direct",
      "tag": "direct"
    }
  ]
}
