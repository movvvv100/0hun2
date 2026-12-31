"""AI 없이 문장 읽기. 앱의 IntentParser.swift와 같은 규칙이다. 한쪽을 고치면 다른 쪽도 고친다(tests/test_web.py가 비교한다)."""
from __future__ import annotations

import datetime
import re

import events

WALK = r"(?:편도|걸어서|도보)\s*(?:로\s*)?(\d+)\s*분|(\d+)\s*분\s*(?:(?:정도\s*)?거리|안쪽)"
ROUND_WALK = r"왕복\s*(?:도보\s*)?(\d{1,4})\s*분"
STAY = r"(?:최소(?:한)?|적어도|체류(?:\s*시간)?(?:은|는)?\s*(?:최소)?)\s*(\d{1,4})\s*분(?!\s*(?:전|뒤|남|거리|걸어|도보))|(?<=에서)\s*(\d{1,4})\s*분\s*정도\s*(?=쉬|쉴|머물|작업|공부)|(?<!\d)(\d{1,4})\s*분\s*(?:이상(?:은)?|은|만큼은)\s*(?=(?:카페에서\s*)?(?:작업|앉|머물|머무|체류|쉴|쉬|공부|식사|집중|있고|있을|있어))"
CLEAR_STAY = r"(?:최소\s*)?체류(?:\s*시간)?(?:은|는)?\s*(?:상관없|상관\s*없|제한\s*없|해제|취소|기본)"
DIGITAL = r"(?<![\d:])([01]?\d|2[0-3])(?:：|:)([0-5]\d)(?![\d:])"
EARLY = r"(?<!\d)(\d{1,3})\s*분\s*(?:전(?:에|에는|까지)?(?=\s|[.,!?]|$|도착|돌아|복귀)|여유\s*(?:를\s*)?두)"
CLOCK = r"(오전|오후|아침|낮|저녁|밤)?\s*(?<!\d)(\d{1,2})\s*시(?!간)(?:\s*(\d{1,2})\s*분|\s*(반))?(?!\s*부터)"
HOUR_PAIR = r"(한\s*두|두\s*세|두세|서너)\s*시간"
HOUR_RANGE = r"(\d+|한|두|세)\s*(?:시간)?\s*(?:~|-|–|∼|에서)\s*(\d+|두|세|네)\s*시간"
MINUTE_RANGE = r"(\d+)\s*분?\s*(?:~|-|–|∼|에서)\s*(\d+)\s*분"
HOUR = r"(\d+(?:\.\d+)?|(?<![가-힣])[한두세네])\s*시간(?:\s*(반)|\s*(\d+)\s*분)?"
MINUTE = r"(\d+)\s*분"
MAN = r"(?:(\d+(?:\.\d+)?|[일이삼사오육칠팔구])\s*|(?<![가-힣])|(?<=[한딱약총]))만\s*(?:(\d+|[일이삼사오육칠팔구])\s*천|(\d{4}))?\s*원(?!하|해|한|할|함)"
CHEON = r"(\d+|[일이삼사오육칠팔구])\s*천\s*원"
WON = r"(\d{1,3}(?:,\d{3})+|\d{4,6})\s*원"
QUIET = r"조용|차분|한적|고요|집중"
NO_CAFE = r"카페\s*(?:는|은)?\s*(?:말고|빼|제외|싫)"
WORK = r"작업|노트북|공부|과제|업무|일할|일하|집중|스터디|회의"
MEAL = r"밥|식사|점심|저녁\s*먹|아침\s*먹|배고|한\s*끼|먹을|먹고|맛집|식당"
SEE = r"구경|산책|전시|둘러|볼거리|볼\s*만|미술관|박물관|공원"
COFFEE = r"카페|커피|디저트|빵집|쉴|쉬고|쉬었"
MENUS = (
    ("라멘|라면", ["라멘", "일식 면"]),
    ("초밥|스시", ["초밥", "스시"]),
    ("(?<![가-힣])회(?=[를나]?\\s*(?:먹|한|$))|횟집|물회", ["횟집", "회/초밥", "수산"]),
    ("돈가스|돈까스|카츠", ["돈가스", "돈까스", "카츠"]),
    ("국밥|해장국", ["국밥", "해장", "국/탕"]),
    ("쌀국수|베트남", ["쌀국수", "베트남"]),
    ("우동", ["우동", "일식 면"]),
    ("간식|군것질", ["분식", "토스트", "떡볶이", "핫도그", "간이 음식"]),
    ("칼국수|국수", ["국수"]),
    ("(?<![가-힣])면(?=$|\\s|[을이]|\\s*(?:요리|종류))", ["국수", "라멘", "우동", "냉면", "면 요리"]),
    ("냉면|밀면", ["냉면", "밀면"]),
    ("파스타|스파게티", ["파스타"]),
    ("피자", ["피자"]),
    ("버거|햄버거", ["버거"]),
    ("김밥|분식|떡볶이|만두", ["김밥", "분식", "떡볶이", "만두"]),
    ("치킨", ["치킨", "통닭"]),
    ("곱창|막창", ["곱창", "막창"]),
    ("족발|보쌈", ["족발", "보쌈"]),
    ("닭갈비|찜닭|삼계탕", ["닭", "삼계탕"]),
    ("매운\\s*(?:거|것|음식|걸)|매콤", ["마라", "떡볶이", "닭갈비", "낙지", "짬뽕"]),
    ("해산물|조개|해물|게장|대게", ["해산물", "조개", "해물", "대게"]),
    ("삼겹살|고기", ["고기", "삼겹", "구이"]),
    ("짜장|짬뽕|중국집|중식", ["중국집", "반점", "중화"]),
    ("마라탕|훠궈", ["마라", "훠궈"]),
    ("샌드위치|샐러드|토스트", ["샌드위치", "샐러드", "토스트"]),
    ("빵|베이커리", ["빵", "베이커리", "브레드"]),
    ("빙수|아이스크림", ["빙수", "아이스크림"]),
    ("전시", ["미술관", "갤러리", "박물관", "문화공간", "전시"]),
    ("영화", ["영화관", "시네마"]),
    ("산책|공원", ["공원", "정원", "전망"]),
    ("미술관|갤러리", ["미술관", "갤러리"]),
    ("박물관", ["박물관"]),
    ("서점|책방", ["서점", "책방", "문고"]),
    ("시장", ["시장"]),
)
SEE_MENUS = {"전시", "영화", "산책|공원", "미술관|갤러리", "박물관", "서점|책방", "시장"}
COFFEE_MENUS = {"빵|베이커리", "빙수|아이스크림"}
WORDS = {"한": 1, "두": 2, "세": 3, "네": 4, **{w: i for i, w in enumerate("일이삼사오육칠팔구", 1)}}


HOUR_NAMES = {w: i for i, w in enumerate("한 두 세 네 다섯 여섯 일곱 여덟 아홉 열 열한 열두".split(), 1)}


CLAUSE = re.compile(r"((?:[었았했됐났샀왔갔봤썼졌렸쳤]|있|없|싶|좋|남)(?:어요|어서|어|는데|으니까?|으면|고|다|네|음)|까지|부터|말고|빼고|인데|는데|니까|전에|후에|뒤에|동안|먹고|보고|하고|마시고|끝나고|끝나서|[려나와해]서|에서|으로|하자|가자|먹자|쉬자|했으니|정도|쯤|랑|때)(?=[가-힣\d]{2}|밥$)")
NOT_CLAUSE = re.compile(r"(보고)서|(때)문|(때)우|(때)울|(이?랑)이|(으로)도|(까지)[는도만]|(에서)[는도]")


def respace(text):
    """띄어쓰기 없이 길게 쓴 말을 마디에서 띄운다. "점심은먹었으니구경할곳" → "점심은먹었으니 구경할곳". 짧은 낱말은 그대로 둔다."""
    def cut(m):
        rest = m.string[m.start():m.end() + 1]
        return m[1] if NOT_CLAUSE.match(rest) or NOT_CLAUSE.search(rest[-3:]) else m[1] + " "

    text = re.sub(r"(?:\s|[.!~ㅠㅜㅋㅎ…^]|제발|플리즈)+$", "", text) or text
    text = re.sub(r"(?<=[이유게지좀자에])(?=[두세네]\s*시간)|(?<=[가-힣]이)(?=한\s*시간)", " ", text)
    out = [CLAUSE.sub(cut, w) if len(re.findall(r"[가-힣\d]", w)) >= 6 else w for w in text.split(" ")]
    text = " ".join(out)
    return re.sub(r"(?<=[가-힣])(?<![한능족요당분])(\d+\s*(?:시간|분|시|번))", r" \1", text) if any(len(w) >= 6 for w in text.split()) else text


def digits(text):
    """"사십 분"은 40분, "다섯 시"는 5시로 바꾼다. "부족한 시간"이나 "네 시작"은 건드리지 않는다."""
    ten = lambda m: str((WORDS.get(m[1], 1) if m[1] else 1) * 10 + (WORDS[m[2]] if m[2] else 0)) + "분"
    text = re.sub(r"(?<![가-힣])([이삼사오])?십\s*([일이삼사오육칠팔구])?\s*분", ten, text)
    text = re.sub(r"(?<![가-힣])반\s*시간", "30분", text)
    text = re.sub(r"(?<![가-힣])오\s*분(?![가-힣]*위기)", "5분", text)
    text = re.sub(r"(?<![가-힣])(다섯|여섯|일곱|여덟)\s*시간", lambda m: f"{HOUR_NAMES[m[1]]}시간", text)
    return re.sub(rf"(?<![가-힣])({'|'.join(sorted(HOUR_NAMES, key=len, reverse=True))})\s*시(?![간작장청내민립도절선])", lambda m: f"{HOUR_NAMES[m[1]]}시", text)


