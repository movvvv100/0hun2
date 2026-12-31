"""추천의 질을 다루는 규칙. 공공데이터는 '등록된 상호와 업종'이라서 그대로 쓰면 회사 이름이나 고시원이 섞인다.

- tidy_name: 회사 이름과 잘못 띄어 쓴 지점 이름을 간판에 가깝게 고친다.
- fits: 목적마다 얼마나 알맞은지(0~1.05). 이름에서 알 수 있는 것만 쓰고, 모르면 조금 낮춘다.
- need: 제대로 이용하는 데 드는 최소 시간(분)
- likely_closed: 영업시간을 모를 때, 그런 가게가 보통 닫는 시각인지

숫자는 측정한 값이 아니라 팀의 가정이다. 실제 영업시간을 알면 그쪽을 먼저 쓴다.
"""
from __future__ import annotations

import re

TABLE = {
    "work": {"study": 1, "library": 1, "cafe": 0.75},
    "meal": {"restaurant": 1, "bakery": 0.4},
    "coffee": {"cafe": 1, "bakery": 0.8},
    "see": {"popup": 1, "culture": 1, "park": 0.9, "market": 0.8, "book": 0.6, "library": 0.3},
    "any": {"popup": 0.85, "culture": 0.9, "cafe": 0.8, "restaurant": 0.8, "park": 0.8, "market": 0.7, "bakery": 0.6, "book": 0.6, "library": 0.5, "study": 0.2},
}

# ---------------------------------------------------------------- 이름

ALIAS = (("씨제이 씨지브이", "CGV"), ("씨제이씨지브이", "CGV"), ("메가엠지씨커피", "메가MGC커피"), ("비에이치씨", "BHC"), ("비비큐", "BBQ"),
         ("베스킨라빈스", "배스킨라빈스"), ("한국맥도날드", "맥도날드"), ("케이에프씨", "KFC"))
SEATED = ("스타벅스", "투썸플레이스", "할리스커피", "할리스", "커피빈", "엔제리너스", "탐앤탐스", "파스쿠찌", "폴바셋", "이디야커피", "카페베네", "드롭탑", "커피스미스", "블루보틀", "테라로사")
TAKEOUT = ("메가MGC커피", "메가커피", "매머드익스프레스", "매머드커피", "컴포즈커피", "빽다방", "더벤티", "바나프레소", "텐퍼센트커피", "텐퍼센트스페셜티커피", "우지커피",
           "하삼동커피", "커피나인", "카페인중독", "백억커피", "더리터", "감성커피", "카페봄봄")
FOOD = ("롯데리아", "맥도날드", "버거킹", "KFC", "맘스터치", "써브웨이", "파리바게뜨", "뚜레쥬르", "배스킨라빈스", "교촌치킨", "BHC", "BBQ", "굽네치킨", "본죽&비빔밥", "본죽", "본도시락",
        "한솥도시락", "이삭토스트", "도미노피자", "피자스쿨", "파파존스", "홍콩반점0410", "신전떡볶이", "김밥천국", "애슐리퀸즈", "쉐이크쉑", "제일제면소", "올리페페", "더플레이스", "공차", "설빙",
        "명륜진사갈비", "역전우동0410", "던킨", "노브랜드버거", "프랭크버거", "역전할머니맥주")
BRANDS = sorted(SEATED + TAKEOUT + FOOD, key=len, reverse=True)
COMPANY = "코퍼레이션|컴퍼니|에프앤비|에프디|파트너스|푸드시스템|푸드빌|인터내셔널|인터내셔날|홀딩스|엔터프라이즈|이츠"
_PREFIX = re.compile(rf"^[가-힣A-Za-z0-9&]{{1,10}}?(?:{COMPANY})[_\s]?(?=[가-힣A-Za-z]{{2,}})")
_PLACE_ONLY = re.compile(r"^(?:[가-힣0-9]{1,8}(?:점|지점|본점|직영점|역|동|구)|[가-힣A-Z0-9]{1,10}점|코리아|주|서울|부산|강남|홍대|서면|종로|성수|직영|본사|[A-Z0-9]+점?)$")


