@echo off
setlocal
rem Standalone tool. Use adapter indices or GUIDs at the cmd entry point.
set "NETSHARE_SELF=%~f0"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $text=[IO.File]::ReadAllText($env:NETSHARE_SELF,[Text.Encoding]::UTF8); $payload=$text.Split(@([Environment]::NewLine+'#==NETSHARE_POWERSHELL=='+[Environment]::NewLine),2,[StringSplitOptions]::None)[1]; & ([scriptblock]::Create($payload)) %*"
exit /b %errorlevel%
#==NETSHARE_POWERSHELL==
#requires -Version 5.1
<#
.SYNOPSIS
Share Wi-Fi or Ethernet to a wired network using Windows ICS.
.EXAMPLE
.\NetShare.cmd Help
.EXAMPLE
.\NetShare.cmd List
.EXAMPLE
.\NetShare.cmd Enable -Up 26 -Down 19
.EXAMPLE
.\NetShare.cmd Detect
.EXAMPLE
.\NetShare.cmd Disable
.PARAMETER Down
Downstream interface selector. Detect automatically uses the current ICS private
interface when this parameter is omitted; automatic selection requires elevation.
.NOTES
Supported scenarios: Wi-Fi to Ethernet, and Ethernet to another Ethernet adapter.
This script does not create or manage Wi-Fi hotspots.
Detect reports IPv4 addresses that reply to ICMP during this scan. MACs come from
the neighbor cache. Devices that block ICMP can be missed.
Enable/Disable, automatic Detect and full ICS status require an elevated Windows
PowerShell session. Explicit Detect -Down remains available without elevation.
At the cmd entry point, Up/Down accept an interface index or interface GUID.
Disable without Up/Down turns off the current ICS sharing flags.
Use NetShare.cmd to run without manually setting the process execution policy.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Position = 0)]
    [ValidateSet('Help', 'List', 'Status', 'Enable', 'Disable', 'Detect')]
    [string]$Action = 'Help',
    [Alias('UpstreamAdapter')][string]$Up,
    [Alias('DownstreamAdapter')][string]$Down,
    [ValidateRange(100, 5000)][int]$TimeoutMs = 800,
    [switch]$AsObject
)

function ConvertTo-IPv4Number {
    param([Parameter(Mandatory = $true)][string]$IPAddress)
    $ip = [System.Net.IPAddress]::Parse($IPAddress)
    if ($ip.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "Not an IPv4 address: $IPAddress"
    }
    $b = $ip.GetAddressBytes()
    return ([uint64]$b[0] * 16777216 + [uint64]$b[1] * 65536 + [uint64]$b[2] * 256 + $b[3])
}

function Select-IcsClients {
    param(
        [AllowEmptyCollection()][object[]]$Neighbors = @(),
        [AllowEmptyCollection()][object[]]$Addresses = @()
    )
    $ranges = @(foreach ($a in $Addresses) {
        $number = ConvertTo-IPv4Number $a.IPAddress
        $size = [uint64][Math]::Pow(2, 32 - [int]$a.PrefixLength)
        $network = [uint64]([Math]::Floor($number / $size) * $size)
        [pscustomobject]@{Network=$network; Broadcast=$network+$size-1; Prefix=[int]$a.PrefixLength}
    })
    $own = @($Addresses | ForEach-Object { $_.IPAddress })
    $snapshot = (Get-Date).ToString('o')
    $rows = foreach ($n in $Neighbors) {
        $mac = ([string]$n.LinkLayerAddress).Replace(':', '-').ToUpperInvariant()
        if ($mac -notmatch '^([0-9A-F]{2}-){5}[0-9A-F]{2}$') { continue }
        if ($mac -eq '00-00-00-00-00-00' -or ([Convert]::ToInt32($mac.Substring(0,2),16) -band 1)) { continue }
        if ($n.IPAddress -in $own -or [string]$n.State -eq 'Incomplete') { continue }
        try { $number = ConvertTo-IPv4Number $n.IPAddress } catch { continue }
        $inSubnet = @($ranges | Where-Object {
            $number -ge $_.Network -and $number -le $_.Broadcast -and
            ($_.Prefix -ge 31 -or ($number -ne $_.Network -and $number -ne $_.Broadcast))
        }).Count -gt 0
        if (-not $inSubnet) { continue }
        [pscustomobject]@{
            IPAddress = [string]$n.IPAddress
            MACAddress = $mac
            NeighborState = [string]$n.State
            Online = $(if ([string]$n.State -eq 'Reachable') {'RecentlyReachable'} else {'Unknown'})
            Source = 'NeighborCache'
            SnapshotAt = $snapshot
        }
    }
    $rows | Sort-Object { ConvertTo-IPv4Number $_.IPAddress } -Unique
}

