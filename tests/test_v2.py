
#!/usr/bin/env python3
"""AI 포스트잇 v2 자동 테스트.
사용: python3 tests/test_v2.py
- src/postit_server.ps1 을 임시 폴더에 복사해 포트 18793 으로 띄우고 검사한 뒤 종료한다.
- PowerShell: 환경변수 PWSH 또는 Windows 의 powershell.exe, 없으면 ../tools/pwsh/pwsh
"""
import json, os, shutil, socket, subprocess, sys, tempfile, time, urllib.request, urllib.parse, urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "src")
PORT = int(os.environ.get("TEST_PORT", "18793"))
U = f"http://127.0.0.1:{PORT}"
BASE = "2026-12-25"  # 금요일

def find_pwsh():
    for c in [os.environ.get("PWSH"), "powershell.exe", "pwsh", os.path.join(ROOT, "tools", "pwsh", "pwsh")]:
        if c and (os.path.exists(c) or shutil.which(c)):
            return c
    sys.exit("PowerShell 을 찾지 못했습니다 (PWSH 환경변수로 지정하세요)")

PWSH = find_pwsh()
WORK = tempfile.mkdtemp(prefix="postit_v2_test_")
APP = os.path.join(WORK, "app")
DATA = os.path.join(WORK, "data")
shutil.copytree(SRC, APP)
os.makedirs(DATA, exist_ok=True)
NOTES = os.path.join(DATA, "notes.json")
proc = None
results = []

