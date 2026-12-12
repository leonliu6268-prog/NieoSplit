$ErrorActionPreference='Stop'
$rules=@(Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore | Where-Object RouteMetric -eq 4276)
$tap=@($rules | Where-Object DestinationPrefix -eq '202.189.40.180/32')
$main=@($rules | Where-Object DestinationPrefix -like '*/2')
$dns=@(Get-DnsClientNrptRule | Where-Object DisplayName -eq 'NieoSplit-OpenAI-DNS-v1')
Write-Host "临时路由 $($rules.Count) / 5，专用 DNS 规则 $($dns.Count) / 1。"
$game=Get-Process -Name 'Nieo' -ErrorAction SilentlyContinue
$online=@(Get-NetTCPConnection -RemoteAddress '202.189.40.180' -RemotePort 27777 -State Established -ErrorAction SilentlyContinue |
    Where-Object { $_.OwningProcess -in $game.Id -and $_.LocalAddress -eq '10.7.0.2' })
if ($online.Count) { Write-Host '尼尔号已通过穿梭建立游戏连接。' -ForegroundColor Green }
else { Write-Host '暂未检测到尼尔号进服连接。' }
foreach ($site in 'chatgpt.com','codex-cloud-backend.chatgpt.com') {
    try {
        $ips=@([Net.Dns]::GetHostAddresses($site) | Where-Object AddressFamily -eq InterNetwork)
        $ok=$ips.Count -gt 0 -and $main.Count -eq 4 -and $tap.Count -eq 1
        foreach ($ip in $ips) {
            $r=Find-NetRoute -RemoteIPAddress $ip.IPAddressToString | Where-Object DestinationPrefix
            if ($r.InterfaceIndex -ne $main[0].InterfaceIndex) { $ok=$false }
        }
        $status=& "$env:SystemRoot\System32\curl.exe" --noproxy '*' -4 -sS --max-time 8 -o NUL -w '%{http_code}' "https://$site/"
        Write-Host "$site   物理出口匹配 $ok   HTTPS $status"
    } catch { Write-Warning $_.Exception.Message }
}
Write-Host 'ChatGPT 返回 200、Codex 未登录探测返回 401 表示可连通。请再实际收发一条消息。'
