# 测试说明

以下命令在项目根目录执行。测试源码不包含服务器地址和认证信息；实机测试通过参数指定主机，密码隐藏输入，SSH 指纹需预先核对。

## 本地离线检查

```sh
sh check.sh --offline
```

验证全部 Shell 脚本与 OpenRC 服务模板语法、主流 Linux 发行版与架构识别分支，以及 `PROTOCOLS` 协议列表规范化与非法参数拒绝。

Windows 上传工具回归（模拟 Plink，不连接服务器）：

```powershell
.\tests\test-remote.ps1
```

验证单次连接、Plink 大写 `-P`、含三套入站模板在内的打包清单、LF 编码、只准备模式和失败处理。

Python 3.9+ 本地回归：

```sh
python tests/download-core.py
python tests/configure-protocols.py
python tests/test_ssh_output.py
```

- `tests/download-core.py`：使用模拟压缩包和下载器，真实执行 SHA-256 校验、解压和保存，覆盖 `glibc`、`musl`、`static` 六个官方构建分支以及旧版 `glibc` 执行失败自动回退 `static` 的保护分支。
- `tests/configure-protocols.py`：调用本地真实 `sing-box 1.14.3` 核心验证默认 `anytls` 单协议生成、`anytls,hy2` 自签 TLS 证书生成与 X.509 DER SHA-256 指纹计算、`anytls,vless,hy2` 三协议服务端与客户端证书固定 `sing-box check`、旧版 `v1` 凭据平滑迁移，以及 `--redacted` 零密钥泄露。
- `tests/test_ssh_output.py`：验证 SSH 通道退出状态先于输出到达时仍能完整读取输出。

## Linux 隔离回归

以 root 在 Linux 中执行：

```sh
sh tests/install-core.sh
sh tests/reset-environment.sh
sh tests/install-entry.sh
```

模拟目录位于 `generated/`，不会操作真实服务或安装软件，分别覆盖核心入口冲突及回滚、清理环境与失败恢复，以及 `Debian / Alpine / Rocky` 一键入口顺序与包管理器调用。

## SSH 实机验收

本地安装 Python 3.9+ 与 Paramiko：

```sh
python -m pip install paramiko
python tools/test-install.py --host YOUR_HOST --port YOUR_SSH_PORT --fingerprint YOUR_VERIFIED_SHA256_FINGERPRINT
```

其他实机工具（`tools/test-server.py`、`tools/test-configuration.py`、`tools/test-start-service.py`）使用相同的 `--host`、`--port`、`--fingerprint` 参数，原始报告写入 `generated/`，不提交到 Git。
