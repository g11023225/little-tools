# TY1100-NX USB 显示驱动打包教程

适用环境为 Debian 12 ARM64、GNOME Wayland、带配套内核头文件的 CIX BSP。客户只需要 `output/ty1100-usb-display.deb`。本目录的源码、两个原厂包和构建工具留在开发端。

| 已匹配的样机 | USB VID:PID | 由哪个服务管理 | 显示路径 |
| --- | --- | --- | --- |
| WL-UG3501H | `17e9:4307` | `ty1100-displaylink` | 一路 USB 视频 |
| WL-UG69DH2 | `17e9:6000` | `ty1100-displaylink` | 两路 USB 视频 |
| WL-UG7702H | `090c:0770` | `ty1100-smi` | 三路 USB 视频，另一路 DP Alt 由 NX 原生驱动负责 |

表中是之前手工调试过的硬件路径。各版本实测范围见下文。DP Alt 那一路要接支持视频输出的 Type-C 口，接 USB-A 只能走 USB 视频。这个包不改 UEFI、Mali、GNOME 或 MST 配置。

> **正式版 1.0.1 固件范围**　WL-UG7702H 保留 SMI 显示服务和用户库，沿用坞内现有固件。安装包不含 SMI 固件或引导程序，也不创建 `/opt/siliconmotion` 映射。
>
> DisplayLink 设备仍使用 4 个原厂 `.spkg`。安装时已有设备或之后插入设备时，DisplayLinkManager 可能自动更新坞的固件。请保持供电和连接，等设备和画面稳定后再插拔。卸载 deb 不保证能回退设备固件。

## 客户怎么安装

把 deb 放到 NX，在文件所在目录打开终端。三种方式任选一种，推荐第一条。

```bash
sudo apt install ./ty1100-usb-display.deb
```

- 脚本可以用 `sudo apt-get install ./ty1100-usb-display.deb`。
- 已备齐依赖的离线镜像可以用 `sudo dpkg -i ./ty1100-usb-display.deb`。dpkg 不下载缺失的依赖。
- `./` 告诉 APT 读取本地文件。APT 可以从配置好的源补齐 Debian 依赖。无需额外安装参数。若 APT 提示移除原有的 `evdi-dkms` 或厂商驱动，先核对清单，避免同时运行两套驱动。

客户机要能编译外部内核模块，需要 DKMS、编译工具和对应 CIX 内核的 headers。只在安装或维护内核时编译 `evdi.ko`，插拔不会触发编译。构建用户库用的 `libdrm-dev`、`debhelper` 和两份厂商安装包均无需交给客户。

首次验证一套 BSP 时，开发者可以先检查下列文件。若缺失，从生成这套 Image 的同一次 BSP 构建取回 headers。Debian 通用内核的 headers 无法替代。

```bash
uname -r
ls -l "/lib/modules/$(uname -r)/build"
ls "/lib/modules/$(uname -r)/build/Makefile"
```

## 一、在开发机上准备输入

以下所有构建命令都在 **Debian 12 ARM64** 中以普通用户执行。最简单的方法是用一台独立的 ARM64 开发板。也可以在 x86 主机用 QEMU 运行 Debian 12 ARM64 虚拟机，把整个 `usb-display/` 复制进去。本次用 QEMU 和 Q4 根文件系统的独立副本构建，不要直接在 BSP 原始根文件系统里安装打包工具。

```bash
cd usb-display
dpkg --print-architecture      # arm64
sudo apt update
sudo apt install build-essential debhelper dh-dkms libdrm-dev pkg-config unzip libusb-1.0-0 libuuid1
dpkg-checkbuilddeps            # 无输出表示构建依赖齐全
(cd vendor && sha256sum -c SHA256SUMS)
```

`vendor/` 中保留两个原包。校验值见 [SHA256SUMS](vendor/SHA256SUMS)，升级输入时同时审查版本、文件布局和许可。

| 输入 | 提取的文件 | 构建端编译 | NX 安装时编译 |
| --- | --- | --- | --- |
| DisplayLink 6.4.0-22 | ARM64 DisplayLinkManager、4 个原厂 `.spkg` 文件 | libevdi 1.15.1 | 共用的 evdi 1.15.1 |
| Silicon Motion 4.7.1.0 | ARM64 SMIUSBDisplayManager、原厂 libusb | libevdi 1.14.16 | 复用同一份 evdi |

