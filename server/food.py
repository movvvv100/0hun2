"""못 먹거나 싫다고 한 것. 말에서 찾아내고, 그런 곳을 추천에서 뺀다. 음식, 장소 종류, 체인점을 본다.

자료에는 재료가 없어서 업종과 가게 이름으로만 가려낸다. 그래서 못 먹는다고 한 사람에게는 직접 확인하라고 꼭 말한다.
"""
from __future__ import annotations

import re

import events

SEA = r"해산물|해물|수산|횟집|회/초밥|초밥|스시|물회|조개|대게|꽃게|게장|킹크랩|랍스터|장어|낙지|쭈꾸미|주꾸미|오징어|문어|새우|생선|굴국밥|굴보쌈|아구|아귀|복어|참치|연어|고등어|갈치|꼬막|짬뽕"
PORK = r"돼지|돈육|삼겹|목살|족발|보쌈|제육|돈가스|돈까스|돈카츠|카츠|순대|감자탕|뼈해장|부대찌개|막창|곱창|돈수백|라멘|돈부리"
BEEF = r"소고기|쇠고기|한우|갈비|스테이크|육회|등심|안심|차돌|규카츠|설렁탕|곰탕|곱창|막창|샤브|버거"
HEN = r"닭|치킨|통닭|삼계|오리"
# 이름: (말에서 찾을 말, 빼야 할 업종이나 가게 이름)
FOODS = {
    "해산물": (r"해산물|해물|생선|날생선|날것|날\s*음식|회덮밥|물고기|새우|조개|오징어|갑각류|어패류|굴|(?<![가-힣])회|(?<![가-힣])게|비린\s*(?:거|것|음식)", SEA),
    "초밥": (r"초밥|스시", r"초밥|스시"),
    "돼지고기": (r"돼지\s*고기|돼지|삼겹살", PORK),
    "소고기": (r"소고기|쇠고기|한우", BEEF),
    "닭고기": (r"닭\s*고기|닭|치킨", HEN),
    "고기": (r"고기|육류", rf"고기|양꼬치|{PORK}|{BEEF}|{HEN}"),
    "밀가루": (r"밀가루|밀|글루텐|분식", r"국수|라멘|우동|면\s*요리|냉면|파스타|피자|버거|빵|도넛|만두|분식|토스트|샌드위치|짜장|짬뽕|와플"),
    "매운 음식": (r"매운\s*(?:거|것|음식|걸|건)?|맵", r"마라|떡볶이|닭갈비|짬뽕|낙지|쭈꾸미|주꾸미|불닭|매운|매콤"),
    "라멘": (r"라멘|라면", r"라멘|라면|일식 면"), "국밥": (r"국밥", r"국밥|해장|순대국"), "국수": (r"국수|칼국수|면", r"국수|냉면|라멘|우동|면\s*요리"),
    "돈가스": (r"돈가스|돈까스|카츠", r"돈가스|돈까스|카츠"), "피자": (r"피자", r"피자"), "파스타": (r"파스타", r"파스타"), "버거": (r"햄?버거", r"버거"),
    "마라": (r"마라탕?|훠궈", r"마라|훠궈"), "중국 음식": (r"중국집|중식|중국\s*음식|짜장\S*|짬뽕", r"중국|중화|반점|마라|훠궈"), "일본 음식": (r"일식|일본\s*음식", r"일식|스시|초밥|라멘|이자카야"),
    "빵": (r"빵|베이커리", r"빵|베이커리|브레드|도넛|던킨|크리스피|뚜레쥬르|파리바게|와플|토스트"),
    "단 음식": (r"단\s*(?:거|것|음식)|디저트|케이크|케익|달달한\s*(?:거|것)", r"빵|도넛|던킨|와플|디저트|케익|케이크|마카롱|탕후루|아이스크림|빙수|츄러스|초콜릿"),
    "분식": (r"분식|떡볶이|김밥", r"분식|떡볶이|김밥"), "패스트푸드": (r"패스트\s*푸드|정크\s*푸드", r"버거|롯데리아|맥도날드|맘스터치|KFC|피자|치킨|핫도그"),
    "한식": (r"한식|한국\s*음식", r"백반|한정식|한식|국/탕|국밥|찌개|비빔밥|족발|보쌈"), "양식": (r"양식|서양\s*음식", r"양식|서양식|파스타|스테이크|피자|버거|패밀리"),
    "베트남 음식": (r"쌀국수|베트남\s*음식", r"쌀국수|베트남"), "뷔페": (r"뷔페", r"뷔페|애슐리"),
    "곱창": (r"곱창|막창", r"곱창|막창"), "족발": (r"족발|보쌈", r"족발|보쌈"),
}
# 장소 종류: (말에서 찾을 말, 뺄 곳의 업종)
PLACES = {
    "팝업": (r"팝업\s*(?:스토어)?", r"팝업"), "전시": (r"전시회?|미술관|갤러리", r"미술관|갤러리|문화공간|전시"), "박물관": (r"박물관", r"박물관"), "공원": (r"공원", r"공원"),
    "서점": (r"서점|책방", r"서점|책방"), "영화관": (r"영화관?|극장", r"영화관"), "시장": (r"시장", r"시장"), "스터디카페": (r"스터디\s*카페|스카|독서실", r"독서실|스터디"), "도서관": (r"도서관", r"도서관"),
    "굿즈샵": (r"굿즈\s*샵|소품샵", r"굿즈샵|소품"),
}
BRANDS = {
    "스타벅스": "스타벅스|스벅", "투썸플레이스": "투썸플레이스|투썸", "이디야": "이디야", "메가커피": "메가\\s*(?:MGC)?\\s*커피|메가엠지씨", "빽다방": "빽다방", "컴포즈커피": "컴포즈", "할리스": "할리스", "커피빈": "커피빈",
    "탐앤탐스": "탐앤탐스|탐탐", "파스쿠찌": "파스쿠찌", "엔제리너스": "엔제리너스|엔젤리너스", "맥도날드": "맥도날드|맥날", "버거킹": "버거킹", "롯데리아": "롯데리아", "써브웨이": "써브웨이|서브웨이", "맘스터치": "맘스터치",
}
CHAIN = "체인점"
CHAIN_SAID = r"프랜차이즈|프렌차이즈|체인점?|체인\s*(?:카페|커피|식당)"
CHAIN_NAMES = "|".join(BRANDS.values()) + r"|폴\s*바셋|공차|던킨|뚜레쥬르|파리바게|크리스피|와플대학|두산카페|드롭탑|더벤티|매머드|KFC|쉐이크쉑|애슐리|빕스|아웃백|김밥천국|김가네|본죽|본도시락|한솥|놀부|이삭토스트|홍콩반점|역전우동|새마을식당|유가네|명륜진사|토끼정|순대실록|슬로우캘리|(?:직영|가맹|\d+호)점"
TASTES = {f"{name} 취향": said for name, (said, _) in events.TASTES.items()}         # "애니 말고"는 그 취향의 팝업을 뺀다
OUTSIDE = "야외"          # 비가 오거나 실내를 찾는다고 했다. 여기서 막지 않고, ask.py가 날씨가 나쁠 때처럼 고른다
LABELS = {*FOODS, *PLACES, *BRANDS, *TASTES, CHAIN, OUTSIDE}
OUT_AGAIN = r"비\s*(?:는|가|도)?\s*(?:다\s*)?그[쳤치]|(?:밖|야외|바깥)(?:으로|도|에서|에|이)?\s*(?!.{0,4}(?:말고|싫|추))|산책|공원"
# 먹으면 탈이 나거나 믿음 때문에 못 먹을 수 있는 것. 재료를 직접 확인하라고 말한다.
ALLERGY = {"해산물", "초밥", "돼지고기", "소고기", "닭고기", "고기", "밀가루", "매운 음식"}
CANNOT = r"못\s*먹(?!었|어\s*봤|은\s*지)|안\s*먹(?!었|어\s*봤|은\s*지)|[못안]\s*(?:드[셔시신실세십]|드심|잡[수숴])|[못안]\s*좋아[하해]|(?:에\s*)?알레르기|(?:에\s*)?알러지|(?:이|가)?\s*(?:몸에\s*)?안\s*(?:맞|받)"
DISLIKE = r"부담|말고|빼고|빼\s*줘|제외|싫|별로(?!\s*안\s*(?:먹|마))|(?<=만)아니면|(?<=만\s)아니면|아닌|질렸|물렸|안\s*(?:좋아|땡|당)|안\s*돼"


