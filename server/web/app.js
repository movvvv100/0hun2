"use strict"
const $ = (id) => document.getElementById(id)
const KINDS = { any: "아무거나", work: "작업", meal: "식사", coffee: "카페", see: "구경" }
const WHAT = { any: "들를 만한 곳", work: "작업할 만한 곳", meal: "식사할 곳", coffee: "카페", see: "구경할 곳" }
const TITLES = { study: "스터디카페", library: "도서관", cafe: "카페", bakery: "빵·디저트", restaurant: "식당", culture: "전시·공연", park: "공원", market: "시장", book: "서점" }
const TOOLS = { search_places: "가게 검색", check_weather: "날씨 확인", verify_places: "카카오맵에 있는지 확인", plan_course: "코스 계산" }
const TIMES = [0, 20, 30, 45, 60, 90, 120, 180]
const STEPS = [[0, 200], [1200, 500], [2500, 1000]]
const PAGE = 8           // 처음에 보여 주는 개수. "더 보기"로 늘린다
const wide = matchMedia("(min-width: 960px)")
const still = matchMedia("(prefers-reduced-motion: reduce)")

/* 브라우저 저장소를 못 쓰는 환경에서도 화면은 그대로 동작한다. */
const store = {
  get(k, d) { try { return JSON.parse(localStorage.getItem(k)) ?? d } catch { return d } },
  set(k, v) { try { v === null ? localStorage.removeItem(k) : localStorage.setItem(k, JSON.stringify(v)) } catch { /* 저장하지 못해도 된다 */ } },
}
let prefs = store.get("prefs", { pace: 67, buffer: 7 })
let saved = store.get("saved", [])
let recent = store.get("recent", [])
const blank = () => ({ kind: "any", min_minutes: null, max_minutes: null, budget_krw: null, quiet: false, excludes_cafe: false, radius_m: 1000, keywords: [], exclude_place_ids: [], pace: prefs.pace, buffer_min: prefs.buffer })

let origin = store.get("origin", { name: "용산역", lat: 37.5299, lon: 126.9648 })
let cond = blank()
let sky = null, places = [], total = 0, reply = null, courses = null, showing = false, thinking = false
let limit = PAGE, sort = "best"
let notice = "", timeSetAt = Date.now(), turn = 0
let visit = store.get("visit", null)
if (visit && Date.now() > (visit.returnBy ?? visit.startedAt + 11 * 3600e3) + 3600e3) visit = null

const ORDER = { best: () => 0, near: (a, b) => a.distance_m - b.distance_m, stay: (a, b) => (b.stay_min ?? 0) - (a.stay_min ?? 0) || a.distance_m - b.distance_m }

/* ---------- 도구 ---------- */
function el(tag, props = {}, ...kids) {
  const node = document.createElement(tag)
  for (const [k, v] of Object.entries(props)) k in node ? (node[k] = v) : node.setAttribute(k, v)
  node.append(...kids.filter((x) => x !== null && x !== undefined && x !== false))
  return node
}
const length = (m) => (m < 60 ? `${m}분` : m % 60 ? `${Math.floor(m / 60)}시간 ${m % 60}분` : `${m / 60}시간`)
const clock = (t) => new Date(t).toLocaleTimeString("ko-KR", { hour: "numeric", minute: "2-digit" })
const mapTo = (name, lat, lon) => `https://map.kakao.com/link/to/${encodeURIComponent(name.replaceAll(",", " "))},${lat},${lon}`
const mapInfo = (p) => p.map_url || `https://map.naver.com/p/search/${encodeURIComponent([...(p.address || "").split(" ").slice(0, 2), p.name].join(" ").trim())}`
const link = (text, href, cls) => el("a", { href, className: cls, target: "_blank", rel: "noreferrer" }, text)

