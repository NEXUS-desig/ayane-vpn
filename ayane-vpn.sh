#!/usr/bin/env bash
# ==============================================================================
#  AYANE VPN · 绫音节点一键部署
#  VLESS + Reality（TCP） · Hysteria2（UDP） · 3x-ui 管理面板
#
#  443 端口 SNI 复用：带 SNI 的 TLS → Xray Reality；无 SNI（IP 直连）→ 3x-ui 面板
#  VLESS + Reality 由 3x-ui 统一管理（流量/用户/节点），Hysteria2 独立运行
#
#  用法：
#    sudo bash ayane-vpn.sh                 # 默认：TCP 443 + UDP 443 + 3x-ui 面板
#    sudo bash ayane-vpn.sh --no-panel      # 精简模式：不装 3x-ui，独立 Xray + Hysteria2
#    sudo bash ayane-vpn.sh --reality-port 8443 --hy2-port 8444
#    sudo bash ayane-vpn.sh --sni www.bing.com
#    sudo bash ayane-vpn.sh --panel-user admin --panel-password 'your-pass'
#    sudo bash ayane-vpn.sh --info          # 查看节点链接、面板地址与服务状态
#    sudo bash ayane-vpn.sh --reinstall     # 全部重装（密钥、密码、面板数据重置）
#    sudo bash ayane-vpn.sh --uninstall     # 卸载
#  环境变量：
#    GH_PROXY=https://gh-proxy.com/         # GitHub 加速前缀（留空=直连）
#    NO_COLOR=1                             # 关闭彩色输出
# ==============================================================================
set -euo pipefail

VERSION="2.0.0"
APP_NAME="AYANE VPN"

REALITY_PORT=443
HY2_PORT=443
SNI="www.microsoft.com"
HY2_SNI="www.microsoft.com"
MODE="install"
REINSTALL=0
NO_PANEL=0
PANEL_USER="admin"
PANEL_PASS=""
PANEL_WBP=""
GH_PROXY="${GH_PROXY-https://gh-proxy.com/}"

STATE_DIR="/etc/vpn-node"
LINKS_FILE="$STATE_DIR/links.txt"
META_FILE="$STATE_DIR/meta.env"

# 3x-ui / nginx 内部端口（仅本机监听）
XRAY_INTERNAL_PORT=10443
PANEL_INTERNAL_PORT=18443

XUI_FOLDER="/usr/local/x-ui"
XUI_SERVICE="/etc/systemd/system/x-ui.service"
XUI_INSTALL_URL="https://raw.githubusercontent.com/MHSanaei/3x-ui/master/install.sh"

XRAY_BIN="/usr/local/bin/xray"
XRAY_CONF_DIR="/usr/local/etc/xray"
XRAY_CONF="$XRAY_CONF_DIR/config.json"
HY_BIN="/usr/local/bin/hysteria"
HY_CONF_DIR="/etc/hysteria"
HY_CONF="$HY_CONF_DIR/config.yaml"
HY_USER="hysteria"

# ---------- 颜色 ----------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YLW=$'\033[33m'; C_CYN=$'\033[36m'; C_MAG=$'\033[35m'
    C_ORANGE=$'\033[38;5;209m'
else
    C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GRN=""; C_YLW=""; C_CYN=""; C_MAG=""; C_ORANGE=""
fi
info()  { printf '  %s▸%s %s\n' "$C_CYN" "$C_RESET" "$*"; }
ok()    { printf '  %s✓%s %s\n' "$C_GRN" "$C_RESET" "$*"; }
warn()  { printf '  %s!%s %s\n' "$C_YLW" "$C_RESET" "$*" >&2; }
die()   { printf '%s✗ 错误：%s%s\n' "$C_RED" "$*" "$C_RESET" >&2; exit 1; }
step()  { printf '\n%s%s%s\n' "$C_BOLD$C_ORANGE" "$*" "$C_RESET"; }

banner() {
    printf '%s' "$C_ORANGE"
    cat <<'EOF'
    ╭──────────────────────────────────────────────────────────────╮
    │                                                              │
    │      A Y A N E   V P N   ·   绫 音 节 点                     │
    │      VLESS + Reality  ·  Hysteria2  ·  3x-ui Panel           │
    │                                                              │
    ╰──────────────────────────────────────────────────────────────╯
EOF
    printf '%s' "$C_RESET"
    printf '  %sv%s · 443 SNI 复用 · 自签 HTTPS 面板 · 一键部署%s\n' "$C_DIM" "$VERSION" "$C_RESET"
}

usage() {
    awk 'NR==1 {next} /^#/ { line=$0; sub(/^# ?/, "", line); if (line !~ /^=+$/) print line; next } { exit }' "$0"
    exit 0
}

while [ $# -gt 0 ]; do
    case "$1" in
        --reality-port) REALITY_PORT="${2:?缺少端口}"; shift 2 ;;
        --hy2-port)     HY2_PORT="${2:?缺少端口}"; shift 2 ;;
        --sni)          SNI="${2:?缺少域名}"; HY2_SNI="$2"; shift 2 ;;
        --hy2-sni)      HY2_SNI="${2:?缺少域名}"; shift 2 ;;
        --panel-user)   PANEL_USER="${2:?缺少用户名}"; shift 2 ;;
        --panel-password) PANEL_PASS="${2:?缺少密码}"; shift 2 ;;
        --web-path)     PANEL_WBP="${2:?缺少路径}"; shift 2 ;;
        --no-panel)     NO_PANEL=1; shift ;;
        --info)         MODE="info"; shift ;;
        --reinstall)    REINSTALL=1; shift ;;
        --uninstall)    MODE="uninstall"; shift ;;
        --version|-v)   echo "$APP_NAME $VERSION"; exit 0 ;;
        -h|--help)      usage ;;
        *) die "未知参数：$1（--help 查看用法）" ;;
    esac
