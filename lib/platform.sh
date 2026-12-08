#!/bin/sh
# 主流 Linux 共用的环境与协议判断，供检查脚本和后续安装脚本使用。
# 涵盖：平台与包管理器选择、本机运行态识别、按需协议列表规范化。

# 输入：协议字符串（逗号或空格分隔，默认 anytls）。
# 输出：SB_PROTOCOLS（规范化逗号列表）与 SB_HAS_ANYTLS / SB_HAS_VLESS / SB_HAS_HY2。
sb_normalize_protocols() {
    raw_protocols=${1:-anytls}
    SB_HAS_ANYTLS=false
    SB_HAS_VLESS=false
    SB_HAS_HY2=false

    normalized_tokens=$(printf '%s' "$raw_protocols" | tr ',;' '  ')
    found_any=false
    for token in $normalized_tokens; do
        found_any=true
        lower_token=$(printf '%s' "$token" | tr '[:upper:]' '[:lower:]')
        case "$lower_token" in
            anytls|anytls-reality)
                SB_HAS_ANYTLS=true
                ;;
            vless|vless-reality|vless-vision)
                SB_HAS_VLESS=true
                ;;
            hy2|hysteria2)
                SB_HAS_HY2=true
                ;;
            *)
                printf 'Unsupported protocol: %s (expected anytls, vless or hy2)\n' "$token" >&2
                return 1
                ;;
        esac
    done
    if [ "$found_any" != true ]; then
        printf '%s\n' 'At least one protocol must be selected (anytls, vless or hy2).' >&2
        return 1
    fi

    SB_PROTOCOLS=
    if [ "$SB_HAS_ANYTLS" = true ]; then SB_PROTOCOLS=anytls; fi
    if [ "$SB_HAS_VLESS" = true ]; then
        SB_PROTOCOLS=${SB_PROTOCOLS:+"$SB_PROTOCOLS,"}vless
    fi
    if [ "$SB_HAS_HY2" = true ]; then
        SB_PROTOCOLS=${SB_PROTOCOLS:+"$SB_PROTOCOLS,"}hy2
    fi
}

# 内部辅助：按单个发行版标识归类运行库、默认服务管理器与包管理器。
sb_classify_distro_token() {
    case "$1" in
        debian|ubuntu|linuxmint|pop|kali|raspbian|deepin|devuan|elementary|zorin|armbian)
            SB_OS_FAMILY=debian
            SB_LIBC=glibc
            SB_SERVICE_DEFAULT=systemd
            SB_PKG_MANAGER=apt-get
            return 0
            ;;
        alpine|postmarketos)
            SB_OS_FAMILY=alpine
            SB_LIBC=musl
            SB_SERVICE_DEFAULT=openrc
            SB_PKG_MANAGER=apk
            return 0
            ;;
        rhel|centos|rocky|almalinux|fedora|ol|amzn|alinux|tencentos|opencloudos|openeuler|anolis|scientific|oracle)
            SB_OS_FAMILY=rhel
            SB_LIBC=glibc
            SB_SERVICE_DEFAULT=systemd
            SB_PKG_MANAGER=dnf
            return 0
            ;;
        arch|manjaro|endeavouros|artix|garuda)
            SB_OS_FAMILY=arch
            SB_LIBC=glibc
            SB_SERVICE_DEFAULT=systemd
            SB_PKG_MANAGER=pacman
            return 0
            ;;
        opensuse*|suse|sles|sled)
            SB_OS_FAMILY=suse
            SB_LIBC=glibc
            SB_SERVICE_DEFAULT=systemd
            SB_PKG_MANAGER=zypper
            return 0
            ;;
        gentoo)
            SB_OS_FAMILY=gentoo
            SB_LIBC=glibc
            SB_SERVICE_DEFAULT=openrc
            SB_PKG_MANAGER=emerge
            return 0
            ;;
        openwrt)
            SB_OS_FAMILY=openwrt
            SB_LIBC=musl
            SB_SERVICE_DEFAULT=pidfile
            SB_PKG_MANAGER=opkg
            return 0
            ;;
        void)
            SB_OS_FAMILY=void
            SB_LIBC=glibc
            SB_SERVICE_DEFAULT=pidfile
            SB_PKG_MANAGER=xbps-install
            return 0
            ;;
        generic-linux)
            SB_OS_FAMILY=generic
            SB_LIBC=static
            SB_SERVICE_DEFAULT=pidfile
            SB_PKG_MANAGER=none
            return 0
            ;;
    esac
    return 1
}

# 输入：系统 ID、CPU 架构、可选 ID_LIKE。输出：SB_OS_ID、SB_ARCH、SB_LIBC 等变量。
sb_platform_select() {
    SB_OS_ID=$1
    SB_OS_FAMILY=
    SB_ARCH=
    SB_LIBC=
    SB_SERVICE_DEFAULT=
    SB_PKG_MANAGER=

    if [ -z "$SB_OS_ID" ]; then
        printf '%s\n' 'Unsupported OS: empty identifier' >&2
        return 1
    fi

    matched_os=false
    if sb_classify_distro_token "$SB_OS_ID"; then
        matched_os=true
    elif [ -n "${3:-}" ]; then
        for like_token in $3; do
            if sb_classify_distro_token "$like_token"; then
                matched_os=true
                break
            fi
        done
    fi

    if [ "$matched_os" != true ]; then
        printf 'Unsupported OS: %s\n' "$SB_OS_ID" >&2
        return 1
    fi

    case "$2" in
        x86_64|amd64)
            SB_ARCH=amd64
            ;;
        aarch64|arm64)
            SB_ARCH=arm64
            ;;
        *)
            SB_OS_FAMILY=
            SB_LIBC=
            SB_SERVICE_DEFAULT=
            SB_PKG_MANAGER=
            printf 'Unsupported CPU architecture: %s\n' "$2" >&2
            return 1
            ;;
    esac
}

