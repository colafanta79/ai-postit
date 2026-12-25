# 업데이트 릴리스 만들기 (서명용 PC에서). src 를 묶어 zip 을 만들고 update.json 에 SHA-256 을 적은 뒤 개인키로 서명한다.
# 사용: powershell -File tools\make_release.ps1 -Version 2.2.1 -ZipUrl https://.../AI_postit_2.2.1.zip -Notes "바뀐 점 한 줄"
# 결과: release\AI_postit_<ver>.zip, release\update.json, release\update.json.sig  → 세 파일을 배포 위치에 올린다.
param([Parameter(Mandatory = $true)][string]$Version, [Parameter(Mandatory = $true)][string]$ZipUrl, [string]$Notes = '')
$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw 'Version 은 2.2.1 처럼 숫자 세 개' }
if ($ZipUrl -notmatch '^https://') { throw 'ZipUrl 은 https 주소' }
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Split-Path -Parent $Here
$Src = Join-Path $Root 'src'
$Out = Join-Path $Root 'release'
$Priv = Join-Path $env:USERPROFILE '.teampostit_release\release_private.xml'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
if (-not (Test-Path -LiteralPath $Priv)) { throw '서명 키가 없습니다. tools\release_keygen.ps1 을 먼저 실행하세요.' }
$srv = [System.IO.File]::ReadAllText((Join-Path $Src 'postit_server.ps1'))
if ($srv -notmatch ("\`$AppVersion = '" + [regex]::Escape($Version) + "'")) { throw ('postit_server.ps1 의 $AppVersion 이 ' + $Version + ' 이 아닙니다') }
if ([System.IO.File]::ReadAllText((Join-Path $Src 'update_pubkey.xml')) -match '<D>') { throw 'update_pubkey.xml 에 개인키가 들어 있습니다' }
New-Item -ItemType Directory -Path $Out -Force | Out-Null
$zip = Join-Path $Out ('AI_postit_' + $Version + '.zip')
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($Src, $zip)
$bytes = [System.IO.File]::ReadAllBytes($zip)
$sha = New-Object System.Security.Cryptography.SHA256Managed
$hex = (-join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }))
$m = [ordered]@{ app = 'TeamPostIt'; version = $Version; zip_url = $ZipUrl; sha256 = $hex; size = $bytes.Length; notes = $Notes; published_at = (Get-Date).ToString("yyyy-MM-dd'T'HH:mm:sszzz") }
$json = ConvertTo-Json -InputObject $m
$jb = $Utf8NoBom.GetBytes($json)
[System.IO.File]::WriteAllBytes((Join-Path $Out 'update.json'), $jb)
try { $rsa = New-Object System.Security.Cryptography.RSACng } catch { $rsa = [System.Security.Cryptography.RSA]::Create() }
$rsa.FromXmlString([System.IO.File]::ReadAllText($Priv))
$sig = $rsa.SignData($jb, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
[System.IO.File]::WriteAllText((Join-Path $Out 'update.json.sig'), [Convert]::ToBase64String($sig), $Utf8NoBom)
Write-Host ('릴리스 준비 끝: ' + $Out)
Write-Host (' zip    : ' + $zip + ' (' + $bytes.Length + ' bytes, sha256 ' + $hex + ')')
Write-Host ' update.json / update.json.sig 와 zip 을 배포 위치에 올리세요. zip 주소는 -ZipUrl 과 같아야 합니다.'
