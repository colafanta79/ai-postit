# AI 포스트잇 로컬 서버 v2 (Windows 기본 PowerShell 5.1 / HttpListener, 127.0.0.1 전용)
# 데이터: %LOCALAPPDATA%\TeamPostIt\notes.json  (UTF-8, 서버만 파일을 쓴다)
# v2: 중복 병합(upsert) · 유사 문구 갱신/완료 · 완료 메모 재부활 방지 · 한국어 기한 정규화
#     UTF-8/CP949 안전 읽기 · 자동 백업 · 손상 시 백업 복구/덮어쓰기 방지 · inbox.jsonl 대기열 · 자가진단
param([int]$Port = 18791)
$ErrorActionPreference = 'Stop'
if ($env:TEAMPOSTIT_PORT -match '^\d+$') { $Port = [int]$env:TEAMPOSTIT_PORT }
$AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir = if ($env:TEAMPOSTIT_DATA) { $env:TEAMPOSTIT_DATA } else { Join-Path $env:LOCALAPPDATA 'TeamPostIt' }
$NotesPath = Join-Path $DataDir 'notes.json'
$InboxPath = Join-Path $DataDir 'inbox.jsonl'
$BackupDir = Join-Path $DataDir 'backup'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$MaxBody = 65536
$Version = 'v2.2'
$AppVersion = '2.2.0'   # 자동 업데이트 비교용(update.json 의 version 과 같은 모양)
$SimThreshold = 0.72
$BackupKeep = 20

if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null }
if (-not (Test-Path -LiteralPath $NotesPath)) { [System.IO.File]::WriteAllText($NotesPath, "[]", $Utf8NoBom) }

$Mutex = New-Object System.Threading.Mutex($false, ('Local\TeamPostItNotes_' + $Port))
function Enter-Lock { try { [void]$Mutex.WaitOne(8000) } catch [System.Threading.AbandonedMutexException] { } }
function Exit-Lock { try { $Mutex.ReleaseMutex() } catch { } }

function Now-Iso { return (Get-Date).ToString("yyyy-MM-dd'T'HH:mm:sszzz") }
function As-Iso($v) {
  if ($null -eq $v) { return '' }
  if ($v -is [datetime]) { return $v.ToString("yyyy-MM-dd'T'HH:mm:sszzz") }
  if ($v -is [datetimeoffset]) { return $v.ToString("yyyy-MM-dd'T'HH:mm:sszzz") }
  return [string]$v
}
function Prop($o, [string]$name) {
  if ($null -eq $o) { return $null }
  if ($o -is [System.Collections.IDictionary]) { if ($o.Contains($name)) { return $o[$name] } else { return $null } }
  if ($o.PSObject.Properties[$name]) { return $o.$name }
  return $null
}
function Has-Prop($o, [string]$name) {
  if ($null -eq $o) { return $false }
  if ($o -is [System.Collections.IDictionary]) { return $o.Contains($name) }
  return [bool]$o.PSObject.Properties[$name]
}
function To-Bool($v) {
  if ($v -is [bool]) { return $v }
  return (@('true', '1', 'yes', '완료') -contains ([string]$v).ToLower())
}

# ---------------------------------------------------------------- 한국어 기한 정규화
$WdMap = @{ '월' = 1; '화' = 2; '수' = 3; '목' = 4; '금' = 5; '토' = 6; '일' = 0 }
function Get-TimeOfDay([string]$s) {
  $m = [regex]::Match($s, '(오전|오후|아침|저녁|밤)?\s*(\d{1,2})\s*(?::\s*(\d{2})|시(?!간)\s*(?:(\d{1,2})\s*분|(반))?)')
  if (-not $m.Success) { return $null }
  $h = [int]$m.Groups[2].Value
  $mi = 0
  if ($m.Groups[3].Success) { $mi = [int]$m.Groups[3].Value }
  elseif ($m.Groups[4].Success) { $mi = [int]$m.Groups[4].Value }
  elseif ($m.Groups[5].Success) { $mi = 30 }
  $ap = $m.Groups[1].Value
  if (($ap -eq '오후' -or $ap -eq '저녁' -or $ap -eq '밤') -and $h -lt 12) { $h += 12 }
  if ($ap -eq '오전' -and $h -eq 12) { $h = 0 }
  if ($h -gt 23 -or $mi -gt 59) { return $null }
  return ('{0:D2}:{1:D2}' -f $h, $mi)
}
function Monday-Of([datetime]$d) {
  $off = (([int]$d.DayOfWeek) + 6) % 7
  return $d.Date.AddDays(-$off)
}
# 결과: @{ date='yyyy-MM-dd'; time='HH:mm' 또는 '' ; phrase='인식한 표현' } 또는 $null
function Resolve-KoreanDue([string]$s, [datetime]$base) {
  if ([string]::IsNullOrWhiteSpace($s)) { return $null }
  $t = $s.Trim()
  $date = $null; $phrase = ''
  $m = [regex]::Match($t, '(20\d{2})\s*[-./년]\s*(\d{1,2})\s*[-./월]\s*(\d{1,2})')
  if ($m.Success) {
    try { $date = Get-Date -Year ([int]$m.Groups[1].Value) -Month ([int]$m.Groups[2].Value) -Day ([int]$m.Groups[3].Value) -Hour 0 -Minute 0 -Second 0; $phrase = $m.Value } catch { }
  }
  if ($null -eq $date) {
    $m = [regex]::Match($t, '(?<![\d/.-])(\d{1,2})\s*(?:/|\.|월)\s*(\d{1,2})\s*(?:일)?(?![\d/])')
    if ($m.Success) {
      $mo = [int]$m.Groups[1].Value; $dy = [int]$m.Groups[2].Value
      if ($mo -ge 1 -and $mo -le 12 -and $dy -ge 1 -and $dy -le 31) {
        try {
          $cand = Get-Date -Year $base.Year -Month $mo -Day $dy -Hour 0 -Minute 0 -Second 0
          if ($cand.Date -lt $base.Date.AddDays(-180)) { $cand = $cand.AddYears(1) }
          $date = $cand; $phrase = $m.Value
        } catch { }
      }
    }
  }
  if ($null -eq $date) {
    $rel = @(
      @{ re = '글피'; d = 3 }, @{ re = '모레'; d = 2 }, @{ re = '내일|낼까지|낼\s'; d = 1 }, @{ re = '오늘|금일'; d = 0 }
    )
    foreach ($r in $rel) {
      $m = [regex]::Match($t, $r.re)
      if ($m.Success) { $date = $base.Date.AddDays($r.d); $phrase = $m.Value.Trim(); break }
    }
  }
  if ($null -eq $date) {
    $m = [regex]::Match($t, '(\d{1,2})\s*일\s*(뒤|후)')
    if ($m.Success) { $date = $base.Date.AddDays([int]$m.Groups[1].Value); $phrase = $m.Value }
  }
  if ($null -eq $date) {
    $m = [regex]::Match($t, '(이번\s*주|다음\s*주|담주|차주|다다음\s*주)?\s*([월화수목금토일])요일')
    if ($m.Success) {
      $wk = ($m.Groups[1].Value -replace '\s', '')
      $target = [int]$WdMap[$m.Groups[2].Value]
      $mon = Monday-Of $base
      $tIdx = ($target + 6) % 7
      if ($wk -eq '다음주' -or $wk -eq '담주' -or $wk -eq '차주') { $date = $mon.AddDays(7 + $tIdx) }
      elseif ($wk -eq '다다음주') { $date = $mon.AddDays(14 + $tIdx) }
      elseif ($wk -eq '이번주') { $date = $mon.AddDays($tIdx) }
      else {
        $todayIdx = (([int]$base.DayOfWeek) + 6) % 7
        $delta = $tIdx - $todayIdx
        if ($delta -lt 0) { $delta += 7 }
        $date = $base.Date.AddDays($delta)
      }
      $phrase = $m.Value.Trim()
    }
  }
  if ($null -eq $date) {
    $m = [regex]::Match($t, '(다다음\s*주|이번\s*주|다음\s*주|담주|차주)(?!\s*[월화수목금토일]요일)')
    if ($m.Success) {
      $wk = ($m.Groups[1].Value -replace '\s', '')
      $sun = (Monday-Of $base).AddDays(6)
      if ($wk -eq '다다음주') { $sun = $sun.AddDays(14) }
      elseif ($wk -ne '이번주') { $sun = $sun.AddDays(7) }
      $date = $sun; $phrase = $m.Value.Trim()
    }
  }
  if ($null -eq $date) {
    $m = [regex]::Match($t, '(이번\s*달|다음\s*달|담달)?\s*(월말|말일)')
    if ($m.Success) {
      $first = Get-Date -Year $base.Year -Month $base.Month -Day 1 -Hour 0 -Minute 0 -Second 0
      $wk = ($m.Groups[1].Value -replace '\s', '')
      if ($wk -eq '다음달' -or $wk -eq '담달') { $first = $first.AddMonths(1) }
      $date = $first.AddMonths(1).AddDays(-1); $phrase = $m.Value.Trim()
    }
  }
  if ($null -eq $date) {
    $m = [regex]::Match($t, '(다음\s*달|담달)\s*초')
    if ($m.Success) { $date = (Get-Date -Year $base.Year -Month $base.Month -Day 1 -Hour 0 -Minute 0 -Second 0).AddMonths(1); $phrase = $m.Value.Trim() }
  }
  $time = Get-TimeOfDay $t
  if ($null -eq $date) {
    # 시간만 있으면 오늘로 본다 (예: "17시까지")
    if ($time -and $t -match '까지|시|:\d') { $date = $base.Date; $phrase = '' } else { return $null }
  }
  return @{ date = $date.ToString('yyyy-MM-dd'); time = $(if ($time) { $time } else { '' }); phrase = $phrase }
}
function Format-MD([string]$iso) {
  if ($iso -match '^\d{4}-(\d{2})-(\d{2})') { return ($Matches[1] + '/' + $Matches[2]) }
  return ''
}
# due 원문 + 기준일 -> @{ due=표시문구; dueText=원문; dueAt='yyyy-MM-dd[ HH:mm]' }
function Normalize-Due([string]$raw, [datetime]$base) {
  $raw = ([string]$raw).Trim()
  if ($raw.Length -gt 40) { $raw = $raw.Substring(0, 40) }
  $r = Resolve-KoreanDue $raw $base
  if ($null -eq $r) { return @{ due = $raw; dueText = $raw; dueAt = '' } }
  $md = Format-MD $r.date
  $stamp = $md
  if ($r.time) { $stamp = $md + ' ' + $r.time }
  $dueAt = $r.date
  if ($r.time) { $dueAt = $r.date + ' ' + $r.time }
  $disp = $raw
  if ($raw -notmatch [regex]::Escape($md) -and $raw -notmatch ($r.date -replace '-', '[.\-/]')) {
    if ($raw) { $disp = $raw + ' (' + $stamp + ')' } else { $disp = $stamp }
  } elseif ($r.time -and $raw -notmatch [regex]::Escape($r.time) -and $raw -notmatch '\d\s*시') {
    $disp = $raw + ' ' + $r.time
  }
  if ($disp.Length -gt 48) { $disp = $disp.Substring(0, 48) }
  return @{ due = $disp; dueText = $raw; dueAt = $dueAt }
}