def _number(text):
    return float(WORDS.get(text) or text.replace(",", "")) if text else None


def _clamp(minutes):
    return int(min(240, max(10, minutes)))


def until_clock(text, now):
    m = re.search(CLOCK, text)
    if not m or int(m[2]) > 24:
        return None
    hour, minute, half = int(m[2]), 30 if m[4] else int(m[3] or 0), m[1] or ""
    if minute > 59:
        return None
    if half == "":
        hours = [hour % 12, hour % 12 + 12] if hour <= 12 else [hour]
    elif half in ("오전", "아침"):
        hours = [hour % 12]
    elif half == "밤":
        hours = [0 if hour == 12 else hour + 12 if hour < 12 else hour]
    else:
        hours = [hour + 12 if hour < 12 else hour]
    waits = [w for w in ((h * 60 + minute - now.hour * 60 - now.minute) % 1440 for h in hours) if w]
    return min(waits) if waits and min(waits) <= 600 else None


SPAN = r"(\d{1,2})\s*시\s*(?:부터|에서)\s*(?:오후\s*|저녁\s*|밤\s*)?(\d{1,2})\s*시\s*(?:까지|$)"


HOURS_SAID = {"한": 1, "두": 2, "세": 3, "네": 4}


def plain_stay(text):
    """"최소 1시간 반", "적어도 2시간"을 분으로 바꾼다. 최소 체류는 분으로만 읽는다. "5분은 너무 멀어"의 5분은 남은 시간이 아니다."""
    text = re.sub(r"(최소(?:한)?|적어도|체류(?:\s*시간)?(?:은|는)?\s*(?:최소)?)\s*(\d+|한|두|세|네)\s*시간(?!\s*(?:남|늘|줄|전|뒤|후))\s*(?:(반)|(\d+)\s*분)?",
                  lambda m: f"{m[1]} {int(HOURS_SAID.get(m[2], m[2])) * 60 + (30 if m[3] else int(m[4] or 0))}분", text)
    return re.sub(r"\d+\s*분\s*(?:은|도|이나|이면)?\s*(?=(?:너무\s*|좀\s*)?(?:멀|걷기))", " ", text)


def minutes(text, now):
    """(최소, 최대) 또는 None"""
    text = re.sub(r"24\s*시간", " ", plain_stay(digits(text)))          # "24시간 하는 데"는 남은 시간이 아니다
    text = re.sub(DIGITAL, r"\1시 \2분", text)
    t = re.sub(CLOCK, " ", text)
    for pattern in (ROUND_WALK, WALK, STAY):
        t = re.sub(pattern, " ", t)
    # 시각에 붙은 복귀 여유는 남은 시간과 별개다. "10분 전시"는 제외한다.
    left = until_clock(text, now)
    if left is not None and (early := re.search(EARLY, t)):
        return None, max(1, left - int(early[1]))
    if m := re.search(SPAN, text):          # "6시부터 9시까지"
        return None, _clamp((int(m[2]) - int(m[1])) % 12 * 60 or 720)
    if m := re.search(HOUR_PAIR, t):
        return (60, 120) if m[1].startswith("한") else (180, 240) if m[1] == "서너" else (120, 180)
    for pattern, unit in ((HOUR_RANGE, 60), (MINUTE_RANGE, 1)):
        m = re.search(pattern, t)
        if m and _number(m[1]) < _number(m[2]):
            return _clamp(_number(m[1]) * unit), _clamp(_number(m[2]) * unit)
    if m := re.search(HOUR, t):
        return None, _clamp(_number(m[1]) * 60 + (30 if m[2] else _number(m[3]) or 0))
    if m := re.search(MINUTE, t):
        return None, _clamp(_number(m[1]))
    return (None, left) if left else None


def budget(text):
    if m := re.search(MAN, text):
        return int((_number(m[1]) or 1) * 10000 + (_number(m[2]) * 1000 if m[2] else _number(m[3]) or 0))
    if m := re.search(CHEON, text):
        return int(_number(m[1]) * 1000)
    m = re.search(WON, text)
    return int(_number(m[1])) if m else None


PEOPLE = r"(?<![가-힣])(둘|셋|넷|다섯)이(?:서|\s)|(?<![가-힣\d])(두|세|네|다섯|[2-9])\s*(?:명|사람)"
HEADS = {"둘": 2, "셋": 3, "넷": 4, "두": 2, "세": 3, "네": 4, "다섯": 5}


def per_person(text, money):
    """"둘이서 2만원"은 한 사람에 만 원이다. "인당", "각자"라고 하면 나누지 않는다."""
    m = re.search(PEOPLE, text)
    if not m or re.search(r"인당|한\s*사람\s*(?:에|당)|각자|각각|1인", text):
        return money
    said = m[1] or m[2]
    return money // (HEADS.get(said) or int(said))


def kind(text):
    for name, pattern in (("work", WORK), ("meal", MEAL), ("see", SEE)):
        if re.search(pattern, text):
            return name
    return "coffee" if re.search(COFFEE, text) and not re.search(NO_CAFE, text) else None


def apply(text, conditions, now=None):
    """(바뀐 조건, 하나라도 알아들었는지)"""
    now = now or datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=9)))
    c, understood = dict(conditions), False
    if time := minutes(text, now):
        c["min_minutes"], c["max_minutes"], understood = time[0], time[1], True
    if money := budget(text):
        c["budget_krw"], understood = per_person(text, money), True
    if re.search(QUIET, text):
        c["quiet"], understood = True, True
    if re.search(NO_CAFE, text):
        c["excludes_cafe"], understood = True, True
        if c["kind"] == "coffee":
            c["kind"] = "any"
    found, menu = kind(text), next((m for m in MENUS if re.search(m[0], text)), None)
    if found:
        if found != c["kind"]:
            c["keywords"] = []
        c["kind"], understood = found, True
    if menu:
        c["keywords"], understood = list(menu[1]), True
        if not found:
            c["kind"] = "see" if menu[0] in SEE_MENUS else "coffee" if menu[0] in COFFEE_MENUS else "meal"
    return c, understood


# ---------------------------------------------------------------- 상황 읽기 (서버에만 있다)
# 위의 규칙은 앱과 같아야 하지만, 아래는 AI가 없거나 답하지 못할 때 서버가 쓰는 더 넓은 규칙이다.

