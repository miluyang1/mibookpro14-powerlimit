#!/bin/bash
# Read-only preflight after a Fedora update, before reboot.
set -eu -o pipefail
PATH=/usr/sbin:/usr/bin
cd "$(dirname -- "$0")"
mod=xiaomi_charge_wmi
ver=$(sed -n 's/^PACKAGE_VERSION="\(.*\)"$/\1/p' dkms.conf)
running=$(uname -r)
failed=0
warn() { printf '检查失败：%s\n' "$*" >&2; failed=1; }
printf 'BIOS %s，EC %s，运行内核 %s\n' "$(cat /sys/class/dmi/id/bios_version)" \
       "$(cat /sys/class/dmi/id/ec_firmware_release)" "$running"
[[ -x /usr/lib/kernel/install.d/40-dkms.install && ! -e /etc/kernel/install.d/40-dkms.install &&
   ! -L /etc/kernel/install.d/40-dkms.install ]] || warn '检查 kernel-install 的 DKMS 钩子'
systemctl is-enabled --quiet dkms.service || warn 'DKMS 启动服务未启用'
src=/usr/src/$mod-$ver
grep -qx 'AUTOINSTALL="yes"' "$src/dkms.conf" || warn "DKMS 自动构建配置缺失"
for file in Makefile dkms.conf "$mod.c"; do
    cmp -s "$file" "$src/$file" || warn "安装源码与项目的 $file 不一致"
done
systemctl is-enabled --quiet xiaomi-charge-load.service || warn '未配置自动加载'
check_kernel() {
    local k=$1 info
    [[ -f /lib/modules/$k/build/Makefile ]] || { warn "$k 缺少 kernel-devel"; return; }
    info=$(dkms status -m "$mod" -v "$ver" -k "$k")
    [[ $info == *": installed" ]] || { warn "$k DKMS 状态异常：${info:-未安装}"; return; }
    [[ $(modinfo -k "$k" -F version "$mod") == "$ver" &&
       $(modinfo -k "$k" -F vermagic "$mod") == "$k "* ]] || { warn "$k 模块版本或 vermagic 异常"; return; }
    if [[ $k == "$running" ]]; then
        [[ $(cat "/sys/module/$mod/version") == "$ver" &&
           $(cat "/sys/module/$mod/srcversion") == "$(modinfo -k "$k" -F srcversion "$mod")" ]] ||
            { warn "$k 内存和磁盘模块不一致"; return; }
    fi
    echo "$k  DKMS $ver 已安装，模块版本匹配"
}
check_kernel "$running"
for dir in /lib/modules/*; do
    k=${dir##*/}
    if [[ $k != "$running" && -d $dir/kernel ]]; then check_kernel "$k"; fi
done
if command -v mokutil >/dev/null; then mokutil --sb-state || true; fi
exit "$failed"
