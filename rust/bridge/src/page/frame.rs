use loom_motion::{Curve, CurveKind};
use loom_runtime::{
    access::{Role, allowed, code_cells, offered_actions, segments, text_links, time_fields, tokens},
    page::AccessAction,
    display::{FillBlur, Op, SceneShader},
    host::Effect,
    model::{Frame, Value},
    page::Snapshot,
    values::Values,
};

pub(super) struct Writer(pub(super) Vec<u8>);

impl Writer {
    #[cfg(feature = "language-server")]
    pub(super) fn profile(&mut self, probe: loom_runtime::probe::Probe) -> Option<()> {
        let counts = probe.take();
        self.put(&counts.nanos.to_le_bytes())?;
        for (i, count) in counts.expressions.into_iter().enumerate().filter(|(_, c)| c.calls != 0) {
            self.count(i)?;
            self.u32(count.calls.try_into().ok()?)?;
            self.u32(count.evaluations.try_into().ok()?)?;
            self.put(&count.own_nanos.to_le_bytes())?;
            self.put(&count.total_nanos.to_le_bytes())?;
        }
        Some(())
    }

    pub(super) fn put(&mut self, data: &[u8]) -> Option<()> {
        if self.0.len().checked_add(data.len())? > 32 << 20 {
            return None;
        }
        self.0.extend_from_slice(data);
        Some(())
    }
    pub(super) fn byte(&mut self, n: u8) -> Option<()> {
        self.put(&[n])
    }
    pub(super) fn u32(&mut self, n: u32) -> Option<()> {
        self.put(&n.to_le_bytes())
    }
    pub(super) fn u64(&mut self, n: u64) -> Option<()> {
        self.put(&n.to_le_bytes())
    }
    pub(super) fn count(&mut self, n: usize) -> Option<()> {
        self.u32(n.try_into().ok()?)
    }
    pub(super) fn floats(&mut self, values: &[f64]) -> Option<()> {
        for &n in values {
            self.put(&n.to_le_bytes())?;
        }
        Some(())
    }
    pub(super) fn placements(&mut self, panels: &[(u64, [f64; 6])]) -> Option<()> {
        self.count(panels.len())?;
        for (id, matrix) in panels {
            self.u64(*id)?;
            self.count(matrix.len())?;
            self.floats(matrix)?;
        }
        Some(())
    }
    fn rect(&mut self, r: Frame) -> Option<()> {
        self.floats(&[r.x, r.y, r.width, r.height])
    }
    fn blob(&mut self, data: &[u8]) -> Option<()> {
        self.count(data.len())?;
        self.put(data)
    }
    pub(super) fn string(&mut self, s: &str) -> Option<()> {
        self.blob(s.as_bytes())
    }

    pub(super) fn fields(&mut self, count: usize) -> Option<()> {
        self.byte(7)?;
        self.count(count)
    }

    pub(super) fn number(&mut self, name: &str, n: f64) -> Option<()> {
        self.string(name)?;
        self.byte(4)?;
        self.floats(&[n])
    }

    pub(super) fn curve(&mut self, name: &str, curve: Curve) -> Option<()> {
        let (timing, points) = match curve.kind {
            CurveKind::Preset(preset) => (preset.name(), None),
            CurveKind::Bezier(points) => ("bezier", Some(points)),
            CurveKind::Spring { mass, stiffness, damping, spring_duration } => ("spring", Some([mass, stiffness, damping, spring_duration])),
        };
        let delay = Some(curve.delay).filter(|delay| *delay != 0.);
        self.string(name)?;
        self.fields(2 + usize::from(delay.is_some()) + usize::from(points.is_some()))?;
        self.number("duration", curve.duration)?;
        if let Some(delay) = delay {
            self.number("delay", delay)?;
        }
        self.string("timing")?;
        self.byte(5)?;
        self.string(timing)?;
        if let Some(points) = points {
            self.string("points")?;
            self.byte(6)?;
            self.count(4)?;
            for n in points {
                self.byte(4)?;
                self.floats(&[n])?;
            }
        }
        Some(())
    }