async function call(path, body) {
  const options = { signal: AbortSignal.timeout(32000) }
  if (body) Object.assign(options, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })
  try {
    const r = await fetch(path, options)
    const data = await r.json()
    return r.ok ? data : { ...data, failed: true }
  } catch {
    return { failed: true, message_code: "OFFLINE" }
  }
}
const WHY = {
  NO_AI_KEY: "서버에 AI 키가 아직 없어서 정해진 규칙으로 찾았어요.", AI_QUOTA: "AI 사용 한도를 넘어서 정해진 규칙으로 찾았어요.", AI_TIMEOUT: "AI 답이 늦어서 정해진 규칙으로 찾았어요.",
  TOO_MANY_REQUESTS: "지금은 요청이 많아요. 1분 뒤에 다시 해 주세요.", OFFLINE: "서버에 연결하지 못했어요. 인터넷을 확인하고 다시 눌러 주세요.",
  STILL_LOADING: "이 동네 가게 목록을 받는 중이에요. 준비되면 저절로 더해져요.", PROVIDER_ERROR: "공공데이터 서버가 응답하지 않아요. 공원·전시·시장만 보여드려요.",
  NO_KEY: "서버에 가게 검색 키가 없어요. 공원·전시·시장만 보여드려요.",
}
const explain = (code) => WHY[code] ?? "AI에게 물어보지 못해서 정해진 규칙으로 찾았어요."

/* ---------- 찾기 ---------- */
/** text가 있으면 문장을 읽고, 없으면 지금 조건 그대로 찾는다. */
async function find(text = "") {
  const me = ++turn
  const asked = { ...cond, max_minutes: timeLeft() }
  if (asked.min_minutes && asked.max_minutes && asked.min_minutes >= asked.max_minutes) asked.min_minutes = null
  const shown = [...(reply?.picks ?? []), ...near()].slice(0, 30).map((p) => ({ id: p.id, name: p.name }))
  const base = { lat: origin.lat, lon: origin.lon, conditions: asked, shown: showing ? shown : [] }
  reply = null
  thinking = Boolean(text)
  notice = ""
  draw()
  const ai = text ? call("/v1/agent", { ...base, text }) : null
  const plain = await call("/v1/find", { ...base, text: text || "조건 그대로", locked: !text })
  if (me !== turn) return
  if (plain.failed) {
    notice = plain.message_code ? explain(plain.message_code) : ""
    places = []
  } else {
    take(plain)
    if (plain.message_code) notice = explain(plain.message_code)
    else if (text && !plain.understood) notice = "문장에서 시간이나 목적을 찾지 못했어요. 위에서 골라 주세요."
    if (plain.message_code === "STILL_LOADING") poll(me, 0)
  }
  draw()
  if (!ai) return
  const answer = await ai
  if (me !== turn) return
  thinking = false
  if (answer.failed) {
    if (!plain.failed && !plain.message_code) notice = explain(answer.message_code)
    return draw()
  }
  // AI가 더 정확히 읽었으므로 그 조건으로 목록도 다시 맞춘다.
  const again = await call("/v1/find", { ...base, text: "조건 그대로", conditions: answer.conditions, locked: true })
  if (me !== turn) return
  notice = answer.fallback && again.places?.length && !answer.picks.length && !answer.course ? (answer.understood ? "지금 갈 만한 곳을 자신 있게 고르지 못했어요. 영업 확인을 하고 골라 주세요." : "문장에서 시간이나 목적을 찾지 못했어요. 위에서 골라 주세요.") : ""
  if (!again.failed) take(again)
  reply = answer
  draw()
}

function take(answer) {
  if (answer.conditions.max_minutes !== cond.max_minutes) timeSetAt = Date.now()
  if (answer.conditions.kind !== cond.kind) limit = PAGE
  if (!answer.conditions.max_minutes && sort === "stay") sort = "best"
  cond = answer.conditions
  places = answer.places
  total = answer.total
  sky = answer.weather ?? sky
}

/** 서버가 뒤에서 받고 있는 가게 목록을 몇 번 더 물어본다. */
function poll(me, tries) {
  setTimeout(async () => {
    if (me !== turn) return
    const r = await call("/v1/find", { lat: origin.lat, lon: origin.lon, conditions: cond, text: "조건 그대로", locked: true })
    if (me !== turn) return
    if (!r.failed && !r.message_code) { take(r); notice = ""; return draw() }
    if (tries < 8 && r.message_code === "STILL_LOADING") return poll(me, tries + 1)
    notice = explain("PROVIDER_ERROR")
    draw()
  }, 6000)
}

