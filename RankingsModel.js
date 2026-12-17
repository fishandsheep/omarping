.pragma library
.import "PlayerNamesZh.js" as ZhNames
.import "PlayerAvatars.js" as Avatars

// Official ITTF/WTT static ranking JSON feeds (fixed HTTPS endpoints, no API key).
var SINGLES_URL = "https://wtt-web-frontdoor-cthahjeqhbh6aqe3.a01.azurefd.net/ranking/SEN_SINGLES.json"
var DOUBLES_URL = "https://wtt-web-frontdoor-cthahjeqhbh6aqe3.a01.azurefd.net/ranking/SEN_DOUBLES.json"

var EVENTS = ["MS", "WS", "MD", "WD", "XD"]

// Strict safety & memory bounds for downloaded and persisted data.
var MAX_RESPONSE_BYTES = 1048576 // 1 MiB
var MAX_RAW_ITEMS = 1200
var MAX_TOP_N = 100
var MAX_NAME_LEN = 72
var MAX_COUNTRY_NAME_LEN = 48
var MAX_ID_LEN = 32
var MAX_QUERY_LEN = 64
var MAX_PINS = 40
var MAX_TOOLTIP_LEN = 120
var AUTO_REFRESH_INTERVAL_MS = 6 * 60 * 60 * 1000 // 6 hours
var MAX_AVATAR_BYTES = 655360 // 640 KiB
var MAX_CACHED_AVATARS = 120
var ARGV_CHUNK_CHARS = 32768 // <= 98 KiB UTF-8 per argv entry (under Linux 128 KiB MAX_ARG_STRLEN)
var WTT_PLAYER_PROFILE_PREFIX = "https://www.worldtabletennis.com/playerdetail?playerId="

function emptyDataset() {
  return {
    MS: [],
    WS: [],
    MD: [],
    WD: [],
    XD: [],
    rankingYear: 0,
    rankingWeek: 0,
    publishDateIso: "",
    fetchedAtMs: 0
  }
}

function hasAnyDatasetEntries(dataset) {
  if (!dataset || typeof dataset !== "object") return false
  for (var i = 0; i < EVENTS.length; i++) {
    var list = dataset[EVENTS[i]]
    if (Array.isArray(list) && list.length > 0) return true
  }
  return false
}

function emptyState() {
  return {
    selectedEvent: "MS",
    pinnedKeys: [],
    autoRefreshEnabled: false
  }
}

function isChineseLanguage(lang) {
  return String(lang || "").trim().toLowerCase().indexOf("zh") === 0
}

function localizeDisplayName(entry, isChinese) {
  if (!entry) return ""
  var fallback = sanitizeString(entry.displayName, MAX_NAME_LEN)
  if (!isChinese) return fallback

  var names = Array.isArray(entry.playerNames) && entry.playerNames.length > 0
    ? entry.playerNames
    : (fallback ? fallback.split(" / ") : [])
  var ids = Array.isArray(entry.playerIds) ? entry.playerIds : []
  if (names.length === 0) return fallback

  var mapped = []
  for (var i = 0; i < names.length; i++) {
    var enName = sanitizeString(names[i], MAX_NAME_LEN)
    var pid = i < ids.length ? sanitizeIdentifier(ids[i], MAX_ID_LEN) : ""
    var zh = ZhNames.lookupPlayerZh(pid, enName)
    mapped.push(zh || enName)
  }
  var joined = mapped.join(" / ")
  return sanitizeString(joined, MAX_NAME_LEN) || fallback
}

function localizeCountryName(entry, isChinese) {
  if (!entry) return ""
  if (isChinese) {
    var zh = ZhNames.lookupCountryZh(entry.countryCode)
    if (zh) return sanitizeString(zh, MAX_COUNTRY_NAME_LEN)
  }
  return sanitizeString(entry.countryName, MAX_COUNTRY_NAME_LEN)
}

function isValidEvent(code) {
  return EVENTS.indexOf(String(code || "")) !== -1
}

