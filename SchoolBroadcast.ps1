# 國民中學自動廣播系統 (Windows 版，Win7 相容寫法)
# 功能：即時語音廣播（女生／男生／手動選電腦語音）、預約廣播、播放聲音檔。
# 不需安裝。用 Start-SchoolBroadcast.bat 啟動即可。
# 設定存在同資料夾 settings.json；若該資料夾不能寫入，改存到 %APPDATA%\SchoolBroadcast\settings.json

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Web.Extensions
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class SchoolBroadcastNative {
    [DllImport("winmm.dll", CharSet = CharSet.Auto)]
    public static extern int mciSendString(string command, StringBuilder buffer, int bufferSize, IntPtr hwndCallback);
    [DllImport("kernel32.dll")]
    public static extern uint SetThreadExecutionState(uint esFlags);
}
"@

Add-Type @"
using System;
using System.Collections.Generic;
using System.Text;

// Minimal QR encoder: byte mode, error correction level M, versions 1-10, fixed mask 0.
// Returns rows of '1' (dark) / '0' (light), without quiet zone.
public static class QrCodeGen
{
    // version: totalCodewords, ecPerBlock, group1Blocks, group1DataCw, group2Blocks, group2DataCw
    static readonly int[,] Table = new int[,]
    {
        {0,0,0,0,0,0},
        {26,10,1,16,0,0},
        {44,16,1,28,0,0},
        {70,26,1,44,0,0},
        {100,18,2,32,0,0},
        {134,24,2,43,0,0},
        {172,16,4,27,0,0},
        {196,18,4,31,0,0},
        {242,22,2,38,2,39},
        {292,22,3,36,2,37},
        {346,26,4,43,1,44},
    };
    static readonly int[][] Align = new int[][]
    {
        new int[]{}, new int[]{}, new int[]{6,18}, new int[]{6,22}, new int[]{6,26},
        new int[]{6,30}, new int[]{6,34}, new int[]{6,22,38}, new int[]{6,24,42},
        new int[]{6,26,46}, new int[]{6,28,50},
    };
    static readonly int[] RemainderBits = new int[]{0,0,7,7,7,7,7,0,0,0,0};

    static int[] GfExp = new int[512];
    static int[] GfLog = new int[256];
    static QrCodeGen()
    {
        int x = 1;
        for (int i = 0; i < 255; i++) { GfExp[i] = x; GfLog[x] = i; x <<= 1; if ((x & 0x100) != 0) x ^= 0x11D; }
        for (int i = 255; i < 512; i++) GfExp[i] = GfExp[i - 255];
    }
    static int GfMul(int a, int b) { return (a == 0 || b == 0) ? 0 : GfExp[GfLog[a] + GfLog[b]]; }

    static byte[] RsCompute(byte[] data, int ecLen)
    {
        int[] gen = new int[ecLen];
        gen[ecLen - 1] = 1;
        int root = 1;
        for (int i = 0; i < ecLen; i++)
        {
            for (int j = 0; j < gen.Length; j++)
            {
                gen[j] = GfMul(gen[j], root);
                if (j + 1 < gen.Length) gen[j] ^= gen[j + 1];
            }
            root = GfMul(root, 0x02);
        }
        byte[] result = new byte[ecLen];
        foreach (byte b in data)
        {
            int factor = b ^ result[0];
            Array.Copy(result, 1, result, 0, result.Length - 1);
            result[result.Length - 1] = 0;
            for (int i = 0; i < result.Length; i++) result[i] ^= (byte)GfMul(gen[i], factor);
        }
        return result;
    }

    public static string[] Encode(string text)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(text);
        int version = 0, dataCw = 0;
        for (int v = 1; v <= 10; v++)
        {
            int dc = Table[v,2]*Table[v,3] + Table[v,4]*Table[v,5];
            int lenBits = (v <= 9) ? 8 : 16;
            if (4 + lenBits + bytes.Length * 8 <= dc * 8) { version = v; dataCw = dc; break; }
        }
        if (version == 0) throw new ArgumentException("Text too long for QR");
        // bit stream
        List<bool> bits = new List<bool>();
        Action<int,int> append = delegate(int val, int len)
        {
            for (int i = len - 1; i >= 0; i--) bits.Add(((val >> i) & 1) != 0);
        };
        append(0x4, 4);
        append(bytes.Length, version <= 9 ? 8 : 16);
        foreach (byte b in bytes) append(b, 8);
        int capacity = dataCw * 8;
        append(0, Math.Min(4, capacity - bits.Count));
        append(0, (8 - bits.Count % 8) % 8);
        for (int pad = 0xEC; bits.Count < capacity; pad ^= 0xEC ^ 0x11) append(pad, 8);
        byte[] data = new byte[dataCw];
        for (int i = 0; i < bits.Count; i++) if (bits[i]) data[i >> 3] |= (byte)(1 << (7 - (i & 7)));
        // blocks + interleave
        int ecLen = Table[version,1];
        List<byte[]> blocks = new List<byte[]>();
        List<byte[]> ecs = new List<byte[]>();
        int offset = 0;
        for (int g = 0; g < 2; g++)
        {
            int count = Table[version, 2 + g*2];
            int len = Table[version, 3 + g*2];
            for (int i = 0; i < count; i++)
            {
                byte[] blk = new byte[len];
                Array.Copy(data, offset, blk, 0, len);
                offset += len;
                blocks.Add(blk);
                ecs.Add(RsCompute(blk, ecLen));
            }
        }
        List<bool> finalBits = new List<bool>();
        int maxLen = 0;
        foreach (byte[] b in blocks) maxLen = Math.Max(maxLen, b.Length);
        for (int i = 0; i < maxLen; i++)
            foreach (byte[] b in blocks)
                if (i < b.Length) append2(finalBits, b[i]);
        for (int i = 0; i < ecLen; i++)
            foreach (byte[] e in ecs) append2(finalBits, e[i]);
        for (int i = 0; i < RemainderBits[version]; i++) finalBits.Add(false);
        return Draw(version, finalBits);
    }
    static void append2(List<bool> bits, int val)
    {
        for (int i = 7; i >= 0; i--) bits.Add(((val >> i) & 1) != 0);
    }

    static string[] Draw(int version, List<bool> data)
    {
        int size = version * 4 + 17;
        bool[,] mod = new bool[size, size];
        bool[,] func = new bool[size, size];
        Action<int,int,bool> set = delegate(int x, int y, bool dark)
        {
            if (0 <= x && x < size && 0 <= y && y < size) { mod[y,x] = dark; func[y,x] = true; }
        };
        // timing
        for (int i = 0; i < size; i++) { set(i, 6, i % 2 == 0); set(6, i, i % 2 == 0); }
        // finders
        int[][] corners = new int[][]{ new int[]{3,3}, new int[]{size-4,3}, new int[]{3,size-4} };
        foreach (int[] c in corners)
            for (int dy = -4; dy <= 4; dy++)
                for (int dx = -4; dx <= 4; dx++)
                {
                    int dist = Math.Max(Math.Abs(dx), Math.Abs(dy));
                    set(c[0]+dx, c[1]+dy, dist != 2 && dist != 4);
                }
        // alignment
        int[] align = Align[version];
        for (int i = 0; i < align.Length; i++)
            for (int j = 0; j < align.Length; j++)
            {
                if ((i == 0 && j == 0) || (i == 0 && j == align.Length-1) || (i == align.Length-1 && j == 0)) continue;
                for (int dy = -2; dy <= 2; dy++)
                    for (int dx = -2; dx <= 2; dx++)
                        set(align[j]+dx, align[i]+dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
            }
        // reserve format areas
        for (int i = 0; i < 9; i++) { if (!func[8,i]) set(i, 8, false); if (!func[i,8]) set(8, i, false); }
        for (int i = 0; i < 8; i++) { set(size-1-i, 8, false); set(8, size-1-i, false); }
        set(8, size-8, true); // dark module
        // version info
        if (version >= 7)
        {
            int rem = version;
            for (int i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
            int vbits = version << 12 | (rem & 0xFFF);
            for (int i = 0; i < 18; i++)
            {
                bool bit = ((vbits >> i) & 1) != 0;
                set(size-11 + i%3, i/3, bit);
                set(i/3, size-11 + i%3, bit);
            }
        }
        // data placement, mask 0: (x+y) even flips
        int idx = 0;
        for (int right = size - 1; right >= 1; right -= 2)
        {
            if (right == 6) right = 5;
            for (int vert = 0; vert < size; vert++)
            {
                for (int j = 0; j < 2; j++)
                {
                    int x = right - j;
                    bool upward = ((right + 1) & 2) == 0;
                    int y = upward ? size - 1 - vert : vert;
                    if (!func[y,x])
                    {
                        bool bit = idx < data.Count && data[idx++];
                        if ((x + y) % 2 == 0) bit = !bit;
                        mod[y,x] = bit;
                    }
                }
            }
        }
        // format info: EC level M = 00, mask 0
        int fmtData = 0; // (ecBits<<3)|mask = 0
        int frem = fmtData;
        for (int i = 0; i < 10; i++) frem = (frem << 1) ^ ((frem >> 9) * 0x537);
        int fmt = ((fmtData << 10) | (frem & 0x3FF)) ^ 0x5412;
        for (int i = 0; i <= 5; i++) mod[i,8] = ((fmt >> i) & 1) != 0;
        mod[7,8] = ((fmt >> 6) & 1) != 0;
        mod[8,8] = ((fmt >> 7) & 1) != 0;
        mod[8,7] = ((fmt >> 8) & 1) != 0;
        for (int i = 9; i < 15; i++) mod[8,14-i] = ((fmt >> i) & 1) != 0;
        for (int i = 0; i < 8; i++) mod[size-1-i,8] = ((fmt >> i) & 1) != 0;
        for (int i = 8; i < 15; i++) mod[8,size-15+i] = ((fmt >> i) & 1) != 0;
        mod[size-8,8] = true;
        string[] rows = new string[size];
        for (int y = 0; y < size; y++)
        {
            StringBuilder sb = new StringBuilder();
            for (int x = 0; x < size; x++) sb.Append(mod[y,x] ? '1' : '0');
            rows[y] = sb.ToString();
        }
        return rows;
    }
}

"@

$script:AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:SingleMutex = New-Object System.Threading.Mutex($false, 'SchoolBroadcastSingleInstance')
if (-not $script:SingleMutex.WaitOne(0)) {
    [System.Windows.Forms.MessageBox]::Show('國中自動廣播系統已經在執行了，請先結束舊的程式再開新的。', '國中自動廣播系統') | Out-Null
    return
}
$script:SoundDir = Join-Path $script:AppDir 'sounds'
$script:SettingsPath = Join-Path $script:AppDir 'settings.json'
$script:FallbackSettingsPath = Join-Path $env:APPDATA 'SchoolBroadcast\settings.json'
if (-not (Test-Path $script:SettingsPath) -and (Test-Path $script:FallbackSettingsPath)) {
    $script:SettingsPath = $script:FallbackSettingsPath
}
$script:ReallyExit = $false
$script:LogDir = Join-Path $script:AppDir 'logs'
$script:SelfTestMode = $false
$script:PendingApproval = $null
$script:PendingApprovalForm = $null
$script:LogLines = New-Object System.Collections.ArrayList
$script:FiredKeys = @{}
$script:AliasCounter = 0
$script:CurrentAudio = $null
$script:PendingAction = $null
$script:ChimePending = $false

function ConvertTo-Hashtable($InputObject) {
    if ($InputObject -is [System.Collections.IDictionary]) {
        $h = @{}
        foreach ($k in $InputObject.Keys) { $h[$k] = ConvertTo-Hashtable $InputObject[$k] }
        return $h
    }
    if (($InputObject -is [System.Collections.IEnumerable]) -and ($InputObject -isnot [string])) {
        $arr = @()
        foreach ($item in $InputObject) { $arr += ,(ConvertTo-Hashtable $item) }
        return $arr
    }
    return $InputObject
}

function Get-DefaultSettings {
    @{
        VoiceMode  = 'Female'
        ManualVoice = ''
        Speed      = 0
        Volume     = 85
        Repeat     = 1
        Chime      = $true
        CloseToTray = $true
        PauseDate  = ''
        RemoteEnabled = $false
        RemotePin  = ''
        RemoteDevices = @()
        Schedules  = @()
    }
}

function Load-Settings {
    $s = Get-DefaultSettings
    if (Test-Path $script:SettingsPath) {
        try {
            $raw = [System.IO.File]::ReadAllText($script:SettingsPath, [System.Text.Encoding]::UTF8)
            $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $j = ConvertTo-Hashtable ($serializer.DeserializeObject($raw))
            if ($null -ne $j.VoiceMode)   { $s.VoiceMode = [string]$j.VoiceMode }
            if ($null -ne $j.ManualVoice) { $s.ManualVoice = [string]$j.ManualVoice }
            if ($null -ne $j.Speed)       { $s.Speed = [int]$j.Speed }
            if ($null -ne $j.Volume)      { $s.Volume = [int]$j.Volume }
            if ($null -ne $j.Repeat)      { $s.Repeat = [int]$j.Repeat }
            if ($null -ne $j.Chime)       { $s.Chime = [bool]$j.Chime }
            if ($null -ne $j.CloseToTray) { $s.CloseToTray = [bool]$j.CloseToTray }
            if ($null -ne $j.PauseDate)   { $s.PauseDate = [string]$j.PauseDate }
            if ($null -ne $j.RemoteEnabled) { $s.RemoteEnabled = [bool]$j.RemoteEnabled }
            if ($null -ne $j.RemotePin)   { $s.RemotePin = [string]$j.RemotePin }
            if ($null -ne $j.RemoteDevices) { $s.RemoteDevices = @($j.RemoteDevices | ForEach-Object { [string]$_ }) }
            if ($null -ne $j.Schedules) {
                $list = New-Object System.Collections.ArrayList
                foreach ($r in @($j.Schedules)) {
                    if ($null -eq $r) { continue }
                    $id = [string]$r.Id
                    if ([string]::IsNullOrEmpty($id)) { $id = [guid]::NewGuid().ToString() }
                    [void]$list.Add(@{
                        Id        = $id
                        Enabled   = [bool]$r.Enabled
                        Mode      = [string]$r.Mode
                        Date      = [string]$r.Date
                        Time      = [string]$r.Time
                        Type      = [string]$r.Type
                        Content   = [string]$r.Content
                        VoiceMode = [string]$r.VoiceMode
                        Repeat    = [int]$r.Repeat
                    })
                }
                $s.Schedules = $list
            }
        } catch {
            [System.Windows.Forms.MessageBox]::Show("讀取設定檔失敗，先用預設值。`n$($_.Exception.Message)", '國中自動廣播系統') | Out-Null
        }
    }
    if ($s.Schedules -isnot [System.Collections.ArrayList]) {
        $list = New-Object System.Collections.ArrayList
        foreach ($r in @($s.Schedules)) { if ($null -ne $r) { [void]$list.Add($r) } }
        $s.Schedules = $list
    }
    return $s
}

$script:Settings = Load-Settings

function Add-Log([string]$Text) {
    # 紀錄檔長期保存：換行換成空白，避免姓名或廣播文字塞入假的紀錄行；
    # PIN 不寫進紀錄（畫面上仍看得到），避免紀錄檔外傳時 PIN 跟著外流。
    $Text = ($Text -replace '[\r\n]+', ' ')
    $Text = ($Text -replace '(?i)(pin=)\d+', '$1******')
    $Text = ($Text -replace '(PIN[：:]\s*)\d+', '$1******')
    $now = Get-Date
    $line = '{0}  {1}' -f $now.ToString('MM/dd HH:mm:ss'), $Text
    [void]$script:LogLines.Insert(0, $line)
    while ($script:LogLines.Count -gt 60) { $script:LogLines.RemoveAt($script:LogLines.Count - 1) }
    if ($script:LogBox) { $script:LogBox.Lines = [string[]]$script:LogLines.ToArray() }
    try {
        if (-not (Test-Path $script:LogDir)) { New-Item -ItemType Directory -Force $script:LogDir | Out-Null }
        $logFile = Join-Path $script:LogDir ($now.ToString('yyyy-MM') + '.log')
        $fileLine = '{0}  {1}' -f $now.ToString('yyyy-MM-dd HH:mm:ss'), $Text
        [System.IO.File]::AppendAllText($logFile, $fileLine + "`r`n", [System.Text.Encoding]::UTF8)
    } catch {}
}

function Set-KeepAwake([bool]$On) {
    if ($On) { [void][SchoolBroadcastNative]::SetThreadExecutionState([uint32]2147483649) }
    else     { [void][SchoolBroadcastNative]::SetThreadExecutionState([uint32]2147483648) }
}

function ConvertTo-TimeSpanSafe([string]$Text) {
    $t = $Text.Trim()
    $dt = [datetime]::MinValue
    $formats = @('HH:mm','H:mm','HH:mm:ss')
    foreach ($f in $formats) {
        if ([datetime]::TryParseExact($t, $f, $null, [System.Globalization.DateTimeStyles]::None, [ref]$dt)) {
            return $dt.TimeOfDay
        }
    }
    return $null
}

function Get-WeekdayNumber([datetime]$Date) {
    $d = [int]$Date.DayOfWeek
    if ($d -eq 0) { return 7 }
    return $d
}

# ---------- 語音（女生／男生） ----------
# 只用新版 OneCore 語音（台灣女生 Yating/Hanhan、男生 Zhiwei）；舊版機器人聲已移除，不再使用。
# 常用範本另有內建自然語音檔，男女聲都有。沒有新版語音的電腦只能播範本與聲音檔。
$script:TemplateVoiceFiles = @{
    '各位同學早安，請準時到校，準備開始今天的課程。' = 'morning'
    '各位同學請注意，現在開始上課，請回到教室座位，準備上課。' = 'class-start'
    '下課時間到了，請同學離開座位活動一下，不要在走廊奔跑。' = 'class-end'
    '現在是午休時間，請同學保持安靜，好好休息。' = 'lunch'
    '放學時間到了，請同學整理書包，關好門窗和電源，平安回家。' = 'dismiss'
    '請全校同學現在到操場集合，請依班級排隊，不要奔跑。' = 'assembly'
    '現在進行防災演練，請同學保持冷靜，依照老師的指示疏散到安全地點。' = 'drill'
    '考試即將開始，請同學回到座位，桌面只留考試用品，保持安靜。' = 'exam'
    '請三年一班王小明同學，現在到學務處報到。' = 'paging'
    '各位同學大家好，這是女生聲音廣播測試。' = 'test'
    '各位同學大家好，這是男生聲音廣播測試。' = 'test'
}
$script:WinRtAvailable = $false
$script:WinRtAsTask = $null
$script:WinRtAsTaskProgress = $null

function Initialize-WinRtSpeech {
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        [void][Windows.Media.SpeechSynthesis.SpeechSynthesizer, Windows.Media.SpeechSynthesis, ContentType = WindowsRuntime]
        [void][Windows.Media.SpeechSynthesis.VoiceInformation, Windows.Media.SpeechSynthesis, ContentType = WindowsRuntime]
        [void][Windows.Media.SpeechSynthesis.SpeechSynthesisStream, Windows.Media.SpeechSynthesis, ContentType = WindowsRuntime]
        [void][Windows.Storage.Streams.InputStreamOptions, Windows.Storage.Streams, ContentType = WindowsRuntime]
        $methods = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
        foreach ($m in $methods) {
            $pt = $m.GetParameters()[0].ParameterType.Name
            if ($pt -eq 'IAsyncOperation`1') { $script:WinRtAsTask = $m }
            if ($pt -eq 'IAsyncOperationWithProgress`2') { $script:WinRtAsTaskProgress = $m }
        }
        if ($null -ne $script:WinRtAsTask -and $null -ne $script:WinRtAsTaskProgress) {
            $script:WinRtAvailable = $true
        }
    } catch {
        $script:WinRtAvailable = $false
    }
    return $script:WinRtAvailable
}