DONE = r"다\s*(?:먹고|마시고|보고)(?:\s*(?:나서|나면|나니|난\s*뒤)\S*)?|(?:밥|점심|저녁|아침|간식)\S*\s*(?:다\s*|이미\s*)?먹[였이]\S*|(?:시험|면접|발표|수업|과제|공부|작업|회의)\s*(?:이|가|은|는|도)?\s*(?:다\s*|방금\s*|막\s*)?(?:끝나|끝났|끝내)\S*|(?:공부|작업|과제|일)하다\s*(?:가\s*)?(?=지[쳤친치]|머리|힘들|답답)|시험\s*(?:을\s*|은\s*|이\s*)?(?:망[쳤쳐친했]|잘\s*봤|못\s*봤|봤|보고\s*나)\S*|(?:영화|공연|전시|쇼핑|운동|수업)\s*(?:이|가|은|는)?\s*(?:끝나고|끝나서|끝내고|하고\s*(?:나|왔|다리|발|배))\S*|(?:밥|점심|저녁|아침|식사|커피|일|작업|공부|구경|영화)\s*(?:은|는|을|도)?\s*(?:이미\s*|다\s*|방금\s*)?(?:먹었|했|마셨|끝났|끝냈|됐|봤)\S*|(?:회의|미팅|수업|약속|공연)\s*(?:가|이|은|는)?\s*(?:밀|취소|미뤄|연기|끝나|끝났)\S*|(?:밥|점심|저녁|아침|커피|영화|전시|공연)\s*(?:은|는|을|를|도)?\s*(?:먹고\s*(?:왔|나왔)|마시고\s*(?:왔|나왔)|보고\s*(?:왔|나왔|오는)|봤으니)\S*|커피\s*\S*\s*잔\S*\s*(?:이나\s*)?마셨\S*|(?:커피|카페|밥)\s*(?:는|은)\s*됐고|(?:과제|숙제|보고서|레포트|리포트|시험|논문|원고|자소서|발표|일)\S*\s*(?:다\s*|방금\s*|이미\s*)?(?:제출했|냈|썼|끝났|끝냈|끝내고|끝나고|마쳤)\S*|회식\S*\s*끝\S*|배\S*\s*(?:안\s*고\S+|고프지\s*않\S*)"
TIRED_OF = r"(?:공부|작업|과제|일|회의|수업)\S*\s*(?:하기\s*)?(?:싫|지겹|지겨|때려)\S*|\S+\s*(?:거|것|기)?(?:는|은|도|이|가)?\s*(?:지겨|지긋|물렸|신물)\S*"
BEFORE = r"(?<=분)\s*(?:뒤|후|있다가?)에?\s*(?:영화|공연|전시|수업|회의|미팅|면접|식사\s*약속|저녁\s*약속)\S*|(?:영화|공연|수업|회의|미팅|면접)\S*\s*(?=(?:\d+|한|두|세)\s*(?:시간|분)\s*(?:반\s*)?(?:뒤|후|전))|(?:밥|점심|저녁|식사|커피|영화|전시)\s*(?:을\s*|를\s*)?(?:먹기|하기|보기|마시기)\s*전\S*|(?:일|공부|작업|회의|수업|알바|출근)\S*\s*(?:하러\s*|들으러\s*)?(?:가야|들어가야|돌아가야)\S*|\d+\s*분\s*(?:더\s*)?걸려도\S*|(?:(?:점심|저녁|아침|밥|식사)\s*)?(?:공연|영화|회의|미팅|수업|시험|약속|면접)\s*(?:시작\s*)?(?:전|까지|가기)\S*"        # "공연 전에 저녁"의 공연은 찾는 것이 아니다
NOT_THIS = r"(?:(?:매운|느끼한|무거운|비싼|시끄러운|차가운|단)\s*)?(\S+?)\s*(?:은|는)?\s*(?:말고|빼고|제외하고|대신|싫고|싫어|질렸\S*|못\s*먹\S*)"
HUNGRY = r"(?:생일|생신|기념일|축하)\S*\s*(?:\S+\s*)?(?:저녁|점심)|(?:거|것|걸|뭐|뭔가)\s*(?:좀\s*|라도\s*)?먹(?!었|은|였|이|고\s*(?:왔|나))|배고|배\s*(?:를\s*)?채우|배\s*(?:를\s*)?채울|술\s*(?:좀\s*)?깨|단백질|배(?:가|는|도|만)?\s*(?:너무\s*|많이\s*)?고[파프픈팠플]|출출|허기|(?<!눈)요기|굶|꼬르륵|끼니|속이\s*(?:비|허)|든든|배\S*\s*채우|(?:점심|저녁|아침|밥)\S*\s*(?:걸렀|거르|못\s*먹)|아무것도\s*못\s*먹|회식|밥때|(?:식욕|입맛)(?!\S*\s*(?:없|떨어))|뭐\s*(?:좀\s*|라도\s*)?먹|위장|씹고|씹을|속\s*(?:좀\s*)?풀|군것질|간식|뜨끈|(?:점심|저녁|아침|끼니)\S*\s*(?:해결|때우)|야식|브런치|혼밥|맛있는\s*(?:거|것|음식|집)|국물|해장|저녁\s*(?:거리|메뉴|식사|먹|$)|먹어\s*보|치맥|런치|디너|땡기|땡겨|당기|당겨"
REST = r"눈\s*(?:좀\s*)?붙|입\s*(?:이\s*)?심심|(?:따뜻한|따듯한|뜨거운)\s*(?:차|거\s*마)|차\s*한\s*잔|(?:전화|통화)\s*(?:할|해야|좀|한\s*통)|가라앉|진정|한숨\s*돌|앉아|앉았|앉을|앉자|앉고|쉬자|발\S*\s*(?:너무\s*)?아[파프픈팠]|다리\S*\s*(?:너무\s*)?아[파프픈팠]|지[쳤친치]|피곤|쉬어|쉬러|무릎|허리|삭신|얼었|얼겠|꽁꽁|아아\s|아아$|수혈|입이\s*심심|비\s*(?:좀\s*)?피[할하해]|졸려|졸리|카페인|(?:얘기|이야기|대화)|쉬었|쉴|쉬고|쉬면|숨\s*돌|멍\s*때|기다리|기다릴|몸\s*(?:좀\s*)?녹|시원한\s*(?:데|곳|거)|따뜻한\s*(?:데|곳|거)|마시고|마실|수다|차\s*(?:한\s*잔|마시)|잠깐\s*들어|(?:조용히|가만히|편하게|편히)\s*있"
LOOK = r"놀아\s*(?:줘|주|야)|끝나고\s*(?:어디\s*)?갈|핫플|핫한|유명한|놀자|놀러|기분\s*전환|바람\s*(?:좀\s*)?쐬|한강|역사적|유적|감성|역사\s*(?:좋|관심)|예쁜\s*(?:거|것|데|곳)|돌아다|걸어\s*볼|걸어\s*다|체험|행사|축제|이벤트|놀\s*(?:거리|만|데|곳|지|까)|놀래|놀고|놀다|아쉬[워운]|눈요기|인생\s*샷|그림\s*(?:을\s*)?(?:보|구경)|문화\s*생활|걷기\s*좋|보여\s*(?:줄|주)|(?<!입이\s)(?<!입이)심심|걷자|볼\s*수\s*있|볼\s*거|사진\s*찍|데이트|돌아다니|걷고\s*싶|걸을|바람\s*(?:좀\s*)?(?:쐬|쐴)|관광|명소|전망|야경|경치|뷰\s|만화방|오락실|귀여운\s*(?:거|것|데|곳)|어디\s*(?:가지|갈까|가면|가야|놀러)"
FOCUS = r"준비할\s*(?:곳|데|만|수)|준비해야|(?:책|노트북)\s*(?:좀\s*)?(?:펴|펼)|줌\s|자격증|편집|글\s*(?:을\s*)?(?:쓰|쓸)|노트\s*정리|정리\s*(?:해야|할\s*게|할\s*거)|자료\s*(?:좀\s*|한\s*번\s*)?(?:훑|보|봐|볼|정리)|논문|문서|제출|외[울워우]|레포트|인강|강의\s*(?:들|보)|견적|기획서|제안서|포트폴리오|팀플|조별|재택|원격|숙제|복습|예습|화상|발표\s*(?:자료|준비|연습)|면접\s*준비|보고서|리포트|시험|원고|코딩|메일|서류|노트북|컴퓨터|콘센트|(?<!감성\s)(?<!감성)충전|이력서|자소서|마감|일해야|일\s*좀\s*하|일\s*처리"
READING = r"책\s*(?:좀\s*)?볼|책\s*(?:이나\s*|을\s*|도\s*)?(?:좀\s*)?(?:(?:한|두)\s*권\s*)?(?:읽|볼래|보고\s*싶|보면서)|독서"
SWEET = r"단짠|후식|디저트|와플|크로플|케이크|케익|마카롱|크루아상|도넛|달달|달콤|단\s*(?:거|것)|당\s*(?:이\s*)?(?:떨어|땡|충전|보충)"
HAD_COFFEE = r"커피\s*(?:는|를|은)?\s*(?:\S+\s*){0,2}(?:마셨|마시고\s*(?:왔|나왔))|(?:커피|카페)\s*(?:는|은)?\s*(?:됐고|많이)"
# "30분 더 생겼어"처럼 앞에서 말한 시간에 더하거나 빼는 말
AMOUNT = r"(?:(\d+|한|두|세)\s*시간\s*)?(?:(\d+)\s*분|(반))?"
MORE_TIME = AMOUNT + r"\s*(?:정도\s*|쯤\s*)?(?:더|추가|늘|여유\s*(?:가\s*)?(?:더\s*)?생|늦어[졌진지]|늦는|늦는다|늦춰|연착|지연|딜레이|밀렸|밀린|미뤄)"
LESS_TIME = AMOUNT + r"\s*(?:정도\s*|쯤\s*|이\s*)?(?:더\s*)?(?:줄었|줄어|짧아|빠졌|덜|당겨|앞당|빨라|일찍)"
ANYTHING = r"휴무\s*아닌|(?:지금\s*)?열려\s*있는|지금\s*(?:연|열린|여는)\s*(?:데|곳)|뭐\s*하지|뭐\s*할까|아무\s*(?:거나|데나|곳이나)|어디든|뭐든"
NO_RUSH = r"시간\s*(?:이\s*)?(?:많|넉넉|상관|무관)|급하지\s*않|느긋|시간\s*제한\s*없"
NOISE_OK = r"조용(?:하지|할)\s*(?:않|필요\s*없)|시끄러워도|북적여도"
MONEY_OK = r"(?:예산|돈|가격)\s*(?:은|이)?\s*(?:상관|걱정|무관)|비싸도"
VERY_NEAR = r"바로\s*(?:앞|옆|근처)|코\s*앞에?\s*(?:있|데|곳|식당|카페)|걷\S*\s*(?:걸|것|게|거|일)?\S*\s*(?:힘들|힘드|어려|불편|버거)|발\S*\s*(?:너무\s*)?아[파프픈팠]|너무\s*(?:추|더)|걷기\s*(?:싫|힘)|못\s*걷|못\s*걸|짐이\s*(?:많|무)|캐리어|다리\s*(?:가\s*)?(?:아|다)|발목|유모차|휠체어"
NEAR = r"가까운|가까이|근처|멀리\s*(?:는\s*)?(?:못|안|가기)|멀지\s*않|비\s*(?:가\s*)?(?:오|와|온)|눈\s*(?:이\s*)?(?:오|와|온)|추워|춥|더워|덥"
FAR_OK = r"멀어도|멀리\s*(?:가도|까지)|좀\s*걸어도|걸어도\s*(?:돼|괜찮|좋)|많이\s*걸"
CLOSER = r"(?:많이|너무|오래)\s*(?:걷|걸어|걸으)(?!\S*\s*(?:돼|괜찮|좋|싶))|더\s*가까|가까운\s*(?:데|곳)로|(?:너무|좀|꽤|생각보다|조금)\s*(?:멀(?!리|지)|먼)|멀다|멀어(?!도|졌)|멀잖"
SORE = r"(?:다리|발|무릎)\S*\s*(?:너무\s*)?아[파프픈팠]|걷기\s*싫|못\s*(?:걷|걸)"

