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
| `AgentPicks.swift` | 서버의 AI Agent에게 묻고 고른 곳 보여주기 |
| `OriginStore.swift` | 출발점(현재 위치, 동네 검색) |
| `PlanModels.swift`, `PlanResultView.swift` | 검증된 정보로 추천하는 화면 미리보기(가상 장소) |
| `server/` | 전국 가게 검색 서버, 추천 판정 엔진. 설명은 `server/README.md` |
| `contracts/` | 앱과 서버가 함께 쓰는 JSON |

## 아직 안 되는 것

- 영업시간·가격·실제로 조용한지는 확인하지 않는다. 예산도 목록에 반영되지 않는다.
- AI Agent(Gemini)는 `server/.env`에 `GEMINI_API_KEY`가 있을 때만 켜진다. 없거나 실패하면 정해진 규칙으로 문장을 읽는다.
- 도보 시간은 직선거리로 추정한다.

## 함께 작업할 때

- 인증키가 든 `server/.env`는 올리지 않는다. `.gitignore`에 들어 있다.
- 작업 전에 pull, 끝나면 테스트 후 push: `cd server && python3 -m unittest discover tests`
- `LOCALMATE.xcodeproj`를 둘이 동시에 고치면 충돌이 나기 쉽다. 새 Swift 파일을 추가할 때는 서로 알린다.

## 데이터 출처

소상공인시장진흥공단 상가(상권)정보(공공데이터포털), Apple 지도
