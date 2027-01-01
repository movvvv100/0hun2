# LOCALMATE

낯선 동네에서 지금 상황에 맞는 곳을 찾아 주는 iPhone 앱.
"기차 전까지 1~2시간 조용히 작업할 곳"처럼 적으면 시간·목적·분위기를 읽어 주변 장소를 모으고, 상황이 바뀌면 다시 추천한다.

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

서버 없이도 앱은 실행된다. 그때는 Apple 지도와 저장된 용산구 목록만 쓴다.

## 폴더

| 위치 | 내용 |
|---|---|
| `ContentView.swift` | 지도, 꾹 누르기, 조건 입력 화면 |
| `CollectedPlacesView.swift` | 모은 장소 목록과 상황 변경 |
| `IntentParser.swift` | 문장에서 시간·예산·목적 읽기 |
| `PlaceFinder.swift` | 장소 검색과 순위 |
| `AgentPicks.swift` | 추천 카드, 상황 변화 버튼, 가기로 한 곳과 나설 시각 |
| `ServerConfig.swift` | 서버 주소 |
| `OriginStore.swift` | 출발점(현재 위치, 동네 검색) |
| `PlanModels.swift`, `PlanResultView.swift` | 검증된 정보로 추천하는 화면 미리보기(가상 장소) |
| `server/` | 전국 가게 검색 서버, 추천 판정 엔진. 설명은 `server/README.md` |
| `contracts/` | 앱과 서버가 함께 쓰는 JSON |

## 아직 안 되는 것

- 영업시간은 OpenStreetMap에 적힌 일부 가게만 안다. 나머지는 업종이 보통 닫는 시각으로 짐작해 뒤로 보낸다(팀이 정한 어림값).
- 가격과 실제로 조용한지는 모른다. 예산은 넘기 쉬운 업종을 뒤로 보내는 데만 쓴다.
- AI Agent(Gemini)는 `server/.env`에 `GEMINI_API_KEY`가 있을 때만 켜진다. Ollama는 `AI_PROVIDER=ollama`로 켠다. 둘 다 없거나 실패하면 정해진 규칙으로 고른다.
- 도보 시간은 직선거리로 추정한다.

## 함께 작업할 때

- 인증키가 든 `server/.env`는 올리지 않는다. `.gitignore`에 들어 있다.
- 작업 전에 pull, 끝나면 테스트 후 push: `cd server && python3 -m unittest discover tests`
- `LOCALMATE.xcodeproj`를 둘이 동시에 고치면 충돌이 나기 쉽다. 새 Swift 파일을 추가할 때는 서로 알린다.

## 데이터 출처

소상공인시장진흥공단 상가(상권)정보(공공데이터포털), Apple 지도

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
| `rules.py` | AI 없이 문장 읽기 |
| `public_places.py`, `hours.py`, `weather.py` | 가게 목록, 영업시간, 날씨 |

## 자동 확인

GitHub에 올리면 서버 테스트와 앱 빌드를 하고, 시뮬레이터에서 앱을 움직이며 화면을 찍는다(Actions의 `screens`). 앱은 디버그 빌드에서 `-demo 1`로 켰을 때만 저절로 움직인다.

## 추천 분석 (별도 검토 브랜치)

시간 지도에서 **추천 분석**을 펼치면 후보 선별 단계, 체류시간 분포, 최대 3곳 비교 및 시간표 출처를 볼 수 있습니다. 기존 추천 카드의 **AI가 한 일**에서는 실제 도구 기록을 재생할 수 있습니다. [추천 분석 사용법과 검증 성적표](docs/decision-visuals.md)를 참고하세요.

## 시연 전 점검

서버를 켠 채 `python3 server/check_demo.py`(포트가 다르면 뒤에 `http://127.0.0.1:8002`)를 돌리면 시연 문장 여덟 개를 그대로 보내 보고, 키·AI·팝업 기간에 문제가 있으면 할 일을 알려 준다. AI를 다섯 번쯤 부르므로 발표 직전에 여러 번 돌리지 않는다.

## 내 장소와 방문 기록 (별도 검토 브랜치)

추천이나 시간 지도에서 북마크를 눌러 장소를 저장하고, 실제로 다녀온 뒤 직접 방문 기록을 남길 수 있어요. **내 장소 → 지금 갈 수 있는 내 장소**에서 저장 장소와 최근에 좋았던 방문을 기존 시간 지도의 현재 후보와 대조합니다. 저장/방문 기록은 기기에만 보관하고 서버 또는 AI에 보내지 않습니다. [설계 및 검증 내용](docs/visit-memory.md)

## 미리 걷기 (3D 실험 브랜치)

시간 지도의 선택한 장소에서 **미리 걷기**로 확인된 왕복 도보 동선을 3D 가상 무대에서 예행연습하고, 지연을 가정해 체류 및 복귀 가능 시간을 비교합니다. 따라 걷기/눈높이 시점, 경로 굽이·진행 지점, 조합 지연 가정과 기존 후보 기반 출발 전 플랜 B를 제공합니다. 실제 거리 풍경을 재현하는 내비게이션은 아닙니다. [사용법 및 데이터의 한계](docs/walk-rehearsal.md)
