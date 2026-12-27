# 小米 Book Pro 14 电源管理

[English](README.md) | 简体中文

本项目为 **Xiaomi Book Pro 14（TM2424）** 提供两项独立功能。原生 WMI + EC 驱动让 KDE 能通过标准电池接口设置充电上限。PowerDevil 在接通或断开电源时调用脚本，切换 CPU 封装功耗限制和内屏刷新率。

验证环境为 Fedora 45、KDE Plasma 6.8.4 和 Linux 7.3.11。驱动只匹配指定机型。请从项目根目录执行以下命令。

## 安装前注意事项

- 本项目为非官方实验性驱动，涉及内核模块和嵌入式控制器（EC）写入。请先核对主板型号 TM2424、BIOS 和 EC 版本。其他同名机型请勿绕过驱动检查。
- 安装前记录原充电上限，保留可启动的旧内核。启用 Secure Boot 时，请先确认系统信任 DKMS 模块签名。卸载驱动不会重置硬件上限，如需取消限制请先设置为 100% 并回读。
- 首次设置和固件更新后，请接电观察到达上限时是否停充。若超过上限仍持续充电，请断开电源并检查驱动和固件。避免多个电源工具同时写入阈值或功耗限制。
- CPU 脚本仅适用于对应的 Intel RAPL 接口和屏幕模式。仅向必要用户授予写权限，请勿开放全局写入权限或以 root 运行桌面脚本。
- 提交问题时只提供必要的版本、错误信息和回读结果。请移除用户名、主机名、序列号、UUID 和个人路径，勿上传完整 ACPI 表或系统日志。

## 在 KDE 中设置充电上限

已安装驱动时，打开 **系统设置 → 电源管理 → 配置高级设置… → 充电上限**，修改“高于此电量时停止充电”，点击“应用”。

在已验证的 BIOS `XMAPT4B0P0B0B` 上，驱动 1.2.1 支持 **50% 到 100% 的任意整数**，例如 75% 或 83%。100% 表示取消限制。电池高于新上限时会停止充电，电量不会立即降低。

- 运行 `./native/check.sh` 确认“EC 扩展 Y”，并对照 BAT0 和 PowerDevil 的读数。
- 如果更新后的固件无法通过兼容性检查，驱动会禁用 EC 写入。若 WMI 接口仍兼容，则只支持预设档位。此时 KDE 可选的有效值为 50%、60%、70%、80%、90%、100%。中间值会被拒绝。
- 内核接口另支持 40%，本机 KDE 控件最低为 50%。固件没有单独的起充阈值。

```bash
# 首次安装或升级当前内核的驱动
sudo ./native/install.sh

# 安装开机和睡眠唤醒自动恢复服务
sudo ./native/persistence/install.sh

# 在当前 KDE 会话中核对驱动和上限
./native/check.sh

# 只读取硬件上限
cat /sys/class/power_supply/BAT0/charge_control_end_threshold
```

安装前请确认已具备 DKMS、GCC、make 和当前内核的开发文件。详见[驱动安装、实测与卸载](native/README.md)。

开机时，`xiaomi-charge-load.service` 在 DKMS 完成后、图形登录前加载驱动并确认 BAT0 可读。若控件消失，请检查 `journalctl -b -u xiaomi-charge-load -u xiaomi-limit`，接口恢复后重新打开系统设置。

### 从 1.2.0 升级

在 Fedora 上为各内核安装对应的开发包后，运行 `sudo ./native/install.sh all-kernels`。安装器会替换旧版的提前加载配置，并更新已安装的恢复服务。重启后，在 KDE 会话中运行 `./native/check.sh`。在 TM2424 上实测，1.2.1 在图形登录前完成加载，固件重置为 100% 后，恢复服务成功写回并核对了上次保存的阈值。

## 更新内核或 BIOS

