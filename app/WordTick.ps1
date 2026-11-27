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
# 查词响应里偶有 seeAlso / seealso 这种仅大小写不同的键，PowerShell 5.1 的
# ConvertFrom-Json 会直接报“重复键”；JavaScriptSerializer 按大小写敏感解析，能读。
Add-Type -AssemblyName System.Web.Extensions
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WtNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int index);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int index, int value);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool MoveFileExW(string existing, string replacement, uint flags);
}
'@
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
        # 二次启动：卡片可能被最小化 / 被别的窗口挡住，而它不在任务栏。
        # 不要静默退出：给已运行实例留一个恢复请求，由它在下一个 tick 把卡片唤回来。
        try {
            [System.IO.File]::WriteAllText((Join-Path $DataDir 'restore.request'), [DateTimeOffset]::UtcNow.ToString('o'), $script:utf8)
        } catch { }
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
    # MOVEFILE_REPLACE_EXISTING=1：同卷改名是原子元数据操作，读者要么看到旧文件、
    # 要么看到新文件，不会读到空 / 半写内容。读者若正拿着不带 FileShare.Delete
    # 的句柄会短暂失败，重试即可；不在目标存在时降级成 Copy 覆盖（Copy 会占住
    # 目标文件，读者碰共享冲突，写者自己也可能失败丢进度）。
    for ($i = 0; $i -lt 40; $i++) {
        if ([WtNative]::MoveFileExW($tmp, $Path, 1)) { return }
        Start-Sleep -Milliseconds 5
    }
    # 极端兑底（有读者长期占着句柄）：复制 + 覆盖，保证进度不丢。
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

    <!-- 搜索结果行：与卡片同一套白色半透明叠加，Focusable=False 不抢输入框焦点 -->
    <Style x:Key="SearchRow" TargetType="Button">
      <Setter Property="Foreground" Value="#D3DEEC"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bg" CornerRadius="5" Background="{TemplateBinding Background}"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"
                                VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bg" Property="Background" Value="#1FFFFFFF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bg" Property="Background" Value="#33FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- 新控件图标：全部 XAML 矢量；颜色绑定 Button.Foreground，hover/pressed/disabled 与 PauseButton 同源 -->
    <!-- 放大镜 = 圆环 + 一条 45° 斜向手柄 -->
    <GeometryGroup x:Key="IconSearch">
      <EllipseGeometry Center="4.8,4.8" RadiusX="3.3" RadiusY="3.3"/>
      <LineGeometry StartPoint="7.2,7.2" EndPoint="10.3,10.3"/>
    </GeometryGroup>
    <!-- 等边三角形：垂直边边长 10、底边高 8.660；外接框同为 8.66 x 10，互为左右镜像 -->
    <PathGeometry x:Key="IconPrev" Figures="M 1.67,6 L 10.33,1 L 10.33,11 Z"/>
    <PathGeometry x:Key="IconNext" Figures="M 10.33,6 L 1.67,1 L 1.67,11 Z"/>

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
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <DockPanel Grid.Row="0" Margin="0,0,0,12">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSearch" Width="24" Height="24" Padding="0" Margin="0,0,4,0"
                  Style="{StaticResource PauseButton}" VerticalAlignment="Center"
                  IsEnabled="False" AutomationProperties.Name="搜索"
                  AutomationProperties.AutomationId="BtnSearch"
                  ToolTip="搜索单词（先查本地四级词表，表里没有再联网；Esc 或再点一次收起）">
            <Canvas Width="12" Height="12" HorizontalAlignment="Center" VerticalAlignment="Center">
              <Path Data="{StaticResource IconSearch}"
                    Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"
                    StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            </Canvas>
          </Button>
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

      <!-- 搜索区：平时整行 Collapsed，点放大镜才展开；不新增窗口 / 进程 -->
      <Border x:Name="SearchPanel" Grid.Row="2" Visibility="Collapsed" Margin="0,0,0,12"
              Background="#14FFFFFF" BorderBrush="#26FFFFFF" BorderThickness="1"
              CornerRadius="8" Padding="8,6" Cursor="Arrow">
        <StackPanel>
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Canvas Width="14" Height="14" Margin="2,0,7,0" VerticalAlignment="Center">
              <Path Data="{StaticResource IconSearch}" Stroke="#8CA2C0" StrokeThickness="1.6"
                    StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            </Canvas>
            <TextBox x:Name="SearchBox" Grid.Column="1" Height="26" Padding="7,3"
                     FontSize="12.5" FontFamily="Microsoft YaHei UI"
                     Foreground="#F2F6FF" Background="#1FFFFFFF" BorderBrush="Transparent"
                     BorderThickness="0" CaretBrush="#F2F6FF" SelectionBrush="#665B8DEF"
                     VerticalContentAlignment="Center" Cursor="IBeam"
                     AutomationProperties.Name="搜索词"
                     AutomationProperties.AutomationId="SearchBox"
                     ToolTip="输入英文单词，按 Enter 查询；输入过程不联网，表里没有再联网"/>
          </Grid>
          <ScrollViewer x:Name="SearchScroll" MaxHeight="150" Margin="0,6,0,0"
                        VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <StackPanel x:Name="SearchResults"/>
          </ScrollViewer>
          <TextBlock x:Name="SearchHint" Text="" FontSize="10.5" Foreground="#7689A3"
                     Margin="1,6,0,0" TextWrapping="Wrap"/>
        </StackPanel>
      </Border>

      <StackPanel Grid.Row="3">
        <TextBlock x:Name="WordText" Text="—" FontSize="34" FontWeight="SemiBold"
                   Foreground="#F2F6FF" FontFamily="Segoe UI"
                   AutomationProperties.AutomationId="WordText"/>
        <TextBlock x:Name="PhoneticText" Text="" FontSize="12.5" Foreground="#8CA2C0"
                   Margin="2,3,0,0" FontFamily="Segoe UI"
                   AutomationProperties.AutomationId="PhoneticText"/>
        <TextBlock x:Name="TranslationText" Text="" FontSize="13.5" Foreground="#D3DEEC"
                   TextWrapping="Wrap" Margin="0,9,0,0" LineHeight="20"
                   AutomationProperties.AutomationId="TranslationText"/>
      </StackPanel>

      <Grid Grid.Row="4" Margin="0,14,0,0">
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
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnPrev" Width="22" Height="22" Padding="0" Margin="0,0,3,0"
                    Style="{StaticResource PauseButton}" VerticalAlignment="Center"
                    IsEnabled="False" AutomationProperties.Name="上一个"
                    AutomationProperties.AutomationId="BtnPrev"
                    ToolTip="上一个词（按词表长度循环；倒计时从点击时刻重算）">
              <Canvas Width="12" Height="12" HorizontalAlignment="Center" VerticalAlignment="Center">
                <Path Data="{StaticResource IconPrev}"
                      Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
              </Canvas>
            </Button>
            <Button x:Name="BtnNext" Width="22" Height="22" Padding="0" Margin="0,0,8,0"
                    Style="{StaticResource PauseButton}" VerticalAlignment="Center"
                    IsEnabled="False" AutomationProperties.Name="下一个"
                    AutomationProperties.AutomationId="BtnNext"
                    ToolTip="下一个词（按词表长度循环；倒计时从点击时刻重算）">
              <Canvas Width="12" Height="12" HorizontalAlignment="Center" VerticalAlignment="Center">
                <Path Data="{StaticResource IconNext}"
                      Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
              </Canvas>
            </Button>
            <TextBlock x:Name="CountdownText" Text="" FontSize="10.5"
                       Foreground="#7689A3" FontFamily="Segoe UI" VerticalAlignment="Center"
                       AutomationProperties.AutomationId="CountdownText"/>
          </StackPanel>
          <TextBlock x:Name="MetaText" Text="" FontSize="10.5" Foreground="#7689A3"
                     FontFamily="Segoe UI" VerticalAlignment="Center"
                     TextTrimming="CharacterEllipsis"
                     AutomationProperties.AutomationId="MetaText"/>
        </DockPanel>
        <Border x:Name="ProgressTrack" Grid.Row="1" Height="3" CornerRadius="2"
                Background="#1FFFFFFF" Margin="0,7,0,0">
          <Border x:Name="ProgressFill" HorizontalAlignment="Left" CornerRadius="2" Width="0"
                  Background="{StaticResource ProgressBrushRun}"/>
        </Border>
      </Grid>

      <Grid.ContextMenu>
        <ContextMenu>
          <MenuItem x:Name="MenuExit" Header="退出 WordTick" AutomationProperties.AutomationId="MenuExit"/>
        </ContextMenu>
      </Grid.ContextMenu>
    </Grid>
  </Border>
