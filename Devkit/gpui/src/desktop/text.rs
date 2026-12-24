use gpui::{
    Bounds, Font, FontFeatures, FontId, FontStyle, FontWeight, GlyphId, Hsla, LineLayout, Pixels, Point, ShapedGlyph, ShapedRun, SharedString,
    TextRun, Window, WindowTextSystem, fill, font, point, px, rgba, size,
};
use icu_properties::{CodePointMapData, props::BidiMirroringGlyph};
use icu_segmenter::{GraphemeClusterSegmenter, LineSegmenter};
use safer_ffi::prelude::*;
use std::{
    borrow::Cow,
    cell::{OnceCell, RefCell},
    collections::{HashMap, hash_map::DefaultHasher},
    hash::{Hash, Hasher},
    ops::Range,
    rc::Rc,
    sync::Arc,
};
use unicode_bidi::{BidiClass, BidiInfo, Level, ParagraphBidiInfo, ParagraphInfo};

const ELLIPSIS: &str = "\u{2026}";
const MAX_TEXT: usize = 1 << 20;
const RASTER_STEPS: f32 = 4.;
const EMOJI_STEPS: f32 = 2.;

#[derive(Clone, PartialEq)]
struct Style {
    font: Font,
    size: f32,
    color: Hsla,
    gap: f32,
    underline: bool,
    strike: bool,
    kern: f32,
    attachment: Option<f32>,
}

#[derive(PartialEq)]
struct Span {
    range: Range<usize>,
    style: Style,
}

struct Gap {
    glyph: usize,
    end: usize,
    width: f32,
}

struct Segment {
    x: f32,
    width: f32,
    start: usize,
    len: usize,
    text: SharedString,
    rtl: bool,
    layout: Option<Arc<LineLayout>>,
    styles: Vec<(usize, Style)>,
    gaps: Vec<Gap>,
    clusters: OnceCell<Vec<Cluster>>,
}

struct Cluster {
    index: usize,
    left: f32,
    right: f32,
    backward: bool,
    glyphs: u32,
}

impl Cluster {
    fn all(layout: &LineLayout, text: &str, rtl: bool) -> Vec<Self> {
        let mut clusters: Vec<Self> = vec![];
        for glyph in layout.runs.iter().flat_map(|r| r.glyphs.iter()) {
            if clusters.last().is_none_or(|last| last.index != glyph.index) {
                let left = glyph.position.x.into();
                if let Some(last) = clusters.last_mut() {
                    last.right = left;
                }
                clusters.push(Self { index: glyph.index, left, right: layout.width.into(), backward: rtl, glyphs: 1 });
            } else if let Some(last) = clusters.last_mut() {
                last.glyphs += 1;
            }
        }
        clusters.sort_by_key(|cluster| cluster.index);
        clusters.dedup_by(|next, kept| {
            if next.index != kept.index {
                return false;
            }
            kept.left = kept.left.min(next.left);
            kept.right = kept.right.max(next.right);
            kept.glyphs += next.glyphs;
            true
        });
        let touches = |a: f32, b: f32| (a - b).abs() < 0.01;
        for i in 0..clusters.len() {
            let first = text.get(clusters[i].index..).and_then(|rest| rest.chars().next());
            clusters[i].backward = if let Some(first) = first.filter(|c| c.is_alphanumeric()) {
                first.is_alphabetic() && right_to_left(first.encode_utf8(&mut [0; 4]))
            } else {
                rtl || clusters.get(i + 1).is_some_and(|next| touches(next.right, clusters[i].left))
                    || i > 0 && touches(clusters[i - 1].left, clusters[i].right)
            };
        }
        clusters
    }
}

#[derive(Clone, PartialEq, Debug)]
struct Row {
    range: Range<usize>,
    cut: Option<Range<usize>>,
}

struct Line {
    row: Row,
    width: f32,
    segments: Vec<Segment>,
    reach_left: f32,
    reach_top: f32,
    reach_right: f32,
    reach_bottom: f32,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LoomTextGlyph {
    left: f32,
    right: f32,
    start: u32,
    glyphs: u32,
    backwards: bool,
}

struct ReadingOrder {
    classes: Vec<BidiClass>,
    levels: Vec<Level>,
    paragraphs: Vec<ParagraphInfo>,
}

struct Source {
    key: u64,
    order: Option<Rc<ReadingOrder>>,
    text: String,
    spans: Vec<Span>,
    base: Style,
}

enum Storage {
    Plain,
    Saved(Rc<Source>),
    Piece(Rc<Block>, Vec<Pass>),
}

impl Storage {
    fn as_ref(&self) -> Option<&Source> {
        match self {
            Self::Saved(source) => Some(source),
            _ => None,
        }
    }
}

pub struct Block {
    lines: Vec<Rc<Line>>,
    source: Storage,
    ascent: f32,
    descent: f32,
}

enum Part {
    Whole,
    Bars,
    Glyphs(usize, Range<usize>),
}

struct Pass {
    line: usize,
    segment: usize,
    part: Part,
    clip: Option<Range<f32>>,
}

impl Part {
    fn styles<'a>(&self, segment: &'a Segment) -> &'a [(usize, Style)] {
        match self {
            Self::Glyphs(..) => &[],
            _ => &segment.styles,
        }
    }

    fn runs<'a>(&self, layout: &'a LineLayout) -> &'a [ShapedRun] {
        match self {
            Self::Whole => &layout.runs,
            Self::Bars => &[],
            Self::Glyphs(run, _) => &layout.runs[*run..*run + 1],
        }
    }

    fn glyphs<'a>(&self, run: &'a ShapedRun) -> &'a [ShapedGlyph] {
        match self {
            Self::Glyphs(_, range) => &run.glyphs[range.clone()],
            _ => &run.glyphs,
        }
    }
}

#[derive(Default)]
struct State {
    system: Option<Rc<WindowTextSystem>>,
    text: String,
    spans: Vec<Span>,
    base: Option<Style>,
    rows: Vec<Row>,
    clusters: Vec<LoomTextCluster>,
    breaks: Vec<u32>,
    features: HashMap<u32, Vec<String>>,
    blocks: HashMap<u32, Rc<Block>>,
    sources: HashMap<u64, Vec<u32>>,
    texts: HashMap<u64, u32>,
    next: u32,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::default();
}

pub fn install(system: Rc<WindowTextSystem>) {
    STATE.with_borrow_mut(|s| s.system = Some(system));
}

pub fn system() -> Option<Rc<WindowTextSystem>> {
    STATE.with_borrow(|s| s.system.clone())
}

pub fn block(id: u32) -> Option<Rc<Block>> {
    STATE.with_borrow(|s| s.blocks.get(&id).cloned())
}

pub fn count() -> u32 {
    STATE.with_borrow(|s| s.blocks.len() as u32)
}

pub fn reset() {
    STATE.with_borrow_mut(|s| {
        *s = State { system: s.system.take(), features: std::mem::take(&mut s.features), next: s.next, ..State::default() };
    });
}

fn f32_key(value: f32) -> u32 {
    if value == 0. { 0 } else { value.to_bits() }
}

fn source_key(text: &str, base: &Style) -> Option<u64> {
    let first = text.chars().next()?;
    let mut hasher = DefaultHasher::new();
    first.hash(&mut hasher);
    base.font.family.as_ref().hash(&mut hasher);
    f32_key(base.font.weight.0).hash(&mut hasher);
    (base.font.style == FontStyle::Italic).hash(&mut hasher);
    f32_key(base.size).hash(&mut hasher);
    f32_key(base.kern).hash(&mut hasher);
    Some(hasher.finish())
}

fn text_key(text: &str, spans: &[Span], base: &Style) -> u64 {
    let mut hasher = DefaultHasher::new();
    text.hash(&mut hasher);
    for (end, style) in spans.iter().map(|span| (span.range.end, &span.style)).chain([(text.len(), base)]) {
        let Hsla { h, s, l, a } = style.color;
        (end, [style.size, style.font.weight.0, h, s, l, a].map(f32_key)).hash(&mut hasher);
    }
    hasher.finish()
}

fn remove_source(s: &mut State, id: u32, block: &Block) {
    let Some(source) = block.source.as_ref() else { return };
    if s.texts.get(&source.key) == Some(&id) {
        s.texts.remove(&source.key);
    }
    if block.lines.len() > 2 && let Some(key) = source_key(&source.text, &source.base) {
        if let Some(ids) = s.sources.get_mut(&key) {
            if let Some(pos) = ids.iter().position(|&item| item == id) {
                ids.swap_remove(pos);
            }
            if ids.is_empty() {
                s.sources.remove(&key);
            }
        }
    }
}

pub fn finite(v: f32) -> f32 {
    if v.is_finite() { v.clamp(-1e6, 1e6) } else { 0. }
}

fn joins(c: char) -> bool {
    c.is_alphabetic() && matches!(c as u32, 0x600..=0x8ff | 0xfb50..=0xfdff | 0xfe70..=0xfefc)
}

fn is_mark(c: char) -> bool {
    matches!(c as u32, 0x610..=0x61a | 0x64b..=0x65f | 0x670 | 0x6d6..=0x6ed | 0x8d3..=0x8ff)
}

fn right_to_left(text: &str) -> bool {
    if text.is_ascii() {
        return false;
    }
    text.chars().any(|c| matches!(c as u32, 0x590..=0x8ff | 0x200f | 0xfb1d..=0xfdff | 0xfe70..=0xfefc | 0x10800..=0x10fff | 0x1e800..=0x1efff))
}

struct Shaper<'a> {
    system: &'a WindowTextSystem,
    text: &'a str,
    spans: &'a [Span],
    order: Option<Rc<ReadingOrder>>,
    has_tabs: bool,
}

impl<'a> Shaper<'a> {
    fn new(system: &'a WindowTextSystem, text: &'a str, spans: &'a [Span]) -> Self {
        let order = right_to_left(text).then(|| {
            let BidiInfo { original_classes, levels, paragraphs, .. } = BidiInfo::new(text, None);
            Rc::new(ReadingOrder { classes: original_classes, levels, paragraphs })
        });
        Self { system, text, spans, order, has_tabs: text.contains('\t') }
    }

    fn paragraph(&self, index: usize) -> Option<&ParagraphInfo> {
        let paragraphs = &self.order.as_ref()?.paragraphs;
        paragraphs.get(paragraphs.partition_point(|p| p.range.end <= index))
    }

    fn opens_right_to_left(&self, index: usize) -> bool {
        self.paragraph(index).is_some_and(|p| p.level.is_rtl())
    }

    fn visual_runs(&self, range: &Range<usize>) -> Vec<(Range<usize>, bool)> {
        let Some(order) = &self.order else { return vec![(range.clone(), false)] };
        let mut runs = Vec::new();
        let mut start = range.start;
        while start < range.end {
            let Some(paragraph) = self.paragraph(start) else { break };
            let end = range.end.min(paragraph.range.end);
            let levels = &order.levels[start..end];
            if paragraph.level.is_ltr() && levels.iter().all(|level| level.is_ltr()) {
                runs.push((start..end, false));
            } else {
                let line = ParagraphBidiInfo {
                    text: &self.text[start..end],
                    original_classes: order.classes[start..end].to_vec(),
                    levels: levels.to_vec(),
                    paragraph_level: paragraph.level,
                    is_pure_ltr: false,
                };
                let (resolved, visual) = line.visual_runs(0..line.text.len());
                runs.extend(visual.into_iter().map(|r| (start + r.start..start + r.end, resolved[r.start].is_rtl())));
            }
            start = end;
        }
        runs
    }

    fn unchanged(&self, known: &Source) -> usize {
        let mut text = self.text.bytes().zip(known.text.bytes()).take_while(|(a, b)| a == b).count();
        match (&self.order, &known.order) {
            (Some(new), Some(old)) => {
                if let Some(i) = new.levels[..text].iter().zip(&old.levels).position(|(a, b)| a != b) {
                    text = i;
                }
                for (a, b) in new.paragraphs.iter().zip(&old.paragraphs) {
                    if a.range.start >= text { break }
                    if a.level != b.level {
                        text = a.range.start;
                        break;
                    }
                }
            }
            (None, None) => {}
            _ => return 0,
        }
        let mut end = 0;
        for (a, b) in self.spans.iter().zip(&known.spans) {
            if a.style != b.style {
                break;
            }
            end = a.range.end.min(b.range.end);
            if a.range != b.range {
                break;
            }
        }
        let shared = text.min(end);
        (0..=shared).rev().find(|&i| self.text.is_char_boundary(i)).unwrap_or(0)
    }

    fn shape(&self, range: Range<usize>) -> Line {
        self.shape_after(0., range)
    }

    fn stop_tabs(&self, before: f32, segments: &mut [Segment]) {
        let mut logical: Vec<&mut Segment> = segments.iter_mut().collect();
        logical.sort_by_key(|s| s.start);
        let Some(first) = logical.first() else { return };
        let rtl = self.opens_right_to_left(first.start);
        let is_tab = |index: usize| self.text.as_bytes().get(index) == Some(&b'\t');
        let clusters: Vec<_> = logical.iter().flat_map(|s| match &s.layout {
            Some(layout) => Cluster::all(layout, &s.text, s.rtl).iter().map(|c| (s.start + c.index, c.right - c.left)).collect(),
            None => vec![(s.start, s.width)],
        }).collect();
        let mut gaps: Vec<_> = logical.iter().flat_map(|s| s.gaps.iter().map(|gap| (s.start + gap.end, gap.width))).collect();
        gaps.sort_by_key(|(end, _)| *end);
        let mut x = before;
        let mut grown = vec![];
        for (i, &(index, mut width)) in clusters.iter().enumerate() {
            if is_tab(index) {
                let word: f32 = clusters[i + 1..].iter().take_while(|(index, _)| !is_tab(*index)).map(|(_, width)| width).sum();
                let own = gaps.partition_point(|(end, _)| *end <= index);
                let gap: f32 = gaps[own..].iter().take_while(|(end, _)| *end == index + 1).map(|(_, width)| width).sum();
                let space = tab_advance(x, word, rtl) + gap;
                grown.push((index, space - width));
                width = space;
            }
            x += width;
        }
        for segment in logical {
            segment.widen(&grown);
        }
    }

    fn shape_after(&self, before: f32, range: Range<usize>) -> Line {
        if self.order.is_none() {
            let mut pieces = self.pieces(range.clone(), false);
            if self.has_tabs {
                self.stop_tabs(before, &mut pieces);
            }
            let mut x = 0.;
            for piece in &mut pieces {
                piece.x = x;
                x += piece.width;
            }
            return Line::new(Row { range, cut: None }, x, pieces);
        }
        let mut segments = Vec::<Segment>::new();
        for (run, rtl) in self.visual_runs(&range) {
            let mut pieces = self.pieces(run, rtl);
            if rtl {
                pieces.reverse();
            }
            segments.append(&mut pieces);
        }
        if self.has_tabs {
            self.stop_tabs(before, &mut segments);
        }
        let mut x = 0.;
        for segment in &mut segments {
            segment.x = x;
            x += segment.width;
        }
        segments.sort_by_key(|s| s.start);
        Line::new(Row { range, cut: None }, x, segments)
    }

    fn pieces(&self, range: Range<usize>, rtl: bool) -> Vec<Segment> {
        let mut segments = Vec::<Segment>::new();
        let turns = self.opens_right_to_left(range.start) != rtl;
        let gap = |span: &Span| if span.range.end > range.end || turns && span.range.end == range.end { 0. } else { span.style.gap };
        let style = |span: &Span| Style { gap: gap(span), ..span.style.clone() };
        let mut i = self.spans.partition_point(|s| s.range.end <= range.start);
        while i < self.spans.len() && self.spans[i].range.start < range.end {
            let first = &self.spans[i].style;
            let start = self.spans[i].range.start.max(range.start);
            let mut end = self.spans[i].range.end.min(range.end);
            if let Some(width) = first.attachment {
                let gaps = vec![Gap { glyph: usize::from(!rtl), end: end - start, width: gap(&self.spans[i]) }];
                let width = width + gaps[0].width;
                segments.push(Segment { x: 0., width, start, len: end - start, rtl, text: SharedString::default(), layout: None, styles: vec![], gaps, clusters: OnceCell::new() });
                i += 1;
                continue;
            }
            let mut styles = vec![(end - start, style(&self.spans[i]))];
            i += 1;
            while i < self.spans.len()
                && self.spans[i].range.start < range.end
                && self.spans[i].style.attachment.is_none()
                && self.spans[i].style.size == first.size
                && self.spans[i].style.kern == first.kern
            {
                end = self.spans[i].range.end.min(range.end);
                styles.push((end - start, style(&self.spans[i])));
                i += 1;
            }
            let text = &self.text[start..end];
            if !rtl || right_to_left(text) {
                let (before, after) = (self.letter_before(start), self.letter_after(end));
                segments.push(if before.is_empty() && after.is_empty() {
                    self.segment(text, start, rtl, styles)
                } else {
                    placed(text, start, rtl, self.layout_in_word(text, before, after, &styles), styles)
                });
                continue;
            }
            let ends: Vec<usize> = GraphemeClusterSegmenter::new().segment_str(text).collect();
            for pair in ends.windows(2) {
                let (end, mut style) = styles[styles.partition_point(|(end, _)| *end <= pair[0])].clone();
                if pair[1] != end {
                    style.gap = 0.;
                }
                segments.push(self.segment(&text[pair[0]..pair[1]], start + pair[0], rtl, vec![(pair[1] - pair[0], style)]));
            }
        }
        let last = self.spans.partition_point(|s| s.range.end < range.end);
        if let Some(first) = segments.first_mut()
            && let Some(span) = self.spans.get(last).filter(|s| turns && s.range.end == range.end && s.style.gap > 0.)
        {
            first.part(range.end, span.style.gap);
        }
        segments
    }

    fn cuts_word(&self, index: usize) -> bool {
        self.text[..index].ends_with(joins) && self.text[index..].starts_with(joins) && self.same_shaping_style(index)
    }