/** 말한 시간에서 지나간 시간을 뺀다. */
function timeLeft() {
  if (!cond.max_minutes) return null
  const passed = Math.floor((Date.now() - timeSetAt) / 60000)
  return passed < 3 ? cond.max_minutes : Math.max(10, cond.max_minutes - passed)
}
const near = () => places.filter((p) => p.distance_m <= cond.radius_m && !cond.exclude_place_ids.includes(p.id))

async function findCourse() {
  const me = ++turn
  reply = null
  thinking = false
  courses = "loading"
  notice = ""
  open()
  const q = new URLSearchParams({ lat: origin.lat, lon: origin.lon, first: "meal", second: cond.kind === "see" ? "see" : "coffee", pace: prefs.pace, buffer_min: prefs.buffer })
  const left = timeLeft()
  if (left) q.set("max_minutes", left)
  if (cond.keywords.length && cond.kind === "meal") q.set("menu", cond.keywords.join(","))
  if (cond.exclude_place_ids.length) q.set("exclude", cond.exclude_place_ids.slice(-60).join(","))
  const r = await call(`/v1/course?${q}`)
  if (me !== turn) return
  courses = r.failed ? null : r.courses
  notice = r.failed ? explain(r.message_code) : r.courses.length ? "" : `${left ? length(left) + " 안에 " : ""}두 곳을 다녀올 코스를 만들지 못했어요. 시간을 늘려 보세요.`
  draw()
}

/* ---------- 화면 ---------- */
function open() {
  if (showing) return draw()
  showing = true
  draw()
  $("title").focus({ preventScroll: true })
  if (!wide.matches) $("results").scrollIntoView({ behavior: still.matches ? "auto" : "smooth", block: "start" })
}

function draw() {
  $("originName").textContent = origin.name
  $("time").value = String(cond.max_minutes ?? 0)
  if ($("time").value !== String(cond.max_minutes ?? 0)) {
    const label = cond.min_minutes ? `${length(cond.min_minutes)}~${length(cond.max_minutes)}` : length(cond.max_minutes)
    $("time").querySelector("[data-own]")?.remove()
    $("time").append(el("option", { value: String(cond.max_minutes), selected: true, "data-own": "" }, label))
  }
  $("kind").value = cond.kind
  $("quiet").setAttribute("aria-pressed", cond.quiet)
  $("keywords").hidden = !cond.keywords.length
  if (cond.keywords.length) $("keywords").replaceChildren(`'${cond.keywords[0]}' 찾는 중`, el("button", { type: "button", onclick: () => { cond.keywords = []; find() } }, "지우기"))
  $("examples").hidden = showing || Boolean(visit)
  $("askLabel").textContent = showing || visit ? "상황이 바뀌었나요?" : "지금 어떤 상황이에요?"
  $("text").placeholder = showing || visit ? "예: 30분밖에 안 남았어" : "예: 30분 안에 밥 먹고 싶어"
  const listed = showing || wide.matches
  $("collect").hidden = $("count").hidden = (showing || Boolean(visit)) && !wide.matches
  $("results").hidden = !listed
  $("back").hidden = !showing || wide.matches
  $("notice").hidden = !notice
  $("notice").textContent = notice
  const list = near().sort(ORDER[sort]), hasCourse = Array.isArray(courses) && courses.length
  $("title").textContent = courses === "loading" ? "코스를 이어 보는 중이에요" : hasCourse ? "밥 먹고 카페까지" : `${WHAT[cond.kind]} ${list.length}곳`
  $("from").hidden = courses !== null || total <= list.length || !list.length
  $("from").textContent = `1km 안 ${total.toLocaleString("ko-KR")}곳 가운데 가깝고 목적에 맞는 곳만 골랐어요.${sky ? ` 지금 ${sky.temperature_c}°C, ${sky.sky}.` : ""}`
  drawPicks()
  $("courses").replaceChildren(...(hasCourse ? courses.map((c) => courseCard(c)) : []))
  const ids = new Set((reply?.picks ?? []).map((p) => p.id))
  const rest = list.filter((p) => !ids.has(p.id))
  const showList = courses === null
  $("list").replaceChildren(...(showList ? [
    ids.size && rest.length ? el("p", { className: "group" }, "그 외 모은 곳") : "",
    ...rest.slice(0, limit).map((p) => card(p)),
    !list.length && !thinking && !ids.size ? el("p", { className: "notice" }, "이 조건으로 찾은 곳이 없어요. 시간이나 목적을 바꿔 보세요. 조건을 마음대로 바꾸지는 않아요.") : "",
  ] : []))
  $("more").hidden = !showList || rest.length <= limit
  $("more").textContent = `${rest.length - limit}곳 더 보기`
  $("sort").hidden = !showList || list.length < 2
  $("sort").value = sort
  $("sort").querySelector("[value=stay]").disabled = !cond.max_minutes
  const out = cond.exclude_place_ids.length
  $("undo").hidden = !out
  $("undo").textContent = `뺀 곳 ${out}곳 · 하나 되돌리기`
  $("count").textContent = holding ? "" : places.length ? `1km 안에 ${total.toLocaleString("ko-KR")}곳이 있어요` : notice || "주변을 살펴보는 중이에요"
  drawVisit()
  repaint()
}