</Window>
'@

$script:win = [Windows.Markup.XamlReader]::Parse($xaml)
$script:ui  = @{}
foreach ($name in @('Card','BtnPause','BtnExit','BtnSearch','BtnPrev','BtnNext',
                    'PauseBadge','StatusDot','StatusText','Banner','BannerText',
                    'SearchPanel','SearchBox','SearchResults','SearchScroll','SearchHint',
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
# 搜索：输入阶段只过滤内存里的 $script:words（零请求）；按 Enter 才查词。
$script:searchOpen   = $false
$script:searchState  = 'idle'          # idle | local | loading | result | failed
$script:searchQuery  = ''
$script:searchError  = ''
$script:resumeWord   = ''              # state.json 里的 last_word：用于判断上次是否停在手动选中的词
$script:hadState     = $false
$script:stateCount    = 0               # state.json.words_count：仅用于一次性迁移旧版索引（2832 -> 3846）
$script:stateMigrated = $false

# 在线查词：唯一域名 dict.youdao.com（无 API key、无需登录）。
# dicts 参数只取 ec（中文释义 + 音标），响应比全量 jsonapi 小两个数量级。
$script:lookupBase   = 'https://dict.youdao.com/jsonapi_s?dicts=%7B%22count%22%3A1%2C%22dicts%22%3A%5B%5B%22ec%22%5D%5D%7D&q='
$script:lookupTimeoutSec = 12
$script:lookupSeq    = 0
$script:lookupCache  = @{}             # word(lower) -> @{ ok; word; phonetic; translation; error; at_utc }
$script:lookupTask   = $null
$script:lookupClient = $null
$script:lookupClock  = $null
$script:lookupWord   = ''
$script:lookupId     = 0
$script:lookupResult = $null
$script:lookupState  = 'idle'          # idle | loading | result | failed

# 展示中的在线词（不进轮换）：$script:idx / state.next_index 仍指向原来的四级表游标
$script:onlineWord   = $null

# 顶部 Banner：查词失败优先于词表离线状态，关闭搜索或重试成功后恢复
$script:statusBanner = $null
$script:searchBanner = $null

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

# WS_EX_NOACTIVATE：按钮点击默认不抢前台；点输入框 / 卡片其它区域前临时摘掉。
function Set-NoActivate([bool]$On) {
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:win)
        $h = $helper.Handle
        if ($h -eq [IntPtr]::Zero) { return }
        $ex = [WtNative]::GetWindowLong($h, -20)
        if ($On) { $ex = $ex -bor 0x08000000 } else { $ex = $ex -band (-bnot 0x08000000) }
        [void][WtNative]::SetWindowLong($h, -20, $ex)
    } catch { }
}

# 前台判断以 Win32 前台窗口为准（Topmost / ShowActivated=False 下 Window.IsActive 不可靠）
function Test-IsForeground {
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:win)
        return ([WtNative]::GetForegroundWindow() -eq $helper.Handle)
    } catch { return $false }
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
        $script:statusBanner = [pscustomobject]@{ text = $banner; bg = $bg; fg = $fg }
    } else {
        $script:statusBanner = $null
    }
    Update-Banner
    Save-Runtime
}

# 查词失败 Banner 优先显示；词表状态的 30 秒重试不会把它顶掉（下一次 Set-Status 仍走这里）。
function Update-Banner {
    $b = $script:searchBanner
    if (-not $b) { $b = $script:statusBanner }
    try {
        if ($b) {
            $script:ui.Banner.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($b.bg)
            $script:ui.BannerText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($b.fg)
            $script:ui.BannerText.Text = [string]$b.text
            $script:ui.Banner.Visibility = 'Visible'
        } else {
            $script:ui.Banner.Visibility = 'Collapsed'
            $script:ui.BannerText.Text = ''
        }
    } catch { }
}

function Show-SearchFailureBanner([string]$Reason) {
    $script:searchBanner = [pscustomobject]@{
        text = '查词失败：{0}。正文保留当前词；点放大镜或再按 Enter 重试。' -f $Reason
        bg   = '#33F04438'
        fg   = '#FFD5D2'
    }
    Update-Banner
}

function Clear-SearchFailureBanner {
    if ($script:searchBanner) {
        $script:searchBanner = $null
        Update-Banner
    }
}

# 词表未就绪时三个新控件与 BtnPause 同步禁用/启用
function Set-ControlsEnabled([bool]$Enabled) {
    foreach ($name in @('BtnPause', 'BtnSearch', 'BtnPrev', 'BtnNext')) {
        try { $script:ui[$name].IsEnabled = $Enabled } catch { }
    }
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
    Set-ControlsEnabled $false
    Set-Fade $script:ui.WordText
}