# ---------------------------------------------------------------- 메모 정규화
function Normalize-Note($n) {
  if ($null -eq $n) { return $null }
  $text = ''
  $tv = Prop $n 'text'
  if ($null -eq $tv) { foreach ($alt in @('content', 'memo', 'title', 'body')) { $tv = Prop $n $alt; if ($null -ne $tv) { break } } }
  if ($null -ne $tv -and $tv -isnot [string] -and $tv -isnot [ValueType]) { return $null }
  if ($null -ne $tv) { $text = [string]$tv }
  if ([string]::IsNullOrWhiteSpace($text)) { return $null }
  $id = [string](Prop $n 'id')
  if ([string]::IsNullOrWhiteSpace($id)) { $id = 'n' + [guid]::NewGuid().ToString('N').Substring(0, 10) }
  # v2.1: 등급이 없거나 알 수 없으면 B (보드가 A급으로 넘치지 않게). A·긴급·급함·중요·필수만 A.
  $p = 'B'
  $pv = ''
  if ($null -ne (Prop $n 'priority')) { $pv = [string](Prop $n 'priority') }
  elseif ($null -ne (Prop $n 'grade')) { $pv = [string](Prop $n 'grade') }
  $pv = $pv.Trim().ToUpper()
  if ($pv -match '^(A|긴급|급함|급|중요|필수|URGENT|HIGH)') { $p = 'A' }
  $due = ''
  if ($null -ne (Prop $n 'due')) { $due = ([string](Prop $n 'due')).Trim() }
  $src = 'me'
  $sv = ([string](Prop $n 'source')).Trim().ToLower()
  if ($sv -eq 'ai' -or $sv -eq 'auto' -or $sv -eq 'bot') { $src = 'ai' }
  $done = $false
  if ($null -ne (Prop $n 'done')) { $done = To-Bool (Prop $n 'done') }
  $created = ''
  if (Prop $n 'createdAt') { $created = As-Iso (Prop $n 'createdAt') }
  elseif (Prop $n 'created') { $created = As-Iso (Prop $n 'created') }
  if (-not $created) { $created = Now-Iso }
  $updated = $created
  if (Prop $n 'updatedAt') { $updated = As-Iso (Prop $n 'updatedAt') }
  $color = 'yellow'
  if (@('yellow', 'apricot', 'mint') -contains [string](Prop $n 'color')) { $color = [string](Prop $n 'color') }
  if ($text.Length -gt 2000) { $text = $text.Substring(0, 2000) }
  $dueText = [string](Prop $n 'dueText')
  $dueAt = [string](Prop $n 'dueAt')
  if ($due -and -not $dueAt -and -not (Has-Prop $n 'dueAt')) {
    $base = Get-Date
    try { $base = [datetime]::Parse($created) } catch { }
    $nd = Normalize-Due $due $base
    $due = $nd.due; $dueText = $nd.dueText; $dueAt = $nd.dueAt
  }
  $bot = ([string](Prop $n 'sourceBot')).Trim()
  if ($bot.Length -gt 30) { $bot = $bot.Substring(0, 30) }
  $key = ([string](Prop $n 'key')).Trim()
  if ($key.Length -gt 60) { $key = $key.Substring(0, 60) }
  $doneAt = ''
  if (Prop $n 'doneAt') { $doneAt = As-Iso (Prop $n 'doneAt') }
  return [ordered]@{ id = $id; text = $text.Trim(); priority = $p; due = $due; dueText = $dueText; dueAt = $dueAt; source = $src; sourceBot = $bot; key = $key; done = $done; doneAt = $doneAt; createdAt = $created; updatedAt = $updated; color = $color }
}

