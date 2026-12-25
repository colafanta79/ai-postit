# AI 포스트잇 자동 캐치 점검 + 고도화 설계안 (2026-12-25 12:05 KST)

## 아이콘 시안
- icons/postit_icon_A_buttercream_pin.png
- icons/postit_icon_B_glass_card_gold_coral.png
- icons/postit_icon_C_desktop_sticker_check.png
- icons/icons_compare_small_sizes.png

## 점검 대상
- 배포팩: /workspace/team-postit/src (postit_server.ps1, app.js, index.html, 설치.bat/install.ps1, launch.*, 제거.bat/uninstall.ps1, AI봇_연동지시문.txt)
- 북산: 박스 사본 /workspace/buksan_routine/pickle_relay.py (2026-12-24 16:41) 의 postit_* 함수, 데이터 C:\Users\<사용자>\Scripts\pickle_relay\postits.json, API /api/postits
- 서버는 박스의 동일 코드 사본(포트 18791, 임시 데이터)으로 실제 호출 시험. 시험 뒤 임시 데이터는 원래대로 복원.

## 발견한 오류·취약점
배포팩 (실제 호출로 확인한 것은 [확인] 표시)
1. [확인] POST /api/notes 에 중복 검사가 없다. 같은 문장을 두 번 보내면 두 장 붙는다. 비슷한 문장("쏘카 GLC 두 대 출고, 잔금 확인")도 그대로 추가된다.
2. [확인] 완료(done)된 메모와 같은 내용을 다시 보내면 새 메모로 다시 붙는다.
3. [확인] 봇이 notes.json 을 직접 고치는 방식은 잠금이 없다. 봇이 읽은 뒤 서버가 저장하고, 봇이 예전 내용에 자기 메모를 더해 쓰면 그사이 사용자가 붙인 메모가 사라진다(재현됨). 지시문은 직접 파일 수정을 허용하고 있다.
4. [확인] CP949(ANSI)로 저장된 파일은 한글이 깨진 채 읽히고, 다음 저장 때 깨진 글자가 그대로 굳는다. 메모장이 ANSI로 저장하거나 일부 봇이 기본 인코딩으로 쓰면 생긴다.
5. [확인] 기한(due)은 글자 그대로 저장된다. "내일", "다음주 금요일", "월말"이 날짜로 바뀌지 않아 날이 지나면 뜻이 달라지고, 기한 지남 표시·정렬도 못 한다. 24자를 넘으면 중간에서 잘린다("...오후 5시까").
6. [확인] 등급이 없으면 A가 되고, "C"·"긴급" 같은 값도 A가 된다. 기본값이 A라서 보드가 A급으로 넘칠 수 있다.
7. [확인] text 가 객체이면 "@{a=1}" 이라는 메모가 붙는다. content/memo/title 같은 다른 필드명은 400으로 거절된다.
8. [확인] 어느 봇이 붙였는지(숫자맨 등) 기록할 필드가 없어 추가 필드는 버려진다.
9. 서버는 바탕화면 아이콘을 눌러야 켜지고, 로그인 시 자동 시작이 없다. PC를 재부팅한 뒤 앱을 열기 전에는 봇의 POST 가 실패한다. 지시문은 이때 파일 직접 수정으로 넘어가게 되어 있어 3번 위험이 커진다.
10. 포트 18791을 다른 프로그램이 쓰고 있으면 서버는 조용히 끝나고, launch 는 10초 기다린 뒤 엉뚱한 화면을 열 수 있다.
11. 화면의 수정·완료·삭제 실패는 조용히 무시된다(catch 빈 처리). 사용자는 저장된 줄 안다.
12. 지시문이 한 줄짜리 긴 문단이고, 무엇을 붙이고 무엇을 붙이지 않을지 기준, 갱신(날짜 변경) 처리, 완료 대상 찾기 방법이 없다. 웹 전용 봇은 로컬 주소·파일에 접근할 수 없다는 한계도 그대로다.
13. 백업·되돌리기가 없다(제거 때만 백업). 깨진 파일은 503으로 보호되는 점은 좋다[확인].
14. 현재 아이콘(postit.ico)은 검은 배경의 투박한 그림이라 새 시안으로 교체가 필요하다.

북산 (박스 사본 기준, 미니 실제 파일은 확인하지 않음)
1. 자동 고정은 봇 메시지가 [A] 또는 [A급]으로 시작할 때만 작동한다(postit_auto). 표시 없이 대화에 나온 중요한 일정·마감·결정은 자동으로 잡히지 않는다. 팀장님이 말한 "대화 중 중요한 일을 알아서 캐치"와 가장 큰 차이다.
2. 중복 검사는 msg_id 가 같을 때만 한다. 내용이 같아도 새로 붙는다. 봇들은 postit_add.py 처럼 특정 단어가 들어 있는지로 각자 중복을 거른다.
3. [확인] postits.json 이 깨지거나 잠깐 읽히지 않으면 _postit_load 가 빈 목록을 돌려주고, 다음 추가 때 기존 메모 전체가 덮어써진다(재현됨).
4. 1:1 대화나 다른 봇(숫자맨 등)의 대화는 북산 메시지 흐름을 거치지 않으므로 자동 고정 대상이 아니다. 봇이 직접 API로 붙여야 한다.
5. due 는 공백 정리와 24자 자르기만 하고 날짜로 바꾸지 않는다.
6. 완료는 id 로만 할 수 있다. "그거 끝났어"처럼 내용으로 찾아 완료하는 기능이 없다.

