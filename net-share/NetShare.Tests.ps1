$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\NetShare.ps1"

function New-TestConnection {
    param([string]$Name, [bool]$Enabled = $false, [int]$Role = 0, [bool]$FailEnable = $false, [bool]$IgnoreDisable = $false)
    $config = [pscustomobject]@{ SharingEnabled = $Enabled; SharingConnectionType = $Role; Calls = @(); FailEnable = $FailEnable; IgnoreDisable = $IgnoreDisable }
    $config | Add-Member ScriptMethod EnableSharing {
        param($role)
        $this.Calls += "Enable:$role"
        if ($this.FailEnable) { throw 'Simulated enable failure' }
        $this.SharingEnabled = $true
        $this.SharingConnectionType = $role
    }
    $config | Add-Member ScriptMethod DisableSharing {
        $this.Calls += 'Disable'
        if (-not $this.IgnoreDisable) { $this.SharingEnabled = $false }
    }
    [pscustomobject]@{ Name = $Name; Id = $Name; Configuration = $config }
}

Describe 'Single-file command distribution' {
    BeforeEach {
        $script:portableDirectory = Join-Path $TestDrive 'standalone with spaces'
        New-Item -ItemType Directory -Path $script:portableDirectory -Force | Out-Null
        $script:portableLauncher = Join-Path $script:portableDirectory 'NetShare.cmd'
        Copy-Item -LiteralPath "$PSScriptRoot\NetShare.cmd" -Destination $script:portableLauncher -Force
    }

    It 'shows Help with only the cmd file copied and with a different working directory' {
        Push-Location $TestDrive
        try {
            $output = & { $ErrorActionPreference = 'Continue'; & $script:portableLauncher Help 2>&1 } | Out-String
            $LASTEXITCODE | Should Be 0
            $output | Should Match 'NetShare - Windows'
            @(Get-ChildItem -LiteralPath $script:portableDirectory -File).Count | Should Be 1
            Test-Path -LiteralPath (Join-Path $script:portableDirectory 'NetShare.ps1') | Should Be $false
        } finally { Pop-Location }
    }

    It 'binds action options and preserves failure exit codes without a companion script' {
        $output = & { $ErrorActionPreference = 'Continue'; & $script:portableLauncher Help -Up 26 -Down 19 -TimeoutMs 1200 -AsObject -WhatIf 2>&1 } | Out-String
        $LASTEXITCODE | Should Be 0
        $output | Should Match 'NetShare - Windows'
        $null = & { $ErrorActionPreference = 'Continue'; & $script:portableLauncher InvalidAction 2>&1 } | Out-String
        $LASTEXITCODE | Should Be 1
    }
}

Describe 'Manual adapter list details' {
    BeforeEach {
        Mock Test-IsAdministrator { throw 'List must remain available without administrator privileges.' }
        Mock Get-NetAdapter {
            @(
                [pscustomobject]@{Name='Ethernet 3';ifIndex=30;InterfaceGuid='{33333333-3333-4333-8333-333333333333}';InterfaceDescription='ASIX AX88179 USB 3.0 to Gigabit Ethernet Adapter';Status='Disabled'},
                [pscustomobject]@{Name='Ethernet';ifIndex=11;InterfaceGuid='{11111111-1111-4111-8111-111111111111}';InterfaceDescription='Intel(R) Ethernet Connection (17) I219-LM';Status='Disconnected'},
                [pscustomobject]@{Name='Ethernet 2';ifIndex=22;InterfaceGuid='{22222222-2222-4222-8222-222222222222}';InterfaceDescription='Realtek USB GbE Family Controller';Status='Up'}
            )
        }
    }

    It 'returns device descriptions and link states while retaining every adapter and its selectors' {
        $rows = @(Invoke-NetShare List -AsObject)
        ($rows.Index -join ',') | Should Be '11,22,30'
        $rows[0].Name | Should Be 'Ethernet'
        $rows[0].Description | Should Be 'Intel(R) Ethernet Connection (17) I219-LM'
        $rows[0].LinkStatus | Should Be 'Disconnected'
        $rows[1].Description | Should Be 'Realtek USB GbE Family Controller'
        $rows[1].LinkStatus | Should Be 'Up'
        $rows[1].GUID | Should Be '22222222-2222-4222-8222-222222222222'
        $rows[2].LinkStatus | Should Be 'Disabled'
        $rows[2].GUID | Should Be '33333333-3333-4333-8333-333333333333'
    }

    It 'prints device descriptions and link states without truncating the full GUIDs' {
        $display = Invoke-NetShare List | Out-String -Width 60
        $display | Should Match 'Description'
        $display | Should Match 'LinkStatus'
        $display | Should Match 'Realtek USB GbE Family Controller'
        $display | Should Match 'ASIX AX88179 USB 3.0 to Gigabit Ethernet Adapter'
        $display | Should Match 'Disconnected'
        $display | Should Match 'Disabled'
        $display | Should Match '33333333-3333-4333-8333-333333333333'
    }
}

