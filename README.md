# apa-arc-hy2

纯 HY2（Hysteria 2）一键安装脚本，使用 sing-box 作为服务端核心。

## 一键安装

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/apa-arc/apa-arc-hy2/main/install.sh)
```

每次运行都会先从 GitHub `main` 分支获取最新 `install.sh`，通过 Bash 语法检查后再执行；获取失败或检查不通过时会停止，不会悄悄运行旧脚本。安装命令长期固定不变。

## 当前脚本功能

- 自动识别 Debian、Ubuntu、Alpine、RHEL/CentOS/Rocky/AlmaLinux/Fedora 系统及 CPU 架构
- 自动检测公网 IPv4 / IPv6，并由用户选择可用的 IP 类型
- 安装时自动放行系统内部防火墙的全部入站 TCP/UDP 端口，并配置开机自动恢复；不清空现有规则，不识别或切换防火墙前端\n- HY2 服务本身仍只监听用户选择的单个 UDP 端口，不运行其他代理协议
- 支持域名 Let's Encrypt 证书（HTTP-01，需要 TCP 80 可访问）或自动生成带 IP SAN 的自签名证书
- 自动获取并安装 sing-box 最新正式版；下载后校验 GitHub Release 提供的 SHA256 摘要，校验失败立即停止
- 只部署 Hysteria 2 + Salamander 混淆，不安装或配置 VLESS Reality、Trojan
- 只输出 HY2 分享链接、Base64 订阅、sing-box 客户端 JSON 和 Clash Meta YAML
- 在内核支持时启用 BBR，并设置 FQ 与基础 UDP 缓冲区参数
- systemd 系统每周检查 sing-box 更新；更新前备份二进制，配置校验失败或服务启动失败时回滚
- 更新只替换 sing-box 程序，不重写服务端 HY2 配置

## 导出文件

安装后生成在服务器 `/root/sing-box/`：

- `hy2.txt`：HY2 节点 URI
- `all-nodes.txt`：单条 HY2 节点链接
- `subscription.txt`：HY2 节点链接的 Base64 编码订阅内容
- `sing-box-client.json`：仅含 HY2 的 sing-box 客户端配置
- `clash-meta.yaml`：仅含 HY2 的 Clash Meta 配置

## 管理

```bash
systemctl status sing-box
/usr/local/sbin/sing-box-update
jd
```

Alpine/OpenRC 系统使用：

```bash
rc-service sing-box status
```

## 重要说明

- 域名证书申请使用 ACME standalone HTTP-01，域名必须解析到本机，且 TCP 80 端口申请时可用。
- IP 证书为自签名证书，客户端配置会启用跳过证书验证；请妥善保护节点 URI 和密码。
- 脚本不会强制更换内核。BBR 不受当前内核支持时会提示，不会盲目升级内核。
- 本仓库当前为纯 HY2 版本，不安装或配置其他代理协议。\n- **安全警告：** 安装脚本会开放服务器所有入站 TCP/UDP 端口，系统内部防火墙将不再限制这些端口。请确认你接受 SSH、数据库、管理面板等服务暴露在公网的风险。此操作不会自动修改云服务商控制台中的安全组/云防火墙；若服务商侧仍有限制，仍需在服务商控制台处理。
