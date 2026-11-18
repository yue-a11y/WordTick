<#
  WordTick — 四级高频词桌面卡片
  Windows / WPF / PowerShell 5.1，无第三方依赖。

  词表：ECDICT（MIT）中 tag 含 cet4 的词条，按 COCA 语料库词频排名从高到低排列。
        启动时联网获取，见 README.md「词表来源」一节。
#>
param(
    [int]$IntervalSeconds = 60,
    [string]$SourceUrl = 'https://cdn.jsdelivr.net/gh/ericffu/cihua-story-cards@main/assets/vocabulary/cet4.json',
    [string]$MirrorUrl = 'https://gcore.jsdelivr.net/gh/ericffu/cihua-story-cards@main/assets/vocabulary/cet4.json',
    [string]$FallbackUrl = 'https://raw.githubusercontent.com/ericffu/cihua-story-cards/main/assets/vocabulary/cet4.json',
    [int]$MinFrequencyRank = 2000,
    [string]$DataDir = '',
    [switch]$AllowMultiple
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Off

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Net.Http
Add-Type -AssemblyName System.IO.Compression
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

if ($IntervalSeconds -lt 2) { $IntervalSeconds = 2 }

# ---------------------------------------------------------------- 数据目录
if (-not $DataDir) {
    if ($env:WORDTICK_HOME) { $DataDir = $env:WORDTICK_HOME }
    elseif ($env:LOCALAPPDATA) { $DataDir = Join-Path $env:LOCALAPPDATA 'WordTick' }
    else { $DataDir = Join-Path $env:TEMP 'WordTick' }
}
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null

$script:dataDir     = $DataDir
$script:cachePath   = Join-Path $DataDir 'wordlist.json'
$script:cacheMeta   = Join-Path $DataDir 'wordlist.meta.json'
$script:statePath   = Join-Path $DataDir 'state.json'
$script:runtimePath = Join-Path $DataDir 'runtime.json'
$script:logPath     = Join-Path $DataDir 'wordtick.log'
$script:utf8        = New-Object System.Text.UTF8Encoding($false)

# ---------------------------------------------------------------- 单实例
$script:mutex = $null
if (-not $AllowMultiple) {
    $tag = [System.BitConverter]::ToString(
        [System.Security.Cryptography.MD5]::Create().ComputeHash(
            [System.Text.Encoding]::UTF8.GetBytes($DataDir.ToLowerInvariant()))
    ).Replace('-', '').Substring(0, 10)
    # 用 WaitOne(0) 判断，而不是 Mutex 构造函数的 created 标志：
    # created 只说明"内核对象是否新建"，被强杀后留下的对象会让第二次启动误判。
    $script:mutex = New-Object System.Threading.Mutex($false, "Local\WordTick-$tag")
    $owned = $false
    try { $owned = $script:mutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) {
        exit 0
    }
}

# ---------------------------------------------------------------- 工具函数
function Add-Log {
    param([string]$Level, [string]$Message)
    try {
        if (Test-Path $script:logPath) {
            if ((Get-Item $script:logPath).Length -gt 512KB) {
                Move-Item -Force $script:logPath "$($script:logPath).1"
            }
        }
        $line = '{0} {1,-5} {2}' -f ([DateTimeOffset]::Now.ToString('yyyy-MM-dd HH:mm:ss')), $Level, $Message
        [System.IO.File]::AppendAllText($script:logPath, $line + "`r`n", $script:utf8)
    } catch { }
}

# 启动阶段的致命错误不要静默消失：写日志 + 弹窗（不会无提示地崩掉）
trap {
    $msg = '{0} @ line {1}' -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber
    try { Add-Log 'FATAL' $msg } catch { }
    try {
        [System.Windows.MessageBox]::Show("WordTick 启动失败：`n$msg", 'WordTick', 'OK', 'Error') | Out-Null
    } catch { }
    exit 1
}

function Read-Text([string]$Path) {
    try {
        if (-not (Test-Path $Path)) { return $null }
        return [System.IO.File]::ReadAllText($Path, $script:utf8)
    } catch { return $null }
}

function Write-Text([string]$Path, [string]$Text) {
    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, $Text, $script:utf8)
    [System.IO.File]::Copy($tmp, $Path, $true)
    Remove-Item -Force $tmp -ErrorAction SilentlyContinue
}

function Read-Json([string]$Path) {
    $txt = Read-Text $Path
    if ([string]::IsNullOrWhiteSpace($txt)) { return $null }
    try { return ($txt | ConvertFrom-Json) } catch { return $null }
}