Describe 'Adapter identifiers and short parameters' {
    BeforeEach {
        Mock Get-NetIPInterface { [pscustomobject]@{InterfaceIndex=19;WeakHostSend='Disabled'} }
        Mock Get-NetAdapter {
            @(
                [pscustomobject]@{Name='wifi';ifIndex=26;InterfaceGuid='{11111111-1111-4111-8111-111111111111}';Status='Up'},
                [pscustomobject]@{Name=([string][char]0x4EE5 + [char]0x592A + [char]0x7F51 + ' 2');ifIndex=19;InterfaceGuid='{22222222-2222-4222-8222-222222222222}';Status='Up'},
                [pscustomobject]@{Name='19';ifIndex=50;InterfaceGuid='{33333333-3333-4333-8333-333333333333}'}
            )
        }
    }

    It 'selects a numeric interface index without confusing it with an adapter name' {
        $adapter = Get-SelectedNetAdapter '19'
        $adapter.ifIndex | Should Be 19
    }

    It 'selects the same interface by a GUID with or without braces' {
        (Get-SelectedNetAdapter '{22222222-2222-4222-8222-222222222222}').ifIndex | Should Be 19
        (Get-SelectedNetAdapter '22222222-2222-4222-8222-222222222222').ifIndex | Should Be 19
    }

    It 'keeps exact Unicode names and allows an explicit numeric name' {
        $name = [string][char]0x4EE5 + [char]0x592A + [char]0x7F51 + ' 2'
        (Get-SelectedNetAdapter $name).ifIndex | Should Be 19
        (Get-SelectedNetAdapter 'name:19').ifIndex | Should Be 50
    }

    It 'rejects empty, missing or overflowing identifiers without selecting a fallback' {
        { Get-SelectedNetAdapter '' } | Should Throw
        { Get-SelectedNetAdapter '99' } | Should Throw
        { Get-SelectedNetAdapter '99999999999999999999' } | Should Throw
        { Get-SelectedNetAdapter '44444444-4444-4444-8444-444444444444' } | Should Throw
        { Get-SelectedNetAdapter 'wi*' } | Should Throw
    }

    It 'rejects a duplicate match instead of selecting an arbitrary adapter' {
        Mock Get-NetAdapter {
            @(
                [pscustomobject]@{Name='first';ifIndex=19;InterfaceGuid='{11111111-1111-4111-8111-111111111111}'},
                [pscustomobject]@{Name='second';ifIndex=19;InterfaceGuid='{22222222-2222-4222-8222-222222222222}'}
            )
        }
        { Get-SelectedNetAdapter '19' } | Should Throw
    }

    It 'accepts short and legacy parameters through the command entry point' {
        Mock Test-IsAdministrator { $false }
        Mock Get-NetIPAddress { @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=30}) }
        Mock Get-NetNeighbor { @([pscustomobject]@{IPAddress='192.168.137.20';LinkLayerAddress='02-00-00-00-00-20';State='Stale'}) }
        Mock Invoke-IcmpBatch {
            @([pscustomobject]@{IPAddress='192.168.137.2';ReplyAddress='192.168.137.2';Status='Success';ResponseMs=2;DetectedAt='2026-11-27T20:00:00+08:00'})
        }
        $short = @(Invoke-NetShare Detect -Down 19 -AsObject)
        $legacy = @(Invoke-NetShare Detect -DownstreamAdapter '22222222-2222-4222-8222-222222222222' -AsObject)
        $short.Count | Should Be 1
        $short[0].IPAddress | Should Be '192.168.137.2'
        $legacy[0].MACAddress | Should Be 'Unknown'
        $rows = @(Invoke-NetShare Status -AsObject -WarningAction SilentlyContinue)
        ($rows | Where-Object { $_.InterfaceIndex -eq 19 }).InterfaceGuid | Should Be '22222222-2222-4222-8222-222222222222'
    }
}

