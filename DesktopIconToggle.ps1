#requires -Version 5.1
<#
.SYNOPSIS
    桌面图标开关 —— 桌面悬浮小窗，一键显示 / 隐藏 Windows 桌面图标。

.DESCRIPTION
    Windows 10 / 11 的“显示桌面图标”只能通过桌面右键菜单操作，没有系统级快捷键。
    本脚本在桌面上放一个可拖动的小悬浮条，单击即可切换桌面图标的显示状态，并提供：
      * 右键菜单：始终置顶、不透明度、全局快捷键、开机自启、隐藏到托盘、退出
      * 全局快捷键 Ctrl+Alt+D
      * 记忆窗口位置与各项设置（存放在 %LOCALAPPDATA%\DesktopIconToggle\config.json）
      * 托盘图标：左键切换、右键菜单

.PARAMETER NoTray
    不创建通知区域（托盘）图标。

.PARAMETER StartHidden
    启动后先把悬浮窗隐藏到托盘，需要托盘可用（不要和 -NoTray 一起用）。

.PARAMETER ToggleOnce
    只切换一次桌面图标状态然后退出，不创建窗口。便于把本脚本绑定到其它快捷键工具。

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\DesktopIconToggle.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\DesktopIconToggle.ps1 -ToggleOnce

.NOTES
    适用：Windows 10 / 11 · Windows PowerShell 5.1（系统自带，无需安装任何东西）
#>

[CmdletBinding()]
param(
    [switch]$NoTray,
    [switch]$StartHidden,
    [switch]$ToggleOnce
)

# 任何未捕获的异常都记录日志并提示，避免“点了没反应”
trap {
    $detail = $_ | Out-String
    $logPath = Join-Path $env:TEMP 'DesktopIconToggle-error.log'
    try { $detail | Set-Content -LiteralPath $logPath -Encoding UTF8 } catch { }
    try {
        Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
        [void][System.Windows.MessageBox]::Show(
            ("启动失败：`n`n" + $detail + "`n`n详细信息已写入：`n" + $logPath),
            '桌面图标开关', 'OK', 'Error')
    } catch { }
    exit 1
}

$script:AppName      = '桌面图标开关'
$script:AdvKey       = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$script:ConfigDir    = Join-Path $env:LOCALAPPDATA 'DesktopIconToggle'
$script:ConfigPath   = Join-Path $script:ConfigDir 'config.json'
$script:VbsPath      = Join-Path $PSScriptRoot 'Launch.vbs'
$script:StartupPath  = Join-Path ([Environment]::GetFolderPath('Startup')) '桌面图标开关.lnk'
$script:HotkeyId     = 0x4A21
$script:HotkeyMods   = 0x4003   # MOD_CONTROL | MOD_ALT | MOD_NOREPEAT
$script:HotkeyVk     = 0x44     # VK_D
$script:BaseOpacity  = 0.95
$script:NativeReady  = $false
$script:Toggling     = $false
$script:UiHidden     = $false