# ---------------------------------------------------------------- 파일 읽기/쓰기 (UTF-8 안전, 백업, 손상 보호)
$script:LastEncoding = 'utf-8'
$script:Recovered = ''
function Read-TextSmart([string]$path) {
  $bytes = [System.IO.File]::ReadAllBytes($path)
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $script:LastEncoding = 'utf-8-bom'; return $Utf8NoBom.GetString($bytes, 3, $bytes.Length - 3) }
  if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $script:LastEncoding = 'utf-16'; return [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2) }
  try { $s = $Utf8Strict.GetString($bytes); $script:LastEncoding = 'utf-8'; return $s } catch { }
  try { $s = [System.Text.Encoding]::GetEncoding(949).GetString($bytes); $script:LastEncoding = 'cp949'; return $s } catch { }
  $script:LastEncoding = 'unknown'
  return [System.Text.Encoding]::UTF8.GetString($bytes)
}
function Parse-NotesText([string]$raw) {
  if ([string]::IsNullOrWhiteSpace($raw)) { return , (New-Object System.Collections.ArrayList) }
  $parsed = ConvertFrom-Json -InputObject $raw   # 실패하면 예외
  $list = @()
  if ($parsed -is [System.Array]) { $list = @($parsed) }
  elseif ($null -ne $parsed -and $parsed.PSObject.Properties['notes']) { $list = @($parsed.notes) }
  elseif ($null -ne $parsed -and $parsed.PSObject.Properties['items']) { $list = @($parsed.items) }
  elseif ($null -ne $parsed) { $list = @($parsed) }
  $out = New-Object System.Collections.ArrayList
  $seen = @{}
  foreach ($n in $list) {
    $m = Normalize-Note $n
    if ($null -eq $m) { continue }
    while ($seen.ContainsKey([string]$m.id)) { $m.id = 'n' + [guid]::NewGuid().ToString('N').Substring(0, 10) }
    $seen[[string]$m.id] = $true
    [void]$out.Add($m)
  }
  return , $out
}
function Backup-File([string]$path, [string]$tag) {
  try {
    if (-not (Test-Path -LiteralPath $path)) { return }
    if (-not (Test-Path -LiteralPath $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }
    $name = 'notes_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff') + '_' + $tag + '.json'
    Copy-Item -LiteralPath $path -Destination (Join-Path $BackupDir $name) -Force
    $all = @(Get-ChildItem -LiteralPath $BackupDir -Filter 'notes_*.json' | Sort-Object Name -Descending)
    $normal = @($all | Where-Object { $_.Name -notlike '*corrupt*' })
    if ($normal.Count -gt $BackupKeep) { $normal[$BackupKeep..($normal.Count - 1)] | Remove-Item -Force -ErrorAction SilentlyContinue }
    $bad = @($all | Where-Object { $_.Name -like '*corrupt*' })
    if ($bad.Count -gt 5) { $bad[5..($bad.Count - 1)] | Remove-Item -Force -ErrorAction SilentlyContinue }
  } catch { }
}
function Try-RestoreBackup {
  if (-not (Test-Path -LiteralPath $BackupDir)) { return $null }
  foreach ($b in @(Get-ChildItem -LiteralPath $BackupDir -Filter 'notes_*.json' | Sort-Object Name -Descending)) {
    try { return , (Parse-NotesText (Read-TextSmart $b.FullName)) } catch { }
  }
  return $null
}
# 반환: ArrayList, 읽을 수 없고 복구도 못 하면 $null
function Read-Notes {
  for ($i = 0; $i -lt 5; $i++) {
    try {
      if (-not (Test-Path -LiteralPath $NotesPath)) { return , (New-Object System.Collections.ArrayList) }
      $raw = Read-TextSmart $NotesPath
      $enc = $script:LastEncoding
      try {
        $notes = Parse-NotesText $raw
        if ($enc -eq 'cp949' -or $enc -eq 'utf-16') { Backup-File $NotesPath ('from_' + $enc); Write-Notes $notes $false }
        return , $notes
      } catch {
        # 쓰는 도중일 수 있으니 잠깐 기다렸다가 다시 읽는다
        if ($i -lt 4) { Start-Sleep -Milliseconds 150; continue }
        Backup-File $NotesPath 'corrupt'
        $restored = Try-RestoreBackup
        if ($null -ne $restored) {
          $script:Recovered = 'backup'
          Write-Notes $restored $false
          return , $restored
        }
        return $null
      }
    } catch {
      Start-Sleep -Milliseconds 150
    }
  }
  return $null
}
function Notes-Json($notes) {
  $arr = @($notes | Where-Object { $null -ne $_ })
  if ($arr.Count -eq 0) { return '[]' }
  if ($arr.Count -eq 1) { return '[' + (ConvertTo-Json -InputObject $arr[0] -Depth 5) + ']' }
  return (ConvertTo-Json -InputObject $arr -Depth 5)
}
function Write-Notes($notes, [bool]$backup = $true) {
  if ($backup) { Backup-File $NotesPath 'prev' }
  $json = Notes-Json $notes
  $tmp = $NotesPath + '.tmp'
  [System.IO.File]::WriteAllText($tmp, $json, $Utf8NoBom)
  for ($i = 0; $i -lt 5; $i++) {
    try {
      if (Test-Path -LiteralPath $NotesPath) { [System.IO.File]::Replace($tmp, $NotesPath, [NullString]::Value) }
      else { [System.IO.File]::Move($tmp, $NotesPath) }
      return
    } catch { Start-Sleep -Milliseconds 120 }
  }
  [System.IO.File]::Copy($tmp, $NotesPath, $true)
  Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- 유사도 (글자 2-gram Dice + 포함 관계)
function Norm-Text([string]$t) {
  $s = ([string]$t).ToLower()
  $s = $s -replace '==|__|\*\*', ''
  $s = $s -replace '두\s*대', '2대' -replace '한\s*대', '1대' -replace '세\s*대', '3대' -replace '네\s*대', '4대'
  $s = $s -replace '확인', '체크'
  $s = $s -replace '(이번주|다음주|오늘|내일|모레)?[월화수목금토일]요일', ''
  $s = $s -replace '\d{1,2}월\d{1,2}일', '' -replace '\d{1,2}/\d{1,2}', '' -replace '오늘|내일|모레|글피', ''
  $s = $s -replace '[\s\p{P}\p{S}]', ''
  return $s
}
# v2.1: 사람·차종·대수가 다르면 글자가 비슷해도 다른 일이다.
# 예) "홍길동 대표님 출고 잔금 확인" vs "김예시 대표님 출고 잔금 확인"은 v2에서 0.727로 합쳐졌다.
$HonRe = '([가-힣]{2,6})\s*(?:고객님|대표님|사장님|사모님|회장님|원장님|팀장님|부장님|차장님|과장님|실장님|이사님|님|씨)'
$RoleTail = '(고객|대표|사장|사모|회장|원장|팀장|부장|차장|과장|실장|이사|담당|기사)$'
$NotName = @('고객', '대표', '사장', '사모', '회장', '원장', '팀장', '부장', '차장', '과장', '실장', '이사', '담당', '기사', '선생', '어머', '아버', '어머니', '아버지', '형', '누', '언니', '오빠', '본부장', '지점장', '센터장', '손', '여러분')
$ModelRe = '^(A|B|C|E|S|G|V|CLA|CLE|CLS|GLA|GLB|GLC|GLE|GLS|EQA|EQB|EQE|EQS|SL|AMG|MAYBACH)\d{0,3}[A-Z]?$'
function Get-Entities([string]$t) {
  $s = [string]$t
  $names = @()
  foreach ($mm in [regex]::Matches($s, $HonRe)) {
    $nm = $mm.Groups[1].Value -replace $RoleTail, ''
    if ($nm.Length -ge 2 -and $NotName -notcontains $nm -and $names -notcontains $nm) { $names += $nm }
  }
  $s2 = [regex]::Replace($s, '([A-Za-z])\s+(\d{2,3})(?!\s*대)', '$1$2')
  $models = @()
  foreach ($mm in [regex]::Matches($s2, '[A-Za-z][A-Za-z0-9]+')) { $u = $mm.Value.ToUpper(); if ($u -match $ModelRe -and $models -notcontains $u) { $models += $u } }
  $s3 = $s -replace '한\s*대', '1대' -replace '두\s*대', '2대' -replace '세\s*대', '3대' -replace '네\s*대', '4대'
  $counts = @()
  foreach ($mm in [regex]::Matches($s3, '(\d+)\s*대(?!표)')) { if ($counts -notcontains $mm.Groups[1].Value) { $counts += $mm.Groups[1].Value } }
  return @{ names = $names; models = $models; counts = $counts }
}
function Entity-Conflict([string]$a, [string]$b) {
  $ea = Get-Entities $a; $eb = Get-Entities $b
  if ($ea.names.Count -gt 0 -and $eb.names.Count -gt 0) {
    $common = @($ea.names | Where-Object { $eb.names -contains $_ })
    if ($common.Count -eq 0) { return $true }
  }
  if ($ea.models.Count -gt 0 -and $eb.models.Count -gt 0) {
    $ok = $false
    foreach ($x in $ea.models) { foreach ($y in $eb.models) { if ($x.StartsWith($y) -or $y.StartsWith($x)) { $ok = $true } } }
    if (-not $ok) { return $true }
  }
  if ($ea.counts.Count -gt 0 -and $eb.counts.Count -gt 0) {
    $common = @($ea.counts | Where-Object { $eb.counts -contains $_ })
    if ($common.Count -eq 0) { return $true }
  }
  return $false
}
function Dice([string]$x, [string]$y) {
  if ($x.Length -lt 2 -or $y.Length -lt 2) { return 0.0 }
  $ca = @{}; for ($i = 0; $i -lt $x.Length - 1; $i++) { $g = $x.Substring($i, 2); $ca[$g] = 1 + [int]$ca[$g] }
  $cb = @{}; for ($i = 0; $i -lt $y.Length - 1; $i++) { $g = $y.Substring($i, 2); $cb[$g] = 1 + [int]$cb[$g] }
  $inter = 0
  foreach ($g in $ca.Keys) { if ($cb.ContainsKey($g)) { $inter += [math]::Min([int]$ca[$g], [int]$cb[$g]) } }
  return (2.0 * $inter) / (($x.Length - 1) + ($y.Length - 1))
}
function Strip-Names([string]$t) { return [regex]::Replace([string]$t, $HonRe, ' ') }
function Similarity([string]$a, [string]$b) {
  if (Entity-Conflict $a $b) { return 0.0 }
  # v2.1: 같은 사람 메모끼리는 이름·호칭을 빼고 '할 일' 부분만 비교한다.
  # 이름이 글자 수를 채워서 "예시상사 대표님 통화" vs "… 방문"(0.75), "… 출고 일정" vs "… 출고 잔금"(0.78)이 합쳐지던 문제.
  if ((Get-Entities $a).names.Count -gt 0 -and (Get-Entities $b).names.Count -gt 0) {
    $tx = Norm-Text (Strip-Names $a); $ty = Norm-Text (Strip-Names $b)
    if ($tx.Length -ge 2 -and $ty.Length -ge 2) {
      if ($tx -eq $ty) { return 1.0 }
      $ts = $tx; $tl = $ty
      if ($ty.Length -lt $tx.Length) { $ts = $ty; $tl = $tx }
      if ($tl.Contains($ts)) { return 0.85 }
      return [math]::Min(1.0, (Dice $tx $ty) + 0.1)
    }
  }
  $x = Norm-Text $a; $y = Norm-Text $b
  if (-not $x -or -not $y) { return 0.0 }
  if ($x -eq $y) { return 1.0 }
  $short = $x; $long = $y
  if ($y.Length -lt $x.Length) { $short = $y; $long = $x }
  # 한쪽이 다른 쪽을 통째로 담고 있으면 같은 일로 본다 (뒤에 보충 설명이 붙은 경우 포함)
  if ($short.Length -ge 8 -and $long.Contains($short)) { return 0.9 }
  return (Dice $x $y)
}
# 가장 비슷한 메모 찾기. 진행 중 메모를 먼저, 없으면 완료 메모.
function Find-Similar($notes, [string]$text, [string]$key, [bool]$Loose = $false) {
  $bestActive = $null; $bestActiveScore = 0.0
  $bestDone = $null; $bestDoneScore = 0.0
  foreach ($n in $notes) {
    $sc = Similarity $text ([string]$n.text)
    if ($key -and $n.key -and ([string]$n.key -eq $key)) { $sc = [math]::Max($sc, 0.95) }
    if ($Loose -and -not (Entity-Conflict $text ([string]$n.text))) {
      $toks = @($text -split '\s+' | ForEach-Object { Norm-Text $_ } | Where-Object { $_.Length -ge 2 })
      if ($toks.Count -ge 2 -and @($toks | Where-Object { (Norm-Text ([string]$n.text)).Contains($_) }).Count -eq $toks.Count) { $sc = [math]::Max($sc, 0.8) }
    }
    if ($n.done) { if ($sc -gt $bestDoneScore) { $bestDoneScore = $sc; $bestDone = $n } }
    else { if ($sc -gt $bestActiveScore) { $bestActiveScore = $sc; $bestActive = $n } }
  }
  if ($null -ne $bestActive -and $bestActiveScore -ge $SimThreshold) { return @{ note = $bestActive; score = $bestActiveScore } }
  if ($null -ne $bestDone -and $bestDoneScore -ge $SimThreshold) { return @{ note = $bestDone; score = $bestDoneScore } }
  return $null
}
function Find-ById($notes, [string]$id) {
  foreach ($n in $notes) { if ([string]$n.id -eq $id) { return $n } }
  return $null
}
function Set-Due($note, [string]$raw) {
  $nd = Normalize-Due $raw (Get-Date)
  $note.due = $nd.due; $note.dueText = $nd.dueText; $note.dueAt = $nd.dueAt
}
function Get-Priority($b) {
  $pv = ''
  if ($null -ne (Prop $b 'priority')) { $pv = [string](Prop $b 'priority') } elseif ($null -ne (Prop $b 'grade')) { $pv = [string](Prop $b 'grade') }
  $pv = $pv.Trim().ToUpper()
  if (-not $pv) { return '' }
  if ($pv -match '^(A|긴급|급함|급|중요|필수|URGENT|HIGH)') { return 'A' }
  return 'B'
}

# 봇/화면의 새 메모 요청 하나를 처리한다. 결과: @{ status=added|duplicate|merged|already_done|done|invalid; note=... }
function Invoke-Upsert($notes, $b, [string]$defaultSource) {
  $action = ([string](Prop $b 'action')).Trim().ToLower()
  $m = Normalize-Note $b
  if ($null -eq $m) { return @{ status = 'invalid'; note = $null } }
  if (-not (Prop $b 'source')) { $m.source = $defaultSource }
  $bot = [string](Prop $b 'sourceBot'); if (-not $bot) { $bot = [string](Prop $b 'bot') }
  if ($bot) { $m.sourceBot = $bot.Trim() }
  $wantDone = ($action -eq 'done') -or ((Has-Prop $b 'done') -and (To-Bool (Prop $b 'done')))
  $reopen = ($action -eq 'reopen') -or ((Has-Prop $b 'reopen') -and (To-Bool (Prop $b 'reopen')))
  $hit = $null
  $id = [string](Prop $b 'id')
  if ($id) { $hit = Find-ById $notes $id }
  $score = 1.0
  if ($null -eq $hit) { $f = Find-Similar $notes $m.text ([string]$m.key) ($wantDone -or $action -eq 'update'); if ($null -ne $f) { $hit = $f.note; $score = $f.score } }
  # v2.1: 끝낸 일과 문구가 같아도, 완료한 날보다 뒤의 새 기한이 오면 새로 생긴 일이다(예: 다음 주에 또 통화하기로 함).
  if ($null -ne $hit -and $hit.done -and -not $reopen -and -not $wantDone -and -not $id) {
    $inDue0 = ''
    if ($null -ne (Prop $b 'due')) { $inDue0 = ([string](Prop $b 'due')).Trim() }
    if (-not $inDue0) { $r0 = Resolve-KoreanDue $m.text (Get-Date); if ($null -ne $r0 -and $r0.phrase) { $inDue0 = $r0.phrase } }
    $doneDay = [string]$hit.doneAt
    if ($inDue0 -and $doneDay.Length -ge 10) {
      $na = [string](Normalize-Due $inDue0 (Get-Date)).dueAt
      if ($na.Length -ge 10 -and $na.Substring(0, 10) -gt $doneDay.Substring(0, 10)) { $hit = $null }
    }
  }

  if ($wantDone) {
    if ($null -eq $hit) { return @{ status = 'not_found'; note = $null } }
    if (-not $hit.done) { $hit.done = $true; $hit.doneAt = Now-Iso; $hit.updatedAt = $hit.doneAt }
    return @{ status = 'done'; note = $hit; score = $score }
  }
  if ($null -ne $hit) {
    if ($hit.done -and -not $reopen) { return @{ status = 'already_done'; note = $hit; score = $score } }
    $changed = $false
    if ($hit.done -and $reopen) { $hit.done = $false; $hit.doneAt = ''; $changed = $true }
    $inDue = ''
    if ($null -ne (Prop $b 'due')) { $inDue = ([string](Prop $b 'due')).Trim() }
    if ($inDue -and $inDue -ne [string]$hit.dueText -and $inDue -ne [string]$hit.due) { Set-Due $hit $inDue; $changed = $true }
    $ip = Get-Priority $b
    if ($ip -and $ip -ne [string]$hit.priority -and ((Has-Prop $b 'priority') -or (Has-Prop $b 'grade'))) {
      # 비슷한 메모가 다시 올라오면서 등급이 바뀌면 반영 (B -> A 승격 포함)
      $hit.priority = $ip; $changed = $true
    }
    if ($action -eq 'update' -and (Norm-Text $m.text) -ne (Norm-Text ([string]$hit.text)) -and $m.text.Length -ge 2) { $hit.text = $m.text; $changed = $true }
    if ($m.key -and -not $hit.key) { $hit.key = $m.key }
    if ($changed) { $hit.updatedAt = Now-Iso; return @{ status = 'merged'; note = $hit; score = $score } }
    return @{ status = 'duplicate'; note = $hit; score = $score }
  }
  $dueRaw = ''
  if ($null -ne (Prop $b 'due')) { $dueRaw = ([string](Prop $b 'due')).Trim() }
  if (-not $dueRaw) {
    # 기한 칸이 비었으면 본문에서 기한 표현을 찾아 본다
    $r = Resolve-KoreanDue $m.text (Get-Date)
    if ($null -ne $r -and $r.phrase) { $dueRaw = $r.phrase }
  }
  Set-Due $m $dueRaw
  $m.createdAt = Now-Iso; $m.updatedAt = $m.createdAt; $m.done = $false
  [void]$notes.Add($m)
  return @{ status = 'added'; note = $m }
}

# 서버가 꺼져 있을 때 봇이 덧붙인 inbox.jsonl 을 잠금 안에서 합친다
# v2.1: 먼저 이름을 바꿔 떼어 낸 뒤 읽는다. 읽는 사이 봇이 덧붙인 줄이 처리 안 된 채 옮겨져 사라지는 일을 막는다.
# 읽지 못한 줄은 inbox_failed_*.jsonl 에 남긴다(조용히 버리지 않음).
function Merge-Inbox($notes) {
  if (-not (Test-Path -LiteralPath $InboxPath)) { return 0 }
  $stamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
  $work = Join-Path $DataDir ('inbox_merging_' + $stamp + '.jsonl')
  try { Move-Item -LiteralPath $InboxPath -Destination $work -Force } catch { return 0 }   # 봇이 쓰는 중이면 다음 요청 때
  $lines = @()
  try { $lines = @([System.IO.File]::ReadAllLines($work, [System.Text.Encoding]::UTF8)) } catch { return 0 }
  $count = 0
  $failed = New-Object System.Collections.ArrayList
  foreach ($ln in $lines) {
    $t = $ln.Trim()
    if (-not $t) { continue }
    try {
      $obj = ConvertFrom-Json -InputObject $t
      foreach ($o in @($obj)) { $r = Invoke-Upsert $notes $o 'ai'; if ($r.status -ne 'invalid') { $count++ } else { [void]$failed.Add($t) } }
    } catch { [void]$failed.Add($t) }
  }
  if ($failed.Count -gt 0) { try { [System.IO.File]::AppendAllLines((Join-Path $DataDir ('inbox_failed_' + $stamp + '.jsonl')), [string[]]$failed, $Utf8NoBom) } catch { } }
  try { Move-Item -LiteralPath $work -Destination (Join-Path $DataDir ('inbox_done_' + $stamp + '.jsonl')) -Force } catch { }
  $olds = @(Get-ChildItem -LiteralPath $DataDir -Filter 'inbox_done_*.jsonl' -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
  if ($olds.Count -gt 30) { $olds[30..($olds.Count - 1)] | Remove-Item -Force -ErrorAction SilentlyContinue }
  return $count
}
function Load-For-Request {
  $notes = Read-Notes
  if ($null -eq $notes) { return $null }
  if (Test-Path -LiteralPath $InboxPath) {
    $c = Merge-Inbox $notes
    if ($c -gt 0) { Write-Notes $notes }
  }
  return , $notes
}


# ---------------------------------------------------------------- 자동 업데이트 (v2.2)
# 안전 기준: 받을 주소는 설치 폴더의 update_config.json 에만(봇·메모·지시문이 바꿀 수 없음),
#            update.json 은 배포 서명 키로 서명(update_pubkey.xml 공개키로만 확인), zip 은 update.json 의 SHA-256 과 대조,
#            notes.json·backup·inbox 는 건드리지 않음, 설치 전 현재 앱 파일 통째 보관(app_prev) → 새 서버가 안 뜨면 자동 롤백,
#            확인·알림은 자동, 설치는 화면에서 사용자가 버튼을 눌렀을 때만.
$UpdateDir = Join-Path $DataDir 'update'
$script:UpdateCache = $null
$script:UpdateCacheAt = [datetime]::MinValue
# https 만. 시험(TEAMPOSTIT_TEST_HTTP=1)에서만 http://127.0.0.1 허용.
function Test-UpdateUrl([string]$u) {
  if ($u -match '^https://[^\s]+$') { return $true }
  if ($env:TEAMPOSTIT_TEST_HTTP -eq '1' -and $u -match '^http://127\.0\.0\.1:\d+/') { return $true }
  return $false
}
function Get-UpdateConfig {
  $p = Join-Path $AppDir 'update_config.json'
  if (-not (Test-Path -LiteralPath $p)) { return $null }
  try { $c = ConvertFrom-Json -InputObject (Read-TextSmart $p) } catch { return $null }
  $mu = [string](Prop $c 'manifest_url'); $su = [string](Prop $c 'signature_url')
  if (-not $mu) { return $null }
  if (-not $su) { $su = $mu + '.sig' }
  if (-not (Test-UpdateUrl $mu) -or -not (Test-UpdateUrl $su)) { return $null }
  $hrs = 6; try { $h = [int](Prop $c 'check_hours'); if ($h -ge 1) { $hrs = $h } } catch { }
  return @{ manifest = $mu; signature = $su; hours = $hrs }
}
function Get-PubKeyXml {
  $p = Join-Path $AppDir 'update_pubkey.xml'
  if (-not (Test-Path -LiteralPath $p)) { return '' }
  $x = (Read-TextSmart $p).Trim()
  if ($x -notmatch '^<RSAKeyValue>' -or $x -match '<D>') { return '' }   # 개인키가 섞여 있으면 쓰지 않는다
  return $x
}
function New-Rsa {
  try { return New-Object System.Security.Cryptography.RSACng } catch { }
  return [System.Security.Cryptography.RSA]::Create()
}
function Test-Signature([byte[]]$data, [string]$sigB64, [string]$pubXml) {
  try {
    $sig = [Convert]::FromBase64String($sigB64.Trim())
    $rsa = New-Rsa
    $rsa.FromXmlString($pubXml)
    return [bool]$rsa.VerifyData($data, $sig, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
  } catch { return $false }
}
function Get-WebBytes([string]$url, [int]$max) {
  try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
  $wc = New-Object System.Net.WebClient
  $wc.Headers['User-Agent'] = 'TeamPostIt-Updater'
  $b = $wc.DownloadData($url)
  if ($b.Length -gt $max) { throw 'too_large' }
  return , $b
}
function Get-VerifiedManifest {
  $cfg = Get-UpdateConfig
  if ($null -eq $cfg) { return @{ ok = $false; reason = 'not_configured' } }
  $pub = Get-PubKeyXml
  if (-not $pub) { return @{ ok = $false; reason = 'no_public_key' } }
  try { $mb = Get-WebBytes $cfg.manifest 65536; $sb = Get-WebBytes $cfg.signature 8192 } catch { return @{ ok = $false; reason = 'download_failed' } }
  if (-not (Test-Signature $mb ($Utf8NoBom.GetString($sb)) $pub)) { return @{ ok = $false; reason = 'bad_signature' } }
  try { $m = ConvertFrom-Json -InputObject ($Utf8NoBom.GetString($mb).TrimStart([char]0xFEFF)) } catch { return @{ ok = $false; reason = 'bad_manifest' } }
  $ver = [string](Prop $m 'version'); $zip = [string](Prop $m 'zip_url'); $sha = ([string](Prop $m 'sha256')).ToLower()
  if ([string](Prop $m 'app') -ne 'TeamPostIt' -or $ver -notmatch '^\d+\.\d+\.\d+$' -or -not (Test-UpdateUrl $zip) -or $sha -notmatch '^[0-9a-f]{64}$') { return @{ ok = $false; reason = 'bad_manifest' } }
  return @{ ok = $true; version = $ver; zip = $zip; sha256 = $sha; size = [int64](Prop $m 'size'); notes = [string](Prop $m 'notes') }
}
function Get-UpdateCheck([bool]$force) {
  $cfg = Get-UpdateConfig
  if ($null -eq $cfg) { return [ordered]@{ ok = $true; configured = $false; current = $AppVersion; available = $false } }
  if (-not $force -and $null -ne $script:UpdateCache -and ((Get-Date) - $script:UpdateCacheAt).TotalHours -lt $cfg.hours) { return $script:UpdateCache }
  $v = Get-VerifiedManifest
  $r = [ordered]@{ ok = [bool]$v.ok; configured = $true; current = $AppVersion; available = $false }
  if ($v.ok) {
    $r.latest = $v.version; $r.notes = $v.notes
    try { $r.available = ([version]$v.version -gt [version]$AppVersion) } catch { }
  } else { $r.reason = $v.reason }
  $script:UpdateCache = $r; $script:UpdateCacheAt = Get-Date
  return $r
}
function Start-UpdateApply {
  $v = Get-VerifiedManifest
  if (-not $v.ok) { return [ordered]@{ ok = $false; reason = $v.reason } }
  try { if (-not ([version]$v.version -gt [version]$AppVersion)) { return [ordered]@{ ok = $false; reason = 'up_to_date' } } } catch { return [ordered]@{ ok = $false; reason = 'bad_manifest' } }
  if (-not (Test-Path -LiteralPath $UpdateDir)) { New-Item -ItemType Directory -Path $UpdateDir -Force | Out-Null }
  $zipPath = Join-Path $UpdateDir ('pkg_' + $v.version + '.zip')
  $pkgDir = Join-Path $UpdateDir ('pkg_' + $v.version)
  try { $zb = Get-WebBytes $v.zip 52428800 } catch { return [ordered]@{ ok = $false; reason = 'download_failed' } }
  $sha = New-Object System.Security.Cryptography.SHA256Managed
  $hex = (-join ($sha.ComputeHash($zb) | ForEach-Object { $_.ToString('x2') }))
  if ($hex -ne $v.sha256) { return [ordered]@{ ok = $false; reason = 'bad_hash' } }
  [System.IO.File]::WriteAllBytes($zipPath, $zb)
  if (Test-Path -LiteralPath $pkgDir) { Remove-Item -LiteralPath $pkgDir -Recurse -Force -ErrorAction SilentlyContinue }
  try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $za = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
      foreach ($e in $za.Entries) {
        $n = $e.FullName -replace '\\', '/'
        if ($n.StartsWith('/') -or $n -match '(^|/)\.\.(/|$)' -or $n -match ':') { return [ordered]@{ ok = $false; reason = 'bad_package' } }
      }
    } finally { $za.Dispose() }
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $pkgDir)
  } catch { return [ordered]@{ ok = $false; reason = 'bad_package' } }
  $root = $pkgDir
  if (-not (Test-Path -LiteralPath (Join-Path $root 'install.ps1'))) {
    $sub = @(Get-ChildItem -LiteralPath $pkgDir -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'install.ps1') })
    if ($sub.Count -eq 1) { $root = $sub[0].FullName } else { return [ordered]@{ ok = $false; reason = 'bad_package' } }
  }
  if (-not (Test-Path -LiteralPath (Join-Path $root 'postit_server.ps1'))) { return [ordered]@{ ok = $false; reason = 'bad_package' } }
  # 설치 중 updater.ps1 자신이 덮어써지지 않게 임시 사본으로 돌린다
  $upd = Join-Path $UpdateDir 'run_updater.ps1'
  Copy-Item -LiteralPath (Join-Path $AppDir 'updater.ps1') -Destination $upd -Force
  $args2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $upd + '"'), '-Pkg', ('"' + $root + '"'), '-Expect', $v.version, '-AppDir', ('"' + $AppDir + '"'), '-DataDir', ('"' + $DataDir + '"'), '-Port', [string]$Port)
  Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList $args2
  return [ordered]@{ ok = $true; status = 'installing'; from = $AppVersion; to = $v.version }
}