Describe 'Active downstream detection' {
    BeforeEach {
        Mock Get-NetIPInterface { [pscustomobject]@{InterfaceIndex=19;WeakHostSend='Disabled'} }
    }
    It 'scans usable addresses in the actual prefix and excludes all own addresses' {
        $addresses = @(
            [pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=29},
            [pscustomobject]@{IPAddress='192.168.137.2';PrefixLength=29}
        )
        $targets = @(Get-DetectTargets -Addresses $addresses)
        ($targets -join ',') | Should Be '192.168.137.3,192.168.137.4,192.168.137.5,192.168.137.6'
        { Get-DetectTargets -Addresses @([pscustomobject]@{IPAddress='192.168.1.1';PrefixLength=16}) } | Should Throw
        $pointToPoint = @(Get-DetectTargets -Addresses @([pscustomobject]@{IPAddress='192.168.137.0';PrefixLength=31}))
        ($pointToPoint -join ',') | Should Be '192.168.137.1'
        @(Get-DetectTargets -Addresses @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=32})).Count | Should Be 0
    }

    It 'does not confuse permanent mappings or mismatched replies with responsive devices' {
        $neighbors = @(
            [pscustomobject]@{IPAddress='192.168.137.27';LinkLayerAddress='A4-29-85-81-96-08';State='Permanent'},
            [pscustomobject]@{IPAddress='192.168.137.126';LinkLayerAddress='A4-29-85-81-96-08';State='Permanent'},
            [pscustomobject]@{IPAddress='192.168.137.30';LinkLayerAddress='A4-29-85-81-96-09';State='Permanent'}
        )
        $replies = @(
            [pscustomobject]@{IPAddress='192.168.137.27';ReplyAddress='192.168.137.27';Status='Success';ResponseMs=2;DetectedAt='2026-11-27T20:00:00+08:00'},
            [pscustomobject]@{IPAddress='192.168.137.126';ReplyAddress='0.0.0.0';Status='TimedOut';ResponseMs=0;DetectedAt='2026-11-27T20:00:00+08:00'},
            [pscustomobject]@{IPAddress='192.168.137.30';ReplyAddress='192.168.137.1';Status='Success';ResponseMs=2;DetectedAt='2026-11-27T20:00:00+08:00'}
        )
        $addresses = @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=24})
        $rows = @(Select-DetectedDevices -Replies $replies -Neighbors $neighbors -Addresses $addresses)
        $rows.Count | Should Be 1
        $rows[0].IPAddress | Should Be '192.168.137.27'
        $rows[0].MACAddress | Should Be 'A4-29-85-81-96-08'
        $rows[0].Source | Should Be 'IcmpEchoReply'
        $rows[0].ResponseMs | Should Be 2
    }

    It 'keeps two responsive IPs sharing a MAC and keeps responsive IPs with an unknown MAC' {
        $neighbors = @(
            [pscustomobject]@{IPAddress='192.168.137.2';LinkLayerAddress='02-00-00-00-00-02';State='Permanent'},
            [pscustomobject]@{IPAddress='192.168.137.3';LinkLayerAddress='02-00-00-00-00-02';State='Permanent'}
        )
        $replies = @(foreach ($ip in @('192.168.137.2','192.168.137.3','192.168.137.4')) {
            [pscustomobject]@{IPAddress=$ip;ReplyAddress=$ip;Status='Success';ResponseMs=1;DetectedAt='2026-11-27T20:00:00+08:00'}
        })
        $addresses = @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=24})
        $rows = @(Select-DetectedDevices -Replies $replies -Neighbors $neighbors -Addresses $addresses)
        $rows.Count | Should Be 3
        $rows[0].MACAddress | Should Be $rows[1].MACAddress
        $rows[2].MACAddress | Should Be 'Unknown'
    }

    It 'binds every probe to a downstream source even when global routing would skip it' {
        $adapter = [pscustomobject]@{Name='lan';ifIndex=19;InterfaceGuid='{22222222-2222-4222-8222-222222222222}';Status='Up'}
        Mock Get-SelectedNetAdapter { $adapter }
        Mock Get-NetIPAddress { @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=29}) }
        Mock Get-NetNeighbor { @() }
        Mock Invoke-IcmpBatch {
            ($SourceAddresses -join ',') | Should Be '192.168.137.1,192.168.137.1,192.168.137.1,192.168.137.1,192.168.137.1'
            foreach ($ip in $IPAddresses) {
                [pscustomobject]@{IPAddress=$ip;ReplyAddress=$ip;Status='Success';ResponseMs=1;DetectedAt='2026-11-27T20:00:00+08:00'}
            }
        }
        $rows = @(Get-DetectedDevices -Adapter $adapter -TimeoutMs 100 -WarningAction SilentlyContinue)
        $rows.Count | Should Be 5
        @($rows | Where-Object { $_.IPAddress -eq '192.168.137.4' }).Count | Should Be 1
        { Invoke-NetShare Clients -Down 19 } | Should Throw
        { Invoke-NetShare Watch -Down 19 } | Should Throw
    }

    It 'does not scan an Invalid IPv4 address whose enum value is zero' {
        $adapter = [pscustomobject]@{Name='lan';ifIndex=19;InterfaceGuid='{22222222-2222-4222-8222-222222222222}';Status='Up'}
        Mock Get-SelectedNetAdapter { $adapter }
        Mock Get-NetIPAddress { @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=30;AddressState=0}) }
        Mock Invoke-IcmpBatch { }
        { Get-DetectedDevices -Adapter $adapter -TimeoutMs 100 } | Should Throw
        Assert-MockCalled Invoke-IcmpBatch -Times 0 -Exactly -Scope It
    }

    It 'chooses a matching source for each subnet and prefers the more specific prefix' {
        $addresses = @(
            [pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=24},
            [pscustomobject]@{IPAddress='192.168.137.9';PrefixLength=29},
            [pscustomobject]@{IPAddress='10.10.0.1';PrefixLength=30}
        )
        (Get-DetectSourceAddress -IPAddress '192.168.137.10' -Addresses $addresses) | Should Be '192.168.137.9'
        (Get-DetectSourceAddress -IPAddress '10.10.0.2' -Addresses $addresses) | Should Be '10.10.0.1'
        { Get-DetectSourceAddress -IPAddress '172.16.0.2' -Addresses $addresses } | Should Throw
    }

    It 'reports native resource and API errors instead of treating them as silent devices' {
        Initialize-IcmpProbe
        [NetShare.NativeIcmp]::ReadStatus(0) | Should Be 'Success'
        [NetShare.NativeIcmp]::ReadStatus(11010) | Should Be 'TimedOut'
        [NetShare.NativeIcmp]::ReadStatus(11003) | Should Be 'DestinationHostUnreachable'
        foreach ($status in @(5,87,11001,11006,11008,11011,11050)) {
            { [NetShare.NativeIcmp]::ReadStatus($status) } | Should Throw
        }
    }

    It 'refuses a weak host configuration before sending probes' {
        $adapter = [pscustomobject]@{Name='lan';ifIndex=19;InterfaceGuid='{22222222-2222-4222-8222-222222222222}';Status='Up'}
        Mock Get-SelectedNetAdapter { $adapter }
        Mock Get-NetIPInterface {
            @([pscustomobject]@{InterfaceIndex=19;WeakHostSend='Disabled'},[pscustomobject]@{InterfaceIndex=26;WeakHostSend='Enabled'})
        }
        Mock Get-NetIPAddress { @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=30}) }
        Mock Invoke-IcmpBatch { }
        { Get-DetectedDevices -Adapter $adapter -TimeoutMs 100 } | Should Throw
        Assert-MockCalled Invoke-IcmpBatch -Times 0 -Exactly -Scope It
    }

    It 'sends no probes with WhatIf and reports a changed IPv4 configuration instead of results' {
        $adapter = [pscustomobject]@{Name='lan';ifIndex=19;InterfaceGuid='{22222222-2222-4222-8222-222222222222}';Status='Up'}
        Mock Get-SelectedNetAdapter { $adapter }
        Mock Invoke-IcmpBatch {
            [pscustomobject]@{IPAddress='192.168.137.2';ReplyAddress='192.168.137.2';Status='Success';ResponseMs=1;DetectedAt='2026-11-27T20:00:00+08:00'}
        }
        Invoke-NetShare Detect -Down 19 -WhatIf
        Assert-MockCalled Invoke-IcmpBatch -Times 0 -Exactly -Scope It
        $script:addressReads = 0
        Mock Get-NetIPAddress {
            $script:addressReads++
            [pscustomobject]@{IPAddress=$(if ($script:addressReads -eq 1) {'192.168.137.1'} else {'192.168.137.5'});PrefixLength=30}
        }
        $message = ''
        try { $null = Get-DetectedDevices -Adapter $adapter -TimeoutMs 100 } catch { $message = $_.Exception.Message }
        $message | Should Match 'IPv4 configuration changed'
    }
}

