NetShare 网络共享脚本（Windows 11 / Windows PowerShell 5.1）

启动方式
- 日常运行和复制只需 NetShare.cmd 一个文件；其中已包含完整共享逻辑，无需先手动执行 Set-ExecutionPolicy。
- 单文件直接从自身读取内置 PowerShell 代码，不生成临时 .ps1，也不依赖旁边的其他文件。
- 启动器只为本次 PowerShell 子进程指定 ExecutionPolicy Bypass，不修改当前窗口或持久执行策略。
- NetShare.cmd 的 -Up/-Down 仅使用接口索引或 GUID；按网卡名称调用请用下方的 powershell.exe 命令。
- 复制到其他目录或电脑时，只复制 NetShare.cmd 即可；NetShare.ps1、测试文件和 README 都不是日常运行依赖。
- NetShare.ps1 保留为可选的 PowerShell 对象接口；只有使用此接口时才需要同时保留 .cmd 和 .ps1。
- 内置帮助：.\NetShare.cmd 或 .\NetShare.cmd Help，无需管理员权限；不带参数默认显示帮助。

简要用法
在脚本所在目录打开管理员 Windows PowerShell：
1. .\NetShare.cmd                         查看帮助。
2. .\NetShare.cmd List                    查看网卡名称、索引、设备型号、连接状态和完整 GUID。
3. .\NetShare.cmd Enable -Up 26 -Down 19   启用共享；26、19 须替换为实际上下游接口。
4. 下游设备设置为自动获取 IPv4 地址和 DNS。
5. .\NetShare.cmd Detect                  自动找到共享下游，探测当前可响应的设备 IP。
6. .\NetShare.cmd Status                  查看当前共享状态。
7. .\NetShare.cmd Disable                 直接关闭当前共享，无需指定上下游。

系统要求与兼容性
- 已实测：本机 Windows 11 + Windows PowerShell 5.1。
- 日常使用目标：Windows 10 1607 或更新版本、Windows 11，使用系统自带的 powershell.exe。
- 按依赖推算的最低候选：Windows 8.1，额外安装 WMF 5.1 和 .NET Framework 4.5.2 或更新版本；
  尚未在 Windows 8.1 或 Windows 10 上完成实机验证，因此不承诺旧版本完全兼容。
- Windows 7 不兼容当前实现：升级 PowerShell 不会补齐脚本依赖的 NetAdapter/NetTCPIP 系统提供程序。
- 使用 Windows PowerShell 5.1；PowerShell 7 未列入本版验证范围。普通运行不需要 Pester。
- 必须保留系统 NetAdapter、NetTCPIP 模块及其 CIM/WMI 提供程序，支持 Get-NetAdapter、
  Get-NetIPAddress、Get-NetNeighbor、Get-NetIPInterface。
- 需要 Windows 内置 ICS（SharedAccess 服务与 HNetCfg.HNetShare COM 接口），且未被系统精简或策略禁用。
- Detect 通过 Add-Type 使用系统 C# 编译器和 iphlpapi.dll；需要允许脚本及 Add-Type 执行，
  受限语言模式或组织应用控制策略可能阻止此功能。
- 不需安装第三方 PowerShell 模块、Python、DHCP 服务或抓包驱动；目标设备无需安装代理。
- 共享上网需要两块独立网卡，至少一块是下游有线网卡；驱动正常，IPv4 可用。
- 当前版本面向桌面版 Windows；Windows Server/Server Core 不列为受支持平台。

支持范围
- Wi-Fi 接入互联网，再通过网口分享给下游设备。
- 网口 A 接入互联网，再通过另一个独立网口 B 分享给下游设备。
- 当前版本不提供 Wi-Fi 热点创建/启停，不承诺支持其他上下游组合。

功能
- Help：显示内置中文帮助，先介绍快速使用流程，再说明可选参数和运行要求。
- List：直接列出网卡名称、索引、驱动提供的设备说明/型号、连接状态和完整 GUID；无需管理员权限。
- Enable：调用 Windows 内置 Internet 连接共享（ICS），由系统提供 NAT、DHCP、DNS。
- Disable：直接关闭当前 ICS 共享，无需指定 Up/Down；已经关闭时重复执行也可。
- Status：显示共享配置状态、当前上下游配对、SharedAccess 服务状态，以及网卡地址和角色。
- Detect：自动识别当前 ICS 下游网口，主动探测 IPv4 网段，显示本次收到回复的 IP、MAC、延迟和确认时间，完成后退出。
- 不需要安装第三方模块；附带测试使用 Windows 自带的 Pester。

