import QtQuick
import qs.Commons
import qs.Commons as Commons

// Local PlainText helper so every plugin-owned Text sink strictly enforces
// Text.PlainText and never interprets untrusted network/state strings as
// Qt rich text or HTML.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.popups.text
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  renderType: Text.NativeRendering
}