def tidy_name(name):
    """간판에 가까운 이름. 확실하지 않으면 그대로 둔다."""
    text = re.sub(r"^주식회사|\(주\)|㈜", " ", name)
    for old, new in ALIAS:
        text = text.replace(old, new)
    if text.count("(") != text.count(")"):
        text = re.sub(r"[()]", " ", text)
    text = " ".join(text.split())
    # "이랜드이츠애슐리퀸즈 홍대점"처럼 회사 이름 뒤에 간판이 붙은 것
    brand = next((b for b in BRANDS if b in text), None)
    cut = _PREFIX.match(text)
    if brand and text.index(brand) > 0 and cut:
        text = text[text.index(brand):]
    elif cut:
        rest = text[cut.end():].strip()
        if len(rest) >= 2 and not _PLACE_ONLY.match(rest):
            text = rest
    # "투썸플레이스성수SKV 타워점", "본죽&비빔밥용산 센트럴점" -> 간판과 지점을 띄운다
    if brand:
        text = re.sub(rf"^({re.escape(brand)})\s*{re.escape(brand)}", r"\1", text)      # "케이에프씨KFC건대입구역점"
    if brand and text.startswith(brand) and len(text) > len(brand) and re.match("[가-힣A-Z0-9]", text[len(brand)]):
        rest = text[len(brand):]
        if rest.endswith(("점", "역", "호점", "본점")):
            text = f"{brand} {rest.replace(' ', '')}"
    text = re.sub(r"(?<=점) 코리아$|(?<=[가-힣]{3})(?:ST주|주)$", "", text) if brand or cut else text
    return text or name


def same_name(name):
    """겹치는 곳을 찾을 때 쓰는 열쇠. 괄호 속은 무시한다."""
    return "".join(ch for ch in re.sub(r"\([^)]*\)", "", name).lower() if ch.isalnum())


# ---------------------------------------------------------------- 목적과 맞는 정도

STUDY = re.compile("스터디|독서실|공부|학습|카공|라이브러리|도서|서재|워크|코워킹|공유\\s*오피스|스페이스|토즈|작심|study|work", re.I)
LODGING = re.compile("고시원|고시텔|원룸|리빙텔|스테이|하우스$|하우징|빌$|VILL|텔$|레지던스|호텔|모텔|생활관|기숙|쉐어", re.I)
MEETING = re.compile("스터디룸|컨퍼런스|회의실|세미나|파티룸|연습실")
CAFE = re.compile("카페|까페|커피|다방|로스터|로스팅|에스프레소|브루|티하우스|찻집|전통차|cafe|coffee|roast|espresso|brew", re.I)
SNACK = re.compile("만쥬|탕후루|솜사탕|핫도그|와플|호떡|호두|꽈배기|붕어빵|쥬스|주스|버블티|공차|빙수|고구마|츄러스|추로스|팝콘|아이스크림|젤라|요거트|요거월드|소프트|인형|사주|타로|스시|식당|반점|김밥|치킨|피자")
CANTEEN = re.compile("구내|웰스토리|프레시웨이|풀무원푸드앤컬처|아워홈|그린푸드|푸디스트|후니드|본푸드서비스|동원홈푸드|신세계푸드|한화푸드테크|캘리스코|급식|직원식당|제이제이케이터링|케이터링|씨엠디엘|노동조합|협동조합")
CORPORATE = re.compile(rf"(?:{COMPANY}|푸드|유통|상사|산업|무역|개발|리테일|시스템|상회|디앤씨|씨앤씨|이엔티)(?:\s?주)?$")
SMALL_LIBRARY = re.compile("점자|새마을문고|주민문고|작은\\s?도서관|마을문고|마을도서관|아파트")
CHAIN_LIKE = re.compile("점$")
NOT_A_SIGHT = re.compile("홍보관|전시장|종합전시관|주택전시관|모델하우스|발전시관|표구|화방|컨벤션|컨퍼런스|콘퍼런스|사거리|삼거리|국수|쇼쿠도|식당|화분|주차장|사무소|아파트|교육센터|복지")
TINY_PARK = re.compile("소공원|어린이\\s?공원|근린공원|쌈지|쉼터|제?\\s?\\d+호")
BOOKS = re.compile("서점|책|문고|북|서적|서림|알라딘|교보|영풍|book|library|라이브러리", re.I)
HEAVY = {"곱창 전골/구이", "소고기 구이/찜", "뷔페", "패밀리레스토랑", "마라탕/훠궈", "돼지고기 구이/찜", "족발/보쌈"}
QUICK = {"버거", "토스트/샌드위치/샐러드", "김밥/만두/분식", "그 외 기타 간이 음식점"}