done
for _p in "$REALITY_PORT" "$HY2_PORT"; do
    case "$_p" in ''|*[!0-9]*) die "端口必须是数字：$_p" ;; esac
    [ "$_p" -ge 1 ] && [ "$_p" -le 65535 ] || die "端口超出范围：$_p"
done
[ "$(id -u)" -eq 0 ] || die "请使用 root 运行：sudo bash $0"

TMP_DIR=""
cleanup() { [ -n "$TMP_DIR" ] && rm -rf "$TMP_DIR"; }
trap cleanup EXIT

# ---------- 基础工具 ----------
has_systemd() { [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; }
have() { command -v "$1" >/dev/null 2>&1; }

download() { # download <url> <out>
    local url="$1" out="$2" try
    local -a urls=()
    if [[ "$url" == https://github.com/* || "$url" == https://raw.githubusercontent.com/* ]]; then
        [ -n "$GH_PROXY" ] && urls+=("${GH_PROXY%/}/$url")
        urls+=("https://ghfast.top/$url")
        urls+=("$url")
    else
        urls+=("$url")
    fi
    for try in "${urls[@]}"; do
        rm -f "$out"
        if curl -fL --connect-timeout 10 --max-time 280 --speed-limit 30000 --speed-time 25 -o "$out" "$try" 2>/dev/null && [ -s "$out" ]; then
            return 0
        fi
    done
    return 1
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)   ARCH_DEB="amd64"; ARCH_XRAY="64";       ARCH_HY="amd64" ;;
        aarch64|arm64)  ARCH_DEB="arm64"; ARCH_XRAY="arm64-v8a"; ARCH_HY="arm64" ;;
        armv7l|armv7)   ARCH_DEB="armhf"; ARCH_XRAY="arm32-v7a"; ARCH_HY="arm" ;;
        *) die "不支持的 CPU 架构：$(uname -m)" ;;
    esac
}

ensure_deps() {
    local need=()
    for p in curl openssl unzip; do have "$p" || need+=("$p"); done
    if [ "$NO_PANEL" -eq 0 ]; then
        have python3 || need+=("python3")
        if ! have nginx || [ ! -d /etc/nginx/modules-enabled ]; then
            need+=("nginx" "libnginx-mod-stream")
        else
            # 缺少 stream 模块时补装
            if ! ls /etc/nginx/modules-enabled/*stream* >/dev/null 2>&1 && ! nginx -V 2>&1 | grep -q -- '--with-stream'; then
                need+=("libnginx-mod-stream")
            fi
        fi
    fi
    if [ "${#need[@]}" -gt 0 ]; then
        step "==> 安装系统依赖"
        info "${need[*]}"
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq || true
        apt-get install -y -qq --no-install-recommends curl ca-certificates openssl unzip "${need[@]}" >/dev/null
        ok "依赖已安装"
    fi
}

port_busy_tcp() { have ss && ss -ltnH 2>/dev/null | awk '{print $4}' | grep -Eq "(^|:)$1$"; }
port_busy_udp() { have ss && ss -lunH 2>/dev/null | awk '{print $4}' | grep -Eq "(^|:)$1$"; }

pick_free_port() { # <proto> <start>
    local proto="$1" p="$2" i=0
    while [ "$i" -lt 80 ]; do
        if [ "$proto" = tcp ]; then
            port_busy_tcp "$p" || { echo "$p"; return 0; }
        else
            port_busy_udp "$p" || { echo "$p"; return 0; }
        fi
        p=$((p + 1)); i=$((i + 1))
    done
    return 1
}

get_public_ip() {
    local ip=""
    for u in "https://api.ipify.org" "https://ipv4.icanhazip.com" "https://ifconfig.me/ip"; do
        ip="$(curl -fsS4 --connect-timeout 5 --max-time 8 "$u" 2>/dev/null | tr -d '[:space:]')" || true
        if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then echo "$ip"; return 0; fi
    done
    ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')" || true
    [ -n "$ip" ] && echo "$ip" && return 0
    return 1
}

get_local_ip() {
    ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true
}

allow_firewall() {
    local tcp="$1" udp="$2"
    if have ufw && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow "${tcp}/tcp" >/dev/null 2>&1 || true
        ufw allow "${udp}/udp" >/dev/null 2>&1 || true
        ok "ufw 已放行 ${tcp}/tcp、${udp}/udp"
    else
        info "未启用 ufw（如使用云安全组，请放行 TCP/${tcp} 与 UDP/${udp}）"
    fi
}

enable_bbr() {
    if [ -f /proc/sys/net/ipv4/tcp_available_congestion_control ] && \
       grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
        cat > /etc/sysctl.d/99-vpn-bbr.conf <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
        sysctl -q -p /etc/sysctl.d/99-vpn-bbr.conf 2>/dev/null || sysctl --system >/dev/null 2>&1 || true
        ok "已启用 BBR 拥塞控制"
    else
        info "内核不支持 BBR，跳过"
    fi
}

# ---------- 信息输出 ----------
print_links() {
    if [ ! -f "$LINKS_FILE" ]; then
        warn "尚未部署，未找到 $LINKS_FILE"
        return 1
    fi
    echo
    printf '%s\n' "${C_ORANGE}──────────────────────────────────────────────────────────────${C_RESET}"
    cat "$LINKS_FILE"
    printf '%s\n' "${C_ORANGE}──────────────────────────────────────────────────────────────${C_RESET}"
    echo
    info "vless 链接：v2rayN / Nekoray / Shadowrocket / Clash.Meta / sing-box 均可导入"
    info "hysteria2 链接：Shadowrocket / Nekoray / Hysteria 官方客户端 / sing-box（自签证书，已带 insecure=1）"
}

show_status() {
    print_links || return 1
    if have_systemd; then
        echo "  服务状态："
        if [ -f "$META_FILE" ] && grep -q '^PANEL_ENABLED=1' "$META_FILE" 2>/dev/null; then
            printf '    x-ui:            %s\n' "$(systemctl is-active x-ui 2>/dev/null || true)"
            printf '    nginx (SNI 复用): %s\n' "$(systemctl is-active nginx 2>/dev/null || true)"
        else
            printf '    xray:            %s\n' "$(systemctl is-active xray 2>/dev/null || true)"
        fi
        printf '    hysteria-server: %s\n' "$(systemctl is-active hysteria-server 2>/dev/null || true)"
    fi
}

# ---------- 密钥 / 配置生成 ----------
gen_reality_keys() {
    local xbin="$1" uuid priv pub sid out
    uuid="$(cat /proc/sys/kernel/random/uuid)"
    out="$("$xbin" x25519 2>/dev/null || true)"
    priv="$(printf '%s\n' "$out" | awk -F': *' 'tolower($1) ~ /private/ {print $2; exit}')"
    pub="$(printf '%s\n' "$out" | awk -F': *' 'tolower($1) ~ /(public|password)/ {print $2; exit}')"
    if [ -z "$priv" ]; then priv="$(printf '%s\n' "$out" | sed -n '1s/^[^:]*: *//p')"; fi
    if [ "${#pub}" -ne 43 ] && [ -n "$priv" ] && "$xbin" x25519 -i "$priv" >/dev/null 2>&1; then
        out="$("$xbin" x25519 -i "$priv" 2>/dev/null || true)"
        pub="$(printf '%s\n' "$out" | awk -F': *' 'tolower($1) ~ /(public|password)/ {print $2; exit}')"
    fi
    [ -n "$priv" ] || die "x25519 生成私钥失败（$xbin）"
    [ "${#pub}" -eq 43 ] || die "x25519 解析公钥失败（长度 ${#pub}）：$out"
    sid="$(openssl rand -hex 8)"
    REALITY_PRIV="$priv"; REALITY_PUB="$pub"; REALITY_SID="$sid"; VLESS_UUID="$uuid"
}

