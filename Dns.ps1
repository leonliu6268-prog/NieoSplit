[CmdletBinding()]
param([ValidateSet('Check','Apply','Remove')][string]$Mode='Check')
$ErrorActionPreference='Stop'
$label='NieoSplit-OpenAI-DNS-v1'
$mark='NieoSplit 451937c5-45de-4b18-a8d9-48442d70c2a5'
$zones=@(foreach ($domain in 'chatgpt.com','openai.com','oaistatic.com','oaiusercontent.com') { $domain; ".$domain" })
function Get-NieoDnsRule {
    Get-DnsClientNrptRule | Where-Object { $_.DisplayName -eq $label -and $_.Comment -eq $mark }
}
function Remove-NieoDnsRule($rule) {
    if ($rule.DisplayName -ne $label -or $rule.Comment -ne $mark -or ($rule.NameServers -join ',') -ne '1.1.1.1' -or
        (Compare-Object @($rule.Namespace) $zones)) { throw '规则已被更改，保留现状。' }
    Remove-DnsClientNrptRule -Name $rule.Name -Force
}
function Test-NieoChat {
    foreach ($i in 1..3) {
        $code=& "$env:SystemRoot\System32\curl.exe" -4 --noproxy '*' --silent --max-time 7 --output NUL --write-out '%{http_code}' https://chatgpt.com/
        if ($LASTEXITCODE -eq 0 -and $code -match '^[234]\d\d$') { Write-Host "ChatGPT HTTPS $code"; return }
        Start-Sleep -Seconds 2
    }
    throw 'ChatGPT 新连接失败。'
}
try {
    $existing=@(Get-NieoDnsRule)
    if ($Mode -eq 'Check') { Write-Host "本工具的域名解析规则数量 $($existing.Count)"; return }
    if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw '需要管理员权限。' }
    if ($Mode -eq 'Remove') {
        foreach ($item in $existing) { Remove-NieoDnsRule $item }
        if (@(Get-NieoDnsRule).Count) { throw '移除未完成。' }
        Write-Host '已确认本工具的 DNS 规则不存在。'
    } elseif ($existing.Count) {
        Write-Host '规则已存在，未重复添加。'
        Test-NieoChat
    } else {
        if (@(Get-DnsClientNrptPolicy -Effective).Count -or @(Get-DnsClientNrptRule).Count) { throw '已有其他域名策略，请先核对，未作更改。' }
        $answer=Resolve-DnsName -Server '1.1.1.1' -Name 'chatgpt.com' -Type A -DnsOnly -QuickTimeout
        if (!($answer | Where-Object IPAddress)) { throw '指定 DNS 未响应。' }
        $rule=Add-DnsClientNrptRule -DisplayName $label -Comment $mark -Namespace $zones -NameServers '1.1.1.1' -PassThru
        try {
            Start-Sleep -Seconds 2
            Test-NieoChat
            Write-Host '规则已生效。移除时请运行 Restore-DNS.cmd。'
        } catch {
            Remove-NieoDnsRule $rule
            throw
        }
    }
    Start-Sleep -Seconds 3
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host $_.ScriptStackTrace
    [void](Read-Host '按回车退出')
    exit 1
}