    pub(super) fn value(&mut self, values: Values<'_>, value: Value, depth: usize) -> Option<()> {
        if depth > 64 {
            return None;
        }
        match value {
            Value::Null => self.byte(0),
            Value::Bool(b) => self.byte(if b { 2 } else { 1 }),
            Value::Int(n) => {
                self.byte(3)?;
                self.put(&n.to_le_bytes())
            }
            Value::Double(n) => {
                self.byte(4)?;
                self.floats(&[n])
            }
            Value::String(id) => {
                self.byte(5)?;
                self.string(values.string(id).ok()?)
            }
            Value::List(range) => {
                let items = values.list(range).ok()?;
                self.byte(6)?;
                self.count(items.len())?;
                for &item in items {
                    self.value(values, item, depth + 1)?;
                }
                Some(())
            }
            Value::Record(id) => self.record(values, id, depth, &[]),
            Value::Spans(id) => {
                let spans = values.spans(id).ok()?;
                self.byte(8)?;
                self.string(values.string(spans.text).ok()?)?;
                self.byte(spans.plain as u8)?;
                self.count(spans.runs.len())?;
                for run in spans.runs {
                    self.u32(run.location)?;
                    self.u32(run.length)?;
                    self.value(values, run.attributes, depth + 1)?;
                }
                Some(())
            }
        }
    }
    fn record(&mut self, values: Values<'_>, id: u32, depth: usize, without: &[&str]) -> Option<()> {
        let (keys, items) = values.record(id).ok()?;
        let keeps = |key| without.is_empty() || !values.string(key).is_ok_and(|name| without.contains(&name));
        self.byte(7)?;
        self.count(keys.iter().filter(|&&key| keeps(key)).count())?;
        for (&key, &item) in keys.iter().zip(items).filter(|&(&key, _)| keeps(key)) {
            self.string(values.string(key).ok()?)?;
            self.value(values, item, depth + 1)?;
        }
        Some(())
    }
    pub(super) fn shader(&mut self, values: Values<'_>, spec: Value, shader: &SceneShader) -> Option<()> {
        match spec {
            Value::Record(id) => self.record(values, id, 0, &["args", "animatesArgs", "passes", "instances"])?,
            _ => self.value(values, spec, 0)?,
        }
        self.count(shader.passes.len() + shader.blurs.len())?;
        for pass in &shader.passes {
            if let Some(blur) = &pass.blur {
                self.blur(blur)?;
                continue;
            }
            self.string(pass.name.as_deref()?)?;
            self.singles(&pass.scale)?;
        }
        for blur in &shader.blurs {
            self.blur(blur)?;
        }
        if shader.placed.is_some() {
            return self.byte(2);
        }
        let Some(instances) = &shader.instances else { return self.byte(0) };
        if shader.glyph_atlas.is_none() {
            if shader.textures[0].is_some() {
                return self.byte(2);
            }
            let textures = values.lookup(spec, "textures").ok()?;
            let first = values.lookup(textures, "first").ok()?;
            if !matches!(values.lookup(first, "glyphs").ok()?, Value::String(_)) {
                return self.byte(2);
            }
        }
        self.byte(1)?;
        self.count(instances.len())?;
        for instance in instances.iter() {
            self.byte(instance.glyph.is_some().into())?;
            if let Some(glyph) = &instance.glyph {
                self.string(glyph)?;
            } else {
                self.u32(instance.cell.into())?;
            }
        }
        Some(())
    }
    fn blur(&mut self, blur: &FillBlur) -> Option<()> {
        self.string("")?;
        self.singles(&blur.scale)?;
        self.singles(&blur.radius)?;
        self.singles(&blur.within)?;
        self.u32(blur.flags)
    }
    fn singles(&mut self, values: &[f32]) -> Option<()> {
        values.iter().try_for_each(|value| self.put(&value.to_le_bytes()))
    }
    pub(super) fn args(&mut self, v: Values<'_>, args: &[Value]) -> Option<()> {
        self.count(args.len())?;
        for &value in args {
            self.value(v, value, 0)?;
        }
        Some(())
    }
    fn op(&mut self, op: Op) -> Option<()> {
        match op {
            Op::Fill {
                frame,
                color,
                radius,
                ellipse,
            } => {
                self.byte(0)?;
                self.rect(frame)?;
                self.floats(&color)?;
                self.floats(&[radius])?;
                self.byte(ellipse as u8)
            }
            Op::Corners { frame, color } => {
                self.byte(1)?;
                self.rect(frame)?;
                self.floats(&color)
            }
            Op::Stroke {
                frame,
                color,
                width,
                radius,
            } => {
                self.byte(2)?;
                self.rect(frame)?;
                self.floats(&color)?;
                self.floats(&[width, radius])
            }
            Op::Text {
                frame,
                color,
                align,
            } => {
                self.byte(3)?;
                self.rect(frame)?;
                self.floats(&color)?;
                self.byte(align as u8)
            }
            Op::Picture { frame, radius } => {
                self.byte(4)?;
                self.rect(frame)?;
                self.floats(&[radius])
            }
            Op::Vector {
                frame,
                picture,
                color,
                tint,
            } => {
                self.byte(5)?;
                self.rect(frame)?;
                self.u32(picture)?;
                self.floats(&color)?;
                self.byte(tint.is_some() as u8)?;
                if let Some(tint) = tint {
                    self.floats(&tint)?;
                }
                Some(())
            }
        }
    }
}

