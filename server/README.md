# LOCALMATE 서버 (판정 엔진)

파이썬 기본 기능만 쓰므로 따로 설치할 것이 없다. Python 3.9 이상.

```
cd server
python3 run.py                      # 가상 데이터로 처음 추천과 상황별 재추천
python3 -m unittest discover tests  # 테스트
python3 run.py --real --at "2026-12-28 14:00"   # 조사한 데이터
```

## 전국 가게 검색 서버

```
python3 set_key.py        # 인증키를 이 Mac에만 저장 (.env, 처음 한 번)
python3 app.py --check    # 성수·부산·안성에서 되는지 확인
python3 app.py            # 서버 켜기 (시뮬레이터용)
python3 app.py --lan      # 같은 와이파이의 아이폰용
```

- AI 에이전트: `python3 set_key.py --gemini`로 키를 넣고 `python3 app.py --check-ai`로 확인한다. 모델을 바꾸려면 `.env`에 `GEMINI_MODEL=모델이름`을 넣는다.
- 폐업 확인(선택): `python3 set_key.py --kakao`. 카카오맵에 가게가 아직 있는지 본다.
- 평가 20건: `python3 run_eval.py`. 정답은 `eval_cases.json`에 있고, 결과를 본 뒤에는 고치지 않는다.
- 한도(`limits.py`): 한 사람 1분에 가게 검색 30번·AI 6번, 전체 하루 가게 검색 1,500번·AI 200번.
- 클라우드에 올리는 법은 맨 위 `README.md`에 있다.
- `.env`에는 인증키가 들어 있다. 공유하거나 압축해서 제출할 때 빼야 한다.
- 아이폰에서 쓸 때는 앱의 설정(톱니바퀴) > 서버 주소에 `--lan` 실행 때 나온 주소를 넣는다.
- 가게 정보는 이름·업종·위치·주소다. 공원·전시·시장과 일부 영업시간은 OpenStreetMap(`data/osm_korea.csv`, 약 2만 곳)에서 더한다.
- 한 번 찾은 동네(약 500m 칸)는 `data/cells`에 저장해 30일 동안 바로 쓴다. 공공데이터 서버가 멈춰도 저장된 동네는 답한다.
- `python3 warm.py`: 주요 역 30곳 주변을 `data/warm`에 미리 받는다. 발표 전에 돌려 둔다.
- **전국 파일 쓰기(권장)**: [상가(상권)정보 파일](https://www.data.go.kr/data/15083033/fileData.do)을 받아 `python3 build_shops.py 받은파일.zip`을 한 번 실행한다. 그 뒤로는 가게 검색에 인증키도 공공데이터 서버도 필요 없다.
- 웹 화면(`web/`)은 `POST /v1/find`(규칙으로 찾기), `POST /v1/agent`(AI), `GET /v1/course`(코스), `GET /v1/spots`(역·동네 이름)를 쓴다. `rules.py`와 앱의 `IntentParser.swift`는 규칙이 같아야 하고, `tests/test_web.py`가 비교한다.
- `python3 build_osm.py`: OpenStreetMap 자료를 새로 받는다. 몇 달에 한 번이면 된다.

## 근거 조사: data/evidence_real.csv

엑셀이나 Numbers로 열어 한 줄에 한 곳씩 적고 **CSV로 저장**한다. `evidence_sample.csv`가 작성 예시다.

| 칸 | 적는 법 |
|---|---|
| 장소ID | `shops_yongsan_1km.csv`의 상가업소번호. 미리 채운 16곳은 그대로 둔다 |
| 이름, 분류 | 간판을 보고 직접 적은 이름, 팀이 정한 분류 |
| 직선거리_m | 미리 채워 둔 값은 역 대표 지점에서 계산한 거리. 실행할 때는 `shops.py`가 다시 계산한다 |
| 비용_원, 비용_기준 | 확인한 메뉴 가격과 메뉴 이름. 무료면 0 |
| 가는시간_분, 오는시간_분 | 정한 출구 기준으로 **각각** 잰 시간 |
| 체류_분 | 주문·대기를 포함한 예상 시간(팀의 가정) |
| 월~일 | `10:00-22:00`, 쉬는 시간은 `11:00-15:00, 17:00-21:00`, 쉬는 날은 `휴무`. 라스트오더가 있으면 마감 시각 대신 적는다 |
| 임시휴무일 | `2027-01-01`. 여러 날은 쉼표로 구분 |
| 차분함_시간대 | 직접 가서 조용했던 시간대만. `13:00-17:00` |
| 출처, 확인자, 확인일, 유효기한 | `현장 확인`, 이름, `2026-12-26`, 이 날짜가 지나면 추천에서 빠진다 |

- 모르는 칸은 비워 둔다. 추측해서 채우지 않는다. 빈 칸이 있는 곳은 추천에서 빠지고 `run.py`가 알려준다.
- 형식이 틀리면 몇 행인지 알려주고 DB는 바꾸지 않는다.
- 카카오 API 응답을 복사해 넣지 않는다.
- 미리 채운 후보는 2026년 9월 목록이라 문을 닫았을 수 있다. 영업 중인지 먼저 확인한다.

## 파일

- `planner.py` 판정과 순위. `evidence.py` CSV -> SQLite -> 후보. `service.py` 앱과 약속한 JSON.
- `shops.py` 장소 검색. 출처: 소상공인시장진흥공단 상가(상권)정보(2026년 9월). 발표·배포할 때 출처를 표시한다.
- `../contracts/fixtures/` 앱이 읽을 샘플 5종(정상, 조건 변경, 고른 곳 닫힘, 후보 없음, 오류). `make_fixtures.py`로 다시 만든다.

- `make_replay.py` 앱의 시연용 재생 파일(`../contracts/replay_table.json`)을 만든다. 가상 데이터나 판정을 바꾸면 다시 실행한다.

## 재추천 (POST /v1/replan)

시간 단축은 한 예시다. 바뀐 것만 `changes`에 넣는다.

```
{"previous": {처음 요청}, "changes": {"budget_krw": 10000}, "exclude_place_ids": [], "selected_place_id": "고른 장소 ID"}
```

- 바꿀 수 있는 조건: `available_minutes`, `budget_krw`, `radius_m`, `mood`
- 닫혔거나 못 가게 된 곳은 `exclude_place_ids`에 쌓는다.
- 실행제안서 6쪽의 `available_minutes`, `selected_scene` 형식은 이 형식으로 바뀌었다.

## 앱과 맞출 점

- 예산 제한 없음은 `budget_krw: null`. `0`은 무료인 곳만이라는 뜻이다.
- `data_mode`는 장소 검색 도구와 조사한 데이터를 함께 쓸 때 `live`가 된다.
- 24시를 넘겨 끝나는 계획은 만들지 않는다.
