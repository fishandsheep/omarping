import assert from "node:assert/strict"
import cp from "node:child_process"
import fs from "node:fs"
import os from "node:os"
import path from "node:path"
import test from "node:test"
import vm from "node:vm"

const ROOT = path.resolve(import.meta.dirname, "..")

function loadQmlJsModule(filename, extraGlobals = {}) {
  const raw = fs.readFileSync(path.join(ROOT, filename), "utf8")
  const imports = {}
  const lines = raw.split("\n")
  const bodyLines = []
  for (const line of lines) {
    if (/^\s*\.pragma\s+library\s*$/.test(line)) continue
    const imp = line.match(/^\s*\.import\s+"([^"]+)"\s+as\s+([A-Za-z_][A-Za-z0-9_]*)\s*$/)
    if (imp) {
      imports[imp[2]] = loadQmlJsModule(imp[1])
      continue
    }
    bodyLines.push(line)
  }
  const sandbox = { ...imports, ...extraGlobals }
  vm.createContext(sandbox)
  vm.runInContext(bodyLines.join("\n"), sandbox, { filename })
  return sandbox
}

function loadModel() {
  return loadQmlJsModule("RankingsModel.js")
}

function plain(value) {
  return JSON.parse(JSON.stringify(value))
}

const Model = loadModel()

test("parseSinglesResponse parses MS/WS, inverts RankingDifference, and sorts by rank", () => {
  const payload = JSON.stringify({
    StatusCode: 200,
    Result: [
      {
        IttfId: "121558",
        PlayerName: "WANG Chuqin",
        AssociationCountryCode: "CHN",
        AssociationCountryName: "China",
        SubEventCode: "MS",
        RankingYear: "2026",
        RankingWeek: "50",
        RankingPointsYTD: "6583",
        CurrentRank: "3",
        PreviousRank: "4",
        RankingDifference: "-1",
        PublishDate: "12/07/2026 00:00:00"
      },
      {
        IttfId: "135996",
        PlayerName: "Sora MATSUSHIMA",
        AssociationCountryCode: "JPN",
        AssociationCountryName: "Japan",
        SubEventCode: "MS",
        RankingYear: "2026",
        RankingWeek: "50",
        RankingPointsYTD: "7598",
        CurrentRank: "1",
        PreviousRank: "1",
        RankingDifference: "0",
        PublishDate: "12/07/2026 00:00:00"
      },
      {
        IttfId: "135977",
        PlayerName: "Felix LEBRUN",
        AssociationCountryCode: "FRA",
        AssociationCountryName: "France",
        SubEventCode: "MS",
        RankingYear: "2026",
        RankingWeek: "50",
        RankingPointsYTD: "6559",
        CurrentRank: "4",
        PreviousRank: "3",
        RankingDifference: "1",
        PublishDate: "12/07/2026 00:00:00"
      },
      {
        IttfId: "121411",
        PlayerName: "WANG Manyu",
        AssociationCountryCode: "CHN",
        AssociationCountryName: "China",
        SubEventCode: "WS",
        RankingYear: "2026",
        RankingWeek: "50",
        RankingPointsYTD: "9167",
        CurrentRank: "1",
        PreviousRank: "1",
        RankingDifference: "0",
        PublishDate: "12/07/2026 00:00:00"
      },
      {
        IttfId: "132992",
        PlayerName: "Alexis LEBRUN",
        AssociationCountryCode: "FRA",
        SubEventCode: "MDI",
        CurrentRank: "1",
        RankingPointsYTD: "5953"
      }
    ]
  })

  const parsed = Model.parseSinglesResponse(payload)
  assert.equal(parsed.ok, true)
  assert.equal(parsed.MS.length, 3)
  assert.equal(parsed.WS.length, 1)
  assert.equal(parsed.MS[0].displayName, "Sora MATSUSHIMA")
  assert.equal(parsed.MS[0].rankChange, 0)
  assert.equal(parsed.MS[1].displayName, "WANG Chuqin")
  assert.equal(parsed.MS[1].rankChange, 1) // moved up from #4 to #3
  assert.equal(parsed.MS[2].displayName, "Felix LEBRUN")
  assert.equal(parsed.MS[2].rankChange, -1) // moved down from #3 to #4
  assert.deepEqual(plain(parsed.meta), {
    rankingYear: 2026,
    rankingWeek: 50,
    publishDateIso: "2026-12-07"
  })
})