# ---------------------------------------------------------------------------
# 原生 API
# ---------------------------------------------------------------------------
try {
    Add-Type -Namespace DesktopToggle -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern System.IntPtr FindWindow(string lpClassName, string lpWindowName);

[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern System.IntPtr FindWindowEx(System.IntPtr hWndParent, System.IntPtr hWndChildAfter, string lpszClass, string lpszWindow);

[System.Runtime.InteropServices.DllImport("user32.dll")]
[return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
public static extern bool IsWindowVisible(System.IntPtr hWnd);

[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern System.IntPtr SendMessageTimeout(System.IntPtr hWnd, uint Msg, System.IntPtr wParam, System.IntPtr lParam, uint fuFlags, uint uTimeout, out System.IntPtr lpdwResult);

[System.Runtime.InteropServices.DllImport("shell32.dll")]
public static extern void SHChangeNotify(uint wEventId, uint uFlags, System.IntPtr dwItem1, System.IntPtr dwItem2);

[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
[return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
public static extern bool RegisterHotKey(System.IntPtr hWnd, int id, uint fsModifiers, uint vk);

[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
[return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
public static extern bool UnregisterHotKey(System.IntPtr hWnd, int id);
'@
    $script:NativeReady = $true
} catch {
    $script:NativeReady = $false
}

# ---------------------------------------------------------------------------
# 桌面图标状态 / 切换
# ---------------------------------------------------------------------------
function Test-IconsHiddenRegistry {
    <# 读取 HideIcons：0 = 显示图标，1 = 隐藏图标（值不存在视为显示） #>
    try {
        $item = Get-ItemProperty -LiteralPath $script:AdvKey -Name 'HideIcons' -ErrorAction SilentlyContinue
        if ($null -eq $item) { return $false }
        return ([int]$item.HideIcons -ne 0)
    } catch {
        return $false
    }
}

function Set-IconsHiddenRegistry {
    param([bool]$Hidden)
    if (-not (Test-Path -LiteralPath $script:AdvKey)) {
        New-Item -Path $script:AdvKey -Force -ErrorAction Stop | Out-Null
    }
    New-ItemProperty -LiteralPath $script:AdvKey -Name 'HideIcons' `
        -Value ([int]$Hidden) -PropertyType DWord -Force -ErrorAction Stop | Out-Null
}

function Find-DesktopDefView {
    <# 找到承载桌面图标的 SHELLDLL_DefView 窗口（Win11 下可能在 WorkerW 里） #>
    if (-not $script:NativeReady) { return [IntPtr]::Zero }
    $nullName = [NullString]::Value
    $fallback = [IntPtr]::Zero

    $progman = [DesktopToggle.Native]::FindWindow('Progman', $nullName)
    if ($progman -ne [IntPtr]::Zero) {
        $defView = [DesktopToggle.Native]::FindWindowEx($progman, [IntPtr]::Zero, 'SHELLDLL_DefView', $nullName)
        if ($defView -ne [IntPtr]::Zero) {
            $listView = [DesktopToggle.Native]::FindWindowEx($defView, [IntPtr]::Zero, 'SysListView32', $nullName)
            if ($listView -ne [IntPtr]::Zero) { return $defView }
            $fallback = $defView
        }
    }

    # 有些系统（尤其是多显示器 / Win11）图标视图在某个 WorkerW 下面
    $worker = [DesktopToggle.Native]::FindWindowEx([IntPtr]::Zero, [IntPtr]::Zero, 'WorkerW', $nullName)
    while ($worker -ne [IntPtr]::Zero) {
        $defView = [DesktopToggle.Native]::FindWindowEx($worker, [IntPtr]::Zero, 'SHELLDLL_DefView', $nullName)
        if ($defView -ne [IntPtr]::Zero) {
            $listView = [DesktopToggle.Native]::FindWindowEx($defView, [IntPtr]::Zero, 'SysListView32', $nullName)
            if ($listView -ne [IntPtr]::Zero) { return $defView }
            if ($fallback -eq [IntPtr]::Zero) { $fallback = $defView }
        }
        $worker = [DesktopToggle.Native]::FindWindowEx([IntPtr]::Zero, $worker, 'WorkerW', $nullName)
    }
    return $fallback
}

function Send-DesktopCommand {
    <# 向桌面视图发送 WM_COMMAND，例如 0x7402 = 显示/隐藏桌面图标 #>
    param([int]$Command, [int]$TimeoutMs = 800)
    if (-not $script:NativeReady) { return $false }
    $defView = Find-DesktopDefView
    if ($defView -eq [IntPtr]::Zero) { return $false }
    try {
        $result = [IntPtr]::Zero
        [void][DesktopToggle.Native]::SendMessageTimeout(
            $defView, 0x0111, [IntPtr]::new($Command), [IntPtr]::Zero,
            0x0002, [uint32]$TimeoutMs, [ref]$result)
        return $true
    } catch {
        return $false
    }
}

function Invoke-ShellRefresh {
    <# 通知资源管理器重新读取外壳设置 #>
    if (-not $script:NativeReady) { return }
    try {
        [DesktopToggle.Native]::SHChangeNotify(0x08000000, 0x1000, [IntPtr]::Zero, [IntPtr]::Zero)
    } catch { }
    try {
        $result = [IntPtr]::Zero
        [void][DesktopToggle.Native]::SendMessageTimeout(
            [IntPtr]::new(0xFFFF), 0x001A, [IntPtr]::Zero, [IntPtr]::Zero,
            0x0002, 800, [ref]$result)
    } catch { }
}

function Get-DesktopIconsVisibleByWindow {
    <# 通过桌面列表视图是否可见来判断状态；判断不了时返回 $null #>
    if (-not $script:NativeReady) { return $null }
    $defView = Find-DesktopDefView
    if ($defView -eq [IntPtr]::Zero) { return $null }
    $listView = [DesktopToggle.Native]::FindWindowEx($defView, [IntPtr]::Zero, 'SysListView32', [NullString]::Value)
    if ($listView -eq [IntPtr]::Zero) { return $null }
    try {
        return [DesktopToggle.Native]::IsWindowVisible($listView)
    } catch {
        return $null
    }
}

function Set-DesktopIconsHidden {
    <# 把桌面图标切换到指定状态，成功返回 $true #>
    param([bool]$Hidden)

    $before = Test-IconsHiddenRegistry
    if ($before -eq $Hidden) { return $true }

    # 如果“列表视图可见性”与注册表状态一致，就把它当作可信的第二判据，
    # 以防某些系统上切换后注册表没有立刻更新。
    $windowVisible = Get-DesktopIconsVisibleByWindow
    $trustWindowState = $false
    if ($null -ne $windowVisible) {
        $trustWindowState = ((-not $windowVisible) -eq $before)
    }

    # 1) 首选：桌面右键菜单“显示桌面图标”使用的同一条 Shell 命令
    if (Send-DesktopCommand -Command 0x7402) {
        Start-Sleep -Milliseconds 320
        if ((Test-IconsHiddenRegistry) -eq $Hidden) { return $true }
        if ($trustWindowState -and ((Get-DesktopIconsVisibleByWindow) -eq (-not $Hidden))) {
            try { Set-IconsHiddenRegistry -Hidden $Hidden } catch { }
            return $true
        }
    }

    # 2) 次选：Shell.Application 的原生 ToggleDesktop
    try {
        $shell = New-Object -ComObject Shell.Application
        try {
            $shell.ToggleDesktop()
        } finally {
            if ($shell) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
        }
        Start-Sleep -Milliseconds 320
        if ((Test-IconsHiddenRegistry) -eq $Hidden) { return $true }
        if ($trustWindowState -and ((Get-DesktopIconsVisibleByWindow) -eq (-not $Hidden))) {
            try { Set-IconsHiddenRegistry -Hidden $Hidden } catch { }
            return $true
        }
    } catch { }

    # 3) 兜底：直接写设置并刷新外壳
    try {
        Set-IconsHiddenRegistry -Hidden $Hidden
        Invoke-ShellRefresh
        Start-Sleep -Milliseconds 160
    } catch { }

    return ((Test-IconsHiddenRegistry) -eq $Hidden)
}

# ---------------------------------------------------------------------------
# 命令行：只切换一次
# ---------------------------------------------------------------------------
if ($ToggleOnce) {
    $target = -not (Test-IconsHiddenRegistry)
    $ok = Set-DesktopIconsHidden -Hidden $target
    if ($ok) {
        if ($target) { Write-Output '桌面图标：已隐藏' } else { Write-Output '桌面图标：已显示' }
        exit 0
    }
    [Console]::Error.WriteLine('切换桌面图标失败。')
    exit 1
}

# ---------------------------------------------------------------------------
# 运行环境检查
# ---------------------------------------------------------------------------
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne [Threading.ApartmentState]::STA) {
    $argList = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
                 '-File', ('"' + $PSCommandPath + '"'))
    if ($NoTray) { $argList += '-NoTray' }
    if ($StartHidden) { $argList += '-StartHidden' }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argList | Out-Null
    return
}

# 单实例：避免双击多次开出一堆悬浮窗
$script:Mutex = $null
try {
    $created = $false
    $script:Mutex = [Threading.Mutex]::new($true, 'Local\DesktopIconToggle.SingleInstance', [ref]$created)
    $isFirstInstance = $created
    if (-not $isFirstInstance) {
        # 已有实例在运行。若上一个实例是异常退出（互斥体被遗弃），这里会接管并继续启动。
        try {
            $isFirstInstance = $script:Mutex.WaitOne(0)
        } catch [System.Threading.AbandonedMutexException] {
            $isFirstInstance = $true
        }
    }
    if (-not $isFirstInstance) {
        $script:Mutex.Dispose()
        exit 0
    }
} catch { }

try {
    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName PresentationCore
    Add-Type -AssemblyName WindowsBase
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
} catch {
    throw '无法加载 WPF / WinForms 组件，请确认系统为 Windows 10 或 11。'
}

# ---------------------------------------------------------------------------
# 配置读写
# ---------------------------------------------------------------------------
$script:Config = [ordered]@{
    Left    = $null
    Top     = $null
    Topmost = $true
    Opacity = 0.95
    Hotkey  = $true
}

if (Test-Path -LiteralPath $script:ConfigPath) {
    try {
        $saved = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($key in @($script:Config.Keys)) {
            $prop = $saved.PSObject.Properties[$key]
            if ($null -ne $prop -and $null -ne $prop.Value) {
                $script:Config[$key] = $prop.Value
            }
        }
    } catch { }
}

$script:Config.Topmost = [bool]$script:Config.Topmost
$script:Config.Hotkey = [bool]$script:Config.Hotkey
try {
    $opacity = [double]$script:Config.Opacity
} catch {
    $opacity = 0.95
}
if ($opacity -lt 0.35 -or $opacity -gt 1.0) { $opacity = 0.95 }
$script:Config.Opacity = $opacity
$script:BaseOpacity = $opacity

foreach ($posKey in @('Left', 'Top')) {
    $value = $script:Config[$posKey]
    if ($null -ne $value) {
        try {
            $script:Config[$posKey] = [double]$value
        } catch {
            $script:Config[$posKey] = $null
        }
    }
}

function Save-Config {
    if (-not $script:Window) { return }
    try {
        if ([double]::IsNaN($script:Window.Left) -or [double]::IsNaN($script:Window.Top)) { return }
        if (-not (Test-Path -LiteralPath $script:ConfigDir)) {
            New-Item -ItemType Directory -Path $script:ConfigDir -Force -ErrorAction Stop | Out-Null
        }
        $script:Config.Left = [math]::Round($script:Window.Left, 1)
        $script:Config.Top = [math]::Round($script:Window.Top, 1)
        $script:Config.Topmost = [bool]$script:Window.Topmost
        $script:Config.Opacity = [double]$script:BaseOpacity
        $script:Config | ConvertTo-Json | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8 -ErrorAction Stop
    } catch { }
}

# ---------------------------------------------------------------------------
# 开机自启
# ---------------------------------------------------------------------------
function Test-Autostart {
    try { return (Test-Path -LiteralPath $script:StartupPath) } catch { return $false }
}

function Set-Autostart {
    param([bool]$Enable)

    if ($Enable) {
        if (Test-Path -LiteralPath $script:VbsPath) {
            $target = Join-Path $env:SystemRoot 'System32\wscript.exe'
            $arguments = '"' + $script:VbsPath + '"'
        } else {
            $target = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $arguments = '-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '"'
        }
        $wsh = New-Object -ComObject WScript.Shell
        try {
            $shortcut = $wsh.CreateShortcut($script:StartupPath)
            $shortcut.TargetPath = $target
            $shortcut.Arguments = $arguments
            $shortcut.WorkingDirectory = $PSScriptRoot
            $shortcut.Description = '桌面图标显示 / 隐藏悬浮开关'
            $shortcut.Save()
        } finally {
            if ($wsh) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wsh) }
        }
    } else {
        if (Test-Path -LiteralPath $script:StartupPath) {
            Remove-Item -LiteralPath $script:StartupPath -Force -ErrorAction Stop
        }
    }
}

# ---------------------------------------------------------------------------
# 界面状态
# ---------------------------------------------------------------------------
function Update-Ui {
    if (-not $script:StateText) { return }
    $hidden = Test-IconsHiddenRegistry
    $script:UiHidden = $hidden
    if ($hidden) {
        $script:StateText.Text = '已隐藏'
        $script:Dot.Fill = $script:BrushDotOff
        $script:DotRing.Fill = $script:BrushRingOff
    } else {
        $script:StateText.Text = '显示中'
        $script:Dot.Fill = $script:BrushDotOn
        $script:DotRing.Fill = $script:BrushRingOn
    }
}

function Invoke-Toggle {
    if ($script:Toggling) { return }
    $script:Toggling = $true
    $succeeded = $false
    try {
        $target = -not (Test-IconsHiddenRegistry)
        $succeeded = Set-DesktopIconsHidden -Hidden $target
    } catch {
        $succeeded = $false
    } finally {
        $script:Toggling = $false
    }
    Update-Ui
    if (-not $succeeded -and $script:StateText) {
        # 切换失败时给出短暂提示，避免用户以为程序没反应
        $script:StateText.Text = '切换失败'
        try {
            $script:FailTimer.Stop()
            $script:FailTimer.Start()
        } catch { }
    }
}

# ---------------------------------------------------------------------------
# 全局快捷键 Ctrl+Alt+D
# ---------------------------------------------------------------------------
function Enable-GlobalHotkey {
    if ($script:HotkeyOn) { return $true }
    if (-not $script:NativeReady -or $script:Hwnd -eq [IntPtr]::Zero) { return $false }
    try {
        $ok = [DesktopToggle.Native]::RegisterHotKey(
            $script:Hwnd, $script:HotkeyId, [uint32]$script:HotkeyMods, [uint32]$script:HotkeyVk)
        $script:HotkeyOn = [bool]$ok
        return [bool]$ok
    } catch {
        return $false
    }
}

function Disable-GlobalHotkey {
    if (-not $script:HotkeyOn) { return }
    try {
        [void][DesktopToggle.Native]::UnregisterHotKey($script:Hwnd, $script:HotkeyId)
    } catch { }
    $script:HotkeyOn = $false
}

# ---------------------------------------------------------------------------
# 主窗口
# ---------------------------------------------------------------------------
$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="桌面图标开关"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        ShowInTaskbar="False"
        Topmost="True"
        ResizeMode="NoResize"
        SizeToContent="WidthAndHeight"
        WindowStartupLocation="Manual"
        ShowActivated="False"
        FontFamily="Microsoft YaHei UI"
        TextOptions.TextFormattingMode="Display"
        UseLayoutRounding="True"
        SnapsToDevicePixels="True">
    <Border x:Name="Root" Margin="10" Padding="10,8,16,8"
            CornerRadius="12" Background="#F218181B"
            BorderBrush="#33FFFFFF" BorderThickness="1"
            Cursor="Hand">
        <Border.Effect>
            <DropShadowEffect BlurRadius="14" ShadowDepth="2" Direction="270"
                              Color="#000000" Opacity="0.55" RenderingBias="Performance"/>
        </Border.Effect>
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
            <Grid Width="26" Height="26" Margin="0,0,10,0" VerticalAlignment="Center">
                <Ellipse x:Name="DotRing" Width="26" Height="26" Fill="#264ADE80"/>
                <Ellipse x:Name="Dot" Width="9" Height="9" Fill="#4ADE80"
                         HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <StackPanel VerticalAlignment="Center">
                <TextBlock Text="桌面图标" Foreground="#FFF4F4F5" FontSize="12.5" FontWeight="SemiBold"/>
                <TextBlock x:Name="StateText" Text="显示中" Foreground="#FF9CA3AF"
                           FontSize="11" Margin="0,2,0,0"/>
            </StackPanel>
        </StackPanel>
    </Border>
</Window>
'@

$script:Window = [System.Windows.Markup.XamlReader]::Parse($script:Xaml)
$script:Window.Topmost = [bool]$script:Config.Topmost
$script:Window.Opacity = 0

$script:Root = $script:Window.FindName('Root')
$script:Dot = $script:Window.FindName('Dot')
$script:DotRing = $script:Window.FindName('DotRing')
$script:StateText = $script:Window.FindName('StateText')

function New-FrozenBrush {
    param([byte]$Alpha, [byte]$R, [byte]$G, [byte]$B)
    $brush = New-Object System.Windows.Media.SolidColorBrush `
        -ArgumentList ([System.Windows.Media.Color]::FromArgb($Alpha, $R, $G, $B))
    $brush.Freeze()
    return $brush
}

$script:BrushRootNormal = $script:Root.Background
$script:BrushRootHover  = New-FrozenBrush -Alpha 0xFF -R 0x26 -G 0x26 -B 0x2C
$script:BrushDotOn      = New-FrozenBrush -Alpha 0xFF -R 0x4A -G 0xDE -B 0x80
$script:BrushDotOff     = New-FrozenBrush -Alpha 0xFF -R 0x6B -G 0x72 -B 0x80
$script:BrushRingOn     = New-FrozenBrush -Alpha 0x26 -R 0x4A -G 0xDE -B 0x80
$script:BrushRingOff    = New-FrozenBrush -Alpha 0x1A -R 0xFF -G 0xFF -B 0xFF

$script:Root.ToolTip = "左键单击：显示 / 隐藏桌面图标`n右键单击：更多选项`n按住拖动：移动位置`nCtrl+Alt+D：全局切换"
[System.Windows.Controls.ToolTipService]::SetInitialShowDelay($script:Root, 900)
[System.Windows.Controls.ToolTipService]::SetShowDuration($script:Root, 5000)

$script:Root.Add_MouseEnter({
    $script:Root.Background = $script:BrushRootHover
    $script:Window.Opacity = 1.0
})

$script:Root.Add_MouseLeave({
    $script:Root.Background = $script:BrushRootNormal
    $script:Window.Opacity = $script:BaseOpacity
})

# 左键：短按 = 切换，按住拖动 = 移动
$script:Pressed = $false
$script:Dragged = $false
$script:DragStart = New-Object System.Windows.Point 0, 0

$script:Root.Add_MouseLeftButtonDown({
    param($sender, $e)
    $script:DragStart = $e.GetPosition($script:Root)
    $script:Pressed = $true
    $script:Dragged = $false
    $e.Handled = $true
})

$script:Root.Add_MouseMove({
    param($sender, $e)
    if (-not $script:Pressed) { return }
    if ($e.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
    $point = $e.GetPosition($script:Root)
    if (([math]::Abs($point.X - $script:DragStart.X)) + ([math]::Abs($point.Y - $script:DragStart.Y)) -lt 5) {
        return
    }
    $script:Dragged = $true
    $script:Pressed = $false
    try { $script:Window.DragMove() } catch { }
    Save-Config
})

$script:Root.Add_MouseLeftButtonUp({
    param($sender, $e)
    $wasPressed = $script:Pressed
    $wasDragged = $script:Dragged
    $script:Pressed = $false
    $script:Dragged = $false
    if ($wasPressed -and -not $wasDragged) {
        Invoke-Toggle
    }
})

# ---------------------------------------------------------------------------
# 右键菜单
# ---------------------------------------------------------------------------
function New-MenuItem {
    param([string]$Header, [scriptblock]$OnClick, [switch]$Checkable, [bool]$Checked = $false)
    $item = New-Object System.Windows.Controls.MenuItem
    $item.Header = $Header
    if ($Checkable) {
        $item.IsCheckable = $true
        $item.IsChecked = $Checked
    }
    if ($OnClick) { $item.Add_Click($OnClick) }
    return $item
}

$menu = New-Object System.Windows.Controls.ContextMenu

$itemToggle = New-MenuItem -Header '切换桌面图标显示' -OnClick { Invoke-Toggle }
$itemToggle.InputGestureText = 'Ctrl+Alt+D'
$itemToggle.FontWeight = 'SemiBold'
[void]$menu.Items.Add($itemToggle)
[void]$menu.Items.Add((New-Object System.Windows.Controls.Separator))

$script:ItemTopmost = New-MenuItem -Header '窗口始终置顶' -Checkable -Checked ([bool]$script:Config.Topmost) -OnClick {
    $script:Config.Topmost = [bool]$script:ItemTopmost.IsChecked
    $script:Window.Topmost = $script:Config.Topmost
    Save-Config
}
[void]$menu.Items.Add($script:ItemTopmost)

$itemOpacity = New-Object System.Windows.Controls.MenuItem
$itemOpacity.Header = '不透明度'
$script:OpacityItems = @()
foreach ($value in @(1.0, 0.95, 0.85, 0.7)) {
    $opacityItem = New-MenuItem -Header ('{0}%' -f [int]($value * 100)) -Checkable -Checked ([math]::Abs($script:BaseOpacity - $value) -lt 0.001) -OnClick {
        param($sender, $e)
        $script:BaseOpacity = [double]$sender.Tag
        $script:Window.Opacity = $script:BaseOpacity
        foreach ($other in $script:OpacityItems) {
            $other.IsChecked = [object]::ReferenceEquals($other, $sender)
        }
        $script:Config.Opacity = $script:BaseOpacity
        Save-Config
    }
    $opacityItem.Tag = [double]$value
    $script:OpacityItems += $opacityItem
    [void]$itemOpacity.Items.Add($opacityItem)
}
[void]$menu.Items.Add($itemOpacity)

$script:ItemHotkey = New-MenuItem -Header '全局快捷键' -Checkable -Checked ([bool]$script:Config.Hotkey) -OnClick {
    if ($script:ItemHotkey.IsChecked) {
        if (-not (Enable-GlobalHotkey)) {
            $script:ItemHotkey.IsChecked = $false
            [void][System.Windows.MessageBox]::Show(
                '快捷键 Ctrl+Alt+D 注册失败，可能已被其它程序占用。', $script:AppName)
        }
    } else {
        Disable-GlobalHotkey
    }
    $script:Config.Hotkey = [bool]$script:ItemHotkey.IsChecked
    Save-Config
}
$script:ItemHotkey.InputGestureText = 'Ctrl+Alt+D'
[void]$menu.Items.Add($script:ItemHotkey)

$script:ItemAutostart = New-MenuItem -Header '开机自动启动' -Checkable -Checked (Test-Autostart) -OnClick {
    try {
        Set-Autostart -Enable ([bool]$script:ItemAutostart.IsChecked)
    } catch {
        $script:ItemAutostart.IsChecked = -not $script:ItemAutostart.IsChecked
        [void][System.Windows.MessageBox]::Show(
            ("设置开机启动失败：`n" + $_.Exception.Message), $script:AppName)
    }
}
[void]$menu.Items.Add($script:ItemAutostart)

[void]$menu.Items.Add((New-Object System.Windows.Controls.Separator))

$script:ItemShowWindow = New-MenuItem -Header '显示悬浮窗' -Checkable -Checked $true -OnClick { Toggle-FloatingWindow }
$script:ItemShowWindow.IsEnabled = $false
[void]$menu.Items.Add($script:ItemShowWindow)

$itemExit = New-MenuItem -Header '退出' -OnClick { Exit-App }
[void]$menu.Items.Add($itemExit)

$script:Window.ContextMenu = $menu
$menu.Add_Opened({ Update-WindowVisibilityUi })

# ---------------------------------------------------------------------------
# 托盘图标
# ---------------------------------------------------------------------------
function New-TrayIcon {
    try {
        $size = 32
        $bitmap = New-Object System.Drawing.Bitmap -ArgumentList $size, $size
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $graphics.Clear([System.Drawing.Color]::Transparent)

        $path = New-Object System.Drawing.Drawing2D.GraphicsPath
        $radius = 8
        $path.AddArc(0, 0, $radius, $radius, 180, 90)
        $path.AddArc($size - $radius, 0, $radius, $radius, 270, 90)
        $path.AddArc($size - $radius, $size - $radius, $radius, $radius, 0, 90)
        $path.AddArc(0, $size - $radius, $radius, $radius, 90, 90)
        $path.CloseFigure()
        $background = New-Object System.Drawing.SolidBrush -ArgumentList ([System.Drawing.Color]::FromArgb(255, 24, 24, 27))
        $graphics.FillPath($background, $path)

        $graphics.FillRectangle([System.Drawing.Brushes]::White, 7, 8, 18, 12)
        $graphics.FillRectangle([System.Drawing.Brushes]::White, 15, 21, 2, 3)
        $graphics.FillRectangle([System.Drawing.Brushes]::White, 11, 24, 10, 2)
        $green = New-Object System.Drawing.SolidBrush -ArgumentList ([System.Drawing.Color]::FromArgb(255, 74, 222, 128))
        $graphics.FillEllipse($green, 22, 20, 7, 7)

        $graphics.Dispose()
        return [System.Drawing.Icon]::FromHandle($bitmap.GetHicon())
    } catch {
        return [System.Drawing.SystemIcons]::Application
    }
}

function Update-WindowVisibilityUi {
    <# 同步“显示悬浮窗”的勾选状态和托盘提示文字 #>
    try {
        $visible = [bool]$script:Window.IsVisible
        if ($script:ItemShowWindow) { $script:ItemShowWindow.IsChecked = $visible }
        if ($script:ItemShowWindowTray) { $script:ItemShowWindowTray.Checked = $visible }
        if ($script:NotifyIcon) {
            if ($visible) {
                $script:NotifyIcon.Text = '桌面图标开关（左键切换图标）'
            } else {
                $script:NotifyIcon.Text = '桌面图标开关（悬浮窗已隐藏）'
            }
        }
    } catch { }
}

function Show-FloatingWindow {
    try {
        $script:Window.Show()
        $script:Window.Activate()
    } catch { }
    Update-WindowVisibilityUi
}

function Hide-FloatingWindow {
    try { $script:Window.Hide() } catch { }
    Update-WindowVisibilityUi
}

function Toggle-FloatingWindow {
    if (-not $script:Window) { return }
    if ($script:Window.IsVisible) {
        Hide-FloatingWindow
    } else {
        Show-FloatingWindow
    }
}

function Exit-App {
    try { Save-Config } catch { }
    try { $script:Window.Close() } catch { }
}

$script:NotifyIcon = $null
if (-not $NoTray) {
    try {
        $script:TrayIcon = New-TrayIcon

        $trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
        $trayShow = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList '显示悬浮窗'
        $trayShow.Add_Click({ Toggle-FloatingWindow })
        $script:ItemShowWindowTray = $trayShow
        # 每次打开托盘菜单前，按悬浮窗的真实状态刷新 ✔
        $trayMenu.Add_Opening({ Update-WindowVisibilityUi })
        $trayToggle = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList '切换桌面图标'
        $trayToggle.Add_Click({ Invoke-Toggle })
        $trayExit = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList '退出'
        $trayExit.Add_Click({ Exit-App })

        [void]$trayMenu.Items.Add($trayShow)
        [void]$trayMenu.Items.Add($trayToggle)
        [void]$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
        [void]$trayMenu.Items.Add($trayExit)

        $script:NotifyIcon = New-Object System.Windows.Forms.NotifyIcon
        $script:NotifyIcon.Icon = $script:TrayIcon
        $script:NotifyIcon.Text = '桌面图标开关（左键切换）'
        $script:NotifyIcon.ContextMenuStrip = $trayMenu
        $script:NotifyIcon.Add_MouseClick({
            param($sender, $e)
            if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
                Invoke-Toggle
            }
        })
        $script:NotifyIcon.Visible = $true

        if ($script:ItemShowWindow) { $script:ItemShowWindow.IsEnabled = $true }
        Update-WindowVisibilityUi
    } catch {
        $script:NotifyIcon = $null
    }
}

# ---------------------------------------------------------------------------
# 窗口位置 / 启动
# ---------------------------------------------------------------------------
function Set-WindowPosition {
    $width = [double]$script:Window.ActualWidth
    $height = [double]$script:Window.ActualHeight
    if ($width -le 0) { $width = 150 }
    if ($height -le 0) { $height = 70 }

    $left = $script:Config.Left
    $top = $script:Config.Top
    if ($null -ne $left -and $null -ne $top) {
        $vx = [double][System.Windows.SystemParameters]::VirtualScreenLeft
        $vy = [double][System.Windows.SystemParameters]::VirtualScreenTop
        $vw = [double][System.Windows.SystemParameters]::VirtualScreenWidth
        $vh = [double][System.Windows.SystemParameters]::VirtualScreenHeight
        $x = [double]$left
        $y = [double]$top
        if ($x -ge ($vx - $width + 40) -and $x -le ($vx + $vw - 40) -and
            $y -ge ($vy - $height + 40) -and $y -le ($vy + $vh - 40)) {
            $script:Window.Left = $x
            $script:Window.Top = $y
            return
        }
    }

    $area = [System.Windows.SystemParameters]::WorkArea
    $script:Window.Left = $area.Right - $width - 24
    $script:Window.Top = $area.Bottom - $height - 24
}

$script:Hwnd = [IntPtr]::Zero
$script:HwndSource = $null
$script:HotkeyOn = $false

$script:Window.Add_SourceInitialized({
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:Window)
        $script:Hwnd = $helper.Handle
        $script:HwndSource = [System.Windows.Interop.HwndSource]::FromHwnd($script:Hwnd)
        $script:HwndSource.AddHook([System.Windows.Interop.HwndSourceHook]{
            param($hWnd, $msg, $wParam, $lParam, [ref]$handled)
            if ($msg -eq 0x0312 -and $wParam.ToInt32() -eq $script:HotkeyId) {
                $handled.Value = $true
                [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Invoke-Toggle })
            }
        })
    } catch { }
})

$script:PollTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:PollTimer.Interval = [TimeSpan]::FromMilliseconds(1500)
$script:PollTimer.Add_Tick({
    if ($script:Toggling) { return }
    if ((Test-IconsHiddenRegistry) -ne $script:UiHidden) { Update-Ui }
})

$script:FailTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:FailTimer.Interval = [TimeSpan]::FromSeconds(1.8)
$script:FailTimer.Add_Tick({
    $script:FailTimer.Stop()
    Update-Ui
})

$script:Window.Add_ContentRendered({
    Set-WindowPosition
    $script:Window.Opacity = $script:BaseOpacity
    Update-Ui
    Update-WindowVisibilityUi

    if ($script:Config.Hotkey) {
        $hotkeyOk = Enable-GlobalHotkey
        $script:ItemHotkey.IsChecked = $hotkeyOk
        if (-not $hotkeyOk) { $script:Config.Hotkey = $false }
    }

    $script:PollTimer.Start()

    if ($StartHidden -and $script:NotifyIcon) {
        $script:Window.Hide()
        Update-WindowVisibilityUi
    }
})

$script:Window.Add_Closed({
    try { Save-Config } catch { }
    Disable-GlobalHotkey
    try { $script:PollTimer.Stop() } catch { }
    try {
        if ($script:NotifyIcon) {
            $script:NotifyIcon.Visible = $false
            $script:NotifyIcon.Dispose()
        }
    } catch { }
    $script:NotifyIcon = $null
})

$app = New-Object System.Windows.Application
$app.ShutdownMode = [System.Windows.ShutdownMode]::OnMainWindowClose
[void]$app.Run($script:Window)

# 收尾
Disable-GlobalHotkey
try { $script:PollTimer.Stop() } catch { }
try {
    if ($script:NotifyIcon) {
        $script:NotifyIcon.Visible = $false
        $script:NotifyIcon.Dispose()
    }
} catch { }
try {
    if ($script:Mutex) {
        $script:Mutex.ReleaseMutex()
        $script:Mutex.Dispose()
    }
} catch { }
