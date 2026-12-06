# 纯 IPv6 VPS 的 WARP IPv4 出口

通过原生 IPv6 连接 Cloudflare WARP，将系统的默认 IPv4 出站路由设为 `warp4`。IPv6 默认路由、DNS、Netplan 和 SSH 配置保留原样。应用可以直接连接 IPv4 地址和站点。

## 安装

适用于有原生 IPv6 默认路由、没有其他 IPv4 默认出口的 Linux VPS。支持 x86_64 和 ARM64，需要 systemd、`/dev/net/tun`、`curl`、iproute2，以及 `unzip` 或 Python 3。WARP 使用 IPv6 UDP 443 连接 Cloudflare。

在 VPS 的终端复制执行。普通用户通过 `sudo` 安装，root 用户直接执行脚本。首次执行会注册一个免费的 WARP 设备并接受 [Cloudflare WARP 服务条款](https://developers.cloudflare.com/warp-client/legal/)。

```bash
(
  installer=$(mktemp) || exit 1
  trap 'rm -f -- "$installer"' EXIT
  curl -6 -fsSL --connect-timeout 10 --max-time 60 \
    https://raw.githubusercontent.com/imagehubcc/warp-ipv4-egress/main/install.sh \
    -o "$installer" || exit 1
  if [ "$(id -u)" -eq 0 ]; then
    bash "$installer"
  else
    sudo bash "$installer"
  fi
)
```

安装程序会校验上游 ZIP 的 SHA-256。通过 Cloudflare 验证 IPv4 出口并确认 IPv6 默认路由后，才会启用开机自启。重复执行会验证已有实例。首次安装验证失败时会撤回服务和路由，保留已经创建的设备注册配置供重试。

## 服务管理

```bash
systemctl status usque-warp
journalctl -u usque-warp -n 40 --no-pager
curl -4 --noproxy '*' -fsS https://www.cloudflare.com/cdn-cgi/trace
```

管理员可以用 `systemctl stop usque-warp` 临时关闭 WARP，或用 `systemctl disable --now usque-warp` 同时关闭开机自启。用 `systemctl enable --now usque-warp` 恢复。

## 上游

安装包使用 [Diniboy1123/usque v4.2.1](https://github.com/Diniboy1123/usque/releases/tag/v4.2.1) 发布的原始 Linux 二进制归档，连同 MIT 许可放在 `vendor/` 下。纯 IPv6 VPS 通过 GitHub Raw 直接下载这些文件。