    fn same_shaping_style(&self, index: usize) -> bool {
        let [a, b] = [index - 1, index].map(|i| &self.spans[self.spans.partition_point(|s| s.range.end <= i)].style);
        a.font == b.font && a.size == b.size && a.kern == b.kern && a.attachment.is_none() && b.attachment.is_none()
    }

    fn letter_before(&self, index: usize) -> &str {
        if !self.cuts_word(index) {
            return "";
        }
        let mut start = index;
        for (i, c) in self.text[..index].char_indices().rev().take(8) {
            let end = i + c.len_utf8();
            if end != index && !self.same_shaping_style(end) {
                break;
            }
            if is_mark(c) {
                continue;
            }
            if !joins(c) {
                break;
            }
            let has_letter = start != index;
            start = i;
            if has_letter {
                break;
            }
        }
        &self.text[start..index]
    }

    fn letter_after(&self, index: usize) -> &str {
        if !self.cuts_word(index) {
            return "";
        }
        let (mut end, mut letters) = (index, 0);
        for (i, c) in self.text[index..].char_indices().take(8) {
            if i > 0 && !self.same_shaping_style(index + i) {
                break;
            }
            if !is_mark(c) {
                if letters == 2 || !joins(c) {
                    break;
                }
                letters += 1;
            }
            end = index + i + c.len_utf8();
        }
        &self.text[index..end]
    }

    fn layout_in_word(&self, text: &str, before: &str, after: &str, styles: &[(usize, Style)]) -> Arc<LineLayout> {
        let clean = clean_line(text);
        let line = if before.is_empty() && after.is_empty() {
            SharedString::from(clean.into_owned())
        } else {
            let mut combined = String::with_capacity(before.len() + clean.len() + after.len());
            combined.push_str(before);
            combined.push_str(clean.as_ref());
            combined.push_str(after);
            SharedString::from(combined)
        };
        let shape = |splits: &[usize]| {
            let mut runs = runs(styles, splits);
            runs[0].len += before.len();
            runs[styles.len() - 1].len += after.len();
            within(&self.system.layout_line(line.clone(), px(styles[0].1.size), &runs, None), &line, before.len()..before.len() + text.len())
        };
        let layout = shape(&[]);
        let splits = changes_inside_glyphs(&layout, styles);
        Arc::new(if splits.is_empty() { layout } else { shape(&splits) })
    }

    fn segment(&self, text: &str, start: usize, rtl: bool, styles: Vec<(usize, Style)>) -> Segment {
        let layout = if rtl && !right_to_left(text) {
            self.layout(&text.chars().map(mirrored).collect::<String>(), &styles)
        } else {
            self.layout(text, &styles)
        };
        placed(text, start, rtl, layout, styles)
    }

    fn layout(&self, text: &str, styles: &[(usize, Style)]) -> Arc<LineLayout> {
        let clean = clean_line(text);
        let size = px(styles[0].1.size);
        if let [(len, style)] = styles {
            let run = [plain_run(*len, &style.font)];
            self.system.layout_line(clean, size, &run, None)
        } else if styles.len() <= 4 {
            let mut from = 0;
            let buf: [TextRun; 4] = std::array::from_fn(|i| {
                let (end, style) = styles.get(i).unwrap_or(&styles[0]);
                let len = if i < styles.len() { *end - std::mem::replace(&mut from, *end) } else { 0 };
                plain_run(len, &style.font)
            });
            let mut layout = self.system.layout_line(clean.as_ref(), size, &buf[..styles.len()], None);
            let splits = changes_inside_glyphs(&layout, styles);
            if !splits.is_empty() {
                layout = self.system.layout_line(clean, size, &runs(styles, &splits), None);
            }
            layout
        } else {
            let mut layout = self.system.layout_line(clean.as_ref(), size, &runs(styles, &[]), None);
            let splits = changes_inside_glyphs(&layout, styles);
            if !splits.is_empty() {
                layout = self.system.layout_line(clean, size, &runs(styles, &splits), None);
            }
            layout
        }
    }

    fn trimmed(&self, range: Range<usize>) -> Range<usize> {
        range.start..range.start + self.text[range].trim_end().len()
    }

    fn line(&self, row: &Row, base: &Style) -> Line {
        let rtl = self.opens_right_to_left(row.range.start);
        let Some(cut) = row.cut.clone() else {
            let mut line = self.shape(row.range.clone());
            let ink = self.trimmed(row.range.clone());
            if ink != row.range {
                let end = ink.end;
                let width = if self.has_tabs {
                    let edge = line.x(end);
                    if rtl { line.width - edge } else { edge }
                } else {
                    self.shape(ink).width
                };
                if rtl && self.has_tabs {
                    let hung = self.text[end..row.range.end].rfind('\t').map_or(end, |tab| end + tab + 1);
                    line.shift(-line.x(hung));
                } else if rtl {
                    line.shift(width - line.width);
                }
                return Line::new(line.row, width, line.segments);
            }
            return line;
        };
        let mut head = self.shape(row.range.start..cut.start);
        let mut dots = self.segment(ELLIPSIS, cut.start, rtl, vec![(ELLIPSIS.len(), base.clone())]);
        dots.len = 0;
        let shown = self.trimmed(cut.end..row.range.end);
        let before = if self.text[shown.clone()].contains('\t') { self.shape(row.range.start..cut.end).width } else { 0. };
        let mut tail = self.shape_after(before, shown);
        if rtl {
            dots.x = tail.width;
            head.shift(tail.width + dots.width);
        } else {
            dots.x = head.width;
            tail.shift(head.width + dots.width);
        }
        let width = head.width + dots.width + tail.width;
        let mut segments = head.segments;
        segments.push(dots);
        segments.append(&mut tail.segments);
        Line::new(row.clone(), width, segments)
    }

    fn block_with_kept(&self, rows: &[Row], base: &Style, known: Option<&Block>, kept: usize) -> Block {
        let id = self.system.resolve_font(&base.font);
        let ascent = f32::from(self.system.ascent(id, px(base.size)));
        let descent = f32::from(self.system.descent(id, px(base.size))).abs();
        let lines = rows.iter().enumerate().map(|(i, row)| {
            let same = known.and_then(|b| b.lines.get(i)).filter(|l| l.row == *row && row.range.end < kept);
            same.cloned().unwrap_or_else(|| Rc::new(self.line(row, base)))
        });
        Block { lines: lines.collect(), source: Storage::Plain, ascent, descent }
    }

    fn block(&self, rows: &[Row], base: &Style, known: Option<&Block>) -> Block {
        let kept = known.map_or(0, |b| b.source.as_ref().filter(|s| s.base == *base).map_or(0, |s| self.unchanged(s)));
        self.block_with_kept(rows, base, known, kept)
    }

    fn clusters(&self, clusters: &mut Vec<LoomTextCluster>) {
        clusters.clear();
        let advances = self.shape(0..self.text.len()).glyphs();
        if self.text.is_ascii() && !self.text.as_bytes().contains(&b'\r') {
            clusters.reserve(self.text.len());
            let mut at = 0;
            for (index, to) in (1..=self.text.len()).enumerate() {
                let mut glyphs = 0usize;
                let mut advance = 0.0f32;
                while at < advances.len() && advances[at].0 < to {
                    advance += advances[at].1;
                    glyphs += 1;
                    at += 1;
                }
                match clusters.last_mut().filter(|_| glyphs == 0 && self.text.as_bytes()[index] != b'\t') {
                    Some(last) => last.length += 1,
                    None => clusters.push(LoomTextCluster { start: index as u32, length: 1, advance, rtl: false }),
                }
            }
            return;
        }
        let mut graphemes = GraphemeClusterSegmenter::new().segment_str(self.text).peekable();
        let (mut at, mut units) = (0, 0);
        while let (Some(from), Some(&to)) = (graphemes.next(), graphemes.peek()) {
            let mut glyphs = 0usize;
            let mut advance = 0.0f32;
            while at < advances.len() && advances[at].0 < to {
                advance += advances[at].1;
                glyphs += 1;
                at += 1;
            }
            let piece = &self.text[from..to];
            let length = piece.encode_utf16().count() as u32;
            match clusters.last_mut().filter(|_| glyphs == 0 && piece != "\t") {
                Some(last) => last.length += length,
                None => clusters.push(LoomTextCluster { start: units, length, advance, rtl: right_to_left(piece) }),
            }
            units += length;
        }
    }
}

fn clean_line(text: &str) -> Cow<'_, str> {
    if text.bytes().any(|b| matches!(b, b'\n' | b'\r')) {
        Cow::Owned(text.replace(['\n', '\r'], " "))
    } else {
        Cow::Borrowed(text)
    }
}

fn mirrored(c: char) -> char {
    CodePointMapData::<BidiMirroringGlyph>::new().get(c).mirroring_glyph.filter(|glyph| glyph.len_utf8() == c.len_utf8()).unwrap_or(c)
}

fn plain_run(len: usize, font: &Font) -> TextRun {
    TextRun {
        len,
        font: font.clone(),
        color: Hsla::default(),
        background_color: None,
        underline: None,
        strikethrough: None,
    }
}

fn runs(styles: &[(usize, Style)], splits: &[usize]) -> Vec<TextRun> {
    let mut start = 0;
    let mut color = Hsla::default();
    styles
        .iter()
        .map(|(end, style)| {
            if splits.binary_search(&start).is_ok() {
                color.a = 1. - color.a;
            }
            TextRun {
                len: end - std::mem::replace(&mut start, *end),
                font: style.font.clone(),
                color,
                background_color: None,
                underline: None,
                strikethrough: None,
            }
        })
        .collect()
}

fn placed(text: &str, start: usize, rtl: bool, mut layout: Arc<LineLayout>, styles: Vec<(usize, Style)>) -> Segment {
    if rtl && text.ends_with(char::is_whitespace) {
        let start = text.trim_end().len();
        let spaces = layout.runs.iter().flat_map(|run| run.glyphs.iter()).filter(|g| g.index >= start);
        let left = spaces.map(|g| g.position.x).fold(px(0.), Pixels::min);
        if left < px(0.) {
            let mut runs = layout.runs.clone();
            for run in &mut runs {
                run.glyphs.translate(0, -left);
            }
            layout = Arc::new(LineLayout { runs, ..*layout });
        }
    }
    if styles[0].1.kern != 0. {
        layout = Arc::new(spaced(&layout, text, px(styles[0].1.kern)));
    }
    let gaps = gaps(&layout, &styles, rtl);
    if !gaps.is_empty() {
        layout = Arc::new(parted(&layout, &gaps));
    }
    Segment { x: 0., width: layout.width.into(), start, len: text.len(), rtl, text: SharedString::from(text), layout: Some(layout), styles, gaps, clusters: OnceCell::new() }
}

const TAB_INTERVAL: f32 = 28.;
const TAB_STOPS: f32 = 12.;

fn tab_advance(x: f32, word: f32, rtl: bool) -> f32 {
    let space = (((x / TAB_INTERVAL).floor() + 1.).min(TAB_STOPS) * TAB_INTERVAL - x).max(0.);
    if rtl && word <= space { space - word } else { space }
}

fn letter_starts(text: &str) -> impl Fn(usize) -> usize {
    let starts: Vec<usize> = if text.is_ascii() { vec![] } else { GraphemeClusterSegmenter::new().segment_str(text).collect() };
    move |index| starts.partition_point(|start| *start <= index).checked_sub(1).map_or(index, |i| starts[i])
}

fn within(layout: &LineLayout, line: &str, range: Range<usize>) -> LineLayout {
    let start_of = letter_starts(line);
    let glyphs: Vec<_> = layout.runs.iter().flat_map(|r| r.glyphs.iter()).map(|g| (start_of(g.index), g.index, g.position.x)).collect();
    let letters: Vec<_> = glyphs.chunk_by(|a, b| a.0 == b.0).map(|letter| {
        let pen = letter.iter().filter(|(start, index, _)| start == index).map(|(_, _, x)| *x).reduce(Pixels::min);
        (letter[0].0, letter.len(), pen.unwrap_or(letter[0].2))
    }).collect();
    let mut dropped = px(0.);
    let mut shifts = vec![];
    for (i, (start, count, pen)) in letters.iter().enumerate() {
        shifts.extend(std::iter::repeat_n(dropped, *count));
        if !range.contains(start) {
            dropped += letters.get(i + 1).map_or(layout.width, |next| next.2) - *pen;
        }
    }
    let mut shifts = shifts.into_iter();
    let mut kept = |run: &ShapedRun| {
        let glyphs = run.glyphs.iter().filter_map(|glyph| {
            let position = point(glyph.position.x - shifts.next()?, glyph.position.y);
            range.contains(&glyph.index).then(|| ShapedGlyph { index: glyph.index - range.start, position, ..glyph.clone() })
        });
        ShapedRun { font_id: run.font_id, glyphs: glyphs.collect() }
    };
    LineLayout { runs: layout.runs.iter().map(&mut kept).collect(), width: layout.width - dropped, len: range.len(), ..*layout }
}

fn spaced(layout: &LineLayout, text: &str, kern: Pixels) -> LineLayout {
    let start_of = letter_starts(text);
    let mut letter = None;
    let mut letters = 0;
    let mut space = |run: &ShapedRun| ShapedRun {
        font_id: run.font_id,
        glyphs: run.glyphs.iter().map(|glyph| {
            let start = start_of(glyph.index);
            letters += usize::from(letter.replace(start) != Some(start));
            let position = point(glyph.position.x + kern * (letters - 1), glyph.position.y);
            ShapedGlyph { position, ..glyph.clone() }
        }).collect(),
    };
    LineLayout { runs: layout.runs.iter().map(&mut space).collect(), width: layout.width + kern * letters, ..*layout }
}

fn parted(layout: &LineLayout, gaps: &[Gap]) -> LineLayout {
    let mut left = gaps.iter().peekable();
    let (mut shift, mut painted) = (px(0.), 0);
    let mut part = |run: &ShapedRun| ShapedRun {
        font_id: run.font_id,
        glyphs: run.glyphs.iter().map(|glyph| {
            while let Some(gap) = left.next_if(|gap| gap.glyph <= painted) {
                shift += px(gap.width);
            }
            painted += 1;
            ShapedGlyph { position: point(glyph.position.x + shift, glyph.position.y), ..glyph.clone() }
        }).collect(),
    };
    let width = layout.width + px(gaps.iter().map(|gap| gap.width).sum());
    LineLayout { runs: layout.runs.iter().map(&mut part).collect(), width, ..*layout }
}

fn gaps(layout: &LineLayout, styles: &[(usize, Style)], rtl: bool) -> Vec<Gap> {
    if styles.iter().all(|(_, style)| style.gap <= 0.) {
        return vec![];
    }
    let glyphs: Vec<_> = layout.runs.iter().flat_map(|r| r.glyphs.iter()).map(|g| g.index).collect();
    let mut order: Vec<_> = (0..glyphs.len()).collect();
    order.sort_by_key(|&glyph| glyphs[glyph]);
    let gap = |(end, style): &(usize, Style)| {
        let next = order.partition_point(|&glyph| glyphs[glyph] < *end);
        let last = *order[..next].last()?;
        let first = order[..next].partition_point(|&glyph| glyphs[glyph] < glyphs[last]);
        Some(Gap { glyph: if rtl { order[first] } else { last + 1 }, end: *end, width: style.gap })
    };
    let mut gaps: Vec<_> = styles.iter().filter(|(_, style)| style.gap > 0.).filter_map(gap).collect();
    gaps.sort_by_key(|gap| gap.glyph);
    gaps
}

fn changes_inside_glyphs(layout: &LineLayout, styles: &[(usize, Style)]) -> Vec<usize> {
    let changes = &styles[..styles.len() - 1];
    if changes.is_empty() {
        return vec![];
    }
    if changes.len() <= 4 {
        let at_glyph = |end| layout.runs.iter().flat_map(|r| r.glyphs.iter()).any(|g| g.index == end);
        if changes.iter().all(|(end, _)| at_glyph(*end)) {
            return vec![];
        }
    }
    let mut starts: Vec<_> = layout.runs.iter().flat_map(|r| r.glyphs.iter()).map(|g| g.index).collect();
    starts.sort_unstable();
    changes.iter().map(|(end, _)| *end).filter(|end| starts.binary_search(end).is_err()).collect()
}

impl Line {
    fn new(row: Row, width: f32, segments: Vec<Segment>) -> Self {
        let (mut left, mut right) = (0.0_f32, width.max(0.0));
        let (mut min_gy, mut max_gy, mut max_size) = (0.0_f32, 0.0_f32, 0.0_f32);
        for s in &segments {
            left = left.min(s.x).min(s.x + s.width);
            right = right.max(s.x).max(s.x + s.width);
            for (_, style) in &s.styles {
                max_size = max_size.max(style.size);
            }
            if let Some(layout) = &s.layout {
                for run in &layout.runs {
                    for glyph in run.glyphs.iter() {
                        let gx = s.x + f32::from(glyph.position.x);
                        let gy = f32::from(glyph.position.y);
                        left = left.min(gx);
                        right = right.max(gx);
                        min_gy = min_gy.min(gy);
                        max_gy = max_gy.max(gy);
                    }
                }
            }
        }
        let pad = max_size * REACH;
        Self {
            row,
            width,
            segments,
            reach_left: left - pad,
            reach_top: min_gy - pad,
            reach_right: right + pad,
            reach_bottom: max_gy + pad,
        }
    }