COURSE = r"(?:밥|식사|점심|저녁|아침)\S*\s*(?:먹고|하고|먹은\s*다음|한\s*다음|다음에?|후에?|먹고\s*나서|뒤에|이랑|이후)\s*.{0,8}?(카페|커피|디저트|빙수|구경|산책|전시|영화)(?:까지|도|로|을|를|에|\s|$|한\s*잔)|1차.{0,12}2차"
CLOSED = r"휴관|휴업|닫혀|닫힌|닫혔|닫았|닫은|문\s*(?:을\s*)?안|폐업|없어졌|사라졌|자리\s*(?:가\s*)?없|만석|줄이?\s*(?:너무\s*)?(?:길|서)|휴무|쉬는\s*날|영업\s*(?:을\s*)?안|별로|마음에\s*안"
OTHER = r"특별한|색다른|(?:거기|거긴|그거|그건|그\s*집|저기)\s*(?:는\s*)?(?:말고|빼|싫|별로)|다른\s*(?:메뉴|종류|데|곳|거|것|걸|식당|카페|팝업|전시|가게|집|서점|공원)|딴\s*(?:데|곳|거|것|집)|또\s*(?:없|다른)|더\s*(?:보여|없|추천)|(?:어제|저번에?|지난번에?|전에|이미|아까)\s*(?:갔|가\s*봤|가봤|다녀)|(?<!못\s)가\s*(?:봤던|본)\s*(?:데|곳)|(?:이거|이것|여기|얘네)들?\s*(?:다\s*)?말고"
ORDER = (("첫|1\\s*번|맨\\s*위|제일\\s*위", 0), ("두\\s*번|2\\s*번|둘째", 1), ("세\\s*번|3\\s*번|셋째", 2))
MORE_MENUS = (
    ("팝업", ["팝업"], "see"), ("굿즈\\s*(?:샵|숍|매장|가게)|가챠", ["굿즈", "팝업"], "see"), ("콜라보\\s*카페", ["콜라보"], "see"),
    ("(?<![가-힣])회\\s*(?:어때|좀|당|땡)", ["횟집", "회/초밥", "수산"], "meal"), ("중국\\s*(?:음식|요리)", ["중국집", "반점", "중화"], "meal"),
    ("라떼|아메리카노|에스프레소|드립", [], "coffee"),
    ("순대국|순댓국|국물|찌개|탕\\s", ["국/탕", "국밥", "찌개", "해장"], "meal"),
    ("면\\s*요리|면\\s*먹|면\\s*종류|우동|소바|라멘", ["국수", "일식 면", "냉면", "우동", "라멘"], "meal"),
    ("순대", ["순대", "분식"], "meal"), ("덮밥|돈부리|규동", ["덮밥", "규동", "돈부리"], "meal"), ("카레", ["카레", "커리"], "meal"),
    ("치맥|통닭", ["치킨", "통닭"], "meal"), ("한식|백반|집밥|비빔밥|한정식", ["백반", "한식", "비빔밥"], "meal"), ("일식", ["일식"], "meal"), ("양식|스테이크", ["양식", "스테이크", "파스타"], "meal"),
    ("타코야끼|호떡|붕어빵|길거리\\s*음식|어묵", ["타코야끼", "호떡", "붕어빵", "어묵"], "meal"), ("꼬치", ["꼬치"], "meal"), ("버블티|밀크티|공차", ["공차", "버블티", "밀크티", "차백도"], "coffee"), ("인도|타코(?!야)|멕시", ["인도", "타코", "멕시", "커리"], "meal"), ("태국|팟타이|똠얌", ["태국", "타이", "동남아"], "meal"), ("뷔페", ["뷔페"], "meal"), ("고깃집", ["고기", "삼겹", "구이"], "meal"), ("도시락", ["도시락"], "meal"),
    ("소고기|한우|스키야키|샤브", ["소고기", "한우", "샤브"], "meal"), ("회전\\s*초밥", ["초밥", "스시"], "meal"), ("간단(?:히|한|하게|하)|가볍게", ["김밥", "분식", "샌드위치", "토스트", "버거"], "meal"),
    ("해장", ["국밥", "해장", "국/탕"], "meal"), ("(?:빨리|금방)\\s*(?:먹|나오)", ["김밥", "분식", "샌드위치", "토스트", "버거"], "meal"), ("다이어트", ["샐러드", "샌드위치", "포케"], "meal"),
    ("브런치", ["브런치", "샌드위치", "샐러드", "토스트"], "meal"), ("속이?\\s*(?:너무\\s*|좀\\s*)?(?:안\\s*좋|편한|편하|쓰리|쓰려|아프|아파|더부룩)", ["죽집", "본죽", "죽이야기", "다운죽"], "meal"),
    ("케이크|케잌|마카롱", ["케이크", "케익", "디저트", "빵"], "coffee"), ("전통차|찻집", ["찻집", "다원", "전통차"], "coffee"),
    ("스터디\\s*카페|스카", ["스터디"], "work"), ("도서관", ["도서관"], "work"), ("공연|연극|뮤지컬", ["공연장", "소극장", "아트홀"], "see"),
)
CHAINS = (("스벅|스타벅스", "스타벅스", "coffee"), ("투썸", "투썸플레이스", "coffee"), ("이디야", "이디야", "coffee"), ("메가\\s*커피|메가", "메가", "coffee"), ("할리스", "할리스", "coffee"), ("커피빈", "커피빈", "coffee"), ("탐탐|탐앤탐스", "탐앤탐스", "coffee"), ("폴\\s*바셋", "폴바셋", "coffee"), ("엔제리너스", "엔제리너스", "coffee"),
          ("컴포즈", "컴포즈", "coffee"), ("빽다방", "빽다방", "coffee"), ("맥날|맥도날드", "맥도날드", "meal"), ("롯데리아", "롯데리아", "meal"), ("버거킹", "버거킹", "meal"),
          ("맘스터치|맘터", "맘스터치", "meal"), ("서브웨이|써브웨이", "써브웨이", "meal"), ("본죽", "본죽", "meal"), ("다이소", None, None))
RADII = (200, 500, 1000)


def shifted(text, limit):
    """"아까보다 30분 더 생겼어"를 앞의 시간에 더하거나 뺀 분. 그런 말이 아니거나 앞의 시간을 모르면 None"""
    if not limit:
        return None
    if _find(r"(?:시간\S*\s*)?(?:절반|반)\s*(?:으로|밖에|토막)", text) and _find(r"줄|안\s*남|밖에", text):
        return _clamp(limit / 2)
    for pattern, sign in ((LESS_TIME, -1), (MORE_TIME, 1)):
        m = next((m for m in re.finditer(pattern, text) if m[1] or m[2]), None)
        if m and not _find(r"더\s*(?:걸|늦|가까|걸어)", text):
            return _clamp(limit + sign * ((_number(m[1]) or 0) * 60 + (_number(m[2]) or 0) + (30 if m[3] else 0)))
    return None


def _find(pattern, text):
    return re.search(pattern, text) is not None


ENGLISH = ((r"no (\w+)|without (\w+)|can'?t eat (\w+)", lambda m: f" {FOOD_WORDS.get(m[1] or m[2] or m[3], ' ')} 말고 "), (r"(\d+)\s*(?:hours?|hrs?)", r" \1시간 "), (r"(\d+)\s*min\w*", r" \1분 "), (r"half an hour", " 30분 "), (r"an hour", " 1시간 "),
           (r"thank\w*", " 고마워 "), (r"coffee|cafe\w*|tea\b|dessert\w*", " 카페 "), (r"hungry|lunch|dinner|breakfast|food|eat\b|restaurants?|meal", " 밥 "), (r"korean", " 한식 "), (r"japanese", " 일식 "), (r"vegan|vegetarian", " 비건 "),
           (r"pop-?\s?ups?", " 팝업 "), (r"museum|exhibition|gallery|art\b", " 전시 "), (r"sightsee\w*|something to (?:see|do)|look around|explore|fun\b", " 구경 "), (r"anime|manga", " 애니 "), (r"work\b|study|laptop", " 작업 "),
           (r"quiet", " 조용한 "), (r"rain\w*", " 비 와 "), (r"cold\b|hot\b", " 추워 "), (r"closer|too far", " 더 가까운 데 "), (r"closed", " 문 닫았어 "), (r"another|something else|other place", " 다른 데 "), (r"cheap", " 싼 데 "), (r"course|itinerary", " 코스 "))
FOOD_WORDS = {"meat": "고기", "seafood": "해산물", "fish": "해산물", "pork": "돼지고기", "beef": "소고기", "chicken": "닭고기", "noodles": "국수", "spicy": "매운 거", "coffee": "카페", "popups": "팝업"}


def english(text):
    """한글이 하나도 없는 영어 문장을 규칙이 읽을 수 있는 말로 바꾼다. AI가 없을 때를 위한 최소한이다."""
    if re.search("[가-힣]", text) or not re.search("[A-Za-z]{2}", text):
        return text
    out = text.lower()
    for pattern, said in ENGLISH:
        out = re.sub(pattern, said, out)
    return " ".join(re.sub(r"[a-z'’]+", " ", out).split()) or text