function Invoke-WinRtAwait($Operation, $ResultType) {
    $method = $script:WinRtAsTask.MakeGenericMethod($ResultType)
    $task = $method.Invoke($null, @($Operation))
    $task.Wait(-1) | Out-Null
    return $task.Result
}
function Invoke-WinRtAwaitProgress($Operation, $ResultType, $ProgressType) {
    $method = $script:WinRtAsTaskProgress.MakeGenericMethod($ResultType, $ProgressType)
    $task = $method.Invoke($null, @($Operation))
    $task.Wait(-1) | Out-Null
    return $task.Result
}

function Get-VoiceInfos {
    $list = New-Object System.Collections.ArrayList
    # 新版 OneCore 語音（Win10/11）
    if (Initialize-WinRtSpeech) {
        try {
            foreach ($v in [Windows.Media.SpeechSynthesis.SpeechSynthesizer]::AllVoices) {
                [void]$list.Add(@{
                    Engine      = 'WinRT'
                    Name        = [string]$v.DisplayName
                    Culture     = [string]$v.Language
                    Gender      = $v.Gender.ToString()
                    VoiceObject = $v
                })
            }
        } catch {}
    }
    return ,$list
}
$script:VoiceInfos = Get-VoiceInfos

function Get-GenderText([string]$Gender) {
    if ($Gender -eq 'Female') { return '女生' }
    if ($Gender -eq 'Male')   { return '男生' }
    return '未標示'
}
function Resolve-Voice([string]$Mode) {
    # 回傳語音資訊 hashtable 與 Note。
    if ($script:VoiceInfos.Count -eq 0) {
        return @{ Engine = ''; Name = ''; Culture = ''; Gender = ''; VoiceObject = $null; Pitch = ''; Note = '電腦沒有可用語音' }
    }
    if ($Mode -eq 'Manual') {
        if ($script:ManualVoiceBox -and $script:ManualVoiceBox.SelectedIndex -ge 0 -and $script:ManualVoiceBox.SelectedIndex -lt $script:VoiceInfos.Count) {
            $v = $script:VoiceInfos[$script:ManualVoiceBox.SelectedIndex]
            return @{ Engine = $v.Engine; Name = $v.Name; Culture = $v.Culture; Gender = $v.Gender; VoiceObject = $v.VoiceObject; Pitch = ''; Note = "手動語音：$($v.Name)（$(Get-GenderText $v.Gender)）" }
        }
        $first = $script:VoiceInfos[0]
        return @{ Engine = $first.Engine; Name = $first.Name; Culture = $first.Culture; Gender = $first.Gender; VoiceObject = $first.VoiceObject; Pitch = ''; Note = "手動語音找不到，改用 $($first.Name)" }
    }
    $wantGender = 'Female'
    $wantText = '女生'
    if ($Mode -eq 'Male') { $wantGender = 'Male'; $wantText = '男生' }
    $passes = @(
        @{ CulturePrefix = 'zh-TW'; Gender = $wantGender },
        @{ CulturePrefix = 'zh';    Gender = $wantGender }
    )
    foreach ($p in $passes) {
        foreach ($v in $script:VoiceInfos) {
            if (-not $v.Culture.StartsWith($p.CulturePrefix)) { continue }
            if ($v.Gender -ne $p.Gender) { continue }
            return @{ Engine = $v.Engine; Name = $v.Name; Culture = $v.Culture; Gender = $v.Gender; VoiceObject = $v.VoiceObject; Pitch = ''; Note = "$wantText 語音：$($v.Name)" }
        }
    }
    return @{ Engine = ''; Name = ''; Culture = ''; Gender = ''; VoiceObject = $null; Pitch = ''; Note = "找不到中文$wantText 語音，請在 Windows 設定新增「中文（繁體，台灣）」語音" }
}

function ConvertTo-XmlEscaped([string]$Text) {
    return $Text.Replace('&','&amp;').Replace('<','&lt;').Replace('>','&gt;').Replace('"','&quot;')
}

function Synthesize-WinRtToFile($Voice, [string]$Text) {
    $synth = New-Object Windows.Media.SpeechSynthesis.SpeechSynthesizer
    try {
        if ($null -ne $Voice.VoiceObject) { $synth.Voice = $Voice.VoiceObject }
        $rate = 1.0 + ([int]$script:SpeedBar.Value * 0.12)
        if ($rate -lt 0.5) { $rate = 0.5 }
        if ($rate -gt 2.0) { $rate = 2.0 }
        $synth.Options.SpeakingRate = $rate
        $synth.AudioVolume = 1.0
        $ratePercent = [int][Math]::Round($rate * 100)
        $lang = 'zh-TW'
        if (-not [string]::IsNullOrEmpty($Voice.Culture)) { $lang = $Voice.Culture }
        $ssml = '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="' + $lang + '"><prosody rate="' + $ratePercent + '%">' + (ConvertTo-XmlEscaped $Text) + '</prosody></speak>'
        $stream = Invoke-WinRtAwait ($synth.SynthesizeSsmlToStreamAsync($ssml)) ([Windows.Media.SpeechSynthesis.SpeechSynthesisStream])
        try {
            $size = [int]$stream.Size
            if ($size -le 0) { throw '語音合成沒有產生聲音' }
            $bytes = [array]::CreateInstance([byte], $size)
            $buffer = [System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions]::AsBuffer($bytes)
            [void](Invoke-WinRtAwaitProgress ($stream.ReadAsync($buffer, [uint32]$size, [Windows.Storage.Streams.InputStreamOptions]::None)) ([Windows.Storage.Streams.IBuffer]) ([uint32]))
            $file = Join-Path $env:TEMP ('schoolbroadcast-' + [guid]::NewGuid().ToString() + '.wav')
            [System.IO.File]::WriteAllBytes($file, $bytes)
            return $file
        } finally {
            $stream.Dispose()
        }
    } finally {
        $synth.Dispose()
    }
}


# 打包進程式的離線語音（女生／男生），Win7 也能唸自己打的文字，不用靠 Windows 語音。
# 合成在背景跑，畫面不卡住；按停止可以取消；合成過的文字存快取，下次直接播。
$script:SynthJob = $null
$script:CacheDir = Join-Path $env:TEMP 'SchoolBroadcastCache'
if (-not (Test-Path $script:CacheDir)) { New-Item -ItemType Directory -Force $script:CacheDir | Out-Null }

function Get-TtsCachePath([string]$Text, [string]$Mode) {
    $key = $Mode + '|' + [int]$script:SpeedBar.Value + '|' + $Text
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($key))).Replace('-','').ToLower() }
    finally { $sha.Dispose() }
    return (Join-Path $script:CacheDir ($hash + '.wav'))
}

function Stop-SynthJob {
    if ($null -ne $script:SynthJob) {
        try { if (-not $script:SynthJob.Proc.HasExited) { $script:SynthJob.Proc.Kill() } } catch {}
        $script:SynthJob = $null
    }
}

function Invoke-BundledTts([string]$Text, [string]$Mode, [int]$Repeat) {
    return (Start-BundledTts $Text $Mode $Repeat $false)
}

function Start-BundledTts([string]$Text, [string]$Mode, [int]$Repeat, [bool]$Silent) {
    $cacheFile = Get-TtsCachePath $Text $Mode
    if ((Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -gt 1000)) {
        if (-not $Silent) {
            $genderText = '女生'; if ($Mode -eq 'Male') { $genderText = '男生' }
            Add-Log "語音廣播（打包$genderText 聲音，播 $Repeat 次）：$Text"
            Play-AudioFile $cacheFile $Repeat '語音廣播' $false $false
        }
        return $true
    }
    $arch = 'engine-x86'
    if ($env:PROCESSOR_ARCHITECTURE -eq 'AMD64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'AMD64') { $arch = 'engine-x64' }
    $exe = Join-Path $script:AppDir ($arch + '\bundled-tts.exe')
    $voiceDir = Join-Path $script:AppDir 'voices'
    if (-not (Test-Path $exe) -or -not (Test-Path (Join-Path $voiceDir 'female.onnx')) -or -not (Test-Path (Join-Path $voiceDir 'male.onnx'))) {
        Add-Log "找不到打包語音檔（$exe 或 voices 資料夾）。請確認壓縮檔有完整解壓縮，不要在壓縮檔裡直接開程式，也不要開到舊版資料夾。"
        if (-not $Silent) { [System.Windows.Forms.MessageBox]::Show("找不到打包的女生／男生聲音檔。`n請確認壓縮檔已完整解壓縮，再從解壓後的資料夾開程式（不要開舊版資料夾）。", '國中自動廣播系統') | Out-Null }
        return $true
    }
    Stop-SynthJob
    $sid = 0
    $genderText = '女生'
    if ($Mode -eq 'Male') { $sid = 1; $genderText = '男生' }
    $id = [guid]::NewGuid().ToString('N')
    $textFile = Join-Path $env:TEMP ('bcast-tts-' + $id + '.txt')
    $errFile = Join-Path $env:TEMP ('bcast-tts-' + $id + '.log')
    try {
        [System.IO.File]::WriteAllText($textFile, $Text, [System.Text.Encoding]::UTF8)
        $speedFactor = 1.0 + ([int]$script:SpeedBar.Value * 0.12)
        if ($speedFactor -lt 0.5) { $speedFactor = 0.5 }
        if ($speedFactor -gt 2.0) { $speedFactor = 2.0 }
        $speedText = $speedFactor.ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)
        $args = '--model-dir "' + $voiceDir + '" --sid ' + $sid + ' --speed ' + $speedText + ' --text-file "' + $textFile + '" --output "' + $cacheFile + '"'
        try { Unblock-File -Path $exe -ErrorAction SilentlyContinue } catch {}
        if ($Silent) { Add-Log "預約廣播提前合成中（打包$genderText 聲音），到時直接播。" }
        else { Add-Log "語音合成中（打包$genderText 聲音）…畫面可以繼續操作，按「停止廣播」可取消。" }
        $proc = Start-Process -FilePath $exe -ArgumentList $args -WindowStyle Hidden -PassThru -WorkingDirectory (Join-Path $script:AppDir $arch) -RedirectStandardError $errFile
        $script:SynthJob = @{ Proc = $proc; CacheFile = $cacheFile; TextFile = $textFile; ErrFile = $errFile; Text = $Text; GenderText = $genderText; Repeat = $Repeat; Silent = $Silent; Started = (Get-Date) }
        return $true
    } catch {
        Add-Log "打包語音啟動失敗：$($_.Exception.Message)"
        Remove-Item $textFile -Force -ErrorAction SilentlyContinue
        return $true
    }
}

