[CmdletBinding()]
param([ValidateSet('Check','Run','Library')][string]$Mode='Check')
$ErrorActionPreference='Stop'
$game='202.189.40.180'
$gateway='10.7.0.1'
$tag=4276
$blocks=@('0.0.0.0/2','64.0.0.0/2','128.0.0.0/2','192.0.0.0/2')
$sites=@('1.1.1.1','80.80.80.80','149.112.112.112',$game)
function Get-NieoRoutes { Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore }
function Get-NieoExit([string]$ip) {
    $route=@(Find-NetRoute -RemoteIPAddress $ip | Where-Object { $_.DestinationPrefix })
    if ($route.Count -ne 1) { throw '无法核对实际路由。' }
    $route[0]
}
function Get-NieoPlan($adapters,$routes,$exits,$proxy) {
    $tap=@($adapters | Where-Object InterfaceDescription -eq 'TAP-Windows Adapter V9')
    if ($tap.Count -ne 1 -or $tap[0].Status -notin @('Up','Disconnected')) { throw '请先断开穿梭，并确认只有一个 TAP-Windows Adapter V9。' }
    $idx=$tap[0].ifIndex
    if ($proxy) { throw '存在系统代理或 PAC，请不要叠加运行。' }
    $out=$exits[0]
    $phys=@($adapters | Where-Object { $_.ifIndex -eq $out.InterfaceIndex -and $_.HardwareInterface -and $_.Status -eq 'Up' })
    if ($phys.Count -ne 1 -or !$out.NextHop -or $out.NextHop -eq '0.0.0.0' -or $exits.Count -ne 4) { throw '未找到当前物理出口。' }
    foreach ($e in $exits) {
        if ($e.InterfaceIndex -ne $out.InterfaceIndex -or $e.NextHop -ne $out.NextHop -or $e.DestinationPrefix -ne '0.0.0.0/0') { throw '网络已经分流，停止以保护原规则。' }
    }
    foreach ($r in $routes) {
        if ($r.DestinationPrefix -in $blocks -or $r.DestinationPrefix -eq "$game/32" -or
            ($r.DestinationPrefix -in @('0.0.0.0/1','128.0.0.0/1') -and ($r.InterfaceIndex -ne $idx -or $r.NextHop -ne $gateway))) { throw '检测到现有分流规则，请断开其他 VPN，或等待旧规则过期。' }
    }
    if (!($routes | Where-Object { $_.InterfaceIndex -eq $idx -and $_.NextHop -eq $gateway -and $_.DestinationPrefix -eq '0.0.0.0/0' })) { throw '穿梭网关不匹配。' }
    [pscustomobject]@{Tap=$idx;Physical=$out.InterfaceIndex;Hop=$out.NextHop}
}
function Get-NieoState {
    $settings=Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $adapters=@(Get-NetAdapter)
    $routes=@(Get-NieoRoutes)
    $tap=@($adapters | Where-Object InterfaceDescription -eq 'TAP-Windows Adapter V9')
    if ($tap.Count -eq 1 -and $tap[0].Status -eq 'Up') {
        if (!(Get-Process -Name transocks -ErrorAction SilentlyContinue) -or !(Get-Process -Name tun2socks -ErrorAction SilentlyContinue)) { throw '无法确认穿梭进程。' }
        $up=@($adapters | Where-Object { $_.Status -eq 'Up' -and $_.HardwareInterface })
        $physical=@($routes | Where-Object { $_.DestinationPrefix -eq '0.0.0.0/0' -and $_.InterfaceIndex -in $up.ifIndex })
        if ($physical.Count -ne 1) { throw '已连接穿梭时需只有一个物理出口。请断开穿梭后重试。' }
        $exits=$physical*4
    } else { $exits=@(foreach ($ip in $sites) {Get-NieoExit $ip}) }
    Get-NieoPlan $adapters $routes $exits ($settings.ProxyEnable -or $settings.AutoConfigURL)
}
function Add-NieoLease($owned,$dest,$index,$hop) {
    $key=@{DestinationPrefix=$dest;InterfaceIndex=$index;NextHop=$hop;PolicyStore='ActiveStore'}
    $ttl=[TimeSpan]::FromSeconds(90)
    New-NetRoute @key -RouteMetric $tag -ValidLifetime $ttl -PreferredLifetime $ttl -Confirm:$false | Out-Null
    [void]$owned.Add($key)
}
function Test-NieoOwnership($key,$routes) {
    $match=@($routes | Where-Object { $_.DestinationPrefix -eq $key.DestinationPrefix -and $_.InterfaceIndex -eq $key.InterfaceIndex -and
        $_.NextHop -eq $key.NextHop -and $_.RouteMetric -eq $tag -and $_.ValidLifetime.TotalSeconds -le 91 })
    return ($match.Count -eq 1)
}
function Update-NieoLease($owned) {
    $routes=@(Get-NieoRoutes)
    $ttl=[TimeSpan]::FromSeconds(90)
    foreach ($key in $owned) {
        if (!(Test-NieoOwnership $key $routes)) { throw '临时路由被其他程序改动，请断开穿梭后重试。' }
        Set-NetRoute @key -ValidLifetime $ttl -PreferredLifetime $ttl -Confirm:$false
    }
}
function Clear-NieoLease($owned) {
    $routes=@(Get-NieoRoutes)
    foreach ($key in $owned) {
        if (Test-NieoOwnership $key $routes) {
            try { Remove-NetRoute @key -RouteMetric $tag -Confirm:$false }
            catch { Write-Warning '清理未完成，临时路由将在 90 秒内到期。' }
        }
    }
}
function Test-NieoPaths($plan) {
    foreach ($ip in $sites) {
        $expected=if ($ip -eq $game) {$plan.Tap} else {$plan.Physical}
        if ((Get-NieoExit $ip).InterfaceIndex -ne $expected) { throw '出口校验异常，请断开穿梭。' }
    }
}
function Test-NieoSocket([int]$port) {
    $tcp=New-Object Net.Sockets.TcpClient
    try {
        $t=$tcp.ConnectAsync($game,$port)
        if (!$t.Wait(5000) -or !$tcp.Connected) { return $false }
        Start-Sleep -Milliseconds 450
        return !($tcp.Client.Poll(1000,[Net.Sockets.SelectMode]::SelectRead) -and $tcp.Available -eq 0)
    } catch { return $false } finally { $tcp.Dispose() }
}
function Test-NieoOnline($plan) {
    try {
        $a=@([Net.Dns]::GetHostAddresses('chatgpt.com') | Where-Object AddressFamily -eq InterNetwork)
        if (!$a.Count) { throw 'chatgpt.com 解析失败' }
        foreach ($ip in $a) {
            if ((Get-NieoExit $ip.IPAddressToString).InterfaceIndex -ne $plan.Physical) { throw 'ChatGPT 路由异常' }
        }
        $code=& "$env:SystemRoot\System32\curl.exe" -4 --noproxy '*' --silent --show-error --max-time 8 --output NUL --write-out '%{http_code}' 'https://chatgpt.com/'
        if ($LASTEXITCODE -ne 0) { throw 'HTTPS 未接通' }
        Write-Host "ChatGPT HTTPS 返回 $code。请发消息验证实际会话。"
    } catch { Write-Warning $_.Exception.Message }
    foreach ($port in 9999,27777) {
        if (Test-NieoSocket $port) { Write-Host "游戏 $port TCP 已接通，请实际登录验证。" }
        else { Write-Warning "游戏 $port 连接未通过。" }
    }
}
function Invoke-NieoSession($plan) {
    $owned=New-Object System.Collections.ArrayList
    try {
        Write-Host '请在 5 分钟内连接穿梭电脑全局模式。已连接时自动继续。' -ForegroundColor Green
        $until=(Get-Date).AddMinutes(5)
        while ((Get-NetAdapter -InterfaceIndex $plan.Tap).Status -ne 'Up') {
            if ((Get-Date) -gt $until) { throw '等待连接超时。' }
            Start-Sleep -Milliseconds 700
        }
        $until=(Get-Date).AddSeconds(25)
        do {
            Start-Sleep -Seconds 1
            $ready=(Get-Process -Name transocks -ErrorAction SilentlyContinue) -and (Get-Process -Name tun2socks -ErrorAction SilentlyContinue) -and
                (Get-NetIPAddress -InterfaceIndex $plan.Tap -IPAddress '10.7.0.2' -AddressState Preferred -ErrorAction SilentlyContinue) -and
                (Get-NetRoute -InterfaceIndex $plan.Tap -DestinationPrefix '10.7.0.0/24' -ErrorAction SilentlyContinue)
        } until ($ready -or (Get-Date) -gt $until)
        if (!$ready) { throw '穿梭地址未就绪。' }
        if ((Get-NetAdapter -InterfaceIndex $plan.Physical).Status -ne 'Up') { throw '物理网卡已断开。' }
        Add-NieoLease $owned "$game/32" $plan.Tap $gateway
        foreach ($dest in $blocks) { Add-NieoLease $owned $dest $plan.Physical $plan.Hop }
        Update-NieoLease $owned
        Test-NieoPaths $plan
        Write-Host '分流已启用。请打开尼尔号并向 Codex 发消息。结束时先断开穿梭。' -ForegroundColor Green
        Test-NieoOnline $plan
        while ((Get-NetAdapter -InterfaceIndex $plan.Tap).Status -eq 'Up') {
            Update-NieoLease $owned
            Test-NieoPaths $plan
            foreach ($i in 1..5) {
                Start-Sleep -Seconds 3
                if ((Get-NetAdapter -InterfaceIndex $plan.Tap).Status -ne 'Up') { return }
            }
        }
    } finally {
        if ($owned.Count) {
            Clear-NieoLease $owned
            Write-Host '已停止分流。若穿梭仍在运行，请立刻断开，避免恢复全局代理。'
        }
    }
}
if ($Mode -eq 'Library') { return }
try {
    $p=Get-NieoState
    Write-Host "物理网卡编号 $($p.Physical)，穿梭网卡编号 $($p.Tap)。"
    if ($Mode -eq 'Check') { Write-Host '已完成只读检查。'; return }
    if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw '请使用启动文件并确认管理员权限。' }
    Invoke-NieoSession $p
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host $_.ScriptStackTrace
    if ($Mode -eq 'Run') { Write-Host '如果已连接穿梭，请立即断开。'; [void](Read-Host '按回车退出') }
    exit 1
}