# ---------------------------------------------------------------- HTTP
function Send-Bytes($ctx, [int]$status, [string]$type, [byte[]]$bytes) {
  $res = $ctx.Response
  $res.StatusCode = $status
  $res.ContentType = $type
  $res.Headers['Cache-Control'] = 'no-store'
  $res.Headers['X-Content-Type-Options'] = 'nosniff'
  $res.ContentLength64 = $bytes.Length
  if ($ctx.Request.HttpMethod -ne 'HEAD') { $res.OutputStream.Write($bytes, 0, $bytes.Length) }
  $res.OutputStream.Close()
}
function Send-Json($ctx, [int]$status, $obj) {
  if ($obj -is [System.Collections.IList] -or $obj -is [System.Array]) {
    $arr = @($obj)
    if ($arr.Count -eq 0) { $s = '[]' }
    elseif ($arr.Count -eq 1) { $s = '[' + (ConvertTo-Json -InputObject $arr[0] -Depth 5 -Compress) + ']' }
    else { $s = ConvertTo-Json -InputObject $arr -Depth 5 -Compress }
  } else { $s = ConvertTo-Json -InputObject $obj -Depth 6 -Compress }
  Send-Bytes $ctx $status 'application/json; charset=utf-8' ($Utf8NoBom.GetBytes($s))
}
function Send-Text($ctx, [int]$status, [string]$text) {
  Send-Bytes $ctx $status 'text/plain; charset=utf-8' ($Utf8NoBom.GetBytes($text))
}
function Read-Body($req) {
  if ($req.ContentLength64 -gt $MaxBody) { return $null }
  $ms = New-Object System.IO.MemoryStream
  $req.InputStream.CopyTo($ms)
  if ($ms.Length -gt $MaxBody) { return $null }
  $s = $Utf8NoBom.GetString($ms.ToArray())
  if ([string]::IsNullOrWhiteSpace($s)) { return $null }
  try { return ConvertFrom-Json -InputObject $s } catch { return $null }
}