test("parseDoublesResponse formats pairs, handles cross-association codes and NEW entries", () => {
  const payload = JSON.stringify({
    StatusCode: 200,
    Result: [
      {
        PairId: "46083",
        IttfId1: "132992",
        PlayerName1: "Alexis LEBRUN",
        AssociationCountryCode1: "FRA",
        AssociationCountryName1: "France",
        IttfId1d: "135977",
        PlayerName1d: "Felix LEBRUN",
        AssociationCountryCode1d: "FRA",
        AssociationCountryName1d: "France",
        SubEventCode: "MD",
        RankingYear: "2026",
        RankingWeek: "50",
        Points: "5915",
        CurrentRank: "1",
        PreviousRank: "1",
        RankingDifference: "0",
        PublishDate: "12/07/2026 00:00:00"
      },
      {
        PairId: "99999",
        IttfId1: "1001",
        PlayerName1: "Player A",
        AssociationCountryCode1: "CHN",
        AssociationCountryName1: "China",
        IttfId1d: "1002",
        PlayerName1d: "Player B",
        AssociationCountryCode1d: "KOR",
        AssociationCountryName1d: "Korea Republic",
        SubEventCode: "XD",
        RankingYear: "2026",
        RankingWeek: "50",
        Points: "1200",
        CurrentRank: "15",
        PreviousRank: null,
        RankingDifference: null,
        PublishDate: "12/07/2026 00:00:00"
      }
    ]
  })

  const parsed = Model.parseDoublesResponse(payload)
  assert.equal(parsed.ok, true)
  assert.equal(parsed.MD.length, 1)
  assert.equal(parsed.MD[0].displayName, "Alexis LEBRUN / Felix LEBRUN")
  assert.equal(parsed.MD[0].countryCode, "FRA")
  assert.equal(parsed.XD.length, 1)
  assert.equal(parsed.XD[0].countryCode, "CHN/KOR")
  assert.equal(parsed.XD[0].rankChange, null) // NEW entry
})

test("rejects oversized responses, malformed JSON, bad status, and caps top 100", () => {
  const huge = " ".repeat(Model.MAX_RESPONSE_BYTES + 10)
  assert.equal(Model.parseSinglesResponse(huge).ok, false)
  assert.equal(Model.parseSinglesResponse("{bad json").ok, false)
  assert.equal(Model.parseSinglesResponse(JSON.stringify({ StatusCode: 500, Result: [] })).ok, false)

  const items = []
  for (let i = 1; i <= 125; i++) {
    items.push({
      IttfId: String(100000 + i),
      PlayerName: "Player " + i,
      AssociationCountryCode: "CHN",
      SubEventCode: "MS",
      CurrentRank: String(i),
      PreviousRank: String(i),
      RankingPointsYTD: String(5000 - i)
    })
  }
  const parsed = Model.parseSinglesResponse(JSON.stringify({ StatusCode: 200, Result: items }))
  assert.equal(parsed.ok, true)
  assert.equal(Model.MAX_TOP_N, 100)
  assert.equal(parsed.MS.length, Model.MAX_TOP_N)
  assert.equal(parsed.MS[99].rank, 100)
})

