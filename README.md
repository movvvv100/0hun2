# LOCALMATE

낯선 동네에서 지금 상황에 맞는 곳을 찾아 주는 iPhone 앱.
"기차 전까지 1~2시간 조용히 작업할 곳"처럼 적으면 시간·목적·분위기를 읽어 주변 장소를 모으고, 상황이 바뀌면 다시 추천한다.

## 화면

| 상황을 말로 적기 | 시간에 맞는 추천 | 상황이 바뀌면 다시 | 세 곳 코스 | 시간 지도 |
|---|---|---|---|---|
| <img src="docs/images/1-input.jpg" width="170" alt="상황 입력"> | <img src="docs/images/2-picks.jpg" width="170" alt="추천 카드"> | <img src="docs/images/3-changed.jpg" width="170" alt="다시 추천"> | <img src="docs/images/4-course.jpg" width="170" alt="코스"> | <img src="docs/images/5-time-map.jpg" width="170" alt="시간 지도"> |

GitHub Actions의 iPhone 시뮬레이터에서 찍은 화면이다.

## 할 수 있는 것

| 이렇게 말하면 | 이렇게 한다 |
|---|---|
| "기차 전까지 1시간 반 작업할 곳" | 목적과 남은 시간을 읽고, 다녀올 수 있는 곳을 최대 3곳 고른다 |
| "기차 30분 늦어진대", "문 닫았어", "고기는 못 드셔" | 앞의 조건에 이어서 다시 고르고, 무엇이 바뀌었는지 보여 준다 |
| "전시 보고 파스타" | 두세 곳을 시간 안에 돌아오는 코스로 잇는다 |
| "두 번째 거 언제까지야?" | 자료로 답하고, 자료에 없으면 없다고 한다 |
| "거기로 갈게", "다음은?" | 길 안내를 시작하고 나서야 할 시각을 알려 준다 |

**시간 지도**에서는 남은 시간과 최소 체류를 바꿔 보며 갈 수 있는 곳이 어떻게 줄어드는지 본다. 출발이 늦어질 때를 미리 돌려 보고 플랜 B도 받는다. 자세한 설명은 [docs/time-visuals.md](docs/time-visuals.md)에 있다. AI Agent의 도구와 검사 규칙은 [AGENT_SPEC.md](AGENT_SPEC.md)에 있다.

## 처음 받았을 때

필요한 것: Mac, Xcode(iOS 17 이상), Python 3.9 이상