    fn extent(&self, range: Range<usize>) -> LoomTextExtent {
        let mut extent = LoomTextExtent { left: f32::MAX, right: f32::MIN, gap: 0. };
        let mut add = |left: f32, right: f32| {
            extent.left = extent.left.min(left);
            extent.right = extent.right.max(right);
        };
        let mut trailing = 0.;
        for s in &self.segments {
            if s.len == 0 {
                if range.contains(&s.start) {
                    add(s.x, s.x + s.width);
                }
                continue;
            }
            if s.start >= range.end || s.start + s.len <= range.start {
                continue;
            }
            trailing += s.gaps.iter().filter(|g| (range.start + 1..=range.end).contains(&(s.start + g.end))).map(|g| g.width).sum::<f32>();
            let Some(layout) = &s.layout else {
                let gap = |before: bool| s.gaps.iter().filter(|g| (g.glyph == 0) == before).map(|g| g.width).sum::<f32>();
                add(s.x + gap(true), s.x + s.width - gap(false));
                continue;
            };
            let mut gaps = s.gaps.iter().peekable();
            let mut glyphs = layout.runs.iter().flat_map(|r| r.glyphs.iter()).enumerate().peekable();
            while let Some((n, glyph)) = glyphs.next() {
                let mut end = glyphs.peek().map_or(layout.width, |(_, next)| next.position.x);
                while let Some(gap) = gaps.next_if(|gap| gap.glyph <= n + 1) {
                    end -= px(if gap.glyph > n { gap.width } else { 0. });
                }
                if range.contains(&(s.start + glyph.index)) {
                    add(s.x + f32::from(glyph.position.x), s.x + f32::from(end));
                }
            }
        }
        if extent.left > extent.right { LoomTextExtent::default() } else { LoomTextExtent { gap: trailing, ..extent } }
    }

    fn glyphs(&self) -> Vec<(usize, f32)> {
        let mut advances = vec![];
        for s in &self.segments {
            advances.extend(s.advances().into_iter().map(|(i, advance)| (s.start + i, advance)));
        }
        advances.sort_by_key(|(i, _)| *i);
        advances
    }

    fn shift(&mut self, x: f32) {
        self.segments.iter_mut().for_each(|s| s.x += x);
    }

    fn x(&self, index: usize) -> f32 {
        for s in &self.segments {
            if index < s.start + s.len {
                return s.x + s.offset(index.saturating_sub(s.start));
            }
        }
        self.segments.last().map_or(0., |s| s.x + s.offset(s.len))
    }

    fn glyph(&self, index: usize) -> LoomTextGlyph {
        let Some(i) = self.segments.partition_point(|s| s.start <= index).checked_sub(1) else {
            return LoomTextGlyph { start: index as u32, ..LoomTextGlyph::default() };
        };
        let s = &self.segments[i];
        if s.len == 0 && index == s.start || s.layout.is_none() && index < s.start + s.len {
            return LoomTextGlyph { left: s.x, right: s.x + s.width, start: s.start as u32, glyphs: 1, backwards: s.rtl };
        }
        if index < s.start + s.len {
            let clusters = s.clusters();
            let at = clusters.partition_point(|c| c.index <= index - s.start).saturating_sub(1);
            if let Some(c) = clusters.get(at) {
                let start = s.start + if at == 0 { 0 } else { c.index };
                return LoomTextGlyph { left: s.x + c.left, right: s.x + c.right, start: start as u32, glyphs: c.glyphs, backwards: c.backward };
            }
        }
        let x = s.x + if s.len == 0 { 0. } else { s.offset(s.len) };
        LoomTextGlyph { left: x, right: x, start: index as u32, glyphs: 0, backwards: s.rtl }
    }

    fn index(&self, x: f32) -> usize {
        let Range { start, end } = self.row.range;
        if x < 0. && self.segments.iter().all(|s| x < s.x) {
            return if self.x(start) > self.x(end) { end } else { start };
        }
        let left = |a: &&Segment, b: &&Segment| a.x.total_cmp(&b.x);
        if let Some(s) = self.segments.iter().filter(|s| x < s.x + s.width).min_by(left) {
            let local = x - s.x;
            let Some(layout) = &s.layout else {
                return if (local * 2. < s.width) != s.rtl { s.start } else { s.start + s.len };
            };
            if s.rtl {
                return s.start + s.beside_letter(s.nearest(local), local);
            }
            let index = layout.index_for_x(px(local)).and_then(|glyph| s.ligature(glyph + 1)).map(|ligature| ligature.index(local));
            return s.start + s.beside_letter(index.unwrap_or_else(|| layout.closest_index_for_x(px(local))).min(s.len), local);
        }
        if self.x(start) > self.x(end) { start } else { end }
    }

    fn extents(&self, range: Range<usize>) -> Vec<Range<f32>> {
        let mut extents: Vec<Range<f32>> = self
            .segments
            .iter()
            .filter(|s| s.len > 0 && s.start < range.end && range.start < s.start + s.len)
            .map(|s| {
                let (a, b) = (s.offset(range.start.saturating_sub(s.start)), s.offset(range.end.min(s.start + s.len) - s.start));
                s.x + a.min(b)..s.x + a.max(b)
            })
            .collect();
        extents.sort_by(|a, b| a.start.total_cmp(&b.start));
        extents.dedup_by(|next, last| {
            let joined = next.start - last.end < 0.01;
            if joined {
                last.end = last.end.max(next.end);
            }
            joined
        });
        extents
    }
}

struct Ligature {
    letters: Vec<usize>,
    from: f32,
    to: f32,
}

impl Ligature {
    fn letter(&self) -> f32 {
        (self.to - self.from) / (self.letters.len() - 1) as f32
    }

    fn x(&self, index: usize) -> f32 {
        self.from + self.letter() * self.letters.partition_point(|&i| i < index) as f32
    }

    fn index(&self, x: f32) -> usize {
        let place = ((x - self.from) / self.letter()).round().max(0.) as usize;
        self.letters[place.min(self.letters.len() - 1)]
    }
}

impl Segment {
    fn widen(&mut self, grown: &[(usize, f32)]) {
        let own = |index: usize| grown.partition_point(|(tab, _)| *tab < index);
        let grown = &grown[own(self.start)..own(self.start + self.len)];
        let Some(layout) = self.layout.as_ref().filter(|_| !grown.is_empty()) else { return };
        let sums: Vec<f64> = std::iter::once(0.).chain(grown.iter().scan(0., |sum, (_, width)| {
            *sum += f64::from(*width);
            Some(*sum)
        })).collect();
        let total = sums[grown.len()];
        let shift = |index: usize| {
            let index = self.start + index;
            let sum = if self.rtl { total - sums[grown.partition_point(|(tab, _)| *tab <= index)] } else { sums[grown.partition_point(|(tab, _)| *tab < index)] };
            px(sum as f32)
        };
        let runs = layout.runs.iter().map(|run| ShapedRun {
            font_id: run.font_id,
            glyphs: run.glyphs.iter().map(|g| ShapedGlyph { position: point(g.position.x + shift(g.index), g.position.y), ..g.clone() }).collect(),
        });
        let width = layout.width + px(total as f32);
        let layout = LineLayout { runs: runs.collect(), width, ..**layout };
        self.width = width.into();
        self.layout = Some(Arc::new(layout));
    }

    fn bars(&self, line: &Line, range: Range<usize>, style: &Style, system: &WindowTextSystem) -> impl Iterator<Item = [f32; 4]> + use<> {
        let (a, b) = if self.len == 0 { (0., self.width) } else { (self.offset(range.start), self.offset(range.end)) };
        let (left, right) = (self.x + a.min(b), self.x + a.max(b));
        let underline = style.underline.then(|| [left.floor(), right.ceil(), 1., 2.]);
        let strike = style.strike.then(|| {
            let middle = f32::from(system.x_height(system.resolve_font(&style.font), px(style.size))) / 2.;
            let half = style.size * STRIKE_WEIGHT / 2.;
            [left.max(0.).floor(), right.min(line.width).ceil(), -middle - half, half - middle]
        });
        underline.into_iter().chain(strike).filter(|[left, right, ..]| left < right)
    }

    fn clusters(&self) -> &[Cluster] {
        self.clusters.get_or_init(|| self.layout.as_ref().map_or_else(Vec::new, |l| Cluster::all(l, &self.text, self.rtl)))
    }

    fn part(&mut self, end: usize, width: f32) {
        let glyphs = self.layout.as_ref().map_or(1, |l| l.runs.iter().map(|r| r.glyphs.len()).sum());
        let gap = Gap { glyph: if self.rtl { glyphs } else { 0 }, end: end - self.start, width };
        if let Some(layout) = &mut self.layout {
            *layout = Arc::new(parted(layout, std::slice::from_ref(&gap)));
        }
        self.width += width;
        self.gaps.insert(if self.rtl { self.gaps.len() } else { 0 }, gap);
    }

    fn advances(&self) -> Vec<(usize, f32)> {
        let Some(layout) = &self.layout else { return vec![(0, self.width)] };
        let mut glyphs = layout.runs.iter().flat_map(|r| r.glyphs.iter()).peekable();
        let mut advances = vec![];
        while let Some(glyph) = glyphs.next() {
            let end = glyphs.peek().map_or(layout.width, |next| next.position.x);
            advances.push((glyph.index, f32::from(end - glyph.position.x)));
        }
        advances
    }

    fn offset(&self, index: usize) -> f32 {
        let edge = if self.rtl { self.width } else { 0. };
        if index >= self.len {
            return self.width - edge;
        }
        if index == 0 || self.layout.is_none() {
            return edge;
        }
        self.ligature(index).map_or_else(|| self.edge(index), |ligature| ligature.x(index))
    }

    fn edge(&self, index: usize) -> f32 {
        if self.rtl {
            let clusters = self.clusters();
            let next = clusters.partition_point(|c| c.index < index);
            return clusters.get(next).map_or(0., |c| c.right);
        }
        self.layout.as_ref().map_or(0., |layout| layout.x_for_index(index).into())
    }

    fn nearest(&self, x: f32) -> usize {
        let away = |c: &Cluster| (c.left - x).max(x - c.right).max(0.);
        let clusters = self.clusters();
        let Some((at, cluster)) = clusters.iter().enumerate().min_by(|(_, a), (_, b)| away(a).total_cmp(&away(b))) else { return 0 };
        let end = clusters.get(at + 1).map_or(self.len, |next| next.index);
        if self.text.get(cluster.index..end).is_some_and(|s| s.chars().nth(1).is_some())
            && let Some(ligature) = self.ligature(cluster.index + 1)
        {
            return ligature.index(x);
        }
        let begins = (x < (cluster.left + cluster.right) / 2.) != cluster.backward;
        if begins { cluster.index } else { end }
    }

    fn beside_letter(&self, index: usize, x: f32) -> usize {
        if self.text.is_ascii() && !self.text.as_bytes().contains(&b'\r') {
            return index;
        }
        let mut start = 0;
        for end in GraphemeClusterSegmenter::new().segment_str(&self.text) {
            if end > index && start < index {
                let away = |edge| (self.offset(edge) - x).abs();
                return if away(start) < away(end) { start } else { end };
            }
            start = end;
        }
        index
    }

    fn ligature(&self, index: usize) -> Option<Ligature> {
        let layout = self.layout.as_ref()?;
        let starts_glyph = |r: &ShapedRun| {
            if self.rtl { r.glyphs.iter().any(|g| g.index == index) } else { r.glyphs.binary_search_by_key(&index, |g| g.index).is_ok() }
        };
        if index >= self.len || layout.runs.iter().any(starts_glyph) {
            return None;
        }
        let starts = || layout.runs.iter().flat_map(|r| r.glyphs.iter()).map(|g| g.index);
        let start = starts().filter(|&i| i < index).max()?;
        let end = starts().filter(|&i| i > start).min().unwrap_or(self.len);
        let letters: Vec<usize> = GraphemeClusterSegmenter::new().segment_str(self.text.get(start..end)?).map(|i| start + i).collect();
        let gap: f32 = self.gaps.iter().filter(|gap| gap.end == end && gap.glyph > 0 && !self.rtl).map(|gap| gap.width).sum();
        let (from, to) = (self.edge(start), self.edge(end) - gap);
        (letters.len() > 2 && if self.rtl { to < from } else { from < to }).then_some(Ligature { letters, from, to })
    }

    fn style(&self, index: usize) -> &Style {
        let i = self.styles.partition_point(|(end, _)| *end <= index).min(self.styles.len() - 1);
        &self.styles[i].1
    }
}

fn parts(indices: impl Iterator<Item = usize>, range: &Range<usize>) -> Vec<Range<usize>> {
    let mut out: Vec<Range<usize>> = Vec::new();
    for (i, index) in indices.enumerate() {
        if range.contains(&index) {
            if let Some(last) = out.last_mut().filter(|last| last.end == i) {
                last.end += 1;
            } else {
                out.push(i..i + 1);
            }
        }
    }
    out
}

fn slabs(positions: impl Iterator<Item = (f32, bool)>, end: f32) -> Vec<Range<f32>> {
    let mut positions = positions.peekable();
    let mut owners = Vec::new();
    while let Some((x, selected)) = positions.next() {
        if positions.peek().map_or(end, |next| next.0) > x {
            owners.push((x, selected));
        }
    }
    owners.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut out: Vec<Range<f32>> = Vec::new();
    for (i, &(x, selected)) in owners.iter().enumerate() {
        if !selected {
            continue;
        }
        let left = if i == 0 { -100_000. } else { x };
        let right = owners.get(i + 1).map_or(100_000., |next| next.0);
        if let Some(last) = out.last_mut().filter(|last| last.end == left) {
            last.end = right;
        } else if left < right {
            out.push(left..right);
        }
    }
    out
}

impl Block {
    fn passes(&self, range: Range<usize>, token: bool) -> Vec<Pass> {
        let mut passes = Vec::new();
        for (line, row) in self.lines.iter().enumerate() {
            for (segment, s) in row.segments.iter().enumerate() {
                let Some(layout) = &s.layout else { continue };
                let mut add = |part, clip| passes.push(Pass { line, segment, part, clip });
                if s.len == 0 {
                    if token && !s.text.is_empty() {
                        add(Part::Whole, None);
                    }
                    continue;
                }
                if range.is_empty() || range.start >= s.start + s.len || range.end <= s.start {
                    continue;
                }
                if range.start <= s.start && range.end >= s.start + s.len {
                    add(Part::Whole, None);
                    continue;
                }
                let selected = |g: &ShapedGlyph| range.contains(&(s.start + g.index));
                let position = |g: &ShapedGlyph| (s.x + f32::from(g.position.x), selected(g));
                if s.styles.iter().any(|(_, style)| style.underline || style.strike) {
                    let positions = layout.runs.iter().flat_map(|run| run.glyphs.iter()).map(position);
                    for clip in slabs(positions, s.x + s.width) {
                        add(Part::Bars, Some(clip));
                    }
                }
                for (i, run) in layout.runs.iter().enumerate() {
                    let glyphs = &run.glyphs;
                    if glyphs.is_empty() || !glyphs.iter().any(selected) {
                        continue;
                    }
                    if glyphs.iter().all(selected) {
                        add(Part::Glyphs(i, 0..glyphs.len()), None);
                        continue;
                    }
                    if glyphs.windows(2).any(|pair| pair[0].index > pair[1].index) {
                        let end = layout.runs[i + 1..].iter().find_map(|r| r.glyphs.first())
                            .map_or(s.x + s.width, |g| s.x + f32::from(g.position.x));
                        for clip in slabs(glyphs.iter().map(position), end) {
                            add(Part::Glyphs(i, 0..glyphs.len()), Some(clip));
                        }
                    } else {
                        for part in parts(glyphs.iter().map(|g| s.start + g.index), &range) {
                            add(Part::Glyphs(i, part), None);
                        }
                    }
                }
            }
        }
        passes
    }

    fn drawing(&self, index: usize) -> Option<(&Line, &[Segment], &Part)> {
        if let Storage::Piece(source, passes) = &self.source {
            let pass = passes.get(index)?;
            let line = source.lines.get(pass.line)?;
            return Some((line, &line.segments[pass.segment..pass.segment + 1], &pass.part));
        }
        let line = self.lines.get(index)?;
        Some((line, &line.segments, &Part::Whole))
    }
}

const REACH: f32 = 2.;
const STRIKE_WEIGHT: f32 = 0.0586;

fn boxed([left, top, right, bottom]: [f32; 4], x: f32, baseline: f32, scale: f32) -> Bounds<Pixels> {
    let at = |v: f32, w: f32| point(px(x + v * scale), px(baseline + w * scale));
    let (a, b) = (at(left, top), at(right, bottom));
    Bounds::from_corners(a.min(&b), a.max(&b))
}

fn placed_bar([left, right, top, bottom]: [f32; 4], x: f32, baseline: f32, scale: f32) -> Bounds<Pixels> {
    let at = |v: f32, w: f32| point(px(x + v * scale), px(baseline + w * scale));
    Bounds::from_corners(at(left, top), at(right, bottom))
}

pub enum Mark {
    Rect(Bounds<Pixels>, Hsla),
    Glyph { origin: [f32; 2], font_id: FontId, glyph_id: GlyphId, size: Pixels, color: Hsla },
}

impl Block {
    pub fn marks(&self, line: usize, x: f32, baseline: f32, scale: f32, opacity: f32, ink: Option<Hsla>) -> Option<Vec<Mark>> {
        let mut marks = Vec::new();
        let Some((line, segments, part)) = self.drawing(line) else { return Some(marks) };
        for s in segments {
            let Some(layout) = &s.layout else { continue };
            let mut from = 0;
            for (end, style) in part.styles(s) {
                let start = std::mem::replace(&mut from, *end);
                if !style.underline && !style.strike {
                    continue;
                }
                let system = system()?;
                let color = ink.unwrap_or(style.color).opacity(opacity);
                for bar in s.bars(line, start..*end, style, &system) {
                    marks.push(Mark::Rect(placed_bar(bar, x, baseline, scale), color));
                }
            }
            for run in part.runs(layout) {
                for glyph in part.glyphs(run) {
                    if glyph.is_emoji {
                        return None;
                    }
                    let style = s.style(glyph.index);
                    marks.push(Mark::Glyph {
                        origin: [x + (s.x + f32::from(glyph.position.x)) * scale, baseline + f32::from(glyph.position.y) * scale],
                        font_id: run.font_id,
                        glyph_id: glyph.id,
                        size: px(style.size * scale),
                        color: ink.unwrap_or(style.color).opacity(opacity),
                    });
                }
            }
        }
        Some(marks)
    }

