{
  "log": {
    "disabled": false,
    "level": "warn",
    "timestamp": true
  },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-sb",
      "listen": "0.0.0.0",
      "listen_port": 443,
      "users": [
        {
          "uuid": "__VLESS_UUID__",
          "flow": "xtls-rprx-vision"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "__REALITY_SNI__",
        "reality": {
          "enabled": true,
          "handshake": {
            "server": "__REALITY_SNI__",
            "server_port": 443
          },
          "private_key": "__REALITY_PRIVATE_KEY__",
          "short_id": [
            "__REALITY_SHORT_ID__"
          ]
        }
      }
    },
    {
      "type": "vmess",
      "tag": "vmess-sb",
      "listen": "0.0.0.0",
      "listen_port": 2095,
      "users": [
        {
          "uuid": "__VMESS_UUID__",
          "alterId": 0
        }
      ],
      "transport": {
        "type": "ws",
        "path": "__VMESS_WS_PATH__",
        "max_early_data": 2048,
        "early_data_header_name": "Sec-WebSocket-Protocol"
      },
      "tls": {
        "enabled": false
      }
    },
    {
      "type": "hysteria2",
      "tag": "hy2-sb",
      "listen": "0.0.0.0",
      "listen_port": 8443,
      "users": [
        {
          "password": "__HY2_PASSWORD__"
        }
      ],
      "ignore_client_bandwidth": false,
      "tls": {
        "enabled": true,
        "alpn": [
          "h3"
        ],
        "certificate_path": "/etc/s-box/cert.pem",
        "key_path": "/etc/s-box/private.key"
      },
      "obfs": {
        "type": "salamander",
        "password": "__HY2_OBFS_PASSWORD__"
      },
      "bbr_profile": "aggressive"
    },
    {
      "type": "tuic",
      "tag": "tuic5-sb",
      "listen": "0.0.0.0",
      "listen_port": 52878,
      "users": [
        {
          "uuid": "__TUIC_UUID__",
          "password": "__TUIC_PASSWORD__"
        }
      ],
      "congestion_control": "bbr",
      "tls": {
        "enabled": true,
        "alpn": [
          "h3"
        ],
        "certificate_path": "/etc/s-box/cert.pem",
        "key_path": "/etc/s-box/private.key"
      }
    },
    {
      "type": "anytls",
      "tag": "anytls-sb",
      "listen": "0.0.0.0",
      "listen_port": 50805,
      "users": [
        {
          "password": "__ANYTLS_PASSWORD__"
        }
      ],
      "padding_scheme": [],
      "tls": {
        "enabled": true,
        "certificate_path": "/etc/s-box/cert.pem",
        "key_path": "/etc/s-box/private.key"
      }
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "rules": [
      {
        "action": "sniff"
      },
      {
        "outbound": "direct",
        "network": "udp,tcp"
      }
    ]
  }
}
