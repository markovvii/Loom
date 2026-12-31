#!/bin/bash
set -eu
mkdir -p "$1"
cat > "$1/colour.loom" <<'L'
state tick = 0
ZStack(alignment: .topLeading) {
    Rect().gradient(colors: ["#ff3b30", "#ffcc00", "#34c759", "#007aff", "#af52de"], angle: 35).fillWidth().fillHeight()
    VStack(spacing: 12) {
        for i in range(0, 20) key i {
            Text("Hamburgefonstiv 0123456789 sharp words under the menu, line \(i), sharp words under the menu").font(size: 15, weight: "bold").color(i % 2 == 0 ? "#000000" : "#ffffff").lineLimit(1)
        }
    }.padding(8)
    if tick == 1 { Rect().fill("#000000").fillWidth().frame(height: 200).margin(top: 60) }
}.fillWidth().fillHeight()
L
cat > "$1/plain.loom" <<'L'
state tick = 0
Rect().fill("#ffffff").fillWidth().fillHeight()
L
cat > "$1/rows.loom" <<'L'
meta background = "clear"
state title = ""
VStack(alignment: .leading, spacing: 0) {
    for name, i in [title, "Reply", "Copy text", "Forward", "Pin", "Select", "Delete"] key i {
        HStack(spacing: 0) { Text(name).font(size: 13).color("#000000") }.padding(h: 14, v: 7)
    }
}.fillWidth().fillHeight(alignment: .top)
L
cat > "$1/page.loom" <<'L'
meta background = "clear"
state radius = 10
Rect().backdrop(material: "menu").fillWidth().fillHeight()
L
cat > "$1/tight.loom" <<'L'
meta background = "clear"
state radius = 10
Rect().backdrop(material: "menu").cornerRadius(radius).border("#00000033", 1).shadow(color: "black", radius: 8, x: 0, y: 0, opacity: 0.2).fillWidth().fillHeight()
L
cat > "$1/wide.loom" <<'L'
meta background = "clear"
state radius = 10
ZStack {
    Rect().backdrop(material: "menu").cornerRadius(radius).border("#00000033", 1).shadow(color: "black", radius: 8, x: 0, y: 0, opacity: 0.2).fillWidth().fillHeight()
}.padding(40).fillWidth().fillHeight()
L
