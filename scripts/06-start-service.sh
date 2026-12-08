#!/bin/sh
# 第六步：校验配置，启动服务，并确认配置中的 TCP / UDP 端口全部由 sing-box 持有。
# 已运行时会重启以应用当前配置；--check 只检查，--dry-run 只预览。
set -eu

# 1. 服务路径与第四步保持一致，不另外接受一套路径参数。
core=/usr/local/bin/sing-box
config=/etc/sing-box/config.json
pid_file=/var/lib/sing-box/sing-box.pid
script_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
. "$script_dir/../lib/platform.sh"

dry_run=false
check_only=false
verbose=false
for argument in "$@"; do
    case "$argument" in
        --dry-run) dry_run=true ;;
        --check) check_only=true ;;
        --verbose) verbose=true ;;
        *) printf '%s\n' 'Usage: sh scripts/06-start-service.sh [--dry-run | --check] [--verbose]' >&2; exit 2 ;;
    esac
done
if [ "$dry_run" = true ] && [ "$check_only" = true ]; then
    printf '%s\n' 'Choose either --dry-run or --check.' >&2
    exit 2
fi
sb_detect_platform
if [ "$(id -u)" -ne 0 ]; then printf '%s\n' 'Run this script as root.' >&2; exit 1; fi
if [ ! -x "$core" ]; then printf '%s\n' 'Run 03-install-core.sh first.' >&2; exit 1; fi
if [ -L "$config" ] || [ ! -f "$config" ]; then
    printf '%s\n' 'Expected a regular configuration file; run 05-configure-server.sh first.' >&2
    exit 1
fi
core_real=$(readlink -f "$core")

# 2. 只操作第四步注册的同一份服务（或 pidfile 受控标记）。
case "$SB_SERVICE_RUNTIME" in
    systemd)
        service_file=/etc/systemd/system/sing-box.service
        template="$script_dir/../service/sing-box.service"
        loaded_file=$(systemctl show -p FragmentPath --value sing-box.service)
        if [ "$loaded_file" != "$service_file" ]; then
            printf '%s\n' 'Unexpected loaded service; run 04-install-service.sh or review it first.' >&2
            exit 1
        fi
        if ! systemctl is-enabled --quiet sing-box.service; then
            printf '%s\n' 'Autostart is not enabled; run 04-install-service.sh first.' >&2
            exit 1
        fi
        if [ -L "$service_file" ] || [ ! -f "$service_file" ] || ! cmp -s "$template" "$service_file"; then
            printf 'Service definition differs; review it first: %s\n' "$service_file" >&2
            exit 1
        fi
        ;;
    openrc)
        service_file=/etc/init.d/sing-box
        tpl_fg="$script_dir/../service/sing-box.openrc"
        tpl_bg="$script_dir/../service/sing-box.openrc-bg"
        if [ ! -L /etc/runlevels/default/sing-box ] ||
           [ "$(readlink -f /etc/runlevels/default/sing-box)" != "$service_file" ]; then
            printf '%s\n' 'Autostart is not enabled; run 04-install-service.sh first.' >&2
            exit 1
        fi
        if [ -L "$service_file" ] || [ ! -f "$service_file" ] ||
           { ! cmp -s "$tpl_fg" "$service_file" && ! cmp -s "$tpl_bg" "$service_file"; }; then
            printf 'Service definition differs; review it first: %s\n' "$service_file" >&2
            exit 1
        fi
        ;;
    pidfile)
        service_file=/var/lib/sing-box/service-mode
        if [ -L "$service_file" ] || [ ! -f "$service_file" ] ||
           [ "$(cat "$service_file" 2>/dev/null || true)" != "FORMAT=singbox-manual-pidfile-v1" ]; then
            printf '%s\n' 'Pidfile runtime is not initialized; run 04-install-service.sh first.' >&2
            exit 1
        fi
        ;;
    *)
        printf 'Unsupported service runtime: %s\n' "$SB_SERVICE_RUNTIME" >&2
        exit 1
        ;;
esac