// Strip ASCII/C1 control chars, collapse whitespace, and cap length.
function sanitizeString(value, maxLen) {
  if (value === null || value === undefined) return ""
  var limit = maxLen > 0 ? maxLen : MAX_NAME_LEN
  var text = String(value)
    .replace(/[\x00-\x1F\x7F-\x9F]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  if (text.length > limit) text = text.slice(0, limit).trim()
  return text
}

// Neutralize HTML/XML/Qt rich-text markup characters before passing dynamic
// text to any Omarchy-owned tooltip or notification sink whose textFormat is
// outside the plugin's control.
function neutralizeMarkup(value, maxLen) {
  var cleaned = sanitizeString(value, maxLen || MAX_TOOLTIP_LEN)
  if (!cleaned) return ""
  return cleaned
    .replace(/</g, "\u2039")
    .replace(/>/g, "\u203A")
    .replace(/&/g, "\uFF06")
}

function sanitizeIdentifier(value, maxLen) {
  var cleaned = sanitizeString(value, maxLen || MAX_ID_LEN)
  if (!cleaned) return ""
  var safe = cleaned.replace(/[^A-Za-z0-9_-]/g, "")
  return safe.slice(0, maxLen || MAX_ID_LEN)
}

function sanitizeCountryCode(value) {
  var cleaned = sanitizeString(value, 8).toUpperCase().replace(/[^A-Z0-9-]/g, "")
  if (cleaned.length < 2 || cleaned.length > 5) return ""
  return cleaned
}

function parseBoundedInt(value, minVal, maxVal) {
  if (value === null || value === undefined || value === "") return null
  var s = String(value).trim()
  if (!/^-?\d+$/.test(s)) return null
  var n = parseInt(s, 10)
  if (!isFinite(n) || n < minVal || n > maxVal) return null
  return n
}

// Parse ITTF/WTT date formats ("MM/DD/YYYY 00:00:00" or "YYYY-MM-DD").
function parsePublishDateIso(value) {
  var s = sanitizeString(value, 32)
  if (!s) return ""

  var isoMatch = s.match(/^(\d{4})-(\d{2})-(\d{2})/)
  if (isoMatch) {
    var iy = parseInt(isoMatch[1], 10)
    var im = parseInt(isoMatch[2], 10)
    var id = parseInt(isoMatch[3], 10)
    if (iy >= 2000 && iy <= 2100 && im >= 1 && im <= 12 && id >= 1 && id <= 31)
      return isoMatch[1] + "-" + isoMatch[2] + "-" + isoMatch[3]
    return ""
  }

  var usMatch = s.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})/)
  if (usMatch) {
    var um = parseInt(usMatch[1], 10)
    var ud = parseInt(usMatch[2], 10)
    var uy = parseInt(usMatch[3], 10)
    if (uy >= 2000 && uy <= 2100 && um >= 1 && um <= 12 && ud >= 1 && ud <= 31) {
      var mm = (um < 10 ? "0" : "") + um
      var dd = (ud < 10 ? "0" : "") + ud
      return uy + "-" + mm + "-" + dd
    }
  }
  return ""
}

function parseIsoDateObject(isoString) {
  var m = String(isoString || "").match(/^(\d{4})-(\d{2})-(\d{2})$/)
  if (!m) return null
  var y = parseInt(m[1], 10)
  var mo = parseInt(m[2], 10)
  var d = parseInt(m[3], 10)
  return new Date(y, mo - 1, d)
}

function parseFetchedAtMs(value) {
  if (typeof value !== "number" || !isFinite(value)) return 0
  // Accept sane epoch ms between 2020-01-01 and 2100-01-01.
  if (value < 1577836800000 || value > 4102444800000) return 0
  return Math.floor(value)
}

// Compute positive-is-up movement:
//   +N => climbed N spots
//   -N => dropped N spots
//    0 => unchanged
// null => newly entered / no previous rank
function computeRankChange(currentRank, previousRank, rawDifference) {
  if (previousRank !== null && previousRank > 0) {
    var delta = previousRank - currentRank
    if (delta < -999) delta = -999
    if (delta > 999) delta = 999
    return delta
  }
  // WTT RankingDifference is (CurrentRank - PreviousRank), so negate it.
  var diff = parseBoundedInt(rawDifference, -999, 999)
  if (diff === null) return null
  return -diff
}

function validateJsonEnvelope(rawText) {
  if (typeof rawText !== "string" || rawText.length === 0)
    return { ok: false, error: "empty" }
  if (rawText.length > MAX_RESPONSE_BYTES)
    return { ok: false, error: "too_large" }
  var parsed
  try {
    parsed = JSON.parse(rawText)
  } catch (e) {
    return { ok: false, error: "invalid_json" }
  }
  if (!parsed || typeof parsed !== "object" || !Array.isArray(parsed.Result))
    return { ok: false, error: "invalid_schema" }
  if (parsed.StatusCode !== undefined && Number(parsed.StatusCode) !== 200)
    return { ok: false, error: "bad_status" }
  return { ok: true, result: parsed.Result }
}