function Save-State {
    try {
        $payload = [ordered]@{
            version         = 1
            next_index      = [int]$script:stateNext
            words_count     = [int]$script:words.Count
            interval_seconds= $IntervalSeconds
            last_word       = [string]$script:lastWord
            updated_utc     = [DateTimeOffset]::UtcNow.ToString('o')
        }
        Write-Text $script:statePath ($payload | ConvertTo-Json -Compress)
    } catch { Add-Log 'ERROR' "save state failed: $($_.Exception.Message)" }
}

function Save-Runtime {
    try {
        $win = $script:win
        $rect = $null
        if ($win) {
            $rect = [ordered]@{
                left   = [int][Math]::Round($win.Left)
                top    = [int][Math]::Round($win.Top)
                width  = [int][Math]::Round($win.ActualWidth)
                height = [int][Math]::Round($win.ActualHeight)
            }
        }
        $payload = [ordered]@{
            pid         = $PID
            status      = [string]$script:statusKind
            word        = [string]$script:lastWord
            index       = [int]$script:idx
            count       = [int]$script:words.Count
            interval    = $IntervalSeconds
            source_url  = [string]$script:sourceUsed
            fetched_utc = [string]$script:fetchedAt
            error       = [string]$script:lastError
            data_dir    = $script:dataDir
            window      = $rect
            updated_utc = [DateTimeOffset]::UtcNow.ToString('o')
        }
        Write-Text $script:runtimePath ($payload | ConvertTo-Json -Compress -Depth 4)
    } catch { }
}

# ---------------------------------------------------------------- XAML
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WordTick" Width="380" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ShowActivated="False"
        ResizeMode="NoResize" FontFamily="Microsoft YaHei UI"
        TextOptions.TextFormattingMode="Display" UseLayoutRounding="True">
  <Window.Resources>
    <Style x:Key="MiniButton" TargetType="Button">
      <Setter Property="Foreground" Value="#AFC0D6"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Padding" Value="8,3"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bg" CornerRadius="7" Background="#14FFFFFF" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bg" Property="Background" Value="#E5484D"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bg" Property="Background" Value="#B8373B"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 暂停按钮：Focusable=False，点击不会成为键盘焦点；不新增窗口 / 任务栏项 -->
    <Style x:Key="PauseButton" TargetType="Button">
      <Setter Property="Foreground" Value="#AFC0D6"/>
      <Setter Property="Background" Value="#14FFFFFF"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Padding" Value="8,3"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bg" CornerRadius="7"
                    Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter Property="Opacity" Value="0.82"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="PauseButtonActive" TargetType="Button" BasedOn="{StaticResource PauseButton}">
      <Setter Property="Background" Value="#33F5A524"/>
      <Setter Property="BorderBrush" Value="#B3F5A524"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Foreground" Value="#FFD9A0"/>
    </Style>

    <LinearGradientBrush x:Key="ProgressBrushRun" StartPoint="0,0" EndPoint="1,0">
      <GradientStop Color="#5B8DEF" Offset="0"/>
      <GradientStop Color="#7CC4FF" Offset="1"/>
    </LinearGradientBrush>
    <LinearGradientBrush x:Key="ProgressBrushPause" StartPoint="0,0" EndPoint="1,0">
      <GradientStop Color="#F5A524" Offset="0"/>
      <GradientStop Color="#FFD08A" Offset="1"/>
    </LinearGradientBrush>
  </Window.Resources>

  <Border x:Name="Card" Margin="18" CornerRadius="18" BorderThickness="1"
          BorderBrush="#26FFFFFF" Padding="18,14,18,15" Cursor="SizeAll">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#F51B2437" Offset="0"/>
        <GradientStop Color="#F50A1020" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Border.Effect>
      <DropShadowEffect Color="#000000" BlurRadius="26" ShadowDepth="6" Opacity="0.55" RenderingBias="Quality"/>
    </Border.Effect>
    <Grid>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <DockPanel Grid.Row="0" Margin="0,0,0,12">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnPause" Content="暂停" Width="58" Height="24"
                  Style="{StaticResource PauseButton}" VerticalAlignment="Center"
                  IsEnabled="False" Margin="0,0,6,0"
                  ToolTip="暂停换词（联网重试与状态更新继续；再按一次按剩余时间继续）"/>
          <Button x:Name="BtnExit" Content="退出 ✕" Width="58" Height="24"
                  Style="{StaticResource MiniButton}" VerticalAlignment="Center"
                  ToolTip="退出 WordTick（右键卡片也有退出菜单）"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
          <Border CornerRadius="4" Background="#1F5B8DEF" Padding="5,2" VerticalAlignment="Center">
            <TextBlock Text="CET-4" FontSize="10.5" FontWeight="Bold" Foreground="#9DC0FF" FontFamily="Segoe UI"/>
          </Border>
          <TextBlock Text="高频词" FontSize="11" Foreground="#7F93AE" Margin="6,0,0,0" VerticalAlignment="Center"/>
          <Ellipse x:Name="StatusDot" Width="7" Height="7" Fill="#5B6B84" Margin="12,0,5,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="StatusText" Text="获取词表…" FontSize="11" Foreground="#93A4BC"
                     VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
        </StackPanel>
      </DockPanel>

      <Border x:Name="Banner" Grid.Row="1" CornerRadius="8" Padding="9,6" Margin="0,0,0,12"
              Visibility="Collapsed" Background="#33F5A524">
        <TextBlock x:Name="BannerText" Text="" FontSize="11" Foreground="#FFE7C2"
                   TextWrapping="Wrap" LineHeight="16"/>
      </Border>

      <StackPanel Grid.Row="2">
        <TextBlock x:Name="WordText" Text="—" FontSize="34" FontWeight="SemiBold"
                   Foreground="#F2F6FF" FontFamily="Segoe UI"/>
        <TextBlock x:Name="PhoneticText" Text="" FontSize="12.5" Foreground="#8CA2C0"
                   Margin="2,3,0,0" FontFamily="Segoe UI"/>
        <TextBlock x:Name="TranslationText" Text="" FontSize="13.5" Foreground="#D3DEEC"
                   TextWrapping="Wrap" Margin="0,9,0,0" LineHeight="20"/>
      </StackPanel>

      <Grid Grid.Row="3" Margin="0,14,0,0">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <DockPanel Grid.Row="0">
          <Border x:Name="PauseBadge" DockPanel.Dock="Left" CornerRadius="4"
                  Background="#33F5A524" Padding="5,1" Margin="0,0,8,0"
                  VerticalAlignment="Center" Visibility="Collapsed">
            <TextBlock Text="已暂停" FontSize="10" Foreground="#FFD9A0" FontFamily="Segoe UI"/>
          </Border>
          <TextBlock x:Name="CountdownText" DockPanel.Dock="Right" Text="" FontSize="10.5"
                     Foreground="#7689A3" FontFamily="Segoe UI"/>
          <TextBlock x:Name="MetaText" Text="" FontSize="10.5" Foreground="#7689A3" FontFamily="Segoe UI"/>
        </DockPanel>
        <Border x:Name="ProgressTrack" Grid.Row="1" Height="3" CornerRadius="2"
                Background="#1FFFFFFF" Margin="0,7,0,0">
          <Border x:Name="ProgressFill" HorizontalAlignment="Left" CornerRadius="2" Width="0"
                  Background="{StaticResource ProgressBrushRun}"/>
        </Border>
      </Grid>

      <Grid.ContextMenu>
        <ContextMenu>
          <MenuItem x:Name="MenuExit" Header="退出 WordTick"/>
        </ContextMenu>
      </Grid.ContextMenu>
    </Grid>
  </Border>
