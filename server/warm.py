"""주요 역 주변 가게를 미리 받아 data/warm에 저장한다. 공공데이터 서버가 느리거나 멈춰도 이 동네들은 바로 답한다.

python3 warm.py               아래 목록에서 아직 없는 곳만 받기
python3 warm.py 37.55 126.97  원하는 곳(위도 경도) 하나 받기
"""
import sys
import time

import public_places as pp

SPOTS = {
    "용산역": (37.5299, 126.9648), "서울역": (37.5547, 126.9707), "성수역": (37.5446, 127.0559), "홍대입구역": (37.5572, 126.9245),
    "강남역": (37.4979, 127.0276), "서울대입구역": (37.4812, 126.9527), "신촌역": (37.5552, 126.9369), "종각역": (37.5702, 126.9831),
    "을지로3가역": (37.5663, 126.9910), "잠실역": (37.5133, 127.1001), "여의도역": (37.5216, 126.9243), "수서역": (37.4874, 127.1019),
    "청량리역": (37.5803, 127.0473), "건대입구역": (37.5404, 127.0692), "이태원역": (37.5345, 126.9943), "수원역": (37.2660, 127.0001),
    "안성시청": (37.0080, 127.2797), "평택역": (36.9907, 127.0850), "인천역": (37.4764, 126.6169), "대전역": (36.3324, 127.4344),
    "동대구역": (35.8797, 128.6286), "부산역": (35.1152, 129.0422), "서면역": (35.1578, 129.0592), "광주송정역": (35.1378, 126.7913),
    "전주역": (35.8498, 127.1617), "강릉역": (37.7645, 128.8990), "경주역": (35.7984, 129.1390), "여수엑스포역": (34.7535, 127.7487),
    "제주시청": (33.4996, 126.5312), "천안아산역": (36.7945, 127.1044),
}


def cells(lat, lon):
    """정확한 지점이 조금 달라도 되도록 그 점과 약 250m 옆이 들어가는 칸"""
    return sorted({pp.cell_of(lat + dy, lon + dx) for dy in (0, -0.0022, 0.0022) for dx in (0, -0.0028, 0.0028)})


def main():
    pp.CELL_DIR = pp.WARM_DIR
    spots = {"지정한 곳": (float(sys.argv[1]), float(sys.argv[2]))} if len(sys.argv) == 3 else SPOTS
    wanted = [(name, pp.cell_of(*at)) for name, at in spots.items()]
    wanted += [(name, c) for name, at in spots.items() for c in cells(*at) if (name, c) not in wanted]
    for name, cell in wanted:
        if pp._cell_file(cell).is_file():
            continue
        started = time.time()
        try:
            print(f"{name}: {len(pp._refresh(cell, pp._open, time.time))}곳 {time.time() - started:.0f}초", flush=True)
        except pp.PlacesError as e:
            print(f"{name}: 실패 [{e.code}] {e}", flush=True)
            if e.code in ("QUOTA_EXCEEDED", "KEY_REJECTED", "NO_KEY"):
                break


if __name__ == "__main__":
    main()
