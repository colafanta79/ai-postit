# AI 포스트잇 업데이트 도우미 (v2.2). 서버가 서명·해시를 확인한 새 설치팩을 풀어 둔 뒤 이 스크립트를 띄운다.
# 1) 지금 앱 파일을 app_prev 에 통째 보관(메모·백업·대기열·브라우저 프로필은 건드리지 않음)
# 2) 새 설치팩의 install.ps1 -Quiet 실행(메모 보존 설치)
# 3) 20초 안에 새 서버가 새 버전으로 응답하지 않으면 app_prev 로 되돌리고 예전 서버를 다시 켠다
param([string]$Pkg, [string]$Expect, [string]$AppDir, [string]$DataDir = '', [int]$Port = 18791)
$ErrorActionPreference = 'Continue'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
if (-not $DataDir) { $DataDir = $AppDir }
$UpdateDir = Join-Path $DataDir 'update'
$Prev = Join-Path $AppDir 'app_prev'
$Keep = @('notes.json', 'notes.json.tmp', 'backup', 'inbox.jsonl', 'update', 'app_prev', 'browser')
function Log([string]$m) { try { [System.IO.File]::AppendAllText((Join-Path $UpdateDir 'update.log'), ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $m + "`r`n"), $Utf8NoBom) } catch { } }
function Save-Result([bool]$ok, [string]$detail) {
  $o = [ordered]@{ ok = $ok; to = $Expect; at = (Get-Date).ToString("yyyy-MM-dd'T'HH:mm:sszzz"); detail = $detail }
  try { [System.IO.File]::WriteAllText((Join-Path $UpdateDir 'last_result.json'), (ConvertTo-Json -InputObject $o -Compress), $Utf8NoBom) } catch { }
}
function Get-Health {
  try { $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/api/health" -TimeoutSec 2; return (ConvertFrom-Json -InputObject $r.Content) } catch { return $null }
}
function Stop-Server {
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*TeamPostIt\postit_server.ps1*' -and $_.ProcessId -ne $PID } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Milliseconds 500
}
function Start-Server {
  $server = Join-Path $AppDir 'postit_server.ps1'
  Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $server + '"'))
}
function Is-AppItem($item) {
  if ($Keep -contains $item.Name) { return $false }
  if ($item.Name -like 'inbox_*') { return $false }
  return $true
}

Log ('update start -> ' + $Expect + ' pkg=' + $Pkg)
# 지난 서버가 완전히 내려갈 때까지 잠깐 기다린다
for ($i = 0; $i -lt 20; $i++) { if ($null -eq (Get-Health)) { break }; Start-Sleep -Milliseconds 250 }
Stop-Server

# 1) 보관
try {
  if (Test-Path -LiteralPath $Prev) { Remove-Item -LiteralPath $Prev -Recurse -Force }
  New-Item -ItemType Directory -Path $Prev -Force | Out-Null
  foreach ($it in @(Get-ChildItem -LiteralPath $AppDir -Force | Where-Object { Is-AppItem $_ })) {
    Copy-Item -LiteralPath $it.FullName -Destination (Join-Path $Prev $it.Name) -Recurse -Force
  }
  Log 'backup app_prev ok'
} catch {
  Log ('backup failed: ' + $_.Exception.Message + ' -> abort, restart old')
  Start-Server; Save-Result $false 'backup_failed'; exit 1
}

# 2) 새 설치팩 설치 (메모 보존)
$ok = $false
try {
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $Pkg 'install.ps1') -Quiet | Out-Null
  for ($i = 0; $i -lt 80; $i++) {
    $h = Get-Health
    if ($null -ne $h -and [string]$h.appVersion -eq $Expect) { $ok = $true; break }
    Start-Sleep -Milliseconds 250
  }
} catch { Log ('install error: ' + $_.Exception.Message) }

if ($ok) { Log ('update ok -> ' + $Expect); Save-Result $true 'ok'; exit 0 }

# 3) 롤백
Log 'new server did not come up -> rollback'
Stop-Server
try {
  foreach ($it in @(Get-ChildItem -LiteralPath $Prev -Force)) {
    Copy-Item -LiteralPath $it.FullName -Destination (Join-Path $AppDir $it.Name) -Recurse -Force
  }
  Log 'rollback files restored'
} catch { Log ('rollback copy error: ' + $_.Exception.Message) }
Start-Server
for ($i = 0; $i -lt 40; $i++) { if ($null -ne (Get-Health)) { break }; Start-Sleep -Milliseconds 250 }
Save-Result $false 'rolled_back'
exit 1