function normalizeSinglesEntry(item) {
  if (!item || typeof item !== "object") return null
  var eventCode = sanitizeString(item.SubEventCode, 8)
  if (eventCode !== "MS" && eventCode !== "WS") return null

  var rank = parseBoundedInt(item.CurrentRank !== undefined ? item.CurrentRank : item.RankingPosition, 1, 5000)
  if (rank === null) return null

  var points = parseBoundedInt(item.RankingPointsYTD !== undefined ? item.RankingPointsYTD : item.Points, 0, 999999)
  if (points === null) points = 0

  var playerName = sanitizeString(item.PlayerName, MAX_NAME_LEN)
  if (!playerName) return null

  var ittfId = sanitizeIdentifier(item.IttfId, MAX_ID_LEN)
  var key = eventCode + ":" + (ittfId || ("r" + rank + "_" + sanitizeIdentifier(playerName, 16)))

  var countryCode = sanitizeCountryCode(item.AssociationCountryCode || item.CountryCode)
  var countryName = sanitizeString(item.AssociationCountryName || item.CountryName, MAX_COUNTRY_NAME_LEN)
  var previousRank = parseBoundedInt(item.PreviousRank, 1, 5000)
  var rankChange = computeRankChange(rank, previousRank, item.RankingDifference)

  var ageCategory = sanitizeString(item.AgeCategoryCode, 8).toUpperCase().replace(/[^A-Z0-9]/g, "")

  return {
    key: key,
    eventCode: eventCode,
    rank: rank,
    previousRank: previousRank,
    rankChange: rankChange,
    displayName: playerName,
    playerIds: ittfId ? [ittfId] : [],
    playerNames: [playerName],
    countryCode: countryCode,
    countryName: countryName,
    ageCategory: ageCategory || "SEN",
    points: points,
    isDoubles: false,
    rankingYear: parseBoundedInt(item.RankingYear, 2000, 2100) || 0,
    rankingWeek: parseBoundedInt(item.RankingWeek, 1, 53) || 0,
    publishDateIso: parsePublishDateIso(item.PublishDate)
  }
}

function normalizeDoublesEntry(item) {
  if (!item || typeof item !== "object") return null
  var eventCode = sanitizeString(item.SubEventCode, 8)
  if (eventCode !== "MD" && eventCode !== "WD" && eventCode !== "XD") return null

  var rank = parseBoundedInt(item.CurrentRank !== undefined ? item.CurrentRank : item.RankingPosition, 1, 5000)
  if (rank === null) return null

  var points = parseBoundedInt(item.Points !== undefined ? item.Points : item.RankingPointsYTD, 0, 999999)
  if (points === null) points = 0

  var p1 = sanitizeString(item.PlayerName1, Math.floor(MAX_NAME_LEN / 2))
  var p2 = sanitizeString(item.PlayerName1d, Math.floor(MAX_NAME_LEN / 2))
  if (!p1 && !p2) return null
  var displayName = p1 && p2 ? (p1 + " / " + p2) : (p1 || p2)
  if (displayName.length > MAX_NAME_LEN) displayName = displayName.slice(0, MAX_NAME_LEN).trim()

  var pairId = sanitizeIdentifier(item.PairId, MAX_ID_LEN)
  var id1 = sanitizeIdentifier(item.IttfId1, 16)
  var id2 = sanitizeIdentifier(item.IttfId1d, 16)
  var key = eventCode + ":" + (pairId || ((id1 || "p1") + "_" + (id2 || "p2")))

  var c1 = sanitizeCountryCode(item.AssociationCountryCode1 || item.CountryCode1)
  var c2 = sanitizeCountryCode(item.AssociationCountryCode1d || item.CountryCode1d)
  var countryCode = c1 && c2 ? (c1 === c2 ? c1 : (c1 + "/" + c2)) : (c1 || c2)

  var cn1 = sanitizeString(item.AssociationCountryName1 || item.CountryName1, MAX_COUNTRY_NAME_LEN)
  var cn2 = sanitizeString(item.AssociationCountryName1d || item.CountryName1d, MAX_COUNTRY_NAME_LEN)
  var countryName = cn1 && cn2 ? (cn1 === cn2 ? cn1 : (cn1 + " / " + cn2)) : (cn1 || cn2)
  if (countryName.length > MAX_COUNTRY_NAME_LEN) countryName = countryName.slice(0, MAX_COUNTRY_NAME_LEN).trim()

  var previousRank = parseBoundedInt(item.PreviousRank, 1, 5000)
  var rankChange = computeRankChange(rank, previousRank, item.RankingDifference)

  var pairPlayerIds = []
  var pairPlayerNames = []
  if (p1) {
    pairPlayerIds.push(id1)
    pairPlayerNames.push(p1)
  }
  if (p2) {
    pairPlayerIds.push(id2)
    pairPlayerNames.push(p2)
  }

  var ageCategory = sanitizeString(item.AgeCategoryCode, 8).toUpperCase().replace(/[^A-Z0-9]/g, "")

  return {
    key: key,
    eventCode: eventCode,
    rank: rank,
    previousRank: previousRank,
    rankChange: rankChange,
    displayName: displayName,
    playerIds: pairPlayerIds,
    playerNames: pairPlayerNames,
    countryCode: countryCode,
    countryName: countryName,
    ageCategory: ageCategory || "SEN",
    points: points,
    isDoubles: true,
    rankingYear: parseBoundedInt(item.RankingYear, 2000, 2100) || 0,
    rankingWeek: parseBoundedInt(item.RankingWeek, 1, 53) || 0,
    publishDateIso: parsePublishDateIso(item.PublishDate)
  }
}

