#!/bin/sh
# 第七步（可选只读导出）：读取已部署的协议、端口、公钥与自签证书指纹。
# 默认脱敏输出（--redacted），不泄露密码和私钥；--json 输出结构化 JSON 供受控程序读取。
# 用法：sh scripts/07-export-endpoints.sh [--redacted | --json]
set -eu

CONFIG_DIR=${CONFIG_DIR:-/etc/sing-box}
mode=redacted
for argument in "$@"; do
    case "$argument" in
        --redacted) mode=redacted ;;
        --json) mode=json ;;
        *) printf '%s\n' 'Usage: sh scripts/07-export-endpoints.sh [--redacted | --json]' >&2; exit 2 ;;
    esac
done
case "$CONFIG_DIR" in /*) ;; *) printf '%s\n' 'CONFIG_DIR must be an absolute path.' >&2; exit 2 ;; esac

script_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
. "$script_dir/../lib/platform.sh"

state_file="$CONFIG_DIR/credentials.env"
hy2_cert_file="$CONFIG_DIR/certs/hy2.pem"
if [ -L "$state_file" ] || [ ! -f "$state_file" ]; then
    printf 'Credentials file is missing: %s (run 05-configure-server.sh first).\n' "$state_file" >&2
    exit 1
fi

saved_value() {
    sed -n "s/^$1=//p" "$state_file" | head -n 1
}

saved_format=$(saved_value FORMAT)
case "$saved_format" in
    singbox-manual-v1|singbox-manual-v2) ;;
    *) printf '%s\n' 'Credentials file format is unsupported.' >&2; exit 1 ;;
esac

protocols=$(saved_value PROTOCOLS)
if [ -z "$protocols" ]; then
    protocols=anytls,vless
fi
sb_normalize_protocols "$protocols"

anytls_port=$(saved_value ANYTLS_PORT)
vless_port=$(saved_value VLESS_PORT)
hy2_port=$(saved_value HY2_PORT)
reality_server=$(saved_value REALITY_SERVER)
hy2_sni=$(saved_value HY2_SNI)
anytls_password=$(saved_value ANYTLS_PASSWORD)
vless_uuid=$(saved_value VLESS_UUID)
reality_public_key=$(saved_value REALITY_PUBLIC_KEY)
reality_short_id=$(saved_value REALITY_SHORT_ID)
hy2_password=$(saved_value HY2_PASSWORD)
hy2_cert_sha256=$(saved_value HY2_CERT_SHA256)

anytls_port=${anytls_port:-10443}
vless_port=${vless_port:-11443}
hy2_port=${hy2_port:-12443}
reality_server=${reality_server:-www.apple.com}
hy2_sni=${hy2_sni:-www.bing.com}

if [ "$mode" = redacted ]; then
    printf 'PROTOCOLS=%s\n' "$SB_PROTOCOLS"
    if [ "$SB_HAS_ANYTLS" = true ]; then
        printf 'ANYTLS_PORT=%s\nANYTLS_PASSWORD=[REDACTED]\n' "$anytls_port"
    fi
    if [ "$SB_HAS_VLESS" = true ]; then
        printf 'VLESS_PORT=%s\nVLESS_UUID=[REDACTED]\n' "$vless_port"
    fi
    if [ "$SB_HAS_ANYTLS" = true ] || [ "$SB_HAS_VLESS" = true ]; then
        printf 'REALITY_SERVER=%s\nREALITY_PUBLIC_KEY=%s\nREALITY_SHORT_ID=%s\n' \
            "$reality_server" "$reality_public_key" "$reality_short_id"
    fi
    if [ "$SB_HAS_HY2" = true ]; then
        printf 'HY2_PORT=%s\nHY2_SNI=%s\nHY2_CERT_SHA256=%s\nHY2_PASSWORD=[REDACTED]\n' \
            "$hy2_port" "$hy2_sni" "$hy2_cert_sha256"
    fi
    exit 0
fi

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | awk 'NR>1{printf "\\n"}{printf "%s", $0}'
}

hy2_cert_pem=
if [ "$SB_HAS_HY2" = true ] && [ -f "$hy2_cert_file" ] && [ ! -L "$hy2_cert_file" ]; then
    hy2_cert_pem=$(cat "$hy2_cert_file")
fi

out_anytls_port=0
out_vless_port=0
out_hy2_port=0
out_anytls_pass=
out_vless_uuid=
out_hy2_pass=
if [ "$SB_HAS_ANYTLS" = true ]; then
    out_anytls_port=$anytls_port
    out_anytls_pass=$anytls_password
fi
if [ "$SB_HAS_VLESS" = true ]; then
    out_vless_port=$vless_port
    out_vless_uuid=$vless_uuid
fi
if [ "$SB_HAS_HY2" = true ]; then
    out_hy2_port=$hy2_port
    out_hy2_pass=$hy2_password
fi

cat <<EOF
{
  "protocols": "$(json_escape "$SB_PROTOCOLS")",
  "anytlsPort": $out_anytls_port,
  "vlessPort": $out_vless_port,
  "hy2Port": $out_hy2_port,
  "realityServer": "$(json_escape "$reality_server")",
  "realityPublicKey": "$(json_escape "$reality_public_key")",
  "shortId": "$(json_escape "$reality_short_id")",
  "hy2Sni": "$(json_escape "$hy2_sni")",
  "hy2CertSha256": "$(json_escape "$hy2_cert_sha256")",
  "hy2CertPem": "$(json_escape "$hy2_cert_pem")",
  "anytlsPassword": "$(json_escape "$out_anytls_pass")",
  "vlessUuid": "$(json_escape "$out_vless_uuid")",
  "hy2Password": "$(json_escape "$out_hy2_pass")"
}
EOF