Describe 'Automatic downstream selection' {
    BeforeEach {
        Mock Test-IsAdministrator { $true }
        Mock Get-NetAdapter {
            @(
                [pscustomobject]@{Name='wifi';ifIndex=26;InterfaceGuid='11111111-1111-4111-8111-111111111111';Status='Up'},
                [pscustomobject]@{Name='renamed lan';ifIndex=57;InterfaceGuid='22222222-2222-4222-8222-222222222222';Status='Up'}
            )
        }
        Mock Get-DetectedDevices {
            if ($Adapter.ifIndex -ne 57) { throw 'The wrong interface was selected for detection.' }
            [pscustomobject]@{IPAddress='192.168.137.27';MACAddress='A4-29-85-81-96-08';ResponseMs=1;DetectedAt='2026-11-27T20:00:00+08:00'}
        }
    }

    It 'detects on the current ICS downstream without a Down argument' {
        Mock Get-IcsConnections {
            $up = New-TestConnection 'wifi' $true 0
            $up.Id = '11111111-1111-4111-8111-111111111111'
            $down = New-TestConnection 'lan' $true 1
            $down.Id = '22222222-2222-4222-8222-222222222222'
            @($up,$down)
        }
        $rows = @(Invoke-NetShare Detect -AsObject)
        $rows.Count | Should Be 1
        $rows[0].IPAddress | Should Be '192.168.137.27'
    }

    It 'does not probe when sharing is disabled, incomplete or ambiguous' {
        Mock Get-IcsConnections { @(New-TestConnection 'lan') }
        $message = ''
        try { $null = Invoke-NetShare Detect -AsObject } catch { $message = $_.Exception.Message }
        $message | Should Match 'No ICS share is enabled'
        Mock Get-IcsConnections { @(New-TestConnection 'lan' $true 1) }
        $message = ''
        try { $null = Invoke-NetShare Detect -AsObject } catch { $message = $_.Exception.Message }
        $message | Should Match 'unique complete ICS share'
        Mock Get-IcsConnections {
            @((New-TestConnection 'wifi' $true 0),(New-TestConnection 'lan' $true 1),(New-TestConnection 'other' $true 1))
        }
        $message = ''
        try { $null = Invoke-NetShare Detect -AsObject } catch { $message = $_.Exception.Message }
        $message | Should Match 'unique complete ICS share'
        Assert-MockCalled Get-DetectedDevices -Times 0 -Exactly -Scope It
    }

    It 'reports missing privilege and unreadable sharing flags before probing' {
        Mock Test-IsAdministrator { $false }
        $message = ''
        try { $null = Invoke-NetShare Detect -AsObject } catch { $message = $_.Exception.Message }
        $message | Should Match 'Administrator'
        Mock Test-IsAdministrator { $true }
        Mock Get-IcsConnections {
            $bad = New-TestConnection 'lan'
            $bad.Configuration | Add-Member ScriptProperty SharingEnabled { throw 'Cannot read flag' } -Force
            @($bad)
        }
        $message = ''
        try { $null = Invoke-NetShare Detect -AsObject } catch { $message = $_.Exception.Message }
        $message | Should Match 'Cannot read the ICS sharing flag'
        Assert-MockCalled Get-DetectedDevices -Times 0 -Exactly -Scope It
    }
}