# Advance = 自动换词：state.next_index 指向下一个词；
# 不传 = 手动切换 / 搜索跳转：state.next_index 就是当前词，重开先把这个词续上。
function Show-Word {
    param([int]$Index, [switch]$Advance)
    if ($script:words.Count -eq 0) { return }
    $script:onlineWord = $null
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
    if ($Advance) { $script:stateNext = $script:idx + 1 } else { $script:stateNext = $script:idx }
    Set-ControlsEnabled $true
    Save-State
    Save-Runtime
    Set-Fade $script:ui.WordText
    Set-Fade $script:ui.TranslationText
}

# 自动轮换仍跳过词频前 N 名的超基础词；搜索 / 上一个 / 下一个覆盖完整本地词表。
function Get-NextRotateIndex([int]$From) {
    $n = $script:words.Count
    if ($n -le 0) { return 0 }
    if ($MinFrequencyRank -le 0) { return ((($From + 1) % $n + $n) % $n) }
    for ($step = 1; $step -le $n; $step++) {
        $j = ((($From + $step) % $n) + $n) % $n
        $rank = 0
        try { $rank = [int]$script:words[$j].rank } catch { $rank = 0 }
        if ($rank -le 0 -or $rank -ge $MinFrequencyRank) { return $j }
    }
    return ((($From + 1) % $n + $n) % $n)
}

function Get-FirstRotateIndex {
    $n = $script:words.Count
    if ($n -le 0) { return 0 }
    if ($MinFrequencyRank -le 0) { return 0 }
    for ($i = 0; $i -lt $n; $i++) {
        $rank = 0
        try { $rank = [int]$script:words[$i].rank } catch { $rank = 0 }
        if ($rank -le 0 -or $rank -ge $MinFrequencyRank) { return $i }
    }
    return 0
}

# 手动切换 / 搜索跳转：词已换好，倒计时从点击时刻重算；暂停状态不变。
function Goto-Word {
    param([int]$Index, [string]$Reason = 'manual')
    if ($script:words.Count -eq 0) { return }
    Show-Word $Index
    $now = [DateTimeOffset]::UtcNow
    if ($script:paused) {
        $script:pauseRemain = [TimeSpan]::FromSeconds($IntervalSeconds)
        $script:due = $now.Add($script:pauseRemain)
    } else {
        $script:due = $now.AddSeconds($IntervalSeconds)
    }
    $script:lastTickSec = -1
    Update-Countdown $now
    Save-Runtime
    Add-Log 'INFO' ("{0} -> #{1} {2} index={3} due={4}s due_at={5}" -f $Reason, $script:idx, $script:lastWord, ($script:idx + 1), $IntervalSeconds, $script:due.ToLocalTime().ToString('HH:mm:ss'))
}

function Clear-SearchResults {
    try { $script:ui.SearchResults.Children.Clear() } catch { }
}

# 从词表里取精确匹配（不区分大小写）；没有返回 -1。输入阶段只走内存比较，不发请求。
function Find-LocalExactIndex([string]$Word) {
    if ([string]::IsNullOrWhiteSpace($Word)) { return -1 }
    for ($i = 0; $i -lt $script:words.Count; $i++) {
        if ([string]::Equals([string]$script:words[$i].word, $Word, [StringComparison]::OrdinalIgnoreCase)) { return $i }
    }
    return -1
}

# 回车时可以直接落到本地词：精确 > 词首前缀 > 释义子串。
# 词内子串（例如 case 命中 staircase 里的 case）只作为输入阶段的候选，不能自动接受：
# 它多半只是另一个词的一部分，真正的单词应该交给在线词条。
function Find-LocalBestIndex([string]$Query) {
    $q = $Query.Trim()
    if (-not $q) { return [pscustomobject]@{ index = -1; kind = '' } }

    $exact = Find-LocalExactIndex $q
    if ($exact -ge 0) { return [pscustomobject]@{ index = $exact; kind = 'exact' } }

    # 词首前缀：取最短候选（最接近完整单词）；同长度按表内顺序，结果稳定。
    $best = -1
    $bestLen = [int]::MaxValue
    for ($i = 0; $i -lt $script:words.Count; $i++) {
        $w = [string]$script:words[$i].word
        if ($w.StartsWith($q, [StringComparison]::OrdinalIgnoreCase) -and $w.Length -lt $bestLen) {
            $best = $i
            $bestLen = $w.Length
        }
    }
    if ($best -ge 0) { return [pscustomobject]@{ index = $best; kind = 'prefix' } }

    # 释义子串：保留「输入楼梯选中 stair」这类中文本地查询。
    for ($i = 0; $i -lt $script:words.Count; $i++) {
        $t = [string]$script:words[$i].translation
        if ($t.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return [pscustomobject]@{ index = $i; kind = 'translation' }
        }
    }
    return [pscustomobject]@{ index = -1; kind = '' }
}

# 输入阶段的本地候选（只查内存，不发请求）。排序：精确 < 词首前缀 < 词内子串 < 释义子串；
# 同分时短词优先，再按表内顺序。
function Find-LocalHits([string]$Query, [int]$Limit = 40) {
    $matched = New-Object System.Collections.ArrayList
    $q = $Query.Trim()
    if (-not $q) { return [pscustomobject]@{ total = 0; hits = @() } }
    for ($i = 0; $i -lt $script:words.Count; $i++) {
        $item = $script:words[$i]
        $w = [string]$item.word
        $t = [string]$item.translation
        $score = 99
        if ([string]::Equals($w, $q, [StringComparison]::OrdinalIgnoreCase)) { $score = 0 }
        elseif ($w.StartsWith($q, [StringComparison]::OrdinalIgnoreCase)) { $score = 1 }
        elseif ($w.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score = 2 }
        elseif ($t.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $score = 3 }
        if ($score -lt 99) {
            [void]$matched.Add([pscustomobject]@{ i = $i; score = $score; len = $w.Length })
        }
    }
    $sorted = @($matched | Sort-Object score, len, i)
    $hits = New-Object System.Collections.ArrayList
    foreach ($m in $sorted) {
        if ($hits.Count -ge $Limit) { break }
        [void]$hits.Add([int]$m.i)
    }
    return [pscustomobject]@{ total = $sorted.Count; hits = @($hits) }
}

function Set-SearchHint([string]$Text) {
    try { $script:ui.SearchHint.Text = [string]$Text } catch { }
}

