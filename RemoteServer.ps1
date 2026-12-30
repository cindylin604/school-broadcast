# 國中自動廣播系統 - 手機遙控伺服器（由主程式啟動，老師不用直接開這個檔）
# 只在同一個 WiFi/區網內使用，需要 PIN 才能下指令。指令寫成檔案交給主程式執行。
param(
    [int]$Port = 8765,
    [string]$Pin = '',
    [string]$QueueDir = '',
    [int]$ParentPid = 0
)
$ErrorActionPreference = 'Continue'
if ([string]::IsNullOrEmpty($QueueDir)) {
    $QueueDir = Join-Path $env:TEMP 'SchoolBroadcastRemoteQueue'
}
if (-not (Test-Path $QueueDir)) { New-Item -ItemType Directory -Force $QueueDir | Out-Null }

$html = @'
<!DOCTYPE html>
<html lang="zh-Hant">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>國中廣播遙控</title>
<style>
body{font-family:"Microsoft JhengHei",sans-serif;background:#f4f7fb;margin:0;padding:16px;color:#16324f}
h1{font-size:22px;margin:4px 0 12px}
.card{background:#fff;border-radius:14px;padding:14px;margin-bottom:14px;box-shadow:0 1px 4px rgba(0,0,0,.08)}
label{font-weight:bold;display:block;margin:8px 0 6px}
input,textarea,select{width:100%;box-sizing:border-box;font-size:17px;padding:10px;border:1px solid #b9c7d6;border-radius:10px}
textarea{height:90px}
.row{display:flex;gap:10px}
.row>*{flex:1}
button{font-size:17px;padding:13px 8px;border:0;border-radius:12px;background:#e8eff7;color:#16324f;cursor:pointer}
button:active{filter:brightness(.94)}
.big{background:#14784a;color:#fff;font-weight:bold;width:100%}
.stop{background:#c0392b;color:#fff;font-weight:bold;width:100%}
.grid{display:grid;grid-template-columns:1fr 1fr 1fr;gap:9px}
.sel{background:#1d5fa8;color:#fff;font-weight:bold}
#msg{min-height:24px;font-weight:bold;color:#14784a}
small{color:#5a7186}
</style>
</head>
<body>
<h1>國民中學廣播遙控</h1>
<div class="card">
<label>你的姓名（第一次填，之後這支手機會記住）</label>
<input id="name" autocomplete="name" placeholder="例如 王小明老師">
<small id="deviceInfo"></small>
<label>PIN（看廣播電腦畫面上的數字）</label>
<input id="pin" inputmode="numeric" autocomplete="off" placeholder="例如 123456">
<label>聲音</label>
<div class="row">
<button id="btnF" class="sel" onclick="setVoice('Female')">女生聲音</button>
<button id="btnM" onclick="setVoice('Male')">男生聲音</button>
</div>
<label>重複次數</label>
<select id="repeat"><option>1</option><option>2</option><option>3</option><option>4</option><option>5</option></select>
</div>
<div class="card">
<label>常用廣播（點了先看內容，再按下方立即廣播）</label>
<div class="grid">
<button onclick="sendTemplate('morning')">上學提醒</button>
<button onclick="sendTemplate('class-start')">上課提醒</button>
<button onclick="sendTemplate('class-end')">下課提醒</button>
<button onclick="sendTemplate('lunch')">午休提醒</button>
<button onclick="sendTemplate('dismiss')">放學提醒</button>
<button onclick="sendTemplate('assembly')">全校集合</button>
<button onclick="sendTemplate('drill')">防災演練</button>
<button onclick="sendTemplate('exam')">考試提醒</button>
<button onclick="sendTemplate('paging')">尋人範例</button>
</div>
</div>
<div class="card">
<label>自己打字廣播</label>
<textarea id="text" placeholder="輸入要廣播的話"></textarea>
<p><button class="big" onclick="sendText()">立即廣播</button></p>
<p><button class="stop" onclick="sendStop()">停止廣播</button></p>
<div id="msg"></div>
<small>手機和廣播電腦要在同一個 WiFi。PIN 不要給學生。</small>
</div>
<script>
var voice='Female';
function setVoice(v){voice=v;document.getElementById('btnF').className=(v==='Female'?'sel':'');document.getElementById('btnM').className=(v==='Male'?'sel':'');}
function getDeviceId(){try{var id=localStorage.getItem('bcastDeviceId');if(!id){id='';var chars='ABCDEFGHJKMNPQRSTUVWXYZ23456789';for(var i=0;i<8;i++){id+=chars.charAt(Math.floor(Math.random()*chars.length));}localStorage.setItem('bcastDeviceId',id);}return id;}catch(e){return 'UNKNOWN';}}
function getDeviceSecret(){try{var sec=localStorage.getItem('bcastDeviceSecret');if(!sec){var arr=new Uint8Array(16);if(window.crypto&&crypto.getRandomValues){crypto.getRandomValues(arr);}else{for(var i=0;i<16;i++){arr[i]=Math.floor(Math.random()*256);}}sec='';for(var j=0;j<16;j++){sec+=('0'+arr[j].toString(16)).slice(-2);}localStorage.setItem('bcastDeviceSecret',sec);}return sec;}catch(e){return '';}}
function post(data){
  var name=document.getElementById('name').value.trim();
  if(!name){document.getElementById('msg').textContent='請先填你的姓名，廣播紀錄才知道是誰播的。';document.getElementById('name').focus();return;}
  try{localStorage.setItem('bcastName',name);}catch(e){}
  data.name=name;
  data.device=getDeviceId();
  data.secret=getDeviceSecret();
  data.pin=document.getElementById('pin').value.trim();
  data.voice=voice;
  data.repeat=document.getElementById('repeat').value;
  var body=Object.keys(data).map(function(k){return encodeURIComponent(k)+'='+encodeURIComponent(data[k]);}).join('&');
  var msg=document.getElementById('msg');msg.textContent='送出中…';
  fetch('/api/command',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:body})
    .then(function(r){return r.text();})
    .then(function(t){msg.textContent=(t==='OK'?'已送出。第一次用這支手機，廣播電腦會跳出核准視窗，核准後才會播。':'失敗：'+t);})
    .catch(function(e){msg.textContent='連不上廣播電腦，請確認同一個 WiFi。';});
}
var templates={
morning:'各位同學早安，請準時到校，準備開始今天的課程。',
'class-start':'各位同學請注意，現在開始上課，請回到教室座位，準備上課。',
'class-end':'下課時間到了，請同學離開座位活動一下，不要在走廊奔跑。',
lunch:'現在是午休時間，請同學保持安靜，好好休息。',
dismiss:'放學時間到了，請同學整理書包，關好門窗和電源，平安回家。',
assembly:'請全校同學現在到操場集合，請依班級排隊，不要奔跑。',
drill:'現在進行防災演練，請同學保持冷靜，依照老師的指示疏散到安全地點。',
exam:'考試即將開始，請同學回到座位，桌面只留考試用品，保持安靜。',
paging:'請三年一班王小明同學，現在到學務處報到。'};
function sendTemplate(k){document.getElementById('text').value=templates[k];document.getElementById('msg').textContent='已選常用廣播，內容在下方文字框，確認後按「立即廣播」。';document.getElementById('text').scrollIntoView({behavior:'smooth'});}
function sendText(){var t=document.getElementById('text').value.trim();if(!t){document.getElementById('msg').textContent='請先打字。';return;}post({action:'speak',text:t});}
function sendStop(){post({action:'stop'});}
try{var savedName=localStorage.getItem('bcastName');if(savedName){document.getElementById('name').value=savedName;}document.getElementById('deviceInfo').textContent='這支手機編號：'+getDeviceId()+'（第一次使用，廣播電腦會請管理員核准）';document.getElementById('name').addEventListener('change',function(){localStorage.setItem('bcastName',this.value.trim());});var qp=new URLSearchParams(location.search).get('pin');if(qp){document.getElementById('pin').value=qp;localStorage.setItem('bcastPin',qp);}else{var saved=localStorage.getItem('bcastPin');if(saved){document.getElementById('pin').value=saved;}}
document.getElementById('pin').addEventListener('change',function(){localStorage.setItem('bcastPin',this.value.trim());});}catch(e){}
</script>
</body>
</html>
'@

function Send-Response($Stream, [int]$Code, [string]$ContentType, [string]$Body) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $head = "HTTP/1.1 $Code OK`r`nContent-Type: $ContentType; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`nCache-Control: no-store`r`n`r`n"
    $headBytes = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($headBytes, 0, $headBytes.Length)
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.Flush()
}

function ConvertFrom-FormBody([string]$Body) {
    $map = @{}
    foreach ($pair in $Body.Split('&')) {
        if ([string]::IsNullOrEmpty($pair)) { continue }
        $idx = $pair.IndexOf('=')
        if ($idx -lt 0) { continue }
        $k = [uri]::UnescapeDataString($pair.Substring(0, $idx).Replace('+', ' '))
        $v = [uri]::UnescapeDataString($pair.Substring($idx + 1).Replace('+', ' '))
        $map[$k] = $v
    }
    return $map
}

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $Port)
try {
    $listener.Start()
} catch {
    $logFile = Join-Path $QueueDir 'remote-server-error.txt'
    ('{0} 啟動失敗：{1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message) | Out-File -Encoding utf8 $logFile
    exit 1
}

while ($true) {
    if ($ParentPid -gt 0) {
        $parent = Get-Process -Id $ParentPid -ErrorAction SilentlyContinue
        if ($null -eq $parent) { break }
    }
    if (-not $listener.Pending()) {
        Start-Sleep -Milliseconds 200
        continue
    }
    $client = $null
    try {
        $client = $listener.AcceptTcpClient()
        $client.ReceiveTimeout = 5000
        $client.SendTimeout = 5000
        $stream = $client.GetStream()
        $buffer = New-Object byte[] 65536
        $received = New-Object System.IO.MemoryStream
        $headerEnd = -1
        $contentLength = 0
        while ($true) {
            $n = $stream.Read($buffer, 0, $buffer.Length)
            if ($n -le 0) { break }
            $received.Write($buffer, 0, $n)
            $all = $received.ToArray()
            $textSoFar = [System.Text.Encoding]::ASCII.GetString($all)
            $headerEnd = $textSoFar.IndexOf("`r`n`r`n")
            if ($headerEnd -ge 0) {
                if ($textSoFar -match 'Content-Length:\s*(\d+)') { $contentLength = [int]$Matches[1] }
                if ($all.Length -ge ($headerEnd + 4 + $contentLength)) { break }
            }
            if ($all.Length -gt 131072) { break }
        }
        $allBytes = $received.ToArray()
        $requestText = [System.Text.Encoding]::UTF8.GetString($allBytes)
        $firstLine = ($requestText -split "`r`n")[0]
        $parts = $firstLine.Split(' ')
        $method = ''
        $path = ''
        if ($parts.Count -ge 2) { $method = $parts[0]; $path = $parts[1] }

        if ($method -eq 'GET' -and ($path -eq '/' -or $path.StartsWith('/?') -or $path -eq '/index.html' -or $path.StartsWith('/index.html?'))) {
            Send-Response $stream 200 'text/html' $html
        } elseif ($method -eq 'POST' -and $path -eq '/api/command') {
            $bodyStart = $requestText.IndexOf("`r`n`r`n")
            $body = ''
            if ($bodyStart -ge 0) { $body = $requestText.Substring($bodyStart + 4) }
            $form = ConvertFrom-FormBody $body
            if ([string]$form['pin'] -ne $Pin -or [string]::IsNullOrEmpty($Pin)) {
                Send-Response $stream 403 'text/plain' 'PIN 不正確'
            } else {
                $action = [string]$form['action']
                $voice = [string]$form['voice']
                if ($voice -ne 'Male') { $voice = 'Female' }
                $repeat = 1
                try { $repeat = [int]$form['repeat'] } catch {}
                if ($repeat -lt 1) { $repeat = 1 }
                if ($repeat -gt 5) { $repeat = 5 }
                $text = [string]$form['text']
                if ($text.Length -gt 300) { $text = $text.Substring(0, 300) }
                $template = [string]$form['template']
                $validTemplates = @('morning','class-start','class-end','lunch','dismiss','assembly','drill','exam','paging')
                if ($action -eq 'template' -and $validTemplates -notcontains $template) { $action = '' }
                if ($action -eq 'speak' -and [string]::IsNullOrWhiteSpace($text)) { $action = '' }
                $deviceId = ([string]$form['device']).Trim().ToUpper()
                $deviceSecret = ([string]$form['secret']).Trim().ToLower()
                $deviceName = ([string]$form['name']).Trim()
                if ($deviceName.Length -gt 30) { $deviceName = $deviceName.Substring(0, 30) }
                if ([string]::IsNullOrWhiteSpace($deviceName)) {
                    Send-Response $stream 400 'text/plain' '請先填姓名'
                } elseif ($deviceId -notmatch '^[A-Z0-9-]{4,32}$') {
                    Send-Response $stream 400 'text/plain' '手機編號不正確，請重新整理頁面'
                } elseif ($deviceSecret -notmatch '^[a-f0-9]{32,64}$') {
                    Send-Response $stream 400 'text/plain' '手機密鑰不正確，請重新整理頁面'
                } elseif (@('speak','template','stop') -notcontains $action) {
                    Send-Response $stream 400 'text/plain' '指令不正確'
                } else {
                    $remoteIp = ''
                    try { $remoteIp = $client.Client.RemoteEndPoint.Address.ToString() } catch {}
                    $textB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($text))
                    $nameB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($deviceName))
                    $lines = @(
                        'action=' + $action
                        'voice=' + $voice
                        'repeat=' + $repeat
                        'template=' + $template
                        'ip=' + $remoteIp
                        'device=' + $deviceId
                        'secret=' + $deviceSecret
                        'name64=' + $nameB64
                        'text64=' + $textB64
                    )
                    $id = [guid]::NewGuid().ToString('N')
                    $tmpFile = Join-Path $QueueDir ('cmd-' + $id + '.tmp')
                    $cmdFile = Join-Path $QueueDir ('cmd-' + $id + '.cmd')
                    [System.IO.File]::WriteAllLines($tmpFile, $lines, [System.Text.Encoding]::UTF8)
                    Move-Item $tmpFile $cmdFile -Force
                    Send-Response $stream 200 'text/plain' 'OK'
                }
            }
        } else {
            Send-Response $stream 404 'text/plain' 'Not found'
        }
    } catch {
        # 單一連線失敗不結束伺服器
    } finally {
        if ($null -ne $client) { $client.Close() }
    }
}
$listener.Stop()