gen_vless_standalone() {
    gen_reality_keys "$XRAY_BIN"
    mkdir -p "$XRAY_CONF_DIR"
    cat > "$XRAY_CONF" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "tag": "vless-reality",
      "listen": "0.0.0.0",
      "port": ${REALITY_PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
          { "id": "${VLESS_UUID}", "flow": "xtls-rprx-vision", "email": "node@local" }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "target": "${SNI}:443",
          "xver": 0,
          "serverNames": ["${SNI}"],
          "privateKey": "${REALITY_PRIV}",
          "shortIds": ["${REALITY_SID}"]
        }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls", "quic"] }
    }
  ],
  "outbounds": [
    { "tag": "direct", "protocol": "freedom" }
  ]
}
EOF
    chown root:nogroup "$XRAY_CONF_DIR" "$XRAY_CONF" 2>/dev/null || true
    chmod 750 "$XRAY_CONF_DIR"
    chmod 640 "$XRAY_CONF"
}

gen_hy2() {
    local pass
    pass="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)"
    HY2_PASS="$pass"
    id "$HY_USER" >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin "$HY_USER"
    mkdir -p "$HY_CONF_DIR"
    openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout "$HY_CONF_DIR/server.key" -out "$HY_CONF_DIR/server.crt" \
        -days 3650 -subj "/CN=${HY2_SNI}" >/dev/null 2>&1
    cat > "$HY_CONF" <<EOF
listen: :${HY2_PORT}

tls:
  cert: ${HY_CONF_DIR}/server.crt
  key: ${HY_CONF_DIR}/server.key

auth:
  type: password
  password: "${HY2_PASS}"

masquerade:
  type: proxy
  proxy:
    url: https://${HY2_SNI}/
    rewriteHost: true

quic:
  initStreamReceiveWindow: 8388608
  maxStreamReceiveWindow: 8388608
  initConnReceiveWindow: 20971520
  maxConnReceiveWindow: 20971520
EOF
    chown -R root:"$HY_USER" "$HY_CONF_DIR"
    chmod 750 "$HY_CONF_DIR"
    chmod 640 "$HY_CONF" "$HY_CONF_DIR/server.key" "$HY_CONF_DIR/server.crt"
}

