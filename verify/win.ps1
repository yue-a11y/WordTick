param(
    [ValidateSet('rect', 'shot', 'drag', 'click', 'rightclick', 'menuexit', 'move', 'place', 'exit', 'pause',
             'uia', 'clickname', 'type', 'typeto', 'keys', 'paste', 'foreground', 'taskbar')] [string]$Action = 'rect',
    [long]$Hwnd = 0,
    [int]$X = 0, [int]$Y = 0, [int]$X2 = 0, [int]$Y2 = 0,
    [string]$Out = "$env:TEMP\wordtick-shot.png",
    [string]$Runtime = "",
    [string]$Name = "",
    [string]$Text = "",
    [int]$DelayMs = 120,
    [switch]$Enter
)

# WSL 捕获 stdout 时按 UTF-8 输出，UIA 里的中文单词 / 释义不会被控制台代码页弄坏
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false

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
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool ReleaseCapture();
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  public const uint LEFTDOWN = 0x0002, LEFTUP = 0x0004, RIGHTDOWN = 0x0008, RIGHTUP = 0x0010;
  public struct RECT { public int L, T, R, B; }
}
"@
[void][Wt]::SetProcessDPIAware()
Add-Type -AssemblyName System.Drawing

function Read-RuntimeJson {
    # 应用每次用临时文件 + 覆盖方式落盘，极小概率会读到空文件；读失败时短暂重试
    param([string]$Path)
    for ($i = 0; $i -lt 10; $i++) {
        try {
            if (Test-Path $Path) {
                $raw = Get-Content -Raw -Encoding UTF8 $Path
                if (-not [string]::IsNullOrWhiteSpace($raw)) { return ($raw | ConvertFrom-Json) }
            }
        } catch { }
        Start-Sleep -Milliseconds 100
    }
    throw "runtime.json 读取失败（重试 10 次）: $Path"
}

function Get-CardHwnd {
    # 用 runtime.json 里的 pid 定位；WordTick 只有一个可见的顶层窗口（380 DIP 宽）
    $runtimePath = $Runtime
    if (-not $runtimePath) { $runtimePath = Join-Path $env:LOCALAPPDATA 'WordTick\runtime.json' }
    if (-not (Test-Path $runtimePath)) { return [IntPtr]::Zero }
    $rt = Read-RuntimeJson $runtimePath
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

function Get-RuntimePath {
    if ($Runtime) { return $Runtime }
    return (Join-Path $env:LOCALAPPDATA 'WordTick\runtime.json')
}

function Get-UiaElements {
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    $runtimePath = Get-RuntimePath
    if (-not (Test-Path $runtimePath)) { throw "找不到 runtime.json: $runtimePath" }
    $rt = Read-RuntimeJson $runtimePath
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$rt.pid)
    $elements = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
        [System.Windows.Automation.TreeScope]::Descendants, $cond)
    $list = @()
    foreach ($el in $elements) {
        try {
            $r = $el.Current.BoundingRectangle
            $value = ''
            try {
                $vp = $el.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
                $value = [string]$vp.Current.Value
            } catch { }
            $list += [pscustomobject]@{
                name       = [string]$el.Current.Name
                type       = ([string]$el.Current.ControlType.ProgrammaticName) -replace '^ControlType\.', ''
                automationId = [string]$el.Current.AutomationId
                focusable  = [bool]$el.Current.IsKeyboardFocusable
                focused    = [bool]$el.Current.HasKeyboardFocus
                enabled    = [bool]$el.Current.IsEnabled
                offscreen  = [bool]$el.Current.IsOffscreen
                value      = $value
                x = [int]$r.X; y = [int]$r.Y; w = [int]$r.Width; h = [int]$r.Height
            }
        } catch { }
    }
    return $list
}