Describe 'Sharing status display' {
    Mock Get-Service { [pscustomobject]@{Status='Running'} }

    It 'shows the configured upstream and downstream pair' {
        Mock Get-IcsAdapterStatus {
            @(
                [pscustomobject]@{InterfaceIndex=26;Name='wifi';ICSRole='Public/Upstream'},
                [pscustomobject]@{InterfaceIndex=19;Name='lan';ICSRole='Private/Downstream'}
            )
        }
        $display = Invoke-NetShare Status 6>&1 | Out-String -Width 200
        $display | Should Match 'ICS configuration: Enabled'
        $display | Should Match '\[26\] wifi -> \[19\] lan'
        $display | Should Match 'SharedAccess service: Running'
    }

    It 'does not report disabled when sharing status is unavailable' {
        Mock Get-IcsAdapterStatus {
            @([pscustomobject]@{InterfaceIndex=19;Name='lan';ICSRole='Unknown'})
        }
        $display = Invoke-NetShare Status 6>&1 | Out-String -Width 200
        $display | Should Match 'ICS configuration: Unknown'
        $display | Should Not Match 'ICS configuration: Disabled'
    }

    It 'distinguishes a disabled share from an incomplete configuration' {
        Mock Get-IcsAdapterStatus {
            @([pscustomobject]@{InterfaceIndex=19;Name='lan';ICSRole='Off'})
        }
        $disabled = Invoke-NetShare Status 6>&1 | Out-String -Width 200
        $disabled | Should Match 'ICS configuration: Disabled'
        Mock Get-IcsAdapterStatus {
            @([pscustomobject]@{InterfaceIndex=26;Name='wifi';ICSRole='Public/Upstream'})
        }
        $incomplete = Invoke-NetShare Status 6>&1 | Out-String -Width 200
        $incomplete | Should Match 'ICS configuration: Incomplete'
        $incomplete | Should Not Match 'ICS configuration: Enabled'
    }
}

