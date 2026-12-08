#!/usr/bin/env bash
# ============================================================================
#  SAMENI VPN — نصب سرور اختصاصی (Xray)
#  اوبونتو 20.04+ / دبیان 11+  (با دسترسی root)
#
#  استفاده:
#     bash sameni-server-setup.sh                      # حالت پایه (بدون دامنه)
#     bash sameni-server-setup.sh --domain vpn.me.com  # + اتصال WS/TLS (برای CDN)
#     bash sameni-server-setup.sh --sni www.cloudflare.com
#     bash sameni-server-setup.sh --uninstall
#
#  خروجی: چند لینک با روش‌های مختلف (Reality-TCP، Reality-gRPC، و در صورت
#  وجود دامنه WS+TLS). همه را در اپ، بخش «سرور اختصاصی» اضافه کنید؛ اپ
#  خودش سریع‌ترین/سالم‌ترین را انتخاب و در صورت قطع شدن جابه‌جا می‌شود.
# ============================================================================
set -euo pipefail

SNI="www.microsoft.com"
DOMAIN=""
EMAIL=""
UNINSTALL=0
REALITY_PORT=443
GRPC_PORT=8443
WS_PORT=2096
CONF_DIR=/usr/local/etc/xray
STATE="$CONF_DIR/sameni.env"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sni) SNI="${2:?}"; shift 2 ;;
    --domain) DOMAIN="${2:?}"; shift 2 ;;
    --email) EMAIL="${2:?}"; shift 2 ;;
    --uninstall) UNINSTALL=1; shift ;;
    *) echo "گزینهٔ ناشناخته: $1"; exit 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || { echo "این اسکریپت را با root اجرا کنید (sudo -i)."; exit 1; }

if [[ $UNINSTALL -eq 1 ]]; then
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge || true
  rm -f /root/sameni-links.txt "$STATE" /etc/sysctl.d/99-sameni-bbr.conf
  rm -rf /etc/systemd/system/xray.service.d
  systemctl daemon-reload || true
  echo "حذف شد."
  exit 0
fi

echo "▶ نصب پیش‌نیازها..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y >/dev/null
apt-get install -y curl jq openssl qrencode socat ca-certificates >/dev/null

echo "▶ فعال‌سازی BBR (سرعت بهتر)..."
cat >/etc/sysctl.d/99-sameni-bbr.conf <<'SYS'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
SYS
sysctl --system >/dev/null 2>&1 || true

echo "▶ نصب Xray..."
bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install >/dev/null
XRAY=/usr/local/bin/xray
[[ -x $XRAY ]] || { echo "نصب Xray ناموفق بود."; exit 1; }

# اگر قبلاً نصب شده، همان کلیدها حفظ می‌شود تا لینک‌ها عوض نشوند
if [[ -f $STATE ]]; then
  # shellcheck disable=SC1090
  source "$STATE"
fi
if [[ -z "${UUID:-}" || -z "${PRIV:-}" || -z "${PUB:-}" || -z "${SID:-}" ]]; then
  UUID=$($XRAY uuid)
  KEYS=$($XRAY x25519)
  PRIV=$(echo "$KEYS" | awk -F': *' 'tolower($1) ~ /private/ {print $2; exit}')
  PUB=$(echo "$KEYS"  | awk -F': *' 'tolower($1) ~ /public|password/ {print $2; exit}')
  SID=$(openssl rand -hex 8)
  [[ -n "$PRIV" && -n "$PUB" ]] || { echo "ساخت کلید ناموفق بود."; exit 1; }
  mkdir -p "$CONF_DIR"
  printf 'UUID=%s\nPRIV=%s\nPUB=%s\nSID=%s\n' "$UUID" "$PRIV" "$PUB" "$SID" >"$STATE"
  chmod 600 "$STATE"
fi

