# Xiaomi Book Pro 14 原生 WMI + EC 充电驱动

`xiaomi_charge_wmi` 为 BAT0 注册标准属性 `charge_control_end_threshold`。使用方法见[项目说明](../README.zh-CN.md#在-kde-中设置充电上限)。已验证机型为 XIAOMI Xiaomi Book Pro 14，主板 TM2424，BIOS XMAPT4B0P0B0B。

## 充电上限与实测

驱动 1.2.1 使用 KDE 原生控件和 BAT0 的同一个读写接口。可用范围取决于本机 BIOS 和 ACPI 方法。

| `/sys/module/xiaomi_charge_wmi/parameters/hybrid` | KDE 可用值 | 条件 |
| --- | --- | --- |
| Y | 50%–100%，步长 1% | 通过下方固件检查，EC 字段和方法可用 |
| N | 50%、60%、70%、80%、90%、100% | EC 检查未通过，WMI 查询仍可用 |

两种模式都保留了命令行可用的 40% 档。100% 由 WMI 关闭限制。临界点附近，系统显示电量可能与电池控制器的内部读数略有差异。

在 TM2424 上实测 75% 停充，并核对 BAT0、PowerDevil 和 KDE 控件读数。未逐个实测所有阈值。

## 安装与升级

从项目根目录执行。Fedora 需要与当前内核匹配的开发文件、DKMS、GCC 和 make。若启用了 Secure Boot，应先确保内核信任 DKMS 签名密钥。

```bash
sudo dnf install "kernel-devel-$(uname -r)" dkms gcc make
sudo ./native/install.sh
```

安装器将源码复制到 `/usr/src/xiaomi_charge_wmi-1.2.1`，由 DKMS 为当前内核编译并加载模块。支持从 1.0.0、1.1.0 或 1.2.0 升级。1.2.1 会撤销本项目旧版的 modules-load.d 配置，改用 `xiaomi-charge-load.service` 在 DKMS 完成后、登录界面启动前加载模块。若固件或 BAT0 尚未就绪，服务约每两秒重试，等待约 45 秒。加载服务只读取上限。若已安装恢复服务，后者会在接口可读后恢复保存值，然后启动写入监听。断电后是否保留设置由固件决定。

如需在安装时额外验证实际写入，可改用 `sudo ./native/install.sh verify75`。该选项仅用于支持 EC 扩展的固件，会暂时设置 75%，保持 15 秒并回读，随后恢复原值。请保持接电，不要同时从其他入口修改上限。

### 1.2.1 启动修复

- EC 报告保护关闭，但上限字段为零或保留旧值时，驱动通过 WMI 查询并复查启用位。无法确认时返回错误，保留磁盘记录。
- 写入监听在恢复完成后才启动，移除了经 `paths.target` 和 `basic.target` 形成的循环依赖。
- 在 TM2424、Fedora 45、Linux 7.3.11 上实测重启通过。可用 `journalctl -b -u dkms.service -u xiaomi-charge-load.service -u xiaomi-limit.service -u xiaomi-limit-save.path` 核对本次加载、恢复和监听的顺序。

## 更新兼容性

### 内核

DKMS 的 `AUTOINSTALL` 已开启。Fedora 的 `40-dkms.install` 在安装新内核时调用 DKMS。开机恢复单元排在 `dkms.service` 之后。安装新内核后可先运行以下只读检查，再重启。

```bash
./native/check-kernels.sh
./native/check.sh
```

第一个命令检查本机安装钩子、源码、开发包、DKMS 状态及模块版本和 vermagic。第二个命令只检查运行中的内核和电源管理。若检查失败，先保留可用内核，查看 `journalctl -b -u dkms.service -u xiaomi-charge-load.service -u xiaomi-limit.service`。开发文件齐全时可执行 `sudo ./native/install.sh all-kernels` 批量构建和安装。内核 API 变化可能需要改动源码。Secure Boot 若因固件更新而开启，需要另行确认 DKMS 签名受信任。

### 固件

只在 TM2424 上尝试加载。1% 调节要求 EC 版本为 `1.11`、必要的 ACPI 字段和方法存在，并满足下列条件之一。

1. BIOS 为实机验证过的 `XMAPT4B0P0B0B`。
2. BIOS 版本号不同，但 DSDT 和包含 WMAA 的 SSDT 都与实测基线逐字节匹配。驱动按内容查找 SSDT，表序号改变不影响匹配。

[校验值](firmware.sha256) 来自实测机器。驱动内置这些 SHA-256 值，启动时不读取项目文件。整表中的无关字段变化也可能导致不匹配。版本与表指纹无法证明新 EC 的实际行为，升级后仍需确认停充。请勿通过替换基线或跳过检查强行启用 EC。

若 EC 不可用，驱动只尝试 WMI 预设。无法恢复的非整十目标不会被舍入，也不会被自动保存覆盖。此时恢复服务会提示失败，磁盘值不代表硬件已生效。若 WMI 查询也不兼容，模块可能无法加载。检查 `journalctl -k -b -g xiaomi_charge_wmi`，重新验证该固件后再扩展支持。

## 自动恢复

从项目根目录执行 `sudo ./native/persistence/install.sh`，无需重新编译驱动。第一次安装且没有记录时，使用当前硬件值初始化。重新安装时会恢复已有记录。

- `xiaomi-limit-save.path` 监听 BAT0 上限写入，触发服务读取硬件并原子更新 `/var/lib/xiaomi-charge-wmi/limit`。相同值不重复写盘。
- `xiaomi-limit.service` 在开机时核对上限，正常关机时再保存一次。服务会等待驱动就绪，并在恢复后回读。
- `xiaomi-limit-sleep.service` 在进入 systemd 的 sleep.target 前保存上限并暂停记录。唤醒后由 ExecStop 恢复并验证，防止固件重置值覆盖原记录。未进入睡眠时该单元通常为 inactive。

```bash
# 核对各处的上限和服务状态
./native/check.sh
journalctl -b -u xiaomi-limit.service -u xiaomi-limit-save.service -u xiaomi-limit-sleep.service

# 恢复失败时先查看日志。修复问题后，重新执行安装命令可重新启动相关单元。
sudo ./native/persistence/install.sh

# 仅卸载恢复服务，保留记录和当前硬件设置
sudo ./native/persistence/install.sh uninstall
```

仅在当前上限为 77% 时，`sudo ./native/persistence/install.sh verify` 可额外执行 76% 和 77% 的写入监听测试，并模拟一次睡眠期间的上限变化。该命令会短暂改变实际阈值，不会让电脑进入睡眠或重启。

## 验证

```bash
./native/check.sh
dkms status -m xiaomi_charge_wmi
journalctl -k -b -g 'xiaomi_charge_wmi|TM2424'
```

如果 BAT0 与 PowerDevil 读数不同，可在当前 KDE 会话中执行以下命令，再重新打开系统设置。

```bash
/usr/lib64/qt6/bin/qdbus org.kde.Solid.PowerManagement \
    /org/kde/Solid/PowerManagement org.kde.Solid.PowerManagement.reparseConfiguration
```

## 维护和卸载

DKMS 已开启自动构建。内核升级后可用 `./native/check.sh` 核对运行中的内核是否已加载模块。只想检查源码能否编译时，执行以下命令即可，不会加载模块。

```bash
make -C native W=1
make -C native clean
```

若后续内核已经提供相同的电池属性，可卸载本扩展。

```bash
sudo ./native/install.sh uninstall
```

卸载将同时移除自动恢复服务、本版本的 DKMS 模块和自动加载配置，保留固件当前上限和磁盘记录。接电与电池模式脚本可继续使用。

## 驱动接口

[驱动源码](xiaomi_charge_wmi.c) 通过 ACPI 电池钩子和 `power_supply_register_extension` 向 BAT0 提供 `POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD`。本机 WMI 设备继续由 `bitland-mifs-wmi` 管理。扩展通过内核导出的 `wmi_evaluate_method` 调用实例 0、方法 1。这是内核的旧版 GUID 接口，后续内核若调整或移除它，驱动需要相应更新。

整十档位通过 WMI 设置。设置非整十上限时，若限制已关闭，驱动先通过 WMI 启用临近的较低档位，再调用固件的 `ECWT` 写入 `HBDA`。驱动不直接访问物理内存，也不改写整个 `LONL` 状态字节。

混合模式通过 `ECRD` 读取 `LONL` 的最低位和 `HBDA` 的实际百分比。其他状态位在充电期间可能变化。WMI 的查询只能返回预设模式码，不能确认非整十上限。驱动串行执行写入和验证，最多回读四次，失败时返回错误并在必要时尝试恢复原值。