def understand(text, conditions, now=None):
    """apply보다 넓게 읽는다. 부정("라멘 말고"), 이미 한 일("밥은 먹었고"), 걷기 힘든 사정, '상관없다'는 말까지 본다."""
    text = plain_stay(digits(text))
    passed = re.sub(r"(?:\d+\s*시간\s*)?(?:\d+\s*분|반)?\s*(?:이나\s*|이\s*|쯤\s*)?(?:지났|지나갔|흘렀)\S*", " ", text)
    late, text = passed != text, passed          # "벌써 30분 지났네": 지난 시간은 앱이 이미 빼고 있다
    rest = re.sub(BEFORE, " ", re.sub(TIRED_OF, " ", re.sub(DONE, " ", text)))
    rest = re.sub(r"(분|시간|반)(\s*(?:정도|쯤|이)?\s*)(?:더\s*)?(?:앞)?당[겨기긴]\S*", r"\1", rest)          # "20분 당겨졌어"는 뭔가 당긴다는 말이 아니다
    no_cafe = _find(NO_CAFE, text) or _find(r"카페\s*(?:는|은)?\s*(?:많이|질|또|그만|지겨|안\s*[가갈간])", text)
    unwanted = [m[1] for m in re.finditer(NOT_THIS, rest) if not re.search(r"\d", m[1])]
    rest = re.sub(NOT_THIS, lambda m: m[0] if re.search(r"\d", m[1]) else " ", rest)
    if no_cafe:
        rest = re.sub(r"카페", " ", rest)
    c, understood = apply(rest, conditions, now)
    before = dict(conditions)
    if (moved := shifted(text, before["max_minutes"])) is not None:
        c["max_minutes"], c["min_minutes"], understood = moved, None, True
    had_coffee = _find(HAD_COFFEE, text)

    def set_kind(value):
        if c["kind"] != value:
            c["kind"] = value
            if c["keywords"] == before["keywords"]:
                c["keywords"] = []

    if no_cafe:
        c["excludes_cafe"], understood = True, True
        if c["kind"] == "coffee":
            set_kind("any")
    if any(w for w in unwanted for a, _ in MENUS if re.search(a, w)) and c["keywords"] == before["keywords"]:
        c["keywords"], understood = [], True
    said = kind(rest)
    if re.search(r"(?:사람|손님)\S*\s*(?:많|붐비|바글)\S*\s*(?:데|곳|건|거)?\S*\s*(?:싫|말고|빼고|피하)|(?:사람|손님)\S*\s*(?:너무\s*|좀\s*|덜\s*)?(?:많(?:아|네|다)|적은|없는|붐|바글|한산)|시끄러(?:워|웠|울)|시끄러운\s*(?:데|곳|거|건)?\S*\s*(?:말고|싫|빼|피하|안)|붐비\S*\s*(?:데|곳)?\S*\s*(?:싫|말고)", text):
        c["quiet"], understood = True, True
    if c["kind"] == "work" and re.search(r"공짜|무료|돈\s*(?:이\s*)?(?:없|안\s*쓰|안\s*드)", text):         # 돈 안 내고 앉아서 일할 곳은 도서관이다
        c["keywords"], understood = ["도서관", "학습관"], True
    if said is None and c["kind"] == "any" and re.search(r"공짜|무료|돈\s*(?:이\s*)?(?:없|안\s*쓰|안\s*드)", text):         # 돈 안 드는 곳은 가게가 아니다
        c["kind"], said, understood = "see", "see", True
    if said is None and c["kind"] == "any" and any(re.search(a, w) for w in unwanted for a, _ in MENUS if a not in SEE_MENUS | COFFEE_MENUS):         # "고기 말고 가벼운 거"는 밥을 찾는 말이다
        c["kind"], said, understood = "meal", "meal", True
    menu_said = next((m for m in MENUS if re.search(m[0], rest)), None)
    drink = _find(r"라떼|아메리카노|에스프레소|드립", rest)
    if _find(SWEET, rest) and said != "meal":
        set_kind("coffee")
        understood = True
    elif _find(HUNGRY, text if _find(r"못\s*먹|걸렀", text) else rest) and not _find(r"안\s*고[파프픈팠]|고프지\s*않|안\s*고픈|배\S*\s*(?:불러|부르)", rest) and not drink:         # "공부하다가 배고파졌어"는 밥이다
        if not menu_said or menu_said[0] not in SEE_MENUS | COFFEE_MENUS:
            set_kind("meal")
        understood = True
    elif said is None and not menu_said:
        for pattern, value in ((FOCUS, "work"), (LOOK, "see"), (REST, "coffee")):
            if _find(pattern, rest):
                if not (value == "coffee" and c["excludes_cafe"]):
                    set_kind(value)
                understood = True
                break
    for pattern, words, value in MORE_MENUS:
        if (not menu_said or words[:1] == ["팝업"]) and re.search(pattern, rest + " "):
            set_kind(value)
            c["keywords"], understood = list(words), True
            break
    for pattern, word, value in CHAINS:
        if word and re.search(pattern, rest) and not _find(CLOSED, rest):
            if c["kind"] != "work":
                set_kind(value)
            c["keywords"], understood = [word], True
            break
    dishes = [words for kind_, _, words in sorted(menus_said(rest), key=lambda x: x[1]) if kind_ == "meal" and len(words) < 5]          # "빨리", "간단히"처럼 넓은 말은 메뉴로 치지 않는다
    if len(dishes) >= 2 and c["kind"] == "meal" and c["keywords"] in [list(w) for w in dishes]:          # "피자 치킨 이런 거", "한식 아니면 일식"
        c["keywords"] = list(dict.fromkeys(w for words in dishes[:3] for w in words[:3]))
    if _find(READING, rest):
        c["quiet"], understood = True, True
        if said is None or said == "coffee":
            set_kind("work" if c["excludes_cafe"] or had_coffee else "coffee")
    if _find(ANYTHING, text):
        understood = True
        if said is None and not menu_said:
            c["kind"], c["keywords"] = "coffee" if _find(REST, text) and not c["excludes_cafe"] else "any", []
    if _find(r"메뉴\s*(?:는|은)?\s*(?:상관|아무)", text):
        c["keywords"], understood = [], True
    if _find(r"배\S*\s*(?:별로\s*)?(?:안\s*고[파프픈팠]|고프지\s*않|불러|부르|불렀)", text) and c["kind"] in ("any", "meal") and said is None and not menu_said:
        set_kind("see")
        understood = True
    if _find(NO_RUSH, text) and minutes(rest, now or datetime.datetime.now()) is None:
        c["max_minutes"], c["min_minutes"], understood = None, None, True
    if _find(NOISE_OK, text):
        c["quiet"], understood = False, True
    if _find(TOO_DEAR, re.sub(DEAR_OK, " ", text)) and not budget(text):
        c["budget_krw"], understood = min(15000, int((before["budget_krw"] or 15000) * 0.7) if before["budget_krw"] else 15000), True
    if _find(INDOOR, text):
        understood = True
        if c["kind"] == "any" and said is None:
            set_kind("see")
    if unknown_details(text) or _find(HARSH, text) or _find(LOOSE, text):
        understood = True
    if _find(MONEY_OK, text) or _find(DEAR_OK, text):
        c["budget_krw"], understood = None, True
    if tastes := events.tastes_in(text):
        c["tastes"], understood = sorted({*c["tastes"], *tastes}), True
        if c["kind"] == "any" and said is None and not menu_said:
            set_kind("see")
    # 체류 하한은 전체 시간 범위의 하한(min_minutes)과 별도로 유지한다.
    durations = re.sub(CLOCK, " ", re.sub(DIGITAL, " ", text))
    if _find(CLEAR_STAY, durations):
        c["minimum_stay"], understood = None, True
    elif stay := re.search(STAY, re.sub(WALK, " ", re.sub(ROUND_WALK, " ", durations))):
        c["minimum_stay"], understood = min(1440, int(stay[1] or stay[2] or stay[3])) or None, True
    if trip := re.search(ROUND_WALK, durations):
        c["max_round_walk"], understood = min(1440, max(1, int(trip[1]))), True
    elif _find(r"왕복\s*한도\s*해제", text):
        c["max_round_walk"], understood = None, True
    if walk := re.search(WALK, re.sub(ROUND_WALK, " ", durations)):
        understood = True
        c["max_walk_minutes"] = max(1, min(1440, int(walk[1] or walk[2])))
    elif _find(FAR_OK, text):
        c["max_walk_minutes"] = None
    reach = radius(text, before["radius_m"])
    if reach:
        c["radius_m"], understood = reach, True
    if c["excludes_cafe"] and c["kind"] == "any" and _find(REST, text) and not c["keywords"]:         # "카페 말고 쉴 곳"
        c["kind"], c["quiet"], c["keywords"], understood = "see", True, ["서점", "문고", "공원", "정원"], True
    return c, understood or late or before["kind"] != "any" and _find(DONE, text)          # "밥은 먹였어요"는 조건이 바뀌지 않았을 뿐 알아들은 말이다


def radius(text, current):
    """걸을 수 있는 거리에 대한 말. 없으면 None"""
    if _find(FAR_OK, text):
        return 1000
    if m := re.search(WALK, re.sub(ROUND_WALK, " ", text)):
        reach = int(m[1] or m[2]) * 67 / 1.3
        return next((r for r in RADII if r >= reach * 0.8), 1000)
    if _find(SORE, text):         # 500m면 9분을 걷는다. 200m 안에 없으면 고르는 쪽에서 넓힌다
        return 200
    if _find(CLOSER, text) and current > 200:
        return max(r for r in RADII if r < current)
    if _find(VERY_NEAR, text):
        return min(current, 500)
    return min(current, 500) if _find(NEAR, text) else None


DATE = r"데이트|여자\s*친구|남자\s*친구|여친|남친|애인|소개팅|썸"
TOUR = r"내내|하루\s*종일|온종일|반나절|코스|동선|둘러|돌아보|돌아다니|놀\s*(?:거리|만|데|곳)|몇\s*군데|여기저기"