function finalizeEventList(list) {
  list.sort(function(a, b) {
    if (a.rank !== b.rank) return a.rank - b.rank
    return b.points - a.points
  })
  return list.slice(0, MAX_TOP_N)
}

function parseSinglesResponse(rawText) {
  var env = validateJsonEnvelope(rawText)
  if (!env.ok) return { ok: false, error: env.error, MS: [], WS: [], meta: null }

  var ms = []
  var ws = []
  var meta = null
  var count = Math.min(env.result.length, MAX_RAW_ITEMS)

  for (var i = 0; i < count; i++) {
    var entry = normalizeSinglesEntry(env.result[i])
    if (!entry) continue
    if (!meta && entry.rankingYear > 0) {
      meta = {
        rankingYear: entry.rankingYear,
        rankingWeek: entry.rankingWeek,
        publishDateIso: entry.publishDateIso
      }
    }
    if (entry.eventCode === "MS") ms.push(entry)
    else if (entry.eventCode === "WS") ws.push(entry)
  }

  return {
    ok: true,
    error: "",
    MS: finalizeEventList(ms),
    WS: finalizeEventList(ws),
    meta: meta
  }
}

function parseDoublesResponse(rawText) {
  var env = validateJsonEnvelope(rawText)
  if (!env.ok) return { ok: false, error: env.error, MD: [], WD: [], XD: [], meta: null }

  var md = []
  var wd = []
  var xd = []
  var meta = null
  var count = Math.min(env.result.length, MAX_RAW_ITEMS)

  for (var i = 0; i < count; i++) {
    var entry = normalizeDoublesEntry(env.result[i])
    if (!entry) continue
    if (!meta && entry.rankingYear > 0) {
      meta = {
        rankingYear: entry.rankingYear,
        rankingWeek: entry.rankingWeek,
        publishDateIso: entry.publishDateIso
      }
    }
    if (entry.eventCode === "MD") md.push(entry)
    else if (entry.eventCode === "WD") wd.push(entry)
    else if (entry.eventCode === "XD") xd.push(entry)
  }

  return {
    ok: true,
    error: "",
    MD: finalizeEventList(md),
    WD: finalizeEventList(wd),
    XD: finalizeEventList(xd),
    meta: meta
  }
}

function mergeDatasets(baseDataset, singlesParsed, doublesParsed, nowMs) {
  var base = baseDataset || emptyDataset()
  var next = {
    MS: (singlesParsed && singlesParsed.ok && singlesParsed.MS.length > 0) ? singlesParsed.MS : (base.MS || []),
    WS: (singlesParsed && singlesParsed.ok && singlesParsed.WS.length > 0) ? singlesParsed.WS : (base.WS || []),
    MD: (doublesParsed && doublesParsed.ok && doublesParsed.MD.length > 0) ? doublesParsed.MD : (base.MD || []),
    WD: (doublesParsed && doublesParsed.ok && doublesParsed.WD.length > 0) ? doublesParsed.WD : (base.WD || []),
    XD: (doublesParsed && doublesParsed.ok && doublesParsed.XD.length > 0) ? doublesParsed.XD : (base.XD || []),
    rankingYear: base.rankingYear || 0,
    rankingWeek: base.rankingWeek || 0,
    publishDateIso: base.publishDateIso || "",
    fetchedAtMs: parseFetchedAtMs(nowMs) || base.fetchedAtMs || 0
  }

  var meta = (singlesParsed && singlesParsed.meta) || (doublesParsed && doublesParsed.meta)
  if (meta) {
    if (meta.rankingYear) next.rankingYear = meta.rankingYear
    if (meta.rankingWeek) next.rankingWeek = meta.rankingWeek
    if (meta.publishDateIso) next.publishDateIso = meta.publishDateIso
  }
  return next
}

