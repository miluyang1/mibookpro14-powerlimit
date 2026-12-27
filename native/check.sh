#!/bin/bash
# 只读核对 DKMS、内核属性、PowerDevil 缓存以及 WMI 原驱动。
set -euo pipefail
bat=/sys/class/power_supply/BAT0
attr=$bat/charge_control_end_threshold
mod=xiaomi_charge_wmi
check() { echo "检查失败：$*" >&2; exit 1; }
dkms status -m "$mod" -k "$(uname -r)" | grep ': installed' || check 'DKMS 未安装'
[[ -d /sys/module/$mod ]] || check '驱动未加载'
[[ -L $bat/extensions/xiaomi-charge-wmi ]] || check 'BAT0 未注册小米扩展'
[[ -r $attr ]] || check '无充电上限接口'
limit=$(cat "$attr")
hybrid=$(cat "/sys/module/$mod/parameters/hybrid")
printf '已加载版本 %s，EC 扩展 %s\n' "$(cat "/sys/module/$mod/version")" "$hybrid"
[[ $limit =~ ^(40|[5-9][0-9]|100)$ ]] || check '上限超出可用范围'
[[ $hybrid == Y || $limit == *0 ]] || check 'WMI 模式回读异常'
printf 'BAT0 充电上限 %s%%\n' "$limit"
systemctl is-enabled --quiet xiaomi-charge-load.service || check '未配置自动加载'
systemctl is-active --quiet xiaomi-charge-load.service || check "加载服务未就绪"
driver=$(readlink -f /sys/bus/wmi/devices/B60BFB48-3E5B-49E4-A0E9-8CFFE1B3434B-*/driver)
printf 'WMI 主驱动 %s\n' "${driver##*/}"
[[ ${driver##*/} == bitland-mifs-wmi ]] || check 'WMI 主驱动与预期不同'
value=$(/usr/lib64/qt6/bin/qdbus org.kde.Solid.PowerManagement \
    /org/kde/Solid/PowerManagement org.kde.Solid.PowerManagement.chargeStopThreshold)
printf 'PowerDevil 充电上限 %s%%\n' "$value"
[[ $value == "$limit" ]] || check 'PowerDevil 缓存未同步，请在普通用户会话重新加载电源管理'

if [[ -f /etc/systemd/system/xiaomi-limit.service ]]; then
    for unit in xiaomi-limit.service xiaomi-limit-save.path xiaomi-limit-sleep.service; do
        systemctl is-enabled --quiet "$unit" || check "$unit 未启用"
    done
    for unit in xiaomi-limit.service xiaomi-limit-save.path; do
        systemctl is-active --quiet "$unit" || check "$unit 当前未运行"
    done
    [[ ! -e /run/xiaomi-charge-wmi.sleep ]] || check '自动记录已暂停，请查看唤醒恢复日志'
    saved=$(cat /var/lib/xiaomi-charge-wmi/limit) || check '无法读取已保存的上限'
    printf '自动恢复已启用，已保存上限 %s%%\n' "$saved"
    [[ $saved == "$limit" ]] || check '已保存上限与硬件不一致'
else
    echo "未安装开机和唤醒自动恢复服务"
fi