def wants_course(text):
    """여러 곳을 엮어 달라는 말. "코스 요리"나 "코스 말고 한 곳만"은 아니다."""
    return _find(r"동선|(?<!골프\s)(?<!골프)코스(?!\s*(?:요리|말고|빼|아니|필요\s*없|는\s*(?:싫|됐)|트코|모스|프레|닥|피|메틱))", text)


def tour_kinds(text, c, now):
    """둘이 다니거나 코스를 원하면서 두 시간 넘게 남았으면 들를 곳의 순서. 밥때가 끼면 밥을 넣는다."""
    asked = wants_course(text)
    room = c["max_minutes"] or 180
    if asked and (room < 100 or c["kind"] in ("meal", "coffee", "work")):       # 찾던 것에서 시작해 이어 붙인다
        if room < 60:
            return None
        after = {"meal": ["meal", "coffee", "see"], "coffee": ["coffee", "see"], "work": ["work", "meal"], "see": ["see", "coffee"], "any": ["coffee", "see"]}[c["kind"]]
        return after if room >= 150 else after[:2]
    if not (asked or _find(DATE, text) and (_find(TOUR, text) or (c["max_minutes"] or 0) >= 150)) or c["kind"] not in ("see", "any") or room < 100:
        return None
    minute = now.hour * 60 + now.minute
    if 8 * 60 <= minute < 10 * 60 + 50:         # 팝업과 전시는 대개 11시쯤 연다. 먼저 앉아 있다가 간다
        return ["coffee", "see"] if (c["max_minutes"] or 180) < 150 else ["coffee", "see", "meal"]
    if (c["max_minutes"] or 180) < 150:
        return ["see", "coffee"]
    middle = minute + 45
    hungry = (11 * 60 + 15 <= middle <= 13 * 60 + 30 or 17 * 60 + 15 <= middle <= 19 * 60 + 45) and not _find(r"(?:밥|점심|저녁|식사)\S*\s*(?:이미\s*|다\s*|방금\s*)?(?:먹었|했)", text)
    return ["see", "meal", "coffee"] if hungry else ["see", "coffee", "see"]


def course_kinds(text):
    """"밥 먹고 카페"처럼 두 곳을 이어 가려는 말이면 (1차, 2차). 이미 먹었다는 말은 아니다."""
    m = re.search(COURSE, re.sub(DONE, " ", text))
    if not m or _find(NOT_THIS, text):
        return ("meal", "coffee") if _find(r"(?:밥|저녁|점심|식사)\S*\s*먹고.{0,6}2차", text) else None
    return "meal", "see" if m[1] in ("구경", "산책", "전시", "영화") else "coffee"


# 우리 자료로는 답할 수 없는 것. (찾는 말, 화면에 할 말, 그래도 추천할 목적). 목적이 None이면 엉뚱한 곳을 보여 주지 않는다.
NOT_COVERED = (
    (r"술집|술\s*(?:을\s*)?(?:마시|마실|한\s*잔|먹)|맥주|소주|와인\s*바|칵테일|포차|이자카야|호프", "술집은 자료에 없어요. 같이 앉아 먹을 수 있는 식당으로 골랐어요.", "meal"),
    (r"비건|채식|채소만|야채만", "채식 메뉴가 있는지는 자료에 없어요. 가기 전에 꼭 확인해 주세요.", "meal"),
    (r"선물|기념품|소품\s*(?:샵|숍|가게)|쇼핑", "가게 자료에는 식당과 카페가 많아요. 살 거리는 팝업과 굿즈샵 위주로 골랐어요.", "see"),
    (r"알레르기|알러지|할랄|글루텐|유당|임산부|임신", "재료 정보는 자료에 없어요. 가기 전에 꼭 확인해 주세요.", "meal"),
    (r"화장실|편의점|약국|병원|응급|은행(?!나무)|현금\s*(?:을\s*|좀\s*)?(?:뽑|인출|찾)|에이티엠|ATM|주차|호텔|숙소|모텔|찜질방|사우나\s*(?:가|갈|하)|노래방|코노|피시방|PC\s*방|피씨방|당구|볼링|방탈출|보드\s*게임|헬스|미용실|샤워|사우나|수유실|흡연|옷\s*(?:을\s*)?갈아|잃어버|유실물|분실|네\s*컷|사진관|LP\s*바|프린트|인쇄|복사(?:집|해야)|세탁|짐\s*(?:보관|맡)|보관함|물품\s*보관",
     "그런 곳은 아직 자료에 없어요. 지도 앱에서 찾는 게 빨라요. LOCALMATE는 식당, 카페, 작업할 곳, 구경할 곳을 찾아 드려요.", None),
)


def not_covered(text):
    """(할 말, 목적) 또는 None. "노래방 말고"처럼 싫다고 한 것은 뺀다."""
    text = re.sub(r"\S*(?:호텔|병원|은행|약국|편의점|주차장)\s*(?:바로\s*)?(?:근처|앞|옆|건너|맞은편|뒤|에\s*있|에서|인데|이야|나왔|나와)\S*", " ", text)          # 지금 있는 곳을 말한 것이다
    text = re.sub(DONE, " ", text)          # "쇼핑하고 다리 아파"는 살 것을 찾는 말이 아니다
    text = re.sub(r"\S+\s*(?:은|는)?\s*(?:말고|빼고|못\s*마\S*|안\s*마\S*|싫\S*)", " ", re.sub(r"\S+(?:\s+\S+)?\s*(?:가기|하기|마시기)\s*전\S*", " ", text))
    return next(((say, value) for pattern, say, value in NOT_COVERED if re.search(pattern, text, re.I)), None)


STEP = (("see", r"놀\s*(?:데|곳|거리)|전시|굿즈|소품|구경|팝업|산책|영화|미술관|박물관|공원|서점|책방"), ("meal", r"밥|점심|저녁|식사|아침|맛집|출출|뭐\s*(?:좀\s*|라도\s*)?먹|한\s*끼"), ("coffee", r"카페|커피|디저트|빙수"), ("work", r"작업|공부"))
JOINED = r"(?<!교통)사고\s|찍고|놀고|보고|먹고|마시고|하고|갔다가|들렀다|다음|그리고|까지|코스|이랑"


ALSO = r"(밥|저녁|점심|식사|커피|카페|디저트|구경|전시|팝업|산책)\s*(?:도|까지)(?!\s*(?:다\s*|너무\s*|이미\s*)?(?:괜찮|좋|돼|된|상관|됐|싫|별로|안|못|먹었|마셨|봤|했|없|\d))"


def also(text, before):
    """보던 것에 "커피도", "끝나고 저녁까지"라고 하면 순서를 이어 붙인다. 아니면 None"""
    now = list(before["course"] or [before["kind"]])
    if len(now) == 2 and (m := re.search(r"(?:중간|사이)에?\s*(밥|저녁|점심|식사|커피|카페|구경|전시|팝업)", text)):
        value = next(name for name, pattern in STEP if re.search(pattern, m[1]))
        return None if value in now else [now[0], value, now[1]]
    if now[-1] == "meal" and len(now) < 3 and re.search(r"먹고\s*(?:나서|난\s*(?:다음|뒤)|나면)?\s*(?:에\s*)?(?:뭐|어디|할\s*(?:거|것|일))", text):         # "밥 먹고 나서 뭐 할까"
        return [*now, "see"]
    m = re.search(ALSO, text) or now[-1] == "meal" and re.search(r"^\s*먹고\s*(커피|카페|디저트|구경|전시|팝업|산책)", text) or re.search(r"(?:끝나고|다음에|그\s*다음)\s*(밥|저녁|점심|식사|커피|카페|디저트|구경|전시|팝업|산책)\S*\s*(?:어디|뭐|추천|먹|가|$)", text)
    if not m or now == ["any"] or _find(NOT_THIS, text) or len(now) > 2:
        return None
    value = next(name for name, pattern in STEP if re.search(pattern, m[1]))
    return None if value in now else [*now, value]


def several(text, looking=False):
    """"팝업 두 군데", "전시 세 곳"처럼 같은 것을 여러 곳 보고 싶다는 말"""
    if looking and (both := re.search(r"(둘|셋|세\s*곳|두\s*곳)\s*(?:다|모두)\s*(?:가|갈|볼|보고|돌)", text)):
        return ["see"] * (2 if both[1][0] in "둘두" else 3)
    m = re.search(r"(두|세|2|3)\s*(?:군데|곳|개)(?!\s*중)", text)
    if not m or _find(NOT_THIS, text) or kind(text) not in ("see", None) or not (_find(STEP[0][1], text) or looking):
        return None
    return ["see"] * {"두": 2, "세": 3, "2": 2, "3": 3}[m[1]]


def menus_said(text):
    """[(목적, 문장에서 나온 자리, 찾는 말)] 문장에 나온 메뉴와 볼거리"""
    out = [("see" if a in SEE_MENUS else "coffee" if a in COFFEE_MENUS else "meal", m.start(), words) for a, words in MENUS for m in [re.search(a, text)] if m]
    return out + [(kind_, m.start(), words) for a, words, kind_ in MORE_MENUS for m in [re.search(a, text + " ")] if m]


def course_words(text, kinds):
    """코스의 곳마다 찾는 말. "전시 보고 파스타"면 전시의 말과 파스타의 말을 모두 담는다."""
    text, out = re.sub(BEFORE, " ", re.sub(DONE, " ", text)), []
    for kind_ in dict.fromkeys(kinds):
        words = next((words for k, _, words in sorted(menus_said(text), key=lambda x: x[1]) if k == kind_), [])
        out += [w for w in words[:5] if w not in out]
    return out[:10]