# v2.1: Windows PowerShell 5.1 의 $req.QueryString 은 한글을 시스템 코드페이지(CP949)로 풀어 깨뜨린다(Windows PowerShell 5.1 확인).
# RawUrl 에서 직접 잘라 UTF-8 로 푼다.
function Get-QueryParam($req, [string]$name) {
  $raw = [string]$req.RawUrl
  $qi = $raw.IndexOf('?')
  if ($qi -lt 0) { return '' }
  foreach ($pair in $raw.Substring($qi + 1).Split('&')) {
    $ix = $pair.IndexOf('=')
    if ($ix -lt 0) { $k = $pair; $v = '' } else { $k = $pair.Substring(0, $ix); $v = $pair.Substring($ix + 1) }
    try { $k = [uri]::UnescapeDataString($k.Replace('+', ' ')) } catch { }
    if ($k -ne $name) { continue }
    try { return [uri]::UnescapeDataString($v.Replace('+', ' ')) } catch { return '' }
  }
  return ''
}

function Get-Diagnose {
  $d = [ordered]@{ ok = $true; app = 'TeamPostIt'; version = $Version; port = $Port; dataDir = $DataDir; checks = @() }
  $checks = New-Object System.Collections.ArrayList
  [void]$checks.Add([ordered]@{ name = 'server'; ok = $true; detail = '서버 응답 정상' })
  $notes = Read-Notes
  if ($null -eq $notes) {
    $d.ok = $false
    [void]$checks.Add([ordered]@{ name = 'notes'; ok = $false; detail = 'notes.json 을 읽을 수 없고 복구할 백업도 없습니다' })
  } else {
    $active = @($notes | Where-Object { -not $_.done }).Count
    [void]$checks.Add([ordered]@{ name = 'notes'; ok = $true; detail = ('메모 ' + $notes.Count + '장 (진행 ' + $active + '장), 인코딩 ' + $script:LastEncoding + $(if ($script:Recovered) { ', 백업에서 복구됨' } else { '' })) })
    $dups = New-Object System.Collections.ArrayList
    $open = @($notes | Where-Object { -not $_.done })
    for ($i = 0; $i -lt $open.Count; $i++) {
      for ($j = $i + 1; $j -lt $open.Count; $j++) {
        if ((Similarity ([string]$open[$i].text) ([string]$open[$j].text)) -ge $SimThreshold) { [void]$dups.Add(@($open[$i].id, $open[$j].id)) }
      }
    }
    [void]$checks.Add([ordered]@{ name = 'duplicates'; ok = ($dups.Count -eq 0); detail = ('비슷한 메모 쌍 ' + $dups.Count + '개'); pairs = @($dups) })
    $today = (Get-Date).ToString('yyyy-MM-dd')
    $over = @($notes | Where-Object { -not $_.done -and $_.dueAt -and ([string]$_.dueAt).Substring(0, 10) -lt $today }).Count
    [void]$checks.Add([ordered]@{ name = 'overdue'; ok = $true; detail = ('기한 지난 진행 메모 ' + $over + '장') })
  }
  $bk = 0
  if (Test-Path -LiteralPath $BackupDir) { $bk = @(Get-ChildItem -LiteralPath $BackupDir -Filter 'notes_*.json').Count }
  [void]$checks.Add([ordered]@{ name = 'backup'; ok = $true; detail = ('백업 ' + $bk + '개') })
  [void]$checks.Add([ordered]@{ name = 'inbox'; ok = $true; detail = $(if (Test-Path -LiteralPath $InboxPath) { '대기 중인 봇 요청 있음' } else { '대기열 없음' }) })
  $fails = @(Get-ChildItem -LiteralPath $DataDir -Filter 'inbox_failed_*.jsonl' -ErrorAction SilentlyContinue).Count
  [void]$checks.Add([ordered]@{ name = 'inbox_failed'; ok = ($fails -eq 0); detail = $(if ($fails) { '봇이 남긴 줄 중 읽지 못한 파일 ' + $fails + '개 (inbox_failed_*.jsonl 확인)' } else { '읽지 못한 대기열 없음' }) })
  $d.checks = @($checks)
  return $d
}

