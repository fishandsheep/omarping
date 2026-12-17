import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property var profile: null
  property var strings: null
  property bool pinned: false
  property bool isFavorite: false
  property var cachedAvatars: ({})
  property int avatarRevision: 0
  property string _lastProfileKey: ""

  onProfileChanged: {
    var nextKey = profile ? String(profile.key || "") : ""
    if (nextKey !== _lastProfileKey) {
      _lastProfileKey = nextKey
      drawerFlick.contentY = 0
    }
  }

  signal closeRequested()
  signal toggleFavoriteRequested(string entryKey)
  signal selectRelatedRequested(string eventCode, string entryKey)
  signal openProfileUrlRequested(string url)
  signal pointerHoveredChanged(bool isHovered)

  readonly property bool containsPointer: drawerHover.hovered

  onContainsPointerChanged: pointerHoveredChanged(containsPointer)

  function resolvedAvatarSource(ittfId) {
    // Depend on avatarRevision so bindings re-evaluate once a download completes.
    var _rev = root.avatarRevision
    var id = String(ittfId || "")
    if (!id || !root.cachedAvatars) return ""
    return root.cachedAvatars[id] || ""
  }

  function formatDelta(change) {
    if (!root.strings) return ""
    if (change === null || change === undefined) return root.strings.t("rank.new")
    if (change > 0) return "\u2191" + Commons.I18n.formatNumber(change)
    if (change < 0) return "\u2193" + Commons.I18n.formatNumber(Math.abs(change))
    return "\u00B7"
  }

  function deltaColor(change) {
    if (change === null || change === undefined) return Commons.Color.warning
    if (change > 0) return Commons.Color.accent
    if (change < 0) return Commons.Color.urgent
    return Commons.Color.muted
  }

  function t(key) {
    return root.strings ? root.strings.t(key) : key
  }

  HoverHandler {
    id: drawerHover
  }

  Flickable {
    id: drawerFlick
    anchors.fill: parent
    clip: true
    contentWidth: width
    contentHeight: drawerColumn.implicitHeight
    boundsBehavior: Flickable.StopAtBounds

    WheelScroll {
      flickable: drawerFlick
      stepHeight: Style.space(28)
    }

    Column {
      id: drawerColumn
      width: drawerFlick.width
      spacing: Style.spacing.sm

      // ---- Status bar (Preview vs Pinned + Close button)
      Item {
        width: parent.width
        height: Math.max(statusChip.implicitHeight, closeDrawerBtn.implicitHeight)

        Row {
          id: statusChip
          anchors.left: parent.left
          anchors.right: closeDrawerBtn.left
          anchors.rightMargin: Style.spacing.xs
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xs

          PlainText {
            anchors.verticalCenter: parent.verticalCenter
            text: root.pinned ? "\u{F0403}" : "\u{F0930}"
            color: root.pinned ? Commons.Color.accent : Commons.Color.muted
            font.pixelSize: Style.font.caption
          }

          PlainText {
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(0, parent.width - Style.space(18))
            text: root.pinned ? root.t("profile.pinnedHint") : root.t("profile.previewHint")
            color: root.pinned ? Commons.Color.accent : Commons.Color.muted
            font.pixelSize: Style.font.caption
            font.bold: root.pinned
            elide: Text.ElideRight
          }
        }

        PanelActionButton {
          id: closeDrawerBtn
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          iconText: "\u{F0156}"
          fontSize: Style.font.iconSmall
          foreground: Commons.Color.muted
          hoverColor: Commons.Color.popups.text
          tooltipText: root.t("profile.close")
          onClicked: root.closeRequested()
        }
      }

      // ---- Avatar(s) + Name + Association
      Column {
        width: parent.width
        spacing: Style.spacing.sm

        Row {
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.spacing.md

          Repeater {
            model: root.profile ? root.profile.players : []

            delegate: BorderSurface {
              id: avatarFrame
              required property var modelData

              readonly property real frameSize: (root.profile && root.profile.isDoubles) ? Style.space(60) : Style.space(76)
              readonly property string localSource: root.resolvedAvatarSource(modelData.id)

              width: frameSize
              height: frameSize
              radius: Style.cornerRadius > 0 ? Math.min(frameSize / 2, Style.cornerRadius * 2) : 0
              color: Util.alpha(Commons.Color.accent, 0.14)
              borderSpec: Border.controlSpec("normal", Commons.Color.accent, Commons.Color.accent)

              Item {
                anchors.fill: parent
                anchors.margins: Style.spacing.hairline
                clip: true

                PlainText {
                  anchors.centerIn: parent
                  visible: avatarImg.status !== Image.Ready
                  text: avatarFrame.modelData.initials || "?"
                  color: Commons.Color.accent
                  font.pixelSize: (root.profile && root.profile.isDoubles) ? Style.font.heading : Style.font.display
                  font.bold: true
                }

                Image {
                  id: avatarImg
                  anchors.fill: parent
                  source: avatarFrame.localSource
                  asynchronous: true
                  cache: true
                  smooth: true
                  mipmap: true
                  fillMode: Image.PreserveAspectCrop
                  verticalAlignment: Image.AlignTop
                  sourceSize: Qt.size(Math.round(avatarFrame.frameSize * 2), Math.round(avatarFrame.frameSize * 2))
                  opacity: status === Image.Ready ? 1 : 0
                  Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
                }
              }
            }
          }
        }

        PlainText {
          width: parent.width
          text: root.profile ? root.profile.displayName : ""
          font.pixelSize: Style.font.subtitle
          font.bold: true
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
        }

        PlainText {
          visible: !!root.profile && root.profile.englishName !== "" && root.profile.englishName !== root.profile.displayName
          width: parent.width
          text: root.profile ? root.profile.englishName : ""
          color: Commons.Color.muted
          font.pixelSize: Style.font.caption
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
        }

        // Association + Age category pills
        Flow {
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.spacing.xs

          Rectangle {
            visible: !!root.profile && (root.profile.countryCode !== "" || root.profile.countryName !== "")
            width: assocLabel.implicitWidth + Style.spacing.md * 2
            height: Style.space(20)
            radius: Math.min(Style.cornerRadius, Style.space(4))
            color: Util.alpha(Commons.Color.popups.text, 0.08)

            PlainText {
              id: assocLabel
              anchors.centerIn: parent
              text: {
                if (!root.profile) return ""
                var code = root.profile.countryCode
                var name = root.profile.countryName
                if (code && name && name.toUpperCase() !== code) return code + " \u00B7 " + name
                return code || name
              }
              color: Commons.Color.popups.text
              font.pixelSize: Style.font.caption
            }
          }

          Rectangle {
            visible: !!root.profile && root.profile.ageCategory !== "" && root.profile.ageCategory !== "SEN"
            width: ageLabel.implicitWidth + Style.spacing.md * 2
            height: Style.space(20)
            radius: Math.min(Style.cornerRadius, Style.space(4))
            color: Util.alpha(Commons.Color.accent, 0.16)

            PlainText {
              id: ageLabel
              anchors.centerIn: parent
              text: root.profile ? root.profile.ageCategory : ""
              color: Commons.Color.accent
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }
      }

      // ---- Core Ranking Stats (2-column compact cards)
      Grid {
        width: parent.width
        columns: 2
        columnSpacing: Style.spacing.sm
        rowSpacing: Style.spacing.sm

        readonly property real cellWidth: Math.floor((width - columnSpacing) / 2)

        BorderSurface {
          width: parent.cellWidth
          height: rankStatCol.implicitHeight + Style.spacing.sm * 2
          radius: Style.cornerRadius
          color: Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
          borderSpec: Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent)

          Column {
            id: rankStatCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.spacing.md
            anchors.rightMargin: Style.spacing.md
            spacing: Style.spacing.xxs

            PlainText {
              text: root.t("profile.worldRank")
              color: Commons.Color.muted
              font.pixelSize: Style.font.caption
            }

            Row {
              spacing: Style.spacing.xs

              PlainText {
                text: root.profile ? ("#" + Commons.I18n.formatNumber(root.profile.rank)) : "—"
                color: (root.profile && root.profile.rank === 1) ? Commons.Color.accent : Commons.Color.popups.text
                font.pixelSize: Style.font.subtitle
                font.bold: true
              }

              PlainText {
                anchors.verticalCenter: parent.verticalCenter
                text: root.profile ? root.formatDelta(root.profile.rankChange) : ""
                color: root.profile ? root.deltaColor(root.profile.rankChange) : Commons.Color.muted
                font.pixelSize: Style.font.caption
                font.bold: true
              }
            }
          }
        }

        BorderSurface {
          width: parent.cellWidth
          height: pointsStatCol.implicitHeight + Style.spacing.sm * 2
          radius: Style.cornerRadius
          color: Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
          borderSpec: Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent)

          Column {
            id: pointsStatCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.spacing.md
            anchors.rightMargin: Style.spacing.md
            spacing: Style.spacing.xxs

            PlainText {
              text: root.t("profile.points")
              color: Commons.Color.muted
              font.pixelSize: Style.font.caption
            }

            PlainText {
              text: root.profile ? Commons.I18n.formatNumber(root.profile.points) : "—"
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }
          }
        }
      }

      // ---- Previous rank + Points gap / lead breakdown
      BorderSurface {
        width: parent.width
        height: gapCol.implicitHeight + Style.spacing.sm * 2
        radius: Style.cornerRadius
        color: Style.normalFillFor(Commons.Color.popups.text, Commons.Color.accent)
        borderSpec: Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent)

        Column {
          id: gapCol
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: Style.spacing.md
          anchors.rightMargin: Style.spacing.md
          spacing: Style.spacing.xs

          PlainText {
            width: parent.width
            font.pixelSize: Style.font.caption
            color: Commons.Color.muted
            text: {
              if (!root.profile) return ""
              if (root.profile.previousRank)
                return root.t("profile.prevRank").arg(Commons.I18n.formatNumber(root.profile.previousRank))
              return root.t("profile.prevRankNew")
            }
            elide: Text.ElideRight
          }

          PlainText {
            visible: !!root.profile && root.profile.rank === 1 && root.profile.leadOverNext > 0
            width: parent.width
            font.pixelSize: Style.font.caption
            color: Commons.Color.accent
            text: root.profile
              ? root.t("profile.leadOverSecond").arg(Commons.I18n.formatNumber(root.profile.leadOverNext))
              : ""
            wrapMode: Text.WordWrap
          }

          PlainText {
            visible: !!root.profile && root.profile.rank > 1 && root.profile.aboveRank > 0
            width: parent.width
            font.pixelSize: Style.font.caption
            color: Commons.Color.popups.text
            text: root.profile
              ? root.t("profile.gapToAbove")
                  .arg(Commons.I18n.formatNumber(root.profile.aboveRank))
                  .arg(Commons.I18n.formatNumber(root.profile.gapToAbove))
              : ""
            wrapMode: Text.WordWrap
          }

          PlainText {
            visible: !!root.profile && root.profile.rank > 2 && root.profile.gapToFirst > 0
            width: parent.width
            font.pixelSize: Style.font.caption
            color: Commons.Color.muted
            text: root.profile
              ? root.t("profile.gapToFirst").arg(Commons.I18n.formatNumber(root.profile.gapToFirst))
              : ""
            wrapMode: Text.WordWrap
          }
        }
      }

      // ---- Cross-event combined rankings (MS/WS/MD/WD/XD)
      Column {
        visible: !!root.profile && root.profile.relatedRankings.length > 0
        width: parent.width
        spacing: Style.spacing.xs

        PlainText {
          text: root.t("profile.allRankings")
          color: Commons.Color.muted
          font.pixelSize: Style.font.caption
          font.bold: true
        }

        Repeater {
          model: root.profile ? root.profile.relatedRankings : []

          delegate: BorderSurface {
            id: relRow
            required property var modelData

            readonly property bool hovered: relMouse.containsMouse

            width: drawerColumn.width
            height: relContent.implicitHeight + Style.spacing.sm * 2
            radius: Style.cornerRadius
            color: modelData.isCurrent
              ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent)
              : (hovered ? Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent")
            borderSpec: modelData.isCurrent
              ? Border.controlSpec("selected", Commons.Color.popups.text, Commons.Color.accent)
              : Border.none()

            Item {
              id: relContent
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.margins: Style.spacing.sm
              implicitHeight: relTextCol.implicitHeight

              Column {
                id: relTextCol
                anchors.left: parent.left
                anchors.right: relPts.left
                anchors.rightMargin: Style.spacing.xs
                spacing: Style.spacing.xxs

                PlainText {
                  width: parent.width
                  text: root.t("profile.relatedRank")
                    .arg(root.t("event." + relRow.modelData.eventCode + ".short"))
                    .arg(Commons.I18n.formatNumber(relRow.modelData.rank))
                  color: relRow.modelData.isCurrent ? Commons.Color.accent : Commons.Color.popups.text
                  font.pixelSize: Style.font.bodySmall
                  font.bold: relRow.modelData.isCurrent
                  elide: Text.ElideRight
                }

                PlainText {
                  visible: relRow.modelData.partnerName !== ""
                  width: parent.width
                  text: relRow.modelData.partnerName
                  color: Commons.Color.muted
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }
              }

              PlainText {
                id: relPts
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: Commons.I18n.formatNumber(relRow.modelData.points)
                color: Commons.Color.muted
                font.pixelSize: Style.font.caption
              }
            }

            MouseArea {
              id: relMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.selectRelatedRequested(relRow.modelData.eventCode, relRow.modelData.key)
            }
          }
        }
      }

      // ---- Actions: Favorite pin + Official WTT profile link(s)
      Column {
        width: parent.width
        spacing: Style.spacing.xs

        Button {
          width: parent.width
          iconText: root.isFavorite ? "\u{F0403}" : "\u{F0930}"
          text: root.isFavorite ? root.t("action.unpin") : root.t("action.pin")
          selected: root.isFavorite
          fontSize: Style.font.bodySmall
          onClicked: if (root.profile) root.toggleFavoriteRequested(root.profile.key)
        }

        Repeater {
          model: root.profile ? root.profile.players : []

          delegate: Button {
            required property var modelData
            visible: modelData.profileUrl !== ""
            width: drawerColumn.width
            iconText: "\u{F03CC}"
            text: (root.profile && root.profile.isDoubles)
              ? root.t("profile.openPlayerWtt").arg(modelData.displayName)
              : root.t("profile.openWtt")
            fontSize: Style.font.bodySmall
            onClicked: root.openProfileUrlRequested(modelData.profileUrl)
          }
        }
      }
    }
  }

  // Subtle top scroll cue when drawer is scrolled down.
  Rectangle {
    anchors.top: parent.top
    anchors.left: parent.left
    anchors.right: parent.right
    height: Style.spacing.hairline
    color: Commons.Color.popups.text
    opacity: (drawerFlick.contentHeight > drawerFlick.height + 2 && !drawerFlick.atYBeginning) ? 0.18 : 0
    Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
  }

  // Subtle bottom scroll cue when more content lies below.
  Item {
    anchors.bottom: parent.bottom
    anchors.left: parent.left
    anchors.right: parent.right
    height: Style.space(18)
    visible: opacity > 0.01
    opacity: (drawerFlick.contentHeight > drawerFlick.height + 2 && !drawerFlick.atYEnd) ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }

    Rectangle {
      anchors.bottom: parent.bottom
      anchors.left: parent.left
      anchors.right: parent.right
      height: Style.spacing.hairline
      color: Commons.Color.popups.text
      opacity: 0.18
    }

    Rectangle {
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.spacing.xxs
      width: Style.space(28)
      height: Style.space(14)
      radius: height / 2
      color: Util.alpha(Commons.Color.popups.text, 0.12)

      PlainText {
        anchors.centerIn: parent
        text: "\u{F0140}"
        color: Commons.Color.muted
        font.pixelSize: Style.font.caption
      }
    }
  }
}