</Window>
'@

$script:win = [Windows.Markup.XamlReader]::Parse($xaml)
$script:ui  = @{}
foreach ($name in @('Card','BtnPause','BtnExit','PauseBadge','StatusDot','StatusText','Banner','BannerText',
                    'WordText','PhoneticText','TranslationText','MetaText','CountdownText',
                    'ProgressTrack','ProgressFill')) {
    $script:ui[$name] = $script:win.FindName($name)
}
# ContextMenu 挂在 Card 内部的 Grid 上，不走窗口 namescope
$script:ui.MenuExit = $null
try {
    $menu = $script:ui.Card.Child.ContextMenu
    if ($menu -and $menu.Items.Count -gt 0) { $script:ui.MenuExit = $menu.Items[0] }
} catch { }

# ---------------------------------------------------------------- 运行状态
$script:words        = @()
$script:idx          = 0
$script:nextIndex    = 0
$script:stateNext    = 0
$script:showing      = $false
$script:due          = [DateTimeOffset]::UtcNow
$script:statusKind   = 'loading'
$script:lastWord     = ''
$script:lastError    = ''
$script:sourceUsed   = ''
$script:fetchedAt    = ''
$script:attempt      = 0
$script:retryDue     = [DateTimeOffset]::UtcNow
$script:fetchState   = 'idle'          # idle | pending | failed | ok
$script:web          = @()             # 并行请求（主源 + 备用源）
$script:lastTickSec  = -1
$script:runtimeDirty = $false
$script:lastRect     = ''
$script:lastRuntimeWrite = [DateTimeOffset]::MinValue
# 暂停只作用于「换词」这一层，仅存内存：不写 state.json / runtime.json，重启即恢复换词
$script:paused       = $false
$script:pauseRemain  = [TimeSpan]::Zero

# ---------------------------------------------------------------- 界面更新
function Set-Fade([System.Windows.UIElement]$Element) {
    try {
        $Element.Opacity = 0.0
        $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
        $anim.From = 0.0
        $anim.To = 1.0
        $anim.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(240))
        $Element.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $anim)
    } catch { }
}