pidfile_owned_pid() {
    [ -f "$pid_file" ] && [ ! -L "$pid_file" ] || return 0
    candidate_pid=$(cat "$pid_file" 2>/dev/null || true)
    case "$candidate_pid" in ''|*[!0-9]*) return 0 ;; esac
    [ "$(readlink "/proc/$candidate_pid/exe" 2>/dev/null || true)" = "$core_real" ] || return 0
    arguments=$(tr '\000' '\n' < "/proc/$candidate_pid/cmdline" 2>/dev/null) || return 0
    printf '%s\n' "$arguments" | grep -Fxq "$config" || return 0
    printf '%s\n' "$candidate_pid"
}

stop_pidfile_process() {
    owned_pid=$(pidfile_owned_pid)
    if [ -n "$owned_pid" ]; then
        kill -TERM "$owned_pid" 2>/dev/null || true
        wait_ticks=0
        while [ "$wait_ticks" -lt 10 ]; do
            if [ -z "$(pidfile_owned_pid)" ]; then break; fi
            sleep 1
            wait_ticks=$((wait_ticks + 1))
        done
        if [ -n "$(pidfile_owned_pid)" ]; then
            kill -KILL "$owned_pid" 2>/dev/null || true
        fi
    fi
    rm -f "$pid_file"
}

start_pidfile_process() {
    mkdir -p /var/lib/sing-box /var/log/sing-box
    (
        cd /var/lib/sing-box
        nohup "$core" run -c "$config" -D /var/lib/sing-box >>/var/log/sing-box/stdout.log 2>>/var/log/sing-box/stderr.log </dev/null &
        printf '%s\n' "$!" > "$pid_file"
    )
    chmod 0600 "$pid_file" 2>/dev/null || true
}

service_active() {
    case "$SB_SERVICE_RUNTIME" in
        systemd) systemctl is-active --quiet sing-box.service ;;
        openrc) rc-service -q sing-box status >/dev/null 2>&1 ;;
        pidfile) [ -n "$(pidfile_owned_pid)" ] ;;
    esac
}
show_log_command() {
    if [ "$SB_SERVICE_RUNTIME" = systemd ]; then
        printf '%s\n' 'Logs: journalctl -u sing-box.service -n 30 --no-pager' >&2
    else
        printf '%s\n' 'Logs: tail -n 30 /var/log/sing-box/stderr.log' >&2
    fi
}

# 3. 由核心检查 JSON，再读取核心格式化后的实际监听端口（支持单协议或任意组合）。
if ! check_output=$("$core" check -c "$config" 2>&1); then
    printf '%s\n' "$check_output" >&2
    exit 1