使用
1. 开始菜单搜索“Windows PowerShell”，选择“以管理员身份运行”。
2. 进入脚本所在目录，直接使用启动器：

   cd "$env:USERPROFILE\codex-artifacts\net-share"

   随时查看内置帮助：

   .\NetShare.cmd Help

3. 列出网卡名称与可用标识的对应关系：

   .\NetShare.cmd List

   输出 Name（网卡名称）、Index（索引）、Description（设备说明/型号）、LinkStatus（连接状态）、GUID（完整网卡 GUID）。
   Description 来自网卡驱动，可以辅助区分 USB 网卡和内置网卡。
   LinkStatus 常见值：Up（已连接）、Disconnected（未连接）、Disabled（已禁用）；其他状态按系统原值显示。
   Up 仅表示链路已连接，不保证已经获得 IP 地址或能够访问互联网。
   例如多个“以太网”名称不好区分时，结合设备说明和连接状态辨认接口，再把实际 Index 或 GUID 填给 -Up/-Down。
   列表保留当前可见的网卡，包括未连接、已禁用和虚拟网卡；上下游仍由用户手动指定。
   本命令无需额外参数、管道或管理员权限。查看共享状态可另行执行：

   .\NetShare.cmd Status

   建议以管理员权限运行，输出例如：
   ICS configuration: Enabled
   SharedAccess service: Running
   Share: [26] WLAN -> [19] 以太网 2

   Enabled：检测到一组完整的上游/下游 ICS 配置。
   Disabled：列出的接口均未开启 ICS。
   Incomplete：只有一侧角色，或配对数量不符合预期。
   Unknown：权限不足或无法完整读取接口共享状态，不会误报为关闭。
   SharedAccess 服务状态独立显示；配置已启用不等于已经验证下游设备能上网。
   Status -AsObject 继续返回逐网卡对象（包括 GUID），方便已有脚本读取。

4. 本机当前 Wi-Fi 索引是 26，网口索引是 19。使用短参数启用：

   .\NetShare.cmd Enable -Up 26 -Down 19

   网线连接下游设备；下游设备设置为“自动获取 IP 地址”和“自动获取 DNS”。
   ICS 通常将下游设置为 192.168.137.1/24，脚本读取实际网段，不把地址写死。
   若下游尚未获取到地址，可重新插拔网线或让下游设备续租地址。

5. 探测当前下游设备的 IP：

   .\NetShare.cmd Detect

   无需重复填写 -Down；以管理员权限读取当前 ICS 配置，自动找到唯一完整共享中的下游网口。
   共享未启用、配置不完整或无法确定唯一共享时明确报错，不凭网卡名称或固定 IP 猜测。
   扫描网口当前 IPv4 地址对应的实际网段；通常 /24 网段需要几秒钟。
   只显示本次收到同一目标 IP 的 ICMP Echo Reply 的地址，不把历史 ARP 记录当成在线设备。
   设备禁止 Ping 时可能漏报；没有回复不代表一定离线。
   如需调整每个 IP 的等待时间（默认 800 毫秒，范围 100–5000）：

   .\NetShare.cmd Detect -TimeoutMs 1200

   仍兼容显式指定网口的旧用法（通常不需要管理员权限）：

   .\NetShare.cmd Detect -Down 19

6. 直接关闭当前共享：

   .\NetShare.cmd Disable

   无需填写 -Up/-Down，也不依赖网卡名称或当前索引。未启用共享时直接成功返回。
   即使共享配对只剩一侧标记，也会清理当前开启的 ICS 标记；关闭后重新读取并验证。
   仍兼容旧的 Disable -Up ... -Down ... 用法，仅关闭指定接口。

7. 预览启用动作（不修改共享配置）：

   .\NetShare.cmd Enable -Up 26 -Down 19 -WhatIf

8. 导出本次探测结果：

   powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& '.\NetShare.ps1' Detect -AsObject | Export-Csv '.\detected.csv' -NoTypeInformation -Encoding UTF8"

   NetShare.cmd 在独立进程中执行，输出为文本。需要 PowerShell 对象管道时，在同一 PowerShell
   进程中使用可选的 NetShare.ps1 接口（与 NetShare.cmd 放在一起）；上面的命令在子进程中完成对象导出。

   原 Clients、Watch 命令和 -IntervalSeconds 参数已移除。

