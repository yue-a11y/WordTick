param(
    [Parameter(Mandatory = $true)] [string]$DataDir,
    [int]$IntervalSeconds = 60,
    [string]$SourceRoot = ''
)

# 验收辅助：把仓库里的 app/WordTick.ps1 复制到临时运行目录（保证 UTF-8 BOM），
# 再用唯一的 -DataDir 拉起一个隔离实例。脚本会打印本次拉起的 pid / Path / CommandLine，
# 之后清理请交给 verify/proc.ps1 -Action stop -Tag <同一个 DataDir>。
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false

if (-not $SourceRoot) { $SourceRoot = Split-Path -Parent $PSScriptRoot }
$app = Join-Path $SourceRoot 'app\WordTick.ps1'
if (-not (Test-Path $app)) { throw "找不到 $app" }

New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
$runDir = Join-Path $env:TEMP ('WordTick-dev-' + [IO.Path]::GetFileName($DataDir))
New-Item -ItemType Directory -Force -Path $runDir | Out-Null
$scriptDst = Join-Path $runDir 'WordTick.ps1'
Copy-Item -Force $app $scriptDst

# PowerShell 5.1 读无 BOM 的 UTF-8 会把中文当 ANSI
$bytes = [IO.File]::ReadAllBytes($scriptDst)
if (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) {
    [IO.File]::WriteAllBytes($scriptDst, [byte[]](0xEF, 0xBB, 0xBF) + $bytes)
}

$argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $scriptDst +
           '" -DataDir "' + $DataDir + '" -AllowMultiple -IntervalSeconds ' + $IntervalSeconds
$p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 400

$c = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)" -ErrorAction SilentlyContinue
if (-not $c) { throw "刚拉起的 pid $($p.Id) 不存在" }
if ([string]$c.CommandLine -notmatch '-File' -or [string]$c.CommandLine -notmatch 'WordTick\.ps1') {
    throw "刚拉起的进程 CommandLine 不像 WordTick: $($c.CommandLine)"
}
[pscustomobject]@{
    pid         = [int]$p.Id
    path        = [string]$c.ExecutablePath
    commandLine = [string]$c.CommandLine
    dataDir     = $DataDir
    runScript   = $scriptDst
    log         = (Join-Path $DataDir 'wordtick.log')
} | ConvertTo-Json -Compress