    fn drawn_line(&self, line: usize) -> Option<(&Line, &[Segment])> {
        self.drawing(line).map(|(line, segments, _)| (line, segments)).filter(|(_, segments)| segments.iter().any(|s| s.layout.is_some()))
    }

    pub fn area(&self, line: usize, x: f32, baseline: f32, scale: f32) -> Option<Bounds<Pixels>> {
        let (line, _) = self.drawn_line(line)?;
        let (top, bottom) = (line.reach_top.min(-self.ascent * 1.5), line.reach_bottom.max(self.descent * 1.5));
        Some(boxed([line.reach_left, top, line.reach_right, bottom], x, baseline, scale))
    }

    pub fn ink(&self, line: usize, x: f32, baseline: f32, scale: f32) -> Option<Bounds<Pixels>> {
        let (line, segments) = self.drawn_line(line)?;
        let side = segments.iter().flat_map(|s| &s.styles).map(|(_, style)| style.size).fold(0., f32::max);
        let pad = REACH * side;
        Some(boxed([line.reach_left + pad, line.reach_top + pad - side, line.reach_right - pad, line.reach_bottom - pad + 0.3 * side], x, baseline, scale))
    }

    pub fn paint(&self, line: usize, x: f32, baseline: f32, scale: f32, zooms: bool, opacity: f32, ink: Option<Hsla>, window: &mut Window) {
        if !(opacity > 0.) {
            return;
        }
        let (Some(area), Some((line, segments, part))) = (self.area(line, x, baseline, scale), self.drawing(line)) else { return };
        if !area.intersects(&window.content_mask().bounds) {
            return;
        }
        let device = window.scale_factor();
        window.paint_layer(|window| {
            for s in segments {
                let Some(layout) = &s.layout else { continue };
                let mut from = 0;
                for (end, style) in part.styles(s) {
                    let start = std::mem::replace(&mut from, *end);
                    if !style.underline && !style.strike {
                        continue;
                    }
                    let color = ink.unwrap_or(style.color).opacity(opacity);
                    for bar in s.bars(line, start..*end, style, window.text_system()) {
                        window.paint_quad(fill(placed_bar(bar, x, baseline, scale), color));
                    }
                }
                for run in part.runs(layout) {
                    for glyph in part.glyphs(run) {
                        let style = s.style(glyph.index);
                        let gx = s.x + f32::from(glyph.position.x);
                        let origin = point(px(x + gx * scale), px(baseline + f32::from(glyph.position.y) * scale));
                        let side = raster_size(style.size * scale, zooms, if glyph.is_emoji { EMOJI_STEPS } else { RASTER_STEPS }, device);
                        let color = ink.unwrap_or(style.color).opacity(opacity);
                        let result = if !glyph.is_emoji {
                            window.paint_glyph(spot(origin, side, device), run.font_id, glyph.id, side, color)
                        } else if color.a > 0. {
                            window.with_element_opacity(Some(color.a), |window| window.paint_emoji(emoji_spot(origin, device), run.font_id, glyph.id, side))
                        } else {
                            Ok(())
                        };
                        if let Err(e) = result {
                            eprintln!("Loom text: {e}");
                        }
                    }
                }
            }
        });
    }
}

fn raster_size(size: f32, zooms: bool, steps: f32, device: f32) -> Pixels {
    let steps = device * steps;
    px(if zooms { (size * steps).round().max(1.) / steps } else { size })
}

#[cfg(target_os = "macos")]
fn spot(origin: Point<Pixels>, size: Pixels, device: f32) -> Point<Pixels> {
    const BIAS: f32 = 1. / 1024.;
    let steps = (100. / 3. / (f32::from(size) * device).max(1.)).floor().min(4.) + 1.;
    let x = ((f32::from(origin.x) * device + BIAS) * steps).floor() / steps;
    point(px(x / device), px((f32::from(origin.y) * device - BIAS).ceil() / device))
}

#[cfg(not(target_os = "macos"))]
fn spot(origin: Point<Pixels>, _: Pixels, _: f32) -> Point<Pixels> {
    origin
}

#[cfg(target_os = "macos")]
fn emoji_spot(origin: Point<Pixels>, device: f32) -> Point<Pixels> {
    let whole = |v: Pixels| px((f32::from(v) * device + 0.5).floor() / device);
    point(whole(origin.x), whole(origin.y))
}

#[cfg(not(target_os = "macos"))]
fn emoji_spot(origin: Point<Pixels>, _: f32) -> Point<Pixels> {
    origin
}

#[ffi_export]
pub fn loom_text_begin() {
    STATE.with_borrow_mut(|s| {
        s.text.clear();
        s.spans.clear();
        s.rows.clear();
        s.base = None;
    });
}

fn push(text: &str, style: Style) {
    STATE.with_borrow_mut(|s| {
        if text.is_empty() || s.text.len() + text.len() > MAX_TEXT {
            return;
        }
        let start = s.text.len();
        s.text.push_str(text);
        s.spans.push(Span { range: start..s.text.len(), style });
    });
}

fn text_style(family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32, color: u32, gap: f32, kern: f32) -> Style {
    let mut face: Font = font(SharedString::from(family.to_str()));
    face.weight = FontWeight(finite(weight).clamp(100., 900.));
    if flags & 1 != 0 {
        face.style = FontStyle::Italic;
    }
    let kern = finite(kern);
    face.features = STATE.with_borrow(|s| {
        let features = [("tnum", 1, flags & 8 != 0), ("liga", 0, kern != 0.), ("clig", 0, kern != 0.)];
        let chosen = features.into_iter().filter(|(_, _, chosen)| *chosen).map(|(tag, value, _)| (tag, value));
        let named = s.features.get(&(flags >> 16)).into_iter().flatten().map(|tag| (tag.as_str(), 1));
        FontFeatures::new(chosen.chain(named).filter_map(|(tag, value)| Some((tag.parse().ok()?, value))))
    });
    Style {
        font: face,
        size: finite(size).clamp(1., 400.),
        color: rgba(color).into(),
        gap: finite(gap).max(0.),
        underline: flags & 2 != 0,
        strike: flags & 4 != 0,
        kern,
        attachment: None,
    }
}

#[ffi_export]
pub fn loom_text_span(
    text: char_p::Ref<'_>,
    family: char_p::Ref<'_>,
    size: f32,
    weight: f32,
    flags: u32,
    color: u32,
    gap: f32,
    kern: f32,
) {
    push(text.to_str(), text_style(family, size, weight, flags, color, gap, kern));
}

#[ffi_export]
pub fn loom_text_base(family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32, color: u32) {
    let style = text_style(family, size, weight, flags, color, 0., 0.);
    STATE.with_borrow_mut(|s| s.base = Some(style));
}

#[ffi_export]
pub fn loom_text_line(start: u32, end: u32, truncated: bool, head: u32, tail: u32) {
    STATE.with_borrow_mut(|s| {
        let place = |index: u32, low: usize| {
            let mut index = (index as usize).clamp(low, s.text.len().max(low));
            while !s.text.is_char_boundary(index) {
                index += 1;
            }
            index
        };
        let start = place(start, 0);
        let end = place(end, start);
        let head = place(head, start).min(end);
        let cut = truncated.then(|| head..place(tail, head).min(end));
        s.rows.push(Row { range: start..end, cut });
    });
}

#[ffi_export]
pub fn loom_text_attachment(text: char_p::Ref<'_>, size: f32, width: f32, gap: f32) {
    push(
        text.to_str(),
        Style {
            font: font(".SystemUIFont"),
            size: finite(size).clamp(1., 400.),
            color: rgba(0).into(),
            gap: finite(gap).max(0.),
            underline: false,
            strike: false,
            kern: 0.,
            attachment: Some(finite(width).max(0.)),
        },
    );
}

#[ffi_export]
pub fn loom_text_end() -> u32 {
    STATE.with_borrow_mut(|s| {
        let Some(system) = s.system.clone() else { return 0 };
        let Some(base) = s.base.take().or_else(|| s.spans.first().map(|span| span.style.clone())) else { return 0 };
        let key = text_key(&s.text, &s.spans, &base);
        let newest = s.texts.get(&key).and_then(|id| s.blocks.get(id));
        let same = newest.and_then(|block| match &block.source {
            Storage::Saved(source) if source.text == s.text && source.spans == s.spans && source.base == base => Some((block.clone(), source.clone())),
            _ => None,
        });
        if let Some((known, source)) = same {
            if known.lines.iter().map(|line| &line.row).eq(&s.rows) {
                return store(s, known);
            }
            let shaper = Shaper { system: &system, text: &source.text, spans: &source.spans, order: source.order.clone(), has_tabs: source.text.contains('\t') };
            let mut block = shaper.block_with_kept(&s.rows, &base, Some(&known), usize::MAX);
            block.source = Storage::Saved(source);
            return store(s, Rc::new(block));
        }
        let shaper = Shaper::new(&system, &s.text, &s.spans);
        let first_end = s.rows.first().map(|r| r.range.end).filter(|&end| end < s.text.len());
        let best = first_end.zip(source_key(&s.text, &base)).and_then(|(first_end, key)| {
            let ids = s.sources.get(&key)?;
            ids.iter()
                .filter_map(|id| s.blocks.get(id))
                .filter_map(|candidate| {
                    let source = candidate.source.as_ref()?;
                    if source.base != base || source.text.len() <= first_end {
                        return None;
                    }
                    let unchanged = shaper.unchanged(source);
                    (unchanged > first_end).then_some((candidate, unchanged))
                })
                .max_by_key(|(_, unchanged)| *unchanged)
        });
        let (known, kept) = best.map_or((None, 0), |(candidate, unchanged)| (Some(&**candidate), unchanged));
        let mut block = shaper.block_with_kept(&s.rows, &base, known, kept);
        block.source = Storage::Saved(Rc::new(Source {
            key,
            order: shaper.order,
            text: std::mem::take(&mut s.text),
            spans: std::mem::take(&mut s.spans),
            base,
        }));
        store(s, Rc::new(block))
    })
}

