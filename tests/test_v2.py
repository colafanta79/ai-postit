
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
    env = dict(os.environ, TEAMPOSTIT_PORT=str(PORT), TEAMPOSTIT_DATA=DATA)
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
    check("health v2", st == 200 and h.get("version") == "v2", h)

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
    st, r = req("POST", "/api/notes", {"text": "내일 곽미경 고객님 통화"})
    check("기한 칸이 비면 본문에서 기한 추출", r["note"].get("dueAt") != "" and r["note"]["due"].startswith("내일 ("), r)
    st, r = req("POST", "/api/notes", [{"text": "배열 메모 하나"}, {"text": "배열 메모 하나"}])
    sts = [x["status"] for x in r.get("results", [])]
    check("배열 요청도 중복 병합", sts == ["added", "duplicate"], r)

    # ---------- 완료 / 재부활 방지 ----------
    reset()
    req("POST", "/api/notes", {"text": "김학성 대표님 CLE 53 보험 등록 마무리", "due": "오늘"})
    st, r = req("POST", "/api/notes/resolve", {"match": "김학성 보험", "op": "done"})
    check("내용으로 완료 처리(resolve)", st == 200 and r["note"]["done"] is True, r)
    st, r = req("POST", "/api/notes", {"text": "김학성 대표님 CLE 53 보험·등록 마무리?"})
    check("완료된 메모 재전송 -> already_done", r.get("status") == "already_done", r)
    check("재부활 없음 (메모 1장, done 유지)", len(notes()) == 1 and notes()[0]["done"] is True, notes())
    st, r = req("POST", "/api/notes", {"text": "김학성 대표님 CLE 53 보험 등록 마무리", "action": "reopen"})
    check("action=reopen 이면 다시 붙임", r.get("status") == "merged" and r["note"]["done"] is False, r)
    st, r = req("POST", "/api/notes", {"text": "김학성 대표 보험", "action": "done"})
    check("POST action=done 으로 완료", r.get("status") == "done" and r["note"]["done"] is True, r)
    st, r = req("POST", "/api/notes", {"text": "전혀 다른 일", "action": "done"})
    check("없는 일 완료 요청 -> 404", st == 404, (st, r))
    reset()
    req("POST", "/api/notes", {"text": "박 고객 견적서 보내기"})
    req("POST", "/api/notes", {"text": "박 고객 시승 예약 잡기"})
    st, r = req("POST", "/api/notes/resolve", {"match": "박 고객", "op": "done"})
    check("완료 대상이 여러 개면 409 ambiguous", st == 409 and len(r.get("candidates", [])) == 2, (st, r))
    check("ambiguous 일 때 아무것도 완료 안 함", all(not n["done"] for n in notes()), notes())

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
