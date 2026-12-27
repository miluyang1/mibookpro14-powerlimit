#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Fedora DKMS deployment for Xiaomi Book Pro 14 (TM2424).
set -euo pipefail
PATH=/usr/sbin:/usr/bin
umask 022
cd "$(dirname -- "$0")"
mod=xiaomi_charge_wmi
ver=1.2.1
kernel=$(uname -r)
src=/usr/src/$mod-$ver
auto=/etc/modules-load.d/$mod.conf
unit=xiaomi-charge-load.service
loader=/usr/local/libexec/xiaomi-charge-load
dest=/etc/systemd/system/$unit
bat=/sys/class/power_supply/BAT0
attr=$bat/charge_control_end_threshold
link=$bat/extensions/xiaomi-charge-wmi
files=(dkms.conf Makefile "$mod.c")
die() { echo "$*" >&2; exit 1; }
(( EUID == 0 )) || die "请在终端执行 sudo ./native/install.sh"
command -v dkms >/dev/null || die "需要 dkms"
case ${1:-install} in
    uninstall)
        if [[ -f /etc/systemd/system/xiaomi-limit.service ]]; then
            ./persistence/install.sh uninstall
        fi
        if [[ -f $dest ]]; then
            systemctl disable --now "$unit"
            rm -f -- "$dest" "$loader"
            systemctl daemon-reload
        fi
        if [[ -d /sys/module/$mod ]]; then
            rmmod "$mod"
        fi
        if [[ -f $auto && $(cat "$auto") == "$mod" ]]; then
            rm -f "$auto"
        fi
        if [[ -d /var/lib/dkms/$mod/$ver ]]; then
            dkms remove -m "$mod" -v "$ver" --all
        fi
        for file in "${files[@]}"; do
            if cmp -s "$file" "$src/$file"; then rm -f -- "$src/$file"; fi
        done
        if [[ -d $src ]]; then rmdir "$src" || echo "保留有其他文件的 $src"; fi
        echo "已卸载原生扩展，未改动固件中的充电上限。"
        exit 0 ;;
    install|all-kernels|verify75) ;;
    *) die "用法: sudo ./native/install.sh [install|all-kernels|verify75|uninstall]" ;;
esac
[[ $(cat /sys/class/dmi/id/sys_vendor) == XIAOMI &&
   $(cat /sys/class/dmi/id/product_name) == 'Xiaomi Book Pro 14' &&
   $(cat /sys/class/dmi/id/board_name) == TM2424 ]] || die "机型不匹配"
[[ -d /lib/modules/$kernel/build && -d $bat ]] || die "缺少 BAT0 或 kernel-devel-$kernel"
[[ ! -e $attr || -L $link ]] || die "已有其他驱动提供充电上限，停止安装"
[[ ! -f $auto || $(cat "$auto") == "$mod" ]] || die "已有不同的 $auto，停止安装"
[[ ! -d /sys/module/tm2424_probe75 ]] || die "临时 EC 测试仍在运行"
old=
if [[ -f /sys/module/$mod/version ]]; then
    old=$(cat "/sys/module/$mod/version")
    [[ $old == 1.0.0 || $old == 1.1.0 || $old == 1.2.0 || $old == "$ver" ]] || die "已加载不同版本 $old，停止覆盖"
fi
if [[ -e $src ]]; then
    for file in "${files[@]}"; do
        cmp -s "$file" "$src/$file" || die "$src 与源文件不一致，请先确认旧版本"
    done
else
    install -d -m 0755 "$src"
    install -m 0644 -o root -g root "${files[@]}" "$src/"
fi
if [[ ! -d /var/lib/dkms/$mod/$ver ]]; then
    dkms add -m "$mod" -v "$ver"
fi
watching=0
if systemctl is-active --quiet xiaomi-limit-save.path; then
    watching=1