function New-Brush([string]$Hex) {
    return [System.Windows.Media.BrushConverter]::new().ConvertFromString($Hex)
}

# 暂停时只改视觉：琥珀色徽标 / 进度条 / 边框 / 「▶ 继续」按钮；状态点与横幅仍由网络状态独立更新
function Set-PauseUi {
    if ($script:paused) {
        $script:ui.BtnPause.Style = $script:win.FindResource('PauseButtonActive')
        $script:ui.BtnPause.Content = '▶ 继续'
        $script:ui.BtnPause.ToolTip = '继续换词：按暂停时剩余的时间接着走'
        $script:ui.PauseBadge.Visibility = 'Visible'
        $script:ui.Card.BorderBrush = New-Brush '#66F5A524'
        $script:ui.CountdownText.Foreground = New-Brush '#F5C06B'
        $script:ui.ProgressFill.Background = $script:win.FindResource('ProgressBrushPause')
    } else {
        $script:ui.BtnPause.Style = $script:win.FindResource('PauseButton')
        $script:ui.BtnPause.Content = '暂停'
        $script:ui.BtnPause.ToolTip = '暂停换词（联网重试与状态更新继续；再按一次按剩余时间继续）'
        $script:ui.PauseBadge.Visibility = 'Collapsed'
        $script:ui.Card.BorderBrush = New-Brush '#26FFFFFF'
        $script:ui.CountdownText.Foreground = New-Brush '#7689A3'
        $script:ui.ProgressFill.Background = $script:win.FindResource('ProgressBrushRun')
    }
}

# 暂停 / 恢复：只冻结换词定时，不动网络、状态点、缓存与进度写入
function Toggle-Pause {
    if (-not $script:showing) {
        Add-Log 'INFO' 'pause ignored: no word shown yet'
        return
    }
    $now = [DateTimeOffset]::UtcNow
    if ($script:paused) {
        # 关键：用暂停时存下的剩余时间重新起算，而不是重新给一个完整间隔
        $script:due = $now.Add($script:pauseRemain)
        $script:paused = $false
        $script:lastTickSec = -1
        Set-PauseUi
        Update-Countdown $now
        Save-Runtime
        Add-Log 'INFO' ("resume at #{0} {1} remaining={2:0.0}s" -f $script:idx, $script:lastWord, $script:pauseRemain.TotalSeconds)
    } else {
        $remain = $script:due - $now
        if ($remain.TotalMilliseconds -lt 0) { $remain = [TimeSpan]::Zero }
        $script:pauseRemain = $remain
        $script:paused = $true
        $script:lastTickSec = -1
        Set-PauseUi
        Update-Countdown $now
        Save-Runtime
        Add-Log 'INFO' ("pause at #{0} {1} remaining={2:0.0}s" -f $script:idx, $script:lastWord, $remain.TotalSeconds)
    }
}

function Set-Status {
    param([string]$Kind, [string]$Detail)
    $script:statusKind = $Kind
    $dot = '#5B6B84'; $text = '获取词表…'; $banner = ''; $bg = '#33F5A524'; $fg = '#FFE7C2'

    if ($Detail) { $Detail = ($Detail -replace '\s+', ' ').Trim(' ', '。', '.', '；', ';') }

    switch ($Kind) {
        'online' {
            $dot = '#3DD68C'; $text = '在线'
        }
        'cache' {
            $dot = '#F5A524'; $text = '离线 · 缓存'
            $bg = '#33F5A524'; $fg = '#FFE7C2'
            $banner = '离线：{0}。用 {1} 的本地缓存继续换词，每 30 秒自动重试。' -f $Detail, $script:fetchedAt
        }
        'error' {
            $dot = '#F04438'; $text = '离线 · 无词表'
            $bg = '#33F04438'; $fg = '#FFD5D2'
            $banner = '离线：{0}。暂无可用词表，暂不换词；每 30 秒自动重试，联网恢复后自动继续。' -f $Detail
        }
        'refreshing' {
            $dot = '#7EA6E0'; $text = '刷新中'
        }
        'loading' {
            $dot = '#5B6B84'; $text = '获取词表…'
        }
    }

    $script:ui.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString($dot)
    $script:ui.StatusText.Text = $text
    $script:ui.StatusText.ToolTip = "词表来源（并行请求，先到先用）：`n$SourceUrl`n$MirrorUrl`n$FallbackUrl"
    if ($banner) {
        $script:ui.Banner.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($bg)
        $script:ui.BannerText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($fg)
        $script:ui.BannerText.Text = $banner
        $script:ui.Banner.Visibility = 'Visible'
    } else {
        $script:ui.Banner.Visibility = 'Collapsed'
        $script:ui.BannerText.Text = ''
    }
    Save-Runtime
}

