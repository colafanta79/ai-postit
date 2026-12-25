# AI 포스트잇 설치 v2.2 (설치.bat 이 호출, 자동 업데이트는 -Quiet 로 호출: 보드 창을 새로 열지 않고 서버만 켬)
param([switch]$Quiet)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$Src = Split-Path -Parent $MyInvocation.MyCommand.Path
$Dest = Join-Path $env:LOCALAPPDATA 'TeamPostIt'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Port = 18791

Write-Host ''
Write-Host ' AI 포스트잇을 설치합니다...'

if (-not (Test-Path -LiteralPath $Dest)) { New-Item -ItemType Directory -Path $Dest -Force | Out-Null }

# 업데이트 설치라면 이전 서버를 먼저 멈춘다 (메모는 그대로 둔다)
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*TeamPostIt\postit_server.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 400

$files = @('postit_server.ps1', 'launch.ps1', 'launch.vbs', 'autostart.vbs', 'index.html', 'app.css', 'app.js', 'postit.ico', 'uninstall.ps1', 'uninstall.bat', 'diagnose.ps1', '점검.bat', '사용법.txt', 'AI봇_연동지시문.txt', 'api_spec.json', 'updater.ps1', 'update_config.json', 'update_pubkey.xml')
foreach ($f in $files) {
  $s = Join-Path $Src $f
  if (Test-Path -LiteralPath $s) { Copy-Item -LiteralPath $s -Destination (Join-Path $Dest $f) -Force }
}
$fontSrc = Join-Path $Src 'fonts'
if (Test-Path -LiteralPath $fontSrc) {
  $fontDst = Join-Path $Dest 'fonts'
  if (-not (Test-Path -LiteralPath $fontDst)) { New-Item -ItemType Directory -Path $fontDst -Force | Out-Null }
  Copy-Item -Path (Join-Path $fontSrc '*') -Destination $fontDst -Force
}
# 기존 메모는 다시 설치해도 지우지 않는다 (업데이트 전 백업만 남긴다)
$notes = Join-Path $Dest 'notes.json'
if (-not (Test-Path -LiteralPath $notes)) { [System.IO.File]::WriteAllText($notes, '[]', $Utf8NoBom) }
else {
  $bk = Join-Path $Dest 'backup'
  if (-not (Test-Path -LiteralPath $bk)) { New-Item -ItemType Directory -Path $bk -Force | Out-Null }
  Copy-Item -LiteralPath $notes -Destination (Join-Path $bk ('notes_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff') + '_install.json')) -Force
}

$ws = New-Object -ComObject WScript.Shell
# 바탕화면 (OneDrive 바탕화면 이동도 자동 반영)
$desktop = [Environment]::GetFolderPath('Desktop')
$lnkPath = Join-Path $desktop 'AI 포스트잇.lnk'
$lnk = $ws.CreateShortcut($lnkPath)
$lnk.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
$lnk.Arguments = '//B "' + (Join-Path $Dest 'launch.vbs') + '"'
$lnk.WorkingDirectory = $Dest
$lnk.IconLocation = (Join-Path $Dest 'postit.ico') + ',0'
$lnk.Description = 'AI 포스트잇'
$lnk.WindowStyle = 7
$lnk.Save()

# Windows 로그인 시 서버 자동 실행 (시작프로그램 바로가기, 창 없이 서버만 켬)
$startup = [Environment]::GetFolderPath('Startup')
$autoLnk = Join-Path $startup 'AI 포스트잇 서버.lnk'
$al = $ws.CreateShortcut($autoLnk)
$al.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
$al.Arguments = '//B "' + (Join-Path $Dest 'autostart.vbs') + '"'
$al.WorkingDirectory = $Dest
$al.IconLocation = (Join-Path $Dest 'postit.ico') + ',0'
$al.Description = 'AI 포스트잇 서버 자동 실행'
$al.WindowStyle = 7
$al.Save()

# 포트가 다른 프로그램에 쓰이고 있는지 확인
$health = ''
try { $health = [string](Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/api/health" -TimeoutSec 2).Content } catch { }
$portBusy = $false
if (-not $health) {
  try { $c = New-Object System.Net.Sockets.TcpClient; $c.Connect('127.0.0.1', $Port); $portBusy = $c.Connected; $c.Close() } catch { }
}

Write-Host ' 설치 완료! 바탕화면에 [AI 포스트잇] 아이콘이 생겼습니다.'
Write-Host ' Windows 로그인 시 포스트잇 서버가 자동으로 켜지도록 설정했습니다.'
Write-Host ' 메모 저장 위치:' $notes
if ($portBusy) { Write-Host ' [주의] 포트 18791 을 다른 프로그램이 쓰고 있습니다. 점검.bat 을 실행해 확인하세요.' }
Write-Host ''

if ($Quiet) {
  Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $Dest 'postit_server.ps1') + '"'))
} else {
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $Dest 'launch.ps1')
}
