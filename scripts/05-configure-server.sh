#!/bin/sh
# 第五步：按所选协议（默认 anytls，可选 vless、hy2）生成配置，复用凭据，校验通过后保存。
# 默认不启动或重启服务，不配置公网 NAT 或系统防火墙。
# 用法：sh scripts/05-configure-server.sh [--dry-run] [--verbose]
set -eu
umask 077

# 1. 默认路径；协议、端口和握手目标可通过同名环境变量明确调整。
SING_BOX=${SING_BOX:-/usr/local/bin/sing-box}
CONFIG_DIR=${CONFIG_DIR:-/etc/sing-box}
PROTOCOLS=${PROTOCOLS:-}
ANYTLS_PORT=${ANYTLS_PORT:-}
VLESS_PORT=${VLESS_PORT:-}
HY2_PORT=${HY2_PORT:-}
REALITY_SERVER=${REALITY_SERVER:-}
HY2_SNI=${HY2_SNI:-}

dry_run=false
verbose=false
for argument in "$@"; do
    case "$argument" in
        --dry-run) dry_run=true ;;
        --verbose) verbose=true ;;
        *) printf '%s\n' 'Usage: sh scripts/05-configure-server.sh [--dry-run] [--verbose]' >&2; exit 2 ;;
    esac
done
case "$CONFIG_DIR" in /*) ;; *) printf '%s\n' 'CONFIG_DIR must be an absolute path.' >&2; exit 2 ;; esac
case "$SING_BOX" in /*) ;; *) printf '%s\n' 'SING_BOX must be an absolute path.' >&2; exit 2 ;; esac
if [ "$(id -u)" -ne 0 ]; then printf '%s\n' 'Run this configuration script as root.' >&2; exit 1; fi
if [ ! -x "$SING_BOX" ]; then printf '%s\n' 'Run 02-download-core.sh and 03-install-core.sh first.' >&2; exit 1; fi

script_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
. "$script_dir/../lib/platform.sh"

template="$script_dir/../config/server.template.json"
tpl_anytls="$script_dir/../config/inbound-anytls.template.json"
tpl_vless="$script_dir/../config/inbound-vless.template.json"
tpl_hy2="$script_dir/../config/inbound-hy2.template.json"
config_file="$CONFIG_DIR/config.json"
state_file="$CONFIG_DIR/credentials.env"
certs_dir="$CONFIG_DIR/certs"
hy2_cert_file="$certs_dir/hy2.pem"
hy2_key_file="$certs_dir/hy2.key"

# 2. 读取旧参数，但不把凭据文件作为 Shell 代码执行。兼容 v1 双协议状态无缝升级到 v2。
for path in "$CONFIG_DIR" "$config_file" "$state_file" "$certs_dir" "$hy2_cert_file" "$hy2_key_file"; do
    if [ -L "$path" ]; then printf 'Refusing a symbolic link: %s\n' "$path" >&2; exit 1; fi
done
for path in "$config_file" "$state_file" "$hy2_cert_file" "$hy2_key_file"; do
    if [ -e "$path" ] && [ ! -f "$path" ]; then printf 'Expected a regular file: %s\n' "$path" >&2; exit 1; fi
done
saved_value() {
    sed -n "s/^$1=//p" "$state_file" | head -n 1
}

saved_format=
if [ -f "$state_file" ]; then
    saved_format=$(saved_value FORMAT)
    case "$saved_format" in
        singbox-manual-v1|singbox-manual-v2) ;;
        *)
            printf '%s\n' 'Credentials file does not belong to this configuration format.' >&2
            exit 1
            ;;
    esac
    if [ -z "$PROTOCOLS" ]; then
        saved_protocols=$(saved_value PROTOCOLS)
        if [ -n "$saved_protocols" ]; then
            PROTOCOLS=$saved_protocols
        elif [ "$saved_format" = singbox-manual-v1 ]; then
            # 旧版 v1 固定启用双协议，未指定 PROTOCOLS 时保持原行为不中断已有客户端。
            PROTOCOLS=anytls,vless
        fi
    fi
    ANYTLS_PORT=${ANYTLS_PORT:-$(saved_value ANYTLS_PORT)}
    VLESS_PORT=${VLESS_PORT:-$(saved_value VLESS_PORT)}
    HY2_PORT=${HY2_PORT:-$(saved_value HY2_PORT)}
    REALITY_SERVER=${REALITY_SERVER:-$(saved_value REALITY_SERVER)}
    HY2_SNI=${HY2_SNI:-$(saved_value HY2_SNI)}
elif [ -e "$config_file" ]; then
    printf '%s\n' 'Existing configuration has no matching credentials file; nothing was changed.' >&2
    exit 1
fi

PROTOCOLS=${PROTOCOLS:-anytls}
sb_normalize_protocols "$PROTOCOLS"
ANYTLS_PORT=${ANYTLS_PORT:-10443}
VLESS_PORT=${VLESS_PORT:-11443}
HY2_PORT=${HY2_PORT:-12443}
REALITY_SERVER=${REALITY_SERVER:-www.apple.com}
HY2_SNI=${HY2_SNI:-www.bing.com}

# 所有替换值都限制为简单字符，避免 JSON 转义和 Shell 注入问题。
for port in "$ANYTLS_PORT" "$VLESS_PORT" "$HY2_PORT"; do
    case "$port" in ''|0*|*[!0-9]*) printf '%s\n' 'Ports must be integers from 1 to 65535, without leading zeros.' >&2; exit 1 ;; esac
    if [ "${#port}" -gt 5 ] || [ "$port" -gt 65535 ]; then printf '%s\n' 'Port is out of range.' >&2; exit 1; fi
done
if [ "$SB_HAS_ANYTLS" = true ] && [ "$SB_HAS_VLESS" = true ] && [ "$ANYTLS_PORT" = "$VLESS_PORT" ]; then
    printf '%s\n' 'AnyTLS and VLESS require different TCP ports.' >&2
    exit 1
fi
case "$REALITY_SERVER" in ''|*[!A-Za-z0-9.-]*|[-.]*|*[-.]) printf '%s\n' 'Invalid REALITY handshake hostname.' >&2; exit 1 ;; esac
case "$HY2_SNI" in ''|*[!A-Za-z0-9.-]*|[-.]*|*[-.]) printf '%s\n' 'Invalid Hysteria2 TLS server_name.' >&2; exit 1 ;; esac

if [ "$dry_run" = true ] || [ "$verbose" = true ]; then
    printf 'CONFIG_PATH=%s\nPROTOCOLS=%s\nANYTLS_PORT=%s\nVLESS_PORT=%s\nHY2_PORT=%s\nREALITY_SERVER=%s\nHY2_SNI=%s\n' \
        "$config_file" "$SB_PROTOCOLS" "$ANYTLS_PORT" "$VLESS_PORT" "$HY2_PORT" "$REALITY_SERVER" "$HY2_SNI"
fi
if [ "$dry_run" = true ]; then exit 0; fi

for tpl_file in "$template" "$tpl_anytls" "$tpl_vless" "$tpl_hy2"; do
    if [ ! -f "$tpl_file" ]; then printf 'Configuration template is missing: %s\n' "$tpl_file" >&2; exit 1; fi
done
if ! "$SING_BOX" version | grep -Fxq 'sing-box version 1.14.3'; then
    printf '%s\n' 'This template requires sing-box 1.14.3.' >&2
    exit 1
fi

# 3. 暂存文件和锁都放在配置目录中，避免并发执行互相覆盖。
mkdir -p "$CONFIG_DIR"
lock_dir="$CONFIG_DIR/.configure.lock"
if ! mkdir "$lock_dir" 2>/dev/null; then
    printf '%s\n' 'Configuration is locked by another run; inspect .configure.lock first.' >&2
    exit 1
fi
work_dir=$lock_dir
cleanup() {
    rm -f "$work_dir/config.json" "$work_dir/config.check.json" "$work_dir/credentials.env" \
        "$work_dir/inbounds.json" "$work_dir/inbounds.check.json" "$work_dir/inbounds.next" \
        "$work_dir/frag.tmp" "$work_dir/hy2.pem" "$work_dir/hy2.key"
    rmdir "$work_dir"
}
trap cleanup 0
trap 'exit 1' 1 2 15

# 4. 读取已保存的身份，只为当前启用且尚无记录的协议补齐新密钥。
anytls_password=
vless_uuid=
reality_private_key=
reality_public_key=
reality_short_id=
hy2_password=
hy2_cert_sni=
hy2_cert_sha256=

if [ -f "$state_file" ]; then
    anytls_password=$(saved_value ANYTLS_PASSWORD)
    vless_uuid=$(saved_value VLESS_UUID)
    reality_private_key=$(saved_value REALITY_PRIVATE_KEY)
    reality_public_key=$(saved_value REALITY_PUBLIC_KEY)
    reality_short_id=$(saved_value REALITY_SHORT_ID)
    hy2_password=$(saved_value HY2_PASSWORD)
    hy2_cert_sni=$(saved_value HY2_CERT_SNI)
    hy2_cert_sha256=$(saved_value HY2_CERT_SHA256)
fi

if [ "$SB_HAS_ANYTLS" = true ] && [ -z "$anytls_password" ]; then
    anytls_password=$("$SING_BOX" generate rand --hex 32)
fi
if [ "$SB_HAS_VLESS" = true ] && [ -z "$vless_uuid" ]; then
    vless_uuid=$("$SING_BOX" generate uuid)
fi
if [ "$SB_HAS_ANYTLS" = true ] || [ "$SB_HAS_VLESS" = true ]; then
    if [ -z "$reality_private_key" ] || [ -z "$reality_public_key" ]; then
        keypair=$("$SING_BOX" generate reality-keypair)
        reality_private_key=$(printf '%s\n' "$keypair" | sed -n 's/^PrivateKey: *//p')
        reality_public_key=$(printf '%s\n' "$keypair" | sed -n 's/^PublicKey: *//p')
    fi
    if [ -z "$reality_short_id" ]; then
        reality_short_id=$("$SING_BOX" generate rand --hex 8)
    fi