# 结果行：本地结果 Tag=词表下标，在线结果 Tag='online'。Focusable=False 不抢输入框焦点。
function New-ResultRow {
    param([string]$Word, [string]$Phonetic, [string]$Translation, $Tag)
    $row = New-Object System.Windows.Controls.Button
    $row.Style = $script:win.FindResource('SearchRow')
    $row.Tag = $Tag
    try {
        [System.Windows.Automation.AutomationProperties]::SetName($row, $Word)
        [System.Windows.Automation.AutomationProperties]::SetAutomationId($row, 'Result-' + $Word)
    } catch { }

    $grid = New-Object System.Windows.Controls.Grid
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = [System.Windows.GridLength]::new(92)
    [void]$grid.ColumnDefinitions.Add($c1)
    $c2 = New-Object System.Windows.Controls.ColumnDefinition
    $c2.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    [void]$grid.ColumnDefinitions.Add($c2)

    $wordBlock = New-Object System.Windows.Controls.TextBlock
    $wordBlock.Text = $Word
    $wordBlock.FontSize = 12
    $wordBlock.FontFamily = 'Segoe UI'
    $wordBlock.Foreground = New-Brush '#EAF1FF'
    $wordBlock.TextTrimming = 'CharacterEllipsis'
    $wordBlock.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($wordBlock, 0)
    [void]$grid.Children.Add($wordBlock)

    $right = New-Object System.Windows.Controls.StackPanel
    $right.Margin = New-Object System.Windows.Thickness -ArgumentList 8, 0, 0, 0
    if ($Phonetic) {
        $ph = New-Object System.Windows.Controls.TextBlock
        $ph.Text = '/' + $Phonetic + '/'
        $ph.FontSize = 10.5
        $ph.Foreground = New-Brush '#7F93AE'
        $ph.FontFamily = 'Segoe UI'
        $ph.TextTrimming = 'CharacterEllipsis'
        [void]$right.Children.Add($ph)
    }
    $transBlock = New-Object System.Windows.Controls.TextBlock
    $transBlock.Text = $Translation
    $transBlock.FontSize = 11
    $transBlock.Foreground = New-Brush '#93A4BC'
    $transBlock.TextTrimming = 'CharacterEllipsis'
    [void]$right.Children.Add($transBlock)
    [System.Windows.Controls.Grid]::SetColumn($right, 1)
    [void]$grid.Children.Add($right)

    $row.Content = $grid
    $row.Add_Click({
        param($s, $e)
        try {
            if ([string]$s.Tag -eq 'online') { Accept-OnlineWord }
            else { Accept-LocalWord ([int]$s.Tag) }
        } catch { Add-Log 'ERROR' ("search click: {0}" -f $_.Exception.Message) }
    })
    return $row
}

# 输入阶段：只过滤本地表，零网络请求；按 Enter 才进入 Submit-Search。
function Update-SearchResults {
    if (-not $script:searchOpen) { return }
    $query = ''
    try { $query = [string]$script:ui.SearchBox.Text } catch { }
    Clear-SearchResults
    $script:searchState = 'idle'
    $script:searchError = ''
    $script:lookupResult = $null
    Clear-SearchFailureBanner
    if ([string]::IsNullOrWhiteSpace($query)) {
        Set-SearchHint '输入英文单词，按 Enter 查询：先查本地 3846 条四级词表，表里没有再联网（输入时不发请求）'
        return
    }
    $q = $query.Trim()
    $r = Find-LocalHits $q 40
    if ($r.total -eq 0) {
        if ($q -match '^[A-Za-z][A-Za-z''\-]*$') {
            Set-SearchHint ('本地词表没有「{0}」；按 Enter 联网查词（dict.youdao.com）' -f $q)
        } else {
            Set-SearchHint ('本地词表没有「{0}」；在线查词只支持英文单词' -f $q)
        }
        return
    }

    $script:searchState = 'local'
    $best = Find-LocalBestIndex $q
    if ($best.index -lt 0) {
        # 只有词内子串候选（如 case -> staircase）：可以点选，但 Enter 不自动接受，改走在线词条。
        Set-SearchHint ('本地只有 {0} 条近似条目（不联网）；按 Enter 联网查词「{1}」' -f $r.total, $q)
        return
    }
    $bestWord = [string]$script:words[[int]$best.index].word
    if ($r.total -gt 40) {
        Set-SearchHint ('本地命中 {0} 条，显示前 40 条（不联网）：Enter 选「{1}」，或点下面结果' -f $r.total, $bestWord)
    } else {
        Set-SearchHint ('本地命中 {0} 条（不联网）：Enter 选「{1}」，或点下面结果' -f $r.total, $bestWord)
    }
    foreach ($i in $r.hits) {
        $item = $script:words[$i]
        [void]$script:ui.SearchResults.Children.Add((New-ResultRow ([string]$item.word) ([string]$item.phonetic) ([string]$item.translation) $i))
    }
}

# 按 Enter：先本地（精确 → 词首前缀 → 释义子串），本地没有才联网。
function Submit-Search {
    if (-not $script:searchOpen) { return }
    if ($script:searchState -eq 'loading') { return }
    if ($script:searchState -eq 'result') { Accept-OnlineWord; return }
    $q = ''
    try { $q = ([string]$script:ui.SearchBox.Text).Trim() } catch { }
    if (-not $q) { return }
    if ($script:searchState -eq 'failed' -and $q -ieq $script:searchQuery) {
        Add-Log 'INFO' ("search retry word={0}" -f $q)
        Start-Lookup $q -Force
        return
    }
    $script:searchQuery = $q

    $local = Find-LocalBestIndex $q
    if ($local.index -ge 0) {
        $mode = 'local'
        if ($local.kind -eq 'prefix') { $mode = 'local-prefix' }
        elseif ($local.kind -eq 'translation') { $mode = 'local-translation' }
        Add-Log 'INFO' ("search submit q={0} mode={1} index={2}" -f $q, $mode, $local.index)
        Accept-LocalWord ([int]$local.index)
        return
    }
    if ($q.Length -gt 40 -or $q -notmatch '^[A-Za-z][A-Za-z''\-]*$') {
        Add-Log 'INFO' ("search submit q={0} mode=none (not an english word)" -f $q)
        Set-SearchHint ('本地词表没有「{0}」；在线查词只支持英文单词' -f $q)
        return
    }
    Add-Log 'INFO' ("search submit q={0} mode=online" -f $q)
    Start-Lookup $q
}

function Stop-LookupClient {
    try { if ($script:lookupClient) { $script:lookupClient.Dispose() } } catch { }
    $script:lookupClient = $null
    $script:lookupTask = $null
    $script:lookupClock = $null
}

