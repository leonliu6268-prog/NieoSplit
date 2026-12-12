. "$PSScriptRoot\Split.ps1" -Mode Library
function Assert-Nieo($condition,$msg) { if(!$condition) {throw $msg} }
function Expect-NieoError([scriptblock]$action) {
    try { & $action | Out-Null } catch { return }
    throw '应当拒绝的操作被接受'
}
$ad=@([pscustomobject]@{ifIndex=10;InterfaceDescription='TAP-Windows Adapter V9';Status='Disconnected'},
    [pscustomobject]@{ifIndex=5;HardwareInterface=$true;Status='Up'},[pscustomobject]@{ifIndex=19;HardwareInterface=$true;Status='Up'})
$base=@([pscustomobject]@{DestinationPrefix='0.0.0.0/0';InterfaceIndex=10;NextHop=$gateway},[pscustomobject]@{DestinationPrefix='0.0.0.0/1';InterfaceIndex=10;NextHop=$gateway})
$ex=@([pscustomobject]@{DestinationPrefix='0.0.0.0/0';InterfaceIndex=5;NextHop='192.0.2.1'})*4
$p=Get-NieoPlan $ad $base $ex $false
Assert-Nieo ($p.Physical -eq 5 -and $p.Tap -eq 10) '出口不正确'
Expect-NieoError {Get-NieoPlan $ad $base $ex $true}
Expect-NieoError {Get-NieoPlan $ad ($base+@([pscustomobject]@{DestinationPrefix="$game/32"})) $ex $false}
Expect-NieoError {Get-NieoPlan $ad ($base+@([pscustomobject]@{DestinationPrefix='64.0.0.0/2'})) $ex $false}
$ad[0].Status='Disabled'
Expect-NieoError {Get-NieoPlan $ad $base $ex $false}
$ad[0].Status='Disconnected'
$script:sim=@()
$script:failAt=0
$script:count=0
function Get-NieoRoutes { $script:sim }
function New-NetRoute {
    param($DestinationPrefix,$InterfaceIndex,$NextHop,$PolicyStore,$RouteMetric,$ValidLifetime,$PreferredLifetime,$Confirm)
    $script:count++
    if ($script:count -eq $script:failAt) {throw 'simulated failure'}
    Assert-Nieo ($PolicyStore -eq 'ActiveStore' -and $ValidLifetime.TotalSeconds -eq 90) 'route must expire'
    $script:sim+=@([pscustomobject]$PSBoundParameters)
}
function Set-NetRoute {param($DestinationPrefix,$InterfaceIndex,$NextHop,$PolicyStore,$ValidLifetime,$PreferredLifetime,$Confirm)
    Assert-Nieo ($PolicyStore -eq 'ActiveStore') 'persistent update'
}
function Remove-NetRoute {param($DestinationPrefix,$InterfaceIndex,$NextHop,$PolicyStore,$RouteMetric,$Confirm)
    Assert-Nieo ($PolicyStore -eq 'ActiveStore' -and $RouteMetric -eq $tag) 'unsafe removal'
    $script:sim=@($script:sim | Where-Object DestinationPrefix -ne $DestinationPrefix)
}
function Get-NetAdapter {param($InterfaceIndex) [pscustomobject]@{Status='Up'}}
function Get-NetIPAddress {'test'}
function Get-NetRoute {'test'}
function Get-Process {'test'}
function Start-Sleep {}
function Get-NieoExit($ip) { if ($ip -eq $game) { return [pscustomobject]@{InterfaceIndex=10} }; [pscustomobject]@{InterfaceIndex=5} }
function Test-NieoOnline($plan) {
    Assert-Nieo ($script:sim.Count -eq 5 -and $script:sim[0].InterfaceIndex -eq 10 -and $script:sim[0].DestinationPrefix -eq "$game/32") 'bad game rule'
    $script:seen=$true
    throw 'simulated disconnect'
}
foreach ($fail in 1..5) {
    $script:failAt=$fail
    $script:count=0
    Expect-NieoError {Invoke-NieoSession $p}
    Assert-Nieo ($script:sim.Count -eq 0 -and $script:count -eq $fail) 'rollback failed'
}
$script:failAt=0
$script:seen=$false
Expect-NieoError {Invoke-NieoSession $p}
Assert-Nieo ($script:seen -and $script:sim.Count -eq 0) 'session rollback failed'
$owned=New-Object System.Collections.ArrayList
Add-NieoLease $owned $blocks[0] 5 $p.Hop
$script:sim[0].RouteMetric=888
Expect-NieoError {Update-NieoLease $owned}
Clear-NieoLease $owned
Assert-Nieo ($script:sim.Count -eq 1) 'foreign route removed'
'PASS - dual adapters, conflicts, partial failures, game route, disconnect, ownership'
