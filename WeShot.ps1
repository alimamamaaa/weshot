param(
    [switch]$Background
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml

$nativeCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

public static class Native
{
    public const int WM_HOTKEY = 0x0312;
    public const uint MOD_ALT = 0x0001;
    public const uint MOD_CONTROL = 0x0002;
    public const uint MOD_SHIFT = 0x0004;
    public const uint MOD_WIN = 0x0008;
    public const uint MOD_NOREPEAT = 0x4000;

    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

    [DllImport("user32.dll")]
    public static extern uint GetDpiForSystem();

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll")]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern IntPtr SetFocus(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    public static extern bool DestroyIcon(IntPtr hIcon);

    [DllImport("gdi32.dll")]
    public static extern bool DeleteObject(IntPtr hObject);

    public static void ForceForeground(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return;
        IntPtr fg = GetForegroundWindow();
        uint pid;
        uint fgThread = GetWindowThreadProcessId(fg, out pid);
        uint cur = GetCurrentThreadId();
        bool attached = false;
        if (fgThread != 0 && fgThread != cur)
        {
            attached = AttachThreadInput(cur, fgThread, true);
        }
        try
        {
            ShowWindow(hwnd, 5);
            BringWindowToTop(hwnd);
            SetForegroundWindow(hwnd);
            SetFocus(hwnd);
        }
        finally
        {
            if (attached) AttachThreadInput(cur, fgThread, false);
        }
    }
}

public sealed class HotkeySink : NativeWindow, IDisposable
{
    public event EventHandler HotkeyPressed;

    public HotkeySink()
    {
        CreateParams cp = new CreateParams();
        cp.Caption = "WeShotHotkeySink";
        cp.X = -32000;
        cp.Y = -32000;
        cp.Width = 0;
        cp.Height = 0;
        cp.Style = 0;
        CreateHandle(cp);
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == Native.WM_HOTKEY && m.WParam.ToInt32() == 1)
        {
            EventHandler handler = HotkeyPressed;
            if (handler != null) handler(this, EventArgs.Empty);
            return;
        }
        base.WndProc(ref m);
    }

    public bool Register(uint modifiers, uint vk)
    {
        return Native.RegisterHotKey(this.Handle, 1, modifiers | Native.MOD_NOREPEAT, vk);
    }

    public void Unregister()
    {
        Native.UnregisterHotKey(this.Handle, 1);
    }

    public void Dispose()
    {
        try { Unregister(); } catch { }
        if (this.Handle != IntPtr.Zero) DestroyHandle();
    }
}

[StructLayout(LayoutKind.Sequential)]
public struct WinRect
{
    public int Left;
    public int Top;
    public int Right;
    public int Bottom;
}

public sealed class WindowInfo
{
    public IntPtr Handle;
    public int Left;
    public int Top;
    public int Width;
    public int Height;
    public string Title;
    public string ClassName;
}

public static class WindowProbe
{
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    private static extern int GetWindowLong(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out WinRect lpRect);

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out WinRect pvAttribute, int cbAttribute);

    private static bool IsSkippedClass(string c)
    {
        switch (c)
        {
            case "Progman":
            case "WorkerW":
            case "Shell_TrayWnd":
            case "Shell_SecondaryTrayWnd":
            case "Windows.UI.Core.CoreWindow":
            case "ApplicationManager_DesktopShellWindow":
            case "MultitaskingViewFrame":
            case "ForegroundStaging":
            case "XamlExplorerHostIslandWindow":
            case "TaskListThumbnailWnd":
            case "tooltips_class32":
            case "SysShadow":
            case "#32768":
                return true;
        }
        return false;
    }

    public static WindowInfo FindAt(int x, int y, int excludePid, int vsLeft, int vsTop, int vsRight, int vsBottom)
    {
        WindowInfo found = null;
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            uint pid;
            Native.GetWindowThreadProcessId(h, out pid);
            if ((int)pid == excludePid) return true;
            if (!IsWindowVisible(h) || IsIconic(h)) return true;

            int cloaked = 0;
            try
            {
                if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
            }
            catch { }

            StringBuilder sb = new StringBuilder(256);
            GetClassName(h, sb, 256);
            string cls = sb.ToString();
            if (IsSkippedClass(cls)) return true;

            int ex = GetWindowLong(h, -20);
            if ((ex & 0x00000080) != 0) return true;
            if ((ex & 0x08000000) != 0) return true;

            WinRect r = new WinRect();
            bool ok = false;
            try
            {
                ok = DwmGetWindowAttribute(h, 9, out r, Marshal.SizeOf(typeof(WinRect))) == 0;
            }
            catch { ok = false; }
            if (!ok) ok = GetWindowRect(h, out r);
            if (!ok) return true;

            int left = Math.Max(r.Left, vsLeft);
            int top = Math.Max(r.Top, vsTop);
            int right = Math.Min(r.Right, vsRight);
            int bottom = Math.Min(r.Bottom, vsBottom);
            int w = right - left;
            int hh = bottom - top;
            if (w < 48 || hh < 32) return true;
            if (x < left || x >= right || y < top || y >= bottom) return true;

            StringBuilder tb = new StringBuilder(512);
            GetWindowText(h, tb, 512);
            found = new WindowInfo();
            found.Handle = h;
            found.Left = left;
            found.Top = top;
            found.Width = w;
            found.Height = hh;
            found.Title = tb.ToString();
            found.ClassName = cls;
            return false;
        }, IntPtr.Zero);
        return found;
    }
}

public static class PixelTools
{
    public static byte[] Pixelate(byte[] src, int width, int height, int block)
    {
        byte[] dst = new byte[src.Length];
        for (int by = 0; by < height; by += block)
        {
            int y2 = Math.Min(by + block, height);
            for (int bx = 0; bx < width; bx += block)
            {
                int x2 = Math.Min(bx + block, width);
                long b = 0, g = 0, r = 0;
                int count = 0;
                for (int y = by; y < y2; y++)
                {
                    int idx = (y * width + bx) * 4;
                    for (int x = bx; x < x2; x++, idx += 4)
                    {
                        b += src[idx];
                        g += src[idx + 1];
                        r += src[idx + 2];
                        count++;
                    }
                }
                byte bb = (byte)(b / count);
                byte gg = (byte)(g / count);
                byte rr = (byte)(r / count);
                for (int y = by; y < y2; y++)
                {
                    int idx = (y * width + bx) * 4;
                    for (int x = bx; x < x2; x++, idx += 4)
                    {
                        dst[idx] = bb;
                        dst[idx + 1] = gg;
                        dst[idx + 2] = rr;
                        dst[idx + 3] = 255;
                    }
                }
            }
        }
        return dst;
    }
}
'@

Add-Type -TypeDefinition $nativeCode -ReferencedAssemblies @('System.Windows.Forms', 'System.Drawing')
[void][Native]::SetProcessDPIAware()
try {
    $detectedDpi = [int][Native]::GetDpiForSystem()
    if ($detectedDpi -le 0) { $detectedDpi = 96 }
} catch { $detectedDpi = 96 }

# ---------------------------------------------------------------------------
# Global state
# ---------------------------------------------------------------------------
$script:ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:DataDir = Join-Path $env:LOCALAPPDATA 'WeShot'
$script:LogPath = Join-Path $script:DataDir 'weshot.log'
$script:ConfigPath = Join-Path $script:ScriptDir 'WeShot.config.json'
$script:StatePath = Join-Path $script:DataDir 'state.json'
[void][System.IO.Directory]::CreateDirectory($script:DataDir)
$script:DebugEnabled = ($env:WESHOT_DEBUG -eq '1')

$script:Scale = [double]$detectedDpi / 96.0
$script:Accent = '#07C160'
$script:HoverBg = '#26FFFFFF'

$script:App = $null
$script:Overlay = $null
$script:OverlayHandle = [IntPtr]::Zero
$script:ClosingOverlay = $false
$script:Snapshot = $null
$script:VsLeft = 0
$script:VsTop = 0
$script:SnapW = 0
$script:SnapH = 0
$script:RootW = 0.0
$script:RootH = 0.0
$script:MosaicBlock = 12

$script:Selection = $null
$script:Annotations = [System.Collections.Generic.List[object]]::new()
$script:ActiveTool = 'Pointer'
$script:LastShapeTool = 'Rect'
$script:CurrentColor = '#FA5151'
$script:Mode = 'Idle'
$script:Drag = $null
$script:Candidate = $null
$script:TextEdit = $null
$script:HoverKey = $null
$script:ToolButtons = @{}
$script:Ui = @{}
$script:PreviewAnnotation = $null

$script:Tray = $null
$script:TrayMenu = $null
$script:TrayShotItem = $null
$script:TrayIconInfo = $null
$script:HotkeySink = $null
$script:HotkeyRegistered = $false
$script:HotkeyLabel = 'Alt+A'
$script:PendingNotice = $null
$script:CaptureTimer = $null
$script:ActivationTimer = $null
$script:NoticeTimer = $null
$script:ActivationEvent = $null
$script:InstanceMutex = $null
$script:Exiting = $false
$script:PinnedWindows = [System.Collections.Generic.List[object]]::new()

$script:Config = @{ Hotkey = 'Alt+A'; SaveDirectory = '' }
$script:LastSaveDir = ''
$script:BrushCache = @{}

# ---------------------------------------------------------------------------
# Logging and small helpers
# ---------------------------------------------------------------------------
function Write-WeShotLog {
    param([string]$Context, $Detail)
    try {
        $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'
        if ($Detail -is [System.Management.Automation.ErrorRecord]) {
            $line = "[{0}] {1}: {2}`r`n{3}" -f $stamp, $Context, $Detail.Exception.Message, $Detail.ScriptStackTrace
        } else {
            $line = "[{0}] {1}: {2}" -f $stamp, $Context, $Detail
        }
        [System.IO.File]::AppendAllText($script:LogPath, $line + "`r`n", [System.Text.Encoding]::UTF8)
    } catch { }
}

function Write-DebugLog {
    param([string]$Message)
    if (-not $script:DebugEnabled) { return }
    try {
        $line = "[{0}] {1}`r`n" -f (Get-Date -Format 'HH:mm:ss.fff'), $Message
        [System.IO.File]::AppendAllText($script:LogPath, $line, [System.Text.Encoding]::UTF8)
    } catch { }
}

function Get-Brush {
    param([string]$Hex)
    if (-not $script:BrushCache.ContainsKey($Hex)) {
        $color = [System.Windows.Media.ColorConverter]::ConvertFromString($Hex)
        $brush = [System.Windows.Media.SolidColorBrush]::new([System.Windows.Media.Color]$color)
        $brush.Freeze()
        $script:BrushCache[$Hex] = $brush
    }
    return $script:BrushCache[$Hex]
}

function Import-WeShotSettings {
    $script:Config = @{ Hotkey = 'Alt+A'; SaveDirectory = '' }
    $script:LastSaveDir = ''
    if (Test-Path -LiteralPath $script:ConfigPath) {
        try {
            $j = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.hotkey) { $script:Config.Hotkey = [string]$j.hotkey }
            if ($j.saveDirectory) { $script:Config.SaveDirectory = [string]$j.saveDirectory }
        } catch { Write-WeShotLog 'ConfigLoad' $_ }
    }
    if (Test-Path -LiteralPath $script:StatePath) {
        try {
            $sj = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($sj.lastSaveDir) { $script:LastSaveDir = [string]$sj.lastSaveDir }
        } catch { }
    }
}

function Save-WeShotState {
    try {
        $json = @{ lastSaveDir = $script:LastSaveDir } | ConvertTo-Json
        [System.IO.File]::WriteAllText($script:StatePath, $json, [System.Text.UTF8Encoding]::new($false))
    } catch { }
}

function Resolve-SaveDirectory {
    $d = $script:Config.SaveDirectory
    if ($d) {
        if (-not [System.IO.Path]::IsPathRooted($d)) { $d = Join-Path $script:ScriptDir $d }
        return $d
    }
    if ($script:LastSaveDir -and (Test-Path -LiteralPath $script:LastSaveDir)) { return $script:LastSaveDir }
    return (Join-Path ([Environment]::GetFolderPath('MyPictures')) '微截')
}

function Ensure-SaveDirectory {
    $d = Resolve-SaveDirectory
    try { [void][System.IO.Directory]::CreateDirectory($d) } catch { }
    return $d
}

function Update-LastSaveDirectory {
    param([string]$Path)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if ($dir -and $dir -ne $script:LastSaveDir) {
        $script:LastSaveDir = $dir
        Save-WeShotState
    }
}

function Convert-HotkeySpec {
    param([string]$Text)
    if (-not $Text) { return $null }
    $parts = @($Text -split '\+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($parts.Count -lt 2) { return $null }
    $mods = 0
    $labels = @()
    for ($i = 0; $i -lt $parts.Count - 1; $i++) {
        $tok = $parts[$i].ToLowerInvariant()
        if ($tok -eq 'ctrl' -or $tok -eq 'control') {
            if (($mods -band [Native]::MOD_CONTROL) -eq 0) { $labels += 'Ctrl' }
            $mods = $mods -bor [Native]::MOD_CONTROL
        } elseif ($tok -eq 'alt') {
            if (($mods -band [Native]::MOD_ALT) -eq 0) { $labels += 'Alt' }
            $mods = $mods -bor [Native]::MOD_ALT
        } elseif ($tok -eq 'shift') {
            if (($mods -band [Native]::MOD_SHIFT) -eq 0) { $labels += 'Shift' }
            $mods = $mods -bor [Native]::MOD_SHIFT
        } elseif ($tok -eq 'win' -or $tok -eq 'windows') {
            if (($mods -band [Native]::MOD_WIN) -eq 0) { $labels += 'Win' }
            $mods = $mods -bor [Native]::MOD_WIN
        } else {
            return $null
        }
    }
    $keyToken = $parts[$parts.Count - 1]
    $vk = 0
    $keyLabel = ''
    if ($keyToken -match '^[A-Za-z]$') {
        $keyLabel = $keyToken.ToUpperInvariant()
        $vk = [int][char]$keyLabel
    } elseif ($keyToken -match '^[0-9]$') {
        $keyLabel = $keyToken
        $vk = 0x30 + [int]$keyToken
    } elseif ($keyToken -match '^F([1-9]|1[0-2])$') {
        $num = [int]$Matches[1]
        $keyLabel = "F$num"
        $vk = 0x6F + $num
    } else {
        $special = @{
            'printscreen' = @(0x2C, 'PrintScreen')
            'prtsc' = @(0x2C, 'PrintScreen')
            'insert' = @(0x2D, 'Insert')
            'ins' = @(0x2D, 'Insert')
            'delete' = @(0x2E, 'Delete')
            'del' = @(0x2E, 'Delete')
            'home' = @(0x24, 'Home')
            'end' = @(0x23, 'End')
            'pageup' = @(0x21, 'PageUp')
            'pagedown' = @(0x22, 'PageDown')
            'pause' = @(0x13, 'Pause')
            'space' = @(0x20, 'Space')
        }
        $sp = $special[$keyToken.ToLowerInvariant()]
        if (-not $sp) { return $null }
        $vk = [int]$sp[0]
        $keyLabel = [string]$sp[1]
    }
    if ($mods -eq 0 -or $vk -eq 0) { return $null }
    return @{ Mods = [uint32]$mods; Vk = [uint32]$vk; Label = (($labels -join '+') + '+' + $keyLabel); Raw = $Text }
}

# ---------------------------------------------------------------------------
# Tray icon and application menu
# ---------------------------------------------------------------------------
function New-TrayIcon {
    $bmp = [System.Drawing.Bitmap]::new(32, 32, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $fill = $null; $pen = $null; $dotBrush = $null; $path = $null
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
        $x = 2.0; $y = 2.0; $w = 28.0; $h = 28.0; $r = 8.0
        $path.AddArc($x, $y, $r * 2, $r * 2, 180, 90)
        $path.AddArc($x + $w - $r * 2, $y, $r * 2, $r * 2, 270, 90)
        $path.AddArc($x + $w - $r * 2, $y + $h - $r * 2, $r * 2, $r * 2, 0, 90)
        $path.AddArc($x, $y + $h - $r * 2, $r * 2, $r * 2, 90, 90)
        $path.CloseFigure()
        $fill = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 7, 193, 96))
        $g.FillPath($fill, $path)

        $pen = [System.Drawing.Pen]::new([System.Drawing.Color]::White, 2.5)
        $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
        $g.DrawLines($pen, [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(8.5, 13.5), [System.Drawing.PointF]::new(8.5, 8.5), [System.Drawing.PointF]::new(13.5, 8.5)
        ))
        $g.DrawLines($pen, [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(18.5, 8.5), [System.Drawing.PointF]::new(23.5, 8.5), [System.Drawing.PointF]::new(23.5, 13.5)
        ))
        $g.DrawLines($pen, [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(23.5, 18.5), [System.Drawing.PointF]::new(23.5, 23.5), [System.Drawing.PointF]::new(18.5, 23.5)
        ))
        $g.DrawLines($pen, [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(13.5, 23.5), [System.Drawing.PointF]::new(8.5, 23.5), [System.Drawing.PointF]::new(8.5, 18.5)
        ))
        $dotBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::White)
        $g.FillEllipse($dotBrush, 13.5, 13.5, 5.0, 5.0)
    } finally {
        if ($dotBrush) { $dotBrush.Dispose() }
        if ($pen) { $pen.Dispose() }
        if ($fill) { $fill.Dispose() }
        if ($path) { $path.Dispose() }
        $g.Dispose()
    }
    $hIcon = $bmp.GetHicon()
    $icon = [System.Drawing.Icon]::FromHandle($hIcon)
    $bmp.Dispose()
    return @{ Icon = $icon; Handle = $hIcon }
}

