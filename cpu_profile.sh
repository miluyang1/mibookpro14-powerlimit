#!/bin/bash
# PowerDevil 在当前图形会话中调用，RAPL 文件的写权限由 udev 授予。
set -u -o pipefail
case ${1:-} in
    balance)   pl1=35000000; pl2=45000000; hz=120 ;;
    powersave) pl1=8000000;  pl2=14000000; hz=60 ;;
    *) echo "用法: $0 balance|powersave" >&2; exit 64 ;;
esac

rapl=/sys/class/powercap/intel-rapl:0
panel=eDP-1
error() { printf '电源配置 %s\n' "$*" >&2; }

apply_power() {
    local i value
    local -a files=("$rapl/constraint_0_power_limit_uw" "$rapl/constraint_1_power_limit_uw")
    local -a targets=("$pl1" "$pl2") before=()
    if [[ ! -d $rapl || $(<"$rapl/name") != package-0 || $(<"$rapl/enabled") != 1 ||
          $(<"$rapl/constraint_0_name") != long_term || $(<"$rapl/constraint_1_name") != short_term ]]; then
        error "RAPL 不可用、未启用或接口不匹配：$rapl"
        return 1
    fi
    for i in 0 1; do
        if [[ ! -w ${files[i]} ]] || ! read -r value < "${files[i]}" || [[ ! $value =~ ^[0-9]+$ ]]; then
            error "无法读写 ${files[i]}，请检查 udev 权限"
            return 1
        fi
        before[i]=$value
    done
    for i in 0 1; do
        [[ ${before[i]} == "${targets[i]}" ]] && continue
        if ! printf '%s\n' "${targets[i]}" > "${files[i]}"; then
            error "写入 PL$((i+1)) 失败"
            if (( i == 1 )) && [[ ${before[0]} != "$pl1" ]]; then
                printf '%s\n' "${before[0]}" > "${files[0]}" || error "恢复 PL1 失败"
            fi
            return 1
        fi
    done
    for i in 0 1; do
        if ! read -r value < "${files[i]}" || [[ $value != "${targets[i]}" ]]; then
            error "PL$((i+1)) 回读失败，目标 ${targets[i]} µW，回读 ${value:-未知} µW"
            return 1
        fi
    done
    echo "功耗回读已确认 PL1=$((pl1/1000000))W, PL2=$((pl2/1000000))W"
}

# 通过 currentModeId 关联实际模式，避免将支持的模式误判为当前模式。
panel_mode() {
    timeout 5s kscreen-doctor -j | jq -er --arg panel "$panel" --argjson hz "$hz" '
        .outputs[] | select(.name == $panel and .connected and .enabled) |
        .currentModeId as $current |
        [.modes[] | select(.size.width == 3120 and .size.height == 2080 and
            (.refreshRate - $hz | fabs) < 0.1)] as $matches |
        select(($matches | length) > 0 and $current != null) |
        [$current, ([$matches[] | select(.id == $current)][0].id // $matches[0].id)] | @tsv'
}

apply_display() {
    local cmd pair current target attempt
    for cmd in kscreen-doctor jq timeout; do
        command -v "$cmd" >/dev/null || { error "缺少 $cmd"; return 1; }
    done
    if ! pair=$(panel_mode); then
        error "无法读取 $panel，或不支持 3120×2080 @ ${hz} Hz"
        return 1
    fi
    read -r current target <<< "$pair"
    if [[ $current != "$target" ]]; then
        if ! timeout 10s kscreen-doctor "output.$panel.mode.$target"; then
            error "$panel 切换到 ${hz} Hz 失败"
            return 1
        fi
        for attempt in {1..8}; do
            sleep 0.25
            if ! pair=$(panel_mode); then
                error "切换后无法回读 $panel"
                return 1
            fi
            read -r current target <<< "$pair"
            [[ $current == "$target" ]] && break
        done
        if [[ $current != "$target" ]]; then
            error "$panel 刷新率回读不符，目标 ${hz} Hz，当前模式 ID=$current，目标 ID=$target"
            return 1
        fi
    fi
    echo "显示回读已确认 $panel 3120×2080 @ ${hz} Hz"
}

# 切换电源时串行执行，屏幕断开也不应阻止 CPU 限功耗。
if [[ -n ${XDG_RUNTIME_DIR:-} ]]; then
    exec 9>"$XDG_RUNTIME_DIR/mibook-power.lock" && flock -w 20 9 || { error "无法获取配置锁"; exit 1; }
fi
result=0
apply_power || result=1
apply_display || result=$((result | 2))
exit "$result"