function Set-CursorReliable([int]$cx, [int]$cy) {
    # 先释放可能残留的左键捕获，再从远处移动过来（触发真实 WM_MOUSEMOVE），
    # 但不要在目标点停留超过 hover 时间，否则 ToolTip 弹窗会盖住按钮、吞掉点击。
    [Wt]::mouse_event([Wt]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
    [void][Wt]::ReleaseCapture()
    Start-Sleep -Milliseconds 60
    $h = [Wt]::GetSystemMetrics(1)
    [void][Wt]::SetCursorPos(40, [int]($h / 2))
    Start-Sleep -Milliseconds 120
    [void][Wt]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 120
}

function Invoke-ClickAt([int]$cx, [int]$cy) {
    Set-CursorReliable $cx $cy
    [Wt]::mouse_event([Wt]::LEFTDOWN, 0, 0, 0, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [Wt]::mouse_event([Wt]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
}

# 用于已经打开的右键菜单：不能先把光标移到远处，否则菜单会关
function Invoke-ClickAtDirect([int]$cx, [int]$cy) {
    [void][Wt]::SetCursorPos($cx, $cy)
    Start-Sleep -Milliseconds 120
    [Wt]::mouse_event([Wt]::LEFTDOWN, 0, 0, 0, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [Wt]::mouse_event([Wt]::LEFTUP, 0, 0, 0, [IntPtr]::Zero)
}

# 按 UIA 名字 / AutomationId 找元素（只返回可见的）
function Get-UiaNamedElement([string]$ElementName) {
    $el = Get-UiaElements | Where-Object {
        ($_.name -eq $ElementName -or $_.automationId -eq $ElementName -or $_.automationId -eq ('Result-' + $ElementName)) -and -not $_.offscreen
    } | Select-Object -First 1
    if (-not $el) { throw "找不到 UIA 元素: $ElementName" }
    return $el
}

# 逐字符发送（模拟慢敲）；SendKeys 的特殊字符用 {} 转义
function Send-SlowText([string]$Value, [int]$Ms) {
    Add-Type -AssemblyName System.Windows.Forms
    $special = '+^%~(){}[]'
    foreach ($ch in $Value.ToCharArray()) {
        $c = [string]$ch
        if ($special.Contains($c)) { [System.Windows.Forms.SendKeys]::SendWait('{' + $c + '}') }
        else { [System.Windows.Forms.SendKeys]::SendWait($c) }
        if ($Ms -gt 0) { Start-Sleep -Milliseconds $Ms }
    }
}

if ($Hwnd -eq 0) { $Hwnd = Get-CardHwnd }
if ($Hwnd -eq 0 -and @('shot', 'foreground', 'type', 'typeto', 'keys', 'paste', 'uia', 'clickname') -notcontains $Action) { throw '找不到 WordTick 窗口' }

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
    'place' {
        # 物理像素坐标；不动大小、不改 Z 序、不激活窗口
        [void][Wt]::SetWindowPos([IntPtr]$Hwnd, [IntPtr]::Zero, $X, $Y, 0, 0, 0x0001 -bor 0x0004 -bor 0x0010)
        "placed $X,$Y"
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
        Invoke-ClickAt $X $Y
        "clicked $X,$Y"
    }
    'exit' {
        # 卡片右上角「退出 ✕」相对窗口左上角的偏移（380 DIP 宽、无常驻横幅时实测）
        $cx = $rect.L + 474
        $cy = $rect.T + 59
        Invoke-ClickAt $cx $cy
        "clicked exit at $cx,$cy (window $($rect.L),$($rect.T))"
    }
    'pause' {
        # 「暂停 / ▶ 继续」按钮在「退出 ✕」左边：窗口 380 DIP 宽，右内边距 36、退出 58、间距 6、暂停 58
        # 按钮中心 x = 380 - 36 - 58 - 6 - 29 = 251 DIP；y = 上内边距 32 + 按钮高 24/2 = 44 DIP
        $scale = ($rect.R - $rect.L) / 380.0
        $cx = [int]($rect.L + 251.0 * $scale)
        $cy = [int]($rect.T + 44.0 * $scale)
        Invoke-ClickAt $cx $cy
        "clicked pause at $cx,$cy (window $($rect.L),$($rect.T), scale $scale)"
    }
    'drag' {
        Set-CursorReliable $X $Y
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
    'uia' {
        Get-UiaElements | ConvertTo-Json -Depth 4
    }
    'clickname' {
        if (-not $Name) { throw 'clickname 需要 -Name' }
        $el = Get-UiaNamedElement $Name
        $cx = [int]($el.x + $el.w / 2)
        $cy = [int]($el.y + $el.h / 2)
        Invoke-ClickAt $cx $cy
        "clicked '$Name' at $cx,$cy (rect $($el.x),$($el.y),$($el.w)x$($el.h))"
    }
    'typeto' {
        if (-not $Name) { throw 'typeto 需要 -Name' }
        $el = Get-UiaNamedElement $Name
        $cx = [int]($el.x + $el.w / 2)
        $cy = [int]($el.y + $el.h / 2)
        Invoke-ClickAt $cx $cy
        Start-Sleep -Milliseconds 350
        Send-SlowText $Text $DelayMs
        if ($Enter) {
            Start-Sleep -Milliseconds 120
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
        }
        "typed '$Text' into '$Name' at $cx,$cy delay=$DelayMs enter=$($Enter.IsPresent)"
    }
    'keys' {
        if ($Name) {
            $el = Get-UiaNamedElement $Name
            Invoke-ClickAt ([int]($el.x + $el.w / 2)) ([int]($el.y + $el.h / 2))
            Start-Sleep -Milliseconds 250
        }
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.SendKeys]::SendWait($Text)
        "sent keys: $Text"
    }
    'rightclick' {
        Set-CursorReliable $X $Y
        [Wt]::mouse_event([Wt]::RIGHTDOWN, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 80
        [Wt]::mouse_event([Wt]::RIGHTUP, 0, 0, 0, [IntPtr]::Zero)
        "right-clicked $X,$Y"
    }
    'menuexit' {
        # 右键打开上下文菜单，然后在同一个进程里点「退出 WordTick」
        Set-CursorReliable $X $Y
        [Wt]::mouse_event([Wt]::RIGHTDOWN, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 80
        [Wt]::mouse_event([Wt]::RIGHTUP, 0, 0, 0, [IntPtr]::Zero)
        $el = $null
        for ($i = 0; $i -lt 15 -and -not $el; $i++) {
            Start-Sleep -Milliseconds 200
            try {
                $el = Get-UiaElements | Where-Object { $_.automationId -eq 'MenuExit' -or $_.name -eq '退出 WordTick' } | Select-Object -First 1
            } catch { }
        }
        if (-not $el) { throw '右键菜单没有出现 / 找不到 MenuExit' }
        $cx = [int]($el.x + $el.w / 2)
        $cy = [int]($el.y + $el.h / 2)
        Invoke-ClickAtDirect $cx $cy
        "menuexit clicked at $cx,$cy (rect $($el.x),$($el.y),$($el.w)x$($el.h))"
    }
    'type' {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.SendKeys]::SendWait($Text)
        "typed keys: $Text"
    }
    'paste' {
        Add-Type -AssemblyName System.Windows.Forms
        $ok = $false
        for ($i = 0; $i -lt 10; $i++) {
            try { [System.Windows.Forms.Clipboard]::SetText($Text); $ok = $true; break }
            catch { Start-Sleep -Milliseconds 120 }
        }
        if (-not $ok) { throw '剪贴板写入失败' }
        Start-Sleep -Milliseconds 120
        [System.Windows.Forms.SendKeys]::SendWait('^v')
        "pasted: $Text"
    }
    'foreground' {
        $h = [Wt]::GetForegroundWindow()
        $fgPid = 0
        [void][Wt]::GetWindowThreadProcessId($h, [ref]$fgPid)
        $proc = Get-Process -Id $fgPid -ErrorAction SilentlyContinue
        $sb = New-Object System.Text.StringBuilder 512
        [void][Wt]::GetWindowText($h, $sb, 512)
        [pscustomobject]@{
            hwnd = [int64]$h
            pid = $fgPid
            process = if ($proc) { $proc.ProcessName } else { '' }
            title = $sb.ToString()
        } | ConvertTo-Json -Compress
    }
    'taskbar' {
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        $tray = [Wt]::FindWindow('Shell_TrayWnd', $null)
        $names = @()
        if ($tray -ne [IntPtr]::Zero) {
            $trayEl = [System.Windows.Automation.AutomationElement]::FromHandle($tray)
            $btnCond = New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
                [System.Windows.Automation.ControlType]::Button)
            $btns = $trayEl.FindAll([System.Windows.Automation.TreeScope]::Descendants, $btnCond)
            foreach ($b in $btns) {
                try { $names += [string]$b.Current.Name } catch { }
            }
        }
        $ex = [Wt]::GetWindowLong([IntPtr]$Hwnd, -20)
        "taskbar_buttons=" + (($names | Where-Object { $_ }) -join ' | ')
        "wordtick_in_taskbar=" + [bool](@($names | Where-Object { $_ -match 'WordTick' }).Count -gt 0)
        "exstyle=0x{0:X8} toolwindow={1} appwindow={2}" -f $ex, [bool]($ex -band 0x80), [bool]($ex -band 0x40000)
    }
}