function Update-TrayHotkeyLabel {
    if ($script:Tray) {
        $script:Tray.Text = "微截 · 微信风格截图 ($($script:HotkeyLabel))"
    }
    if ($script:TrayShotItem) {
        $script:TrayShotItem.ShortcutKeyDisplayString = $script:HotkeyLabel
    }
}

function Initialize-Tray {
    $script:TrayIconInfo = New-TrayIcon
    $notify = [System.Windows.Forms.NotifyIcon]::new()
    $notify.Icon = $script:TrayIconInfo.Icon
    $notify.Text = '微截 · 微信风格截图'
    $notify.Visible = $true

    $menu = [System.Windows.Forms.ContextMenuStrip]::new()
    $menu.ShowImageMargin = $false
    $menu.ShowCheckMargin = $false

    $itemShot = [System.Windows.Forms.ToolStripMenuItem]::new('截图')
    $itemShot.Font = [System.Drawing.Font]::new($itemShot.Font, [System.Drawing.FontStyle]::Bold)
    $itemShot.ShortcutKeyDisplayString = $script:HotkeyLabel
    $itemShot.Add_Click({ try { Request-Capture 140 } catch { Write-WeShotLog 'TrayShot' $_ } })
    [void]$menu.Items.Add($itemShot)

    $itemFolder = [System.Windows.Forms.ToolStripMenuItem]::new('打开截图文件夹')
    $itemFolder.Add_Click({ try { Open-SaveFolder } catch { Write-WeShotLog 'TrayFolder' $_ } })
    [void]$menu.Items.Add($itemFolder)

    $itemHelp = [System.Windows.Forms.ToolStripMenuItem]::new('快捷键与帮助')
    $itemHelp.Add_Click({ try { Show-Help } catch { Write-WeShotLog 'TrayHelp' $_ } })
    [void]$menu.Items.Add($itemHelp)

    [void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())

    $itemExit = [System.Windows.Forms.ToolStripMenuItem]::new('退出微截')
    $itemExit.Add_Click({ try { Exit-WeShot } catch { Write-WeShotLog 'TrayExit' $_ } })
    [void]$menu.Items.Add($itemExit)

    $notify.ContextMenuStrip = $menu
    $notify.Add_MouseDoubleClick({ try { Request-Capture 40 } catch { Write-WeShotLog 'TrayDoubleClick' $_ } })

    $script:Tray = $notify
    $script:TrayMenu = $menu
    $script:TrayShotItem = $itemShot
    Update-TrayHotkeyLabel
}

function Show-Balloon {
    param(
        [string]$Title,
        [string]$Text,
        [System.Windows.Forms.ToolTipIcon]$Icon = [System.Windows.Forms.ToolTipIcon]::Info,
        [int]$Timeout = 2600
    )
    if (-not $script:Tray) { return }
    try {
        if ($Text.Length -gt 220) { $Text = $Text.Substring(0, 217) + '...' }
        $script:Tray.ShowBalloonTip($Timeout, $Title, $Text, $Icon)
    } catch { }
}

function Show-PendingNotice {
    if ($script:PendingNotice) {
        $msg = $script:PendingNotice
        $script:PendingNotice = $null
        Show-Balloon '微截' $msg ([System.Windows.Forms.ToolTipIcon]::Warning) 4200
    }
}

function Show-Help {
    $hk = $script:HotkeyLabel
    $text = @"
微截 · 微信风格截图工具

【唤起】$hk（程序常驻托盘；双击托盘图标也可截图）
【框选】按住左键拖动选择区域；单击高亮窗口可直接选中该窗口
【调整】指针模式下拖动选区内部可移动，拖动 8 个控制点可缩放；在选区外拖动可重新框选
【绘制】R 矩形 · E 椭圆 · A 箭头 · B 画笔 · M 马赛克 · T 文字 · V 指针
          点击工具栏色点切换颜色；滚轮无需使用
【完成】Enter 或双击选区：复制到剪贴板并关闭
          Ctrl+C 或点击绿色 ✓：复制并关闭
          Ctrl+S 或点击保存图标：保存为 PNG / JPEG
          Ctrl+P 或点击图钉：钉在桌面（拖动移动，双击关闭，右键可复制/另存为）
          Ctrl+Z 或点击撤销图标：撤销上一处标注
【取消】Esc：结束文字输入 / 取消当前拖动 / 关闭截图
          鼠标右键：直接关闭截图（文字输入框内右键可正常粘贴）
【文字】单击选区放置文本；Enter 完成，Shift+Enter 换行，Esc 取消本段文字
【钉图】拖动移动；双击关闭；右键可复制图片、另存为、切换总在最前
"@
    [void][System.Windows.Forms.MessageBox]::Show($text, '微截 · 快捷键与帮助', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
}

function Open-SaveFolder {
    $dir = Ensure-SaveDirectory
    try {
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $dir + '"')
    } catch { Write-WeShotLog 'OpenFolder' $_ }
}

function Initialize-Hotkey {
    $script:HotkeySink = [HotkeySink]::new()
    $script:HotkeySink.add_HotkeyPressed({
        try {
            if ($script:Overlay) {
                if ($script:OverlayHandle -ne [IntPtr]::Zero) { [Native]::ForceForeground($script:OverlayHandle) }
                return
            }
            Request-Capture 15
        } catch { Write-WeShotLog 'Hotkey' $_ }
    })
    $spec = Convert-HotkeySpec $script:Config.Hotkey
    if (-not $spec) {
        Write-WeShotLog 'Hotkey' "配置中的热键无效：$($script:Config.Hotkey)"
        $spec = Convert-HotkeySpec 'Alt+A'
    }
    $candidates = [System.Collections.ArrayList]::new()
    [void]$candidates.Add($spec)
    foreach ($fallback in @('Alt+A', 'Ctrl+Alt+A', 'Ctrl+Shift+A', 'Alt+Shift+A')) {
        $s = Convert-HotkeySpec $fallback
        if (-not $s) { continue }
        $seen = $false
        foreach ($c in $candidates) { if ($c.Label -eq $s.Label) { $seen = $true; break } }
        if (-not $seen) { [void]$candidates.Add($s) }
    }
    $script:HotkeyRegistered = $false
    $script:HotkeyLabel = $spec.Label
    foreach ($c in $candidates) {
        if ($script:HotkeySink.Register($c.Mods, $c.Vk)) {
            $script:HotkeyRegistered = $true
            $script:HotkeyLabel = $c.Label
            if ($c.Label -ne $spec.Label) {
                $script:PendingNotice = "热键 $($spec.Label) 已被其他程序占用，已临时改用 $($c.Label)。"
            }
            break
        }
    }
    if (-not $script:HotkeyRegistered) {
        Write-WeShotLog 'Hotkey' 'No hotkey candidate could be registered.'
        $script:PendingNotice = '全局热键注册失败，请右键托盘图标选择“截图”。'
    }
    Update-TrayHotkeyLabel
    Write-DebugLog "hotkey registered=$($script:HotkeyRegistered) label=$($script:HotkeyLabel)"
}

# ---------------------------------------------------------------------------
# Icon, tooltip and toolbar building blocks
# ---------------------------------------------------------------------------
function New-IconPathElement {
    param([string]$Data, [double]$Thick, [bool]$Filled, [bool]$Stroked, [string]$Color)
    $p = [System.Windows.Shapes.Path]::new()
    $p.Data = [System.Windows.Media.Geometry]::Parse($Data)
    if ($Stroked) {
        $p.Stroke = Get-Brush $Color
        $p.StrokeThickness = $Thick
        $p.StrokeStartLineCap = [System.Windows.Media.PenLineCap]::Round
        $p.StrokeEndLineCap = [System.Windows.Media.PenLineCap]::Round
        $p.StrokeLineJoin = [System.Windows.Media.PenLineJoin]::Round
    }
    if ($Filled) { $p.Fill = Get-Brush $Color }
    return $p
}

function New-IconCanvas {
    param([string]$Name, [string]$Color = '#E8EAED')
    $c = [System.Windows.Controls.Canvas]::new()
    $c.Width = 20.0
    $c.Height = 20.0
    $c.IsHitTestVisible = $false
    switch ($Name) {
        'Pointer' {
            $p = New-IconPathElement 'M4.4,2.7 L4.4,16.5 L8.1,12.9 L10.8,18 L12.9,17 L10.2,12 L15.6,12 Z' 1.0 $true $false $Color
            [void]$c.Children.Add($p)
        }
        'Rect' {
            $p = New-IconPathElement 'M5.2,5 H14.8 A1.8,1.8 0 0 1 16.6,6.8 V13.2 A1.8,1.8 0 0 1 14.8,15 H5.2 A1.8,1.8 0 0 1 3.4,13.2 V6.8 A1.8,1.8 0 0 1 5.2,5 Z' 1.6 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Ellipse' {
            $p = New-IconPathElement 'M10,4.4 A5.6,5.6 0 1 1 9.99,4.4 Z' 1.6 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Arrow' {
            $p = New-IconPathElement 'M4.2,15.8 L15.4,4.6 M9.2,4.6 H15.4 V10.8' 1.7 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Pen' {
            $p = New-IconPathElement 'M4,16 L4.8,12.6 L12.9,4.5 A1.5,1.5 0 0 1 15.1,4.5 L15.5,4.9 A1.5,1.5 0 0 1 15.5,7.1 L7.4,15.2 Z M11.8,5.6 L14.4,8.2' 1.55 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Mosaic' {
            $p = New-IconPathElement 'M2,2 H6 V6 H2 Z M10,2 H14 V6 H10 Z M6,6 H10 V10 H6 Z M14,6 H18 V10 H14 Z M2,10 H6 V14 H2 Z M10,10 H14 V14 H10 Z M6,14 H10 V18 H6 Z M14,14 H18 V18 H14 Z' 1.0 $true $false $Color
            [void]$c.Children.Add($p)
        }
        'Text' {
            $p = New-IconPathElement 'M4.5,5 H15.5 M10,5 V15.6 M7.2,15.6 H12.8' 2.0 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Undo' {
            $p = New-IconPathElement 'M7.2,5.6 L3.8,9 L7.2,12.4 M3.8,9 H12.2 A4.2,4.2 0 1 1 12.2,17.4 H8.2' 1.7 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Save' {
            $p = New-IconPathElement 'M10,3.2 V12.2 M6.6,9 L10,12.4 L13.4,9 M4,14.8 V16 A1.2,1.2 0 0 0 5.2,17.2 H14.8 A1.2,1.2 0 0 0 16,16 V14.8' 1.7 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Pin' {
            $p = New-IconPathElement 'M7.2,3 H12.8 L12.1,7.6 L14.5,10.4 V11.6 H10.8 V17.3 L10,18.5 L9.2,17.3 V11.6 H5.5 V10.4 L7.9,7.6 Z' 1.0 $true $false $Color
            [void]$c.Children.Add($p)
        }
        'Check' {
            $p = New-IconPathElement 'M5.2,10.2 L8.5,13.5 L14.8,6.8' 2.2 $false $true $Color
            [void]$c.Children.Add($p)
        }
        'Close' {
            $p = New-IconPathElement 'M5.4,5.4 L14.6,14.6 M14.6,5.4 L5.4,14.6' 1.8 $false $true $Color
            [void]$c.Children.Add($p)
        }
    }
    return $c
}

function Set-IconColor {
    param($Icon, [string]$Color)
    $brush = Get-Brush $Color
    foreach ($ch in $Icon.Children) {
        if ($ch -is [System.Windows.Shapes.Shape]) {
            if ($null -ne $ch.Fill) { $ch.Fill = $brush }
            if ($null -ne $ch.Stroke) { $ch.Stroke = $brush }
        } elseif ($ch -is [System.Windows.Controls.TextBlock]) {
            $ch.Foreground = $brush
        }
    }
}

function Set-Tip {
    param($Element, [string]$Text)
    $tt = [System.Windows.Controls.ToolTip]::new()
    $tt.Content = $Text
    $tt.Background = Get-Brush '#F51E2024'
    $tt.Foreground = Get-Brush '#FFFFFF'
    $tt.BorderBrush = Get-Brush '#40FFFFFF'
    $tt.BorderThickness = [System.Windows.Thickness]::new(1)
    $tt.Padding = [System.Windows.Thickness]::new(9, 5, 9, 5)
    $tt.FontSize = 12.0
    $tt.FontFamily = [System.Windows.Media.FontFamily]::new('Microsoft YaHei UI')
    $tt.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Top
    $tt.VerticalOffset = -6
    [System.Windows.Controls.ToolTipService]::SetInitialShowDelay($Element, 350)
    [System.Windows.Controls.ToolTipService]::SetShowDuration($Element, 4000)
    $Element.ToolTip = $tt
}

function New-ToolbarSeparator {
    $sep = [System.Windows.Controls.Border]::new()
    $sep.Width = 1.0
    $sep.Height = 18.0
    $sep.Background = Get-Brush '#33FFFFFF'
    $sep.Margin = [System.Windows.Thickness]::new(6, 0, 6, 0)
    $sep.VerticalAlignment = 'Center'
    return $sep
}

function Add-WeShotButton {
    param([string]$Key, [string]$IconName, [string]$Tip, [double]$Width = 34.0)
    $b = [System.Windows.Controls.Border]::new()
    $b.Width = $Width
    $b.Height = 34.0
    $b.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $b.Background = [System.Windows.Media.Brushes]::Transparent
    $b.Cursor = [System.Windows.Input.Cursors]::Hand
    $b.Focusable = $false
    $b.Tag = @{ Key = $Key }
    $icon = New-IconCanvas $IconName '#E8EAED'
    $b.Child = $icon
    Set-Tip $b $Tip
    $b.Add_MouseEnter({ param($s, $e) $script:HoverKey = $s.Tag.Key; Update-ToolbarState })
    $b.Add_MouseLeave({ param($s, $e) if ($script:HoverKey -eq $s.Tag.Key) { $script:HoverKey = $null; Update-ToolbarState } })
    $b.Add_MouseLeftButtonUp({ param($s, $e) try { Invoke-UiAction $s.Tag.Key } catch { Write-WeShotLog 'ToolbarClick' $_ } })
    $script:ToolButtons[$Key] = @{ Border = $b; Icon = $icon; Ring = $null; Key = $Key }
    return $b
}

function Add-ColorButton {
    param([int]$Index, [string]$Hex, [string]$Name)
    $key = "color:$Index"
    $b = [System.Windows.Controls.Border]::new()
    $b.Width = 26.0
    $b.Height = 34.0
    $b.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $b.Background = [System.Windows.Media.Brushes]::Transparent
    $b.Cursor = [System.Windows.Input.Cursors]::Hand
    $b.Focusable = $false
    $b.Tag = @{ Key = $key; Color = $Hex }

    $ring = [System.Windows.Controls.Border]::new()
    $ring.Width = 22.0
    $ring.Height = 22.0
    $ring.CornerRadius = [System.Windows.CornerRadius]::new(11)
    $ring.Background = [System.Windows.Media.Brushes]::Transparent
    $ring.HorizontalAlignment = 'Center'
    $ring.VerticalAlignment = 'Center'
    $ring.Padding = [System.Windows.Thickness]::new(2)

    $dot = [System.Windows.Shapes.Ellipse]::new()
    $dot.Width = 16.0
    $dot.Height = 16.0
    $dot.Fill = Get-Brush $Hex
    $dot.Stroke = Get-Brush '#40FFFFFF'
    $dot.StrokeThickness = 1.0
    $dot.HorizontalAlignment = 'Center'
    $dot.VerticalAlignment = 'Center'
    $ring.Child = $dot
    $b.Child = $ring
    Set-Tip $b "标注颜色：$Name"
    $b.Add_MouseEnter({ param($s, $e) $script:HoverKey = $s.Tag.Key; Update-ToolbarState })
    $b.Add_MouseLeave({ param($s, $e) if ($script:HoverKey -eq $s.Tag.Key) { $script:HoverKey = $null; Update-ToolbarState } })
    $b.Add_MouseLeftButtonUp({ param($s, $e) try { Invoke-UiAction $s.Tag.Key } catch { Write-WeShotLog 'ColorClick' $_ } })
    $script:ToolButtons[$key] = @{ Border = $b; Icon = $null; Ring = $ring; Key = $key }
    return $b
}