两套用户库的文件名都叫 `libevdi.so.1`，因此各自放进独立目录。两个模块的注册名都叫 `evdi`，只交付一份模块源码。换 BSP 时可用该 BSP 的工具和配置生成模块，避免把某一台 NX 的预编译 ko 发给所有客户。

## 二、先手动生成一次 deb

从 `usb-display/` 执行标准 Debian 命令。上一级目录需要可写权限。

```bash
dpkg-buildpackage -us -uc -b
version=$(dpkg-parsechangelog -S Version)
mkdir -p output
install -m 0644 "../ty1100-usb-display_${version}_arm64.deb" output/ty1100-usb-display.deb
```

`-b` 只构建二进制包，`-us -uc` 跳过源码及变更文件签名。首版标准产物是 `../ty1100-usb-display_1.0.0_arm64.deb`。最后一步用固定文件名复制给客户，包内的版本和架构仍保留。下次修改交付内容时更新 [debian/changelog](debian/changelog) 顶部的版本，APT 据此判断升级。

平时直接运行 [build.sh](build.sh) 即可。它检查架构，再执行上面的构建和复制步骤。

```bash
./build.sh
```

## 三、顺着构建日志审阅代码

1. [debian/control](debian/control) 声明包名、架构和依赖。`Build-Depends` 给构建机使用。`Depends` 给客户机使用，其中 `${misc:Depends}` 包含 dh-dkms 生成的 DKMS 依赖，`${shlibs:Depends}` 来自程序需要的系统动态库。
2. [debian/rules](debian/rules) 通过 `dh $@ --with dkms` 调用 Debian 标准流程。清理阶段按 [debian/clean](debian/clean) 删除上次的 `build/`。编译阶段执行 [debian/prepare](debian/prepare)，校验原包，使用 `--noexec` 解包，分别解开两份 `evdi.tar.gz`。SMI 的管理程序在压缩包里缺少执行位，解包后补成 0755。
3. 两条 `make -C .../src/library` 各生成一套 ARM64 库。原厂管理程序和 SMI 的 libusb 直接复制，跳过二进制剥离。这里没有编译内核模块，也没有运行厂商安装器。
4. [debian/install](debian/install) 每行左侧为来源，右侧为安装目录。先装入暂存目录 `debian/ty1100-usb-display/`。其中 `usr/lib/ty1100-usb-display/{displaylink,smi}/` 各放一套程序和库，`usr/src/evdi-1.15.1/` 放模块源码。`evdi_drm_drv.h` 第 42 行直接引用 `tests/evdi_test.h`，打包时要保留这个子目录里的头文件。
5. [debian/dkms](debian/dkms) 指向原包的 `dkms.conf`。dh-dkms 把它放到模块源码旁，并在 [postinst](debian/postinst) 和 [prerm](debian/prerm) 的 `#DEBHELPER#` 处插入安装与移除代码。原厂 `AUTOINSTALL=yes` 保留，构建命令指定 `DKMS_BUILD=1`。
6. `dh_builddeb` 将暂存目录打成 deb。包里还保留了原厂许可，见安装后的 `/usr/share/doc/ty1100-usb-display/`。

可以直接检查最终结果，特别是自动生成的脚本。

```bash
deb=output/ty1100-usb-display.deb
dpkg-deb -I "$deb"
dpkg-deb -c "$deb" | grep -E 'Manager|\.(spkg|bin)$|libevdi|libusb|dkms.conf|service|rules|\.ko$'
control_dir=$(mktemp -d)
dpkg-deb -e "$deb" "$control_dir"
cat "$control_dir/postinst" "$control_dir/prerm"
```

固件清单应只有 DisplayLink 目录下的 4 个 `.spkg`，没有 SMI 的 `.bin`。检查两份 Manager 权限都是 `rwxr-xr-x`、只有一个 `dkms.conf`、没有预编译的 `.ko`。在成品 `postinst` 搜索 `common.postinst`，即可看到 Debian 何时开始编译模块。