pub(super) fn encode(s: Snapshot<'_, '_>) -> Option<Vec<u8>> {
    if !s.display.is_complete() {
        return None;
    }
    let mut w = Writer(Vec::new());
    let session = s.session;
    let values = session.values();
    w.put(b"LPF1")?;
    header(&mut w, &s)?;
    w.count(s.display.layers.len())?;
    for (i, layer) in s.display.layers.iter().enumerate() {
        let item = session.instances().get(layer.instance as usize)?;
        w.u32(layer.instance)?;
        w.u64(item.identity.0)?;
        w.byte(item.kind)?;
        w.rect(layer.frame)?;
        w.rect(layer.clip)?;
        w.floats(&[layer.opacity])?;
        let pose = s.layout.pose(layer.element);
        w.floats(&pose.offset)?;
        w.floats(&pose.scale)?;
        w.floats(&[pose.rotation])?;
        w.byte(pose.flips as u8)?;
        let props = item.properties.slice(session.properties())?;
        let drawn = props.iter().filter(|p| p.action.is_none());
        w.count(drawn.clone().count())?;
        for p in drawn {
            w.put(&p.key.to_le_bytes())?;
            w.value(values, p.value, 0)?;
        }
        let ops = s.display.ops(i);
        w.count(ops.len())?;
        for &op in ops {
            w.op(op)?;
        }
    }
    effects(&mut w, session, false)?;
    access_rows(&mut w, &s)?;
    Some(w.0)
}

fn header(w: &mut Writer, s: &Snapshot<'_, '_>) -> Option<()> {
    w.u64(s.session_id)?;
    w.u64(s.revision)?;
    w.u64(s.resources)?;
    w.byte(s.moves_on as u8)?;
    w.byte(s.session.next_deadline().is_some() as u8)?;
    if let Some(due) = s.session.next_deadline() {
        w.floats(&[due])?;
    }
    Some(())
}

pub(super) fn effects(w: &mut Writer, session: &loom_runtime::session::Session<'_>, hosted: bool) -> Option<()> {
    let at = w.0.len();
    w.count(0)?;
    let count = effect_list(w, session, hosted, |_| false)?;
    w.0[at..at + 4].copy_from_slice(&u32::try_from(count).ok()?.to_le_bytes());
    Some(())
}

