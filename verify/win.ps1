param(
    [ValidateSet('rect', 'shot', 'drag', 'click', 'move', 'exit', 'pause')] [string]$Action = 'rect',
    [long]$Hwnd = 0,
    [int]$X = 0, [int]$Y = 0, [int]$X2 = 0, [int]$Y2 = 0,
    [string]$Out = "$env:TEMP\wordtick-shot.png",
    [string]$Runtime = ""
)

# 全程以物理像素工作：本机 2560x1600 @150%，PowerShell 默认按 1707x1067 虚拟化，
# 不声明 DPI aware 的话截图会被裁掉右侧 1/3，鼠标坐标也会错位。
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class Wt {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  public const uint LEFTDOWN = 0x0002, LEFTUP = 0x0004;
  public struct RECT { public int L, T, R, B; }
}
"@
[void][Wt]::SetProcessDPIAware()
Add-Type -AssemblyName System.Drawing

function Get-CardHwnd {
    # 用 runtime.json 里的 pid 定位；WordTick 只有一个可见的顶层窗口（380 DIP 宽）
    $runtimePath = $Runtime
    if (-not $runtimePath) { $runtimePath = Join-Path $env:LOCALAPPDATA 'WordTick\runtime.json' }
    if (-not (Test-Path $runtimePath)) { return [IntPtr]::Zero }
    $rt = Get-Content -Raw -Encoding UTF8 $runtimePath | ConvertFrom-Json
    $script:targetPid = [int]$rt.pid
    $script:target = [IntPtr]::Zero

    $cb = [Wt+EnumProc] {
        param($h, $l)
        $procId = 0
        [void][Wt]::GetWindowThreadProcessId($h, [ref]$procId)
        if ($procId -ne $script:targetPid) { return $true }
        if (-not [Wt]::IsWindowVisible($h)) { return $true }
        $r = New-Object Wt+RECT
        [void][Wt]::GetWindowRect($h, [ref]$r)
        $w = $r.R - $r.L; $ht = $r.B - $r.T
        if ($w -gt 300 -and $w -lt 1200 -and $ht -gt 100 -and $ht -lt 900) {
            $script:target = $h
            return $false
        }
        return $true
    }
    [void][Wt]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:target
}

if ($Hwnd -eq 0) { $Hwnd = Get-CardHwnd }
if ($Hwnd -eq 0 -and $Action -ne 'shot') { throw '找不到 WordTick 窗口' }

$rect = New-Object Wt+RECT
if ($Hwnd -ne 0) { [void][Wt]::GetWindowRect([IntPtr]$Hwnd, [ref]$rect) }

switch ($Action) {
    'rect' {
        "hwnd=$Hwnd rect=$($rect.L),$($rect.T),$($rect.R),$($rect.B) size=$($rect.R-$rect.L)x$($rect.B-$rect.T) screen=$([Wt]::GetSystemMetrics(0))x$([Wt]::GetSystemMetrics(1))"
    }
    'move' {
        [void][Wt]::SetCursorPos($X, $Y)
        "moved $X,$Y"
    }
    'shot' {
        $w = [Wt]::GetSystemMetrics(0); $h = [Wt]::GetSystemMetrics(1)
        $bmp = New-Object System.Drawing.Bitmap $w, $h
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen(0, 0, 0, 0, (New-Object System.Drawing.Size $w, $h))
        $bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
        "saved $Out ${w}x${h}"
    }
    'click' {
        [void][Wt]::SetCursorPos($X, $Y)
        Start-Sleep -Milliseconds 120
        [Wt]::mouse_event([Wt]::LEFTDOWN, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 80
        [Wt]::mouse_event([Wt]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
        "clicked $X,$Y"
    }
    'exit' {
        # 卡片右上角「退出 ✕」相对窗口左上角的偏移（380 DIP 宽、无常驻横幅时实测）
        $cx = $rect.L + 474
        $cy = $rect.T + 59
        [void][Wt]::SetCursorPos($cx, $cy)
        Start-Sleep -Milliseconds 150
        [Wt]::mouse_event([Wt]::LEFTDOWN, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 90
        [Wt]::mouse_event([Wt]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
        "clicked exit at $cx,$cy (window $($rect.L),$($rect.T))"
    }
    'pause' {
        # 「暂停 / ▶ 继续」按钮在「退出 ✕」左边：窗口 380 DIP 宽，右内边距 36、退出 58、间距 6、暂停 58
        # 按钮中心 x = 380 - 36 - 58 - 6 - 29 = 251 DIP；y = 上内边距 32 + 按钮高 24/2 = 44 DIP
        $scale = ($rect.R - $rect.L) / 380.0
        $cx = [int]($rect.L + 251.0 * $scale)
        $cy = [int]($rect.T + 44.0 * $scale)
        [void][Wt]::SetCursorPos($cx, $cy)
        Start-Sleep -Milliseconds 150
        [Wt]::mouse_event([Wt]::LEFTDOWN, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 90
        [Wt]::mouse_event([Wt]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
        "clicked pause at $cx,$cy (window $($rect.L),$($rect.T), scale $scale)"
    }
    'drag' {
        [void][Wt]::SetCursorPos($X, $Y)
        Start-Sleep -Milliseconds 120
        [Wt]::mouse_event([Wt]::LEFTDOWN, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 150
        for ($i = 1; $i -le 30; $i++) {
            $nx = [int]($X + ($X2 - $X) * $i / 30)
            $ny = [int]($Y + ($Y2 - $Y) * $i / 30)
            [void][Wt]::SetCursorPos($nx, $ny)
            Start-Sleep -Milliseconds 25
        }
        Start-Sleep -Milliseconds 200
        [Wt]::mouse_event([Wt]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
        "dragged $X,$Y -> $X2,$Y2"
    }
}