function Show-Placeholder {
    param([string]$Title, [string]$Body, [double]$Size = 22)
    $script:ui.WordText.Text = $Title
    $script:ui.WordText.FontSize = $Size
    $script:ui.PhoneticText.Text = ''
    $script:ui.TranslationText.Text = $Body
    $script:ui.MetaText.Text = ''
    $script:ui.CountdownText.Text = ''
    $script:ui.ProgressFill.Width = 0
    $script:ui.BtnPause.IsEnabled = $false
    Set-Fade $script:ui.WordText
}

function Show-Word {
    param([int]$Index)
    if ($script:words.Count -eq 0) { return }
    $n = $script:words.Count
    $script:idx = ((($Index % $n) + $n) % $n)
    $item = $script:words[$script:idx]

    $word = [string]$item.word
    $size = 34.0
    if ($word.Length -gt 12) { $size = 25.0 }
    elseif ($word.Length -gt 9) { $size = 29.0 }

    $script:ui.WordText.Text = $word
    $script:ui.WordText.FontSize = $size
    if ($item.phonetic) { $script:ui.PhoneticText.Text = '/' + [string]$item.phonetic + '/' }
    else { $script:ui.PhoneticText.Text = '' }
    $script:ui.TranslationText.Text = [string]$item.translation

    if ([int]$item.rank -gt 0) {
        $rankText = 'COCA #{0}' -f [int]$item.rank
    } else {
        $rankText = 'COCA 未收录'
    }
    $script:ui.MetaText.Text = '{0} · {1}/{2}' -f $rankText, ($script:idx + 1), $n

    $script:lastWord = $word
    $script:showing = $true
    $script:stateNext = $script:idx + 1
    $script:ui.BtnPause.IsEnabled = $true
    Save-State
    Save-Runtime
    Set-Fade $script:ui.WordText
    Set-Fade $script:ui.TranslationText
}

function Update-Countdown {
    param([DateTimeOffset]$Now)
    if (-not $script:showing) { return }
    if ($script:paused) {
        $remain = [int][Math]::Ceiling($script:pauseRemain.TotalSeconds)
    } else {
        $remain = [int][Math]::Ceiling(($script:due - $Now).TotalSeconds)
    }
    if ($remain -lt 0) { $remain = 0 }
    if ($remain -ne $script:lastTickSec) {
        $script:lastTickSec = $remain
        if ($script:paused) {
            $script:ui.CountdownText.Text = '已暂停 · 剩 {0}s' -f $remain
        } else {
            $script:ui.CountdownText.Text = '{0}s 后换词' -f $remain
        }
        $frac = [double]$remain / [double]$IntervalSeconds
        if ($frac -lt 0) { $frac = 0 }
        if ($frac -gt 1) { $frac = 1 }
        $w = $script:ui.ProgressTrack.ActualWidth * $frac
        if ($w -lt 0) { $w = 0 }
        $script:ui.ProgressFill.Width = $w
    }
}

