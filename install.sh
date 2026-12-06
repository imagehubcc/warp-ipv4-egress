#!/usr/bin/env bash
set -euo pipefail
umask 077

readonly version=4.2.1
readonly raw_url=https://raw.githubusercontent.com/imagehubcc/warp-ipv4-egress/main
readonly service=usque-warp.service
readonly iface=warp4
readonly binary=/usr/local/bin/usque-warp
readonly config=/etc/usque-warp/config.json
readonly hook=/usr/local/libexec/usque-warp-route
readonly unit=/etc/systemd/system/usque-warp.service

fail() { printf '错误：%s\n' "$*" >&2; exit 1; }
exists() { [[ -e $1 || -L $1 ]]; }
ipv6_defaults() {
  ip -6 route show table main default | sed -E 's/ expires [0-9]+sec//g' | sort
}

verify_egress() {
  local trace address state attempt
  for ((attempt=1; attempt<=8; attempt++)); do
    if systemctl is-active --quiet "$service" &&
       ip -4 route get 1.1.1.1 2>/dev/null | grep -Fq " dev $iface "; then
      if trace=$(curl -4 -fsS --noproxy '*' --connect-timeout 5 --max-time 8 \
          https://www.cloudflare.com/cdn-cgi/trace); then
        address=$(sed -n 's/^ip=//p' <<< "$trace")
        state=$(sed -n 's/^warp=//p' <<< "$trace")
        if [[ $address =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ && $state =~ ^(on|plus)$ ]]; then
          [[ $(ipv6_defaults) == "$original_ipv6" ]] || fail 'IPv6 默认路由在安装期间发生变化。'
          printf 'IPv4 出口：%s（warp=%s）\n' "$address" "$state"
          printf '原生 IPv6 默认路由：%s\n' "$original_ipv6"
          return 0
        fi
      fi
    fi
    sleep 2
  done
  return 1
}

[[ $# -eq 0 ]] || fail '用法：sudo bash install.sh'
[[ $EUID -eq 0 ]] || fail '请用 sudo 或 root 运行。'
for cmd in curl ip sed sort grep flock systemctl; do
  command -v "$cmd" >/dev/null || fail "缺少命令：$cmd"
done
[[ -d /run/systemd/system ]] || fail '需要以 systemd 管理服务。'
[[ -c /dev/net/tun ]] || fail '当前 VPS 未提供 /dev/net/tun。'
exec 9>/run/usque-warp-install.lock
flock -n 9 || fail '另一个 WARP 安装进程正在运行。'
original_ipv6=$(ipv6_defaults)
[[ -n $original_ipv6 ]] || fail '找不到原生 IPv6 默认路由。'

existing_ipv4=$(ip -4 route show table main default)
if [[ -n $existing_ipv4 && ( $existing_ipv4 == *$'\n'* ||
      ! $existing_ipv4 =~ ^default\ dev\ warp4\ proto\ static\ scope\ link\ metric\ 42760[[:space:]]*$ ) ]]; then
  fail '已存在其他 IPv4 默认路由，请先检查现有出口。'
fi

if exists "$unit" || exists "$hook" || exists "$binary"; then
  if [[ -f $unit && ! -L $unit && -x $hook && ! -L $hook && -x $binary && ! -L $binary &&
        -s $config && ! -L $config ]] &&
     grep -Fq 'ExecStart=/usr/local/bin/usque-warp -c /etc/usque-warp/config.json nativetun -6 --no-tunnel-ipv6 --interface-name warp4 ' "$unit"; then
    printf '%s\n' '已安装 WARP IPv4 出口，重新验证现有配置。'
    systemctl start "$service"
    verify_egress || fail "现有 WARP 出口验证失败。查看 journalctl -u $service。"
    systemctl enable "$service"
    exit 0
  fi
  fail '检测到冲突的 WARP 文件或不完整的安装，请先检查。'
fi
[[ -z $existing_ipv4 ]] || fail '发现未被此安装管理的 WARP 路由。'
if ip link show dev "$iface" >/dev/null 2>&1; then
  fail "已有同名接口：$iface"
fi
if exists "${config%/*}" &&
   [[ ! -d ${config%/*} || -L ${config%/*} || ! -s $config || -L $config ]]; then
  fail "现有配置目录不符合预期：${config%/*}"
fi

case "$(uname -m)" in
  x86_64)
    arch=amd64
    digest=4117e20695078af9c11edecd1a826c009bbc7ea0b7f64458612b4198910bc313
    ;;
  aarch64|arm64)
    arch=arm64
    digest=c88b061c2a567f30813d7505637d1fb6fe7ec5898b5b61fd05122409fa5ad925
    ;;
  *) fail '目前支持 x86_64 和 ARM64。' ;;
esac
for cmd in sha256sum install mktemp timeout hostname systemd-analyze; do
  command -v "$cmd" >/dev/null || fail "缺少命令：$cmd"
done
if ! command -v unzip >/dev/null && ! command -v python3 >/dev/null; then
  fail '需要 unzip 或 Python 3 解包。'
fi

work=$(mktemp -d)
installing=no
cleanup() {
  local status=$?
  if [[ $status -ne 0 && $installing == yes ]]; then
    systemctl disable --now "$service" >/dev/null 2>&1 || true
    rm -f -- "$unit" "$hook" "$binary"
    systemctl daemon-reload || true
    printf '已撤回本次服务安装。已注册的设备配置保留在 %s，重试时可以复用。\n' "$config" >&2
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

archive=usque_${version}_linux_${arch}.zip
printf '通过 IPv6 下载 usque %s（%s）…\n' "$version" "$arch"
curl -6 -fsSL --noproxy '*' --proto '=https' --proto-redir '=https' \
  --connect-timeout 10 --max-time 120 --retry 2 -o "$work/$archive" "$raw_url/vendor/$archive"
printf '%s  %s\n' "$digest" "$work/$archive" | sha256sum -c
if command -v unzip >/dev/null; then
  unzip -p "$work/$archive" usque > "$work/usque"
else
  python3 - "$work/$archive" "$work/usque" <<'PY'
import sys
from pathlib import Path
from zipfile import ZipFile
with ZipFile(sys.argv[1]) as archive:
    Path(sys.argv[2]).write_bytes(archive.read("usque"))
PY
fi
chmod 755 "$work/usque"

if [[ ! -s $config ]]; then
  printf '%s\n' '注册 Cloudflare WARP 设备…'
  if ! timeout 65 "$work/usque" -c "$work/config.json" register -a -n "$(hostname -s)" >"$work/register.log" 2>&1; then
    grep -Ei 'error|fail|timeout|rate.limit|status code' "$work/register.log" |
      grep -Eiv 'private|token|license|secret|authorization' >&2 || true
    fail 'WARP 设备注册失败。'
  fi
  [[ -s $work/config.json ]] || fail 'WARP 注册未生成设备配置。'
  install -d -m 700 -- "${config%/*}"
  install -m 600 -- "$work/config.json" "$config"
fi

cat > "$work/route" <<'ROUTE'
#!/usr/bin/env bash
set -eu
case "${USQUE_EVENT:-}" in
  connect)
    [[ ${USQUE_IFACE:-} == warp4 ]]
    exec /usr/sbin/ip -4 route replace default dev warp4 proto static metric 42760
    ;;
  disconnect|stop)
    /usr/sbin/ip -4 route del default dev warp4 proto static metric 42760 2>/dev/null || true
    ;;
  *) exit 1 ;;
esac
ROUTE

cat > "$work/$service" <<'UNIT'
[Unit]
Description=Cloudflare WARP IPv4 egress over IPv6 (usque)
Wants=network-online.target
After=network-online.target

[Service]
ExecStart=/usr/local/bin/usque-warp -c /etc/usque-warp/config.json nativetun -6 --no-tunnel-ipv6 --interface-name warp4 --always-reconnect --on-connect /usr/local/libexec/usque-warp-route --on-disconnect /usr/local/libexec/usque-warp-route
ExecStopPost=/usr/bin/env USQUE_EVENT=stop /usr/local/libexec/usque-warp-route
Restart=always
RestartSec=5s
TimeoutStopSec=15s
NoNewPrivileges=yes
CapabilityBoundingSet=CAP_NET_ADMIN
ProtectSystem=strict
ProtectHome=yes

[Install]
WantedBy=multi-user.target
UNIT

installing=yes
install -D -m 755 -- "$work/usque" "$binary"
install -D -m 755 -- "$work/route" "$hook"
install -D -m 644 -- "$work/$service" "$unit"
systemd-analyze verify "$unit"
systemctl daemon-reload
systemctl start "$service"
if ! verify_egress; then
  journalctl -u "$service" -n 18 --no-pager >&2 || true
  fail 'WARP IPv4 出口验证失败。'
fi
systemctl enable "$service"
printf '服务已启用开机自启：%s\n' "$service"