# 一个进程内每个词最多请求一次：成功/失败结果都进缓存；只有用户明确重试（-Force）才再请求。
function Start-Lookup {
    param([string]$Word, [switch]$Force)
    if (-not $Word) { return }
    $key = $Word.ToLowerInvariant()

    # 同一个词已经在途：直接等它，不重复发请求
    if (-not $Force -and $script:lookupTask -and -not $script:lookupTask.IsCompleted -and $script:lookupWord -ieq $Word) {
        $script:searchState = 'loading'
        Set-SearchHint ('查询中…「{0}」（最多 {1} 秒）' -f $Word, $script:lookupTimeoutSec)
        return
    }

    if ($script:lookupCache.ContainsKey($key)) {
        $cached = $script:lookupCache[$key]
        if (-not $Force) {
            if ($cached.ok) {
                Add-Log 'INFO' ("lookup cache-hit word={0}" -f $cached.word)
                Show-LookupResult $cached
                Accept-OnlineWord
            } else {
                Add-Log 'INFO' ("lookup cache-fail word={0} reason={1}" -f $Word, $cached.error)
                Show-LookupFailure $cached.error
            }
            return
        }
        # 用户明确点放大镜 / 再按 Enter：允许对失败词重试一次
        [void]$script:lookupCache.Remove($key)
    }

    if ($script:lookupTask -and -not $script:lookupTask.IsCompleted) {
        # 换了一个词：取消上一个未完成请求（不写缓存）
        try { $script:lookupClient.CancelAsync() } catch { }
        Stop-LookupClient
    }

    $url = $script:lookupBase + [Uri]::EscapeDataString($Word)
    $script:lookupSeq++
    $script:lookupId = $script:lookupSeq
    $script:lookupWord = $Word
    $script:lookupClient = New-Object System.Net.WebClient
    try {
        $script:lookupClient.Headers.Add('User-Agent', 'WordTick/1.0 (desktop CET-4 card)')
        # 每次请求重新读系统代理：断网 / 恢复后不重启进程也能重试
        $script:lookupClient.Proxy = [System.Net.WebRequest]::GetSystemWebProxy()
        $script:lookupTask = $script:lookupClient.DownloadDataTaskAsync([string]$url)
        $script:lookupClock = [System.Diagnostics.Stopwatch]::StartNew()
        $script:lookupResult = $null
        $script:lookupState = 'loading'
        $script:searchState = 'loading'
        Clear-SearchResults
        Set-SearchHint ('查询中…「{0}」（最多 {1} 秒）' -f $Word, $script:lookupTimeoutSec)
        Add-Log 'INFO' ("lookup request #{0} word={1} url={2}" -f $script:lookupId, $Word, $url)
    } catch {
        $reason = Describe-Error $_.Exception
        Stop-LookupClient
        Complete-LookupFailure $Word $reason $script:lookupId 0
    }
}

# 容错取数组：JSON 里单元素可能是对象而不是数组。
# 用前置逗号返回，避免 PowerShell 把单元素数组展开成单个对象（否则后续 [0] / foreach 会错）。
function As-Array($Value) {
    if ($null -eq $Value) { return ,@() }
    if ($Value -is [System.Array]) { return ,$Value }
    return ,@($Value)
}

# 有道 ec 字典：word[0].trs[].tr[].l.i[] = 中文释义；usphone/ukphone/phone = 音标
function ConvertFrom-LookupJson([string]$Json, [string]$QueryWord) {
    if ([string]::IsNullOrWhiteSpace($Json)) { return $null }
    $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $js.MaxJsonLength = [int]::MaxValue
    $o = $js.DeserializeObject($Json)
    if (-not $o -or -not $o.ContainsKey('ec')) { return $null }
    $ec = $o['ec']
    if (-not $ec.ContainsKey('word')) { return $null }
    $arr = As-Array $ec['word']
    if ($arr.Count -eq 0) { return $null }
    $w0 = $arr[0]

    $parts = New-Object System.Collections.ArrayList
    foreach ($t in (As-Array $w0['trs'])) {
        foreach ($tt in (As-Array $t['tr'])) {
            $l = $tt['l']
            foreach ($i in (As-Array $l['i'])) {
                $s = [string]$i
                if ($s) { [void]$parts.Add(($s -replace '<[^>]+>', '')) }
            }
        }
    }
    if ($parts.Count -eq 0) { return $null }

    $word = $QueryWord
    try {
        $rp = $w0['return-phrase']['l']['i']
        $rpArr = As-Array $rp
        if ($rpArr.Count -gt 0) { $word = [string]$rpArr[0] }
    } catch { }
    # 拼错的词可能被接口回成另一个词：不借用别的词的结果
    if (-not [string]::Equals($word, $QueryWord, [StringComparison]::OrdinalIgnoreCase)) { return $null }

    $phone = ''
    foreach ($k in @('usphone', 'ukphone', 'phone')) {
        try { if ($w0[$k]) { $phone = [string]$w0[$k]; break } } catch { }
    }
    return [pscustomobject]@{
        word        = $word
        phonetic    = $phone
        translation = ($parts -join '；')
    }
}

function Show-LookupResult($Result) {
    if (-not $Result -or -not $Result.ok) { return }
    $script:lookupResult = $Result
    $script:lookupState = 'result'
    $script:searchState = 'result'
    Clear-SearchFailureBanner
    Clear-SearchResults
    [void]$script:ui.SearchResults.Children.Add((New-ResultRow ([string]$Result.word) ([string]$Result.phonetic) ([string]$Result.translation) 'online'))
    Set-SearchHint '按 Enter 或点结果接受；在线词不进轮换，满 60 秒后回到四级词表的下一词'
}

function Show-LookupFailure([string]$Reason) {
    $script:searchError = $Reason
    $script:lookupResult = $null
    $script:lookupState = 'failed'
    $script:searchState = 'failed'
    Clear-SearchResults
    Set-SearchHint ('查询失败：{0}；点放大镜或再按 Enter 重试' -f $Reason)
    Show-SearchFailureBanner $Reason
}

function Complete-LookupFailure([string]$Word, [string]$Reason, [int]$Id, [int]$ElapsedMs = 0) {
    $script:lookupCache[$Word.ToLowerInvariant()] = [pscustomobject]@{
        ok = $false; word = $Word; phonetic = ''; translation = ''; error = $Reason
        at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    }
    Add-Log 'WARN' ("lookup fail #{0} word={1} elapsed_ms={2} reason={3}" -f $Id, $Word, $ElapsedMs, $Reason)
    $current = ''
    try { $current = ([string]$script:ui.SearchBox.Text).Trim() } catch { }
    if ($script:searchOpen -and $current -ieq $Word) { Show-LookupFailure $Reason }
}