pub(super) fn effect_list(w: &mut Writer, session: &loom_runtime::session::Session<'_>, hosted: bool, mut is_taken: impl FnMut(&Effect) -> bool) -> Option<usize> {
    let values = session.values();
    let name = |id: u32| {
        session
            .document()
            .functions
            .get(id as usize)
            .and_then(|id| session.document().constants.string(*id))
    };
    let mut count = session.effects().len();
    let mut notified_scope = false;
    for effect in session.effects() {
        if is_taken(effect) {
            count -= 1;
            continue;
        }
        let input = if hosted && matches!(effect, Effect::Action { direct: true, .. } | Effect::Await { direct: true, .. } | Effect::Emit { direct: true, .. }) { 128 } else { 0 };
        match effect {
            Effect::Timer { id, schedule } => {
                w.byte(if schedule.is_some() { 5 } else { 6 })?;
                w.u64(*id)?;
                if let Some((kind, interval)) = schedule {
                    w.byte(*kind)?;
                    w.floats(&[*interval])?;
                }
            }
            Effect::Await {
                request,
                branch,
                function,
                args,
                deadline,
                ..
            } => {
                w.byte(input)?;
                w.u64(*request)?;
                w.byte(*branch)?;
                w.floats(&[*deadline])?;
                w.string(name(*function)?)?;
                w.args(values, args)?;
            }
            Effect::CancelAwait { request, branch } => {
                w.byte(1)?;
                w.u64(*request)?;
                w.byte(*branch)?;
            }
            Effect::Action { function, args, .. } => {
                let function = name(*function)?;
                if hosted && function == "time.cancelAwaits" && args.is_empty() {
                    count -= 1;
                    continue;
                }
                if hosted && let Some(scope) = session.active_document_scope() {
                    if function == "journal.print" {
                        count -= 1;
                        continue;
                    }
                    if function == "events.send" {
                        if !notified_scope && scope.pending_messages() > 0 {
                            notified_scope = true;
                            w.byte(2 | input)?;
                            w.string(function)?;
                            w.count(0)?;
                        } else {
                            count -= 1;
                        }
                        continue;
                    }
                }
                w.byte(2 | input)?;
                w.string(function)?;
                w.args(values, args)?;
            }
            Effect::ActionStopped(limit) => {
                w.byte(8)?;
                w.string(limit)?;
                w.count(0)?;
            }
            Effect::Emit { name, args, .. } | Effect::Handled { name, args } => {
                w.byte(if matches!(effect, Effect::Handled { .. }) { 7 } else { 3 | input })?;
                w.string(values.string(*name).ok()?)?;
                w.args(values, args)?;
            }
            Effect::Subscribe {
                slot,
                function,
                args,
                generation,
                ..
            } => {
                w.byte(4)?;
                w.u32(slot.0)?;
                w.u64(*generation)?;
                w.string(name(*function)?)?;
                w.args(values, args)?;
            }
        }
    }
    Some(count)
}

pub(super) fn host(s: Snapshot<'_, '_>) -> Option<Vec<u8>> {
    let mut w = Writer(b"LPH1".to_vec());
    header(&mut w, &s)?;
    effects(&mut w, s.session, false)?;
    Some(w.0)
}

fn access_rows(w: &mut Writer, s: &Snapshot<'_, '_>) -> Option<()> {
    w.count(s.access.len())?;
    for a in s.access {
        w.u32(a.instance)?;
        w.u32(a.element)?;
        w.u32(a.parent.unwrap_or(u32::MAX))?;
        w.byte(a.role as u8)?;
        w.string(&a.label)?;
        w.byte(a.value.is_some() as u8)?;
        if let Some(v) = &a.value {
            w.string(v)?;
        }
        w.byte(a.number.is_some() as u8)?;
        if let Some(n) = a.number {
            w.floats(&[n])?;
        }
        w.byte(a.on.map_or(0, |b| if b { 2 } else { 1 }))?;
        w.string(&a.help)?;
        w.byte(a.enabled as u8)?;
    }
    Some(())
}

pub(super) fn offers_text(row: &loom_runtime::access::Told, session: &loom_runtime::session::Session<'_>) -> bool {
    use loom_runtime::{access::ToldRole, layout::tree::Kind};
    let kind = || session.instances().get(row.instance as usize).and_then(|instance| Kind::from_code(instance.kind));
    !row.secret && row.part == 0 && matches!(row.role, ToldRole::Field | ToldRole::Area | ToldRole::Search)
        && !row.value.contains('\0') && matches!(kind(), Some(Kind::TextField | Kind::TokenField | Kind::SearchField))
}