// Validate & re-sanitize a persisted cache file read from disk.
function parseCacheFile(rawText) {
  if (typeof rawText !== "string" || rawText.length === 0 || rawText.length > MAX_RESPONSE_BYTES)
    return null
  var parsed
  try {
    parsed = JSON.parse(rawText)
  } catch (e) {
    return null
  }
  if (!parsed || typeof parsed !== "object") return null

  var out = emptyDataset()
  out.rankingYear = parseBoundedInt(parsed.rankingYear, 2000, 2100) || 0
  out.rankingWeek = parseBoundedInt(parsed.rankingWeek, 1, 53) || 0
  out.publishDateIso = parsePublishDateIso(parsed.publishDateIso)
  out.fetchedAtMs = parseFetchedAtMs(parsed.fetchedAtMs)

  var anyEntries = false
  for (var eIdx = 0; eIdx < EVENTS.length; eIdx++) {
    var ev = EVENTS[eIdx]
    var arr = Array.isArray(parsed[ev]) ? parsed[ev] : []
    var cleanList = []
    var cap = Math.min(arr.length, MAX_TOP_N)
    for (var i = 0; i < cap; i++) {
      var r = arr[i]
      if (!r || typeof r !== "object") continue
      var rank = parseBoundedInt(r.rank, 1, 5000)
      var name = sanitizeString(r.displayName, MAX_NAME_LEN)
      var key = sanitizeString(r.key, MAX_ID_LEN + 8).replace(/[^A-Za-z0-9:_-]/g, "")
      if (rank === null || !name || !key) continue
      var prev = parseBoundedInt(r.previousRank, 1, 5000)
      var change = parseBoundedInt(r.rankChange, -999, 999)
      var pts = parseBoundedInt(r.points, 0, 999999)
      var rawIds = Array.isArray(r.playerIds) ? r.playerIds.slice(0, 2) : []
      var cleanIds = []
      for (var ii = 0; ii < rawIds.length; ii++) cleanIds.push(sanitizeIdentifier(rawIds[ii], MAX_ID_LEN))

      var rawNames = Array.isArray(r.playerNames) ? r.playerNames.slice(0, 2) : []
      var cleanNames = []
      for (var ni = 0; ni < rawNames.length; ni++) {
        var cn = sanitizeString(rawNames[ni], MAX_NAME_LEN)
        if (cn) cleanNames.push(cn)
      }

      var ageCat = sanitizeString(r.ageCategory, 8).toUpperCase().replace(/[^A-Z0-9]/g, "")

      cleanList.push({
        key: key,
        eventCode: ev,
        rank: rank,
        previousRank: prev,
        rankChange: change,
        displayName: name,
        playerIds: cleanIds,
        playerNames: cleanNames,
        countryCode: sanitizeString(r.countryCode, 11).toUpperCase().replace(/[^A-Z0-9/-]/g, ""),
        countryName: sanitizeString(r.countryName, MAX_COUNTRY_NAME_LEN),
        ageCategory: ageCat || "SEN",
        points: pts === null ? 0 : pts,
        isDoubles: ev === "MD" || ev === "WD" || ev === "XD",
        rankingYear: out.rankingYear,
        rankingWeek: out.rankingWeek,
        publishDateIso: out.publishDateIso
      })
    }
    out[ev] = finalizeEventList(cleanList)
    if (out[ev].length > 0) anyEntries = true
  }

  return anyEntries ? out : null
}

function serializeCache(dataset) {
  var d = dataset || emptyDataset()
  var out = {
    rankingYear: d.rankingYear || 0,
    rankingWeek: d.rankingWeek || 0,
    publishDateIso: d.publishDateIso || "",
    fetchedAtMs: d.fetchedAtMs || 0
  }
  for (var i = 0; i < EVENTS.length; i++) {
    var ev = EVENTS[i]
    out[ev] = Array.isArray(d[ev]) ? d[ev].slice(0, MAX_TOP_N) : []
  }
  return JSON.stringify(out)
}

// Split a serialized JSON string into UTF-8-safe argv chunks so large payloads
// (e.g. Top-100 cache > 128 KiB) never exceed Linux MAX_ARG_STRLEN (E2BIG).
function splitPayloadForArgv(payload, maxChars) {
  var text = String(payload || "")
  var limit = maxChars > 0 ? maxChars : ARGV_CHUNK_CHARS
  if (text.length <= limit) return [text]
  var chunks = []
  var i = 0
  while (i < text.length) {
    var end = Math.min(text.length, i + limit)
    // Avoid splitting a UTF-16 surrogate pair across chunks.
    if (end < text.length) {
      var code = text.charCodeAt(end - 1)
      if (code >= 0xD800 && code <= 0xDBFF) end--
    }
    if (end <= i) end = Math.min(text.length, i + limit)
    chunks.push(text.slice(i, end))
    i = end
  }
  return chunks
}

function parseStateFile(rawText) {
  var fallback = emptyState()
  if (typeof rawText !== "string" || rawText.length === 0 || rawText.length > 65536)
    return fallback
  var parsed
  try {
    parsed = JSON.parse(rawText)
  } catch (e) {
    return fallback
  }
  if (!parsed || typeof parsed !== "object") return fallback

  var selectedEvent = isValidEvent(parsed.selectedEvent) ? String(parsed.selectedEvent) : "MS"
  var pinnedKeys = []
  if (Array.isArray(parsed.pinnedKeys)) {
    var seen = Object.create(null)
    for (var i = 0; i < parsed.pinnedKeys.length && pinnedKeys.length < MAX_PINS; i++) {
      var k = sanitizeString(parsed.pinnedKeys[i], MAX_ID_LEN + 8).replace(/[^A-Za-z0-9:_-]/g, "")
      if (k && !seen[k]) {
        seen[k] = true
        pinnedKeys.push(k)
      }
    }
  }
  return {
    selectedEvent: selectedEvent,
    pinnedKeys: pinnedKeys,
    autoRefreshEnabled: parsed.autoRefreshEnabled === true
  }
}