def word_kind(word):
    """찾는 말이 가리키는 목적"""
    for table, value in ((SEE_MENUS, "see"), (COFFEE_MENUS, "coffee")):
        if any(word in words for said, words in MENUS if said in table):
            return value
    if word in ("팝업", "굿즈", "콜라보"):
        return "see"
    if word in ("스터디", "도서관", "학습관"):
        return "work"
    return next((k for _, words, k in MORE_MENUS if word in words), None) or next((k for _, w, k in CHAINS if w == word and k), "meal")


def steps(text):
    """"전시 보고 밥 먹고 카페"처럼 두세 곳을 차례로 말했으면 그 순서. 아니면 None"""
    text = re.sub(BEFORE, " ", re.sub(DONE, " ", text))
    listed = len(re.findall(r"하나|한\s*(?:곳|군데)", text)) >= 2 or sum(_find(pattern, text) for _, pattern in STEP) >= 3          # "전시 하나 카페 하나", "밥 카페 구경 다"
    if not (_find(JOINED, text) or listed):
        return None
    text = re.sub(NOT_THIS, " ", text)          # "팝업 보고 고기 말고 파스타"
    first = {name: m.start() for name, pattern in STEP for m in [re.search(pattern, text)] if m}
    for kind_, at, _ in menus_said(text):
        first[kind_] = min(at, first.get(kind_, at))
    said = sorted((at, name) for name, at in first.items())
    names = [name for _, name in said][:3]
    if names[:1] == ["see"] and len(names) == 2 and _find(r"(?:두|2)\s*(?:개|군데|곳)", text):          # "팝업 두 개 보고 카페"
        names = ["see", *names]
    return names if len(names) >= 2 else None


GENERIC = r"(?:스터디)?(?:카페|까페)|커피숍?|식당|공원|시장|도서관|서점|미술관|박물관|독서실|밥집|맛집|치킨|피자|국밥|라멘|.{1,4}역|.{0,8}점"


DEAR_OK = r"비싸도|비싼\s*(?:데|곳|거|것)?\s*도\s*(?:돼|되|괜찮|좋|상관)"
TOO_DEAR = r"(?:너무|좀|조금)\s*비싸|비싸(?:네|다|요|$)|더\s*(?:싼|저렴)|(?<!비)싼\s*(?:데|곳|거)|저렴한"
SPICY = r"(?:매운|맵|느끼|짠|기름진)\S*\s*(?:거|것|음식)?\s*(?:은|는)?\s*(?:말고|빼고|싫|못)"
INDOOR = r"실내|지하(?:로만|로|에서만)|역\s*안에서"
HARSH = r"(?<!안\s)(?<!안)(?:추워|추운|추위|춥|더워|더운|더위|덥(?!밥)|한파|폭염|바람\s*(?:이\s*)?(?:너무\s*|많이\s*|세게\s*)*(?:불|세)|영하|얼어\s*죽|폭설|미세\s*먼지)"          # 바깥에 오래 있기 힘든 날씨
LOOSE = r"혼자\s*있|가기\s*싫|추천|장소\s*추천|안\s*[와왔온]|취소|포기|비싼\s*(?:거|데|곳)|갈\s*(?:데|곳|만)|시간\s*(?:이\s*|좀\s*)*(?:떠|뜨|뜬|떴|비(?:어|었|네|는)|빈)|짬|잠깐|잠시|애기|아기|아이(?:랑|와|들|가|하고)|애들?\s*데리|아이\s*(?:둘|셋|하나)|(?:한|1)\s*(?:곳|군데)만\s*(?:추천|골라|알려)|말고\s*(?:뭐|다른\s*거|딴\s*거)"          # 목적은 없지만 알아들은 말
ALL_NIGHT = r"새벽까지|24\s*시간\s*(?:하|영업|여는|열|카페|식당|운영|짜리)|첫차|막차\s*(?:끊|놓)|밤새|밤샘"
# 자료에 없어서 확인해 줄 수 없는 조건. 추천은 하되 모른다고 말한다.
DETAILS = ((r"브레이크\s*타임|웨이팅|대기\s*(?:줄|없)|줄\s*(?:안|없|서)", "브레이크타임이나 대기 줄"), (r"첫차|밤새|밤샘|새벽까지|24\s*시간\s*(?:하|영업|여는|열|카페|식당|운영)", "밤새 머물 수 있는지"), (r"넓은|널찍|넓었", "자리 크기"), (r"분위기", "분위기"), (r"(?:고양이|강아지|애견|키즈|사주|타로|보드\s*게임|방\s*탈출|룸|산리오|캐릭터)\s*카페", "그런 테마의 카페인지"), (r"포장|테이크\s*아웃", "포장이 되는지"), (r"콘센트|충전|배터리", "콘센트"), (r"와이파이|wifi", "와이파이"), (r"무료|공짜|돈\s*(?:이\s*)?안\s*(?:드|쓰)", "입장료"), (r"주차", "주차"), (r"현금\s*(?:이\s*|은\s*)?없|카드\s*(?:되|돼|결제)|페이\s*(?:되|돼)", "결제 방법"), (r"강아지|반려|애견", "반려동물 입장"), (r"흡연", "흡연 자리"),
           (r"유모차|휠체어|엘리베이터", "휠체어와 유모차로 다닐 수 있는지"), (r"맛있는|맛집(?!.{0,15}(?:휴무|닫|만석|마감|쉬는|꽉))|평점|후기", "맛과 후기"), (r"룸\s*(?:있|으로)|단체|\d+\s*명", "자리 크기"), (r"애기|아기|아이(?:랑|와|들|가|하고)|유아|키즈", "아이와 있기 편한지"))


def unknown_details(text):
    """문장에 있지만 자료에 없는 조건을 알리는 말. 없으면 None"""
    names = [name for pattern, name in DETAILS if re.search(pattern, text, re.I)]
    if _find(SPICY, text):
        return "맵기 같은 맛은 자료에 없어서 다른 곳으로 바꿔 봤어요."
    if _find(TOO_DEAR, re.sub(DEAR_OK, " ", text)):
        return "가격은 자료에 없어서, 보통 비싼 업종을 뒤로 보냈어요."
    return f"{', '.join(names)}{'은' if (ord(names[-1][-1]) - 0xAC00) % 28 else '는'} 자료에 없어요. 가기 전에 확인해 주세요." if names else None


def _named(text, shown):
    """{문장 속 낱말: 가게 id}. "리얼스터디카페 닫혔고"처럼 이름의 앞부분만 말해도 찾는다."""
    out = {}
    for word in text.split():
        said = re.sub(r"(?:이랑|에서|에는|은|는|이|가|을|를|도|에|랑|하고)$", "", _plain(word))
        if len(said) < 2 or re.fullmatch(GENERIC, said):
            continue
        for p in shown:
            name = _plain(p["name"])
            if name.startswith(said) or said in [_plain(w) for w in p["name"].split()] or (len(name) >= 2 and said.startswith(name)) or (len(said) >= 3 and said in name):
                out[word] = p["id"]
                break
    return out


SEEN = r"봤(?:어|는데|음|지|거든|다)|보고\s*왔|갔(?:다\s*왔|었)|다녀왔|가\s*봤"


def rejected(text, shown, current=None):
    """못 가게 됐다고 한 곳의 id. shown은 화면에 있던 순서, current는 가는 중이거나 방금 이야기한 곳의 id"""
    if not shown:
        return []
    if _find(TOO_DEAR, re.sub(DEAR_OK, " ", text)):
        return [current or shown[0]["id"]]
    if _find(SPICY, text):
        return [p["id"] for p in shown[:3]]
    if re.search(r"(?:이거|이것|여기|얘네)들?\s*(?:다\s*)?말고\s*(?:좀\s*)?(?:다른|딴)", text):
        return [p["id"] for p in shown[:3]]
    if _find(SEEN, text) and (named := _named(text, shown)):         # "해리포터는 봤어"
        return list(dict.fromkeys(named.values()))
    if _find(r"(?:거기|거긴|그거|그건|그\s*집|저기)\s*(?:는\s*)?(?:말고|빼|싫|별로)", text):
        return [current or shown[0]["id"]]
    if _find(r"빼|말고|싫|별로|멀(?:어|다|네)", text):         # "세 번째는 빼고"
        if placed := [shown[i]["id"] for pattern, i in ORDER if re.search(pattern, text) and i < len(shown)]:
            return placed
    if not (_find(CLOSED, text) or _find(OTHER, text)):
        return []
    if named := _named(text, shown):
        return list(dict.fromkeys(named.values()))
    placed = [shown[i]["id"] for pattern, i in ORDER if re.search(pattern, text) and i < len(shown)]
    if placed:
        return placed
    if _find(r"다\s*(?:닫|문|별로)|전부|모두|셋\s*다|둘\s*다", text) or not _find(CLOSED, text):
        return [p["id"] for p in shown[:3]]
    return [current or shown[0]["id"]]


