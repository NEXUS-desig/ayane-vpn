# AYANE VPN · 绫音节点

**一条命令，在全新的 Ubuntu / Debian 服务器上部署 VLESS + Reality、Hysteria2 和 3x-ui 管理面板。**

[![License](https://img.shields.io/badge/License-MIT-ff6b45?style=flat-square)](LICENSE)
![Shell](https://img.shields.io/badge/Shell-Bash-4eaa25?style=flat-square&logo=gnubash&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Linux%20amd64%20%7C%20arm64-171614?style=flat-square)
![3x-ui](https://img.shields.io/badge/Panel-3x-ui-ff6b45?style=flat-square)

> 443 端口**同一端口复用**：带 SNI 的 TLS 流量走 Xray Reality（隐身伪装），无 SNI 的 IP 直连打开 3x-ui 管理面板。
> VLESS + Reality 由 3x-ui 统一管理（用户 / 流量 / 节点），Hysteria2 独立运行作为 UDP 备用线路。
> 全程自动：密钥与密码随机生成、自签 HTTPS 证书、systemd 服务、防火墙放行、BBR、客户端导入链接。

![架构总览](docs/architecture.svg)

## 亮点

- **3x-ui 面板开箱即用**：非交互安装 3x-ui，自动生成随机安全路径与登录密码；通过面板 API 自动创建 `VLESS-Reality` 入站，打开面板就能管理用户与流量
- **443 SNI 复用**：`nginx stream` 按 SNI 分流 —— 浏览器 / IP 直连进入 3x-ui 面板，Reality 客户端透明通过，互不干扰、只占一个端口
- **VLESS + Reality**：TCP 443，`xtls-rprx-vision` 流控，SNI 伪装域名可自定义，无需域名与证书
- **Hysteria2**：UDP 443，QUIC 传输，自签 ECDSA 证书，链接自动带 `insecure=1`
- **零依赖、防呆**：自动识别 amd64 / arm64 / armv7，端口占用自动顺延，ufw 已启用时自动放行，开启 BBR
- **两条链接一键导入**：部署结束直接打印 `vless://` 与 `hysteria2://`，并保存到 `/etc/vpn-node/links.txt`（仅 root 可读）
- **可随时回显 / 重装 / 卸载**：`--info`、`--reinstall`、`--uninstall`
- **精简模式**：`--no-panel` 不安装 3x-ui 与 nginx，仅部署独立 Xray + Hysteria2

![终端输出示例](docs/terminal.svg)

## 快速开始

在全新的 Ubuntu 22.04 / 24.04 / 26.04（Debian 12+ 亦可）服务器上，以 root 运行：

```bash
sudo bash ayane-vpn.sh
```

部署完成后会打印并保存：

| 内容 | 位置 |
| --- | --- |
| 节点链接 + 面板账号密码 | `/etc/vpn-node/links.txt`（0600） |
| 机器可读元数据 | `/etc/vpn-node/meta.env`（0600） |
| 3x-ui 安装日志 | `/etc/vpn-node/3xui-install.log` |
| 3x-ui 自身设置 | `/etc/x-ui/install-result.env` |

> 请确认云服务商安全组 / 防火墙已放行 **TCP 443** 与 **UDP 443**（改端口则放行对应端口）。

再次查看节点与面板信息：

```bash
sudo bash ayane-vpn.sh --info
```

## 命令行选项

| 参数 / 环境变量 | 默认 | 说明 |
| --- | --- | --- |
| `--reality-port <端口>` | `443` | Reality 对外 TCP 端口（由 nginx stream 监听并复用给面板） |
| `--hy2-port <端口>` | `443` | Hysteria2 对外 UDP 端口 |
| `--sni <域名>` | `www.microsoft.com` | Reality 伪装域名（同时作为 Hysteria2 伪装站点） |
| `--hy2-sni <域名>` | 同 `--sni` | 仅指定 Hysteria2 伪装站点 |
| `--panel-user <用户名>` | `admin` | 3x-ui 登录用户名 |
| `--panel-password <密码>` | 随机 18 位 | 3x-ui 登录密码 |
| `--web-path <路径>` | 随机 10 位 | 3x-ui 安全路径（面板地址 `/<路径>/`） |
| `--no-panel` | 关 | 精简模式：不装 3x-ui / nginx，独立 Xray + Hysteria2 |
| `--info` | | 查看节点链接、面板地址、服务状态 |
| `--reinstall` | | 清空旧部署并全部重装（密钥 / 密码 / 面板数据重置） |
| `--uninstall` | | 卸载（nginx 软件包保留，只移除本脚本的配置） |
| `GH_PROXY` 环境变量 | `https://gh-proxy.com/` | GitHub 下载加速前缀；置空则直连 |
| `NO_COLOR=1` | | 关闭彩色输出 |

示例：

```bash
sudo bash ayane-vpn.sh --reality-port 8443 --hy2-port 8444 --sni www.bing.com
sudo bash ayane-vpn.sh --panel-user admin --panel-password 'MyStrongPass!'
sudo bash ayane-vpn.sh --no-panel
GH_PROXY= sudo bash ayane-vpn.sh
```

## 工作原理

![SNI 复用](docs/architecture.svg)

1. **nginx stream（TCP 443）** 只读取 ClientHello 中的 SNI，不终止 TLS：
   - SNI 为空（浏览器直接访问 `https://IP/...` 或 IP 直连）→ 转发到 `127.0.0.1:18443`（3x-ui 面板，HTTPS 自签证书）
   - SNI 为任意域名（Reality 客户端，如 `www.microsoft.com`）→ 转发到 `127.0.0.1:10443`（3x-ui 管理的 Xray）
2. **3x-ui** 启动自带 Xray，脚本通过面板 API（带 CSRF 令牌）添加 `VLESS-Reality` 入站，监听 `127.0.0.1:10443`，流控 `xtls-rprx-vision`
3. **Hysteria2** 独立 systemd 服务（`hysteria-server.service`）监听 UDP 443，与 TCP 443 互不冲突
4. 面板 HTTPS 使用自签 IP 证书（含 `IP:公网IP`、`IP:127.0.0.1`、`DNS:localhost` SAN），首次访问浏览器提示不受信任时点「高级 → 继续访问」

### 面板里能看到什么

- **入站列表**：`VLESS-Reality`（监听 127.0.0.1:10443，外部经 443 进入）
- **客户端 / 用户**：随时添加 / 删除用户、设置流量与到期时间、查看实时流量
- **节点信息 / 二维码**：直接复制或扫码导入

> Hysteria2 不由 3x-ui 管理（3x-ui 仅管理 Xray 系协议），其配置在 `/etc/hysteria/config.yaml`，链接在 `/etc/vpn-node/links.txt`。

## 端口与防火墙

| 端口 | 协议 | 用途 | 对外 |
| --- | --- | --- | --- |
| `443`（可改） | TCP | nginx stream：SNI → Xray Reality；无 SNI → 3x-ui 面板 | 是 |
| `443`（可改） | UDP | Hysteria2 | 是 |
| `10443` | TCP | 3x-ui 管理的 Xray 入站 | 否（127.0.0.1） |
| `18443` | TCP | 3x-ui 管理面板（HTTPS） | 否（127.0.0.1） |

- ufw 处于启用状态时自动放行对应 TCP/UDP 端口；云服务器请在安全组放行
- 系统已开启 BBR（内核支持时）

## 文件与服务位置

| 项目 | 路径 |
| --- | --- |
| 脚本 | `ayane-vpn.sh` |
| Hysteria2 配置 / 证书 | `/etc/hysteria/config.yaml`、`server.crt`、`server.key` |
| 3x-ui 程序 / 数据 | `/usr/local/x-ui/`、`/etc/x-ui/`（含 `x-ui.db`、`panel.crt`、`panel.key`） |
| nginx SNI 复用配置 | `/etc/nginx/stream-vpn.conf`（原 `nginx.conf` 备份为 `nginx.conf.ayane-bak`） |
| 节点链接 / 元数据 | `/etc/vpn-node/links.txt`、`meta.env` |
| systemd 服务 | `nginx.service`、`x-ui.service`、`hysteria-server.service`（精简模式为 `xray.service`） |
| 常用排障 | `systemctl status x-ui nginx hysteria-server`、`journalctl -u x-ui -n 50 --no-pager` |

## 常见问题

**浏览器提示「您的连接不是私密连接」？**
面板使用自签 IP 证书，点「高级 → 继续访问」即可；或通过 SSH 隧道访问 `https://127.0.0.1:18443/<路径>/`。

**面板为什么和节点共用一个端口？**
这是有意的 SNI 复用：浏览器 / IP 直连没有 SNI → 面板；Reality 客户端始终发送 SNI → Xray。同一个 443 端口，对外只暴露一个端口。

**为什么访问面板用 IP，节点链接里也是 IP？**
Reality 与 Hysteria2 都支持纯 IP；Hysteria2 使用自签证书，客户端链接已带 `insecure=1`。Reality 的 SNI 只用于握手伪装，不要求域名指向本机。

**改端口后面板地址是什么？**
`--reality-port 8443` 时面板地址为 `https://IP:8443/<路径>/`，节点链接中的端口也会自动变为 8443。

**Cloudflare / CDN 套在域名上？**
不要用 CDN 代理 Reality / Hysteria2 流量；本脚本直接以 IP 连接，无需域名。

**Hysteria2 的密码 / 端口想改？**
修改 `/etc/hysteria/config.yaml` 后 `systemctl restart hysteria-server`，或直接 `--reinstall`（全部重置）。

**如何从旧版（无面板）迁移到带 3x-ui 的版本？**
直接 `sudo bash ayane-vpn.sh --reinstall`：会清理旧的独立 Xray 服务并重新生成全部密钥与面板数据（旧链接失效）。

## 安全说明

- 节点信息（UUID / Reality 私钥 / Hysteria2 密码 / 面板密码）保存在 `/etc/vpn-node/`（0700）与 root 可读的配置文件中，`--info` 输出包含敏感信息，不要发到公开场合
- 3x-ui 面板仅监听 `127.0.0.1`，外部只能通过 443 端口无 SNI 访问，并受随机安全路径保护；可自行在 3x-ui 中开启二步验证或改强密码
- Hysteria2 使用自签证书（`insecure=1`），传输内容依赖 QUIC + 密码认证；对自用节点属于常见做法
- 建议定期在面板中更新 3x-ui 与 Xray 版本

## 目录结构

```
ayane-vpn/
├─ ayane-vpn.sh              # 一键部署脚本（v2：3x-ui + SNI 复用）
├─ README.md
├─ LICENSE                   # MIT
└─ docs/
   ├─ architecture.svg       # 架构图
   └─ terminal.svg           # 终端输出示意
```

## 致谢

- [3x-ui](https://github.com/MHSanaei/3x-ui) — Xray 网页管理面板
- [Xray-core](https://github.com/XTLS/Xray-core) — VLESS + Reality
- [Hysteria2](https://github.com/apernet/hysteria) — 高性能 QUIC 协议
- [nginx](https://nginx.org/) — `stream` 模块 SNI 复用

## License

[MIT](LICENSE) © 2026 NEXUS-desig