fi
if [ "$SB_HAS_HY2" = true ] && [ -z "$hy2_password" ]; then
    hy2_password=$("$SING_BOX" generate rand --hex 32)
fi

check_token_chars() {
    case "$1" in
        ''|*[!A-Za-z0-9_-]*)
            printf '%s\n' 'Invalid credential format; nothing was changed.' >&2
            exit 1
            ;;
    esac
}
if [ -n "$anytls_password" ]; then
    check_token_chars "$anytls_password"
    [ "${#anytls_password}" -eq 64 ] || { printf '%s\n' 'ANYTLS_PASSWORD length check failed.' >&2; exit 1; }
fi
if [ -n "$vless_uuid" ]; then
    check_token_chars "$vless_uuid"
    [ "${#vless_uuid}" -eq 36 ] || { printf '%s\n' 'VLESS_UUID length check failed.' >&2; exit 1; }
fi
if [ -n "$reality_private_key" ] || [ -n "$reality_public_key" ] || [ -n "$reality_short_id" ]; then
    check_token_chars "$reality_private_key"
    check_token_chars "$reality_public_key"
    check_token_chars "$reality_short_id"
    if [ "${#reality_private_key}" -ne 43 ] || [ "${#reality_public_key}" -ne 43 ] || [ "${#reality_short_id}" -ne 16 ]; then
        printf '%s\n' 'REALITY credential length check failed; nothing was changed.' >&2
        exit 1
    fi