function serializeState(stateObj) {
  var s = stateObj || emptyState()
  var clean = {
    selectedEvent: isValidEvent(s.selectedEvent) ? s.selectedEvent : "MS",
    pinnedKeys: Array.isArray(s.pinnedKeys) ? s.pinnedKeys.slice(0, MAX_PINS) : [],
    autoRefreshEnabled: s.autoRefreshEnabled === true
  }
  return JSON.stringify(clean)
}

function togglePinKey(pinnedKeys, key) {
  var safeKey = sanitizeString(key, MAX_ID_LEN + 8).replace(/[^A-Za-z0-9:_-]/g, "")
  var list = Array.isArray(pinnedKeys) ? pinnedKeys.slice(0, MAX_PINS) : []
  if (!safeKey) return list
  var idx = list.indexOf(safeKey)
  if (idx !== -1) {
    list.splice(idx, 1)
    return list
  }
  if (list.length >= MAX_PINS) return list
  list.push(safeKey)
  return list
}

function buildPinnedMap(pinnedKeys) {
  var map = Object.create(null)
  if (!Array.isArray(pinnedKeys)) return map
  for (var i = 0; i < pinnedKeys.length && i < MAX_PINS; i++) {
    var k = String(pinnedKeys[i] || "")
    if (k) map[k] = true
  }
  return map
}

function countPinnedInEntries(entries, pinnedMap) {
  if (!Array.isArray(entries) || !pinnedMap) return 0
  var n = 0
  for (var i = 0; i < entries.length; i++) {
    if (pinnedMap[entries[i].key]) n++
  }
  return n
}

function countAllPinned(dataset, pinnedMap) {
  if (!dataset || !pinnedMap) return 0
  var total = 0
  for (var i = 0; i < EVENTS.length; i++) {
    total += countPinnedInEntries(dataset[EVENTS[i]] || [], pinnedMap)
  }
  return total
}

function entryPlayerIds(entry) {
  if (!entry) return []
  if (Array.isArray(entry.playerIds) && entry.playerIds.length > 0) return entry.playerIds
  // Legacy singles key fallback: "MS:121558"
  var k = String(entry.key || "")
  var colon = k.indexOf(":")
  if (colon !== -1 && !entry.isDoubles) {
    var maybeId = k.slice(colon + 1)
    if (/^\d{1,12}$/.test(maybeId)) return [maybeId]
  }
  return []
}

function entryPlayerNames(entry) {
  if (!entry) return []
  if (Array.isArray(entry.playerNames) && entry.playerNames.length > 0) return entry.playerNames
  var base = sanitizeString(entry.englishName || entry.displayName, MAX_NAME_LEN)
  return base ? base.split(" / ") : []
}

function englishWordInitials(name) {
  var parts = String(name || "").trim().split(/[\s-]+/)
  var out = ""
  for (var i = 0; i < parts.length; i++) {
    var ch = parts[i].charAt(0)
    if (ch && /[A-Za-z]/.test(ch)) out += ch.toLowerCase()
  }
  return out
}

function entrySearchPinyin(entry) {
  var tokens = []
  var ids = entryPlayerIds(entry)
  var names = entryPlayerNames(entry)
  var count = Math.max(ids.length, names.length)
  for (var i = 0; i < count; i++) {
    var pid = i < ids.length ? ids[i] : ""
    var pname = i < names.length ? names[i] : ""
    var p = ZhNames.lookupPinyin(pid, pname)
    if (p) tokens.push(p)
    var wi = englishWordInitials(pname)
    if (wi) tokens.push(wi)
  }
  return tokens.join(" ")
}

function matchesSearchQuery(entry, query, rankQuery, zhName, zhCountry) {
  if (!query) return true
  var hayEn = String(entry.displayName || "").toLowerCase()
  var hayZh = String(zhName || "").toLowerCase()
  var hayCode = String(entry.countryCode || "").toLowerCase()
  var hayCountryEn = String(entry.countryName || "").toLowerCase()
  var hayCountryZh = String(zhCountry || "").toLowerCase()
  var hayPinyin = entrySearchPinyin(entry)
  var rankStr = String(entry.rank)
  return hayEn.indexOf(query) !== -1
    || hayZh.indexOf(query) !== -1
    || hayCode.indexOf(query) !== -1
    || hayCountryEn.indexOf(query) !== -1
    || hayCountryZh.indexOf(query) !== -1
    || hayPinyin.indexOf(query) !== -1
    || (rankQuery ? rankStr === rankQuery : rankStr === query)
}