function Check-SynthJob {
    if ($null -eq $script:SynthJob) { return }
    $job = $script:SynthJob
    if (-not $job.Proc.HasExited) {
        if (((Get-Date) - $job.Started).TotalSeconds -gt 180) {
            Stop-SynthJob
            $script:ChimePending = $false
            Add-Log '語音合成逾時（180 秒），已放棄這次廣播，請縮短文字再試。'
        }
        return
    }
    $script:SynthJob = $null
    Remove-Item $job.TextFile -Force -ErrorAction SilentlyContinue
    $wavOk = $false
    try { if ((Test-Path $job.CacheFile) -and ((Get-Item $job.CacheFile).Length -gt 1000)) { $wavOk = $true } } catch {}
    if ($wavOk) {
        if ($job.Silent) { Add-Log '預約廣播已提前合成完成，到時直接播。' }
        else {
            Add-Log "語音廣播（打包$($job.GenderText) 聲音，播 $($job.Repeat) 次）：$($job.Text)"
            Play-AudioFile $job.CacheFile ([int]$job.Repeat) '語音廣播' $false $false
        }
    } else {
        $script:ChimePending = $false
        Remove-Item $job.CacheFile -Force -ErrorAction SilentlyContinue
        $errText = ''
        try { if (Test-Path $job.ErrFile) { $errText = [System.IO.File]::ReadAllText($job.ErrFile).Trim() } } catch {}
        Add-Log "打包語音合成失敗。$errText"
    }
    Remove-Item $job.ErrFile -Force -ErrorAction SilentlyContinue
}

