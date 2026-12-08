#!/bin/sh
# 一键清理本项目部署：停止服务、取消自启，把部署文件移入私有备份目录。
# 默认只预览；明确执行：sh scripts/00-reset-environment.sh --apply
# 这是本项目的卸载还原，不是整台服务器的系统快照恢复。
set -eu
umask 077

# 1. 清理范围固定写在这里，便于核对；备份保存在清理范围之外。
core_root=/opt/singbox/core
command_link=/usr/local/bin/sing-box
config_dir=/etc/sing-box
data_dir=/var/lib/sing-box
log_dir=/var/log/sing-box
backup_root=/var/backups/singbox-manual

apply=false
dry_run=false
verbose=false
for argument in "$@"; do
    case "$argument" in
        --apply) apply=true ;;
        --dry-run) dry_run=true ;;
        --verbose) verbose=true ;;
        *) printf '%s\n' 'Usage: sh scripts/00-reset-environment.sh [--apply] [--verbose]' >&2; exit 2 ;;
    esac
done
if [ "$apply" = true ] && [ "$dry_run" = true ]; then
    printf '%s\n' 'Choose either --apply or --dry-run.' >&2
    exit 2
fi

script_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
. "$script_dir/../lib/platform.sh"
sb_detect_platform
if [ "$(id -u)" -ne 0 ]; then
    printf '%s\n' 'Run this reset script as root.' >&2
    exit 1
fi

systemd_unit=/etc/systemd/system/sing-box.service
openrc_unit=/etc/init.d/sing-box
pidfile_marker="$data_dir/service-mode"
pid_file="$data_dir/sing-box.pid"

tpl_systemd="$script_dir/../service/sing-box.service"
tpl_openrc_fg="$script_dir/../service/sing-box.openrc"
tpl_openrc_bg="$script_dir/../service/sing-box.openrc-bg"

# 2. 在停服务或移动文件之前，按实际存在的服务文件检查归属。
has_service=false
owned=false
manager=$SB_SERVICE_RUNTIME
service_file=

if [ -e "$systemd_unit" ] || [ -L "$systemd_unit" ]; then
    if [ -L "$systemd_unit" ] || [ ! -f "$systemd_unit" ] || ! cmp -s "$tpl_systemd" "$systemd_unit"; then
        printf 'Service does not match this project; nothing was changed: %s\n' "$systemd_unit" >&2
        exit 1
    fi
    manager=systemd
    service_file=$systemd_unit
    has_service=true
    owned=true
fi
if [ -e "$openrc_unit" ] || [ -L "$openrc_unit" ]; then
    if [ "$has_service" = true ]; then
        printf '%s\n' 'Multiple service definitions exist; review them before resetting.' >&2
        exit 1
    fi
    if [ -L "$openrc_unit" ] || [ ! -f "$openrc_unit" ] ||
       { ! cmp -s "$tpl_openrc_fg" "$openrc_unit" && ! cmp -s "$tpl_openrc_bg" "$openrc_unit"; }; then
        printf 'Service does not match this project; nothing was changed: %s\n' "$openrc_unit" >&2
        exit 1
    fi
    manager=openrc
    service_file=$openrc_unit
    has_service=true
    owned=true
fi
if [ "$has_service" != true ] && { [ -e "$pidfile_marker" ] || [ -L "$pidfile_marker" ]; }; then
    if [ -L "$pidfile_marker" ] || [ ! -f "$pidfile_marker" ] ||
       [ "$(cat "$pidfile_marker" 2>/dev/null || true)" != "FORMAT=singbox-manual-pidfile-v1" ]; then
        printf 'Pidfile marker does not match this project; nothing was changed: %s\n' "$pidfile_marker" >&2
        exit 1
    fi
    manager=pidfile
    has_service=true
    owned=true
fi

if [ -z "$service_file" ]; then
    case "$manager" in
        openrc) service_file=$openrc_unit ;;
        systemd) service_file=$systemd_unit ;;
    esac
fi

