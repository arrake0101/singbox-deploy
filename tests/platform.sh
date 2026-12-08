#!/bin/sh
# Offline regression checks for OS/architecture selection, protocol normalization and failure handling.
set -eu
test_dir=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
. "$test_dir/../lib/platform.sh"

test_cases=0
for test_os in debian ubuntu rocky centos fedora arch opensuse-leap alpine openwrt generic-linux; do
    for test_cpu in x86_64 amd64 aarch64 arm64; do
        sb_platform_select "$test_os" "$test_cpu"
        case "$test_cpu" in
            x86_64|amd64) test_expected_arch=amd64 ;;
            aarch64|arm64) test_expected_arch=arm64 ;;
        esac
        case "$test_os" in
            debian|ubuntu)
                test_expected_libc=glibc
                test_expected_service=systemd
                test_expected_pkg=apt-get
                ;;
            rocky|centos|fedora)
                test_expected_libc=glibc
                test_expected_service=systemd
                test_expected_pkg=dnf
                ;;
            arch)
                test_expected_libc=glibc
                test_expected_service=systemd
                test_expected_pkg=pacman
                ;;
            opensuse-leap)
                test_expected_libc=glibc
                test_expected_service=systemd
                test_expected_pkg=zypper
                ;;
            alpine)
                test_expected_libc=musl
                test_expected_service=openrc
                test_expected_pkg=apk
                ;;
            openwrt)
                test_expected_libc=musl
                test_expected_service=pidfile
                test_expected_pkg=opkg
                ;;
            generic-linux)
                test_expected_libc=static
                test_expected_service=pidfile
                test_expected_pkg=none
                ;;
        esac
        [ "$SB_OS_ID" = "$test_os" ]
        [ "$SB_ARCH" = "$test_expected_arch" ]
        [ "$SB_LIBC" = "$test_expected_libc" ]
        [ "$SB_SERVICE_DEFAULT" = "$test_expected_service" ]
        [ "$SB_PKG_MANAGER" = "$test_expected_pkg" ]
        test_cases=$((test_cases + 1))
    done
done

# Derivative OS matched via ID_LIKE fallback.
sb_platform_select custom-rhel-clone x86_64 "rhel fedora"
[ "$SB_OS_FAMILY" = rhel ]
[ "$SB_LIBC" = glibc ]
[ "$SB_ARCH" = amd64 ]
test_cases=$((test_cases + 1))

# Protocol normalization: default anytls, canonical ordering, aliases and invalid inputs.
sb_normalize_protocols ""
[ "$SB_PROTOCOLS" = "anytls" ] && [ "$SB_HAS_ANYTLS" = true ] && [ "$SB_HAS_VLESS" = false ] && [ "$SB_HAS_HY2" = false ]
sb_normalize_protocols "hy2,anytls"
[ "$SB_PROTOCOLS" = "anytls,hy2" ] && [ "$SB_HAS_ANYTLS" = true ] && [ "$SB_HAS_VLESS" = false ] && [ "$SB_HAS_HY2" = true ]
sb_normalize_protocols "hysteria2, vless-vision, anytls-reality"
[ "$SB_PROTOCOLS" = "anytls,vless,hy2" ] && [ "$SB_HAS_ANYTLS" = true ] && [ "$SB_HAS_VLESS" = true ] && [ "$SB_HAS_HY2" = true ]
sb_normalize_protocols "hy2"
[ "$SB_PROTOCOLS" = "hy2" ] && [ "$SB_HAS_ANYTLS" = false ] && [ "$SB_HAS_VLESS" = false ] && [ "$SB_HAS_HY2" = true ]
test_cases=$((test_cases + 4))

# Unsupported systems, CPUs and protocols must fail cleanly.
rejections=0
for bad_os in freebsd darwin ""; do
    if sb_platform_select "$bad_os" x86_64 2>/dev/null; then
        printf 'FAIL: unsupported OS was accepted: %s\n' "$bad_os" >&2
        exit 1
    fi
    rejections=$((rejections + 1))
done
for bad_cpu in riscv64 armv7l i686; do
    if sb_platform_select debian "$bad_cpu" 2>/dev/null; then
        printf 'FAIL: unsupported architecture was accepted: %s\n' "$bad_cpu" >&2
        exit 1
    fi
    [ -z "$SB_ARCH" ]
    rejections=$((rejections + 1))
done
for bad_proto in "trojan" " , " "anytls,shadowsocks"; do
    if sb_normalize_protocols "$bad_proto" 2>/dev/null; then
        printf 'FAIL: unsupported protocol list was accepted: %s\n' "$bad_proto" >&2
        exit 1
    fi
    rejections=$((rejections + 1))
done

printf 'PASS: %s supported checks and %s rejection cases\n' "$test_cases" "$rejections"
