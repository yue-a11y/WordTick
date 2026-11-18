param(
    [string]$Dest = '',
    [string]$SourceRoot = '',
    [string]$BuildDir = '',
    [switch]$Start,
    [switch]$Force,
    [switch]$NoDesktopShortcut
)

$ErrorActionPreference = 'Stop'

if (-not $SourceRoot) { $SourceRoot = $PSScriptRoot }
$appSrc = Join-Path $SourceRoot 'app'
$ps1Src = Join-Path $appSrc 'WordTick.ps1'
$csSrc  = Join-Path $appSrc 'Launcher.cs'
$icoSrc = Join-Path $appSrc 'WordTick.ico'

if (-not (Test-Path $ps1Src)) { throw "找不到源文件: $ps1Src" }
if (-not $Dest) { $Dest = Join-Path $env:USERPROFILE 'WordTick' }
# 构建输出目录：只用来编译，程序运行时不依赖它，可以随时整个删掉
if (-not $BuildDir) { $BuildDir = Join-Path $env:TEMP 'WordTick-build' }

New-Item -ItemType Directory -Force -Path $Dest | Out-Null
if (Test-Path $BuildDir) { Remove-Item -Recurse -Force $BuildDir }
New-Item -ItemType Directory -Force -Path $BuildDir | Out-Null

# 1) 复制脚本到构建目录，并保证 UTF-8 BOM
#    （PowerShell 5.1 读无 BOM 的 UTF-8 会把中文读坏，直接 parse error）
$ps1Build = Join-Path $BuildDir 'WordTick.ps1'
Copy-Item -Force $ps1Src $ps1Build
$bytes = [System.IO.File]::ReadAllBytes($ps1Build)
if (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) {
    $bom = [byte[]](0xEF, 0xBB, 0xBF)
    [System.IO.File]::WriteAllBytes($ps1Build, [byte[]]($bom + $bytes))
}

# 2) 编译启动器（.NET Framework 自带 csc，不需要装任何东西）
$exeBuild = Join-Path $BuildDir 'WordTick.exe'
$icoBuild = Join-Path $BuildDir 'WordTick.ico'
if (Test-Path $icoSrc) { Copy-Item -Force $icoSrc $icoBuild }

$cscCandidates = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $cscCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $csc) { throw '找不到 .NET Framework 编译器 csc.exe' }

$cscArgs = @('/nologo', '/target:winexe', "/out:$exeBuild", $csSrc)
if (Test-Path $icoBuild) { $cscArgs += "/win32icon:$icoBuild" }
& $csc $cscArgs | Out-Null
if (-not (Test-Path $exeBuild)) { throw '启动器编译失败' }

# 3) 把编译产物装进固定目录（之后程序只从固定目录运行，跟构建目录无关）
$exe = Join-Path $Dest 'WordTick.exe'
$ps1Dst = Join-Path $Dest 'WordTick.ps1'
$icoDst = Join-Path $Dest 'WordTick.ico'
Copy-Item -Force $exeBuild $exe
Copy-Item -Force $ps1Build $ps1Dst
if (Test-Path $icoBuild) { Copy-Item -Force $icoBuild $icoDst }

$readme = Join-Path $SourceRoot 'README.md'
if (Test-Path $readme) { Copy-Item -Force $readme (Join-Path $Dest 'README.md') }

# 4) 桌面快捷方式：名字和程序名一致，指向固定目录里的 exe
$lnk = ''
$lnkTarget = ''
if (-not $NoDesktopShortcut) {
    $desktop = [Environment]::GetFolderPath('Desktop')
    if (-not (Test-Path $desktop)) { throw "找不到桌面目录: $desktop" }
    $lnk = Join-Path $desktop 'WordTick.lnk'
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($lnk)
    $sc.TargetPath = $exe
    $sc.WorkingDirectory = $Dest
    $sc.IconLocation = "$exe,0"
    $sc.Description = 'WordTick · 四级高频词桌面卡片'
    $sc.WindowStyle = 1
    $sc.Save()

    # 回读校验：快捷方式必须指向固定目录里这份 exe
    $check = $shell.CreateShortcut($lnk)
    $lnkTarget = [string]$check.TargetPath
    if (-not (Test-Path $lnkTarget)) { throw "快捷方式目标不存在: $lnkTarget" }
    if ($lnkTarget -ne $exe) { throw "快捷方式指向了意外位置: $lnkTarget（期望 $exe）" }
}

"固定目录:       $Dest"
"构建输出目录:   $BuildDir  (可随时删除)"
if ($lnk) {
    "桌面快捷方式:   $lnk"
    "快捷方式目标:   $lnkTarget"
}
if ($Start) {
    Start-Process -FilePath $exe -WorkingDirectory $Dest
    "已启动:         $exe"
}