IP=$(curl -4 -fsS --max-time 10 https://api.ipify.org || curl -4 -fsS --max-time 10 https://ifconfig.me || true)
[[ -n "$IP" ]] || { echo "IP عمومی سرور پیدا نشد."; exit 1; }

# ---------- گواهی TLS (اختیاری، فقط با --domain) ----------
if [[ -n "$DOMAIN" ]]; then
  echo "▶ دریافت گواهی TLS برای $DOMAIN ..."
  RESOLVED=$(getent ahostsv4 "$DOMAIN" | awk 'NR==1{print $1}' || true)
  if [[ "$RESOLVED" != "$IP" ]]; then
    echo "⚠ رکورد A دامنه ($RESOLVED) با IP سرور ($IP) یکی نیست."
    echo "  اگر از Cloudflare با ابر نارنجی استفاده می‌کنید، موقتاً آن را خاکستری کنید و دوباره اجرا کنید."
    echo "  اتصال WS/TLS فعلاً ساخته نمی‌شود."
    DOMAIN=""
  else
    if [[ ! -x /root/.acme.sh/acme.sh ]]; then
      curl -fsSL https://get.acme.sh | sh -s email="${EMAIL:-admin@$DOMAIN}" >/dev/null
    fi
    ACME=/root/.acme.sh/acme.sh
    $ACME --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
    mkdir -p /etc/xray
    if $ACME --issue -d "$DOMAIN" --standalone --keylength ec-256 >/dev/null 2>&1 || [[ -d /root/.acme.sh/${DOMAIN}_ecc ]]; then
      $ACME --install-cert -d "$DOMAIN" --ecc \
        --fullchain-file /etc/xray/cert.pem --key-file /etc/xray/key.pem \
        --reloadcmd "chmod 644 /etc/xray/key.pem; systemctl restart xray || true" >/dev/null 2>&1
      chmod 644 /etc/xray/key.pem
    else
      echo "⚠ دریافت گواهی ناموفق بود (پورت 80 باز باشد). WS/TLS ساخته نمی‌شود."
      DOMAIN=""
    fi
  fi
fi

echo "▶ ساخت تنظیمات..."
jq -n --arg uuid "$UUID" --arg priv "$PRIV" --arg sid "$SID" --arg sni "$SNI" \
  --arg domain "$DOMAIN" \
  --argjson rp "$REALITY_PORT" --argjson gp "$GRPC_PORT" --argjson wp "$WS_PORT" '
  def sniff: {enabled:true, destOverride:["http","tls"]};
  def reality($net): {
    network:$net, security:"reality",
    realitySettings:{show:false, dest:($sni+":443"), xver:0,
      serverNames:[$sni], privateKey:$priv, shortIds:[$sid]}
  };
  {
    log:{loglevel:"warning"},
    inbounds: ([
      {tag:"reality-tcp", listen:"0.0.0.0", port:$rp, protocol:"vless",
       settings:{clients:[{id:$uuid, flow:"xtls-rprx-vision"}], decryption:"none"},
       streamSettings: reality("tcp"), sniffing: sniff},
      {tag:"reality-grpc", listen:"0.0.0.0", port:$gp, protocol:"vless",
       settings:{clients:[{id:$uuid}], decryption:"none"},
       streamSettings: (reality("grpc") + {grpcSettings:{serviceName:"sameni"}}),
       sniffing: sniff}
    ] + (if $domain != "" then [
      {tag:"ws-tls", listen:"0.0.0.0", port:$wp, protocol:"vless",
       settings:{clients:[{id:$uuid}], decryption:"none"},
       streamSettings:{network:"ws", security:"tls",
         tlsSettings:{alpn:["http/1.1"],
           certificates:[{certificateFile:"/etc/xray/cert.pem", keyFile:"/etc/xray/key.pem"}]},
         wsSettings:{path:"/sameni"}},
       sniffing: sniff}
    ] else [] end)),
    outbounds:[{tag:"direct", protocol:"freedom"}, {tag:"block", protocol:"blackhole"}],
    routing:{domainStrategy:"IPIfNonMatch", rules:[
      {type:"field", ip:["geoip:private"], outboundTag:"block"},
      {type:"field", protocol:["bittorrent"], outboundTag:"block"}
    ]}
  }' >"$CONF_DIR/config.json"

"$XRAY" run -test -config "$CONF_DIR/config.json" >/dev/null || {
  echo "تنظیمات معتبر نیست:"; "$XRAY" run -test -config "$CONF_DIR/config.json"; exit 1; }

# راه‌اندازی مجدد خودکار در صورت هر مشکلی
mkdir -p /etc/systemd/system/xray.service.d
cat >/etc/systemd/system/xray.service.d/override.conf <<'UNIT'
[Service]
Restart=always
RestartSec=3
LimitNOFILE=1048576
UNIT
systemctl daemon-reload
systemctl enable xray >/dev/null 2>&1
systemctl restart xray
sleep 2
systemctl is-active --quiet xray || { echo "Xray اجرا نشد:"; journalctl -u xray -n 20 --no-pager; exit 1; }

# فایروال سیستم (اگر ufw فعال باشد)
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow "$REALITY_PORT"/tcp >/dev/null
  ufw allow "$GRPC_PORT"/tcp >/dev/null
  [[ -n "$DOMAIN" ]] && ufw allow "$WS_PORT"/tcp >/dev/null && ufw allow 80/tcp >/dev/null
fi

# ---------- لینک‌ها ----------
L1="vless://$UUID@$IP:$REALITY_PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp&headerType=none#Sameni-Reality"
L2="vless://$UUID@$IP:$GRPC_PORT?encryption=none&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=grpc&serviceName=sameni&mode=gun#Sameni-gRPC"
{
  echo "$L1"
  echo "$L2"
  if [[ -n "$DOMAIN" ]]; then
    echo "vless://$UUID@$DOMAIN:$WS_PORT?encryption=none&security=tls&sni=$DOMAIN&fp=chrome&alpn=http%2F1.1&type=ws&host=$DOMAIN&path=%2Fsameni#Sameni-WS"
  fi
} >/root/sameni-links.txt

echo
echo "════════════════════════════════════════════════════"
echo " ✅ سرور آماده است. لینک‌ها (در /root/sameni-links.txt هم ذخیره شد):"
echo "════════════════════════════════════════════════════"
cat /root/sameni-links.txt
echo
qrencode -t ANSIUTF8 "$L1" || true
echo
echo "نکته: پورت‌های $REALITY_PORT و $GRPC_PORT (و 80/$WS_PORT برای دامنه) باید در فایروال پنل"
echo "سرویس‌دهندهٔ VPS هم باز باشند. همهٔ خط‌ها را کپی کنید و در اپ:"
echo "   تنظیمات ← سرور اختصاصی ← افزودن"