function drawPicks() {
  const box = []
  if (thinking) box.push(el("p", { className: "notice" }, "상황을 읽고 고르는 중이에요"))
  if (reply) {
    const picks = reply.picks.filter((p) => !cond.exclude_place_ids.includes(p.id)), steps = reply.tool_trace
    if (picks.length || reply.course || reply.model) box.push(el("section", { className: "best" },
      picks.length || reply.course ? el("p", { className: "besthead" }, reply.model ? "AI가 고른 곳" : "말한 상황에 맞는 곳", el("span", {}, (reply.weather ?? "").replace(" · ", ", "))) : null,
      ...picks.map((p) => card({ ...places.find((x) => x.id === p.id), ...p })),
      reply.course ? courseCard(reply.course) : null,
      el("details", {}, el("summary", {}, reply.model ? `AI가 도구를 ${steps.length}번 썼어요` : "AI 없이 찾은 방법"),
        el("ol", {}, ...steps.map((s) => el("li", {}, `${TOOLS[s.tool] ?? s.tool}, ${s.count}곳, ${(s.ms / 1000).toFixed(1)}초`, s.why ? el("br") : null, s.why || null))),
        el("p", {}, reply.model ? `모델: ${reply.model}` : `${explain(reply.fallback)}`))))
  }
  $("picks").replaceChildren(...box)
}

function hoursLine(p) {
  if (p.likely_closed) return el("p", { className: "warn" }, "이 시간엔 닫는 곳이 많아요. 영업 확인을 해 보세요.")
  if (!p.hours_today) return null
  return el("p", { className: p.open === false ? "warn" : "isopen" }, `${p.open === false ? "도착할 때 닫혀 있을 수 있어요" : "영업 중일 거예요"} (오늘 ${p.hours_today})`)
}

function card(p) {
  return el("article", { className: "place" },
    el("h3", {}, p.name),
    el("p", {}, el("b", {}, `걸어서 약 ${p.walk_min}분`), ` ${p.category || TITLES[p.kind]}`),
    hoursLine(p),
    p.stay_min ? el("p", { className: "stay" }, `최대 ${length(p.stay_min)} 머물 수 있어요`) : null,
    p.reasons?.length ? el("ul", { className: "why" }, ...p.reasons.map((r) => el("li", {}, r))) : null,
    p.on_map === "not_found" ? el("p", { className: "warn" }, "카카오맵에서 찾지 못했어요. 문을 닫았을 수 있어요.") : null,
    el("div", { className: "acts" },
      el("button", { type: "button", className: "go", onclick: () => go(p) }, "여기로 갈게요"),
      link("영업 확인", mapInfo(p), "plain"),
      el("button", { type: "button", className: "plain", onclick: () => toggleSaved(p), ariaPressed: String(isSaved(p)), ariaLabel: `${p.name} 저장` }, isSaved(p) ? "저장됨" : "저장"),
      el("button", { type: "button", className: "plain", onclick: () => share(p), ariaLabel: `${p.name} 보내기` }, "보내기"),
      el("button", { type: "button", className: "plain", onclick: () => exclude(p.id), ariaLabel: `${p.name} 빼기` }, "빼기")))
}