# ---------- 安装 Hysteria2 ----------
install_hy2() {
    if [ -x "$HY_BIN" ] && "$HY_BIN" version >/dev/null 2>&1; then
        ok "Hysteria2 已存在：$("$HY_BIN" version 2>&1 | grep -m1 -E 'Version|v[0-9]' || echo installed)"
    else
        info "下载 Hysteria2..."
        local bin="$TMP_DIR/hysteria"
        download "https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${ARCH_HY}" "$bin" || die "Hysteria2 下载失败（检查网络，或设置 GH_PROXY）"
        install -m 755 "$bin" "$HY_BIN"
        ok "Hysteria2 已安装：$("$HY_BIN" version | head -1)"
    fi
    cat > /etc/systemd/system/hysteria-server.service <<EOF
[Unit]
Description=Hysteria2 Server (AYANE VPN)
After=network-online.target
Wants=network-online.target

[Service]
User=${HY_USER}
Group=${HY_USER}
Environment=HYSTERIA_LOG_LEVEL=info
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=true
ExecStart=${HY_BIN} server -c ${HY_CONF}
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
}

# ---------- 安装独立 Xray（--no-panel 精简模式） ----------
install_xray() {
    if [ -x "$XRAY_BIN" ] && "$XRAY_BIN" version >/dev/null 2>&1; then
        ok "Xray 已存在：$("$XRAY_BIN" version | head -1)"
    else
        info "下载 Xray-core..."
        local zip="$TMP_DIR/xray.zip"
        download "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${ARCH_XRAY}.zip" "$zip" || die "Xray 下载失败（检查网络，或设置 GH_PROXY）"
        rm -rf "$TMP_DIR/xray" && mkdir -p "$TMP_DIR/xray"
        unzip -oq "$zip" -d "$TMP_DIR/xray" || die "Xray 解压失败"
        install -m 755 "$TMP_DIR/xray/xray" "$XRAY_BIN"
        mkdir -p /usr/local/share/xray
        for f in geoip.dat geosite.dat; do
            [ -f "$TMP_DIR/xray/$f" ] && install -m 644 "$TMP_DIR/xray/$f" "/usr/local/share/xray/$f"
        done
        ok "Xray 已安装：$("$XRAY_BIN" version | head -1)"
    fi
    cat > /etc/systemd/system/xray.service <<EOF
[Unit]
Description=Xray Service (AYANE VPN · VLESS Reality)
Documentation=https://github.com/XTLS/Xray-core
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
User=nobody
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=${XRAY_BIN} run -config ${XRAY_CONF}
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
}

# ---------- 安装 3x-ui 面板 ----------
install_3xui() {
    if [ -x "$XUI_FOLDER/x-ui" ]; then
        ok "3x-ui 已存在（$("$XUI_FOLDER/x-ui" -v 2>/dev/null | head -1 || echo installed)）"
        return 0
    fi
    info "下载 3x-ui 安装脚本..."
    local inst="$TMP_DIR/install-3xui.sh"
    download "$XUI_INSTALL_URL" "$inst" || die "3x-ui 安装脚本下载失败（检查网络，或设置 GH_PROXY）"
    info "安装 3x-ui（非交互模式，约 1–2 分钟）..."
    local log="$STATE_DIR/3xui-install.log"
    mkdir -p "$STATE_DIR"; chmod 700 "$STATE_DIR"
    if ! XUI_NONINTERACTIVE=1 \
         XUI_USERNAME="$PANEL_USER" \
         XUI_PASSWORD="$PANEL_PASS" \
         XUI_PANEL_PORT="$PANEL_INTERNAL_PORT" \
         XUI_WEB_BASE_PATH="$PANEL_WBP" \
         XUI_SSL_MODE=none \
         bash "$inst" >"$log" 2>&1; then
        tail -20 "$log" | sed 's/\x1b\[[0-9;]*m//g' >&2 || true
        die "3x-ui 安装失败，详见 $log"
    fi
    [ -x "$XUI_FOLDER/x-ui" ] || die "3x-ui 安装不完整（未找到 $XUI_FOLDER/x-ui），详见 $log"
    ok "3x-ui 已安装"
}

setup_panel_https() {
    local ip="$1"
    mkdir -p /etc/x-ui
    openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout /etc/x-ui/panel.key -out /etc/x-ui/panel.crt -days 3650 \
        -subj "/CN=${ip}" \
        -addext "subjectAltName=IP:${ip},IP:127.0.0.1,DNS:localhost" >/dev/null 2>&1
    chmod 600 /etc/x-ui/panel.key
    chmod 644 /etc/x-ui/panel.crt
    "$XUI_FOLDER/x-ui" setting \
        -username "$PANEL_USER" -password "$PANEL_PASS" \
        -webBasePath "$PANEL_WBP" \
        -port "$PANEL_INTERNAL_PORT" -listenIP 127.0.0.1 \
        -webCert /etc/x-ui/panel.crt -webCertKey /etc/x-ui/panel.key >/dev/null 2>&1 || true
}

panel_internal_url() { echo "https://127.0.0.1:${PANEL_INTERNAL_PORT}/${PANEL_WBP}/"; }

write_inbound_py() {
    cat > "$TMP_DIR/panel_inbound.py" <<'PYEOF'
import json, os, re, ssl, sys, urllib.request, urllib.parse, http.cookiejar

def env(k, default=""):
    return os.environ.get(k, default)

user = env("XUI_USER"); pw = env("XUI_PASS"); wbp = env("XUI_WBP")
panel_port = env("XUI_PORT"); xray_port = int(env("XRAY_PORT", "10443"))
base = "https://127.0.0.1:%s/%s" % (panel_port, wbp)

ctx = ssl._create_unverified_context()
cj = http.cookiejar.CookieJar()
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj), urllib.request.HTTPSHandler(context=ctx))
csrf = ""