TALK = {**{n: said for n, (said, _) in (*FOODS.items(), *PLACES.items())}, **BRANDS, **TASTES, CHAIN: CHAIN_SAID}
_ITEM = "(?:" + "|".join(f"(?:{said})" for said in TALK.values()) + ")"
_LINK = r"(?:집|류|가게|음식)?(?:\s*(?:이랑|랑|이나|나|하고|와|과|이든|든|도|,|/)\s*|\s+)"
# "치킨이나 피자 말고", "고기랑 회 빼고", "해산물만 아니면"
_NO = re.compile(rf"(?<![가-힣])(?P<items>{_ITEM}(?:{_LINK}{_ITEM})*)(?:집|류|가게)?(?:만|은|는|을|를|이|가|도)?\s*(?:정말|진짜|좀|잘|아예|절대|다|둘\s*다)?\s*(?P<how>{CANNOT}|{DISLIKE})\S*")


def avoided(text):
    """(뺄 것의 이름들, 못 먹는다고 했는지, 그 말을 지운 문장)"""
    names, strict, rest = [], False, text
    for m in _NO.finditer(text):
        said = [n for n, pattern in TALK.items() if re.search(rf"(?<![가-힣])(?:{pattern})", m["items"])]
        names += said
        strict = strict or bool(ALLERGY & set(said)) and re.match(CANNOT, m["how"]) is not None
        rest = rest.replace(m[0], " ")
    if re.search(r"글루텐\s*(?:프리|없는|안)", text):
        names, strict = [*names, "밀가루"], True
    if re.search(r"비건|채식|채소만|야채만", text) and not re.search(r"(?:비건|채식)\S*\s*말고", text):
        names, strict = [*names, "고기", "해산물"], True
    if "할랄" in text:
        names, strict = [*names, "돼지고기"], True
    return sorted(set(names)), strict, rest