fn store(s: &mut State, block: Rc<Block>) -> u32 {
    s.next = s.next.wrapping_add(1).max(1);
    let id = s.next;
    if let Some(removed) = s.blocks.remove(&id) {
        remove_source(s, id, &removed);
    }
    if let Some(source) = block.source.as_ref() {
        s.texts.insert(source.key, id);
        if block.lines.len() > 2 && let Some(key) = source_key(&source.text, &source.base) {
            s.sources.entry(key).or_default().push(id);
        }
    }
    s.blocks.insert(id, block);
    id
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct LoomTextPiece {
    pub id: u32,
    pub count: u32,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct LoomTextPass {
    pub line: u32,
    pub left: f32,
    pub right: f32,
}

#[ffi_export]
pub fn loom_text_piece(id: u32, start: u32, end: u32, token: bool) -> LoomTextPiece {
    STATE.with_borrow_mut(|s| {
        let Some(source) = s.blocks.get(&id).cloned() else { return LoomTextPiece::default() };
        if matches!(&source.source, Storage::Piece(..)) {
            return LoomTextPiece::default();
        }
        let passes = source.passes(start as usize..end as usize, token);
        if passes.is_empty() {
            return LoomTextPiece::default();
        }
        let count = passes.len() as u32;
        let piece = Block {
            lines: Vec::new(),
            ascent: source.ascent,
            descent: source.descent,
            source: Storage::Piece(source, passes),
        };
        LoomTextPiece { id: store(s, Rc::new(piece)), count }
    })
}

#[ffi_export]
pub fn loom_text_pass(id: u32, index: u32) -> LoomTextPass {
    read(id, |block| {
        let Storage::Piece(_, passes) = &block.source else { return LoomTextPass::default() };
        let Some(pass) = passes.get(index as usize) else { return LoomTextPass::default() };
        let (left, right) = pass.clip.as_ref().map_or((0., 0.), |clip| (clip.start, clip.end));
        LoomTextPass { line: pass.line as u32, left, right }
    })
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct LoomTextCluster {
    pub start: u32,
    pub length: u32,
    pub advance: f32,
    pub rtl: bool,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct LoomTextFace {
    pub ascent: f32,
    pub descent: f32,
    pub cap_height: f32,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct LoomTextExtent {
    pub left: f32,
    pub right: f32,
    pub gap: f32,
}

#[ffi_export]
pub fn loom_text_shape(text: char_p::Ref<'_>, family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32, kern: f32) -> u32 {
    let Some(system) = system() else { return 0 };
    let text = text.to_str();
    if text.is_empty() || text.len() > MAX_TEXT {
        return 0;
    }
    let spans = [Span { range: 0..text.len(), style: text_style(family, size, weight, flags, 0, 0., kern) }];
    let shaper = Shaper::new(&system, text, &spans);
    STATE.with_borrow_mut(|s| {
        shaper.clusters(&mut s.clusters);
        s.clusters.len() as u32
    })
}

#[ffi_export]
pub fn loom_text_cluster(index: u32) -> LoomTextCluster {
    STATE.with_borrow(|s| s.clusters.get(index as usize).copied().unwrap_or_default())
}

#[ffi_export]
pub fn loom_text_breaks(text: char_p::Ref<'_>) -> u32 {
    let text = text.to_str();
    STATE.with_borrow_mut(|s| {
        s.breaks.clear();
        let (mut from, mut units) = (0, 0);
        for index in LineSegmenter::new_for_non_complex_scripts(Default::default()).segment_str(text) {
            units += text[std::mem::replace(&mut from, index)..index].encode_utf16().count() as u32;
            if units > 0 {
                s.breaks.push(units);
            }
        }
        s.breaks.len() as u32
    })
}

#[ffi_export]
pub fn loom_text_break(index: u32) -> u32 {
    STATE.with_borrow(|s| s.breaks.get(index as usize).copied().unwrap_or_default())
}

#[ffi_export]
pub fn loom_text_features(set: u32, tags: char_p::Ref<'_>) {
    let tags = tags.to_str().split(',').map(str::to_owned).collect();
    STATE.with_borrow_mut(|s| s.features.insert(set, tags));
}

#[ffi_export]
pub fn loom_text_face(family: char_p::Ref<'_>, size: f32, weight: f32, flags: u32) -> LoomTextFace {
    let Some(system) = system() else { return LoomTextFace::default() };
    let style = text_style(family, size, weight, flags, 0, 0., 0.);
    let id = system.resolve_font(&style.font);
    LoomTextFace {
        ascent: system.ascent(id, px(style.size)).into(),
        descent: f32::from(system.descent(id, px(style.size))).abs(),
        cap_height: system.cap_height(id, px(style.size)).into(),
    }
}

#[ffi_export]
pub fn loom_text_free(id: u32) {
    STATE.with_borrow_mut(|s| {
        if let Some(removed) = s.blocks.remove(&id) {
            remove_source(s, id, &removed);
        }
    });
}

fn read<T: Default>(id: u32, f: impl FnOnce(&Block) -> T) -> T {
    block(id).map_or_else(T::default, |b| f(&b))
}

fn read_line<T: Default>(id: u32, line: u32, f: impl FnOnce(&Line) -> T) -> T {
    read(id, |b| b.lines.get(line as usize).map_or_else(T::default, |l| f(l)))
}

#[ffi_export]
pub fn loom_text_ascent(id: u32) -> f32 {
    read(id, |b| b.ascent)
}

#[ffi_export]
pub fn loom_text_descent(id: u32) -> f32 {
    read(id, |b| b.descent)
}

#[ffi_export]
pub fn loom_text_line_width(id: u32, line: u32) -> f32 {
    read_line(id, line, |l| l.width)
}

#[ffi_export]
pub fn loom_text_x(id: u32, line: u32, byte: u32) -> f32 {
    read_line(id, line, |l| l.x(byte as usize))
}

#[ffi_export]
pub fn loom_text_extent(id: u32, line: u32, start: u32, end: u32) -> LoomTextExtent {
    read_line(id, line, |l| l.extent(start as usize..end as usize))
}

#[ffi_export]
pub fn loom_text_glyph(id: u32, line: u32, byte: u32) -> LoomTextGlyph {
    read_line(id, line, |l| l.glyph(byte as usize))
}

#[ffi_export]
pub fn loom_text_byte(id: u32, line: u32, x: f32) -> u32 {
    read_line(id, line, |l| l.index(finite(x)) as u32)
}

#[ffi_export]
pub fn loom_text_right_to_left(id: u32, line: u32) -> bool {
    read_line(id, line, |l| l.segments.iter().any(|s| s.rtl))
}

#[ffi_export]
pub fn loom_text_extents(id: u32, line: u32, from: u32, to: u32) -> u32 {
    read_line(id, line, |l| l.extents(from as usize..to as usize).len() as u32)
}

#[ffi_export]
pub fn loom_text_extent_edge(id: u32, line: u32, from: u32, to: u32, index: u32, end: bool) -> f32 {
    read_line(id, line, |l| {
        l.extents(from as usize..to as usize).get(index as usize).map_or(0., |e| if end { e.end } else { e.start })
    })
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use gpui::{TestAppContext, TestDispatcher};

    fn system() -> Rc<WindowTextSystem> {
        let mut cx = TestAppContext::build_with_text_system(TestDispatcher::new(0), None, gpui_platform::current_text_system());
        cx.add_empty_window().update(|window, _| window.text_system().clone())
    }

    fn style(weight: f32, kern: f32) -> Style {
        let mut font = font(".SystemUIFont");
        font.weight = FontWeight(weight);
        Style { font, size: 13., color: rgba(255).into(), gap: 0., underline: false, strike: false, kern, attachment: None }
    }

    fn rows(text: &str, width: usize) -> Vec<Row> {
        let mut rows = vec![];
        let mut from = 0;
        for end in text.char_indices().map(|(i, c)| i + c.len_utf8()).filter(|end| end % width < 2 || *end == text.len()) {
            rows.push(Row { range: from..end, cut: None });
            from = end;
        }
        rows
    }

    #[test]
    fn tabs_reach_the_stops_of_their_line() {
        let system = system();
        let line = |text: &str, spans: &[Span], row: Row| Shaper::new(&system, text, spans).line(&row, &style(400., 0.));
        let whole = |text: &str| line(text, &sized(text, &[(text.len(), 13.)]), Row { range: 0..text.len(), cut: None });
        let near = |a: f32, b: f32| assert!((a - b).abs() < 0.01, "{a} {b}");

        let plain = whole("a\tb\tc");
        near(plain.x(2), 28.);
        near(plain.x(4), 56.);
        near(plain.width, 56. + whole("c").width);
        assert_eq!(plain.index(40.), 3);

        let mixed = "ab\tcd\te";
        let spans = sized(mixed, &[(1, 13.), (4, 20.), (7, 9.)]);
        let parts = line(mixed, &spans, Row { range: 0..7, cut: None });
        near(parts.x(3), 28.);
        near(parts.x(6), 56.);

        let far = whole(&"\t".repeat(14));
        near(far.x(12), 336.);
        near(far.x(14), 336.);

        let hebrew = whole("\u{5d0}\t\u{5d1}");
        near(hebrew.width, 28.);
        near(hebrew.x(2), 28. - whole("\u{5d0}").width);
        near(hebrew.x(3), whole("\u{5d1}").width);
        let long = whole("\u{5d0}\t\u{5d1}\u{5d1}\u{5d1}\u{5d1}");
        near(long.x(3), long.width - 28.);
        let hung = whole("\u{5d0}\t  ");
        near(hung.x(3), 0.);
        near(hung.x(5), -whole("\u{5d0}  \u{5d0}").width + 2. * whole("\u{5d0}").width);

        let text = "a\tbcdef\tg";
        let cut = line(text, &sized(text, &[(text.len(), 13.)]), Row { range: 0..text.len(), cut: Some(3..6) });
        near(cut.x(2), 28.);
        let open = whole(text);
        near(cut.x(8) - cut.x(6), open.x(8) - open.x(6));
    }

    #[test]
    fn bars_follow_the_rules_of_core_text() {
        let system = system();
        let text = "Strike  ";
        let look = Style { underline: true, strike: true, ..style(400., 0.) };
        let spans = [Span { range: 0..text.len(), style: look.clone() }];
        let line = Shaper::new(&system, text, &spans).line(&Row { range: 0..text.len(), cut: None }, &look);
        let segment = &line.segments[0];
        let bars: Vec<_> = segment.bars(&line, 0..text.len(), &look, &system).collect();
        assert_eq!(bars.len(), 2);
        assert_eq!(bars[0], [0., segment.width.ceil(), 1., 2.]);
        assert_eq!(bars[1][..2], [0., line.width.ceil()]);
        assert!(bars[1][1] < bars[0][1]);
        assert!((bars[1][3] - bars[1][2] - 13. * STRIKE_WEIGHT).abs() < 0.001);
    }

    fn shown(block: &Block) -> Vec<(Row, f32, Vec<(usize, usize, f32, f32)>)> {
        let segments = |l: &Line| l.segments.iter().map(|s| (s.start, s.len, s.x, s.width)).collect();
        block.lines.iter().map(|l| (l.row.clone(), l.width, segments(l))).collect()
    }

    fn sized(text: &str, parts: &[(usize, f32)]) -> Vec<Span> {
        let mut from = 0;
        parts.iter().map(|&(end, size)| Span { range: std::mem::replace(&mut from, end)..end.min(text.len()), style: Style { size, ..style(400., 0.) } }).collect()
    }

    fn places(line: &Line) -> Vec<(Range<usize>, f32)> {
        let mut places: Vec<_> = line.segments.iter().map(|s| (s.start..s.start + s.len, s.x)).collect();
        places.sort_by(|a, b| a.1.total_cmp(&b.1));
        places
    }

    #[test]
    fn a_paragraph_break_after_hebrew_keeps_the_following_clusters() {
        let system = system();
        for separator in ["\r\n", "\r", "\u{2029}"] {
            let prefix = format!("שלום{separator}");
            let text = format!("{prefix}AB12");
            let spans = sized(&text, &[(text.len(), 13.)]);
            let shaper = Shaper::new(&system, &text, &spans);
            let mut clusters = Vec::new();
            shaper.clusters(&mut clusters);
            let tail = clusters.iter().filter(|c| c.start as usize >= prefix.encode_utf16().count()).collect::<Vec<_>>();
            assert_eq!(tail.len(), 4, "{text:?}");
            assert!(tail.iter().all(|c| c.advance > 0. && c.length == 1));
        }
    }

    #[test]
    fn changing_the_first_strong_letter_reorders_earlier_lines_in_its_paragraph() {
        let system = system();
        let base = style(400., 0.);
        let layout = |word: &str, known: Option<&Block>| {
            let mut text = String::new();
            let mut rows = Vec::new();
            for line in ["Hi ", "12\n", "(34) ", &format!("... {word}! "), "רו"] {
                let start = text.len();
                text.push_str(line);
                rows.push(Row { range: start..text.len(), cut: None });
            }
            let spans = sized(&text, &[(text.len(), 13.)]);
            let shaper = Shaper::new(&system, &text, &spans);
            let mut block = shaper.block(&rows, &base, known);
            block.source = Storage::Saved(Rc::new(Source { key: 0, order: shaper.order, text, spans, base: base.clone() }));
            block
        };
        let old = layout("call", None);
        let edited = layout("אב", Some(&old));
        let fresh = layout("אב", None);
        assert_ne!(old.lines[2].x(6), fresh.lines[2].x(6));
        assert_eq!(shown(&edited), shown(&fresh));
        assert!(Rc::ptr_eq(&old.lines[0], &edited.lines[0]));
    }

    #[test]
    fn pieces_of_a_right_to_left_line_stand_from_right_to_left() {
        let system = system();
        let text = "אחד שתיים שלוש";
        let (one, two) = (text.find('ש').unwrap(), text.rfind(' ').unwrap());
        let mut spans = sized(text, &[(one, 13.), (two, 17.), (text.len(), 13.)]);
        let line = Shaper::new(&system, text, &spans).shape(0..text.len());
        assert_eq!(places(&line).into_iter().map(|(range, _)| range).collect::<Vec<_>>(), [two..text.len(), one..two, 0..one]);
        assert_eq!(line.x(0), line.width);
        assert!(line.x(text.len()).abs() < 0.01);
        spans[1].style.attachment = Some(20.);
        let line = Shaper::new(&system, text, &spans).shape(0..text.len());
        let picture = line.extents(one..two);
        assert_eq!(picture.len(), 1);
        assert!((picture[0].end - picture[0].start - 20.).abs() < 0.01);
        assert!((line.extents(0..one)[0].start - picture[0].end).abs() < 0.01);
    }

    #[test]
    fn latin_words_and_numbers_keep_their_order_between_hebrew_ones() {
        let system = system();
        let text = "שלום one two 12 עולם";
        let spans = sized(text, &[(text.len(), 13.)]);
        let line = Shaper::new(&system, text, &spans).shape(0..text.len());
        let at = |word: &str| line.extents(text.find(word).map(|i| i..i + word.len()).unwrap())[0].start;
        assert!(at("עולם") < at("one") && at("one") < at("two") && at("two") < at("12") && at("12") < at("שלום"));
        let text = "one שלום עולם two";
        let spans = sized(text, &[(text.len(), 13.)]);
        let line = Shaper::new(&system, text, &spans).shape(0..text.len());
        let at = |word: &str| line.extents(text.find(word).map(|i| i..i + word.len()).unwrap())[0].start;
        assert!(at("one") < at("עולם") && at("עולם") < at("שלום") && at("שלום") < at("two"));
    }

    #[test]
    fn brackets_around_a_number_face_it_in_a_hebrew_line() {
        let system = system();
        let text = "שלום (4) five";
        let spans = sized(text, &[(text.len(), 13.)]);
        let line = Shaper::new(&system, text, &spans).shape(0..text.len());
        let at = |c: char| line.extents(text.find(c).map(|i| i..i + 1).unwrap())[0].start;
        assert!(at('f') < at(')') && at(')') < at('4') && at('4') < at('('));
        let space = text.rfind(' ').unwrap();
        assert!(line.extents(space..space + 1)[0].start < at(')'));
        assert_eq!((mirrored('('), mirrored('\u{bb}'), mirrored('4')), (')', '\u{ab}', '4'));
    }

    #[test]
    fn signs_between_numbers_face_the_way_they_do_between_hebrew_words() {
        let system = system();
        let sign = |text: &str, sign: char| {
            let spans = sized(text, &[(text.len(), 13.)]);
            let line = Shaper::new(&system, text, &spans).shape(0..text.len());
            let index = text.find(sign).unwrap();
            let glyphs = line.segments.iter().flat_map(|s| s.layout.iter().flat_map(|l| &l.runs).flat_map(|r| &r.glyphs).map(|g| (s.start + g.index, g.id)));
            glyphs.into_iter().find(|(at, _)| *at == index).map(|(_, id)| id)
        };
        for c in ['(', '<', '\u{ab}', '‹', '›', '≤', '≥', '⟨', '4'] {
            let between_words = sign(&format!("אב {c} גד"), c);
            assert!(between_words.is_some());
            assert_eq!(sign(&format!("אב 3 {c} 5"), c), between_words, "{c}");
        }
    }

    #[test]
    fn a_wrapped_right_to_left_text_keeps_its_direction_and_hides_the_space() {
        let system = system();
        let text = "שלום לכולם one two";
        let spans = sized(text, &[(text.len(), 13.)]);
        let shaper = Shaper::new(&system, text, &spans);
        let end = text.find("one").unwrap();
        let first = shaper.shape(0..end - 1);
        let rows = [Row { range: 0..end, cut: None }, Row { range: end..text.len(), cut: None }];
        let block = shaper.block(&rows, &style(400., 0.), None);
        let line = &block.lines[0];
        assert_eq!(line.width, first.width);
        assert!((line.x(0) - line.width).abs() < 0.01);
        assert!(block.lines[1].x(block.lines[1].row.range.start) < 1.);
    }

    #[test]
    fn the_ellipsis_of_a_right_to_left_line_is_on_the_left() {
        let system = system();
        let text = "שלום לכולם וברוכים הבאים";
        let spans = sized(text, &[(text.len(), 13.)]);
        let row = Row { range: 0..text.len(), cut: Some(text.find(' ').unwrap()..text.len()) };
        let line = Shaper::new(&system, text, &spans).line(&row, &style(400., 0.));
        let dots = line.segments.iter().find(|s| s.len == 0).unwrap();
        assert!(dots.x == 0. && line.segments[0].x >= dots.width);
        assert_eq!(line.x(text.len()), 0.);
    }

    #[test]
    fn a_point_in_every_right_to_left_script_finds_the_letter_under_it() {
        let system = system();
        for text in ["שלום a", "\u{1e900}\u{1e901}\u{1e902} a", "\u{10d00}\u{10d01} a", "\u{10900}\u{10901} a", "\u{200f}Hello"] {
            let spans = sized(text, &[(text.len(), 13.)]);
            let line = Shaper::new(&system, text, &spans).shape(0..text.len());
            for (index, c) in text.char_indices().filter(|(_, c)| c.is_alphabetic()) {
                let (next, glyph) = (index + c.len_utf8(), line.glyph(index));
                let quarter = (glyph.right - glyph.left) / 4.;
                let (left, right) = (line.index(glyph.left + quarter), line.index(glyph.right - quarter));
                assert_eq!((left, right), if c.is_ascii() { (index, next) } else { (next, index) }, "{text:?} {c:?}");
            }
        }
    }

    #[test]
    fn a_point_never_splits_a_letter_of_several_glyphs() {
        let system = system();
        for text in ["नमस्ते", "क्\u{200d}ष a", "a 😀\u{200d}😁 b", "ab\r\ncd", "אב 😀\u{200d}😁 ג"] {
            let spans = sized(text, &[(text.len(), 13.)]);
            let line = Shaper::new(&system, text, &spans).shape(0..text.len());
            let letters: Vec<usize> = GraphemeClusterSegmenter::new().segment_str(text).collect();
            for step in 0..=(line.width * 4.) as usize {
                let x = step as f32 / 4.;
                let found = line.index(x);
                let nearest = letters.iter().map(|&letter| (line.x(letter) - x).abs()).fold(f32::MAX, f32::min);
                assert!(letters.contains(&found), "{text:?} at {x} is split at {found}");
                assert!((line.x(found) - x).abs() <= nearest + 0.01, "{text:?} at {x} is nearer to another letter than {found}");
            }
        }
    }

    #[test]
    fn a_point_finds_the_letter_under_it() {
        let system = system();
        let text = "אבגד abc";
        let spans = sized(text, &[(4, 13.), (text.len(), 18.)]);
        let line = Shaper::new(&system, text, &spans).shape(0..text.len());
        for i in text.char_indices().map(|(i, _)| i).filter(|i| *i != 8 && *i != 9) {
            assert_eq!(line.index(line.x(i)), i);
        }
        assert_eq!(line.index(line.width + 50.), 0);
    }

    #[test]
    fn a_zooming_text_is_rastered_in_quarters_of_a_pixel() {
        for device in [1., 1.25, 2.] {
            let mut sizes = vec![];
            for step in 0..=300 {
                let exact = 14. * (1. - step as f32 / 10_000.);
                assert_eq!(raster_size(exact, false, RASTER_STEPS, device), px(exact));
                let size = raster_size(exact, true, RASTER_STEPS, device);
                assert!((f32::from(size) - exact).abs() * device < 0.1251, "{size} instead of {exact} at {device}");
                sizes.push(size);
            }
            sizes.dedup();
            assert!(sizes.len() < 6, "{} sizes at {device}", sizes.len());
        }
        assert!(raster_size(0.001, true, RASTER_STEPS, 1.) > px(0.));
    }

    #[test]
    fn piece_parts_keep_cluster_owners_and_visual_order() {
        let indices = [0, 1, 1, 4, 7, 5, 6, 9];
        let cut = |range: Range<usize>| parts(indices.iter().copied(), &range);
        assert_eq!(cut(1..2), vec![1..3]);
        assert!(cut(2..4).is_empty());
        assert_eq!(cut(1..5), vec![1..4]);
        assert_eq!(cut(4..7), vec![3..4, 5..7]);
        assert!(cut(4..4).is_empty());
        assert!(cut(7..3).is_empty());
        assert!(cut(20..30).is_empty());
    }

    #[test]
    fn piece_slabs_merge_neighbours_and_ignore_zero_advances() {
        let positions = [(0., false), (8., false), (8., true), (15., true), (24., false)];
        assert_eq!(slabs(positions.into_iter(), 30.), vec![8.0..24.0]);
        let rtl = [(0., true), (9., false), (17., true)];
        assert_eq!(slabs(rtl.into_iter(), 25.), vec![-100_000.0..9.0, 17.0..100_000.0]);
        assert!(slabs([(0., false), (8., false)].into_iter(), 15.).is_empty());
    }

    #[test]
    fn piece_uses_the_original_layout_and_keeps_absolute_indices() {
        let system = bundled();
        let text = "office\nABC مرحبا";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        let rows = [Row { range: 0..6, cut: None }, Row { range: 7..text.len(), cut: None }];
        let source = Rc::new(shaper.block(&rows, &spans[0].style, None));
        let layout = source.lines[0].segments[0].layout.as_ref().unwrap();
        let original = layout.runs.iter().flat_map(|run| run.glyphs.iter()).collect::<Vec<_>>();
        let passes = source.passes(1..4, false);
        assert!(!passes.is_empty());
        assert!(passes.iter().all(|pass| pass.line == 0));
        let view = Block {
            lines: Vec::new(),
            ascent: source.ascent,
            descent: source.descent,
            source: Storage::Piece(source.clone(), passes),
        };
        let Storage::Piece(whole, passes) = &view.source else { panic!() };
        assert!(Rc::ptr_eq(whole, &source));
        let mut actual = Vec::new();
        for index in 0..passes.len() {
            let (_, segments, part) = view.drawing(index).unwrap();
            let kept = segments[0].layout.as_ref().unwrap();
            assert!(Arc::ptr_eq(kept, layout));
            for run in part.runs(kept) {
                for glyph in part.glyphs(run) {
                    actual.push((glyph.index, glyph.id, glyph.position));
                }
            }
        }
        let expected = original.iter().filter(|g| (1..4).contains(&g.index))
            .map(|g| (g.index, g.id, g.position)).collect::<Vec<_>>();
        assert_eq!(actual, expected);
        for index in 1..6 {
            if !original.iter().any(|g| g.index == index) {
                assert!(source.passes(index..index + 1, false).is_empty());
            }
        }
        let second = source.passes(7..10, false);
        assert!(!second.is_empty());
        assert!(second.iter().all(|pass| pass.line == 1));
        assert!(source.passes(6..7, false).is_empty());
        assert!(source.passes(0..0, true).is_empty());
    }

    #[test]
    fn piece_treats_the_truncation_token_separately() {
        let system = system();
        let text = "one two three";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        for cut in [0..8, 3..8, 3..text.len()] {
            let row = Row { range: 0..text.len(), cut: Some(cut.clone()) };
            let block = shaper.block(&[row], &spans[0].style, None);
            let token = block.passes(0..0, true);
            assert_eq!(token.len(), 1);
            assert_eq!(block.lines[0].segments[token[0].segment].len, 0);
            let visible = block.passes(0..text.len(), false);
            assert!(visible.iter().all(|pass| block.lines[0].segments[pass.segment].len > 0));
            assert!(block.passes(cut, false).is_empty());
            assert_eq!(block.passes(0..text.len(), true).len(), visible.len() + 1);
        }
    }

    #[test]
    fn piece_distinguishes_empty_segments_from_tokens() {
        let system = system();
        let text = "x\n\none two three\nz";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        let empty = Row { range: 2..2, cut: None };
        let block = shaper.block(&[empty], &spans[0].style, None);
        assert!(block.passes(0..0, true).is_empty());
        for cut in [3..11, 6..11, 6..16] {
            let row = Row { range: 3..16, cut: Some(cut.clone()) };
            let block = shaper.block(&[row], &spans[0].style, None);
            let tokens = block.passes(0..0, true);
            assert_eq!(tokens.len(), 1);
            let token = &block.lines[0].segments[tokens[0].segment];
            assert_eq!(&*token.text, ELLIPSIS);
            assert!(block.passes(cut.clone(), false).is_empty());
            let suffix = block.passes(11..12, false);
            if cut.end == 16 {
                assert!(suffix.is_empty());
            } else {
                assert!(!suffix.is_empty());
                assert!(suffix.iter().all(|pass| block.lines[0].segments[pass.segment].start == 11));
            }
        }
    }

    #[test]
    fn piece_marks_keep_colours_positions_and_decorations() {
        let system = system();
        install(system.clone());
        let text = "ABCDEF";
        let mut spans = colored(text, &[3]);
        for span in &mut spans {
            span.style.underline = true;
            span.style.strike = true;
        }
        let shaper = Shaper::new(&system, text, &spans);
        let row = Row { range: 0..text.len(), cut: None };
        let source = Rc::new(shaper.block(&[row], &spans[0].style, None));
        let passes = source.passes(2..5, false);
        assert!(passes.iter().any(|p| matches!(p.part, Part::Bars) && p.clip.is_some()));
        let count = passes.len();
        let view = Block {
            lines: Vec::new(),
            ascent: source.ascent,
            descent: source.descent,
            source: Storage::Piece(source.clone(), passes),
        };
        let glyphs = |marks: Vec<Mark>| marks.into_iter().filter_map(|mark| match mark {
            Mark::Glyph { origin, font_id, glyph_id, size, color } => Some((origin, font_id, glyph_id, size, color)),
            Mark::Rect(..) => None,
        }).collect::<Vec<_>>();
        let whole = glyphs(source.marks(0, 12., 30., 2., 0.8, None).unwrap());
        let marks = (0..count).flat_map(|i| view.marks(i, 12., 30., 2., 0.8, None).unwrap()).collect::<Vec<_>>();
        assert_eq!(marks.iter().filter(|mark| matches!(mark, Mark::Rect(..))).count(), 4);
        assert_eq!(glyphs(marks), whole[2..5]);
    }

    #[test]
    fn right_to_left_piece_clips_both_bars_and_leaves_glyph_passes_clean() {
        let system = system();
        install(system.clone());
        let text = "אבגדה";
        let style = Style { underline: true, strike: true, ..style(400., 0.) };
        let spans = [Span { range: 0..text.len(), style }];
        let shaper = Shaper::new(&system, text, &spans);
        let row = Row { range: 0..text.len(), cut: None };
        let source = Rc::new(shaper.block(&[row], &spans[0].style, None));
        let line = &source.lines[0];
        let cut = "אב".len();
        let edge = line.x(cut);
        assert!(edge > 0. && edge < line.width);
        let passes = source.passes(0..cut, false);
        let view = Block {
            lines: Vec::new(),
            ascent: source.ascent,
            descent: source.descent,
            source: Storage::Piece(source.clone(), passes),
        };
        let Storage::Piece(_, passes) = &view.source else { panic!() };
        let mut bars = 0;
        let mut glyphs = 0;
        for (i, pass) in passes.iter().enumerate() {
            for mark in view.marks(i, 0., 20., 1., 1., None).unwrap() {
                match mark {
                    Mark::Rect(bounds, _) => {
                        assert!(matches!(pass.part, Part::Bars));
                        let clip = pass.clip.as_ref().unwrap();
                        assert!((f32::from(bounds.left()).max(clip.start) - edge).abs() < 0.01);
                        assert!((f32::from(bounds.right()).min(clip.end) - line.width.ceil()).abs() < 0.01);
                        bars += 1;
                    }
                    Mark::Glyph { .. } => {
                        assert!(matches!(pass.part, Part::Glyphs(..)));
                        glyphs += 1;
                    }
                }
            }
        }
        assert_eq!(bars, 2);
        assert!(glyphs > 0);
    }

    #[test]
    fn piece_handles_are_independent_and_release_their_source() {
        reset();
        install(system());
        loom_text_begin();
        loom_text_span(c"abcdef".into(), c".SystemUIFont".into(), 14., 400., 0, 0xff, 0., 0.);
        loom_text_line(0, 6, false, 0, 0);
        let id = loom_text_end();
        let original = block(id).unwrap();
        let a = loom_text_piece(id, 0, 2, false);
        let b = loom_text_piece(id, 2, 6, false);
        assert_ne!(a.id, b.id);
        assert_eq!(loom_text_piece(id, 2, 2, false).count, 0);
        assert_eq!(loom_text_piece(id, 4, 2, false).count, 0);
        assert_eq!(count(), 3);
        loom_text_free(id);
        assert!(block(a.id).unwrap().marks(0, 0., 20., 1., 1., None).is_some());
        assert_eq!(loom_text_pass(b.id, 0).line, 0);
        loom_text_free(a.id);
        loom_text_free(b.id);
        assert_eq!(Rc::strong_count(&original), 1);
        assert_eq!(count(), 0);
        reset();
    }

    #[test]
    fn a_text_that_grows_keeps_its_first_lines() {
        let system = system();
        let base = style(400., 0.);
        let words = ["one", "שלום", "streaming", "مرحبا", "(12:45)", "layout,", "👩‍👩‍👧", "a-b", "end.\n"];
        let (mut text, mut known, mut kept) = (String::new(), None::<Block>, 0);
        for i in 0..160 {
            text = if i == 120 { text.replacen("streaming", "changed", 3) } else { format!("{text}{} ", words[(i * 5 + i / 7) % words.len()]) };
            let spans = [Span { range: 0..text.len(), style: base.clone() }];
            let shaper = Shaper::new(&system, &text, &spans);
            let rows = rows(&text, 40);
            let mut block = shaper.block(&rows, &base, known.as_ref());
            assert_eq!(shown(&block), shown(&shaper.block(&rows, &base, None)), "{text}");
            kept += known.as_ref().map_or(0, |b| b.lines.iter().zip(&block.lines).filter(|(a, b)| Rc::ptr_eq(a, b)).count());
            block.source = Storage::Saved(Rc::new(Source { key: 0, order: shaper.order, text: text.clone(), spans: spans.into(), base: base.clone() }));
            known = Some(block);
        }
        assert!(kept > 1000, "{kept}");
    }

    #[test]
    fn clusters_cover_the_text_and_add_up_to_its_width() {
        let system = system();
        for text in ["Résumé fi 👋🏽 e\u{301}", "שלום, one (12:45)", "مرحبا بالعالم لا", "日本語 a\nb"] {
            for kern in [0., 1.5] {
                let spans = [Span { range: 0..text.len(), style: style(400., kern) }];
                let shaper = Shaper::new(&system, text, &spans);
                let mut clusters = Vec::new();
                shaper.clusters(&mut clusters);
                let mut at = 0;
                for cluster in &clusters {
                    assert_eq!(cluster.start, at, "{text}");
                    at += cluster.length;
                }
                assert_eq!(at as usize, text.encode_utf16().count(), "{text}");
                let width: f32 = clusters.iter().map(|c| c.advance).sum();
                assert!((width - shaper.shape(0..text.len()).width).abs() < 0.01, "{text}");
            }
        }
    }

    #[test]
    fn a_cut_line_shows_its_head_the_ellipsis_and_its_tail() {
        let system = system();
        let text = "one two three";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        let row = Row { range: 0..text.len(), cut: Some(3..8) };
        let line = shaper.line(&row, &style(700., 0.));
        let parts: Vec<_> = line.segments.iter().map(|s| (s.start, s.len)).collect();
        assert_eq!(parts, [(0, 3), (3, 0), (8, 5)]);
        assert_eq!(line.segments[1].styles[0].1.font.weight.0, 700.);
        assert_eq!(line.width, line.segments[2].x + line.segments[2].width);
        assert_eq!(line.row, row);
    }

    fn test_layout(glyphs: &[(usize, f32)], width: f32, len: usize) -> LineLayout {
        let runs = vec![gpui::ShapedRun {
            font_id: gpui::FontId(0),
            glyphs: gpui::ShapedGlyphs::from_vec(
                glyphs
                    .iter()
                    .map(|&(index, x)| gpui::ShapedGlyph { id: gpui::GlyphId(1), position: point(px(x), px(0.)), index, is_emoji: false })
                    .collect(),
            ),
        }];
        LineLayout { font_size: px(10.), width: px(width), ascent: px(8.), descent: px(2.), runs, len }
    }

    fn shaped(glyphs: &[(usize, f32)], width: f32, len: usize, kern: f32, rtl: bool) -> Line {
        let layout = spaced(&test_layout(glyphs, width, len), "", px(kern));
        let style = Style {
            font: font("test"),
            size: 10.,
            color: Hsla::default(),
            gap: 0.,
            underline: false,
            strike: false,
            kern,
            attachment: None,
        };
        let width = layout.width.into();
        let segment = Segment { x: 5., width, start: 0, len, rtl, text: SharedString::default(), layout: Some(Arc::new(layout)), styles: vec![(len, style)], gaps: vec![], clusters: OnceCell::new() };
        Line::new(Row { range: 0..len, cut: None }, width, vec![segment])
    }

    fn edges(line: &Line, bytes: Range<usize>) -> Vec<(f32, f32, u32, bool)> {
        bytes.map(|b| line.glyph(b)).map(|g| (g.left, g.right, g.start, g.backwards)).collect()
    }

    #[test]
    fn glyphs_report_their_edges_and_direction() {
        let line = shaped(&[(0, 0.), (1, 10.), (2, 16.)], 20., 3, 1., false);
        assert_eq!(edges(&line, 0..4), [(5., 16., 0, false), (16., 23., 1, false), (23., 28., 2, false), (28., 28., 3, false)]);
        let line = shaped(&[(4, 0.), (2, 10.), (0, 16.)], 20., 6, 0., true);
        assert_eq!(edges(&line, 0..7), [
            (21., 25., 0, true), (21., 25., 0, true), (15., 21., 2, true), (15., 21., 2, true), (5., 15., 4, true), (5., 15., 4, true), (5., 5., 6, true),
        ]);
        let line = shaped(&[(0, 0.), (1, 6.), (6, 12.), (4, 18.)], 24., 8, 0., false);
        assert_eq!([0, 1, 4, 6].map(|b| line.glyph(b).backwards), [false, false, true, true]);
    }

    #[test]
    fn a_ligature_and_a_mark_are_one_glyph() {
        let line = shaped(&[(0, 0.), (3, 12.), (3, 20.)], 20., 6, 0., false);
        assert_eq!((line.glyph(0).glyphs, line.glyph(3).glyphs, line.glyph(6).glyphs), (1, 2, 0));
        assert_eq!(edges(&line, 0..6), [
            (5., 17., 0, false), (5., 17., 0, false), (5., 17., 0, false), (17., 25., 3, false), (17., 25., 3, false), (17., 25., 3, false),
        ]);
    }

    #[test]
    fn the_cut_is_the_ellipsis_and_a_trailing_space_keeps_its_width() {
        let system = system();
        let text = "one two three ";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        let line = shaper.line(&Row { range: 0..text.len(), cut: Some(4..text.len()) }, &style(400., 0.));
        let (space, dots) = (line.glyph(3), line.glyph(4));
        assert_eq!((space.right, dots.start), (dots.left, 4));
        assert_eq!((dots.left, dots.right), (line.segments[0].width, line.width));
        assert!(space.left < space.right && dots.left < dots.right);
        assert_eq!((line.glyph(6).left, line.glyph(6).right), (dots.left, dots.left));
        let line = shaper.line(&Row { range: 0..text.len(), cut: None }, &style(400., 0.));
        let space = line.glyph(13);
        assert!((space.left - line.width).abs() <= f32::EPSILON * line.width, "{space:?} {}", line.width);
        assert!(space.right > space.left.max(line.width));
    }

    #[test]
    fn a_caret_stands_between_the_letters_of_a_right_to_left_ligature() {
        for (kern, middle) in [(0., 25.), (2., 28.)] {
            let mut line = shaped(&[(4, 0.), (0, 10.)], 30., 6, kern, true);
            line.segments[0].text = "لام".into();
            assert_eq!([0, 2, 4, 6].map(|byte| line.x(byte)), [35. + kern * 2., middle, 15. + kern, 5.]);
            assert_eq!([0, 2, 4, 6].map(|byte| line.index(line.x(byte))), [0, 2, 4, 6]);
            assert_eq!((line.index(middle + 4.), line.index(middle - 4.)), (2, 2));
        }
    }

    #[test]
    fn a_point_in_spaced_hebrew_finds_the_letter_drawn_there() {
        let system = system();
        let text = "שלום לכולם";
        for kern in [0., 5.] {
            let spans = [Span { range: 0..text.len(), style: style(400., kern) }];
            let line = Shaper::new(&system, text, &spans).shape(0..text.len());
            for (i, c) in text.char_indices() {
                let (right, left) = (line.x(i), line.x(i + c.len_utf8()));
                assert!(right - left > kern, "{c}");
                assert_eq!(line.index(right - (right - left) * 0.25), i, "{c}");
                assert_eq!(line.index(right - (right - left) * 0.75), i + c.len_utf8(), "{c}");
            }
        }
    }

    fn colored(text: &str, changes: &[usize]) -> Vec<Span> {
        let ends = changes.iter().copied().chain([text.len()]);
        let starts = [0].into_iter().chain(changes.iter().copied());
        let color = |i: usize| if i % 2 == 0 { rgba(0x000000ff) } else { rgba(0x3390ecff) };
        starts.zip(ends).enumerate().map(|(i, (start, end))| Span { range: start..end, style: Style { color: color(i).into(), ..style(400., 0.) } }).collect()
    }

    #[test]
    fn the_caret_stands_where_a_right_to_left_character_begins() {
        let (system, text) = (system(), "שלום");
        for kern in [0., 1.5] {
            let line = Shaper::new(&system, text, &[Span { range: 0..text.len(), style: style(400., kern) }]).shape(0..text.len());
            let places: Vec<f32> = text.char_indices().map(|(i, _)| i).chain([text.len()]).map(|i| line.x(i)).collect();
            assert!((places[0] - line.width).abs() < 1. && places[4].abs() < 1., "{places:?} in {}", line.width);
            assert!(places.windows(2).all(|pair| pair[1] < pair[0]), "{places:?}");
            for (i, (byte, _)) in text.char_indices().enumerate() {
                assert_eq!(line.index((places[i] * 3. + places[i + 1]) / 4.), byte);
            }
        }
    }

    #[test]
    fn a_line_of_two_directions_has_a_caret_for_each_part() {
        let system = system();
        let shape = |text: &str| Shaper::new(&system, text, &[Span { range: 0..text.len(), style: style(400., 0.) }]).shape(0..text.len());
        let line = shape("שלום abc");
        assert!((line.x(0) - line.width).abs() < 1.);
        assert!(line.x(9) < 1. && line.x(9) < line.x(10) && line.x(10) < line.x(11) && line.x(11) < line.x(12));
        assert_eq!((line.index(1.), line.index(line.width - 1.)), (9, 0));
        let line = shape("abc שלום");
        assert_eq!(line.x(0), 0.);
        assert!(line.x(4) > line.x(12) && line.x(12) > line.x(3));
    }

    #[test]
    fn a_point_beside_a_line_is_at_the_end_that_is_drawn_there() {
        let system = system();
        for (text, left, right) in [("abc", 0, 3), ("שלום", 8, 0), ("שלום abc", 12, 0), ("abc שלום", 0, 12)] {
            let line = Shaper::new(&system, text, &[Span { range: 0..text.len(), style: style(400., 0.) }]).shape(0..text.len());
            assert_eq!((line.index(-1.), line.index(line.width + 1.)), (left, right), "{text}");
        }
    }

    #[test]
    fn right_to_left_spaces_before_zero_are_inside_the_measured_width() {
        let text = "שלום   ";
        let glyphs = [(10, -11.36), (9, -7.57), (8, -3.79), (6, 0.), (4, 9.42), (2, 12.85), (0, 20.30)];
        let layout = Arc::new(test_layout(&glyphs, 42.46, text.len()));
        for kern in [0., 1.5] {
            let segment = placed(text, 0, true, layout.clone(), vec![(text.len(), style(400., kern))]);
            let line = Line::new(Row { range: 0..text.len(), cut: None }, segment.width, vec![segment]);
            for byte in "שלום".len()..=text.len() {
                assert_eq!(line.index(line.x(byte)), byte);
            }
            let advance: f32 = line.glyphs().iter().map(|(_, width)| width).sum();
            assert!((advance - line.width).abs() < 0.01);
            assert!((line.width - 42.46 - kern * 7.).abs() < 0.01);
            assert!((line.x(8) - 11.36 - kern * 3.).abs() < 0.01);
        }
        assert_eq!(layout.runs[0].glyphs[0].position.x, px(-11.36));
        let normalized = Arc::new(test_layout(&[(2, 0.), (0, 4.)], 14., 3));
        let segment = placed("א ", 0, true, normalized.clone(), vec![(3, style(400., 0.))]);
        assert!(Arc::ptr_eq(&normalized, segment.layout.as_ref().unwrap()));
    }

    #[test]
    fn spaces_to_the_left_of_a_right_to_left_line_keep_their_carets() {
        let system = system();
        let text = "שלום   ";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let line = Shaper::new(&system, text, &spans).line(&Row { range: 0..text.len(), cut: None }, &spans[0].style);
        for byte in "שלום".len()..=text.len() {
            assert_eq!(line.index(line.x(byte)), byte);
        }
        assert_eq!(line.index(line.x(text.len()) - 1.), text.len());
    }

    #[test]
    fn a_text_keeps_its_layout_when_a_highlight_moves() {
        let system = system();
        for text in ["Mara met Ty and the office staff at the station", "Привет, встреча на станции", "مرحبا بالعالم"] {
            let segment = |changes: &[usize]| {
                let spans = colored(text, changes);
                Shaper::new(&system, text, &spans).shape(0..text.len()).segments.remove(0)
            };
            let plain = segment(&[]);
            let layout = plain.layout.clone().unwrap();
            let places: Vec<_> = text.char_indices().map(|(i, _)| i).filter(|i| *i > 0 && layout.runs.iter().any(|r| r.glyphs.iter().any(|g| g.index == *i))).collect();
            assert!(places.len() > 8, "{text}");
            for pair in places.windows(3).map(|p| [p[0], p[2]]) {
                let highlighted = segment(&pair);
                assert!(Arc::ptr_eq(&layout, highlighted.layout.as_ref().unwrap()), "{text} {pair:?}");
                assert_eq!(highlighted.width, plain.width);
                for glyph in layout.runs.iter().flat_map(|r| r.glyphs.iter()) {
                    let accent = highlighted.style(glyph.index).color == rgba(0x3390ecff).into();
                    assert_eq!(accent, (pair[0]..pair[1]).contains(&glyph.index), "{text} {pair:?}");
                }
            }
        }
    }

    #[test]
    fn a_click_on_a_kerned_letter_edge_returns_that_letter() {
        let system = system();
        for gap in [0., 4.] {
            let spans = [Span { range: 0..6, style: Style { gap, ..style(400., 10.) } }, Span { range: 6..12, style: style(400., 10.) }];
            let line = Shaper::new(&system, "iiiiiiWWWWWW", &spans).shape(0..12);
            let found: Vec<_> = (0..=12).map(|byte| line.index(line.x(byte))).collect();
            assert_eq!(found, (0..=12).collect::<Vec<_>>(), "{gap}");
        }
    }

    #[test]
    fn gaps_stand_on_both_sides_of_a_word_in_the_other_direction() {
        let system = system();
        for (text, start, end) in [("אבג 12 דהו", 7, 9), ("one שלום two", 4, 12)] {
            for (attachment, kern) in [(None, 0.), (None, 1.5), (Some(16.), 0.)] {
                let spans = |gap: f32| {
                    let span = |range: Range<usize>, gap: f32, attachment: Option<f32>| Span { range, style: Style { gap, attachment, ..style(400., kern) } };
                    [span(0..start, gap, None), span(start..end, gap, attachment), span(end..text.len(), 0., None)]
                };
                let (bare, padded) = (spans(0.), spans(4.));
                let plain = Shaper::new(&system, text, &bare).shape(0..text.len());
                let line = Shaper::new(&system, text, &padded).shape(0..text.len());
                assert!((line.width - plain.width - 8.).abs() < 0.01, "{text}");
                let (word, was) = (line.extent(start..end), plain.extent(start..end));
                assert!((word.left - was.left - 4.).abs() < 0.01 && (word.right - was.right - 4.).abs() < 0.01, "{text} {word:?} {was:?}");
                assert_eq!((word.gap, was.gap), (4., 0.), "{text}");
                for (index, _) in text.char_indices() {
                    assert_eq!(line.index(line.x(index)), plain.index(plain.x(index)), "{text} {index}");
                }
            }
        }
    }

    #[test]
    fn gaps_part_the_words_on_both_sides_without_splitting_them() {
        let system = system();
        for (text, start, end, is_right_to_left) in [("one two three", 4, 7, false), ("שלום עולם טוב לכולם", 9, 24, true), ("مرحبا بالعالم", 11, 25, true)] {
            for kern in [0., 1.5] {
                let spans = |gap: f32| {
                    let span = |range: Range<usize>, gap: f32| Span { range, style: Style { gap, ..style(400., kern) } };
                    [span(0..start, gap), span(start..end, gap), span(end..text.len(), 0.)].into_iter().filter(|s| !s.range.is_empty()).collect::<Vec<_>>()
                };
                let (bare, padded) = (spans(0.), spans(4.));
                let plain = Shaper::new(&system, text, &bare).shape(0..text.len());
                let shaper = Shaper::new(&system, text, &padded);
                let line = shaper.shape(0..text.len());
                let shapes = |line: &Line| line.segments[0].layout.iter().flat_map(|l| &l.runs).flat_map(|r| r.glyphs.iter()).map(|g| (g.id, g.index)).collect::<Vec<_>>();
                assert_eq!(shapes(&line), shapes(&plain), "{text}");
                assert!((line.width - plain.width - 8.).abs() < 0.01, "{text}");
                let (word, was, first) = (line.extent(start..end), plain.extent(start..end), line.extent(0..start));
                assert!((word.right - word.left - was.right + was.left).abs() < 0.01, "{text}");
                assert_eq!((word.gap, was.gap), (4., 0.), "{text}");
                let between = if is_right_to_left { first.left - word.right } else { word.left - first.right };
                assert!((between - 4.).abs() < 0.01, "{text} {between}");
                for (index, _) in text.char_indices() {
                    assert_eq!(line.index(line.x(index)), plain.index(plain.x(index)), "{text} {index}");
                }
                let cut = shaper.line(&Row { range: 0..text.len(), cut: Some(start + 2..text.len()) }, &style(400., 0.));
                let shown = cut.extent(start..end);
                assert_eq!(shown.gap, 0., "{text}");
                assert_eq!(if is_right_to_left { shown.left } else { shown.right - cut.width }, 0., "{text}");
            }
        }
    }

    #[test]
    fn only_a_color_change_inside_a_glyph_splits_the_text() {
        let system = system();
        let text = "Ty met 👩\u{200d}👩\u{200d}👧 there";
        let inside = text.find('\u{200d}').unwrap() + 3;
        let spans = colored(text, &[1, inside]);
        let shaper = Shaper::new(&system, text, &spans);
        let styles: Vec<_> = spans.iter().map(|s| (s.range.end, s.style.clone())).collect();
        let whole = system.layout_line(SharedString::from(text), px(13.), &runs(&styles, &[]), None);
        assert_eq!(changes_inside_glyphs(&whole, &styles), [inside]);
        let split = system.layout_line(SharedString::from(text), px(13.), &runs(&styles, &[inside]), None);
        assert!(Arc::ptr_eq(&split, shaper.shape(0..text.len()).segments[0].layout.as_ref().unwrap()));
        assert_eq!(split.x_for_index(1), whole.x_for_index(1));
        assert_eq!(split.x_for_index(2), whole.x_for_index(2));
    }

    #[test]
    fn thousands_of_tabs_in_one_line_are_placed_quickly() {
        let system = system();
        for (word, rtl) in [("a\t", false), ("\u{5d0}\t", true)] {
            let text = word.repeat(20_000);
            let ends: Vec<_> = (1..text.len()).filter(|end| end % word.len() == 0).collect();
            let mut spans = colored(&text, &ends);
            for span in &mut spans {
                span.style.gap = 1.;
            }
            let shaper = Shaper::new(&system, &text, &spans);
            let mut segments = shaper.pieces(0..text.len(), rtl);
            let begun = std::time::Instant::now();
            shaper.stop_tabs(0., &mut segments);
            assert!(begun.elapsed() < std::time::Duration::from_secs(1));
        }
    }

    #[test]
    fn thousands_of_colors_in_one_line_are_placed_quickly() {
        let system = system();
        let text = "ab ".repeat(20_000);
        let changes: Vec<_> = (1..text.len()).filter(|i| i % 3 == 1).collect();
        let styles: Vec<_> = colored(&text, &changes).into_iter().map(|s| (s.range.end, s.style)).collect();
        let layout = system.layout_line(SharedString::from(text.clone()), px(13.), &runs(&styles, &[]), None);
        let begun = std::time::Instant::now();
        assert!(changes_inside_glyphs(&layout, &styles).is_empty());
        assert!(begun.elapsed() < std::time::Duration::from_secs(1));
    }

    #[test]
    fn line_breaks_and_carriage_returns_inside_a_segment_match_spaces_across_run_counts() {
        let system = system();
        let raw = "Mara\rmet\nTy\r\nand the office staff";
        let expected = "Mara met Ty  and the office staff";
        for cuts in [
            &[][..],
            &[5][..],
            &[5, 9, 13][..],
            &[2, 5, 9, 13, 17, 21][..],
        ] {
            let raw_spans = colored(raw, cuts);
            let expected_spans = colored(expected, cuts);
            let raw_styles: Vec<_> = raw_spans.iter().map(|s| (s.range.end, s.style.clone())).collect();
            let expected_styles: Vec<_> = expected_spans.iter().map(|s| (s.range.end, s.style.clone())).collect();
            let raw_shaper = Shaper::new(&system, raw, &raw_spans);
            let expected_shaper = Shaper::new(&system, expected, &expected_spans);
            let raw_segment = raw_shaper.segment(raw, 0, false, raw_styles);
            let expected_segment = expected_shaper.segment(expected, 0, false, expected_styles.clone());
            assert_eq!(raw_segment.len, raw.len());
            assert_eq!(raw_segment.width, expected_segment.width);
            assert!(Arc::ptr_eq(
                raw_segment.layout.as_ref().unwrap(),
                expected_segment.layout.as_ref().unwrap(),
            ));
            let direct = system.layout_line(SharedString::from(expected), px(13.), &runs(&expected_styles, &[]), None);
            assert!(Arc::ptr_eq(expected_segment.layout.as_ref().unwrap(), &direct));
        }
    }

    #[test]
    fn a_point_in_spaced_text_finds_the_letter_drawn_there() {
        let system = system();
        let text = "iiiiiiiiWWWWWWWW";
        let line = |kern: f32| {
            let spans = [Span { range: 0..text.len(), style: style(400., kern) }];
            Shaper::new(&system, text, &spans).shape(0..text.len())
        };
        let spaced = line(5.);
        assert!((spaced.width - line(0.).width - 5. * text.len() as f32).abs() < 0.01);
        for i in 0..text.len() {
            let (left, right) = (spaced.x(i), spaced.x(i + 1));
            assert_eq!(spaced.index(left + (right - left) * 0.25), i);
            assert_eq!(spaced.index(left + (right - left) * 0.75), i + 1);
        }
    }

    #[test]
    fn lam_alef_keeps_the_preceding_join_but_not_a_different_font() {
        let system = system();
        let text = "السلام";
        let cut = "السل".len();
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        assert_eq!(shaper.letter_before(cut), "سل");
        let split = "الس".len();
        let spans = [
            Span { range: 0..split, style: style(700., 0.) },
            Span { range: split..text.len(), style: style(400., 0.) },
        ];
        let shaper = Shaper::new(&system, text, &spans);
        assert_eq!(shaper.letter_before(cut), "ل");
        assert_eq!(shaper.letter_before(split), "");
    }

    #[test]
    fn the_context_after_a_cut_has_two_letters_of_the_same_style() {
        let system = system();
        let text = "عَليكم";
        let cut = "عَ".len();
        let split = "عَل".len();
        for (weight, expected) in [(400., "لي"), (700., "ل")] {
            let spans = [
                Span { range: 0..split, style: style(400., 0.) },
                Span { range: split..text.len(), style: style(weight, 0.) },
            ];
            let shaper = Shaper::new(&system, text, &spans);
            assert_eq!(shaper.letter_after(cut), expected);
        }
        let text = "بم\u{64f}حـ";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        assert_eq!(shaper.letter_after("ب".len()), "م\u{64f}ح");
        assert_eq!(shaper.letter_after(text.len()), "");
    }

    #[test]
    fn vowel_marks_do_not_hide_a_font_change_in_the_joining_context() {
        let system = system();
        let text = "سَلا";
        let cut = "سَل".len();
        let split = "س".len();
        for (weight, expected) in [(400., "سَل"), (700., "ل")] {
            let spans = [
                Span { range: 0..split, style: style(weight, 0.) },
                Span { range: split..text.len(), style: style(400., 0.) },
            ];
            let shaper = Shaper::new(&system, text, &spans);
            assert_eq!(shaper.letter_before(cut), expected);
        }
    }

    #[test]
    fn arabic_letters_stay_joined_where_a_word_is_cut() {
        let system = system();
        let text = "السلام عليكم مُحَمَّد";
        let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
        let shaper = Shaper::new(&system, text, &spans);
        let glyphs = |line: &Line| -> Vec<(usize, u32)> {
            let runs = line.segments.iter().filter(|s| s.len > 0).flat_map(|s| s.layout.iter().map(move |l| (s.start, l)));
            let mut glyphs: Vec<_> = runs.flat_map(|(start, l)| l.runs.iter().flat_map(move |r| r.glyphs.iter().map(move |g| (start + g.index, g.id.0)))).collect();
            glyphs.sort_unstable();
            glyphs
        };
        let whole = glyphs(&shaper.shape(0..text.len()));
        for cut in text.char_indices().map(|(i, _)| i).filter(|&i| i > 0 && whole.iter().any(|(index, _)| *index == i)) {
            let parts = [0..cut, cut..text.len()].map(|range| glyphs(&shaper.shape(range)));
            assert_eq!(parts.concat(), whole, "{cut}");
            let row = Row { range: 0..text.len(), cut: Some(cut..text.len()) };
            assert_eq!(glyphs(&shaper.line(&row, &spans[0].style)), parts[0], "{cut}");
            let widths = [0..cut, cut..text.len(), 0..text.len()].map(|range| shaper.shape(range).width);
            assert!((widths[0] + widths[1] - widths[2]).abs() < 0.01, "{cut}");
        }
    }

    pub fn bundled() -> Rc<WindowTextSystem> {
        let mut cx = TestAppContext::build_with_text_system(TestDispatcher::new(0), None, gpui_platform::current_text_system());
        cx.update(super::super::window::load_fonts);
        cx.add_empty_window().update(|window, _| window.text_system().clone())
    }

    #[test]
    fn a_caret_stands_between_the_letters_of_a_ligature() {
        let system = bundled();
        for text in ["office fix", "e\u{301} fi", "👩\u{200d}👩\u{200d}👧 fi"] {
            let spans = [Span { range: 0..text.len(), style: style(400., 0.) }];
            let line = Shaper::new(&system, text, &spans).shape(0..text.len());
            let letters: Vec<usize> = GraphemeClusterSegmenter::new().segment_str(text).collect();
            for letter in letters.windows(2) {
                let (left, right) = (line.x(letter[0]), line.x(letter[1]));
                assert!(right - left > 1., "{text} {letter:?} {left} {right}");
                assert_eq!(line.index(left + (right - left) * 0.25), letter[0], "{text}");
                assert_eq!(line.index(left + (right - left) * 0.75), letter[1], "{text}");
            }
        }
    }

    #[test]
    fn a_face_takes_the_features_of_its_set() {
        let system = bundled();
        system.add_fonts(vec![include_bytes!("../../fonts/IBMPlexSans-Regular.ttf").as_slice().into()]).unwrap();
        install(system);
        loom_text_features(1, c"ss01".into());
        loom_text_features(2, c"none,sups".into());
        let width = |text: &std::ffi::CStr, set: u32| -> f32 {
            let count = loom_text_shape(text.into(), c"IBM Plex Sans".into(), 20., 400., set << 16, 0.);
            (0..count).map(|index| loom_text_cluster(index).advance).sum()
        };
        assert!(width(c"aa", 1) > width(c"aa", 0) + 1.);
        assert!(width(c"12", 2) < width(c"12", 0) - 5.);
        assert_eq!(width(c"12", 1), width(c"12", 0));
        assert_eq!(width(c"12", 3), width(c"12", 0));
    }

    #[test]
    fn kerning_follows_every_character() {
        install(bundled());
        let line = |text: &std::ffi::CStr, kern: f32| {
            loom_text_begin();
            loom_text_span(text.into(), c".SystemUIFont".into(), 20., 400., 0, 0xff, 0., kern);
            loom_text_line(0, u32::MAX, false, 0, 0);
            let id = loom_text_end();
            let line = block(id).unwrap().lines[0].clone();
            loom_text_free(id);
            line
        };
        let first_letter = |line: &Line| -> Vec<f32> {
            let glyphs = line.segments[0].layout.iter().flat_map(|l| &l.runs).flat_map(|r| r.glyphs.iter());
            glyphs.filter(|g| g.index == 0).map(|g| g.position.x.into()).collect()
        };
        let (accented, spaced) = (line(c"x\u{301}y", 0.), line(c"x\u{301}y", 4.));
        assert!((spaced.width - accented.width - 8.).abs() < 0.01);
        assert_eq!(first_letter(&spaced), first_letter(&accented));
        let ligature = line(c"fix", 4.);
        assert!(ligature.x(0) < ligature.x(1) && ligature.x(1) < ligature.x(2));
    }

    #[test]
    fn source_index_prefers_matching_base_and_frees_buckets() {
        use std::ffi::CString;

        reset();
        install(system());
        let build = |text: &str, color: u32| {
            let c_text = CString::new(text).unwrap();
            let l1 = text.find('\n').unwrap() as u32;
            let l2 = (text[l1 as usize + 1..].find('\n').unwrap() + l1 as usize + 1) as u32;
            loom_text_begin();
            loom_text_span(c_text.as_c_str().into(), c".SystemUIFont".into(), 14., 400., 0, color, 0., 0.);
            loom_text_line(0, l1, false, 0, 0);
            loom_text_line(l1 + 1, l2, false, 0, 0);
            loom_text_line(l2 + 1, text.len() as u32, false, 0, 0);
            loom_text_end()
        };
        let id_match = build("alpha beta gamma line one\nsecond A\nthird A", 0x111111ff);
        let id_wrong = build("alpha beta gamma line one\nsecond MATCHING LONGER\nthird B", 0xff0000ff);
        let id_next = build("alpha beta gamma line one\nsecond MATCHING LONGER\nthird NEW", 0x111111ff);
        let line0_match = block(id_match).unwrap().lines[0].clone();
        let line0_wrong = block(id_wrong).unwrap().lines[0].clone();
        let line0_next = block(id_next).unwrap().lines[0].clone();
        assert!(Rc::ptr_eq(&line0_match, &line0_next));
        assert!(!Rc::ptr_eq(&line0_wrong, &line0_next));
        assert_eq!(STATE.with_borrow(|s| s.sources.len()), 1);
        assert_eq!(STATE.with_borrow(|s| s.sources.values().map(Vec::len).sum::<usize>()), 3);

        let neg_zero = Style { kern: -0.0, ..style(400., 0.0) };
        let pos_zero = Style { kern: 0.0, ..style(400., 0.0) };
        assert_eq!(source_key("alpha", &neg_zero), source_key("alpha", &pos_zero));

        loom_text_begin();
        loom_text_span(c"single line block".into(), c".SystemUIFont".into(), 14., 400., 0, 0x111111ff, 0., 0.);
        loom_text_line(0, u32::MAX, false, 0, 0);
        let id_single = loom_text_end();
        assert_eq!(STATE.with_borrow(|s| s.sources.values().map(Vec::len).sum::<usize>()), 3);

        loom_text_free(id_single);
        loom_text_free(id_match);
        loom_text_free(id_wrong);
        loom_text_free(id_next);
        assert!(STATE.with_borrow(|s| s.sources.is_empty() && s.blocks.is_empty()));
        reset();
    }

    fn laid_out(parts: &[(&str, Style)], base: &Style, rows: &[Row]) -> u32 {
        loom_text_begin();
        for (part, style) in parts {
            push(part, style.clone());
        }
        STATE.with_borrow_mut(|s| (s.base, s.rows) = (Some(base.clone()), rows.to_vec()));
        loom_text_end()
    }

    #[test]
    fn a_text_that_comes_again_with_the_same_rows_is_the_same_block() {
        reset();
        install(system());
        let text = "one \u{5e9}\u{5dc}\u{5d5}\u{5dd} two three";
        let base = style(400., 0.);
        let cut = |cut: Range<usize>| [Row { range: 0..12, cut: None }, Row { range: 12..text.len(), cut: Some(cut) }];
        let made = |parts: &[(&str, Style)], base: &Style, rows: &[Row]| block(laid_out(parts, base, rows)).unwrap();
        let first = laid_out(&[(text, base.clone())], &base, &cut(15..18));
        let kept = block(first).unwrap();
        let second = laid_out(&[(text, base.clone())], &base, &cut(15..18));
        loom_text_free(first);
        assert!(Rc::ptr_eq(&kept, &block(second).unwrap()));
        assert!(Rc::ptr_eq(&kept, &made(&[(text, base.clone())], &base, &cut(15..18))));
        let red = Style { color: rgba(0xff0000ff).into(), ..base.clone() };
        let slanted = Style { font: Font { style: FontStyle::Italic, ..base.font.clone() }, ..base.clone() };
        let changed = text.replace("two", "six");
        for (parts, other, rows) in [
            (vec![(&text[..14], base.clone()), (&text[14..], red.clone())], &base, cut(15..18)),
            (vec![(text, slanted.clone())], &base, cut(15..18)),
            (vec![(text, base.clone())], &red, cut(15..18)),
            (vec![(text, base.clone())], &slanted, cut(15..18)),
            (vec![(text, base.clone())], &base, cut(15..19)),
            (vec![(&changed, base.clone())], &base, cut(15..18)),
        ] {
            let kept = made(&[(text, base.clone())], &base, &cut(15..18));
            assert!(!Rc::ptr_eq(&kept, &made(&parts, other, &rows)));
        }
        let ids: Vec<_> = STATE.with_borrow(|s| s.blocks.keys().copied().collect());
        for id in ids {
            loom_text_free(id);
        }
        assert!(STATE.with_borrow(|s| s.blocks.is_empty() && s.sources.is_empty() && s.texts.is_empty()));
        reset();
    }

    #[test]
    fn a_text_with_other_rows_keeps_its_reading_order_and_the_rows_that_stay() {
        reset();
        install(system());
        let text = "one \u{5e9}\u{5dc}\u{5d5}\u{5dd} two three";
        let base = style(400., 0.);
        let made = |ends: &[usize]| {
            let rows: Vec<_> = ends.iter().scan(0, |from, end| Some(Row { range: std::mem::replace(from, *end)..*end, cut: None })).collect();
            block(laid_out(&[(text, base.clone())], &base, &rows)).unwrap()
        };
        let (first, second) = (made(&[4, 17, text.len()]), made(&[13, 17, text.len()]));
        let order = |block: &Block| block.source.as_ref().unwrap().order.clone().unwrap();
        assert!(Rc::ptr_eq(&order(&first), &order(&second)));
        let kept: Vec<_> = first.lines.iter().zip(&second.lines).map(|(a, b)| Rc::ptr_eq(a, b)).collect();
        assert_eq!(kept, [false, false, true]);
        reset();
    }

    #[test]
    fn texts_that_change_and_come_again_look_like_new_ones() {
        reset();
        let system = system();
        install(system.clone());
        let looks = |block: &Block| -> Vec<_> {
            let segments = |l: &Line| l.segments.iter().map(|s| (s.start, s.len, s.x, s.width, s.rtl, s.text.clone(), s.styles.clone())).collect::<Vec<_>>();
            block.lines.iter().map(|l| (l.row.clone(), l.width, segments(l))).collect()
        };
        let words = ["one ", "two, ", "\u{5e9}\u{5dc}\u{5d5}\u{5dd} ", "(12) ", "\u{645}\u{631}\u{62d}\u{628}\u{627} ", "end.\n", "\u{442}\u{440}\u{438} "];
        let styles = [style(400., 0.), style(700., 0.), Style { color: rgba(0xff0000ff).into(), ..style(400., 0.) }, Style { gap: 3., ..style(400., 1.) }];
        let mut seed = 7u64;
        let mut next = |below: usize| {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (seed >> 33) as usize % below
        };
        let (mut text, mut look) = (vec!["one "], 0);
        let (mut ids, mut again) = (vec![], 0);
        for _ in 0..1200 {
            match next(8) {
                0 => text.truncate(1 + next(text.len())),
                1 => {
                    let at = next(text.len());
                    text[at] = words[next(words.len())];
                }
                2 => text.extend((0..next(12)).map(|_| words[next(words.len())])),
                3 => look = next(styles.len() * styles.len()),
                _ => {}
            }
            let (head, tail) = text.split_at(text.len() / 2);
            let (head, tail) = (head.concat(), tail.concat());
            let (base, other) = (&styles[look % styles.len()], &styles[look / styles.len()]);
            let whole = format!("{head}{tail}");
            let mut rows = rows(&whole, 24 + 8 * next(2));
            if next(4) == 0 {
                let last = rows.last_mut().unwrap();
                last.cut = Some(last.range.start..last.range.end);
            }
            let known = ids.len();
            ids.push(laid_out(&[(&head, base.clone()), (&tail, other.clone())], base, &rows));
            let made = block(ids[known]).unwrap();
            let mut spans = vec![Span { range: 0..head.len(), style: base.clone() }, Span { range: head.len()..whole.len(), style: other.clone() }];
            spans.retain(|span| !span.range.is_empty());
            let fresh = Shaper::new(&system, &whole, &spans).block(&rows, base, None);
            assert_eq!(looks(&made).len(), rows.len());
            assert!(looks(&made) == looks(&fresh), "{whole:?} {rows:?}");
            again += usize::from(ids[..known].iter().any(|id| Rc::ptr_eq(&block(*id).unwrap(), &made)));
            if ids.len() > 12 {
                loom_text_free(ids.swap_remove(next(ids.len())));
            }
        }
        assert!(again > 200, "{again}");
        for id in ids {
            loom_text_free(id);
        }
        assert!(STATE.with_borrow(|s| s.blocks.is_empty() && s.sources.is_empty() && s.texts.is_empty()));
        reset();
    }

    #[test]
    fn shape_and_breaks_reuse_buffers_and_reset_frees_capacity() {
        reset();
        install(system());
        let long_text = c"The quick brown fox jumps over the lazy dog and keeps going across many words.";
        let short_text = c"Short words here.";
        let count_long = loom_text_shape(long_text.into(), c".SystemUIFont".into(), 14., 400., 0, 0.);
        assert!(count_long > 20);
        let (clusters_ptr, clusters_cap) = STATE.with_borrow(|s| (s.clusters.as_ptr(), s.clusters.capacity()));
        let count_short = loom_text_shape(short_text.into(), c".SystemUIFont".into(), 14., 400., 0, 0.);
        assert!(count_short > 0 && count_short < count_long);
        assert_eq!(STATE.with_borrow(|s| (s.clusters.as_ptr(), s.clusters.capacity())), (clusters_ptr, clusters_cap));

        let breaks_long = loom_text_breaks(long_text.into());
        assert!(breaks_long > 5);
        let (breaks_ptr, breaks_cap) = STATE.with_borrow(|s| (s.breaks.as_ptr(), s.breaks.capacity()));
        let breaks_short = loom_text_breaks(short_text.into());
        assert!(breaks_short > 0 && breaks_short < breaks_long);
        assert_eq!(STATE.with_borrow(|s| (s.breaks.as_ptr(), s.breaks.capacity())), (breaks_ptr, breaks_cap));

        loom_text_begin();
        loom_text_span(long_text.into(), c".SystemUIFont".into(), 14., 400., 0, 0x000000ff, 0., 0.);
        loom_text_line(0, 20, false, 0, 0);
        loom_text_line(20, 40, false, 0, 0);
        loom_text_line(40, u32::MAX, false, 0, 0);
        let stale = loom_text_end();
        assert!(STATE.with_borrow(|s| !s.blocks.is_empty() && !s.sources.is_empty()));

        reset();
        STATE.with_borrow(|s| {
            assert!(s.system.is_some());
            assert_eq!(s.blocks.capacity(), 0);
            assert_eq!(s.sources.capacity(), 0);
            assert_eq!(s.text.capacity(), 0);
            assert_eq!(s.spans.capacity(), 0);
            assert_eq!(s.rows.capacity(), 0);
            assert_eq!(s.clusters.capacity(), 0);
            assert_eq!(s.breaks.capacity(), 0);
            assert!(s.base.is_none());
        });

        loom_text_begin();
        loom_text_span(short_text.into(), c".SystemUIFont".into(), 14., 400., 0, 0x000000ff, 0., 0.);
        loom_text_line(0, u32::MAX, false, 0, 0);
        let current = loom_text_end();
        loom_text_free(stale);
        assert!(block(current).is_some());
        loom_text_free(current);
    }
}

#[cfg(all(test, feature = "capture"))]
mod painted_emoji_tests {
    use super::*;
    use gpui::{AppContext, Bounds, Context, HeadlessAppContext, IntoElement, Render, Styled, canvas, size};
    use std::ffi::CStr;

    struct Label {
        text: &'static CStr,
        color: u32,
        opacity: f32,
        zoom: Option<f32>,
    }

    impl Render for Label {
        fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
            let Label { text, color, opacity, zoom } = *self;
            let paint = move |_, _, window: &mut Window, _: &mut gpui::App| {
                install(window.text_system().clone());
                loom_text_begin();
                loom_text_span(text.into(), c".SystemUIFont".into(), 20., 400., 0, color, 0., 0.);
                loom_text_line(0, u32::MAX, false, 0, 0);
                let id = loom_text_end();
                if let Some(block) = block(id) {
                    block.paint(0, 4., 28., zoom.unwrap_or(1.), zoom.is_some(), opacity, None, window);
                }
                loom_text_free(id);
            };
            canvas(|_, _, _| {}, paint).size_full()
        }
    }

    fn pixels(text: &'static CStr, color: u32, opacity: f32) -> Vec<u8> {
        shot(Label { text, color, opacity, zoom: None })
    }

    fn shot(label: Label) -> Vec<u8> {
        let mut cx = HeadlessAppContext::with_platform(
            gpui_platform::current_text_system(),
            Arc::new(()),
            gpui_platform::current_headless_renderer,
        );
        let window = cx.open_window(size(px(80.), px(40.)), |_, cx| cx.new(|_| label)).unwrap();
        cx.update_window(window.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.capture_screenshot(window.into()).unwrap().into_bytes()
    }

    #[test]
    fn transparent_emoji_are_not_painted() {
        let blank = pixels(c" ", 0xff, 1.);
        assert_ne!(pixels(c"👋", 0xff, 1.), blank);
        let hidden = [pixels(c"👋", 0, 1.), pixels(c"👋", 0xff, 0.)];
        assert_eq!(hidden.map(|shown| shown != blank), [false, false]);
    }

    #[test]
    fn the_emoji_of_a_zooming_text_change_every_half_pixel() {
        let zoomed = |scale| shot(Label { text: c"👋", color: 0xff, opacity: 1., zoom: Some(scale) });
        let picture = zoomed(1.);
        assert!(zoomed(1.005) == picture);
        assert!(zoomed(1.03) != picture);
    }

    #[test]
    fn clipped_rich_lines_cull_offscreen_and_match_direct_paint() {
        use gpui::ContentMask;
        use std::ffi::CString;

        enum Mode {
            Blank,
            AllViaBlock,
            VisibleDirect,
            OffscreenOnly,
            SingleVisibleRed,
        }

        struct SceneView {
            mode: Mode,
        }

        fn paint_line_direct(block: &Block, index: usize, x: f32, baseline: f32, window: &mut Window) {
            let line = &block.lines[index];
            for s in &line.segments {
                let Some(layout) = &s.layout else { continue };
                let mut from = 0;
                for (end, style) in &s.styles {
                    for bar in s.bars(line, from..*end, style, window.text_system()) {
                        window.paint_quad(fill(placed_bar(bar, x, baseline, 1.), style.color));
                    }
                    from = *end;
                }
                for run in &layout.runs {
                    for glyph in run.glyphs.iter() {
                        let style = s.style(glyph.index);
                        let gx = s.x + f32::from(glyph.position.x);
                        let origin = point(px(x + gx), px(baseline + f32::from(glyph.position.y)));
                        let side = px(style.size);
                        let result = if !glyph.is_emoji {
                            window.paint_glyph(spot(origin, side, window.scale_factor()), run.font_id, glyph.id, side, style.color)
                        } else if style.color.a > 0. {
                            window.paint_emoji(emoji_spot(origin, window.scale_factor()), run.font_id, glyph.id, side)
                        } else {
                            Ok(())
                        };
                        result.unwrap();
                    }
                }
            }
        }

        impl Render for SceneView {
            fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
                let mode = match self.mode {
                    Mode::Blank => 0,
                    Mode::AllViaBlock => 1,
                    Mode::VisibleDirect => 2,
                    Mode::OffscreenOnly => 3,
                    Mode::SingleVisibleRed => 4,
                };
                let paint = move |_, _, window: &mut Window, _: &mut gpui::App| {
                    if mode == 0 {
                        return;
                    }
                    install(window.text_system().clone());
                    let rows = [
                        ("TOP OFFSCREEN", 0xff0000ff, 6),
                        ("Partial top 👋", 0x112233ff, 2),
                        ("Middle rich 👋", 0x224466ff, 4),
                        ("Partial bot 👋", 0x331144ff, 6),
                        ("BOT OFFSCREEN", 0xff0000ff, 6),
                    ];
                    let mut ranges = Vec::new();
                    loom_text_begin();
                    let mut pos = 0u32;
                    for (text, color, flags) in rows {
                        let c = CString::new(text).unwrap();
                        loom_text_span(c.as_c_str().into(), c".SystemUIFont".into(), 18., 400., flags, color, 0., 0.);
                        let end = pos + text.len() as u32;
                        loom_text_line(pos, end, false, 0, 0);
                        ranges.push((pos, end));
                        pos = end;
                    }
                    let id = loom_text_end();
                    let blk = block(id).unwrap();
                    let clip = Bounds::new(point(px(0.), px(62.)), size(px(220.), px(64.)));
                    let baselines = [24., 68., 98., 128., 220.];
                    window.with_content_mask(Some(ContentMask { bounds: clip }), |window| {
                        match mode {
                            1 => {
                                for (i, &baseline) in baselines.iter().enumerate() {
                                    blk.paint(i, 12., baseline, 1., false, 1., None, window);
                                }
                            }
                            2 => {
                                for i in 1..=3 {
                                    paint_line_direct(&blk, i, 12., baselines[i], window);
                                }
                            }
                            3 => {
                                blk.paint(0, 12., baselines[0], 1., false, 1., None, window);
                                blk.paint(4, 12., baselines[4], 1., false, 1., None, window);
                            }
                            4 => {
                                blk.paint(0, 12., baselines[2], 1., false, 1., None, window);
                            }
                            _ => {}
                        }
                    });
                    loom_text_free(id);
                };
                canvas(|_, _, _| {}, paint).size_full()
            }
        }

        let render = |mode: Mode| {
            let mut cx = HeadlessAppContext::with_platform(
                gpui_platform::current_text_system(),
                Arc::new(()),
                gpui_platform::current_headless_renderer,
            );
            let window = cx.open_window(size(px(240.), px(240.)), |_, cx| cx.new(|_| SceneView { mode })).unwrap();
            cx.update_window(window.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
            cx.capture_screenshot(window.into()).unwrap().into_bytes()
        };

        let blank = render(Mode::Blank);
        let all_via_block = render(Mode::AllViaBlock);
        let visible_direct = render(Mode::VisibleDirect);
        let offscreen_only = render(Mode::OffscreenOnly);
        let visible_red = render(Mode::SingleVisibleRed);

        assert_ne!(all_via_block, blank);
        assert_eq!(all_via_block, visible_direct);
        assert_eq!(offscreen_only, blank);
        assert_ne!(visible_red, blank);
    }

    #[test]
    fn right_to_left_fast_path_matches_ascii_and_rtl_scripts() {
        assert!(!right_to_left(""));
        assert!(!right_to_left("Hello, Loom 123!"));
        assert!(!right_to_left("Привет мир 🙂"));
        assert!(right_to_left("שלום"));
        assert!(right_to_left("hello مرحبا"));
    }
}