function Poll-Lookup {
    if (-not $script:lookupTask) { return }
    $task = $script:lookupTask
    if (-not $task.IsCompleted) {
        if ($script:lookupClock -and $script:lookupClock.Elapsed.TotalSeconds -gt $script:lookupTimeoutSec) {
            $id = $script:lookupId
            $w = $script:lookupWord
            try { $script:lookupClient.CancelAsync() } catch { }
            Stop-LookupClient
            Complete-LookupFailure $w ('查词超时（{0} 秒无响应）' -f $script:lookupTimeoutSec) $id ([int]($script:lookupTimeoutSec * 1000))
        }
        return
    }

    $id = $script:lookupId
    $w = $script:lookupWord
    $elapsed = 0
    if ($script:lookupClock) { $elapsed = [int]$script:lookupClock.ElapsedMilliseconds }
    $bytes = $null
    try { $bytes = $task.Result } catch {
        $reason = Describe-Error $_.Exception
        Stop-LookupClient
        Complete-LookupFailure $w $reason $id $elapsed
        return
    }
    Stop-LookupClient

    if (-not $bytes -or $bytes.Length -lt 20) {
        Complete-LookupFailure $w '查词接口返回内容为空' $id $elapsed
        return
    }
    $json = [System.Text.Encoding]::UTF8.GetString($bytes)
    $item = $null
    try { $item = ConvertFrom-LookupJson $json $w } catch { $item = $null }
    if (-not $item -or -not $item.translation) {
        Complete-LookupFailure $w '未收录该词（接口没有返回中文释义）' $id $elapsed
        return
    }
    $entry = [pscustomobject]@{
        ok = $true; word = $item.word; phonetic = $item.phonetic; translation = $item.translation
        error = ''; at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    }
    $script:lookupCache[$w.ToLowerInvariant()] = $entry
    Add-Log 'INFO' ("lookup ok #{0} word={1} elapsed_ms={2} phonetic={3} translation={4}" -f $id, $entry.word, $elapsed, $entry.phonetic, $entry.translation)
    $current = ''
    try { $current = ([string]$script:ui.SearchBox.Text).Trim() } catch { }
    if ($script:searchOpen -and $current -ieq $w) {
        Show-LookupResult $entry
        # 在线词条就是用户按 Enter 查的那个词：一次 Enter 直接落到正文。
        # 失败路径不关闭搜索面板，仍显示「查询失败：原因」。
        Accept-OnlineWord
    }
}

function Accept-LocalWord([int]$Index) {
    if ($Index -lt 0 -or $Index -ge $script:words.Count) { return }
    $word = [string]$script:words[$Index].word
    Goto-Word $Index 'search-local'
    Clear-SearchFailureBanner
    Add-Log 'INFO' ("accept local index={0} word={1} due_at={2}" -f $Index, $word, $script:due.ToLocalTime().ToString('HH:mm:ss'))
    Close-Search
}

# 在线词：正文照实显示 word / phonetic / translation；排名沿用「COCA 未收录」；
# idx 与 state.next_index 仍指向原四级游标，60 秒后由定时器回到它的下一个四级词。
function Accept-OnlineWord {
    $r = $script:lookupResult
    if (-not $r) { return }
    $now = [DateTimeOffset]::UtcNow
    Show-OnlineWord $r
    if ($script:paused) {
        $script:pauseRemain = [TimeSpan]::FromSeconds($IntervalSeconds)
        $script:due = $now.Add($script:pauseRemain)
    } else {
        $script:due = $now.AddSeconds($IntervalSeconds)
    }
    $script:lastTickSec = -1
    Update-Countdown $now
    Save-Runtime
    $nextIdx = Get-NextRotateIndex $script:idx
    Add-Log 'INFO' ("accept online word={0} cursor=#{1} next=#{2} due_at={3}" -f $r.word, ($script:idx + 1), ($nextIdx + 1), $script:due.ToLocalTime().ToString('HH:mm:ss'))
    Clear-SearchFailureBanner
    Close-Search
}

function Show-OnlineWord($Item) {
    if (-not $Item) { return }
    $word = [string]$Item.word
    $size = 34.0
    if ($word.Length -gt 12) { $size = 25.0 }
    elseif ($word.Length -gt 9) { $size = 29.0 }

    $script:ui.WordText.Text = $word
    $script:ui.WordText.FontSize = $size
    if ($Item.phonetic) { $script:ui.PhoneticText.Text = '/' + [string]$Item.phonetic + '/' }
    else { $script:ui.PhoneticText.Text = '' }
    $script:ui.TranslationText.Text = [string]$Item.translation
    # 在线词拿不到 COCA 排名：沿用既有文案，不编造、不借用
    $script:ui.MetaText.Text = 'COCA 未收录 · 在线词'

    $script:lastWord = $word
    $script:showing = $true
    $script:onlineWord = $Item
    # 游标不动：不是 state.next_index 指向在线词，重开仍从四级词续上
    $script:stateNext = $script:idx
    Set-ControlsEnabled $true
    Save-State
    Save-Runtime
    Set-Fade $script:ui.WordText
    Set-Fade $script:ui.TranslationText
}

function Open-Search {
    if ($script:searchOpen -or $script:words.Count -eq 0) { return }
    $script:searchOpen = $true
    $script:searchState = 'idle'
    $script:searchError = ''
    $script:lookupResult = $null
    $script:ui.SearchBox.Text = ''
    Clear-SearchResults
    Set-SearchHint '输入英文单词，按 Enter 查询：先查本地 3846 条四级词表，表里没有再联网（输入时不发请求）'
    $script:ui.SearchPanel.Visibility = 'Visible'
    Clear-SearchFailureBanner
    $script:win.UpdateLayout()
    Save-Runtime
    Add-Log 'INFO' ("search open foreground={0}" -f (Test-IsForeground))
    # 点放大镜不抢前台；只有卡片本来就是前台时才把键盘焦点给输入框
    if (Test-IsForeground) { try { [void]$script:ui.SearchBox.Focus() } catch { } }
}

function Close-Search {
    if (-not $script:searchOpen) { return }
    $wasOnline = ($null -ne $script:onlineWord)
    $script:searchOpen = $false
    $script:searchState = 'idle'
    $script:lookupResult = $null
    $script:ui.SearchPanel.Visibility = 'Collapsed'
    $script:ui.SearchBox.Text = ''
    Clear-SearchResults
    Set-SearchHint ''
    Clear-SearchFailureBanner
    # 正文从未被搜索结果预览替换：收起不调用 Show-Word，当前词与游标原封不动
    $script:win.UpdateLayout()
    Save-Runtime
    $suffix = ''
    if ($wasOnline) { $suffix = ' online' }
    Add-Log 'INFO' ("search close (keep #{0} {1}{2})" -f ($script:idx + 1), $script:lastWord, $suffix)
    if (Test-IsForeground) { try { [void]$script:win.Focus() } catch { } }
}