function buildDisplayRow(e, isPinned, useZh, showEventBadge) {
  var localizedName = localizeDisplayName(e, useZh)
  var localizedCountry = localizeCountryName(e, useZh)
  return {
    key: e.key,
    eventCode: e.eventCode,
    rank: e.rank,
    previousRank: e.previousRank,
    rankChange: e.rankChange,
    displayName: localizedName,
    englishName: e.displayName,
    playerIds: entryPlayerIds(e),
    playerNames: entryPlayerNames(e),
    countryCode: e.countryCode,
    countryName: localizedCountry,
    ageCategory: e.ageCategory || "SEN",
    points: e.points,
    isDoubles: e.isDoubles,
    pinned: isPinned,
    showEventBadge: showEventBadge === true,
    sectionDividerBefore: false
  }
}

// Filter entries by query and float pinned entries to the top while preserving
// true world rank ordering within each group. Supports localized Chinese names,
// pinyin initials, original English names, and association codes/names.
function filterAndOrderEntries(entries, rawQuery, pinnedMap, pinnedOnly, isChinese) {
  if (!Array.isArray(entries) || entries.length === 0) return []
  var useZh = isChinese === true
  var query = sanitizeString(rawQuery, MAX_QUERY_LEN).toLowerCase()
  var rankQuery = query.indexOf("#") === 0 ? query.slice(1) : ""
  var pinned = []
  var regular = []

  for (var i = 0; i < entries.length; i++) {
    var e = entries[i]
    var isPinned = !!(pinnedMap && pinnedMap[e.key])
    if (pinnedOnly && !isPinned) continue

    var zhName = localizeDisplayName(e, true)
    var zhCountry = localizeCountryName(e, true)
    if (!matchesSearchQuery(e, query, rankQuery, zhName, zhCountry)) continue

    var row = buildDisplayRow(e, isPinned, useZh, false)
    if (isPinned) pinned.push(row)
    else regular.push(row)
  }

  if (pinned.length > 0 && regular.length > 0)
    regular[0].sectionDividerBefore = true

  return pinned.concat(regular)
}

// Aggregate all pinned favorites across all 5 categories (MS/WS/MD/WD/XD).
function buildAllPinnedEntries(dataset, rawQuery, pinnedMap, isChinese) {
  if (!dataset || !pinnedMap) return []
  var useZh = isChinese === true
  var query = sanitizeString(rawQuery, MAX_QUERY_LEN).toLowerCase()
  var rankQuery = query.indexOf("#") === 0 ? query.slice(1) : ""
  var out = []

  for (var eIdx = 0; eIdx < EVENTS.length; eIdx++) {
    var ev = EVENTS[eIdx]
    var entries = Array.isArray(dataset[ev]) ? dataset[ev] : []
    for (var i = 0; i < entries.length; i++) {
      var e = entries[i]
      if (!pinnedMap[e.key]) continue
      var zhName = localizeDisplayName(e, true)
      var zhCountry = localizeCountryName(e, true)
      if (!matchesSearchQuery(e, query, rankQuery, zhName, zhCountry)) continue
      out.push(buildDisplayRow(e, true, useZh, true))
    }
  }
  return out
}

function safeWttProfileUrl(ittfId) {
  var id = String(ittfId || "").trim()
  if (!/^\d{1,12}$/.test(id)) return ""
  return WTT_PLAYER_PROFILE_PREFIX + id
}

function avatarUrlForId(ittfId) {
  return Avatars.avatarUrlForId(ittfId)
}

function playerInitials(displayName, isChinese) {
  var s = sanitizeString(displayName, 40)
  if (!s) return "?"
  if (isChinese && /[\u4e00-\u9fff]/.test(s.charAt(0)))
    return s.charAt(0)
  var parts = s.split(/[\s·.-]+/)
  var chars = ""
  for (var i = 0; i < parts.length && chars.length < 2; i++) {
    if (parts[i]) chars += parts[i].charAt(0).toUpperCase()
  }
  return chars || s.charAt(0).toUpperCase()
}

function entryMatchesAnyPlayer(candidate, targetIds, targetNamesLower) {
  var cIds = entryPlayerIds(candidate)
  for (var i = 0; i < cIds.length; i++) {
    if (cIds[i] && targetIds.indexOf(cIds[i]) !== -1) return true
  }
  var cNames = entryPlayerNames(candidate)
  for (var j = 0; j < cNames.length; j++) {
    var low = String(cNames[j] || "").trim().toLowerCase()
    if (low && targetNamesLower.indexOf(low) !== -1) return true
  }
  return false
}