function courseCard(c) {
  return el("article", { className: "course" },
    el("p", { className: "total" }, `모두 ${length(c.total_min)}`),
    el("ol", { className: "stops" }, ...c.stops.map((s) => el("li", {}, el("b", {}, s.name),
      el("p", {}, `${s.category || TITLES[s.kind]}, 걸어서 약 ${s.walk_min}분`), el("p", { className: "stay" }, `${s.stay_min}분 머물기`), hoursLine(s),
      s.on_map === "not_found" ? el("p", { className: "warn" }, "카카오맵에서 찾지 못했어요.") : null)),
      el("li", { className: "end" }, el("b", {}, back(origin)), el("p", {}, `걸어서 약 ${c.back_min}분, 여유 ${prefs.buffer}분`))),
    el("div", { className: "acts" }, el("button", { type: "button", className: "go", onclick: () => goCourse(c) }, "이 코스로 갈게요")))
}
const back = (o) => (o.name === "현재 위치" ? "출발한 곳" : o.name)

let toasting = 0
function toast(text) {
  $("toast").textContent = text
  $("toast").hidden = false
  clearTimeout(toasting)
  toasting = setTimeout(() => ($("toast").hidden = true), 2600)
}
async function share(p) {
  const text = `${p.name} 어때? ${back(origin)}에서 걸어서 약 ${p.walk_min}분이래.`
  try {
    if (navigator.share) return await navigator.share({ text, url: mapInfo(p) })
    await navigator.clipboard.writeText(`${text}\n${mapInfo(p)}`)
    toast("복사했어요. 붙여 넣어 보내세요.")
  } catch (e) {
    if (e.name !== "AbortError") toast("이 브라우저에서는 보내지 못했어요.")
  }
}

const isSaved = (p) => saved.some((x) => x.id === p.id)
function toggleSaved(p) {
  const had = isSaved(p)
  const from = { name: origin.name, lat: origin.lat, lon: origin.lon }
  saved = had ? saved.filter((x) => x.id !== p.id) : [{ id: p.id, name: p.name, kind: p.kind, category: p.category, lat: p.lat, lon: p.lon, address: p.address, walk_min: p.walk_min, from }, ...saved].slice(0, 100)
  store.set("saved", saved)
  toast(had ? "저장한 곳에서 지웠어요" : "저장했어요")
  draw()
}
function drawSaved() {
  $("savedList").replaceChildren(...(saved.length ? saved.map((p) => el("article", { className: "place" },
    el("h3", {}, p.name), el("p", {}, `${p.category || TITLES[p.kind]}. ${p.from.name}에서 찾은 곳`),
    el("div", { className: "acts" }, link("길찾기", mapTo(p.name, p.lat, p.lon), "go"), link("영업 확인", mapInfo(p), "plain"),
      el("button", { type: "button", className: "plain", onclick: () => { toggleSaved(p); drawSaved() } }, "지우기")))) : [el("p", {}, "아직 없어요. 마음에 드는 곳에서 '저장'을 눌러 보세요.")]))
}

function exclude(id) {
  cond.exclude_place_ids = [...cond.exclude_place_ids.filter((x) => x !== id), id].slice(-100)
  draw()
}

/* ---------- 방문 ---------- */
const returnBy = () => (cond.max_minutes ? timeSetAt + cond.max_minutes * 60000 : null)
const spot = (p) => ({ id: p.id, name: p.name, lat: p.lat, lon: p.lon })