function Toggle-Search {
    if (-not $script:searchOpen) { Open-Search; return }
    if ($script:searchState -eq 'failed') {
        $q = ''
        try { $q = ([string]$script:ui.SearchBox.Text).Trim() } catch { }
        if ($q) {
            Add-Log 'INFO' ("search retry word={0}" -f $q)
            Start-Lookup $q -Force
            return
        }
    }
    Close-Search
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
            if ($script:onlineWord) { $script:ui.CountdownText.Text = '已暂停 · 在线词剩 {0}s' -f $remain }
            else { $script:ui.CountdownText.Text = '已暂停 · 剩 {0}s' -f $remain }
        } else {
            if ($script:onlineWord) { $script:ui.CountdownText.Text = '在线词 · {0}s 后回四级' -f $remain }
            else { $script:ui.CountdownText.Text = '{0}s 后换词' -f $remain }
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
        # 完整加载 3846 条：搜索 / 上一个 / 下一个要覆盖全部本地词条；
        # -MinFrequencyRank 只在自动轮换时跳过超基础词（见 Get-NextRotateIndex）。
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

# 自动轮换只允许的词条下标（跳过词频前 N 名的超基础词）；顺序与旧版筛选后的表一致。
function Get-RotationIndices {
    $rot = New-Object System.Collections.ArrayList
    $n = $script:words.Count
    if ($n -le 0) { return @() }
    if ($MinFrequencyRank -le 0) {
        for ($i = 0; $i -lt $n; $i++) { [void]$rot.Add($i) }
        return @($rot)
    }
    for ($i = 0; $i -lt $n; $i++) {
        $rank = 0
        try { $rank = [int]$script:words[$i].rank } catch { $rank = 0 }
        if ($rank -le 0 -or $rank -ge $MinFrequencyRank) { [void]$rot.Add($i) }
    }
    return @($rot)
}

function Apply-Words($List, [string]$Origin) {
    $oldCount = $script:words.Count
    $script:words = @($List)
    if ($script:words.Count -eq 0) { return $false }

    if ($oldCount -eq 0) {
        # 一次性迁移：旧版 state.next_index 是 2832 条轮换表的下标，新版保留完整 3846 条表（搜索 /
        # 上一个 / 下一个要覆盖全部词条）。轮换顺序没变，只是下标基数变了，按“轮换合格序列”映射一次。
        if (-not $script:stateMigrated) {
            $script:stateMigrated = $true
            if ($script:stateCount -gt 0 -and $script:stateCount -ne $script:words.Count) {
                $rot = @(Get-RotationIndices)
                if ($rot.Count -eq $script:stateCount) {
                    $old = $script:nextIndex
                    $mapped = $rot[0]
                    if ($old -lt $rot.Count) { $mapped = $rot[$old] }
                    Add-Log 'INFO' ("state migrate: next_index {0}/{1} -> {2}/{3} word={4}" -f $old, $script:stateCount, $mapped, $script:words.Count, $script:words[$mapped].word)
                    $script:nextIndex = $mapped
                    $script:stateNext = $mapped
                } else {
                    Add-Log 'WARN' ("state migrate skipped: words_count={0} rotation={1} full={2}" -f $script:stateCount, $rot.Count, $script:words.Count)
                }
            }
        }
        # 首次拿到词表：从持久化的位置继续，开始 60 秒节奏
        $start = $script:nextIndex
        if (-not $script:hadState) { $start = Get-FirstRotateIndex }
        if ($start -lt 0) { $start = 0 }
        $resumeSame = $false
        if ($script:hadState -and $script:resumeWord) {
            $probe = ((($start % $script:words.Count) + $script:words.Count) % $script:words.Count)
            if ([string]$script:words[$probe].word -eq $script:resumeWord) { $resumeSame = $true }
        }
        if ($resumeSame) { Show-Word $start } else { Show-Word $start -Advance }
        $script:due = [DateTimeOffset]::UtcNow.AddSeconds($IntervalSeconds)
        $mode = if ($resumeSame) { 'resume-same' } else { 'continue-next' }
        Add-Log 'INFO' ("words ready from {0}: {1} 条，{2} 起点 #{3} = {4}" -f $Origin, $script:words.Count, $mode, ($script:idx + 1), $script:lastWord)
    } else {
        # 刷新词表：保持当前词/节奏，只修正越界并刷新计数；手动选中的词继续钉住重开位置
        if ($script:onlineWord) {
            # 在线词展示期间词表刷新完成：不要用 Show-Word 把正文换回四级词，保持 60 秒节奏
            Add-Log 'INFO' ("words refreshed from {0}: {1} 条 (keep online word {2})" -f $Origin, $script:words.Count, $script:onlineWord.word)
            return $true
        }
        $keep = $script:idx
        if ($keep -ge $script:words.Count) { $keep = $script:words.Count - 1 }
        $advance = ($script:stateNext -ne $script:idx)
        Show-Word $keep -Advance:$advance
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
            # 每次请求重新读系统代理：断网 / 恢复后下一次重试能自动恢复
            $wc.Proxy = [System.Net.WebRequest]::GetSystemWebProxy()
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
    $script:hadState = $true
    $script:nextIndex = [int]$state.next_index
    if ($script:nextIndex -lt 0) { $script:nextIndex = 0 }
    if ($state.last_word) { $script:resumeWord = [string]$state.last_word }
    if ($state.words_count -ne $null) { $script:stateCount = [int]$state.words_count }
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
$script:ui.BtnSearch.Add_Click({
    try { Toggle-Search } catch { Add-Log 'ERROR' ("search toggle: {0}" -f $_.Exception.Message) }
})
$script:ui.BtnPrev.Add_Click({
    try { Goto-Word ($script:idx - 1) 'prev' } catch { Add-Log 'ERROR' ("prev: {0}" -f $_.Exception.Message) }
})
$script:ui.BtnNext.Add_Click({
    try { Goto-Word ($script:idx + 1) 'next' } catch { Add-Log 'ERROR' ("next: {0}" -f $_.Exception.Message) }
})
$script:ui.SearchBox.Add_TextChanged({
    try { Update-SearchResults } catch { Add-Log 'ERROR' ("search filter: {0}" -f $_.Exception.Message) }
})
$script:ui.SearchBox.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq 'Escape') {
        # 输入框有焦点时 Esc 只收起搜索，不退出程序
        try { Close-Search } catch { }
        $e.Handled = $true
    } elseif ($e.Key -eq 'Enter') {
        # 输入过程零请求；只有 Enter 才查词（本地命中不发请求，本地没有再联网）
        try { Submit-Search } catch { Add-Log 'ERROR' ("search submit: {0}" -f $_.Exception.Message) }
        $e.Handled = $true
    }
})
# 点输入框：允许这一次激活（三个按钮不会走到这里），确保能连续打字 / 选中 / 删除
$script:ui.SearchBox.Add_PreviewMouseLeftButtonDown({
    try {
        if (-not (Test-IsForeground)) { [void]$script:win.Activate() }
        [void]$script:ui.SearchBox.Focus()
    } catch { }
})
# 点卡片的非按钮区域（正文 / 空白）：显式激活窗口并把键盘焦点给窗口，
# 否则 WS_EX_NOACTIVATE 下只能拖动、按 Esc 到不了窗口，退出方式就少了「搜索未展开时的 Esc」。
$script:ui.Card.Add_PreviewMouseLeftButtonDown({
    param($s, $e)
    try {
        $el = $e.OriginalSource
        while ($el -and $el -ne $script:ui.Card) {
            if ($el -is [System.Windows.Controls.Primitives.ButtonBase] -or
                $el -is [System.Windows.Controls.TextBox]) { return }
            if ($el -is [System.Windows.Media.Visual]) { $el = [System.Windows.Media.VisualTreeHelper]::GetParent($el) }
            else { $el = $null }
        }
        Set-NoActivate $false
        if (-not (Test-IsForeground)) { [void]$script:win.Activate() }
        [void]$script:win.Focus()
    } catch { }
})
$script:ui.Card.Add_MouseLeftButtonDown({
    param($s, $e)
    try {
        # 搜索区 / 按钮 / 输入框里的点击不启动整卡拖动；只有卡片空白处才 DragMove。
        # （WPF 的 MouseLeftButtonDown 在部分控件上仍会到达 Card，所以这里按原始命中元素判断。）
        $el = $e.OriginalSource
        while ($el -and $el -ne $script:ui.SearchPanel -and $el -ne $script:ui.Card) {
            if ($el -is [System.Windows.Controls.Primitives.ButtonBase] -or
                $el -is [System.Windows.Controls.TextBox]) { return }
            if ($el -is [System.Windows.Media.Visual]) { $el = [System.Windows.Media.VisualTreeHelper]::GetParent($el) }
            else { $el = $null }
        }
        if ($el -eq $script:ui.SearchPanel) { return }
        $script:win.DragMove()
    } catch { }
})
# 搜索区空白处也不冒泡成拖动（输入框/结果行由上面的命中判断兜底）
$script:ui.SearchPanel.Add_MouseLeftButtonDown({
    param($s, $e)
    $e.Handled = $true
})
$script:win.Add_KeyDown({
    param($s, $e)
    if ($e.Key -eq 'Escape') {
        if ($script:searchOpen) {
            try { Close-Search } catch { }
        } else {
            $script:win.Close()
        }
        $e.Handled = $true
    }
})
$script:win.Add_LocationChanged({
    $script:runtimeDirty = $true
})