$Static = @{
  '/' = @('index.html', 'text/html; charset=utf-8')
  '/index.html' = @('index.html', 'text/html; charset=utf-8')
  '/app.css' = @('app.css', 'text/css; charset=utf-8')
  '/app.js' = @('app.js', 'application/javascript; charset=utf-8')
  '/postit.ico' = @('postit.ico', 'image/x-icon')
  '/api/spec' = @('api_spec.json', 'application/json; charset=utf-8')
  '/fonts/Jua-kr.woff' = @('fonts\Jua-kr.woff', 'font/woff')
  '/fonts/Gaegu-Bold-kr.woff' = @('fonts\Gaegu-Bold-kr.woff', 'font/woff')
  '/fonts/GowunDodum-kr.woff' = @('fonts\GowunDodum-kr.woff', 'font/woff')
  '/fonts/BlackHanSans-kr.woff' = @('fonts\BlackHanSans-kr.woff', 'font/woff')
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
try { $listener.Start() } catch { exit 0 }

while ($listener.IsListening) {
  try { $ctx = $listener.GetContext() } catch { break }
  try {
    $req = $ctx.Request
    $method = $req.HttpMethod.ToUpper()
    $path = $req.Url.AbsolutePath

    $hostHdr = [string]$req.UserHostName
    if (-not ($hostHdr -like '127.0.0.1*' -or $hostHdr -like 'localhost*')) { Send-Text $ctx 403 'forbidden'; continue }
    $origin = $req.Headers['Origin']
    if ($origin -and -not ($origin -eq "http://127.0.0.1:$Port" -or $origin -eq "http://localhost:$Port")) { Send-Text $ctx 403 'forbidden'; continue }

    if (($method -eq 'GET' -or $method -eq 'HEAD') -and $Static.ContainsKey($path)) {
      $f = Join-Path $AppDir $Static[$path][0]
      if (Test-Path -LiteralPath $f) { Send-Bytes $ctx 200 $Static[$path][1] ([System.IO.File]::ReadAllBytes($f)) }
      else { Send-Text $ctx 404 'not found' }
      continue
    }
    if ($method -eq 'GET' -and $path -eq '/api/health') { Send-Json $ctx 200 ([ordered]@{ ok = $true; app = 'TeamPostIt'; version = $Version; appVersion = $AppVersion }); continue }

    if ($path -eq '/api/update/check' -and $method -eq 'GET') {
      $force = ([string](Get-QueryParam $req 'force')) -eq '1'
      Send-Json $ctx 200 (Get-UpdateCheck $force); continue
    }
    if ($path -eq '/api/update/status' -and $method -eq 'GET') {
      $lr = Join-Path $UpdateDir 'last_result.json'
      $o = [ordered]@{ ok = $true; current = $AppVersion; last = $null }
      if (Test-Path -LiteralPath $lr) { try { $o.last = ConvertFrom-Json -InputObject (Read-TextSmart $lr) } catch { } }
      Send-Json $ctx 200 $o; continue
    }
    if ($path -eq '/api/update/apply' -and $method -eq 'POST') {
      # 화면의 업데이트 버튼에서만 부른다(봇 지시문에는 없음). 서명·해시가 맞는 새 버전만 설치된다.
      if ($req.Headers['X-PostIt-UI'] -ne '1') { Send-Json $ctx 403 ([ordered]@{ ok = $false; error = 'ui_only' }); continue }
      $r = Start-UpdateApply
      $code = 200; if (-not $r.ok) { $code = 409 }
      Send-Json $ctx $code $r
      if ($r.ok) { Start-Sleep -Milliseconds 300; $listener.Stop(); break }
      continue
    }
    if ($path -eq '/api/diagnose' -and $method -eq 'GET') {
      Enter-Lock
      try { Send-Json $ctx 200 (Get-Diagnose) } finally { Exit-Lock }
      continue
    }
    if ($path -eq '/api/parse-due' -and $method -eq 'GET') {
      $q = Get-QueryParam $req 'text'
      $base = Get-Date
      $b = Get-QueryParam $req 'base'
      if ($b) { try { $base = [datetime]::Parse($b) } catch { } }
      Send-Json $ctx 200 (Normalize-Due $q $base)
      continue
    }

    if ($path -eq '/api/notes' -or $path -like '/api/notes/*') {
      Enter-Lock
      try {
        $notes = Load-For-Request
        if ($null -eq $notes) { Send-Json $ctx 503 ([ordered]@{ ok = $false; error = 'notes_unreadable'; hint = '점검.bat 을 실행하세요' }); continue }

        if ($path -eq '/api/notes' -and $method -eq 'GET') { Send-Json $ctx 200 $notes; continue }

        if ($path -eq '/api/notes' -and $method -eq 'POST') {
          $body = Read-Body $req
          if ($null -eq $body) { Send-Json $ctx 400 ([ordered]@{ ok = $false; error = 'bad_json' }); continue }
          $isArr = $body -is [System.Array]
          $results = New-Object System.Collections.ArrayList
          $changed = $false
          foreach ($b in @($body)) {
            if ($null -eq $b) { continue }
            $srcDefault = 'ai'
            if (([string](Prop $b 'source')).ToLower() -eq 'me') { $srcDefault = 'me' }
            if ($srcDefault -eq 'me' -and -not (Prop $b 'action')) {
              # 화면에서 직접 붙이는 메모는 사용자가 의도한 것이므로 중복 병합 없이 그대로 추가
              $m = Normalize-Note $b
              if ($null -ne $m) {
                $m.source = 'me'
                $dueRaw = ''; if ($null -ne (Prop $b 'due')) { $dueRaw = ([string](Prop $b 'due')).Trim() }
                if (-not $dueRaw) { $rr = Resolve-KoreanDue $m.text (Get-Date); if ($null -ne $rr -and $rr.phrase) { $dueRaw = $rr.phrase } }
                Set-Due $m $dueRaw
                $m.createdAt = Now-Iso; $m.updatedAt = $m.createdAt
                [void]$notes.Add($m); $changed = $true
                [void]$results.Add([ordered]@{ status = 'added'; note = $m })
              } else { [void]$results.Add([ordered]@{ status = 'invalid'; note = $null }) }
              continue
            }
            $r = Invoke-Upsert $notes $b $srcDefault
            if ($r.status -eq 'added' -or $r.status -eq 'merged' -or $r.status -eq 'done') { $changed = $true }
            $o = [ordered]@{ status = $r.status; note = $r.note }
            if ($null -ne $r.score) { $o.similarity = [math]::Round([double]$r.score, 3) }
            [void]$results.Add($o)
          }
          if ($changed) { Write-Notes $notes }
          if ($results.Count -eq 0 -or (@($results | Where-Object { $_.status -ne 'invalid' }).Count -eq 0)) { Send-Json $ctx 400 ([ordered]@{ ok = $false; error = 'text_required' }); continue }
          if (-not $isArr) {
            $r0 = $results[0]
            $code = 200
            if ($r0.status -eq 'added') { $code = 201 }
            if ($r0.status -eq 'not_found') { $code = 404 }
            Send-Json $ctx $code ([ordered]@{ ok = ($r0.status -ne 'not_found'); status = $r0.status; note = $r0.note; similarity = $r0.similarity })
          } else {
            Send-Json $ctx 200 ([ordered]@{ ok = $true; results = @($results) })
          }
          continue
        }

        if ($path -eq '/api/notes/resolve' -and $method -eq 'POST') {
          $body = Read-Body $req
          if ($null -eq $body) { Send-Json $ctx 400 ([ordered]@{ ok = $false; error = 'bad_json' }); continue }
          $op = ([string](Prop $body 'op')).Trim().ToLower()
          if (-not $op) { $op = 'done' }
          $match = ([string](Prop $body 'match')).Trim()
          $id = ([string](Prop $body 'id')).Trim()
          $cands = @()
          if ($id) { $c = Find-ById $notes $id; if ($c) { $cands = @($c) } }
          elseif ($match) {
            $scored = @()
            foreach ($n in $notes) {
              if ($n.done -and $op -ne 'reopen') { continue }
              if (Entity-Conflict $match ([string]$n.text)) { continue }
              $sc = Similarity $match ([string]$n.text)
              if ((Norm-Text ([string]$n.text)).Contains((Norm-Text $match)) -and (Norm-Text $match).Length -ge 2) { $sc = [math]::Max($sc, 0.85) }
              else {
                # 띄어 쓴 단어가 모두 들어 있으면 같은 일로 본다 (예: "쏘카 잔금")
                $toks = @($match -split '\s+' | ForEach-Object { Norm-Text $_ } | Where-Object { $_.Length -ge 2 })
                if ($toks.Count -ge 1) {
                  $hitN = @($toks | Where-Object { (Norm-Text ([string]$n.text)).Contains($_) }).Count
                  if ($hitN -eq $toks.Count) { $sc = [math]::Max($sc, 0.8) }
                }
              }
              if ($sc -ge 0.45) { $scored += @{ n = $n; s = $sc } }
            }
            $scored = @($scored | Sort-Object { -$_.s })
            if ($scored.Count -ge 2 -and ($scored[0].s - $scored[1].s) -lt 0.08 -and $scored[0].s -lt 0.99) {
              Send-Json $ctx 409 ([ordered]@{ ok = $false; status = 'ambiguous'; candidates = @($scored | ForEach-Object { $_.n }) })
              continue
            }
            # v2.1: 하나뿐이어도 확신이 낮으면(0.6 미만) 바꾸지 않고 후보로 돌려준다. 봇이 사용자에게 확인한 뒤 id 로 다시 보낸다.
            if ($scored.Count -ge 1 -and $scored[0].s -lt 0.6) {
              Send-Json $ctx 409 ([ordered]@{ ok = $false; status = 'unsure'; candidates = @($scored | ForEach-Object { $_.n }) })
              continue
            }
            if ($scored.Count -ge 1) { $cands = @($scored[0].n) }
          }
          if ($cands.Count -eq 0) { Send-Json $ctx 404 ([ordered]@{ ok = $false; status = 'not_found' }); continue }
          $t = $cands[0]
          if ($op -eq 'done') { if (-not $t.done) { $t.done = $true; $t.doneAt = Now-Iso } }
          elseif ($op -eq 'reopen') { $t.done = $false; $t.doneAt = '' }
          elseif ($op -eq 'update') {
            $nt = [string](Prop $body 'text'); if ($nt.Trim()) { $t.text = $nt.Trim() }
            if (Has-Prop $body 'due') { Set-Due $t ([string](Prop $body 'due')) }
            $ip = Get-Priority $body; if ($ip) { $t.priority = $ip }
          } else { Send-Json $ctx 400 ([ordered]@{ ok = $false; error = 'bad_op' }); continue }
          $t.updatedAt = Now-Iso
          Write-Notes $notes
          Send-Json $ctx 200 ([ordered]@{ ok = $true; status = $op; note = $t })
          continue
        }

        if ($path -like '/api/notes/*') {
          $id = [uri]::UnescapeDataString($path.Substring('/api/notes/'.Length))
          $idx = -1
          for ($k = 0; $k -lt $notes.Count; $k++) { if ([string]$notes[$k].id -eq $id) { $idx = $k; break } }
          if ($idx -lt 0) { Send-Json $ctx 404 ([ordered]@{ ok = $false; error = 'not_found' }); continue }

          if ($method -eq 'PATCH' -or $method -eq 'POST' -or $method -eq 'PUT') {
            $body = Read-Body $req
            if ($null -eq $body) { Send-Json $ctx 400 ([ordered]@{ ok = $false; error = 'bad_json' }); continue }
            $cur = $notes[$idx]
            if ((Has-Prop $body 'text') -and -not [string]::IsNullOrWhiteSpace([string](Prop $body 'text'))) { $cur.text = ([string](Prop $body 'text')).Trim() }
            $ip = Get-Priority $body
            if ($ip) { $cur.priority = $ip }
            if (Has-Prop $body 'due') {
              $dv = ''
              if ($null -ne (Prop $body 'due')) { $dv = ([string](Prop $body 'due')).Trim() }
              if ($dv -ne [string]$cur.due) { Set-Due $cur $dv }
            }
            if ((Has-Prop $body 'done') -and $null -ne (Prop $body 'done')) {
              $nd = To-Bool (Prop $body 'done')
              if ($nd -and -not $cur.done) { $cur.doneAt = Now-Iso }
              if (-not $nd) { $cur.doneAt = '' }
              $cur.done = $nd
            }
            if ((Has-Prop $body 'color') -and (@('yellow', 'apricot', 'mint') -contains [string](Prop $body 'color'))) { $cur.color = [string](Prop $body 'color') }
            $cur.updatedAt = Now-Iso
            $notes[$idx] = $cur
            Write-Notes $notes
            Send-Json $ctx 200 ([ordered]@{ ok = $true; note = $cur })
            continue
          }
          if ($method -eq 'DELETE') {
            $notes.RemoveAt($idx)
            Write-Notes $notes
            Send-Json $ctx 200 ([ordered]@{ ok = $true })
            continue
          }
        }
        Send-Json $ctx 405 ([ordered]@{ ok = $false; error = 'method_not_allowed' })
      } finally { Exit-Lock }
      continue
    }
    Send-Text $ctx 404 'not found'
  } catch {
    try { Send-Text $ctx 500 'server error' } catch { }
  }
}