fi
if [ -n "$hy2_password" ]; then
    check_token_chars "$hy2_password"
    [ "${#hy2_password}" -eq 64 ] || { printf '%s\n' 'HY2_PASSWORD length check failed.' >&2; exit 1; }
fi

compute_cert_sha256() {
    pem_path=$1
    if command -v base64 >/dev/null 2>&1; then
        der_hash=$(awk '/-----BEGIN CERTIFICATE-----/{flag=1;next}/-----END CERTIFICATE-----/{flag=0}flag' "$pem_path" \
            | tr -d '\r\n ' | base64 -d 2>/dev/null | sha256sum | awk '{print $1}' || true)
        if [ "${#der_hash}" -eq 64 ]; then
            printf '%s\n' "$der_hash"
            return 0
        fi
    fi
    sha256sum "$pem_path" | awk '{print $1}'
}

# Hysteria2 固定使用 sing-box 内置生成的自签 TLS 证书，零 openssl 依赖，无需购买域名。
if [ "$SB_HAS_HY2" = true ]; then
    if [ -f "$hy2_cert_file" ] && [ -f "$hy2_key_file" ] && [ "$hy2_cert_sni" = "$HY2_SNI" ]; then
        cp -p "$hy2_cert_file" "$work_dir/hy2.pem"
        cp -p "$hy2_key_file" "$work_dir/hy2.key"
    else
        tls_keypair=$("$SING_BOX" generate tls-keypair "$HY2_SNI" -m 120)
        printf '%s\n' "$tls_keypair" | awk '
            /-----BEGIN PRIVATE KEY-----/ { flag=1 }
            flag { print }
            /-----END PRIVATE KEY-----/ { flag=0 }
        ' > "$work_dir/hy2.key"
        printf '%s\n' "$tls_keypair" | awk '
            /-----BEGIN CERTIFICATE-----/ { flag=1 }
            flag { print }
            /-----END CERTIFICATE-----/ { flag=0 }
        ' > "$work_dir/hy2.pem"
        unset tls_keypair
        if [ ! -s "$work_dir/hy2.key" ] || [ ! -s "$work_dir/hy2.pem" ]; then
            printf '%s\n' 'Failed to generate Hysteria2 self-signed TLS keypair.' >&2
            exit 1
        fi
        hy2_cert_sni=$HY2_SNI
    fi
    chmod 0600 "$work_dir/hy2.pem" "$work_dir/hy2.key"
    hy2_cert_sha256=$(compute_cert_sha256 "$work_dir/hy2.pem")
    case "$hy2_cert_sha256" in
        ''|*[!0-9a-f]*)
            printf '%s\n' 'Invalid Hysteria2 certificate SHA-256 digest.' >&2
            exit 1
            ;;
    esac