## 四、安装后是谁执行 modprobe

```text
安装 deb ──► postinst ──► DKMS 根据目标内核 headers 编译并安装 evdi.ko
                            │
插入设备或带设备开机          │  插拔时直接用已安装的模块
         │                  │
         ▼                  ▼
udev 根据 VID:PID 选择服务 ──► systemd 执行 modprobe evdi
                               │
                               ├─ DisplayLinkManager → UG3501H / UG69DH2
                               └─ SMIUSBDisplayManager → UG7702H
```

- 模块负责向桌面提供虚拟显示输出。设备 ID 写在 [udev 规则](udev/90-ty1100-usb-display.rules) 中，匹配整个 USB 设备，排除音频、HID 等子接口。匹配后通过 `SYSTEMD_WANTS` 请求对应服务。
- [DisplayLink 服务](systemd/ty1100-displaylink.service) 和 [SMI 服务](systemd/ty1100-smi.service) 都在 `ExecStartPre` 执行 `modprobe evdi`。kmod 会按依赖加载 `drm_ttm_helper` 等模块。此前用 `insmod ./evdi.ko` 时需要手工处理依赖。原厂 `evdi_params.c` 中 `initial_device_count` 默认就是 0。
- `ExecStart` 直接启动原厂管理程序。每个服务用自己的 `LD_LIBRARY_PATH`，避免把两个同名库装进全局搜索路径。服务文件持久安装，`systemctl is-enabled` 输出 `static` 属于预期，无需手工 enable。最后一个匹配设备拔出后由 `StopWhenUnneeded=yes` 请求停止服务，不强制卸载正在使用的模块。
- 若安装时已经插着设备，原来的设备可能早已处于 active。根据 [systemd.device](https://manpages.debian.org/bookworm/systemd/systemd.device.5.en.html)，此时新加的依赖可能不会触发启动。因此 `postinst` 在 DKMS 完成后重载规则，针对已插入的匹配设备补发一次 change，显式启动服务。Debian 12 的 `deb-systemd-invoke start` 跳过静态服务，这里使用 `systemctl start`。
- 卸载时 [debian/prerm](debian/prerm) 先停两项服务，再由 dh-dkms 生成的代码注销本包的 EVDI。这样无需常驻监控脚本。

### 1.0.1 热插拔修复

以下记录中的测试包 1.0.1、1.0.2、1.0.3 是开发时的阶段版本。正式版 1.0.1 基于 1.0.0，包含热插拔修复和 DisplayLink 固件。早期同号测试包缺少 DisplayLink 固件，可通过下方文件清单区分。

在 NX 的 Debian 12 上实测，SMI 设备插入时先产生 `add`，再产生 `bind`。1.0.0 仅处理 `add` 和 `change`，导致 `bind` 后设备失去当前的 systemd 标签和 `SYSTEMD_WANTS`，服务随即被停止。1.0.1 在 `bind` 时也设置这两项，保留拔出后的自动停服机制。

验收时先运行 `udevadm monitor --udev --property --subsystem-match=usb` 再插拔。在 `DEVTYPE=usb_device` 的目标设备上核对 `add` 和 `bind` 两次输出，都应有 `CURRENT_TAGS=:systemd:` 和对应服务的 `SYSTEMD_WANTS`。仅补发 `change` 无法验证热插拔。

2026-12-22 在 TY1100-NX、内核 `6.6.89-cix-build-generic`、SMI `090c:0770` 上复测。1.0.0 的 add（7859）有服务依赖，bind（7872）丢失。升级到测试包 1.0.1 后同口重新插入，add（8020）和 bind（8033）均保留依赖和当前标签，SMI 服务自动启动，两路 2560×1440@60 Hz 均出画。未覆盖 DisplayLink 和冷启动。

另有独立现象：两个版本拔出时都曾记录 SMI 管理进程 `status=11/SEGV`。本次重插后能恢复，退出异常原因仍需厂商程序的崩溃栈确认。

### DisplayLink 固件与 WL-UG69DH2 初始化

原厂 6.4.0-22 的 `displaylink-installer.sh` 使用 `install -m 0644 ./*.spkg "$COREDIR"`。本包的 [debian/install](debian/install) 将这些文件放到 [DisplayLink 服务](systemd/ty1100-displaylink.service) 的工作目录，由原厂 Manager 选择使用。更换厂商包版本时，应重新核对文件清单和许可。

2026-12-22 在 NX 上用 WL-UG69DH2（`17e9:6000`）对照。测试包 1.0.1 的 DisplayLink 服务持续运行，但两个 EVDI 输出均为 disconnected，EDID 为 0 字节。重启服务和单独换用原厂 libusb 均未恢复。恢复系统库、补入 4 个固件文件并重启服务后，观察到 Manager 读取文件，USB 重新枚举，两路 EDID 均变为 256 字节，实屏亮起。前后 `bcdDevice` 都是 `4314`，无法据此判断是否永久写入了新固件。

升级后用以下命令区分包内文件和手工复制的残留。正式版 1.0.1 应列出 4 个文件，`dpkg -V` 正常时没有输出。再核对服务、屏幕连接状态和实际画面。

```bash
dpkg-query -W ty1100-usb-display
dpkg-query -L ty1100-usb-display | grep '\.spkg$'
sudo dpkg -V ty1100-usb-display
grep -H . /sys/class/drm/card*-DVI-*/status
wc -c /sys/class/drm/card*-DVI-*/edid
```

### WL-UG7702H 保留设备现有固件

WL-UG7702H 在原有固件上已能显示。测试包 1.0.3 的固件升级测试出现反复断连，且设备固件版本未变，详见下方记录。因此正式版 1.0.1 只从 SMI 原包中交付管理程序、运行库和许可文件。构建机解包后仍可看到 `build/smi/*.bin`，以便核对原包。不要手动将这些文件复制到目标机。

在新系统或由正式版 1.0.0 升级的系统上验收。下列第一条命令应只列出 4 个 DisplayLink 文件，第二条应无输出。若仍有残留，先用 `dpkg -S 文件路径` 核查归属。

```bash
dpkg-query -L ty1100-usb-display | grep -E '\.(spkg|bin)$'
find /usr/lib/ty1100-usb-display/smi -name '*.bin'
```

### 测试包 1.0.3 历史验证记录

2026-12-22 在 TY1100-NX（内核 `6.6.89-cix-build-generic`）上从测试包 1.0.2 升级到测试包 1.0.3，DKMS 安装成功，已连接的 UG69DH2 两个 EVDI 输出均为 connected、enabled。换接 UG7702H 后，GNOME 报告 DP-4 为 1920×1080@60 Hz、DVI-I-2 为 2560×1440@60 Hz，处于扩展模式。此接法只覆盖一路 EVDI。首次接入期间监控 SMI 工作目录未观察到读取 `.bin`，尚未验证固件更新或缺固件设备的恢复。

同日保持 WL-UG7702H 连接重启 NX。重启前后现场均确认两屏亮起，窗口可跨屏拖动。系统于 15:39:07 启动，15:39:10 自动启动 `ty1100-smi.service`，检查时 `NRestarts=0`。GNOME 仍为扩展模式，DP-4 和 EVDI 的分辨率、刷新率不变。EVDI 接口名从 DVI-I-2 变为 DVI-I-1，逻辑左右顺序也发生了变化。验收时应核对实际屏幕位置，避免写死接口编号。这次验证覆盖带坞重启，未测试断电冷启动。

#### WL-UG7702H 固件升级验证（2026-12-22，未通过）

在上述 NX 上，测试包 1.0.3 安装的 6 个文件与原包校验值一致。执行以下只读查询，关注 `Device[0] FW`。本机管理程序自报的 `Host SMI Driver` 为 4.3.4.0，与原厂发行包版本 4.7.1.0、设备固件版本分别记录。

```bash
cd /usr/lib/ty1100-usb-display/smi
LD_LIBRARY_PATH="$PWD" ./SMIUSBDisplayManager --version
```

默认布局下查询设备得到 4.3.3.0，查询主机固件提示找不到文件。仅在查询进程的独立挂载命名空间中将 SMI 目录映射到原厂路径 `/opt/siliconmotion`，读到 `HOST FW` 为 4.7.7.0。

临时让运行中的服务使用原厂路径并重启服务后，监控看到 Manager 打开两个 Bootloader、`firmware0.bin` 和 `USBDisplay770.bin`。服务进程三次以状态 1 退出，USB 设备于 15:42:15、15:42:29、15:42:43 断开后重新枚举。移除临时映射后服务稳定，两路输出恢复启用，设备版本再次读为 4.3.3.0。未确认失败发生在哪个刷写步骤。不要把该映射作为安装步骤，需先由厂商确认此硬件批次支持的升级路径及失败日志。

#### 为什么要区分 ARM64 与 x86-64 的升级路径

2026-12-22 从 [Wavlink WL-UG7702H 下载页](https://www.wavlink.com/en_us/drivers/download/2bb0b37bc0d9.html) 获取的 Linux 压缩包内，SMI 4.7.1.0 ZIP 与本工程 `vendor/` 中的文件逐字节相同。[Silicon Motion 的 SM77x 发行说明](https://www.siliconmotion.com/downloads/Release%20Notes/SiliconMotion%20USB%20Graphics%20Software%20for%20Ubuntu%20release%20note%20for%20SM77x.txt) 将 4.7.1.0 驱动与 4.7.7.0 固件配套，列出的支持架构只有 x86-64。

| 原厂包内的文件 | 核对结果 |
| --- | --- |
| `x64/SMIUSBDisplayManager` | 4.7.1.0。对照 `SMIDisplay770Class::checkAndUpdateFw`，设备版本低于中间版时先选中间版，达到中间版后才比较目标版 |
| `aarch64/SMIUSBDisplayManager` | 4.3.4.0。板端程序与该文件的 SHA-256 一致。检查同名函数和文件名未发现上述中间版选择逻辑，现场也未观察到打开 `USBDisplay770_mid.bin` |
| `USBDisplay770_mid.bin` 和 `USBDisplay770.bin` | 文件尾部版本字段分别是 4.6.7.0 和 4.7.7.0 |

在开发机已解包的 `build/smi` 下可只读复查，无需接入设备。

```bash
for arch in aarch64 x64; do
    echo "$arch"
    strings "$arch/SMIUSBDisplayManager" | grep -E 'USBDisplay770(_mid)?\.bin|^4\.[0-9]+\.[0-9]+\.[0-9]+$'
done
for fw in USBDisplay770_mid.bin USBDisplay770.bin; do
    echo "$fw"
    tail -c 128 "$fw" | strings | grep -o 'Version:v [0-9.]*'
done
```

**判断边界**　样机 4.3.3.0 低于中间版。ARM64 缺少对应分支是直接使用主固件后未升级的首要疑点。进程退出码 1 有多个来源，无法确认设备在哪一步拒绝或回退。需要厂商的升级状态日志或在受支持的 x86-64 环境中对照回读。不要改名替换固件、强制写入引导程序或在 NX 上自动重复尝试。

## 五、在 NX 上验收

在安装或维护驱动前保存桌面工作，尽量保留原生视频口或 SSH。先结束以前手工启动的同类管理程序，避免争用。每次测试一款设备。

```bash
dkms status -m evdi
modinfo -n evdi
modinfo -F vermagic evdi
modprobe --show-depends evdi
```

`dkms status` 应包含运行内核和 `installed`。若只显示 `added`，先看安装输出和 `/lib/modules/$(uname -r)/build`。Debian 的 `/usr/lib/dkms/common.postinst` 遇到缺失 headers 可能直接跳过编译。若编译报错，检查 `/var/lib/dkms/evdi/1.15.1/build/make.log`。

插入适配器并连接屏幕后，用下列命令核对。只接一家设备时，另一家服务应保持未运行。没有匹配的 USB 设备时不要求 evdi 已加载。

```bash
lsusb
lsmod | grep evdi
systemctl is-active ty1100-displaylink.service
systemctl is-active ty1100-smi.service
journalctl -b -u ty1100-displaylink -u ty1100-smi --no-pager -n 50
```

先测安装前已接入，再测拔出、重新插入、带设备重启。进入 GNOME 的显示设置选扩展，逐屏拖动窗口，确认所有屏幕能独立刷新。UG7702H 若只有原生口黑屏，单独检查 Type-C 的 DP Alt 链路、HDMI 线和屏幕输入源。

卸载会中断 USB 屏幕，建议从 SSH 或原生屏操作。

```bash
sudo apt purge ty1100-usb-display
dkms status
```

检查 EVDI 1.15.1 的注册已移除。当前内核里仍可能保留已经加载的模块，重启后消失。

## 六、更换 BSP 时的边界

**不同客户首次安装**时，只要每台设备上的内核、模块和 headers 配套，DKMS 就能针对各自的配置尝试编译。新内核若改变了驱动接口，还需实测兼容性。启用强制签名的内核还需信任模块签名密钥。

**一台设备原地升级**时，先核对 `uname -r`。内核 release 改变时由标准 DKMS 钩子处理，升级后验证新内核对应的 `dkms status`。如果只手工替换 Image 和模块，可能绕过这些钩子。

尤其注意，同名内核也可能改变 ABI。Debian 12 的 `/usr/sbin/dkms` 根据模块名、版本、内核 release 和架构判断是否已安装，无法仅凭 release 发现配置变化。优先为不兼容的 BSP 使用不同的内核 release。若必须沿用同名内核，在维护窗口更新完整配套的 Image、模块和 headers 后，指定该 release 强制重建 EVDI。下面假定新旧内核同名。

```bash
K=$(uname -r)
sudo dkms build --force -m evdi -v 1.15.1 -k "$K"
sudo dkms install --force -m evdi -v 1.15.1 -k "$K"
dkms status -m evdi
```

确认每步成功后重启，再检查模块和屏幕。磁盘上的新模块不会自动替换内存中的旧模块。以上命令只处理目标内核的 EVDI，不批量重建其他模块。

## 七、首版验证记录

版本 `1.0.0`，架构 `arm64`，交付文件名 `ty1100-usb-display.deb`。本次在 x86 主机上通过 QEMU 运行独立的 Debian 12 ARM64 用户空间，把测试内核版本设为 `6.6.89-cix-build-generic`。两个环境分别使用配套的 CIX 模块和 headers。

| 核对项 | 结果 |
| --- | --- |
| 一键构建和普通用户手动构建 | 两次 deb 的 SHA-256 一致 |
| 原厂文件 | 两个 Manager 和 SMI 私有 libusb 与原包逐字节相同，厂商许可已保留 |
| 用户态依赖 | `ldd -r` 未发现缺库或未解析的符号。两份服务通过 `systemd-analyze verify` |
| 设备匹配 | 用 `udevadm test` 模拟 add 和 change，三组目标 ID 选中预期服务，三组对照 ID 均未触发。用替身命令检查已插入设备的 postinst 分支 |
| 同名内核原地更新 | 在独立 DKMS 环境用上游源码切换 headers 和内核模块后，强制重建和安装成功。依赖顺序为 `ttm → drm_ttm_helper → evdi` |
| Q4 内核 `6.6.89-g1dd1ebe4f55b-4` | 在三个独立副本分别用 apt、apt-get 和 dpkg -i 安装。均未下载额外依赖，DKMS 成功编译并安装模块 |
| 旧内核包 `6.6.89-g29ad5f6790e8-14` | 同一份 deb 用 dpkg -i 安装成功。两套 headers 中的 `CONFIG_SUSPEND` 分别为关闭和开启 |
| 卸载 | 执行 `apt purge ty1100-usb-display` 后验证 DKMS 注册、evdi.ko、模块源码、管理程序、服务和 udev 规则均已移除 |

本次安装得到的关键输出如下。

```text
evdi/1.15.1, 6.6.89-cix-build-generic, aarch64: installed
/lib/modules/6.6.89-cix-build-generic/updates/dkms/evdi.ko
```

两套内核配置使用相同的 Debian 用户空间，替换了内核模块和 headers。QEMU 未启动 CIX 内核，未实际加载模块。客户交付前仍需在 NX 上用成品包验证三款设备的亮屏、跨屏拖动、拔插、带设备重启及服务自动停止。混插不同品牌设备未验证。