function go(p) {
  setVisit({ ...spot(p), walk: p.walk_min ?? 5, buffer: prefs.buffer, origin, startedAt: Date.now(), returnBy: returnBy(), leaveAt: null, next: null })
}
function goCourse(c) {
  const [a, b] = c.stops
  setVisit({ ...spot(a), walk: b.walk_min, buffer: prefs.buffer, origin, startedAt: Date.now(), returnBy: returnBy(), leaveAt: Date.now() + (a.walk_min + a.stay_min) * 60000, next: { ...spot(b), back: c.back_min } })
}
function setVisit(v) {
  visit = v
  store.set("visit", v)
  if (v) { showing = false; courses = null; scrollTo({ top: 0, behavior: still.matches ? "auto" : "smooth" }) }
  draw()
}
function again(closed) {
  const v = visit
  if (v.returnBy) { cond.max_minutes = Math.max(10, Math.floor((v.returnBy - Date.now()) / 60000)); cond.min_minutes = null; timeSetAt = Date.now() }
  if (closed) cond.exclude_place_ids = [...cond.exclude_place_ids, v.id].slice(-100)
  origin = v.origin
  setVisit(null)
  courses = null
  open()
  find()
}
function drawVisit() {
  $("visit").hidden = !visit
  if (!visit) { document.title = "LOCALMATE"; return }
  const v = visit, leave = v.leaveAt ?? (v.returnBy ? v.returnBy - (v.walk + (v.buffer ?? 7)) * 60000 : null)
  const left = leave === null ? null : Math.ceil((leave - Date.now()) / 60000)
  const head = left === null ? "편하게 있다 오세요" : left <= 0 ? "지금 나서야 해요" : `${clock(leave)}에 나서세요`
  $("visit").classList.toggle("late", left !== null && left <= 0)
  document.title = left === null ? "LOCALMATE" : left <= 0 ? "지금 나서야 해요" : `${length(left)} 뒤 출발`
  const to = v.next ?? { name: back(v.origin), lat: v.origin.lat, lon: v.origin.lon }
  const from = v.startedAt, whole = leave === null ? 0 : Math.max(1, leave - from)
  $("visit").replaceChildren(...[
    el("p", {}, v.name), el("h2", {}, head),
    el("p", {}, `${left > 0 ? `${length(left)} 남았어요. ` : ""}${to.name}까지 걸어서 약 ${v.walk}분`),
    left > 0 ? el("div", { className: "left", ariaHidden: "true" }, el("i", { style: `width:${Math.min(100, Math.max(2, 100 * (leave - Date.now()) / whole))}%` })) : null,
    !v.next && v.returnBy ? el("p", {}, `${clock(v.returnBy)}까지 돌아오면 돼요`) : null,
    el("div", { className: "acts" },
      link("가는 길", mapTo(v.name, v.lat, v.lon)),
      v.next ? el("button", { type: "button", onclick: () => setVisit({ ...v.next, walk: v.next.back, buffer: v.buffer, origin: v.origin, startedAt: Date.now(), returnBy: v.returnBy, leaveAt: null, next: null }) }, "다음 장소로") : link("돌아가는 길", mapTo(to.name, to.lat, to.lon)),
      el("button", { type: "button", className: "soft", onclick: () => again(true) }, "닫혔어요, 다시 찾기"),
      el("button", { type: "button", className: "soft", onclick: () => setVisit(null) }, "끝내기"))].filter(Boolean))
}
setInterval(() => visit && drawVisit(), 15000)

/* ---------- 꾹 눌러 모으기: 점 하나가 실제 장소 하나다 ---------- */
const canvas = $("radar"), pen = canvas.getContext("2d")
let holding = null, frame = 0
const reachOf = (ms) => STEPS.filter(([t]) => ms >= t).at(-1)[1]

function label(got = 0, reach = 0) {
  $("hold").classList.toggle("on", Boolean(holding))
  $("holdBig").textContent = holding ? `${got}곳` : "꾹"
  $("holdSmall").textContent = holding ? `${reach === 1000 ? "1km" : reach + "m"} 안` : "누를수록 넓게"
}