fi

# 5. 按启用协议拼装 inbounds；先对暂存证书做 sing-box check，通过前不改动正式目录。
append_fragment() {
    target_inbounds=$1
    frag_path=$2
    if [ -s "$target_inbounds" ]; then
        sed '$s/$/,/' "$target_inbounds" > "$work_dir/inbounds.next"
        mv "$work_dir/inbounds.next" "$target_inbounds"
    fi
    cat "$frag_path" >> "$target_inbounds"
}

: > "$work_dir/inbounds.json"
: > "$work_dir/inbounds.check.json"

if [ "$SB_HAS_ANYTLS" = true ]; then
    sed -e "s|\"@@ANYTLS_PORT@@\"|$ANYTLS_PORT|g" \
        -e "s|@@ANYTLS_PASSWORD@@|$anytls_password|g" \
        -e "s|@@REALITY_SERVER@@|$REALITY_SERVER|g" \
        -e "s|@@REALITY_PRIVATE_KEY@@|$reality_private_key|g" \
        -e "s|@@REALITY_SHORT_ID@@|$reality_short_id|g" \
        "$tpl_anytls" > "$work_dir/frag.tmp"
    append_fragment "$work_dir/inbounds.json" "$work_dir/frag.tmp"
    append_fragment "$work_dir/inbounds.check.json" "$work_dir/frag.tmp"
fi

if [ "$SB_HAS_VLESS" = true ]; then
    sed -e "s|\"@@VLESS_PORT@@\"|$VLESS_PORT|g" \
        -e "s|@@VLESS_UUID@@|$vless_uuid|g" \
        -e "s|@@REALITY_SERVER@@|$REALITY_SERVER|g" \
        -e "s|@@REALITY_PRIVATE_KEY@@|$reality_private_key|g" \
        -e "s|@@REALITY_SHORT_ID@@|$reality_short_id|g" \
        "$tpl_vless" > "$work_dir/frag.tmp"
    append_fragment "$work_dir/inbounds.json" "$work_dir/frag.tmp"
    append_fragment "$work_dir/inbounds.check.json" "$work_dir/frag.tmp"
fi

if [ "$SB_HAS_HY2" = true ]; then
    sed -e "s|\"@@HY2_PORT@@\"|$HY2_PORT|g" \
        -e "s|@@HY2_PASSWORD@@|$hy2_password|g" \
        -e "s|@@HY2_SNI@@|$HY2_SNI|g" \
        -e "s|@@HY2_CERT_PATH@@|$hy2_cert_file|g" \
        -e "s|@@HY2_KEY_PATH@@|$hy2_key_file|g" \
        "$tpl_hy2" > "$work_dir/frag.tmp"
    append_fragment "$work_dir/inbounds.json" "$work_dir/frag.tmp"

    sed -e "s|\"@@HY2_PORT@@\"|$HY2_PORT|g" \
        -e "s|@@HY2_PASSWORD@@|$hy2_password|g" \
        -e "s|@@HY2_SNI@@|$HY2_SNI|g" \
        -e "s|@@HY2_CERT_PATH@@|$work_dir/hy2.pem|g" \
        -e "s|@@HY2_KEY_PATH@@|$work_dir/hy2.key|g" \
        "$tpl_hy2" > "$work_dir/frag.tmp"
    append_fragment "$work_dir/inbounds.check.json" "$work_dir/frag.tmp"
fi

render_server_config() {
    awk -v frag="$1" '
        $0 == "@@INBOUNDS@@" {
            while ((getline line < frag) > 0) print line
            close(frag)
            next
        }
        { print }
    ' "$template" > "$2"
}

render_server_config "$work_dir/inbounds.json" "$work_dir/config.json"
render_server_config "$work_dir/inbounds.check.json" "$work_dir/config.check.json"

