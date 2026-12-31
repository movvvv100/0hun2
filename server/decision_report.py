"""저장된 6개 역의 실제 조건 검사를 독립 HTML 성적표로 만든다.
기본은 규칙만 검사한다. --ollama는 설치된 로컬 모델을 확인한 뒤에만 호출한다.
"""
import argparse
from datetime import datetime
from html import escape
from pathlib import Path
import os

import check_time_integrity as integrity
import gemini
import local_ai
import public_places
import run_eval


def render(rows, coverage, ai_rows=None, ai_note="이번 실행에서는 AI를 호출하지 않았습니다."):
    def ratio(a, b):
        return f"{a:,}/{b:,} ({a / b:.1%})" if b else "측정 불가"

    def table(headers, records):
        h = "".join(f"<th scope='col'>{escape(str(v))}</th>" for v in headers)
        body = "".join("<tr>" + "".join(f"<td>{escape(str(v))}</td>" for v in line) + "</tr>"
                       for line in records)
        return f"<table><thead><tr>{h}</tr></thead><tbody>{body}</tbody></table>"

    def row_for(mode, entry):
        station, minimum, ok, ai, candidates = entry
        return (mode, station, minimum, "있음" if candidates else "없음", "일치" if ok else "불일치",
                "AI 직접" if ai else "규칙/대체")

    candidates = [row for row in (ai_rows or []) if row[-1]]
    direct = [row for row in candidates if row[-2]]
    rule_score = ratio(sum(row[2] for row in rows), len(rows))
    ai_success = ratio(len(direct), len(candidates)) if ai_rows is not None else "미측정"
    ai_fit = ratio(sum(row[2] for row in direct), len(direct)) if ai_rows is not None else "미측정"
    coverage_table = table(("조건", "시간표 확보", "미확인", "전체 후보", "확보 비율"),
                           ((name, known, count - known, count, ratio(known, count)) for name, known, count in coverage))
    case_table = table(("평가 방식", "출발역", "최소 체류(분)", "지도 후보", "최종 조건", "응답 방식"),
                       [row_for("규칙", row) for row in rows] + [row_for("AI 요청", row) for row in (ai_rows or [])])
    return f"""<!doctype html>
<html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>LOCALMATE · 추천 검증 성적표</title>
<style>
:root{{color-scheme:light;font-family:system-ui,sans-serif;background:#f0f5f3;color:#142d28}}
body{{margin:0 auto;max-width:1000px;padding:24px}} h1{{font-size:clamp(25px,4vw,35px);margin:0 0 12px}}
h2{{font-size:21px}} p{{line-height:1.6;color:#46615b}} .metrics{{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:12px}}
article,section{{background:white;padding:20px;border-radius:15px;border:1px solid #dce8e3}} section{{margin-top:16px;overflow-x:auto}}
strong{{display:block;margin-top:6px;font-size:clamp(20px,3vw,28px);color:#17694f}} table{{border-collapse:collapse;width:100%;font-size:14px}}
td,th{{padding:10px;text-align:left;border-bottom:1px solid #e2e8e5;white-space:nowrap}} th{{color:#315a4e}}
small{{color:#46615b}} @media(max-width:500px){{body{{padding:12px}} section,article{{padding:12px}}}}
</style></head><body><header><h1>추천 검증 성적표</h1>
<p>LOCALMATE · 저장된 6개 역 · 가정 시각 {escape(integrity.AT.isoformat())}<br>
생성 {escape(datetime.now().isoformat(timespec="seconds"))} (실행 환경 시각) · 비 없음 · 거리 기반 도보 추정</p></header>
<div class="metrics"><article><small>규칙 최종 조건 일치</small><strong>{rule_score}</strong></article>
<article><small>추천 가능 사례 AI 직접 응답</small><strong>{ai_success}</strong></article>
<article><small>AI 직접 응답 중 조건 일치</small><strong>{ai_fit}</strong></article></div>
<section><h2>영업시간표 확보 현황</h2>{coverage_table}
<p>6개 역의 조건별 합계입니다. 같은 장소가 다른 조건에 포함될 수 있으므로 행끼리 합산하지 않습니다.
시간표 확보는 실시간 영업 확인을 뜻하지 않습니다.</p></section>
<section><h2>개별 조건 검증</h2>{case_table}
<p>총 30분, 편도 5분, 최소 체류 15·20분의 회귀 검사입니다. 후보가 없는 사례는 올바른 빈 응답을 검사하며,
AI 직접 응답률에서는 제외합니다. 대체 응답은 직접 AI 성공으로 계산하지 않습니다.
자유로운 문장 이해율이나 실제 방문 성공률이 아닙니다.</p><p>{escape(ai_note)}</p></section>
</body></html>"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] / "build" / "decision-report.html")
    parser.add_argument("--ollama", action="store_true", help="설치된 로컬 AI 평가도 실행")
    opts = parser.parse_args()
    run_eval.only_saved_places()
    missing = [station for station in integrity.STATIONS if not public_places.is_saved(*run_eval.SPOTS[station])]
    if missing:
        parser.error("저장 자료 없음: " + ", ".join(missing))
    coverage = []
    for minutes, walk, kind in [(30, 5, "work"), (45, 10, "work"), (45, 10, "meal")]:
        frames = [integrity.reference_frame(station, 15, minutes, walk, kind) for station in integrity.STATIONS]
        name = f"{'작업' if kind == 'work' else '식사'} {minutes}분 / 편도 {walk}분 / 체류 15분"
        coverage.append((name, sum(f["hours_known_count"] for f in frames), sum(f["count"] for f in frames)))

    def evaluate(mode):
        return [(station, minimum, *integrity.evaluate(station, mode, minimum))
                for minimum in (20, 15) for station in integrity.STATIONS]

    rows = evaluate("fast")
    ai_rows, ai_note = None, "이번 실행에서는 AI를 호출하지 않았습니다."
    if opts.ollama:
        os.environ["AI_PROVIDER"] = "ollama"
        model = gemini.setting("OLLAMA_MODEL", local_ai.DEFAULT_MODEL)
        problem = integrity.check_ollama(model)
        if problem:
            ai_note = f"AI 미측정: {problem}"
        else:
            ai_rows = evaluate("ai")
            ai_note = f"로컬 모델 {model} · 실행 당시 측정 결과"
    opts.output.parent.mkdir(parents=True, exist_ok=True)
    opts.output.write_text(render(rows, coverage, ai_rows, ai_note), encoding="utf-8")
    print(f"성적표: {opts.output}")
    if opts.ollama and ai_rows is None:
        return 2
    failed_ai = ai_rows is not None and any(not row[2] or row[-1] and not row[-2] for row in ai_rows)
    return int(not all(row[2] for row in rows) or failed_ai)


if __name__ == "__main__":
    raise SystemExit(main())
