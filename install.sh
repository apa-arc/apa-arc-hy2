#!/usr/bin/env bash
# HY2 / sing-box installer for Debian, Ubuntu, Alpine and RHEL-family systems.
# Generated for apa-arc/apa-arc-hy2. Review before running on production servers.
set -Eeuo pipefail
umask 077

# Always fetch and execute the latest installer from the main branch.
# Fail closed: never continue with an old copy if the update check fails.
# The guard prevents the freshly downloaded copy from checking itself again.
if [[ "${APA_ARC_INSTALLER_UPDATED:-0}" != "1" ]]; then
  _self_tmp="$(mktemp)"
  _self_url="https://raw.githubusercontent.com/apa-arc/apa-arc-hy2/main/install.sh"
  if command -v curl >/dev/null 2>&1; then
    if ! curl -fsSL --retry 3 --retry-all-errors --connect-timeout 10 \
        -H "Cache-Control: no-cache" "${_self_url}?_=$(date +%s)" -o "$_self_tmp"; then
      echo "[HY2] 无法从 GitHub 获取最新版安装脚本，已停止；请检查网络后重试。" >&2
      rm -f "$_self_tmp"
      exit 1
    fi
  elif command -v wget >/dev/null 2>&1; then
    if ! wget -q --tries=3 --timeout=10 -O "$_self_tmp" "${_self_url}?_=$(date +%s)"; then
      echo "[HY2] wget 无法获取最新版安装脚本，已停止；请检查网络后重试。" >&2
      rm -f "$_self_tmp"
      exit 1
    fi
  else
    echo "[HY2] 缺少 curl 和 wget，无法安全获取最新版安装脚本。请先安装其中一个后重试。" >&2
    rm -f "$_self_tmp"
    exit 1
  fi
  if [[ ! -s "$_self_tmp" ]] || ! bash -n "$_self_tmp"; then
    echo "[HY2] GitHub 最新脚本为空或语法检查失败，已停止。" >&2
    rm -f "$_self_tmp"
    exit 1
  fi
  echo "[HY2] 已从 GitHub 获取并通过语法检查，正在启动 main 分支最新安装脚本..."
  if APA_ARC_INSTALLER_UPDATED=1 bash "$_self_tmp" "$@"; then
    _self_rc=0
  else
    _self_rc=$?
  fi
  rm -f "$_self_tmp"
  exit "$_self_rc"
fi

APP="sing-box"
BIN="/usr/local/bin/sing-box"
CONF_DIR="/etc/sing-box"
CONF="${CONF_DIR}/config.json"
DATA_DIR="/etc/sing-box"
EXPORT_DIR="/root/sing-box"
SERVICE="sing-box"
BACKUP_DIR="/var/backups/sing-box"
LOG="/var/log/sing-box-install.log"

say(){ printf '\n\033[1;36m[HY2]\033[0m %s\n' "$*"; }
warn(){ printf '\n\033[1;33m[提示]\033[0m %s\n' "$*" >&2; }
die(){ printf '\n\033[1;31m[错误]\033[0m %s\n' "$*" >&2; exit 1; }
need_root(){ [[ ${EUID:-$(id -u)} -eq 0 ]] || die "请使用 root 运行：sudo bash install.sh"; }
has(){ command -v "$1" >/dev/null 2>&1; }
ask(){ local p="$1" d="${2:-}"; local v; read -r -p "$p" v; printf '%s' "${v:-$d}"; }
urlencode(){ jq -rn --arg v "$1" '$v|@uri'; }