// Build comprehensive profile card payload for hover preview / pinned detail drawer.
function buildProfileData(dataset, rowEntry, isChinese) {
  if (!dataset || !rowEntry) return null
  var useZh = isChinese === true
  var ev = isValidEvent(rowEntry.eventCode) ? rowEntry.eventCode : "MS"
  var list = Array.isArray(dataset[ev]) ? dataset[ev] : []

  // Find authoritative entry and points gaps inside its category.
  var idx = -1
  for (var i = 0; i < list.length; i++) {
    if (list[i].key === rowEntry.key) { idx = i; break }
  }
  var auth = idx >= 0 ? list[idx] : rowEntry
  var gapToFirst = (list.length > 0 && idx > 0) ? Math.max(0, list[0].points - auth.points) : 0
  var gapToAbove = (idx > 0) ? Math.max(0, list[idx - 1].points - auth.points) : 0
  var aboveRank = (idx > 0) ? list[idx - 1].rank : 0
  var leadOverNext = (idx === 0 && list.length > 1) ? Math.max(0, auth.points - list[1].points) : 0

  var pIds = entryPlayerIds(auth)
  var pNames = entryPlayerNames(auth)
  var players = []
  var count = Math.max(pNames.length, pIds.length)
  for (var pi = 0; pi < count && pi < 2; pi++) {
    var pid = pi < pIds.length ? pIds[pi] : ""
    var enName = pi < pNames.length ? sanitizeString(pNames[pi], MAX_NAME_LEN) : ""
    var zh = useZh ? (ZhNames.lookupPlayerZh(pid, enName) || enName) : enName
    players.push({
      id: pid,
      displayName: zh || enName,
      englishName: enName,
      initials: playerInitials(zh || enName, useZh),
      avatarUrl: avatarUrlForId(pid),
      profileUrl: safeWttProfileUrl(pid)
    })
  }

  // Cross-event combined rankings across all 5 categories.
  var targetNamesLower = []
  for (var tn = 0; tn < pNames.length; tn++) {
    var lw = String(pNames[tn] || "").trim().toLowerCase()
    if (lw) targetNamesLower.push(lw)
  }

  var related = []
  for (var eIdx = 0; eIdx < EVENTS.length; eIdx++) {
    var otherEv = EVENTS[eIdx]
    var otherList = Array.isArray(dataset[otherEv]) ? dataset[otherEv] : []
    for (var j = 0; j < otherList.length && related.length < 8; j++) {
      var cand = otherList[j]
      if (!entryMatchesAnyPlayer(cand, pIds, targetNamesLower)) continue
      var partnerLabel = ""
      if (cand.isDoubles) {
        var candNames = entryPlayerNames(cand)
        var candIds = entryPlayerIds(cand)
        var others = []
        for (var k = 0; k < candNames.length; k++) {
          var cid = k < candIds.length ? candIds[k] : ""
          var cname = candNames[k]
          var isSame = (cid && pIds.indexOf(cid) !== -1) || targetNamesLower.indexOf(String(cname || "").toLowerCase()) !== -1
          if (!isSame || auth.isDoubles) {
            others.push(useZh ? (ZhNames.lookupPlayerZh(cid, cname) || cname) : cname)
          }
        }
        partnerLabel = sanitizeString(others.join(" / "), MAX_NAME_LEN)
      }
      related.push({
        key: cand.key,
        eventCode: otherEv,
        rank: cand.rank,
        points: cand.points,
        partnerName: partnerLabel,
        isCurrent: cand.key === auth.key
      })
    }
  }

  var localizedName = localizeDisplayName(auth, useZh)
  var localizedCountry = localizeCountryName(auth, useZh)
  return {
    key: auth.key,
    eventCode: ev,
    rank: auth.rank,
    previousRank: auth.previousRank,
    rankChange: auth.rankChange,
    points: auth.points,
    ageCategory: auth.ageCategory || "SEN",
    displayName: localizedName,
    englishName: sanitizeString(auth.displayName, MAX_NAME_LEN),
    countryCode: auth.countryCode,
    countryName: localizedCountry,
    isDoubles: auth.isDoubles === true,
    players: players,
    gapToFirst: gapToFirst,
    gapToAbove: gapToAbove,
    aboveRank: aboveRank,
    leadOverNext: leadOverNext,
    relatedRankings: related
  }
}

// Safe bar tooltip text: every dynamic field is neutralized before leaving the
// plugin for the bar's shared tooltip sink.
function buildBarTooltip(baseTitle, eventLabel, topEntry, isChinese) {
  var safeTitle = neutralizeMarkup(baseTitle, 48)
  if (!topEntry || !topEntry.displayName) return safeTitle
  var safeEvent = neutralizeMarkup(eventLabel, 16)
  var safeName = neutralizeMarkup(localizeDisplayName(topEntry, isChinese === true), 48)
  var safeCode = neutralizeMarkup(topEntry.countryCode, 11)
  var suffix = safeCode ? (" (" + safeCode + ")") : ""
  return neutralizeMarkup(safeTitle + " \u00B7 " + safeEvent + " #1 " + safeName + suffix, MAX_TOOLTIP_LEN)
}