pub(super) fn told(rows: &[loom_runtime::access::Told], nodes: &[loom_runtime::access::AccessNode], snapshot: loom_runtime::page::Snapshot<'_, '_>, scoped: bool, told_runs: &mut Vec<(u32, loom_text_tools::FieldTextRuns)>) -> Option<Vec<u8>> {
    let instances = snapshot.session.instances();
    let mut w = Writer(Vec::new());
    if scoped { w.u64(snapshot.revision)?; w.u32(0)?; }
    let composes = snapshot.layout.focused_field().is_some_and(|(_, field)| field.edit.marked().is_some());
    let mut fields = Vec::new();
    w.put(b"LPI1\x06")?;
    w.count(rows.len())?;
    for row in rows {
        w.byte(6)?;
        let numbers = |w: &mut Writer, all: &[f64]| all.iter().try_for_each(|&n| w.byte(4).and_then(|_| w.floats(&[n])));
        let frame = [row.frame.x, row.frame.y, row.frame.width, row.frame.height];
        if let Some(name) = &row.media {
            w.count(6)?;
            w.byte(5)?;
            w.string(name)?;
            w.byte(1 + u8::from(!row.is_enabled))?;
            numbers(&mut w, &frame)?;
            continue;
        }
        w.count(if row.scroll.is_some() { 18 } else { 16 + usize::from(row.link.is_some() || row.is_focused) })?;
        let identity = instances.get(row.instance as usize)?.identity.0 as i64;
        let mut flags = 0;
        if scoped {
            flags = u32::from(row.secret) << 15;
            if offers_text(row, snapshot.session) {
                fields.push(row.instance);
                flags |= 1 << 17 | u32::from(row.allowed.has(loom_runtime::access::Allowed::FOCUS) && !composes) << 13;
            }
        }
        for number in [identity, row.part.into(), row.role as i64, (row.allowed.0 | flags).into()] {
            w.byte(3)?;
            w.u64(number as u64)?;
        }
        for state in [Some(row.is_enabled), row.on, row.is_selected] {
            w.byte(state.map_or(0, |is_on| 1 + is_on as u8))?;
        }
        numbers(&mut w, &frame)?;
        w.byte(6)?;
        w.count(row.range.map_or(0, |range| range.len()))?;
        numbers(&mut w, row.range.as_ref().map_or(&[], |range| range))?;
        for text in [&row.label, &row.value, &row.help] {
            w.byte(5)?;
            w.string(text)?;
        }
        w.byte(6)?;
        w.count(row.actions.len())?;
        for (name, id) in &row.actions {
            if let Some(id) = id {
                w.byte(6)?;
                w.count(2)?;
                w.byte(5)?;
                w.string(id)?;
            }
            w.byte(5)?;
            w.string(name)?;
        }
        if let Some((jump, horizontal)) = row.scroll {
            numbers(&mut w, &[jump])?;
            w.byte(1 + u8::from(horizontal))?;
        } else if let Some(link) = &row.link {
            w.byte(5)?;
            w.string(link)?;
        } else if row.is_focused {
            w.byte(2)?;
        }
    }
    if scoped {
        let size = u32::try_from(w.0.len().checked_sub(12)?).ok()?;
        w.0[8..12].copy_from_slice(&size.to_le_bytes());
        let mut nodes = nodes.iter().filter(|n| n.role == Role::TextField);
        for field in fields {
            told_runs.push((field, super::interaction::write_speech(&mut w, &snapshot, nodes.find(|n| n.instance == field)?)?));
        }
    }
    Some(w.0)
}

pub(super) fn speech(speech: &loom_runtime::access::Speech) -> Option<Vec<u8>> {
    let mut w = Writer(b"LPA1".to_vec());
    w.count(speech.lines.len())?;
    for (part, text) in &speech.lines {
        w.u32(*part)?;
        w.string(text)?;
    }
    w.byte(speech.next.is_some() as u8)?;
    if let Some(next) = speech.next {
        w.floats(&[next])?;
    }
    Some(w.0)
}