test("neutralizes markup-shaped untrusted input for shared tooltip sinks", () => {
  const payloads = [
    '<img src="https://example.invalid/tracker">',
    "<b>WANG</b> <a href='https://evil.invalid'>Click</a>",
    "Name\n<script>alert(1)</script>\r\t&lt;img&gt;",
    "<font color='red'>Injected</font>"
  ]

  for (const input of payloads) {
    const safe = Model.neutralizeMarkup(input)
    assert.equal(safe.includes("<"), false, `raw '<' leaked for: ${input}`)
    assert.equal(safe.includes(">"), false, `raw '>' leaked for: ${input}`)
    assert.equal(safe.includes("&"), false, `raw '&' leaked for: ${input}`)
    assert.equal(/[\r\n\t\x00-\x1F]/.test(safe), false, `control char leaked for: ${input}`)
  }

  const tooltip = Model.buildBarTooltip(
    "<b>Rankings</b>",
    "<i>MS</i>",
    {
      displayName: '<img src="https://example.invalid/x"> WANG Chuqin',
      countryCode: "<CHN>"
    }
  )
  assert.equal(tooltip.includes("<"), false)
  assert.equal(tooltip.includes(">"), false)
  assert.equal(tooltip.includes("&"), false)
  assert.ok(tooltip.length <= Model.MAX_TOOLTIP_LEN)
  assert.ok(tooltip.includes("WANG"))

  const shortTooltip = Model.buildBarTooltip(
    "<b>Rankings</b>",
    "<i>MS</i>",
    {
      displayName: "<b>WANG Chuqin</b>",
      countryCode: "CHN"
    }
  )
  assert.equal(shortTooltip.includes("<"), false)
  assert.equal(shortTooltip.includes(">"), false)
  assert.ok(shortTooltip.includes("WANG Chuqin"))
})

test("filterAndOrderEntries floats pinned players to top with divider and supports query filters", () => {
  const entries = [
    { key: "MS:1", eventCode: "MS", rank: 1, previousRank: 1, rankChange: 0, displayName: "Sora MATSUSHIMA", countryCode: "JPN", countryName: "Japan", points: 7598, isDoubles: false },
    { key: "MS:2", eventCode: "MS", rank: 2, previousRank: 2, rankChange: 0, displayName: "Tomokazu HARIMOTO", countryCode: "JPN", countryName: "Japan", points: 6963, isDoubles: false },
    { key: "MS:3", eventCode: "MS", rank: 3, previousRank: 4, rankChange: 1, displayName: "WANG Chuqin", countryCode: "CHN", countryName: "China", points: 6583, isDoubles: false }
  ]

  const pinnedMap = Model.buildPinnedMap(["MS:3"])
  const ordered = Model.filterAndOrderEntries(entries, "", pinnedMap, false)
  assert.deepEqual(plain(ordered.map((r) => r.key)), ["MS:3", "MS:1", "MS:2"])
  assert.equal(ordered[0].pinned, true)
  assert.equal(ordered[0].sectionDividerBefore, false)
  assert.equal(ordered[1].sectionDividerBefore, true)
  assert.equal(ordered[2].sectionDividerBefore, false)

  const pinnedOnly = Model.filterAndOrderEntries(entries, "", pinnedMap, true)
  assert.deepEqual(plain(pinnedOnly.map((r) => r.key)), ["MS:3"])

  const byCountry = Model.filterAndOrderEntries(entries, "jpn", pinnedMap, false)
  assert.deepEqual(plain(byCountry.map((r) => r.key)), ["MS:1", "MS:2"])

  const byRank = Model.filterAndOrderEntries(entries, "#2", pinnedMap, false)
  assert.deepEqual(plain(byRank.map((r) => r.key)), ["MS:2"])
})