def fetch_csrf():
    global csrf
    with opener.open(base + "/", timeout=20) as r:
        html = r.read().decode("utf-8", "replace")
    m = re.search(r'name="csrf-token" content="([^"]+)"', html)
    csrf = m.group(1) if m else ""

def call(path, data=None, form=False, use_csrf=True):
    url = base + path
    headers = {}
    if data is not None:
        if form:
            body = urllib.parse.urlencode(data).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        else:
            body = json.dumps(data).encode()
            headers["Content-Type"] = "application/json"
    else:
        body = None
    if use_csrf and csrf:
        headers["X-CSRF-Token"] = csrf
        headers["X-Requested-With"] = "XMLHttpRequest"
        headers["Origin"] = "https://127.0.0.1:%s" % panel_port
        headers["Referer"] = base + "/"
    req = urllib.request.Request(url, data=body, headers=headers)
    try:
        with opener.open(req, timeout=20) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")

try:
    fetch_csrf()
    st, txt = call("/login", {"username": user, "password": pw}, form=True)
    try:
        login_ok = json.loads(txt).get("success") is True
    except Exception:
        login_ok = False
    if not login_ok:
        print("LOGIN_FAILED", st, txt[:200].replace("\n", " "))
        sys.exit(2)
    fetch_csrf()
    st, txt = call("/panel/api/inbounds/list")
    if "VLESS-Reality" in txt:
        print("INBOUND_EXISTS")
        sys.exit(0)

    settings = {
        "clients": [{
            "id": env("VLESS_UUID"), "flow": "xtls-rprx-vision", "email": "u1",
            "limitIp": 0, "totalGB": 0, "expiryTime": 0, "enable": True,
            "tgId": "", "subId": "", "reset": 0
        }],
        "decryption": "none",
        "fallbacks": []
    }
    stream = {
        "network": "tcp",
        "security": "reality",
        "externalProxy": [],
        "realitySettings": {
            "show": False, "xver": 0,
            "dest": env("SNI") + ":443", "target": env("SNI") + ":443",
            "serverNames": [env("SNI")],
            "privateKey": env("REALITY_PRIV"),
            "minClientVer": "", "maxClientVer": "", "maxTimediff": 0,
            "shortIds": [env("REALITY_SID")],
            "mldsa65Seed": "",
            "settings": {
                "publicKey": env("REALITY_PUB"), "fingerprint": "chrome",
                "serverName": "", "spiderX": "/"
            }
        }
    }
    sniffing = {"enabled": True, "destOverride": ["http", "tls", "quic", "fakedns"], "metadataOnly": False, "routeOnly": False}
    payload = {
        "up": 0, "down": 0, "total": 0, "remark": "VLESS-Reality",
        "enable": True, "expiryTime": 0,
        "listen": "127.0.0.1", "port": xray_port,
        "protocol": "vless",
        "settings": json.dumps(settings, ensure_ascii=False),
        "streamSettings": json.dumps(stream, ensure_ascii=False),
        "sniffing": json.dumps(sniffing, ensure_ascii=False)
    }
    st, txt = call("/panel/api/inbounds/add", payload)
    try:
        j = json.loads(txt)
        if j.get("success") is True:
            print("INBOUND_ADDED")
            sys.exit(0)
        print("ADD_FAILED", st, txt[:300].replace("\n", " "))
        sys.exit(3)
    except Exception:
        print("ADD_FAILED", st, txt[:300].replace("\n", " "))
        sys.exit(3)
except Exception as e:
    print("API_ERROR", repr(e))
    sys.exit(4)
PYEOF
}

add_panel_inbound() {
    write_inbound_py
    local out
    out="$(XUI_USER="$PANEL_USER" XUI_PASS="$PANEL_PASS" XUI_WBP="$PANEL_WBP" \
           XUI_PORT="$PANEL_INTERNAL_PORT" XRAY_PORT="$XRAY_INTERNAL_PORT" \
           VLESS_UUID="$VLESS_UUID" SNI="$SNI" \
           REALITY_PRIV="$REALITY_PRIV" REALITY_PUB="$REALITY_PUB" REALITY_SID="$REALITY_SID" \
           python3 "$TMP_DIR/panel_inbound.py" 2>&1 || true)"
    case "$out" in
        *INBOUND_ADDED*) ok "已在 3x-ui 中创建 VLESS-Reality 入站（127.0.0.1:${XRAY_INTERNAL_PORT}）" ;;
        *INBOUND_EXISTS*) ok "3x-ui 中已存在 VLESS-Reality 入站，跳过" ;;
        *) die "通过 3x-ui API 添加入站失败：$out" ;;
    esac
}