Describe 'Downstream IP and MAC observations' {
    It 'excludes other networks, own addresses, multicast and unresolved MACs' {
        $addresses = @([pscustomobject]@{IPAddress='192.168.137.1';PrefixLength=24})
        $neighbors = @(
            [pscustomobject]@{IPAddress='192.168.137.20';LinkLayerAddress='02-aa-bb-cc-dd-20';State='Stale'},
            [pscustomobject]@{IPAddress='10.0.0.2';LinkLayerAddress='02-AA-BB-CC-DD-02';State='Reachable'},
            [pscustomobject]@{IPAddress='192.168.137.1';LinkLayerAddress='02-AA-BB-CC-DD-01';State='Permanent'},
            [pscustomobject]@{IPAddress='192.168.137.255';LinkLayerAddress='FF-FF-FF-FF-FF-FF';State='Permanent'},
            [pscustomobject]@{IPAddress='239.1.1.1';LinkLayerAddress='01-00-5E-01-01-01';State='Permanent'},
            [pscustomobject]@{IPAddress='192.168.137.30';LinkLayerAddress='00-00-00-00-00-00';State='Incomplete'}
        )
        $rows = @(Select-IcsClients -Neighbors $neighbors -Addresses $addresses)
        $rows.Count | Should Be 1
        $rows[0].IPAddress | Should Be '192.168.137.20'
        $rows[0].MACAddress | Should Be '02-AA-BB-CC-DD-20'
        $rows[0].NeighborState | Should Be 'Stale'
        $rows[0].Source | Should Be 'NeighborCache'
    }

    It 'uses the actual prefix and keeps static entries explicitly unverified' {
        $addresses = @([pscustomobject]@{IPAddress='192.168.138.1';PrefixLength=23})
        $neighbors = @(
            [pscustomobject]@{IPAddress='192.168.139.2';LinkLayerAddress='02-00-00-00-00-02';State='Permanent'},
            [pscustomobject]@{IPAddress='192.168.138.0';LinkLayerAddress='02-00-00-00-00-03';State='Reachable'},
            [pscustomobject]@{IPAddress='192.168.139.255';LinkLayerAddress='02-00-00-00-00-04';State='Reachable'}
        )
        $rows = @(Select-IcsClients -Neighbors $neighbors -Addresses $addresses)
        $rows.Count | Should Be 1
        $rows[0].IPAddress | Should Be '192.168.139.2'
        $rows[0].NeighborState | Should Be 'Permanent'
        $rows[0].Online | Should Be 'Unknown'
    }

    It 'sorts addresses numerically and handles an empty list' {
        $addresses = @([pscustomobject]@{IPAddress='192.168.50.1';PrefixLength=24})
        $neighbors = @(
            [pscustomobject]@{IPAddress='192.168.50.100';LinkLayerAddress='02-00-00-00-00-64';State='Reachable'},
            [pscustomobject]@{IPAddress='192.168.50.9';LinkLayerAddress='02-00-00-00-00-09';State='Reachable'}
        )
        $rows = @(Select-IcsClients -Neighbors $neighbors -Addresses $addresses)
        $rows[0].IPAddress | Should Be '192.168.50.9'
        @(Select-IcsClients -Neighbors @() -Addresses $addresses).Count | Should Be 0
    }
}