function paint() {
  frame = 0
  if (!canvas.clientWidth) return label()
  const size = canvas.clientWidth, height = canvas.clientHeight, dpr = Math.min(2, devicePixelRatio || 1)
  if (canvas.width !== Math.round(size * dpr) || canvas.height !== Math.round(height * dpr)) { canvas.width = Math.round(size * dpr); canvas.height = Math.round(height * dpr) }
  pen.setTransform(dpr, 0, 0, dpr, 0, 0)
  pen.clearRect(0, 0, size, height)
  const cx = size / 2, cy = height / 2, core = 84, max = Math.min(size, height) / 2 - 12
  const ring = (m) => core + (max - core) * Math.sqrt(m / 1000)
  const now = performance.now(), ms = holding ? now - holding.at : 0, reach = holding ? reachOf(ms) : 0
  for (const m of [200, 500, 1000]) {
    const on = m <= reach
    pen.beginPath(); pen.arc(cx, cy, ring(m), 0, 7)
    pen.strokeStyle = on ? "#4fd6c6" : "#23414a"; pen.lineWidth = on ? 2 : 1; pen.stroke()
    const label = m === 1000 ? "1km" : `${m}m`, y = cy - ring(m)
    pen.font = "12px system-ui"; pen.textAlign = "center"; pen.textBaseline = "middle"
    const w = pen.measureText(label).width + 16
    pen.fillStyle = "#07151b"; pen.fillRect(cx - w / 2, y - 9, w, 18)
    pen.fillStyle = on ? "#4fd6c6" : "#9db8ba"; pen.fillText(label, cx, y + 1)
  }
  let got = 0
  for (const p of places) {
    const east = (p.lon - origin.lon) * Math.cos(origin.lat * Math.PI / 180), north = p.lat - origin.lat
    let r = ring(Math.min(1000, p.distance_m)), a = Math.atan2(-north, east), taken = false
    if (holding && p.distance_m <= reach) {
      holding.took.has(p.id) || holding.took.set(p.id, now + holding.took.size % 12 * 45)
      const t = Math.min(1, Math.max(0, (now - holding.took.get(p.id)) / 700))
      if (t >= 1) { got++; continue }
      if (!still.matches) { r = r * (1 - t ** 2) + 40 * t ** 2; a += t * t * 1.6 }
      taken = true
    }
    pen.fillStyle = taken ? "#4fd6c6" : "#7f9da0"
    pen.beginPath(); pen.arc(cx + r * Math.cos(a), cy + r * Math.sin(a), 4, 0, 7); pen.fill()
  }
  label(got, reach)
  if (holding) frame = requestAnimationFrame(paint)
}
const repaint = () => { frame ||= requestAnimationFrame(paint) }

function press() { if (!holding) { holding = { at: performance.now(), took: new Map() }; $("count").textContent = ""; repaint() } }
function release(cancel) {
  if (!holding) return
  const ms = performance.now() - holding.at
  holding = null
  repaint()
  if (cancel) return draw()
  cond.radius_m = reachOf(ms)
  courses = null
  timeSetAt = Date.now()
  navigator.vibrate?.(18)
  open()
}
$("hold").addEventListener("pointerdown", (e) => { if (e.button === 0) { $("hold").setPointerCapture(e.pointerId); press() } })
$("hold").addEventListener("pointerup", (e) => {
  const b = $("hold").getBoundingClientRect(), x = e.clientX - b.left - b.width / 2, y = e.clientY - b.top - b.height / 2
  release(Math.hypot(x, y) > b.width)
})
$("hold").addEventListener("pointercancel", () => release(true))
$("hold").addEventListener("contextmenu", (e) => e.preventDefault())
$("hold").addEventListener("keydown", (e) => { if ([" ", "Enter"].includes(e.key)) { e.preventDefault(); if (!e.repeat) press() } })
$("hold").addEventListener("keyup", (e) => { if ([" ", "Enter"].includes(e.key)) release(false) })
$("hold").addEventListener("blur", () => release(true))
addEventListener("resize", repaint)

/* ---------- 입력 ---------- */
$("ask").addEventListener("submit", (e) => {
  e.preventDefault()
  const text = $("text").value.trim()
  if (!text) return
  $("text").value = ""
  $("text").blur()
  if (!showing) cond = { ...blank(), exclude_place_ids: cond.exclude_place_ids }
  courses = null
  open()
  find(text)
})
const refresh = () => { courses = null; reply = null; find().then(repaint) }
$("time").append(...TIMES.map((m) => el("option", { value: String(m) }, m ? length(m) : "상관없음")))
$("kind").append(...Object.entries(KINDS).map(([k, v]) => el("option", { value: k }, v)))
$("time").addEventListener("change", () => { cond.max_minutes = Number($("time").value) || null; cond.min_minutes = null; timeSetAt = Date.now(); Array.isArray(courses) ? findCourse() : refresh() })
$("kind").addEventListener("change", () => { cond.kind = $("kind").value; cond.keywords = []; refresh() })
$("quiet").addEventListener("click", () => { cond.quiet = !cond.quiet; refresh() })
$("course").addEventListener("click", findCourse)
$("change").addEventListener("click", () => { $("ask").scrollIntoView({ behavior: still.matches ? "auto" : "smooth", block: "center" }); $("text").focus({ preventScroll: true }) })
$("more").addEventListener("click", () => { limit += 12; draw() })
$("sort").addEventListener("change", () => { sort = $("sort").value; draw() })
$("openSaved").addEventListener("click", () => { drawSaved(); $("saved").showModal() })
$("openSettings").addEventListener("click", () => { $("pace").value = String(prefs.pace); $("buffer").value = String(prefs.buffer); $("settings").showModal() })
for (const id of ["pace", "buffer"]) $(id).addEventListener("change", () => {
  prefs = { pace: Number($("pace").value), buffer: Number($("buffer").value) }
  store.set("prefs", prefs)
  Object.assign(cond, { pace: prefs.pace, buffer_min: prefs.buffer })
  Array.isArray(courses) ? findCourse() : refresh()
})
$("forget").addEventListener("click", () => {
  if (!confirm("저장한 곳, 최근 출발점, 뺀 곳을 모두 지울까요? 되돌릴 수 없어요.")) return
  saved = []; recent = []; cond.exclude_place_ids = []
  store.set("saved", null); store.set("recent", null)
  toast("모두 지웠어요")
  refresh()
})
$("undo").addEventListener("click", () => { cond.exclude_place_ids = cond.exclude_place_ids.slice(0, -1); find() })
$("back").addEventListener("click", () => { showing = false; courses = null; reply = null; cond.radius_m = 1000; find().then(repaint); draw(); repaint() })