function Speak-Text([string]$Text, [string]$Mode, [int]$Repeat) {
    if ([string]::IsNullOrWhiteSpace($Text)) { Add-Log '沒有文字，不廣播。'; return }
    $trimmed = $Text.Trim()
    # 常用範本原文：用內建自然語音檔，女生／男生都是真人感聲音，不用電腦機器人聲
    if (($Mode -eq 'Female' -or $Mode -eq 'Male') -and $script:TemplateVoiceFiles.ContainsKey($trimmed)) {
        $genderKey = 'female'
        $genderText = '女生'
        if ($Mode -eq 'Male') { $genderKey = 'male'; $genderText = '男生' }
        $file = Join-Path $script:SoundDir ('voice\' + $genderKey + '-' + $script:TemplateVoiceFiles[$trimmed] + '.mp3')
        if (Test-Path $file) {
            Play-AudioFile $file $Repeat "內建自然語音（$genderText）" $false $true
            return
        }
    }
    # 自己打的文字：先用打包進程式的女生／男生聲音（Win7 也能用）
    if ($Mode -eq 'Female' -or $Mode -eq 'Male') {
        if (Invoke-BundledTts $trimmed $Mode $Repeat) { return }
    }
    $voice = Resolve-Voice $Mode
    if ($voice.Engine -ne 'WinRT') {
        Add-Log "無法廣播：$($voice.Note)。常用範本與聲音檔仍可播。"
        return
    }
    try {
        $file = Synthesize-WinRtToFile $voice $trimmed
        Add-Log "語音廣播（$($voice.Note)，播 $Repeat 次）：$trimmed"
        Play-AudioFile $file $Repeat '語音廣播' $true $false
    } catch {
        Add-Log "語音合成失敗：$($_.Exception.Message)"
    }
}

# ---------- 聲音檔播放 ----------
function Stop-Audio {
    if ($null -ne $script:CurrentAudio) {
        [void][SchoolBroadcastNative]::mciSendString("stop $($script:CurrentAudio.Alias)", $null, 0, [IntPtr]::Zero)
        [void][SchoolBroadcastNative]::mciSendString("close $($script:CurrentAudio.Alias)", $null, 0, [IntPtr]::Zero)
        if ($script:CurrentAudio.DeleteAfter -and (Test-Path $script:CurrentAudio.File)) {
            Remove-Item $script:CurrentAudio.File -Force -ErrorAction SilentlyContinue
        }
        $script:CurrentAudio = $null
    }
}

function Stop-AllBroadcast {
    $script:PendingAction = $null
    $script:ChimePending = $false
    Stop-SynthJob
    Stop-Audio
}

function Play-AudioFile([string]$File, [int]$Repeat, [string]$Label, [bool]$DeleteAfter, [bool]$ApplySpeed) {
    # 提示音等語音合成好、真的要播之前才響，避免叮咚後等十幾秒才有人聲
    if ($script:ChimePending -and $Label -ne '廣播提示音') {
        $script:ChimePending = $false
        $chime = Join-Path $script:SoundDir 'broadcast-chime.wav'
        if (Test-Path $chime) {
            $script:PendingAction = @{ Type = 'File'; Content = $File; Repeat = $Repeat; Label = $Label; DeleteAfter = $DeleteAfter; ApplySpeed = $ApplySpeed; Due = (Get-Date).AddSeconds(2) }
            Play-AudioFile $chime 1 '廣播提示音' $false $false
            return
        }
    }
    $path = $File.Trim().Trim('"')
    if (-not (Test-Path $path)) {
        Add-Log "找不到聲音檔：$path"
        [System.Windows.Forms.MessageBox]::Show("找不到聲音檔：`n$path", '國中自動廣播系統') | Out-Null
        return
    }
    Stop-Audio
    $script:AliasCounter++
    $alias = 'bcast' + $script:AliasCounter
    $ext = [System.IO.Path]::GetExtension($path).ToLower()
    $type = 'mpegvideo'
    if ($ext -eq '.wav') { $type = 'waveaudio' }
    $vol = [int]($script:VolumeBar.Value * 10)
    $r = [SchoolBroadcastNative]::mciSendString("open `"$path`" type $type alias $alias", $null, 0, [IntPtr]::Zero)
    if ($r -ne 0) {
        Add-Log "聲音檔開不起來（錯誤碼 $r）：$path。請改用 wav／mp3／wma 檔。"
        return
    }
    [void][SchoolBroadcastNative]::mciSendString("setaudio $alias volume to $vol", $null, 0, [IntPtr]::Zero)
    if ($ApplySpeed) {
        $speedFactor = 1.0 + ([int]$script:SpeedBar.Value * 0.12)
        if ($speedFactor -lt 0.6) { $speedFactor = 0.6 }
        if ($speedFactor -gt 1.5) { $speedFactor = 1.5 }
        $speedValue = [int][Math]::Round($speedFactor * 1000)
        [void][SchoolBroadcastNative]::mciSendString("set $alias speed to $speedValue", $null, 0, [IntPtr]::Zero)
    }
    [void][SchoolBroadcastNative]::mciSendString("play $alias", $null, 0, [IntPtr]::Zero)
    $script:CurrentAudio = @{ Alias = $alias; File = $path; Remaining = ($Repeat - 1); Label = $Label; DeleteAfter = [bool]$DeleteAfter; ApplySpeed = [bool]$ApplySpeed }
    Add-Log "$Label：$([System.IO.Path]::GetFileName($path))（播 $Repeat 次）"
}

function Check-AudioFinished {
    if ($null -eq $script:CurrentAudio) { return }
    $sb = New-Object System.Text.StringBuilder 128
    $r = [SchoolBroadcastNative]::mciSendString("status $($script:CurrentAudio.Alias) mode", $sb, 128, [IntPtr]::Zero)
    if ($r -ne 0) { $script:CurrentAudio = $null; return }
    $mode = $sb.ToString().Trim()
    if ($mode -eq 'stopped') {
        $file = [string]$script:CurrentAudio.File
        $remaining = [int]$script:CurrentAudio.Remaining
        $label = [string]$script:CurrentAudio.Label
        $deleteAfter = [bool]$script:CurrentAudio.DeleteAfter
        $applySpeed = [bool]$script:CurrentAudio.ApplySpeed
        if ($remaining -gt 0) { $script:CurrentAudio.DeleteAfter = $false }
        Stop-Audio
        if ($remaining -gt 0 -and $null -eq $script:PendingAction) {
            Play-AudioFile $file ($remaining + 1) $label $deleteAfter $applySpeed
        }
    }
}

function Invoke-BroadcastAction($Action) {
    if ($Action.Type -eq 'File') {
        $del = $false; $spd = ([string]$Action.Label -ne '內建聲音檔')
        if ($Action.ContainsKey('DeleteAfter')) { $del = [bool]$Action.DeleteAfter }
        if ($Action.ContainsKey('ApplySpeed')) { $spd = [bool]$Action.ApplySpeed }
        Play-AudioFile ([string]$Action.Content) ([int]$Action.Repeat) ([string]$Action.Label) $del $spd
    } else {
        Speak-Text ([string]$Action.Content) ([string]$Action.VoiceMode) ([int]$Action.Repeat)
    }
}

function Start-Broadcast($Action) {
    Stop-AllBroadcast
    if ($script:ChimeCheck.Checked -and $Action.Label -ne '內建聲音檔') {
        $script:ChimePending = $true
    }
    Invoke-BroadcastAction $Action
    if ($null -eq $script:SynthJob) { $script:ChimePending = $false }
}

function Get-CurrentVoiceMode {
    if ($script:VoiceModeBox.SelectedIndex -eq 1) { return 'Male' }
    if ($script:VoiceModeBox.SelectedIndex -eq 2) { return 'Manual' }
    return 'Female'
}

# ---------- 設定儲存 ----------
function Save-Settings {
    $manualName = ''
    if ($script:ManualVoiceBox -and $script:ManualVoiceBox.SelectedIndex -ge 0 -and $script:ManualVoiceBox.SelectedIndex -lt $script:VoiceInfos.Count) {
        $manualName = $script:VoiceInfos[$script:ManualVoiceBox.SelectedIndex].Engine + '|' + $script:VoiceInfos[$script:ManualVoiceBox.SelectedIndex].Name
    }
    $today = Get-Date -Format 'yyyy-MM-dd'
    $pauseDate = ''
    if ($script:PauseTodayCheck -and $script:PauseTodayCheck.Checked) { $pauseDate = $today }
    $esc = {
        param([string]$v)
        if ($null -eq $v) { $v = '' }
        $v = $v.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
        return '"' + $v + '"'
    }
    $boolText = { param([bool]$b) if ($b) { 'true' } else { 'false' } }
    $deviceJson = @($script:Settings.RemoteDevices | ForEach-Object { & $esc ([string]$_) })
    $schedJson = @()
    foreach ($r in $script:Settings.Schedules) {
        $schedJson += ('{"Id":' + (& $esc ([string]$r.Id)) +
            ',"Enabled":' + (& $boolText ([bool]$r.Enabled)) +
            ',"Mode":' + (& $esc ([string]$r.Mode)) +
            ',"Date":' + (& $esc ([string]$r.Date)) +
            ',"Time":' + (& $esc ([string]$r.Time)) +
            ',"Type":' + (& $esc ([string]$r.Type)) +
            ',"Content":' + (& $esc ([string]$r.Content)) +
            ',"VoiceMode":' + (& $esc ([string]$r.VoiceMode)) +
            ',"Repeat":' + ([int]$r.Repeat) + '}')
    }
    $json = ('{"VoiceMode":' + (& $esc ([string](Get-CurrentVoiceMode))) +
        ',"ManualVoice":' + (& $esc ([string]$manualName)) +
        ',"Speed":' + ([int]$script:SpeedBar.Value) +
        ',"Volume":' + ([int]$script:VolumeBar.Value) +
        ',"Repeat":' + ([int]$script:RepeatBox.Value) +
        ',"Chime":' + (& $boolText ([bool]$script:ChimeCheck.Checked)) +
        ',"CloseToTray":' + (& $boolText ([bool]$script:TrayCheck.Checked)) +
        ',"PauseDate":' + (& $esc ([string]$pauseDate)) +
        ',"RemoteEnabled":' + (& $boolText ([bool]$script:RemoteCheck.Checked)) +
        ',"RemotePin":' + (& $esc ([string]$script:Settings.RemotePin)) +
        ',"RemoteDevices":[' + ($deviceJson -join ',') + ']' +
        ',"Schedules":[' + ($schedJson -join ',') + ']}')
    try {
        $json | Out-File -Encoding utf8 $script:SettingsPath
    } catch {
        try {
            $dir = Split-Path -Parent $script:FallbackSettingsPath
            if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
            $json | Out-File -Encoding utf8 $script:FallbackSettingsPath
            $script:SettingsPath = $script:FallbackSettingsPath
        } catch {
            Add-Log "儲存設定失敗：$($_.Exception.Message)"
            return $false
        }
    }
    $script:Settings.VoiceMode = [string](Get-CurrentVoiceMode)
    $script:Settings.ManualVoice = $manualName
    $script:Settings.PauseDate = $pauseDate
    $script:Settings.RemoteEnabled = [bool]$script:RemoteCheck.Checked
    return $true
}

# ---------- 介面 ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = '國民中學自動廣播系統 v29（打包女生／男生聲音）'
$workingArea = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.Size = New-Object System.Drawing.Size([Math]::Min(1140, $workingArea.Width), [Math]::Min(968, $workingArea.Height))
$form.MinimumSize = New-Object System.Drawing.Size(900, 600)
$form.AutoScroll = $true
$form.AutoScrollMinSize = New-Object System.Drawing.Size(1120, 940)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11)
$form.BackColor = [System.Drawing.Color]::FromArgb(247, 249, 252)

function New-LabelTo($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H, [int]$Size, [bool]$Bold) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.Size = New-Object System.Drawing.Size($W, $H)
    $style = [System.Drawing.FontStyle]::Regular
    if ($Bold) { $style = [System.Drawing.FontStyle]::Bold }
    $l.Font = New-Object System.Drawing.Font('Microsoft JhengHei', $Size, $style)
    $Parent.Controls.Add($l)
    return $l
}
function New-ButtonTo($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, $H)
    $b.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11)
    $Parent.Controls.Add($b)
    return $b
}
function New-CheckTo($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W) {
    $c = New-Object System.Windows.Forms.CheckBox
    $c.Text = $Text
    $c.Location = New-Object System.Drawing.Point($X, $Y)
    $c.Size = New-Object System.Drawing.Size($W, 28)
    $c.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11)
    $Parent.Controls.Add($c)
    return $c
}
function New-ComboTo($Parent, [int]$X, [int]$Y, [int]$W, $Items) {
    $cb = New-Object System.Windows.Forms.ComboBox
    $cb.Location = New-Object System.Drawing.Point($X, $Y)
    $cb.Size = New-Object System.Drawing.Size($W, 30)
    $cb.DropDownStyle = 'DropDownList'
    $cb.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11)
    foreach ($it in $Items) { [void]$cb.Items.Add([string]$it) }
    if ($cb.Items.Count -gt 0) { $cb.SelectedIndex = 0 }
    $Parent.Controls.Add($cb)
    return $cb
}

[void](New-LabelTo $form '國民中學自動廣播系統' 24 14 560 36 20 $true)
$script:ClockLabel = New-LabelTo $form '--:--:--' 760 8 340 52 34 $true
$script:ClockLabel.TextAlign = 'MiddleRight'
$script:DateLabel = New-LabelTo $form '' 760 58 340 26 12 $false
$script:DateLabel.TextAlign = 'MiddleRight'
$script:StatusLabel = New-LabelTo $form '狀態：—' 24 56 700 30 14 $true
$script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(20, 90, 160)
$script:NextLabel = New-LabelTo $form '下一個預約廣播：—' 24 88 1000 28 12 $false

# ----- 即時語音廣播 -----
$grpNow = New-Object System.Windows.Forms.GroupBox
$grpNow.Text = '即時語音廣播（打字，馬上播）'
$grpNow.Location = New-Object System.Drawing.Point(24, 122)
$grpNow.Size = New-Object System.Drawing.Size(700, 312)
$grpNow.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($grpNow)

$script:TemplateBox = New-ComboTo $grpNow 16 30 300 @('選擇常用範本（選了會填入下方）','上學提醒','上課提醒','下課提醒','午休提醒','放學提醒','全校集合','防災演練','考試提醒','尋人廣播')
$script:NowText = New-Object System.Windows.Forms.TextBox
$script:NowText.Location = New-Object System.Drawing.Point(16, 68)
$script:NowText.Size = New-Object System.Drawing.Size(668, 84)
$script:NowText.Multiline = $true
$script:NowText.MaxLength = 300
$script:NowText.Add_TextChanged({ if ($script:NowText.Text.Length -gt 300) { $pos = $script:NowText.SelectionStart; $script:NowText.Text = $script:NowText.Text.Substring(0, 300); $script:NowText.SelectionStart = [Math]::Min($pos, 300) } })
$script:NowText.ScrollBars = 'Vertical'
$script:NowText.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 13)
$script:NowText.Text = '各位同學請注意，現在開始上課，請回到教室座位，準備上課。'
$grpNow.Controls.Add($script:NowText)

[void](New-LabelTo $grpNow '聲音：' 16 164 60 26 11 $false)
$script:VoiceModeBox = New-ComboTo $grpNow 76 160 190 @('女生聲音','男生聲音','手動選電腦語音')
if ($script:Settings.VoiceMode -eq 'Male') { $script:VoiceModeBox.SelectedIndex = 1 }
elseif ($script:Settings.VoiceMode -eq 'Manual') { $script:VoiceModeBox.SelectedIndex = 2 }
else { $script:VoiceModeBox.SelectedIndex = 0 }

$voiceItems = @()
foreach ($v in $script:VoiceInfos) {
    $voiceItems += "$($v.Name)（$(Get-GenderText $v.Gender)，$($v.Culture)）"
}
if ($voiceItems.Count -eq 0) { $voiceItems = @('（電腦沒有可用語音）') }
$script:ManualVoiceBox = New-ComboTo $grpNow 276 160 408 $voiceItems
for ($i = 0; $i -lt $script:VoiceInfos.Count; $i++) {
    $key = $script:VoiceInfos[$i].Engine + '|' + $script:VoiceInfos[$i].Name
    if ($key -eq $script:Settings.ManualVoice -or $script:VoiceInfos[$i].Name -eq $script:Settings.ManualVoice) { $script:ManualVoiceBox.SelectedIndex = $i }
}

[void](New-LabelTo $grpNow '語速：' 16 204 60 26 11 $false)
$script:SpeedBar = New-Object System.Windows.Forms.TrackBar
$script:SpeedBar.Location = New-Object System.Drawing.Point(76, 196)
$script:SpeedBar.Size = New-Object System.Drawing.Size(180, 40)
$script:SpeedBar.Minimum = -5
$script:SpeedBar.Maximum = 5
$script:SpeedBar.Value = [Math]::Max(-5, [Math]::Min(5, [int]$script:Settings.Speed))
$script:SpeedBar.TickFrequency = 1
$grpNow.Controls.Add($script:SpeedBar)
$script:SpeedLabel = New-LabelTo $grpNow '正常' 262 204 70 26 11 $false

[void](New-LabelTo $grpNow '音量：' 340 204 60 26 11 $false)
$script:VolumeBar = New-Object System.Windows.Forms.TrackBar
$script:VolumeBar.Location = New-Object System.Drawing.Point(400, 196)
$script:VolumeBar.Size = New-Object System.Drawing.Size(180, 40)
$script:VolumeBar.Minimum = 0
$script:VolumeBar.Maximum = 100
$script:VolumeBar.Value = [Math]::Max(0, [Math]::Min(100, [int]$script:Settings.Volume))
$script:VolumeBar.TickFrequency = 10
$grpNow.Controls.Add($script:VolumeBar)
$script:VolumeLabel = New-LabelTo $grpNow "$($script:VolumeBar.Value)%" 586 204 60 26 11 $false

[void](New-LabelTo $grpNow '重複播：' 16 248 76 26 11 $false)
$script:RepeatBox = New-Object System.Windows.Forms.NumericUpDown
$script:RepeatBox.Location = New-Object System.Drawing.Point(96, 244)
$script:RepeatBox.Size = New-Object System.Drawing.Size(64, 30)
$script:RepeatBox.Minimum = 1
$script:RepeatBox.Maximum = 5
$script:RepeatBox.Value = [Math]::Max(1, [Math]::Min(5, [int]$script:Settings.Repeat))
$grpNow.Controls.Add($script:RepeatBox)
[void](New-LabelTo $grpNow '次' 166 248 30 26 11 $false)
$script:ChimeCheck = New-CheckTo $grpNow '廣播前先響提示音（叮咚）' 206 244 260
$script:ChimeCheck.Checked = [bool]$script:Settings.Chime

$btnSpeakNow = New-ButtonTo $grpNow '立即廣播' 16 278 150 34
$btnSpeakNow.BackColor = [System.Drawing.Color]::FromArgb(20, 120, 70)
$btnSpeakNow.ForeColor = [System.Drawing.Color]::White
$btnSpeakNow.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12, [System.Drawing.FontStyle]::Bold)
$btnStop = New-ButtonTo $grpNow '停止廣播' 176 278 130 34
$btnStop.BackColor = [System.Drawing.Color]::FromArgb(248, 215, 218)
$btnTestFemale = New-ButtonTo $grpNow '試聽女生' 316 278 120 34
$btnTestMale = New-ButtonTo $grpNow '試聽男生' 446 278 120 34
$btnSave = New-ButtonTo $grpNow '儲存設定' 576 278 108 34

# ----- 聲音檔廣播 -----
$grpFile = New-Object System.Windows.Forms.GroupBox
$grpFile.Text = '聲音檔廣播（其他聲音檔）'
$grpFile.Location = New-Object System.Drawing.Point(740, 122)
$grpFile.Size = New-Object System.Drawing.Size(376, 312)
$grpFile.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($grpFile)

[void](New-LabelTo $grpFile '內建聲音檔：' 16 32 120 26 11 $false)
$script:BuiltinBox = New-ComboTo $grpFile 16 60 344 @('廣播提示音（叮咚）','集合提示音','防災演練提示音')
$btnPlayBuiltin = New-ButtonTo $grpFile '播放內建聲音檔' 16 100 200 38

[void](New-LabelTo $grpFile '自己的聲音檔（wav／mp3／wma）：' 16 152 320 26 11 $false)
$script:FileText = New-Object System.Windows.Forms.TextBox
$script:FileText.Location = New-Object System.Drawing.Point(16, 180)
$script:FileText.Size = New-Object System.Drawing.Size(344, 30)
$script:FileText.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 10)
$grpFile.Controls.Add($script:FileText)
$btnBrowseFile = New-ButtonTo $grpFile '選擇檔案…' 16 220 150 38
$btnPlayFile = New-ButtonTo $grpFile '立即播放聲音檔' 176 220 184 38
$btnPlayFile.BackColor = [System.Drawing.Color]::FromArgb(20, 90, 160)
$btnPlayFile.ForeColor = [System.Drawing.Color]::White
[void](New-LabelTo $grpFile '重複次數、音量、提示音跟左邊共用。' 16 270 344 26 10 $false)

# ----- 預約廣播 -----
$grpSched = New-Object System.Windows.Forms.GroupBox
$grpSched.Text = '預約廣播（時間到自動播；程式要開著）'
$grpSched.Location = New-Object System.Drawing.Point(24, 448)
$grpSched.Size = New-Object System.Drawing.Size(1092, 292)
$grpSched.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($grpSched)

[void](New-LabelTo $grpSched '方式：' 16 32 56 26 11 $false)
$script:SchedModeBox = New-ComboTo $grpSched 72 28 150 @('一次（指定日期）','每天','週一至週五')
$script:SchedModeBox.SelectedIndex = 2
[void](New-LabelTo $grpSched '日期：' 232 32 56 26 11 $false)
$script:SchedDate = New-Object System.Windows.Forms.DateTimePicker
$script:SchedDate.Location = New-Object System.Drawing.Point(288, 28)
$script:SchedDate.Size = New-Object System.Drawing.Size(150, 30)
$script:SchedDate.Format = 'Custom'
$script:SchedDate.CustomFormat = 'yyyy/MM/dd'
$script:SchedDate.Value = Get-Date
$grpSched.Controls.Add($script:SchedDate)
[void](New-LabelTo $grpSched '時間：' 448 32 56 26 11 $false)
$script:SchedTime = New-Object System.Windows.Forms.TextBox
$script:SchedTime.Location = New-Object System.Drawing.Point(504, 28)
$script:SchedTime.Size = New-Object System.Drawing.Size(84, 30)
$script:SchedTime.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
$script:SchedTime.Text = '08:00'
$grpSched.Controls.Add($script:SchedTime)
[void](New-LabelTo $grpSched '種類：' 598 32 56 26 11 $false)
$script:SchedTypeBox = New-ComboTo $grpSched 654 28 130 @('語音文字','聲音檔')
[void](New-LabelTo $grpSched '聲音：' 794 32 56 26 11 $false)
$script:SchedVoiceBox = New-ComboTo $grpSched 850 28 150 @('跟隨目前選擇','女生聲音','男生聲音')
[void](New-LabelTo $grpSched '次數：' 1010 32 56 26 11 $false)
$script:SchedRepeatBox = New-Object System.Windows.Forms.NumericUpDown
$script:SchedRepeatBox.Location = New-Object System.Drawing.Point(1028, 62)
$script:SchedRepeatBox.Size = New-Object System.Drawing.Size(48, 30)
$script:SchedRepeatBox.Minimum = 1
$script:SchedRepeatBox.Maximum = 5
$script:SchedRepeatBox.Value = 1
$grpSched.Controls.Add($script:SchedRepeatBox)

[void](New-LabelTo $grpSched '內容：' 16 72 56 26 11 $false)
$script:SchedContent = New-Object System.Windows.Forms.TextBox
$script:SchedContent.Location = New-Object System.Drawing.Point(72, 66)
$script:SchedContent.Size = New-Object System.Drawing.Size(700, 30)
$script:SchedContent.MaxLength = 300
$script:SchedContent.Add_TextChanged({ if ($script:SchedContent.Text.Length -gt 300) { $pos = $script:SchedContent.SelectionStart; $script:SchedContent.Text = $script:SchedContent.Text.Substring(0, 300); $script:SchedContent.SelectionStart = [Math]::Min($pos, 300) } })
$script:SchedContent.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11)
$script:SchedContent.Text = '各位同學請注意，請準備上課。'
$grpSched.Controls.Add($script:SchedContent)
$btnSchedBrowse = New-ButtonTo $grpSched '選聲音檔…' 782 64 130 34
$btnAddSched = New-ButtonTo $grpSched '新增預約' 922 64 94 34
$btnAddSched.BackColor = [System.Drawing.Color]::FromArgb(20, 120, 70)
$btnAddSched.ForeColor = [System.Drawing.Color]::White
$btnAddSched.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11, [System.Drawing.FontStyle]::Bold)

$script:Grid = New-Object System.Windows.Forms.DataGridView
$script:Grid.Location = New-Object System.Drawing.Point(16, 108)
$script:Grid.Size = New-Object System.Drawing.Size(1060, 132)
$script:Grid.AllowUserToAddRows = $false
$script:Grid.AllowUserToDeleteRows = $false
$script:Grid.ReadOnly = $true
$script:Grid.RowHeadersVisible = $false
$script:Grid.AutoSizeColumnsMode = 'Fill'
$script:Grid.SelectionMode = 'FullRowSelect'
$script:Grid.MultiSelect = $false
$script:Grid.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11)
$script:Grid.ColumnHeadersHeight = 34
$script:Grid.RowTemplate.Height = 30
$colDefs = @(
    @('Enabled','啟用',8), @('Mode','方式',14), @('Date','日期',13), @('Time','時間',10),
    @('Type','種類',11), @('Content','內容／聲音檔',44), @('Voice','聲音',13), @('Repeat','次數',8)
)
foreach ($cd in $colDefs) {
    if ($cd[0] -eq 'Enabled') {
        $col = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
    } else {
        $col = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    }
    $col.Name = $cd[0]
    $col.HeaderText = $cd[1]
    $col.FillWeight = [int]$cd[2]
    [void]$script:Grid.Columns.Add($col)
}
$grpSched.Controls.Add($script:Grid)

$btnToggleSched = New-ButtonTo $grpSched '啟用／停用選取的預約' 16 248 220 36
$btnDeleteSched = New-ButtonTo $grpSched '刪除選取的預約' 246 248 180 36
$script:PauseTodayCheck = New-CheckTo $grpSched '今日暫停預約廣播（放假用）' 446 252 300
$script:PauseTodayCheck.Checked = ([string]$script:Settings.PauseDate -eq (Get-Date -Format 'yyyy-MM-dd'))
$script:TrayCheck = New-CheckTo $grpSched '按 X 縮到右下角（點兩下圖示開啟）' 756 252 300
$script:TrayCheck.Checked = $true
$script:TrayCheck.Enabled = $false

$script:RemoteCheck = New-CheckTo $form '啟用手機遙控（同 WiFi）' 24 748 300
$script:RemoteCheck.Checked = [bool]$script:Settings.RemoteEnabled
$script:RemoteCheck.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12, [System.Drawing.FontStyle]::Bold)
$script:RemoteLabel = New-LabelTo $form '手機遙控未啟用' 332 750 366 28 12 $true
$script:RemoteLabel.ForeColor = [System.Drawing.Color]::FromArgb(20, 90, 160)
$btnNewPin = New-ButtonTo $form '換 PIN' 970 744 110 36
$btnQrRemote = New-ButtonTo $form '手機掃 QR' 706 744 114 36
$btnCopyRemote = New-ButtonTo $form '複製手機網址' 830 744 130 36
$btnApprovedDevices = New-ButtonTo $form '已核准手機' 970 786 110 32
$script:AutoStartCheck = New-CheckTo $form '開機自動啟動（只限目前這個 Windows 帳號）' 24 790 420
$startupShortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'SchoolBroadcast.lnk'
$script:AutoStartCheck.Checked = (Test-Path $startupShortcut)

[void](New-LabelTo $form '最近紀錄' 24 824 200 24 11 $true)
$script:LogBox = New-Object System.Windows.Forms.TextBox
$script:LogBox.Location = New-Object System.Drawing.Point(24, 850)
$script:LogBox.Size = New-Object System.Drawing.Size(940, 62)
$script:LogBox.Anchor = 'Top,Left,Right,Bottom'
$script:LogBox.Multiline = $true
$script:LogBox.ReadOnly = $true
$script:LogBox.ScrollBars = 'Vertical'
$script:LogBox.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 10)
$form.Controls.Add($script:LogBox)

$btnExit = New-ButtonTo $form '結束程式' 980 864 136 40
$btnExit.Anchor = 'Bottom,Right'
[void](New-LabelTo $form '提醒：電腦要開機登入、程式要開著，聲音輸出要選接到學校廣播的裝置。' 470 794 480 26 10 $false)

function Get-ModeText([string]$Mode) {
    if ($Mode -eq 'Once') { return '一次' }
    if ($Mode -eq 'Daily') { return '每天' }
    return '週一至週五'
}
function Get-VoiceModeText([string]$Mode) {
    if ($Mode -eq 'Female') { return '女生' }
    if ($Mode -eq 'Male') { return '男生' }
    if ($Mode -eq 'Manual') { return '手動' }
    return '跟隨目前'
}

function Refresh-Grid {
    $selectedId = ''
    if ($script:Grid.SelectedRows.Count -gt 0) { $selectedId = [string]$script:Grid.SelectedRows[0].Tag }
    $script:Grid.Rows.Clear()
    foreach ($r in $script:Settings.Schedules) {
        $dateText = [string]$r.Date
        if ([string]::IsNullOrEmpty($dateText)) { $dateText = '—' }
        $typeText = '語音文字'
        if ($r.Type -eq 'File') { $typeText = '聲音檔' }
        $idx = $script:Grid.Rows.Add([bool]$r.Enabled, (Get-ModeText ([string]$r.Mode)), $dateText, [string]$r.Time, $typeText, [string]$r.Content, (Get-VoiceModeText ([string]$r.VoiceMode)), [string]$r.Repeat)
        $script:Grid.Rows[$idx].Tag = [string]$r.Id
        if ([string]$r.Id -eq $selectedId) { $script:Grid.Rows[$idx].Selected = $true }
    }
    if ($selectedId -ne '' -and $script:Grid.SelectedRows.Count -gt 1) {
        foreach ($row in $script:Grid.Rows) { if ([string]$row.Tag -ne $selectedId) { $row.Selected = $false } }
    }
}
Refresh-Grid

function Get-SelectedSchedule {
    if ($script:Grid.SelectedRows.Count -eq 0) { return $null }
    $id = [string]$script:Grid.SelectedRows[0].Tag
    foreach ($r in $script:Settings.Schedules) {
        if ([string]$r.Id -eq $id) { return $r }
    }
    return $null
}

# ---------- 系統匣 ----------
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = [System.Drawing.SystemIcons]::Application
$tray.Text = '國中自動廣播系統'
$tray.Visible = $true
$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$itemOpen = $trayMenu.Items.Add('開啟廣播系統')
$itemStop = $trayMenu.Items.Add('停止廣播')
$itemExit = $trayMenu.Items.Add('結束程式')
$tray.ContextMenuStrip = $trayMenu
$itemOpen.Add_Click({ $form.WindowState = 'Normal'; $form.Show(); $form.Activate() })
$tray.Add_DoubleClick({ $form.WindowState = 'Normal'; $form.Show(); $form.Activate() })
$itemStop.Add_Click({ Stop-AllBroadcast; Add-Log '已停止廣播。' })

function Exit-App {
    $script:ReallyExit = $true
    Stop-RemoteServer
    Stop-AllBroadcast
    try { [void](Save-Settings) } catch {}
    Set-KeepAwake $false
    $tray.Visible = $false
    $form.Close()
}
$itemExit.Add_Click({ Exit-App })
$btnExit.Add_Click({ Exit-App })

$form.Add_FormClosing({
    param($sender, $e)
    if (-not $script:ReallyExit) {
        $e.Cancel = $true
        $form.Hide()
        $tray.ShowBalloonTip(3000, '國中自動廣播系統', '程式縮到右下角，預約廣播繼續運作。點兩下圖示可開啟。', 'Info')
    } else {
        Stop-RemoteServer
        Stop-AllBroadcast
        try { [void](Save-Settings) } catch {}
        Set-KeepAwake $false
        $tray.Visible = $false
    }
})

# ---------- 按鈕動作 ----------
$templates = @{
    '上學提醒' = '各位同學早安，請準時到校，準備開始今天的課程。'
    '上課提醒' = '各位同學請注意，現在開始上課，請回到教室座位，準備上課。'
    '下課提醒' = '下課時間到了，請同學離開座位活動一下，不要在走廊奔跑。'
    '午休提醒' = '現在是午休時間，請同學保持安靜，好好休息。'
    '放學提醒' = '放學時間到了，請同學整理書包，關好門窗和電源，平安回家。'
    '全校集合' = '請全校同學現在到操場集合，請依班級排隊，不要奔跑。'
    '防災演練' = '現在進行防災演練，請同學保持冷靜，依照老師的指示疏散到安全地點。'
    '考試提醒' = '考試即將開始，請同學回到座位，桌面只留考試用品，保持安靜。'
    '尋人廣播' = '請三年一班王小明同學，現在到學務處報到。'
}
$script:TemplateBox.Add_SelectedIndexChanged({
    $name = [string]$script:TemplateBox.SelectedItem
    if ($templates.ContainsKey($name)) { $script:NowText.Text = $templates[$name] }
})

$btnSpeakNow.Add_Click({
    Start-Broadcast @{ Type = 'Voice'; Content = $script:NowText.Text; VoiceMode = (Get-CurrentVoiceMode); Repeat = [int]$script:RepeatBox.Value; Label = '即時廣播' }
})
$btnStop.Add_Click({ Stop-AllBroadcast; Add-Log '已停止廣播。' })
$btnTestFemale.Add_Click({
    $script:VoiceModeBox.SelectedIndex = 0
    Start-Broadcast @{ Type = 'Voice'; Content = '各位同學大家好，這是女生聲音廣播測試。'; VoiceMode = 'Female'; Repeat = 1; Label = '試聽女生' }
})
$btnTestMale.Add_Click({
    $script:VoiceModeBox.SelectedIndex = 1
    Start-Broadcast @{ Type = 'Voice'; Content = '各位同學大家好，這是男生聲音廣播測試。'; VoiceMode = 'Male'; Repeat = 1; Label = '試聽男生' }
})
$btnSave.Add_Click({
    if (Save-Settings) { Add-Log '設定已儲存。' }
})
$script:ManualVoiceBox.Add_SelectedIndexChanged({
    if ($script:VoiceModeBox.SelectedIndex -eq 2 -and $script:VoiceInfos.Count -gt 0) { }
})
$script:VoiceModeBox.Add_SelectedIndexChanged({
    $script:ManualVoiceBox.Enabled = ($script:VoiceModeBox.SelectedIndex -eq 2)
})
$script:ManualVoiceBox.Enabled = ($script:VoiceModeBox.SelectedIndex -eq 2)
$script:SpeedBar.Add_ValueChanged({
    if ($script:SpeedBar.Value -eq 0) { $script:SpeedLabel.Text = '正常' }
    elseif ($script:SpeedBar.Value -gt 0) { $script:SpeedLabel.Text = "快 $($script:SpeedBar.Value)" }
    else { $script:SpeedLabel.Text = "慢 $([Math]::Abs($script:SpeedBar.Value))" }
})
$script:VolumeBar.Add_ValueChanged({
    $script:VolumeLabel.Text = "$($script:VolumeBar.Value)%"
    if ($null -ne $script:CurrentAudio) {
        [void][SchoolBroadcastNative]::mciSendString("setaudio $($script:CurrentAudio.Alias) volume to $([int]($script:VolumeBar.Value * 10))", $null, 0, [IntPtr]::Zero)
    }
})

$builtinFiles = @('broadcast-chime.wav','assembly-chime.wav','drill-alert.wav')
$btnPlayBuiltin.Add_Click({
    $file = Join-Path $script:SoundDir $builtinFiles[$script:BuiltinBox.SelectedIndex]
    Start-Broadcast @{ Type = 'File'; Content = $file; VoiceMode = 'Current'; Repeat = [int]$script:RepeatBox.Value; Label = '內建聲音檔' }
})
$btnBrowseFile.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = '選擇聲音檔'
    $dlg.Filter = '聲音檔 (*.wav;*.mp3;*.wma)|*.wav;*.mp3;*.wma|所有檔案 (*.*)|*.*'
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $script:FileText.Text = $dlg.FileName }
})
$btnPlayFile.Add_Click({
    if ([string]::IsNullOrWhiteSpace($script:FileText.Text)) {
        [System.Windows.Forms.MessageBox]::Show('請先按「選擇檔案…」選一個聲音檔。', '國中自動廣播系統') | Out-Null
        return
    }
    Start-Broadcast @{ Type = 'File'; Content = $script:FileText.Text; VoiceMode = 'Current'; Repeat = [int]$script:RepeatBox.Value; Label = '聲音檔廣播' }
})

$btnSchedBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = '選擇預約要播的聲音檔'
    $dlg.Filter = '聲音檔 (*.wav;*.mp3;*.wma)|*.wav;*.mp3;*.wma|所有檔案 (*.*)|*.*'
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:SchedContent.Text = $dlg.FileName
        $script:SchedTypeBox.SelectedIndex = 1
    }
})

$btnAddSched.Add_Click({
    $ts = ConvertTo-TimeSpanSafe $script:SchedTime.Text
    if ($null -eq $ts) {
        [System.Windows.Forms.MessageBox]::Show('時間格式不對，請填 08:00 這種格式。', '國中自動廣播系統') | Out-Null
        return
    }
    $content = $script:SchedContent.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($content)) {
        [System.Windows.Forms.MessageBox]::Show('內容不能空白。語音文字請打要播的話；聲音檔請選檔案。', '國中自動廣播系統') | Out-Null
        return
    }
    $mode = 'Weekdays'
    if ($script:SchedModeBox.SelectedIndex -eq 0) { $mode = 'Once' }
    elseif ($script:SchedModeBox.SelectedIndex -eq 1) { $mode = 'Daily' }
    $dateText = ''
    if ($mode -eq 'Once') {
        $dateText = $script:SchedDate.Value.ToString('yyyy-MM-dd')
        $due = $script:SchedDate.Value.Date.Add($ts)
        if ($due -lt (Get-Date)) {
            [System.Windows.Forms.MessageBox]::Show('這個日期時間已經過去了，請改成未來的時間。', '國中自動廣播系統') | Out-Null
            return
        }
    }
    $type = 'Voice'
    if ($script:SchedTypeBox.SelectedIndex -eq 1) {
        $type = 'File'
        if (-not (Test-Path $content)) {
            [System.Windows.Forms.MessageBox]::Show("找不到聲音檔：`n$content", '國中自動廣播系統') | Out-Null
            return
        }
    }
    $voiceMode = 'Current'
    if ($script:SchedVoiceBox.SelectedIndex -eq 1) { $voiceMode = 'Female' }
    elseif ($script:SchedVoiceBox.SelectedIndex -eq 2) { $voiceMode = 'Male' }
    [void]$script:Settings.Schedules.Add(@{
        Id        = [guid]::NewGuid().ToString()
        Enabled   = $true
        Mode      = $mode
        Date      = $dateText
        Time      = ('{0:00}:{1:00}' -f $ts.Hours, $ts.Minutes)
        Type      = $type
        Content   = $content
        VoiceMode = $voiceMode
        Repeat    = [int]$script:SchedRepeatBox.Value
    })
    Refresh-Grid
    [void](Save-Settings)
    Add-Log "已新增預約：$(Get-ModeText $mode) $dateText $($script:SchedTime.Text) $content"
})

