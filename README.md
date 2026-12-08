# singbox-deploy

为主流 Linux 主机提供可读、可分步执行的 sing-box 安装脚本，也可一键安装。

固定官方版本 **1.14.3**，默认只安装 **AnyTLS＋REALITY**，可按需通过 `PROTOCOLS` 选装 **VLESS＋REALITY＋Vision** 与 **Hysteria2（内置自签 TLS，免域名、零 `openssl` 依赖）**，使用服务器自身出口，自动适配当前正在运行的服务管理器。

| 系统家族 | 架构 | 运行库 | 服务管理器 |
|---|---|---|---|
| Debian / Ubuntu / Mint / Armbian | amd64 / arm64 | glibc（旧版自动回退官方静态构建） | systemd / 容器 pidfile |
| Rocky / Alma / CentOS / Fedora / RHEL | amd64 / arm64 | glibc（旧版自动回退官方静态构建） | systemd / 容器 pidfile |
| Arch / openSUSE | amd64 / arm64 | glibc | systemd / 容器 pidfile |
| Alpine / OpenWrt | amd64 / arm64 | musl | OpenRC / 容器 pidfile |
| 其他通用 Linux | amd64 / arm64 | 官方纯静态构建 | 实测运行态 |

## 安装

下载或克隆整个仓库，以 root 身份进入项目目录执行；不要只下载 `install.sh`：

```sh
# 默认只装 AnyTLS + REALITY
sh install.sh
```

按需选装其他协议或组合（`anytls`、`vless`、`hy2` 任意单选或多选）：

```sh
# 跨洋高丢包线路加装 Hysteria2（自动生成十年期自签 TLS 证书）
PROTOCOLS=anytls,hy2 sh install.sh

# 三协议全开
PROTOCOLS=anytls,vless,hy2 sh install.sh

# 单开 VLESS + REALITY + Vision
PROTOCOLS=vless sh install.sh
```

入口从上到下执行：检查环境 → 安装缺少的基础依赖 → 下载并校验官方核心 → 建立命令入口 → 注册服务与自启 → 按所选协议生成配置 → 启动并检查监听归属。

下载进度实时显示，默认只显示步骤与最终结果。任何一步失败都会停止，显示出错步骤；修复后可以重新运行。已有不同的核心入口、服务定义或无匹配凭据的配置不会被覆盖；不修改系统防火墙或内核 `sysctl`，也不会误杀外部进程。

重复运行会复用已有密码、UUID、REALITY 密钥、自签证书和已保存参数，并重启服务应用配置。从旧版双协议部署升级且未显式传入 `PROTOCOLS` 时，自动保留原有的 `anytls,vless` 组合与全部密钥，不中断在用客户端。

预览安装计划，不安装依赖、不下载或改服务：

```sh
sh install.sh --dry-run
```

查看各步骤的详细输出：

```sh
sh install.sh --verbose
```

## 默认配置

| 项目 | 默认值 |
|---|---|
| 默认启用协议（`PROTOCOLS`） | `anytls`（可选加装 `vless`、`hy2`） |
| AnyTLS＋REALITY | TCP `10443`，共享密码 |
| VLESS＋REALITY＋Vision（选装） | TCP `11443`，共享 UUID |
| Hysteria2（选装） | UDP `12443`，共享密码 ＋ `sing-box` 内置自签 TLS 证书 |
| 监听地址 | `0.0.0.0` |
| REALITY 目标（`REALITY_SERVER`） | `www.apple.com:443` |
| Hysteria2 自签 SNI（`HY2_SNI`） | `www.bing.com` |
| 出口 | 服务器自身出口 |
| 核心目录 | `/opt/singbox/core` |
| 核心命令 | `/usr/local/bin/sing-box` |
| 服务端配置 | `/etc/sing-box/config.json` |
| 自签证书目录（启用 `hy2` 时） | `/etc/sing-box/certs/hy2.pem`、`hy2.key`，权限 `600` |
| 持久参数与凭据 | `/etc/sing-box/credentials.env`，权限 `600` |

所有设备可共用同一组连接参数。首次执行按启用协议生成认证信息，后续复用。调整协议、端口或握手目标时在命令前传入环境变量，成功后会自动保存：

```sh
PROTOCOLS=anytls,hy2 ANYTLS_PORT=20443 HY2_PORT=22443 REALITY_SERVER=www.apple.com sh install.sh
```

一键入口使用表内固定安装路径。`CORE_ROOT`、`BIN_DIR`、`SING_BOX` 和 `CONFIG_DIR` 若在当前环境中设置为其他路径，需要先取消这些变量，避免与服务模板混用。

## 安装后检查与导出

只检查服务与当前配置启用协议的 TCP / UDP 监听归属，不重启：

```sh
sh scripts/06-start-service.sh --check
```

查看已启用协议、端口、公钥和 Hysteria2 自签证书 SHA-256 指纹（默认脱敏，不显示密码和私钥；加 `--json` 输出完整 JSON 供自动化工具或 Agent 读取）：

```sh
sh scripts/07-export-endpoints.sh --redacted
sh scripts/07-export-endpoints.sh --json
```

查看运行日志：

```sh
# systemd 主机（Debian / Ubuntu / Rocky / CentOS / Arch / openSUSE）
journalctl -u sing-box.service -n 30 --no-pager

# OpenRC 主机（Alpine）或无 init 容器（pidfile 模式）
tail -n 30 /var/log/sing-box/stderr.log
```

独立公网 IP 使用公网地址和监听端口；NAT 主机按供应商分配确认公网 TCP / UDP 端口到内部监听端口的映射。若本机启用了 `ufw` 或 `firewalld`，脚本只给出只读提醒，不自动改写防火墙规则。

## 从头测试与卸载还原

预览清理范围，再按需执行清理：

```sh
sh scripts/00-reset-environment.sh
sh scripts/00-reset-environment.sh --apply
```

清理会停止本项目服务、取消自启，把部署文件移入 `/var/backups/singbox-manual/` 下的私有备份，然后可重新执行 `sh install.sh`。一键安装本身不会调用清理脚本。

## 项目结构

```text
install.sh     一键安装入口，调用 01～06
scripts/       00 清理；01～06 分步安装；07 只读导出端点与指纹
lib/           主流 Linux 环境识别、包管理适配与协议列表规范化
config/        基础服务端模板与 AnyTLS / VLESS / Hysteria2 按需入站模板
service/       systemd / OpenRC 服务模板
docs/          分步操作和开发验收手册
tools/         Windows 上传工具、SSH 自动验收工具与路由可视化工具
tests/         离线与隔离回归检查
generated/     忽略提交的打包文件、原始测试报告
```

详细操作见 [分步手册](docs/manual.md)，配置字段见 [配置说明](config/README.md)，测试范围见 [测试说明](docs/testing.md)。
