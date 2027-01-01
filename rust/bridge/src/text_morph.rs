use crate::text_tools::LoomTextWindow;
use loom_motion::{
    Curve, CurveKind,
    letter_morph::{Change, Letter, MAX_LETTERS, Morph, Part, Pose, Shown, Track, fills},
};
use loom_render::text_slices::{Edit, Line, Place, Raster, Side};
use loom_text_tools::{Window, pairs, pairs_in};
use std::{
    collections::{BTreeMap, HashMap},
    ops::Range,
};

pub(crate) type LoomTextMorphLine = Line;
pub(crate) type LoomTextMorphRaster = Raster;

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LoomTextMorphSize {
    old_units: usize,
    new_units: usize,
    old_lines: usize,
    new_lines: usize,
    keeps_lines: bool,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(crate) struct LoomTextMorphEdit {
    redrawn: LoomTextWindow,
    lines: LoomTextWindow,
    is_whole: bool,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LoomTextMorphSlice {
    place: u32,
    frame: [f64; 4],
    contents: [f64; 4],
    from: [f64; 2],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LoomTextMorphLetter {
    unit: usize,
    line: usize,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    style: i64,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct LoomTextMorphPose {
    x: f64,
    y: f64,
    scale: f64,
    opacity: f64,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(crate) struct LoomTextMorphTrack {
    role: u32,
    is_kept: bool,
    index: usize,
    from: LoomTextMorphPose,
    to: LoomTextMorphPose,
    eases: bool,
    travel: f64,
    travel_delay: f64,
    fade: f64,
    fade_delay: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LoomTextMorphChange {
    old_units: usize,
    new_units: usize,
    old_letters: usize,
    new_letters: usize,
    window: LoomTextWindow,
    mode: u32,
    shift: [f64; 2],
    duration: f64,
    delay: f64,
    recolors: bool,
    is_curved: bool,
    springs: bool,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(crate) struct LoomTextMorphTiming {
    count: usize,
    total: f64,
    fills: [f64; 3],
}

impl From<Pose> for LoomTextMorphPose {
    fn from(Pose { x, y, scale, opacity }: Pose) -> Self {
        Self { x, y, scale, opacity }
    }
}

fn split<T>(items: &[T], old: usize, new: usize) -> Option<[&[T]; 2]> {
    let (a, b) = items.split_at_checked(old)?;
    (b.len() == new).then_some([a, b])
}

fn sides<'a>(
    units: &'a [u16],
    lines: &'a [Line],
    carets: Option<&'a [f64]>,
    size: LoomTextMorphSize,
    rasters: [Raster; 2],
) -> Option<[Side<'a>; 2]> {
    let [a, b] = split(units, size.old_units, size.new_units)?;
    let [c, d] = split(lines, size.old_lines, size.new_lines)?;
    let [e, f] = match carets {
        Some(carets) => split(carets, a.len() + c.len(), b.len() + d.len())?,
        None => [&[][..]; 2],
    };
    let sides = [
        Side { units: a, lines: c, carets: e, raster: rasters[0] },
        Side { units: b, lines: d, carets: f, raster: rasters[1] },
    ];
    sides.iter().all(Side::is_valid).then_some(sides)
}

pub(crate) fn edit(units: &[u16], lines: &[Line], size: LoomTextMorphSize) -> Option<LoomTextMorphEdit> {
    let [old, new] = sides(units, lines, None, size, [Raster::default(); 2])?;
    let Edit { redrawn, lines, is_whole, .. } = Edit::new(&old, &new, size.keeps_lines);
    let pair = |[old, new]: [Range<usize>; 2]| LoomTextWindow::from(Window { old, new });
    Some(LoomTextMorphEdit { redrawn: pair(redrawn), lines: pair(lines), is_whole })
}

pub(crate) fn slices(
    units: &[u16],
    lines: &[Line],
    carets: &[f64],
    size: LoomTextMorphSize,
    rasters: [Raster; 2],
    shift: [f64; 2],
    bands: bool,
    output: &mut [LoomTextMorphSlice],
) -> Option<usize> {
    if !lines.is_empty()
        && rasters.iter().any(|raster| {
            raster.width == 0
                || raster.height == 0
                || !raster.scale.is_finite()
                || raster.scale <= 0.
        })
    {
        return None;
    }
    let [old, new] = sides(units, lines, Some(carets), size, rasters)?;
    let edit = Edit::new(&old, &new, size.keeps_lines);
    let found = if bands { edit.bands(&old, &new, shift) } else { edit.slices(&old, &new, shift)? };
    let places = output.get_mut(..found.len())?;
    for (place, slice) in places.iter_mut().zip(&found) {
        let raster = &rasters[usize::from(slice.place != Place::Old)];
        *place = LoomTextMorphSlice {
            place: slice.place as u32,
            frame: slice.frame(raster),
            contents: slice.contents(raster),
            from: slice.from,
        };
    }
    Some(found.len())
}

impl LoomTextMorphLetter {
    fn letter(&self) -> Letter {
        Letter {
            line: self.line,
            left: self.x,
            width: self.width,
            height: self.height,
            baseline: self.y,
            style: self.style as u64,
            ..Letter::default()
        }
    }
}

pub(crate) fn tracks(
    units: &[u16],
    letters: &[LoomTextMorphLetter],
    kept: &[f64],
    change: LoomTextMorphChange,
    output: &mut [LoomTextMorphTrack],
) -> Option<LoomTextMorphTiming> {
    let [old, new] = split(units, change.old_units, change.new_units)?;
    if change.mode > 2 || kept.len() % 2 != 0 {
        return None;
    }
    if change.mode == 2 {
        let bands = change.old_letters.checked_add(change.new_letters)?;
        if !letters.is_empty() || bands.checked_add(kept.len() / 2)? > output.len() {
            return None;
        }
    }
    let kind = if change.springs {
        CurveKind::Spring { mass: 1., stiffness: 1., damping: 1., spring_duration: change.duration }
    } else {
        Curve::named("linear", 0., 0.).kind
    };
    let curve = change.is_curved.then(|| Curve::new(kind, change.duration, change.delay));
    let motion = Change { shift: change.shift, curve, recolors: change.recolors };
    let (shown, kept) = if change.mode == 0 {
        if !kept.is_empty() && kept.len() != change.old_letters.checked_mul(4)? {
            return None;
        }
        (kept, &[][..])
    } else {
        (&[][..], kept)
    };
    let parts: Vec<_> = kept.chunks_exact(2).map(|from| Part { bytes: 0..0, from: [from[0], from[1]] }).collect();
    let morph = if change.mode == 2 {
        Morph::lines(change.old_letters, change.new_letters, &parts, motion)
    } else {
        let [a, b] = split(letters, change.old_letters, change.new_letters)?;
        let found = if change.mode == 0 {
            pairs(old, new)
        } else {
            let window = Window::from(change.window);
            if window.old.start > window.old.end || window.old.end > old.len() || window.new.start > window.new.end || window.new.end > new.len() {
                return None;
            }
            pairs_in(old, new, &window)
        };
        let places: HashMap<_, _> = b.iter().enumerate().rev().map(|(index, letter)| (letter.unit, index)).collect();
        let hits: Vec<_> = a.iter().map(|letter| places.get(&found.get(letter.unit)?).copied()).collect();
        let [a, b] = [a, b].map(|side| side.iter().map(LoomTextMorphLetter::letter).collect::<Vec<_>>());
        Morph::letters(&a, &b, &hits, (change.mode == 1).then_some(&parts), motion, |i| {
            if shown.is_empty() {
                return Pose::REST;
            }
            let at = 4 * i;
            Pose { x: shown[at], y: shown[at + 1], scale: shown[at + 2], opacity: shown[at + 3] }
        })?
    };
    let places = output.get_mut(..morph.tracks().len())?;
    for (at, (place, track)) in places.iter_mut().zip(morph.tracks()).enumerate() {
        let &Track { shown, from, to, travel, fade } = track;
        let (Shown::Old(index) | Shown::New(index) | Shown::Kept(index)) = shown;
        *place = LoomTextMorphTrack {
            role: morph.role(at) as u32,
            is_kept: matches!(shown, Shown::Kept(_)),
            index,
            from: from.into(),
            to: to.into(),
            eases: Some(travel) != curve,
            travel: travel.duration,
            travel_delay: travel.delay,
            fade: fade.duration,
            fade_delay: fade.delay,
        };
    }
    Some(LoomTextMorphTiming { count: morph.tracks().len(), total: morph.duration(), fills: fills(curve) })
}

const LEAVING: u32 = 0;
const MOVING: u32 = 1;
const ENTERING: u32 = 2;

const OLD_LETTERS: u32 = 0;
const NEW_LETTERS: u32 = 1;
const OLD_PICTURE: u32 = 2;
const NEW_PICTURE: u32 = 3;
const FILL_BEHIND: u32 = 4;
const FILL_IN_FRONT: u32 = 5;

/// One layer of a morph, complete: the presenter puts it into its group and plays what is written here.
#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LoomTextMorphLayer {
    group: u32,
    picture: u32,
    fill: usize,
    frame: [f64; 4],
    contents: [f64; 4],
    from: LoomTextMorphPose,
    to: LoomTextMorphPose,
    eases: bool,
    travel: f64,
    travel_delay: f64,
    fade: f64,
    fade_delay: f64,
}

/// Where a letter stands in its text and in the picture of the letters.
#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LoomTextMorphCell {
    frame: [f64; 4],
    contents: [f64; 4],
}

/// A background or a highlight of a text that an app laid out.
#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct LoomTextMorphFill {
    is_new: bool,
    is_behind: bool,
    frame: [f64; 4],
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(crate) struct LoomTextMorphPlan {
    count: usize,
    total: f64,
    /// How long the leaving group gets blurred and the entering one gets sharp, 0 for a group at rest.
    blurs: [f64; 2],
    moved: usize,
    removed: usize,
    inserted: usize,
    lines: usize,
}

pub(crate) struct Texts<'a> {
    pub(crate) units: &'a [u16],
    pub(crate) lines: &'a [Line],
    pub(crate) carets: &'a [f64],
    pub(crate) size: LoomTextMorphSize,
    pub(crate) rasters: [Raster; 2],
    /// The letters drawn into the two pictures of letters, the old ones first, and their places.
    pub(crate) letters: &'a [LoomTextMorphLetter],
    pub(crate) cells: &'a [LoomTextMorphCell],
    pub(crate) fills: &'a [LoomTextMorphFill],
    pub(crate) old_is_hosted: bool,
}

fn union([x, y, width, height]: [f64; 4], [left, top, wide, high]: [f64; 4]) -> [f64; 4] {
    let [a, b] = [x.min(left), y.min(top)];
    [a, b, (x + width).max(left + wide) - a, (y + height).max(top + high) - b]
}

fn overlap([x, y, width, height]: [f64; 4], [left, top, wide, high]: [f64; 4]) -> Option<[f64; 4]> {
    let [a, b] = [x.max(left), y.max(top)];
    let [c, d] = [(x + width).min(left + wide) - a, (y + height).min(top + high) - b];
    (c > 0.1 && d > 0.1).then_some([a, b, c, d])
}

fn line_clips(letters: &[LoomTextMorphLetter], cells: &[LoomTextMorphCell], [dx, dy]: [f64; 2]) -> Vec<[f64; 4]> {
    let mut lines = BTreeMap::new();
    for (letter, cell) in letters.iter().zip(cells) {
        lines.entry(letter.line).and_modify(|found| *found = union(*found, cell.frame)).or_insert(cell.frame);
    }
    lines.into_values().map(|[x, y, width, height]| [x + dx - 2., y + dy - 4., width + 4., height + 8.]).collect()
}

/// Every layer of a change of a text, in the order the presenter adds them: leaving, moving and entering letters or
/// pieces of a picture, then the fills of the old and of the new text.
pub(crate) fn layers(
    texts: &Texts<'_>,
    mut change: LoomTextMorphChange,
    output: &mut [LoomTextMorphLayer],
) -> Option<LoomTextMorphPlan> {
    let Texts { units, lines, carets, size, rasters, letters, cells, fills, old_is_hosted } = *texts;
    let drawn = if change.mode == 2 { Some(0) } else { change.old_letters.checked_add(change.new_letters) };
    if letters.len() != cells.len() || change.mode > 2 || drawn != Some(letters.len()) || letters.len() > MAX_LETTERS {
        return None;
    }
    let empty = LoomTextMorphSlice { place: 0, frame: [0.; 4], contents: [0.; 4], from: [0.; 2] };
    let mut found = Vec::new();
    if change.mode != 0 {
        found.resize(size.new_lines.checked_mul(2)?.checked_add(MAX_LETTERS + 320)?, empty);
        let count = slices(units, lines, carets, size, rasters, change.shift, change.mode == 2, &mut found)?;
        found.truncate(count);
    }
    let placed = |place: Place| found.iter().filter(|slice| slice.place == place as u32).copied().collect::<Vec<_>>();
    let [kept, uncovered, leaving, entering] = [Place::Kept, Place::Uncovered, Place::Old, Place::New].map(placed);
    if change.mode == 2 {
        (change.old_letters, change.new_letters) = (leaving.len(), entering.len());
    }
    let from: Vec<_> = kept.iter().flat_map(|slice| slice.from).collect();
    let mut tracks_found = vec![LoomTextMorphTrack::default(); change.old_letters * 2 + change.new_letters + kept.len()];
    let timing = tracks(units, letters, &from, change, &mut tracks_found)?;
    if !(timing.total > 0.) {
        return None;
    }
    tracks_found.truncate(timing.count);

    let mut plan = LoomTextMorphPlan { total: timing.total, ..Default::default() };
    let end = |role| tracks_found.iter().filter(|track| track.role == role).map(|track| track.fade_delay + track.fade).reduce(f64::max);
    let [fade_out, lead, fade_in] = timing.fills;
    plan.blurs = [end(0).or(old_is_hosted.then_some(fade_out)).unwrap_or(0.), end(3).unwrap_or(0.)];
    let mut places = output.iter_mut();
    for track in &tracks_found {
        let group = match track.role {
            0 => LEAVING,
            3 => ENTERING,
            _ => MOVING,
        };
        let (picture, frame, contents) = if track.is_kept {
            let slice = kept.get(track.index)?;
            (NEW_PICTURE, slice.frame, slice.contents)
        } else if change.mode == 2 {
            let (picture, side) = if track.role == 0 { (OLD_PICTURE, &leaving) } else { (NEW_PICTURE, &entering) };
            let slice = side.get(track.index)?;
            (picture, slice.frame, slice.contents)
        } else {
            let (picture, first) = if track.role < 2 { (OLD_LETTERS, 0) } else { (NEW_LETTERS, change.old_letters) };
            let cell = cells.get(first + track.index)?;
            (picture, cell.frame, cell.contents)
        };
        let LoomTextMorphTrack { from, to, eases, travel, travel_delay, fade, fade_delay, .. } = *track;
        *places.next()? = LoomTextMorphLayer {
            group, picture, fill: 0, frame, contents, from, to, eases, travel, travel_delay, fade, fade_delay,
        };
        plan.count += 1;
        match track.role {
            0 => plan.removed += 1,
            2 if !track.is_kept || track.from.x != 0. || track.from.y != 0. => plan.moved += 1,
            3 => plan.inserted += 1,
            _ => {}
        }
    }

    for is_new in [false, true] {
        let clips = (change.mode == 1).then(|| {
            if is_new {
                uncovered.iter().map(|slice| slice.frame).collect()
            } else {
                line_clips(&letters[..change.old_letters], &cells[..change.old_letters], change.shift)
            }
        });
        let [dx, dy] = if is_new { [0.; 2] } else { change.shift };
        for (index, fill) in fills.iter().enumerate().filter(|(_, fill)| fill.is_new == is_new) {
            let [x, y, width, height] = fill.frame;
            let rect = [x + dx, y + dy, width, height];
            let pieces: Vec<_> = match &clips {
                Some(clips) => clips.iter().filter_map(|&clip| overlap(rect, clip)).collect(),
                None => vec![rect],
            };
            let [shown, gone] = [1., 0.].map(|opacity| LoomTextMorphPose { x: 0., y: 0., scale: 1., opacity });
            let (from, to, fade, fade_delay) = if is_new { (gone, shown, fade_in, lead) } else { (shown, gone, fade_out, 0.) };
            for frame in pieces {
                *places.next()? = LoomTextMorphLayer {
                    group: if is_new { ENTERING } else { LEAVING },
                    picture: if fill.is_behind { FILL_BEHIND } else { FILL_IN_FRONT },
                    fill: index,
                    frame,
                    contents: [0.; 4],
                    from,
                    to,
                    eases: true,
                    travel: 0.,
                    travel_delay: 0.,
                    fade,
                    fade_delay,
                };
                plan.count += 1;
            }
        }
    }

    plan.lines = size.old_lines.max(size.new_lines);
    if change.mode == 2 {
        let [old, new] = sides(units, lines, None, size, rasters)?;
        let changed = Edit::new(&old, &new, size.keeps_lines).lines;
        if changed[0].start == 0 && changed[0].end >= size.old_lines {
            plan.lines = leaving.len().max(entering.len());
        }
    }
    Some(plan)
}

#[cfg(test)]
mod tests {
    use super::*;

    const EMPTY: LoomTextMorphPose = LoomTextMorphPose { x: 0., y: 0., scale: 0., opacity: 0. };
    const TRACK: LoomTextMorphTrack = LoomTextMorphTrack {
        role: 9,
        is_kept: false,
        index: 0,
        from: EMPTY,
        to: EMPTY,
        eases: false,
        travel: 0.,
        travel_delay: 0.,
        fade: 0.,
        fade_delay: 0.,
    };

    fn letters(text: &str) -> Vec<LoomTextMorphLetter> {
        let letter = |unit| LoomTextMorphLetter { unit, line: 0, x: unit as f64 * 10., y: 0., width: 8., height: 10., style: 0 };
        (0..text.len()).map(letter).collect()
    }

    fn change(mode: u32, sizes: [usize; 4]) -> LoomTextMorphChange {
        let [old_units, new_units, old_letters, new_letters] = sizes;
        LoomTextMorphChange {
            old_units,
            new_units,
            old_letters,
            new_letters,
            window: LoomTextWindow::default(),
            mode,
            shift: [0., 4.],
            duration: 0.4,
            delay: 0.,
            recolors: false,
            is_curved: true,
            springs: false,
        }
    }

    fn roles(tracks: &[LoomTextMorphTrack]) -> Vec<(u32, bool, usize, bool)> {
        tracks.iter().map(|track| (track.role, track.is_kept, track.index, track.eases)).collect()
    }

    #[test]
    fn letters_leave_move_and_enter_in_this_order() {
        let units: Vec<u16> = "abcabd".encode_utf16().collect();
        let all = [letters("abc"), letters("abd")].concat();
        let mut output = [TRACK; 9];
        let timing = tracks(&units, &all, &[], change(0, [3, 3, 3, 3]), &mut output).unwrap();
        assert_eq!(roles(&output[..timing.count]), [(0, false, 2, true), (2, false, 0, false), (2, false, 1, false), (3, false, 2, true)]);
        assert_eq!([output[1].from.y, output[1].to.y], [4., 0.]);
        assert_eq!(timing.fills, [0.4 * 0.35, 0.4 * 0.3, 0.4 * 0.55]);
        let recolored = LoomTextMorphChange { recolors: true, ..change(0, [3, 3, 3, 3]) };
        let timing = tracks(&units, &all, &[], recolored, &mut output).unwrap();
        assert_eq!(output[..timing.count].iter().filter(|track| track.role == 1).count(), 2);
    }

    #[test]
    fn bands_leave_before_the_kept_lines_and_the_entering_ones() {
        let mut output = [TRACK; 9];
        let timing = tracks(&[], &[], &[0., 0., 5., 20.], change(2, [0, 0, 1, 2]), &mut output).unwrap();
        assert_eq!(
            roles(&output[..timing.count]),
            [(0, false, 0, true), (2, true, 0, false), (2, true, 1, false), (3, false, 0, true), (3, false, 1, true)]
        );
        assert_eq!([output[2].from.x, output[2].from.y], [5., 20.]);
    }

    #[test]
    fn interrupted_letters_use_the_previous_pose() {
        let units: Vec<u16> = "aa".encode_utf16().collect();
        let all = [letters("a"), letters("a")].concat();
        let mut output = [TRACK; 3];
        let update = change(0, [1, 1, 1, 1]);
        let pose = [2., -3., 0.8, 0.4];
        assert!(tracks(&units, &all, &pose[..2], update, &mut output).is_none());
        let timing = tracks(&units, &all, &pose, update, &mut output).unwrap();
        assert_eq!(timing.count, 1);
        let from = output[0].from;
        assert_eq!([from.x, from.y, from.scale, from.opacity], [2. + update.shift[0], -3. + update.shift[1], 0.8, 0.4]);
    }

    #[test]
    fn wrong_sizes_are_refused() {
        let units: Vec<u16> = "abcabd".encode_utf16().collect();
        let all = [letters("abc"), letters("abd")].concat();
        let mut output = [TRACK; 9];
        assert!(tracks(&units, &all, &[], change(0, [7, 0, 3, 3]), &mut output).is_none());
        assert!(tracks(&units, &all, &[], change(0, [3, 3, 3, 4]), &mut output).is_none());
        assert!(tracks(&units, &all, &[], change(0, [3, 3, 3, 3]), &mut output[..3]).is_none());
        assert!(tracks(&[], &[], &[], change(2, [0, 0, usize::MAX, 1]), &mut output).is_none());
        assert!(tracks(&[], &[], &[0.], change(2, [0, 0, 0, 0]), &mut output).is_none());
        assert!(tracks(&[], &[], &[], change(2, [0, 0, 4, 6]), &mut output).is_none());
        assert!(tracks(&[], &[], &[], change(3, [0; 4]), &mut output).is_none());
        let window = LoomTextWindow::from(Window { old: 2..5, new: 0..1 });
        assert!(tracks(&units, &all, &[], LoomTextMorphChange { window, ..change(1, [3, 3, 3, 3]) }, &mut output).is_none());
        let size = LoomTextMorphSize { old_units: 3, new_units: 3, old_lines: 1, new_lines: 1, keeps_lines: true };
        let line = |end| Line { end, ..Line::default() };
        assert!(edit(&units, &[line(3), line(3)], size).is_some());
        assert!(edit(&units, &[line(3), line(4)], size).is_none());
        assert!(slices(&units, &[line(3), line(3)], &[0.; 7], size, [Raster::default(); 2], [0.; 2], false, &mut []).is_none());
        let line = Line { end: 1, ..Line::default() };
        let size = LoomTextMorphSize { old_units: 1, new_units: 1, old_lines: 1, new_lines: 1, keeps_lines: true };
        let mut output = [LoomTextMorphSlice { place: 0, frame: [0.; 4], contents: [0.; 4], from: [0.; 2] }; 2];
        assert!(slices(&[b'a' as u16, b'b' as u16], &[line, line], &[0., 1., 0., 1.], size, [Raster::default(); 2], [0.; 2], true, &mut output).is_none());
    }

    fn cells(letters: &[LoomTextMorphLetter]) -> Vec<LoomTextMorphCell> {
        let cell = |(at, letter): (usize, &LoomTextMorphLetter)| LoomTextMorphCell {
            frame: [letter.x, letter.y - 8., 8., 10.],
            contents: [at as f64 / 10., 0., 0.1, 1.],
        };
        letters.iter().enumerate().map(cell).collect()
    }

    fn line(start: usize, end: usize, baseline: f64) -> Line {
        Line { start, end, x: 0., baseline, ascent: 8., descent: 2., is_mixed: false }
    }

    const BLANK: LoomTextMorphLayer = LoomTextMorphLayer {
        group: 9, picture: 9, fill: 0, frame: [0.; 4], contents: [0.; 4], from: EMPTY, to: EMPTY,
        eases: false, travel: 0., travel_delay: 0., fade: 0., fade_delay: 0.,
    };

    fn kinds(layers: &[LoomTextMorphLayer]) -> Vec<(u32, u32)> {
        layers.iter().map(|layer| (layer.group, layer.picture)).collect()
    }

    #[test]
    fn a_layer_of_a_letter_has_its_cell_of_the_right_picture() {
        let units: Vec<u16> = "abcabd".encode_utf16().collect();
        let all = [letters("abc"), letters("abd")].concat();
        let cells = cells(&all);
        let fills = [false, true].map(|is_new| LoomTextMorphFill { is_new, is_behind: !is_new, frame: [1., 2., 30., 10.] });
        let size = LoomTextMorphSize { old_units: 3, new_units: 3, old_lines: 1, new_lines: 1, keeps_lines: true };
        let texts = Texts {
            units: &units, lines: &[], carets: &[], size, rasters: [Raster::default(); 2],
            letters: &all, cells: &cells, fills: &fills, old_is_hosted: true,
        };
        let mut output = [BLANK; 9];
        let plan = layers(&texts, change(0, [3, 3, 3, 3]), &mut output).unwrap();
        assert_eq!(
            kinds(&output[..plan.count]),
            [(LEAVING, OLD_LETTERS), (MOVING, NEW_LETTERS), (MOVING, NEW_LETTERS), (ENTERING, NEW_LETTERS), (LEAVING, FILL_BEHIND), (ENTERING, FILL_IN_FRONT)]
        );
        assert_eq!([output[0].contents, output[1].contents, output[3].contents], [cells[2].contents, cells[3].contents, cells[5].contents]);
        assert_eq!(output[1].frame, cells[3].frame);
        assert_eq!([output[4].frame, output[5].frame], [[1., 6., 30., 10.], [1., 2., 30., 10.]]);
        assert_eq!([output[4].from.opacity, output[4].to.opacity, output[5].from.opacity, output[5].to.opacity], [1., 0., 0., 1.]);
        assert_eq!([plan.moved, plan.removed, plan.inserted, plan.lines], [2, 1, 1, 1]);
        assert!(plan.blurs.iter().all(|&blur| blur > 0.) && plan.total >= plan.blurs[0]);
        assert!(layers(&texts, change(0, [3, 3, 3, 3]), &mut output[..5]).is_none());
        let mut recolored = change(0, [3, 3, 3, 3]);
        recolored.recolors = true;
        let capacity = all.len() + fills.len();
        let full = layers(&texts, recolored, &mut output[..capacity]).unwrap();
        assert_eq!((full.count, full.moved, full.lines), (capacity, 2, 1));
        assert!(layers(&texts, recolored, &mut output[..capacity - 1]).is_none());
        let short = Texts { cells: &cells[1..], ..texts };
        assert!(layers(&short, change(0, [3, 3, 3, 3]), &mut output).is_none());
    }

    #[test]
    fn changed_lines_of_a_long_text_are_pieces_of_the_two_pictures() {
        let units: Vec<u16> = "aa bbaa cc".encode_utf16().collect();
        let lines = [line(0, 3, 10.), line(3, 5, 30.), line(0, 3, 10.), line(3, 5, 30.)];
        let size = LoomTextMorphSize { old_units: 5, new_units: 5, old_lines: 2, new_lines: 2, keeps_lines: true };
        let raster = Raster { width: 100, height: 40, scale: 1., outset: [0.; 2] };
        let texts = Texts {
            units: &units, lines: &lines, carets: &[0.; 14], size, rasters: [raster; 2],
            letters: &[], cells: &[], fills: &[], old_is_hosted: false,
        };
        let mut output = [BLANK; 9];
        let plan = layers(&texts, change(2, [5, 5, 0, 0]), &mut output).unwrap();
        assert_eq!(kinds(&output[..plan.count]), [(LEAVING, OLD_PICTURE), (MOVING, NEW_PICTURE), (ENTERING, NEW_PICTURE)]);
        assert_eq!(plan.lines, 2);
        let [left, kept, entered] = [output[0], output[1], output[2]];
        assert_eq!([left.frame, entered.frame], [[0., 17., 100., 23.]; 2]);
        assert_eq!(kept.frame, [0., 0., 100., 17.]);
        assert_eq!(kept.contents, [0., 0., 1., 17. / 40.]);
        assert_eq!([left.to.opacity, entered.from.opacity, kept.to.opacity], [0., 0., 1.]);
    }

    #[test]
    fn leaving_letters_clip_the_fills_of_their_lines() {
        let at = |x: f64, y: f64, line: usize| LoomTextMorphLetter { unit: 0, line, x, y: y + 8., width: 8., height: 10., style: 0 };
        let glyphs = [at(0., 20., 1), at(10., 0., 0), at(30., 0., 0)];
        let clips = line_clips(&glyphs, &cells(&glyphs), [1., 0.]);
        assert_eq!(clips, [[9., -4., 32., 18.], [-1., 16., 12., 18.]]);
        let clipped = |rect| clips.iter().filter_map(|&clip| overlap(rect, clip)).collect::<Vec<_>>();
        assert_eq!(clipped([0., 0., 20., 10.]), [[9., 0., 11., 10.]]);
        assert!(clipped([100., 0., 20., 10.]).is_empty());
    }

    /// A side of a change as a font of one width would lay it out: lines of at most `wide` letters, broken at spaces.
    fn laid(text: &str, wide: usize) -> (Vec<u16>, Vec<Line>, Vec<f64>, Vec<LoomTextMorphLetter>) {
        let units: Vec<u16> = text.encode_utf16().collect();
        let (mut lines, mut carets, mut found) = (Vec::new(), Vec::new(), Vec::new());
        let mut start = 0;
        while start < units.len() {
            let mut end = units.len().min(start + wide);
            if let Some(newline) = units[start..end].iter().position(|&unit| unit == 10) {
                end = start + newline + 1;
            } else if end < units.len()
                && let Some(space) = units[start..end].iter().rposition(|&unit| unit == 32)
            {
                end = start + space + 1;
            }
            let baseline = 11. + lines.len() as f64 * 14.;
            for unit in start..end {
                if !matches!(units[unit], 10 | 32) {
                    let x = (unit - start) as f64 * 7.;
                    found.push(LoomTextMorphLetter { unit, line: lines.len(), x, y: baseline, width: 7., height: 13., style: 0 });
                }
            }
            carets.extend((0..=end - start).map(|column| column as f64 * 7.));
            lines.push(line(start, end, baseline));
            start = end;
        }
        (units, lines, carets, found)
    }

    /// A change of `old` into `new`, taken as the Mac takes it: letter by letter while both are short enough, else the
    /// changed part by letters and the rest as pieces of the picture, else line by line.
    fn change_of(old: &str, new: &str, wide: usize) -> (LoomTextMorphPlan, usize) {
        let (a, b) = (laid(old, wide), laid(new, wide));
        let units = [a.0.clone(), b.0.clone()].concat();
        let lines = [a.1.clone(), b.1.clone()].concat();
        let carets = [a.2, b.2].concat();
        let size = LoomTextMorphSize { old_units: a.0.len(), new_units: b.0.len(), old_lines: a.1.len(), new_lines: b.1.len(), keeps_lines: true };
        let found = edit(&units, &lines, size).unwrap();
        let [mut first, mut second] = [a.3, b.3];
        let mut mode = 0;
        if first.len() + second.len() > MAX_LETTERS * 3 / 2 {
            let window = Window::from(found.redrawn);
            first.retain(|letter| window.old.contains(&letter.unit));
            second.retain(|letter| window.new.contains(&letter.unit));
            mode = 1;
            if first.len() + second.len() > MAX_LETTERS {
                (first, second, mode) = (Vec::new(), Vec::new(), 2);
            }
        }
        let all = [first.clone(), second.clone()].concat();
        let rasters = [a.1.len(), b.1.len()].map(|count| Raster { width: wide * 7, height: count * 14, scale: 1., outset: [0.; 2] });
        let texts = Texts {
            units: &units, lines: &lines, carets: &carets, size, rasters,
            letters: &all, cells: &cells(&all), fills: &[], old_is_hosted: false,
        };
        let window = if mode == 1 { found.redrawn } else { LoomTextWindow::default() };
        let motion = LoomTextMorphChange { window, shift: [0., 0.], duration: 0., is_curved: false, ..change(mode, [size.old_units, size.new_units, first.len(), second.len()]) };
        let mut output = vec![BLANK; all.len() * 2 + size.new_lines * 2 + MAX_LETTERS + 320];
        let plan = layers(&texts, motion, &mut output).unwrap();
        (plan, plan.count)
    }

    const SENTENCE: &str = "The quick brown fox jumps over the lazy dog and runs through the forest every single morning. ";

    fn replaced_after(text: &str, from: usize, old: &str, new: &str) -> String {
        let at = from + text[from..].find(old).unwrap();
        [&text[..at], new, &text[at + old.len()..]].concat()
    }

    #[test]
    fn a_short_text_that_changes_keeps_its_letters_and_brings_in_the_new_ones() {
        let (plan, _) = change_of("Hello wrold, see you at five", "Hello world, see you at six or a little after that", 100);
        assert!(plan.moved > 15 && plan.inserted > 10 && plan.removed > 0, "{} {} {}", plan.moved, plan.inserted, plan.removed);
        assert!(change_of("Alpha beta", "Alpha delta", 100).0.moved >= 8);
    }

    #[test]
    fn one_letter_of_a_long_text_morphs_only_its_word() {
        let original = SENTENCE.repeat(32);
        for (edited, most_moved) in [
            (replaced_after(&original, 1450, "forest", "forast"), 12),
            (replaced_after(&original, 0, "quick", "quack"), 20),
            (replaced_after(&original, original.rfind("morning").unwrap(), "morning", "marning"), 12),
        ] {
            let (plan, layers) = change_of(&original, &edited, 45);
            assert_eq!([plan.removed, plan.inserted], [1, 1]);
            assert!(plan.moved > 0 && plan.moved <= most_moved, "{}", plan.moved);
            assert!(plan.lines > 40 && layers < 30, "{} {layers}", plan.lines);
        }
        let (plan, layers) = change_of(&original, &replaced_after(&original, 0, "quick", "quicks"), 41);
        assert_eq!([plan.removed, plan.inserted], [0, 1]);
        assert!(plan.moved > 0 && layers < MAX_LETTERS + 20, "{} {layers}", plan.moved);
    }

    #[test]
    fn a_word_added_to_a_long_text_or_taken_from_it_is_all_that_changes() {
        let original = SENTENCE.replace(". ", ".\n").repeat(32);
        let longer = replaced_after(&original, 1450, "the forest", "the deep forest");
        let added = change_of(&original, &longer, 100).0;
        assert_eq!([added.removed, added.inserted], [0, 4]);
        let taken = change_of(&longer, &original, 100).0;
        assert_eq!([taken.removed, taken.inserted], [4, 0]);
    }

    #[test]
    fn a_long_text_that_is_rewritten_changes_line_by_line() {
        let rewritten = "A fast silver wolf leaps across the sleepy bear and darts beneath the valley each quiet night. ".repeat(32);
        let plan = change_of(&SENTENCE.repeat(32), &rewritten, 45).0;
        assert_eq!(plan.moved, 0);
        assert!(plan.lines > 40 && plan.removed > 40 && plan.inserted > 40, "{} {} {}", plan.lines, plan.removed, plan.inserted);
        let russian = "Длинное сообщение на русском языке, которое переводится целиком и занимает много строк в пузыре. ".repeat(8);
        let english = "A long message in Russian that is translated as a whole and takes many lines in the bubble. ".repeat(8);
        let plan = change_of(&russian, &english, 41).0;
        assert_eq!(plan.moved, 0);
        assert!(plan.lines > 10 && plan.removed > 10 && plan.inserted > 10, "{} {} {}", plan.lines, plan.removed, plan.inserted);
        assert!(plan.total < 0.75, "{}", plan.total);
    }
}