test("localizes singles and doubles names in Chinese locale and supports bilingual search", () => {
  assert.equal(Model.isChineseLanguage("zh-CN"), true)
  assert.equal(Model.isChineseLanguage("zh-TW"), true)
  assert.equal(Model.isChineseLanguage("en"), false)

  const singles = [
    { key: "MS:135996", eventCode: "MS", rank: 1, previousRank: 1, rankChange: 0, displayName: "Sora MATSUSHIMA", playerIds: ["135996"], playerNames: ["Sora MATSUSHIMA"], countryCode: "JPN", countryName: "Japan", points: 7598, isDoubles: false },
    { key: "MS:121558", eventCode: "MS", rank: 3, previousRank: 4, rankChange: 1, displayName: "WANG Chuqin", playerIds: ["121558"], playerNames: ["WANG Chuqin"], countryCode: "CHN", countryName: "China", points: 6583, isDoubles: false },
    { key: "MS:999999", eventCode: "MS", rank: 49, previousRank: 50, rankChange: 1, displayName: "Future PLAYER", playerIds: ["999999"], playerNames: ["Future PLAYER"], countryCode: "USA", countryName: "United States", points: 500, isDoubles: false }
  ]

  const zhRows = Model.filterAndOrderEntries(singles, "", {}, false, true)
  assert.deepEqual(plain(zhRows.map((r) => r.displayName)), ["松岛辉空", "王楚钦", "Future PLAYER"])

  const enRows = Model.filterAndOrderEntries(singles, "", {}, false, false)
  assert.deepEqual(plain(enRows.map((r) => r.displayName)), ["Sora MATSUSHIMA", "WANG Chuqin", "Future PLAYER"])

  // Legacy cache entry without playerIds/playerNames falls back to BY_NAME
  const legacyDoubles = [
    { key: "MD:46083", eventCode: "MD", rank: 1, previousRank: 1, rankChange: 0, displayName: "Alexis LEBRUN / Felix LEBRUN", countryCode: "FRA", countryName: "France", points: 5915, isDoubles: true }
  ]
  const zhDoubles = Model.filterAndOrderEntries(legacyDoubles, "", {}, false, true)
  assert.equal(zhDoubles[0].displayName, "艾利克斯·勒布伦 / 费利克斯·勒布伦")

  // Search by Chinese player name, Chinese country name, or English name all work
  assert.deepEqual(plain(Model.filterAndOrderEntries(singles, "王楚钦", {}, false, true).map((r) => r.key)), ["MS:121558"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(singles, "中国", {}, false, true).map((r) => r.key)), ["MS:121558"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(singles, "wang", {}, false, true).map((r) => r.key)), ["MS:121558"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(legacyDoubles, "勒布伦", {}, false, true).map((r) => r.key)), ["MD:46083"])

  // Bar tooltip shows Chinese name in zh locale while preserving markup safety
  const zhTip = Model.buildBarTooltip("乒乓球世界排名", "男单", singles[0], true)
  assert.equal(zhTip, "乒乓球世界排名 · 男单 #1 松岛辉空 (JPN)")
  const enTip = Model.buildBarTooltip("Table Tennis Rankings", "MS", singles[0], false)
  assert.equal(enTip, "Table Tennis Rankings · MS #1 Sora MATSUSHIMA (JPN)")

  // Pinyin initials search works cleanly
  assert.deepEqual(plain(Model.filterAndOrderEntries(singles, "wcq", {}, false, true).map((r) => r.key)), ["MS:121558"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(singles, "sdhk", {}, false, true).map((r) => r.key)), ["MS:135996"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(legacyDoubles, "lbl", {}, false, true).map((r) => r.key)), ["MD:46083"])
})

