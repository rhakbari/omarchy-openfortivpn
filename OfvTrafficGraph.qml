import QtQuick
import qs.Commons

// One direction of tunnel throughput: a label and current rate above a filled
// sparkline of the recent history. The line scales to the busiest sample in
// view, so a quiet link still shows its shape.
Item {
  id: graph

  required property color foreground
  required property color dim
  required property color lineColor
  required property string fontFamily
  property string label: ""
  property string rateText: ""
  property var history: []
  property int samples: 60

  width: parent ? parent.width : 0
  implicitHeight: header.implicitHeight + Style.space(4) + plot.height

  onHistoryChanged: plot.requestPaint()
  onLineColorChanged: plot.requestPaint()

  Item {
    id: header
    width: parent.width
    implicitHeight: Math.max(labelText.implicitHeight, rateLabel.implicitHeight)

    Text {
      id: labelText
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      text: graph.label
      textFormat: Text.PlainText
      color: graph.dim
      font.family: graph.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    Text {
      id: rateLabel
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      text: graph.rateText
      textFormat: Text.PlainText
      color: graph.foreground
      font.family: graph.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  Canvas {
    id: plot
    anchors.top: header.bottom
    anchors.topMargin: Style.space(4)
    width: parent.width
    height: Style.space(22)
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var c = graph.lineColor
      // Faint plot area, so an idle or just-started graph reads as a graph.
      ctx.fillStyle = Qt.rgba(graph.dim.r, graph.dim.g, graph.dim.b, 0.10)
      ctx.fillRect(0, 0, width, height)

      var h = graph.history || []
      if (h.length === 0) return
      // Floor of 1 KB/s keeps background chatter from filling the plot.
      var peak = 1000
      for (var i = 0; i < h.length; i++) peak = Math.max(peak, h[i])

      var step = width / Math.max(1, graph.samples - 1)
      var x0 = width - (h.length - 1) * step
      var top = 2, bottom = height - 1, span = bottom - top
      ctx.beginPath()
      for (var j = 0; j < h.length; j++) {
        var x = x0 + j * step
        var y = bottom - (h[j] / peak) * span
        if (j === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y)
      }
      if (h.length === 1) ctx.lineTo(width, bottom - (h[0] / peak) * span)
      ctx.lineWidth = 1.5
      ctx.lineJoin = "round"
      ctx.strokeStyle = c
      ctx.stroke()

      ctx.lineTo(width, height)
      ctx.lineTo(x0, height)
      ctx.closePath()
      ctx.fillStyle = Qt.rgba(c.r, c.g, c.b, 0.18)
      ctx.fill()
    }
  }
}