- **升级内核后、重启前**，运行 `./native/check-kernels.sh`。确认目标内核的 DKMS 安装状态和模块版本。若缺少开发包，请安装与目标版本对应的 kernel-devel。可用 `sudo ./native/install.sh all-kernels` 为全部已安装的 Fedora 内核补装模块。
- **重启后**，运行 `./native/check.sh` 确认当前模块、EC 模式、BAT0、PowerDevil 和保存记录。安装成功不能替代实际启动测试。
- **升级 BIOS 后**，即使机型相同，EC 接口也可能改变。若仅剩 WMI 模式，非整十上限可能无法恢复，磁盘记录仍会保留。请核对 BAT0 的实际读数。详见[兼容性检查](native/README.md#更新兼容性)。

## 自动恢复充电上限

在 KDE 点击“应用”后，systemd 监听 BAT0 上限写入，保存硬件实际返回的值。开机和睡眠唤醒时会核对已保存的上限，仅在不一致时写回。无需手动同步，也没有后台轮询。选择 100% 取消限制同样会保存。

用 `./native/check.sh` 核对固件、KDE 和磁盘记录。日志和卸载命令见[自动恢复说明](native/README.md#自动恢复)。

## 接电与电池模式

| PowerDevil 配置 | 调用脚本 | PL1 长期限制 | PL2 短期限制 | 内屏模式 |
| --- | --- | ---: | ---: | --- |
| 接通电源 | `power_profile.py balance` | 35 W | 45 W | 3120 × 2080，120 Hz |
| 使用电池 / 低电量 | `power_profile.py powersave` | 6 W | 12 W | 3120 × 2080，60 Hz |

**从旧版升级时**，请替换 PowerDevil 接电、电池和低电量三个配置里的旧命令。旧版 Shell 入口已移除，电池模式默认功耗从 8 W / 14 W 调整为 6 W / 12 W。

在 KDE 电源管理的“加载配置时运行脚本”中，输入 [power_profile.py](power_profile.py) 的绝对路径、空格和模式参数。接电填 `/实际路径/power_profile.py balance`，电池和低电量均填 `/实际路径/power_profile.py powersave`。在脚本开头的 `PROFILES` 中直接修改功耗（瓦）和刷新率（Hz）。

切到电池模式时，脚本先保存内屏的 HDR、广色域和 SDR 亮度，再关闭 HDR 和广色域。重复触发或进入低电量模式时保留原记录。接电后恢复，回读确认成功后清除记录。

脚本在普通用户的 KDE 会话中运行，依赖 Python 3 和 `kscreen-doctor`。本机通过 `/etc/udev/rules.d/60-rapl-write-permissions.rules` 授予用户下列两个文件的写权限。

```bash
ls -l /sys/class/powercap/intel-rapl:0/constraint_{0,1}_power_limit_uw
```

脚本分别检查功耗和屏幕设置。即使内屏断开，脚本也会尝试设置功耗。RAPL 回读值表示 CPU 封装的功耗限制，整机耗电还包括屏幕等部件。刷新率通过 KScreen 的 `currentModeId` 核对，允许小于 0.1 Hz 的误差。

## 验证和排查

```bash
# 查看本次启动以来的自动切换记录
journalctl --user -b -u plasma-powerdevil -g '功耗回读|显示回读|电源配置'

# 查看当前屏幕模式，星号标记正在使用的模式
kscreen-doctor -o

# 使用模拟的 BAT0、RAPL 与 KScreen 运行测试，不更改硬件设置
python3 -B -m unittest discover -s tests -v
```

脚本退出码为 0 表示两项均通过，1 表示功耗设置或配置锁失败，2 表示显示设置失败，3 表示功耗和显示均失败，64 表示参数错误。

## 致谢与 GPT 辅助说明

感谢 [Xecuss 的原项目 mibookpro14-powerlimit](https://github.com/Xecuss/mibookpro14-powerlimit) 公开小米 Book Pro 14 的 WMI 充电控制协议和示例实现。本项目参考了其中的 WMI 设备标识、WMAA 方法和充电上限读写格式。原项目各文件的许可见[原项目说明](https://github.com/Xecuss/mibookpro14-powerlimit#license-and-credits)。

开发过程中使用了 OpenAI 的 GPT（Codex）辅助分析 ACPI/WMI 接口、编写驱动和脚本、设计测试及整理文档。实机验证仅覆盖部分固件和阈值，模拟测试无法确认电池是否实际停充。

## 许可证

本项目采用 [GNU 通用公共许可证第 2 版](LICENSE)（仅限第 2 版，`GPL-2.0-only`）。
