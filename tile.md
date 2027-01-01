state rows = range(300)
state selected = -1
on select(id) { selected = id }
ScrollView {
    LazyGrid(columns: 3, spacing: 2, cellHeight: 40) {
        for row in rows key row {
            if row == selected { Rect().fill(.red) }
            else { ZStack { Rect().fill(.accent); Text("\(row)") }.fillWidth().fillHeight() }
        }
    }
}.fillWidth().fillHeight()