# 한 사람이 보통 쓰는 돈의 어림값(원). 가격 자료가 없어서 비싼 업종을 뒤로 보내는 데만 쓰고, 화면에는 적지 않는다.
USUAL_COST = {"소고기 구이/찜": 35000, "횟집": 30000, "복 요리 전문": 30000, "일식 회/초밥": 20000, "곱창 전골/구이": 22000, "뷔페": 22000, "패밀리레스토랑": 22000, "해산물 구이/찜": 20000,
              "파스타/스테이크": 18000, "족발/보쌈": 17000, "돼지고기 구이/찜": 16000, "닭/오리고기 구이/찜": 15000, "마라탕/훠궈": 13000, "경양식": 14000,
              "일식 카레/돈가스/덮밥": 11000, "일식 면 요리": 10000, "중국집": 9000, "백반/한정식": 10000, "국/탕/찌개류": 10000, "국수/칼국수": 9000, "냉면/밀면": 11000, "피자": 14000, "치킨": 14000, "베트남식 전문": 12000,
              "기타 한식 음식점": 12000, "기타 서양식 음식점": 12000, "기타 일식 음식점": 13000, "버거": 8000, "토스트/샌드위치/샐러드": 6000}


# 공공데이터의 업종은 신고한 값이라 틀린 것이 있다(쉐이크쉑이 피자, KFC가 백반). 상호가 분명하면 상호를 믿는다.
NAME_SAYS = (("애슐리|빕스|뷔페", "뷔페"), ("KFC|치킨|통닭", "치킨"), ("도나스|도넛|던킨", "도넛"), ("파이브가이즈|롯데리아|맥도날드|버거킹|맘스터치|쉐이크쉑|버거", "버거"), ("써브웨이|서브웨이|이삭토스트|샌드위치|토스트", "토스트/샌드위치/샐러드"), ("피자", "피자"),
             ("돈까스|돈가스|카츠", "일식 카레/돈가스/덮밥"), ("쌀국수", "베트남식 전문"), ("칼국수", "국수/칼국수"), ("마라탕|훠궈|하이디라오", "마라탕/훠궈"), ("국밥|해장국", "국/탕/찌개류"),
             ("파스타", "파스타/스테이크"), ("떡볶이|김밥", "김밥/만두/분식"), ("족발|보쌈", "족발/보쌈"), ("곱창|막창", "곱창 전골/구이"))
NAME_SAYS = tuple((re.compile(pattern), category) for pattern, category in NAME_SAYS)


def true_category(name, category):
    """상호가 한 가지 업종만 가리키면 그 업종, 아니면 등록된 업종 그대로"""
    said = {c for pattern, c in NAME_SAYS if pattern.search(name)}
    return said.pop() if len(said) == 1 else category


def is_late(at):
    return at.hour >= 21 or at.hour < 8


def mealtime(at):
    return 11 <= at.hour + at.minute / 60 <= 13.75 or 17 <= at.hour + at.minute / 60 <= 20.5


def meal_cut(p, at, minutes):
    """식사로 고를 때 시간대에 덜 어울리는 만큼 뺄 점수. at은 도착하는 시각"""
    category, noon = p.get("category"), 10 <= at.hour < 15
    vague = 0 if len(p["name"]) > 2 or p.get("on_osm") else 0.08          # "투어"처럼 이름만으로 무슨 가게인지 모르는 곳은 조금 뒤로
    if category in QUICK:           # 오래 있을 수 있으면 간단히 때우는 곳은 조금 뒤로
        return vague + (0 if minutes and minutes <= 50 else 0.1 if noon else 0.15)
    if noon:
        return vague + (0.15 if category in ("치킨", "족발/보쌈", "곱창 전골/구이") else 0.07 if category in ("돼지고기 구이/찜", "소고기 구이/찜") else 0)
    return vague


# 지도에 명소로 적혀 있지만 보고 지나가는 데 5분이면 되는 것. 코스에는 넣지 않는다
MARKER = re.compile(r"스테이지|동상|조형물|[념첩해도사래단]비$|표지?석|(?:집|옛|생가|\s)터$|나무$|석탑$|급수탑|분수$|무대$|우물|약수터|바위$|종단점|입구$")