if [ -e "$command_link" ] || [ -L "$command_link" ]; then
    if [ ! -L "$command_link" ] || [ "$(readlink "$command_link")" != "$core_root/current/sing-box" ]; then
        printf 'Command does not match this project; nothing was changed: %s\n' "$command_link" >&2
        exit 1
    fi
    owned=true
fi
for directory in "$core_root" "$config_dir" "$data_dir" "$log_dir"; do
    if [ -L "$directory" ] || { [ -e "$directory" ] && [ ! -d "$directory" ]; }; then
        printf 'Unexpected directory path; nothing was changed: %s\n' "$directory" >&2
        exit 1
    fi
done
if [ -e "$core_root/current" ] || [ -L "$core_root/current" ]; then
    if [ ! -L "$core_root/current" ]; then
        printf '%s\n' 'Core current entry is not a project link; nothing was changed.' >&2
        exit 1
    fi
    current_target=$(readlink -f "$core_root/current")
    case "$current_target" in
        "$core_root"/*) owned=true ;;
        *) printf '%s\n' 'Core current link points outside this project; nothing was changed.' >&2; exit 1 ;;
    esac
fi
if [ -f "$core_root/1.14.3-linux-$SB_ARCH-$SB_LIBC/sing-box" ] ||
   [ -f "$core_root/1.14.3-linux-$SB_ARCH-static/sing-box" ]; then
    owned=true
fi
if [ "$SB_SERVICE_RUNTIME" = systemd ]; then
    loaded_file=$(systemctl show -p FragmentPath --value sing-box.service 2>/dev/null || true)
    if [ -n "$loaded_file" ] && { [ "$manager" != systemd ] || [ "$has_service" != true ] || [ "$loaded_file" != "$systemd_unit" ]; }; then
        printf 'Another service definition is loaded; nothing was changed: %s\n' "$loaded_file" >&2
        exit 1
    fi
fi
if [ "$has_service" = true ] && [ "$manager" != pidfile ] && [ "$SB_SERVICE_RUNTIME" != "$manager" ]; then
    printf 'A running %s instance is required to stop and disable this service.\n' "$manager" >&2
    exit 1
fi

# OpenRC 的其他运行级别也要检查，避免清理到别的服务链接。
if [ "$manager" = openrc ]; then
    for entry in /etc/runlevels/*/sing-box; do
        if [ ! -e "$entry" ] && [ ! -L "$entry" ]; then continue; fi
        if [ "$has_service" != true ] || [ ! -L "$entry" ] || [ "$(readlink -f "$entry")" != "$openrc_unit" ]; then
            printf 'Unexpected startup registration; nothing was changed: %s\n' "$entry" >&2
            exit 1
        fi
    done
fi

# 3. 默认列出将移入备份的路径，不创建备份、不停止服务。
found=false
for path in "$service_file" "$command_link" "$core_root" "$config_dir" "$data_dir" "$log_dir"; do
    [ -n "$path" ] || continue
    if [ -e "$path" ] || [ -L "$path" ]; then
        found=true
        if [ "$apply" != true ]; then printf 'BACKUP_AND_REMOVE=%s\n' "$path"; fi
    fi
done
if [ "$found" != true ]; then
    printf '%s\n' 'PASS: no current project deployment found'
    exit 0
fi
if [ "$owned" != true ]; then
    printf '%s\n' 'No matching project core, command or service was found; nothing was changed.' >&2
    exit 1
fi
if [ "$apply" != true ]; then
    if [ "$has_service" = true ]; then printf 'STOP_AND_DISABLE=sing-box (%s)\n' "$manager"; fi
    printf '%s\n' 'Preview only. Use --apply to reset this project deployment.'
    exit 0
fi

# 4. 创建私有备份。清理通过移动完成，不递归删除配置或日志。
if [ -L "$backup_root" ]; then
    printf '%s\n' 'Backup root must not be a symbolic link.' >&2
    exit 1
fi
mkdir -p "$backup_root"
backup_dir=$(mktemp -d "$backup_root/reset-$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")
printf 'Backup: %s\n' "$backup_dir"
printf 'OS=%s\nSERVICE_MANAGER=%s\nSERVICE_FILE=%s\n' "$SB_OS_ID" "$manager" "${service_file:-$pidfile_marker}" > "$backup_dir/manifest.txt"