# 读取当前 Linux 主机，识别运行库和实际正在运行的服务管理方式。
sb_detect_platform() {
    if [ "$(uname -s)" != Linux ]; then
        printf '%s\n' 'Run environment inspection on a Linux machine.' >&2
        return 1
    fi

    sb_detected_id=generic-linux
    sb_detected_like=
    if [ -r /etc/os-release ]; then
        # 只读取 ID 与 ID_LIKE 字段，不把整个 os-release 当作 Shell 脚本执行。
        parsed_id=$(sed -n 's/^ID=//p' /etc/os-release | head -n 1 | tr -d "\"'")
        parsed_like=$(sed -n 's/^ID_LIKE=//p' /etc/os-release | head -n 1 | tr -d "\"'")
        if [ -n "$parsed_id" ]; then sb_detected_id=$parsed_id; fi
        sb_detected_like=$parsed_like
    elif [ -f /etc/alpine-release ]; then
        sb_detected_id=alpine
    elif [ -f /etc/debian_version ]; then
        sb_detected_id=debian
    elif [ -f /etc/redhat-release ]; then
        sb_detected_id=rhel
    fi

    sb_cpu=$(uname -m)
    if ! sb_platform_select "$sb_detected_id" "$sb_cpu" "$sb_detected_like" 2>/dev/null; then
        # 未收录的冷门 Linux 发行版回退到通用 Linux 分支（使用官方纯静态或实测运行库）。
        sb_platform_select generic-linux "$sb_cpu" || return 1
        SB_OS_ID=$sb_detected_id
    fi

    # 若 ldd 明确报告 musl（如 Void musl 或定制容器），以实际运行库为准。
    if [ -f /etc/alpine-release ]; then
        SB_LIBC=musl
    elif command -v ldd >/dev/null 2>&1 && ldd --version 2>&1 | grep -qi musl; then
        SB_LIBC=musl
    fi

    SB_PID1=unknown
    if [ -r /proc/1/comm ]; then
        IFS= read -r SB_PID1 < /proc/1/comm || true
    fi

    # 发行版默认工具不代表容器中也在运行；没有 systemd/OpenRC 时回退受控 pidfile 守护。
    SB_SERVICE_RUNTIME=pidfile
    if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1 &&
       { [ "$SB_PID1" = systemd ] || systemctl is-system-running >/dev/null 2>&1; }; then
        SB_SERVICE_RUNTIME=systemd
    elif { [ -r /run/openrc/softlevel ] || [ -d /run/openrc ]; } && command -v rc-service >/dev/null 2>&1; then
        SB_SERVICE_RUNTIME=openrc
    fi
}

# 按当前主机首选包管理器（或 PATH 中实际可用的包管理器）最小化安装基础依赖，不升级系统。
sb_install_packages() {
    manager_choice=
    if [ -n "${SB_PKG_MANAGER:-}" ] && [ "$SB_PKG_MANAGER" != none ] && command -v "$SB_PKG_MANAGER" >/dev/null 2>&1; then
        manager_choice=$SB_PKG_MANAGER
    else
        for candidate_mgr in apt-get apk dnf yum pacman zypper opkg xbps-install; do
            if command -v "$candidate_mgr" >/dev/null 2>&1; then
                manager_choice=$candidate_mgr
                break
            fi
        done
    fi

    case "$manager_choice" in
        apt-get)
            apt-get update
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates curl tar gzip coreutils
            ;;
        apk)
            apk add --no-cache ca-certificates curl tar gzip coreutils
            ;;
        dnf)
            dnf install -y ca-certificates curl tar gzip coreutils
            ;;
        yum)
            yum install -y ca-certificates curl tar gzip coreutils
            ;;
        pacman)
            pacman -Sy --noconfirm --needed ca-certificates curl tar gzip coreutils
            ;;
        zypper)
            zypper --non-interactive install ca-certificates curl tar gzip coreutils
            ;;
        opkg)
            opkg update && opkg install ca-certificates curl tar gzip coreutils
            ;;
        xbps-install)
            xbps-install -Sy ca-certificates curl tar gzip coreutils
            ;;
        *)
            printf '%s\n' 'No supported package manager found to install missing dependencies automatically.' >&2
            return 1
            ;;
    esac
}

# 保留固定字段名，便于对照检查结果。
sb_print_platform() {
    printf 'OS=%s\nOS_FAMILY=%s\nARCH=%s\nEXPECTED_LIBC=%s\nDEFAULT_SERVICE_MANAGER=%s\nPID1=%s\nACTIVE_SERVICE_MANAGER=%s\n' \
        "$SB_OS_ID" "$SB_OS_FAMILY" "$SB_ARCH" "$SB_LIBC" "$SB_SERVICE_DEFAULT" "$SB_PID1" "$SB_SERVICE_RUNTIME"
}