def unsettled(p):
    """조용히 오래 앉아 있기 어려울 것 같은 카페: 테이크아웃 체인, 지하상가, 빵집"""
    return p["name"].startswith(TAKEOUT) or p["kind"] == "bakery" or p["kind"] == "cafe" and re.search("지하|휴게소|키오스크", p["name"]) is not None


def fits(p):
    """{목적: 맞는 정도}. 0이면 그 목적에는 보여 주지 않는다."""
    name, kind, category = p["name"], p["kind"], p.get("category") or ""
    out = {purpose: table.get(kind, 0) for purpose, table in TABLE.items()}

    def cap(purpose, most):
        out[purpose] = min(out[purpose], most)

    if kind == "study":
        if LODGING.search(name) and not STUDY.search(name):
            return dict.fromkeys(out, 0)
        if MEETING.search(name) and "카페" not in name:
            cap("work", 0.7)            # 대개 예약하고 쓰는 방이다
        elif not STUDY.search(name):
            cap("work", 0.55)           # 이름만으로는 무엇인지 알 수 없다
    elif kind == "library":
        if SMALL_LIBRARY.search(name):
            cap("work", 0.55)
            cap("any", 0.3)
        elif re.search("대학교?|김대중도서관", name):
            cap("work", 0.5)            # 대학 도서관은 대개 학생증이 있어야 들어간다
    elif kind == "cafe":
        if name.startswith(SEATED):
            out["work"] = 0.9
        elif SNACK.search(name) and not CAFE.search(name):
            for purpose, most in (("work", 0), ("coffee", 0.55), ("any", 0.5)):
                cap(purpose, most)
        elif name.startswith(TAKEOUT):
            cap("work", 0.55)           # 자리가 적은 가게가 많다
        elif not CAFE.search(name):
            cap("work", 0.55)
            cap("coffee", 0.8)
    elif kind == "restaurant":
        if re.search("에스프레소|커피|로스터|차백도|공차|밀크티|버블티|쥬씨|젤라또|젤라잇|요거트", name):       # 마실 것만 파는 곳이 밥집으로 신고돼 있다
            cap("meal", 0.1)
            cap("any", 0.3)
        elif SNACK.search(name) and category == "그 외 기타 간이 음식점" or re.search("탕후루|솜사탕|핫도그|호두과자|꽈배기|고구마|츄러스|와플", name):
            cap("meal", 0.35)
            cap("any", 0.4)
        elif category in ("그 외 기타 간이 음식점", "김밥/만두/분식"):
            cap("meal", 0.85)
    elif kind == "culture":
        if NOT_A_SIGHT.search(name):
            cap("see", 0)
            cap("any", 0)
        elif category == "명소" and MARKER.search(name):
            cap("see", 0.5)
            cap("any", 0.35)
        elif category == "문화공간":
            cap("see", 0.7)
        elif category == "영화관":      # "구경"은 대개 두 시간짜리 영화를 뜻하지 않는다
            cap("see", 0.65)
            cap("any", 0.5)
        elif category == "공연장":      # 공연 시간에만 들어갈 수 있다
            cap("see", 0.55)
            cap("any", 0.45)
    elif kind in ("park", "market") and re.search("식당|국수|생생정보|상회|마트$", name):
        cap("see", 0)
        cap("any", 0)
    elif kind == "park" and re.search("농구장|축구장|족구장|테니스장|운동장|체육|배드민턴|풋살|놀이터|학교", name) or kind == "market" and name in ("상가", "시장"):
        cap("see", 0)
        cap("any", 0)
    elif kind == "park" and TINY_PARK.search(name):
        cap("see", 0.6)
        cap("any", 0.45)
    elif kind == "book" and not BOOKS.search(name):
        cap("see", 0)
        cap("any", 0)
    if CANTEEN.search(name) and kind in ("restaurant", "cafe", "bakery") and not any(b in name for b in BRANDS):
        for purpose in out:
            cap(purpose, 0.25)
    elif CORPORATE.search(name) and not (kind == "cafe" and CAFE.search(name)):
        out = {k: round(v * 0.75, 3) for k, v in out.items()}
    if p.get("on_osm") and kind in ("restaurant", "cafe", "bakery", "study"):
        out = {k: round(v + 0.05, 3) if v else 0 for k, v in out.items()}      # 다른 지도에도 있으면 조금 더 믿는다
    return out