function Initialize-Toolbar {
    $script:ToolButtons = @{}
    $stack = [System.Windows.Controls.StackPanel]::new()
    $stack.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $stack.VerticalAlignment = 'Center'

    $tools = @(
        @('Pointer', 'Pointer', '指针与移动：拖动选区或控制点 (V)'),
        @('Rect', 'Rect', '矩形 (R)'),
        @('Ellipse', 'Ellipse', '椭圆 (E)'),
        @('Arrow', 'Arrow', '箭头 (A)'),
        @('Brush', 'Pen', '画笔 (B)'),
        @('Mosaic', 'Mosaic', '马赛克 (M)'),
        @('Text', 'Text', '文字 (T)')
    )
    foreach ($t in $tools) {
        [void]$stack.Children.Add((Add-WeShotButton "tool:$($t[0])" $t[1] $t[2]))
    }
    [void]$stack.Children.Add((New-ToolbarSeparator))

    $colors = @(
        @('#FA5151', '红色'),
        @('#FFC300', '黄色'),
        @('#07C160', '绿色'),
        @('#10AEFF', '蓝色'),
        @('#FFFFFF', '白色'),
        @('#1F2329', '黑色')
    )
    for ($i = 0; $i -lt $colors.Count; $i++) {
        [void]$stack.Children.Add((Add-ColorButton $i $colors[$i][0] $colors[$i][1]))
    }
    [void]$stack.Children.Add((New-ToolbarSeparator))

    [void]$stack.Children.Add((Add-WeShotButton 'undo' 'Undo' '撤销上一步 (Ctrl+Z)'))
    [void]$stack.Children.Add((Add-WeShotButton 'save' 'Save' '保存到文件 (Ctrl+S)'))
    [void]$stack.Children.Add((Add-WeShotButton 'pin' 'Pin' '钉在桌面 (Ctrl+P)'))
    [void]$stack.Children.Add((Add-WeShotButton 'copy' 'Check' '复制并完成 (Enter)' 42.0))
    [void]$stack.Children.Add((Add-WeShotButton 'close' 'Close' '取消截图 (Esc / 右键)'))

    $tb = [System.Windows.Controls.Border]::new()
    $tb.Background = Get-Brush '#F51E2024'
    $tb.BorderBrush = Get-Brush '#26FFFFFF'
    $tb.BorderThickness = [System.Windows.Thickness]::new(1)
    $tb.CornerRadius = [System.Windows.CornerRadius]::new(11)
    $tb.Padding = [System.Windows.Thickness]::new(8, 5, 8, 5)
    $tb.Child = $stack
    $fx = [System.Windows.Media.Effects.DropShadowEffect]::new()
    $fx.Color = [System.Windows.Media.Colors]::Black
    $fx.BlurRadius = 22.0
    $fx.ShadowDepth = 6.0
    $fx.Direction = 270.0
    $fx.Opacity = 0.38
    $tb.Effect = $fx
    $tb.Visibility = 'Collapsed'
    return $tb
}