/* ---------- 출발점 ---------- */
function move(to) {
  origin = to
  if (to.name !== "현재 위치") { recent = [to, ...recent.filter((x) => x.name !== to.name)].slice(0, 5); store.set("recent", recent) }
  limit = PAGE
  store.set("origin", to.name === "현재 위치" ? null : to)
  $("places").close()
  showing = false
  courses = null
  reply = null
  places = []
  total = 0
  sky = null
  cond = { ...cond, radius_m: 1000, exclude_place_ids: [] }
  find().then(repaint)
  repaint()
}
const spotRow = (s, note) => el("li", {}, el("button", { type: "button", onclick: () => move({ name: s.name, lat: s.lat, lon: s.lon }) }, s.name, note ? el("small", {}, note) : null))
function showRecent() {
  $("spotMsg").textContent = ""
  $("recentLabel").hidden = !recent.length
  $("spots").replaceChildren(...recent.map((s) => spotRow(s)))
}
$("origin").addEventListener("click", () => { $("spot").value = ""; showRecent(); $("places").showModal(); $("spot").focus() })
let typing = 0
$("spot").addEventListener("input", () => {
  clearTimeout(typing)
  typing = setTimeout(async () => {
    const q = $("spot").value.trim()
    if (!q) return showRecent()
    const r = await call(`/v1/spots?q=${encodeURIComponent(q)}`)
    if (q !== $("spot").value.trim()) return
    const found = r.spots ?? []
    $("spotMsg").textContent = r.failed ? explain(r.message_code) : found.length ? "" : "찾지 못했어요. 가까운 역 이름으로 찾아보세요."
    $("recentLabel").hidden = true
    $("spots").replaceChildren(...found.map((s) => spotRow(s, `${s.region} 부근`)))
  }, 200)
})
$("spot").addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); $("spots").querySelector("button")?.click() } })
$("here").addEventListener("click", () => {
  if (!navigator.geolocation) return ($("spotMsg").textContent = "이 브라우저는 위치를 쓸 수 없어요.")
  $("spotMsg").textContent = "위치를 찾는 중이에요"
  navigator.geolocation.getCurrentPosition(
    (at) => move({ name: "현재 위치", lat: at.coords.latitude, lon: at.coords.longitude }),
    () => { $("spotMsg").textContent = "위치를 쓰지 못했어요. 위치 권한을 확인하거나 역 이름으로 찾아 주세요." }, { timeout: 10000, maximumAge: 60000 })
})

const soon = new Date(Date.now() + 2 * 3600e3).getHours() % 12 || 12
$("examples").append(...[`${soon}시 기차 전에 조용히 작업하기`, "30분 안에 국밥", "두 시간 동안 전시 구경"].map((t) =>
  el("button", { type: "button", onclick: () => { $("text").value = t; $("ask").requestSubmit() } }, t)))
wide.addEventListener("change", draw)

draw()
repaint()
find().then(repaint)
