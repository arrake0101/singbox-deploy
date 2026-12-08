# 配置文件约定

本目录保存公开模板与字段说明。真实配置、自签证书及凭据由第五步在服务器生成。

入站字段依据 sing-box 1.14.3 的 [AnyTLS](https://raw.githubusercontent.com/SagerNet/sing-box/v1.14.3/docs/configuration/inbound/anytls.md)、[VLESS](https://raw.githubusercontent.com/SagerNet/sing-box/v1.14.3/docs/configuration/inbound/vless.md)、[Hysteria2](https://raw.githubusercontent.com/SagerNet/sing-box/v1.14.3/docs/configuration/inbound/hysteria2.md) 和 [TLS／REALITY](https://raw.githubusercontent.com/SagerNet/sing-box/v1.14.3/docs/configuration/shared/tls.md) 文档编写。

| 文件或目录 | 用途 |
|---|---|
| `server.template.json` | 服务端主配置骨架，通过 `@@INBOUNDS@@` 注入已选协议入站 |
| `inbound-anytls.template.json` | AnyTLS＋REALITY TCP 入站片段（默认启用） |
| `inbound-vless.template.json` | VLESS＋REALITY＋Vision TCP 入站片段（按需选装） |
| `inbound-hy2.template.json` | Hysteria2 UDP 自签 TLS 入站片段（按需选装） |
| `/etc/sing-box/config.json` | 服务器生成的真实运行配置，权限 600 |
| `/etc/sing-box/certs/` | 启用 `hy2` 时生成的自签证书 `hy2.pem` 与私钥 `hy2.key`，权限 600 |
| `/etc/sing-box/credentials.env` | 持久协议列表、端口、共享认证、REALITY 密钥与证书指纹，权限 600 |
| `/etc/sing-box/backups/` | 更新前的配置、证书与凭据备份 |

## 模板的五个部分

- `log`：默认只记录警告和错误，带时间戳。
- `dns`：使用服务器系统 DNS，标签为 `system-dns`。
- `inbounds`：按 `PROTOCOLS`（默认 `anytls`）从三个独立入站模板拼装，未选中的协议不会监听端口。
- `outbounds`：只有 `direct`，流量使用服务器自身出口。
- `route`：默认解析器为 `system-dns`，默认出口为 `direct`。

## 替换参数

| 占位参数 | 来源及含义 |
|---|---|
| `@@ANYTLS_PORT@@` | AnyTLS 内部 TCP 监听端口，默认 10443，生成时转换为 JSON 数字 |
| `@@VLESS_PORT@@` | VLESS 内部 TCP 监听端口，默认 11443，生成时转换为 JSON 数字 |
| `@@HY2_PORT@@` | Hysteria2 内部 UDP 监听端口，默认 12443，生成时转换为 JSON 数字 |
| `@@ANYTLS_PASSWORD@@` | 核心生成的 64 位十六进制随机密码 |
| `@@VLESS_UUID@@` | 核心生成的标准 UUID |
| `@@HY2_PASSWORD@@` | 核心生成的 64 位十六进制随机密码 |
| `@@REALITY_SERVER@@` | REALITY 握手目标及 `server_name`，默认 `www.apple.com` |
| `@@REALITY_PRIVATE_KEY@@` | 此服务器的 REALITY 私钥，AnyTLS 与 VLESS 共用，仅保存在服务器 |
| `@@REALITY_SHORT_ID@@` | 此服务器生成的 16 位十六进制 short ID |
| `@@HY2_SNI@@` | Hysteria2 自签证书 `server_name`，默认 `www.bing.com` |
| `@@HY2_CERT_PATH@@` / `@@HY2_KEY_PATH@@` | `sing-box generate tls-keypair` 生成的十年期自签证书与私钥路径 |

REALITY 公钥与 Hysteria2 自签证书的 X.509 DER SHA-256 指纹保存在 `credentials.env` 中，可通过 `sh scripts/07-export-endpoints.sh` 查看或导出给客户端固定证书校验。