def pattern(names):
    """이 음식들을 파는 곳을 찾는 정규식. 음식이 없으면 None"""
    sold = [FOODS[n][1] for n in names if n in FOODS]
    return re.compile("|".join(sold)) if sold else None


def blocker(names):
    """추천에서 빼야 할 곳인지 알려 주는 함수. 뺄 것이 없으면 None"""
    if not names:
        return None
    sold = pattern(names)
    kinds = [PLACES[n][1] for n in names if n in PLACES]
    kinds = re.compile("|".join(kinds)) if kinds else None
    brands = [BRANDS[n] for n in names if n in BRANDS] + ([CHAIN_NAMES] if CHAIN in names else [])
    brands = re.compile("|".join(brands)) if brands else None
    tags = {n.removesuffix(" 취향") for n in names if n in TASTES}

    def blocked(p):
        category = p.get("category") or ""
        if p["kind"] in ("restaurant", "cafe", "bakery") and (sold and sold.search(f"{p['name']} {category}") or brands and brands.search(p["name"])):
            return True
        if tags and p["kind"] == "popup" and tags & set(events.tags_of(p)):
            return True
        return bool(kinds and kinds.search(f"{category} {'팝업' if p['kind'] == 'popup' and category != '굿즈샵' else ''}"))

    return blocked


def _patterns(name):
    if name == OUTSIDE or name in TASTES:
        return r"(?!)"
    return (FOODS.get(name) or PLACES.get(name) or ("", BRANDS.get(name) or CHAIN_NAMES))[1]


def lifted(text, names):
    """(이제 괜찮다고 한 것, 그 말을 지운 문장): "매운 것도 괜찮아", "비 그쳤어"."""
    out, rest = [OUTSIDE] if OUTSIDE in names and re.search(OUT_AGAIN, text) else [], text
    for n in names:
        said = (FOODS.get(n) or PLACES.get(n) or (BRANDS.get(n) or TASTES.get(n) or CHAIN_SAID, ""))[0]
        ok = rf"(?<![가-힣])(?:{n}|{said})\S*\s*(?:것|거)?(?:도|은|는|이|가)?\s*(?:이제\s*)?(?:괜찮|상관\s*없|먹을\s*(?:수\s*있|래)|먹어도|좋아|가도|돼)\S*"
        if n != OUTSIDE and re.search(ok, text):
            out.append(n)
            rest = re.sub(ok, " ", rest)          # "스타벅스도 괜찮아"는 스타벅스를 찾는 말이 아니다
    return out, rest


def wants(names, keywords):
    """뒤에 그것을 찾는다고 말했으면 더는 빼지 않는다."""
    return [n for n in names if not any(re.search(_patterns(n), k) for k in keywords)]


def keep(keywords, names):
    """찾는 말 가운데 방금 싫다고 한 것을 뺀다. "햄버거 말고 간단한 거"에서 버거를 찾지 않는다."""
    return [k for k in keywords if not any(re.search(_patterns(n), k) for n in names)]