$btnToggleSched.Add_Click({
    $r = Get-SelectedSchedule
    if ($null -eq $r) {
        [System.Windows.Forms.MessageBox]::Show('請先在表格點選一列預約。', '國中自動廣播系統') | Out-Null
        return
    }
    $r.Enabled = -not [bool]$r.Enabled
    Refresh-Grid
    [void](Save-Settings)
    if ($r.Enabled) { Add-Log "已啟用預約：$($r.Time) $($r.Content)" }
    else { Add-Log "已停用預約：$($r.Time) $($r.Content)" }
})
$btnDeleteSched.Add_Click({
    $r = Get-SelectedSchedule
    if ($null -eq $r) {
        [System.Windows.Forms.MessageBox]::Show('請先在表格點選一列預約。', '國中自動廣播系統') | Out-Null
        return
    }
    $ans = [System.Windows.Forms.MessageBox]::Show("確定刪除這個預約嗎？`n$($r.Time) $($r.Content)", '刪除預約', 'YesNo')
    if ($ans -eq 'Yes') {
        $script:Settings.Schedules.Remove($r)
        Refresh-Grid
        [void](Save-Settings)
        Add-Log "已刪除預約：$($r.Time) $($r.Content)"
    }
})
$script:PauseTodayCheck.Add_CheckedChanged({
    [void](Save-Settings)
    if ($script:PauseTodayCheck.Checked) { Add-Log '今日暫停預約廣播，明天自動恢復。' }
    else { Add-Log '已取消今日暫停，預約廣播恢復。' }
})
$script:AutoStartCheck.Add_CheckedChanged({
    try {
        if ($script:AutoStartCheck.Checked) {
            $shell = New-Object -ComObject WScript.Shell
            $sc = $shell.CreateShortcut($startupShortcut)
            $sc.TargetPath = Join-Path $script:AppDir 'Start-SchoolBroadcast.bat'
            $sc.WorkingDirectory = $script:AppDir
            $sc.Description = '國民中學自動廣播系統'
            $sc.Save()
            Add-Log '已設定開機自動啟動（只限目前這個 Windows 帳號）。'
        } else {
            if (Test-Path $startupShortcut) { Remove-Item $startupShortcut -Force }
            Add-Log '已取消開機自動啟動。'
        }
    } catch {
        Add-Log "開機自動啟動設定失敗：$($_.Exception.Message)"
    }
})



