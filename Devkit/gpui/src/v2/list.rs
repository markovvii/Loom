use super::frame::{Record, Text, Texture, floats, scalar, word};
use anyhow::{Context, Result, ensure};
use gpui::{CornerCurve, DevicePixels, Size};
use std::rc::Rc;
use tiny_skia::Transform;

pub(super) type Area = [f32; 4];

const DEPTH: usize = 128;
const LIMIT: usize = 500_000;

#[derive(Clone)]
pub(super) enum Content {
    Plain,
    Group { end: usize, split: usize },
    Image(Rc<Texture>),
    Path { commands: Rc<[u8]>, local: Option<Area> },
    Text(Text),
}

#[derive(Clone)]
pub(super) struct Item {
    pub op: u32,
    at: usize,
    len: u32,
    curve: Option<CornerCurve>,
    content: Content,
    pub world: Option<Area>,
}

impl Item {
    fn byte_end(&self) -> usize {
        self.at + self.len as usize
    }

    pub fn group_end(&self) -> Option<usize> {
        match self.content {
            Content::Group { end, .. } => Some(end),
            _ => None,
        }
    }

    #[cfg(test)]
    fn local(&self) -> Option<Area> {
        match self.content {
            Content::Path { local, .. } => local,
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Run {
    pub old: usize,
    pub new: usize,
    pub count: usize,
}

#[derive(Default)]
pub(super) struct List {
    pub sequence: u64,
    pub items: Vec<Item>,
    pub casts: bool,
    pub reads_below: bool,
    below_count: usize,
    bytes: Vec<u8>,
    stack: Vec<Open>,
    indices: Vec<Group>,
}

const SHRINK_BYTES: usize = 16 * 1024;
pub(super) const SHRINK_LOW_FRAMES: u8 = 64;

#[derive(Default)]
struct LowUsage {
    frames: u8,
    peak: usize,
}

impl LowUsage {
    fn trim<T>(&mut self, active: &mut Vec<T>, spare: &mut Vec<T>) {
        let capacity = active.capacity().max(spare.capacity());
        if capacity * size_of::<T>() <= SHRINK_BYTES || active.len() > capacity / 4 {
            *self = Self::default();
            return;
        }
        self.peak = self.peak.max(active.len());
        self.frames += 1;
        if self.frames == SHRINK_LOW_FRAMES {
            let keep = (2 * self.peak).max(SHRINK_BYTES / 4 / size_of::<T>());
            active.shrink_to(keep);
            spare.shrink_to(keep);
            *self = Self::default();
        }
    }
}

#[derive(Default)]
pub(super) struct ListUsage {
    items: LowUsage,
    bytes: LowUsage,
}

impl ListUsage {
    pub fn trim(&mut self, active: &mut List, spare: &mut List) {
        self.items.trim(&mut active.items, &mut spare.items);
        self.bytes.trim(&mut active.bytes, &mut spare.bytes);
    }
}

#[derive(Clone, Copy)]
struct Space {
    matrix: Transform,
    clip: Area,
    clip_right: f32,
    clip_bottom: f32,
    aligned: bool,
}

impl Space {
    #[inline]
    fn new(matrix: Transform, clip: Area) -> Self {
        Self {
            matrix,
            clip,
            clip_right: clip[0] + clip[2],
            clip_bottom: clip[1] + clip[3],
            aligned: is_axis_aligned(matrix),
        }
    }
}

struct Group {
    start: usize,
    split: usize,
}

impl Group {
    fn new(start: usize) -> Self {
        Self { start, split: 0 }
    }

    fn mark_split(&mut self, items: &[Item], at: usize) -> Result<()> {
        ensure!(items[self.start].op == 66 && self.split == 0, "invalid mask");
        self.split = at;
        Ok(())
    }

    fn close(&self, items: &mut [Item], end: usize) -> Result<()> {
        let op = items[end].op;
        let parent = &mut items[self.start];
        ensure!(
            if op == 68 {
                parent.op == 66 && self.split != 0
            } else {
                parent.op + 1 == op
            },
            "unbalanced group"
        );
        parent.content = Content::Group { end, split: self.split };
        Ok(())
    }
}

struct Open {
    group: Group,
    outer: Space,
    bounds: Option<Area>,
}

#[inline]
fn is_axis_aligned(m: Transform) -> bool {
    m.kx == 0.
        && m.ky == 0.
        && m.sx > 0.
        && m.sy > 0.
        && m.tx.to_bits() != (-0.0f32).to_bits()
        && m.ty.to_bits() != (-0.0f32).to_bits()
}

#[inline(always)]
fn map_aligned(m: Transform, [x, y, w, h]: Area) -> Option<Area> {
    let left = m.sx * x + m.tx;
    let right = m.sx * (x + w) + m.tx;
    let top = m.sy * y + m.ty;
    let bottom = m.sy * (y + h) + m.ty;
    [left, top, right, bottom]
        .iter()
        .all(|v| v.is_finite())
        .then_some([left, top, right - left, bottom - top])
}

#[inline]
fn map_general(m: Transform, [x, y, w, h]: Area) -> Option<Area> {
    let span = |a: f32, b: f32, origin: f32| {
        let (p, q) = (a * x, a * (x + w));
        let (r, s) = (b * y, b * (y + h));
        (p.min(q) + r.min(s) + origin, p.max(q) + r.max(s) + origin)
    };
    let (left, right) = span(m.sx, m.kx, m.tx);
    let (top, bottom) = span(m.ky, m.sy, m.ty);
    [left, top, right, bottom]
        .iter()
        .all(|v| v.is_finite())
        .then_some([left, top, right - left, bottom - top])
}

#[inline(always)]
fn intersection_with(
    a: Area,
    b_left: f32,
    b_top: f32,
    b_right: f32,
    b_bottom: f32,
) -> Option<Area> {
    let (left, top) = (a[0].max(b_left), a[1].max(b_top));
    let right = (a[0] + a[2]).min(b_right);
    let bottom = (a[1] + a[3]).min(b_bottom);
    (right > left && bottom > top).then_some([left, top, right - left, bottom - top])
}

#[inline(never)]
fn map_clipped_general(space: &Space, area: Area) -> Option<Area> {
    if area[2] <= 0. || area[3] <= 0. {
        return None;
    }
    let mapped = map_general(space.matrix, area)?;
    intersection_with(
        mapped,
        space.clip[0],
        space.clip[1],
        space.clip_right,
        space.clip_bottom,
    )
}

#[inline(always)]
fn map_clipped(space: &Space, area: Area) -> Option<Area> {
    if space.aligned && area[2] > 0. && area[3] > 0. {
        let mapped = map_aligned(space.matrix, area)?;
        intersection_with(
            mapped,
            space.clip[0],
            space.clip[1],
            space.clip_right,
            space.clip_bottom,
        )
    } else {
        map_clipped_general(space, area)
    }
}

#[inline(always)]
fn union_areas(a: Area, b: Area) -> Area {
    let (left, top) = (a[0].min(b[0]), a[1].min(b[1]));
    let right = (a[0] + a[2]).max(b[0] + b[2]);
    let bottom = (a[1] + a[3]).max(b[1] + b[3]);
    [left, top, right - left, bottom - top]
}

#[inline]
fn union(a: Option<Area>, b: Option<Area>) -> Option<Area> {
    match (a, b) {
        (Some(a), Some(b)) => Some(union_areas(a, b)),
        (a, b) => a.or(b),
    }
}

#[inline]
pub(super) fn dilate([x, y, w, h]: Area, by: f32) -> Area {
    [x - by, y - by, w + 2. * by, h + 2. * by]
}

#[inline]
fn stretch(m: Transform) -> f32 {
    (m.sx.abs() + m.kx.abs()).max(m.ky.abs() + m.sy.abs())
}

fn path_area(p: &[u8], commands: &[u8]) -> Option<Area> {
    let mut iter = commands.as_chunks::<28>().0.iter();
    let (mut left, mut top, mut right, mut bottom);
    loop {
        let command = iter.next()?;
        match word(command, 0) {
            0 | 1 => {
                let [x, y] = floats(command, 4);
                (left, top, right, bottom) = (x.min(x), y.min(y), x.max(x), y.max(y));
                break;
            }
            2 => {
                let [x0, y0, x1, y1] = floats(command, 4);
                left = x0.min(x0).min(x1);
                top = y0.min(y0).min(y1);
                right = x0.max(x0).max(x1);
                bottom = y0.max(y0).max(y1);
                break;
            }
            3 => {
                let [x0, y0, x1, y1, x2, y2] = floats(command, 4);
                left = x0.min(x0).min(x1).min(x2);
                top = y0.min(y0).min(y1).min(y2);
                right = x0.max(x0).max(x1).max(x2);
                bottom = y0.max(y0).max(y1).max(y2);
                break;
            }
            _ => {}
        }
    }
    for command in iter {
        match word(command, 0) {
            0 | 1 => {
                let [x, y] = floats(command, 4);
                left = left.min(x);
                top = top.min(y);
                right = right.max(x);
                bottom = bottom.max(y);
            }
            2 => {
                let [x0, y0, x1, y1] = floats(command, 4);
                left = left.min(x0.min(x1));
                top = top.min(y0.min(y1));
                right = right.max(x0.max(x1));
                bottom = bottom.max(y0.max(y1));
            }
            3 => {
                let [x0, y0, x1, y1, x2, y2] = floats(command, 4);
                left = left.min(x0.min(x1).min(x2));
                top = top.min(y0.min(y1).min(y2));
                right = right.max(x0.max(x1).max(x2));
                bottom = bottom.max(y0.max(y1).max(y2));
            }
            _ => {}
        }
    }
    let margin = if word(p, 16) == 1 {
        scalar(p, 24).abs() * scalar(p, 40).max(1.)
    } else {
        0.
    };
    Some(dilate([left, top, right - left, bottom - top], margin + 1.))
}

#[inline(never)]
fn skip_clipped(
    items: &mut [Item],
    mut n: usize,
    base_depth: usize,
    casts: &mut bool,
    inner: &mut Vec<Group>,
) -> Result<usize> {
    inner.clear();
    while n < items.len() {
        let op = items[n].op;
        match op {
            op @ (7 | 9 | 11 | 66 | 70 | 72 | 74) => {
                ensure!(base_depth + inner.len() < DEPTH, "group nesting");
                inner.push(Group::new(n));
                if op == 70 {
                    *casts = true;
                }
            }
            67 => {
                inner.last_mut().context("invalid mask")?.mark_split(items, n)?;
            }
            op @ (8 | 10 | 12 | 68 | 71 | 73 | 75) => {
                let Some(group) = inner.pop() else {
                    ensure!(op == 8, "unbalanced group");
                    return Ok(n);
                };
                group.close(items, n)?;
                items[group.start].world = None;
                if op == 68 {
                    items[group.split].world = None;
                }
                items[n].world = None;
            }
            _ => items[n].world = None,
        }
        n += 1;
    }
    anyhow::bail!("missing pop")
}

pub(super) fn is_group(op: u32) -> bool {
    matches!(op, 7..=12 | 66..=68 | 70..=75)
}

impl List {
    pub fn bytes(&self) -> &[u8] {
        &self.bytes
    }

    pub fn raw(&self, i: usize) -> &[u8] {
        let item = &self.items[i];
        &self.bytes[item.at..item.byte_end()]
    }

    pub fn clear(&mut self) {
        self.items.clear();
        self.bytes.clear();
        self.reads_below = false;
        self.below_count = 0;
    }

    pub fn push(
        &mut self,
        op: u32,
        raw: &[u8],
        curve: Option<CornerCurve>,
        content: Content,
    ) -> Result<()> {
        ensure!(self.items.len() < LIMIT, "too many records");
        let len = u32::try_from(raw.len()).context("record too large")?;
        if matches!(op, 69 | 72) {
            self.below_count += 1;
            self.reads_below = true;
        }
        self.items.push(Item {
            op,
            at: self.bytes.len(),
            len,
            curve,
            world: None,
            content,
        });
        self.bytes.extend_from_slice(raw);
        Ok(())
    }

    pub fn keep(&mut self, from: &List, old: usize, count: usize) -> Result<Run> {
        let new = self.items.len();
        let end = old.checked_add(count).context("invalid kept range")?;
        ensure!(new + count <= LIMIT, "too many records");
        let kept = from.items.get(old..end).context("invalid kept range")?;
        let (Some(first), Some(last)) = (kept.first(), kept.last()) else {
            anyhow::bail!("empty kept range");
        };
        let (start, base) = (first.at, self.bytes.len());
        self.bytes
            .extend_from_slice(&from.bytes[start..last.byte_end()]);
        let whole = old == 0 && count == from.items.len();
        let delta = base.wrapping_sub(start);
        if from.reads_below && !whole {
            let mut below = 0;
            self.items.extend(kept.iter().map(|item| {
                below += matches!(item.op, 69 | 72) as usize;
                let mut next = item.clone();
                next.at = next.at.wrapping_add(delta);
                next
            }));
            if below != 0 {
                self.below_count += below;
                self.reads_below = true;
            }
        } else {
            if delta == 0 {
                self.items.extend_from_slice(kept);
            } else {
                self.items.extend(kept.iter().map(|item| {
                    let mut next = item.clone();
                    next.at = next.at.wrapping_add(delta);
                    next
                }));
            }
            if whole && from.below_count != 0 {
                self.below_count += from.below_count;
                self.reads_below = true;
            }
        }
        Ok(Run { old, new, count })
    }

    pub fn link(&mut self, viewport: Size<DevicePixels>, scale: f32) -> Result<()> {
        if self.items.is_empty() {
            self.casts = false;
            return Ok(());
        }
        let mut indices = std::mem::take(&mut self.indices);
        indices.clear();
        if self.reads_below {
            let result = self.link_without_bounds(&mut indices);
            indices.clear();
            self.indices = indices;
            return result;
        }
        let mut stack = std::mem::take(&mut self.stack);
        stack.clear();
        let result = self.link_with_bounds(viewport, scale, &mut stack, &mut indices);
        stack.clear();
        indices.clear();
        self.stack = stack;
        self.indices = indices;
        result
    }

    #[inline(never)]
    fn link_without_bounds(&mut self, stack: &mut Vec<Group>) -> Result<()> {
        self.casts = false;
        let items = self.items.as_mut_slice();
        for n in 0..items.len() {
            match items[n].op {
                7 | 9 | 11 | 66 | 70 | 72 | 74 => {
                    ensure!(stack.len() < DEPTH, "group nesting");
                    stack.push(Group::new(n));
                }
                67 => stack.last_mut().context("orphan mask content")?.mark_split(items, n)?,
                8 | 10 | 12 | 68 | 71 | 73 | 75 => {
                    stack.pop().context("orphan pop")?.close(items, n)?;
                }
                _ => {}
            }
        }
        ensure!(stack.is_empty(), "missing pop");
        Ok(())
    }

    fn link_with_bounds(
        &mut self,
        viewport: Size<DevicePixels>,
        scale: f32,
        stack: &mut Vec<Open>,
        skip_stack: &mut Vec<Group>,
    ) -> Result<()> {
        let mut space = Space::new(
            Transform::from_scale(scale, scale),
            [0., 0., viewport.width.0 as f32, viewport.height.0 as f32],
        );
        self.casts = false;
        let items = self.items.as_mut_slice();
        let bytes = self.bytes.as_slice();
        let mut bounds: Option<Area> = None;
        let mut n = 0;
        while n < items.len() {
            let op = items[n].op;
            let area = match op {
                3 => {
                    let item = &items[n];
                    let p = &bytes[item.at + 8..item.byte_end()];
                    let has_shadow = word(p, 60) & 255 != 0;
                    let area = floats::<4>(p, 0);
                    if !has_shadow {
                        area
                    } else {
                        let [dx, dy, blur, spread] = floats::<4>(p, 44);
                        let [x, y, w, h] = area;
                        let shadow =
                            dilate([x + dx, y + dy, w, h], spread.max(0.) + 3. * blur.max(0.));
                        union_areas(area, shadow)
                    }
                }
                4 | 64 | 65 | 69 => {
                    let item = &items[n];
                    floats::<4>(&bytes[item.at + 8..item.byte_end()], 0)
                }
                5 | 21 => {
                    let item = &items[n];
                    floats::<4>(&bytes[item.at + 8..item.byte_end()], 16)
                }
                6 => {
                    let item = &mut items[n];
                    let end = item.byte_end();
                    let Content::Path { commands, local } = &mut item.content else {
                        anyhow::bail!("missing path");
                    };
                    if local.is_none() {
                        let p = &bytes[item.at + 8..end];
                        *local = path_area(p, commands);
                    }
                    let Some(area) = *local else {
                        item.world = None;
                        n += 1;
                        continue;
                    };
                    area
                }
                7 => {
                    ensure!(stack.len() < DEPTH, "group nesting");
                    let item = &mut items[n];
                    let p = &bytes[item.at + 8..item.byte_end()];
                    if let Some(next_clip) = map_clipped(&space, floats::<4>(p, 0)) {
                        stack.push(Open {
                            group: Group::new(n),
                            outer: space,
                            bounds,
                        });
                        bounds = None;
                        space.clip = next_clip;
                        space.clip_right = next_clip[0] + next_clip[2];
                        space.clip_bottom = next_clip[1] + next_clip[3];
                        n += 1;
                    } else {
                        let close = skip_clipped(
                            items,
                            n + 1,
                            stack.len() + 1,
                            &mut self.casts,
                            skip_stack,
                        )?;
                        items[n].content = Content::Group { end: close, split: 0 };
                        items[n].world = None;
                        items[close].world = None;
                        n = close + 1;
                    }
                    continue;
                }
                9 | 11 | 66 | 70 | 72 | 74 => {
                    ensure!(stack.len() < DEPTH, "group nesting");
                    stack.push(Open {
                        group: Group::new(n),
                        outer: space,
                        bounds,
                    });
                    bounds = None;
                    let item = &mut items[n];
                    if op == 11 {
                        let [a, b, c, d, x, y] = floats(&bytes[item.at + 8..item.byte_end()], 0);
                        space.matrix = space.matrix.pre_concat(Transform::from_row(a, b, c, d, x, y));
                        space.aligned = is_axis_aligned(space.matrix);
                    } else if op == 70 {
                        let [dx, dy, blur] = floats::<3>(&bytes[item.at + 8..item.byte_end()], 0);
                        let reach = (3. * blur + dx.abs().max(dy.abs())) * stretch(space.matrix);
                        let next_clip = dilate(space.clip, reach.ceil() + 4.);
                        space.clip = next_clip;
                        space.clip_right = next_clip[0] + next_clip[2];
                        space.clip_bottom = next_clip[1] + next_clip[3];
                        self.casts = true;
                    }
                    n += 1;
                    continue;
                }
                67 => {
                    let open = stack.last_mut().context("orphan mask content")?;
                    open.group.mark_split(items, n)?;
                    n += 1;
                    continue;
                }
                8 | 10 | 12 | 68 | 71 | 73 | 75 => {
                    let open = stack.pop().context("orphan pop")?;
                    open.group.close(items, n)?;
                    let start = open.group.start;
                    let mut group_bounds = bounds;
                    if op == 71
                        && let Some(content) = group_bounds
                    {
                        let start_item = &items[start];
                        let p = &bytes[start_item.at + 8..start_item.byte_end()];
                        let [dx, dy, blur] = floats::<3>(p, 0);
                        let o = open.outer.matrix;
                        let by = [o.sx * dx + o.kx * dy, o.ky * dx + o.sy * dy];
                        let [x, y, w, h] = content;
                        let shadow = dilate(
                            [x + by[0], y + by[1], w, h],
                            (3. * blur * stretch(o)).ceil() + 4.,
                        );
                        group_bounds = intersection_with(
                            union_areas(content, shadow),
                            open.outer.clip[0],
                            open.outer.clip[1],
                            open.outer.clip_right,
                            open.outer.clip_bottom,
                        );
                    }
                    if op == 68 {
                        items[open.group.split].world = group_bounds;
                    }
                    items[start].world = group_bounds;
                    items[n].world = group_bounds;
                    bounds = if stack.is_empty() {
                        None
                    } else {
                        union(open.bounds, group_bounds)
                    };
                    space = open.outer;
                    n += 1;
                    continue;
                }
                _ => {
                    items[n].world = None;
                    n += 1;
                    continue;
                }
            };
            let world = map_clipped(&space, area);
            let item = &mut items[n];
            item.world = world;
            if let Some(w) = world
                && !stack.is_empty()
            {
                bounds = Some(bounds.map_or(w, |a| union_areas(a, w)));
            }
            n += 1;
        }
        ensure!(stack.is_empty(), "missing pop");
        Ok(())
    }

    pub fn record(&self, index: usize) -> Record<'_> {
        let item = &self.items[index];
        let mut record = Record::leaf(
            item.op,
            &self.bytes[item.at + 8..item.byte_end() - 4 * item.curve.is_some() as usize],
        );
        record.curve = item.curve.unwrap_or_default();
        record.end = index;
        match &item.content {
            Content::Plain => {}
            Content::Group { end, split } => {
                record.end = *end;
                record.split = *split;
            }
            Content::Image(image) => record.image = Some(image),
            Content::Path { commands, .. } => record.path = Some(commands),
            Content::Text(text) => record.text = Some(text),
        }
        record
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use gpui::size;

    fn raw(op: u32, payload: &[u32]) -> Vec<u8> {
        let len = 8 + payload.len() as u32 * 4;
        let mut out = Vec::with_capacity(len as usize);
        out.extend_from_slice(&op.to_le_bytes());
        out.extend_from_slice(&len.to_le_bytes());
        for word in payload {
            out.extend_from_slice(&word.to_le_bytes());
        }
        out
    }

    #[test]
    fn list_buffers_trim_independently_after_sustained_low_usage() {
        let mut usage = ListUsage::default();
        let mut active = List::default();
        let mut spare = List::default();
        for list in [&mut active, &mut spare] {
            list.items.reserve_exact(1024);
            list.bytes.reserve_exact(128 * 1024);
        }
        let record = raw(8, &[]);
        for _ in 0..512 {
            active.push(8, &record, None, Content::Plain).unwrap();
        }
        let items = active.items.capacity();
        let bytes = active.bytes.capacity();
        for _ in 1..SHRINK_LOW_FRAMES {
            usage.trim(&mut active, &mut spare);
        }
        assert_eq!(active.bytes.capacity(), bytes);
        active.bytes.resize(bytes / 4 + 1, 0);
        usage.trim(&mut active, &mut spare);
        active.bytes.truncate(8192);
        usage.trim(&mut active, &mut spare);
        active.bytes.truncate(512 * record.len());
        for _ in 2..SHRINK_LOW_FRAMES {
            usage.trim(&mut active, &mut spare);
        }
        assert_eq!(spare.bytes.capacity(), bytes);
        usage.trim(&mut active, &mut spare);
        for list in [&active, &spare] {
            assert_eq!(list.items.capacity(), items);
            assert!((8192..bytes).contains(&list.bytes.capacity()));
        }
        assert_eq!(active.raw(511), record);
    }

    #[test]
    fn record_borrows_kept_payload_and_resources_without_the_curve_word() {
        let mut original = List::default();
        let commands: Rc<[u8]> = Rc::from([1, 2, 3, 4]);
        let glyphs = Rc::new(Vec::new());
        let mut words = [0; 17];
        words[16] = 1;
        original.push(3, &raw(3, &words), Some(CornerCurve::Continuous), Content::Plain).unwrap();
        original.push(6, &raw(6, &[0; 12]), None, Content::Path { commands: commands.clone(), local: None }).unwrap();
        original.push(21, &raw(21, &[0; 8]), None, Content::Text(Text::Colored(glyphs.clone()))).unwrap();
        let mut kept = List::default();
        kept.push(9, &raw(9, &[1f32.to_bits()]), None, Content::Plain).unwrap();
        kept.keep(&original, 0, 3).unwrap();
        kept.push(10, &raw(10, &[]), None, Content::Plain).unwrap();
        kept.link(size(DevicePixels(64), DevicePixels(64)), 1.).unwrap();

        let record = kept.record(1);
        assert_eq!(kept.record(0).end, 4);
        assert_eq!(record.op, 3);
        assert_eq!(record.curve, CornerCurve::Continuous);
        assert!(std::ptr::eq(record.p, &kept.raw(1)[8..72]));
        assert!(Rc::ptr_eq(kept.record(2).path.unwrap(), &commands));
        let Some(Text::Colored(kept_glyphs)) = kept.record(3).text else { panic!() };
        assert!(Rc::ptr_eq(kept_glyphs, &glyphs));
    }

    #[test]
    fn kept_blends_still_link_and_validate_mask_groups() {
        let viewport = size(DevicePixels(64), DevicePixels(64));
        let mut original = List::default();
        for op in [72, 66, 67, 68, 73] {
            original.push(op, &raw(op, &[]), None, Content::Plain).unwrap();
        }
        original.link(viewport, 1.).unwrap();
        let mut next = List::default();
        next.keep(&original, 0, 5).unwrap();
        next.link(viewport, 2.).unwrap();
        assert!(next.reads_below);
        assert_eq!(next.record(0).end, 4);
        assert_eq!(next.record(1).split, 2);
        assert_eq!(next.record(1).end, 3);

        next.clear();
        next.keep(&original, 1, 3).unwrap();
        next.link(viewport, 1.).unwrap();
        assert!(!next.reads_below);
        assert_eq!(next.record(0).split, 1);

        next.clear();
        next.keep(&original, 0, 2).unwrap();
        next.keep(&original, 3, 2).unwrap();
        assert!(next.link(viewport, 1.).is_err());
    }

    #[test]
    fn kept_masks_rebuild_their_links_in_each_pass() -> Result<()> {
        let viewport = size(DevicePixels(64), DevicePixels(64));
        let mut original = List::default();
        let mut quad = [0; 16];
        quad[2..4].fill(8f32.to_bits());
        for op in [66, 66, 3, 67, 3, 68, 67, 3, 68] {
            let p: &[u32] = if op == 3 { &quad } else { &[] };
            original.push(op, &raw(op, p), None, Content::Plain)?;
        }
        original.link(viewport, 1.)?;

        let check = |list: &List, start: usize| {
            let outer = list.record(start);
            let inner = list.record(start + 1);
            assert_eq!((outer.split, outer.end), (start + 6, start + 8));
            assert_eq!((inner.split, inner.end), (start + 3, start + 5));
            for i in start + 2..=start + 8 {
                let record = list.record(i);
                assert_eq!((record.split, record.end), (0, i));
            }
        };
        let mut clipped = List::default();
        clipped.push(7, &raw(7, &[0; 8]), None, Content::Plain)?;
        clipped.keep(&original, 0, 9)?;
        clipped.push(8, &raw(8, &[]), None, Content::Plain)?;
        clipped.link(viewport, 1.)?;
        check(&clipped, 1);
        assert!(clipped.items.iter().all(|item| item.world.is_none()));

        let mut backdrop = List::default();
        backdrop.push(69, &raw(69, &[0; 17]), None, Content::Plain)?;
        backdrop.keep(&clipped, 3, 1)?;
        backdrop.keep(&clipped, 1, 9)?;
        backdrop.link(viewport, 1.)?;
        check(&backdrop, 2);

        let mut visible = List::default();
        visible.keep(&backdrop, 2, 9)?;
        visible.link(viewport, 1.)?;
        check(&visible, 0);
        assert_eq!(visible.items[0].world, Some([0., 0., 8., 8.]));

        for splits in [0, 2] {
            let mut invalid = List::default();
            invalid.push(7, &raw(7, &[0; 8]), None, Content::Plain)?;
            invalid.keep(&original, 0, 6)?;
            for _ in 0..splits {
                invalid.keep(&original, 6, 1)?;
            }
            invalid.keep(&original, 7, 2)?;
            invalid.push(8, &raw(8, &[]), None, Content::Plain)?;
            assert!(invalid.link(viewport, 1.).is_err());
        }
        Ok(())
    }

    #[test]
    fn link_reuses_stack_across_calls_and_errors() {
        let viewport = size(DevicePixels(64), DevicePixels(64));
        let mut list = List::default();
        list.push(9, &raw(9, &[0.5f32.to_bits()]), None, Content::Plain)
            .unwrap();
        list.push(10, &raw(10, &[]), None, Content::Plain)
            .unwrap();
        list.link(viewport, 1.).unwrap();
        let cap = list.stack.capacity();
        let ptr = list.stack.as_ptr();
        assert!(cap > 0);
        assert!(list.stack.is_empty());

        list.link(viewport, 1.).unwrap();
        assert_eq!(list.stack.capacity(), cap);
        assert_eq!(list.stack.as_ptr(), ptr);
        assert!(list.stack.is_empty());

        list.push(9, &raw(9, &[0.5f32.to_bits()]), None, Content::Plain)
            .unwrap();
        assert!(list.link(viewport, 1.).is_err());
        assert_eq!(list.stack.capacity(), cap);
        assert_eq!(list.stack.as_ptr(), ptr);
        assert!(list.stack.is_empty());
    }

    #[test]
    fn reads_below_tracks_push_keep_and_clear_incrementally() {
        let viewport = size(DevicePixels(64), DevicePixels(64));
        let mut list = List::default();
        assert!(!list.reads_below);
        assert_eq!(list.below_count, 0);

        list.push(69, &raw(69, &[]), None, Content::Plain).unwrap();
        assert!(list.reads_below);
        assert_eq!(list.below_count, 1);

        list.push(72, &raw(72, &[]), None, Content::Plain).unwrap();
        list.push(73, &raw(73, &[]), None, Content::Plain).unwrap();
        assert_eq!(list.below_count, 2);

        let mut kept_all = List::default();
        kept_all.keep(&list, 0, 3).unwrap();
        assert!(kept_all.reads_below);
        assert_eq!(kept_all.below_count, 2);

        let mut kept_none = List::default();
        kept_none.keep(&list, 2, 1).unwrap();
        assert!(!kept_none.reads_below);
        assert_eq!(kept_none.below_count, 0);

        let mut kept_one = List::default();
        kept_one.keep(&list, 1, 2).unwrap();
        assert!(kept_one.reads_below);
        assert_eq!(kept_one.below_count, 1);
        kept_one.link(viewport, 1.).unwrap();
        assert!(kept_one.reads_below);

        kept_all.clear();
        assert!(!kept_all.reads_below);
        assert_eq!(kept_all.below_count, 0);
    }

    #[test]
    fn path_local_area_is_deferred_when_tracking_bounds_is_skipped() {
        let viewport = size(DevicePixels(100), DevicePixels(100));
        let mut commands = Vec::new();
        for (op, x, y) in [(0u32, 10f32, 12f32), (1, 30., 12.), (1, 30., 40.)] {
            commands.extend_from_slice(&op.to_le_bytes());
            commands.extend_from_slice(&x.to_le_bytes());
            commands.extend_from_slice(&y.to_le_bytes());
            commands.extend_from_slice(&[0u8; 16]);
        }
        let path: Rc<[u8]> = Rc::from(commands);
        let mut path_payload = vec![0u32; 15];
        path_payload[4] = 1;
        path_payload[6] = 2f32.to_bits();
        path_payload[10] = 1f32.to_bits();
        let quad_payload = [
            4f32.to_bits(),
            6f32.to_bits(),
            20f32.to_bits(),
            10f32.to_bits(),
            0,
            0,
            0,
            0,
            0xffffffff,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
        ];

        let mut with_backdrop = List::default();
        with_backdrop
            .push(3, &raw(3, &quad_payload), None, Content::Plain)
            .unwrap();
        with_backdrop
            .push(6, &raw(6, &path_payload), None, Content::Path { commands: path, local: None })
            .unwrap();
        with_backdrop
            .push(69, &raw(69, &[0; 17]), None, Content::Plain)
            .unwrap();
        assert!(with_backdrop.items[0].local().is_none());
        assert!(with_backdrop.items[1].local().is_none());

        with_backdrop.link(viewport, 1.).unwrap();
        assert!(with_backdrop.items[0].local().is_none());
        assert!(with_backdrop.items[1].local().is_none());
        assert!(with_backdrop.items[0].world.is_none());
        assert!(with_backdrop.items[1].world.is_none());

        let mut without_backdrop = List::default();
        without_backdrop.keep(&with_backdrop, 0, 2).unwrap();
        assert!(!without_backdrop.reads_below);
        assert!(without_backdrop.items[1].local().is_none());
        without_backdrop.link(viewport, 1.).unwrap();
        assert_eq!(without_backdrop.items[0].world, Some([4., 6., 20., 10.]));
        assert_eq!(without_backdrop.items[1].local(), Some([7., 9., 26., 34.]));
        assert_eq!(without_backdrop.items[1].world, Some([7., 9., 26., 34.]));
    }

    #[test]
    fn link_and_keep_preserve_clipped_paths_groups_and_reads_below() {
        let viewport = size(DevicePixels(100), DevicePixels(100));
        let mut cmds = Vec::new();
        for (op, pts) in [
            (4u32, [0f32; 6]),
            (0, [10., 12., 0., 0., 0., 0.]),
            (2, [20., 8., 30., 18., 0., 0.]),
            (3, [15., 30., 40., 25., 5., 40.]),
        ] {
            cmds.extend_from_slice(&op.to_le_bytes());
            for v in pts {
                cmds.extend_from_slice(&v.to_le_bytes());
            }
        }
        let path: Rc<[u8]> = Rc::from(cmds);
        let mut path_payload = [0u32; 15];
        path_payload[4] = 1;
        path_payload[6] = 2f32.to_bits();
        path_payload[10] = 1.5f32.to_bits();
        let quad = [
            4f32.to_bits(),
            6f32.to_bits(),
            20f32.to_bits(),
            10f32.to_bits(),
            0,
            0,
            0,
            0,
            0xffffffff,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
        ];
        let mut list = List::default();
        list.push(7, &raw(7, &[200f32.to_bits(), 200f32.to_bits(), 20f32.to_bits(), 20f32.to_bits(), 0, 0, 0, 0]), None, Content::Plain).unwrap();
        list.push(11, &raw(11, &[0f32.to_bits(), 1f32.to_bits(), (-1f32).to_bits(), 0f32.to_bits(), 5f32.to_bits(), 5f32.to_bits()]), None, Content::Plain).unwrap();
        list.push(70, &raw(70, &[2f32.to_bits(), 3f32.to_bits(), 4f32.to_bits(), 0xff, 0]), None, Content::Plain).unwrap();
        list.push(66, &raw(66, &[]), None, Content::Plain).unwrap();
        list.push(6, &raw(6, &path_payload), None, Content::Path { commands: path.clone(), local: None }).unwrap();
        list.push(67, &raw(67, &[]), None, Content::Plain).unwrap();
        list.push(3, &raw(3, &quad), None, Content::Plain).unwrap();
        list.push(68, &raw(68, &[]), None, Content::Plain).unwrap();
        list.push(71, &raw(71, &[]), None, Content::Plain).unwrap();
        list.push(12, &raw(12, &[]), None, Content::Plain).unwrap();
        list.push(8, &raw(8, &[]), None, Content::Plain).unwrap();
        list.push(3, &raw(3, &quad), None, Content::Plain).unwrap();
        list.link(viewport, 1.).unwrap();

        assert!(list.casts);
        assert_eq!(list.record(0).end, 10);
        assert_eq!(list.record(3).split, 5);
        assert_eq!(list.record(3).end, 7);
        assert!(list.items[4].local().is_none());
        assert!(list.items[4].world.is_none());
        assert!(list.items[5].world.is_none());
        assert_eq!(list.items[11].world, Some([4., 6., 20., 10.]));

        list.link(size(DevicePixels(2), DevicePixels(2)), 1.).unwrap();
        assert!(list.items[11].world.is_none());

        let mut kept = List::default();
        kept.push(3, &raw(3, &quad), None, Content::Plain).unwrap();
        kept.keep(&list, 4, 1).unwrap();
        kept.link(viewport, 1.).unwrap();
        assert_eq!(kept.items[1].local(), Some([1., 4., 43., 40.]));
        assert_eq!(kept.items[1].world, Some([1., 4., 43., 40.]));

        let mut below = List::default();
        below.push(69, &raw(69, &[0; 17]), None, Content::Plain).unwrap();
        below.push(70, &raw(70, &[0, 0, 2f32.to_bits(), 0xff, 0]), None, Content::Plain).unwrap();
        below.push(3, &raw(3, &quad), None, Content::Plain).unwrap();
        below.push(71, &raw(71, &[]), None, Content::Plain).unwrap();
        below.link(viewport, 1.).unwrap();
        assert!(below.reads_below);
        assert!(!below.casts);
        assert_eq!(below.record(1).end, 3);

        let mut slice_plain = List::default();
        slice_plain.push(3, &raw(3, &quad), None, Content::Plain).unwrap();
        slice_plain.keep(&below, 1, 3).unwrap();
        assert!(!slice_plain.reads_below);
        assert_eq!(slice_plain.below_count, 0);
        slice_plain.link(viewport, 1.).unwrap();
        assert!(slice_plain.casts);
        assert_eq!(slice_plain.items[2].world, Some([4., 6., 20., 10.]));

        let mut slice_below = List::default();
        slice_below.push(3, &raw(3, &quad), None, Content::Plain).unwrap();
        slice_below.keep(&below, 0, 1).unwrap();
        assert!(slice_below.reads_below);
        assert_eq!(slice_below.below_count, 1);

        let neg_zero = Transform::from_row(1., 0., 0., 1., -0.0, 0.0);
        let wide = [-100., -100., 200., 200.];
        let mapped = map_clipped(&Space::new(neg_zero, wide), [-0.0, 1., 2., 3.]).unwrap();
        assert_eq!(mapped[0].to_bits(), 0.0f32.to_bits());
        assert_eq!(
            map_general(Transform::from_scale(2., 2.), [1., 2., f32::NAN, 3.]),
            Some([2., 4., 0., 6.])
        );
        assert!(
            map_clipped(
                &Space::new(Transform::from_scale(2., 2.), wide),
                [1., 2., f32::NAN, 3.]
            )
            .is_none()
        );
        assert!(
            map_clipped(
                &Space::new(Transform::from_row(0., 1., -1., 0., 10., 20.), wide),
                [1., 2., 3., 4.]
            )
            .is_some()
        );
    }
}