Describe 'Disable current sharing without adapter arguments' {
    BeforeEach {
        Mock Test-IsAdministrator { $true }
        Mock Get-SelectedNetAdapter { throw 'Disable must not require an adapter selector.' }
        Mock Get-IcsAdapterStatus { @() }
        $script:currentUp = New-TestConnection 'wifi' $true 0
        $script:currentDown = New-TestConnection 'lan' $true 1
        $script:inactive = New-TestConnection 'vpn'
        Mock Get-IcsConnections { @($script:currentUp,$script:currentDown,$script:inactive) }
    }

    It 'turns off current sharing without resolving adapter names or indices' {
        Invoke-NetShare Disable
        $script:currentUp.Configuration.SharingEnabled | Should Be $false
        $script:currentDown.Configuration.SharingEnabled | Should Be $false
        $script:inactive.Configuration.Calls.Count | Should Be 0
    }

    It 'succeeds repeatedly when sharing is already off or no connections exist' {
        Invoke-NetShare Disable
        Invoke-NetShare Disable
        $script:currentUp.Configuration.Calls.Count | Should Be 1
        $script:currentDown.Configuration.Calls.Count | Should Be 1
        Mock Get-IcsConnections { @() }
        { Invoke-NetShare Disable } | Should Not Throw
    }

    It 'turns off a remaining sharing flag when the pair is incomplete' {
        Mock Get-IcsConnections { @($script:currentDown,$script:inactive) }
        Invoke-NetShare Disable
        $script:currentDown.Configuration.SharingEnabled | Should Be $false
        $script:inactive.Configuration.Calls.Count | Should Be 0
    }

    It 'preserves sharing when previewing Disable' {
        Invoke-NetShare Disable -WhatIf
        $script:currentUp.Configuration.SharingEnabled | Should Be $true
        $script:currentDown.Configuration.SharingEnabled | Should Be $true
        $script:currentUp.Configuration.Calls.Count | Should Be 0
        $script:currentDown.Configuration.Calls.Count | Should Be 0
    }

    It 'requires administrator privileges before changing sharing' {
        Mock Test-IsAdministrator { $false }
        { Invoke-NetShare Disable } | Should Throw 'Administrator'
        $script:currentUp.Configuration.Calls.Count | Should Be 0
        $script:currentDown.Configuration.Calls.Count | Should Be 0
    }

    It 'reads every sharing flag before making any change' {
        $script:inactive.Configuration | Add-Member ScriptProperty SharingEnabled { throw 'Cannot read flag' } -Force
        { Invoke-NetShare Disable } | Should Throw 'Cannot read the ICS sharing flag'
        $script:currentUp.Configuration.Calls.Count | Should Be 0
        $script:currentDown.Configuration.Calls.Count | Should Be 0
    }

    It 'reports a failed disable and restores the previous sharing flags' {
        $script:currentUp.Configuration.IgnoreDisable = $true
        { Invoke-NetShare Disable } | Should Throw 'Previous ICS sharing flags were restored'
        $script:currentUp.Configuration.SharingEnabled | Should Be $true
        $script:currentUp.Configuration.SharingConnectionType | Should Be 0
        $script:currentDown.Configuration.SharingEnabled | Should Be $true
        $script:currentDown.Configuration.SharingConnectionType | Should Be 1
    }
}