cat > "$work_dir/credentials.env" <<EOF
FORMAT=singbox-manual-v2
PROTOCOLS=$SB_PROTOCOLS
ANYTLS_PORT=$ANYTLS_PORT
VLESS_PORT=$VLESS_PORT
HY2_PORT=$HY2_PORT
REALITY_SERVER=$REALITY_SERVER
HY2_SNI=$HY2_SNI
ANYTLS_PASSWORD=$anytls_password
VLESS_UUID=$vless_uuid
REALITY_PRIVATE_KEY=$reality_private_key
REALITY_PUBLIC_KEY=$reality_public_key
REALITY_SHORT_ID=$reality_short_id
HY2_PASSWORD=$hy2_password
HY2_CERT_SNI=$hy2_cert_sni
HY2_CERT_SHA256=$hy2_cert_sha256
EOF

if ! check_output=$("$SING_BOX" check -c "$work_dir/config.check.json" 2>&1); then
    printf '%s\n' "$check_output" >&2
    exit 1
fi

certs_unchanged=true
if [ "$SB_HAS_HY2" = true ]; then
    if [ ! -f "$hy2_cert_file" ] || [ ! -f "$hy2_key_file" ] ||
       ! cmp -s "$work_dir/hy2.pem" "$hy2_cert_file" || ! cmp -s "$work_dir/hy2.key" "$hy2_key_file"; then
        certs_unchanged=false
    fi
fi

if [ "$certs_unchanged" = true ] && [ -f "$config_file" ] && [ -f "$state_file" ] &&
   cmp -s "$work_dir/config.json" "$config_file" && cmp -s "$work_dir/credentials.env" "$state_file"; then
    chmod 0600 "$config_file" "$state_file"
    if [ "$SB_HAS_HY2" = true ]; then chmod 0600 "$hy2_cert_file" "$hy2_key_file"; fi
    printf 'PASS: configuration valid and unchanged (%s; protocols=%s)\n' "$config_file" "$SB_PROTOCOLS"
    exit 0
fi

# 6. 校验通过后备份旧文件，再保存证书、参数和配置。
backup_dir=
if [ -f "$config_file" ] || [ -f "$state_file" ] || [ -f "$hy2_cert_file" ] || [ -f "$hy2_key_file" ]; then
    if [ -L "$CONFIG_DIR/backups" ]; then printf '%s\n' 'Backup directory must not be a symbolic link.' >&2; exit 1; fi
    mkdir -p "$CONFIG_DIR/backups"
    backup_dir=$(mktemp -d "$CONFIG_DIR/backups/config-$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")
    if [ -f "$config_file" ]; then cp -p "$config_file" "$backup_dir/config.json"; fi
    if [ -f "$state_file" ]; then cp -p "$state_file" "$backup_dir/credentials.env"; fi
    if [ -f "$hy2_cert_file" ]; then cp -p "$hy2_cert_file" "$backup_dir/hy2.pem"; fi
    if [ -f "$hy2_key_file" ]; then cp -p "$hy2_key_file" "$backup_dir/hy2.key"; fi
fi

if [ "$SB_HAS_HY2" = true ]; then
    mkdir -m 0700 -p "$certs_dir"
    mv "$work_dir/hy2.pem" "$hy2_cert_file"
    mv "$work_dir/hy2.key" "$hy2_key_file"
    chmod 0600 "$hy2_cert_file" "$hy2_key_file"
fi

if ! check_output=$("$SING_BOX" check -c "$work_dir/config.json" 2>&1); then
    printf '%s\n' "$check_output" >&2
    if [ -n "$backup_dir" ]; then
        if [ -f "$backup_dir/hy2.pem" ]; then cp -p "$backup_dir/hy2.pem" "$hy2_cert_file"; fi
        if [ -f "$backup_dir/hy2.key" ]; then cp -p "$backup_dir/hy2.key" "$hy2_key_file"; fi
    fi
    exit 1
fi

mv "$work_dir/credentials.env" "$state_file"
if ! mv "$work_dir/config.json" "$config_file"; then
    if [ -n "$backup_dir" ] && [ -f "$backup_dir/credentials.env" ]; then
        cp -p "$backup_dir/credentials.env" "$state_file"
    fi
    exit 1
fi
chmod 0600 "$config_file" "$state_file"
if [ "$verbose" = true ] && [ -n "$backup_dir" ]; then printf 'Backup: %s\n' "$backup_dir"; fi
printf 'PASS: configuration generated and checked (%s; protocols=%s)\n' "$config_file" "$SB_PROTOCOLS"