test("buildProfileData computes points gaps, cross-event rankings, initials, and safe URLs", () => {
  const dataset = {
    MS: [
      { key: "MS:135996", eventCode: "MS", rank: 1, previousRank: 1, rankChange: 0, displayName: "Sora MATSUSHIMA", playerIds: ["135996"], playerNames: ["Sora MATSUSHIMA"], countryCode: "JPN", countryName: "Japan", ageCategory: "U19", points: 7598, isDoubles: false },
      { key: "MS:123980", eventCode: "MS", rank: 2, previousRank: 2, rankChange: 0, displayName: "Tomokazu HARIMOTO", playerIds: ["123980"], playerNames: ["Tomokazu HARIMOTO"], countryCode: "JPN", countryName: "Japan", ageCategory: "SEN", points: 6963, isDoubles: false },
      { key: "MS:121558", eventCode: "MS", rank: 3, previousRank: 4, rankChange: 1, displayName: "WANG Chuqin", playerIds: ["121558"], playerNames: ["WANG Chuqin"], countryCode: "CHN", countryName: "China", ageCategory: "SEN", points: 6583, isDoubles: false }
    ],
    WS: [
      { key: "WS:131163", eventCode: "WS", rank: 2, previousRank: 2, rankChange: 0, displayName: "SUN Yingsha", playerIds: ["131163"], playerNames: ["SUN Yingsha"], countryCode: "CHN", countryName: "China", ageCategory: "SEN", points: 8786, isDoubles: false }
    ],
    MD: [],
    WD: [],
    XD: [
      { key: "XD:50001", eventCode: "XD", rank: 1, previousRank: 1, rankChange: 0, displayName: "WANG Chuqin / SUN Yingsha", playerIds: ["121558", "131163"], playerNames: ["WANG Chuqin", "SUN Yingsha"], countryCode: "CHN", countryName: "China", ageCategory: "SEN", points: 8000, isDoubles: true }
    ]
  }

  // #1 player shows lead over #2 and U19 badge
  const p1 = Model.buildProfileData(dataset, dataset.MS[0], true)
  assert.equal(p1.displayName, "松岛辉空")
  assert.equal(p1.ageCategory, "U19")
  assert.equal(p1.leadOverNext, 7598 - 6963)
  assert.equal(p1.gapToFirst, 0)
  assert.equal(p1.players[0].initials, "松")
  assert.ok(p1.players[0].avatarUrl.startsWith("https://photofiles.worldtabletennis.com/wtt-media/"))
  assert.equal(p1.players[0].profileUrl, "https://www.worldtabletennis.com/playerdetail?playerId=135996")

  // #3 player shows gap to #2, gap to #1, and cross-event XD ranking with partner name
  const p3 = Model.buildProfileData(dataset, dataset.MS[2], true)
  assert.equal(p3.displayName, "王楚钦")
  assert.equal(p3.aboveRank, 2)
  assert.equal(p3.gapToAbove, 6963 - 6583)
  assert.equal(p3.gapToFirst, 7598 - 6583)
  assert.equal(p3.relatedRankings.length, 2)
  assert.equal(p3.relatedRankings[1].eventCode, "XD")
  assert.equal(p3.relatedRankings[1].partnerName, "孙颖莎")

  // Strict numeric ID validation for avatar & external profile URLs
  assert.equal(Model.safeWttProfileUrl("../evil"), "")
  assert.equal(Model.safeWttProfileUrl("121558;rm -rf /"), "")
  assert.equal(Model.avatarUrlForId("../etc/passwd"), "")

  // Cross-event "My Pinned" aggregation across MS + WS + XD
  const pinnedMap = Model.buildPinnedMap(["MS:121558", "WS:131163", "XD:50001"])
  assert.equal(Model.countAllPinned(dataset, pinnedMap), 3)
  const allPinned = Model.buildAllPinnedEntries(dataset, "", pinnedMap, true)
  assert.deepEqual(plain(allPinned.map((r) => r.key)), ["MS:121558", "WS:131163", "XD:50001"])
  assert.equal(allPinned[0].showEventBadge, true)
  assert.equal(allPinned[1].displayName, "孙颖莎")
})

