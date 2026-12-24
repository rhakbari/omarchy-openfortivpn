import QtQuick
import qs.Commons
import qs.Ui

// Labelled single-line input for the edit form.
Column {
  id: field

  required property color foreground
  required property color dim
  required property color accent
  required property string fontFamily
  property string label: ""
  property alias text: input.text
  property alias placeholder: input.placeholderText
  property alias password: input.password

  signal submitted()
  signal cancelled()

  function forceActiveFocus() { input.forceActiveFocus() }

  spacing: Style.space(3)

  Text {
    textFormat: Text.PlainText
    text: field.label
    color: field.dim
    font.family: field.fontFamily
    font.pixelSize: Style.font.caption
  }
  TextField {
    id: input
    width: parent.width
    foreground: field.foreground
    accent: field.accent
    font.family: field.fontFamily
    font.pixelSize: Style.font.body
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Escape) { field.cancelled(); event.accepted = true }
      else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { field.submitted(); event.accepted = true }
    }
  }
}