setup_nginx_stream() {
    mkdir -p /etc/nginx
    if [ -f /etc/nginx/nginx.conf ] && [ ! -f /etc/nginx/nginx.conf.ayane-bak ]; then
        cp -a /etc/nginx/nginx.conf /etc/nginx/nginx.conf.ayane-bak
    fi
    cat > /etc/nginx/stream-vpn.conf <<EOF
# AYANE VPN · ${REALITY_PORT} 端口 SNI 复用
#   无 SNI（IP 直连 / 面板访问） → 3x-ui 面板 HTTPS (127.0.0.1:${PANEL_INTERNAL_PORT})
#   有 SNI（Reality 客户端）      → 3x-ui 管理的 Xray (127.0.0.1:${XRAY_INTERNAL_PORT})
stream {
    map \$ssl_preread_server_name \$ayane_backend {
        ""      127.0.0.1:${PANEL_INTERNAL_PORT};
        default 127.0.0.1:${XRAY_INTERNAL_PORT};
    }
    server {
        listen ${REALITY_PORT};
        listen [::]:${REALITY_PORT};
        ssl_preread on;
        proxy_pass \$ayane_backend;
        proxy_connect_timeout 5s;
        proxy_timeout 10m;
    }
}
EOF
    if ! grep -q 'stream-vpn.conf' /etc/nginx/nginx.conf 2>/dev/null; then
        printf '\n# AYANE VPN SNI mux\ninclude /etc/nginx/stream-vpn.conf;\n' >> /etc/nginx/nginx.conf
    fi
    if ! nginx -t >/dev/null 2>&1; then
        nginx -t 2>&1 | tail -5 >&2 || true
        die "nginx 配置自检失败（/etc/nginx/stream-vpn.conf）"
    fi
    systemctl enable nginx >/dev/null 2>&1 || true
    if systemctl is-active --quiet nginx; then systemctl reload nginx; else systemctl start nginx; fi
    sleep 1
    ok "nginx stream SNI 复用已就绪（TCP ${REALITY_PORT}）"
}

# ---------- 链接与状态文件 ----------
write_links() {
    local ip="$1" port_suffix=""
    [ "$REALITY_PORT" != "443" ] && port_suffix=":${REALITY_PORT}"
    mkdir -p "$STATE_DIR"; chmod 700 "$STATE_DIR"
    local vl="vless://${VLESS_UUID}@${ip}:${REALITY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${REALITY_PUB}&sid=${REALITY_SID}&type=tcp&headerType=none#AYANE-Reality"
    local hy="hysteria2://${HY2_PASS}@${ip}:${HY2_PORT}/?sni=${HY2_SNI}&insecure=1#AYANE-Hysteria2"
    {
        echo "服务器：${ip}"
        echo
        echo "Reality (TCP/${REALITY_PORT})"
        echo "  ${vl}"
        echo
        echo "Hysteria2 (UDP/${HY2_PORT})"
        echo "  ${hy}"
        if [ "$NO_PANEL" -eq 0 ]; then
            echo
            echo "3x-ui 面板"
            echo "  地址：https://${ip}${port_suffix}/${PANEL_WBP}/"
            echo "  用户名：${PANEL_USER}"
            echo "  密码：${PANEL_PASS}"
            echo "  说明：自签 HTTPS 证书（首次访问点「高级 → 继续访问」）；与 Reality 共用 TCP/${REALITY_PORT}"
            echo "        —— 浏览器 / IP 直连进面板，带 SNI 的客户端连接走 Xray Reality。"
        fi
    } > "$LINKS_FILE"
    {
        echo "PUBLIC_IP=${ip}"
        echo "REALITY_PORT=${REALITY_PORT}"
        echo "HY2_PORT=${HY2_PORT}"
        echo "SNI=${SNI}"
        echo "HY2_SNI=${HY2_SNI}"
        echo "VLESS_UUID=${VLESS_UUID}"
        echo "REALITY_PUB=${REALITY_PUB}"
        echo "REALITY_SID=${REALITY_SID}"
        echo "HY2_PASS=${HY2_PASS}"
        if [ "$NO_PANEL" -eq 0 ]; then
            echo "PANEL_ENABLED=1"
            echo "PANEL_USER=${PANEL_USER}"
            echo "PANEL_PASS=${PANEL_PASS}"
            echo "PANEL_WBP=${PANEL_WBP}"
            echo "PANEL_INTERNAL_PORT=${PANEL_INTERNAL_PORT}"
            echo "XRAY_INTERNAL_PORT=${XRAY_INTERNAL_PORT}"
        else
            echo "PANEL_ENABLED=0"
        fi
    } > "$META_FILE"
    chmod 600 "$LINKS_FILE" "$META_FILE"
}

# ---------- 卸载 ----------
do_uninstall() {
    echo "  开始卸载 AYANE VPN..."
    if has_systemd; then
        systemctl disable --now hysteria-server 2>/dev/null || true
        systemctl disable --now xray 2>/dev/null || true
        systemctl disable --now x-ui 2>/dev/null || true
    fi
    rm -f /etc/systemd/system/xray.service /etc/systemd/system/hysteria-server.service

    # 3x-ui
    if [ -x /usr/bin/x-ui ]; then
        printf 'y\n' | /usr/bin/x-ui uninstall >/dev/null 2>&1 || true
    fi
    rm -rf "$XUI_FOLDER" /etc/x-ui /usr/bin/x-ui "$XUI_SERVICE" /etc/systemd/system/x-ui.service.d /etc/x-ui.env 2>/dev/null || true

    # nginx SNI 复用（只移除本脚本引入的配置，不卸载 nginx 软件包；nginx.conf 恢复备份）
    if [ -f /etc/nginx/nginx.conf.ayane-bak ]; then
        cp -a /etc/nginx/nginx.conf.ayane-bak /etc/nginx/nginx.conf
        rm -f /etc/nginx/nginx.conf.ayane-bak
    elif [ -f /etc/nginx/nginx.conf ]; then
        sed -i '/stream-vpn\.conf/d' /etc/nginx/nginx.conf 2>/dev/null || true
    fi
    rm -f /etc/nginx/stream-vpn.conf 2>/dev/null || true
    if have nginx && nginx -t >/dev/null 2>&1; then
        systemctl reload nginx 2>/dev/null || true
    fi

    if has_systemd; then systemctl daemon-reload 2>/dev/null || true; fi
    rm -f "$XRAY_BIN" "$HY_BIN" "$XRAY_CONF" "$HY_CONF" "$HY_CONF_DIR/server.key" "$HY_CONF_DIR/server.crt"
    rm -rf "$XRAY_CONF_DIR" "$HY_CONF_DIR" "$STATE_DIR" /usr/local/share/xray /etc/sysctl.d/99-vpn-bbr.conf
    ok "已卸载（nginx 软件包保留；ufw 规则请按需手动清理：ufw status numbered）"
}