def start():
    global proc
    env = dict(os.environ, TEAMPOSTIT_PORT=str(PORT), TEAMPOSTIT_DATA=DATA, TEAMPOSTIT_TEST_HTTP="1")
    proc = subprocess.Popen([PWSH, "-NoProfile", "-File", os.path.join(APP, "postit_server.ps1")], env=env,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(60):
        try:
            if req("GET", "/api/health")[0] == 200:
                return
        except Exception:
            pass
        time.sleep(0.25)
    raise RuntimeError("server did not start")

def stop():
    global proc
    if proc:
        proc.terminate()
        try: proc.wait(5)
        except Exception: proc.kill()
        proc = None

def req(method, path, body=None, headers=None):
    data = json.dumps(body, ensure_ascii=False).encode() if body is not None else None
    h = {"Content-Type": "application/json"}
    if headers: h.update(headers)
    r = urllib.request.Request(U + path, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=15) as resp:
            t = resp.read().decode("utf-8")
            try: return resp.status, json.loads(t)
            except Exception: return resp.status, t
    except urllib.error.HTTPError as e:
        t = e.read().decode("utf-8", "replace")
        try: return e.code, json.loads(t)
        except Exception: return e.code, t

def check(name, cond, detail=""):
    results.append((name, bool(cond)))
    print(("PASS " if cond else "FAIL ") + name + ("" if cond else f"  -> {detail}"))

def reset(content=b"[]"):
    open(NOTES, "wb").write(content)
    ib = os.path.join(DATA, "inbox.jsonl")
    if os.path.exists(ib): os.remove(ib)

def notes():
    return req("GET", "/api/notes")[1]

def q(t):
    return urllib.parse.quote(t)

try:
    start()
    st, h = req("GET", "/api/health")
    check("health v2.2", st == 200 and h.get("version") == "v2.2" and h.get("appVersion") == "2.2.0", h)

    # ---------- 한국어 기한 정규화 ----------
    cases = {
        "오늘": "2026-12-25", "내일": "2026-12-26", "모레": "2026-12-27", "글피": "2026-12-28",
        "다음주 화요일": "2026-12-29", "다음 주 화요일": "2026-12-29", "이번주 금요일": "2026-12-25",
        "월요일": "2026-12-28", "이번 주": "2026-12-27", "다음주": "2027-01-03",
        "월말": "2026-12-31", "다음달 월말": "2027-01-31", "12/29": "2026-12-29", "12월 29일": "2026-12-29",
        "3일 뒤": "2026-12-28", "2026-12-30": "2026-12-30", "다음주 일요일": "2027-01-03",
    }
    for t, want in cases.items():
        st, r = req("GET", f"/api/parse-due?base={BASE}&text={q(t)}")
        check(f"기한 변환 '{t}' -> {want}", isinstance(r, dict) and r.get("dueAt") == want, r)
    st, r = req("GET", f"/api/parse-due?base={BASE}&text={q('내일')}")
    check("상대 기한에 실제 날짜 병기 '내일 (12/26)'", r.get("due") == "내일 (12/26)", r)
    st, r = req("GET", f"/api/parse-due?base={BASE}&text={q('내일 오전 9:30')}")
    check("시간 포함 '내일 오전 9:30'", r.get("dueAt") == "2026-12-26 09:30" and "12/26 09:30" in r.get("due", ""), r)
    st, r = req("GET", f"/api/parse-due?base={BASE}&text={q('12/29 17시')}")
    check("날짜+시간 '12/29 17시'", r.get("dueAt") == "2026-12-29 17:00", r)
    st, r = req("GET", f"/api/parse-due?base={BASE}&text={q('오후 5시까지')}")
    check("시간만 '오후 5시까지' -> 오늘 17:00", r.get("dueAt") == "2026-12-25 17:00", r)
    st, r = req("GET", f"/api/parse-due?base={BASE}&text={q('여유 있을 때')}")
    check("날짜 없는 표현은 그대로", r.get("dueAt") == "" and r.get("due") == "여유 있을 때", r)

    # ---------- 중복 병합 ----------
    reset()
    st, r = req("POST", "/api/notes", {"text": "12/29 쏘카 GLC 2대 출고 잔금 체크", "priority": "A", "due": "12/29"})
    check("새 메모 추가", st == 201 and r.get("status") == "added", r)
    st, r = req("POST", "/api/notes", {"text": "12/29 쏘카 GLC 2대 출고 잔금 체크", "priority": "A", "due": "12/29"})
    check("같은 문장 재전송 -> duplicate", st == 200 and r.get("status") == "duplicate", r)
    st, r = req("POST", "/api/notes", {"text": "쏘카 GLC 두 대 출고, 잔금 확인"})
    check("비슷한 문구 -> duplicate", r.get("status") == "duplicate", r)
    check("중복 뒤에도 메모 1장", len(notes()) == 1, notes())
    st, r = req("POST", "/api/notes", {"text": "쏘카 GLC 두 대 출고, 잔금 확인", "due": "다음주 화요일"})
    check("비슷한 문구 + 기한 변경 -> merged", r.get("status") == "merged" and r["note"]["dueAt"] == "2026-12-29", r)
    st, r = req("POST", "/api/notes", {"text": "쏘카 GLC 2대 출고 잔금 체크", "priority": "B"})
    check("비슷한 문구 + 등급 변경 -> merged B", r.get("status") == "merged" and r["note"]["priority"] == "B", r)
    st, r = req("POST", "/api/notes", {"text": "쏘카 GLC 2대 출고 잔금 체크해서 담당자에게 전달", "action": "update"})
    check("action=update 로 내용 갱신", r.get("status") == "merged" and "담당자" in r["note"]["text"], r)
    st, r = req("POST", "/api/notes", {"text": "명함 추가 주문", "priority": "B"})
    check("다른 일은 새로 추가", r.get("status") == "added" and len(notes()) == 2, r)
    st, r = req("POST", "/api/notes", {"text": "판매왕 업데이트 확인", "sourceBot": "숫자맨"})
    check("sourceBot 기록", r["note"].get("sourceBot") == "숫자맨", r)
    st, r = req("POST", "/api/notes", {"text": "내일 홍길동 고객님 통화"})
    check("기한 칸이 비면 본문에서 기한 추출", r["note"].get("dueAt") != "" and r["note"]["due"].startswith("내일 ("), r)
    st, r = req("POST", "/api/notes", [{"text": "배열 메모 하나"}, {"text": "배열 메모 하나"}])
    sts = [x["status"] for x in r.get("results", [])]
    check("배열 요청도 중복 병합", sts == ["added", "duplicate"], r)

    # ---------- 완료 / 재부활 방지 ----------
    reset()
    req("POST", "/api/notes", {"text": "김예시 대표님 CLE 53 보험 등록 마무리", "due": "오늘"})
    st, r = req("POST", "/api/notes/resolve", {"match": "김예시 보험", "op": "done"})
    check("내용으로 완료 처리(resolve)", st == 200 and r["note"]["done"] is True, r)
    st, r = req("POST", "/api/notes", {"text": "김예시 대표님 CLE 53 보험·등록 마무리?"})
    check("완료된 메모 재전송 -> already_done", r.get("status") == "already_done", r)
    check("재부활 없음 (메모 1장, done 유지)", len(notes()) == 1 and notes()[0]["done"] is True, notes())
    st, r = req("POST", "/api/notes", {"text": "김예시 대표님 CLE 53 보험 등록 마무리", "action": "reopen"})
    check("action=reopen 이면 다시 붙임", r.get("status") == "merged" and r["note"]["done"] is False, r)
    st, r = req("POST", "/api/notes", {"text": "김예시 대표 보험", "action": "done"})
    check("POST action=done 으로 완료", r.get("status") == "done" and r["note"]["done"] is True, r)
    st, r = req("POST", "/api/notes", {"text": "전혀 다른 일", "action": "done"})
    check("없는 일 완료 요청 -> 404", st == 404, (st, r))
    reset()
    req("POST", "/api/notes", {"text": "박 고객 견적서 보내기"})
    req("POST", "/api/notes", {"text": "박 고객 시승 예약 잡기"})
    st, r = req("POST", "/api/notes/resolve", {"match": "박 고객", "op": "done"})
    check("완료 대상이 여러 개면 409 ambiguous", st == 409 and len(r.get("candidates", [])) == 2, (st, r))
    check("ambiguous 일 때 아무것도 완료 안 함", all(not n["done"] for n in notes()), notes())

    # ---------- v2.1: 사람·차종·대수 구분, 새 기한 재등장, 낮은 확신 ----------
    reset()
    req("POST", "/api/notes", {"text": "홍길동 대표님 출고 잔금 확인", "priority": "A"})
    st, r = req("POST", "/api/notes", {"text": "김예시 대표님 출고 잔금 확인", "priority": "A"})
    check("v2.1 다른 고객은 글자가 비슷해도 새로 붙임", r.get("status") == "added" and len(notes()) == 2, r)
    st, r = req("POST", "/api/notes", {"text": "홍길동 대표님 출고 잔금 체크"})
    check("v2.1 같은 고객 같은 일은 duplicate", r.get("status") == "duplicate", r)
    st, r = req("POST", "/api/notes", {"text": "홍길동고객님 출고 잔금 확인"})
    check("v2.1 붙여 쓴 '이름고객님'도 같은 사람", r.get("status") == "duplicate", r)
    reset()
    req("POST", "/api/notes", {"text": "홍길동 고객님 GLC 300 견적 보내기"})
    st, r = req("POST", "/api/notes", {"text": "홍길동 고객님 E300 견적 보내기"})
    check("v2.1 차종이 다르면 다른 일", r.get("status") == "added", r)
    st, r = req("POST", "/api/notes", {"text": "홍길동 고객님 GLC 견적 보내기"})
    check("v2.1 트림 없는 같은 차종은 같은 일", r.get("status") == "duplicate", r)
    reset()
    req("POST", "/api/notes", {"text": "예시상사 GLC 2대 출고 잔금"})
    st, r = req("POST", "/api/notes", {"text": "예시상사 GLC 3대 출고 잔금"})
    check("v2.1 대수가 다르면 다른 일", r.get("status") == "added", r)
    reset()
    req("POST", "/api/notes", {"text": "예시상사 대표님 통화"})
    st, r = req("POST", "/api/notes", {"text": "예시상사 대표님 방문"})
    check("v2.1 같은 사람이라도 할 일이 다르면 따로(통화/방문)", r.get("status") == "added", r)
    req("POST", "/api/notes", {"text": "홍길동 대표님 출고 일정 확인"})
    st, r = req("POST", "/api/notes", {"text": "홍길동 대표님 출고 잔금 확인"})
    check("v2.1 출고 일정/출고 잔금은 따로", r.get("status") == "added", r)
    st, r = req("POST", "/api/notes", {"text": "예시상사 대표님 통화 후 견적 정리"})
    check("v2.1 같은 사람 같은 일에 보충이 붙으면 duplicate", r.get("status") == "duplicate", r)
    reset()
    st, r = req("POST", "/api/notes", {"text": "등급 안 적은 봇 메모"})
    check("v2.1 등급 없으면 B", r["note"]["priority"] == "B", r)
    st, r = req("POST", "/api/notes", {"text": "긴급 등급 메모", "priority": "긴급"})
    check("v2.1 '긴급'은 A", r["note"]["priority"] == "A", r)
    reset()
    req("POST", "/api/notes", {"text": "홍길동 고객님 통화", "due": "오늘"})
    req("POST", "/api/notes/resolve", {"match": "홍길동 통화", "op": "done"})
    st, r = req("POST", "/api/notes", {"text": "홍길동 고객님 통화", "due": "다음주 화요일"})
    check("v2.1 끝낸 일이라도 뒤의 새 기한이면 새로 붙임", r.get("status") == "added" and len(notes()) == 2, r)
    st, r = req("POST", "/api/notes", {"text": "홍길동 고객님 통화"})
    check("v2.1 기한 없이 다시 오면 진행 중 메모와 duplicate", r.get("status") == "duplicate", r)
    reset()
    req("POST", "/api/notes", {"text": "홍길동 대표님 출고 잔금 확인"})
    st, r = req("POST", "/api/notes/resolve", {"match": "김예시님 잔금", "op": "done"})
    check("v2.1 다른 고객 이름으로는 완료 안 됨", st in (404, 409) and all(not n["done"] for n in notes()), (st, r))
    reset()
    req("POST", "/api/notes", {"text": "판매왕 업데이트 배포 승인 대기"})
    st, r = req("POST", "/api/notes/resolve", {"match": "판매왕 업데이트 끝났어", "op": "done"})
    check("v2.1 확신 낮으면 409 unsure, 아무것도 안 바꿈", st == 409 and r.get("status") == "unsure", (st, r))
    check("v2.1 unsure 뒤 메모 그대로", all(not n["done"] for n in notes()), notes())
    st, r = req("GET", f"/api/parse-due?base={BASE}&text={q('2시간 뒤')}")
    check("v2.1 'N시간 뒤'는 02:00 으로 안 봄", r.get("dueAt") != "2026-12-25 02:00", r)
    st, r = req("GET", f"/api/parse-due?base={BASE}&text={q('다다음주')}")
    check("v2.1 '다다음주' -> 2027-01-10", r.get("dueAt") == "2027-01-10", r)
    st, r = req("GET", "/api/spec")
    check("v2.1 /api/spec 자기설명", st == 200 and isinstance(r, dict) and r.get("version") in ("v2.1", "v2.2") and len(r.get("endpoints", [])) >= 5, r if st != 200 else "")
    # 대기열: 읽지 못한 줄은 inbox_failed 로 남김
    reset()
    with open(os.path.join(DATA, "inbox.jsonl"), "w", encoding="utf-8") as fh:
        fh.write('{"text":"대기열 정상 줄","source":"ai"}\n{깨진 줄\n')
    t = [n["text"] for n in notes()]
    check("v2.1 대기열 정상 줄은 병합", "대기열 정상 줄" in t, t)
    check("v2.1 깨진 줄은 inbox_failed 에 보관", any(f.startswith("inbox_failed_") for f in os.listdir(DATA)), os.listdir(DATA))

    # ---------- v2.2 자동 업데이트(확인·서명·해시) ----------
    # 배포본 update_config.json 에는 주소가 들어 있으므로, 주소가 없을 때 꺼지는지는 설정 파일을 잠시 치우고 확인한다.
    _cfg = os.path.join(APP, "update_config.json")
    _cfg_bak = _cfg + ".bak"
    if os.path.exists(_cfg):
        os.replace(_cfg, _cfg_bak)
    st, r = req("GET", "/api/update/check?force=1")
    check("v2.2 주소 설정 전에는 업데이트 꺼짐", st == 200 and r.get("configured") is False and r.get("available") is False, r)
    if os.path.exists(_cfg_bak):
        os.replace(_cfg_bak, _cfg)
    st, r = req("POST", "/api/update/apply", {})
    check("v2.2 화면 버튼 표시 없는 설치 요청은 403", st == 403, (st, r))
    import http.server, threading, functools, hashlib, base64
    UPD = os.path.join(WORK, "updsrv"); os.makedirs(UPD, exist_ok=True)
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(http.server.SimpleHTTPRequestHandler, directory=UPD))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    UP = f"http://127.0.0.1:{srv.server_address[1]}"
    def ps(cmd):
        return subprocess.run([PWSH, "-NoProfile", "-Command", cmd], capture_output=True, text=True, timeout=60).stdout.strip()
    priv = os.path.join(WORK, "priv.xml"); pub = os.path.join(APP, "update_pubkey.xml")
    ps(f"$r=[System.Security.Cryptography.RSA]::Create(); $r.KeySize=2048; [IO.File]::WriteAllText('{priv}',$r.ToXmlString($true)); [IO.File]::WriteAllText('{pub}',$r.ToXmlString($false))")
    def sign(path):
        return ps(f"$r=[System.Security.Cryptography.RSA]::Create(); $r.FromXmlString([IO.File]::ReadAllText('{priv}')); [Convert]::ToBase64String($r.SignData([IO.File]::ReadAllBytes('{path}'),[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1))")
    zb = b"PK\x05\x06" + b"\x00" * 18  # 빈 zip
    open(os.path.join(UPD, "pkg.zip"), "wb").write(zb)
    def publish(sha):
        m = {"app": "TeamPostIt", "version": "9.9.9", "zip_url": UP + "/pkg.zip", "sha256": sha, "size": len(zb), "notes": "시험용"}
        mp = os.path.join(UPD, "update.json"); open(mp, "w", encoding="utf-8").write(json.dumps(m, ensure_ascii=False))
        open(os.path.join(UPD, "update.json.sig"), "w").write(sign(mp))
    json.dump({"manifest_url": UP + "/update.json", "signature_url": UP + "/update.json.sig", "check_hours": 6}, open(os.path.join(APP, "update_config.json"), "w"))
    publish("0" * 64)
    st, r = req("GET", "/api/update/check?force=1")
    check("v2.2 서명 맞는 새 버전 알림", st == 200 and r.get("ok") is True and r.get("available") is True and r.get("latest") == "9.9.9", r)
    st, r = req("POST", "/api/update/apply", {}, headers={"X-PostIt-UI": "1"})
    check("v2.2 zip 해시가 다르면 설치 안 함(bad_hash)", st == 409 and r.get("reason") == "bad_hash", (st, r))
    mp = os.path.join(UPD, "update.json"); t = open(mp, encoding="utf-8").read().replace("9.9.9", "9.9.8"); open(mp, "w", encoding="utf-8").write(t)
    st, r = req("GET", "/api/update/check?force=1")
    check("v2.2 서명 뒤 바뀐 update.json 은 거부(bad_signature)", r.get("ok") is False and r.get("reason") == "bad_signature" and r.get("available") is False, r)
    st, r = req("POST", "/api/update/apply", {}, headers={"X-PostIt-UI": "1"})
    check("v2.2 서명 틀리면 설치 안 함", st == 409 and r.get("reason") == "bad_signature", (st, r))
    open(pub, "w").write(open(priv).read())
    st, r = req("GET", "/api/update/check?force=1")
    check("v2.2 공개키 자리에 개인키가 있으면 쓰지 않음", r.get("reason") == "no_public_key", r)
    os.remove(pub); os.remove(os.path.join(APP, "update_config.json"))
    srv.shutdown()

    # ---------- 화면에서 직접 붙이기 ----------
    reset()
    st, r = req("POST", "/api/notes", {"text": "내일 세차", "source": "me"})
    check("화면 메모도 기한 정규화", r["note"]["due"].startswith("내일 ("), r)
    req("POST", "/api/notes", {"text": "내일 세차", "source": "me"})
    check("화면에서 직접 붙인 메모는 사용자 의도대로 추가", len(notes()) == 2, notes())

    # ---------- 입력 오류 ----------
    reset()
    st, r = req("POST", "/api/notes", {"text": {"a": 1}})
    check("text 가 객체면 400", st == 400, (st, r))
    st, r = req("POST", "/api/notes", {"content": "content 필드"})
    check("content 필드명 허용", st == 201, (st, r))
    st, r = req("POST", "/api/notes", None)
    check("빈 본문 400", st == 400, (st, r))
    st, r = req("POST", "/api/notes", {"text": "x" * 70000})
    check("64KB 초과 본문 400", st == 400, (st, r))
    st, r = req("POST", "/api/notes", {"text": "교차 출처"}, headers={"Origin": "https://evil.example"})
    check("다른 출처 요청 차단 403", st == 403, (st, r))
    st, r = req("PATCH", "/api/notes/none", {"done": True})
    check("없는 id 수정 404", st == 404, (st, r))
    st, r = req("POST", "/api/notes", {"text": "등급 없음"})
    nid = r["note"]["id"]
    st, r = req("PATCH", f"/api/notes/{nid}", {"due": "모레"})
    check("수정 시 기한 정규화", r["note"]["due"] == "모레 (" + r["note"]["dueAt"][5:].replace("-", "/") + ")", r)

    # ---------- UTF-8 / CP949 / 백업 / 복구 ----------
    reset(b"\xef\xbb\xbf" + json.dumps([{"id": "b1", "text": "BOM 메모"}], ensure_ascii=False).encode())
    check("BOM 붙은 UTF-8 읽기", [n["text"] for n in notes()] == ["BOM 메모"], notes())
    reset(json.dumps([{"id": "c1", "text": "한글 CP949 메모"}], ensure_ascii=False).encode("cp949"))
    got = [n["text"] for n in notes()]
    check("CP949 파일 한글 정상 읽기", got == ["한글 CP949 메모"], got)
    req("POST", "/api/notes", {"text": "CP949 뒤 추가"})
    raw = open(NOTES, "rb").read()
    try:
        raw.decode("utf-8"); utf8ok = True
    except UnicodeDecodeError:
        utf8ok = False
    check("CP949 파일은 저장 후 UTF-8 로 변환", utf8ok and "한글 CP949 메모" in raw.decode("utf-8", "replace"), raw[:80])
    bk = os.path.join(DATA, "backup")
    check("CP949 원본 백업 보관", any("from_cp949" in f for f in os.listdir(bk)), os.listdir(bk))

    reset(json.dumps([{"id": "k1", "text": "복구 대상 메모"}], ensure_ascii=False).encode())
    req("POST", "/api/notes", {"text": "백업 만들기용 메모"})  # 이 저장 직전 상태가 백업됨
    before = len([f for f in os.listdir(bk)])
    check("저장 전 자동 백업 생성", before >= 1, before)
    open(NOTES, "wb").write(b"{broken")
    st, r = req("GET", "/api/notes")
    texts = [n["text"] for n in r] if isinstance(r, list) else r
    check("손상 파일 -> 최근 백업에서 자동 복구", st == 200 and "복구 대상 메모" in texts, (st, texts))
    check("손상 파일 사본 보관", any("corrupt" in f for f in os.listdir(bk)), os.listdir(bk))

    # 백업이 전혀 없을 때 손상 파일을 덮어쓰지 않는지
    stop()
    for f in os.listdir(bk): os.remove(os.path.join(bk, f))
    open(NOTES, "wb").write(b"{broken2")
    start()
    st, r = req("GET", "/api/notes")
    st2, r2 = req("POST", "/api/notes", {"text": "손상 뒤 추가"})
    check("백업 없으면 손상 파일 읽기 503", st == 503, (st, r))
    check("백업 없으면 손상 파일 덮어쓰기 안 함", st2 == 503 and open(NOTES, "rb").read() == b"{broken2", (st2, open(NOTES, "rb").read()))

    # ---------- 대기열 inbox.jsonl ----------
    reset()
    req("POST", "/api/notes", {"text": "기존 메모"})
    with open(os.path.join(DATA, "inbox.jsonl"), "w", encoding="utf-8") as f:
        f.write(json.dumps({"text": "서버 꺼졌을 때 봇이 남긴 메모", "due": "내일"}, ensure_ascii=False) + "\n")
        f.write(json.dumps({"text": "기존 메모"}, ensure_ascii=False) + "\n")
    ns = notes()
    t = [n["text"] for n in ns]
    check("inbox.jsonl 대기열 자동 병합", "서버 꺼졌을 때 봇이 남긴 메모" in t, t)
    check("대기열 병합 때도 중복 방지", t.count("기존 메모") == 1, t)
    check("대기열 처리 후 파일 이동", not os.path.exists(os.path.join(DATA, "inbox.jsonl")))
    inb = [n for n in ns if n["text"].startswith("서버 꺼졌을")]
    check("대기열 메모도 기한 정규화", inb and inb[0]["due"].startswith("내일 ("), inb)

    # ---------- 구버전 데이터 호환 ----------
    reset(json.dumps([{"id": "o1", "text": "구버전 메모", "priority": "A", "due": "내일", "source": "ai", "done": False,
                       "createdAt": "2026-12-25T09:00:00+09:00", "updatedAt": "2026-12-25T09:00:00+09:00", "color": "yellow"}], ensure_ascii=False).encode())
    o = notes()[0]
    check("구버전 메모의 '내일'도 작성일 기준 날짜로 변환", o["dueAt"] == "2026-12-26" and o["due"] == "내일 (12/26)", o)

    # ---------- 자가진단 ----------
    st, r = req("GET", "/api/diagnose")
    check("자가진단 API 응답", st == 200 and isinstance(r.get("checks"), list) and len(r["checks"]) >= 4, r)

    # ---------- 아이콘 ----------
    ico = open(os.path.join(SRC, "postit.ico"), "rb").read()
    import struct
    n = struct.unpack("<H", ico[4:6])[0]
    sizes = sorted((ico[6 + 16 * i] or 256) for i in range(n))
    check("C안 ico 멀티 해상도 16~256", sizes == [16, 24, 32, 48, 64, 128, 256], sizes)
finally:
    stop()

passed = sum(1 for _, ok in results if ok)
print(f"\n결과: {passed}/{len(results)} 통과")
shutil.rmtree(WORK, ignore_errors=True)
sys.exit(0 if passed == len(results) else 1)
