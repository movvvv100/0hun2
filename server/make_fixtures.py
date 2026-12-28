"""앱이 읽을 샘플 JSON을 만든다. 응답 필드를 바꾸면 다시 실행하고 두 사람이 함께 확인한다."""
from __future__ import annotations

import json
import tempfile
from datetime import datetime
from pathlib import Path

import evidence
import service

HERE = Path(__file__).parent
FIXTURES = HERE.parent / "contracts" / "fixtures"
WHEN = datetime(2026, 12, 28, 14, 0, tzinfo=service.KST)
REQ = {"anchor_id": evidence.ANCHOR_ID, "radius_m": 1000, "available_minutes": 60, "budget_krw": 15000, "mood": "calm"}


def build():
    with tempfile.TemporaryDirectory() as tmp:
        db = Path(tmp) / "sample.db"
        evidence.import_csv(HERE / "data" / "evidence_sample.csv", db, "sample")
        def changed(changes, exclude=()):
            return {"previous": REQ, "changes": changes, "exclude_place_ids": list(exclude), "selected_place_id": "sample-02"}
        shorter, closed = changed({"available_minutes": 45}), changed({}, ["sample-02"])
        empty = {**REQ, "available_minutes": 20}
        out = {
            "discover_ok": (REQ, service.discover(db, REQ, WHEN)),
            "replan_ok": (shorter, service.replan(db, shorter, WHEN)),
            "replan_place_closed": (closed, service.replan(db, closed, WHEN)),
            "discover_empty": (empty, service.discover(db, empty, WHEN)),
            "discover_unavailable": (REQ, service.discover(Path(tmp) / "none.db", REQ, WHEN)),
        }
    for name, (_, response) in out.items():
        response["request_id"] = f"fixture-{name}"
        for step in response["tool_trace"]:
            step["ms"] = 0
    return {name: {"request": q, "response": r} for name, (q, r) in out.items()}


if __name__ == "__main__":
    FIXTURES.mkdir(parents=True, exist_ok=True)
    for name, body in build().items():
        (FIXTURES / f"{name}.json").write_text(json.dumps(body, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print("저장:", name)