# ---------------------------------------------------------------- 词表
function Get-WordsFromPayload($Payload) {
    $result = New-Object System.Collections.ArrayList
    if (-not $Payload -or -not $Payload.words) { return @() }
    foreach ($w in $Payload.words) {
        $rank = 0
        try { $rank = [int]$w.frequency_rank } catch { $rank = 0 }
        $wordText = [string]$w.word
        $trans = [string]$w.translation
        if (-not $wordText -or -not $trans) { continue }
        if ($MinFrequencyRank -gt 0 -and $rank -gt 0 -and $rank -lt $MinFrequencyRank) { continue }
        [void]$result.Add([pscustomobject]@{
            word        = $wordText
            phonetic    = [string]$w.phonetic
            translation = $trans
            rank        = $rank
        })
    }
    return @($result | Sort-Object `
        @{ Expression = { if ($_.rank -le 0) { 1 } else { 0 } } }, `
        @{ Expression = { if ($_.rank -le 0) { [int]::MaxValue } else { $_.rank } } }, `
        @{ Expression = { $_.word } })
}

function Apply-Words($List, [string]$Origin) {
    $oldCount = $script:words.Count
    $script:words = @($List)
    if ($script:words.Count -eq 0) { return $false }

    if ($oldCount -eq 0) {
        # 首次拿到词表：从持久化的位置继续，开始 60 秒节奏
        $start = $script:nextIndex
        if ($start -lt 0) { $start = 0 }
        Show-Word $start
        $script:due = [DateTimeOffset]::UtcNow.AddSeconds($IntervalSeconds)
        Add-Log 'INFO' ("words ready from {0}: {1} 条，起点 #{2} = {3}" -f $Origin, $script:words.Count, $script:idx, $script:lastWord)
    } else {
        # 刷新词表：保持当前词/节奏，只修正越界并刷新计数
        $keep = $script:idx
        if ($keep -ge $script:words.Count) { $keep = $script:words.Count - 1 }
        Show-Word $keep
        Add-Log 'INFO' ("words refreshed from {0}: {1} 条" -f $Origin, $script:words.Count)
    }
    return $true
}

# ---------------------------------------------------------------- 联网获取
function Describe-Error($Exception) {
    $e = $Exception
    if ($e -is [System.AggregateException] -and $e.InnerException) { $e = $e.InnerException }
    while ($e.InnerException) { $e = $e.InnerException }
    if ($e -is [System.Threading.Tasks.TaskCanceledException]) { return '连接超时（20 秒无响应）' }
    $msg = [string]$e.Message
    if ($msg -match '404') { return '来源返回 404，文件已不存在' }
    if ($msg -match '(?i)timed out|timeout|超时') { return '连接超时' }
    if ($msg -match '(?i)name or service|remote name|DNS|resolve|无法解析') { return 'DNS 解析失败（无网络）' }
    if ($msg -match '(?i)refused|积极拒绝|拒绝') { return '连接被拒绝' }
    if ($msg -match '(?i)connection|network|unreachable|reset|SSL|TLS|无法连接|网络') { return '网络不可达' }
    $msg = $msg -replace '\s+', ' '
    if ($msg.Length -gt 60) { $msg = $msg.Substring(0, 60) + '…' }
    return $msg
}

function Expand-Gzip([byte[]]$Bytes) {
    $ms = New-Object System.IO.MemoryStream -ArgumentList (, $Bytes)
    $gz = New-Object System.IO.Compression.GZipStream -ArgumentList $ms, ([System.IO.Compression.CompressionMode]::Decompress)
    $out = New-Object System.IO.MemoryStream
    try { $gz.CopyTo($out) } finally { $gz.Dispose(); $ms.Dispose() }
    return $out.ToArray()
}

function Stop-Requests {
    foreach ($item in $script:web) {
        try { if (-not $item.task.IsCompleted) { $item.wc.CancelAsync() } } catch { }
        try { $item.wc.Dispose() } catch { }
    }
    $script:web = @()
}

# 主源 + 备用源同时发出，谁先成功用谁；都失败才算失败。
function Start-Requests {
    if ($script:fetchState -eq 'pending') { return }
    Stop-Requests
    $urls = @(@($SourceUrl, $MirrorUrl, $FallbackUrl) | Where-Object { $_ } | Select-Object -Unique)
    $script:attempt++
    $script:web = @()
    foreach ($u in $urls) {
        $wc = New-Object System.Net.WebClient
        try {
            $wc.Headers.Add('User-Agent', 'WordTick/1.0 (desktop CET-4 card)')
            $wc.Headers.Add('Accept-Encoding', 'gzip')
            $task = $wc.DownloadDataTaskAsync([string]$u)
            $script:web += [pscustomobject]@{
                url     = [string]$u
                task    = $task
                wc      = $wc
                started = [DateTimeOffset]::UtcNow
                failed  = $false
            }
            Add-Log 'INFO' ("fetch #{0} start: {1}" -f $script:attempt, $u)
        } catch {
            $script:lastError = Describe-Error $_.Exception
            Add-Log 'WARN' ("fetch start failed: {0} :: {1}" -f $u, $script:lastError)
            try { $wc.Dispose() } catch { }
        }
    }
    if ($script:web.Count -eq 0) { Fail-Request; return }
    $script:fetchState = 'pending'
}

function Fail-Request {
    $script:retryDue = [DateTimeOffset]::UtcNow.AddSeconds(30)
    $script:fetchState = 'failed'
    Add-Log 'WARN' ("fetch failed (all sources): {0}" -f $script:lastError)
    if ($script:words.Count -gt 0) {
        Set-Status 'cache' $script:lastError
    } else {
        Set-Status 'error' $script:lastError
        Show-Placeholder '离线' '词表获取失败，当前不会换词。程序每 30 秒自动重试；恢复联网后自动继续。' 24
    }
}

function Reject-Request($Item, [string]$Reason) {
    $Item.failed = $true
    $script:lastError = $Reason
    Add-Log 'WARN' ("fetch rejected: {0} :: {1}" -f $Item.url, $Reason)
    try { if (-not $Item.task.IsCompleted) { $Item.wc.CancelAsync() } } catch { }
    try { $Item.wc.Dispose() } catch { }
}

function Poll-Requests {
    if ($script:web.Count -eq 0) { return }
    $alive = @($script:web | Where-Object { -not $_.failed })
    if ($alive.Count -eq 0) { Stop-Requests; Fail-Request; return }

    # 超时：20 秒还没回来就判失败
    $now = [DateTimeOffset]::UtcNow
    foreach ($item in $alive) {
        if (-not $item.task.IsCompleted -and ($now - $item.started).TotalSeconds -gt 20) {
            Reject-Request $item '连接超时（20 秒无响应）'
        }
    }
    $alive = @($script:web | Where-Object { -not $_.failed })
    if ($alive.Count -eq 0) { Stop-Requests; Fail-Request; return }

    $okItem = @($alive | Where-Object { $_.task.IsCompleted -and $_.task.Status -eq 'RanToCompletion' }) | Select-Object -First 1
    if ($okItem) { Complete-Request $okItem; return }

    $pending = @($alive | Where-Object { -not $_.task.IsCompleted })
    if ($pending.Count -eq 0) {
        $fault = $alive | Where-Object { $_.task.Exception } | Select-Object -First 1
        if ($fault) { $script:lastError = Describe-Error $fault.task.Exception }
        elseif (-not $script:lastError) { $script:lastError = '来源不可达' }
        Stop-Requests
        Fail-Request
    }
}

function Complete-Request($Item) {
    $bytes = $null
    try { $bytes = $Item.task.Result } catch {
        Reject-Request $Item (Describe-Error $_.Exception)
        return
    }

    if (-not $bytes -or $bytes.Length -lt 200) {
        Reject-Request $Item '来源返回内容为空'
        return
    }
    if ($bytes[0] -eq 0x1F -and $bytes[1] -eq 0x8B) {
        try { $bytes = Expand-Gzip $bytes } catch {
            Reject-Request $Item 'gzip 解压失败'
            return
        }
    }

    $json = [System.Text.Encoding]::UTF8.GetString($bytes)
    $payload = $null
    try { $payload = $json | ConvertFrom-Json } catch {
        Reject-Request $Item '来源数据不是合法 JSON'
        return
    }

    $list = @(Get-WordsFromPayload $payload)
    if ($list.Count -lt 200) {
        Reject-Request $Item ('来源数据可用词条过少（{0} 条）' -f $list.Count)
        return
    }

    # 成功：先停掉另一路请求，再落缓存
    Stop-Requests
    try {
        Write-Text $script:cachePath $json
        $meta = [ordered]@{
            url         = $Item.url
            fetched_utc = [DateTimeOffset]::UtcNow.ToString('o')
            bytes       = $bytes.Length
            total       = $list.Count
            label       = [string]$payload.label
            source      = [string]$payload.source
        }
        Write-Text $script:cacheMeta ($meta | ConvertTo-Json -Compress)
    } catch { Add-Log 'WARN' ("cache write failed: {0}" -f $_.Exception.Message) }

    $script:sourceUsed = $Item.url
    $script:fetchedAt = [DateTimeOffset]::Now.ToString('yyyy-MM-dd HH:mm')
    $script:fetchState = 'ok'
    $script:lastError = ''
    Apply-Words $list 'network' | Out-Null
    Set-Status 'online' ''
    Add-Log 'INFO' ("fetch ok: {0} 条，来源 {1}" -f $list.Count, $script:sourceUsed)
}

# ---------------------------------------------------------------- 落地状态
$state = Read-Json $script:statePath
if ($state -and $state.next_index -ne $null) {
    $script:nextIndex = [int]$state.next_index
    if ($script:nextIndex -lt 0) { $script:nextIndex = 0 }
}
$script:stateNext = $script:nextIndex
Add-Log 'INFO' ("start pid={0} data={1} interval={2}s next_index={3}" -f $PID, $script:dataDir, $IntervalSeconds, $script:nextIndex)

# 先读缓存（离线也能立刻出卡片），再去联网刷新
$cached = Read-Json $script:cachePath
$meta = Read-Json $script:cacheMeta
if ($cached) {
    $cachedList = @(Get-WordsFromPayload $cached)
    if ($cachedList.Count -gt 0) {
        $script:sourceUsed = if ($meta -and $meta.url) { [string]$meta.url } else { '本地缓存' }
        if ($meta -and $meta.fetched_utc) {
            try { $script:fetchedAt = ([DateTimeOffset]::Parse([string]$meta.fetched_utc)).ToLocalTime().ToString('yyyy-MM-dd HH:mm') }
            catch { $script:fetchedAt = '上次运行' }
        } else { $script:fetchedAt = '上次运行' }
        Apply-Words $cachedList 'cache' | Out-Null
        Add-Log 'INFO' ("cache loaded: {0} 条" -f $cachedList.Count)
    }
}

if ($script:words.Count -eq 0) {
    Show-Placeholder '正在获取词表…' '首次启动需要联网获取四级高频词表；来源不可达时会显示离线状态并以缓存兜底。' 20
    Set-Status 'loading' ''
} elseif ($script:fetchState -eq 'idle') {
    if ($script:words.Count -gt 0) { Set-Status 'refreshing' '' } else { Set-Status 'loading' '' }
}

# ---------------------------------------------------------------- 窗口
$script:win.ShowInTaskbar = $false
$script:win.Topmost = $true
$script:win.ShowActivated = $false

$work = [System.Windows.SystemParameters]::WorkArea
# Border 自带 18px 外边距（给投影留空间），这里换算成"卡片本体距右上角各 20px"
$script:win.Left = [Math]::Max($work.Left, $work.Right - 382)
$script:win.Top = $work.Top + 2

$script:ui.BtnPause.Add_Click({
    try { Toggle-Pause } catch { Add-Log 'ERROR' ("pause toggle: {0}" -f $_.Exception.Message) }
})
$script:ui.BtnExit.Add_Click({ $script:win.Close() })
if ($script:ui.MenuExit) { $script:ui.MenuExit.Add_Click({ $script:win.Close() }) }
$script:ui.Card.Add_MouseLeftButtonDown({
    try { $script:win.DragMove() } catch { }
})
$script:win.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq 'Escape') { $script:win.Close() }
})
$script:win.Add_LocationChanged({
    $script:runtimeDirty = $true
})

$script:win.Add_Closing({
    try {
        $script:timer.Stop()
        # 只有真正显示过词条才更新进度；否则不要拿 #1 覆盖上一次的好状态
        if ($script:showing) {
            $script:stateNext = $script:idx + 1
            Save-State
        }
        Save-Runtime
        Add-Log 'INFO' ("exit at #{0} {1}" -f $script:idx, $script:lastWord)
    } catch { }
    try { Stop-Requests } catch { }
})

# 只有 Application 会"关掉最后一个窗口就退出"；这里用裸 Dispatcher.Run()，
# 必须在 Closed 里显式结束消息循环，否则进程会留下一只没有窗口的幽灵。
$script:win.Add_Closed({
    try { [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown() } catch { }
})

# ---------------------------------------------------------------- 定时器
$script:timer = New-Object System.Windows.Threading.DispatcherTimer
$script:timer.Interval = [TimeSpan]::FromMilliseconds(250)

$script:timer.Add_Tick({
    try {
        $now = [DateTimeOffset]::UtcNow

        # 1) 网络任务推进（并行请求，只在主线程读已完成的结果，不阻塞 UI）
        if ($script:fetchState -eq 'pending') { Poll-Requests }
        if ($script:fetchState -eq 'failed' -and $now -ge $script:retryDue) {
            Add-Log 'INFO' 'retry cycle'
            Start-Requests
        }

        # 2) 换词：按墙钟判断，窗口不在前台也照常；暂停时这一层冻结（网络/状态更新仍在上面照常跑）
        if (-not $script:paused -and $script:showing -and $now -ge $script:due) {
            Show-Word ($script:idx + 1)
            $script:due = $now.AddSeconds($IntervalSeconds)
            Add-Log 'INFO' ("switch -> #{0} {1}" -f $script:idx, $script:lastWord)
        }

        # 3) 倒计时/进度
        Update-Countdown $now

        # 4) 拖动后落一次窗口位置
        if ($script:runtimeDirty) {
            $rect = '{0},{1},{2},{3}' -f [int]$script:win.Left, [int]$script:win.Top, [int]$script:win.ActualWidth, [int]$script:win.ActualHeight
            if ($rect -ne $script:lastRect -and ($now - $script:lastRuntimeWrite).TotalMilliseconds -gt 400) {
                $script:lastRect = $rect
                $script:lastRuntimeWrite = $now
                Save-Runtime
            }
        }
    } catch {
        Add-Log 'ERROR' ("tick: {0}" -f $_.Exception.Message)
    }
})

# 防止任何未处理异常把程序打崩：记录后继续
$script:win.Dispatcher.Add_UnhandledException({
    param($s, $e)
    try { Add-Log 'ERROR' ("unhandled: {0}" -f $e.Exception.Message) } catch { }
    $e.Handled = $true
})

[System.Windows.Threading.Dispatcher]::CurrentDispatcher.Add_UnhandledException({
    param($s, $e)
    try { Add-Log 'ERROR' ("unhandled disp: {0}" -f $e.Exception.Message) } catch { }
    $e.Handled = $true
})

# ---------------------------------------------------------------- 启动
$script:win.Show()
Start-Requests
$script:timer.Start()
Save-Runtime

[System.Windows.Threading.Dispatcher]::Run()

try { $script:timer.Stop() } catch { }
try { Stop-Requests } catch { }
try { if ($script:mutex) { $script:mutex.ReleaseMutex() } } catch { }