def quick(p):
    return need(p) == 15 and "meal" in fits(p)


def need(p):
    """제대로 이용하는 데 드는 최소 시간(분)"""
    category = p.get("category") or ""
    if p.get("id") == "event-ss-hogwarts":
        return 60
    if category == "영화관":
        return 100
    if category == "공연장":
        return 60
    if p["kind"] == "restaurant":
        return 15 if category in QUICK else 40 if category in HEAVY else 25
    return {"study": 30, "library": 20, "culture": 30, "market": 15, "popup": 20}.get(p["kind"], 10)


# ---------------------------------------------------------------- 보통 여는 시간

NIGHT = {"치킨", "족발/보쌈", "곱창 전골/구이", "돼지고기 구이/찜", "소고기 구이/찜", "마라탕/훠궈"}
EARLY = {"국/탕/찌개류", "김밥/만두/분식", "버거", "토스트/샌드위치/샐러드"}


def usual_hours(p):
    """(여는 분, 닫는 분) 또는 None(늘 열려 있거나 짐작할 수 없음)"""
    kind, category, name = p["kind"], p.get("category") or "", p["name"]
    if category == "명소" and re.search("가옥|고택|기념관|생가|궁$|전시관|체험관|역사관", name):       # 문이 있는 명소는 밤에 닫는다
        return 10 * 60, 18 * 60
    if kind == "study" or "24시" in name or category in ("명소",):
        return None
    if kind == "park":
        return 6 * 60, 22 * 60
    if kind == "library":
        return 9 * 60, 18 * 60
    if kind == "culture":
        return (9 * 60, 24 * 60) if category == "영화관" else (13 * 60, 21 * 60) if category == "공연장" else (10 * 60, 18 * 60)
    if kind == "market":
        return 9 * 60, 20 * 60
    if kind == "popup":
        return 11 * 60, 20 * 60
    if kind == "book":
        return 10 * 60, 21 * 60
    if kind == "cafe":
        return 8 * 60, 22 * 60
    if kind == "bakery":
        return 8 * 60, 22 * 60
    if category in NIGHT:
        return (11 * 60 + 30, 24 * 60)
    return (7 * 60 if category in EARLY else 11 * 60), 21 * 60 + 30


def likely_closed(p, at, stay=0):
    """at: 도착하는 시각. 머무는 동안 닫을 것 같아도 참"""
    if at.weekday() == 0 and p["kind"] in ("culture", "library") and p.get("category") not in ("영화관", "공연장", "명소"):
        return True         # 월요일에 쉬는 전시장과 도서관이 많다
    usual = usual_hours(p)
    if not usual:
        return False
    now = at.hour * 60 + at.minute
    return not usual[0] <= now <= usual[1] - max(20, stay)


def now_fits(p, at, sky=None):
    """지금 시각과 날씨까지 넣은 (fits, 닫았을 것 같은지). open은 도착할 때의 실제 영업 상태(모르면 None)"""
    cut, closed = penalty(p, at, sky)
    base = p.get("fits") or fits(p)
    return ({k: round(max(0.05, v - cut), 3) if v else 0 for k, v in base.items()} if cut else base), closed


def is_wet(p, sky):
    """비나 추위를 그대로 맞는 곳인지"""
    outside = p["kind"] in ("park", "market") or p.get("category") == "명소" and re.search("거리|광장|길$|로드|다리|대교|스테이지|무대|동상|조형물|벽화", p["name"])
    return bool(outside) and is_rough(sky)


def penalty(p, at, sky=None):
    """(지금 시각과 날씨 때문에 뺄 점수, 닫았을 것 같은지)"""
    closed = p.get("open") is None and likely_closed(p, at)
    cut = (0.45 if closed else 0) + (0.4 if is_wet(p, sky) else 0)
    cut += 0.3 if p["kind"] == "park" and not closed and not 7 <= at.hour < 20 else 0
    return round(cut, 3), closed


def chain(name):
    """체인 이름. 모르면 None"""
    return next((b for b in BRANDS if name.startswith(b)), None)


def is_rough(sky):
    """바깥에 오래 있기 힘든 날씨"""
    return bool(sky) and (sky["sky"] in ("비", "눈") or not -5 < sky["temperature_c"] < 32)
