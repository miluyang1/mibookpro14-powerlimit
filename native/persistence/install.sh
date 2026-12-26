#!/bin/bash
set -euo pipefail
PATH=/usr/sbin:/usr/bin
cd "$(dirname -- "$0")"
(( EUID == 0 )) || { echo '请使用 sudo 运行'; exit 1; }
units=(xiaomi-limit.service xiaomi-limit-save.path xiaomi-limit-sleep.service)
helper=/usr/local/libexec/xiaomi-charge-state
dest=/etc/systemd/system
state=/var/lib/xiaomi-charge-wmi/limit
attr=/sys/class/power_supply/BAT0/charge_control_end_threshold
if [[ ${1:-} == uninstall ]]; then
    if [[ -f $dest/xiaomi-limit.service ]]; then
        systemctl disable --now "${units[@]}"
        systemctl stop xiaomi-limit-save.service
    fi
    for unit in "${units[@]}" xiaomi-limit-save.service; do rm -f "$dest/$unit"; done
    rm -f "$helper" /run/xiaomi-charge-wmi.{sleep,lock}
    systemctl daemon-reload
    echo "已卸载自动恢复，保留 $state"
    exit 0
fi
[[ -L /sys/class/power_supply/BAT0/extensions/xiaomi-charge-wmi && -r $attr ]] || exit 1
install -D -m 0755 charge-state "$helper"
for unit in "${units[@]}" xiaomi-limit-save.service; do
    install -m 0644 "$unit" "$dest/$unit"
    if command -v restorecon >/dev/null; then restorecon "$dest/$unit"; fi
done
if command -v restorecon >/dev/null; then restorecon "$helper"; fi
systemctl daemon-reload
systemctl enable "${units[@]}"
# Do not start the sleep unit manually; sleep.target activates it.
systemctl restart xiaomi-limit.service
systemctl restart xiaomi-limit-save.path
[[ $(cat "$state") == "$(cat "$attr")" ]]
echo "已启用开机和唤醒恢复，当前上限 $(cat "$state")%"
if [[ ${1:-} == verify ]]; then
    original=$(cat "$attr")
    [[ $original == 77 ]] || { echo "上限已变，跳过 77% 验证"; exit 0; }
    rollback() {
        trap - EXIT INT TERM HUP
        printf '%s\n' "$original" > "$attr"
        rm -f /run/xiaomi-charge-wmi.sleep
        "$helper" save
    }
    trap rollback EXIT
    trap 'exit 130' INT TERM HUP
    for pct in 76 77; do
        printf '%s\n' "$pct" > "$attr"
        for i in {1..30}; do
            [[ $(cat "$state") == "$pct" ]] && break
            sleep 0.1
        done
        [[ $(cat "$state") == "$pct" ]] || { echo "写入监听未触发"; exit 1; }
    done
    echo "自动记录 76% → 77% 验证通过"
    "$helper" pre
    printf '76\n' > "$attr"
    sleep 1
    [[ $(cat "$attr") == 76 && $(cat "$state") == 77 ]]
    "$helper" post
    [[ $(cat "$attr") == 77 && $(cat "$state") == 77 ]]
    trap - EXIT INT TERM HUP
    echo "模拟唤醒验证通过，已恢复 77%"
fi