# 화면에 있는 곳에 대해 묻는 말 가운데 자료로 답할 수 있는 것
GOING_BACK = r"(?:몇\s*시|언제)\s*(?:까지|에|쯤)?\s*(?:는\s*)?(?:돌아|나가야|나서야|출발|일어나야)"
QUESTIONS = (("until", r"언제\s*까지|며칠\s*까지|끝나는\s*날|아직\s*(?:해|하나|하니|하는\s*거)"), ("booking", r"예약\S*\s*(?:해야|필요\s*(?:해|한|하)|하고\s*가|없이|안\s*(?:해도|하고))"),
             ("hours", r"몇\s*시\s*(?:까지|에)|영업\s*시간|(?:주문|라스트\s*오더|마감)\s*(?:마감\s*)?(?:은|이|는)?\s*(?:몇\s*시|언제)|라스트\s*오더|언제\s*(?:열|닫|여[는나])|(?:지금\s*(?:해|하나|열려|열었)\S*|문\s*(?:열었|연\s*거|닫)\S*)\s*\?"), ("stay", r"얼마나\s*(?:있|머물|오래)|몇\s*분\s*(?:있|머물)"), ("walk", r"(?:가까워|가깝|멀어|멀까)\S*\s*\?|얼마나\s*(?:걸|멀|걷)|몇\s*분\s*(?:걸|거리)|걸어서\s*(?:몇|얼마)"),
             ("where", r"어디쯤|어디\s*$|어디(?:야|에\s*있|예요|에요|죠|임|지)|주소|위치"), ("inside", r"(?:실내|야외|바깥|밖)\s*(?:야|맞|예요|이에요|인가|임)"), ("unknown", r"줄\s*(?:이\s*)?(?:길|있|많)\S*\s*\?|전화\s*번호|메뉴판|(?:평점|후기|리뷰)\S*\s*\?|(?:번|거기|여기|그거)\S*\s.*(?:팔아|팔까|파나)|맛있(?:어|나|을까|냐)|사람\s*(?:많|있)(?:아|나|을까|어)|붐비(?:나|니|려나)|붐벼|시끄러(?:워|울까|운가)|자리\s*(?:있|많)(?:어|을까|나)|주차\s*(?:돼|되|가능)|(?:와이파이|콘센트|화장실)\s*(?:있|돼|되)(?:어|나|을까)"), ("what", r"(?:번째?|번|거기|여기|그거|이거|거긴|여긴)\s*(?:는|은|가|이)?\s*(?:뭐|\?|$|괜찮(?:네|다|아\s*보|을))|뭐\s*파|뭐\s*(?:하는|파는)\s*(?:데|곳|집)|어떤\s*(?:데|곳)(?:이|야)|무슨\s*(?:가게|집|곳|팝업)|이름이?\s*(?:뭐|무엇)"),
             ("price", r"얼마(?:야|예요|에요|정도|쯤|나\s*해|\s*하|지|\?)|가격|입장료"))


def question(text, shown, current=None):
    """(무엇을 묻는지, 몇 번째 곳인지) 또는 None. "예약 없이 가는 데 찾아줘"처럼 새로 찾는 말은 아니다."""
    if any(re.search(a, text) and word and not any(word in p["name"] for p in shown) for a, word, _ in CHAINS):
        return None             # 화면에 없는 가게를 물었다
    if shown and _find(GOING_BACK, text):
        return "back", 0
    if _find(PICK, text) or not shown or _find(r"돌아[가와]|나가야|출발|(?:데|곳|거|집)\S*\s*(?:찾|추천|알려|보여|없|있)|까지\s*(?:갈|있을|할|놀|쉴|시간)", text) or _number_time(text):
        return None
    topic = next((name for name, pattern in QUESTIONS if _find(pattern, text)), None)
    if topic == "unknown" and not (text.rstrip().endswith("?") or _find(r"^(?:거기|여기|그거|거긴|여긴|그건)|번|전화|메뉴판", text)):          # "사람 너무 많아"는 묻는 말이 아니다
        return None
    if not topic or topic == "booking" and _find(r"(?:데|곳|거)\S?\s*$", text):
        return None
    placed = [i for pattern, i in ORDER if re.search(pattern, text) and i < len(shown)]
    if not placed and not _named(text, shown):          # "전시는 몇 시까지야"
        said = next((name for name, pattern in STEP if re.search(pattern, text)), None)
        if said:
            return topic, said
    named = set(_named(text, shown).values())
    return topic, placed[0] if placed else next((i for i, p in enumerate(shown) if p["id"] in (named or {current})), 0)


def _number_time(text):
    return _find(r"\d+\s*(?:시(?!\s*까지\s*(?:해|하))|분|시간)", digits(text))


RESET = r"처음부터\s*(?:다시)?|리셋|초기화|조건\s*(?:다|전부|모두)?\s*(?:지워|지우|없애|풀어)"
THANKS = r"^\s*(?:이제\s*)?(?:집\s*(?:에\s*)?(?:갈래|갈게|가자|가야지|가야겠다)|(?:그만\s*)?갈게)[요!.~\s]*$|^\s*(?:정말\s*|진짜\s*)?(?:고마워|고맙|감사|땡큐|ㄱㅅ|좋아|좋네|오케이|ㅇㅋ|굿|알겠어)[요!.~ㅎㅋ\s습니다합]*$"
PICK = r"^\s*(?:자\s*|이제\s*)?(?:가자|고고|시작|출발)(?:하자|할게|해|합시다)?[요.!\s]*$|(?:좋다|좋아|좋네|콜|오케이)\s*거기|거기\s*(?:좋|괜찮)|(?:거기|여기|그걸|이걸|저기|그곳)\s*(?:로|으로)?\s*(?:갈게|할게|가자|할래|갈래|정했|결정)|(?:거기|그걸|이걸|그곳)(?:로|으로)[요.!\s]*$|가는\s*길|길\s*(?:안내|알려|찾아)|안내해|여기가\s*좋|거기가\s*좋"
NEXT = r"^\s*(?:다\s*봤\S*|다\s*먹었\S*|끝났\S*|이제|그럼|자)?\s*다음\s*(?:은|으로|장소|코스|곳|데|거)?\S*\s*(?:어디\S*|뭐\S*|가자|갈게|안내\S*)?[?.!\s]*$"
STOP = r"^\s*(?:아니\S*\s*)?(?:안내\s*)?(?:취소|그만|안\s*갈래|안\s*갈게|됐어)\S*[.!\s]*$"
CHOOSE = r"(?:(\d)\s*번|(첫|두|세)\s*번째)\s*(?:(?:으로|로|거로)[요.!\s]*$|\S{0,3}\s*(?:좋겠|낫겠|괜찮겠|나을\s*듯|갈게|할게|가자|할래|갈래|정했|좋아|선택))"


def recourse(text, course):
    """코스를 보던 중에 순서를 바꾸거나 이미 한 것을 뺀다. 그런 말이 아니면 None"""
    new, said_order = list(course), re.search(r"(?:밥|점심|저녁|식사|커피|카페|구경)\S*\s*(?:이미\s*|벌써\s*)?(?:먹었|마셨|했어|됐어)", text) is not None
    if re.search(r"(?:밥|점심|저녁|아침|식사)\S*\s*(?:이미\s*|벌써\s*)?(?:먹었|먹였|먹고\s*(?:왔|나왔)|해결했|했어)|(?:밥|식사|저녁|점심|식당)\S*\s*(?:빼|됐어|안\s*먹|말고|없어도|필요\s*없)", text):
        new = [k for k in new if k != "meal"]
    if re.search(r"(?:커피|카페)\S*\s*(?:이미\s*|벌써\s*)?(?:마셨|마시고\s*(?:왔|나왔)|갔다\s*왔|들렀)|(?:커피|카페)\S*\s*(?:빼|됐어|안\s*[가갈간마]|말고|없어도|필요\s*없)", text):
        new = [k for k in new if k != "coffee"]
    if re.search(r"(?:구경|전시|팝업|산책)\S*\s*(?:빼|됐어|안\s*[가갈간해할볼봐]|말고|없어도|필요\s*없|봤|다\s*했)", text):
        new = [k for k in new if k != "see"]
    if re.search(r"순서\S*\s*(?:바꿔|바꾸|반대|거꾸로)|거꾸로|반대로", text):
        return new[::-1]
    for name, pattern in STEP:
        said = rf"(?:{pattern})"
        if re.search(rf"{said}\S{{0,3}}\s*(?:부터|먼저)|먼저\s*{said}|처음\S*\s*{said}", text):
            new = [name, *(new[:new.index(name)] + new[new.index(name) + 1:] if name in new else new)][:3]
            said_order = True
            break
        if re.search(rf"마지막\S*\s*{said}|{said}\S{{0,3}}\s*(?:로|으로)?\s*(?:마무리|끝내)|{said}\S{{0,3}}\s*(?:마지막|나중)", text):
            rest = new[::-1]
            rest = (rest[:rest.index(name)] + rest[rest.index(name) + 1:] if name in rest else rest)[::-1]
            new, said_order = [*rest[:2], name], True
            break
    return new if (said_order or new != list(course)) and new else None


def read(text, conditions, shown=(), now=None, current=None):
    """문장 하나를 끝까지 읽는다: 못 가게 된 곳을 빼고, 그 가게 이름은 찾는 말로 읽지 않는다."""
    shown = list(shown)
    gone = rejected(text, shown, current)
    if conditions["course"] and len(shown) >= len(conditions["course"]) and re.search(r"마지막", text) and (_find(OTHER, text) or _find(CLOSED, text) or _find(r"빼|말고|싫", text)):
        gone = [shown[len(conditions["course"]) - 1]["id"]]          # "마지막은 다른 데로"
    if gone:
        names = _named(text, shown)
        text = " ".join(w for w in text.split() if w not in names)
    c, understood = understand(text, conditions, now)
    c["exclude_place_ids"] = sorted({*c["exclude_place_ids"], *gone})
    return c, understood or bool(gone)


def _plain(text):
    return "".join(ch for ch in text.lower() if ch.isalnum())
