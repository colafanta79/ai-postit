# 업데이트 서명 키 만들기 (한 번만, 서명용 PC에서). 개인키는 이 PC 사용자 폴더에만 두고 절대 올리지 않는다.
# 결과: %USERPROFILE%\.teampostit_release\release_private.xml (개인키, 이 사용자만 읽기)
#       ..\src\update_pubkey.xml (공개키, 설치팩에 들어감)
$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$KeyDir = Join-Path $env:USERPROFILE '.teampostit_release'
$Priv = Join-Path $KeyDir 'release_private.xml'
$Pub = Join-Path (Split-Path -Parent $Here) 'src\update_pubkey.xml'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
if (Test-Path -LiteralPath $Priv) { Write-Host '이미 키가 있습니다. 새로 만들면 이미 설치된 포스트잇은 업데이트를 받지 못합니다. 그만둡니다.'; exit 1 }
New-Item -ItemType Directory -Path $KeyDir -Force | Out-Null
try { $rsa = New-Object System.Security.Cryptography.RSACng(3072) } catch { $rsa = [System.Security.Cryptography.RSA]::Create(); $rsa.KeySize = 3072 }
[System.IO.File]::WriteAllText($Priv, $rsa.ToXmlString($true), $Utf8NoBom)
& icacls $Priv /inheritance:r /grant:r ("$env:USERNAME" + ':R') | Out-Null
[System.IO.File]::WriteAllText($Pub, $rsa.ToXmlString($false), $Utf8NoBom)
Write-Host '키를 만들었습니다.'
Write-Host (' 개인키(올리지 마세요): ' + $Priv)
Write-Host (' 공개키(설치팩에 포함): ' + $Pub)
