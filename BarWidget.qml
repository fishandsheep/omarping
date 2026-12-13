import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "RankingsModel.js" as Model

BarWidget {
  id: root
  moduleName: "io.github.fishandsheep.omarping"

  // Exposed for preview/inspection (`omarchy agent look plugin --set ...`).
  property bool hasError: false
  property bool refreshing: panelLoader.item ? panelLoader.item.loading === true : false

  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    target.bar = root.bar
    target.anchorItem = button
    target.hostWidget = root
  }

  function open() {
    if (panelLoader.item) panelLoader.item.open()
  }

  function close() {
    if (panelLoader.item) panelLoader.item.close()
  }

  function toggle() {
    if (panelLoader.item) panelLoader.item.toggle()
  }

  function refresh() {
    if (panelLoader.item) panelLoader.item.refresh()
  }

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  onBarChanged: injectPanel()

  // Defer panel creation until the bar facade is attached so offscreen
  // widget previews (`omarchy agent look plugin`, where bar is null) render
  // the bar button cleanly without creating a layer-shell window.
  Loader {
    id: panelLoader
    active: root.bar !== null
    source: Qt.resolvedUrl("RankingsPanel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  readonly property bool isChineseLocale: Model.isChineseLanguage(Commons.I18n.language)
  readonly property var topEntryForTooltip: panelLoader.item ? panelLoader.item.selectedTopEntry : null
  readonly property string activeEventCode: panelLoader.item ? panelLoader.item.selectedEvent : "MS"
  readonly property string barTooltipText: Model.buildBarTooltip(
    strings.t("bar.tooltipTitle"),
    strings.t("event." + root.activeEventCode + ".short"),
    root.topEntryForTooltip,
    root.isChineseLocale
  )

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // Nerd Font Material Design table-tennis glyph (md-table_tennis, U+F0E68).
    text: "\u{F0E68}"
    slotSize: Style.bar.iconSlot
    active: root.hasError || (panelLoader.item ? (panelLoader.item.errorMessageKey !== "" && !panelLoader.item.hasAnyData) : false)
    tooltipText: root.opened ? "" : root.barTooltipText

    onPressed: function(mouseButton) {
      if (!root.bar) return
      if (mouseButton === Qt.MiddleButton) root.refresh()
      else root.toggle()
    }
  }
}