function Update-ToolbarState {
    if (-not $script:ToolButtons -or $script:ToolButtons.Count -eq 0) { return }
    $hover = $script:HoverKey
    $hasSel = ($null -ne $script:Selection)
    foreach ($key in $script:ToolButtons.Keys) {
        $entry = $script:ToolButtons[$key]
        $b = $entry.Border
        if (-not $b) { continue }
        $isHover = ($hover -eq $key)
        if ($key.StartsWith('tool:')) {
            $name = $key.Substring(5)
            $active = $hasSel -and ($script:ActiveTool -eq $name) -and ($script:Mode -notin @('Selecting', 'Idle'))
            if ($active) {
                $b.Background = Get-Brush $script:Accent
                Set-IconColor $entry.Icon '#FFFFFF'
            } elseif ($isHover) {
                $b.Background = Get-Brush $script:HoverBg
                Set-IconColor $entry.Icon '#FFFFFF'
            } else {
                $b.Background = [System.Windows.Media.Brushes]::Transparent
                Set-IconColor $entry.Icon '#E8EAED'
            }
        } elseif ($key.StartsWith('color:')) {
            $c = [string]$b.Tag.Color
            $selected = ($script:CurrentColor -eq $c)
            if ($selected) {
                $entry.Ring.Background = Get-Brush '#FFFFFF'
            } else {
                $entry.Ring.Background = [System.Windows.Media.Brushes]::Transparent
            }
            if ($isHover) { $b.Background = Get-Brush $script:HoverBg } else { $b.Background = [System.Windows.Media.Brushes]::Transparent }
        } elseif ($key -eq 'undo') {
            $enabled = ($script:Annotations.Count -gt 0) -and ($script:Mode -notin @('Moving', 'Resizing', 'Drawing', 'Editing'))
            if ($enabled) {
                if ($isHover) {
                    $b.Background = Get-Brush $script:HoverBg
                    Set-IconColor $entry.Icon '#FFFFFF'
                } else {
                    $b.Background = [System.Windows.Media.Brushes]::Transparent
                    Set-IconColor $entry.Icon '#E8EAED'
                }
            } else {
                $b.Background = [System.Windows.Media.Brushes]::Transparent
                Set-IconColor $entry.Icon '#66FFFFFF'
            }
        } elseif ($key -eq 'copy') {
            if ($isHover) { $b.Background = Get-Brush '#1FD16F' } else { $b.Background = Get-Brush $script:Accent }
            Set-IconColor $entry.Icon '#FFFFFF'
        } elseif ($key -eq 'close') {
            if ($isHover) {
                $b.Background = Get-Brush '#D94848'
                Set-IconColor $entry.Icon '#FFFFFF'
            } else {
                $b.Background = [System.Windows.Media.Brushes]::Transparent
                Set-IconColor $entry.Icon '#E8EAED'
            }
        } else {
            if ($isHover) {
                $b.Background = Get-Brush $script:HoverBg
                Set-IconColor $entry.Icon '#FFFFFF'
            } else {
                $b.Background = [System.Windows.Media.Brushes]::Transparent
                Set-IconColor $entry.Icon '#E8EAED'
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Coordinate, selection and hit-testing helpers
# ---------------------------------------------------------------------------
function Get-CursorSnapPx {
    $p = [System.Windows.Forms.Cursor]::Position
    return @{ X = [int]($p.X - $script:VsLeft); Y = [int]($p.Y - $script:VsTop) }
}

function Copy-Selection {
    param($Sel)
    return @{ X = [int]$Sel.X; Y = [int]$Sel.Y; W = [int]$Sel.W; H = [int]$Sel.H }
}

function Test-PointInSelection {
    param([int]$X, [int]$Y)
    $sel = $script:Selection
    if (-not $sel) { return $false }
    return ($X -ge $sel.X -and $X -le ($sel.X + $sel.W) -and $Y -ge $sel.Y -and $Y -le ($sel.Y + $sel.H))
}

function Get-RectFromPoints {
    param([int]$X1, [int]$Y1, [int]$X2, [int]$Y2)
    $ax = [int][Math]::Max(0, [Math]::Min($script:SnapW, $X1))
    $ay = [int][Math]::Max(0, [Math]::Min($script:SnapH, $Y1))
    $bx = [int][Math]::Max(0, [Math]::Min($script:SnapW, $X2))
    $by = [int][Math]::Max(0, [Math]::Min($script:SnapH, $Y2))
    $l = [Math]::Min($ax, $bx)
    $t = [Math]::Min($ay, $by)
    $r = [Math]::Max($ax, $bx)
    $b = [Math]::Max($ay, $by)
    return @{ X = [int]$l; Y = [int]$t; W = [int]($r - $l); H = [int]($b - $t) }
}

function Get-MoveDelta {
    param($Orig, [int]$RawDx, [int]$RawDy)
    $dx = $RawDx
    $dy = $RawDy
    $minDx = -[int]$Orig.X
    $maxDx = [int]($script:SnapW - ($Orig.X + $Orig.W))
    $minDy = -[int]$Orig.Y
    $maxDy = [int]($script:SnapH - ($Orig.Y + $Orig.H))
    if ($dx -lt $minDx) { $dx = $minDx }
    if ($dx -gt $maxDx) { $dx = $maxDx }
    if ($dy -lt $minDy) { $dy = $minDy }
    if ($dy -gt $maxDy) { $dy = $maxDy }
    return @{ Dx = [int]$dx; Dy = [int]$dy }
}

function Get-ResizedSelection {
    param([string]$Handle, $Orig, [int]$Dx, [int]$Dy)
    $l = [int]$Orig.X
    $t = [int]$Orig.Y
    $r = [int]($Orig.X + $Orig.W)
    $b = [int]($Orig.Y + $Orig.H)
    $min = 8
    if ($Handle.Contains('W')) { $l = [int][Math]::Max(0, [Math]::Min($r - $min, $l + $Dx)) }
    if ($Handle.Contains('E')) { $r = [int][Math]::Max($l + $min, [Math]::Min($script:SnapW, $r + $Dx)) }
    if ($Handle.Contains('N')) { $t = [int][Math]::Max(0, [Math]::Min($b - $min, $t + $Dy)) }
    if ($Handle.Contains('S')) { $b = [int][Math]::Max($t + $min, [Math]::Min($script:SnapH, $b + $Dy)) }
    return @{ X = [int]$l; Y = [int]$t; W = [int]($r - $l); H = [int]($b - $t) }
}

function Get-HandleAtPx {
    param([int]$X, [int]$Y)
    $sel = $script:Selection
    if (-not $sel) { return $null }
    $tol = 7.0 * $script:Scale
    $l = [double]$sel.X
    $t = [double]$sel.Y
    $r = [double]($sel.X + $sel.W)
    $b = [double]($sel.Y + $sel.H)
    $mx = ($l + $r) / 2.0
    $my = ($t + $b) / 2.0
    $pts = @(
        @('NW', $l, $t), @('N', $mx, $t), @('NE', $r, $t), @('E', $r, $my),
        @('SE', $r, $b), @('S', $mx, $b), @('SW', $l, $b), @('W', $l, $my)
    )
    $best = $null
    $bestD = $tol + 0.001
    foreach ($p in $pts) {
        $dx = [double]$X - [double]$p[1]
        $dy = [double]$Y - [double]$p[2]
        $d = [Math]::Sqrt($dx * $dx + $dy * $dy)
        if ($d -lt $bestD) { $best = [string]$p[0]; $bestD = $d }
    }
    return $best
}

function Get-CursorForHandle {
    param([string]$Handle)
    switch ($Handle) {
        'NW' { return [System.Windows.Input.Cursors]::SizeNWSE }
        'SE' { return [System.Windows.Input.Cursors]::SizeNWSE }
        'NE' { return [System.Windows.Input.Cursors]::SizeNESW }
        'SW' { return [System.Windows.Input.Cursors]::SizeNESW }
        'N' { return [System.Windows.Input.Cursors]::SizeNS }
        'S' { return [System.Windows.Input.Cursors]::SizeNS }
        'E' { return [System.Windows.Input.Cursors]::SizeWE }
        'W' { return [System.Windows.Input.Cursors]::SizeWE }
    }
    return [System.Windows.Input.Cursors]::Arrow
}

function Test-IsWithin {
    param($Source, $Ancestor)
    if (-not $Source -or -not $Ancestor) { return $false }
    $cur = $Source
    $guard = 0
    while ($cur -and $guard -lt 200) {
        $guard++
        if ([object]::ReferenceEquals($cur, $Ancestor)) { return $true }
        try {
            if ($cur -is [System.Windows.Media.Visual] -or $cur -is [System.Windows.Media.Media3D.Visual3D]) {
                $cur = [System.Windows.Media.VisualTreeHelper]::GetParent($cur)
            } elseif ($cur -is [System.Windows.ContentElement]) {
                $cur = [System.Windows.ContentOperations]::GetParent($cur)
            } else {
                $cur = $null
            }
        } catch { $cur = $null }
    }
    return $false
}

function Clear-PreviewCanvas {
    if ($script:Ui -and $script:Ui.ContainsKey('PreviewCanvas') -and $script:Ui.PreviewCanvas) {
        $script:Ui.PreviewCanvas.Children.Clear()
    }
}

# ---------------------------------------------------------------------------
# Live overlay visuals
# ---------------------------------------------------------------------------
function Update-DimLayer {
    param($ClearPx)
    if (-not $script:Ui -or -not $script:Ui.ContainsKey('DimPath')) { return }
    $group = [System.Windows.Media.GeometryGroup]::new()
    $group.FillRule = [System.Windows.Media.FillRule]::EvenOdd
    [void]$group.Children.Add([System.Windows.Media.RectangleGeometry]::new([System.Windows.Rect]::new(0.0, 0.0, $script:RootW, $script:RootH)))
    if ($ClearPx -and $ClearPx.W -gt 0 -and $ClearPx.H -gt 0) {
        $s = $script:Scale
        [void]$group.Children.Add([System.Windows.Media.RectangleGeometry]::new([System.Windows.Rect]::new(($ClearPx.X / $s), ($ClearPx.Y / $s), ($ClearPx.W / $s), ($ClearPx.H / $s))))
    }
    $script:Ui.DimPath.Data = $group
}

function Update-HandleVisuals {
    param($RectDip, [bool]$Show)
    $ui = $script:Ui
    $l = $RectDip.X
    $t = $RectDip.Y
    $r = $RectDip.X + $RectDip.Width
    $b = $RectDip.Y + $RectDip.Height
    $mx = ($l + $r) / 2.0
    $my = ($t + $b) / 2.0
    $pos = @{
        NW = @($l, $t); N = @($mx, $t); NE = @($r, $t); E = @($r, $my)
        SE = @($r, $b); S = @($mx, $b); SW = @($l, $b); W = @($l, $my)
    }
    $hs = 9.0
    foreach ($k in $ui.Handles.Keys) {
        $el = $ui.Handles[$k]
        if (-not $Show) {
            $el.Visibility = 'Collapsed'
        } else {
            $el.Visibility = 'Visible'
            [System.Windows.Controls.Canvas]::SetLeft($el, [double]($pos[$k][0] - $hs / 2.0))
            [System.Windows.Controls.Canvas]::SetTop($el, [double]($pos[$k][1] - $hs / 2.0))
        }
    }
}

function Update-ToolbarPosition {
    $ui = $script:Ui
    $sel = $script:Selection
    if (-not $sel -or -not $ui -or -not $ui.Toolbar) { return }
    $tb = $ui.Toolbar
    $tb.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
    $tw = $tb.DesiredSize.Width
    $th = $tb.DesiredSize.Height
    if ($tw -le 1.0) { $tw = $tb.ActualWidth }
    if ($th -le 1.0) { $th = $tb.ActualHeight }
    if ($tw -le 1.0) { $tw = 610.0 }
    if ($th -le 1.0) { $th = 44.0 }
    $s = $script:Scale
    $l = $sel.X / $s
    $t = $sel.Y / $s
    $r = ($sel.X + $sel.W) / $s
    $b = ($sel.Y + $sel.H) / $s
    $m = 8.0
    $gap = 10.0
    $x = $r - $tw
    $maxX = $script:RootW - $tw - $m
    if ($x -gt $maxX) { $x = $maxX }
    if ($x -lt $m) { $x = $m }
    if (($b + $gap + $th) -le ($script:RootH - $m)) {
        $y = $b + $gap
    } elseif (($t - $gap - $th) -ge $m) {
        $y = $t - $gap - $th
    } else {
        $y = $b - $gap - $th
        $maxY = $script:RootH - $th - $m
        if ($y -gt $maxY) { $y = $maxY }
        if ($y -lt $m) { $y = $m }
    }
    [System.Windows.Controls.Canvas]::SetLeft($tb, [double]$x)
    [System.Windows.Controls.Canvas]::SetTop($tb, [double]$y)
    Write-DebugLog ("toolbar x={0:N1} y={1:N1} w={2:N1} h={3:N1}" -f $x, $y, $tw, $th)
}

function Update-CandidateUi {
    if (-not $script:Overlay -or -not $script:Ui -or $script:Ui.Count -eq 0) { return }
    $ui = $script:Ui
    $s = $script:Scale
    $c = $script:Candidate
    if ($script:Selection -or $script:Mode -ne 'Idle' -or -not $c) {
        $ui.CandidateBorder.Visibility = 'Collapsed'
        $ui.CandidateChip.Visibility = 'Collapsed'
        if (-not $script:Selection) { Update-DimLayer $null }
        return
    }
    Update-DimLayer $c
    $x = [double]$c.X / $s
    $y = [double]$c.Y / $s
    $w = [double]$c.W / $s
    $h = [double]$c.H / $s
    $ui.CandidateBorder.Visibility = 'Visible'
    [System.Windows.Controls.Canvas]::SetLeft($ui.CandidateBorder, $x)
    [System.Windows.Controls.Canvas]::SetTop($ui.CandidateBorder, $y)
    $ui.CandidateBorder.Width = $w
    $ui.CandidateBorder.Height = $h
    $title = [string]$c.Title
    if (-not $title) { $title = '选中窗口' }
    $title = ($title -replace "[\r\n]+", ' ').Trim()
    if ($title.Length -gt 24) { $title = $title.Substring(0, 24) + '…' }
    $ui.CandidateChipText.Text = "$title   $($c.W) × $($c.H)"
    $ui.CandidateChip.Visibility = 'Visible'
    $ui.CandidateChip.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
    $cw = $ui.CandidateChip.DesiredSize.Width
    $ch = $ui.CandidateChip.DesiredSize.Height
    if ($cw -le 1.0) { $cw = 170.0 }
    if ($ch -le 1.0) { $ch = 24.0 }
    $cx = $x
    $maxX = $script:RootW - $cw - 4.0
    if ($cx -gt $maxX) { $cx = $maxX }
    if ($cx -lt 4.0) { $cx = 4.0 }
    $cy = $y - $ch - 7.0
    if ($cy -lt 4.0) { $cy = $y + 10.0 }
    [System.Windows.Controls.Canvas]::SetLeft($ui.CandidateChip, [double]$cx)
    [System.Windows.Controls.Canvas]::SetTop($ui.CandidateChip, [double]$cy)
}

function Update-SelectionUi {
    param([double]$MoveDx = 0.0, [double]$MoveDy = 0.0)
    if (-not $script:Overlay -or -not $script:Ui -or $script:Ui.Count -eq 0) { return }
    $ui = $script:Ui
    $s = $script:Scale
    $sel = $script:Selection
    if (-not $sel) {
        $ui.Viewport.Visibility = 'Collapsed'
        $ui.SelBorder.Visibility = 'Collapsed'
        $ui.Chip.Visibility = 'Collapsed'
        $ui.Toolbar.Visibility = 'Collapsed'
        $ui.Hint.Visibility = 'Visible'
        foreach ($k in $ui.Handles.Keys) { $ui.Handles[$k].Visibility = 'Collapsed' }
        Update-CandidateUi
        return
    }
    $ui.CandidateBorder.Visibility = 'Collapsed'
    $ui.CandidateChip.Visibility = 'Collapsed'
    $ui.Hint.Visibility = 'Collapsed'
    Update-DimLayer $sel

    $d = [System.Windows.Rect]::new(($sel.X / $s), ($sel.Y / $s), ($sel.W / $s), ($sel.H / $s))
    $ui.Viewport.Visibility = 'Visible'
    $ui.Viewport.Clip = [System.Windows.Media.RectangleGeometry]::new($d)
    $ui.Inner.RenderTransform = [System.Windows.Media.TranslateTransform]::new(($MoveDx / $s), ($MoveDy / $s))

    $ui.SelBorder.Visibility = 'Visible'
    [System.Windows.Controls.Canvas]::SetLeft($ui.SelBorder, $d.X)
    [System.Windows.Controls.Canvas]::SetTop($ui.SelBorder, $d.Y)
    $ui.SelBorder.Width = $d.Width
    $ui.SelBorder.Height = $d.Height

    $showHandles = ($script:ActiveTool -eq 'Pointer' -and $script:Mode -eq 'Selected' -and -not $script:Drag)
    Update-HandleVisuals $d $showHandles

    $ui.ChipText.Text = "$($sel.W) × $($sel.H)"
    $ui.Chip.Visibility = 'Visible'
    $ui.Chip.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
    $cw = $ui.Chip.DesiredSize.Width
    $ch = $ui.Chip.DesiredSize.Height
    if ($cw -le 1.0) { $cw = 76.0 }
    if ($ch -le 1.0) { $ch = 24.0 }
    $cx = $d.X
    $maxX = $script:RootW - $cw - 4.0
    if ($cx -gt $maxX) { $cx = $maxX }
    if ($cx -lt 4.0) { $cx = 4.0 }
    $cy = $d.Y - $ch - 7.0
    if ($cy -lt 4.0) {
        $cy = $d.Y + 8.0
        if (($cy + $ch) -gt ($script:RootH - 4.0)) {
            $cy = [Math]::Min($script:RootH - $ch - 4.0, [Math]::Max(4.0, $d.Y + 8.0))
        }
    }
    [System.Windows.Controls.Canvas]::SetLeft($ui.Chip, [double]$cx)
    [System.Windows.Controls.Canvas]::SetTop($ui.Chip, [double]$cy)

    $showTb = ($script:Mode -in @('Selected', 'Editing', 'Moving', 'Resizing', 'Drawing'))
    if ($showTb) {
        $ui.Toolbar.Visibility = 'Visible'
        Update-ToolbarPosition
    } else {
        $ui.Toolbar.Visibility = 'Collapsed'
    }
}

function Find-CandidateAtPx {
    param([int]$Px, [int]$Py)
    try {
        $info = [WindowProbe]::FindAt(
            [int]($script:VsLeft + $Px),
            [int]($script:VsTop + $Py),
            $PID,
            [int]$script:VsLeft,
            [int]$script:VsTop,
            [int]($script:VsLeft + $script:SnapW),
            [int]($script:VsTop + $script:SnapH)
        )
        if ($info) {
            return @{
                X = [int]($info.Left - $script:VsLeft)
                Y = [int]($info.Top - $script:VsTop)
                W = [int]$info.Width
                H = [int]$info.Height
                Title = [string]$info.Title
            }
        }
    } catch { Write-WeShotLog 'WindowProbe' $_ }
    return $null
}

function Update-CandidateAtPx {
    param([int]$Px, [int]$Py)
    if (-not $script:Overlay -or $script:Mode -ne 'Idle' -or $script:Selection) { return }
    $new = Find-CandidateAtPx $Px $Py
    $changed = $false
    if ($new -and -not $script:Candidate) {
        $changed = $true
    } elseif (-not $new -and $script:Candidate) {
        $changed = $true
    } elseif ($new -and $script:Candidate) {
        if ($new.X -ne $script:Candidate.X -or $new.Y -ne $script:Candidate.Y -or $new.W -ne $script:Candidate.W -or $new.H -ne $script:Candidate.H -or $new.Title -ne $script:Candidate.Title) {
            $changed = $true
        }
    }
    if ($changed) {
        $script:Candidate = $new
        Update-CandidateUi
        if ($new) {
            Write-DebugLog "candidate=$($new.X),$($new.Y) $($new.W)x$($new.H) [$($new.Title)]"
        } else {
            Write-DebugLog 'candidate=none'
        }
    }
}

function Update-CursorAtPx {
    param([int]$X, [int]$Y)
    if (-not $script:Overlay) { return }
    $mode = $script:Mode
    if ($mode -eq 'Editing') { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::IBeam; return }
    if ($mode -eq 'Idle' -or $mode -eq 'Selecting') { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::Cross; return }
    if ($mode -in @('Moving', 'Resizing', 'Drawing')) { return }
    if ($mode -eq 'Selected' -and $script:Selection) {
        $inside = Test-PointInSelection $X $Y
        if ($script:ActiveTool -eq 'Pointer') {
            if ($inside) {
                $h = Get-HandleAtPx $X $Y
                if ($h) { $script:Overlay.Cursor = Get-CursorForHandle $h }
                else { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::SizeAll }
            } else {
                $script:Overlay.Cursor = [System.Windows.Input.Cursors]::Arrow
            }
        } elseif ($script:ActiveTool -eq 'Text') {
            if ($inside) { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::IBeam }
            else { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::Arrow }
        } else {
            if ($inside) { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::Cross }
            else { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::Arrow }
        }
    }
}

# ---------------------------------------------------------------------------
# Annotation rendering and output composition
# ---------------------------------------------------------------------------
function Add-AnnotationVisual {
    param($Canvas, $Anno, [double]$CoordScale = 1.0, [double]$OffX = 0.0, [double]$OffY = 0.0)
    if (-not $Anno) { return }
    $type = [string]$Anno.Type
    switch ($type) {
        'Rect' {
            $w = [double]$Anno.W
            $h = [double]$Anno.H
            if ($w -le 0.0 -or $h -le 0.0) { return }
            $thick = [double]$Anno.Thickness
            $brush = Get-Brush ([string]$Anno.Color)
            $el = [System.Windows.Shapes.Rectangle]::new()
            $el.Width = $w / $CoordScale
            $el.Height = $h / $CoordScale
            $el.Stroke = $brush
            $el.StrokeThickness = $thick / $CoordScale
            $el.StrokeLineJoin = [System.Windows.Media.PenLineJoin]::Round
            [System.Windows.Controls.Canvas]::SetLeft($el, [double](($Anno.X + $OffX) / $CoordScale))
            [System.Windows.Controls.Canvas]::SetTop($el, [double](($Anno.Y + $OffY) / $CoordScale))
            [void]$Canvas.Children.Add($el)
        }
        'Ellipse' {
            $w = [double]$Anno.W
            $h = [double]$Anno.H
            if ($w -le 0.0 -or $h -le 0.0) { return }
            $thick = [double]$Anno.Thickness
            $brush = Get-Brush ([string]$Anno.Color)
            $el = [System.Windows.Shapes.Ellipse]::new()
            $el.Width = $w / $CoordScale
            $el.Height = $h / $CoordScale
            $el.Stroke = $brush
            $el.StrokeThickness = $thick / $CoordScale
            [System.Windows.Controls.Canvas]::SetLeft($el, [double](($Anno.X + $OffX) / $CoordScale))
            [System.Windows.Controls.Canvas]::SetTop($el, [double](($Anno.Y + $OffY) / $CoordScale))
            [void]$Canvas.Children.Add($el)
        }
        'Arrow' {
            $brush = Get-Brush ([string]$Anno.Color)
            $thick = [double]$Anno.Thickness
            $x1 = [double]$Anno.X1
            $y1 = [double]$Anno.Y1
            $x2 = [double]$Anno.X2
            $y2 = [double]$Anno.Y2
            $dx = $x2 - $x1
            $dy = $y2 - $y1
            $len = [Math]::Sqrt($dx * $dx + $dy * $dy)
            if ($len -lt 0.01) { return }
            $ux = $dx / $len
            $uy = $dy / $len
            $px = -$uy
            $py = $ux
            $hl = 15.0
            if ($Anno.ContainsKey('HeadLength')) { $hl = [double]$Anno.HeadLength }
            $hw = 11.5
            if ($Anno.ContainsKey('HeadWidth')) { $hw = [double]$Anno.HeadWidth }
            if ($len -lt $hl) {
                $ratio = $len / $hl
                if ($ratio -lt 0.55) { $ratio = 0.55 }
                $hw = $hw * $ratio
                $hl = $len
            }
            $bx = $x2 - $ux * $hl
            $by = $y2 - $uy * $hl
            $lx = $bx + $ux * ($hl * 0.12)
            $ly = $by + $uy * ($hl * 0.12)

            $line = [System.Windows.Shapes.Line]::new()
            $line.X1 = ($x1 + $OffX) / $CoordScale
            $line.Y1 = ($y1 + $OffY) / $CoordScale
            $line.X2 = ($lx + $OffX) / $CoordScale
            $line.Y2 = ($ly + $OffY) / $CoordScale
            $line.Stroke = $brush
            $line.StrokeThickness = $thick / $CoordScale
            $line.StrokeStartLineCap = [System.Windows.Media.PenLineCap]::Round
            $line.StrokeEndLineCap = [System.Windows.Media.PenLineCap]::Round
            [void]$Canvas.Children.Add($line)

            $pts = [System.Windows.Media.PointCollection]::new()
            $pts.Add([System.Windows.Point]::new((($x2 + $OffX) / $CoordScale), (($y2 + $OffY) / $CoordScale)))
            $pts.Add([System.Windows.Point]::new(((($bx + $px * $hw / 2.0) + $OffX) / $CoordScale), ((($by + $py * $hw / 2.0) + $OffY) / $CoordScale)))
            $pts.Add([System.Windows.Point]::new(((($bx - $px * $hw / 2.0) + $OffX) / $CoordScale), ((($by - $py * $hw / 2.0) + $OffY) / $CoordScale)))
            $tri = [System.Windows.Shapes.Polygon]::new()
            $tri.Points = $pts
            $tri.Fill = $brush
            [void]$Canvas.Children.Add($tri)
        }
        'Brush' {
            $pts = $Anno.Points
            if (-not $pts -or $pts.Count -eq 0) { return }
            $brush = Get-Brush ([string]$Anno.Color)
            $thick = [double]$Anno.Thickness
            if ($pts.Count -eq 1) {
                $dia = $thick / $CoordScale
                $el = [System.Windows.Shapes.Ellipse]::new()
                $el.Width = $dia
                $el.Height = $dia
                $el.Fill = $brush
                [System.Windows.Controls.Canvas]::SetLeft($el, [double]((($pts[0].X + $OffX) / $CoordScale) - ($dia / 2.0)))
                [System.Windows.Controls.Canvas]::SetTop($el, [double]((($pts[0].Y + $OffY) / $CoordScale) - ($dia / 2.0)))
                [void]$Canvas.Children.Add($el)
                return
            }
            $pc = [System.Windows.Media.PointCollection]::new()
            foreach ($p in $pts) {
                $pc.Add([System.Windows.Point]::new((($p.X + $OffX) / $CoordScale), (($p.Y + $OffY) / $CoordScale)))
            }
            $pl = [System.Windows.Shapes.Polyline]::new()
            $pl.Points = $pc
            $pl.Stroke = $brush
            $pl.StrokeThickness = $thick / $CoordScale
            $pl.StrokeLineJoin = [System.Windows.Media.PenLineJoin]::Round
            $pl.StrokeStartLineCap = [System.Windows.Media.PenLineCap]::Round
            $pl.StrokeEndLineCap = [System.Windows.Media.PenLineCap]::Round
            [void]$Canvas.Children.Add($pl)
        }
        'Mosaic' {
            $w = [double]$Anno.W
            $h = [double]$Anno.H
            if ($w -le 0.0 -or $h -le 0.0) { return }
            $img = [System.Windows.Controls.Image]::new()
            $img.Source = $Anno.Image
            $img.Width = $w / $CoordScale
            $img.Height = $h / $CoordScale
            $img.Stretch = 'Fill'
            [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($img, [System.Windows.Media.BitmapScalingMode]::NearestNeighbor)
            [System.Windows.Controls.Canvas]::SetLeft($img, [double](($Anno.X + $OffX) / $CoordScale))
            [System.Windows.Controls.Canvas]::SetTop($img, [double](($Anno.Y + $OffY) / $CoordScale))
            [void]$Canvas.Children.Add($img)
        }
        'Text' {
            $brush = Get-Brush ([string]$Anno.Color)
            $tb = [System.Windows.Controls.TextBlock]::new()
            $tb.Text = [string]$Anno.Text
            $tb.FontFamily = [System.Windows.Media.FontFamily]::new('Microsoft YaHei UI')
            $tb.FontWeight = [System.Windows.FontWeights]::SemiBold
            $tb.FontSize = [double]$Anno.FontSize / $CoordScale
            $tb.Foreground = $brush
            $tb.TextWrapping = [System.Windows.TextWrapping]::NoWrap
            [System.Windows.Controls.Canvas]::SetLeft($tb, [double](($Anno.X + $OffX) / $CoordScale))
            [System.Windows.Controls.Canvas]::SetTop($tb, [double](($Anno.Y + $OffY) / $CoordScale))
            [void]$Canvas.Children.Add($tb)
        }
    }
}

function Copy-ShiftedAnnotation {
    param($Anno, [int]$Dx, [int]$Dy)
    switch ([string]$Anno.Type) {
        'Rect' {
            return @{ Type = 'Rect'; X = [int]($Anno.X + $Dx); Y = [int]($Anno.Y + $Dy); W = $Anno.W; H = $Anno.H; Color = $Anno.Color; Thickness = $Anno.Thickness }
        }
        'Ellipse' {
            return @{ Type = 'Ellipse'; X = [int]($Anno.X + $Dx); Y = [int]($Anno.Y + $Dy); W = $Anno.W; H = $Anno.H; Color = $Anno.Color; Thickness = $Anno.Thickness }
        }
        'Arrow' {
            return @{ Type = 'Arrow'; X1 = [int]($Anno.X1 + $Dx); Y1 = [int]($Anno.Y1 + $Dy); X2 = [int]($Anno.X2 + $Dx); Y2 = [int]($Anno.Y2 + $Dy); Color = $Anno.Color; Thickness = $Anno.Thickness; HeadLength = $Anno.HeadLength; HeadWidth = $Anno.HeadWidth }
        }
        'Brush' {
            $pts = [System.Collections.Generic.List[System.Windows.Point]]::new()
            foreach ($p in $Anno.Points) { $pts.Add([System.Windows.Point]::new(($p.X + $Dx), ($p.Y + $Dy))) }
            return @{ Type = 'Brush'; Points = $pts; Color = $Anno.Color; Thickness = $Anno.Thickness }
        }
        'Mosaic' {
            return @{ Type = 'Mosaic'; X = [int]($Anno.X + $Dx); Y = [int]($Anno.Y + $Dy); W = $Anno.W; H = $Anno.H; Image = $Anno.Image }
        }
        'Text' {
            return @{ Type = 'Text'; X = [int]($Anno.X + $Dx); Y = [int]($Anno.Y + $Dy); Text = $Anno.Text; Color = $Anno.Color; FontSize = $Anno.FontSize }
        }
    }
    return $Anno
}

function Rebuild-AnnotationLayer {
    if (-not $script:Ui -or -not $script:Ui.ContainsKey('CommittedCanvas') -or -not $script:Ui.CommittedCanvas) { return }
    $cc = $script:Ui.CommittedCanvas
    $cc.Children.Clear()
    foreach ($a in $script:Annotations) {
        Add-AnnotationVisual $cc $a $script:Scale 0.0 0.0
    }
}

function New-OutputVisual {
    param($Sel, $Annotations)
    $w = [int]$Sel.W
    $h = [int]$Sel.H
    $root = [System.Windows.Controls.Canvas]::new()
    $root.Width = [double]$w
    $root.Height = [double]$h
    $root.Background = [System.Windows.Media.Brushes]::Black

    $crop = [System.Windows.Media.Imaging.CroppedBitmap]::new($script:Snapshot, [System.Windows.Int32Rect]::new([int]$Sel.X, [int]$Sel.Y, $w, $h))
    $crop.Freeze()
    $img = [System.Windows.Controls.Image]::new()
    $img.Source = $crop
    $img.Width = [double]$w
    $img.Height = [double]$h
    $img.Stretch = 'Fill'
    [System.Windows.Controls.Canvas]::SetLeft($img, 0.0)
    [System.Windows.Controls.Canvas]::SetTop($img, 0.0)
    [void]$root.Children.Add($img)

    $layer = [System.Windows.Controls.Canvas]::new()
    $layer.Width = [double]$w
    $layer.Height = [double]$h
    $layer.Background = [System.Windows.Media.Brushes]::Transparent
    $layer.Clip = [System.Windows.Media.RectangleGeometry]::new([System.Windows.Rect]::new(0.0, 0.0, [double]$w, [double]$h))
    foreach ($a in $Annotations) {
        Add-AnnotationVisual $layer $a 1.0 ([double](-$Sel.X)) ([double](-$Sel.Y))
    }
    [void]$root.Children.Add($layer)

    $size = [System.Windows.Size]::new([double]$w, [double]$h)
    $root.Measure($size)
    $root.Arrange([System.Windows.Rect]::new(0.0, 0.0, [double]$w, [double]$h))
    $root.UpdateLayout()
    return $root
}

function Render-FinalBitmap {
    param($Sel, $Annotations)
    $w = [int]$Sel.W
    $h = [int]$Sel.H
    $visual = New-OutputVisual $Sel $Annotations
    $rtb = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($w, $h, 96.0, 96.0, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($visual)
    $rtb.Freeze()
    return $rtb
}

function Set-MosaicPreview {
    param($Rect)
    $pc = $script:Ui.PreviewCanvas
    $pc.Children.Clear()
    if (-not $Rect -or $Rect.W -lt 1 -or $Rect.H -lt 1) { return }
    if (-not $script:Drag -or -not $script:Drag.MosaicSource) { return }
    $sel = $script:Selection
    $s = $script:Scale
    $holder = [System.Windows.Controls.Canvas]::new()
    $holder.Width = $script:RootW
    $holder.Height = $script:RootH
    $holder.Clip = [System.Windows.Media.RectangleGeometry]::new([System.Windows.Rect]::new(($Rect.X / $s), ($Rect.Y / $s), ($Rect.W / $s), ($Rect.H / $s)))
    $img = [System.Windows.Controls.Image]::new()
    $img.Source = $script:Drag.MosaicSource
    $img.Stretch = 'Fill'
    $img.Width = [double]$sel.W / $s
    $img.Height = [double]$sel.H / $s
    [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($img, [System.Windows.Media.BitmapScalingMode]::NearestNeighbor)
    [System.Windows.Controls.Canvas]::SetLeft($img, [double]$sel.X / $s)
    [System.Windows.Controls.Canvas]::SetTop($img, [double]$sel.Y / $s)
    [void]$holder.Children.Add($img)
    [System.Windows.Controls.Canvas]::SetLeft($holder, 0.0)
    [System.Windows.Controls.Canvas]::SetTop($holder, 0.0)
    [void]$pc.Children.Add($holder)
}

function Start-MosaicDragData {
    param([int]$SX, [int]$SY)
    $sel = $script:Selection
    if (-not $sel) { return $null }
    $comp = Render-FinalBitmap $sel $script:Annotations
    $w = [int]$sel.W
    $h = [int]$sel.H
    $stride = $w * 4
    $bytes = [byte[]]::new([int]($stride * $h))
    $comp.CopyPixels([System.Windows.Int32Rect]::new(0, 0, $w, $h), $bytes, $stride, 0)
    $pix = [PixelTools]::Pixelate($bytes, $w, $h, [int]$script:MosaicBlock)
    $src = [System.Windows.Media.Imaging.BitmapSource]::Create($w, $h, 96.0, 96.0, [System.Windows.Media.PixelFormats]::Pbgra32, $null, $pix, $stride)
    $src.Freeze()
    return $src
}

# ---------------------------------------------------------------------------
# Tool switching, inline text editing and undo
# ---------------------------------------------------------------------------
function Start-TextEditing {
    param([int]$X, [int]$Y)
    $sel = $script:Selection
    if (-not $sel) { return }
    $s = $script:Scale
    $maxX = $sel.X + $sel.W - 24
    if ($maxX -lt $sel.X) { $maxX = $sel.X }
    $maxY = $sel.Y + $sel.H - 24
    if ($maxY -lt $sel.Y) { $maxY = $sel.Y }
    $x = [int][Math]::Max($sel.X, [Math]::Min($maxX, $X))
    $y = [int][Math]::Max($sel.Y, [Math]::Min($maxY, $Y))

    $box = [System.Windows.Controls.Border]::new()
    $box.Background = Get-Brush '#26000000'
    $box.BorderBrush = Get-Brush '#99FFFFFF'
    $box.BorderThickness = [System.Windows.Thickness]::new(1)
    $box.CornerRadius = [System.Windows.CornerRadius]::new(3)
    $box.Padding = [System.Windows.Thickness]::new(3, 2, 3, 2)

    $tb = [System.Windows.Controls.TextBox]::new()
    $tb.AcceptsReturn = $true
    $tb.TextWrapping = [System.Windows.TextWrapping]::NoWrap
    $tb.Padding = [System.Windows.Thickness]::new(0)
    $tb.BorderThickness = [System.Windows.Thickness]::new(0)
    $tb.Background = [System.Windows.Media.Brushes]::Transparent
    $tb.Margin = [System.Windows.Thickness]::new(0)
    $tb.MinWidth = 6.0
    $tb.FontFamily = [System.Windows.Media.FontFamily]::new('Microsoft YaHei UI')
    $tb.FontWeight = [System.Windows.FontWeights]::SemiBold
    $tb.FontSize = [double]22.0 / $s
    $col = $script:CurrentColor
    $tb.Foreground = Get-Brush $col
    $tb.CaretBrush = Get-Brush $col
    $tb.SelectionBrush = Get-Brush '#6607C160'
    $tb.SelectionTextBrush = Get-Brush '#FFFFFF'
    $tb.VerticalContentAlignment = [System.Windows.VerticalAlignment]::Top
    $tb.HorizontalContentAlignment = [System.Windows.HorizontalAlignment]::Left
    $box.Child = $tb

    [System.Windows.Controls.Canvas]::SetLeft($box, [double](($x - 4) / $s))
    [System.Windows.Controls.Canvas]::SetTop($box, [double](($y - 3) / $s))
    [void]$script:Ui.Inner.Children.Add($box)

    $script:TextEdit = @{ X = $x; Y = $y; Box = $box; Input = $tb; Color = $col }
    $script:Mode = 'Editing'
    Clear-PreviewCanvas
    [void]$tb.Focus()
    [void][System.Windows.Input.Keyboard]::Focus($tb)
    if ($script:Overlay) { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::IBeam }
    Update-ToolbarState
    Write-DebugLog "text-edit start at $x,$y"
}

function Commit-TextEditing {
    param([bool]$Cancel = $false)
    if (-not $script:TextEdit) { return }
    $te = $script:TextEdit
    $script:TextEdit = $null
    $text = ''
    try {
        if ($te.Input.Text) {
            $text = ([string]$te.Input.Text) -replace "`r`n", "`n" -replace "`r", "`n"
            $text = $text.Trim()
        }
    } catch { }
    try { [void]$script:Ui.Inner.Children.Remove($te.Box) } catch { }
    $script:Mode = 'Selected'
    if (-not $Cancel -and $text.Length -gt 0) {
        $anno = @{ Type = 'Text'; X = [int]$te.X; Y = [int]$te.Y; Text = $text; Color = $te.Color; FontSize = 22.0 }
        $script:Annotations.Add($anno)
        Write-DebugLog "text commit at $($te.X),$($te.Y) total=$($script:Annotations.Count)"
    } elseif ($Cancel) {
        Write-DebugLog 'text edit canceled'
    }
    Rebuild-AnnotationLayer
    Update-ToolbarState
    if ($script:Selection) { Update-SelectionUi }
    if ($script:Overlay) {
        try { [void]$script:Overlay.Focus() } catch { }
        $p = Get-CursorSnapPx
        Update-CursorAtPx $p.X $p.Y
    }
}

function Set-ActiveTool {
    param([string]$Tool)
    if (-not $script:Overlay -or -not $script:Selection) { return }
    if ($script:Drag -or $script:Mode -in @('Moving', 'Resizing', 'Drawing', 'Selecting')) { return }
    if ($script:TextEdit) { Commit-TextEditing $false }
    $valid = @('Pointer', 'Rect', 'Ellipse', 'Arrow', 'Brush', 'Mosaic', 'Text')
    if ($Tool -notin $valid) { return }
    $script:ActiveTool = $Tool
    if ($Tool -ne 'Pointer') { $script:LastShapeTool = $Tool }
    Clear-PreviewCanvas
    Update-SelectionUi
    Update-ToolbarState
    $p = Get-CursorSnapPx
    Update-CursorAtPx $p.X $p.Y
    Write-DebugLog "tool=$Tool"
}

function Undo-LastAnnotation {
    if (-not $script:Overlay -or $script:Drag -or $script:TextEdit) { return }
    if ($script:Mode -ne 'Selected') { Update-ToolbarState; return }
    if ($script:Annotations.Count -le 0) { Update-ToolbarState; return }
    $idx = $script:Annotations.Count - 1
    $removed = $script:Annotations[$idx]
    $script:Annotations.RemoveAt($idx)
    Clear-PreviewCanvas
    Rebuild-AnnotationLayer
    Update-ToolbarState
    Write-DebugLog "undo removed=$($removed.Type) remaining=$($script:Annotations.Count)"
}

function Invoke-UiAction {
    param([string]$Key)
    if (-not $script:Overlay -or $script:ClosingOverlay) { return }
    if (-not $script:Selection) { return }
    if ($Key.StartsWith('tool:')) {
        Set-ActiveTool ($Key.Substring(5))
        return
    }
    if ($Key.StartsWith('color:')) {
        $entry = $script:ToolButtons[$Key]
        if (-not $entry) { return }
        $c = [string]$entry.Border.Tag.Color
        $script:CurrentColor = $c
        if ($script:ActiveTool -eq 'Pointer') {
            Set-ActiveTool $script:LastShapeTool
        } else {
            Update-ToolbarState
        }
        Write-DebugLog "color=$c tool=$($script:ActiveTool)"
        return
    }
    switch ($Key) {
        'undo' { Undo-LastAnnotation }
        'save' { Complete-Save }
        'pin' { Complete-Pin }
        'copy' { Complete-Copy }
        'close' { Close-Overlay }
    }
}

# ---------------------------------------------------------------------------
# Overlay creation and event handlers
# ---------------------------------------------------------------------------
function Open-CaptureOverlay {
    if ($script:Overlay) {
        if ($script:OverlayHandle -ne [IntPtr]::Zero) { try { [void][Native]::ForceForeground($script:OverlayHandle) } catch { } }
        return
    }
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    if (-not $vs -or $vs.Width -le 0 -or $vs.Height -le 0) {
        Write-WeShotLog 'Capture' 'Virtual screen is empty.'
        return
    }
    $dpi = 96
    try {
        $dpi = [int][Native]::GetDpiForSystem()
        if ($dpi -le 0) { $dpi = 96 }
    } catch { $dpi = 96 }
    $script:Scale = [double]$dpi / 96.0
    $script:VsLeft = [int]$vs.Left
    $script:VsTop = [int]$vs.Top
    $script:SnapW = [int]$vs.Width
    $script:SnapH = [int]$vs.Height
    $script:RootW = [double]$script:SnapW / $script:Scale
    $script:RootH = [double]$script:SnapH / $script:Scale

    $bmp = $null
    $g = $null
    $hbm = [IntPtr]::Zero
    try {
        $bmp = [System.Drawing.Bitmap]::new($script:SnapW, $script:SnapH, [System.Drawing.Imaging.PixelFormat]::Format32bppRgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($script:VsLeft, $script:VsTop, 0, 0, [System.Drawing.Size]::new($script:SnapW, $script:SnapH), [System.Drawing.CopyPixelOperation]::SourceCopy)
        $hbm = $bmp.GetHbitmap()
        $src = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHBitmap($hbm, [IntPtr]::Zero, [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
        $src.Freeze()
        $script:Snapshot = $src
    } finally {
        if ($hbm -ne [IntPtr]::Zero) { try { [void][Native]::DeleteObject($hbm) } catch { } }
        if ($g) { $g.Dispose() }
        if ($bmp) { $bmp.Dispose() }
    }
    if (-not $script:Snapshot) {
        Write-WeShotLog 'Capture' 'Failed to capture the screen.'
        return
    }

    $script:Annotations = [System.Collections.Generic.List[object]]::new()
    $script:Selection = $null
    $script:Drag = $null
    $script:Candidate = $null
    $script:TextEdit = $null
    $script:HoverKey = $null
    $script:ActiveTool = 'Pointer'
    $script:LastShapeTool = 'Rect'
    $script:Mode = 'Idle'
    $script:ClosingOverlay = $false
    $script:PreviewAnnotation = $null
    $script:ToolButtons = @{}
    $script:Ui = @{}
    $script:OverlayHandle = [IntPtr]::Zero
    $script:MosaicBlock = [int][Math]::Max(6, [Math]::Round(12.0 * $script:Scale))

    $accent = $script:Accent
    $scale = $script:Scale
    $rootW = $script:RootW
    $rootH = $script:RootH

    $win = [System.Windows.Window]::new()
    $win.Title = '微截截图'
    $win.WindowStyle = [System.Windows.WindowStyle]::None
    $win.ResizeMode = [System.Windows.ResizeMode]::NoResize
    $win.AllowsTransparency = $false
    $win.Background = [System.Windows.Media.Brushes]::Black
    $win.Topmost = $true
    $win.ShowInTaskbar = $false
    $win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
    $win.Left = [double]$script:VsLeft / $scale
    $win.Top = [double]$script:VsTop / $scale
    $win.Width = $rootW
    $win.Height = $rootH
    $win.FontFamily = [System.Windows.Media.FontFamily]::new('Microsoft YaHei UI')
    $win.UseLayoutRounding = $true
    $win.Focusable = $true

    $root = [System.Windows.Controls.Canvas]::new()
    $root.Width = $rootW
    $root.Height = $rootH
    $root.Background = [System.Windows.Media.Brushes]::Black
    $root.ClipToBounds = $true
    $root.Focusable = $true
    $win.Content = $root

    # Frozen screenshot underneath everything
    $baseImg = [System.Windows.Controls.Image]::new()
    $baseImg.Source = $script:Snapshot
    $baseImg.Width = $rootW
    $baseImg.Height = $rootH
    $baseImg.Stretch = [System.Windows.Media.Stretch]::Fill
    $baseImg.IsHitTestVisible = $false
    [System.Windows.Controls.Canvas]::SetLeft($baseImg, 0.0)
    [System.Windows.Controls.Canvas]::SetTop($baseImg, 0.0)
    [void]$root.Children.Add($baseImg)

    # Dimming layer using an even-odd geometry so the active area stays bright
    $dimPath = [System.Windows.Shapes.Path]::new()
    $dimPath.Fill = [System.Windows.Media.Brushes]::Black
    $dimPath.Opacity = 0.5
    $dimPath.IsHitTestVisible = $false
    [void]$root.Children.Add($dimPath)

    # Smart-window highlight frame and title chip
    $candBorder = [System.Windows.Shapes.Rectangle]::new()
    $candBorder.Stroke = Get-Brush '#F2FFFFFF'
    $candBorder.StrokeThickness = 1.8
    $candBorder.Visibility = [System.Windows.Visibility]::Collapsed
    $candBorder.IsHitTestVisible = $false
    $candFx = [System.Windows.Media.Effects.DropShadowEffect]::new()
    $candFx.Color = [System.Windows.Media.Colors]::Black
    $candFx.BlurRadius = 14.0
    $candFx.ShadowDepth = 0.0
    $candFx.Opacity = 0.45
    $candBorder.Effect = $candFx
    [void]$root.Children.Add($candBorder)

    $candChip = [System.Windows.Controls.Border]::new()
    $candChip.Background = Get-Brush '#F21E2024'
    $candChip.CornerRadius = [System.Windows.CornerRadius]::new(6)
    $candChip.Padding = [System.Windows.Thickness]::new(8, 4, 8, 4)
    $candChip.Visibility = [System.Windows.Visibility]::Collapsed
    $candChip.IsHitTestVisible = $false
    $candStack = [System.Windows.Controls.StackPanel]::new()
    $candStack.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $candDot = [System.Windows.Shapes.Ellipse]::new()
    $candDot.Width = 6.0
    $candDot.Height = 6.0
    $candDot.Fill = Get-Brush $accent
    $candDot.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $candDot.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$candStack.Children.Add($candDot)
    $candChipText = [System.Windows.Controls.TextBlock]::new()
    $candChipText.Foreground = [System.Windows.Media.Brushes]::White
    $candChipText.FontSize = 12.0
    $candChipText.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$candStack.Children.Add($candChipText)
    $candChip.Child = $candStack
    [void]$root.Children.Add($candChip)

    # Selection viewport clips annotations while they stay fixed in snapshot space
    $committed = [System.Windows.Controls.Canvas]::new()
    $committed.Width = $rootW
    $committed.Height = $rootH
    [System.Windows.Controls.Canvas]::SetLeft($committed, 0.0)
    [System.Windows.Controls.Canvas]::SetTop($committed, 0.0)

    $preview = [System.Windows.Controls.Canvas]::new()
    $preview.Width = $rootW
    $preview.Height = $rootH
    [System.Windows.Controls.Canvas]::SetLeft($preview, 0.0)
    [System.Windows.Controls.Canvas]::SetTop($preview, 0.0)

    $inner = [System.Windows.Controls.Canvas]::new()
    $inner.Width = $rootW
    $inner.Height = $rootH
    [System.Windows.Controls.Canvas]::SetLeft($inner, 0.0)
    [System.Windows.Controls.Canvas]::SetTop($inner, 0.0)
    [void]$inner.Children.Add($committed)
    [void]$inner.Children.Add($preview)

    $viewport = [System.Windows.Controls.Canvas]::new()
    $viewport.Width = $rootW
    $viewport.Height = $rootH
    $viewport.Visibility = [System.Windows.Visibility]::Collapsed
    $viewport.ClipToBounds = $true
    [System.Windows.Controls.Canvas]::SetLeft($viewport, 0.0)
    [System.Windows.Controls.Canvas]::SetTop($viewport, 0.0)
    [void]$viewport.Children.Add($inner)
    [void]$root.Children.Add($viewport)

    # Selection border
    $selBorder = [System.Windows.Shapes.Rectangle]::new()
    $selBorder.Stroke = Get-Brush $accent
    $selBorder.StrokeThickness = 2.0
    $selBorder.Visibility = [System.Windows.Visibility]::Collapsed
    $selBorder.IsHitTestVisible = $false
    $selFx = [System.Windows.Media.Effects.DropShadowEffect]::new()
    $selFx.Color = [System.Windows.Media.Colors]::Black
    $selFx.BlurRadius = 10.0
    $selFx.ShadowDepth = 0.0
    $selFx.Opacity = 0.4
    $selBorder.Effect = $selFx
    [void]$root.Children.Add($selBorder)

    # Resize handles
    $handles = @{}
    foreach ($hk in @('NW', 'N', 'NE', 'E', 'SE', 'S', 'SW', 'W')) {
        $h = [System.Windows.Controls.Border]::new()
        $h.Width = 9.0
        $h.Height = 9.0
        $h.Background = [System.Windows.Media.Brushes]::White
        $h.BorderBrush = Get-Brush $accent
        $h.BorderThickness = [System.Windows.Thickness]::new(1.5)
        $h.CornerRadius = [System.Windows.CornerRadius]::new(2.5)
        $h.Visibility = [System.Windows.Visibility]::Collapsed
        $h.IsHitTestVisible = $false
        [void]$root.Children.Add($h)
        $handles[$hk] = $h
    }

    # Size chip
    $chip = [System.Windows.Controls.Border]::new()
    $chip.Background = Get-Brush '#F21E2024'
    $chip.CornerRadius = [System.Windows.CornerRadius]::new(6)
    $chip.Padding = [System.Windows.Thickness]::new(8, 4, 8, 4)
    $chip.Visibility = [System.Windows.Visibility]::Collapsed
    $chip.IsHitTestVisible = $false
    $chipStack = [System.Windows.Controls.StackPanel]::new()
    $chipStack.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $chipDot = [System.Windows.Shapes.Ellipse]::new()
    $chipDot.Width = 6.0
    $chipDot.Height = 6.0
    $chipDot.Fill = Get-Brush $accent
    $chipDot.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $chipDot.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$chipStack.Children.Add($chipDot)
    $chipText = [System.Windows.Controls.TextBlock]::new()
    $chipText.Foreground = [System.Windows.Media.Brushes]::White
    $chipText.FontSize = 12.0
    $chipText.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$chipStack.Children.Add($chipText)
    $chip.Child = $chipStack
    [void]$root.Children.Add($chip)

    # Top hint pill
    $hint = [System.Windows.Controls.Border]::new()
    $hint.Background = Get-Brush '#E61E2024'
    $hint.BorderBrush = Get-Brush '#2EFFFFFF'
    $hint.BorderThickness = [System.Windows.Thickness]::new(1)
    $hint.CornerRadius = [System.Windows.CornerRadius]::new(16)
    $hint.Padding = [System.Windows.Thickness]::new(14, 7, 14, 7)
    $hint.IsHitTestVisible = $false
    $hintStack = [System.Windows.Controls.StackPanel]::new()
    $hintStack.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $hintDot = [System.Windows.Shapes.Ellipse]::new()
    $hintDot.Width = 7.0
    $hintDot.Height = 7.0
    $hintDot.Fill = Get-Brush $accent
    $hintDot.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $hintDot.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$hintStack.Children.Add($hintDot)
    $hintText = [System.Windows.Controls.TextBlock]::new()
    $hintText.Text = '微截 · 按住左键拖动框选 · 单击选中窗口 · Esc / 右键退出'
    $hintText.Foreground = [System.Windows.Media.Brushes]::White
    $hintText.FontSize = 13.0
    $hintText.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    [void]$hintStack.Children.Add($hintText)
    $hint.Child = $hintStack
    $hint.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
    $hintW = $hint.DesiredSize.Width
    [System.Windows.Controls.Canvas]::SetLeft($hint, [double][Math]::Max(8.0, [Math]::Round(($rootW - $hintW) / 2.0)))
    [System.Windows.Controls.Canvas]::SetTop($hint, 18.0)
    [void]$root.Children.Add($hint)

    # Floating annotation toolbar
    $toolbar = Initialize-Toolbar
    [void]$root.Children.Add($toolbar)

    $script:Ui = @{
        Root = $root
        BaseImage = $baseImg
        DimPath = $dimPath
        CandidateBorder = $candBorder
        CandidateChip = $candChip
        CandidateChipText = $candChipText
        Viewport = $viewport
        Inner = $inner
        CommittedCanvas = $committed
        PreviewCanvas = $preview
        SelBorder = $selBorder
        Handles = $handles
        Chip = $chip
        ChipText = $chipText
        Hint = $hint
        Toolbar = $toolbar
    }
    $script:Overlay = $win

    $win.Add_PreviewMouseLeftButtonDown({ param($s, $e) try { Handle-OverlayMouseDown $e } catch { Write-WeShotLog 'MouseDown' $_ } })
    $win.Add_PreviewMouseMove({ param($s, $e) try { Handle-OverlayMouseMove $e } catch { Write-WeShotLog 'MouseMove' $_ } })
    $win.Add_PreviewMouseLeftButtonUp({ param($s, $e) try { Handle-OverlayMouseUp $e } catch { Write-WeShotLog 'MouseUp' $_ } })
    $win.Add_PreviewMouseRightButtonDown({ param($s, $e) try { Handle-OverlayRightClick $e } catch { Write-WeShotLog 'RightClick' $_ } })
    $win.Add_PreviewKeyDown({ param($s, $e) try { Handle-OverlayKey $e } catch { Write-WeShotLog 'OverlayKey' $_ } })
    $win.Add_LostMouseCapture({ param($s, $e) try { Handle-OverlayLostCapture } catch { Write-WeShotLog 'LostCapture' $_ } })
    $win.Add_ContentRendered({ param($s, $e) try { Write-DebugLog 'overlay rendered' } catch { } })
    $win.Add_Closed({ param($s, $e) try { Handle-OverlayClosed $s } catch { Write-WeShotLog 'OverlayClosed' $_ } })

    try {
        $win.Show()
        $helper = [System.Windows.Interop.WindowInteropHelper]::new($win)
        $script:OverlayHandle = $helper.Handle
        if ($script:OverlayHandle -ne [IntPtr]::Zero) { [void][Native]::ForceForeground($script:OverlayHandle) }
        [void]$win.Focus()
        $p = Get-CursorSnapPx
        Update-CandidateAtPx $p.X $p.Y
        Update-SelectionUi
        Update-ToolbarState
        Update-CursorAtPx $p.X $p.Y
        Write-DebugLog ("overlay opened hwnd=0x{0:X} snap={1}x{2} scale={3} mode={4}" -f $script:OverlayHandle.ToInt64(), $script:SnapW, $script:SnapH, $script:Scale, $script:Mode)
    } catch {
        try { $win.Close() } catch { }
        throw
    }
}

function Close-Overlay {
    if (-not $script:Overlay) { return }
    $script:ClosingOverlay = $true
    try {
        $script:Overlay.Close()
    } catch {
        $script:ClosingOverlay = $false
        Write-WeShotLog 'CloseOverlay' $_
    }
}

function Handle-OverlayClosed {
    param($Sender)
    if (-not [object]::ReferenceEquals($Sender, $script:Overlay)) { return }
    $script:Overlay = $null
    $script:OverlayHandle = [IntPtr]::Zero
    $script:Ui = @{}
    $script:ToolButtons = @{}
    $script:Snapshot = $null
    $script:Selection = $null
    $script:Drag = $null
    $script:Candidate = $null
    $script:TextEdit = $null
    $script:HoverKey = $null
    $script:PreviewAnnotation = $null
    $script:Annotations = [System.Collections.Generic.List[object]]::new()
    $script:Mode = 'Idle'
    $script:ActiveTool = 'Pointer'
    $script:ClosingOverlay = $false
    Write-DebugLog 'overlay closed'
    if (-not $script:Exiting) { Show-PendingNotice }
}

function Reset-ToIdle {
    Clear-PreviewCanvas
    $script:Drag = $null
    $script:Selection = $null
    $script:TextEdit = $null
    $script:Candidate = $null
    $script:ActiveTool = 'Pointer'
    $script:Mode = 'Idle'
    if ($script:Overlay) { try { $script:Overlay.ReleaseMouseCapture() } catch { } }
    $p = Get-CursorSnapPx
    Update-CandidateAtPx $p.X $p.Y
    Update-SelectionUi
    Update-ToolbarState
    Update-CursorAtPx $p.X $p.Y
}

function Finish-Selection {
    Clear-PreviewCanvas
    $script:Drag = $null
    $script:Mode = 'Selected'
    $script:ActiveTool = 'Pointer'
    $script:Candidate = $null
    $script:PreviewAnnotation = $null
    if ($script:Overlay) { try { $script:Overlay.ReleaseMouseCapture() } catch { } }
    Update-SelectionUi
    Update-ToolbarState
    $p = Get-CursorSnapPx
    Update-CursorAtPx $p.X $p.Y
    $sel = $script:Selection
    Write-DebugLog ("selection ready X={0} Y={1} W={2} H={3}" -f $sel.X, $sel.Y, $sel.W, $sel.H)
}

function Finish-DrawingAnnotation {
    param($Anno)
    Clear-PreviewCanvas
    $script:Drag = $null
    $script:Mode = 'Selected'
    $script:PreviewAnnotation = $null
    if ($script:Overlay) { try { $script:Overlay.ReleaseMouseCapture() } catch { } }
    if ($Anno) {
        $script:Annotations.Add($Anno)
        Rebuild-AnnotationLayer
        Write-DebugLog "annotation added type=$($Anno.Type) total=$($script:Annotations.Count)"
    }
    Update-SelectionUi
    Update-ToolbarState
    $p = Get-CursorSnapPx
    Update-CursorAtPx $p.X $p.Y
}

function Handle-OverlayMouseDown {
    param($E)
    if (-not $script:Overlay -or $script:ClosingOverlay) { return }
    $ui = $script:Ui
    $src = $E.OriginalSource
    if (Test-IsWithin $src $ui.Toolbar) {
        if ($script:TextEdit) { Commit-TextEditing $false }
        return
    }
    if ($script:TextEdit) {
        if (Test-IsWithin $src $script:TextEdit.Box) { return }
        Commit-TextEditing $false
    }
    $p = Get-CursorSnapPx
    $x = $p.X
    $y = $p.Y
    if ($script:Drag) { return }
    if ($script:Mode -in @('Moving', 'Resizing', 'Drawing')) { return }
    if ($script:Mode -eq 'Idle') {
        if ($E.ClickCount -ge 2) { return }
        $cand = $null
        if ($script:Candidate) {
            $cand = @{ X = [int]$script:Candidate.X; Y = [int]$script:Candidate.Y; W = [int]$script:Candidate.W; H = [int]$script:Candidate.H; Title = [string]$script:Candidate.Title }
        }
        $script:Drag = @{ Type = 'Select'; StartX = [int]$x; StartY = [int]$y; Active = $false; Candidate = $cand }
        try { [void]$script:Overlay.CaptureMouse() } catch { }
        return
    }
    if ($script:Mode -eq 'Selected' -and $script:Selection) {
        if (Test-PointInSelection $x $y) {
            if ($script:ActiveTool -eq 'Pointer') {
                if ($E.ClickCount -ge 2) { Complete-Copy; return }
                $h = Get-HandleAtPx $x $y
                if ($h) {
                    $script:Mode = 'Resizing'
                    $script:Drag = @{ Type = 'Resize'; Handle = $h; StartX = [int]$x; StartY = [int]$y; OrigSel = (Copy-Selection $script:Selection) }
                    $script:Overlay.Cursor = Get-CursorForHandle $h
                } else {
                    $script:Mode = 'Moving'
                    $script:Drag = @{ Type = 'Move'; StartX = [int]$x; StartY = [int]$y; OrigSel = (Copy-Selection $script:Selection) }
                    $script:Overlay.Cursor = [System.Windows.Input.Cursors]::SizeAll
                }
                try { [void]$script:Overlay.CaptureMouse() } catch { }
                Update-SelectionUi
                Update-ToolbarState
                return
            }
            if ($script:ActiveTool -eq 'Text') {
                Start-TextEditing $x $y
                return
            }
            if ($script:ActiveTool -in @('Rect', 'Ellipse', 'Arrow')) {
                $script:Mode = 'Drawing'
                $script:Drag = @{ Type = $script:ActiveTool; StartX = [int]$x; StartY = [int]$y; CurX = [int]$x; CurY = [int]$y }
                try { [void]$script:Overlay.CaptureMouse() } catch { }
                Update-ToolbarState
                Update-SelectionUi
                return
            }
            if ($script:ActiveTool -eq 'Brush') {
                $pts = [System.Collections.Generic.List[System.Windows.Point]]::new()
                $pts.Add([System.Windows.Point]::new([double]$x, [double]$y))
                $script:Mode = 'Drawing'
                $script:Drag = @{ Type = 'Brush'; Points = $pts; LastX = [int]$x; LastY = [int]$y }
                try { [void]$script:Overlay.CaptureMouse() } catch { }
                Clear-PreviewCanvas
                $previewAnno = @{ Type = 'Brush'; Points = $pts; Color = $script:CurrentColor; Thickness = 3.5 }
                $script:PreviewAnnotation = $previewAnno
                Add-AnnotationVisual $ui.PreviewCanvas $previewAnno $script:Scale 0.0 0.0
                Update-ToolbarState
                Update-SelectionUi
                return
            }
            if ($script:ActiveTool -eq 'Mosaic') {
                $mosaicSrc = Start-MosaicDragData $x $y
                $script:Mode = 'Drawing'
                $script:Drag = @{ Type = 'Mosaic'; StartX = [int]$x; StartY = [int]$y; CurX = [int]$x; CurY = [int]$y; MosaicSource = $mosaicSrc }
                try { [void]$script:Overlay.CaptureMouse() } catch { }
                Clear-PreviewCanvas
                Update-ToolbarState
                Update-SelectionUi
                return
            }
            return
        }
        # Clicking outside the current selection starts a fresh drag; it only replaces the selection once moved
        $script:Drag = @{ Type = 'NewSelect'; StartX = [int]$x; StartY = [int]$y; Active = $false; Candidate = (Find-CandidateAtPx $x $y) }
        try { [void]$script:Overlay.CaptureMouse() } catch { }
        return
    }
}

function Handle-OverlayMouseMove {
    param($E)
    if (-not $script:Overlay -or $script:ClosingOverlay) { return }
    if ($script:TextEdit) { return }
    $p = Get-CursorSnapPx
    $x = $p.X
    $y = $p.Y
    $drag = $script:Drag
    if (-not $drag) {
        if ($script:Mode -eq 'Idle') { Update-CandidateAtPx $x $y }
        if ($script:Mode -eq 'Idle' -or $script:Mode -eq 'Selected') { Update-CursorAtPx $x $y }
        return
    }
    $dtype = [string]$drag.Type
    switch ($dtype) {
        'Select' {
            $dx = $x - [int]$drag.StartX
            $dy = $y - [int]$drag.StartY
            if (-not $drag.Active) {
                if ([Math]::Abs($dx) -lt 4 -and [Math]::Abs($dy) -lt 4) { return }
                $drag.Active = $true
                $script:Mode = 'Selecting'
                $script:Selection = $null
                $script:Candidate = $null
                $script:Annotations = [System.Collections.Generic.List[object]]::new()
                $script:ActiveTool = 'Pointer'
                Clear-PreviewCanvas
                Update-ToolbarState
                Write-DebugLog 'selecting started'
            }
            $script:Selection = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            Update-SelectionUi
            if ($script:Overlay) { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::Cross }
        }
        'NewSelect' {
            $dx = $x - [int]$drag.StartX
            $dy = $y - [int]$drag.StartY
            if (-not $drag.Active) {
                if ([Math]::Abs($dx) -lt 4 -and [Math]::Abs($dy) -lt 4) { return }
                $drag.Active = $true
                $drag.Type = 'Select'
                $drag.Remove('Candidate')
                $script:Mode = 'Selecting'
                $script:Selection = $null
                $script:Candidate = $null
                $script:Annotations = [System.Collections.Generic.List[object]]::new()
                $script:ActiveTool = 'Pointer'
                Clear-PreviewCanvas
                Update-ToolbarState
                Write-DebugLog 'new selection started outside previous selection'
            }
            $script:Selection = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            Update-SelectionUi
            if ($script:Overlay) { $script:Overlay.Cursor = [System.Windows.Input.Cursors]::Cross }
        }
        'Move' {
            if (-not $script:Selection) { return }
            $d = Get-MoveDelta $drag.OrigSel ($x - [int]$drag.StartX) ($y - [int]$drag.StartY)
            $script:Selection = @{ X = [int]($drag.OrigSel.X + $d.Dx); Y = [int]($drag.OrigSel.Y + $d.Dy); W = [int]$drag.OrigSel.W; H = [int]$drag.OrigSel.H }
            Update-SelectionUi -MoveDx ([double]$d.Dx) -MoveDy ([double]$d.Dy)
        }
        'Resize' {
            $script:Selection = Get-ResizedSelection $drag.Handle $drag.OrigSel ($x - [int]$drag.StartX) ($y - [int]$drag.StartY)
            Update-SelectionUi
        }
        'Rect' {
            $r = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            Clear-PreviewCanvas
            if ($r.W -gt 0 -and $r.H -gt 0) {
                $pa = @{ Type = 'Rect'; X = $r.X; Y = $r.Y; W = $r.W; H = $r.H; Color = $script:CurrentColor; Thickness = 3.0 }
                Add-AnnotationVisual $script:Ui.PreviewCanvas $pa $script:Scale 0.0 0.0
            }
        }
        'Ellipse' {
            $r = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            Clear-PreviewCanvas
            if ($r.W -gt 0 -and $r.H -gt 0) {
                $pa = @{ Type = 'Ellipse'; X = $r.X; Y = $r.Y; W = $r.W; H = $r.H; Color = $script:CurrentColor; Thickness = 3.0 }
                Add-AnnotationVisual $script:Ui.PreviewCanvas $pa $script:Scale 0.0 0.0
            }
        }
        'Arrow' {
            Clear-PreviewCanvas
            $adx = [double]($x - [int]$drag.StartX)
            $ady = [double]($y - [int]$drag.StartY)
            if ([Math]::Sqrt($adx * $adx + $ady * $ady) -ge 2.0) {
                $pa = @{ Type = 'Arrow'; X1 = [int]$drag.StartX; Y1 = [int]$drag.StartY; X2 = [int]$x; Y2 = [int]$y; Color = $script:CurrentColor; Thickness = 3.0; HeadLength = 15.0; HeadWidth = 11.5 }
                Add-AnnotationVisual $script:Ui.PreviewCanvas $pa $script:Scale 0.0 0.0
            }
        }
        'Brush' {
            $bx = [double]$drag.LastX
            $by = [double]$drag.LastY
            $ddx = [double]$x - $bx
            $ddy = [double]$y - $by
            if ([Math]::Sqrt($ddx * $ddx + $ddy * $ddy) -ge 1.5) {
                $drag.Points.Add([System.Windows.Point]::new([double]$x, [double]$y))
                $drag.LastX = [int]$x
                $drag.LastY = [int]$y
                $s = $script:Scale
                if (-not $drag.ContainsKey('Polyline')) {
                    $pc = [System.Windows.Media.PointCollection]::new()
                    foreach ($pt in $drag.Points) { $pc.Add([System.Windows.Point]::new(($pt.X / $s), ($pt.Y / $s))) }
                    $pl = [System.Windows.Shapes.Polyline]::new()
                    $pl.Points = $pc
                    $pl.Stroke = Get-Brush $script:CurrentColor
                    $pl.StrokeThickness = 3.5 / $s
                    $pl.StrokeLineJoin = [System.Windows.Media.PenLineJoin]::Round
                    $pl.StrokeStartLineCap = [System.Windows.Media.PenLineCap]::Round
                    $pl.StrokeEndLineCap = [System.Windows.Media.PenLineCap]::Round
                    Clear-PreviewCanvas
                    [void]$script:Ui.PreviewCanvas.Children.Add($pl)
                    $drag.Polyline = $pl
                } else {
                    $drag.Polyline.Points.Add([System.Windows.Point]::new(([double]$x / $s), ([double]$y / $s)))
                }
            }
        }
        'Mosaic' {
            $r = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            Set-MosaicPreview $r
        }
    }
}

function Handle-OverlayMouseUp {
    param($E)
    if (-not $script:Overlay -or $script:ClosingOverlay) { return }
    if ($script:TextEdit) { return }
    $drag = $script:Drag
    if (-not $drag) {
        $p0 = Get-CursorSnapPx
        if ($script:Mode -in @('Idle', 'Selected')) { Update-CursorAtPx $p0.X $p0.Y }
        return
    }
    $p = Get-CursorSnapPx
    $x = $p.X
    $y = $p.Y
    $dtype = [string]$drag.Type
    switch ($dtype) {
        'Select' {
            $script:Drag = $null
            try { $script:Overlay.ReleaseMouseCapture() } catch { }
            if ($drag.Active) {
                $script:Selection = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
                if ($script:Selection.W -ge 5 -and $script:Selection.H -ge 5) {
                    Finish-Selection
                } else {
                    Reset-ToIdle
                }
            } else {
                if ($drag.Candidate) {
                    $script:Annotations = [System.Collections.Generic.List[object]]::new()
                    $script:Selection = Copy-Selection $drag.Candidate
                    Finish-Selection
                } else {
                    $script:Mode = 'Idle'
                    $script:Selection = $null
                    $script:Candidate = $null
                    Clear-PreviewCanvas
                    Update-CandidateAtPx $x $y
                    Update-SelectionUi
                    Update-ToolbarState
                    Update-CursorAtPx $x $y
                }
            }
        }
        'NewSelect' {
            $script:Drag = $null
            try { $script:Overlay.ReleaseMouseCapture() } catch { }
            if (-not $drag.Active) {
                if ($drag.Candidate -and $script:ActiveTool -eq 'Pointer') {
                    $script:Annotations = [System.Collections.Generic.List[object]]::new()
                    $script:Selection = Copy-Selection $drag.Candidate
                    Finish-Selection
                } else {
                    $script:Mode = 'Selected'
                    Update-SelectionUi
                    Update-ToolbarState
                    Update-CursorAtPx $x $y
                }
            }
        }
        'Move' {
            $d = Get-MoveDelta $drag.OrigSel ($x - [int]$drag.StartX) ($y - [int]$drag.StartY)
            $script:Drag = $null
            $script:Mode = 'Selected'
            if ($d.Dx -ne 0 -or $d.Dy -ne 0) {
                $script:Selection = @{ X = [int]($drag.OrigSel.X + $d.Dx); Y = [int]($drag.OrigSel.Y + $d.Dy); W = [int]$drag.OrigSel.W; H = [int]$drag.OrigSel.H }
                $moved = [System.Collections.Generic.List[object]]::new()
                foreach ($a in $script:Annotations) { $moved.Add((Copy-ShiftedAnnotation $a $d.Dx $d.Dy)) }
                $script:Annotations = $moved
                Rebuild-AnnotationLayer
                Write-DebugLog "selection moved dx=$($d.Dx) dy=$($d.Dy) -> $($script:Selection.X),$($script:Selection.Y)"
            } else {
                $script:Selection = Copy-Selection $drag.OrigSel
            }
            try { $script:Overlay.ReleaseMouseCapture() } catch { }
            Update-SelectionUi
            Update-ToolbarState
            Update-CursorAtPx $x $y
        }
        'Resize' {
            $script:Selection = Get-ResizedSelection $drag.Handle $drag.OrigSel ($x - [int]$drag.StartX) ($y - [int]$drag.StartY)
            $script:Drag = $null
            $script:Mode = 'Selected'
            try { $script:Overlay.ReleaseMouseCapture() } catch { }
            Update-SelectionUi
            Update-ToolbarState
            Update-CursorAtPx $x $y
            Write-DebugLog ("resized via {0} -> {1},{2} {3}x{4}" -f $drag.Handle, $script:Selection.X, $script:Selection.Y, $script:Selection.W, $script:Selection.H)
        }
        'Rect' {
            $r = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            $anno = $null
            if ($r.W -ge 3 -and $r.H -ge 3) {
                $anno = @{ Type = 'Rect'; X = $r.X; Y = $r.Y; W = $r.W; H = $r.H; Color = $script:CurrentColor; Thickness = 3.0 }
            }
            Finish-DrawingAnnotation $anno
        }
        'Ellipse' {
            $r = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            $anno = $null
            if ($r.W -ge 3 -and $r.H -ge 3) {
                $anno = @{ Type = 'Ellipse'; X = $r.X; Y = $r.Y; W = $r.W; H = $r.H; Color = $script:CurrentColor; Thickness = 3.0 }
            }
            Finish-DrawingAnnotation $anno
        }
        'Arrow' {
            $adx = [double]($x - [int]$drag.StartX)
            $ady = [double]($y - [int]$drag.StartY)
            $anno = $null
            if ([Math]::Sqrt($adx * $adx + $ady * $ady) -ge 6.0) {
                $anno = @{ Type = 'Arrow'; X1 = [int]$drag.StartX; Y1 = [int]$drag.StartY; X2 = [int]$x; Y2 = [int]$y; Color = $script:CurrentColor; Thickness = 3.0; HeadLength = 15.0; HeadWidth = 11.5 }
            }
            Finish-DrawingAnnotation $anno
        }
        'Brush' {
            $pts = $drag.Points
            $total = 0.0
            for ($i = 1; $i -lt $pts.Count; $i++) {
                $ddx = $pts[$i].X - $pts[$i - 1].X
                $ddy = $pts[$i].Y - $pts[$i - 1].Y
                $total += [Math]::Sqrt($ddx * $ddx + $ddy * $ddy)
            }
            $anno = $null
            if ($pts.Count -ge 2 -and $total -ge 5.0) {
                $anno = @{ Type = 'Brush'; Points = $pts; Color = $script:CurrentColor; Thickness = 3.5 }
            }
            Finish-DrawingAnnotation $anno
        }
        'Mosaic' {
            $r = Get-RectFromPoints $drag.StartX $drag.StartY $x $y
            $sel = $script:Selection
            $anno = $null
            if ($sel -and $r.W -ge 4 -and $r.H -ge 4 -and $drag.MosaicSource) {
                $relX = [int][Math]::Max(0, $r.X - $sel.X)
                $relY = [int][Math]::Max(0, $r.Y - $sel.Y)
                $relW = [int][Math]::Min([int]$sel.W - $relX, [int]$r.W)
                $relH = [int][Math]::Min([int]$sel.H - $relY, [int]$r.H)
                if ($relW -ge 1 -and $relH -ge 1) {
                    $crop = [System.Windows.Media.Imaging.CroppedBitmap]::new($drag.MosaicSource, [System.Windows.Int32Rect]::new($relX, $relY, $relW, $relH))
                    $crop.Freeze()
                    $anno = @{ Type = 'Mosaic'; X = [int]($sel.X + $relX); Y = [int]($sel.Y + $relY); W = [int]$relW; H = [int]$relH; Image = $crop }
                }
            }
            Finish-DrawingAnnotation $anno
        }
    }
}

function Handle-OverlayLostCapture {
    if (-not $script:Overlay -or $script:ClosingOverlay) { return }
    if (-not $script:Drag) { return }
    $drag = $script:Drag
    $dtype = [string]$drag.Type
    if ($dtype -eq 'NewSelect') {
        $script:Drag = $null
        $script:Mode = 'Selected'
        Update-SelectionUi
        Update-ToolbarState
        return
    }
    if ($dtype -eq 'Select') {
        if ($drag.Active) {
            Reset-ToIdle
        } else {
            $script:Drag = $null
            $script:Mode = 'Idle'
            $p = Get-CursorSnapPx
            Update-CandidateAtPx $p.X $p.Y
            Update-SelectionUi
            Update-ToolbarState
            Update-CursorAtPx $p.X $p.Y
        }
        return
    }
    if ($dtype -eq 'Move' -or $dtype -eq 'Resize') {
        $script:Drag = $null
        $script:Selection = Copy-Selection $drag.OrigSel
        $script:Mode = 'Selected'
        Clear-PreviewCanvas
        Update-SelectionUi
        Update-ToolbarState
        $p = Get-CursorSnapPx
        Update-CursorAtPx $p.X $p.Y
        return
    }
    # Drawing tools are canceled when capture is lost
    $script:Drag = $null
    $script:Mode = 'Selected'
    $script:PreviewAnnotation = $null
    Clear-PreviewCanvas
    Update-SelectionUi
    Update-ToolbarState
    $p = Get-CursorSnapPx
    Update-CursorAtPx $p.X $p.Y
}

function Handle-OverlayKey {
    param($E)
    if (-not $script:Overlay -or $script:ClosingOverlay) { return }
    $key = $E.Key
    $mods = [System.Windows.Input.Keyboard]::Modifiers
    $ctrl = (($mods -band [System.Windows.Input.ModifierKeys]::Control) -ne 0)
    $shift = (($mods -band [System.Windows.Input.ModifierKeys]::Shift) -ne 0)
    $alt = (($mods -band [System.Windows.Input.ModifierKeys]::Alt) -ne 0)

    if ($script:TextEdit) {
        if ($key -eq [System.Windows.Input.Key]::Escape) {
            $E.Handled = $true
            Commit-TextEditing $true
            return
        }
        if (($key -eq [System.Windows.Input.Key]::Return -or $key -eq [System.Windows.Input.Key]::Enter) -and -not $shift) {
            $E.Handled = $true
            Commit-TextEditing $false
            return
        }
        return
    }

    if ($key -eq [System.Windows.Input.Key]::Escape) {
        $E.Handled = $true
        if ($script:Drag) {
            $dtype = [string]$script:Drag.Type
            if ($dtype -eq 'Move' -or $dtype -eq 'Resize') {
                $orig = $script:Drag.OrigSel
                $script:Drag = $null
                $script:Mode = 'Selected'
                $script:Selection = Copy-Selection $orig
                try { $script:Overlay.ReleaseMouseCapture() } catch { }
                Update-SelectionUi
                Update-ToolbarState
                $p = Get-CursorSnapPx
                Update-CursorAtPx $p.X $p.Y
                return
            }
            if ($dtype -eq 'Select' -or $dtype -eq 'NewSelect') {
                Reset-ToIdle
                return
            }
            if ($script:Mode -eq 'Drawing') {
                Clear-PreviewCanvas
                $script:Drag = $null
                $script:Mode = 'Selected'
                $script:PreviewAnnotation = $null
                try { $script:Overlay.ReleaseMouseCapture() } catch { }
                Update-SelectionUi
                Update-ToolbarState
                $p = Get-CursorSnapPx
                Update-CursorAtPx $p.X $p.Y
                return
            }
        }
        Close-Overlay
        return
    }

    if ($script:Drag) { return }

    if ($ctrl -and -not $alt) {
        $k = $key.ToString()
        if ($k -eq 'Z') { $E.Handled = $true; Undo-LastAnnotation; return }
        if ($k -eq 'S') { $E.Handled = $true; Complete-Save; return }
        if ($k -eq 'C') { $E.Handled = $true; Complete-Copy; return }
        if ($k -eq 'P') { $E.Handled = $true; Complete-Pin; return }
        return
    }
    if ($alt) { return }

    $name = $key.ToString()
    if ($name -eq 'Return' -or $name -eq 'Enter') {
        if ($script:Selection -and $script:Mode -eq 'Selected') {
            $E.Handled = $true
            Complete-Copy
        }
        return
    }
    $map = @{ 'V' = 'Pointer'; 'R' = 'Rect'; 'E' = 'Ellipse'; 'A' = 'Arrow'; 'B' = 'Brush'; 'M' = 'Mosaic'; 'T' = 'Text' }
    if ($map.ContainsKey($name)) {
        if ($script:Selection -and $script:Mode -eq 'Selected') {
            $E.Handled = $true
            Set-ActiveTool $map[$name]
        }
    }
}

function Handle-OverlayRightClick {
    param($E)
    if (-not $script:Overlay -or $script:ClosingOverlay) { return }
    $src = $E.OriginalSource
    if ($script:TextEdit -and (Test-IsWithin $src $script:TextEdit.Box)) { return }
    if (Test-IsWithin $src $script:Ui.Toolbar) { return }
    $E.Handled = $true
    Close-Overlay
}

# ---------------------------------------------------------------------------
# Clipboard, save, pin flows
# ---------------------------------------------------------------------------
function Copy-BitmapToClipboard {
    param($Bitmap)
    for ($i = 0; $i -lt 10; $i++) {
        try {
            [System.Windows.Clipboard]::SetImage($Bitmap)
            Start-Sleep -Milliseconds 45
            if ([System.Windows.Clipboard]::ContainsImage()) { return $true }
        } catch {
            Start-Sleep -Milliseconds 70
        }
    }
    return $false
}

function Complete-Copy {
    if ($script:TextEdit) { Commit-TextEditing $false }
    if (-not $script:Overlay -or -not $script:Selection -or $script:Mode -ne 'Selected') { return }
    if ($script:Drag) { return }
    $sel = Copy-Selection $script:Selection
    try {
        $bmp = Render-FinalBitmap $sel $script:Annotations
        $ok = Copy-BitmapToClipboard $bmp
        if (-not $ok) {
            Write-WeShotLog 'CompleteCopy' 'Clipboard.SetImage failed after retries.'
            [void][System.Windows.MessageBox]::Show($script:Overlay, '复制到剪贴板失败，请关闭占用剪贴板的程序后重试。', '微截', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
            return
        }
        Write-DebugLog ("copied {0}x{1}" -f $sel.W, $sel.H)
        Close-Overlay
    } catch {
        Write-WeShotLog 'CompleteCopy' $_
        try { [void][System.Windows.MessageBox]::Show($script:Overlay, "复制失败：$($_.Exception.Message)", '微截', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) } catch { }
    }
}

function Show-SaveDialogForBitmap {
    param($Bitmap, $OwnerWindow)
    $dir = Ensure-SaveDirectory
    $dlg = [Microsoft.Win32.SaveFileDialog]::new()
    $dlg.Title = '保存截图'
    $dlg.Filter = 'PNG 图片 (*.png)|*.png|JPEG 图片 (*.jpg;*.jpeg)|*.jpg;*.jpeg'
    $dlg.AddExtension = $true
    $dlg.DefaultExt = '.png'
    $dlg.OverwritePrompt = $true
    $dlg.InitialDirectory = $dir
    $dlg.FileName = '微截_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.png'
    $prevTop = $false
    if ($OwnerWindow) {
        try { $prevTop = $OwnerWindow.Topmost; $OwnerWindow.Topmost = $false } catch { }
    }
    try {
        $res = $dlg.ShowDialog($OwnerWindow)
    } finally {
        if ($OwnerWindow) { try { $OwnerWindow.Topmost = $prevTop } catch { } }
    }
    if ($res -eq $true) { return $dlg.FileName }
    return $null
}

function Save-BitmapSourceToFile {
    param($Bitmap, [string]$Path)
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($ext -eq '.jpg' -or $ext -eq '.jpeg') {
        $enc = [System.Windows.Media.Imaging.JpegBitmapEncoder]::new()
        $enc.QualityLevel = 92
    } else {
        $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    }
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($Bitmap))
    $ms = [System.IO.MemoryStream]::new()
    try {
        $enc.Save($ms)
        $dir = [System.IO.Path]::GetDirectoryName($Path)
        if ($dir -and -not [System.IO.Directory]::Exists($dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
        [System.IO.File]::WriteAllBytes($Path, $ms.ToArray())
    } finally { $ms.Dispose() }
}

function Complete-Save {
    if ($script:TextEdit) { Commit-TextEditing $false }
    if (-not $script:Overlay -or -not $script:Selection -or $script:Mode -ne 'Selected') { return }
    if ($script:Drag) { return }
    $sel = Copy-Selection $script:Selection
    try {
        $bmp = Render-FinalBitmap $sel $script:Annotations
        $path = Show-SaveDialogForBitmap $bmp $script:Overlay
        if ($script:Overlay -and $script:OverlayHandle -ne [IntPtr]::Zero) {
            try { [void][Native]::ForceForeground($script:OverlayHandle) } catch { }
        }
        if (-not $path) { return }
        Save-BitmapSourceToFile $bmp $path
        Update-LastSaveDirectory $path
        Write-DebugLog "saved $path"
        Close-Overlay
        Show-Balloon '截图已保存' ('已保存为 ' + [System.IO.Path]::GetFileName($path)) ([System.Windows.Forms.ToolTipIcon]::Info) 2400
    } catch {
        Write-WeShotLog 'CompleteSave' $_
        try { [void][System.Windows.MessageBox]::Show($script:Overlay, "保存失败：$($_.Exception.Message)", '微截', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) } catch { }
    }
}

function Complete-Pin {
    if ($script:TextEdit) { Commit-TextEditing $false }
    if (-not $script:Overlay -or -not $script:Selection -or $script:Mode -ne 'Selected') { return }
    if ($script:Drag) { return }
    $sel = Copy-Selection $script:Selection
    try {
        $bmp = Render-FinalBitmap $sel $script:Annotations
        [void](Copy-BitmapToClipboard $bmp)
        $vsLeft = $script:VsLeft
        $vsTop = $script:VsTop
        Close-Overlay
        Show-PinnedWindow $bmp $sel $vsLeft $vsTop
    } catch {
        Write-WeShotLog 'CompletePin' $_
        try { [void][System.Windows.MessageBox]::Show($script:Overlay, "钉图失败：$($_.Exception.Message)", '微截', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) } catch { }
    }
}

function New-PinContextMenu {
    param($Record)

    $cm = [System.Windows.Controls.ContextMenu]::new()
    $cm.Background = Get-Brush '#F51E2024'
    $cm.Foreground = [System.Windows.Media.Brushes]::White
    $cm.BorderBrush = Get-Brush '#26FFFFFF'
    $cm.BorderThickness = [System.Windows.Thickness]::new(1)
    $cm.HasDropShadow = $true

    $miCopy = [System.Windows.Controls.MenuItem]::new()
    $miCopy.Header = '复制图片'
    $miCopy.Tag = $Record
    $miCopy.Add_Click({
        param($s, $e)
        try {
            $rec = $s.Tag
            if ($rec -and $rec.Bitmap) {
                if (Copy-BitmapToClipboard $rec.Bitmap) { Write-DebugLog 'pin copied' }
            }
        } catch { Write-WeShotLog 'PinCopy' $_ }
    })
    [void]$cm.Items.Add($miCopy)

    $miSave = [System.Windows.Controls.MenuItem]::new()
    $miSave.Header = '另存为...'
    $miSave.Tag = $Record
    $miSave.Add_Click({
        param($s, $e)
        try { Save-PinnedBitmap $s.Tag } catch { Write-WeShotLog 'PinSaveClick' $_ }
    })
    [void]$cm.Items.Add($miSave)

    $miTop = [System.Windows.Controls.MenuItem]::new()
    $miTop.Header = '总在最前'
    $miTop.IsCheckable = $true
    $miTop.IsChecked = $true
    if ($Record.Window) { $miTop.IsChecked = [bool]$Record.Window.Topmost }
    $miTop.Tag = $Record
    $miTop.Add_Click({
        param($s, $e)
        try {
            $rec = $s.Tag
            if ($rec -and $rec.Window) { $rec.Window.Topmost = [bool]$s.IsChecked }
        } catch { Write-WeShotLog 'PinTopmost' $_ }
    })
    [void]$cm.Items.Add($miTop)

    [void]$cm.Items.Add([System.Windows.Controls.Separator]::new())

    $miClose = [System.Windows.Controls.MenuItem]::new()
    $miClose.Header = '关闭'
    $miClose.Tag = $Record
    $miClose.Add_Click({
        param($s, $e)
        try {
            $rec = $s.Tag
            if ($rec -and $rec.Window) { $rec.Window.Close() }
        } catch { Write-WeShotLog 'PinClose' $_ }
    })
    [void]$cm.Items.Add($miClose)

    return $cm
}

function Save-PinnedBitmap {
    param($Record)
    if (-not $Record -or -not $Record.Bitmap -or -not $Record.Window) { return }
    try {
        $path = Show-SaveDialogForBitmap $Record.Bitmap $Record.Window
        if ($Record.Window) { try { [void]$Record.Window.Focus() } catch { } }
        if (-not $path) { return }
        Save-BitmapSourceToFile $Record.Bitmap $path
        Update-LastSaveDirectory $path
        Write-DebugLog "pin saved $path"
        Show-Balloon '钉图已保存' ('已保存为 ' + [System.IO.Path]::GetFileName($path)) ([System.Windows.Forms.ToolTipIcon]::Info) 2400
    } catch {
        Write-WeShotLog 'PinSave' $_
        try { [void][System.Windows.MessageBox]::Show($Record.Window, "保存失败：$($_.Exception.Message)", '微截', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning) } catch { }
    }
}

function Show-PinnedWindow {
    param($Bitmap, $Sel, [int]$VsLeft, [int]$VsTop)
    $s = $script:Scale
    $rec = @{ Bitmap = $Bitmap; Window = $null; Width = [double]$Sel.W / $s; Height = [double]$Sel.H / $s; SelX = [int]$Sel.X; SelY = [int]$Sel.Y }
    $margin = 12.0

    $win = [System.Windows.Window]::new()
    $win.Title = '微截钉图'
    $win.WindowStyle = [System.Windows.WindowStyle]::None
    $win.ResizeMode = [System.Windows.ResizeMode]::NoResize
    $win.AllowsTransparency = $true
    $win.Background = [System.Windows.Media.Brushes]::Transparent
    $win.Topmost = $true
    $win.ShowInTaskbar = $false
    $win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
    $win.SizeToContent = [System.Windows.SizeToContent]::WidthAndHeight

    $frame = [System.Windows.Controls.Border]::new()
    $frame.Margin = [System.Windows.Thickness]::new($margin)
    $frame.Background = [System.Windows.Media.Brushes]::White
    $frame.BorderBrush = Get-Brush '#3A000000'
    $frame.BorderThickness = [System.Windows.Thickness]::new(1)
    $frame.CornerRadius = [System.Windows.CornerRadius]::new(3)
    $frame.Cursor = [System.Windows.Input.Cursors]::SizeAll
    $frame.SnapsToDevicePixels = $true
    $fx = [System.Windows.Media.Effects.DropShadowEffect]::new()
    $fx.Color = [System.Windows.Media.Colors]::Black
    $fx.BlurRadius = 18.0
    $fx.ShadowDepth = 4.0
    $fx.Direction = 270.0
    $fx.Opacity = 0.38
    $frame.Effect = $fx

    $img = [System.Windows.Controls.Image]::new()
    $img.Source = $Bitmap
    $img.Width = $rec.Width
    $img.Height = $rec.Height
    $img.Stretch = [System.Windows.Media.Stretch]::Fill
    $img.SnapsToDevicePixels = $true
    $frame.Child = $img
    $win.Content = $frame

    $rec.Window = $win
    $win.Tag = $rec
    $frame.Tag = $win
    $win.ContextMenu = New-PinContextMenu $rec
    $win.Left = (($VsLeft + $rec.SelX) / $s) - ($margin + 1.0)
    $win.Top = (($VsTop + $rec.SelY) / $s) - ($margin + 1.0)

    $frame.Add_MouseLeftButtonDown({
        param($s2, $e)
        try {
            $w = $s2.Tag
            if (-not $w) { return }
            if ($e.ClickCount -ge 2) { $w.Close(); return }
            if ($e.ButtonState -eq [System.Windows.Input.MouseButtonState]::Pressed) {
                try { $w.DragMove() } catch { }
            }
        } catch { Write-WeShotLog 'PinDrag' $_ }
    })
    $win.Add_PreviewKeyDown({
        param($s2, $e)
        try {
            $rec2 = $s2.Tag
            if (-not $rec2) { return }
            if ($e.Key -eq [System.Windows.Input.Key]::Escape) {
                $e.Handled = $true
                if ($rec2.Window) { $rec2.Window.Close() }
                return
            }
            $mods = [System.Windows.Input.Keyboard]::Modifiers
            if ((($mods -band [System.Windows.Input.ModifierKeys]::Control) -ne 0) -and ($e.Key.ToString() -eq 'C')) {
                $e.Handled = $true
                if ($rec2.Bitmap) { [void](Copy-BitmapToClipboard $rec2.Bitmap) }
            }
        } catch { Write-WeShotLog 'PinKey' $_ }
    })
    $win.Add_Closed({
        param($s2, $e)
        try {
            $rec2 = $s2.Tag
            if ($rec2) {
                [void]$script:PinnedWindows.Remove($rec2)
                $rec2.Window = $null
            }
            Write-DebugLog 'pin closed'
        } catch { }
    })

    $script:PinnedWindows.Add($rec)
    $win.Show()
    Write-DebugLog ("pin shown left={0:N1} top={1:N1} size={2}x{3}" -f $win.Left, $win.Top, $rec.Width, $rec.Height)
}

# ---------------------------------------------------------------------------
# Timers and application lifecycle
# ---------------------------------------------------------------------------
function Request-Capture {
    param([int]$DelayMs = 60)
    if ($script:Overlay) {
        if ($script:OverlayHandle -ne [IntPtr]::Zero) {
            try { [void][Native]::ForceForeground($script:OverlayHandle) } catch { }
        }
        return
    }
    if (-not $script:CaptureTimer) {
        $t = [System.Windows.Threading.DispatcherTimer]::new()
        $t.Add_Tick({
            try {
                $script:CaptureTimer.Stop()
                Open-CaptureOverlay
            } catch { Write-WeShotLog 'CaptureTick' $_ }
        })
        $script:CaptureTimer = $t
    }
    $script:CaptureTimer.Stop()
    $script:CaptureTimer.Interval = [TimeSpan]::FromMilliseconds([Math]::Max(1, $DelayMs))
    $script:CaptureTimer.Start()
}

function Exit-WeShot {
    if ($script:Exiting) { return }
    $script:Exiting = $true
    Write-DebugLog 'exit requested'
    try {
        if ($script:Overlay) {
            $script:ClosingOverlay = $true
            $script:Overlay.Close()
        }
    } catch { }
    if ($script:PinnedWindows.Count -gt 0) {
        foreach ($p in @($script:PinnedWindows)) {
            try { if ($p.Window) { $p.Window.Close() } } catch { }
        }
        $script:PinnedWindows.Clear()
    }
    foreach ($t in @($script:CaptureTimer, $script:ActivationTimer, $script:NoticeTimer)) {
        if ($t) { try { $t.Stop() } catch { } }
    }
    if ($script:HotkeySink) { try { $script:HotkeySink.Dispose() } catch { }; $script:HotkeySink = $null }
    if ($script:Tray) {
        try { $script:Tray.Visible = $false } catch { }
        try { $script:Tray.Dispose() } catch { }
        $script:Tray = $null
    }
    if ($script:TrayIconInfo -and $script:TrayIconInfo.Handle -ne [IntPtr]::Zero) {
        try { [void][Native]::DestroyIcon($script:TrayIconInfo.Handle) } catch { }
        $script:TrayIconInfo = $null
    }
    if ($script:ActivationEvent) { try { $script:ActivationEvent.Dispose() } catch { }; $script:ActivationEvent = $null }
    if ($script:App) { try { $script:App.Shutdown() } catch { } }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
$createdNew = $false
$entryMutex = $null
try {
    $entryMutex = [System.Threading.Mutex]::new($true, 'Local\WeShot.SingleInstance.v1', [ref]$createdNew)
} catch {
    Write-WeShotLog 'Mutex' $_
    $entryMutex = $null
    $createdNew = $true
}

if (-not $createdNew) {
    Write-DebugLog 'another instance is running; signaling activation'
    try {
        if ($entryMutex) { $entryMutex.Dispose() }
        $existingEvent = $null
        for ($i = 0; $i -lt 25 -and -not $existingEvent; $i++) {
            try { $existingEvent = [System.Threading.EventWaitHandle]::OpenExisting('Local\WeShot.Activate.v1') }
            catch { Start-Sleep -Milliseconds 80 }
        }
        if ($existingEvent) {
            [void]$existingEvent.Set()
            $existingEvent.Dispose()
        }
    } catch { Write-WeShotLog 'ActivateExisting' $_ }
    exit 0
}

$script:InstanceMutex = $entryMutex
$fatal = $null
try {
    $script:ActivationEvent = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::AutoReset, 'Local\WeShot.Activate.v1')
    Import-WeShotSettings
    Initialize-Tray
    Initialize-Hotkey

    $script:App = [System.Windows.Application]::new()
    $script:App.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown

    $script:ActivationTimer = [System.Windows.Threading.DispatcherTimer]::new()
    $script:ActivationTimer.Interval = [TimeSpan]::FromMilliseconds(250)
    $script:ActivationTimer.Add_Tick({
        try {
            if ($script:ActivationEvent -and $script:ActivationEvent.WaitOne(0)) {
                if ($script:Overlay) {
                    if ($script:OverlayHandle -ne [IntPtr]::Zero) { [void][Native]::ForceForeground($script:OverlayHandle) }
                } else {
                    Request-Capture 30
                }
            }
        } catch { Write-WeShotLog 'ActivationTick' $_ }
    })
    $script:ActivationTimer.Start()

    if (-not $Background) {
        Request-Capture 380
    } elseif ($script:PendingNotice) {
        $nt = [System.Windows.Threading.DispatcherTimer]::new()
        $nt.Interval = [TimeSpan]::FromMilliseconds(900)
        $nt.Add_Tick({
            try {
                $script:NoticeTimer.Stop()
                Show-PendingNotice
            } catch { }
        })
        $script:NoticeTimer = $nt
        $nt.Start()
    }

    Write-DebugLog ("started pid=$PID background=$Background hotkey=$($script:HotkeyLabel) registered=$($script:HotkeyRegistered)")
    [void]$script:App.Run()
} catch {
    $fatal = $_
    Write-WeShotLog 'Fatal' $_
    try {
        [void][System.Windows.Forms.MessageBox]::Show("微截遇到错误并退出：`r`n$($_.Exception.Message)`r`n`r`n日志：$($script:LogPath)", '微截', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    } catch { }
} finally {
    try {
        if ($script:Overlay) {
            $script:ClosingOverlay = $true
            $script:Overlay.Close()
        }
    } catch { }
    if ($script:HotkeySink) { try { $script:HotkeySink.Dispose() } catch { }; $script:HotkeySink = $null }
    if ($script:Tray) {
        try { $script:Tray.Visible = $false } catch { }
        try { $script:Tray.Dispose() } catch { }
        $script:Tray = $null
    }
    if ($script:TrayIconInfo -and $script:TrayIconInfo.Handle -ne [IntPtr]::Zero) {
        try { [void][Native]::DestroyIcon($script:TrayIconInfo.Handle) } catch { }
        $script:TrayIconInfo = $null
    }
    if ($script:ActivationEvent) { try { $script:ActivationEvent.Dispose() } catch { }; $script:ActivationEvent = $null }
    if ($script:InstanceMutex) {
        try { $script:InstanceMutex.ReleaseMutex() } catch { }
        try { $script:InstanceMutex.Dispose() } catch { }
        $script:InstanceMutex = $null
    }
    Write-DebugLog 'stopped'
}
if ($fatal) { exit 1 }