fi
previous=$(modinfo -F version "$mod" 2>/dev/null || true)
migrating=0
loaded_here=0
restore=
cleanup() {
    local rc=$?
    trap - EXIT INT TERM HUP
    set +e
    if [[ -n $restore ]]; then
        printf '%s\n' "$restore" > "$attr"
        [[ $(cat "$attr") == "$restore" ]] || echo "恢复上限失败，请检查 BAT0" >&2
    fi
    if (( rc != 0 )); then
        echo "安装验证失败，请检查 journalctl -k -b -g 'xiaomi_charge_wmi|TM2424'" >&2
        if (( migrating )); then printf '%s\n' "$mod" > "$auto"; fi
        if (( loaded_here )); then rmmod "$mod"; fi
        if [[ -n $old && $old != "$ver" ]]; then
            if [[ $(modinfo -F version "$mod") != "$old" ]]; then
                dkms install --force -m "$mod" -v "$old" -k "$kernel" || echo "恢复 DKMS 版本失败" >&2
            fi
            modprobe "$mod"
            echo "当前加载版本 $(cat "/sys/module/$mod/version")" >&2
        fi
    fi
    if (( watching )); then systemctl start xiaomi-limit-save.path; fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
kernels=("$kernel")
if [[ ${1:-install} == all-kernels ]]; then
    for dir in /lib/modules/*; do
        k=${dir##*/}
        [[ $k != "$kernel" && -f /boot/vmlinuz-$k ]] || continue
        [[ -f $dir/build/Makefile ]] || die "缺少 kernel-devel-$k"
        kernels+=("$k")
    done
fi
pending=()
for k in "${kernels[@]}"; do
    if ! dkms status -m "$mod" -v "$ver" -k "$k" | grep -q ': installed'; then
        pending+=(-k "$k")
    fi
done
# Drop the legacy early load before DKMS regenerates the initramfs.
if [[ -f $auto ]]; then
    rm -- "$auto"
    migrating=1
fi
if (( ${#pending[@]} )); then
    dkms build -m "$mod" -v "$ver" "${pending[@]}"
    dkms install -m "$mod" -v "$ver" "${pending[@]}"
fi
for k in "${kernels[@]}"; do
    [[ $(modinfo -k "$k" -F version "$mod") == "$ver" ]] || die "$k 模块版本不匹配"
done
if (( watching )); then systemctl stop xiaomi-limit-save.path xiaomi-limit-save.service; fi
[[ $(modinfo -F version "$mod") == "$ver" ]] || die "磁盘上的模块版本不匹配"
if [[ -n $old && $old != "$ver" ]]; then
    rmmod "$mod"
    for i in {1..50}; do
        [[ -e $attr ]] || break
        sleep 0.1
    done
fi
if [[ ! -d /sys/module/$mod ]]; then
    loaded_here=1
    /usr/bin/bash ./charge-load
fi
for i in {1..50}; do
    if [[ -L $link && -f $attr ]]; then break; fi
    sleep 0.1
done
[[ -L $link && -f $attr ]] || die "未找到 BAT0 的小米扩展"
[[ $(cat "/sys/module/$mod/version") == "$ver" ]] || die "运行版本不匹配"
hybrid=$(cat "/sys/module/$mod/parameters/hybrid")
value=$(cat "$attr")
[[ $value =~ ^(40|[5-9][0-9]|100)$ ]] || die "读取的上限无效"
if [[ ${1:-install} == verify75 ]]; then
    [[ $hybrid == Y ]] || die "该固件未开启 EC 扩展"
    restore=$value
    printf '75\n' > "$attr"
    [[ $(cat "$attr") == 75 ]] || die "75% 写后回读不一致"
    echo "BAT0 已读到 75%，保留 15 秒供 KDE 核验，请勿修改上限。"
    sleep 15
    [[ $(cat "$attr") == 75 ]] || die "75% 上限未保持"
    printf '%s\n' "$restore" > "$attr"
    [[ $(cat "$attr") == "$restore" ]] || die "恢复上限失败"
    restore=
fi
install -D -m 0755 charge-load "$loader"
install -m 0644 "$unit" "$dest"
if command -v restorecon >/dev/null; then restorecon "$loader" "$dest"; fi
systemctl daemon-reload
systemctl enable --now "$unit"
if (( watching )); then systemctl start xiaomi-limit-save.path; fi
trap - EXIT INT TERM HUP
echo "已加载 $mod $ver，EC 扩展 $hybrid，当前充电上限 $value%。"
# Only retire an inactive previous DKMS build after successful verification.
old=${old:-$previous}
if [[ $old =~ ^1\.[012]\.0$ && $old != "$ver" && -d /var/lib/dkms/$mod/$old ]] &&
   ! dkms status -m "$mod" -v "$old" | grep -q ': installed'; then
    dkms remove -m "$mod" -v "$old" --all
fi
if [[ -f /etc/systemd/system/xiaomi-limit.service ]]; then
    ./persistence/install.sh
fi
echo "请重新打开 系统设置 → 电源管理 → 配置高级设置 → 充电上限。"
