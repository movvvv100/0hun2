"""앱과 약속한 JSON을 만든다. POST /v1/discover, /v1/replan 이 이 함수를 그대로 부르면 된다."""
from __future__ import annotations

import time
import uuid
from dataclasses import replace
from datetime import datetime, timedelta, timezone

import evidence
from planner import BUFFER_MIN, judge, recommend

KST = timezone(timedelta(hours=9))
REQUEST_FIELDS = ("anchor_id", "radius_m", "available_minutes", "budget_krw", "mood")
CHANGEABLE = {"radius_m", "available_minutes", "budget_krw", "mood"}


class InvalidRequest(ValueError):
    """서버에서는 422로 돌려준다."""


def _int(name, value, low, high):
    if isinstance(value, bool) or not isinstance(value, int) or not low <= value <= high:
        raise InvalidRequest(f"{name}은(는) {low}~{high} 사이의 정수여야 해요")


def validate(req):
    if not isinstance(req, dict) or set(req) != set(REQUEST_FIELDS):
        raise InvalidRequest(f"요청 필드는 {', '.join(REQUEST_FIELDS)} 이어야 해요")
    if req["anchor_id"] != evidence.ANCHOR_ID:
        raise InvalidRequest("지원하지 않는 출발점이에요")
    _int("radius_m", req["radius_m"], 1, 1000)
    _int("available_minutes", req["available_minutes"], 1, 240)
    if req["budget_krw"] is not None:   # null = 예산 제한 없음, 0 = 무료만
        _int("budget_krw", req["budget_krw"], 0, 1_000_000)
    if req["mood"] not in (None, "calm"):
        raise InvalidRequest("mood는 calm 또는 null이어야 해요")
    return dict(req)


def _gather(db_path, req, when, search):
    """검색 -> 근거 조회. search를 넘기지 않으면 근거표를 검색 대역으로 쓴다."""
    t0 = time.perf_counter()
    hits = search(req) if search else evidence.search_table(db_path)
    t1 = time.perf_counter()
    found = evidence.lookup(db_path, hits, when)
    t2 = time.perf_counter()
    if req["mood"] != "calm":
        found = [(replace(p, calm=False), d) for p, d in found]
    trace = [
        {"tool": "search_places", "purpose": "purpose_match", "count": len(hits), "ms": round((t1 - t0) * 1000)},
        {"tool": "lookup_evidence", "purpose": "verify_plan", "count": len(found), "ms": round((t2 - t1) * 1000)},
    ]
    live = search is not None and evidence.data_kind(db_path) == "real"
    return found, trace, "live" if live else "replay"


def _args(req, when):
    return dict(start=when.hour * 60 + when.minute, limit=req["available_minutes"],
                radius=req["radius_m"], budget=req["budget_krw"])


def _scene(card, details):
    p, d = details[card["place_id"]]
    proof = {"source_ref": d["source_ref"], "checked_at": d["checked_at"]}
    return {
        "scene": card["scene"],
        "place_id": p.id,
        "label": d["label"],
        "category": d["category"],
        "source_url": d["source_url"],
        "plan_minutes": card["plan_minutes"],
        "timing_breakdown": {"outbound_min": p.outbound_min, "dwell_min": p.dwell_min,
                             "return_min": p.return_min, "buffer_min": BUFFER_MIN},
        "cost_krw": p.cost_krw,
        "cost_scope": d["cost_scope"],
        "reason_code": card["reason"],
        "evidence": [{"kind": kind, **proof} for kind in
                     ("hours", "cost", "route") + (("calm",) if card["scene"] == "mood" else ())],
    }


def _response(status, mode, scenes, trace, message_code):
    return {"request_id": str(uuid.uuid4()), "status": status, "data_mode": mode, "scenes": scenes,
            "tool_trace": trace, "message_code": message_code, "change_reason": None}


def _run(db_path, req, when, search, exclude=()):
    found, trace, mode = _gather(db_path, req, when, search)
    cards = recommend([p for p, _ in found if p.id not in exclude], **_args(req, when))
    details = {p.id: (p, d) for p, d in found}
    scenes = [_scene(c, details) for c in cards]
    ok = bool(scenes)
    return _response("ok" if ok else "empty", mode, scenes, trace, None if ok else "NO_PLAN_IN_CONDITIONS"), found


def _unavailable():
    return _response("unavailable", "replay", [], [], "PROVIDER_ERROR")


def discover(db_path, request, when=None, search=None):
    req, when = validate(request), when or datetime.now(KST)
    try:
        return _run(db_path, req, when, search)[0]
    except evidence.EvidenceUnavailable:
        return _unavailable()


def replan(db_path, request, when=None, search=None):
    """상황이 바뀌었을 때 다시 추천한다. 바뀐 조건만 덮어쓰고 나머지는 이전 요청 그대로 둔다.

    changes: available_minutes, budget_krw, radius_m, mood 중 바뀐 것만
    exclude_place_ids: 닫혔거나 못 가게 된 곳
    selected_place_id: 사용자가 고르고 있던 곳. 유지됐는지, 왜 빠졌는지 설명할 때 쓴다.
    """
    fields = {"previous", "changes", "exclude_place_ids", "selected_place_id"}
    if not isinstance(request, dict) or set(request) != fields:
        raise InvalidRequest(f"요청 필드는 {', '.join(sorted(fields))} 이어야 해요")
    changes, exclude, old = request["changes"], request["exclude_place_ids"], request["selected_place_id"]
    if not isinstance(changes, dict) or not set(changes) <= CHANGEABLE:
        raise InvalidRequest(f"바꿀 수 있는 조건은 {', '.join(sorted(CHANGEABLE))} 이에요")
    if not isinstance(exclude, list) or len(exclude) > 50 or not all(isinstance(x, str) for x in exclude):
        raise InvalidRequest("exclude_place_ids는 장소 ID 목록이어야 해요")
    if old is not None and not isinstance(old, str):
        raise InvalidRequest("selected_place_id는 장소 ID 또는 null이어야 해요")
    before = validate(request["previous"])
    after = validate({**before, **changes})
    when = when or datetime.now(KST)
    try:
        response, found = _run(db_path, after, when, search, exclude)
    except evidence.EvidenceUnavailable:
        return _unavailable()

    new_ids = [s["place_id"] for s in response["scenes"]]
    old_place = next((p for p, _ in found if p.id == old), None)
    dropped_by = None
    if old in new_ids:
        code = "PLACE_KEPT"
    else:
        if old in exclude:
            dropped_by = "EXCLUDED"
        elif old_place is not None:
            dropped_by = judge(old_place, **_args(after, when))[1] or "NOT_TOP_CHOICE"
        code = "PLACE_CHANGED" if new_ids else "NO_ALTERNATIVE"
    changed = sorted(k for k in CHANGEABLE if before[k] != after[k])
    response["change_reason"] = {
        "code": code,
        "changed_fields": changed,
        "kept_fields": [k for k in REQUEST_FIELDS if k not in changed],
        "excluded_place_ids": exclude,
        "previous_place_id": old,
        "dropped_by": dropped_by,
    }
    return response


def explain(db_path, request, when, search=None):
    """개발용: 모든 후보의 통과/탈락 사유. [(이름, 총 분, 사유)]"""
    req = validate(request)
    found, _, _ = _gather(db_path, req, when, search)
    return [(d["label"], *judge(p, **_args(req, when))) for p, d in found]