run_quietly() {
    if ! command_output=$("$@" 2>&1); then
        printf '%s\n' "$command_output" >&2
        return 1
    fi
}

stop_owned_pidfile() {
    [ -f "$pid_file" ] && [ ! -L "$pid_file" ] || return 0
    candidate_pid=$(cat "$pid_file" 2>/dev/null || true)
    case "$candidate_pid" in ''|*[!0-9]*) return 0 ;; esac
    core_real=$(readlink -f "$command_link" 2>/dev/null || true)
    [ -n "$core_real" ] || return 0
    [ "$(readlink "/proc/$candidate_pid/exe" 2>/dev/null || true)" = "$core_real" ] || return 0
    arguments=$(tr '\000' '\n' < "/proc/$candidate_pid/cmdline" 2>/dev/null) || return 0
    printf '%s\n' "$arguments" | grep -Fxq "$config_dir/config.json" || return 0
    printf '%s\n' 'WAS_ACTIVE=true' >> "$backup_dir/manifest.txt"
    kill -TERM "$candidate_pid" 2>/dev/null || true
    sleep 1
    if [ "$(readlink "/proc/$candidate_pid/exe" 2>/dev/null || true)" = "$core_real" ]; then
        kill -KILL "$candidate_pid" 2>/dev/null || true
    fi
}

# 5. 只停止本项目管理的 sing-box，取消它的自启；其他进程与服务不在清理范围内。
if [ "$has_service" = true ]; then
    case "$manager" in
        openrc)
            if rc-service -q sing-box status >/dev/null 2>&1; then
                printf '%s\n' 'WAS_ACTIVE=true' >> "$backup_dir/manifest.txt"
                run_quietly rc-service sing-box stop
            else
                printf '%s\n' 'WAS_ACTIVE=false' >> "$backup_dir/manifest.txt"
            fi
            for entry in /etc/runlevels/*/sing-box; do
                if [ ! -L "$entry" ]; then continue; fi
                runlevel=$(basename "$(dirname "$entry")")
                printf 'RUNLEVEL=%s\n' "$runlevel" >> "$backup_dir/manifest.txt"
                run_quietly rc-update del sing-box "$runlevel"
            done
            ;;
        systemd)
            if systemctl is-active --quiet sing-box.service; then
                printf '%s\n' 'WAS_ACTIVE=true' >> "$backup_dir/manifest.txt"
            else
                printf '%s\n' 'WAS_ACTIVE=false' >> "$backup_dir/manifest.txt"
            fi
            if systemctl is-enabled --quiet sing-box.service; then
                printf '%s\n' 'WAS_ENABLED=true' >> "$backup_dir/manifest.txt"
            else
                printf '%s\n' 'WAS_ENABLED=false' >> "$backup_dir/manifest.txt"
            fi
            run_quietly systemctl stop sing-box.service
            run_quietly systemctl disable sing-box.service
            ;;
        pidfile)
            stop_owned_pidfile
            ;;
    esac
fi

# 6. 保留原绝对路径结构，例如备份中的 etc/sing-box/config.json。
for path in "$service_file" "$command_link" "$core_root" "$config_dir" "$data_dir" "$log_dir"; do
    [ -n "$path" ] || continue
    if [ ! -e "$path" ] && [ ! -L "$path" ]; then continue; fi
    destination="$backup_dir$path"
    mkdir -p "$(dirname "$destination")"
    mv "$path" "$destination"
    printf 'MOVED=%s\n' "$path" >> "$backup_dir/manifest.txt"
    if [ "$verbose" = true ]; then printf 'Moved: %s\n' "$path"; fi
done
if [ "$has_service" = true ] && [ "$manager" = systemd ]; then
    run_quietly systemctl daemon-reload
fi

rmdir /opt/singbox 2>/dev/null || true
hash -r 2>/dev/null || true
printf '%s\n' 'PASS: current project deployment reset; files preserved in backup'
