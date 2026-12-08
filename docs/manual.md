# 分步操作

所有命令在服务器的项目根目录中以 root 执行。日常使用 `sh install.sh` 即可；下列分步脚本便于查看、排查、自动化调用和逐项操作。

## 01 检查环境

```sh
sh scripts/01-inspect.sh
sh scripts/01-inspect.sh --verbose
```

确认 Linux 发行版、CPU 架构、C 运行库和实际正在运行的服务管理方式（`systemd`、`openrc` 或容器 `pidfile`），不安装软件。`--summary` 输出供工具读取的固定字段。

## 02 下载核心

```sh
sh scripts/02-download-core.sh
```

下载官方 1.14.3 对应架构的 `glibc` / `musl` / 纯静态压缩包，校验固定 SHA-256 后才解压和执行。若旧版 Linux 的 `glibc` 版本较低导致动态链接版无法执行，自动回退下载并校验官方纯静态构建。核心保存在 `/opt/singbox/core/` 的版本目录。

## 03 安装命令

```sh
sh scripts/03-install-core.sh
```

创建 `/opt/singbox/core/current` 和 `/usr/local/bin/sing-box` 两个链接，检查实际命令及版本。遇到不同的已有入口时停止，不覆盖。

## 04 注册后台服务

```sh
sh scripts/04-install-service.sh
```

`systemd` 主机注册 `sing-box.service` 并启用自启；`OpenRC` 主机注册 `/etc/init.d/sing-box` 并加入 `default` 运行级别（无 `supervise-daemon` 时自动切换后台守护模板）；无 init 的精简容器准备 `/var/lib/sing-box/service-mode` 受控标记。此时只注册，不启动。

## 05 按需生成协议配置

```sh
# 默认只启用 AnyTLS + REALITY
sh scripts/05-configure-server.sh

# 按需启用 AnyTLS + Hysteria2 或三协议组合
PROTOCOLS=anytls,hy2 HY2_PORT=12443 sh scripts/05-configure-server.sh
PROTOCOLS=anytls,vless,hy2 sh scripts/05-configure-server.sh
```

生成 `/etc/sing-box/config.json` 与 `/etc/sing-box/credentials.env`（启用 `hy2` 时自动用 `sing-box generate tls-keypair` 生成十年期自签证书 `/etc/sing-box/certs/hy2.pem` 与 `hy2.key`），权限均为 `600`。已有密钥与证书在重复执行或增减协议时自动复用；更新前先通过 `sing-box check` 校验并备份，未变化时不重写文件。

## 06 启动并检查监听归属

```sh
sh scripts/06-start-service.sh
```

未运行则启动，已运行则重启应用当前配置。读取配置中实际启用的协议端口，通过 `/proc/<pid>/fd`、`/proc/net/tcp` 和 `/proc/net/udp` 确认每一个 TCP / UDP 监听套接字都由使用该配置的 `sing-box` 进程持有，并在 1 秒后二次复查防止闪退误报。

只检查，不重启：

```sh
sh scripts/06-start-service.sh --check
```

## 07 只读导出端点与证书指纹

```sh
sh scripts/07-export-endpoints.sh --redacted
sh scripts/07-export-endpoints.sh --json
```

`--redacted` 输出人类可读的启用协议、端口、REALITY 公钥和 Hysteria2 自签证书 SHA-256 指纹，隐藏密码与私钥；`--json` 输出完整结构化 JSON（含 `hy2CertPem` 公钥证书），便于运维面板或 Agent 对接客户端导入与测速。

## 00 清理部署

```sh
sh scripts/00-reset-environment.sh
sh scripts/00-reset-environment.sh --apply
```

第一条仅预览；第二条停止本项目服务、取消自启，将已识别的部署文件移入 `/var/backups/singbox-manual/`。遇到外部服务定义、异常链接或停止失败时中止。

## Windows 上传

在 Windows 的项目根目录执行：

```powershell
.\tools\test-remote.ps1 -SshTarget root@YOUR_HOST -Port 22
```

选择 Plink 或 OpenSSH，通过一次 SSH 连接上传到 `/tmp/singbox-manual-随机ID/` 并执行 `check.sh`。上传不会自动安装；进入显示的远端目录后再执行 `sh install.sh`。
