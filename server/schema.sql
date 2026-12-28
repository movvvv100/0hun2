-- 원본은 CSV이고 이 DB는 언제든 다시 만들 수 있다.
-- 카카오 로컬 API 응답(이름·주소·좌표·분류·거리)은 여기에 저장하지 않는다.
-- 저장하는 것: 장소 ID, URL, 팀이 직접 확인해 적은 값.
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

CREATE TABLE IF NOT EXISTS places (
    place_id     TEXT PRIMARY KEY,
    label        TEXT NOT NULL,      -- 팀이 직접 적은 표시 이름
    category     TEXT NOT NULL,      -- 팀이 직접 정한 분류
    source_url   TEXT,
    radial_m     INTEGER             -- 팀이 지도에서 잰 직선거리
);

CREATE TABLE IF NOT EXISTS evidence (
    place_id     TEXT PRIMARY KEY REFERENCES places(place_id),
    anchor_id    TEXT NOT NULL,
    cost_krw     INTEGER,
    cost_scope   TEXT,
    dwell_min    INTEGER,
    outbound_min INTEGER,
    return_min   INTEGER,
    walk_method  TEXT,
    calm_from    INTEGER,            -- 차분함을 직접 관찰한 시간대
    calm_to      INTEGER,
    source_ref   TEXT,
    checked_by   TEXT,
    checked_at   TEXT,
    valid_until  TEXT,
    memo         TEXT
);

-- 행이 없으면 미확인, opens_min이 NULL이면 휴무
CREATE TABLE IF NOT EXISTS hours (
    place_id     TEXT NOT NULL REFERENCES places(place_id),
    weekday      INTEGER NOT NULL,   -- 0=월 ... 6=일
    opens_min    INTEGER,
    closes_min   INTEGER
);

CREATE TABLE IF NOT EXISTS closed_dates (
    place_id     TEXT NOT NULL REFERENCES places(place_id),
    closed_on    TEXT NOT NULL
);