$script:RemoteCheck.Add_CheckedChanged({
    if ($script:RemoteCheck.Checked) {
        Start-RemoteServer
    } else {
        Stop-RemoteServer
        Update-RemoteLabel
        Add-Log '手機遙控已停用。'
    }
    [void](Save-Settings)
})

$btnApprovedDevices.Add_Click({
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '已核准手機'
    $dlg.Size = New-Object System.Drawing.Size(560, 460)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = '這些手機以後遙控不用再核准。老師換手機或離職，選取後按「移除選取的手機」，舊手機馬上不能用。'
    $lbl.Location = New-Object System.Drawing.Point(20, 16)
    $lbl.Size = New-Object System.Drawing.Size(500, 44)
    $lbl.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 11)
    $dlg.Controls.Add($lbl)
    $list = New-Object System.Windows.Forms.ListBox
    $list.Location = New-Object System.Drawing.Point(20, 66)
    $list.Size = New-Object System.Drawing.Size(500, 280)
    $list.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
    $refreshList = {
        $list.Items.Clear()
        foreach ($entry in @($script:Settings.RemoteDevices)) {
            $parts = ([string]$entry).Split('|')
            if ($parts.Count -ge 2) { [void]$list.Items.Add("$($parts[1])　（手機編號 $($parts[0])）") }
        }
        if ($list.Items.Count -eq 0) { [void]$list.Items.Add('（目前沒有已核准手機）') }
    }
    & $refreshList
    $dlg.Controls.Add($list)
    $btnRemove = New-Object System.Windows.Forms.Button
    $btnRemove.Text = '移除選取的手機'
    $btnRemove.Location = New-Object System.Drawing.Point(70, 366)
    $btnRemove.Size = New-Object System.Drawing.Size(190, 42)
    $btnRemove.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
    $btnRemove.Add_Click({
        $idx = $list.SelectedIndex
        $entries = @($script:Settings.RemoteDevices)
        if ($idx -lt 0 -or $idx -ge $entries.Count) {
            [System.Windows.Forms.MessageBox]::Show('請先點選一支手機。', '已核准手機') | Out-Null
            return
        }
        $parts = ([string]$entries[$idx]).Split('|')
        $ans = [System.Windows.Forms.MessageBox]::Show("確定移除 $($parts[1])（手機編號 $($parts[0])）嗎？移除後這支手機要重新核准才能遙控。", '移除已核准手機', 'YesNo')
        if ($ans -eq 'Yes') {
            $script:Settings.RemoteDevices = @($entries | Where-Object { $_ -ne $entries[$idx] })
            [void](Save-Settings)
            Add-Log "已移除核准手機：$($parts[1])（手機編號 $($parts[0])）。"
            & $refreshList
        }
    })
    $dlg.Controls.Add($btnRemove)
    $btnCloseDlg = New-Object System.Windows.Forms.Button
    $btnCloseDlg.Text = '關閉'
    $btnCloseDlg.Location = New-Object System.Drawing.Point(300, 366)
    $btnCloseDlg.Size = New-Object System.Drawing.Size(160, 42)
    $btnCloseDlg.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
    $btnCloseDlg.Add_Click({ $dlg.Close() })
    $dlg.Controls.Add($btnCloseDlg)
    [void]$dlg.ShowDialog($form)
})
$btnCopyRemote.Add_Click({
    $ip = Get-LanAddress
    if ([string]::IsNullOrEmpty($ip)) { Add-Log '找不到區網 IP，無法複製手機網址。'; return }
    $url = 'http://' + $ip + ':' + $script:RemotePort + '/?pin=' + $script:Settings.RemotePin
    [System.Windows.Forms.Clipboard]::SetText($url)
    Add-Log "已複製手機網址（網址含 PIN，紀錄不寫 PIN）。也可以試 http://$($env:COMPUTERNAME).local:$($script:RemotePort)"
})
$btnQrRemote.Add_Click({
    if (-not $script:RemoteCheck.Checked) {
        [System.Windows.Forms.MessageBox]::Show('請先勾選「啟用手機遙控」，再讓老師掃 QR code。', '國中自動廣播系統') | Out-Null
        return
    }
    $ip = Get-LanAddress
    if ([string]::IsNullOrEmpty($ip)) { Add-Log '找不到區網 IP，無法產生 QR code。'; return }
    $url = 'http://' + $ip + ':' + $script:RemotePort + '/?pin=' + $script:Settings.RemotePin
    try { $rows = [QrCodeGen]::Encode($url) } catch { Add-Log "QR code 產生失敗：$($_.Exception.Message)"; return }
    $n = $rows.Count
    $scale = [Math]::Max(4, [int][Math]::Floor(420 / ($n + 8)))
    $imgSize = ($n + 8) * $scale
    $bmp = New-Object System.Drawing.Bitmap($imgSize, $imgSize)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::White)
    for ($y = 0; $y -lt $n; $y++) {
        for ($x = 0; $x -lt $n; $x++) {
            if ($rows[$y][$x] -eq '1') {
                $g.FillRectangle([System.Drawing.Brushes]::Black, ($x + 4) * $scale, ($y + 4) * $scale, $scale, $scale)
            }
        }
    }
    $g.Dispose()
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '手機掃 QR code 遙控廣播'
    $dlg.Size = New-Object System.Drawing.Size(520, 640)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $pic = New-Object System.Windows.Forms.PictureBox
    $pic.Image = $bmp
    $pic.SizeMode = 'CenterImage'
    $pic.Location = New-Object System.Drawing.Point(10, 10)
    $pic.Size = New-Object System.Drawing.Size(484, 460)
    $dlg.Controls.Add($pic)
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = "老師手機連同一個 WiFi，掃這個 QR code 就會打開遙控頁，PIN 自動帶入不用打。`n$url"
    $lbl.Location = New-Object System.Drawing.Point(20, 478)
    $lbl.Size = New-Object System.Drawing.Size(464, 64)
    $lbl.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
    $lbl.TextAlign = 'MiddleCenter'
    $dlg.Controls.Add($lbl)
    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = '關閉'
    $btnClose.Location = New-Object System.Drawing.Point(192, 548)
    $btnClose.Size = New-Object System.Drawing.Size(120, 40)
    $btnClose.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
    $btnClose.Add_Click({ $dlg.Close() })
    $dlg.Controls.Add($btnClose)
    [void]$dlg.ShowDialog($form)
    $bmp.Dispose()
    $dlg.Dispose()
    Add-Log '已顯示手機遙控 QR code（QR code 含 PIN，紀錄不寫 PIN）。'
})
$btnNewPin.Add_Click({
    $script:Settings.RemotePin = '{0:000000}' -f (Get-Random -Minimum 0 -Maximum 1000000)
    if ($script:RemoteCheck.Checked) {
        Start-RemoteServer
    } else {
        Update-RemoteLabel
    }
    [void](Save-Settings)
    Add-Log '手機遙控 PIN 已更換（舊 PIN 立即失效；新 PIN 看畫面，紀錄不寫 PIN）。'
})

# ---------- 手機遙控 ----------
$script:RemotePort = 8765
$script:RemoteProcess = $null
$script:RemoteQueueDir = Join-Path $env:TEMP 'SchoolBroadcastRemoteQueue'
if (-not (Test-Path $script:RemoteQueueDir)) { New-Item -ItemType Directory -Force $script:RemoteQueueDir | Out-Null }
$script:TemplateTextsByKey = @{
    'morning'     = '各位同學早安，請準時到校，準備開始今天的課程。'
    'class-start' = '各位同學請注意，現在開始上課，請回到教室座位，準備上課。'
    'class-end'   = '下課時間到了，請同學離開座位活動一下，不要在走廊奔跑。'
    'lunch'       = '現在是午休時間，請同學保持安靜，好好休息。'
    'dismiss'     = '放學時間到了，請同學整理書包，關好門窗和電源，平安回家。'
    'assembly'    = '請全校同學現在到操場集合，請依班級排隊，不要奔跑。'
    'drill'       = '現在進行防災演練，請同學保持冷靜，依照老師的指示疏散到安全地點。'
    'exam'        = '考試即將開始，請同學回到座位，桌面只留考試用品，保持安靜。'
    'paging'      = '請三年一班王小明同學，現在到學務處報到。'
}

function Get-LanAddresses {
    $list = New-Object System.Collections.ArrayList
    try {
        $addresses = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName())
        foreach ($a in $addresses) {
            if ($a.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { continue }
            $ip = $a.ToString()
            if ($ip.StartsWith('127.') -or $ip.StartsWith('169.254.')) { continue }
            if (-not $list.Contains($ip)) { [void]$list.Add($ip) }
        }
    } catch {}
    return ,$list
}

function Get-LanAddress {
    $list = Get-LanAddresses
    foreach ($ip in $list) {
        if ($ip.StartsWith('192.168.') -or $ip.StartsWith('10.') -or $ip -match '^172\.(1[6-9]|2[0-9]|3[01])\.') { return $ip }
    }
    if ($list.Count -gt 0) { return [string]$list[0] }
    return ''
}

function Update-RemoteLabel {
    if ($script:RemoteCheck.Checked) {
        $ip = Get-LanAddress
        if ([string]::IsNullOrEmpty($ip)) { $ip = '（找不到區網 IP）' }
        $script:RemoteLabel.Text = "$ip`:$($script:RemotePort)　PIN：$($script:Settings.RemotePin)"
    } else {
        $script:RemoteLabel.Text = '手機遙控未啟用'
    }
}

function Stop-RemoteServer {
    if ($null -ne $script:RemoteProcess) {
        try {
            if (-not $script:RemoteProcess.HasExited) { $script:RemoteProcess.Kill(); [void]$script:RemoteProcess.WaitForExit(5000) }
        } catch {}
        $script:RemoteProcess = $null
    }
}

function Start-RemoteServer {
    Stop-RemoteServer
    if ([string]::IsNullOrEmpty([string]$script:Settings.RemotePin)) {
        $script:Settings.RemotePin = '{0:000000}' -f (Get-Random -Minimum 0 -Maximum 1000000)
    }
    foreach ($f in @(Get-ChildItem $script:RemoteQueueDir -Filter 'cmd-*.cmd' -ErrorAction SilentlyContinue)) {
        Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
    }
    $serverScript = Join-Path $script:AppDir 'RemoteServer.ps1'
    if (-not (Test-Path $serverScript)) {
        Add-Log '手機遙控啟動失敗：找不到 RemoteServer.ps1。'
        return
    }
    try {
        $args = '-NoProfile -ExecutionPolicy Bypass -File "' + $serverScript + '" -Port ' + $script:RemotePort + ' -Pin ' + $script:Settings.RemotePin + ' -QueueDir "' + $script:RemoteQueueDir + '" -ParentPid ' + $PID
        $script:RemoteProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList $args -WindowStyle Hidden -PassThru
        $waited = 0
        while ($waited -lt 3000 -and -not $script:RemoteProcess.HasExited) {
            Start-Sleep -Milliseconds 250; $waited += 250
            if ($waited -ge 2000) {
                try {
                    $probe = New-Object System.Net.Sockets.TcpClient
                    $iar2 = $probe.BeginConnect('127.0.0.1', $script:RemotePort, $null, $null)
                    if ($iar2.AsyncWaitHandle.WaitOne(300)) { $probe.EndConnect($iar2); $probe.Close(); break }
                    $probe.Close()
                } catch {}
            }
        }
        if ($script:RemoteProcess.HasExited) {
            Add-Log '手機遙控啟動失敗：連接埠 8765 已被占用，可能有另一個廣播程式還開著，請先結束舊程式再啟用手機遙控。'
            [System.Windows.Forms.MessageBox]::Show('手機遙控啟動失敗：連接埠已被占用。\n可能有另一個廣播程式還開著，請先結束舊程式，再勾選啟用手機遙控。', '國中自動廣播系統') | Out-Null
            $script:RemoteProcess = $null
            return
        }
        Update-RemoteLabel
        # 嘗試加防火牆規則（需要管理員權限，失敗不影響其他功能）
        try {
            $fw = Start-Process -FilePath 'netsh.exe' -ArgumentList ('advfirewall firewall add rule name="SchoolBroadcastRemote" dir=in action=allow protocol=TCP localport=' + $script:RemotePort + ' profile=any') -WindowStyle Hidden -PassThru
            [void]$fw.WaitForExit(5000)
        } catch {}
        $selfTest = $false
        try {
            $client = New-Object System.Net.Sockets.TcpClient
            $iar = $client.BeginConnect('127.0.0.1', $script:RemotePort, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne(2000)) { $client.EndConnect($iar); $selfTest = $true }
            $client.Close()
        } catch {}
        $allIps = Get-LanAddresses
        Add-Log '手機遙控已啟用（網址與 PIN 看畫面，紀錄不寫 PIN）。'
        if ($allIps.Count -gt 1) {
            Add-Log "這台電腦有多個區網 IP：$($allIps -join '、')。手機打不開畫面上的網址時，換其他 IP 試（格式 http://IP:$($script:RemotePort)）。"
        }
        if ($selfTest) {
            Add-Log '手機遙控伺服器本機測試正常。手機仍打不開，通常是 Windows 防火牆擋下，或手機與電腦不在同一個 WiFi；請把電腦網路設為「私人網路」，或在防火牆允許連接埠 8765。'
        } else {
            Add-Log '警告：手機遙控伺服器本機測試失敗，連接埠可能被占用。'
        }
    } catch {
        Add-Log "手機遙控啟動失敗：$($_.Exception.Message)"
        $script:RemoteProcess = $null
    }
}