fi
formatted=$("$core" format -c "$config")
bindings=$(printf '%s\n' "$formatted" | awk '
    /^    \{/ { protocol=""; address=""; port="" }
    /^      "type":/ { protocol=$2; gsub(/[",]/, "", protocol) }
    /^      "listen":/ { address=$2; gsub(/[",]/, "", address) }
    /^      "listen_port":/ { port=$2; gsub(/,/, "", port) }
    /^    }/ {
        if (protocol == "anytls" || protocol == "vless" || protocol == "hysteria2") {
            print protocol "=" address ":" port
        }
    }
')
unset formatted

anytls_port=$(printf '%s\n' "$bindings" | sed -n 's/^anytls=0\.0\.0\.0://p' | head -n 1)
vless_port=$(printf '%s\n' "$bindings" | sed -n 's/^vless=0\.0\.0\.0://p' | head -n 1)
hy2_port=$(printf '%s\n' "$bindings" | sed -n 's/^hysteria2=0\.0\.0\.0://p' | head -n 1)

if [ -z "$anytls_port" ] && [ -z "$vless_port" ] && [ -z "$hy2_port" ]; then
    printf '%s\n' 'Expected at least one AnyTLS, VLESS or Hysteria2 inbound on 0.0.0.0; review step 05.' >&2
    exit 1
fi
validate_bound_port() {
    case "$1" in
        '') return 0 ;;
        0*|*[!0-9]*) printf 'Invalid listening port: %s\n' "$1" >&2; exit 1 ;;
    esac
    if [ "${#1}" -gt 5 ] || [ "$1" -gt 65535 ]; then
        printf 'Listening port out of range: %s\n' "$1" >&2
        exit 1
    fi
}
validate_bound_port "$anytls_port"
validate_bound_port "$vless_port"
validate_bound_port "$hy2_port"
if [ -n "$anytls_port" ] && [ -n "$vless_port" ] && [ "$anytls_port" = "$vless_port" ]; then
    printf '%s\n' 'AnyTLS and VLESS require different TCP ports.' >&2
    exit 1
fi

anytls_hex=
vless_hex=
hy2_hex=
listener_summary=
nat_summary=
if [ -n "$anytls_port" ]; then
    anytls_hex=$(printf '%04X' "$anytls_port")
    listener_summary="AnyTLS TCP $anytls_port"
    nat_summary="TCP $anytls_port"
fi
if [ -n "$vless_port" ]; then
    vless_hex=$(printf '%04X' "$vless_port")
    listener_summary="${listener_summary:+$listener_summary; }VLESS TCP $vless_port"
    nat_summary="${nat_summary:+$nat_summary / }TCP $vless_port"
fi
if [ -n "$hy2_port" ]; then
    hy2_hex=$(printf '%04X' "$hy2_port")
    listener_summary="${listener_summary:+$listener_summary; }Hysteria2 UDP $hy2_port"
    nat_summary="${nat_summary:+$nat_summary / }UDP $hy2_port"
fi

if { [ -n "$anytls_hex" ] || [ -n "$vless_hex" ]; } && [ ! -r /proc/net/tcp ]; then
    printf '%s\n' 'Readable Linux /proc/net/tcp is required for TCP listener checks.' >&2
    exit 1
fi
if [ -n "$hy2_hex" ] && [ ! -r /proc/net/udp ]; then
    printf '%s\n' 'Readable Linux /proc/net/udp is required for UDP listener checks.' >&2
    exit 1
fi

# 4. 检查监听套接字的归属，防止其他程序占用端口时误报成功。
core_sockets() {
    for process in /proc/[0-9]*; do
        [ "$(readlink "$process/exe" 2>/dev/null || true)" = "$core_real" ] || continue
        arguments=$(tr '\000' '\n' < "$process/cmdline" 2>/dev/null) || continue
        printf '%s\n' "$arguments" | grep -Fxq "$config" || continue
        for descriptor in "$process/fd/"*; do
            socket=$(readlink "$descriptor" 2>/dev/null || true)
            case "$socket" in
                socket:\[*\]) inode=${socket#socket:\[}; printf '%s\n' "${inode%\]}" ;;
            esac
        done
    done
}

ports_ready() {
    owned_sockets=$(core_sockets)
    [ -n "$owned_sockets" ] || return 1
    if [ -n "$anytls_hex" ] || [ -n "$vless_hex" ]; then
        awk -v sockets="$owned_sockets" -v a="$anytls_hex" -v v="$vless_hex" '
            BEGIN {
                count=split(sockets, list, "\n")
                for (i=1; i<=count; i++) owned[list[i]]=1
                anytls=(a == "" ? 1 : 0)
                vless=(v == "" ? 1 : 0)
            }
            $4 == "0A" && owned[$10] {
                split($2, local_address, ":")
                if (local_address[1] == "00000000") {
                    if (a != "" && toupper(local_address[2]) == a) anytls=1
                    if (v != "" && toupper(local_address[2]) == v) vless=1
                }
            }
            END { exit !(anytls && vless) }
        ' /proc/net/tcp || return 1
    fi
    if [ -n "$hy2_hex" ]; then
        awk -v sockets="$owned_sockets" -v h="$hy2_hex" '
            BEGIN {
                count=split(sockets, list, "\n")
                for (i=1; i<=count; i++) owned[list[i]]=1
                hy2=0
            }
            NR > 1 && $3 == "00000000:0000" && owned[$10] {
                split($2, local_address, ":")
                if (local_address[1] == "00000000" && toupper(local_address[2]) == h) hy2=1
            }
            END { exit !hy2 }
        ' /proc/net/udp || return 1
    fi
    return 0
}

action=start
if service_active; then action=restart; fi
if [ "$dry_run" = true ] || [ "$verbose" = true ]; then
    printf 'SERVICE_MANAGER=%s\nCONFIG_PATH=%s\nACTION=%s\nANYTLS_TCP=%s\nVLESS_TCP=%s\nHY2_UDP=%s\n' \
        "$SB_SERVICE_RUNTIME" "$config" "$action" "${anytls_port:--}" "${vless_port:--}" "${hy2_port:--}"
fi
if [ "$dry_run" = true ]; then exit 0; fi

# 5. 预检通过后才启动或重启。--check 全程不改变服务状态。
if [ "$check_only" = false ]; then
    allowed_sockets=
    if [ "$action" = restart ]; then allowed_sockets=$(core_sockets); fi

    if [ -n "$anytls_hex" ] || [ -n "$vless_hex" ]; then
        set -- /proc/net/tcp
        if [ -r /proc/net/tcp6 ]; then set -- "$@" /proc/net/tcp6; fi
        if ! awk -v sockets="$allowed_sockets" -v a="$anytls_hex" -v v="$vless_hex" '
            BEGIN { count=split(sockets, list, "\n"); for (i=1; i<=count; i++) owned[list[i]]=1 }
            $4 == "0A" {
                split($2, local_address, ":")
                port_hex=toupper(local_address[2])
                if (((a != "" && port_hex == a) || (v != "" && port_hex == v)) && !owned[$10]) conflict=1
            }
            END { exit conflict }
        ' "$@"; then
            printf '%s\n' 'A target TCP port is already held by another process; service was not changed.' >&2
            exit 1
        fi
    fi

    if [ -n "$hy2_hex" ]; then
        set -- /proc/net/udp
        if [ -r /proc/net/udp6 ]; then set -- "$@" /proc/net/udp6; fi
        if ! awk -v sockets="$allowed_sockets" -v h="$hy2_hex" '
            BEGIN { count=split(sockets, list, "\n"); for (i=1; i<=count; i++) owned[list[i]]=1 }
            NR > 1 && $3 ~ /^0+:0000$/ {
                split($2, local_address, ":")
                if (toupper(local_address[2]) == h && !owned[$10]) conflict=1
            }
            END { exit conflict }
        ' "$@"; then
            printf '%s\n' 'Target Hysteria2 UDP port is already held by another process; service was not changed.' >&2
            exit 1
        fi
    fi

    manager_output=
    case "$SB_SERVICE_RUNTIME" in
        systemd)
            if ! manager_output=$(systemctl "$action" sing-box.service 2>&1); then
                printf '%s\n' "$manager_output" >&2; show_log_command; exit 1
            fi
            ;;
        openrc)
            if ! manager_output=$(rc-service sing-box "$action" 2>&1); then
                printf '%s\n' "$manager_output" >&2; show_log_command; exit 1
            fi
            ;;
        pidfile)
            if [ "$action" = restart ]; then stop_pidfile_process; fi
            start_pidfile_process
            ;;
    esac
    if [ "$verbose" = true ] && [ -n "$manager_output" ]; then printf '%s\n' "$manager_output"; fi
fi

print_firewall_hint() {
    fw_active=false
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
        fw_active=true
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        fw_active=true
    fi
    if [ "$fw_active" = true ]; then
        printf 'Firewall note: local firewall is active; allow %s if clients cannot connect.\n' "$nat_summary"
    fi
}

# 最多等待十秒；再隔一秒复查，避免刚启动就退出时误报通过。
attempt=0
while [ "$attempt" -lt 10 ]; do
    if service_active && ports_ready; then
        sleep 1
        if service_active && ports_ready; then
            if [ "$SB_SERVICE_RUNTIME" = pidfile ]; then
                printf 'PASS: sing-box running (pidfile mode); %s\n' "$listener_summary"
            else
                printf 'PASS: sing-box running; autostart enabled; %s\n' "$listener_summary"
            fi
            printf 'NAT (if needed): public ports -> server %s\n' "$nat_summary"
            print_firewall_hint
            exit 0
        fi
    fi
    if [ "$check_only" = true ]; then break; fi
    sleep 1
    attempt=$((attempt + 1))
done
printf 'FAIL: service is not running with all expected listeners (%s) owned by sing-box.\n' "$listener_summary" >&2
show_log_command
exit 1
