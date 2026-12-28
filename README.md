# LOCALMATE

낯선 동네에서 지금 상황에 맞는 곳을 찾아 주는 iPhone 앱. 같은 서버가 **링크로 여는 웹 화면**도 함께 내보낸다.
"기차 전까지 1~2시간 조용히 작업할 곳"처럼 적으면 시간·목적·분위기를 읽어 주변 장소를 모으고, 상황이 바뀌면 다시 추천한다.

## 처음 받았을 때

필요한 것: Mac, Xcode(iOS 17 이상), Python 3.9 이상

1. 공공데이터포털에서 [상가(상권)정보 API](https://www.data.go.kr/data/15012005/openapi.do)를 활용신청하고 **각자** 인증키를 받는다.
2. 서버를 켠다.
   ```
   cd server
   python3 set_key.py        # 키 저장 (처음 한 번)
   python3 app.py --check    # 확인
   python3 set_key.py --gemini   # AI 에이전트용 Gemini 키 (Google AI Studio에서 발급)
   python3 app.py --check-ai     # AI 확인
   python3 app.py            # 켜 둔 채로 앱 실행
   ```
3. `LOCALMATE.xcodeproj`를 열고 ⌘R. 실제 아이폰에서는 Signing & Capabilities의 Team을 본인 것으로 고른다.

Gemini 키가 없으면 AI 추천만 빠지고 나머지는 그대로 된다. 서버 없이도 앱은 실행된다. 그때는 Apple 지도와 저장된 용산구 목록만 쓴다.

## Mac 없이 쓰기 (서버를 클라우드에 올리기)

1. [Render](https://render.com)에 GitHub 계정으로 가입하고 New > Blueprint에서 이 저장소를 고른다. `render.yaml`이 설정을 채운다.
2. 화면이 물어보는 키를 직접 넣는다. `KAKAO_REST_KEY`는 없으면 비워 둔다.
3. 만들어진 `https://...onrender.com` 주소가 웹 화면이다. 앱에서 쓰려면 같은 주소를 **설정(톱니바퀴) > 서버 주소**에 넣고 "연결 확인"을 누른다.

무료 서버는 한동안 쓰지 않으면 쉬고, 다시 켜지는 데 1분쯤 걸린다. 발표 직전에 앱을 한 번 열어 둔다. 공공데이터 API가 해외 서버의 접속을 받는지는 올린 뒤 확인해야 한다.

## 웹으로 보기

서버를 켜고 브라우저에서 `http://127.0.0.1:8000`을 연다. 클라우드에 올렸다면 그 주소가 바로 웹 화면이다. Xcode나 iPhone이 없는 사람에게는 이 링크를 보낸다.

- 꾹 눌러 모으기, 문장으로 찾기, 1차·2차 코스, 나설 시각이 모두 된다. 알림은 앱에서만 온다.
- AI 키가 없거나 AI가 답하지 않으면 정해진 규칙(`server/rules.py`, 앱의 `IntentParser.swift`와 같음)으로 찾는다.
- 웹의 "현재 위치"는 `https` 주소나 이 Mac에서만 쓸 수 있다.

## 가게 목록을 안정적으로 쓰기

공공데이터 API는 느려지거나 멈출 때가 있다(2026-12-28 저녁에 한 번 부르는 데 30초를 넘기거나 실패했다). 전국 파일을 한 번 받아 두면 이 문제가 없어진다.

1. [상가(상권)정보 파일](https://www.data.go.kr/data/15083033/fileData.do)에서 ZIP을 받는다. 무료이고 이용허락범위 제한이 없다.
2. `cd server && python3 build_shops.py ~/Downloads/받은파일.zip`

## 고른 다음

- "여기로 갈게요"를 누르면 돌아올 시각에서 도보 시간과 여유 7분을 빼 **나설 시각**을 계산하고, 5분 전과 그 시각에 알림을 보낸다.
- 가 보니 닫혔으면 "다시 찾기"를 누른다. 그 가게를 빼고 **남은 시간**으로 다시 찾는다.

## 폴더

| 위치 | 내용 |
|---|---|
| `ContentView.swift` | 지도, 꾹 누르기, 조건 입력 화면 |
| `CollectedPlacesView.swift` | 모은 장소 목록과 상황 변경 |
| `IntentParser.swift` | 문장에서 시간·예산·목적 읽기 |
| `PlaceFinder.swift` | 장소 검색과 순위 |
| `AgentStore.swift` | AI 에이전트에게 묻고 답 받기 |
| `CourseStore.swift` | 1차 → 2차 코스 |
| `VisitStore.swift` | 방문 중 카드, 나설 시각 알림 |
| `WalkTimes.swift` | Apple 지도 도보 길로 시간 다시 재기 |
| `PlaceMemory.swift` | 문 닫은 곳 기억 (이 아이폰에만) |
| `SettingsView.swift`, `ServerConfig.swift` | 설정, 서버 주소 |
| `AGENT_SPEC.md` | AI 에이전트 정의서 |
| `OriginStore.swift` | 출발점(현재 위치, 동네 검색) |
| `PlanModels.swift`, `PlanResultView.swift` | 검증된 정보로 추천하는 화면 미리보기(가상 장소) |
| `server/web/` | 링크로 여는 웹 화면 |
| `server/` | 전국 가게 검색 서버, 추천 판정 엔진. 설명은 `server/README.md` |
| `contracts/` | 앱과 서버가 함께 쓰는 JSON |

## 아직 안 되는 것

- 가격과 실제로 조용한지는 알 수 없다. 예산도 목록에 반영되지 않는다.
- 영업시간은 OpenStreetMap에 적힌 곳(전국 약 3,900곳)만 나온다. 참여자가 적은 정보라 실제와 다를 수 있다.
- 도보 시간은 AI가 고른 곳과 목록 위쪽만 Apple 지도로 다시 잰다. "약"이 붙은 값은 직선거리로 추정한 것이다.

## AI 에이전트

Gemini가 문장을 읽고 `search_places`(가게 검색), `plan_course`(1차 → 2차 코스), `check_weather`(날씨), `verify_places`(카카오맵에 아직 있는지) 중 필요한 도구를 골라 쓴 뒤 1~3곳을 고른다. 거리·시간 계산과 답 검증은 코드가 한다.

- `verify_places`는 서버에 카카오 REST API 키가 있을 때만 쓴다(`python3 set_key.py --kakao`). 카카오 응답은 비교한 뒤 버린다.
- 목록에 없는 가게를 고르면 버리고, 추천 이유도 데이터로 확인되는 것만 보여준다.
- Gemini에는 사용자의 위치를 보내지 않는다. 문장, 조건, 지금 시각, 공공데이터 가게 이름만 보낸다.
- 무료 등급에서는 보낸 내용이 Google 제품 개선에 쓰일 수 있으니 개인정보를 적지 않는다.
- 평가: `cd server && python3 run_eval.py`. 실제 AI로 20건을 돌려 `result_eval.md`에 저장한다.

## 함께 작업할 때

- 인증키가 든 `server/.env`는 올리지 않는다. `.gitignore`에 들어 있다.
- 작업 전에 pull, 끝나면 테스트 후 push: `cd server && python3 -m unittest discover tests`
- `LOCALMATE.xcodeproj`를 둘이 동시에 고치면 충돌이 나기 쉽다. 새 Swift 파일을 추가할 때는 서로 알린다.

## 데이터 출처

소상공인시장진흥공단 상가(상권)정보(공공데이터포털), Apple 지도, © OpenStreetMap contributors(ODbL 1.0), 날씨: Open-Meteo.com, 장소 확인: 카카오맵 오픈 API(키가 있을 때)

## 결과를 보여 주는 순서

가진 것부터 바로 보여 주고 나머지는 도착하는 대로 더한다.

1. 이미 받아 둔 서버 목록(출발점마다 10분 동안 재사용), 없으면 아이폰에 저장된 지난 목록이나 앱에 넣어 둔 용산구 목록
2. Apple 지도 검색 셋(동시에 보냄)과 서버 목록 중 먼저 온 것
3. 나머지

목적이나 시간을 바꾸면 서버에 다시 묻지 않고 받은 목록에서 고른다. 글로 찾을 때는 손을 뗀 뒤의 연출을 1초까지만 기다린다.
걷는 속도와 여유 시간은 설정에서 바꾸며, 앱과 서버가 같은 값으로 계산한다.

## 추천을 고르는 방식

공공데이터는 '등록된 상호와 업종'이라 그대로 쓰면 회사 이름, 고시원, 구내식당이 섞인다. 서버의 `quality.py`가 이를 다듬고, 앱과 웹은 서버가 보낸 값으로 순위를 매긴다(규칙을 두 번 적지 않는다).

| 보는 것 | 예 |
|---|---|
| 이름 정리 | "메가엠지씨커피서면 3호점"은 "메가MGC커피 서면3호점"으로, 두 번 등록된 곳은 하나로 |
| 목적과 맞는지 | 고시원과 만쥬 가게는 작업할 곳에서 빼고, 자리가 적은 테이크아웃 커피는 뒤로 |
| 지금 시각 | 영업시간을 모르면 그 업종이 보통 닫는 시각인지 보고 뒤로 보내며 "이 시간엔 닫는 곳이 많아요"라고 알린다 |
| 날씨 | 비나 눈, 심한 더위나 추위에는 공원과 시장을 뒤로 |
| 필요한 시간 | 영화관은 100분, 고깃집은 40분이 안 되면 빼거나 뒤로 |
| 예산 | 가격 자료는 없어서, 예산을 넘기 쉬운 업종만 뒤로 |

업종별 시간과 금액은 팀이 정한 어림값이다. 실제 영업시간을 알면 그쪽이 먼저다.

## AI가 없을 때

Gemini 키가 없거나 한도를 넘거나 답이 늦으면 `/v1/agent`는 멈추지 않고 규칙으로 답한다(`agent.by_rules`). 응답의 `model`이 비어 있고 `fallback`에 이유가 들어가며, 화면에도 "AI가 고른 곳" 대신 "말한 상황에 맞는 곳"이라고 적는다. 문장 읽기는 `rules.understand`가 맡고, `tests/sentences.json`의 110문장으로 확인한다.
