# AI 포스트잇 실행: 서버가 없으면 숨김 창으로 띄우고, 크롬(없으면 엣지) 앱 창으로 보드를 연다.
$ErrorActionPreference = 'SilentlyContinue'
$Port = 18791
$AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Url = "http://127.0.0.1:$Port/"

function Test-Up {
  try {
    $r = Invoke-WebRequest -UseBasicParsing -Uri ($Url + 'api/health') -TimeoutSec 2
    return ($r.StatusCode -eq 200 -and $r.Content -like '*TeamPostIt*')
  } catch { return $false }
}

if (-not (Test-Up)) {
  $server = Join-Path $AppDir 'postit_server.ps1'
  Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $server + '"'))
  for ($i = 0; $i -lt 40; $i++) { if (Test-Up) { break }; Start-Sleep -Milliseconds 250 }
}

$candidates = @(
  (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
  (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'),
  (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe'),
  (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
  (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe')
)
# 서버가 끝내 안 켜졌고 포트를 다른 프로그램이 쓰고 있으면 알려 준다
if (-not (Test-Up)) {
  $busy = $false
  try { $c = New-Object System.Net.Sockets.TcpClient; $c.Connect('127.0.0.1', $Port); $busy = $c.Connected; $c.Close() } catch { }
  if ($busy) {
    try { Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.MessageBox]::Show('AI 포스트잇 서버를 켜지 못했습니다. 포트 18791 을 다른 프로그램이 쓰고 있습니다. 점검.bat 을 실행해 주세요.', 'AI 포스트잇') | Out-Null } catch { }
    exit 1
  }
}

$browser = $null
foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c)) { $browser = $c; break } }
$profileDir = Join-Path $env:LOCALAPPDATA 'TeamPostIt\browser'
if ($browser) {
  Start-Process -FilePath $browser -ArgumentList @(('--app=' + $Url), ('--user-data-dir="' + $profileDir + '"'), '--window-size=460,760', '--no-first-run', '--no-default-browser-check')
} else {
  Start-Process $Url
}