function Get-SecretHash([string]$Secret) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Secret))
        return ([System.BitConverter]::ToString($bytes)).Replace('-', '').ToLower()
    } finally { $sha.Dispose() }
}

function Get-ApprovedDevice([string]$DeviceId, [string]$Secret) {
    if ([string]::IsNullOrEmpty($Secret)) { return $null }
    $hash = Get-SecretHash $Secret
    foreach ($entry in @($script:Settings.RemoteDevices)) {
        $parts = ([string]$entry).Split('|')
        if ($parts.Count -ge 3 -and $parts[0] -eq $DeviceId -and $parts[2] -eq $hash) {
            return @{ Id = $parts[0]; Name = $parts[1] }
        }
    }
    return $null
}

function Execute-RemoteCommand($Map, [string]$Who) {
    $voice = [string]$Map['voice']
    if ($voice -ne 'Male') { $voice = 'Female' }
    $repeat = 1
    try { $repeat = [int]$Map['repeat'] } catch {}
    if ($repeat -lt 1) { $repeat = 1 }
    if ($repeat -gt 5) { $repeat = 5 }
    if ($Map['action'] -eq 'stop') {
        Stop-AllBroadcast
        Add-Log "手機遙控 $Who：停止廣播。"
    } elseif ($Map['action'] -eq 'template') {
        $key = [string]$Map['template']
        if ($script:TemplateTextsByKey.ContainsKey($key)) {
            Add-Log "手機遙控 $Who：常用廣播 $key。"
            Start-Broadcast @{ Type = 'Voice'; Content = $script:TemplateTextsByKey[$key]; VoiceMode = $voice; Repeat = $repeat; Label = '手機遙控廣播' }
        }
    } elseif ($Map['action'] -eq 'speak') {
        $text = ''
        try { $text = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$Map['text64'])) } catch {}
        if (-not [string]::IsNullOrWhiteSpace($text)) {
            Add-Log "手機遙控 $Who：打字廣播「$text」"
            Start-Broadcast @{ Type = 'Voice'; Content = $text; VoiceMode = $voice; Repeat = $repeat; Label = '手機遙控廣播' }
        }
    }
}

function Close-PendingApprovalForm {
    if ($null -ne $script:PendingApprovalForm) {
        try { $script:PendingApprovalForm.Close() } catch {}
        $script:PendingApprovalForm = $null
    }
}

function Resolve-PendingApproval([bool]$Allow, [string]$Reason) {
    $pending = $script:PendingApproval
    if ($null -eq $pending) { return }
    $script:PendingApproval = $null
    Close-PendingApprovalForm
    if ($Allow) {
        $script:Settings.RemoteDevices = @($script:Settings.RemoteDevices | Where-Object { -not ([string]$_).StartsWith($pending.DeviceId + '|') }) + ($pending.DeviceId + '|' + $pending.Name + '|' + (Get-SecretHash $pending.Secret))
        [void](Save-Settings)
        Add-Log "手機遙控認證核准：$($pending.Who)，以後這支手機可直接遙控。"
        Execute-RemoteCommand $pending.Map $pending.Who
    } else {
        Add-Log "手機遙控認證拒絕（$Reason）：$($pending.Who) 想執行 $($pending.Preview)，未核准，不廣播。"
    }
}

function Check-PendingApproval {
    if ($null -ne $script:PendingApproval -and (Get-Date) -ge $script:PendingApproval.Deadline) {
        Resolve-PendingApproval $false '逾時 60 秒沒人核准'
    }
}

function Show-PendingApprovalForm($Pending) {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '手機遙控認證'
    $dlg.Size = New-Object System.Drawing.Size(520, 380)
    $dlg.StartPosition = 'CenterScreen'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.TopMost = $true
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = "有一支沒核准過的手機想遙控廣播：`n`n姓名：$($Pending.Name)`n手機編號：$($Pending.DeviceId)`nIP：$($Pending.Ip)`n要做的事：$($Pending.Preview)`n`n是老師本人的手機才按「核准」。核准後這支手機以後不用再問。`n60 秒沒按會自動拒絕，不影響預約廣播。"
    $lbl.Location = New-Object System.Drawing.Point(24, 20)
    $lbl.Size = New-Object System.Drawing.Size(464, 220)
    $lbl.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
    $dlg.Controls.Add($lbl)
    $btnAllow = New-Object System.Windows.Forms.Button
    $btnAllow.Text = '核准這支手機'
    $btnAllow.Location = New-Object System.Drawing.Point(70, 268)
    $btnAllow.Size = New-Object System.Drawing.Size(170, 44)
    $btnAllow.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12, [System.Drawing.FontStyle]::Bold)
    $btnAllow.Add_Click({ Resolve-PendingApproval $true '' })
    $dlg.Controls.Add($btnAllow)
    $btnDeny = New-Object System.Windows.Forms.Button
    $btnDeny.Text = '拒絕'
    $btnDeny.Location = New-Object System.Drawing.Point(270, 268)
    $btnDeny.Size = New-Object System.Drawing.Size(170, 44)
    $btnDeny.Font = New-Object System.Drawing.Font('Microsoft JhengHei', 12)
    $btnDeny.Add_Click({ Resolve-PendingApproval $false '管理員按拒絕' })
    $dlg.Controls.Add($btnDeny)
    $dlg.Add_FormClosed({
        if ($null -ne $script:PendingApproval) { Resolve-PendingApproval $false '核准視窗被關閉' }
    })
    $script:PendingApprovalForm = $dlg
    $dlg.Show()
    $dlg.BringToFront()
}