接口标识
- -Up：上游，也就是连接互联网的网卡；Enable 需要指定。
- -Down：下游，也就是连接待分享设备的网口；Enable 需要指定，Detect 可选。
- Disable 无需指定 -Up/-Down，自动关闭当前共享。
- NetShare.cmd 入口的接口参数仅使用索引（26）或 GUID（带或不带花括号）。
- NetShare.ps1 另支持完整名称（WLAN、以太网 2）；按名称选择时直接调用 PowerShell：

   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\NetShare.ps1 Enable -Up 'WLAN' -Down '以太网 2'

  不要把网卡名称传给 .cmd；cmd.exe 会将名称中的 & 等字符解释为命令，即使在 PowerShell 中加引号也可能被拆开。
- 纯数字优先解释为接口索引，不会在找不到索引时自动退回名称匹配。
- 如果网卡名称本身就是纯数字或 GUID，可用 name: 前缀强制按名称匹配，例如 -Down 'name:19'。
- 完整名称精确匹配，不支持通配符；多个匹配结果会报错，避免选错网卡。
- 原来的 -UpstreamAdapter / -DownstreamAdapter 作为别名继续支持。
- 索引适合临时手工输入；禁用/启用网卡后索引可能变化，持久配置建议保存接口 GUID。
- 修改网卡名称不影响按 GUID 选择；删除重建网卡、重装驱动之后应重新核对标识。

查看 GUID：

   .\NetShare.cmd List

如需在其他脚本中读取列表对象：

   .\NetShare.ps1 List -AsObject

   这类同进程调用要求当前 PowerShell 窗口允许执行 .ps1。

本机按 GUID 启用（不依赖中文名称或当前索引）：

   .\NetShare.cmd Enable -Up 'd552e4d8-220c-407c-8a1e-82e4023b5660' -Down 'aea3ddc6-f8a6-443b-beac-7dc32e55a6d0'

中文名称与编码
- 直接通过 powershell.exe 调用 .ps1 时，中文名称可以正常匹配，包含空格时加引号；.cmd 入口使用索引或 GUID。
- Windows PowerShell 5.1 读取含中文内容的 .ps1 时，建议将文件保存为 UTF-8 with BOM。
- 单文件 NetShare.cmd 使用 UTF-8 无 BOM 编码，内置 PowerShell 代码按 UTF-8 读取；编辑时保留该编码和 CRLF 换行。
- 可选的 NetShare.ps1 接口使用 UTF-8 with BOM 编码。
- 使用索引或 GUID 的调用命令可以只包含 ASCII 字符。

Detect 结果的含义
- IPAddress：本次探测中收到回复的下游 IPv4 地址，不是 DHCP 租约表。
- MACAddress：扫描后从该网口的邻居/ARP 缓存读取的 MAC；没有有效映射时显示 Unknown。
  这能辅助识别设备，但不会刷新或独立验证静态 MAC 映射。
- ResponseMs：ICMP 往返延迟，单位毫秒。
- DetectedAt：本次收到回复并记录结果的时间，不是租约开始时间，也不保证之后持续在线。
- Source：IcmpEchoReply，说明 IP 通过本次 ICMP 回复确认。
- MACSource：NeighborCache 或 Unknown，说明 MAC 的来源；后两列通过 -AsObject 读取。
- 跳过本机 IP，以及普通网段的网络地址、广播地址；IPv4 /31 按点对点地址处理。
- 明确使用所选 Down 网口的 IPv4 地址作为探测源，避免全局选路或旧的不可达记录让重复扫描跳过目标。
  多个 IPv4 网段分别使用匹配的源地址；扫描期间接口或 IPv4 配置改变会报错，需重新执行。
- 每个网段限 /22 或更小范围，每次最多 1024 个不同目标地址；超过范围会报错。
- 每批最多并发探测 32 个地址，执行一次后退出；不需要提前知道设备 IP。
- 一台设备可能同时使用多个 IP；如果多个 IP 都回复，就分别显示，不按 MAC 任意选一个。
- 禁止 ICMP 的设备可能漏报；没有结果不等于网口上没有设备。
- Detect 只确认 IP 此刻可响应，不验证设备是否已能访问互联网。
- 不清理 ARP、不读取完整 DHCP 租约、不改变共享配置，不需要修改 Linux 设备。