function Get-IcsConnections {
    $manager = New-Object -ComObject HNetCfg.HNetShare -ErrorAction Stop
    # Invoke explicitly: property access can silently return null on access denial.
    $connections = @($manager.EnumEveryConnection())
    foreach ($connection in $connections) {
        $props = $manager.NetConnectionProps($connection)
        [pscustomobject]@{
            Name = [string]$props.Name
            Id = ([guid]$props.Guid).ToString('D')
            Configuration = $manager.INetSharingConfigurationForINetConnection($connection)
        }
    }
}

function Read-IcsSharingState {
    param([Parameter(Mandatory = $true)][object]$Connection)
    # PowerShell can turn a failing COM/property getter into null. Never coerce
    # an unreadable flag to false, especially while preparing a state change.
    $enabled = $Connection.Configuration.SharingEnabled
    if ($enabled -isnot [bool]) { throw "Cannot read the ICS sharing flag for '$($Connection.Name)'." }
    $role = $null
    if ($enabled) {
        $rawRole = $Connection.Configuration.SharingConnectionType
        if ($null -eq $rawRole -or $rawRole -notin @(0,1)) {
            throw "Cannot read a valid ICS sharing role for '$($Connection.Name)'."
        }
        $role = [int]$rawRole
    }
    [pscustomobject]@{Connection=$Connection; Enabled=$enabled; Role=$role}
}