Describe 'ICS pair changes' {
    It 'sets Wi-Fi public and Ethernet private' {
        $up = New-TestConnection 'wifi'
        $down = New-TestConnection 'ethernet'
        Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Enable
        $up.Configuration.SharingEnabled | Should Be $true
        $up.Configuration.SharingConnectionType | Should Be 0
        $down.Configuration.SharingEnabled | Should Be $true
        $down.Configuration.SharingConnectionType | Should Be 1
    }

    It 'does not interrupt an already configured pair' {
        $up = New-TestConnection 'wifi' $true 0
        $down = New-TestConnection 'ethernet' $true 1
        Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Enable
        $up.Configuration.Calls.Count | Should Be 0
        $down.Configuration.Calls.Count | Should Be 0
    }

    It 'refuses a conflicting share before making any change' {
        $up = New-TestConnection 'wifi'
        $down = New-TestConnection 'ethernet'
        $other = New-TestConnection 'vpn' $true 0
        { Set-IcsPair -Connections @($up,$down,$other) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Enable } | Should Throw
        $up.Configuration.Calls.Count | Should Be 0
        $down.Configuration.Calls.Count | Should Be 0
        $other.Configuration.Calls.Count | Should Be 0
    }

    It 'restores the selected previous configuration when the second enable fails' {
        $up = New-TestConnection 'wifi' $true 1
        $down = New-TestConnection 'ethernet' $false 0 $true
        { Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Enable } | Should Throw
        $up.Configuration.SharingEnabled | Should Be $true
        $up.Configuration.SharingConnectionType | Should Be 1
        $down.Configuration.SharingEnabled | Should Be $false
    }

    It 'disables only the selected pair' {
        $up = New-TestConnection 'wifi' $true 0
        $down = New-TestConnection 'ethernet' $true 1
        $other = New-TestConnection 'other' $true 1
        Set-IcsPair -Connections @($up,$down,$other) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Disable
        $up.Configuration.SharingEnabled | Should Be $false
        $down.Configuration.SharingEnabled | Should Be $false
        $other.Configuration.SharingEnabled | Should Be $true
        $other.Configuration.Calls.Count | Should Be 0
    }

    It 'makes no changes with WhatIf or identical adapters' {
        $up = New-TestConnection 'wifi'
        $down = New-TestConnection 'ethernet'
        Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Enable -WhatIf
        $up.Configuration.Calls.Count | Should Be 0
        { Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'wifi' -Mode Enable } | Should Throw
        $up.Configuration.Calls.Count | Should Be 0
    }

    It 'reports failure if Windows leaves sharing enabled after Disable' {
        $up = New-TestConnection 'wifi' $true 0 $false $true
        $down = New-TestConnection 'ethernet' $true 1
        { Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Disable } | Should Throw
    }

    It 'refuses to change sharing when a selected flag cannot be read' {
        $up = New-TestConnection 'wifi'
        $down = New-TestConnection 'ethernet'
        $up.Configuration | Add-Member ScriptProperty SharingEnabled { throw 'Simulated unavailable COM property' } -Force
        { Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Disable } | Should Throw
        $up.Configuration.Calls.Count | Should Be 0
        $down.Configuration.Calls.Count | Should Be 0
    }

    It 'reports a recovery failure when restoring a flag silently does nothing' {
        $up = New-TestConnection 'wifi' $true 0
        $down = New-TestConnection 'ethernet' $false 0 $true
        $up.Configuration | Add-Member ScriptMethod EnableSharing {
            param($role)
            $this.Calls += "Enable:$role"
            if (@($this.Calls | Where-Object { $_ -like 'Enable:*' }).Count -gt 1) { return }
            $this.SharingEnabled = $true
            $this.SharingConnectionType = $role
        } -Force
        $message = ''
        try { Set-IcsPair -Connections @($up,$down) -UpstreamId 'wifi' -DownstreamId 'ethernet' -Mode Enable }
        catch { $message = $_.Exception.Message }
        $message | Should Match 'Restoring previous ICS flags.*failed'
        $up.Configuration.SharingEnabled | Should Be $false
    }
}