运行行为
- Enable、Disable 和自动识别下游的 Detect 需要管理员权限；Help、List 无需管理员权限，显式 Detect -Down 通常无需管理员权限。
- Detect 使用 Windows 默认的强主机发送行为来约束出口；如果其他 IPv4 接口开启了 WeakHostSend，
  会明确报错并停止探测，避免从错误的网口发出请求；脚本不会自动修改此设置。
- 普通权限运行 Status 时仍显示网卡，ICSRole 为 Unknown，并提示提升权限。
- 相同接口、找不到接口、上游断线会明确报错；启用时若其他接口已有 ICS 共享，也会报错。
- 已经是指定的共享配对时，Enable 不重复关闭/开启这对接口。
- Enable 不自动关闭其他接口已有的共享；无参数 Disable 则关闭当前所有已开启的 ICS 标记。
  未开启 ICS 的接口不做修改；如需只关闭指定接口，仍可使用旧的 -Up/-Down 参数。
- 启用 ICS 会让 Windows 调整下游 IPv4 配置，网口应连接待分享网络的设备或交换机。
- 切换失败时会尝试恢复所选接口原来的 ICS 标记，但不保证恢复 Windows 改动过的全部 IP、DNS 或租约。
- Disable 仅关闭共享，不承诺把网口恢复到启用之前的完整 IP 配置。
- 不自动创建开机计划任务，不修改系统范围执行策略，不停止 SharedAccess 服务。

测试
   powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Invoke-Pester .\NetShare.Tests.ps1 -EnableExit"

测试模拟 ICS 和探测外部接口，不会启停真实网卡共享，也不会发送真实探测数据包；验证网段筛选、MAC 过滤、数值排序、
幂等启用、共享冲突保护、失败恢复、恢复结果验证、状态读取失败保护、关闭验证和 WhatIf 行为，
并验证索引/GUID/中文名称选择、重名保护以及新旧参数兼容。
List 覆盖设备说明和连接状态的对象与表格输出、未连接/已禁用接口保留、索引排序及完整 GUID 显示。
状态显示也覆盖完整配对、关闭、配置不完整、无法读取四种情况。
Detect 覆盖真实子网范围、扫描上限、自身地址排除、ICMP 回复匹配、历史映射过滤、
同 MAC 多 IP、未知 MAC、下游源地址选择、无效地址排除、弱主机发送保护、地址配置变化保护、
本地 ICMP 调用故障显式报错，以及旧命令拒绝。
自动识别下游覆盖当前共享 GUID 选择、共享未启用、配置不完整、角色不唯一和读取权限不足。
无参数 Disable 覆盖当前共享关闭、重复关闭、无连接、单侧残留、WhatIf、权限不足、
读取失败时不修改配置，以及关闭失败后的恢复。
单文件分发测试只复制 NetShare.cmd 到含空格的隔离目录，从其他工作目录运行，验证帮助、参数绑定、
错误退出码，以及无需任何相邻 .ps1 文件。

参考
Windows PowerShell/WMF 版本与系统对应关系：
https://learn.microsoft.com/en-us/powershell/scripting/windows-powershell/wmf-overview
Windows 8.1 的 WMF 5.1 更新及 .NET 前置要求：
https://support.microsoft.com/en-us/topic/update-for-windows-management-framework-5-1-for-windows-8-1-and-windows-server-2012-r2-4120fd27-3163-bc51-c851-10f6e2d4bd64
ICS 控制 API：
https://learn.microsoft.com/en-us/windows/win32/api/netcon/nf-netcon-inetsharingconfiguration-enablesharing
邻居缓存定义：
https://learn.microsoft.com/en-us/powershell/module/nettcpip/get-netneighbor
指定源地址的 ICMP 探测：
https://learn.microsoft.com/en-us/windows/win32/api/icmpapi/nf-icmpapi-icmpsendecho2ex
Windows 强主机发送模型：
https://learn.microsoft.com/en-us/windows/win32/api/netioapi/nf-netioapi-getipinterfaceentry
接口索引的持久性：
https://learn.microsoft.com/en-us/windows/win32/api/netioapi/ns-netioapi-mib_if_row2
Windows PowerShell 文件编码：
https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_character_encoding?view=powershell-5.1