# 窗口失活后恢复 WS_EX_NOACTIVATE，下一次点按钮又不会抢前台。
$script:win.Add_Deactivated({ Set-NoActivate $true })

# 按钮（放大镜 / 上一个 / 下一个 / 暂停 / 退出 / 结果行）：WS_EX_NOACTIVATE + WM_MOUSEACTIVATE
# 返回 MA_NOACTIVATE，点击不会激活窗口、不会抢别的前台窗口，但鼠标消息照常送达，Click 依然有效。
# 输入框 / 卡片空白：先摘掉 WS_EX_NOACTIVATE，再允许这次激活（否则输入框拿不到键盘焦点）。
$script:win.Add_SourceInitialized({
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:win)
        Set-NoActivate $true
        $source = [System.Windows.Interop.HwndSource]::FromHwnd($helper.Handle)
        if ($source) {
            [void]$source.AddHook({
                param([IntPtr]$h, [int]$msg, [IntPtr]$wParam, [IntPtr]$lParam, [ref]$handled)
                if ($msg -eq 0x0021) {
                    try {
                        $pt = New-Object WtNative+POINT
                        if ([WtNative]::GetCursorPos([ref]$pt)) {
                            $p = $script:win.PointFromScreen((New-Object System.Windows.Point -ArgumentList $pt.X, $pt.Y))
                            $el = $script:win.InputHitTest($p)
                            while ($el -and -not ($el -is [System.Windows.Controls.Primitives.ButtonBase])) {
                                if ($el -is [System.Windows.Media.Visual]) { $el = [System.Windows.Media.VisualTreeHelper]::GetParent($el) }
                                else { $el = $null }
                            }
                            $handled.Value = $true
                            if ($el) {
                                Set-NoActivate $true
                                return [IntPtr]3   # MA_NOACTIVATE
                            }
                            # 输入框 / 卡片空白：允许这一次激活（输入框否则拿不到键盘焦点）
                            Set-NoActivate $false
                            try { [void][WtNative]::SetForegroundWindow($h) } catch { }
                            return [IntPtr]1       # MA_ACTIVATE
                        }
                    } catch { Add-Log 'WARN' ("mouseactivate: {0}" -f $_.Exception.Message) }
                }
                return [IntPtr]::Zero
            })
        }
    } catch { Add-Log 'ERROR' ("mouseactivate hook: {0}" -f $_.Exception.Message) }
})

$script:win.Add_Closing({
    try {
        $script:timer.Stop()
        # 只有真正显示过词条才写进度；stateNext 已由 Show-Word 按自动/手动语义设好：
        # 自动换词指向下一个词，手动/搜索跳转指向当前词（重开先把这个词续上）。
        if ($script:showing) { Save-State }
        Save-Runtime
        Add-Log 'INFO' ("exit at #{0} {1}" -f $script:idx, $script:lastWord)
    } catch { }
    try { Stop-Requests } catch { }
    try { Stop-LookupClient } catch { }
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

        # 0) 二次启动请求：现有实例可能被最小化 / 被挡住，卡片又不在任务栏；在这里恢复。
        $restorePath = Join-Path $script:dataDir 'restore.request'
        if (Test-Path $restorePath) {
            try { Remove-Item -Force $restorePath -ErrorAction SilentlyContinue } catch { }
            try {
                $script:win.Show()
                if ($script:win.WindowState -eq [System.Windows.WindowState]::Minimized) {
                    $script:win.WindowState = [System.Windows.WindowState]::Normal
                }
                $script:win.Topmost = $true
                [void]$script:win.Activate()
                Add-Log 'INFO' 'restore requested by second launch'
            } catch {
                Add-Log 'WARN' ("restore failed: {0}" -f $_.Exception.Message)
            }
        }

        # 1) 网络任务推进（并行请求 / 查词都只在主线程读已完成的结果，不阻塞 UI）
        if ($script:fetchState -eq 'pending') { Poll-Requests }
        if ($script:lookupTask) { Poll-Lookup }
        if ($script:fetchState -eq 'failed' -and $now -ge $script:retryDue) {
            Add-Log 'INFO' 'retry cycle'
            Start-Requests
        }

        # 2) 换词：按墙钟判断，窗口不在前台也照常；暂停时这一层冻结（网络/状态更新仍在上面照常跑）
        if (-not $script:paused -and $script:showing -and $now -ge $script:due) {
            $fromOnline = ($null -ne $script:onlineWord)
            $nextIndex = Get-NextRotateIndex $script:idx
            Show-Word $nextIndex -Advance
            $script:due = $now.AddSeconds($IntervalSeconds)
            if ($fromOnline) {
                Add-Log 'INFO' ("switch from-online -> #{0} {1}" -f $script:idx, $script:lastWord)
            } else {
                Add-Log 'INFO' ("switch -> #{0} {1}" -f $script:idx, $script:lastWord)
            }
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
