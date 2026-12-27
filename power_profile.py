#!/usr/bin/python3
"""Apply one KDE power profile without any wrapper scripts."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import time

# PL1 (W), PL2 (W), internal display (Hz)
PROFILES = {
    "balance": (35, 45, 120),
    "powersave": (6, 12, 60),
}
RAPL = Path("/sys/class/powercap/intel-rapl:0")
PANEL = "eDP-1"
STATE = Path.home() / ".local/state/mibook-display-power/ac-colour.json"


def apply_power(pl1, pl2):
    fields = {"name": "package-0", "enabled": "1",
              "constraint_0_name": "long_term", "constraint_1_name": "short_term"}
    for field, expected in fields.items():
        if (RAPL / field).read_text().strip() != expected:
            raise ValueError(f"RAPL 接口不匹配：{field}")
    files = [RAPL / f"constraint_{i}_power_limit_uw" for i in (0, 1)]
    before = [int(p.read_text()) for p in files]
    target = [pl1 * 1_000_000, pl2 * 1_000_000]
    # Raise PL2 first when increasing power. Undo changes in reverse order.
    order = (1, 0) if target[1] > before[1] else (0, 1)
    changed = []
    try:
        for i in order:
            if before[i] != target[i]:
                files[i].write_text(f"{target[i]}\n")
                changed.append(i)
        actual = [int(p.read_text()) for p in files]
        if actual != target:
            raise ValueError(f"功耗回读不符，目标 {target}，实际 {actual} µW")
    except (OSError, ValueError):
        for i in reversed(changed):
            try:
                files[i].write_text(f"{before[i]}\n")
            except OSError as exc:
                print(f"恢复 PL{i+1} 失败：{exc}", file=sys.stderr)
        raise
    print(f"功耗回读已确认 PL1={pl1}W, PL2={pl2}W")


def read_panel():
    data = subprocess.check_output(["kscreen-doctor", "-j"], timeout=5)
    for output in json.loads(data)["outputs"]:
        if output["name"] == PANEL and output["connected"] and output["enabled"]:
            return output
    raise ValueError(f"{PANEL} 未连接或未启用")


def colour_target(panel, battery):
    # Keep the original AC settings across repeated Battery / LowBattery events.
    if STATE.exists():
        saved = json.loads(STATE.read_text())
    elif battery and "hdr" in panel and "wcg" in panel:
        saved = {key: panel.get(key) for key in ("hdr", "wcg", "sdr-brightness")}
    else:
        return {}
    if not all(isinstance(saved[key], bool) for key in ("hdr", "wcg")):
        raise ValueError("无法识别保存的 HDR/WCG 状态")
    if not battery:
        return saved
    STATE.parent.mkdir(parents=True, exist_ok=True)
    if not STATE.exists():
        tmp = STATE.with_suffix(".new")
        tmp.write_text(json.dumps(saved))
        tmp.replace(STATE)
    return {"hdr": False, "wcg": False}


def display_changes(panel, hz, target):
    prefix = f"output.{PANEL}."
    modes = [str(m["id"]) for m in panel["modes"]
             if m["size"] == {"width": 3120, "height": 2080}
             and abs(m["refreshRate"] - hz) < 0.1]
    if not modes:
        raise ValueError(f"{PANEL} 不支持 3120×2080 @ {hz} Hz")
    changes = []
    if str(panel["currentModeId"]) not in modes:
        changes.append(prefix + "mode." + modes[0])
    if target:
        for key in (("wcg", "hdr") if target["hdr"] else ("hdr", "wcg")):
            if panel[key] != target[key]:
                changes.append(prefix + key + (".enable" if target[key] else ".disable"))
        n = target.get("sdr-brightness")
        if (target["hdr"] and isinstance(n, (int, float)) and 100 <= n <= 1000
                and int(n) != panel.get("sdr-brightness")):
            changes.append(prefix + f"sdr-brightness.{int(n)}")
    return changes


def apply_display(hz, battery):
    panel = read_panel()
    target = colour_target(panel, battery)
    for attempt in range(9):
        changes = display_changes(panel, hz, target)
        if not changes:
            if not battery and target:
                STATE.unlink(missing_ok=True)
            print(f"显示回读已确认 {PANEL} 3120×2080 @ {hz} Hz "
                  f"HDR={panel.get('hdr')} WCG={panel.get('wcg')}")
            return
        if attempt == 8:
            raise ValueError(f"显示回读不符：{changes}")
        if attempt in (0, 4):
            subprocess.run(["kscreen-doctor", *changes], check=True, timeout=10)
        time.sleep(0.25)
        panel = read_panel()


def main(args):
    if len(args) != 1 or args[0] not in PROFILES:
        print(f"用法: {sys.argv[0]} balance|powersave", file=sys.stderr)
        return 64
    os.umask(0o077)
    pl1, pl2, hz = PROFILES[args[0]]
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR") or STATE.parent)
    result = 0
    try:
        runtime.mkdir(parents=True, exist_ok=True)
        with (runtime / "mibook-power.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            for bit, action, params in ((1, apply_power, (pl1, pl2)),
                                        (2, apply_display, (hz, args[0] == "powersave"))):
                try:
                    action(*params)
                except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
                    print(f"电源配置 {args[0]}：{exc}", file=sys.stderr)
                    result |= bit
    except OSError as exc:
        print(f"电源配置锁失败：{exc}", file=sys.stderr)
        return 1
    return result


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