# ---------- 主流程 ----------
main() {
    banner
    if [ "$MODE" = "info" ]; then
        show_status; exit $?
    fi
    if [ "$MODE" = "uninstall" ]; then
        do_uninstall; exit 0
    fi

    [ -r /etc/os-release ] || die "无法识别系统（缺少 /etc/os-release）"
    . /etc/os-release
    case "${ID:-}${ID_LIKE:-}" in
        *ubuntu*|*debian*) ;;
        *) warn "当前系统 ${PRETTY_NAME:-unknown} 非 Debian/Ubuntu，继续尝试..." ;;
    esac
    have apt-get || die "需要 apt-get（Debian / Ubuntu）"

    if [ -f "$LINKS_FILE" ] && [ "$REINSTALL" -eq 0 ]; then
        printf '%s已检测到部署记录%s（更换密钥/密码请加 --reinstall，卸载请加 --uninstall）\n' "$C_YLW" "$C_RESET"
        show_status
        exit 0
    fi

    detect_arch
    ensure_deps
    TMP_DIR="$(mktemp -d)"

    if [ "$REINSTALL" -eq 1 ]; then
        step "==> [0/7] 清理旧部署"
        do_uninstall >/dev/null 2>&1 || true
        ok "旧配置已清理"
    fi

    # 端口
    step "==> [1/7] 检查端口"
    local rp hp
    rp="$(pick_free_port tcp "$REALITY_PORT")" || die "找不到空闲 TCP 端口"
    if [ "$rp" != "$REALITY_PORT" ]; then
        warn "TCP ${REALITY_PORT} 已被占用，Reality 改用 ${rp}"
        REALITY_PORT="$rp"
    fi
    hp="$(pick_free_port udp "$HY2_PORT")" || die "找不到空闲 UDP 端口"
    if [ "$hp" != "$HY2_PORT" ]; then
        warn "UDP ${HY2_PORT} 已被占用，Hysteria2 改用 ${hp}"
        HY2_PORT="$hp"
    fi
    if [ "$NO_PANEL" -eq 0 ]; then
        XRAY_INTERNAL_PORT="$(pick_free_port tcp 10443)" || die "找不到空闲内部端口（Xray）"
        PANEL_INTERNAL_PORT="$(pick_free_port tcp 18443)" || die "找不到空闲内部端口（面板）"
        [ "$PANEL_INTERNAL_PORT" = "$REALITY_PORT" ] && PANEL_INTERNAL_PORT="$(pick_free_port tcp $((PANEL_INTERNAL_PORT + 1)))" || true
        [ "$XRAY_INTERNAL_PORT" = "$REALITY_PORT" ] && XRAY_INTERNAL_PORT="$(pick_free_port tcp $((XRAY_INTERNAL_PORT + 1)))" || true
        ok "对外：Reality TCP/${REALITY_PORT} · Hysteria2 UDP/${HY2_PORT} · 面板共用 TCP/${REALITY_PORT}"
        info "内部：Xray 127.0.0.1:${XRAY_INTERNAL_PORT} · 3x-ui 127.0.0.1:${PANEL_INTERNAL_PORT}"
    else
        ok "对外：Reality TCP/${REALITY_PORT} · Hysteria2 UDP/${HY2_PORT}（精简模式）"
    fi

    local ip
    ip="$(get_public_ip || true)"
    if [ -z "$ip" ]; then ip="$(get_local_ip)"; fi
    [ -n "$ip" ] || die "无法获取服务器 IP，请检查网络"
    info "服务器公网 IP：${ip}"

    # 安装
    step "==> [2/7] 安装程序"
    install_hy2
    if [ "$NO_PANEL" -eq 0 ]; then
        if [ -z "$PANEL_PASS" ]; then PANEL_PASS="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-18)"; fi
        if [ -z "$PANEL_WBP" ]; then PANEL_WBP="$(openssl rand -hex 5)"; fi
        info "3x-ui 面板用户：${PANEL_USER} · 随机安全路径：/${PANEL_WBP}/"
        install_3xui
    else
        install_xray
    fi

    # 生成配置
    step "==> [3/7] 生成密钥与配置"
    if [ "$NO_PANEL" -eq 0 ]; then
        local xbin
        xbin="$(find "$XUI_FOLDER/bin" -maxdepth 1 -type f -name 'xray*' 2>/dev/null | head -1)"
        [ -n "$xbin" ] || die "未找到 3x-ui 自带的 Xray 二进制（$XUI_FOLDER/bin）"
        chmod +x "$xbin" 2>/dev/null || true
        gen_reality_keys "$xbin"
        ok "Reality 密钥对与 UUID 已生成"
    else
        gen_vless_standalone
        ok "Reality 配置已写入 $XRAY_CONF"
        "$XRAY_BIN" run -test -config "$XRAY_CONF" >/dev/null 2>&1 || die "Xray 配置自检失败"
    fi
    gen_hy2
    ok "Hysteria2 配置已写入 $HY_CONF"

    # 面板
    if [ "$NO_PANEL" -eq 0 ]; then
        step "==> [4/7] 配置 3x-ui 面板"
        setup_panel_https "$ip"
        if has_systemd; then
            systemctl daemon-reload 2>/dev/null || true
            systemctl enable x-ui >/dev/null 2>&1 || true
            systemctl restart x-ui || die "x-ui 启动失败：journalctl -u x-ui -n 40 --no-pager"
        fi
        local tries=0 code="000"
        while [ "$tries" -lt 15 ]; do
            code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 "$(panel_internal_url)" || true)"
            case "$code" in 200|301|302) break ;; esac
            sleep 1; tries=$((tries + 1))
        done
        case "$code" in 200|301|302) ok "3x-ui 面板已启动（HTTPS 127.0.0.1:${PANEL_INTERNAL_PORT}）" ;;
            *) warn "面板本地探测返回 ${code}，继续配置入站..." ;;
        esac
        add_panel_inbound
        sleep 2
        if ! port_busy_tcp "$XRAY_INTERNAL_PORT"; then
            warn "Xray 端口 ${XRAY_INTERNAL_PORT} 未监听，查看：journalctl -u x-ui -n 40 --no-pager"
        else
            ok "3x-ui 管理的 Xray 已在 127.0.0.1:${XRAY_INTERNAL_PORT} 监听"
        fi

        step "==> [5/7] 配置 Nginx SNI 复用（TCP ${REALITY_PORT}）"
        setup_nginx_stream
        local pcode
        pcode="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 8 "https://127.0.0.1:${REALITY_PORT}/${PANEL_WBP}/" || true)"
        case "$pcode" in 200|301|302) ok "经 ${REALITY_PORT} 端口访问面板正常（HTTP ${pcode}）" ;;
            *) warn "经 ${REALITY_PORT} 端口本地探测面板返回 ${pcode}（如为云安全组/NAT 限制可忽略）" ;;
        esac
    fi

    # 启动服务
    if [ "$NO_PANEL" -eq 1 ]; then
        step "==> [4/7] 启动服务"
    else
        step "==> [6/7] 启动服务"
    fi
    if has_systemd; then
        systemctl daemon-reload
        if [ "$NO_PANEL" -eq 1 ]; then
            systemctl enable xray >/dev/null 2>&1 || true
            systemctl restart xray || die "xray 启动失败：journalctl -u xray -n 40 --no-pager"
        fi
        systemctl enable hysteria-server >/dev/null 2>&1 || true
        systemctl restart hysteria-server || die "hysteria-server 启动失败：journalctl -u hysteria-server -n 40 --no-pager"
        sleep 2
        if [ "$NO_PANEL" -eq 1 ]; then
            [ "$(systemctl is-active xray)" = "active" ] || die "xray 未处于 active：journalctl -u xray -n 40 --no-pager"
        else
            [ "$(systemctl is-active x-ui)" = "active" ] || die "x-ui 未处于 active：journalctl -u x-ui -n 40 --no-pager"
            [ "$(systemctl is-active nginx)" = "active" ] || die "nginx 未处于 active：journalctl -u nginx -n 40 --no-pager"
        fi
        [ "$(systemctl is-active hysteria-server)" = "active" ] || die "hysteria-server 未处于 active：journalctl -u hysteria-server -n 40 --no-pager"
        ok "全部服务已启动并设置开机自启"
    else
        warn "未检测到 systemd（容器环境？），配置已生成但未启动服务"
    fi

    # 防火墙 & BBR & 链接
    if [ "$NO_PANEL" -eq 1 ]; then
        step "==> [5/7] 防火墙、BBR 与链接"
    else
        step "==> [7/7] 防火墙、BBR 与链接"
    fi
    allow_firewall "$REALITY_PORT" "$HY2_PORT"
    enable_bbr

    write_links "$ip"
    ok "节点信息已保存到 $LINKS_FILE（仅 root 可读）"
    trap - EXIT
    rm -rf "$TMP_DIR"; TMP_DIR=""

    print_links
    echo
    printf '%s部署完成！%s\n' "$C_GRN$C_BOLD" "$C_RESET"
    if [ "$NO_PANEL" -eq 0 ]; then
        printf '  %s3x-ui 面板：%shttps://%s%s/%s/%s\n' "$C_BOLD" "$C_RESET" "$ip" "$([ "$REALITY_PORT" != "443" ] && echo ":${REALITY_PORT}")" "$PANEL_WBP" ""
        printf '  用户名 %s%s%s  密码 %s%s%s（自签证书，首次访问点「高级 → 继续访问」）\n' "$C_CYN" "$PANEL_USER" "$C_RESET" "$C_CYN" "$PANEL_PASS" "$C_RESET"
    fi
    printf '  %s请确认云服务商安全组 / 防火墙已放行 TCP/%s 与 UDP/%s%s\n' "$C_YLW" "$REALITY_PORT" "$HY2_PORT" "$C_RESET"
    printf '  再次查看：sudo bash %s --info\n' "$0"
}

main "$@"