function Set-IcsPair {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory = $true)][object[]]$Connections,
        [Parameter(Mandatory = $true)][string]$UpstreamId,
        [Parameter(Mandatory = $true)][string]$DownstreamId,
        [ValidateSet('Enable','Disable')][string]$Mode = 'Enable'
    )
    if ($UpstreamId -eq $DownstreamId) { throw 'Upstream and downstream must be different adapters.' }
    $up = @($Connections | Where-Object { $_.Id -eq $UpstreamId })
    $down = @($Connections | Where-Object { $_.Id -eq $DownstreamId })
    if ($up.Count -ne 1 -or $down.Count -ne 1) { throw 'The selected adapters are not available in the ICS connection list.' }
    $up = $up[0]; $down = $down[0]
    $states = @(foreach ($c in $Connections) { Read-IcsSharingState $c })
    $upState = $states | Where-Object { $_.Connection.Id -eq $UpstreamId }
    $downState = $states | Where-Object { $_.Connection.Id -eq $DownstreamId }
    if ($Mode -eq 'Enable') {
        $conflicts = @($states | Where-Object {
            $_.Connection.Id -notin @($UpstreamId,$DownstreamId) -and $_.Enabled
        })
        if ($conflicts.Count) {
            $names = @($conflicts | ForEach-Object { $_.Connection.Name })
            throw ('Another ICS connection is enabled: ' + ($names -join ', ') + '. Disable that share explicitly before switching.')
        }
        if ($upState.Enabled -and $downState.Enabled -and $upState.Role -eq 0 -and $downState.Role -eq 1) {
            return
        }
    }
    if (-not $PSCmdlet.ShouldProcess("$($up.Name) -> $($down.Name)", "$Mode Internet Connection Sharing")) { return }
    $saved = @($upState,$downState)
    try {
        foreach ($c in @($down,$up)) {
            if ((Read-IcsSharingState $c).Enabled) { $null = $c.Configuration.DisableSharing() }
        }
        if ((Read-IcsSharingState $up).Enabled -or (Read-IcsSharingState $down).Enabled) {
            throw 'Windows did not disable sharing on both selected adapters.'
        }
        if ($Mode -eq 'Enable') {
            $null = $up.Configuration.EnableSharing(0)
            $null = $down.Configuration.EnableSharing(1)
            $upNow = Read-IcsSharingState $up
            $downNow = Read-IcsSharingState $down
            if (-not $upNow.Enabled -or -not $downNow.Enabled -or $upNow.Role -ne 0 -or $downNow.Role -ne 1) {
                throw 'Windows did not retain the requested ICS configuration.'
            }
        }
    } catch {
        $originalError = $_.Exception.Message
        $rollbackErrors = @()
        foreach ($c in @($down,$up)) {
            try { if ((Read-IcsSharingState $c).Enabled) { $null = $c.Configuration.DisableSharing() } }
            catch { $rollbackErrors += $_.Exception.Message }
        }
        foreach ($s in @($saved | Where-Object Enabled | Sort-Object Role)) {
            try { $null = $s.Connection.Configuration.EnableSharing($s.Role) }
            catch { $rollbackErrors += $_.Exception.Message }
        }
        foreach ($s in $saved) {
            try {
                $restored = Read-IcsSharingState $s.Connection
                if ($restored.Enabled -ne $s.Enabled -or ($s.Enabled -and $restored.Role -ne $s.Role)) {
                    throw "Restored ICS state does not match the snapshot for '$($s.Connection.Name)'."
                }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        if ($rollbackErrors.Count) {
            throw "ICS change failed: $originalError. Restoring previous ICS flags also failed: $($rollbackErrors -join '; '). Check adapters manually."
        }
        throw "ICS change failed: $originalError. Previous ICS sharing flags were restored; verify downstream IP settings."
    }
}

function Disable-IcsSharing {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param([AllowEmptyCollection()][object[]]$Connections = @())

    $states = @(foreach ($connection in $Connections) { Read-IcsSharingState $connection })
    $enabled = @($states | Where-Object Enabled)
    if (-not $enabled.Count) { return $true }
    $names = @($enabled | ForEach-Object { $_.Connection.Name }) -join ', '
    if (-not $PSCmdlet.ShouldProcess($names, 'Disable current Internet Connection Sharing')) { return $false }
    try {
        foreach ($state in @($enabled | Sort-Object Role -Descending)) {
            $null = $state.Connection.Configuration.DisableSharing()
        }
        foreach ($state in $states) {
            if ((Read-IcsSharingState $state.Connection).Enabled) {
                throw "Windows did not disable sharing on '$($state.Connection.Name)'."
            }
        }
    } catch {
        $originalError = $_.Exception.Message
        $rollbackErrors = @()
        foreach ($state in @($enabled | Sort-Object Role -Descending)) {
            try {
                if ((Read-IcsSharingState $state.Connection).Enabled) {
                    $null = $state.Connection.Configuration.DisableSharing()
                }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        foreach ($state in @($enabled | Sort-Object Role)) {
            try { $null = $state.Connection.Configuration.EnableSharing($state.Role) }
            catch { $rollbackErrors += $_.Exception.Message }
        }
        foreach ($state in $states) {
            try {
                $restored = Read-IcsSharingState $state.Connection
                if ($restored.Enabled -ne $state.Enabled -or ($state.Enabled -and $restored.Role -ne $state.Role)) {
                    throw "Restored ICS state does not match the snapshot for '$($state.Connection.Name)'."
                }
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        if ($rollbackErrors.Count) {
            throw "ICS change failed: $originalError. Restoring previous ICS flags also failed: $($rollbackErrors -join '; '). Check adapters manually."
        }
        throw "ICS change failed: $originalError. Previous ICS sharing flags were restored; verify downstream IP settings."
    }
    return $true
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-SelectedNetAdapter {
    param([string]$Selector)
    if ([string]::IsNullOrWhiteSpace($Selector)) {
        throw 'Specify an adapter index, GUID or exact name. Use List to list adapters.'
    }
    $adapters = @(Get-NetAdapter -ErrorAction Stop)
    $guid = [guid]::Empty
    if ($Selector.StartsWith('name:', [StringComparison]::OrdinalIgnoreCase)) {
        $name = $Selector.Substring(5)
        $found = @($adapters | Where-Object { $_.Name -eq $name })
    } elseif ($Selector -match '^[0-9]+$') {
        [uint32]$index = 0
        if (-not [uint32]::TryParse($Selector, [ref]$index) -or $index -eq 0) {
            throw "Invalid interface index: '$Selector'."
        }
        $found = @($adapters | Where-Object { $_.ifIndex -eq $index })
    } elseif ([guid]::TryParse($Selector, [ref]$guid)) {
        $found = @($adapters | Where-Object { [guid]$_.InterfaceGuid -eq $guid })
    } else {
        $found = @($adapters | Where-Object { $_.Name -eq $Selector })
    }
    if ($found.Count -ne 1) {
        throw "Adapter selector '$Selector' matched $($found.Count) adapters; exactly one is required. Use List to list identifiers."
    }
    return $found[0]
}

function Get-IcsAdapterStatus {
    $sharing = @()
    $available = $false
    if (Test-IsAdministrator) {
        try { $sharing = @(Get-IcsConnections); $available = $true }
        catch { Write-Warning "ICS status unavailable: $($_.Exception.Message)" }
    } else {
        Write-Warning 'Run Windows PowerShell as Administrator to read full ICS status. List and explicit Detect -Down remain available.'
    }
    foreach ($adapter in @(Get-NetAdapter -ErrorAction Stop | Sort-Object ifIndex)) {
        $id = ([guid]$adapter.InterfaceGuid).ToString('D')
        $connection = @($sharing | Where-Object { $_.Id -eq $id })
        $role = 'Unknown'
        if ($available) {
            $role = 'NotExposed'
            if ($connection.Count -eq 1) {
                $role = 'Off'
                $state = Read-IcsSharingState $connection[0]
                if ($state.Enabled) {
                    $role = $(if ($state.Role -eq 0) {'Public/Upstream'} else {'Private/Downstream'})
                }
            }
        }
        $ip = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue)
        [pscustomobject]@{
            InterfaceIndex=$adapter.ifIndex
            InterfaceGuid=$id
            Name=$adapter.Name
            LinkStatus=[string]$adapter.Status
            IPv4=($ip | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join ', '
            ICSRole=$role
        }
    }
}

function Get-IcsDownstreamAdapter {
    if (-not (Test-IsAdministrator)) {
        throw 'Run Windows PowerShell as Administrator to automatically select the ICS downstream adapter for Detect.'
    }
    $states = @(foreach ($connection in @(Get-IcsConnections)) { Read-IcsSharingState $connection })
    $public = @($states | Where-Object { $_.Enabled -and $_.Role -eq 0 })
    $private = @($states | Where-Object { $_.Enabled -and $_.Role -eq 1 })
    if ($public.Count -eq 0 -and $private.Count -eq 0) {
        throw 'No ICS share is enabled. Enable sharing first, or inspect the configuration with Status.'
    }
    if ($public.Count -ne 1 -or $private.Count -ne 1) {
        throw 'Cannot determine a unique complete ICS share. Inspect the configuration with Status.'
    }
    Get-SelectedNetAdapter -Selector $private[0].Connection.Id
}

function Get-DetectTargets {
    param([Parameter(Mandatory = $true)][object[]]$Addresses)
    $own = @($Addresses | ForEach-Object { [string]$_.IPAddress })
    $targets = New-Object 'System.Collections.Generic.HashSet[uint64]'
    foreach ($address in $Addresses) {
        $number = ConvertTo-IPv4Number $address.IPAddress
        $prefix = [int]$address.PrefixLength
        if ($prefix -lt 0 -or $prefix -gt 32) { throw 'Invalid IPv4 prefix length.' }
        $size = [uint64][Math]::Pow(2, 32 - $prefix)
        # Bound the scan before enumerating a large subnet.
        if ($size -gt 1024) { throw 'Detect supports downstream subnets of /22 or smaller (at most 1024 addresses).' }
        $network = [uint64]([Math]::Floor($number / $size) * $size)
        $first = $network
        $last = $network + $size - 1
        if ($prefix -lt 31) { $first++; $last-- }
        for ($n = $first; $n -le $last; $n++) {
            $null = $targets.Add([uint64]$n)
            if ($targets.Count -gt 1024) { throw 'Detect supports at most 1024 unique downstream addresses per scan.' }
        }
    }
    foreach ($n in @($targets | Sort-Object)) {
        $ip = '{0}.{1}.{2}.{3}' -f (($n -shr 24) -band 255),(($n -shr 16) -band 255),(($n -shr 8) -band 255),($n -band 255)
        if ($ip -notin $own) { $ip }
    }
}

function Get-DetectSourceAddress {
    param([string]$IPAddress, [object[]]$Addresses)
    $target = ConvertTo-IPv4Number $IPAddress
    foreach ($address in @($Addresses | Sort-Object PrefixLength -Descending)) {
        $number = ConvertTo-IPv4Number $address.IPAddress
        $size = [uint64][Math]::Pow(2, 32 - [int]$address.PrefixLength)
        $network = [uint64]([Math]::Floor($number / $size) * $size)
        if ($target -ge $network -and $target -lt ($network + $size)) { return [string]$address.IPAddress }
    }
    throw "No downstream source address for $IPAddress."
}

function Initialize-IcmpProbe {
    if (-not ('NetShare.NativeIcmp' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Net;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
namespace NetShare {
    public sealed class EchoResult {
        public string IPAddress { get; set; }
        public string ReplyAddress { get; set; }
        public string Status { get; set; }
        public long ResponseMs { get; set; }
        public string DetectedAt { get; set; }
    }
    public static class NativeIcmp {
        [DllImport("iphlpapi.dll", ExactSpelling = true, SetLastError = true)]
        private static extern IntPtr IcmpCreateFile();
        [DllImport("iphlpapi.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool IcmpCloseHandle(IntPtr handle);
        [DllImport("iphlpapi.dll", ExactSpelling = true, SetLastError = true)]
        private static extern uint IcmpSendEcho2Ex(IntPtr handle, IntPtr ev,
            IntPtr apc, IntPtr context, uint source, uint destination,
            IntPtr data, ushort length, IntPtr options, IntPtr reply,
            uint replySize, uint timeout);

        public static string ReadStatus(int status) {
            switch (status) {
                case 0: case 11002: case 11003: case 11004: case 11005:
                case 11009: case 11010: case 11013: case 11014: case 11015: case 11016:
                    return ((IPStatus)status).ToString();
                default:
                    throw new Win32Exception(status, "ICMP probe failed with local/API status " + status + ".");
            }
        }
        public static Task<EchoResult> SendAsync(string source, string target, int timeout) {
            // Dedicated workers keep a batch bounded at 32 without changing
            // process-wide thread-pool settings or requiring PS runspaces.
            return Task.Factory.StartNew(() => Send(source, target, timeout),
                CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        }
        private static EchoResult Send(string source, string target, int timeout) {
            IntPtr handle = IcmpCreateFile();
            if (handle == IntPtr.Zero || handle == new IntPtr(-1))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            IntPtr buffer = IntPtr.Zero;
            try {
                buffer = Marshal.AllocHGlobal(1024);
                uint count = IcmpSendEcho2Ex(handle, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero,
                    BitConverter.ToUInt32(System.Net.IPAddress.Parse(source).GetAddressBytes(), 0),
                    BitConverter.ToUInt32(System.Net.IPAddress.Parse(target).GetAddressBytes(), 0),
                    IntPtr.Zero, 0, IntPtr.Zero, buffer, 1024, (uint)timeout);
                int error = Marshal.GetLastWin32Error();
                var result = new EchoResult {
                    IPAddress = target, ReplyAddress = "", ResponseMs = 0,
                    DetectedAt = DateTimeOffset.Now.ToString("o")
                };
                if (count == 0) {
                    // Network/ICMP statuses are failed probes, not evidence of
                    // offline devices. Local API/resource errors abort the scan.
                    if (error == 0) throw new InvalidOperationException("ICMP returned no reply and no error status.");
                    result.Status = ReadStatus(error);
                } else {
                    // The first three DWORDs of ICMP_ECHO_REPLY have identical
                    // offsets on 32-bit and 64-bit Windows. No pointers are read.
                    result.ReplyAddress = new System.Net.IPAddress((long)(uint)Marshal.ReadInt32(buffer, 0)).ToString();
                    result.Status = ReadStatus(Marshal.ReadInt32(buffer, 4));
                    result.ResponseMs = (uint)Marshal.ReadInt32(buffer, 8);
                }
                return result;
            } finally {
                if (buffer != IntPtr.Zero) Marshal.FreeHGlobal(buffer);
                IcmpCloseHandle(handle);
            }
        }
    }
}
'@ -ErrorAction Stop
    }
}

function Invoke-IcmpBatch {
    param(
        [Parameter(Mandatory = $true)][ValidateCount(1,32)][string[]]$IPAddresses,
        [Parameter(Mandatory = $true)][ValidateCount(1,32)][string[]]$SourceAddresses,
        [ValidateRange(100,5000)][int]$TimeoutMs = 800
    )
    if ($IPAddresses.Count -ne $SourceAddresses.Count) { throw 'Every probe requires a downstream source address.' }
    Initialize-IcmpProbe
    $pending = New-Object 'System.Collections.Generic.List[object]'
    for ($i = 0; $i -lt $IPAddresses.Count; $i++) {
        $pending.Add([NetShare.NativeIcmp]::SendAsync($SourceAddresses[$i], $IPAddresses[$i], $TimeoutMs))
    }
    foreach ($task in $pending) { $task.GetAwaiter().GetResult() }
}

function Select-DetectedDevices {
    param(
        [AllowEmptyCollection()][object[]]$Replies = @(),
        [AllowEmptyCollection()][object[]]$Neighbors = @(),
        [Parameter(Mandatory = $true)][object[]]$Addresses
    )
    $targets = @(Get-DetectTargets -Addresses $Addresses)
    $macByIP = @{}
    foreach ($neighbor in @(Select-IcsClients -Neighbors $Neighbors -Addresses $Addresses)) {
        $macByIP[$neighbor.IPAddress] = $neighbor.MACAddress
    }
    $rows = foreach ($reply in $Replies) {
        if ($reply.Status -ne 'Success' -or $reply.ReplyAddress -ne $reply.IPAddress -or $reply.IPAddress -notin $targets) { continue }
        $mac = $macByIP[[string]$reply.IPAddress]
        [pscustomobject]@{
            IPAddress = [string]$reply.IPAddress
            MACAddress = $(if ($mac) { $mac } else { 'Unknown' })
            ResponseMs = $reply.ResponseMs
            DetectedAt = $reply.DetectedAt
            Source = 'IcmpEchoReply'
            MACSource = $(if ($mac) { 'NeighborCache' } else { 'Unknown' })
        }
    }
    $rows | Sort-Object { ConvertTo-IPv4Number $_.IPAddress } -Unique
}

function Get-DownstreamIPv4 {
    param([int]$InterfaceIndex)
    Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object {
            $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -notlike '127.*' -and $_.IPAddress -ne '0.0.0.0' -and
            ($null -eq $_.AddressState -or [string]$_.AddressState -in @('Preferred','Deprecated'))
        }
}

function Assert-DownstreamSourceBinding {
    param([int]$InterfaceIndex)
    $interfaces = @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction Stop)
    if (-not @($interfaces | Where-Object { $_.InterfaceIndex -eq $InterfaceIndex }).Count) {
        throw 'The downstream IPv4 interface is unavailable.'
    }
    $weak = @($interfaces | Where-Object { $_.InterfaceIndex -ne $InterfaceIndex -and [string]$_.WeakHostSend -ne 'Disabled' })
    if ($weak.Count) {
        throw 'Detect requires WeakHostSend disabled on other IPv4 interfaces to keep probes on the selected downstream adapter. No settings were changed.'
    }
}

function Get-DetectedDevices {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Adapter,
        [ValidateRange(100,5000)][int]$TimeoutMs = 800
    )
    if ([string]$Adapter.Status -ne 'Up') { throw "Downstream adapter '$($Adapter.Name)' is not connected." }
    $id = ([guid]$Adapter.InterfaceGuid).ToString('D')
    $current = Get-SelectedNetAdapter $id
    if ($current.ifIndex -ne $Adapter.ifIndex) { throw 'The downstream interface index changed. Run Detect again.' }
    Assert-DownstreamSourceBinding -InterfaceIndex $Adapter.ifIndex
    $addresses = @(Get-DownstreamIPv4 -InterfaceIndex $Adapter.ifIndex)
    if (-not $addresses.Count) { throw "Adapter '$($Adapter.Name)' has no usable IPv4 address." }
    $targets = @(Get-DetectTargets -Addresses $addresses)
    $replies = New-Object 'System.Collections.Generic.List[object]'
    for ($offset = 0; $offset -lt $targets.Count; $offset += 32) {
        $end = [Math]::Min($offset + 31, $targets.Count - 1)
        $batch = @($targets[$offset..$end])
        $sources = @(foreach ($ip in $batch) { Get-DetectSourceAddress -IPAddress $ip -Addresses $addresses })
        foreach ($reply in @(Invoke-IcmpBatch -IPAddresses $batch -SourceAddresses $sources -TimeoutMs $TimeoutMs)) {
            if ($reply.Status -eq 'Success' -and $reply.IPAddress -eq $reply.ReplyAddress) { $replies.Add($reply) }
        }
    }
    $current = Get-SelectedNetAdapter $id
    if ($current.ifIndex -ne $Adapter.ifIndex -or [string]$current.Status -ne 'Up') {
        throw 'The downstream adapter changed or disconnected during detection. Run Detect again.'
    }
    Assert-DownstreamSourceBinding -InterfaceIndex $Adapter.ifIndex
    $before = @($addresses | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" } | Sort-Object) -join ','
    $after = @(Get-DownstreamIPv4 -InterfaceIndex $Adapter.ifIndex | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" } | Sort-Object) -join ','
    if ($before -ne $after) { throw 'The downstream IPv4 configuration changed during detection. Run Detect again.' }
    $neighbors = @()
    try { $neighbors = @(Get-NetNeighbor -InterfaceIndex $Adapter.ifIndex -AddressFamily IPv4 -ErrorAction Stop) }
    catch { if ($_.FullyQualifiedErrorId -notlike 'CmdletizationQuery_NotFound*') { throw } }
    Select-DetectedDevices -Replies $replies.ToArray() -Neighbors $neighbors -Addresses $addresses
}

function Get-DisplayCellWidth {
    param([AllowEmptyString()][string]$Text = '')
    $width = 0
    for ($offset = 0; $offset -lt $Text.Length; $offset++) {
        $point = [char]::ConvertToUtf32($Text, $offset)
        $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($Text, $offset)
        if ([char]::IsSurrogatePair($Text, $offset)) { $offset++ }
        if ([string]$category -in @('NonSpacingMark','EnclosingMark','Format','Control')) { continue }
        # CJK, Hangul and fullwidth forms occupy two cells in a monospace terminal.
        $wide = ($point -ge 0x1100 -and $point -le 0x115F) -or
            $point -in @(0x2329,0x232A) -or
            ($point -ge 0x2E80 -and $point -le 0xA4CF -and $point -ne 0x303F) -or
            ($point -ge 0xAC00 -and $point -le 0xD7A3) -or
            ($point -ge 0xF900 -and $point -le 0xFAFF) -or
            ($point -ge 0xFE10 -and $point -le 0xFE19) -or
            ($point -ge 0xFE30 -and $point -le 0xFE6F) -or
            ($point -ge 0xFF00 -and $point -le 0xFF60) -or
            ($point -ge 0xFFE0 -and $point -le 0xFFE6) -or
            ($point -ge 0x20000 -and $point -le 0x3FFFD)
        if ($wide) { $width += 2 } else { $width++ }
    }
    return $width
}

function Format-NetAdapterList {
    param([AllowEmptyCollection()][object[]]$Rows = @())
    $columns = @('Index','Name','LinkStatus','Description')
    $widths = @{}
    $header = @{}
    $rule = @{}
    foreach ($column in $columns) {
        $header[$column] = $column
        $widths[$column] = Get-DisplayCellWidth $column
        foreach ($row in $Rows) {
            $value = [string]$row.$column -replace '[\r\n\t]', ' '
            $widths[$column] = [Math]::Max($widths[$column], (Get-DisplayCellWidth $value))
        }
        $rule[$column] = '-' * $widths[$column]
    }
    $formatRow = {
        param($Row)
        $cells = @(foreach ($column in $columns) {
            $value = [string]$Row.$column -replace '[\r\n\t]', ' '
            $padding = ' ' * ($widths[$column] - (Get-DisplayCellWidth $value))
            if ($column -eq 'Index') { $padding + $value } else { $value + $padding }
        })
        ($cells -join '  ').TrimEnd()
    }
    & $formatRow $header
    & $formatRow $rule
    foreach ($row in $Rows) {
        & $formatRow $row
        (' ' * ($widths['Index'] + $widths['Name'] + $widths['LinkStatus'] + 6)) + 'GUID: ' + $row.GUID
    }
}

function Invoke-NetShare {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Position = 0)][ValidateSet('Help','List','Status','Enable','Disable','Detect')][string]$Action = 'Help',
        [Alias('UpstreamAdapter')][string]$Up,
        [Alias('DownstreamAdapter')][string]$Down,
        [ValidateRange(100,5000)][int]$TimeoutMs = 800, [switch]$AsObject
    )
    $ErrorActionPreference = 'Stop'
    if ($Action -eq 'Help') {
        @'
NetShare - Windows 网络共享工具

支持 Wi-Fi 到网口、网口到另一个网口的共享。
只需 NetShare.cmd 一个文件，无需先手动执行 Set-ExecutionPolicy，也不依赖旁边的 .ps1 文件。

快速使用
在脚本所在目录打开管理员 Windows PowerShell：

  # 查看帮助（不带参数默认显示 Help，也可显式执行 Help）
  .\NetShare.cmd

  # 查看网卡名称、索引、设备型号、连接状态和完整 GUID
  .\NetShare.cmd List

  # 启用共享：Up 是联网接口，Down 是连接设备的网口
  .\NetShare.cmd Enable -Up 26 -Down 19

  # 探测下游设备的 IP 和 MAC，自动识别当前共享的 Down
  .\NetShare.cmd Detect

  # 查看共享状态
  .\NetShare.cmd Status

  # 直接关闭当前共享，无需指定 Up / Down；已经关闭时重复执行也可
  .\NetShare.cmd Disable

26、19 只是示例，请按 List 的实际结果替换。
List 的 Description 是驱动提供的设备说明/型号；LinkStatus 是连接状态。
表格依次显示 Index、Name、LinkStatus、Description；完整 GUID 位于对应网卡的下一行，与 Description 列对齐。
Up 表示已连接，Disconnected 表示未连接，Disabled 表示已禁用；已连接不代表能访问互联网。
根据设备说明和连接状态辨认网口，再手动指定 -Up / -Down。
下游设备应设置为自动获取 IPv4 地址和 DNS。

其他参数与用法
  -Up / -Down     NetShare.cmd 入口请使用接口索引或 GUID，不传网卡名称。
                 Enable 需要指定上下游；Disable 无需指定，Detect 可选 Down。
                 索引可能改变，长期使用建议保存 GUID。
                 旧参数 -UpstreamAdapter / -DownstreamAdapter 仍可使用。
  -TimeoutMs     Detect 每个 IP 的等待时间，默认 800 毫秒，范围 100-5000。
  -WhatIf        预览 Enable、Disable、Detect，不修改共享或发送探测。

  # 调整探测等待时间
  .\NetShare.cmd Detect -TimeoutMs 1200

  # 手动指定探测网口（可选，通常无需管理员权限）
  .\NetShare.cmd Detect -Down 19

运行说明
  Help、List 无需管理员权限。
  Enable、Disable、自动识别下游的 Detect，以及完整 Status 需要管理员权限。
  使用 Windows PowerShell 5.1（powershell.exe），保留系统 ICS、NetAdapter、NetTCPIP。
  已实测 Windows 11；目标环境为 Windows 10 1607 及以上或 Windows 11。
  NetShare.cmd 仅为本次启动的 PowerShell 进程指定 ExecutionPolicy Bypass，不修改持久执行策略。
  Detect 自动识别需要完整且唯一的 ICS 共享；未启用共享时，请先执行 Enable 或查看 Status。
  探测只显示本次回复 Ping 的 IPv4，禁止 Ping 的设备可能漏报；MAC 来自邻居缓存。
  每个网段限 /22 或更小范围，每次最多 1024 个目标地址；不创建 Wi-Fi 热点。
  NetShare.cmd 使用 UTF-8 无 BOM 编码；编辑时保留 CRLF 换行。
'@
        return
    }
    if ($Action -eq 'List') {
        $rows = @(Get-NetAdapter -ErrorAction Stop | Sort-Object ifIndex | ForEach-Object {
            [pscustomobject]@{
                Name = $_.Name
                Index = $_.ifIndex
                Description = [string]$_.InterfaceDescription
                LinkStatus = [string]$_.Status
                GUID = ([guid]$_.InterfaceGuid).ToString('D')
            }
        })
        if ($AsObject) { $rows } else {
            Format-NetAdapterList -Rows $rows
        }
        return
    }
    if ($Action -eq 'Status') {
        $rows = @(Get-IcsAdapterStatus)
        if ($AsObject) { $rows } else {
            $upRows = @($rows | Where-Object { $_.ICSRole -eq 'Public/Upstream' })
            $downRows = @($rows | Where-Object { $_.ICSRole -eq 'Private/Downstream' })
            $unknownRows = @($rows | Where-Object { $_.ICSRole -eq 'Unknown' })
            $configuration = 'Incomplete'
            if (-not $rows.Count -or $unknownRows.Count) {
                $configuration = 'Unknown'
            } elseif ($upRows.Count -eq 1 -and $downRows.Count -eq 1) {
                $configuration = 'Enabled'
            } elseif ($upRows.Count -eq 0 -and $downRows.Count -eq 0) {
                $configuration = $(if (@($rows | Where-Object { $_.ICSRole -eq 'NotExposed' }).Count) {'Unknown'} else {'Disabled'})
            }
            $serviceState = 'Unknown'
            try { $serviceState = [string](Get-Service -Name SharedAccess -ErrorAction Stop).Status } catch { }
            Write-Host "ICS configuration: $configuration"
            Write-Host "SharedAccess service: $serviceState"
            if ($configuration -eq 'Enabled') {
                Write-Host ("Share: [{0}] {1} -> [{2}] {3}" -f $upRows[0].InterfaceIndex,$upRows[0].Name,$downRows[0].InterfaceIndex,$downRows[0].Name)
            }
            $rows | Format-Table @{Label='Index';Expression={$_.InterfaceIndex}},Name,LinkStatus,IPv4,ICSRole -AutoSize
            Write-Host 'For adapter names, indices and full GUIDs: .\NetShare.cmd List'
        }
        return
    }
    if ($Action -eq 'Detect') {
        $adapter = if ($PSBoundParameters.ContainsKey('Down')) {
            Get-SelectedNetAdapter $Down
        } else { Get-IcsDownstreamAdapter }
        if (-not $PSCmdlet.ShouldProcess("[$($adapter.ifIndex)] $($adapter.Name)", 'Probe downstream IPv4 subnet(s) with ICMP')) { return }
        if (-not $AsObject) {
            Write-Host "Detecting on [$($adapter.ifIndex)] $($adapter.Name)..."
        }
        $rows = @(Get-DetectedDevices -Adapter $adapter -TimeoutMs $TimeoutMs)
        if ($AsObject) { $rows } else {
            if ($rows.Count) {
                $rows | Format-Table IPAddress,MACAddress,ResponseMs,DetectedAt -AutoSize
            } else { Write-Host 'No ICMP replies received on the downstream subnet(s).' }
            Write-Host 'Only this scan is shown. Devices that block ICMP may be missed; MACs come from the neighbor cache.'
        }
        return
    }
    if ($Action -eq 'Disable' -and -not $PSBoundParameters.ContainsKey('Up') -and -not $PSBoundParameters.ContainsKey('Down')) {
        if (-not (Test-IsAdministrator)) { throw 'Run Windows PowerShell as Administrator to disable ICS.' }
        if (Disable-IcsSharing -Connections @(Get-IcsConnections)) {
            Write-Host 'ICS sharing is disabled (verified).'
        }
        return
    }
    $upAdapter = Get-SelectedNetAdapter $Up
    $downAdapter = Get-SelectedNetAdapter $Down
    if ($upAdapter.ifIndex -eq $downAdapter.ifIndex) { throw 'Upstream and downstream must be different adapters.' }
    if ($Action -eq 'Enable') {
        if ([string]$upAdapter.Status -ne 'Up') { throw "Upstream adapter '$($upAdapter.Name)' is not connected." }
        $upIP = @(Get-NetIPAddress -InterfaceIndex $upAdapter.ifIndex -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object { $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -ne '127.0.0.1' })
        if (-not $upIP.Count) { throw 'Upstream has no usable IPv4 address.' }
        if ([string]$downAdapter.Status -ne 'Up') { Write-Warning 'Downstream cable is disconnected; connect the device after enabling sharing.' }
    }
    if (-not $PSCmdlet.ShouldProcess("$($upAdapter.Name) -> $($downAdapter.Name)", "$Action ICS (Windows may change the downstream IPv4 settings)")) { return }
    if (-not (Test-IsAdministrator)) { throw 'Run Windows PowerShell as Administrator to enable or disable ICS.' }
    $connections = @(Get-IcsConnections)
    $parameters = @{
        Connections=$connections
        UpstreamId=([guid]$upAdapter.InterfaceGuid).ToString('D')
        DownstreamId=([guid]$downAdapter.InterfaceGuid).ToString('D')
        Mode=$Action
        Confirm=$false
    }
    Set-IcsPair @parameters
    Write-Host "$Action ICS configuration verified. Downstream devices should use automatic IP and DNS settings."
    Get-IcsAdapterStatus | Where-Object { $_.InterfaceGuid -in @($parameters.UpstreamId,$parameters.DownstreamId) } |
        Format-Table @{Label='Index';Expression={$_.InterfaceIndex}},Name,LinkStatus,IPv4,ICSRole -AutoSize
}

# Dot sourcing loads functions without performing an action.
if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-NetShare @PSBoundParameters
    } catch {
        Write-Error -Message $_.Exception.Message -ErrorAction Continue
        exit 1
    }
}