detect_os(){
  [[ -r /etc/os-release ]] || die "无法识别系统：缺少 /etc/os-release"
  . /etc/os-release
  OS_ID="${ID,,}"; OS_LIKE="${ID_LIKE:-}"
  case "$OS_ID $OS_LIKE" in
    *debian*|*ubuntu*) PM="apt" ;;
    *alpine*) PM="apk" ;;
    *rhel*|*centos*|*rocky*|*almalinux*|*fedora*) PM="$(has dnf && echo dnf || echo yum)" ;;
    *) die "暂不支持该系统：$PRETTY_NAME" ;;
  esac
  ARCH="$(uname -m)"
  case "$ARCH" in x86_64|amd64) SB_ARCH="amd64";; aarch64|arm64) SB_ARCH="arm64";; armv7l) SB_ARCH="armv7";; *) die "暂不支持 CPU 架构：$ARCH";; esac
  say "系统：$PRETTY_NAME；架构：$ARCH；包管理器：$PM"
}
# Preflight for very small VPS plans (e.g. 128 MiB RAM / 1 GiB disk).
# A 256 MiB disk-backed swap is a safety net, not a substitute for real RAM.
# Read effective memory, including cgroup v1/v2 container limits.
effective_memory_mb(){
  local host_kb limit_kb path value candidate
  host_kb="$(awk '/MemTotal:/ {print $2; exit}' /proc/meminfo)"
  limit_kb="$host_kb"
  for path in /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes; do
    [[ -r "$path" ]] || continue
    value="$(cat "$path" 2>/dev/null || true)"
    [[ "$value" =~ ^[0-9]+$ ]] || continue
    if (( value > 0 && value < 9000000000000000000 )); then
      candidate=$((value / 1024))
      (( candidate > 0 && candidate < limit_kb )) && limit_kb="$candidate"
    fi
  done
  printf '%s %s\n' "$((host_kb / 1024))" "$((limit_kb / 1024))"
}
# Preflight for small VPS plans. Disk-backed swap is only a safety net.
prepare_low_memory_host(){
  local host_mem_mb mem_mb avail_mb tmp_avail_mb swap_total mem_info
  mem_info="$(effective_memory_mb)"
  read -r host_mem_mb mem_mb <<< "$mem_info"
  avail_mb="$(df -Pm / | awk 'NR==2 {print $4}')"
  tmp_avail_mb="$(df -Pm /var/tmp 2>/dev/null | awk 'NR==2 {print $4}')"
  [[ "$tmp_avail_mb" =~ ^[0-9]+$ ]] || tmp_avail_mb="$avail_mb"
  swap_total="$(awk '/SwapTotal:/ {print int($2/1024)}' /proc/meminfo)"
  say "VPS 配置检查：物理内存 ${host_mem_mb} MiB；有效内存上限 ${mem_mb} MiB；根分区可用 ${avail_mb} MiB；/var/tmp 可用 ${tmp_avail_mb} MiB；现有 Swap ${swap_total} MiB"
  (( mem_mb >= 80 )) || die "有效内存上限仅 ${mem_mb} MiB（含容器限制），低于 80 MiB 安全线，停止安装。"
  (( avail_mb >= 450 )) || die "根分区可用空间不足 450 MiB（当前 ${avail_mb} MiB）；请先清理磁盘。"
  (( tmp_avail_mb >= 120 )) || die "/var/tmp 所在分区可用空间不足 120 MiB（当前 ${tmp_avail_mb} MiB），无法安全下载 sing-box。"
  if (( mem_mb <= 160 && swap_total < 128 )); then
    (( avail_mb >= 600 )) || die "小内存机器需要额外 Swap，但根分区可用空间不足 600 MiB；请先扩容或清理磁盘。"
    [[ ! -e /swapfile ]] || die "/swapfile 已存在但未被识别为活动 Swap；为避免覆盖数据，停止自动创建。"
    say "检测到小内存且没有足够 Swap，尝试创建 256 MiB 磁盘 Swap..."
    if has fallocate; then
      fallocate -l 256M /swapfile || die "创建 Swap 文件失败；请检查磁盘空间。"
    else
      dd if=/dev/zero of=/swapfile bs=1M count=256 status=none || die "创建 Swap 文件失败；请检查磁盘空间。"
    fi
    chmod 600 /swapfile
    if ! mkswap /swapfile >/dev/null || ! swapon /swapfile; then
      rm -f /swapfile
      die "当前 VPS/容器不允许启用 Swap。请在服务商面板启用 Swap 后重试。"
    fi
    if ! grep -qE '^/swapfile[[:space:]]' /etc/fstab 2>/dev/null; then
      printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
    fi
    swap_total="$(awk '/SwapTotal:/ {print int($2/1024)}' /proc/meminfo)"
    say "Swap 已启用：${swap_total} MiB（重启后自动挂载）"
  elif (( swap_total > 0 )); then
    say "检测到现有 Swap，保留不变。"
  fi
  if (( mem_mb <= 160 && swap_total < 128 )); then
    die "小内存 VPS 没有足够 Swap，停止安装。"
  fi
}
# Read-only VPS resource report. This command never creates swap or edits system files.
check_vps(){
  local host_mem_mb mem_mb root_free tmp_free swap_total status=0
  detect_os
  read -r host_mem_mb mem_mb <<< "$(effective_memory_mb)"
  root_free="$(df -Pm / | awk 'NR==2 {print $4}')"
  tmp_free="$(df -Pm /var/tmp 2>/dev/null | awk 'NR==2 {print $4}')"
  [[ "$tmp_free" =~ ^[0-9]+$ ]] || tmp_free="$root_free"
  swap_total="$(awk '/SwapTotal:/ {print int($2/1024)}' /proc/meminfo)"
  echo
  say "VPS 资源预检（只读，不会修改系统）"
  printf '物理内存：%s MiB\n有效内存上限：%s MiB\n根分区可用：%s MiB\n/var/tmp 可用：%s MiB\n当前 Swap：%s MiB\n' "$host_mem_mb" "$mem_mb" "$root_free" "$tmp_free" "$swap_total"
  if (( mem_mb < 80 )); then warn "内存低于 80 MiB，禁止安装"; status=1
  elif (( mem_mb <= 160 && swap_total < 128 )); then
    if (( root_free < 600 )); then warn "小内存机器需要 256 MiB Swap，但根分区不足 600 MiB"; status=1
    else warn "内存偏低；正式安装时会尝试创建 256 MiB Swap（需内核允许 swapon）"; fi
  fi
  if (( root_free < 450 )); then warn "根分区低于 450 MiB 安全线"; status=1; fi
  if (( tmp_free < 120 )); then warn "/var/tmp 可用空间低于 120 MiB"; status=1; fi
  if (( status == 0 )); then
    say "基础资源检查通过；这不代表依赖安装、下载或服务启动一定成功。"
  else
    warn "资源检查未通过，建议先处理上述问题再安装。"
  fi
  return "$status"
}
install_deps(){
  local -a missing=()
  local cmd
  for cmd in curl jq openssl tar gzip bash iptables; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if [[ ! -s /etc/ssl/certs/ca-certificates.crt && ! -s /etc/ssl/cert.pem ]]; then missing+=(ca-certificates); fi
  if (("${#missing[@]}" == 0)); then say "HY2 所需依赖均已存在，跳过依赖安装。"; return 0; fi
  say "只补齐 HY2 所需依赖：${missing[*]}"
  case "$PM" in
    apt) export DEBIAN_FRONTEND=noninteractive; apt-get update -y; apt-get install -y --no-install-recommends "${missing[@]}"; apt-get clean; rm -rf /var/lib/apt/lists/* ;;
    apk) apk add --no-cache "${missing[@]}" ;;
    dnf) dnf install -y "${missing[@]}" ;;
    yum) yum install -y "${missing[@]}" ;;
  esac
  for cmd in curl jq openssl tar gzip bash iptables; do command -v "$cmd" >/dev/null 2>&1 || die "依赖安装后仍缺少命令：$cmd"; done
  [[ -s /etc/ssl/certs/ca-certificates.crt || -s /etc/ssl/cert.pem ]] || die "CA 证书安装后仍不可用"
  say "HY2 依赖已准备完成。"
}
# Open every inbound TCP/UDP port without identifying or managing the firewall frontend.
# Rules are inserted at the head of INPUT and tagged so this script can recognize
# its own rules. Existing rules are not flushed or deleted.
configure_open_all_ports(){
  local rules=/usr/local/sbin/apa-arc-hy2-open-all-ports
  install -d -m 0755 /usr/local/sbin
  cat >"$rules" <<'OPENPORTS'
#!/usr/bin/env bash
set -Eeuo pipefail
apply_rules(){
  local bin="$1" proto
  for proto in tcp udp; do
    if ! "$bin" -C INPUT -p "$proto" -m comment --comment apa-arc-hy2-open-all-ports -j ACCEPT 2>/dev/null; then
      "$bin" -I INPUT 1 -p "$proto" -m comment --comment apa-arc-hy2-open-all-ports -j ACCEPT
    fi
  done
}
iptables -w -nL INPUT >/dev/null
apply_rules iptables
if command -v ip6tables >/dev/null 2>&1 && ip6tables -w -nL INPUT >/dev/null 2>&1; then
  apply_rules ip6tables
fi
OPENPORTS
  chmod 0755 "$rules"
  "$rules" || die "自动开放 TCP/UDP 端口失败；请检查 VPS 内核是否支持 iptables。"
  if has systemctl; then
    cat >/etc/systemd/system/apa-arc-hy2-open-all-ports.service <<'UNIT'
[Unit]
Description=Open all inbound TCP and UDP ports for apa-arc-hy2
After=network-pre.target ufw.service firewalld.service netfilter-persistent.service
Wants=network-pre.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/apa-arc-hy2-open-all-ports
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now apa-arc-hy2-open-all-ports.service
  elif has rc-update; then
    install -d -m 0755 /etc/local.d
    cat >/etc/local.d/apa-arc-hy2-open-all-ports.start <<'LOCAL'
#!/bin/sh
/usr/local/sbin/apa-arc-hy2-open-all-ports
LOCAL
    chmod 0755 /etc/local.d/apa-arc-hy2-open-all-ports.start
    rc-update add local default >/dev/null 2>&1 || true
  else
    warn "未检测到 systemd/OpenRC，端口规则已即时生效，但未配置开机自动恢复。"
  fi
  say "已开放所有入站 TCP/UDP 端口，并配置开机自动恢复（不会清空其他规则）。"
  warn "这会绕过 VPS 系统内部现有的入站端口限制；云服务商后台安全组/云防火墙仍需单独放行。"
}
detect_ips(){
  IPV4="$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)"
  IPV6="$(curl -6fsS --max-time 8 https://api64.ipify.org 2>/dev/null || true)"
  [[ "$IPV4" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || IPV4=""
  [[ "$IPV6" == *:* ]] || IPV6=""
  say "公网 IPv4：${IPV4:-不可用}"
  say "公网 IPv6：${IPV6:-不可用}"
  [[ -n "$IPV4$IPV6" ]] || die "未检测到可用公网 IP，请检查网络和出口。"
}
choose_host(){
  echo "选择节点地址："
  if [[ -n "$IPV4" ]]; then
    echo "1) IPv4：$IPV4"
  else
    echo "1) IPv4：不可用"
  fi
  if [[ -n "$IPV6" ]]; then
    echo "2) IPv6：$IPV6"
  else
    echo "2) IPv6：不可用"
  fi
  local c; c="$(ask '请选择 [1/2]：')"
  case "$c" in
    1)
      [[ -n "$IPV4" ]] || die "当前服务器没有可用的公网 IPv4 地址"
      HOST="$IPV4"
      IP_FAMILY="ipv4"
      ;;
    2)
      [[ -n "$IPV6" ]] || die "当前服务器没有可用的公网 IPv6 地址"
      HOST="$IPV6"
      IP_FAMILY="ipv6"
      ;;
    *)
      die "选择无效，请输入 1（IPv4）或 2（IPv6）"
      ;;
  esac
  say "节点地址：$HOST（$IP_FAMILY）"
}
port_is_listening(){
  local proto="$1" port="$2"
  # Ignore this installer's own sing-box listener so rerunning the installer
  # does not report its existing ports as conflicts.
  ss -H -lntu -p 2>/dev/null | awk -v proto="$proto" -v port="$port" '
    $1 == proto && $0 !~ /users:\(\("sing-box"/ {
      addr=$5
      sub(/^.*:/, "", addr)
      if (addr == port) found=1
    }
    END { exit !found }
  '
}

choose_port(){
  local raw
  raw="$(ask '请输入 HY2 UDP 端口（默认 443）：' 443)"
  [[ "$raw" =~ ^[0-9]+$ ]] || die "HY2 端口必须是数字"
  PORT=$((10#$raw))
  ((PORT>=1 && PORT<=65535)) || die "HY2 UDP 端口必须为 1-65535"
  say "仅配置 HY2：UDP 端口=$PORT"
}
choose_auth(){
  echo "证书方式："
  echo "1) 使用自己的域名，自动申请 Let's Encrypt 证书（需要域名解析到本机，TCP 80 可用）"
  echo "2) 使用 IP，自动生成自签名证书（客户端需跳过证书验证）"
  local c; c="$(ask '请选择 [1/2，默认2]：' 2)"
  mkdir -p "$CONF_DIR"
  if [[ "$c" == 1 ]]; then
    DOMAIN="$(ask '输入已解析到本机的域名：')"
    [[ "$DOMAIN" == *.* && "$DOMAIN" != *://* ]] || die "域名格式不正确"
    install_acme
    CERT="$CONF_DIR/fullchain.cer"; KEY="$CONF_DIR/private.key"
    "$HOME/.acme.sh/acme.sh" --issue --standalone -d "$DOMAIN" --keylength ec-256 --server letsencrypt
    "$HOME/.acme.sh/acme.sh" --install-cert -d "$DOMAIN" --ecc --fullchain-file "$CERT" --key-file "$KEY" --reloadcmd "systemctl restart sing-box 2>/dev/null || true"
    NODE_HOST="$DOMAIN"; SNI="$DOMAIN"; INSECURE=false
  else
    DOMAIN=""
    CERT="$CONF_DIR/server.crt"; KEY="$CONF_DIR/server.key"
    if [[ "$HOST" == *:* ]]; then SAN="IP:$HOST"; else SAN="IP:$HOST"; fi
    openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -days 3650 \
      -keyout "$KEY" -out "$CERT" -subj "/CN=$HOST" -addext "subjectAltName=$SAN" >/dev/null 2>&1
    NODE_HOST="$HOST"; SNI="$HOST"; INSECURE=true
  fi
}
install_acme(){
  if [[ ! -x "$HOME/.acme.sh/acme.sh" ]]; then
    curl -fsSL https://get.acme.sh | sh -s email="$(ask '证书通知邮箱（可留空）：' '')"
  fi
  [[ -x "$HOME/.acme.sh/acme.sh" ]] || die "acme.sh 安装失败"
}
latest_release(){
  curl -fsSL --retry 3 https://api.github.com/repos/SagerNet/sing-box/releases/latest |
    jq -er '.tag_name' | sed 's/^v//'
}
verify_release_asset(){
  local version="$1" asset="$2" archive="$3" digest actual
  digest="$(curl -fsSL --retry 3 --connect-timeout 15 \
    "https://api.github.com/repos/SagerNet/sing-box/releases/tags/v${version}" |
    jq -er --arg asset "$asset" '.assets[] | select(.name == $asset) | .digest')"
  [[ "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]] || die "官方 Release 未提供有效 SHA256 摘要：$asset"
  actual="$(openssl dgst -sha256 "$archive" | awk '{print $NF}')"
  [[ "${actual,,}" == "${digest#sha256:}" ]] || die "SHA256 校验失败：$asset（文件可能损坏或被篡改）"
  say "SHA256 校验通过：$asset"
}
download_binary(){
  local version="$1" tmp url libc_suffix="" member
  # Use disk-backed /var/tmp, not /tmp (often tmpfs). On 128 MiB VPS,
  # keeping both the 30 MiB archive and extracted binary in RAM can stall the host.
  local tmp_free
  tmp_free="$(df -Pm /var/tmp 2>/dev/null | awk 'NR==2 {print $4}')"
  [[ "$tmp_free" =~ ^[0-9]+$ ]] || tmp_free="$(df -Pm / | awk 'NR==2 {print $4}')"
  (( tmp_free >= 120 )) || { warn "/var/tmp 可用空间不足 120 MiB，取消下载以避免磁盘写满"; return 1; }
  tmp="$(mktemp -d /var/tmp/sing-box.XXXXXX)" || return 1
  # Alpine uses musl libc; download the matching official musl build.
  [[ "$OS_ID" == "alpine" ]] && libc_suffix="-musl"
  url="https://github.com/SagerNet/sing-box/releases/download/v${version}/sing-box-${version}-linux-${SB_ARCH}${libc_suffix}.tar.gz"
  say "[1/4] 下载 sing-box v$version（${OS_ID} / ${SB_ARCH}${libc_suffix}）"
  if ! curl -fL --retry 3 --connect-timeout 15 "$url" -o "$tmp/sb.tar.gz"; then
    warn "sing-box 下载失败"
    rm -rf "$tmp"
    return 1
  fi
  verify_release_asset "$version" "sing-box-${version}-linux-${SB_ARCH}${libc_suffix}.tar.gz" "$tmp/sb.tar.gz"
  say "[2/4] 下载完成，检查压缩包完整性"
  if ! tar -tzf "$tmp/sb.tar.gz" >/dev/null; then
    warn "sing-box 压缩包损坏或不完整"
    rm -rf "$tmp"
    return 1
  fi
  member="sing-box-${version}-linux-${SB_ARCH}${libc_suffix}/sing-box"
  if ! tar -tzf "$tmp/sb.tar.gz" | grep -Fx "$member" >/dev/null; then
    warn "压缩包中没有 sing-box 可执行文件"
    rm -rf "$tmp"
    return 1
  fi
  say "[3/4] 正在直接提取 sing-box（二进制，不展开整个目录）"
  if ! tar -xOzf "$tmp/sb.tar.gz" "$member" > "$tmp/sing-box.new"; then
    warn "sing-box 二进制提取失败"
    rm -rf "$tmp"
    return 1
  fi
  chmod 0755 "$tmp/sing-box.new"
  say "[4/4] 验证二进制并安装"
  "$tmp/sing-box.new" version >/dev/null 2>&1 || {
    warn "sing-box 二进制无法在当前系统运行（系统 libc 或架构可能不匹配）"
    rm -rf "$tmp"
    return 1
  }
  mkdir -p "$(dirname "$BIN")"
  if [[ -x "$BIN" ]]; then cp -a "$BIN" "${BIN}.bak"; fi
  install -m 0755 "$tmp/sing-box.new" "$BIN"
  rm -rf "$tmp"
  say "sing-box 已安装：$("$BIN" version | head -n1)"
}
configure_service(){
  mkdir -p "$CONF_DIR" "$EXPORT_DIR" "$BACKUP_DIR"
  PASSWORD="$(openssl rand -hex 18)"
  OBFS_PASSWORD="$(openssl rand -hex 18)"
  local listen
  listen="$([[ "$IP_FAMILY" == ipv6 ]] && echo '::' || echo '0.0.0.0')"
  jq -n --arg listen "$listen" --argjson port "$PORT" --arg password "$PASSWORD" \
    --arg obfs "$OBFS_PASSWORD" --arg cert "$CERT" --arg key "$KEY" \
    '{
      log:{level:"warn",timestamp:true},
      inbounds:[
        {type:"hysteria2",tag:"hy2-in",listen:$listen,listen_port:$port,
         users:[{password:$password}],
         obfs:{type:"salamander",password:$obfs},
         tls:{enabled:true,certificate_path:$cert,key_path:$key}}
      ],
      outbounds:[{type:"direct",tag:"direct"}]
    }' > "$CONF"
  chmod 600 "$CONF"
  "$BIN" check -c "$CONF"
  if has systemctl; then
    cat >/etc/systemd/system/sing-box.service <<'UNIT'
[Unit]
Description=sing-box HY2 service
After=network-online.target
Wants=network-online.target
[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
ExecStart=/usr/local/bin/sing-box run -c /etc/sing-box/config.json
Restart=on-failure
RestartSec=5s
LimitNOFILE=65535
[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now "$SERVICE"
  elif has rc-update; then
    cat >/etc/init.d/sing-box <<'INIT'
#!/sbin/openrc-run
command="/usr/local/bin/sing-box"
command_args="run -c /etc/sing-box/config.json"
command_background=true
pidfile="/run/sing-box.pid"
output_log="/var/log/sing-box.log"
error_log="/var/log/sing-box.err"
depend() { need net; }
INIT
    chmod +x /etc/init.d/sing-box
    rc-update add sing-box default
    rc-service sing-box restart || rc-service sing-box start
  else
    die "未检测到 systemd/OpenRC，已安装文件但无法注册服务"
  fi
}
write_clients(){
  local uri_host="$NODE_HOST"
  [[ "$uri_host" == *:* ]] && uri_host="[$uri_host]"
  local qpass qobfs qsni
  qpass="$(urlencode "$PASSWORD")"; qobfs="$(urlencode "$OBFS_PASSWORD")"; qsni="$(urlencode "$SNI")"
  local insecure_param=""
  $INSECURE && insecure_param="&insecure=1"
  printf 'hysteria2://%s@%s:%s/?obfs=salamander&obfs-password=%s&sni=%s%s#HY2\n' \
    "$qpass" "$uri_host" "$PORT" "$qobfs" "$qsni" "$insecure_param" > "$EXPORT_DIR/hy2.txt.tmp"
  mv -f "$EXPORT_DIR/hy2.txt.tmp" "$EXPORT_DIR/hy2.txt"
  cp "$EXPORT_DIR/hy2.txt" "$EXPORT_DIR/all-nodes.txt"
  [[ "$(wc -l < "$EXPORT_DIR/all-nodes.txt")" -eq 1 ]] || die "HY2 节点导出异常"
  base64 < "$EXPORT_DIR/all-nodes.txt" | tr -d '\n' > "$EXPORT_DIR/subscription.txt"
  jq -n --arg host "$NODE_HOST" --argjson port "$PORT" --arg password "$PASSWORD" \
    --arg obfs "$OBFS_PASSWORD" --arg sni "$SNI" --argjson insecure "$INSECURE" \
    '{outbounds:[{type:"hysteria2",tag:"HY2",server:$host,server_port:$port,password:$password,obfs:{type:"salamander",password:$obfs},tls:{enabled:true,server_name:$sni,insecure:$insecure}}]}' \
    > "$EXPORT_DIR/sing-box-client.json"
  cat >"$EXPORT_DIR/clash-meta.yaml" <<EOF
proxies:
  - name: HY2
    type: hysteria2
    server: $NODE_HOST
    port: $PORT
    password: "$PASSWORD"
    obfs: salamander
    obfs-password: "$OBFS_PASSWORD"
    sni: "$SNI"
    skip-cert-verify: $INSECURE
EOF
  rm -f "$EXPORT_DIR/vless-reality.txt" "$EXPORT_DIR/trojan.txt"
  chmod 600 "$EXPORT_DIR"/*
}
tune_kernel(){
  say "应用基础网络优化（不强制修改不支持的内核参数）"
  mkdir -p /etc/sysctl.d /var/backups/sing-box
  local sysctl_file=/etc/sysctl.d/99-sing-box-network.conf
  if [[ -e "$sysctl_file" && ! -e "${sysctl_file}.apa-arc.bak" ]]; then
    cp -a "$sysctl_file" "${sysctl_file}.apa-arc.bak"
    say "已备份原网络参数配置：${sysctl_file}.apa-arc.bak"
  fi
  cat >"$sysctl_file" <<'SYS'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.core.rmem_max=2500000
net.core.wmem_max=2500000
net.core.rmem_default=262144
net.core.wmem_default=262144
net.ipv4.udp_rmem_min=8192
net.ipv4.udp_wmem_min=8192
net.ipv4.ip_forward=1
SYS
  sysctl --system >/dev/null 2>&1 || warn "部分 sysctl 参数未能应用，可能是内核不支持"
  if sysctl net.ipv4.tcp_congestion_control 2>/dev/null | grep -q bbr; then
    say "BBR 已启用"
  else
    warn "当前内核未启用 BBR；不会强行替换内核"
  fi
  if sysctl net.core.default_qdisc 2>/dev/null | grep -q fq; then say "FQ 队列已设置"; fi
}
install_update_timer(){
  # Ensure the target directory exists; minimal Alpine images may omit /usr/local/sbin.
  install -d -m 0755 /usr/local/sbin
  # Install a manual updater on every supported init system.
  cat >/usr/local/sbin/sing-box-update <<'UPDATE'
#!/usr/bin/env bash
set -Eeuo pipefail
BIN=/usr/local/bin/sing-box
CONF=/etc/sing-box/config.json
BACK=/var/backups/sing-box
mkdir -p "$BACK"
command -v jq >/dev/null || { echo "缺少 jq"; exit 1; }
command -v curl >/dev/null || { echo "缺少 curl"; exit 1; }
. /etc/os-release
OS_ID="${ID,,}"
ARCH="$(uname -m)"
case "$ARCH" in x86_64|amd64) A=amd64;; aarch64|arm64) A=arm64;; armv7l) A=armv7;; *) echo "不支持的架构：$ARCH"; exit 1;; esac
LIBC_SUFFIX=""
[[ "$OS_ID" == "alpine" ]] && LIBC_SUFFIX="-musl"
V="$(curl -fsSL --retry 3 https://api.github.com/repos/SagerNet/sing-box/releases/latest | jq -er '.tag_name' | sed 's/^v//')"
CUR="$("$BIN" version | awk 'NR==1{print $3}' | sed 's/^v//')"
if [[ "$V" == "$CUR" ]]; then echo "sing-box 已是最新版本：$CUR"; exit 0; fi
echo "准备更新 sing-box：$CUR -> $V"
T="$(mktemp -d /var/tmp/sing-box-update.XXXXXX)"; trap 'rm -rf "$T"' EXIT
URL="https://github.com/SagerNet/sing-box/releases/download/v$V/sing-box-$V-linux-$A$LIBC_SUFFIX.tar.gz"
ASSET="sing-box-$V-linux-$A$LIBC_SUFFIX.tar.gz"
echo "[1/5] 下载 sing-box v$V"
curl -fL --retry 3 --connect-timeout 15 "$URL" -o "$T/sb.tgz"
echo "[2/5] 校验官方 SHA256 摘要"
DIGEST="$(curl -fsSL --retry 3 --connect-timeout 15 "https://api.github.com/repos/SagerNet/sing-box/releases/tags/v$V" | jq -er --arg asset "$ASSET" '.assets[] | select(.name == $asset) | .digest')"
[[ "$DIGEST" =~ ^sha256:[[:xdigit:]]{64}$ ]] || { echo "官方 Release 未提供有效 SHA256 摘要：$ASSET"; exit 1; }
ACTUAL="$(openssl dgst -sha256 "$T/sb.tgz" | awk '{print $NF}')"
[[ "${ACTUAL,,}" == "${DIGEST#sha256:}" ]] || { echo "SHA256 校验失败，停止更新"; exit 1; }
echo "[3/5] 检查压缩包完整性"
tar -tzf "$T/sb.tgz" >/dev/null
M="sing-box-${V}-linux-${A}${LIBC_SUFFIX}/sing-box"
tar -tzf "$T/sb.tgz" | grep -Fx "$M" >/dev/null || { echo "压缩包中未找到 sing-box：$M"; exit 1; }
echo "[4/5] 直接提取二进制（不展开整个目录）"
tar -xOzf "$T/sb.tgz" "$M" > "$T/sing-box.new"
C="$T/sing-box.new"
chmod 0755 "$C"
echo "[5/5] 验证新二进制"
"$C" version >/dev/null 2>&1 || { echo "新版本二进制无法在当前系统运行"; exit 1; }
"$C" check -c "$CONF"
STAMP="$(date +%Y%m%d%H%M%S)"
cp -a "$BIN" "$BACK/sing-box.$STAMP"
install -m 0755 "$C" "${BIN}.new"
mv -f "${BIN}.new" "$BIN"
restart_service(){
  if command -v systemctl >/dev/null 2>&1; then
    systemctl restart sing-box && systemctl is-active --quiet sing-box
  elif command -v rc-service >/dev/null 2>&1; then
    rc-service sing-box restart
  else
    echo "未找到 systemd 或 OpenRC"; return 1
  fi
}
if restart_service; then
  echo "sing-box 更新成功：$V"
  find "$BACK" -type f -name 'sing-box.*' -printf '%T@ %p\n' | sort -nr | awk 'NR>5{print $2}' | xargs -r rm -f
else
  echo "更新后服务启动失败，正在回滚"
  cp -a "$BACK/sing-box.$STAMP" "$BIN"
  restart_service || true
  exit 1
fi
UPDATE
  chmod 700 /usr/local/sbin/sing-box-update
  [[ -x /usr/local/sbin/sing-box-update ]] || die "更新脚本创建失败：/usr/local/sbin/sing-box-update"

  if has systemctl; then
    cat >/etc/systemd/system/sing-box-update.service <<'UNIT'
[Unit]
Description=Check and update sing-box
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/sing-box-update
UNIT
    cat >/etc/systemd/system/sing-box-update.timer <<'UNIT'
[Unit]
Description=Weekly sing-box update check
[Timer]
OnCalendar=weekly
Persistent=true
RandomizedDelaySec=1h
[Install]
WantedBy=timers.target
UNIT
    systemctl daemon-reload
    systemctl enable --now sing-box-update.timer
    say "已启用每周自动检查更新；也可手动运行 sing-box-update"
  else
    warn "当前为 OpenRC 系统；已安装手动更新命令：sing-box-update（未启用定时自动更新）"
  fi
}
install_jd_command(){
  install -d -m 0755 /usr/local/bin
  cat >/usr/local/bin/jd <<'JD'
#!/usr/bin/env bash
set -euo pipefail
FILE=/root/sing-box/hy2.txt
case "${1:-show}" in
  show|nodes)
    echo "========== HY2 节点 =========="
    [[ -s "$FILE" ]] || { echo "HY2 节点文件不存在或为空：$FILE"; exit 1; }
    grep -E '^hysteria2://' "$FILE" | head -n 1
    ;;
  *) echo "用法：jd（显示 HY2 节点）或 jd nodes"; exit 2 ;;
esac
JD
  chmod 0755 /usr/local/bin/jd
  say "HY2 节点查看命令已安装：输入 jd 即可显示节点链接。"
}
show_result(){
  echo
  say "HY2 安装完成"
  echo "节点地址：$NODE_HOST"
  echo "UDP 端口：$PORT"
  echo "密码：$PASSWORD"
  echo "混淆方式：Salamander"
  echo "混淆密码：$OBFS_PASSWORD"
  echo "证书验证跳过：$INSECURE"
  echo "===== HY2 节点链接 ====="
  cat "$EXPORT_DIR/hy2.txt"
  echo
  echo "HY2 节点：$EXPORT_DIR/hy2.txt"
  echo "Base64 订阅：$EXPORT_DIR/subscription.txt"
  echo "sing-box 客户端配置：$EXPORT_DIR/sing-box-client.json"
  echo "Clash Meta 配置：$EXPORT_DIR/clash-meta.yaml"
  echo "服务状态：systemctl status sing-box（OpenRC 使用 rc-service sing-box status）"
  echo "更新命令：/usr/local/sbin/sing-box-update"
  echo "此版本只运行 Hysteria2。"
}
main(){
  need_root
  detect_os
  prepare_low_memory_host
  install_deps
  configure_open_all_ports
  tune_kernel
  detect_ips
  choose_host
  choose_port
  choose_auth
  if [[ -x "$BIN" ]] && "$BIN" version >/dev/null 2>&1; then
    local installed_ver
    installed_ver="$("$BIN" version 2>/dev/null | awk 'NR==1{print $3}')"
    say "检测到 sing-box 已安装（版本：${installed_ver:-未知}），跳过下载和安装。"
  else
    say "未检测到可用的 sing-box，开始下载安装..."
    local ver
    ver="$(latest_release)" || die "无法获取 sing-box 最新版本"
    download_binary "$ver" || die "sing-box 下载或安装失败"
  fi
  configure_service
  write_clients
  install_jd_command
  install_update_timer
  show_result
}
case "${1:-install}" in
  install) main ;;
  preflight) check_vps ;;
  repair-update) need_root; install_update_timer; say "更新脚本已重新安装；现有节点配置和密码未更改。" ;;
  install-jd) need_root; install_jd_command ;;
  update) need_root; /usr/local/sbin/sing-box-update ;;
  status) systemctl status sing-box --no-pager 2>/dev/null || rc-service sing-box status ;;
  *) echo "用法：bash install.sh [install|preflight|install-jd|repair-update|update|status]"; exit 2 ;;
esac