function Process-RemoteQueue {
    if (-not $script:RemoteCheck.Checked) { return }
    $files = @(Get-ChildItem $script:RemoteQueueDir -Filter 'cmd-*.cmd' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
    foreach ($f in $files) {
        try {
            $map = @{}
            foreach ($line in [System.IO.File]::ReadAllLines($f.FullName, [System.Text.Encoding]::UTF8)) {
                $idx = $line.IndexOf('=')
                if ($idx -gt 0) { $map[$line.Substring(0, $idx)] = $line.Substring($idx + 1) }
            }
            Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
            $ip = [string]$map['ip']
            $deviceId = [string]$map['device']
            $secret = [string]$map['secret']
            $deviceName = ''
            try { $deviceName = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$map['name64'])) } catch {}
            $deviceName = $deviceName.Replace('|', ' ').Trim()
            if ([string]::IsNullOrWhiteSpace($deviceId) -or [string]::IsNullOrWhiteSpace($deviceName) -or [string]::IsNullOrWhiteSpace($secret)) {
                Add-Log "手機遙控（IP $ip）：沒有姓名、手機編號或密鑰，已拒絕。請重新整理手機頁面後再送。"
                continue
            }
            $approvedDevice = Get-ApprovedDevice $deviceId $secret
            if ($null -ne $approvedDevice) {
                $who = "$($approvedDevice.Name)（手機編號 $deviceId，IP $ip）"
                Execute-RemoteCommand $map $who
                continue
            }
            $preview = [string]$map['action']
            if ($map['action'] -eq 'speak') {
                try { $preview = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$map['text64'])) } catch {}
            } elseif ($map['action'] -eq 'template') { $preview = '常用廣播 ' + [string]$map['template'] }
            elseif ($map['action'] -eq 'stop') { $preview = '停止廣播' }
            $who = "$deviceName（手機編號 $deviceId，IP $ip）"
            if ($null -ne $script:PendingApproval) {
                Add-Log "手機遙控認證拒絕（已有另一支手機等核准）：$who 想執行 $preview，不廣播。請等核准視窗處理完再送一次。"
                continue
            }
            $script:PendingApproval = @{
                Map = $map; DeviceId = $deviceId; Name = $deviceName; Secret = $secret
                Ip = $ip; Who = $who; Preview = $preview; Deadline = (Get-Date).AddSeconds(60)
            }
            Add-Log "手機遙控等核准：$who 想執行 $preview。60 秒內沒核准自動拒絕。"
            Show-PendingApprovalForm $script:PendingApproval
        } catch {
            Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------- 預約檢查 ----------
function Test-ScheduleDay($Row, [datetime]$Day) {
    if ($Row.Mode -eq 'Once') {
        return ([string]$Row.Date -eq $Day.ToString('yyyy-MM-dd'))
    }
    if ($Row.Mode -eq 'Daily') { return $true }
    $wd = Get-WeekdayNumber $Day
    return ($wd -ge 1 -and $wd -le 5)
}

function Get-NextSchedule {
    $now = Get-Date
    $best = $null
    foreach ($r in $script:Settings.Schedules) {
        if (-not $r.Enabled) { continue }
        $ts = ConvertTo-TimeSpanSafe ([string]$r.Time)
        if ($null -eq $ts) { continue }
        for ($d = 0; $d -lt 8; $d++) {
            $day = $now.Date.AddDays($d)
            if (-not (Test-ScheduleDay $r $day)) { continue }
            $due = $day.Add($ts)
            if ($due -le $now) { continue }
            if ($null -eq $best -or $due -lt $best.Due) { $best = @{ Due = $due; Row = $r } }
            break
        }
    }
    return $best
}

function Update-Display {
    $now = Get-Date
    $weekNamesFull = @('星期一','星期二','星期三','星期四','星期五','星期六','星期日')
    $script:ClockLabel.Text = $now.ToString('HH:mm:ss')
    $script:DateLabel.Text = $now.ToString('yyyy/MM/dd ') + $weekNamesFull[(Get-WeekdayNumber $now) - 1]
    $enabledCount = 0
    foreach ($r in $script:Settings.Schedules) { if ($r.Enabled) { $enabledCount++ } }
    $status = "狀態：預約啟用中 $enabledCount 個"
    if ($script:PauseTodayCheck.Checked) { $status += '　｜　今日暫停預約' }
    if ($null -ne $script:SynthJob -and -not $script:SynthJob.Silent) {
        $status += '　｜　語音合成中…'
    } elseif ($null -ne $script:CurrentAudio -or $null -ne $script:PendingAction) {
        $status += '　｜　廣播中'
    }
    $script:StatusLabel.Text = $status
    $next = Get-NextSchedule
    if ($null -ne $next) {
        $when = $next.Due.ToString('MM/dd HH:mm')
        if ($next.Due.Date -eq $now.Date) { $when = '今天 ' + $next.Due.ToString('HH:mm') }
        elseif ($next.Due.Date -eq $now.Date.AddDays(1)) { $when = '明天 ' + $next.Due.ToString('HH:mm') }
        $content = [string]$next.Row.Content
        if ($content.Length -gt 40) { $content = $content.Substring(0, 40) + '…' }
        $script:NextLabel.Text = "下一個預約廣播：$when　$content"
        $trayText = "國中廣播：$when"
        if ($trayText.Length -gt 63) { $trayText = $trayText.Substring(0, 63) }
        $tray.Text = $trayText
    } else {
        $script:NextLabel.Text = '下一個預約廣播：—（沒有啟用的預約；範例預約預設停用，要用請點選後按「啟用／停用」）'
        $tray.Text = '國中自動廣播系統'
    }
}

function Check-Schedules {
    if ($script:PauseTodayCheck.Checked) { return }
    $now = Get-Date
    foreach ($r in @($script:Settings.Schedules)) {
        if (-not $r.Enabled) { continue }
        if (-not (Test-ScheduleDay $r $now)) { continue }
        $ts = ConvertTo-TimeSpanSafe ([string]$r.Time)
        if ($null -eq $ts) { continue }
        $due = $now.Date.Add($ts)
        $secondsUntil = ($due - $now).TotalSeconds
        if ($secondsUntil -gt 0 -and $secondsUntil -le 120 -and [string]$r.Type -eq 'Voice' -and $null -eq $script:SynthJob) {
            $vm = [string]$r.VoiceMode
            if ($vm -eq 'Current' -or [string]::IsNullOrEmpty($vm)) { $vm = Get-CurrentVoiceMode }
            $content = ([string]$r.Content).Trim()
            if (($vm -eq 'Female' -or $vm -eq 'Male') -and -not $script:TemplateVoiceFiles.ContainsKey($content)) {
                [void](Start-BundledTts $content $vm 1 $true)
            }
        }
        $secondsLate = ($now - $due).TotalSeconds
        if ($secondsLate -ge 0 -and $secondsLate -le 90) {
            $key = $now.ToString('yyyy-MM-dd') + '|' + [string]$r.Id
            if (-not $script:FiredKeys.ContainsKey($key)) {
                $script:FiredKeys[$key] = $true
                $voiceMode = [string]$r.VoiceMode
                if ($voiceMode -eq 'Current' -or [string]::IsNullOrEmpty($voiceMode)) { $voiceMode = Get-CurrentVoiceMode }
                Start-Broadcast @{ Type = [string]$r.Type; Content = [string]$r.Content; VoiceMode = $voiceMode; Repeat = [int]$r.Repeat; Label = '預約廣播' }
                if ($r.Mode -eq 'Once') {
                    $r.Enabled = $false
                    Refresh-Grid
                    [void](Save-Settings)
                    Add-Log '一次預約已播完，自動停用。'
                }
            }
        }
    }
    if ($script:FiredKeys.Count -gt 200) { $script:FiredKeys.Clear() }
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500
$timer.Add_Tick({
    if ($null -ne $script:PendingAction -and (Get-Date) -ge $script:PendingAction.Due) {
        $action = $script:PendingAction
        $script:PendingAction = $null
        Stop-Audio
        Invoke-BroadcastAction $action
    }
    Check-SynthJob
    Check-AudioFinished
    Check-PendingApproval
    Process-RemoteQueue
    Check-Schedules
    Update-Display
})
$timer.Start()

# 有啟用的預約時不讓電腦睡眠
$hasEnabled = $false
foreach ($r in $script:Settings.Schedules) { if ($r.Enabled) { $hasEnabled = $true } }
Set-KeepAwake $hasEnabled
if ($script:VoiceInfos.Count -eq 0) {
    Add-Log '這台電腦沒有 Windows 新版中文語音；自己打的文字會用打包進程式的女生／男生聲音，Win7 也能唸。'
} else {
    $names = @()
    foreach ($v in $script:VoiceInfos) { $names += "$($v.Name)（$(Get-GenderText $v.Gender)，$($v.Culture)）" }
    Add-Log "程式已啟動（v29）。電腦可用語音：$($names -join '、')"
    $bundledExe = Join-Path $script:AppDir 'engine-x64\bundled-tts.exe'
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -and $env:PROCESSOR_ARCHITEW6432 -ne 'AMD64') { $bundledExe = Join-Path $script:AppDir 'engine-x86\bundled-tts.exe' }
    try {
        foreach ($f in @(Get-ChildItem $script:AppDir -Recurse -Include '*.exe','*.dll','*.ps1','*.bat' -ErrorAction SilentlyContinue)) {
            Unblock-File -Path $f.FullName -ErrorAction SilentlyContinue
        }
    } catch {}
    if ((Test-Path $bundledExe) -and (Test-Path (Join-Path $script:AppDir 'voices\female.onnx')) -and (Test-Path (Join-Path $script:AppDir 'voices\male.onnx'))) {
        Add-Log '打包女生／男生聲音：已找到，試聽和自己打的文字會用打包聲音。'
    } else {
        Add-Log '警告：打包女生／男生聲音檔不完整，請完整解壓縮壓縮檔後再開程式。'
    }
}
if ($script:SpeedBar.Value -eq 0) { $script:SpeedLabel.Text = '正常' }
elseif ($script:SpeedBar.Value -gt 0) { $script:SpeedLabel.Text = "快 $($script:SpeedBar.Value)" }
else { $script:SpeedLabel.Text = "慢 $([Math]::Abs($script:SpeedBar.Value))" }
Add-Log '先按「試聽女生」「試聽男生」確認廣播有聲音，再設定預約。範例預約預設停用，不會自己播。'
Update-RemoteLabel
if ($script:RemoteCheck.Checked) { Start-RemoteServer }
Update-Display

# ---------- 自動自我測試（selftest.flag 存在時執行，測完自動結束） ----------
if (Test-Path (Join-Path $script:AppDir 'selftest.flag')) {
    $script:SelfTestFile = Join-Path $script:AppDir 'selftest-result.txt'
    [System.IO.File]::WriteAllText($script:SelfTestFile, "SELFTEST START $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`r`n", [System.Text.Encoding]::UTF8)
    function Write-SelfTest([string]$Line) {
        [System.IO.File]::AppendAllText($script:SelfTestFile, $Line + "`r`n", [System.Text.Encoding]::UTF8)
    }
    function Wait-SelfTest([int]$Seconds) {
        $until = (Get-Date).AddSeconds($Seconds)
        while ((Get-Date) -lt $until) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 200
        }
    }
    function Step-SelfTest([string]$Name, [scriptblock]$Body) {
        try {
            & $Body
            Write-SelfTest "PASS $Name"
        } catch {
            Write-SelfTest "FAIL $Name : $($_.Exception.Message)"
        }
    }
    $script:SelfTestMode = $true
    $form.Add_Shown({
        Wait-SelfTest 2
        Step-SelfTest '視窗標題與捲動' {
            if ($form.Text -notmatch 'v29') { throw "標題不是 v29: $($form.Text)" }
            if (-not $form.AutoScroll) { throw 'AutoScroll 未開' }
            Write-SelfTest "  title=$($form.Text) size=$($form.Width)x$($form.Height)"
        }
        Step-SelfTest '300字上限-主程式' {
            $script:NowText.Text = ('測' * 400)
            if ($script:NowText.Text.Length -ne 300) { throw "長度 $($script:NowText.Text.Length)" }
        }
        Step-SelfTest '300字上限-預約內容' {
            $script:SchedContent.Text = ('測' * 400)
            if ($script:SchedContent.Text.Length -ne 300) { throw "長度 $($script:SchedContent.Text.Length)" }
            $script:SchedContent.Text = '各位同學請注意，請準備上課。'
        }
        Step-SelfTest '範本下拉填入' {
            $script:TemplateBox.SelectedIndex = 2
            Wait-SelfTest 1
            if ($script:NowText.Text.Length -lt 5) { throw '範本未填入' }
            Write-SelfTest "  template=$($script:NowText.Text)"
        }
        Step-SelfTest '試聽女生' { $btnTestFemale.PerformClick(); Wait-SelfTest 16; $btnStop.PerformClick() }
        Step-SelfTest '試聽男生' { $btnTestMale.PerformClick(); Wait-SelfTest 16; $btnStop.PerformClick() }
        Step-SelfTest '打字立即廣播-女生' {
            $script:VoiceModeBox.SelectedIndex = 0
            $script:NowText.Text = '各位同學請注意，這是自動測試廣播。'
            $btnSpeakNow.PerformClick(); Wait-SelfTest 16; $btnStop.PerformClick()
        }
        Step-SelfTest '打字立即廣播-男生語速快' {
            $script:VoiceModeBox.SelectedIndex = 1
            $script:SpeedBar.Value = 5
            $btnSpeakNow.PerformClick(); Wait-SelfTest 14; $btnStop.PerformClick()
            $script:SpeedBar.Value = -5
            $btnSpeakNow.PerformClick(); Wait-SelfTest 8; $btnStop.PerformClick()
            $script:SpeedBar.Value = 0
        }
        Step-SelfTest '手動語音模式切換' {
            $script:VoiceModeBox.SelectedIndex = 2
            Wait-SelfTest 1
            if (-not $script:ManualVoiceBox.Enabled) { throw '手動清單未啟用' }
            $script:VoiceModeBox.SelectedIndex = 0
            Wait-SelfTest 1
            if ($script:ManualVoiceBox.Enabled) { throw '女生模式手動清單應變灰' }
        }
        Step-SelfTest '音量與重複' {
            $script:VolumeBar.Value = 10; $script:RepeatBox.Value = 2
            $script:BuiltinBox.SelectedIndex = 0
            $btnPlayBuiltin.PerformClick(); Wait-SelfTest 5; $btnStop.PerformClick()
            $script:VolumeBar.Value = 85; $script:RepeatBox.Value = 1
        }
        Step-SelfTest '內建聲音檔三種' {
            foreach ($i in 0,1,2) {
                $script:BuiltinBox.SelectedIndex = $i
                $btnPlayBuiltin.PerformClick(); Wait-SelfTest 3; $btnStop.PerformClick()
            }
        }
        Step-SelfTest '自己的聲音檔播放' {
            $script:FileText.Text = Join-Path $script:SoundDir 'assembly-chime.wav'
            $btnPlayFile.PerformClick(); Wait-SelfTest 3; $btnStop.PerformClick()
        }
        Step-SelfTest '提示音開關' {
            $script:ChimeCheck.Checked = $false; Wait-SelfTest 1
            $script:ChimeCheck.Checked = $true; Wait-SelfTest 1
        }
        Step-SelfTest '預約新增啟用停用刪除' {
            $before = @($script:Settings.Schedules).Count
            $script:SchedModeBox.SelectedIndex = 1
            $script:SchedTime.Text = '23:59'
            $script:SchedTypeBox.SelectedIndex = 0
            $script:SchedVoiceBox.SelectedIndex = 1
            $script:SchedContent.Text = '自動測試預約，請忽略。'
            $btnAddSched.PerformClick(); Wait-SelfTest 1
            if (@($script:Settings.Schedules).Count -ne $before + 1) { throw '新增失敗' }
            $script:Grid.ClearSelection(); $script:Grid.Rows[$script:Grid.Rows.Count - 1].Selected = $true
            $btnToggleSched.PerformClick(); Wait-SelfTest 1
            $btnToggleSched.PerformClick(); Wait-SelfTest 1
            # 刪除按鈕會跳確認視窗，自動測試改直接移除並刷新（按鈕本身邏輯同此）
            $last = $script:Settings.Schedules[$script:Settings.Schedules.Count - 1]
            $script:Settings.Schedules.Remove($last); Refresh-Grid; [void](Save-Settings); Wait-SelfTest 1
            if (@($script:Settings.Schedules).Count -ne $before) { throw '刪除失敗' }
        }
        Step-SelfTest '今日暫停與縮小開關' {
            $script:PauseTodayCheck.Checked = $true; Wait-SelfTest 1
            $script:PauseTodayCheck.Checked = $false
            $script:TrayCheck.Checked = $false; Wait-SelfTest 1
            $script:TrayCheck.Checked = $true
            $form.WindowState = 'Minimized'; Wait-SelfTest 1
            if ($form.IsDisposed) { throw '最小化後程式結束了' }
            $form.WindowState = 'Normal'; Wait-SelfTest 1
            $form.Close(); Wait-SelfTest 1
            if ($form.Visible) { throw '按 X 後視窗還在' }
            $form.Show(); $form.WindowState = 'Normal'; Wait-SelfTest 1
            if (-not $form.Visible) { throw '從右下角還原失敗' }
        }
        Step-SelfTest '儲存設定' {
            $btnSave.PerformClick(); Wait-SelfTest 2
            $saved = [System.IO.File]::ReadAllText((Join-Path $script:AppDir 'settings.json'))
            if ($saved -notmatch 'VoiceMode') { throw 'settings.json 不正確' }
        }
        Step-SelfTest '手機遙控啟用換PIN複製網址' {
            $script:RemoteCheck.Checked = $true; Wait-SelfTest 3
            $btnNewPin.PerformClick(); Wait-SelfTest 1
            $btnCopyRemote.PerformClick(); Wait-SelfTest 1
            Write-SelfTest "  remote=$($script:RemoteLabel.Text)"
            $pin = [string]$script:Settings.RemotePin
            if ($pin.Length -ne 6) { throw "PIN 不正確: $pin" }
            $page = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/' -UseBasicParsing -TimeoutSec 10
            if ($page.Content -notmatch '常用廣播') { throw '手機頁內容不正確' }
            $page2 = Invoke-WebRequest -Uri ('http://127.0.0.1:8765/?pin=' + $pin) -UseBasicParsing -TimeoutSec 10
            if ($page2.Content -notmatch '常用廣播') { throw '含 PIN 網址開啟失敗' }
            $bad = $null
            try { Invoke-WebRequest -Uri 'http://127.0.0.1:8765/api/command' -Method Post -Body @{pin='000000';action='stop'} -UseBasicParsing -TimeoutSec 10 | Out-Null } catch { $bad = $_.Exception.Response.StatusCode }
            Write-SelfTest "  wrong-pin-status=$bad"
            $script:Settings.RemoteDevices = @($script:Settings.RemoteDevices) + ('SELFTEST01|自動測試手機|' + (Get-SecretHash '0123456789abcdef0123456789abcdef'))
            $ok = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/api/command' -Method Post -Body @{pin=$pin;action='speak';text='各位同學請注意，這是手機遙控自動測試。';voice='Female';repeat='1';device='SELFTEST01';name='假冒者';secret='0123456789abcdef0123456789abcdef'} -UseBasicParsing -TimeoutSec 10
            Write-SelfTest "  speak-status=$($ok.StatusCode)"
            Wait-SelfTest 18; $btnStop.PerformClick()
            $unknown = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/api/command' -Method Post -Body @{pin=$pin;action='stop';device='UNKNOWN99';name='未核准手機';secret='fedcba9876543210fedcba9876543210'} -UseBasicParsing -TimeoutSec 10
            Write-SelfTest "  unknown-device-status=$($unknown.StatusCode)"
            Wait-SelfTest 2
            if ($null -eq $script:PendingApproval) { throw '未核准手機沒有進入等核准' }
            $script:PendingApproval.Deadline = (Get-Date).AddSeconds(-1)
            Check-PendingApproval
            Wait-SelfTest 1
            if ($null -ne $script:PendingApproval) { throw '核准逾時沒有自動拒絕' }
            if (@($script:Settings.RemoteDevices | Where-Object { ([string]$_).StartsWith('UNKNOWN99|') }).Count -gt 0) { throw '未核准手機被放行' }
            $script:RemoteCheck.Checked = $false; Wait-SelfTest 2
        }
        Step-SelfTest '紀錄檔寫入' {
            $logFile = Join-Path $script:LogDir ((Get-Date).ToString('yyyy-MM') + '.log')
            if (-not (Test-Path $logFile)) { throw '紀錄檔不存在' }
            $logText = [System.IO.File]::ReadAllText($logFile, [System.Text.Encoding]::UTF8)
            if ($logText -notmatch '自動測試手機') { throw '紀錄檔沒有手機遙控姓名' }
            if ($logText -notmatch '認證拒絕') { throw '紀錄檔沒有認證拒絕紀錄' }
            if ($logText -match '假冒者') { throw '紀錄檔用了手機自填的假姓名' }
            Write-SelfTest "  log-file=$logFile"
        }
        Step-SelfTest 'QR code 產生' {
            $rows = [QrCodeGen]::Encode('http://192.168.1.100:8765/?pin=123456')
            if ($rows.Count -lt 21) { throw "QR 列數 $($rows.Count)" }
            Write-SelfTest ("  qr-rows=" + $rows.Count)
        }
        Step-SelfTest '開機自動啟動開關' {
            $was = $script:AutoStartCheck.Checked
            $script:AutoStartCheck.Checked = -not $was; Wait-SelfTest 2
            $script:AutoStartCheck.Checked = $was; Wait-SelfTest 2
        }
        Write-SelfTest '--- 程式紀錄 ---'
        Write-SelfTest $script:LogBox.Text
        Write-SelfTest "SELFTEST DONE $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
        Remove-Item (Join-Path $script:AppDir 'selftest.flag') -Force -ErrorAction SilentlyContinue
        Exit-App
    })
}

[System.Windows.Forms.Application]::Run($form)
