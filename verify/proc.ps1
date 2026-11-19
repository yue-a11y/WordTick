param(
    [ValidateSet('list', 'stop')] [string]$Action = 'list',
    [string]$Tag = ''
)

# 测试进程清理只按可验证的同一性：
#   - 候选：powershell.exe，CommandLine 里确实有 -File <...>WordTick.ps1
#   - 指定 -Tag 时，CommandLine 还必须包含本次测试唯一的 DataDir（或脚本路径）
#   - 先打印 pid / ExecutablePath / CommandLine，确认后再按 pid 结束
# 明确不使用 runtime.json、win.ps1 输出、前台窗口里的 pid，也不按进程名模糊匹配。
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false

function Get-WordTickCandidates {
    $list = @()
    $procs = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'"
    foreach ($p in $procs) {
        $cmd = [string]$p.CommandLine
        # 只认 -File 的第一个参数（带引号或不带引号的单 token）；
        # 不能用 [^"]* 跨过后续 -Tag，否则 proc.ps1 自己的命令行也会被当成 WordTick。
        $m = [regex]::Match($cmd, '-File\s+(?:"([^"]+)"|(\S+))')
        if (-not $m.Success) { continue }
        $scriptPath = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        if ([IO.Path]::GetFileName($scriptPath) -ne 'WordTick.ps1') { continue }
        if ($Tag -and $cmd.IndexOf($Tag, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        $list += [pscustomobject]@{
            pid         = [int]$p.ProcessId
            path        = [string]$p.ExecutablePath
            script      = $scriptPath
            commandLine = $cmd
        }
    }
    return @($list)
}

$candidates = @(Get-WordTickCandidates)
"tag=$Tag action=$Action candidates=$($candidates.Count)"
foreach ($c in $candidates) {
    $c | ConvertTo-Json -Compress
}

if ($Action -eq 'stop') {
    if (-not $Tag) { throw 'stop 必须给 -Tag（本次拉起的唯一 DataDir 或脚本路径），否则拒绝结束进程' }
    if ($candidates.Count -eq 0) { throw '没有 CommandLine 匹配该 Tag 的 WordTick 实例' }
    if ($candidates.Count -gt 1) {
        throw "CommandLine 匹配该 Tag 的实例不止一个（$($candidates.Count) 个），先人工确认再说"
    }
    $c = $candidates[0]
    if (-not $c.path -or -not (Test-Path $c.path)) { throw "候选进程的 ExecutablePath 不可验证: $($c.path)" }
    if ($c.commandLine.IndexOf($Tag, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        throw 'Tag 不在候选进程的 CommandLine 里，拒绝结束'
    }
    "CONFIRMED pid=$($c.pid) path=$($c.path) tag=$Tag"
    "CONFIRMED script=$($c.script)"
    "CONFIRMED commandLine=$($c.commandLine)"
    Stop-Process -Id $c.pid -Force
    Start-Sleep -Milliseconds 500
    $still = Get-Process -Id $c.pid -ErrorAction SilentlyContinue
    if ($still) { throw "pid $($c.pid) 仍然存在" }
    "STOPPED pid=$($c.pid)"
}
