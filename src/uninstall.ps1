# AI 포스트잇 제거 v2 (제거.bat 이 호출). 메모 파일 notes.json 은 백업으로 남긴다.
$ErrorActionPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$Dest = Join-Path $env:LOCALAPPDATA 'TeamPostIt'
Write-Host ''
Write-Host ' AI 포스트잇을 제거합니다...'

# 이 앱의 서버만 종료
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*TeamPostIt\postit_server.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

# 바탕화면 아이콘과 로그인 자동 실행 해제
$desktop = [Environment]::GetFolderPath('Desktop')
$lnk = Join-Path $desktop 'AI 포스트잇.lnk'
if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force }
$startup = [Environment]::GetFolderPath('Startup')
$autoLnk = Join-Path $startup 'AI 포스트잇 서버.lnk'
if (Test-Path -LiteralPath $autoLnk) { Remove-Item -LiteralPath $autoLnk -Force }
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'AI PostIt Server' -ErrorAction SilentlyContinue

if (Test-Path -LiteralPath $Dest) {
  $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
  $notes = Join-Path $Dest 'notes.json'
  if (Test-Path -LiteralPath $notes) {
    $bak = Join-Path $env:LOCALAPPDATA ('TeamPostIt_notes_backup_' + $stamp + '.json')
    Copy-Item -LiteralPath $notes -Destination $bak -Force
    Write-Host ' 메모 백업:' $bak
  }
  Get-ChildItem -LiteralPath $Dest -Force | Where-Object { $_.Name -ne 'notes.json' } | Remove-Item -Recurse -Force
  Remove-Item -LiteralPath $Dest -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host ' 제거 완료. (로그인 자동 실행도 해제했습니다)'