## 참고한 자료
- Mem0 중복·모순 처리 논의: https://github.com/mem0ai/mem0/discussions/4787 (기존 기억을 함께 주고 ADD/UPDATE/DELETE/NOOP 로 판단, 관련 기억 연결)
- Microsoft Research, Domain Adaptation for Commitment Detection in Email (WSDM 2019): https://www.microsoft.com/en-us/research/publication/domain-adaptation-for-commitment-detection-in-email/ (약속·요청 문장 탐지)
- ko-date-parse (한국어 상대 날짜·시간 파서): https://github.com/youngkyo0504/ko-date-parse
- dateparser 한국어 지원: https://dateparser.readthedocs.io/
- RapidFuzz 유사도: https://github.com/rapidfuzz/RapidFuzz
- take-minutes (대화에서 결정·할 일 추출, 로컬 우선): https://github.com/danieliser/take-minutes
- meeting-action-tracker (담당·기한 추출, 기한 지남 표시): https://github.com/shaodi2026/meeting-action-tracker
- Claude Skill 작성 원칙(간결하게, 필요한 때만 읽기): https://platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices
- Claude memory tool: https://docs.claude.com/en/docs/agents-and-tools/tool-use/memory-tool

## 고도화 설계안 (북산 + 배포팩 공통)
### 1. 스마트 자동 캐치 스킬/지시문 (봇 쪽)
- 붙일 것: 결정된 일정·약속, 마감, 다시 연락할 고객, 팀장님/팀원이 "해야지·확인하자·잊지 말자"라고 한 일, 진행 중인 핵심 업데이트(예: 숫자맨 판매왕 업데이트), 승인 대기.
- 붙이지 않을 것: 이미 끝난 일, 단순 잡담·인사, 봇끼리의 작업 보고 중 할 일이 아닌 것, 같은 내용 반복.
- 출력 형식(한 건): {action: add|update|done|noop, text: "짧은 한 줄 주제\n보충", priority: A|B, due_text: 원문, due_at: YYYY-MM-DD[ HH:MM], source_bot, key: 고객명/주제 키워드}
- 붙이기 전에 현재 목록(GET)을 먼저 읽고, 같은 일이면 update, 끝났다는 말이면 done, 새 일이면 add.
- 문구는 팀장님 기준대로 짧은 한 줄 주제·키워드 메모.
- 북산은 [A] 접두어 방식은 그대로 두고, 접두어가 없어도 봇이 판단해 /api/postits 로 직접 붙이는 규칙을 추가.

### 2. 로컬 API 쪽 서버 기능
- POST 를 upsert 로: 정규화한 텍스트(공백·기호·==형광펜== 제거, 숫자 한글 표기 통일) 완전일치 → 중복 무시. 문자 2-gram + 키워드(고객명·차종·날짜) 유사도 0.82 이상 → 기존 메모 갱신 후보로 응답(merged/duplicate 상태와 기존 id 반환). 완료된 메모와 같으면 새로 붙이지 않고 "이미 완료됨" 응답.
- 내용으로 완료/갱신: POST /api/notes/resolve {match:"곽미경 통화", op:"done"|"update", ...}. 후보가 여럿이면 목록을 돌려주고 바꾸지 않음.
- 마감일 정규화: due 원문은 그대로 보여 주고 due_at 을 따로 저장. 오늘/내일/모레/글피, 이번 주·다음 주 ○요일, 월말/월초, 12/29, 12월 29일, 오후 5시, 퇴근 전 등을 Asia/Seoul 기준으로 변환. 애매하면 due_at 비움. 화면은 due_at 으로 기한 지남(빨강)·오늘(강조)·임박 정렬.
- 파일 안전: 봇은 파일 직접 수정 금지, API 만 사용. 서버가 꺼져 있으면 봇은 대기열 파일(inbox.jsonl)에 한 줄씩 덧붙이고, 서버가 켜질 때 잠금 안에서 합친다. 저장 전 notes.json 백업(최근 20개), 읽기 실패 시 빈 목록으로 덮어쓰지 않기(북산 _postit_load 수정), UTF-8 이 아니면 CP949 로 읽어 복구.
- 기록 필드: source_bot, key, due_at, history(변경 이력) 추가. 기존 필드는 그대로 호환.
- 로그인 시 서버 자동 시작(시작프로그램 바로가기, 창 없이), 포트 충돌 시 안내 문구.

### 3. 원클릭 자가진단
- 배포팩에 "점검.bat" 추가: 서버 응답(/api/health), 포트 점유 프로그램, notes.json 존재·JSON 정상·인코딩, 메모 수, 중복 후보, 바탕화면 바로가기, 자동 시작 여부를 점검하고 고칠 수 있는 것은 고친 뒤 결과를 한글로 보여 줌. API 로는 GET /api/diagnose.

### 4. 검증
- 시험 대화 세트(일정 결정, 날짜 변경, 완료 선언, 같은 일 다른 표현, 잡담)로 붙임/갱신/완료/무시가 맞는지 확인.
- 동시에 쓰기 시험, CP949·깨진 파일 시험, 재부팅 뒤 서버 꺼진 상태 시험.
