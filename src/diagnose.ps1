# AI 포스트잇 자가진단 v2 (점검.bat 이 호출). 고칠 수 있는 것은 고치고 결과를 보여 준다.
$ErrorActionPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$Port = 18791
$Dest = Join-Path $env:LOCALAPPDATA 'TeamPostIt'
$Notes = Join-Path $Dest 'notes.json'
$Url = "http://127.0.0.1:$Port/"
$problems = 0
function Ok($m) { Write-Host (' [정상] ' + $m) }
function Fix($m) { Write-Host (' [고침] ' + $m) }
function Bad($m) { $script:problems++; Write-Host (' [문제] ' + $m) }

Write-Host ''
Write-Host ' AI 포스트잇 점검'
Write-Host ' ----------------'

# 1. 설치 파일
$need = @('postit_server.ps1', 'launch.ps1', 'launch.vbs', 'index.html', 'app.js', 'app.css', 'postit.ico')
$missing = @($need | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Dest $_)) })
if ($missing.Count -eq 0) { Ok '설치 파일이 모두 있습니다' } else { Bad ('설치 파일 없음: ' + ($missing -join ', ') + ' -> 설치.bat 을 다시 실행하세요') }

# 2. 서버
function Get-Health { try { $r = Invoke-WebRequest -UseBasicParsing -Uri ($Url + 'api/health') -TimeoutSec 2; return [string]$r.Content } catch { return '' } }
$h = Get-Health
if (-not $h -and (Test-Path -LiteralPath (Join-Path $Dest 'postit_server.ps1'))) {
  Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $Dest 'postit_server.ps1') + '"'))
  for ($i = 0; $i -lt 40; $i++) { $h = Get-Health; if ($h) { break }; Start-Sleep -Milliseconds 250 }
  if ($h) { Fix '서버가 꺼져 있어서 다시 켰습니다' }
}
if ($h -like '*TeamPostIt*') {
  if ($h -like '*v2*') { Ok '서버가 켜져 있습니다 (v2)' } else { Bad '예전 버전 서버가 켜져 있습니다 -> 설치.bat 을 다시 실행하세요' }
} else {
  $busy = $false
  try { $c = New-Object System.Net.Sockets.TcpClient; $c.Connect('127.0.0.1', $Port); $busy = $c.Connected; $c.Close() } catch { }
  if ($busy) { Bad '포트 18791 을 다른 프로그램이 쓰고 있습니다' } else { Bad '서버를 켜지 못했습니다' }
}

# 3. 메모 파일 (서버가 읽으면서 CP949 변환·백업 복구를 처리한다)
if ($h -like '*v2*') {
  try {
    $d = Invoke-RestMethod -Uri ($Url + 'api/diagnose') -TimeoutSec 5
    foreach ($c in $d.checks) {
      if ($c.name -eq 'server') { continue }
      if ($c.ok) { Ok $c.detail } else { Bad $c.detail }
    }
  } catch { Bad '메모 상태를 확인하지 못했습니다' }
} elseif (Test-Path -LiteralPath $Notes) {
  try { $null = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($Notes, [System.Text.Encoding]::UTF8)); Ok '메모 파일 형식 정상' } catch { Bad '메모 파일이 손상되었습니다' }
}

# 4. 바로가기
$desktop = [Environment]::GetFolderPath('Desktop')
if (Test-Path -LiteralPath (Join-Path $desktop 'AI 포스트잇.lnk')) { Ok '바탕화면 아이콘이 있습니다' }
elseif (Test-Path -LiteralPath (Join-Path $Dest 'launch.vbs')) {
  $ws = New-Object -ComObject WScript.Shell
  $lnk = $ws.CreateShortcut((Join-Path $desktop 'AI 포스트잇.lnk'))
  $lnk.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
  $lnk.Arguments = '//B "' + (Join-Path $Dest 'launch.vbs') + '"'
  $lnk.WorkingDirectory = $Dest
  $lnk.IconLocation = (Join-Path $Dest 'postit.ico') + ',0'
  $lnk.Save()
  Fix '바탕화면 아이콘을 다시 만들었습니다'
}

# 5. 로그인 자동 실행
$startup = [Environment]::GetFolderPath('Startup')
$autoLnk = Join-Path $startup 'AI 포스트잇 서버.lnk'
if (Test-Path -LiteralPath $autoLnk) { Ok 'Windows 로그인 시 자동 실행이 설정되어 있습니다' }
elseif (Test-Path -LiteralPath (Join-Path $Dest 'autostart.vbs')) {
  $ws = New-Object -ComObject WScript.Shell
  $al = $ws.CreateShortcut($autoLnk)
  $al.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
  $al.Arguments = '//B "' + (Join-Path $Dest 'autostart.vbs') + '"'
  $al.WorkingDirectory = $Dest
  $al.IconLocation = (Join-Path $Dest 'postit.ico') + ',0'
  $al.WindowStyle = 7
  $al.Save()
  Fix '로그인 자동 실행을 다시 설정했습니다'
} else { Bad '자동 실행 파일이 없습니다 -> 설치.bat 을 다시 실행하세요' }

Write-Host ' ----------------'
if ($problems -eq 0) { Write-Host ' 이상 없습니다.' } else { Write-Host (' 문제 ' + $problems + '개가 남아 있습니다. 위 [문제] 줄의 안내를 따라 주세요.') }
Write-Host ''