1. 공공데이터포털에서 [상가(상권)정보 API](https://www.data.go.kr/data/15012005/openapi.do)를 활용신청하고 **각자** 인증키를 받는다.
2. 서버를 켠다.
   ```
   cd server
   python3 set_key.py        # 키 저장 (처음 한 번)
   python3 app.py --check    # 확인
   python3 set_gemini_key.py # AI 키 저장 (처음 한 번)
   python3 try_ask.py        # AI Agent만 시험
   python3 app.py            # 켜 둔 채로 앱 실행
   ```
3. `LOCALMATE.xcodeproj`를 열고 ⌘R. 실제 아이폰에서는 Signing & Capabilities의 Team을 본인 것으로 고른다.

키가 없어도 홍대·용산·성수·강남 등 저장해 둔 동네에서는 서버가 규칙으로 추천한다. 공공데이터 키는 다른 동네를 찾을 때, Gemini 키는 AI Agent를 켤 때 필요하다.

서버 없이도 앱은 실행된다. 그때는 Apple 지도와 저장된 용산구 목록만 쓴다.

## 폴더

| 위치 | 내용 |
|---|---|
| `ContentView.swift` | 지도, 꾹 누르기, 조건 입력 화면 |
| `CollectedPlacesView.swift` | 모은 장소 목록과 상황 변경 |
| `IntentParser.swift` | 문장에서 시간·예산·목적 읽기 |
| `PlaceFinder.swift` | 장소 검색과 순위 |
| `AgentPicks.swift` | 추천 카드, 상황 변화 버튼, 가기로 한 곳과 나설 시각 |
| `TimeVisuals.swift` | 시간 지도, 복귀 타임라인, 출발 지연 시뮬레이션 |
| `ServerConfig.swift` | 서버 주소 |
| `OriginStore.swift` | 출발점(현재 위치, 동네 검색) |
| `PlanModels.swift`, `PlanResultView.swift` | 검증된 정보로 추천하는 화면 미리보기(가상 장소) |
| `server/` | 전국 가게 검색 서버, 추천 판정 엔진. 설명은 `server/README.md` |
| `contracts/` | 앱과 서버가 함께 쓰는 JSON |

## 아직 안 되는 것

- 영업시간은 OpenStreetMap에 적힌 가게와 공식 안내를 확인한 62곳(2026-12-31 확인, 90일 뒤에는 쓰지 않음)만 안다. 나머지는 업종이 보통 닫는 시각으로 짐작해 뒤로 보낸다(팀이 정한 어림값).
- 가격과 실제로 조용한지는 모른다. 예산은 넘기 쉬운 업종을 뒤로 보내는 데만 쓴다.
- AI Agent(Gemini)는 `server/.env`에 `GEMINI_API_KEY`가 있을 때만 켜진다. Ollama는 `AI_PROVIDER=ollama`로 켠다. 둘 다 없거나 실패하면 정해진 규칙으로 고른다.
- 도보 시간은 직선거리로 추정한다.

## 함께 작업할 때

- 인증키가 든 `server/.env`는 올리지 않는다. `.gitignore`에 들어 있다.
- 작업 전에 pull, 끝나면 테스트 후 push: `cd server && python3 -m unittest discover tests`
- `LOCALMATE.xcodeproj`를 둘이 동시에 고치면 충돌이 나기 쉽다. 새 Swift 파일을 추가할 때는 서로 알린다.

## 데이터 출처

- 가게: 소상공인시장진흥공단 상가(상권)정보, 공공데이터포털
- 공원·전시·영업시간: © OpenStreetMap contributors, [ODbL](https://www.openstreetmap.org/copyright)
- 지점별 영업시간: 브랜드·시설의 공식 안내. 곳마다 `server/data/store_hours.csv`에 출처 주소와 확인일이 있다. 다시 모으는 방법은 `docs/store-hours.md`
- 날씨: [Open-Meteo.com](https://open-meteo.com/) (CC BY 4.0)
- 팝업·굿즈: 주최사 공지와 팝업 안내 글을 직접 확인해 정리. 곳마다 `server/data/events.csv`에 출처 주소가 있다
- 지도와 길찾기: Apple 지도

## 추천이 나오는 순서

1. 앱이 `/v1/ask`를 `mode: "fast"`로 부른다. 규칙으로 읽고 골라 바로 보여 준다.
2. AI가 연결되어 있으면 같은 요청을 `mode: "ai"`로 다시 보낸다. AI Agent가 `search_places`, `plan_course`, `check_weather`, `finish`를 골라 쓰며 다시 고르고, 답이 오면 카드를 바꾼다. 그 사이에 "여기로 갈게요"를 눌렀으면 바꾸지 않는다.
3. 상황이 바뀌면(버튼 다섯 개 또는 문장) 앞의 조건, 보여 준 곳, 지난 시간을 함께 보낸다. 서버는 새 추천과 `changes`(무엇이 달라졌는지)를 돌려준다.
4. 가게 앞에서 "문 닫았어요"를 누르면 `here`(그 가게 위치)를 함께 보낸다. 서버는 거기서 다음 곳까지, 다음 곳에서 처음 출발점까지로 시간을 계산한다.
5. "밥 먹고 카페"처럼 두 곳을 말하면 `course.py`가 시간 안에 돌아오는 코스를 계산한다. AI는 `plan_course` 도구로 같은 계산을 쓴다.

버튼으로 말한 변화는 뜻이 분명하므로 코드가 조건을 바꾸고, AI는 그 조건 안에서 고르기만 한다. AI가 쓴 이유에 확인하지 않은 사실, 틀린 시간, 멀리 있는데 가깝다는 말이 있으면 코드가 아는 사실로 바꿔 쓴다.

| 서버 파일 | 하는 일 |
|---|---|
| `ask.py` | 요청 읽기, 상황 변화, 바뀐 점, 추천 이유 |
| `agent.py`, `gemini.py`, `local_ai.py` | AI Agent 반복 구조와 연결 |
| `ranking.py`, `quality.py` | 순위, 상호명 정리, 시각·날씨·예산 반영 |
| `rules.py`, `food.py`, `areas.py` | AI 없이 문장 읽기, 피하는 음식, 다른 동네 |
| `course.py`, `time_map.py` | 여러 곳을 잇는 코스, 시간 지도와 지연 시뮬레이션 |
| `events.py`, `data/events.csv` | 직접 확인해 모은 팝업·전시·굿즈 목록 |
| `public_places.py`, `hours.py`, `weather.py` | 가게 목록, 영업시간, 날씨 |

## 자동 확인

GitHub에 올리면 서버 테스트와 앱 빌드를 하고, 시뮬레이터에서 앱을 움직이며 화면을 찍는다(Actions의 `screens`). 앱은 디버그 빌드에서 `-demo 1`로 켰을 때만 저절로 움직인다.

## 시연 전 점검

서버를 켠 채 `python3 server/check_demo.py`(포트가 다르면 뒤에 `http://127.0.0.1:8002`)를 돌리면 시연 문장 여덟 개를 그대로 보내 보고, 키·AI·팝업 기간에 문제가 있으면 할 일을 알려 준다. AI를 다섯 번쯤 부르므로 발표 직전에 여러 번 돌리지 않는다.
