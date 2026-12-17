import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "RankingsModel.js" as Model

Item {
  id: root

  property QtObject bar: null
  property Item anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property bool opened: panel.open
  readonly property bool popoutSwitchClosing: panel.popoutSwitchClosing

  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/omarping"
  readonly property string stateFilePath: stateDir + "/state.json"
  readonly property string cacheFilePath: stateDir + "/cache.json"
  readonly property string avatarCacheDir: stateDir + "/avatars"

  // Persisted user preferences & local dataset cache.
  property var pluginState: Model.emptyState()
  property var dataset: Model.emptyDataset()

  property string selectedEvent: pluginState.selectedEvent || "MS"
  property var pinnedKeys: pluginState.pinnedKeys || []
  property bool autoRefreshEnabled: pluginState.autoRefreshEnabled === true

  property string searchQuery: ""
  property bool pinnedOnly: false
  property bool shortcutsHelpOpen: false
  property int cursorIndex: -1

  // Plan A profile drawer state: debounced hover preview + click-to-pin + Esc close.
  property var pinnedProfileEntry: null
  property var hoveredProfileEntry: null
  property var pendingHoverEntry: null
  property bool drawerHovered: false

  readonly property var activeProfileEntry: pinnedProfileEntry || hoveredProfileEntry
  readonly property bool profilePinned: pinnedProfileEntry !== null
  readonly property var activeProfile: activeProfileEntry
    ? Model.buildProfileData(dataset, activeProfileEntry, isChineseLocale)
    : null
  readonly property bool profileVisible: activeProfile !== null

  // Avatar local disk cache map (`ittfId -> "file:///..."`).
  property var cachedAvatars: ({})
  property var failedAvatarIds: ({})
  property var avatarQueue: []
  property var activeAvatarJob: null
  property var pendingEvictedAvatarIds: []
  property int avatarRevision: 0
  property bool avatarsIndexed: false

  property bool singlesLoading: false
  property bool doublesLoading: false
  readonly property bool loading: singlesLoading || doublesLoading
  property string errorMessageKey: ""
  property bool hasFetchedThisSession: false

  property var pendingSinglesResult: null
  property var pendingDoublesResult: null
  property bool singlesBatchDone: false
  property bool doublesBatchDone: false

  readonly property bool isChineseLocale: Model.isChineseLanguage(Commons.I18n.language)
  readonly property var pinnedMap: Model.buildPinnedMap(pinnedKeys)
  readonly property var currentRawEntries: dataset[selectedEvent] || []
  readonly property var filteredEntries: pinnedOnly
    ? Model.buildAllPinnedEntries(dataset, searchQuery, pinnedMap, isChineseLocale)
    : Model.filterAndOrderEntries(currentRawEntries, searchQuery, pinnedMap, false, isChineseLocale)
  readonly property int totalPinnedCount: Model.countAllPinned(dataset, pinnedMap)
  readonly property var selectedTopEntry: currentRawEntries.length > 0 ? currentRawEntries[0] : null
  readonly property bool hasAnyData: Model.hasAnyDatasetEntries(dataset)
  readonly property bool hasCurrentEventData: currentRawEntries.length > 0
  readonly property bool hasActiveViewData: pinnedOnly ? hasAnyData : hasCurrentEventData

  // Keep the rankings list stationary under the user's cursor when the drawer expands:
  // right-anchored bar widgets expand leftward (drawer on left); left-anchored expand rightward.
  readonly property bool drawerOnLeft: {
    if (!anchorItem || panel.screenW <= 0) return true
    var anchorCenter = anchorItem.mapToItem(null, anchorItem.width / 2, 0)
    return anchorCenter.x > panel.screenW * 0.5
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  onActiveProfileChanged: {
    if (activeProfile) ensureAvatarsForProfile(activeProfile)
  }

  function pinnedCountForEvent(ev) {
    return Model.countPinnedInEntries(dataset[ev] || [], pinnedMap)
  }

  function open() {
    if (!bar || !anchorItem) return
    panel.open = true
    cursorIndex = -1
    indexExistingAvatarsOnce()
    var staleMs = 30 * 60 * 1000
    var nowMs = Date.now()
    var cacheAge = dataset.fetchedAtMs > 0 ? (nowMs - dataset.fetchedAtMs) : staleMs + 1
    if (!hasFetchedThisSession || !hasAnyData || cacheAge > staleMs)
      refresh()
  }

  function clearProfilePreview() {
    hoverPreviewTimer.stop()
    hoverLeaveTimer.stop()
    pendingHoverEntry = null
    hoveredProfileEntry = null
    pinnedProfileEntry = null
  }

  function close() {
    if (searchField.activeFocus) searchField.focus = false
    clearProfilePreview()
    shortcutsHelpOpen = false
    panel.open = false
  }

  function closeForPopoutSwitch() {
    if (searchField.activeFocus) searchField.focus = false
    clearProfilePreview()
    shortcutsHelpOpen = false
    panel.popoutSwitchClosing = true
    panel.open = false
  }

  function toggle() {
    if (opened) close()
    else open()
  }

  function selectEvent(eventCode) {
    if (!Model.isValidEvent(eventCode)) return
    var wasPinnedOnly = pinnedOnly
    if (pinnedOnly) pinnedOnly = false
    var eventChanged = selectedEvent !== eventCode
    if (!eventChanged && !wasPinnedOnly) return
    if (eventChanged) selectedEvent = eventCode
    cursorIndex = -1
    hoveredProfileEntry = null
    pendingHoverEntry = null
    hoverPreviewTimer.stop()
    listView.contentY = 0
    if (eventChanged) persistState()
  }

  function cycleEvent(delta) {
    var idx = Model.EVENTS.indexOf(selectedEvent)
    if (idx < 0) idx = 0
    var next = (idx + delta + Model.EVENTS.length) % Model.EVENTS.length
    selectEvent(Model.EVENTS[next])
  }

  function togglePin(entryKey) {
    pinnedKeys = Model.togglePinKey(pinnedKeys, entryKey)
    persistState()
  }

  function toggleAutoRefresh() {
    autoRefreshEnabled = !autoRefreshEnabled
    persistState()
  }

  function scheduleHoverPreview(rowData) {
    if (profilePinned || !rowData) return
    hoverLeaveTimer.stop()
    if (hoveredProfileEntry && hoveredProfileEntry.key === rowData.key) {
      pendingHoverEntry = null
      hoverPreviewTimer.stop()
      return
    }
    pendingHoverEntry = rowData
    // First appearance waits 320ms to prevent flicker while gliding across rows;
    // once already open, switching rows uses a crisp 120ms settle.
    hoverPreviewTimer.interval = hoveredProfileEntry ? 120 : 320
    hoverPreviewTimer.restart()
  }

  function scheduleHoverClear() {
    if (profilePinned) return
    hoverPreviewTimer.stop()
    pendingHoverEntry = null
    if (hoveredProfileEntry) hoverLeaveTimer.restart()
  }

  function pinProfileForRow(rowData) {
    if (!rowData) return
    hoverPreviewTimer.stop()
    hoverLeaveTimer.stop()
    pendingHoverEntry = null
    hoveredProfileEntry = null
    pinnedProfileEntry = rowData
  }

  function jumpToRelated(eventCode, entryKey) {
    if (!Model.isValidEvent(eventCode)) return
    pinnedOnly = false
    if (searchQuery !== "") {
      searchQuery = ""
      searchField.text = ""
    }
    if (searchField.activeFocus) searchField.focus = false
    keyCatcher.forceActiveFocus()
    if (selectedEvent !== eventCode) {
      selectedEvent = eventCode
      persistState()
    }
    var list = dataset[eventCode] || []
    for (var i = 0; i < list.length; i++) {
      if (list[i].key === entryKey) {
        pinnedProfileEntry = list[i]
        break
      }
    }
    Qt.callLater(function() {
      var rows = root.filteredEntries
      for (var j = 0; j < rows.length; j++) {
        if (rows[j].key === entryKey) {
          root.cursorIndex = j
          listView.positionViewAtIndex(j, ListView.Center)
          break
        }
      }
    })
  }

  function openExternalProfileUrl(url) {
    var safe = String(url || "").trim()
    if (!/^https:\/\/www\.worldtabletennis\.com\/playerdetail\?playerId=\d{1,12}$/.test(safe))
      return
    if (urlOpener.running) urlOpener.running = false
    urlOpener.command = ["xdg-open", safe]
    urlOpener.running = true
  }

  function ensureAvatarsForProfile(profileObj) {
    if (!profileObj || !Array.isArray(profileObj.players)) return
    var added = false
    for (var i = 0; i < profileObj.players.length; i++) {
      var p = profileObj.players[i]
      if (!p || !p.id || !p.avatarUrl) continue
      if (cachedAvatars[p.id] || failedAvatarIds[p.id]) continue
      if (activeAvatarJob && activeAvatarJob.id === p.id) continue
      var queued = false
      for (var q = 0; q < avatarQueue.length; q++) {
        if (avatarQueue[q].id === p.id) { queued = true; break }
      }
      if (!queued && avatarQueue.length < 16) {
        avatarQueue.push({ id: p.id, url: p.avatarUrl })
        added = true
      }
    }
    if (added) processNextAvatar()
  }

  function indexExistingAvatarsOnce() {
    if (avatarsIndexed || avatarIndexer.running) return
    avatarsIndexed = true
    avatarIndexer.command = [
      "python3",
      "-c",
      "import json, os, sys; d = sys.argv[1]; out = []\n"
        + "if os.path.isdir(d):\n"
        + "  for fn in os.listdir(d):\n"
        + "    if fn.endswith('.png') and fn[:-4].isdigit():\n"
        + "      p = os.path.join(d, fn)\n"
        + "      try:\n"
        + "        if os.path.isfile(p) and os.path.getsize(p) > 512: out.append(fn[:-4])\n"
        + "      except OSError: pass\n"
        + "print(json.dumps(out))\n",
      root.avatarCacheDir
    ]
    avatarIndexer.running = true
  }

  function processNextAvatar() {
    if (avatarProc.running || avatarQueue.length === 0) return
    var job = avatarQueue.shift()
    if (!job || !/^\d{1,12}$/.test(job.id)) {
      processNextAvatar()
      return
    }
    var destPath = root.avatarCacheDir + "/" + job.id + ".png"
    activeAvatarJob = { id: job.id, url: job.url, destPath: destPath }
    pendingEvictedAvatarIds = []
    avatarProc.command = [
      "python3",
      "-c",
      "import json, os, subprocess, sys; dest, url, maxb, maxf = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])\n"
        + "if not url.startswith('https://photofiles.worldtabletennis.com/wtt-media/'): sys.exit(2)\n"
        + "if os.path.isfile(dest) and os.path.getsize(dest) > 512: print('[]'); sys.exit(0)\n"
        + "d = os.path.dirname(dest)\n"
        + "os.makedirs(d, exist_ok=True)\n"
        + "tmp = dest + '.' + str(os.getpid()) + '.tmp'\n"
        + "r = subprocess.run(['curl', '-fsS', '--http1.1', '--max-time', '10', '--max-filesize', maxb, '--retry', '2', '--retry-all-errors', '--retry-delay', '1', '-A', 'omarchy-omarping/1.0', '-o', tmp, url])\n"
        + "if r.returncode == 0 and os.path.isfile(tmp) and os.path.getsize(tmp) > 512:\n"
        + "  os.replace(tmp, dest)\n"
        + "  evicted = []\n"
        + "  try:\n"
        + "    files = []\n"
        + "    for fn in os.listdir(d):\n"
        + "      if fn.endswith('.png') and fn[:-4].isdigit():\n"
        + "        p = os.path.join(d, fn)\n"
        + "        if p != dest and os.path.isfile(p): files.append((os.path.getmtime(p), p, fn[:-4]))\n"
        + "    if len(files) >= maxf:\n"
        + "      files.sort()\n"
        + "      for _, oldp, oldid in files[:len(files) - maxf + 1]:\n"
        + "        try:\n"
        + "          os.remove(oldp)\n"
        + "          evicted.append(oldid)\n"
        + "        except OSError: pass\n"
        + "  except OSError: pass\n"
        + "  print(json.dumps(evicted))\n"
        + "  sys.exit(0)\n"
        + "try:\n"
        + "  if os.path.exists(tmp): os.remove(tmp)\n"
        + "except OSError: pass\n"
        + "sys.exit(1)\n",
      destPath,
      job.url,
      String(Model.MAX_AVATAR_BYTES),
      String(Model.MAX_CACHED_AVATARS)
    ]
    avatarProc.running = true
  }

  function persistState() {
    var nextState = {
      selectedEvent: selectedEvent,
      pinnedKeys: pinnedKeys,
      autoRefreshEnabled: autoRefreshEnabled
    }
    pluginState = nextState
    enqueueJsonWrite(stateWriter, stateFilePath, Model.serializeState(nextState))
  }

  function persistCache(nextDataset) {
    enqueueJsonWrite(cacheWriter, cacheFilePath, Model.serializeCache(nextDataset))
  }

  function enqueueJsonWrite(writer, path, payload) {
    writer.targetPath = path
    writer.pendingPayload = payload
    if (!writer.running) flushJsonWrite(writer)
  }

  function flushJsonWrite(writer) {
    if (writer.running || writer.pendingPayload === "" || writer.targetPath === "") return
    var payload = writer.pendingPayload
    var path = writer.targetPath
    writer.pendingPayload = ""
    startAtomicJsonWrite(writer, path, payload)
  }

  // Write JSON safely via chunked argv (staying well under Linux MAX_ARG_STRLEN)
  // with zero shell interpolation and PID-scoped atomic rename.
  function startAtomicJsonWrite(proc, path, payload) {
    var chunks = Model.splitPayloadForArgv(payload)
    var cmd = [
      "python3",
      "-c",
      "import os, sys; p = sys.argv[1]; payload = ''.join(sys.argv[2:]); d = os.path.dirname(p); os.makedirs(d, exist_ok=True); t = p + '.' + str(os.getpid()) + '.tmp'\n"
        + "try:\n"
        + "  with open(t, 'w', encoding='utf-8') as f: f.write(payload)\n"
        + "  os.replace(t, p)\n"
        + "except Exception:\n"
        + "  try:\n"
        + "    if os.path.exists(t): os.remove(t)\n"
        + "  except OSError: pass\n"
        + "  raise\n",
      path
    ]
    for (var i = 0; i < chunks.length; i++) cmd.push(chunks[i])
    proc.command = cmd
    proc.running = true
  }

  function refresh() {
    if (loading) return
    errorMessageKey = ""
    failedAvatarIds = ({})
    if (activeProfile) ensureAvatarsForProfile(activeProfile)
    pendingSinglesResult = null
    pendingDoublesResult = null
    singlesBatchDone = false
    doublesBatchDone = false
    singlesLoading = true
    doublesLoading = true
    singlesProc.running = true
    doublesProc.running = true
  }

  function finalizeFetchBatch() {
    if (!singlesBatchDone || !doublesBatchDone) return
    hasFetchedThisSession = true

    var singlesOk = !!(pendingSinglesResult && pendingSinglesResult.ok)
    var doublesOk = !!(pendingDoublesResult && pendingDoublesResult.ok)

    if (singlesOk || doublesOk) {
      var merged = Model.mergeDatasets(dataset, pendingSinglesResult, pendingDoublesResult, Date.now())
      dataset = merged
      persistCache(merged)
      errorMessageKey = (singlesOk && doublesOk) ? "" : "error.partial"
    } else {
      errorMessageKey = "error.network"
    }
  }

  function formatPublishLabel() {
    if (!dataset.rankingYear || !dataset.rankingWeek)
      return strings.t("header.officialSubtitle")
    var dateObj = Model.parseIsoDateObject(dataset.publishDateIso)
    if (dateObj) {
      var loc = Qt.locale(Commons.I18n.formatLocale)
      var formattedDate = dateObj.toLocaleDateString(loc, Locale.ShortFormat)
      return strings.t("header.weekWithDate")
        .arg(Commons.I18n.formatNumber(dataset.rankingYear))
        .arg(Commons.I18n.formatNumber(dataset.rankingWeek))
        .arg(formattedDate)
    }
    return strings.t("header.weekOnly")
      .arg(Commons.I18n.formatNumber(dataset.rankingYear))
      .arg(Commons.I18n.formatNumber(dataset.rankingWeek))
  }

  function formatFooterSummary() {
    var count = filteredEntries.length
    var countStr = Commons.I18n.formatNumber(count)
    if (!dataset.fetchedAtMs)
      return strings.tn("footer.summaryNotUpdated", count).arg(countStr)
    var d = new Date(dataset.fetchedAtMs)
    var loc = Qt.locale(Commons.I18n.formatLocale)
    var timeStr = d.toLocaleTimeString(loc, Locale.ShortFormat)
    return strings.tn("footer.summaryUpdated", count).arg(countStr).arg(timeStr)
  }

  function formatRankChangeText(change) {
    if (change === null || change === undefined) return strings.t("rank.new")
    if (change > 0) return "\u2191" + Commons.I18n.formatNumber(change)
    if (change < 0) return "\u2193" + Commons.I18n.formatNumber(Math.abs(change))
    return "\u00B7"
  }

  function rankChangeColor(change) {
    if (change === null || change === undefined) return Commons.Color.warning
    if (change > 0) return Commons.Color.accent
    if (change < 0) return Commons.Color.urgent
    return Commons.Color.muted
  }

  function moveCursor(dy) {
    var total = filteredEntries.length
    if (total <= 0) {
      cursorIndex = -1
      return
    }
    var next = cursorIndex < 0 ? (dy > 0 ? 0 : total - 1) : (cursorIndex + dy)
    if (next < 0) next = 0
    if (next >= total) next = total - 1
    cursorIndex = next
    listView.positionViewAtIndex(cursorIndex, ListView.Contain)
    if (cursorIndex >= 0 && cursorIndex < filteredEntries.length) {
      if (profilePinned) {
        pinnedProfileEntry = filteredEntries[cursorIndex]
      } else if (hoveredProfileEntry !== null) {
        hoverPreviewTimer.stop()
        pendingHoverEntry = null
        hoveredProfileEntry = filteredEntries[cursorIndex]
      }
    }
  }

  // Hover debounce timers (run only while pointer is actively transitioning).
  Timer {
    id: hoverPreviewTimer
    interval: 320
    repeat: false
    onTriggered: {
      if (!root.profilePinned && root.pendingHoverEntry) {
        root.hoveredProfileEntry = root.pendingHoverEntry
        root.pendingHoverEntry = null
      }
    }
  }

  Timer {
    id: hoverLeaveTimer
    interval: 200
    repeat: false
    onTriggered: {
      if (!root.profilePinned && !root.drawerHovered && !listHover.hovered) {
        root.hoveredProfileEntry = null
      }
    }
  }

  // Local persisted state & cache readers (idle widget spawns no timers or network procs).
  FileView {
    id: stateFile
    path: root.stateFilePath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var parsed = Model.parseStateFile(text())
      root.pluginState = parsed
      root.selectedEvent = parsed.selectedEvent
      root.pinnedKeys = parsed.pinnedKeys
      root.autoRefreshEnabled = parsed.autoRefreshEnabled
    }
  }

  FileView {
    id: cacheFile
    path: root.cacheFilePath
    watchChanges: false
    printErrors: false
    onLoaded: {
      var parsed = Model.parseCacheFile(text())
      if (parsed) root.dataset = parsed
    }
  }

  Process {
    id: stateWriter
    property string targetPath: ""
    property string pendingPayload: ""
    onExited: Qt.callLater(function() { root.flushJsonWrite(stateWriter) })
  }
  Process {
    id: cacheWriter
    property string targetPath: ""
    property string pendingPayload: ""
    onExited: Qt.callLater(function() { root.flushJsonWrite(cacheWriter) })
  }
  Process { id: urlOpener }

  Process {
    id: avatarIndexer
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) return
        try {
          var ids = JSON.parse(raw)
          if (!Array.isArray(ids) || ids.length === 0) return
          var nextMap = ({})
          for (var k in root.cachedAvatars) nextMap[k] = root.cachedAvatars[k]
          var changed = false
          for (var i = 0; i < ids.length; i++) {
            var id = String(ids[i] || "")
            if (/^\d{1,12}$/.test(id) && !nextMap[id]) {
              nextMap[id] = "file://" + root.avatarCacheDir + "/" + id + ".png"
              changed = true
            }
          }
          if (changed) {
            root.cachedAvatars = nextMap
            root.avatarRevision++
          }
        } catch (e) {}
      }
    }
  }

  Process {
    id: avatarProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) return
        try {
          var parsed = JSON.parse(raw)
          if (Array.isArray(parsed)) root.pendingEvictedAvatarIds = parsed
        } catch (e) {}
      }
    }
    onExited: function(exitCode) {
      var job = root.activeAvatarJob
      var evicted = Array.isArray(root.pendingEvictedAvatarIds) ? root.pendingEvictedAvatarIds : []
      root.activeAvatarJob = null
      root.pendingEvictedAvatarIds = []
      if (job) {
        if (exitCode === 0) {
          var nextMap = ({})
          for (var k in root.cachedAvatars) nextMap[k] = root.cachedAvatars[k]
          for (var ei = 0; ei < evicted.length; ei++) {
            var evId = String(evicted[ei] || "")
            if (evId && evId !== job.id) delete nextMap[evId]
          }
          nextMap[job.id] = "file://" + job.destPath
          root.cachedAvatars = nextMap
          root.avatarRevision++
        } else {
          var nextFail = ({})
          for (var fk in root.failedAvatarIds) nextFail[fk] = root.failedAvatarIds[fk]
          nextFail[job.id] = true
          root.failedAvatarIds = nextFail
        }
      }
      Qt.callLater(root.processNextAvatar)
    }
  }

  // Fixed HTTPS official WTT static JSON endpoints with explicit timeout and size caps.
  Process {
    id: singlesProc
    command: [
      "curl", "-fsS", "--http1.1", "--compressed",
      "--max-time", "15",
      "--max-filesize", String(Model.MAX_RESPONSE_BYTES),
      "--retry", "2", "--retry-all-errors", "--retry-delay", "1",
      "-A", "omarchy-omarping/1.0",
      Model.SINGLES_URL
    ]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.pendingSinglesResult = Model.parseSinglesResponse(String(text || ""))
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0 && (!root.pendingSinglesResult || !root.pendingSinglesResult.ok))
        root.pendingSinglesResult = { ok: false, error: "curl_" + exitCode }
      root.singlesLoading = false
      root.singlesBatchDone = true
      root.finalizeFetchBatch()
    }
  }

  Process {
    id: doublesProc
    command: [
      "curl", "-fsS", "--http1.1", "--compressed",
      "--max-time", "15",
      "--max-filesize", String(Model.MAX_RESPONSE_BYTES),
      "--retry", "2", "--retry-all-errors", "--retry-delay", "1",
      "-A", "omarchy-omarping/1.0",
      Model.DOUBLES_URL
    ]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.pendingDoublesResult = Model.parseDoublesResponse(String(text || ""))
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0 && (!root.pendingDoublesResult || !root.pendingDoublesResult.ok))
        root.pendingDoublesResult = { ok: false, error: "curl_" + exitCode }
      root.doublesLoading = false
      root.doublesBatchDone = true
      root.finalizeFetchBatch()
    }
  }

  // Background refresh timer runs ONLY when the user explicitly opts in.
  Timer {
    id: autoRefreshTimer
    interval: Model.AUTO_REFRESH_INTERVAL_MS
    repeat: true
    running: root.autoRefreshEnabled
    onTriggered: root.refresh()
  }

  readonly property int listPaneWidth: Style.space(456)
  readonly property int drawerPaneWidth: Style.space(252)
  readonly property int drawerGap: Style.spacing.panelGap

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    bar: root.bar
    owner: root.barIdentity
    open: false
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(
      root.profileVisible
        ? (root.listPaneWidth + root.drawerPaneWidth + root.drawerGap + Style.spacing.hairline + panel.padding * 2)
        : (root.listPaneWidth + panel.padding * 2)
    )
    contentHeight: panel.cappedContentHeight(mainColumn.implicitHeight + panel.padding * 2 + Style.space(4))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: searchField.activeFocus

      property bool handledReturn: false

      // Layered Esc: shortcuts help -> pinned/preview profile drawer -> search filter -> panel close.
      onCloseRequested: {
        if (root.shortcutsHelpOpen) {
          root.shortcutsHelpOpen = false
        } else if (root.profileVisible) {
          root.clearProfilePreview()
        } else if (root.searchQuery !== "") {
          root.searchQuery = ""
          searchField.text = ""
        } else {
          root.close()
        }
      }
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) root.cycleEvent(dx)
      }
      // Enter pins the profile drawer for the highlighted row; Space toggles favorite.
      onReturnRequested: {
        handledReturn = true
        Qt.callLater(function() { keyCatcher.handledReturn = false })
        if (root.cursorIndex >= 0 && root.cursorIndex < root.filteredEntries.length)
          root.pinProfileForRow(root.filteredEntries[root.cursorIndex])
      }
      onActivateRequested: function(modifiers) {
        if (handledReturn) {
          handledReturn = false
          return
        }
        if (root.cursorIndex >= 0 && root.cursorIndex < root.filteredEntries.length)
          root.togglePin(root.filteredEntries[root.cursorIndex].key)
      }
      onTextKey: function(ch, modifiers) {
        if (modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return
        if (ch === "/") {
          searchField.forceActiveFocus()
        } else if (ch === "r" || ch === "R") {
          root.refresh()
        } else if (ch === "p" || ch === "P") {
          root.pinnedOnly = !root.pinnedOnly
          root.cursorIndex = -1
        } else if (ch === "?") {
          root.shortcutsHelpOpen = !root.shortcutsHelpOpen
        } else if (ch >= "1" && ch <= "5") {
          root.selectEvent(Model.EVENTS[parseInt(ch, 10) - 1])
        }
      }

      Item {
        id: splitRoot
        anchors.fill: parent

        // ---- Adaptive Profile Drawer (opens on left when bar icon is on right, keeping list stationary)
        ProfileDrawer {
          id: profileDrawer
          visible: root.profileVisible
          width: Math.min(root.drawerPaneWidth, Math.max(Style.space(180), splitRoot.width - mainPane.width - root.drawerGap - Style.spacing.hairline))
          anchors.top: parent.top
          anchors.bottom: parent.bottom
          anchors.left: root.drawerOnLeft ? parent.left : undefined
          anchors.right: root.drawerOnLeft ? undefined : parent.right
          profile: root.activeProfile
          strings: strings
          pinned: root.profilePinned
          isFavorite: !!(root.activeProfile && root.pinnedMap[root.activeProfile.key])
          cachedAvatars: root.cachedAvatars
          avatarRevision: root.avatarRevision
          opacity: root.profileVisible ? 1 : 0
          scale: root.profileVisible ? 1 : 0.97

          Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
          Behavior on scale {
            NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }

          onCloseRequested: root.clearProfilePreview()
          onToggleFavoriteRequested: function(entryKey) { root.togglePin(entryKey) }
          onSelectRelatedRequested: function(ev, key) { root.jumpToRelated(ev, key) }
          onOpenProfileUrlRequested: function(url) { root.openExternalProfileUrl(url) }
          onPointerHoveredChanged: function(isHovered) {
            root.drawerHovered = isHovered
            if (isHovered) hoverLeaveTimer.stop()
            else root.scheduleHoverClear()
          }
        }

        // ---- Vertical separator between list pane and profile drawer
        Rectangle {
          visible: root.profileVisible
          width: Style.spacing.hairline
          anchors.top: parent.top
          anchors.bottom: parent.bottom
          anchors.left: root.drawerOnLeft ? profileDrawer.right : mainPane.right
          anchors.leftMargin: Math.floor(root.drawerGap / 2)
          color: Commons.Color.popups.text
          opacity: 0.14
        }

        // ---- Main Rankings List Pane
        Item {
          id: mainPane
          width: root.profileVisible
            ? Math.min(root.listPaneWidth, Math.max(Style.space(320), splitRoot.width - root.drawerPaneWidth - root.drawerGap - Style.spacing.hairline))
            : splitRoot.width
          height: mainColumn.implicitHeight
          anchors.top: parent.top
          anchors.right: root.drawerOnLeft ? parent.right : undefined
          anchors.left: root.drawerOnLeft ? undefined : parent.left

          Column {
            id: mainColumn
            width: parent.width
            spacing: Style.spacing.lg

            // ---- Header
            Item {
              width: parent.width
              height: Math.max(headerTitles.implicitHeight, headerActions.implicitHeight)

              Column {
                id: headerTitles
                anchors.left: parent.left
                anchors.right: headerActions.left
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xxs

                PlainText {
                  width: parent.width
                  text: strings.t("header.title")
                  font.pixelSize: Style.font.title
                  font.bold: true
                  elide: Text.ElideRight
                }

                PlainText {
                  width: parent.width
                  text: root.formatPublishLabel()
                  color: Commons.Color.muted
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }
              }

              Row {
                id: headerActions
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xs

                PanelActionButton {
                  id: shortcutsBtn
                  iconText: root.shortcutsHelpOpen ? "\u{F02D7}" : "\u{F0625}"
                  foreground: root.shortcutsHelpOpen ? Commons.Color.accent : Commons.Color.muted
                  hoverColor: Commons.Color.accent
                  outlined: root.shortcutsHelpOpen
                  tooltipText: strings.t("action.shortcuts")
                  onClicked: root.shortcutsHelpOpen = !root.shortcutsHelpOpen
                }

                PanelActionButton {
                  id: pinnedFilterBtn
                  iconText: root.pinnedOnly ? "\u{F0403}" : "\u{F0930}"
                  foreground: root.pinnedOnly ? Commons.Color.accent : Commons.Color.popups.text
                  hoverColor: Commons.Color.accent
                  outlined: root.pinnedOnly
                  tooltipText: root.pinnedOnly
                    ? strings.t("action.showAll")
                    : strings.t("action.pinnedAll").arg(Commons.I18n.formatNumber(root.totalPinnedCount))
                  onClicked: {
                    root.pinnedOnly = !root.pinnedOnly
                    root.cursorIndex = -1
                  }
                }

                Item {
                  width: refreshBtn.implicitWidth
                  height: refreshBtn.implicitHeight

                  PanelActionButton {
                    id: refreshBtn
                    anchors.centerIn: parent
                    iconText: "\u{F0450}"
                    foreground: Commons.Color.popups.text
                    hoverColor: Commons.Color.accent
                    enabled: !root.loading
                    tooltipText: strings.t("action.refresh")
                    onClicked: root.refresh()

                    RotationAnimator on rotation {
                      from: 0
                      to: 360
                      duration: Style.duration(900)
                      loops: Animation.Infinite
                      easing.type: Easing.Linear
                      running: root.loading && Style.duration(900) > 0
                      onRunningChanged: if (!running) refreshBtn.rotation = 0
                    }
                  }
                }
              }
            }

            // ---- Collapsible Keyboard Shortcuts Reference Strip
            BorderSurface {
              visible: root.shortcutsHelpOpen
              width: parent.width
              height: shortcutsText.implicitHeight + Style.spacing.md * 2
              radius: Style.cornerRadius
              color: Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
              borderSpec: Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent)

              PlainText {
                id: shortcutsText
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Style.spacing.md
                text: strings.t("shortcuts.guide")
                color: Commons.Color.muted
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }
            }

            // ---- Event tabs (MS / WS / MD / WD / XD) with subtle per-tab pinned badges
            Row {
              id: tabsRow
              width: parent.width
              spacing: Style.spacing.sm

              readonly property real tabWidth: Math.floor((width - spacing * (Model.EVENTS.length - 1)) / Model.EVENTS.length)

              Repeater {
                model: Model.EVENTS

                delegate: BorderSurface {
                  id: tabChip
                  required property string modelData
                  required property int index

                  readonly property bool selected: !root.pinnedOnly && root.selectedEvent === modelData
                  readonly property bool hovered: tabMouse.containsMouse
                  readonly property int tabPins: root.pinnedCountForEvent(modelData)

                  width: tabsRow.tabWidth
                  height: Style.spacing.controlHeight
                  radius: Style.cornerRadius
                  color: selected
                    ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent)
                    : (hovered ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent))
                  borderSpec: selected
                    ? Border.controlSpec("selected", Commons.Color.popups.text, Commons.Color.accent)
                    : (hovered
                      ? Border.controlSpec("hover-cursor", Commons.Color.popups.text, Commons.Color.accent)
                      : Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent))

                  Behavior on color { ColorAnimation { duration: Style.duration(80) } }

                  Row {
                    anchors.centerIn: parent
                    spacing: Style.spacing.xs

                    PlainText {
                      text: strings.t("event." + tabChip.modelData + ".short")
                      color: tabChip.selected ? Commons.Color.accent : Commons.Color.popups.text
                      font.pixelSize: Style.font.bodySmall
                      font.bold: tabChip.selected
                    }

                    Rectangle {
                      visible: tabChip.tabPins > 0
                      anchors.verticalCenter: parent.verticalCenter
                      width: Style.space(5)
                      height: Style.space(5)
                      radius: width / 2
                      color: Commons.Color.accent
                    }
                  }

                  MouseArea {
                    id: tabMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.selectEvent(tabChip.modelData)
                  }

                  PanelToolTip {
                    visible: tabMouse.containsMouse
                    text: tabChip.tabPins > 0
                      ? strings.t("event.tooltipWithPins")
                          .arg(strings.t("event." + tabChip.modelData + ".full"))
                          .arg(Commons.I18n.formatNumber(tabChip.tabPins))
                      : strings.t("event." + tabChip.modelData + ".full")
                  }
                }
              }
            }

            // ---- Search & filter field
            Item {
              width: parent.width
              height: searchField.implicitHeight

              TextField {
                id: searchField
                anchors.fill: parent
                foreground: Commons.Color.popups.text
                accent: Commons.Color.accent
                trailingPadding: clearSearchBtn.visible ? (clearSearchBtn.implicitWidth + Style.spacing.sm) : 0
                placeholderText: strings.t("search.placeholder")
                maximumLength: Model.MAX_QUERY_LEN
                onTextChanged: {
                  root.searchQuery = text
                  root.cursorIndex = -1
                }
                Keys.onEscapePressed: function(event) {
                  if (text !== "") {
                    text = ""
                    root.searchQuery = ""
                  } else {
                    searchField.focus = false
                    keyCatcher.forceActiveFocus()
                  }
                  event.accepted = true
                }
                Keys.onDownPressed: function(event) {
                  searchField.focus = false
                  keyCatcher.forceActiveFocus()
                  root.moveCursor(1)
                  event.accepted = true
                }
                Keys.onReturnPressed: function(event) {
                  searchField.focus = false
                  keyCatcher.forceActiveFocus()
                  event.accepted = true
                }
              }

              PanelActionButton {
                id: clearSearchBtn
                visible: searchField.text.length > 0
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.xs
                anchors.verticalCenter: parent.verticalCenter
                iconText: "\u{F0156}"
                fontSize: Style.font.iconSmall
                foreground: Commons.Color.muted
                hoverColor: Commons.Color.popups.text
                tooltipText: strings.t("search.clear")
                onClicked: {
                  searchField.text = ""
                  root.searchQuery = ""
                  keyCatcher.forceActiveFocus()
                }
              }
            }

            // ---- Inline warning banner when refresh failed but current view has cached data
            BorderSurface {
              visible: root.errorMessageKey !== "" && root.hasActiveViewData
              width: parent.width
              height: bannerRow.implicitHeight + Style.spacing.md * 2
              radius: Style.cornerRadius
              color: Util.alpha(Commons.Color.warning, 0.12)
              borderSpec: Border.controlSpec("normal", Commons.Color.warning, Commons.Color.warning)

              Item {
                id: bannerRow
                anchors.fill: parent
                anchors.margins: Style.spacing.md
                implicitHeight: Math.max(bannerText.implicitHeight, retryInlineBtn.implicitHeight)

                PlainText {
                  id: bannerText
                  anchors.left: parent.left
                  anchors.right: retryInlineBtn.left
                  anchors.rightMargin: Style.spacing.sm
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t(root.errorMessageKey)
                  color: Commons.Color.warning
                  font.pixelSize: Style.font.caption
                  wrapMode: Text.WordWrap
                }

                Button {
                  id: retryInlineBtn
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t("action.retry")
                  fontSize: Style.font.caption
                  onClicked: root.refresh()
                }
              }
            }

            // ---- Cross-event Pinned Mode subtitle strip
            Item {
              visible: root.pinnedOnly
              width: parent.width
              height: pinnedBannerText.implicitHeight

              PlainText {
                id: pinnedBannerText
                anchors.left: parent.left
                anchors.right: parent.right
                text: strings.t("header.allPinnedMode").arg(Commons.I18n.formatNumber(root.totalPinnedCount))
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
                font.bold: true
                elide: Text.ElideRight
              }
            }

            // ---- Table column header
            Item {
              visible: root.filteredEntries.length > 0
              width: parent.width
              height: Style.font.caption + Style.spacing.xs

              PlainText {
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.sm
                width: Style.space(30)
                text: strings.t("column.rank")
                color: Commons.Color.muted
                font.pixelSize: Style.font.caption
                horizontalAlignment: Text.AlignRight
              }

              PlainText {
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.sm + Style.space(36)
                width: Style.space(34)
                text: strings.t("column.delta")
                color: Commons.Color.muted
                font.pixelSize: Style.font.caption
                horizontalAlignment: Text.AlignHCenter
              }

              PlainText {
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.sm + Style.space(76)
                anchors.right: assocColHeader.left
                anchors.rightMargin: Style.spacing.sm
                text: strings.t("column.player")
                color: Commons.Color.muted
                font.pixelSize: Style.font.caption
              }

              PlainText {
                id: assocColHeader
                anchors.right: pointsColHeader.left
                anchors.rightMargin: Style.spacing.md
                width: Style.space(56)
                text: strings.t("column.assoc")
                color: Commons.Color.muted
                font.pixelSize: Style.font.caption
                horizontalAlignment: Text.AlignHCenter
              }

              PlainText {
                id: pointsColHeader
                anchors.right: parent.right
                anchors.rightMargin: Style.space(30)
                width: Style.space(50)
                text: strings.t("column.points")
                color: Commons.Color.muted
                font.pixelSize: Style.font.caption
                horizontalAlignment: Text.AlignRight
              }
            }

            // ---- Rankings ListView / Empty / Loading / Error surface
            Item {
              id: listContainer
              width: parent.width
              height: {
                var maxListH = Math.max(Style.space(220), Math.min(Style.space(390), panel.availableCardHeight > 0 ? panel.availableCardHeight - Style.space(220) : Style.space(390)))
                if (root.filteredEntries.length === 0) return root.profileVisible ? Math.min(maxListH, Style.space(300)) : Style.space(130)
                var naturalH = root.filteredEntries.length * Style.space(34) + Style.space(8)
                var minH = root.profileVisible ? Style.space(300) : Style.space(120)
                return Math.min(maxListH, Math.max(minH, naturalH))
              }

              HoverHandler {
                id: listHover
                onHoveredChanged: {
                  if (hovered) hoverLeaveTimer.stop()
                  else root.scheduleHoverClear()
                }
              }

              PointerMoveGate {
                id: hoverGate
                referenceItem: listView
              }

              ListView {
                id: listView
                anchors.fill: parent
                visible: root.filteredEntries.length > 0
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                spacing: Style.spacing.xxs
                model: root.filteredEntries

                WheelScroll {
                  flickable: listView
                  stepHeight: Style.space(34)
                  gate: hoverGate
                }

                delegate: Item {
                  id: rowWrapper
                  required property var modelData
                  required property int index

                  readonly property bool isProfileSelected: !!(root.pinnedProfileEntry && root.pinnedProfileEntry.key === modelData.key)

                  width: listView.width
                  height: rowSurface.height + (modelData.sectionDividerBefore ? Style.space(8) : 0)

                  // Subtle divider separating pinned favorites from the rest of the list.
                  Rectangle {
                    visible: rowWrapper.modelData.sectionDividerBefore
                    anchors.top: parent.top
                    anchors.topMargin: Style.spacing.xs
                    width: parent.width
                    height: Style.spacing.hairline
                    color: Commons.Color.popups.text
                    opacity: 0.16
                  }

                  CursorSurface {
                    id: rowSurface
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: Style.space(32)
                    foreground: Commons.Color.popups.text
                    accent: Commons.Color.accent
                    hasCursor: root.cursorIndex === rowWrapper.index || rowWrapper.isProfileSelected
                    current: rowWrapper.modelData.pinned || rowWrapper.isProfileSelected

                    MouseArea {
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onPositionChanged: function(mouse) {
                        if (hoverGate.moved(rowSurface, mouse)) {
                          root.cursorIndex = rowWrapper.index
                          root.scheduleHoverPreview(rowWrapper.modelData)
                        }
                      }
                      onClicked: {
                        root.cursorIndex = rowWrapper.index
                        root.pinProfileForRow(rowWrapper.modelData)
                        keyCatcher.forceActiveFocus()
                      }
                    }

                    // Rank number (#1 highlighted in theme accent)
                    PlainText {
                      id: rankText
                      anchors.left: parent.left
                      anchors.leftMargin: Style.spacing.sm
                      width: Style.space(30)
                      anchors.verticalCenter: parent.verticalCenter
                      text: Commons.I18n.formatNumber(rowWrapper.modelData.rank)
                      color: rowWrapper.modelData.rank === 1 ? Commons.Color.accent : Commons.Color.popups.text
                      font.pixelSize: Style.font.body
                      font.bold: rowWrapper.modelData.rank <= 3
                      horizontalAlignment: Text.AlignRight
                    }

                    // Movement delta (↑N / ↓N / NEW / ·)
                    PlainText {
                      id: deltaText
                      anchors.left: parent.left
                      anchors.leftMargin: Style.spacing.sm + Style.space(36)
                      width: Style.space(34)
                      anchors.verticalCenter: parent.verticalCenter
                      text: root.formatRankChangeText(rowWrapper.modelData.rankChange)
                      color: root.rankChangeColor(rowWrapper.modelData.rankChange)
                      font.pixelSize: Style.font.caption
                      font.bold: rowWrapper.modelData.rankChange !== 0
                      horizontalAlignment: Text.AlignHCenter
                    }

                    // Optional inline event badge (shown in cross-event "My Pinned" mode)
                    Rectangle {
                      id: eventPill
                      visible: rowWrapper.modelData.showEventBadge === true
                      anchors.left: parent.left
                      anchors.leftMargin: Style.spacing.sm + Style.space(76)
                      anchors.verticalCenter: parent.verticalCenter
                      width: visible ? (eventPillText.implicitWidth + Style.spacing.sm * 2) : 0
                      height: Style.space(18)
                      radius: Math.min(Style.cornerRadius, Style.space(4))
                      color: Util.alpha(Commons.Color.accent, 0.16)

                      PlainText {
                        id: eventPillText
                        anchors.centerIn: parent
                        text: strings.t("event." + rowWrapper.modelData.eventCode + ".short")
                        color: Commons.Color.accent
                        font.pixelSize: Style.font.caption
                        font.bold: true
                      }
                    }

                    // Player / pair name
                    PlainText {
                      id: nameText
                      anchors.left: eventPill.visible ? eventPill.right : parent.left
                      anchors.leftMargin: eventPill.visible ? Style.spacing.xs : (Style.spacing.sm + Style.space(76))
                      anchors.right: assocBadge.left
                      anchors.rightMargin: Style.spacing.sm
                      anchors.verticalCenter: parent.verticalCenter
                      text: rowWrapper.modelData.displayName
                      color: Commons.Color.popups.text
                      font.pixelSize: Style.font.body
                      font.bold: rowWrapper.modelData.pinned || rowWrapper.modelData.rank <= 3
                      elide: Text.ElideRight
                    }

                    // Association / country code pill with full localized name tooltip
                    Rectangle {
                      id: assocBadge
                      anchors.right: pointsText.left
                      anchors.rightMargin: Style.spacing.md
                      anchors.verticalCenter: parent.verticalCenter
                      width: Style.space(56)
                      height: Style.space(20)
                      radius: Math.min(Style.cornerRadius, Style.space(4))
                      color: Util.alpha(Commons.Color.popups.text, 0.08)

                      PlainText {
                        anchors.centerIn: parent
                        width: parent.width - Style.spacing.xs * 2
                        text: rowWrapper.modelData.countryCode || "—"
                        color: Commons.Color.muted
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                      }

                      HoverHandler { id: assocHover }

                      PanelToolTip {
                        visible: assocHover.hovered && rowWrapper.modelData.countryName !== ""
                        text: rowWrapper.modelData.countryName
                      }
                    }

                    // Ranking points
                    PlainText {
                      id: pointsText
                      anchors.right: pinBtn.left
                      anchors.rightMargin: Style.spacing.xs
                      anchors.verticalCenter: parent.verticalCenter
                      width: Style.space(50)
                      text: Commons.I18n.formatNumber(rowWrapper.modelData.points)
                      color: Commons.Color.popups.text
                      font.pixelSize: Style.font.bodySmall
                      horizontalAlignment: Text.AlignRight
                    }

                    // Favorite pin / unpin button
                    PanelActionButton {
                      id: pinBtn
                      anchors.right: parent.right
                      anchors.rightMargin: Style.spacing.xs
                      anchors.verticalCenter: parent.verticalCenter
                      iconText: rowWrapper.modelData.pinned ? "\u{F0403}" : "\u{F0930}"
                      fontSize: Style.font.iconSmall
                      foreground: rowWrapper.modelData.pinned ? Commons.Color.accent : Commons.Color.muted
                      hoverColor: Commons.Color.accent
                      opacity: (rowWrapper.modelData.pinned || rowSurface.hasCursor) ? 1.0 : 0.45
                      tooltipText: rowWrapper.modelData.pinned ? strings.t("action.unpin") : strings.t("action.pin")
                      onClicked: root.togglePin(rowWrapper.modelData.key)
                    }
                  }
                }
              }

              // Empty / Loading / Error placeholder
              Column {
                visible: root.filteredEntries.length === 0
                anchors.centerIn: parent
                width: parent.width - Style.spacing.panelPadding
                spacing: Style.spacing.md

                PlainText {
                  width: parent.width
                  horizontalAlignment: Text.AlignHCenter
                  wrapMode: Text.WordWrap
                  color: root.errorMessageKey !== "" && !root.hasActiveViewData ? Commons.Color.urgent : Commons.Color.muted
                  font.pixelSize: Style.font.body
                  text: {
                    if (root.loading && !root.hasActiveViewData) return strings.t("state.loading")
                    if (root.errorMessageKey !== "" && !root.hasActiveViewData) return strings.t(root.errorMessageKey)
                    if (root.pinnedOnly) return strings.t("state.noPinnedAny")
                    if (root.searchQuery !== "") return strings.t("state.noMatches")
                    return strings.t("state.empty")
                  }
                }

                Button {
                  visible: !root.loading && root.errorMessageKey !== "" && !root.hasActiveViewData
                  anchors.horizontalCenter: parent.horizontalCenter
                  text: strings.t("action.retry")
                  onClicked: root.refresh()
                }
              }
            }

            // ---- Footer divider
            Rectangle {
              width: parent.width
              height: Style.spacing.hairline
              color: Commons.Color.popups.text
              opacity: 0.14
            }

            // ---- Footer: status + explicit opt-in background auto-refresh toggle
            Item {
              width: parent.width
              height: Math.max(footerLeft.implicitHeight, footerRight.implicitHeight)

              Column {
                id: footerLeft
                anchors.left: parent.left
                anchors.right: footerRight.left
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xxs

                PlainText {
                  width: parent.width
                  text: root.formatFooterSummary()
                  color: Commons.Color.muted
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                PlainText {
                  width: parent.width
                  text: strings.t("footer.source")
                  color: Commons.Color.muted
                  opacity: 0.75
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }
              }

              Row {
                id: footerRight
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.sm

                PlainText {
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t("footer.autoRefresh")
                  color: Commons.Color.muted
                  font.pixelSize: Style.font.caption

                  MouseArea {
                    id: autoLabelMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleAutoRefresh()
                  }

                  PanelToolTip {
                    visible: autoLabelMouse.containsMouse
                    text: strings.t("footer.autoRefreshTooltip")
                  }
                }

                ToggleSwitch {
                  id: autoRefreshSwitch
                  anchors.verticalCenter: parent.verticalCenter
                  checked: root.autoRefreshEnabled
                  onToggled: root.toggleAutoRefresh()
                }
              }
            }
          }
        }
      }
    }
  }
}
