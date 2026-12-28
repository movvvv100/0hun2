"""앱의 '시연용 재생' 파일을 만든다. 가상 데이터를 실제 판정 엔진에 넣어 얻은 결과다.

앱에서 고를 수 있는 모든 조건과 '못 가는 곳' 조합을 미리 계산한다.
plans 키: 반경|시간|예산|기분|제외한 장소들   verdicts 키: 반경|시간|예산|기분
"""
from __future__ import annotations

import json
import tempfile
from itertools import combinations, product
from pathlib import Path

import evidence
import service
from make_fixtures import FIXTURES, HERE, WHEN
from planner import judge

OUT = FIXTURES.parent / "replay_table.json"
RADII = (200, 500, 1000)
MINUTES = (20, 30, 45, 60, 90, 120)
BUDGETS = (None, 10000, 15000, 30000, 50000)
MOODS = (None, "calm")


def build():
    cards, plans, verdicts = {}, {}, {}
    with tempfile.TemporaryDirectory() as tmp:
        db = Path(tmp) / "sample.db"
        evidence.import_csv(HERE / "data" / "evidence_sample.csv", db, "sample")
        found = evidence.lookup(db, evidence.search_table(db), WHEN)
        conditions = {}
        for radius, minutes, budget, mood in product(RADII, MINUTES, BUDGETS, MOODS):
            req = {"anchor_id": evidence.ANCHOR_ID, "radius_m": radius, "available_minutes": minutes,
                   "budget_krw": budget, "mood": mood}
            key = f"{radius}|{minutes}|{budget or 'none'}|{mood or 'none'}"
            conditions[key] = req
            verdicts[key] = {p.id: judge(p, **service._args(req, WHEN))[1] or "OK" for p, _ in found}
        possible = sorted({pid for v in verdicts.values() for pid, r in v.items() if r == "OK"})
        subsets = [c for n in range(len(possible) + 1) for c in combinations(possible, n)]
        for key, req in conditions.items():
            for excluded in subsets:
                r = service.replan(db, {"previous": req, "changes": {}, "exclude_place_ids": list(excluded),
                                        "selected_place_id": None}, WHEN)
                ids = []
                for s in r["scenes"]:
                    card = f"{s['scene']}:{s['place_id']}"
                    assert cards.setdefault(card, s) == s
                    ids.append(card)
                plans[f"{key}|{','.join(excluded)}"] = ids
    return {"candidate_count": len(found), "cards": cards, "plans": plans, "verdicts": verdicts}


if __name__ == "__main__":
    data = build()
    OUT.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"조건 {len(data['verdicts'])}가지, 결과 {len(data['plans'])}건 저장 ({OUT.stat().st_size // 1024}KB)")