pub(super) fn accessibility(s: Snapshot<'_, '_>) -> Option<Vec<u8>> {
    let mut w = Writer(b"LPX1".to_vec());
    w.u64(s.session_id)?;
    w.u64(s.revision)?;
    access_rows(&mut w, &s)?;
    let geometry: std::collections::HashMap<_, _> =
        s.display.layers.iter().map(|l| (l.instance, l)).collect();
    for node in s.access {
        w.u64(
            s.session
                .instances()
                .get(node.instance as usize)?
                .identity
                .0,
        )?;
        let layer = geometry.get(&node.instance);
        w.byte(layer.is_some() as u8)?;
        if let Some(layer) = layer {
            w.rect(layer.frame)?;
            w.rect(layer.clip)?;
        }
        w.byte(node.focused as u8)?;
        w.u32(allowed(s.session, node).ok()?.0)?;
        let bar = node.scroll_bar(s.layout);
        let actions = if node.has_actions() {
            offered_actions(s.session, s.layout, node.instance).ok()?
        } else {
            Vec::new()
        };
        w.count(actions.len())?;
        for action in actions {
            let (kind, index) = match action.action {
                AccessAction::Named(index) => (3, index),
                AccessAction::Swipe(place) => (4, place),
                AccessAction::MoveBack => (5, 0),
                AccessAction::MoveForward => (5, 1),
                AccessAction::Chart(index) => (13, index),
                AccessAction::Press
                | AccessAction::Menu(_) | AccessAction::SetSlider(_)
                | AccessAction::Increment
                | AccessAction::Decrement
                | AccessAction::ScrollTo(_)
                | AccessAction::Link(_)
                | AccessAction::Segment(_)
                | AccessAction::StepField(..)
                | AccessAction::SetField(..)
                | AccessAction::Token(_)
                | AccessAction::Reveal(_) => return None,
            };
            w.byte(kind)?;
            w.u32(index)?;
            w.string(&action.name)?;
        }
        let links = text_links(s.session, s.layout, node).ok()?;
        w.count(links.len())?;
        for link in links {
            w.count(link.range.start)?;
            w.count(link.range.len())?;
            w.string(&link.text)?;
            w.string(&link.target)?;
            w.byte(link.is_answered as u8)?;
        }
        let split = segments(s.session, s.layout, s.display.drawing(), node).ok()?;
        w.u32(split.allowed.0)?;
        w.count(split.items.len())?;
        for segment in split.items {
            w.string(&segment.title)?;
            w.byte(segment.is_selected as u8)?;
            w.byte(segment.frame.is_some() as u8)?;
            if let Some(frame) = segment.frame {
                w.rect(frame)?;
            }
        }
        if let Some(position) = bar {
            w.floats(&[position.page_percent()])?;
            w.byte(position.horizontal as u8)?;
        }
        if node.role == Role::CodeField {
            let cells = code_cells(s.session, s.layout, node).ok()?;
            w.u32(cells.allowed.0)?;
            w.count(cells.items.len())?;
            for cell in cells.items {
                w.string(&cell.label)?;
                w.string(&cell.value.map_or(String::new(), |digit| digit.to_string()))?;
                w.byte(cell.is_focused as u8)?;
                w.rect(cell.frame)?;
            }
        }
        if node.role == Role::TimePicker {
            let fields = time_fields(s.session, s.layout, node).ok()?;
            w.u32(fields.allowed.0)?;
            w.count(fields.items.len())?;
            for field in fields.items {
                w.string(&field.label)?;
                w.floats(&[field.value as f64, field.limit as f64])?;
                w.byte(field.is_focused as u8)?;
            }
        }
        if node.role == Role::Tokens {
            let tokens = tokens(s.session, s.layout, node).ok()?;
            w.u32(tokens.allowed.0)?;
            w.count(tokens.items.len())?;
            for token in tokens.items {
                w.string(&token.title)?;
                w.byte(token.is_selected as u8)?;
            }
        }
    }
    Some(w.0)
}