test("state and cache serialization validate bounds and recover from corrupt files", () => {
  assert.deepEqual(plain(Model.parseStateFile("not json")), plain(Model.emptyState()))
  assert.equal(Model.parseCacheFile("not json"), null)

  const stateJson = Model.serializeState({
    selectedEvent: "WS",
    pinnedKeys: ["WS:121411", "MS:121558"],
    autoRefreshEnabled: true
  })
  const state = Model.parseStateFile(stateJson)
  assert.equal(state.selectedEvent, "WS")
  assert.deepEqual(plain(state.pinnedKeys), ["WS:121411", "MS:121558"])
  assert.equal(state.autoRefreshEnabled, true)

  // Invalid event falls back to MS; excessive timestamps rejected.
  const badState = Model.parseStateFile(JSON.stringify({ selectedEvent: "HACK", pinnedKeys: ["../evil", "MS:1"], autoRefreshEnabled: "yes" }))
  assert.equal(badState.selectedEvent, "MS")
  assert.equal(badState.autoRefreshEnabled, false)
  assert.equal(badState.pinnedKeys[0], "evil")
  assert.equal(Model.parseFetchedAtMs(999), 0)
  assert.equal(Model.parseFetchedAtMs(999999999999999), 0)
})

test("static QML safety audit: PlainText-only, Style.duration, no state collision, full i18n coverage", () => {
  const qmlFiles = ["BarWidget.qml", "RankingsPanel.qml", "ProfileDrawer.qml", "PlainText.qml"]
  const en = JSON.parse(fs.readFileSync(path.join(ROOT, "i18n/en.json"), "utf8"))
  const zh = JSON.parse(fs.readFileSync(path.join(ROOT, "i18n/zh-CN.json"), "utf8"))

  for (const file of qmlFiles) {
    const src = fs.readFileSync(path.join(ROOT, file), "utf8")

    // Never collide with Item.state
    assert.equal(/\bproperty\s+\w+\s+state\b/.test(src), false, `${file} declares colliding property 'state'`)

    // Never use bare Text outside PlainText.qml
    if (file !== "PlainText.qml") {
      assert.equal(/(^|\W)Text\s*\{/.test(src), false, `${file} uses bare Text instead of PlainText`)
    } else {
      assert.ok(src.includes("textFormat: Text.PlainText"), "PlainText.qml must enforce Text.PlainText")
    }

    // All animation durations must go through Style.duration(...)
    const durations = [...src.matchAll(/\bduration\s*:\s*([^\n]+)/g)]
    for (const m of durations) {
      assert.ok(m[1].includes("Style.duration("), `${file} has bare duration: ${m[0]}`)
    }

    // Check every static strings.t("...") / strings.tn("...", ...) / root.t("...") key exists in en.json and zh-CN.json
    const keyMatches = [...src.matchAll(/(?:strings\.tn?|root\.t)\(\s*"([^"]+)"\s*[,)]/g)]
    for (const m of keyMatches) {
      const key = m[1]
      assert.ok(Object.prototype.hasOwnProperty.call(en, key), `Missing i18n key in en.json: ${key}`)
      assert.ok(Object.prototype.hasOwnProperty.call(zh, key), `Missing i18n key in zh-CN.json: ${key}`)
    }
  }

  // Verify all event keys exist in both catalogs and en/zh-CN have exact key parity
  for (const ev of Model.EVENTS) {
    for (const suffix of ["short", "full"]) {
      const k = `event.${ev}.${suffix}`
      assert.ok(Object.prototype.hasOwnProperty.call(en, k), `Missing ${k} in en.json`)
      assert.ok(Object.prototype.hasOwnProperty.call(zh, k), `Missing ${k} in zh-CN.json`)
    }
  }
  assert.deepEqual(Object.keys(en).sort(), Object.keys(zh).sort(), "en.json and zh-CN.json key sets must match")

  // Regression guards for atomic write coalescing, chunked argv, avatar eviction sync, and safe Return/Space handling
  const panelSrc = fs.readFileSync(path.join(ROOT, "RankingsPanel.qml"), "utf8")
  assert.equal(/proc\.running\s*=\s*false/.test(panelSrc), false, "Atomic writers must coalesce rather than killing in-flight processes")
  assert.ok(panelSrc.includes("Model.splitPayloadForArgv(payload)"), "Atomic writer must chunk payloads to avoid Linux E2BIG")
  assert.ok(panelSrc.includes("Qt.callLater(function() { root.flushJsonWrite(stateWriter) })"), "stateWriter must defer flush via Qt.callLater")
  assert.ok(panelSrc.includes("Qt.callLater(function() { root.flushJsonWrite(cacheWriter) })"), "cacheWriter must defer flush via Qt.callLater")
  assert.ok(panelSrc.includes("root.hasActiveViewData"), "Banner and empty-state must share hasActiveViewData")
  assert.ok(panelSrc.includes("delete nextMap[evId]"), "avatarProc must evict removed IDs from cachedAvatars")
  assert.ok(panelSrc.includes("Qt.callLater(function() { keyCatcher.handledReturn = false })"), "handledReturn must auto-reset via Qt.callLater")
})

test("splitPayloadForArgv stays under Linux MAX_ARG_STRLEN and persists a 200 KiB Top-100 cache cleanly", () => {
  // Build a realistic 5x100 dataset (~200 KiB JSON)
  const ds = Model.emptyDataset()
  ds.rankingYear = 2026
  ds.rankingWeek = 51
  ds.publishDateIso = "2026-12-14"
  ds.fetchedAtMs = 1797206400000
  for (const ev of Model.EVENTS) {
    for (let i = 1; i <= 100; i++) {
      ds[ev].push({
        key: `${ev}:${100000 + i}`,
        eventCode: ev,
        rank: i,
        previousRank: i,
        rankChange: 0,
        displayName: `Player Number ${i} / Partner ${i}`,
        playerIds: [String(100000 + i)],
        playerNames: [`Player Number ${i}`],
        countryCode: "CHN",
        countryName: "China",
        ageCategory: "SEN",
        points: 10000 - i * 50,
        isDoubles: ev !== "MS" && ev !== "WS"
      })
    }
  }
  const serialized = Model.serializeCache(ds)
  assert.ok(Buffer.byteLength(serialized, "utf8") > 131072, "Test payload should exceed single-argv Linux limit")

  const chunks = Model.splitPayloadForArgv(serialized)
  assert.ok(chunks.length >= 4)
  assert.equal(chunks.join(""), serialized)
  for (const c of chunks) {
    assert.ok(Buffer.byteLength(c, "utf8") < 131072, "Every argv chunk must stay below 128 KiB")
  }

  // Also test CJK + surrogate-pair boundary safety
  const cjkAndEmoji = "王楚钦".repeat(12000) + "🏓" + "孙颖莎".repeat(12000)
  const cjkChunks = Model.splitPayloadForArgv(cjkAndEmoji)
  assert.equal(cjkChunks.join(""), cjkAndEmoji)
  for (const c of cjkChunks) {
    assert.ok(Buffer.byteLength(c, "utf8") <= 98304, "CJK chunk must stay <= 96 KiB UTF-8")
  }

  // End-to-end python3 atomic write with chunked argv (verifies no E2BIG on this OS)
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "omarping-cache-"))
  try {
    const dest = path.join(tmpDir, "cache.json")
    const py = "import os, sys; p = sys.argv[1]; payload = ''.join(sys.argv[2:]); d = os.path.dirname(p); os.makedirs(d, exist_ok=True); t = p + '.' + str(os.getpid()) + '.tmp'\n"
      + "try:\n"
      + "  with open(t, 'w', encoding='utf-8') as f: f.write(payload)\n"
      + "  os.replace(t, p)\n"
      + "except Exception:\n"
      + "  try:\n"
      + "    if os.path.exists(t): os.remove(t)\n"
      + "  except OSError: pass\n"
      + "  raise\n"
    cp.execFileSync("python3", ["-c", py, dest, ...chunks])
    const written = fs.readFileSync(dest, "utf8")
    assert.equal(written, serialized)
    const reparsed = Model.parseCacheFile(written)
    assert.ok(reparsed)
    assert.equal(reparsed.MS.length, 100)
    assert.equal(reparsed.XD.length, 100)
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true })
  }
})

