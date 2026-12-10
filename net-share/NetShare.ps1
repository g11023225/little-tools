#requires -Version 5.1
# Optional PowerShell object interface; the standalone implementation is in NetShare.cmd.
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

$netShareText = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'NetShare.cmd'), [Text.Encoding]::UTF8)
$netSharePayload = $netShareText.Split(@([Environment]::NewLine + '#==NETSHARE_POWERSHELL==' + [Environment]::NewLine), 2, [StringSplitOptions]::None)[1]
$netShareBlock = [scriptblock]::Create($netSharePayload)
if ($MyInvocation.InvocationName -eq '.') {
    . $netShareBlock
} else {
    & $netShareBlock @PSBoundParameters
}