test("hasAnyDatasetEntries checks across all 5 categories", () => {
  assert.equal(Model.hasAnyDatasetEntries(null), false)
  assert.equal(Model.hasAnyDatasetEntries(Model.emptyDataset()), false)
  const partial = Model.emptyDataset()
  partial.XD = [{ key: "XD:1", eventCode: "XD", rank: 1, displayName: "A / B", points: 1000 }]
  assert.equal(Model.hasAnyDatasetEntries(partial), true)
})

test("PlayerNamesZh has 100% pinyin coverage for BY_ID and PlayerAvatars paths are valid", () => {
  const Zh = loadQmlJsModule("PlayerNamesZh.js")
  const Av = loadQmlJsModule("PlayerAvatars.js")

  const missingPinyin = Object.keys(Zh.BY_ID).filter((id) => !Zh.PINYIN_BY_ID[id] || !String(Zh.PINYIN_BY_ID[id]).trim())
  assert.deepEqual(missingPinyin, [], "Every BY_ID entry must have a non-empty PINYIN_BY_ID entry")

  // Spot-check newly covered foreign & Asian pinyin initials
  const sample = [
    { key: "MS:102832", eventCode: "MS", rank: 10, previousRank: 10, rankChange: 0, displayName: "Patrick FRANZISKA", playerIds: ["102832"], playerNames: ["Patrick FRANZISKA"], countryCode: "GER", countryName: "Germany", points: 2500, isDoubles: false },
    { key: "MS:116620", eventCode: "MS", rank: 12, previousRank: 12, rankChange: 0, displayName: "Benedikt DUDA", playerIds: ["116620"], playerNames: ["Benedikt DUDA"], countryCode: "GER", countryName: "Germany", points: 2300, isDoubles: false },
    { key: "MS:118927", eventCode: "MS", rank: 15, previousRank: 15, rankChange: 0, displayName: "Darko JORGIC", playerIds: ["118927"], playerNames: ["Darko JORGIC"], countryCode: "SLO", countryName: "Slovenia", points: 2100, isDoubles: false },
    { key: "MS:116853", eventCode: "MS", rank: 28, previousRank: 28, rankChange: 0, displayName: "Anton KALLBERG", playerIds: ["116853"], playerNames: ["Anton KALLBERG"], countryCode: "SWE", countryName: "Sweden", points: 1400, isDoubles: false }
  ]
  assert.deepEqual(plain(Model.filterAndOrderEntries(sample, "flxsk", {}, false, true).map((r) => r.key)), ["MS:102832"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(sample, "dd", {}, false, true).map((r) => r.key)), ["MS:116620"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(sample, "yqk", {}, false, true).map((r) => r.key)), ["MS:118927"])
  assert.deepEqual(plain(Model.filterAndOrderEntries(sample, "kebg", {}, false, true).map((r) => r.key)), ["MS:116853"])

  // Verify backfilled Top-50 avatars and validate all PATH_BY_ID entries
  for (const id of ["133405", "133000", "116853", "117332", "114726", "200044"]) {
    assert.ok(Av.avatarUrlForId(id).startsWith("https://photofiles.worldtabletennis.com/wtt-media/"), `Missing avatar URL for ${id}`)
  }
  for (const [id, rel] of Object.entries(Av.PATH_BY_ID)) {
    assert.match(id, /^\d{1,12}$/, `Non-numeric avatar key: ${id}`)
    assert.equal(String(rel).includes(".."), false, `Path traversal in avatar path for ${id}`)
  }
})
