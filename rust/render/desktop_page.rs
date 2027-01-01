#[path = "desktop_highlights.rs"]
mod desktop_highlights;
#[path = "desktop_measure.rs"]
mod desktop_measure;
pub use desktop_measure::DesktopMeasurer;
#[path = "desktop_queries.rs"]
mod desktop_queries;
pub(crate) use desktop_queries::answer_pages;
#[path = "desktop_quotes.rs"]
mod desktop_quotes;
#[path = "desktop_counter.rs"]
mod desktop_counter;
#[path = "desktop_letters.rs"]
mod desktop_letters;
#[path = "desktop_roll.rs"]
mod desktop_roll;
#[path = "desktop_morph.rs"]
mod desktop_morph;
#[path = "desktop_range.rs"]
mod desktop_range;
#[path = "desktop_rows.rs"]
mod desktop_rows;
#[path = "desktop_text.rs"]
pub(super) mod desktop_text;
#[path = "desktop_typeset.rs"]
mod desktop_typeset;
#[path = "desktop_text_cache.rs"]
mod desktop_text_cache;
#[path = "desktop_edit_menu.rs"]
pub(super) mod desktop_edit_menu;
#[path = "desktop_tooltip.rs"]
pub(super) mod desktop_tooltip;
#[path = "desktop_protection.rs"]
mod protection;
use desktop_tooltip::LiveTooltip;
use crate::desktop::window::loom_host_active;
use super::{Error, Presenter, Revision, Scene, Surface, TableRange, desktop_field, faded, resources};
use loom_render::{Frame, clip::RoundedRect, geometry::Edges,
    bindings::{HostedRevisions, PageResources, PageScene, Prepared},
    edit_menu::EditOffer,
    page_font::PageFont,
    page_paint::PagePaint,
    page_text::{TextRequest, field_speech::FieldSpeech},
    planes::{self, Runs},
    runtime::{HostedPage, Op, Page, Point, Snapshot, packed},
};

#[path = "desktop_scenes.rs"]
mod desktop_scenes;
pub use desktop_scenes::{OwnModels, set_own_models};
pub use desktop_text::page_styles;
#[path = "desktop_tokens.rs"]
mod desktop_tokens;
#[path = "desktop_steps.rs"]
pub(super) mod desktop_steps;

use loom_render::recovery::{Change, Failures, Scope};
use loom_render::runtime::Blanked;
use crate::desktop::window::log_page_failure;

#[derive(Clone, Copy, Default)]
struct TextureHosts<'a> {
    pages: &'a [HostedPage<'a>],
    parts: &'a [(u32, planes::Part<'a>)],
    pictures: &'a [(u32, super::Picture)],
    samplings: &'a [(u32, loom_render::sampling::Sampling)],
    changed: bool,
    guarded: &'a [u32],
}

#[derive(Default)]
pub struct NativePage {
    #[cfg(test)]
    preparations: usize,
    presentation: Option<Presentation>,
    projections: Vec<Projection>,
    background: u32,
    media_only: bool,
    background_changes: u64,
    revisions: HostedRevisions,
    scenes: desktop_scenes::DesktopScenes,
    reported: Failures,
    paragraphs: resources::Paragraphs,
    media: Vec<desktop_text::InlineMedia>,
    media_changes: u64,
    empty_secret_host: bool,
    redacting: bool,
    detached: Option<f64>,
    shielded: bool,
    blanked: bool,
    prepared_blank: bool,
    attached: std::collections::HashSet<u64>,
    coverage: protection::Coverage,
    unprotected: Option<(u64, u64)>,
    guarded: bool,
    public: Option<loom_render::runtime::Display>,
    resources: PageResources,
    blocks: Vec<resources::ShapedText>,
    text_cache: desktop_text_cache::PreparedTextCache,
    host_images: desktop_text::HostImageCache,
    labels: desktop_morph::Labels,
    letters: desktop_letters::Letters,
    rolls: desktop_roll::Rolls,
    tokens: desktop_tokens::Fields,
    counters: desktop_counter::Counters,
    tooltip: desktop_tooltip::Tooltip,
    edit_menus: desktop_edit_menu::EditMenus,
    pictures: resources::NamedPictures,
    players: resources::MediaPlayers,
    slots: Vec<(u32, super::Picture)>,
    slot_samplings: Vec<(u32, loom_render::sampling::Sampling)>,
    exits: loom_render::hosted_exit::Exits,
    prepared: Option<(u64, u64, desktop_text_cache::Environment)>,
}

fn effective_font<'a>(request: &TextRequest<'a>) -> Result<PageFont<'a>, Error> {
    let mut font = request.font;
    font.digits |= font.monospaced != Some(true) && desktop_counter::is_on(request)?;
    Ok(font)
}

fn face(request: &TextRequest<'_>) -> Result<resources::Face<'static>, Error> {
    let mut face = desktop_text::face(&effective_font(request)?, request.values)?;
    for p in request.properties.iter().filter(|p| p.action.is_none()) {
        if matches!(p.key, 54 | 55) && request.values.truth(p.value).map_err(|_| Error::Index)? {
            face.flags |= if p.key == 54 { 4 } else { 2 };
        }
    }
    face.color = packed(request.color, 1.);
    Ok(face)
}

pub(super) fn family(weight: f32) -> &'static str {
    desktop_text::family(None, weight)
}

fn window_active(snapshot: &Snapshot<'_, '_>, strict: bool) -> bool {
    snapshot.display.drawing().and_then(|s| s.window_active()).unwrap_or_else(|| strict || loom_host_active())
}

fn media_pixels(size: loom_render::runtime::Size, scale: f64) -> [u32; 2] {
    [size.width, size.height].map(|side| (side * scale).round().max(1.) as u32)
}

fn emits_media(snapshot: &Snapshot<'_, '_>, index: usize) -> bool {
    snapshot.session.instances().get(index)
        .and_then(|item| item.properties.slice(snapshot.session.properties()))
        .is_some_and(|props| props.iter().any(|p| p.key == 36 && p.action.is_some()))
}

impl NativePage {
    fn new_slots(&self, handle: u64, bound: impl Fn(&str) -> Option<u64>) -> Option<Vec<crate::desktop::media::named_pictures::Asked>> {
        use loom_render::Kind;
        if self.presentation.is_some() || !self.projections.is_empty() || self.redacting { return None; }
        let mut asks = Vec::new();
        loom_bridge::with_page_snapshot(handle, |s| {
            if self.resources.text.revision() == Some(Revision::from(&s)) { return true; }
            let mut media = false;
            for node in &s.session.document().tree.nodes {
                match Kind::from_code(node.kind) {
                    Some(Kind::VStack | Kind::HStack | Kind::ZStack | Kind::Text | Kind::Image | Kind::Svg | Kind::Spacer | Kind::Divider |
                        Kind::Button | Kind::InfiniteProgress | Kind::Particles |
                        Kind::Scroll | Kind::List | Kind::Grid | Kind::Conditional | Kind::ForEach | Kind::Rect |
                        Kind::Circle | Kind::Group | Kind::Wrap | Kind::Fits | Kind::Bind | Kind::HScroll | Kind::HList) => {}
                    Some(Kind::Media) => media = true,
                    _ => return false,
                }
            }
            if !media { return true; }
            if !self.attached.is_empty() { return false; }
            let paint = PagePaint::new(s.session);
            paint.presented_media(s.layout, s.display).all(|entry| {
                let Ok((layer, slot)) = entry else { return false; };
                if slot.source.is_empty() { return true; }
                let Ok((frame, size)) = PagePaint::media_geometry(s.layout, &layer) else { return false; };
                if let Some(child) = bound(&slot.source) {
                    return loom_bridge::with_page_snapshot(child, |page| {
                        page.viewport.width == frame.width && page.viewport.height == frame.height
                    }) == Some(true);
                }
                if frame.width == 0. || frame.height == 0. { return true; }
                if slot.source.starts_with("frames:") {
                    return !emits_media(&s, layer.instance as usize);
                }
                let mode = if slot.mode.is_empty() { "fill" } else { &slot.mode };
                let current = packed(s.layout.theme.color(s.layout.paint(layer.element).foreground, "text"), 1.);
                let Some(ask) = self.pictures.lacks_slot(&slot.source, mode, [size.width, size.height], s.layout.layout.scale, current) else { return false };
                asks.extend(ask);
                true
            })
        }).filter(|fits| *fits)?;
        Some(asks)
    }

    fn set_attached(&mut self, ready: &std::collections::HashSet<u64>) -> bool {
        if self.attached == *ready { return false; }
        self.attached.clone_from(ready);
        self.pictures.attachments_changed();
        true
    }

    fn omit(reported: &mut Failures, snapshot: &Snapshot<'_, '_>, element: u32, reason: &'static str) {
        if reason == "pending hosted slot" { return; }
        reported.note(snapshot.layout.identity(element).0, Scope::Item, reason, log_page_failure);
    }

    fn hide_child(reported: &mut Failures, snapshot: &Snapshot<'_, '_>, instance: u32, error: Error) {
        let id = snapshot.session.instances().get(instance as usize).map_or(0, |item| item.identity.0);
        reported.note(id, Scope::Group, super::failure_reason(error), log_page_failure);
    }

    fn prepare_slots(
        slots: &mut Vec<(u32, super::Picture)>,
        slot_samplings: &mut Vec<(u32, loom_render::sampling::Sampling)>,
        exits: &mut loom_render::hosted_exit::Exits,
        leaving: &mut Vec<super::Picture>,
        leaving_before: &mut Vec<(u32, super::Picture)>,
        pictures: &mut resources::NamedPictures,
        players: &mut resources::MediaPlayers,
        snapshot: &Snapshot<'_, '_>,
        mut missing: impl FnMut(&str) -> Result<(), String>,
        bound: impl Fn(&str, u64) -> bool,
    ) -> Result<(), String> {
        use loom_render::{geometry::Affine, placement::Placement, runtime::Size};
        slots.clear();
        slot_samplings.clear();
        leaving.clear();
        leaving_before.clear();
        pictures.begin_slots();
        exits.begin(snapshot).map_err(|e| format!("hosted exits: {e:?}"))?;
        let paint = PagePaint::new(snapshot.session);
        let scale = snapshot.layout.layout.scale;
        for saved in exits.playing() {
            let Some(picture) = &mut saved.picture else {
                missing(&saved.source)?;
                continue;
            };
            let image = pictures.slot(&saved.source, &saved.mode, saved.width, saved.height, scale, snapshot.seconds, saved.current);
            if image.id != 0 {
                picture.handle = image.id;
                picture.time = players.time(saved.element, 0, &saved.source, image.id, false);
            }
        }
        let places = paint
            .media_places(snapshot.layout, snapshot.display, true)
            .map_err(|e| format!("hosted slot: {e:?}"))?;
        let mut order: Vec<(u32, u64)> = Vec::new();
        if exits.has_active() {
            order.extend(loom_render::hosted_exit::painted(snapshot));
        }
        for media in places {
            let (layer, slot) = (media.layer, media.slot);
            let (frame, requested) = PagePaint::media_geometry(snapshot.layout, &layer)
                .map_err(|e| format!("hosted size: {e:?}"))?;
            if slot.source.is_empty()
                || snapshot.display.drawing().is_some_and(|s| !s.presents(snapshot.layout, layer.element))
                || bound(&slot.source, snapshot.layout.identity(layer.element).0)
                || frame.width == 0.
                || frame.height == 0.
            {
                continue;
            }
            let mode = if slot.mode.is_empty() {
                "fill"
            } else {
                &slot.mode
            };
            let style = snapshot.layout.paint(layer.element);
            let current = packed(snapshot.layout.theme.color(style.foreground, "text"), 1.);
            let index = layer.instance as usize;
            let element = snapshot.session.instances().get(index).map_or(0, |i| i.identity.0);
            let mut hidden = false;
            let mut remember = |picture| {
                if !slot.source.starts_with("frames:")
                    && let Some((departure, owner_parent)) = snapshot.layout.media_departure(index)
                {
                    let saved = loom_render::hosted_exit::MediaFrame {
                        element,
                        source: slot.source.to_string(),
                        mode: mode.to_string(),
                        current,
                        width: requested.width,
                        height: requested.height,
                        picture,
                        followers: Vec::new(),
                        owner_parent,
                    };
                    let animated = ["lottie:", "sticker:", "emoji:"].iter().any(|p| saved.source.starts_with(p));
                    if (animated || saved.picture.is_none())
                        && let Some(scene) = snapshot.display.drawing()
                        && let Some(at) = scene.commands.iter().position(|command| command.instance == layer.instance)
                    {
                        for source in &scene.exits.sources {
                            if source.id != element && (source.start..source.end).contains(&at) {
                                hidden |= exits.remember_source(source, &saved);
                                if source.id == departure.owner.0 && saved.picture.is_none() {
                                    return Ok(());
                                }
                            }
                        }
                    }
                    exits.remember(departure, saved).map_err(|e| format!("hosted exits: {e:?}"))?;
                    exits.remember_order(snapshot);
                }
                Ok::<_, String>(())
            };
            let emits = emits_media(snapshot, index);
            let keyed = slot.source.starts_with("frames:");
            let admit = |pace: &mut loom_bridge::PlaybackPace| media.opacity > 0.
                && pace.visible_playback(snapshot, element, layer.element, media.clip, media.transform.bounds(frame), &slot.source) == Some(true);
            let image = if keyed {
                let in_view = admit(&mut players.playback);
                let size = media_pixels(requested, scale);
                let image = players.frame_picture(element, layer.instance, &slot.source, size, emits, in_view);
                if image.id == 0 && !media.held {
                    let is_painted = style.tint.shown().is_some() && !loom_render::motion::MediaSource::read(&slot.source).is_some_and(|source| source.has("tint"));
                    players.reserve_frame(element, &slot.source, size, scale, packed(snapshot.layout.theme.token("text"), 1.), emits || is_painted, in_view)
                } else { image }
            } else {
                pictures.slot(&slot.source, mode, requested.width, requested.height, scale, snapshot.seconds, current)
            };
            use crate::desktop::media::named_pictures::PictureState;
            if image.state() != PictureState::Ready && image.placeholder().is_none() {
                remember(None)?;
                if !hidden && !media.held && !keyed {
                    missing(&slot.source)?;
                }
                continue;
            }
            let time = if keyed || media.held || image.id == 0 {
                0.
            } else {
                players.time_when(element, layer.instance, &slot.source, image.id, emits, admit)
            };
            let placement = Placement::parse(mode).unwrap_or(Placement::Fit).undivided();
            let mut picture = None;
            let mut count = 0;
            let mut shape = paint
                .corners(snapshot.layout, &layer)
                .map_err(|e| format!("hosted corners: {e:?}"))?;
            let tinted = loom_render::motion::MediaSource::read(&slot.source)
                .is_some_and(|source| source.has("tint"));
            let tint = image.placeholder().or_else(|| style.tint.shown()
                .or_else(|| style.foreground.shown().filter(|_| tinted))
                .map(|ink| packed(snapshot.layout.theme.rgba(ink), 1.))
                .or_else(|| image.template.then_some(current))
                .or_else(|| image.has_tint.then_some(image.fallback_tint))
                .filter(|_| !image.is_inked()));
            placement
                .parts(
                    Size {
                        width: image.width,
                        height: image.height,
                    },
                    frame,
                    Affine::IDENTITY,
                    scale,
                    None,
                    |clip, rect| {
                        count += 1;
                        shape.frame = clip;
                        picture = Some(super::Picture {
                            handle: image.id,
                            time,
                            shape,
                            image: rect,
                            tint,
                            opacity: 1.,
                            grows: 0.,
                        });
                    },
                )
                .map_err(|e| format!("hosted placement: {e:?}"))?;
            if count != 1 {
                return Err(format!("hosted placement {}", slot.source));
            }
            if let Some(picture) = picture {
                let mut departing = picture;
                if media.transform != Affine::IDENTITY && media.transform.straight() {
                    departing = departing.transformed(media.transform);
                }
                departing.opacity *= media.opacity as f32;
                remember(Some(departing))?;
                let sampling = paint
                    .sampling(&layer)
                    .map_err(|e| format!("hosted sampling: {e:?}"))?;
                if sampling != loom_render::sampling::Sampling::Linear {
                    slot_samplings.push((layer.instance, sampling));
                }
                slots.push((layer.instance, picture));
            }
        }
        exits.sample(|saved, picture| {
            let image = pictures.slot(
                &saved.source, &saved.mode, saved.width, saved.height, scale, snapshot.seconds, saved.current,
            );
            if image.id == 0 {
                return missing(&saved.source);
            }
            let Some(mut picture) = picture else { return Ok(()) };
            picture.handle = image.id;
            picture.time = players.time(saved.element, 0, &saved.source, image.id, false);
            if let Some(&(before, ..)) = order.iter().find(|&&(_, id)| saved.followers.contains(&id))
            {
                leaving_before.push((before, picture));
            } else {
                leaving.push(picture);
            }
            Ok(())
        })?;
        slots.sort_unstable_by_key(|p| p.0);
        slot_samplings.sort_unstable_by_key(|s| s.0);
        Ok(())
    }

    fn play_effects(
        players: &mut resources::MediaPlayers,
        pictures: &mut resources::NamedPictures,
        drawn: &mut Vec<super::Picture>,
        snapshot: &Snapshot<'_, '_>,
        redacting: bool,
    ) {
        use crate::desktop::media::{loom_image_duration, loom_image_frame_count, named_pictures::PictureState};
        use loom_render::{geometry::Affine, placement::Placement, runtime::Size};
        let scale = f64::from(snapshot.layout.layout.scale);
        let current = packed(snapshot.layout.theme.token("text"), 1.);
        let now = snapshot.frame_seconds;
        pictures.retain_effects(snapshot.effects);
        for effect in snapshot.effects {
            let frame = effect.frame_at(now);
            let size = [effect.plan.frame.width, effect.plan.frame.height];
            if loom_render::runtime::effects::draws(&effect.name) {
                let pixels = |side: f64| (side * scale).round().clamp(1., 8192.) as u32;
                let (image, has_ended, has_failed) = players.effect_picture(effect.number, &effect.name, size.map(pixels));
                if !redacting && (has_ended || has_failed) {
                    loom_bridge::effect_seen(effect.number, has_ended, has_failed);
                }
                let tint = effect.tint(&snapshot.layout.theme).filter(|_| !image.is_inked()).map(|(_, ink)| packed(ink, 1.));
                let picture = super::Picture { handle: image.id, time: 0., shape: super::BoxShape { frame, radii: [0.; 4], smooth: false }, image: frame, tint, opacity: 1., grows: 0. };
                if image.id != 0 && picture.valid() {
                    drawn.push(picture);
                }
                continue;
            }
            let image = pictures.effect(effect.number, &effect.name, size, scale, current);
            match image.state() {
                PictureState::Pending => continue,
                PictureState::Absent | PictureState::Failed => {
                    if !redacting { loom_bridge::effect_seen(effect.number, false, true); }
                    continue;
                }
                PictureState::Ready => {}
            }
            let length = (loom_image_frame_count(image.id) > 1).then(|| loom_image_duration(image.id));
            let elapsed = effect.elapsed(now);
            if !effect.flies() && length.is_some_and(|duration| elapsed >= duration) {
                if !redacting { loom_bridge::effect_seen(effect.number, true, false); }
                continue;
            }
            let natural = Size { width: image.width, height: image.height };
            let tint = image.template.then_some(current).filter(|_| !image.is_inked());
            let mut shown = false;
            let _ = Placement::Fit.parts(natural, frame, Affine::IDENTITY, scale, None, |clip, rect| {
                let shape = super::BoxShape { frame: clip, radii: [0.; 4], smooth: false };
                let picture = super::Picture { handle: image.id, time: elapsed, shape, image: rect, tint, opacity: 1., grows: 0. };
                if picture.valid() {
                    shown = true;
                    drawn.push(picture);
                }
            });
            if redacting {
                continue;
            }
            if !shown {
                loom_bridge::effect_seen(effect.number, false, true);
            } else if effect.awaiting_picture() {
                loom_bridge::picture_shown(effect.number, now, length);
            }
        }
    }

    fn play_reels(
        mounted: &[desktop_text::InlineMedia],
        players: &mut resources::MediaPlayers,
        text: &mut loom_render::page_text::PageText,
        snapshot: &Snapshot<'_, '_>,
    ) {
        let scale = snapshot.layout.layout.scale;
        if mounted.iter().all(|media| media.reels().1.is_empty()) {
            players.finish_frames();
            return;
        }
        use loom_render::{geometry::{Affine, Edges}, page_paint::ScrollClip, runtime::DisplayLayer};
        let mut places = std::collections::HashMap::<u64, Vec<(u32, Affine, Option<ScrollClip>)>>::new();
        let mut place = |layer: DisplayLayer, transform, opacity, clip| if opacity > 0. {
            places.entry(snapshot.layout.identity(layer.element).0).or_default().push((layer.element, transform, clip));
        };
        if let Some(drawing) = snapshot.display.drawing() {
            if PagePaint::new(snapshot.session).visit_texts(snapshot.layout, drawing, place).is_err() {
                places.clear();
            }
        } else {
            for &layer in &snapshot.display.layers {
                place(layer, Affine::IDENTITY, layer.opacity, Some(ScrollClip { edges: Edges::frame(layer.clip), transform: Affine::IDENTITY }));
            }
        }
        let mut counts = std::collections::HashMap::<u64, u64>::new();
        for media in mounted {
            let (identity, reels) = media.reels();
            for reel in reels {
                let count = counts.entry(identity).or_default();
                *count += 1;
                let element = identity.wrapping_mul(0x9e37_79b9_7f4a_7c15) ^ *count;
                let play = places.get(&identity).and_then(|places| places.iter().find_map(|&(at, transform, clip)| {
                    players.playback.visible_playback(snapshot, element, at, clip, transform.bounds(reel.frame), &reel.name)
                }));
                let mut handle = 0;
                let mut tint = None;
                if let Some(play) = play {
                    let pixels = |side: f64| (side * f64::from(scale)).round().max(1.) as u32;
                    let size = [pixels(reel.frame.width), pixels(reel.frame.height)];
                    let image = players.frame_picture(element, 0, &reel.name, size, false, play);
                    let image = if image.id == 0 { players.reserve_frame(element, &reel.name, size, scale, reel.ink, false, play) } else { image };
                    handle = image.id;
                    let tinted = loom_render::motion::MediaSource::read(&reel.name).is_some_and(|source| source.has("tint"));
                    tint = (image.id != 0 && tinted && !image.is_inked()).then_some(reel.ink);
                }
                text.set_attachment(reel.at, handle, tint);
            }
        }
        players.finish_frames();
    }

    #[cfg(test)]
    fn prepare(
        &mut self,
        snapshot: &Snapshot<'_, '_>,
        bound: impl Fn(&str) -> bool,
    ) -> Result<(), Error> {
        self.prepare_page(snapshot, window_active(snapshot, false), bound)?;
        self.scenes.prepare_hosted(snapshot, &mut self.pictures, &mut self.resources, TextureHosts::default())
    }

    fn prepare_page(
        &mut self,
        snapshot: &Snapshot<'_, '_>,
        active: bool,
        bound: impl Fn(&str) -> bool,
    ) -> Result<(), Error> {
        if !self.redacting { self.scenes.request_models(snapshot); }
        self.prepare_resources(snapshot, active, false, None)
            .map_err(|(_, error)| error)?;
        #[cfg(test)]
        { self.preparations += 1; }
        const PARTICLES: u16 = 82;
        if let Some(scene) = snapshot.display.drawing() {
            for &(element, key) in &scene.missing {
                if key == PARTICLES && !snapshot.layout.draws_particles(element) {
                    if scene.commands.iter().all(|command| command.element == element) { return Err(Error::Effect); }
                    Self::omit(&mut self.reported, snapshot, element, "unsupported particles");
                }
            }
        }
        if self.public.is_some() {
            self.exits = Default::default();
        }
        let visible = protection::snapshot(snapshot, self.public.as_ref());
        Self::prepare_slots(&mut self.slots, &mut self.slot_samplings, &mut self.exits, &mut self.resources.departing_pictures, &mut self.resources.departing_before, &mut self.pictures, &mut self.players, &visible, |_| Ok(()), |name, id| self.attached.contains(&id) || bound(name))
            .map_err(|_| Error::Resource)?;
        Self::play_effects(&mut self.players, &mut self.pictures, &mut self.resources.departing_pictures, &visible, self.redacting);
        Self::play_reels(&self.media, &mut self.players, &mut self.resources.text, &visible);
        Ok(())
    }

    pub fn open_edit_menu(&mut self, page: &mut Page<'_>, click: Point, offer: EditOffer) -> Result<(), Error> {
        desktop_edit_menu::EditMenus::open(&mut self.paragraphs, page, click, offer)
    }

    pub fn field_speech(&self, snapshot: &Snapshot<'_, '_>, row: u32) -> Result<Option<FieldSpeech>, Error> {
        let Some(field) = snapshot.spoken_field(row).map_err(|_| Error::Index)? else { return Ok(None) };
        let (instance, display) = (snapshot.access[row as usize].instance, snapshot.display);
        let seen = display.layers.iter().position(|layer| layer.instance == instance).and_then(|index| {
            let glyphs = display.ops(index).iter().find(|op| matches!(op, Op::Text { .. }))?;
            let scene = self.resources.scene(snapshot, Prepared::default());
            desktop_field::speech(scene.frame().resources, &display.layers[index], *glyphs, &field)
        });
        Ok(seen.or_else(|| FieldSpeech::unseen(&field.edit, field.is_edited, desktop_field::words)))
    }

    pub fn proof_scene<'a>(
        &'a mut self,
        snapshot: &Snapshot<'a, '_>,
    ) -> Result<PageScene<'a>, String> {
        self.proof_scene_with_slots(snapshot, |name| Err(format!("hosted slot {name}")))
    }

    pub fn shot_scene<'a>(&'a mut self, snapshot: &Snapshot<'a, '_>) -> Result<PageScene<'a>, String> {
        self.pictures.stands_in.get_or_insert_default();
        self.proof_scene_with_slots(snapshot, |_| Ok(()))
    }

    pub fn blanked_scene<'a>(&'a mut self, snapshot: &Snapshot<'a, '_>, blanked: &'a Blanked) -> Result<PageScene<'a>, String> {
        self.pictures.stands_in.get_or_insert_default();
        self.proof(&blanked.over(snapshot), |_| Ok(()), true)
    }

    pub fn proof_scene_with_slots<'a>(
        &'a mut self,
        snapshot: &Snapshot<'a, '_>,
        missing: impl FnMut(&str) -> Result<(), String>,
    ) -> Result<PageScene<'a>, String> {
        self.proof(snapshot, missing, false)
    }

    fn proof<'a>(
        &'a mut self,
        snapshot: &Snapshot<'a, '_>,
        missing: impl FnMut(&str) -> Result<(), String>,
        blanked: bool,
    ) -> Result<PageScene<'a>, String> {
        self.blanked = blanked;
        let active = window_active(snapshot, true);
        self.prepare_resources(snapshot, active, true, Some(TextureHosts::default()))
            .map_err(|(kind, error)| format!("{kind}: {error:?}"))?;
        if self.public.is_some() || self.guarded {
            return Err("protected capture".into());
        }
        Self::prepare_slots(&mut self.slots, &mut self.slot_samplings, &mut self.exits, &mut self.resources.departing_pictures, &mut self.resources.departing_before, &mut self.pictures, &mut self.players, snapshot, missing, |_, _| false)?;
        Self::play_effects(&mut self.players, &mut self.pictures, &mut self.resources.departing_pictures, snapshot, self.redacting);
        Self::play_reels(&self.media, &mut self.players, &mut self.resources.text, snapshot);
        self.prepare_overlays(snapshot, None).map_err(|error| format!("menus and tooltip: {error:?}"))?;
        Ok(self.resources.scene(
            snapshot,
            Prepared {
                grouped_media: self.exits.grouped(),
                hosted_pictures: &self.slots,
                hosted_samplings: &self.slot_samplings,
                segment_label: Some(super::scene_batch::segment_label),
                ..Default::default()
            },
        ).with_scene_generation(self.generation()))
    }

    fn prepare_overlays(&mut self, snapshot: &Snapshot<'_, '_>, inner: Option<LiveTooltip<'_>>) -> Result<(), Error> {
        if self.redacting { return Ok(()); }
        let snapshot = &protection::snapshot(snapshot, self.public.as_ref());
        self.edit_menus.prepare(&mut self.resources.edit_menus, &mut self.paragraphs, snapshot)?;
        let tip = LiveTooltip::from_snapshot(snapshot).or(inner);
        self.tooltip.prepare_live(&mut self.resources.tooltip, &mut self.paragraphs, tip)
    }

    pub(super) fn plays(&self) -> bool {
        self.players.runs() || self.scenes.refining() || self.pictures.is_fading()
    }

    fn holds(&self) -> bool {
        self.players.holds()
    }

    #[cfg(test)]
    pub(super) fn take_media_event(&mut self) -> Option<(u32, loom_render::motion::MediaEvent)> {
        self.players.take_event()
    }

    fn generation(&self) -> u64 {
        self.scenes.generation()
            .wrapping_add(self.background_changes)
            .wrapping_add(self.tokens.generation)
            .wrapping_add(self.pictures.arrivals())
            .wrapping_add(self.media_changes)
            .wrapping_add(self.tooltip.generation())
            .wrapping_add(self.edit_menus.generation())
            .wrapping_add(self.players.generation())
    }

    #[cfg(test)]
    pub(super) fn forget_rows(&mut self) {
        self.prepared = None;
    }

    fn asks_again(&mut self) -> bool {
        let mut updated = false;
        for item in &self.media { updated |= item.changed(); }
        if updated {
            self.prepared = None;
            self.media_changes = self.media_changes.wrapping_add(1);
        }
        let arrived = self.pictures.has_arrived() || self.scenes.frames.needs_draw() || updated;
        if arrived {
            self.resources.images.forget();
            self.resources.text.forget();
        }
        arrived
    }

    fn asks_at(&mut self, revision: Revision) -> bool {
        if self.resources.text.revision() == Some(revision) {
            return self.asks_again();
        }
        self.pictures.forget_checks();
        false
    }

    fn current(&self, snapshot: &Snapshot<'_, '_>, active: bool) -> bool {
        self.resources.text.revision() == Some(snapshot.into())
            && self.empty_secret_host == (!self.redacting && snapshot.layout.fields.empty_secret_host)
            && !self.tokens.moving && !self.scenes.refining() && !self.scenes.awaits()
            && !self.scenes.assets_changed() && self.players.waits(active)
    }

    fn prepare_resources(
        &mut self,
        snapshot: &Snapshot<'_, '_>,
        active: bool,
        strict: bool,
        hosts: Option<TextureHosts<'_>>,
    ) -> Result<(), (String, Error)> {
        let empty_secret_host = !self.redacting && (strict || snapshot.layout.fields.empty_secret_host);
        if self.empty_secret_host != empty_secret_host || self.pictures.proof_appearance.is_some() != strict {
            let stands_in = self.pictures.stands_in.take();
            *self = Self {
                empty_secret_host,
                redacting: self.redacting,
                detached: self.detached,
                shielded: self.shielded,
                presentation: self.presentation,
                blanked: self.blanked,
                projections: std::mem::take(&mut self.projections),
                media_only: self.media_only,
                background: self.background,
                background_changes: self.background_changes,
                scenes: self.scenes.restarted(),
                ..Self::default()
            };
            self.pictures.stands_in = stands_in;
        }
        let blank = strict && self.blanked;
        if self.prepared_blank != blank {
            (self.prepared_blank, self.public, self.unprotected) = (blank, None, None);
            self.resources.text.forget();
        }
        self.reported.begin(snapshot);
        self.pictures.proof_appearance = strict.then_some(snapshot.layout.theme.dark);
        if strict { self.tokens.time = snapshot.seconds; }
        let changed = self.resources.text.revision() != Some(snapshot.into());
        if changed {
            let prepared_before = self.prepared.take();
            self.media.clear();
            let session_key = (snapshot.session_id, snapshot.session.revision());
            let was_filtered = self.public.is_some() && self.resources.text.revision().is_some_and(|r| r.session == snapshot.session_id);
            let element_picture = self.redacting && self.presentation.is_some();
            if blank {
                (self.public, self.guarded, self.unprotected) = (None, false, None);
            } else if element_picture || self.unprotected == Some(session_key) {
                if !snapshot.display.is_complete() {
                    return Err(("capture protection".into(), Error::Limit));
                }
                if element_picture && !snapshot.display.drawing().is_some_and(|scene| {
                    !scene.guarded && scene.commands.iter().chain(&scene.entering_media)
                        .all(|item| snapshot.allows_picture(Some(item.instance as usize), false))
                }) {
                    return Err(("protected capture".into(), Error::Resource));
                }
                self.public = None;
                self.guarded = false;
            } else {
                let protection = protection::projection(snapshot, self.empty_secret_host, self.redacting || !self.shielded, &mut self.coverage, self.public.as_mut())
                    .map_err(|e| ("capture protection".into(), e))?;
                self.unprotected = (protection.public.is_none() && !protection.watched).then_some(session_key);
                self.public = protection.public;
                self.guarded = protection.guarded;
            }
            if strict && (self.guarded || self.public.is_some()) {
                return Err(("protected capture".into(), Error::Resource));
            }
            if self.public.is_some() && !was_filtered {
                self.reported.note(0, Scope::Group, "protected content", log_page_failure);
            }
            let visible = protection::snapshot(snapshot, self.public.as_ref());
            let snapshot = &visible;
            let env = desktop_text_cache::Environment {
                session: snapshot.session_id,
                resources: snapshot.resources,
                scale: snapshot.layout.layout.scale.to_bits(),
                theme: snapshot.layout.theme.generation(),
                dark: snapshot.layout.theme.dark,
            };
            let scene = snapshot.display.drawing().filter(|_| self.public.is_none());
            let keeps_rows = |revision| snapshot.session.row_resources_follow(revision);
            let kept = match (scene, prepared_before) {
                (Some(scene), Some((turn, revision, before))) if before == env && keeps_rows(revision) => scene.kept_since(turn),
                _ => &[],
            };
            self.pictures
                .prepare_scrolled(&mut self.resources.images, snapshot, kept)
                .map_err(|e| ("picture placement".into(), e))?;
            self.blocks.clear();
            let page_text = desktop_text_cache::PageText::of(snapshot.session);
            page_text.begin();
            self.text_cache.begin(
                env,
                self.unprotected != Some(session_key) || self.coverage.names_secrets || snapshot.session.has_protected(),
            );
            self.host_images.begin(snapshot.session_id);
            self.labels.begin(env);
            self.letters.begin();
            self.players.prepare(snapshot.session_id, &self.resources.images);
            self.rolls.begin(snapshot.session_id);
            self.tokens
                .begin(snapshot.session_id, &mut self.resources.token_fields);
            self.counters.begin(snapshot.session_id);
            desktop_steps::prepare(&mut self.resources.steps, &mut self.blocks, &mut self.paragraphs, &mut self.counters, &self.resources.images, snapshot).map_err(|e| ("step labels".into(), e))?;
            if strict {
                loom_render::step_fills::StepFills::prepare_segments(
                    &mut self.resources.steps,
                    snapshot,
                    &self.resources.images,
                    desktop_steps::lines(&mut self.blocks, &mut self.paragraphs),
                ).map_err(|e| ("segment labels".into(), e))?;
            }
            let mut resource = None;

            let mut caches = (&mut self.text_cache, &mut self.labels, &mut self.host_images);
            let prepared = self.resources
                .text
                .prepare_layers_cached(
                    snapshot,
                    kept,
                    &mut caches,
                    |(text_cache, labels, _), layer, text, output| {
                        let layout = &snapshot.layout;
                        Ok(layout.text_path(layer.element).is_none()
                            && layout.text_roll(layer.element).is_none()
                            && (text_cache.reuse_kept(text, layer.frame, output)?
                                || labels.reuse_kept(text, [layer.frame, layout.shifted_frame(layer.element)], layout.text_morph(layer.element), output)?))
                    },
                    |(text_cache, labels, images), layer, fast_key, output| {
                        if let Some(scale) = self.detached
                            && images.prepare_picture(snapshot, layer, fast_key, scale, output)?
                        {
                            return Ok(true);
                        }
                        if snapshot.layout.text_path(layer.element).is_some() || snapshot.layout.text_roll(layer.element).is_some() {
                            return Ok(false);
                        }
                        if text_cache.reuse_fast(fast_key, output)? {
                            return Ok(true);
                        }
                        labels.reuse_fast(fast_key, snapshot.layout.text_morph(fast_key.element), output)
                    },
                    |(text_cache, labels, _), key, output| {
                        let (layout, fast) = (&snapshot.layout, &key.fast);
                        Ok(layout.text_path(fast.element).is_none()
                            && layout.text_roll(fast.element).is_none()
                            && (text_cache.reuse(key, snapshot.session, output)?
                                || labels.reuse_laid(fast, text_cache.laid(fast), layout.text_morph(fast.element), output)?))
                    },
                    |(text_cache, labels, host_images), layer, field_lines, mut request, cache_key, output| {
                    let kind = snapshot.layout.layout.tree.n(layer.element).kind;
                    if self.detached.is_some() && kind == loom_render::Kind::Text
                        && let Some(cache) = request.host_text_layouts.filter(|cache| !cache.is_empty())
                        && let id = snapshot.layout.id(snapshot.session, layer.element)
                        && !id.is_empty()
                        && let Some(entry) = cache.get(&format!("ink:{id}"), 0)
                    {
                        let loom_render::page_text::host_text::HostTextEntry::Ready(layout) = entry else { return Err(Error::Resource); };
                        let origin = [layer.frame.x, layer.frame.y];
                        desktop_text::shape_host_text(origin, layout, &request, output, &mut self.blocks)?;
                        return Ok(());
                    }
                    if kind == loom_render::Kind::TokenField {
                        desktop_tokens::prepare(
                            &mut self.tokens,
                            &mut self.resources.token_fields,
                            snapshot,
                            layer,
                            &mut request,
                            &mut self.blocks,
                            &mut self.paragraphs,
                            |batch| self.pictures.prepare(batch, snapshot),
                        )?;
                    }
                    let search = loom_render::search_field::SearchField::read(snapshot, layer, &request)?;
                    let blocks_before = self.blocks.len();
                    let mut used_inline = false;
                    let ranged = field_lines.is_none() && desktop_range::is_on(&request);
                    if field_lines.is_none()
                        && let Some((name, generation)) =
                            loom_render::page_text::host_text::host_text_ref(request.properties, request.values)
                        && request.host_texts.is_some_and(|names| names.contains(name))
                    {
                        match request.host_text_layouts.and_then(|cache| cache.get(name, generation)) {
                            Some(loom_render::page_text::host_text::HostTextEntry::Plain) => {}
                            Some(loom_render::page_text::host_text::HostTextEntry::Ready(layout)) => {
                                let scale = snapshot.layout.layout.scale;
                                let origin = desktop_text::place_host_text(layout, &request, output);
                                let mut place = origin;
                                let visible = if layout.split_covers().0.is_empty() {
                                    place = origin.map(|v| (v * scale).round() / scale);
                                    let clip = cache_key.and_then(|key| loom_render::scene_content::visible_clip(snapshot.display, key.fast.command as usize)).unwrap_or(layer.frame);
                                    loom_render::Frame { x: clip.x - place[0], y: clip.y - place[1], ..clip }
                                } else {
                                    loom_render::Frame::default()
                                };
                                let images = u64::try_from(generation).ok().and_then(|id| host_images.get(name, id, visible, scale, request.color));
                                if request.content_transition() == "textMorph"
                                    && desktop_morph::Labels::tracked(&request)
                                    && images.is_none_or(|held| held.items.is_empty())
                                    && let Some(letters) = desktop_text::host_letters(layout, &request, output)?
                                {
                                    request.text = letters.text;
                                    let laid = cache_key.and_then(|key| Some((&key.fast, text_cache.laid(&key.fast)?)));
                                    let host = desktop_morph::Host {
                                        registration: (name.into(), generation),
                                        view: output.view(),
                                        lines: letters.lines,
                                        starts: letters.starts,
                                    };
                                    let lasts = labels.prepare(
                                        &request,
                                        layer.frame,
                                        snapshot.layout.shifted_frame(layer.element),
                                        snapshot.layout.text_morph(layer.element),
                                        snapshot.layout.is_view_moving(layer.element),
                                        (letters.block, Vec::new()),
                                        &letters.spans,
                                        laid,
                                        Some(host),
                                        output,
                                    )?;
                                    if let Some(seconds) = lasts {
                                        snapshot.layout.text_morph_lasts(layer.element, seconds);
                                    }
                                    return Ok(());
                                }
                                let interleaved =
                                    desktop_text::shape_host_text(origin, layout, &request, output, &mut self.blocks)?;
                                if let Some(held) = images { held.draw(place, output)?; }
                                let emoji = desktop_rows::host_media(images, &request, output, &mut self.media, |batch| self.pictures.prepare(batch, snapshot))?;
                                if !interleaved && !emoji
                                    && let Some(cache_key) = cache_key
                                    && self.blocks.len() > blocks_before
                                {
                                    let mut produced = self.blocks.split_off(blocks_before);
                                    let first = produced.remove(0);
                                    if let Some((block, headers)) = text_cache.store(cache_key, output, first, produced, None) {
                                        self.blocks.extend(headers);
                                        self.blocks.push(block);
                                    }
                                }
                                return Ok(());
                            }
                            None | Some(loom_render::page_text::host_text::HostTextEntry::Complex) => {
                                if layer.opacity <= 0.001 {
                                    return Ok(());
                                }
                                if strict {
                                    resource = Some("span host".into());
                                    return Err(Error::Resource);
                                }
                                Self::omit(&mut self.reported, snapshot, layer.element, "missing span host");
                                return Ok(());
                            }
                        }
                    }
                    let before = self.media.len();
                    let mut lookup = cache_key
                        .filter(|_| kind == loom_render::Kind::Text && !request.is_keyframed)
                        .and_then(|key| text_cache.lookup(key.fast.identity.0, page_text));
                    let properties;
                    let mut request = request;
                    if lookup.is_none() && kind == loom_render::Kind::Text {
                        properties = desktop_text_cache::shaping_properties(snapshot.session, request.instance, request.properties);
                        request.properties = &properties;
                    }
                    let shape = |palette: &mut loom_render::runtime::Theme| desktop_rows::shape_page(
                        &mut self.paragraphs,
                        &mut self.blocks,
                        &request,
                        output,
                        palette,
                        field_lines,
                        search.as_ref(),
                        snapshot.layout.layout.scale,
                        &mut self.media,
                        |batch| {
                            used_inline = true;
                            self.pictures.prepare(batch, snapshot)
                        },
                        |kind, _| {
                            if strict {
                                resource = Some(format!("{kind} at element {}", layer.element));
                                return Err(Error::Resource);
                            }
                            Self::omit(&mut self.reported, snapshot, layer.element, "missing inline resource");
                            Ok(())
                        },
                        lookup.as_mut(),
                    );
                    match snapshot.session.with_text_palette(Some(&snapshot.layout.theme), shape).ok_or(Error::Resource)?.and_then(|laid| {
                        let images = host_images.inline(&request, snapshot.layout.layout.scale);
                        desktop_rows::host_media(images, &request, output, &mut self.media, |batch| {
                            used_inline = true;
                            self.pictures.prepare(batch, snapshot)
                        })?;
                        Ok(laid)
                    }) {
                        Ok((block, _)) if request.is_keyframed => self.blocks.push(block),
                        Ok((block, _)) if field_lines.is_none() && before == self.media.len() && !used_inline && output.written_backgrounds().is_empty()
                            && output.written_spoilers().is_empty() && output.written_quotes().is_empty()
                            && snapshot.layout.text_path(layer.element).is_some() =>
                        {
                            if let Some((spec, travelled)) = snapshot.layout.text_path(layer.element) {
                                let size = snapshot.layout.layout.tree.nodes.get(layer.element as usize).ok_or(Error::Index)?.frame;
                                let frame = loom_render::Frame { width: size.width, height: size.height, ..layer.frame };
                                self.letters.prepare(&mut self.paragraphs, &request, desktop_letters::Path { spec, travelled, frame }, &block, output)?;
                            }
                            self.blocks.push(block);
                        }
                        Ok((block, spans)) if field_lines.is_none() && !ranged && snapshot.layout.text_roll(layer.element).is_some() => {
                            if let Some(roll) = snapshot.layout.text_roll(layer.element) {
                                self.rolls.prepare(&request, roll, &spans, &block, output)?;
                            }
                            self.blocks.push(block);
                        }
                        Ok((block, _)) if before < self.media.len() => self.blocks.push(block),
                        Ok((mut block, spans)) if field_lines.is_none()
                            && (!ranged || !used_inline && request.content_transition() == "textMorph")
                            && desktop_morph::Labels::tracked(&request) => {
                            if ranged {
                                desktop_range::cut(&request, &mut block, output)?;
                            }
                            let laid = cache_key
                                .filter(|_| !used_inline && search.is_none())
                                .and_then(|key| Some((&key.fast, text_cache.laid(&key.fast)?)));
                            let lasts = labels.prepare(
                                &request,
                                layer.frame,
                                snapshot.layout.shifted_frame(layer.element),
                                snapshot.layout.text_morph(layer.element),
                                snapshot.layout.is_view_moving(layer.element),
                                (block, self.blocks.split_off(blocks_before)),
                                &spans,
                                laid,
                                None,
                                output,
                            )?;
                            if let Some(seconds) = lasts {
                                snapshot.layout.text_morph_lasts(layer.element, seconds);
                            }
                        }
                        Ok((block, spans)) if field_lines.is_none() && !ranged && desktop_counter::Counters::tracked(layer, &request, &spans)? => {
                            self.counters.prepare(
                                &mut self.paragraphs,
                                &request,
                                layer.frame,
                                snapshot.layout.shifted_frame(layer.element).x,
                                snapshot.layout.counter_time(),
                                snapshot.layout.is_view_moving(layer.element),
                                block,
                                &spans,
                                output,
                            )?;
                        }
                        Ok((mut block, _)) => {
                            if ranged && !used_inline {
                                desktop_range::cut(&request, &mut block, output)?;
                            }
                            if let Some(cache_key) = cache_key
                                && !used_inline
                                && search.is_none()
                                && output.written_pictures().is_empty()
                            {
                                let headers = self.blocks.split_off(blocks_before);
                                if let Some((block, headers)) = text_cache.store(cache_key, output, block, headers, lookup) {
                                    self.blocks.extend(headers);
                                    self.blocks.push(block);
                                }
                            } else {
                                self.blocks.push(block);
                            }
                        }
                        Err(Error::Resource) if !strict => {
                            Self::omit(&mut self.reported, snapshot, layer.element, "missing text");
                        }
                        Err(error) => return Err(error),
                    }
                    Ok(())
                });
            page_text.finish(self.text_cache.finish());
            self.host_images.finish();
            self.labels.finish();
            self.counters.finish();
            self.rolls.finish();
            prepared.map_err(|e| (resource.unwrap_or_else(|| "text rows".into()), e))?;
            self.prepared = scene.map(|scene| (scene.turn(), snapshot.session.revision(), env));
        }
        self.tokens
            .advance(&mut self.resources.token_fields, changed);
        if let Some(hosts) = hosts {
            let mut panel_resource = None;
            self.scenes.prepare(
                strict,
                snapshot,
                &mut self.pictures,
                &mut self.resources.scene_pictures,
                &mut self.resources.shader_text,
                &mut self.resources.effects,
                &mut panel_resource,
                hosts,
            ).map_err(|e| (panel_resource.unwrap_or_else(|| "3D scene picture".into()), e))?;
        }
        if strict && let Some(name) = self.pictures.missing.first() {
            return Err((format!("picture {name}"), Error::Resource));
        }
        self.players.playback.begin(self.tokens.time, snapshot, true);
        self.players.begin(self.tokens.time, active, snapshot.session.instances().iter().map(|i| i.identity.0));
        self.players.advance_images(&mut self.resources.images);
        Ok(())
    }
}

#[derive(Clone, Copy)]
pub(crate) struct Placing {
    pub x: f32,
    pub y: f32,
    pub zoom: f32,
    pub opacity: f64,
    pub is_flat: bool,
    pub background: u32,
}

impl Placing {
    fn is_valid(&self) -> bool {
        [self.x, self.y, self.zoom].iter().all(|v| v.is_finite()) && self.zoom > 0. && (0. ..=1.).contains(&self.opacity)
    }

    fn is_on_grid(&self, scale: f32) -> bool {
        [self.x, self.y].into_iter().all(|v| {
            let p = v * scale;
            (p - p.round()).abs() <= 1e-4
        })
    }

    fn split(&self, surface: Surface, is_whole: bool) -> (super::Pose, Surface, Self) {
        let pose = super::Pose { alpha: self.opacity, flat: self.is_flat, ..Default::default() };
        if is_whole {
            return (pose, surface, *self);
        }
        let [x, y] = [self.x, self.y].map(|v| (v * surface.scale).floor() / surface.scale);
        let (dx, dy, zoom) = (self.x - x, self.y - y, f64::from(self.zoom));
        let t = loom_render::geometry::Affine { a: zoom, b: 0., c: 0., d: zoom, tx: dx.into(), ty: dy.into() };
        let shown = Surface { width: surface.width * self.zoom + dx, height: surface.height * self.zoom + dy, ..surface };
        (super::Pose { t, ..pose }, shown, Self { x, y, ..*self })
    }
}

#[derive(Clone, Copy, PartialEq)]
struct Presentation {
    root: u64,
    origin: [f64; 2],
    isolated: bool,
}

#[derive(Clone, PartialEq)]
struct Projection {
    name: String,
    root: u64,
    origin: [f64; 2],
    foreground: bool,
}

impl Presentation {
    fn element(self, snapshot: &Snapshot<'_, '_>) -> Option<u32> {
        let protection = protection::inspect(snapshot, false).ok()?;
        if protection.watched || protection.public.is_some() { return None; }
        loom_render::runtime::mounted_element(snapshot, self.root)
    }

    fn display(self, snapshot: &Snapshot<'_, '_>, element: u32) -> Option<loom_render::runtime::Display> {
        if self.isolated {
            return loom_render::runtime::alone(snapshot, element);
        }
        let (viewport, grid) = snapshot.display.surface()?;
        let mut display = loom_render::runtime::Display::default();
        display.show_picture(snapshot.layout, element, grid, Some(viewport))?;
        Some(display)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Slots([u64; Self::LIMIT / 64]);

impl Slots {
    const LIMIT: usize = 256;

    fn has(&self, slot: usize) -> bool {
        self.0[slot / 64] >> (slot % 64) & 1 != 0
    }

    fn insert(&mut self, slot: usize) {
        self.0[slot / 64] |= 1 << (slot % 64);
    }

    fn remove(&mut self, slot: usize) {
        self.0[slot / 64] &= !(1 << (slot % 64));
    }

    fn include(&mut self, other: Self) {
        for (word, more) in self.0.iter_mut().zip(other.0) { *word |= more; }
    }

    fn from(&self, start: usize) -> impl Iterator<Item = usize> + '_ {
        (start..Self::LIMIT).filter(|slot| self.has(*slot))
    }
}

struct DustSample {
    elapsed: f64,
    hides: u32,
    scene: Scene,
    ranges: Vec<std::ops::Range<usize>>,
}

#[derive(Default)]
pub(crate) struct DesktopPage {
    blinks: std::collections::HashMap<String, loom_render::runtime::HostedBlink>,
    dust: std::collections::HashMap<String, loom_render::word_dust::HostedDust>,
    slot_changes: u64,
    dust_count: usize,
    dust_sample: Option<DustSample>,
    dust_wait: f64,
    root: NativePage,
    protected_history: bool,
    children: Vec<(String, u64, NativePage)>,
    empty: Vec<String>,
    empty_used: usize,
    active_children: Slots,
    used: usize,
    revisions: HostedRevisions,
    pub(super) presenter: Presenter,
    pending: Option<Scene>,
    last: Option<(Surface, Revision)>,
    ready: Option<Revision>,
    runs: (Option<Revision>, Runs),
    others: Vec<(Presenter, Option<(Surface, Revision)>)>,
}

#[derive(Clone, Copy, Default)]
pub(crate) struct Split {
    pub part: usize,
    pub holds: u32,
}

impl Split {
    fn holds(self, part: usize) -> bool {
        self.holds >> part & 1 != 0
    }

    fn hides(self) -> planes::Hidden {
        let content = usize::from(self.holds(1));
        (0..planes::Hidden::BITS as usize).fold(0, |hides, plane| {
            let part = match plane {
                planes::BELOW => 0,
                planes::CONTENT => content,
                _ if self.holds(plane) => plane,
                _ => content,
            };
            hides | planes::Hidden::from(part != self.part) << plane
        })
    }
}

#[derive(Default)]
pub(crate) struct DesktopPages {
    detached_text: desktop_text::PictureTexts,
    shielded: bool,
    failures: std::collections::HashMap<u64, (Option<Change>, Error, u32)>,
    rejected: Option<(u64, Revision)>,
    attempts: usize,
    placed: usize,
    refill: Option<(u64, Surface, Placing)>,
    asked: DesktopPage,
    words: usize,
    time: f64,
    attached: std::collections::HashSet<u64>,
    clips: Vec<RoundedRect>,
    split: Split,
    pages: Vec<(u64, bool, DesktopPage)>,
    last: Option<usize>,
}

impl DesktopPages {
    pub(crate) fn confirm_shield(&mut self, shielded: bool) {
        if self.shielded != shielded {
            self.forget_protected();
            self.shielded = shielded;
        }
    }

    pub(crate) fn forget_protected(&mut self) -> bool {
        let count = self.pages.len();
        (self.shielded, self.last) = (false, None);
        self.pages.retain(|(_, _, page)| {
            page.root.unprotected.is_some() && page.children.iter().all(|child| child.2.unprotected.is_some())
        });
        self.pages.len() != count
    }

    #[cfg(test)]
    pub(crate) fn keeps_filtered(&self) -> bool {
        self.pages.iter().any(|(_, _, page)| page.root.public.is_some() || page.children.iter().any(|child| child.2.public.is_some()))
    }

    #[cfg(test)]
    pub(crate) fn keeps_guarded(&self) -> bool {
        self.pages.iter().any(|(_, _, page)| page.root.guarded || page.children.iter().any(|child| child.2.guarded))
    }

    pub(crate) fn failed(&mut self, handle: u64, error: Error) {
        let stamp = loom_bridge::with_page_snapshot(handle, |s| (Revision::from(&s), Change::from(&s)));
        self.rejected = stamp.filter(|_| error == Error::Surface).map(|(stamp, _)| (handle, stamp));
        let change = stamp.map(|(_, change)| change);
        if let Some((last, reason, count)) = self.failures.get_mut(&handle)
            && *last == change && *reason == error {
            *count = count.saturating_add(1);
            return;
        }
        if self.failures.len() >= 64 { self.failures.retain(|id, _| loom_bridge::is_kept(*id)); }
        if self.failures.len() < 64 { self.failures.insert(handle, (change, error, 1)); }
        let revision = stamp.map_or(0, |(s, _)| s.display);
        let recovery = if self.rejected.is_some() { "retain matching public frame or omit" } else { "omit" };
        log_page_failure(&format!("{handle}@{revision}"), &format!("present surface: {}, {recovery}", super::failure_reason(error)));
    }

    fn begin_requests(&mut self) {
        self.refill = None;
        for (_, _, child) in &mut self.asked.children[..self.asked.used] {
            child.attached.clear();
            child.presentation = None;
            child.projections.clear();
        }
        self.asked.begin();
        self.asked.blinks.clear();
        self.asked.dust.clear();
        self.words = 0;
        self.attached.clear();
    }

    pub(crate) fn can_play_image(&self, id: u32) -> bool {
        self.last().is_some_and(|page| page.is_open() && !page.presenter.grouped_images.contains(&id))
    }

    pub(crate) fn frame(&mut self) {
        self.detached_text.retire();
        self.attempts = 0;
        self.placed = 0;
        self.rejected = None;
        self.begin_requests();
        self.pages.retain_mut(|page| {
            page.2.pending = None;
            std::mem::take(&mut page.1)
        });
        self.last = None;
    }

    pub(crate) fn begin(&mut self) {
        self.begin_at(crate::desktop::window::staged_at());
    }

    pub(crate) fn begin_at(&mut self, time: f64) {
        self.time = time;
        self.begin_requests();
        self.clips.clear();
        self.split = Split::default();
    }

    pub(crate) fn split(&mut self, split: Split) {
        self.split = split;
    }

    pub(crate) fn image_clips(&self) -> Vec<RoundedRect> {
        self.clips.clone()
    }

    pub(crate) fn clip(&mut self, clip: RoundedRect) -> bool {
        let fits = self.clips.len() < super::MAX_GROUP_DEPTH && clip.rect.positive();
        if fits {
            self.clips.push(clip);
        }
        fits
    }

    #[cfg(feature = "capture")]
    pub(crate) fn dust_count(&self, handle: u64) -> Option<(usize, Option<f64>)> {
        let (_, _, page) = self.pages.iter().find(|(id, _, _)| *id == handle)?;
        if page.is_guarded() || page.root.public.is_some() { return None; }
        loom_bridge::with_page_snapshot(handle, |snapshot| {
            let protection = protection::inspect(&snapshot, true).ok()?;
            (!protection.guarded && protection.public.is_none() && page.root.resources.text.revision()? == (&snapshot).into()).then(|| (page.dust_count, page.presenter.scene.as_ref().and_then(Scene::dust_tick)))
        })?
    }

    pub(crate) fn blink(&mut self, name: &str, color: u32, first: f64, interval: f64) {
        let elapsed = self.time - first;
        if !name.is_empty() && name.len() <= 256 && self.asked.blinks.len() < 1024
            && interval > 0. && interval.is_finite() && (elapsed / interval).is_finite()
        {
            self.asked.blinks.insert(name.to_owned(), loom_render::runtime::HostedBlink { color, elapsed, interval });
        }
    }

    pub(crate) fn dust(&mut self, name: &str, size: [f64; 2], color: u32, time: f64, frozen: bool, word: loom_render::word_dust::HostedWord) -> bool {
        if name.is_empty() || name.len() > 256 || self.words >= 16_384 || !time.is_finite()
            || !size.into_iter().all(|v| v.is_finite() && v > 0.)
            || !word.rect.into_iter().all(f64::is_finite) || !(word.births > 0. && word.births <= 6001.)
            || word.from.is_nan() || word.until.is_nan() || time - 1. >= word.until
        {
            return false;
        }
        self.words += 1;
        let layers = &mut self.asked.dust;
        if !layers.contains_key(name) {
            layers.insert(name.to_owned(), loom_render::word_dust::HostedDust { size, color, time, frozen, words: Vec::new() });
        }
        layers.get_mut(name).unwrap().words.push(word);
        true
    }

    pub(crate) fn child(&mut self, name: &str, handle: u64, background: u32, media_only: bool) -> bool {
        self.asked.child(name, handle, background, media_only)
    }

    pub(crate) fn presented_scene(&mut self, name: &str, handle: u64, root: u64, origin: [f64; 2], at: [f64; 2], foreground: bool) {
        let part = Presentation { root, origin, isolated: true };
        if handle == 0 || !origin.into_iter().all(f64::is_finite) { return; }
        let prior = self.asked.children[..self.asked.used].iter().position(|child| child.1 == handle);
        if loom_bridge::with_page_snapshot(handle, |s| part.element(&s)).flatten().is_none() { return; }
        if let Some(i) = prior {
            let (key, _, page) = &mut self.asked.children[i];
            if !page.media_only {
                let origin = if page.presentation.is_some() { origin } else { [origin[0] - at[0], origin[1] - at[1]] };
                if page.projections.len() < 29 && !name.is_empty() && name.len() <= 4096 && origin.into_iter().all(f64::is_finite) {
                    let index = page.projections.partition_point(|p| p.name.as_str() < name);
                    page.projections.insert(index, Projection { name: name.to_owned(), root, origin, foreground });
                }
                return;
            }
            if child_key(key, 0).1 != name { return; }
        }
        if foreground { return; }
        let index = match prior {
            Some(i) => i,
            None if self.asked.child(name, handle, 0, false) => self.asked.used - 1,
            None => return,
        };
        let child = &mut self.asked.children[index].2;
        child.presentation = Some(part);
        child.media_only = false;
    }

    pub(crate) fn ready(&mut self, occurrence: u64) {
        self.attached.insert(occurrence);
    }

    pub(crate) fn child_ready(&mut self, owner: u64, occurrence: u64) {
        if owner == 0 { return self.ready(occurrence); }
        if let Some((_, _, page)) = self.asked.children[..self.asked.used].iter_mut().find(|child| child.1 == owner) {
            page.attached.insert(occurrence);
        }
    }

    pub(crate) fn open_edit_menu(&mut self, handle: u64, click: Point, offer: EditOffer) -> Result<(), Error> {
        let root = &mut self.page(handle)?.root;
        loom_bridge::with_page(handle, |page| root.open_edit_menu(page, click, offer)).ok_or(Error::Index)?
    }

    fn page(&mut self, handle: u64) -> Result<&mut DesktopPage, Error> {
        self.last = None;
        let index = match self.pages.iter().position(|p| p.0 == handle) {
            Some(index) => index,
            None => {
                if self.pages.len() >= 64 {
                    self.pages.retain(|page| loom_bridge::is_kept(page.0));
                    if self.pages.len() >= 64 { return Err(Error::Limit); }
                }
                self.pages.push((handle, false, DesktopPage::default()));
                self.pages.len() - 1
            }
        };
        self.last = Some(index);
        let (_, used, page) = &mut self.pages[index];
        *used = true;
        if self.split.part > 0 {
            return Ok(page);
        }
        page.begin();
        if page.dust != self.asked.dust || page.blinks != self.asked.blinks {
            std::mem::swap(&mut page.blinks, &mut self.asked.blinks);
            std::mem::swap(&mut page.dust, &mut self.asked.dust);
            page.invalidate_slots();
        }
        let asked = &self.asked;
        page.root.shielded = self.shielded;
        let mut changed = page.root.set_attached(&self.attached);
        for (name, handle, offered) in &asked.children[..asked.used] {
            if !page.child(name, *handle, offered.background, offered.media_only) { return Err(Error::Resource); }
            let child = &mut page.children[page.used - 1].2;
            if child.presentation != offered.presentation {
                *child = NativePage {
                    presentation: offered.presentation,
                    background: offered.background,
                    media_only: offered.media_only,
                    redacting: child.redacting,
                    ..NativePage::default()
                };
                changed = true;
            }
            if child.projections != offered.projections {
                child.projections.clone_from(&offered.projections);
                changed = true;
            }
            child.shielded = self.shielded;
            changed |= child.set_attached(&offered.attached);
        }
        for name in &asked.empty[..asked.empty_used] {
            if !page.child(name, 0, 0, false) { return Err(Error::Resource); }
        }
        if changed { page.invalidate_slots(); }
        page.root.tokens.time = self.time;
        page.root.pictures.time = self.time;
        for (_, _, child) in &mut page.children {
            child.tokens.time = self.time;
            child.pictures.time = self.time;
        }
        Ok(page)
    }

    pub(crate) fn draw(&mut self, handle: u64, surface: Surface) -> Result<(), Error> {
        self.attempts += 1;
        surface.validate()?;
        let page = self.page(handle)?;
        page.draw(handle, surface)?;
        if !page.is_guarded() && page.root.public.is_none()
            && let Some(host) = self.pages.iter().position(|(_, _, page)| {
                !page.is_guarded() && page.root.public.is_none() && page.children.iter().enumerate().any(|(i, child)| {
                    child.1 == handle && page.active_children.has(i) && child.2.public.is_none()
                })
            })
        {
            let source = self.last.ok_or(Error::Index)?;
            let exits = std::mem::take(&mut self.pages[source].2.presenter.exits);
            self.pages[host].2.presenter.exits.include(exits);
        }
        self.failures.remove(&handle);
        Ok(())
    }

    pub(crate) fn step_scene(&mut self, handle: u64, index: usize, time: f64) -> Option<(u32, f64)> {
        let page = &mut self.pages.iter_mut().find(|(id, seen, _)| *id == handle && *seen)?.2;
        if !page.is_open() { return None; }
        loom_bridge::with_page_snapshot(handle, |s| {
            if page.root.resources.text.revision()? != (&s).into() { return None; }
            let protection = protection::inspect(&s, true).ok()?;
            if protection.guarded && !page.root.shielded || protection.public.is_some() { return None; }
            page.last = None;
            page.root.scenes.step(&s, index, time)
        })?
    }

    pub(crate) fn place(&mut self, handle: u64, surface: Surface, placing: Placing) -> Result<bool, Error> {
        self.attempts += 1;
        surface.validate()?;
        let clips = std::mem::take(&mut self.clips);
        let split = self.split;
        let time = self.time;
        let before = super::stage(|stage| stage.frame.items.len());
        let shown = self.page(handle).and_then(|page| {
            if split.part > 1 && !page.runs.1.has(split.part) {
                return Ok(false);
            }
            page.turn(split.part);
            let seen = page.place(handle, surface, placing, &clips, split);
            if matches!(seen, Ok(true)) {
                // A held page can be placed again without rebuilding its scene.
                for frames in &page.presenter.effect_frames { frames.presented(); }
                if let Some(scene) = &page.presenter.scene { crate::desktop::media::keep(scene); }
            }
            page.turn(split.part);
            let seen = seen?;
            if seen && page.pending.is_none() {
                if page.is_open() && !page.root.scenes.frames.images().is_empty() {
                    loom_bridge::with_page_snapshot(handle, |snapshot| {
                        page.root.scenes.parts(&snapshot, |index, id, wait| {
                            super::stage(|stage| stage.put_scene(before, handle, index, id, time, wait));
                        });
                    });
                }
                if page.is_open() && split.holds == 0 && split.part == 0 {
                    let grouped = &page.presenter.grouped_images;
                    let is_staged = |id| grouped.contains(&id) || super::stage(|stage| stage.holds_picture(before, id));
                    let mut play = |id, cycle, wait| !grouped.contains(&id) && super::stage(|stage| stage.put_loop(before, id, cycle, wait));
                    page.root.players.retain_loops(is_staged, &mut play);
                    for (i, (_, _, child)) in page.children.iter_mut().enumerate() {
                        if page.active_children.has(i) { child.players.retain_loops(is_staged, &mut play); }
                    }
                }
                page.presented(handle);
                super::stage(|stage| {
                    let origin = gpui::point(gpui::px(placing.x), gpui::px(placing.y));
                    let bounds = super::rect(placing.x, placing.y, surface.width * placing.zoom, surface.height * placing.zoom);
                    let Some(outer) = stage.clips.last() else { return };
                    let mut children: Vec<_> = page.children.iter().enumerate().filter_map(|(i, (key, child, native))| {
                        if native.media_only || !page.active_children.has(i) { return None; }
                        let (parent, name) = child_key(key, handle);
                        Some((parent, name.to_owned(), *child, 0))
                    }).collect();
                    for (child, part, name) in page.empty.iter().filter_map(|key| raised_key(key)) {
                        if children.iter().any(|c| c.2 == child) {
                            children.push((handle, name.to_owned(), child, part as u32));
                        }
                    }
                    stage.frame.pages.push(super::super::WindowPage {
                        handle, end: stage.frame.items.len(), clip: bounds.intersect(outer), origin, zoom: placing.zoom, children,
                    });
                });
            }
            Ok(seen)
        });
        self.clips = clips;
        if shown.is_ok() { self.failures.remove(&handle); }
        if matches!(shown, Ok(true)) && self.attempts == 1 && before == 0 && self.clips.is_empty()
            && placing.x == 0. && placing.y == 0. && placing.zoom == 1. && placing.opacity == 1. {
            self.placed = super::stage(|stage| stage.frame.items.len());
            if split.part == 0 && split.holds == 0 {
                self.refill = Some((handle, surface, placing));
            }
        }
        shown
    }

    pub(crate) fn step_dust(&mut self, sample: super::super::part::DustPage, elapsed: f64) -> Option<f64> {
        let super::super::part::DustPage { handle, hides, surface, by, opacity, .. } = sample;
        let (_, _, page) = self.pages.iter_mut().find(|(id, seen, _)| *id == handle && *seen)?;
        let current = |id, root: &NativePage| {
            loom_bridge::with_presented_page(id, |snapshot| {
                root.resources.text.revision() == Some((&snapshot).into())
            }) == Some(true)
        };
        if !current(handle, &page.root) || page.children[..page.used].iter().enumerate().any(|(i, (_, child, native))| {
            page.active_children.has(i) && !native.media_only && !current(*child, native)
        }) { return None; }
        if !page.dust_sample.as_ref().is_some_and(|frame| frame.elapsed == elapsed && frame.hides == hides) {
            let part = if page.presenter.hides == hides { 0 } else {
                page.others.iter().position(|(presenter, _)| presenter.hides == hides)? + 1
            };
            page.turn(part);
            for dust in page.dust.values_mut().filter(|dust| !dust.frozen) { dust.time += elapsed; }
            page.slot_changes = page.slot_changes.wrapping_add(1);
            page.last = None;
            let result = page.draw(handle, surface);
            for dust in page.dust.values_mut().filter(|dust| !dust.frozen) { dust.time -= elapsed; }
            page.last = None;
            page.turn(part);
            result.ok()?;
            let scene = page.take()?;
            page.dust_sample = Some(DustSample { elapsed, hides, ranges: scene.dust_ranges(), scene });
        }
        let frame = page.dust_sample.as_ref()?;
        if frame.ranges.len() != sample.parts + 1 { return None; }
        let range = frame.ranges.get(sample.index)?.clone();
        let (x, y) = (f32::from(by.x), f32::from(by.y));
        let bounds = super::rect(x, y, surface.width, surface.height);
        page.put_sample(&frame.scene, bounds, Placing { x, y, zoom: 1., opacity, is_flat: true, background: 0 }, Some(range)).ok()?;
        Some(page.dust_wait)
    }

    pub(crate) fn shows_picture(&self, id: u32) -> bool {
        self.pages.iter().any(|(_, _, page)| {
            page.root.pictures.shows(id) || page.children.iter().any(|child| child.2.pictures.shows(id))
        })
    }

    pub(crate) fn public_picture(&self, handle: u64, element: u64, surface: Surface, placing: Placing, isolated: bool) -> Result<bool, Error> {
        surface.validate()?;
        if !super::stage(|stage| stage.layers.takes_picture(element != 0)) { return Err(Error::Resource); }
        let mut picture = DesktopPage::default();
        picture.root.redacting = true;
        picture.root.presentation = (element != 0).then_some(Presentation { root: element, origin: [0.; 2], isolated });
        let own = if element != 0 && isolated {
            let id = loom_render::runtime::InstanceId(element);
            loom_bridge::with_page_snapshot(handle, |s| s.layout.shown_opacity(id, crate::desktop::window::staged_at())).ok_or(Error::Resource)?
        } else { None };
        let placing = Placing { opacity: own.unwrap_or(1.), ..placing };
        let Some((source, root, top)) = self.pages.iter().find_map(|(id, _, page)| {
            if *id == handle { return Some((page, &page.root, true)); }
            page.children[..page.used].iter().enumerate().find_map(|(i, (_, id, native))| {
                (*id == handle && page.active_children.has(i)).then_some((page, native, false))
            })
        }) else {
            if self.pages.iter().any(|(_, _, page)| page.children.iter().any(|child| child.1 == handle)) {
                return Err(Error::Resource);
            }
            picture.root.detached = Some(f64::from(surface.scale));
            picture.root.host_images = self.detached_text.take(handle);
            let result = picture.place(handle, surface, placing, &[], Split::default());
            let refused = element != 0 && matches!(result, Err(Error::Resource)) && picture.root.resources.text.revision().is_none();
            if (matches!(result, Ok(true)) || refused) && picture.root.public.is_none() && !picture.root.guarded {
                self.detached_text.keep(handle, picture.root.host_images);
            }
            return result;
        };
        let confirmed = |id, page: &NativePage| {
            loom_bridge::with_presented_page(id, |snapshot| {
                (page.resources.text.revision() == Some((&snapshot).into()))
                    .then(|| snapshot.display.drawing().is_some_and(|d| d.exits.is_leaving()))
            }).flatten()
        };
        if root.presentation.is_some() { return Err(Error::Resource); }
        let leaving = if element == 0 { confirmed(handle, root).ok_or(Error::Resource)? } else { false };
        picture.root.scenes.frames.models.clone_from(&root.scenes.frames.models);
        picture.root.pictures.borrow_hosted(&root.pictures);
        if leaving && top && !source.protected_history
            && source.children.is_empty() && !source.presenter.reads_below && source.presenter.hides == 0
            && source.last.is_some_and(|(size, _)| size.width == surface.width && size.height == surface.height && size.scale == surface.scale)
            && let Some(scene) = &source.presenter.scene
        {
            let bounds = super::rect(placing.x, placing.y, surface.width, surface.height);
            return picture.put(&scene.now(), bounds, placing);
        }
        if top && !source.dust.is_empty() {
            let elapsed = crate::desktop::window::shown_elapsed();
            for (name, dust) in &source.dust {
                if source.blinks.contains_key(name) { continue; }
                let mut still = dust.clone();
                if !still.frozen {
                    still.time += elapsed;
                    still.frozen = true;
                }
                picture.dust.insert(name.clone(), still);
            }
        }
        let mut included = vec![handle];
        let mut slots = Slots::default();
        for (i, (name, id, _)) in source.children[..source.used].iter().enumerate().rev() {
            if !source.active_children.has(i) || *id == handle { continue; }
            if !included.contains(&child_key(name, if top { handle } else { 0 }).0) { continue; }
            slots.insert(i);
            included.push(*id);
        }
        for (i, (name, id, child)) in source.children[..source.used].iter().enumerate() {
            if !slots.has(i) { continue; }
            if element == 0 && confirmed(*id, child).is_none() || !picture.child(name, *id, child.background, child.media_only) { return Err(Error::Resource); }
            let preview = &mut picture.children[picture.used - 1].2;
            preview.redacting = true;
            preview.pictures.borrow_hosted(&child.pictures);
            preview.scenes.frames.models.clone_from(&child.scenes.frames.models);
            preview.presentation = child.presentation;
            preview.projections.clone_from(&child.projections);
        }
        for name in &source.empty[..source.empty_used] {
            if let Some((id, _)) = name.strip_prefix('\u{1e}').and_then(|key| key.split_once(':')) {
                let owner = id.parse::<u64>().map_err(|_| Error::Resource)?;
                if owner == handle || !included.contains(&owner) { continue; }
            }
            if !picture.child(name, 0, 0, false) { return Err(Error::Resource); }
        }
        picture.place(handle, surface, placing, &[], Split::default())
    }

    pub(crate) fn wait(&self, handle: u64, time: f64) -> f64 {
        self.last().map_or(f64::INFINITY, |page| page.wait(handle, time))
    }

    pub(crate) fn kept_picture(&self, handle: u64, index: usize) -> Option<(usize, usize, [u32; 3])> {
        let (id, seen, page) = self.pages.get(self.last?)?;
        if !cfg!(feature = "capture") || !seen || *id != handle || page.is_guarded() || page.root.public.is_some() { return None; }
        loom_bridge::with_page_snapshot(handle, |snapshot| {
            let protected = protection::inspect(&snapshot, true).ok()?;
            if protected.guarded || protected.public.is_some() { return None; }
            Some(page.presenter.rows[0].kept(index))
        })?
    }

    fn last(&self) -> Option<&DesktopPage> {
        self.last.map(|index| &self.pages[index].2)
    }

    pub(crate) fn plays(&self) -> bool {
        self.last().is_some_and(DesktopPage::plays)
    }

    pub(crate) fn holds(&self) -> bool {
        self.last().is_some_and(DesktopPage::holds)
    }

    pub(crate) fn release(&self) -> Option<f64> {
        self.last().and_then(DesktopPage::release)
    }

    pub(crate) fn next_frame(&self) -> Option<f64> {
        self.last().and_then(DesktopPage::next_frame)
    }

    #[cfg(feature = "capture")]
    pub(crate) fn scene_frame(&self, handle: u64, index: usize, pixels: &mut [u8]) -> Option<[usize; 4]> {
        let (page, native) = self.pages.iter().find_map(|(id, _, page)| {
            if *id == handle { return Some((page, &page.root)); }
            page.children.iter().enumerate().find_map(|(i, (_, child, native))| {
                (*child == handle && page.active_children.has(i)).then_some((page, native))
            })
        })?;
        if (!pixels.is_empty() && page.pending.is_some()) || page.is_guarded() || page.root.public.is_some() || native.public.is_some() {
            return None;
        }
        let frames = &native.scenes.frames;
        loom_bridge::with_page_snapshot(handle, |snapshot| {
            let protection = protection::inspect(&snapshot, true).ok()?;
            if protection.guarded || protection.public.is_some() || native.resources.text.revision()? != (&snapshot).into() {
                return None;
            }
            let mut count = 0;
            let mut size = [0, 0];
            for image in frames.images() {
                if snapshot.session.instances().get(image.instance as usize)?.kind != loom_render::Kind::Scene3D as u8 { continue; }
                if count == index {
                    size = [image.width, image.height];
                    if !pixels.is_empty() {
                        if pixels.len() != image.pixels.len() { return None; }
                        pixels.copy_from_slice(&image.pixels);
                    }
                }
                count += 1;
            }
            Some([count, frames.raster_bytes(), size[0], size[1]])
        })?
    }

    pub(crate) fn token(&self, handle: u64, index: usize) -> Option<(u32, loom_render::token_field::PresentedChip, f64)> {
        let page = &self.pages.iter().find(|p| p.0 == handle)?.2;
        let (instance, chip) = page.root.resources.token_fields.iter()
            .flat_map(|(instance, layer)| layer.presented().map(|chip| (*instance, chip)))
            .nth(index)?;
        Some((instance, chip, page.token_wake().unwrap_or(f64::INFINITY)))
    }

    pub(crate) fn take_media_events(&mut self, handle: u64) -> Vec<(u64, u32, loom_render::motion::MediaEvent)> {
        let Some((_, _, page)) = self.pages.iter_mut().find(|p| p.0 == handle) else { return Vec::new() };
        let children = page.children.iter_mut().map(|(_, id, child)| (*id, &mut child.players));
        std::iter::once((handle, &mut page.root.players)).chain(children)
            .flat_map(|(id, players)| std::iter::from_fn(move || players.take_event()).map(move |(instance, event)| (id, instance, event)))
            .collect()
    }

    pub(crate) fn is_guarded(&self) -> bool {
        self.last().is_some_and(DesktopPage::is_guarded)
    }

    pub(crate) fn cancel_refill(&mut self) {
        self.refill = None;
    }

    pub(crate) fn refill(&mut self, surface: Surface, time: f64) -> Option<(u64, Placing)> {
        let (handle, prior, placing) = self.refill.take()?;
        let page = self.last()?;
        let bound = |owner, name: &str| page.children.iter().find_map(|(key, id, child)| {
            (!child.media_only && child_key(key, handle) == (owner, name)).then_some(*id)
        });
        if surface != prior || !page.is_open() || page.ready.is_none()
            || !page.dust.is_empty() || !page.blinks.is_empty() || !self.asked.dust.is_empty() || !self.asked.blinks.is_empty() {
            return None;
        }
        let asks = page.root.new_slots(handle, |name| bound(handle, name))?;
        let of_children = page.children.iter().map(|(_, id, child)| child.new_slots(*id, |name| bound(*id, name))).collect::<Option<Vec<_>>>()?;
        let page = &mut self.pages.get_mut(self.last?)?.2;
        let claims = |native: &mut NativePage, id, asks: &[crate::desktop::media::named_pictures::Asked]| {
            let _images = crate::desktop::media::named_pictures::ChildImages::enter(id);
            asks.iter().all(|ask| native.pictures.claims_slot(ask))
        };
        if !claims(&mut page.root, 0, &asks) || !page.children.iter_mut().zip(&of_children).all(|((_, id, child), asks)| claims(child, *id, asks)) {
            return None;
        }
        self.attempts = 0;
        self.placed = 0;
        self.time = time;
        Some((handle, placing))
    }

    pub(crate) fn finish_frame(
        &mut self,
        stage: Scene,
        prior: impl FnOnce((u64, Revision)) -> Option<Scene>,
    ) -> (Scene, Option<(u64, Revision)>) {
        if self.attempts != 1 || self.placed == 0 || self.placed != stage.len() as usize {
            self.refill = None;
        }
        let accepted = self.last.and_then(|index| {
            let (handle, _, page) = self.pages.get(index)?;
            let stamp = page.ready?;
            (self.attempts == 1 && self.rejected.is_none() && page.root.unprotected.is_some()
                && !page.is_guarded() && page.dust.is_empty() && page.used == 0).then_some((*handle, stamp))
        });
        if let Some(scene) = self.take() {
            let key = accepted.filter(|_| scene.len() != 0);
            return (scene, key);
        }
        if self.attempts == 1 && stage.len() == 0 && let Some(key) = self.rejected.take()
            && let Some(scene) = prior(key) {
            return (scene, Some(key));
        }
        let stage_len = stage.len() as usize;
        (stage, accepted.filter(|_| self.placed > 0 && self.placed == stage_len))
    }

    pub(crate) fn take(&mut self) -> Option<Scene> {
        self.pages.iter_mut().find_map(|(handle, _, page)| {
            let scene = page.take()?;
            page.presented(*handle);
            Some(scene)
        })
    }
}

impl DesktopPage {
    fn invalidate_slots(&mut self) {
        self.root.scenes.invalidate_textures();
        self.slot_changes = self.slot_changes.wrapping_add(1);
        self.ready = None;
        self.last = None;
    }

    fn presented(&self, handle: u64) {
        let mark = |page: &NativePage, id| {
            if let Some(rev) = page.resources.text.revision() {
                loom_bridge::page_presented(id, rev.display);
            }
        };
        mark(&self.root, handle);
        for (index, (_, id, page)) in self.children.iter().enumerate() {
            if !page.media_only && self.active_children.has(index) { mark(page, *id); }
        }
    }

    pub(crate) fn begin(&mut self) {
        self.pending = None;
        self.dust_sample = None;
        self.used = 0;
        self.empty_used = 0;
    }
    pub(crate) fn child(&mut self, name: &str, handle: u64, background: u32, media_only: bool) -> bool {
        if name.is_empty()
            || name.len() > 4096
            || if handle == 0 { self.empty_used } else { self.used } >= Slots::LIMIT
            || self.empty[..self.empty_used]
                .iter()
                .any(|slot| slot == name)
            || self.children[..self.used]
                .iter()
                .any(|c| c.0 == name || c.1 == handle)
        {
            return false;
        }
        if handle == 0 {
            if self.empty_used == self.empty.len() {
                self.empty.push(name.to_owned());
                self.invalidate_slots();
            } else if self.empty[self.empty_used] != name {
                self.empty[self.empty_used] = name.to_owned();
                self.invalidate_slots();
            }
            self.empty_used += 1;
            return true;
        }
        if self.used == self.children.len() {
            self.last = None;
            self.children
                .push((name.to_owned(), handle, NativePage::default()));
        } else if self.children[self.used].0 != name || self.children[self.used].1 != handle {
            self.invalidate_slots();
            self.children[self.used] = (name.to_owned(), handle, NativePage::default());
        }
        let child = &mut self.children[self.used].2;
        if child.background != background || child.media_only != media_only {
            child.media_only = media_only;
            child.background = background;
            child.background_changes = child.background_changes.wrapping_add(1);
            self.last = None;
        }
        self.used += 1;
        true
    }

    fn inner_tip(&self, handle: u64, root: &Snapshot<'_, '_>) -> Option<(String, LiveTooltip<'static>)> {
        if self.root.public.is_some() { return None; }
        self.children.iter().enumerate().rev().find_map(|(mut index, (name, id, page))| {
            if page.media_only || page.redacting || page.presentation.is_some() { return None; }
            let (text, mut tip) = loom_bridge::with_page_snapshot(*id, |s| {
                let s = protection::snapshot(&s, tip_filter(page, &s)?);
                let tip = LiveTooltip::from_snapshot(&s)?;
                Some((tip.text.to_owned(), LiveTooltip { text: "", ..tip }))
            })??;
            let mut key = child_key(name, handle);
            loop {
                let corner = if key.0 == handle {
                    slot_corner(root, key.1, &self.root.attached)?
                } else {
                    let (above, (_, parent, holder)) = self.children.iter().enumerate().skip(index + 1).find(|(_, child)| child.1 == key.0)?;
                    index = above;
                    loom_bridge::with_page_snapshot(*parent, |s| {
                        slot_corner(&protection::snapshot(&s, tip_filter(holder, &s)?), key.1, &holder.attached)
                    })??
                };
                tip.at = Point { x: tip.at.x + corner.x, y: tip.at.y + corner.y };
                if key.0 == handle { break; }
                key = child_key(&self.children[index].0, handle);
            }
            tip.viewport = root.viewport;
            Some((text, tip))
        })
    }

    pub(crate) fn draw(&mut self, handle: u64, surface: Surface) -> Result<(), Error> {
        if self.empty.len() != self.empty_used {
            self.invalidate_slots();
            self.empty.truncate(self.empty_used);
        }
        if self.children.len() != self.used {
            self.last = None;
            self.children.truncate(self.used);
        }
        for (_, child, page) in &mut self.children {
            let _child = crate::desktop::media::named_pictures::ChildImages::enter(*child);
            if page.asks_again() {
                self.last = None;
            }
        }
        self.pending = None;
        let options = crate::desktop::media::frame_pictures::options(handle);
        self.root.players.options = options;
        for (_, _, page) in &mut self.children {
            page.players.options = options;
        }
        let redacting = self.root.redacting;
        if !redacting {
            for page in std::iter::once(handle).chain(self.children.iter().map(|child| child.1)) {
                loom_bridge::page_shown(page, crate::desktop::window::staged_at());
            }
        }
        let detached = self.root.detached;
        let draw = |snapshot: Snapshot<'_, 'static>| {
            let current;
            let snapshot = if redacting && detached.is_none() && snapshot.display.needs_picture(snapshot.layout) {
                current = loom_render::runtime::Display::picture(&snapshot).ok_or(Error::Resource)?;
                Snapshot { display: &current, ..snapshot }
            } else {
                snapshot
            };
            let active = window_active(&snapshot, false);
            let display;
            let snapshot = match self.root.presentation {
                Some(part) => {
                    let id = loom_render::runtime::InstanceId(part.root);
                    let at = snapshot.layout.mounted_instance(id).ok_or(Error::Resource)? as usize;
                    if !snapshot.allows_picture(Some(at), true) { return Err(Error::Resource); }
                    let element = snapshot.layout.element(at).ok_or(Error::Resource)?;
                    display = part.display(&snapshot, element).ok_or(Error::Resource)?;
                    protection::snapshot(&snapshot, Some(&display))
                }
                None => snapshot,
            };
            let stamp = (surface, Revision::from(&snapshot));
            let hides = self.presenter.hides;
            if hides >> planes::BELOW & 1 == 0 && self.root.asks_at(stamp.1) {
                self.last = None;
            }
            let mut tipped = false;
            if self.last == Some(stamp)
                && self.root.edit_menus.is_current(&snapshot)
                && !self.root.scenes.refining()
                && !self.root.scenes.assets_changed()
                && !self.root.tokens.moving
                && self.root.players.waits(active)
                && self.children.iter().enumerate().all(|(i, (_, id, page))| {
                    !self.active_children.has(i)
                        || loom_bridge::with_page_snapshot(*id, |s| {
                            tipped |= s.tooltip.is_some();
                            page.current(&s, window_active(&s, false))
                        }) == Some(true)
                })
                && {
                    let inner = (tipped && snapshot.tooltip.is_none()).then(|| self.inner_tip(handle, &snapshot)).flatten();
                    let inner = inner.as_ref().map(|(text, tip)| LiveTooltip { text, ..*tip });
                    self.root.tooltip.matches(LiveTooltip::from_snapshot(&snapshot).or(inner))
                }
            {
                self.pending = self.presenter.scene.as_ref().map(Scene::now);
                return Ok(());
            }
            self.last = None;
            let keys: Vec<_> = self.children.iter().map(|(name, _, _)| child_key(name, handle)).collect();
            let mut split = vec![0_u32; self.children.len()];
            let mut raised = Vec::new();
            for name in self.empty.iter().filter(|key| key.starts_with('\u{1e}')) {
                let (id, part, source) = raised_key(name).ok_or(Error::Index)?;
                let index = self.children.iter().position(|c| c.1 == id).ok_or(Error::Index)?;
                if keys[index].0 != handle || self.children[index].2.media_only || source.is_empty() {
                    return Err(Error::Index);
                }
                split[index] |= 1 << part;
                raised.push((source, index, part, [0.; 2]));
            }
            for (index, (_, _, page)) in self.children.iter().enumerate() {
                for (i, part) in page.projections.iter().enumerate() {
                    let slot = 31 - i;
                    if split[index] & (1 << slot) != 0 { return Err(Error::Limit); }
                    split[index] |= 1 << slot;
                    raised.push((&part.name, index, slot, part.origin));
                }
            }
            let mut kept = if self.ready.is_some() { self.active_children } else { Slots::default() };
            let prepare = hides >> planes::BELOW & 1 == 0 || self.ready != Some(stamp.1);
            if prepare {
                self.root.scenes.owner = handle;
                self.root.prepare_page(&snapshot, active, |name| {
                    self.empty.iter().any(|s| s == name)
                        || self.dust.contains_key(name) || self.blinks.contains_key(name) || keys.contains(&(handle, name))
                        || raised.iter().any(|slot| slot.0 == name)
                })?;
                self.protected_history |= self.root.unprotected.is_none() || self.used != 0;
                let inner = snapshot.tooltip.is_none().then(|| self.inner_tip(handle, &snapshot)).flatten();
                self.root.prepare_overlays(&snapshot, inner.as_ref().map(|(text, tip)| LiveTooltip { text, ..*tip }))?;
                self.ready = Some(stamp.1);
                self.others.iter_mut().for_each(|other| other.1 = None);
            }
            let original = snapshot;
            let snapshot = protection::snapshot(&original, self.root.public.as_ref());
            if hides != 0 && self.runs.0 != Some(stamp.1) {
                self.runs.1.read(snapshot.session, snapshot.display.drawing(), snapshot.layout.raised_in_scrolls());
                self.runs.0 = Some(stamp.1);
            }
            let paint = PagePaint::new(snapshot.session);
            let mut slots = Vec::new();
            let mut blinks = Vec::new();
            let mut dust = Vec::new();
            let mut active = Slots::default();
            for entry in paint.presented_media(snapshot.layout, snapshot.display) {
                let (layer, slot) = entry?;
                if self.root.attached.contains(&snapshot.layout.identity(layer.element).0) { continue; }
                if let Some(index) = keys.iter().position(|key| *key == (handle, slot.source.as_ref())) {
                    let page = &self.children[index].2;
                    if !page.media_only { slots.push((layer.instance, index, 0, page.presentation.map_or([0.; 2], |p| p.origin))); }
                    active.insert(index);
                } else if let Some(&(_, index, part, origin)) = raised.iter().find(|s| s.0 == slot.source.as_ref()) {
                    slots.push((layer.instance, index, part, origin));
                    active.insert(index);
                } else if let Some(&blink) = self.blinks.get(slot.source.as_ref()) {
                    blinks.push((layer.instance, blink));
                } else if let Some(layer_dust) = self.dust.get(slot.source.as_ref()) {
                    dust.push((layer.instance, layer_dust));
                } else if layer.opacity > 0.
                    && !slot.source.is_empty()
                    && self
                        .root
                        .slots
                        .binary_search_by_key(&layer.instance, |p| p.0)
                        .is_err()
                    && !self.empty.iter().any(|s| s == slot.source.as_ref())
                {
                    NativePage::omit(&mut self.root.reported, &snapshot, layer.element, "pending hosted slot");
                }
            }
            slots.sort_unstable_by_key(|s| s.0);
            blinks.sort_unstable_by_key(|p| p.0);
            dust.sort_unstable_by_key(|p| p.0);
            let mut needed = active;
            for (index, &(parent, _)) in keys.iter().enumerate().rev() {
                if parent != handle && let Some((owner, _)) = self.children.iter().enumerate().skip(index + 1)
                    .find(|(i, child)| child.1 == parent && needed.has(*i)) {
                    needed.insert(index);
                    kept.remove(owner);
                }
            }
            drop(keys);
            let mut shown = active;
            borrow_children(&mut self.children, &self.empty, &split, needed, &kept, 0, None, &mut |pages| {
                let snapshot = protection::snapshot(&original, self.root.public.as_ref());
                let mut hosts = Vec::with_capacity(slots.len());
                let mut parts = Vec::new();
                let mut guarded = Vec::new();
                let mut stamps = Vec::with_capacity(slots.len());
                for &(instance, index, part, origin) in &slots {
                    let child = pages[pages.partition_point(|page| page.index < index)];
                    let (frame, stamp, mask) = match child.content {
                        Ok(content) => content,
                        Err(error) => {
                            shown.remove(index);
                            NativePage::hide_child(&mut self.root.reported, &snapshot, instance, error);
                            continue;
                        }
                    };
                    if child.holds != 0 && let Some(mut visible) = child.runs.part(Split { part, holds: child.holds }.hides()) {
                        visible.origin = origin;
                        parts.push((instance, visible));
                    }
                    shown.include(mask);
                    if child.guarded { guarded.push(instance); }
                    hosts.push(HostedPage {
                        instance,
                        page: frame,
                    });
                    stamps.push((instance, stamp));
                }
                if prepare {
                    let textures = TextureHosts {
                        pages: &hosts,
                        parts: &parts,
                        pictures: &self.root.slots,
                        samplings: &self.root.slot_samplings,
                        changed: self.revisions.children_changed(&stamps),
                        guarded: &guarded,
                    };
                    self.root.scenes.prepare_hosted(&snapshot, &mut self.root.pictures, &mut self.root.resources, textures)?;
                }
                let generation = self.root.generation().wrapping_add(self.slot_changes);
                let scene = self
                    .root
                    .resources
                    .scene(
                        &snapshot,
                        Prepared {
                            hosted: &hosts,
                            blinks: &blinks,
                            dust: &dust,
                            hosted_parts: &parts,
                            grouped_media: self.root.exits.grouped(),
                            hosted_pictures: &self.root.slots,
                            hosted_samplings: &self.root.slot_samplings,
                            ..Default::default()
                        },
                    )
                    .with_scene_generation(generation)
                    .track_children(&mut self.revisions, &stamps)?;
                self.presenter
                    .update_scene(surface, scene.revision(), scene.frame(), None, self.runs.1.part(hides))?;
                for item in &self.presenter.recovery.omitted {
                    if snapshot.layout.layout.tree.nodes.get(item.element as usize).is_some() {
                        let id = snapshot.layout.identity(item.element).0;
                        self.root.reported.note(id, item.scope, super::failure_reason(item.error), log_page_failure);
                    }
                }
                if !dust.is_empty() && !redacting && let Some(scene) = self.presenter.scene.as_mut() {
                    let moving = dust.iter().filter(|(_, layer)| layer.wait(layer.time).is_finite()).count();
                    scene.retain_dust(handle, hides, surface, moving);
                }
                self.dust_wait = dust.iter().map(|(_, layer)| layer.wait(layer.time)).fold(f64::INFINITY, f64::min);
                self.dust_count = dust.len();
                self.root.reported.finish();
                self.active_children = shown;
                self.last = (shown == needed && !self.presenter.awaits && !self.root.scenes.awaits()).then_some(stamp);
                self.pending = self.presenter.scene.clone();
                Ok(())
            })
        };
        if detached.is_some() {
            loom_bridge::with_detached_page(handle, draw)
        } else if redacting {
            loom_bridge::with_page_snapshot(handle, draw)
        } else {
            loom_bridge::with_painted_page(handle, draw)
        }.ok_or(Error::Resource)?
    }

    fn token_wake(&self) -> Option<f64> {
        (self.root.tokens.moving || self.children.iter().enumerate().any(|(i, (_, _, page))| {
            self.active_children.has(i) && page.tokens.moving
        })).then_some(1. / 60.)
    }

    pub(crate) fn place(
        &mut self,
        handle: u64,
        surface: Surface,
        placing: Placing,
        clips: &[RoundedRect],
        split: Split,
    ) -> Result<bool, Error> {
        if !placing.is_valid() {
            return Err(Error::Geometry);
        }
        if !super::stage(|stage| stage.is_painting || self.root.redacting && stage.layers.takes_picture(self.root.presentation.is_some())) {
            return self.draw(handle, surface).map(|()| true);
        }
        let is_whole = placing.zoom == 1. && clips.is_empty();
        match self.place_as(handle, surface, placing, clips, split, is_whole) {
            Err(Error::Effect) if is_whole && !placing.is_on_grid(surface.scale) => {
                self.place_as(handle, surface, placing, clips, split, false)
            }
            result => result,
        }
    }

    fn place_as(
        &mut self,
        handle: u64,
        surface: Surface,
        placing: Placing,
        clips: &[RoundedRect],
        split: Split,
        is_whole: bool,
    ) -> Result<bool, Error> {
        let (pose, shown, by) = placing.split(surface, is_whole);
        let scale = f64::from(surface.scale);
        let shift = [by.x, by.y].map(|v| (v * surface.scale).round().into());
        let page = Edges::frame(Frame { x: 0., y: 0., width: shown.width.into(), height: shown.height.into() }).device(scale, false);
        let clips = clips.iter().map(|clip| clip.moved_back(shift)).filter(|clip| clip.reaches(page));
        let scene = self.compose(handle, shown, split.hides(), pose, clips.clone())?;
        if placing.zoom != 1. || !placing.is_on_grid(surface.scale) {
            loom_bridge::wake_for_every_frame(handle);
        }
        for part in 1..=if split.part == 0 { split.holds.checked_ilog2().unwrap_or(0) as usize } else { 0 } {
            if !split.holds(part) || part > 1 && !self.runs.1.has(part) {
                self.others.iter_mut().skip(part - 1).take(1).for_each(|other| *other = Default::default());
            } else {
                self.turn(part);
                let composed = self.compose(handle, shown, Split { part, ..split }.hides(), pose, clips.clone());
                self.turn(part);
                composed?;
            }
        }
        if !self.root.redacting && let Some(delay) = self.token_wake() {
            crate::desktop::window::loom_host_wake(delay);
        }
        let bounds = super::rect(placing.x, placing.y, surface.width * placing.zoom, surface.height * placing.zoom);
        if self.presenter.clips.is_empty() || by.background & 255 == 0 {
            return self.put(&scene, bounds, by);
        }
        let before = super::stage(|stage| (stage.is_painting && stage.blend.is_none()).then_some(stage.frame.items.len())).ok_or(Error::Effect)?;
        self.presenter.back(bounds, shift, by.background, by.opacity)?;
        let shown = self.put(&scene, bounds, Placing { background: 0, ..by });
        if shown.is_err() {
            super::stage(|stage| {
                stage.frame.items.truncate(before);
                stage.layers.forget(before);
            });
        }
        shown
    }

    fn turn(&mut self, part: usize) {
        if part > 0 {
            let count = self.others.len().max(part);
            self.others.resize_with(count, Default::default);
            let other = &mut self.others[part - 1];
            std::mem::swap(&mut self.presenter, &mut other.0);
            std::mem::swap(&mut self.last, &mut other.1);
        }
    }

    fn compose(&mut self, handle: u64, surface: Surface, hides: planes::Hidden, pose: super::Pose, clips: impl Iterator<Item = RoundedRect> + Clone) -> Result<Scene, Error> {
        let turns = std::mem::replace(&mut self.presenter.hides, hides) != hides;
        if turns {
            self.presenter.last = None;
        }
        super::stage(|s| {
            if s.navigation.active() {
                self.presenter.last = None;
                if !s.navigation.restore_cuts(self.presenter.page_cuts.as_deref()) {
                    self.last = None;
                }
            }
        });
        if self.presenter.pose(pose, clips) || turns {
            self.last = None;
        }
        self.draw(handle, surface)?;
        let scene = self.take().ok_or(Error::Resource)?;
        if self.presenter.reads_below { Err(Error::Effect) } else { Ok(scene) }
    }

    pub(super) fn put(&self, scene: &Scene, bounds: gpui::Bounds<gpui::Pixels>, placing: Placing) -> Result<bool, Error> {
        self.put_sample(scene, bounds, placing, None)
    }

    fn put_sample(&self, scene: &Scene, bounds: gpui::Bounds<gpui::Pixels>, Placing { x, y, opacity, background, .. }: Placing, range: Option<std::ops::Range<usize>>) -> Result<bool, Error> {
        let stepping = range.is_some();
        let background = super::faded(background, opacity);
        let by = gpui::point(gpui::px(x), gpui::px(y));
        let (zooms, is_seen, wait) = super::stage(|stage| {
            if !(stepping && stage.parts.is_open() || stage.is_painting || self.root.redacting && stage.layers.takes_picture(self.root.presentation.is_some())) || stage.blend.is_some() {
                return Err(Error::Effect);
            }
            let outer = *stage.clips.last().ok_or(Error::Geometry)?;
            let shown = outer.intersect(&bounds);
            let before = stage.frame.items.len();
            let stops = stage.frame.stops.len();
            let scales = stage.text_scales[0].len();
            let specks = scene.frame.as_ref().map_or(0, |f| f.specks);
            let mut zooms = false;
            let packed = scene.frame.as_ref().map_or(0, |frame| frame.packed);
            if before + stage.frame.packed + scene.items().len() + packed + usize::from(background & 255 != 0)
                > super::super::MAX_ITEMS
                || stage.frame.specks + specks > super::super::MAX_ITEMS
            {
                return Err(Error::Limit);
            }
            if background & 255 != 0 {
                stage.frame.items.push(super::Item {
                    clip: shown,
                    shape: super::Shape::Quad(
                        bounds,
                        Default::default(),
                        super::Fill::Solid(super::rgba(background).into()),
                        Default::default(),
                        Default::default(),
                    ),
                    curve: gpui::CornerCurve::Circular,
                });
            }
            for (at, _) in &mut stage.navigation.marks { *at += stage.frame.items.len(); }
            let range = range.unwrap_or(0..scene.items().len());
            let first = scene.arcs().partition_point(|arc| arc.item < range.start);
            let mut arcs = scene.arcs()[first..].iter().peekable();
            for at in range {
                let item = &scene.items()[at];
                let clip = (item.clip + by).intersect(&outer);
                let shape = match &item.shape {
                    super::Shape::Specks(items) => Some(super::Shape::Specks(
                        items
                            .iter()
                            .map(|s| super::LoomSpeck {
                                x: s.x + x,
                                y: s.y + y,
                                ..*s
                            })
                            .collect(),
                    )),
                    super::Shape::Path(path, fill) => match arcs.next_if(|arc| arc.item == at) {
                        Some(arc) => stage.arc_or_clear(arc, path, by),
                        None => stage.placed_path(path, fill, by, scene.stops()),
                    },
                    shape => super::super::replay::set_down(shape, by, &outer, stage.scale, |at, len| {
                        let next = stage.frame.stops.len() as u32;
                        stage.frame.stops.extend_from_slice(
                            &scene.stops()[at as usize..at as usize + len as usize],
                        );
                        next
                    }),
                };
                let Some(mut shape) = shape else {
                    stage.frame.items.truncate(before);
                    stage.frame.stops.truncate(stops);
                    stage.layers.forget(before);
                    stage.text_scales[0].truncate(scales);
                    return Err(Error::Effect);
                };
                if let super::Shape::Text(_, _, _, _, scale, is_zooming, ..) = &mut shape {
                    *is_zooming = stage.zooms(*scale);
                    zooms |= *is_zooming;
                }
                stage.frame.items.push(super::Item {
                    clip,
                    shape,
                    curve: item.curve,
                });
            }
            stage.frame.packed += packed;
            stage.frame.specks += specks;
            stage.frame.placed += scene.items().len() + packed;
            stage.frame.page_text.push(self.presenter.blocks.clone());
            if stepping { return Ok((false, !shown.is_empty(), None)); }
            stage.put_arcs(scene, by);
            stage.put_parts(scene, by, outer, opacity);
            Ok((zooms, !shown.is_empty(), if self.root.redacting { None } else { stage.put_cycles(scene) }))
        })?;
        if let Some(wait) = wait {
            crate::desktop::window::loom_host_wake(wait);
        }
        if zooms && !self.root.redacting {
            crate::desktop::frame_log::source(113);
            super::super::loom_host_redraw();
        }
        Ok(is_seen)
    }

    pub(crate) fn plays(&self) -> bool {
        self.root.plays()
            || self.children.iter().enumerate().any(|(i, (_, _, page))| self.active_children.has(i) && page.plays())
    }

    fn holds(&self) -> bool {
        self.root.holds()
            || self.children.iter().enumerate().any(|(i, (_, _, page))| self.active_children.has(i) && page.holds())
    }

    fn release(&self) -> Option<f64> {
        let children = self.children.iter().enumerate().filter(|(i, _)| self.active_children.has(*i)).map(|(_, child)| &child.2);
        std::iter::once(&self.root).chain(children).filter_map(|page| page.players.release()).reduce(f64::min)
    }

    pub(crate) fn next_frame(&self) -> Option<f64> {
        let children = self.children.iter().enumerate().filter(|(i, _)| self.active_children.has(*i)).map(|(_, child)| &child.2);
        std::iter::once(&self.root).chain(children).filter_map(|page| page.players.next_frame()).reduce(f64::min)
    }

    pub(crate) fn wait(&self, handle: u64, time: f64) -> f64 {
        let children = self.children.iter().enumerate();
        let shown = children.filter(|(slot, _)| self.active_children.has(*slot));
        let parts = std::iter::once(&self.presenter).chain(self.others.iter().map(|(other, _)| other).filter(|other| other.hides != 0));
        let turns = parts.clone().all(|part| part.turns);
        std::iter::once(handle)
            .chain(shown.map(|(_, child)| child.1))
            .map(|page| loom_bridge::page_wait(page, time, turns).unwrap_or(0.))
            .chain(parts.filter_map(|part| part.wake).map(|wake| (wake - time).max(0.)))
            .fold(f64::INFINITY, f64::min)
    }

    pub(crate) fn is_guarded(&self) -> bool {
        self.root.guarded
            || self
                .children
                .iter()
                .enumerate()
                .any(|(i, (_, _, page))| self.active_children.has(i) && page.guarded)
    }

    fn is_open(&self) -> bool {
        self.root.public.is_none() && (!self.is_guarded() || self.root.shielded)
    }

    pub(crate) fn take(&mut self) -> Option<Scene> {
        self.pending.take()
    }
}

fn raised_key(key: &str) -> Option<(u64, usize, &str)> {
    let (child, rest) = key.strip_prefix('\u{1e}')?.split_once(':')?;
    let (part, source) = rest.split_once(':')?;
    let part = part.parse().ok()?;
    (1..32).contains(&part).then_some((child.parse().ok()?, part, source))
}

fn tip_filter<'a>(page: &'a NativePage, s: &Snapshot<'_, '_>) -> Option<Option<&'a loom_render::runtime::Display>> {
    if page.resources.text.revision() == Some(s.into()) {
        return (!page.guarded).then_some(page.public.as_ref());
    }
    let now = protection::inspect(s, page.empty_secret_host || s.layout.fields.empty_secret_host).ok()?;
    (!now.guarded && now.public.is_none()).then_some(None)
}

fn slot_corner(snapshot: &Snapshot<'_, '_>, name: &str, attached: &std::collections::HashSet<u64>) -> Option<Point> {
    let paint = PagePaint::new(snapshot.session);
    let (layer, _) = paint.presented_media(snapshot.layout, snapshot.display).filter_map(Result::ok)
        .find(|(layer, slot)| slot.source == name && !attached.contains(&snapshot.layout.identity(layer.element).0))?;
    let (frame, _) = PagePaint::media_geometry(snapshot.layout, &layer).ok()?;
    Some(Point { x: frame.x, y: frame.y })
}

fn child_key(key: &str, root: u64) -> (u64, &str) {
    key.strip_prefix('\u{1f}').and_then(|s| s.split_once(':'))
        .and_then(|(parent, name)| Some((parent.parse().ok()?, name))).unwrap_or((root, key))
}

struct ChildFrame<'a> {
    earlier: Option<&'a Self>,
    guarded: bool,
    holds: u32,
    runs: &'a Runs,
    index: usize,
    key: (u64, &'a str),
    content: Result<(loom_render::runtime::RuntimeFrame<'a>, Revision, Slots), Error>,
}

fn borrow_children(
    children: &mut [(String, u64, NativePage)],
    empty: &[String],
    split: &[u32],
    active: Slots,
    kept: &Slots,
    start: usize,
    previous: Option<&ChildFrame<'_>>,
    draw: &mut dyn FnMut(&[&ChildFrame<'_>]) -> Result<(), Error>,
) -> Result<(), Error> {
    let frames = std::iter::successors(previous, |child| child.earlier);
    let Some(index) = active.from(start).next() else {
        let Some(last) = previous else { return draw(&[]) };
        if last.earlier.is_none() { return draw(&[last]); }
        let mut ordered = Vec::with_capacity(last.index + 1);
        ordered.extend(frames);
        ordered.reverse();
        return draw(&ordered);
    };
    let ((name, handle, page), rest) = children.get_mut(index - start..).and_then(<[_]>::split_first_mut).ok_or(Error::Resource)?;
    let key = child_key(name, 0);
    let mut descend = |child: ChildFrame<'_>| borrow_children(rest, empty, split, active, kept, index + 1, Some(&child), draw);
    let find = |source: &str| frames.clone().filter(|c| c.key == (*handle, source)).last();
    let redacting = page.redacting;
    let prepare = |snapshot: Snapshot<'_, 'static>| {
        let child_active = window_active(&snapshot, false);
        let reuse = kept.has(index) && !redacting && !page.revisions.children_changed(&[])
            && snapshot.effects.is_empty() && !page.exits.has_active() && page.current(&snapshot, child_active);
        let display;
        let snapshot = if let Some(part) = page.presentation {
            let element = part.element(&snapshot).ok_or(Error::Resource)?;
            display = part.display(&snapshot, element).ok_or(Error::Resource)?;
            Snapshot { display: &display, ..snapshot }
        } else { snapshot };
        let mut mask = Slots::default();
        mask.insert(index);
        let mut guarded = Vec::new();
        let mut hosts = Vec::new();
        let mut stamps = Vec::new();
        let snapshot = if reuse {
            protection::snapshot(&snapshot, page.public.as_ref())
        } else {
            let _images = crate::desktop::media::named_pictures::ChildImages::enter(*handle);
            page.scenes.owner = *handle;
            page.prepare_page(&snapshot, child_active, |source| find(source).is_some() || empty.iter().any(|s| s == source))?;
            let snapshot = protection::snapshot(&snapshot, page.public.as_ref());
            let paint = PagePaint::new(snapshot.session);
            let mut slots = Vec::new();
            for entry in paint.presented_media(snapshot.layout, snapshot.display) {
                let (layer, slot) = entry?;
                if page.attached.contains(&snapshot.layout.identity(layer.element).0) { continue; }
                if let Some(child) = find(&slot.source) {
                    match child.content {
                        Ok((frame, stamp, children)) => {
                            mask.include(children);
                            if child.guarded { guarded.push(layer.instance); }
                            slots.push((layer.instance, frame, stamp));
                        }
                        Err(error) => NativePage::hide_child(&mut page.reported, &snapshot, layer.instance, error),
                    }
                } else if !slot.source.is_empty()
                    && page
                        .slots
                        .binary_search_by_key(&layer.instance, |p| p.0)
                        .is_err()
                    && !empty.iter().any(|s| s == slot.source.as_ref())
                {
                    NativePage::omit(&mut page.reported, &snapshot, layer.element, "pending hosted slot");
                }
            }
            slots.sort_unstable_by_key(|entry| entry.0);
            hosts.extend(slots.iter().map(|&(instance, page, _)| HostedPage { instance, page }));
            stamps.extend(slots.iter().map(|&(instance, _, stamp)| (instance, stamp)));
            let textures = TextureHosts {
                pages: &hosts,
                parts: &[],
                pictures: &page.slots,
                samplings: &page.slot_samplings,
                changed: page.revisions.children_changed(&stamps),
                guarded: &guarded,
            };
            page.scenes.prepare_hosted(&snapshot, &mut page.pictures, &mut page.resources, textures)?;
            page.reported.finish();
            snapshot
        };
        let scene: PageScene<'_> = page.resources.scene(
            &snapshot,
            Prepared {
                background: page.background,
                presented_origin: page.presentation.map_or([0.; 2], |p| p.origin),
                hosted: &hosts,
                grouped_media: page.exits.grouped(),
                hosted_pictures: &page.slots,
                hosted_samplings: &page.slot_samplings,
                ..Default::default()
            },
        ).with_scene_generation(page.generation()).track_children(&mut page.revisions, &stamps)?;
        let mut runs = Runs::default();
        let scrolls = snapshot.layout.raised_in_scrolls();
        let holds = if scrolls.is_empty() || page.presentation.is_some() {
            split[index]
        } else {
            split[index] | (u32::MAX << planes::COUNT)
        };
        if holds != 0 {
            let projections: Vec<_> = page.projections.iter().enumerate().map(|(i, p)| (p.root, p.foreground, 31 - i)).collect();
            runs.read_presented(snapshot.session, snapshot.display.drawing(), scrolls, &projections);
        }
        let guarded = !guarded.is_empty() || page.guarded && page.shielded && !page.redacting;
        Ok(descend(ChildFrame { earlier: previous, guarded, holds, index, key, runs: &runs, content: Ok((scene.frame(), scene.revision(), mask)) }))
    };
    let prepared = if redacting {
        loom_bridge::with_page_snapshot(*handle, prepare)
    } else {
        loom_bridge::with_painted_page(*handle, prepare)
    }.unwrap_or(Err(Error::Resource));
    match prepared {
        Ok(result) => result,
        Err(error) => descend(ChildFrame { earlier: previous, guarded: false, holds: 0, index, key, runs: &Runs::default(), content: Err(error) }),
    }
}

#[cfg(test)]
#[path = "desktop_content_tests.rs"]
mod content_tests;

#[cfg(test)]
#[path = "desktop_page_lines_tests.rs"]
mod page_lines_tests;

#[cfg(test)]
#[path = "desktop_font_tests.rs"]
pub(super) mod font_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::Shape;
    use crate::desktop::media::{named_pictures::{HostPicture, loom_host_page_image_source}, tests::{exclusive, let_go_of_unpainted}, texture_id};
    use loom_render::{
        list::Trust,
        runtime::{Page, PageSurface, Scroll, Size},
    };
    use safer_ffi::prelude::char_p;
    use std::cell::Cell;

    thread_local! {
        static READY: Cell<HostPicture> = Cell::default();
        static ASKED: Cell<usize> = const { Cell::new(0) };
    }

    extern "C" fn answer(_: char_p::Raw, _: char_p::Raw, _: f64, _: f64, _: f64, _: u32, _: u64) -> HostPicture {
        ASKED.set(ASKED.get() + 1);
        READY.get()
    }

    mod wallpaper {
        use super::*;
        use crate::desktop::stage;
        use std::{rc::Rc, sync::Arc};

        fn int(n: i64) -> Vec<u8> {
            [&[3][..], &n.to_le_bytes()].concat()
        }

        fn num(n: f64) -> Vec<u8> {
            [&[4][..], &n.to_le_bytes()].concat()
        }

        fn text(value: &str) -> Vec<u8> {
            [&[5][..], &(value.len() as u32).to_le_bytes(), value.as_bytes()].concat()
        }

        fn list(items: &[Vec<u8>]) -> Vec<u8> {
            [&[6][..], &(items.len() as u32).to_le_bytes(), &items.concat()].concat()
        }

        fn surface(time: f64) -> Vec<u8> {
            list(&[int(120), int(100), num(time), int(1), int(1), int(4096 | 512), vec![0], int(1)])
        }

        struct Hosted(u64);

        impl Hosted {
            fn open(source: &str) -> Self {
                extern "C" fn measure(_: u64, kind: u32, request: u64, _: usize) {
                    if kind == 1 {
                        let reply = [b"LPI1".to_vec(), list(&[int(120), int(100)])].concat();
                        loom_bridge::loom_page_answer(request, reply.as_ptr(), reply.len());
                    }
                }
                let options = loom_compiler::Options {
                    trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
                    resolver: None, source_id: None, lints: false, pixels: false,
                };
                let bytes = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
                let config = [b"LPI1".to_vec(), list(&[surface(0.), list(&[]), list(&[]), vec![7, 0, 0, 0, 0], vec![0]])].concat();
                let page = loom_bridge::loom_page_open_hosted(bytes.as_ptr(), bytes.len(), 2, config.as_ptr(), config.len(), 1, Some(measure)).answer;
                assert_eq!((page.state, page.reason), (0, 0));
                Self(page.id)
            }

            fn protect(&self, at: usize) {
                let id = loom_bridge::with_page_snapshot(self.0, |s| s.session.instances()[at].identity.0).unwrap();
                let packet = [b"LPS1LPI1".to_vec(), list(&[text("protectFromCapture"), int(id as i64), vec![2]])].concat();
                let reply = loom_bridge::loom_page_advance(self.0, packet.as_ptr(), packet.len());
                assert_eq!(reply.state, 0);
                assert!(loom_bridge::loom_bridge_free(reply.id));
            }

            fn present_paper(&self) {
                let id = loom_bridge::with_page_snapshot(self.0, |s| s.session.instances()[1].identity.0).unwrap();
                let packet = [b"LPI1".to_vec(), list(&[text("raiseInScrolls"), list(&[]), list(&[int(id as i64)])])].concat();
                let reply = loom_bridge::loom_page_observe(self.0, packet.as_ptr(), packet.len());
                assert_eq!((reply.state, reply.reason), (0, 0));
                assert!(loom_bridge::loom_bridge_free(reply.id));
            }

            fn activate(&self, is_active: bool, time: f64) {
                let flags = if is_active { 4096 | 512 } else { 4096 | 64 };
                let surface = list(&[int(120), int(100), num(time), int(1), int(1), int(flags), vec![0], int(1)]);
                let appearance = list(&[vec![7, 0, 0, 0, 0], vec![0]]);
                let packet = [b"LPS1LPI1".to_vec(), list(&[text("render"), surface, list(&[]), appearance])].concat();
                let reply = loom_bridge::loom_page_advance(self.0, packet.as_ptr(), packet.len());
                assert_eq!((reply.state, reply.reason), (0, 0));
                assert!(loom_bridge::loom_bridge_free(reply.id));
            }

            fn theme(&self, count: usize, intensity: i64, phase: i64, time: f64) {
                let colors = [[127, 163, 129], [255, 245, 197], [51, 111, 85], [251, 227, 125]].map(|[r, g, b]| {
                    list(&[r, g, b, 255].map(|v| num(f64::from(v) / 255.)))
                });
                let mode = if count == 1 { 0 } else { 2 };
                let paper = list(&[int(mode), int(phase), int(90), int(intensity), int(40), int(50), list(&colors[..count])]);
                let appearance = list(&[vec![7, 0, 0, 0, 0], paper]);
                let packet = [b"LPS1LPI1".to_vec(), list(&[text("render"), surface(time), list(&[]), appearance])].concat();
                let reply = loom_bridge::loom_page_advance(self.0, packet.as_ptr(), packet.len());
                assert_eq!((reply.state, reply.reason), (0, 0));
                assert!(loom_bridge::loom_bridge_free(reply.id));
            }
        }

        impl Drop for Hosted {
            fn drop(&mut self) {
                loom_bridge::loom_bridge_free(self.0);
            }
        }

        fn stripes() -> resources::DecodedPicture {
            let pixels = [[0, 90, 200, 255], [0, 90, 200, 255], [0; 4], [0; 4]].concat().repeat(20);
            let image = resources::DecodedPicture::rgba(8, 10, &pixels).unwrap();
            READY.set(HostPicture { id: image.handle().unwrap(), width: 8., height: 10., ..Default::default() });
            image
        }

        fn draw(pages: &mut DesktopPages, page: &Hosted, split: Split, host: Option<&Hosted>) -> Option<Rc<gpui::EffectImage>> {
            stage::begin(stage::rect(0., 0., 120., 100.), 1.);
            pages.begin_at(0.);
            pages.split(split);
            if host.is_some() {
                let paper = loom_bridge::with_page_snapshot(page.0, |s| s.session.instances()[1].identity.0).unwrap();
                pages.presented_scene("screen:paper", page.0, paper, [0.; 2], [0.; 2], false);
            }
            let surface = Surface { width: 120., height: 100., scale: 1., effects: true };
            let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: false, background: 0 };
            pages.place(host.unwrap_or(page).0, surface, placing).unwrap();
            stage::end().items().iter().find_map(|item| match &item.shape {
                Shape::Pattern(pattern) => Some(pattern.picture.clone()),
                _ => None,
            })
        }

        const PAPER: &str = r#"ZStack { Rect().gradient(type: "wallpaper").fillWidth().fillHeight() }.fillWidth().fillHeight()"#;

        #[test]
        fn a_picture_rechecks_protection_when_drawing() {
            let _guard = exclusive();
            let page = Hosted::open(r##"ZStack {
                Rect().fill("#00ff00").frame(width: 10, height: 10)
                Spacer().frame(width: 10, height: 10)
            }.fillWidth().fillHeight()"##);
            let root = loom_bridge::with_page_snapshot(page.0, |s| {
                assert!(s.allows_picture(Some(0), true));
                assert!(s.display.drawing().unwrap().commands.iter().all(|item| item.instance != 2));
                s.session.instances()[0].identity.0
            }).unwrap();
            let mut picture = DesktopPage::default();
            picture.root.redacting = true;
            picture.root.presentation = Some(Presentation { root, origin: [0.; 2], isolated: false });
            page.protect(2);
            assert_eq!(loom_bridge::with_page_snapshot(page.0, |s| s.allows_picture(Some(0), true)), Some(false));
            let surface = Surface { width: 120., height: 100., scale: 1., effects: false };
            assert!(matches!(picture.draw(page.0, surface), Err(Error::Resource)));
        }

        #[cfg(feature = "capture")]
        #[test]
        fn a_picture_redacts_a_newly_protected_hosted_child() {
            use crate::desktop::stage::soft::panel;
            let _guard = exclusive();
            let host = Hosted::open(r##"ZStack {
                Media("base").fillWidth().fillHeight().background("#0000ff")
                Rect().fill("#ff0000").fillWidth().fillHeight().preventsCapture()
            }.fillWidth().fillHeight()"##);
            let child = Hosted::open(r##"Rect().fill("#00ff00").fillWidth().fillHeight()"##);
            let card = loom_bridge::with_page_snapshot(host.0, |s| s.session.instances()[1].identity.0).unwrap();
            let surface = Surface { width: 120., height: 100., scale: 1., effects: false };
            let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: true, background: 0 };
            let mut pages = DesktopPages::default();
            pages.frame();
            pages.begin_at(0.);
            assert!(pages.child("base", child.0, 0, false));
            pages.draw(host.0, surface).unwrap();
            pages.finish_frame(Scene::default(), |_| None);
            let pixel = || {
                panel::loom_panel_begin(1., 1.);
                assert!(pages.public_picture(host.0, card, surface, placing, false).unwrap());
                panel::finish_texture(1.).unwrap().2
            };
            assert_eq!(pixel(), [0, 255, 0, 255]);
            child.protect(0);
            assert_eq!(pixel(), [0, 0, 255, 255]);
        }

        #[test]
        fn a_raised_child_stays_out_of_the_base_while_its_host_is_invisible() {
            let _guard = exclusive();
            let host = Hosted::open(r##"ZStack {
                Rect().fill("#00ff00").fillWidth().fillHeight()
                Media("base").fillWidth().fillHeight()
                Media("moving").frame(width: 80, height: 40)
            }.fillWidth().fillHeight()"##);
            let child = Hosted::open(r##"ZStack {
                Rect().fill("#ffffff").frame(width: 80, height: 40)
                Rect().fill("#0000ff").frame(width: 10, height: 10)
            }.fillWidth().fillHeight()"##);
            child.present_paper();
            let root = loom_bridge::with_page_snapshot(child.0, |s| s.session.instances()[1].identity.0).unwrap();
            let mut pages = DesktopPages::default();
            for visible in [false, true, false] {
                pages.frame();
                pages.begin_at(0.);
                assert!(pages.child("base", child.0, 0, false));
                if visible {
                    pages.presented_scene("moving", child.0, root, [0.; 2], [20., 30.], false);
                }
                pages.draw(host.0, Surface { width: 120., height: 100., scale: 1., effects: false }).unwrap();
                let (scene, _) = pages.finish_frame(Scene::default(), |_| None);
                let colors = scene.items().iter().filter_map(|item| match &item.shape {
                    Shape::Quad(_, _, super::super::super::Fill::Solid(color), ..) => Some(*color),
                    _ => None,
                }).collect::<Vec<_>>();
                assert!(colors.contains(&super::super::super::rgba(0x00ff00ff).into()));
                assert!(colors.contains(&super::super::super::rgba(0x0000ffff).into()));
                assert_eq!(colors.iter().filter(|&&color| color == super::super::super::rgba(0xffffffff).into()).count(), usize::from(visible));
            }
        }

        #[test]
        fn a_presented_animation_follows_the_window_of_its_hidden_page() {
            use crate::desktop::media;
            use loom_render::motion::MediaEvent;

            let _guard = exclusive();
            media::reset();
            let host = Hosted::open(r#"Media("moving").fillWidth().fillHeight()"#);
            let child = Hosted::open(r#"ZStack {
                Media("gif:wave:once").frame(width: 64, height: 48).onChange { emit("media", newValue.event) }
            }.fillWidth().fillHeight()"#);
            child.present_paper();
            let root = loom_bridge::with_page_snapshot(child.0, |s| s.session.instances()[1].identity.0).unwrap();
            let path = safer_ffi::char_p::new(media::tests::fixture("sample.gif"));
            let id = media::loom_image_open(path.as_ref());
            media::tests::wait_until(|| media::loom_image_state(id) == 1);
            READY.set(HostPicture { id, width: 64., height: 48., ..Default::default() });
            loom_host_page_image_source(Some(answer));
            let mut pages = DesktopPages::default();
            let mut events = Vec::new();
            for (time, is_active, count) in [(0., false, 1), (2., false, 1), (4., true, 1), (6., true, 2)] {
                child.activate(is_active, time);
                pages.frame();
                pages.begin_at(time);
                pages.presented_scene("moving", child.0, root, [0.; 2], [0.; 2], false);
                pages.draw(host.0, Surface { width: 120., height: 100., scale: 1., effects: false }).unwrap();
                events.extend(pages.take_media_events(host.0).into_iter().inspect(|event| assert_eq!(event.0, child.0)).map(|event| event.2));
                assert_eq!(events.len(), count, "at {time}");
            }
            loom_host_page_image_source(None);
            READY.take();
            media::loom_image_close(id);
            assert_eq!(events, [MediaEvent::Loaded { frames: 4 }, MediaEvent::Ended { frame: 3 }]);
        }

        #[test]
        fn an_ordinary_child_paints_its_panel_once() {
            let _guard = exclusive();
            let host = Hosted::open(r#"Media("base").fillWidth().fillHeight()"#);
            let child = Hosted::open(r##"Rect().fill("#ffffff").fillWidth().fillHeight()"##);
            let mut pages = DesktopPages::default();
            pages.frame();
            pages.begin_at(0.);
            assert!(pages.child("base", child.0, 0, false));
            pages.draw(host.0, Surface { width: 120., height: 100., scale: 1., effects: false }).unwrap();
            let (scene, _) = pages.finish_frame(Scene::default(), |_| None);
            assert_eq!(scene.items().iter().filter(|item| matches!(&item.shape,
                Shape::Quad(_, _, super::super::super::Fill::Solid(color), ..) if *color == super::super::super::rgba(0xffffffff).into())).count(), 1);
        }

        #[cfg(feature = "capture")]
        #[test]
        fn a_changing_host_keeps_the_child_picture_until_its_resources_change() {
            use super::super::super::{Capture, DisplayList};
            let _guard = exclusive();
            for (background, ink) in [("ffffff", "0033ff"), ("101010", "ffcc00")] {
                let host = Hosted::open(&format!(r##"ZStack {{
                    Rect().fill("#{background}").fillWidth().fillHeight()
                    Media("base").fillWidth().fillHeight()
                }}.fillWidth().fillHeight()"##));
                let child = Hosted::open(&format!(r##"ZStack {{
                    Rect().fill("#{ink}").frame(width: 64, height: 50)
                    Media("badge").frame(width: 16, height: 16)
                }}.fillWidth().fillHeight()"##));
                let badge = loom_bridge::with_page_snapshot(child.0, |s| s.session.instances()[2].identity.0).unwrap();
                let mut pages = DesktopPages::default();
                let mut capture = Capture::open(120., 100., 1.).unwrap();
                capture.render(Revision { session: 1, display: 1, resources: 1 }, DisplayList::default()).unwrap();
                loom_host_page_image_source(Some(answer));
                let mut place = |frame: usize, attached| {
                    pages.frame();
                    pages.begin_at(frame as f64);
                    assert!(pages.child("base", child.0, 0, false));
                    if attached { pages.child_ready(child.0, badge); }
                    stage::begin(stage::rect(0., 0., 120., 100.), 1.);
                    let surface = Surface { width: 120., height: 100., scale: 1., effects: false };
                    let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: false, background: 0 };
                    host.theme(2, 10 + frame as i64, 0, frame as f64);
                    assert!(pages.place(host.0, surface, placing).unwrap());
                    let (scene, _) = pages.finish_frame(stage::end(), |_| None);
                    let page = pages.last().unwrap();
                    assert_eq!(page.root.preparations, frame + 1);
                    (capture.present(scene).unwrap(), page.children[0].2.preparations)
                };
                let (empty, first) = place(0, false);
                let (again, second) = place(1, false);
                let _image = stripes();
                let (loaded, third) = place(2, false);
                let (held, fourth) = place(3, false);
                let (attached, fifth) = place(4, true);
                let (back, sixth) = place(5, false);
                loom_host_page_image_source(None);
                READY.take();
                assert_eq!([first, second, third, fourth, fifth, sixth], [1, 1, 2, 2, 3, 4]);
                assert!(empty == again && empty == attached && loaded != empty && loaded == held && loaded == back);
            }
        }

        #[cfg(feature = "capture")]
        #[test]
        fn an_isolated_host_inside_a_raised_child_keeps_its_day_and_night_pixels() {
            use super::super::super::{Capture, DisplayList};
            let _guard = exclusive();
            for (background, panel, ink) in [("ffffff", "dddddd", "0033ff"), ("101010", "303030", "ffcc00")] {
                let host = Hosted::open(&format!(r##"ZStack {{
                    Rect().fill("#{background}").fillWidth().fillHeight()
                    Media("base").fillWidth().fillHeight()
                    Media("moving").fillWidth().fillHeight().offset(x: 20)
                }}.fillWidth().fillHeight()"##));
                let child = Hosted::open(&format!(r##"ZStack {{
                    ZStack {{
                        Rect().fill("#{panel}").fillWidth().fillHeight()
                        Media("inner").frame(width: 20, height: 20)
                    }}.frame(width: 80, height: 40)
                }}.fillWidth().fillHeight()"##));
                let isolated = Hosted::open(&format!(r##"ZStack {{ Rect().fill("#{ink}").frame(width: 20, height: 20) }}.fillWidth().fillHeight()"##));
                child.present_paper();
                isolated.present_paper();
                let root = |page: &Hosted| loom_bridge::with_page_snapshot(page.0, |s| s.session.instances()[1].identity.0).unwrap();
                let mut pages = DesktopPages::default();
                pages.frame();
                pages.begin_at(0.);
                assert!(pages.child(&format!("\u{1f}{}:inner", child.0), isolated.0, 0, true));
                assert!(pages.child("base", child.0, 0, false));
                pages.presented_scene("inner", isolated.0, root(&isolated), [0.; 2], [50., 40.], false);
                pages.presented_scene("moving", child.0, root(&child), [0.; 2], [0.; 2], false);
                pages.draw(host.0, Surface { width: 120., height: 100., scale: 1., effects: false }).unwrap();
                let (scene, _) = pages.finish_frame(Scene::default(), |_| None);
                let mut capture = Capture::open(120., 100., 1.).unwrap();
                capture.render(Revision { session: 1, display: 1, resources: 1 }, DisplayList::default()).unwrap();
                let image = capture.present(scene).unwrap();
                for (x, expected) in [(25, background), (45, panel), (80, ink)] {
                    let pixel = image.get_pixel(x, 50).0;
                    assert_eq!(u32::from_be_bytes(pixel), u32::from_str_radix(expected, 16).unwrap() << 8 | 255, "{x} {expected}");
                }
            }
        }

        #[cfg(feature = "capture")]
        #[test]
        fn a_part_of_a_hidden_page_keeps_its_front_over_the_content_between_them() {
            use super::super::super::{Capture, DisplayList};
            let _guard = exclusive();
            let host = Hosted::open(r##"ZStack(alignment: .topLeading) {
                Rect().fill("#ffffff").fillWidth().fillHeight()
                Media("back").frame(width: 60, height: 40).margin(leading: 20, top: 30)
                Rect().fill("#0000ff").frame(width: 20, height: 40).margin(leading: 60, top: 30)
                Media("front").frame(width: 60, height: 40).margin(leading: 20, top: 30)
            }.fillWidth().fillHeight()"##);
            let child = Hosted::open(r##"ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Rect().fill("#00ff00").frame(width: 80, height: 40)
                    Rect().fill("#ff0000").frame(width: 70, height: 10).aboveNatives()
                }.frame(width: 80, height: 40).margin(leading: 15, top: 25)
            }.fillWidth().fillHeight()"##);
            child.present_paper();
            let root = loom_bridge::with_page_snapshot(child.0, |s| s.session.instances()[1].identity.0).unwrap();
            let mut pages = DesktopPages::default();
            pages.frame();
            pages.begin_at(0.);
            for (name, foreground) in [("back", false), ("front", true)] {
                pages.presented_scene(name, child.0, root, [-20., 0.], [15., 25.], foreground);
            }
            pages.draw(host.0, Surface { width: 120., height: 100., scale: 1., effects: false }).unwrap();
            let (scene, _) = pages.finish_frame(Scene::default(), |_| None);
            let mut capture = Capture::open(120., 100., 1.).unwrap();
            capture.render(Revision { session: 1, display: 1, resources: 1 }, DisplayList::default()).unwrap();
            let image = capture.present(scene).unwrap();
            let points = [(10, 35), (25, 35), (65, 35), (75, 35), (25, 55), (65, 55), (25, 75)];
            assert_eq!(points.map(|(x, y)| u32::from_be_bytes(image.get_pixel(x, y).0) >> 8),
                [0xffffff, 0xff0000, 0xff0000, 0x0000ff, 0x00ff00, 0x0000ff, 0xffffff]);
        }

        #[test]
        fn the_picture_of_a_pattern_is_kept_while_it_is_shown() {
            let _guard = exclusive();
            let page = Hosted::open(PAPER);
            let mut pages = DesktopPages::default();
            let mut show = |count, intensity| {
                pages.frame();
                page.theme(count, intensity, 0, 0.);
                draw(&mut pages, &page, Split::default(), None)
            };
            loom_host_page_image_source(Some(answer));
            let _original = stripes();
            let first = show(2, 60).unwrap();
            assert!(Rc::ptr_eq(&first, &show(2, 30).unwrap()));
            let _replacement = stripes();
            assert!(!Rc::ptr_eq(&first, &show(2, 60).unwrap()));
            assert!(show(1, 0).is_none());
            loom_host_page_image_source(None);
            READY.take();
        }

        #[test]
        fn the_pictures_of_a_wallpaper_stay_while_its_page_is_placed_again_and_go_with_it() {
            let _guard = exclusive();
            crate::desktop::media::reset();
            loom_host_page_image_source(Some(answer));
            let _image = stripes();
            let page = Hosted::open(PAPER);
            let mut pages = DesktopPages::default();
            let mut frame = || {
                assert_eq!(let_go_of_unpainted(), 0);
                pages.frame();
                draw(&mut pages, &page, Split::default(), None).unwrap()
            };
            page.theme(4, 60, 0, 0.);
            let first = frame();
            for intensity in [30, 60, 30] {
                assert!(Rc::ptr_eq(&first, &frame()));
                assert!(Rc::ptr_eq(&first, &frame()));
                page.theme(4, intensity, 0, 0.);
                assert!(Rc::ptr_eq(&first, &frame()));
            }
            let other = Hosted::open("Rect().fillWidth().fillHeight()");
            for count in [0, 1, 0] {
                assert_eq!(let_go_of_unpainted(), count);
                pages.frame();
                assert!(draw(&mut pages, &other, Split::default(), None).is_none());
            }
            assert_eq!(texture_id(READY.get().id), None);
            loom_host_page_image_source(None);
            READY.take();
        }

        #[test]
        fn the_picture_and_motion_of_a_pattern_painted_after_its_document_are_kept() {
            let _guard = exclusive();
            loom_host_page_image_source(Some(answer));
            for way in ["above host views", "between host views", "in another host"] {
                let _image = stripes();
                let raised = way == "above host views";
                let source = if raised { PAPER.replacen(".fillWidth()", ".aboveNatives().fillWidth()", 1) } else { PAPER.to_owned() };
                let page = Hosted::open(&source);
                let host = (way == "in another host").then(|| Hosted::open(r#"Media("screen:paper").frame(width: 120, height: 100)"#));
                if host.is_some() {
                    page.present_paper();
                }
                let mut pages = DesktopPages::default();
                let motion = || loom_bridge::with_painted_page(page.0, |s| s.display.drawing().unwrap().pixels[0].clone()).unwrap();
                let mut frame = || {
                    pages.frame();
                    page.theme(4, 60, 0, 0.);
                    let part = if host.is_some() { 3 } else if raised { 2 } else { 1 };
                    let holds = 1 << part;
                    assert!(draw(&mut pages, &page, Split { part: 0, holds }, None).is_none(), "{way}");
                    let split = if host.is_some() { Split::default() } else { Split { part, holds } };
                    draw(&mut pages, &page, split, host.as_ref()).unwrap()
                };
                let picture = frame();
                let first = motion();
                assert!(Rc::ptr_eq(&picture, &frame()), "{way}");
                assert!(Arc::ptr_eq(&first, &motion()), "{way}");
                page.theme(4, 60, 3, 0.1);
                assert_eq!(first, motion(), "{way}");
                page.theme(4, 60, 3, 1.);
                assert_ne!(first, motion(), "{way}");
            }
            loom_host_page_image_source(None);
            READY.take();
        }
    }

    #[test]
    fn borrowed_pages_follow_slot_order_even_with_missing_and_inactive_children() {
        let mut children = (0..Slots::LIMIT).map(|i| (i.to_string(), 0, NativePage::default())).collect::<Vec<_>>();
        for mask in [[0; 4], [1, 0, 0, 0], [0x8000_0000_0000_0021, 0, 0, 0], [(1 << 20) - 1, 0, 0, 0], [u64::MAX, 0, 0, 0], [1, 1, 0, 1 << 63], [u64::MAX; 4]].map(Slots) {
            let mut draws = 0;
            borrow_children(&mut children, &[], &[0; Slots::LIMIT], mask, &Slots::default(), 0, None, &mut |pages| {
                draws += 1;
                assert_eq!(std::mem::size_of_val(pages), pages.len() * std::mem::size_of::<usize>());
                assert!(pages.iter().all(|p| p.content.is_err()));
                let expected = mask.from(0);
                assert!(pages.iter().map(|p| p.key.1.parse::<usize>().unwrap()).eq(expected));
                Ok(())
            }).unwrap();
            assert_eq!(draws, 1);
        }
    }

    #[test]
    fn closed_pages_release_capacity_between_window_frames() {
        let mut cache = DesktopPages::default();
        let handles = [(); 65].map(|_| loom_bridge::keep(|_| 0, || Some(())).id);
        for id in &handles[..64] {
            cache.page(*id).unwrap();
        }
        assert!(matches!(cache.page(handles[64]), Err(Error::Limit)));
        assert!(loom_bridge::loom_bridge_free(handles[0]));
        cache.page(handles[64]).unwrap();
        assert_eq!(cache.pages.len(), 64);
        for id in &handles[1..] {
            cache.page(*id).unwrap();
            assert!(loom_bridge::loom_bridge_free(*id));
        }
    }

    #[test]
    fn a_page_with_particles_that_rust_cannot_draw_is_refused() {
        for (hex, is_drawn) in [
            ("4c4f4f4d060002000962697274685261746501010100000000000119000152000800030a00000000070000", true),
            ("4c4f4f4d0600030005696d61676508666972652e736b7301010100000000000119000152000800050200000000070000", false),
        ] {
            let bytes: Vec<_> = (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap()).collect();
            let surface = PageSurface { viewport: Size { width: 40., height: 40. }, ..Default::default() };
            let page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut DesktopMeasurer::new(1.)).unwrap();
            let prepared = NativePage::default().prepare(&page.snapshot().unwrap(), |_| false);
            assert!(if is_drawn { prepared.is_ok() } else { matches!(prepared, Err(Error::Effect)) }, "{hex}");
        }
    }

    #[test]
    fn unsupported_decoration_between_live_rows_keeps_their_scene_and_input() {
        use loom_render::runtime::{PageInput, Point, Tap, TimedInput};

        let _guard = exclusive();
        let data = bytes(concat!(
            "4c4f4f4d06000600046869747304626c756505696d61676508666972652e736b730372656401010300010103000002030100",
            "0003020600030100000314060002010000000100000106110004110005020a0003a0010b000350230300001100030a0003a0",
            "010b00035052000800050400110004110005050a0003a0010b000350230301000500010b0003a00600000001010003000400",
            "0102030c00000104050000070000",
        ));
        let mut rows = Rows::open(&data);
        rows.scroll(0.);
        assert_eq!(rows.native.reported.len(), 1);
        rows.scroll(0.);
        assert_eq!(rows.native.reported.len(), 1);
        assert!(rows.presenter.scene.as_ref().unwrap().items().len() >= 2);
        let mut time = 0.;
        for (instance, hits) in [(2, 1), (4, 11)] {
            let frame = rows.page.control_frame(instance).unwrap();
            let point = Point { x: frame.x + frame.width / 2., y: frame.y + frame.height / 2. };
            time += 1.;
            let click = [
                TimedInput { time, event: PageInput::ClickPress { point, clicks: 1 } },
                TimedInput { time: time + 0.1, event: PageInput::Release { point, window_local: None, cancelled: false } },
            ];
            let (snapshot, _) = rows.page.step_inputs(&[], &click, PageSurface { now: time + 0.1, ..window() }, &mut rows.host, |_, _, _| Tap::default()).unwrap();
            assert_eq!(snapshot.session.values().integer(snapshot.session.state()[0]), Some(hits));
        }
        use loom_render::runtime::WheelPhase;
        let viewport = Size { width: 100., height: 84. };
        let surface = PageSurface { viewport, now: time + 0.2, ..window() };
        rows.page.step(&[], &[], surface, &mut rows.host).unwrap();
        let top = rows.page.control_frame(2).unwrap();
        let point = Point { x: top.x + top.width / 2., y: top.y + top.height / 2. };
        let wheel = |phase, momentum| PageInput::Wheel { point, dx: 0., dy: -6., phase, momentum, precise: true, modifiers: 0, inverted: false };
        let mut positions = vec![top.y];
        for (i, event) in [
            wheel(WheelPhase::Changed, WheelPhase::None),
            wheel(WheelPhase::None, WheelPhase::Began),
            wheel(WheelPhase::None, WheelPhase::Changed),
        ].into_iter().enumerate() {
            let now = surface.now + (i + 1) as f64 / 60.;
            let (snapshot, _) = rows.page.step_inputs(&[], &[TimedInput { time: now, event }], PageSurface { now, ..surface }, &mut rows.host, |_, _, _| Tap::default()).unwrap();
            rows.native.prepare(&snapshot, |_| false).unwrap();
            let scene = rows.native.resources.scene(&snapshot, Prepared::default()).with_scene_generation(rows.native.generation());
            let screen = Surface { width: viewport.width as f32, height: viewport.height as f32, scale: 1., effects: false };
            rows.presenter.update(screen, scene.revision(), scene.frame()).unwrap();
            assert!(rows.presenter.scene.as_ref().unwrap().items().len() >= 2);
            assert_eq!(rows.native.reported.len(), 1);
            positions.push(rows.page.control_frame(2).unwrap().y);
        }
        assert!(positions.windows(2).all(|p| p[1] < p[0]), "{positions:?}");
        rows.now = time + 1.;
        rows.scroll(10.);
        let kept = rows.presenter.scene.as_ref().unwrap().items().len();
        assert!(kept >= 2);
        let invalid = Surface { width: 100., height: 200., scale: 0., effects: false };
        let rev = rows.presenter.last.unwrap().1;
        assert_eq!(rows.presenter.update(invalid, rev, super::super::DisplayList::default()), Err(Error::Surface));
        assert_eq!(rows.presenter.scene.as_ref().unwrap().items().len(), kept);
    }

    #[cfg(feature = "capture")]
    #[test]
    fn an_unsupported_child_does_not_reject_the_parent_or_block_its_replacement() {
        use crate::desktop::window::tests::open_page;
        let _guard = exclusive();
        let parent = open_page("4c4f4f4d040004000723666630303030056368696c6407233030303066660000000000041100030a0003a0010b00033011000501001700031d0005020a0003a0010b000330001100030a0003a0010b000330110005030000000101000300030001020300000700", 1., false, false);
        let broken = open_page("4c4f4f4d0600030005696d61676508666972652e736b7301010100000000000119000152000800050200000000070000", 1., false, false);
        let working = open_page("4c4f4f4d0400020007233030666630300000000000011100030a0003a0010b00033011000501000000000700", 1., false, false);
        let mut pages = DesktopPages::default();
        let mut draw = |child| {
            pages.begin_at(0.);
            assert!(pages.child("child", child, 0, false));
            pages.draw(parent, Surface { width: 200., height: 100., scale: 1., effects: false }).unwrap();
            let items = pages.take().unwrap().items().len();
            let page = pages.last().unwrap();
            (items, page.active_children.0, page.root.reported.len(), page.root.reported.occurrences())
        };
        let first = draw(broken);
        assert!(first.0 >= 2);
        assert_eq!(first, (first.0, [0; 4], 1, 1));
        assert_eq!(draw(broken), (first.0, [0; 4], 1, 2));
        let restored = draw(working);
        assert!(restored.0 > first.0);
        assert_eq!(restored, (restored.0, [1, 0, 0, 0], 0, 0));
        assert!(loom_bridge::loom_bridge_free(working));
        assert_eq!(draw(working), first);
        assert!(loom_bridge::loom_bridge_free(broken) && loom_bridge::loom_bridge_free(parent));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn detached_pictures_keep_host_text_tiles_between_draws() {
        use crate::desktop::{media, stage::soft::panel, window::tests::text_page_config};
        use desktop_text::{PageTextImage, PageTextImageRequest, loom_host_page_text_images, loom_host_page_text_images_source};

        extern "C" fn supply(_: char_p::Raw, _: u64, _: PageTextImageRequest) {
            ASKED.set(ASKED.get() + 1);
            let handle = media::loom_image_create();
            media::loom_image_push(handle, 1, 1, Some([255u8; 4].as_slice().into()));
            let tile = PageTextImage { handle, width: 20., height: 20., ..Default::default() };
            loom_host_page_text_images(20., 20., 0, c"".into(), [tile].as_slice().into());
            media::loom_image_close(handle);
        }

        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        let source = r#"VStack(spacing: 0) {
            Text(spans: [["text": "*", "host": "a", "gen": 1]]).frame(width: 20, height: 20)
            Text(spans: [["text": "*", "host": "b", "gen": 1]]).frame(width: 20, height: 20)
            Text(spans: [["text": "*", "host": "c", "gen": 1]]).frame(width: 20, height: 20)
        }"#;
        let options = loom_compiler::Options {
            trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
            resolver: None, source_id: None, lints: false, pixels: false,
        };
        let bytes = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
        let measurements: Vec<_> = (0..4).flat_map(|at| [20., 200.].map(|width| (at, width, 20., 20.))).collect();
        let config = text_page_config(1., 0, "*", &measurements);
        let open = || loom_bridge::loom_page_open(bytes.as_ptr(), bytes.len(), 2, config.as_ptr(), config.len()).id;
        let mut pages = DesktopPages::default();
        let (a, b) = (open(), open());
        ASKED.set(0);
        loom_host_page_text_images_source(Some(supply));
        let draw = |handle, scale| {
            panel::loom_panel_begin(200., 100.);
            let surface = Surface { width: 200., height: 100., scale, effects: false };
            let placing = Placing { x: 0., y: 0., opacity: 1., zoom: 1., is_flat: true, background: 0 };
            assert!(matches!(pages.public_picture(handle, u64::MAX, surface, placing, false), Err(Error::Resource)));
            assert!(pages.public_picture(handle, 0, surface, placing, false).unwrap());
            let shown = panel::loom_panel_end(1, scale);
            panel::loom_panel_close(1);
            assert_eq!(shown.width, 200 * scale as u32);
            ASKED.get()
        };
        let counts = [draw(a, 1.), draw(a, 1.), draw(b, 1.), draw(a, 1.), draw(a, 2.), draw(a, 2.)];
        loom_host_page_text_images_source(None);
        assert!(loom_bridge::loom_bridge_free(a) && loom_bridge::loom_bridge_free(b));
        pages.frame();
        assert!(pages.detached_text.take(a).is_empty());
        assert_eq!(counts, [3, 3, 6, 6, 9, 9]);
    }


    #[cfg(feature = "capture")]
    #[test]
    fn a_window_shows_all_of_its_hosted_pages() {
        use crate::desktop::window::tests::page_config;
        let _guard = exclusive();
        let open = |source: &str| {
            let options = loom_compiler::Options {
                trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
                resolver: None, source_id: None, lints: false, pixels: false,
            };
            let document = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
            let config = page_config(1., 0, &[]);
            loom_bridge::loom_page_open(document.as_ptr(), document.len(), 2, config.as_ptr(), config.len()).id
        };
        for count in [8, 65, 100] {
            let root = open(&format!(r#"ZStack {{ for i in range({count}) {{ Media("page\(i)").frame(width: 200, height: 100) Media("over\(i)").frame(width: 200, height: 100) }} }}"#));
            let children: Vec<_> = (0..count).map(|_| open(r##"Rect().fill("#ff0000").frame(width: 20, height: 20)"##)).collect();
            let mut pages = DesktopPages::default();
            pages.frame();
            pages.begin_at(0.);
            for (i, child) in children.iter().enumerate() {
                assert!(pages.child(&format!("\u{1f}{root}:page{i}"), *child, 0, false), "{i} of {count}");
                assert!(pages.child(&format!("\u{1e}{child}:2:over{i}"), 0, 0, false), "{i} of {count}");
            }
            pages.draw(root, Surface { width: 200., height: 100., scale: 1., effects: false }).unwrap();
            let page = pages.last().unwrap();
            assert!(page.active_children.from(0).eq(0..count));
            assert_eq!(page.root.reported.len(), 0);
            assert_eq!(page.presenter.scene.as_ref().unwrap().items().len(), count);
            for page in children.into_iter().chain([root]) { assert!(loom_bridge::loom_bridge_free(page)); }
        }
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_window_draws_the_tooltip_of_a_page_inside_a_page_at_the_sum_of_both_slot_corners() {
        use crate::desktop::window::tests::page_config;
        use loom_render::runtime::{PageInput, TimedInput, Tap};
        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        let open = |source: &str| {
            let options = loom_compiler::Options {
                trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
                resolver: None, source_id: None, lints: false, pixels: false,
            };
            let document = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
            let config = page_config(1., 0, &[]);
            let id = loom_bridge::loom_page_open(document.as_ptr(), document.len(), 2, config.as_ptr(), config.len()).id;
            loom_bridge::with_page(id, |page| page.set_keeps_tooltip(true)).unwrap();
            id
        };
        let hover = |handle, x, y| loom_bridge::with_page(handle, |page| {
            let surface = PageSurface { viewport: Size { width: 200., height: 100. }, ..window() };
            let mut host = DesktopMeasurer::new(1.);
            let input = TimedInput { time: 0., event: PageInput::Hover { point: Point { x, y }, leave_local: None, content_changed: false } };
            page.step_inputs(&[], &[input], surface, &mut host, |_, _, _| Tap::default()).unwrap();
            page.step(&[], &[], PageSurface { now: 2., ..surface }, &mut host).unwrap();
        }).unwrap();
        let root = open(r#"ZStack(alignment: .topLeading) { Media("inner").frame(width: 150, height: 80).margin(leading: 20, top: 10) }.frame(width: 200, height: 100)"#);
        let child = open(r#"ZStack(alignment: .topLeading) { Media("deeper").frame(width: 100, height: 40).margin(leading: 5, top: 7) }.frame(width: 200, height: 100).tooltip("Near")"#);
        let leaf = open(r#"Rect().frame(width: 200, height: 100).tooltip("Deep")"#);
        hover(leaf, 3., 4.);
        let mut pages = DesktopPages::default();
        let mut drawn = |holds_leaf: bool| {
            pages.frame();
            pages.begin_at(0.);
            if holds_leaf { assert!(pages.child(&format!("\u{1f}{child}:deeper"), leaf, 0, false)); }
            assert!(pages.child(&format!("\u{1f}{root}:inner"), child, 0, false));
            pages.draw(root, Surface { width: 200., height: 100., scale: 1., effects: false }).unwrap();
            pages.last().unwrap().root.resources.tooltip.as_ref().map(|tip| {
                let frame = tip.list().quads[0].shape.frame;
                [frame.x, frame.y]
            })
        };
        assert_eq!([drawn(true), drawn(true)], [Some([28., 41.]); 2]);
        hover(child, 50., 30.);
        assert_eq!(drawn(true), Some([70., 60.]));
        assert_eq!(drawn(false), Some([70., 60.]));
        for page in [leaf, child, root] { assert!(loom_bridge::loom_bridge_free(page)); }
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_window_draws_no_tooltip_in_the_update_that_makes_an_inner_page_secret_or_guarded() {
        use crate::desktop::window::tests::page_config;
        use loom_bridge::{Input, commands};
        use loom_render::runtime::{PageInput, TimedInput, Tap};
        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        let open = |source: &str| {
            let options = loom_compiler::Options {
                trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
                resolver: None, source_id: None, lints: false, pixels: false,
            };
            let document = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
            let config = page_config(1., 0, &[]);
            let id = loom_bridge::loom_page_open(document.as_ptr(), document.len(), 2, config.as_ptr(), config.len()).id;
            loom_bridge::with_page(id, |page| page.set_keeps_tooltip(true)).unwrap();
            id
        };
        let step = |handle, hover: Option<Point>| loom_bridge::with_page(handle, |page| {
            let surface = PageSurface { viewport: Size { width: 200., height: 100. }, now: 2., ..window() };
            let mut host = DesktopMeasurer::new(1.);
            if let Some(point) = hover {
                let input = TimedInput { time: 0., event: PageInput::Hover { point, leave_local: None, content_changed: false } };
                page.step_inputs(&[], &[input], PageSurface { now: 0., ..surface }, &mut host, |_, _, _| Tap::default()).unwrap();
            }
            page.step(&[], &[], surface, &mut host).unwrap();
        }).unwrap();
        for lock in [r#"Text("x").secretText("word")"#, r#"Rect().frame(width: 1, height: 1).preventsCapture()"#] {
            for held in [false, true] {
                let page = |body: &str| open(&format!("state locked = false\nZStack(alignment: .topLeading) {{ {body} if locked {{ {lock} }} }}.frame(width: 200, height: 100)"));
                let root = open(r#"ZStack { Media("inner").frame(width: 150, height: 80) }.frame(width: 200, height: 100)"#);
                let leaf = page(r#"Rect().frame(width: 100, height: 40).tooltip(locked ? "New" : "Old")"#);
                let holder = held.then(|| page(r#"Media("deeper").frame(width: 100, height: 40)"#));
                step(leaf, Some(Point { x: 50., y: 20. }));
                let mut pages = DesktopPages::default();
                let mut drawn = || {
                    pages.frame();
                    pages.begin_at(0.);
                    if let Some(holder) = holder { assert!(pages.child(&format!("\u{1f}{holder}:deeper"), leaf, 0, false)); }
                    assert!(pages.child(&format!("\u{1f}{root}:inner"), holder.unwrap_or(leaf), 0, false));
                    pages.draw(root, Surface { width: 200., height: 100., scale: 1., effects: false }).unwrap();
                    pages.last().unwrap().root.resources.tooltip.is_some()
                };
                let before = [drawn(), drawn()];
                let locked = holder.unwrap_or(leaf);
                let set = [Input::Int(commands::SET), Input::Int(0), Input::Bool(true)];
                loom_bridge::command_page(locked, &[Input::Text("send"), Input::Double(2.), Input::List(&set), Input::Bool(false)]).unwrap();
                step(locked, None);
                assert_eq!((before, drawn()), ([true; 2], false), "{held} {lock}");
                for page in [Some(leaf), holder, Some(root)].into_iter().flatten() { assert!(loom_bridge::loom_bridge_free(page)); }
            }
        }
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_gleam_over_text_moves_without_its_page() {
        use super::super::{Capture, DisplayList};
        use crate::desktop::{stage, window::{staged_at, tests::text_page_config}};
        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        let options = loom_compiler::Options {
            trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
            resolver: None, source_id: None, lints: false, pixels: false,
        };
        let word = r##"Text("Slide to confirm").font(size: 20).color("#000000").frame(width: 150, height: 26).mask("shimmer")"##;
        let bar = r##"Rect().fill("#202020").cornerRadius(7).frame(width: 92, height: 14)"##;
        let shows = [
            (word.to_owned(), true),
            (word.replace("shimmer", "thinking"), true),
            (word.replace("#000000", "#00000080"), true),
            (format!(r#"VStack(spacing: 2) {{ {bar} {bar} }}.mask("shimmer")"#), true),
            (format!(r##"ZStack {{ {word} }}.frame(width: 190, height: 60).background("#80c0ff").cornerRadius(20).clip()"##), true),
            (format!("ZStack {{ {word} }}.frame(width: 60, height: 60).cornerRadius(20).clip()"), true),
            (format!("{word}.blur(2)"), false),
            (format!(r#"{word}.blend("multiply")"#), false),
            (format!(r#"ZStack {{ {word} }}.mask("pending")"#), false),
            (word.replace(".mask", r#".contentTransition("fade").mask"#), false),
            (format!(r#"ZStack {{ ZStack {{ {bar} {bar}.offset(x: 9, y: 5) }}.opacity(0.5) }}.mask("shimmer")"#), false),
            (format!(r#"ZStack {{ {} }}.mask("shimmer")"#, bar.replace("#202020", "#2020200d")), false),
        ];
        let places = [(10.5, [0_f32, 0.], [0_f32, 0., 200., 100.]), (12.5, [10.4, 3.2], [60., 0., 70., 100.])];
        let sizes: Vec<_> = (0..4).flat_map(|instance| [150., 200.].map(|available| (instance, available, 150., 26.))).collect();
        for scale in [1_f32, 1.5] {
            for (part, plays) in &shows {
                let source = format!(r##"ZStack {{ Rect().fill("#ffffff").frame(width: 200, height: 100) {part} }}.frame(width: 200, height: 100)"##);
                let document = loom_compiler::compile(&source, &options).unwrap().document.encoded().unwrap();
                let config = text_page_config(f64::from(scale), 0, "Slide to confirm", &sizes);
                let page = loom_bridge::loom_page_open(document.as_ptr(), document.len(), 2, config.as_ptr(), config.len());
                assert_eq!(page.state, 0, "{part}");
                let handle = page.id;
                let surface = Surface { width: 200., height: 100., scale, effects: false };
                let mut capture = Capture::open(200., 100., scale).unwrap();
                capture.render(Revision { session: 1, display: 1, resources: 1 }, DisplayList::default()).unwrap();
                let drawn = |time: f64, is_whole: bool, [x, y]: [f32; 2], [left, top, width, height]: [f32; 4]| {
                    let tick = [b"LPI0".as_slice(), &time.to_le_bytes()].concat();
                    assert_eq!(loom_bridge::loom_page_advance(handle, tick.as_ptr(), tick.len()).state, 0);
                    let mut pages = DesktopPages::default();
                    pages.frame();
                    pages.begin_at(time);
                    stage::cycle::REFUSES.set(is_whole);
                    pages.draw(handle, surface).unwrap();
                    stage::begin(stage::rect(0., 0., 200., 100.), scale);
                    stage::loom_clip_push(left, top, width, height);
                    let placing = Placing { x, y, zoom: 1., opacity: 1., is_flat: true, background: 0 };
                    assert!(pages.place(handle, surface, placing).unwrap());
                    stage::loom_clip_pop();
                    stage::cycle::REFUSES.set(false);
                    (stage::end(), pages.wait(handle, time))
                };
                for (now, at, clip) in places {
                    let (first, wait) = drawn(now, false, at, clip);
                    assert_eq!((first.has_parts(), wait.is_infinite()), (*plays, *plays), "{part} at {scale}");
                    let still = capture.present(first.clone()).unwrap();
                    assert!(still == capture.present(drawn(now, true, at, clip).0).unwrap(), "{part} at {scale} and {at:?}");
                    let mut changes = 0;
                    for step in [0.3, 0.7, 1.1].into_iter().filter(|_| *plays) {
                        let moved = capture.present(first.step(staged_at() + step).unwrap()).unwrap();
                        assert!(moved == capture.present(drawn(now + step, true, at, clip).0).unwrap(), "{part} at {scale} and {at:?} after {step}");
                        changes += usize::from(moved != still);
                    }
                    assert_eq!(changes > 0, *plays, "{part} at {scale}");
                }
                assert!(loom_bridge::loom_bridge_free(handle));
            }
        }
    }

    #[test]
    fn a_loading_light_moves_without_its_page_when_it_is_faded_or_masked() {
        use super::super::{Capture, DisplayList};
        use crate::desktop::{stage, window::{staged_at, tests::text_page_config}};
        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        let options = loom_compiler::Options {
            trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
            resolver: None, source_id: None, lints: false, pixels: false,
        };
        let light = r##".gradient(type: "shimmer", colors: ["#80404040", "#ff202020", "clear"], band: 180, duration: 2.0, within: [0, 0, 200, 100], at: [10, 10])"##;
        let disc = format!("Rect().cornerRadius(25).frame(width: 50, height: 50){light}");
        let line = format!(r##"Rect().frame(width: 90, height: 14){light}.mask {{ Path("M2 7 C8 1 14 1 20 7 C26 13 32 13 40 7 L88 5").border("#ffffff", 1.5).frame(width: 90, height: 14) }}"##);
        let row = format!("ZStack(alignment: .topLeading) {{ {disc}.margin(leading: 10, top: 10) {line}.margin(leading: 70, top: 11) {line}.margin(leading: 70, top: 34) }}.frame(width: 200, height: 70)");
        let late = r##"Rect().frame(width: 50, height: 30).gradient(type: "shimmer", colors: ["#80404040", "#ff202020", "clear"], band: 20, duration: 2.0)"##;
        let shows = [
            (disc.clone(), true),
            (line.clone(), true),
            (format!("ZStack {{ {disc} }}.opacity(0.7)"), true),
            (format!("ZStack {{ {line} }}.opacity(0.7)"), true),
            (format!("{row}.opacity(0.64)"), true),
            (format!("{row}.frame(width: 120, height: 40).opacity(0.3).clip()"), true),
            (format!(r#"{row}.opacity(0.64).transition("|fade/0.1/easeOut")"#), true),
            (format!("ZStack {{ {late} }}.opacity(0.7)"), true),
            (format!("ZStack {{ Rect().fill(\"#30a040\").frame(width: 60, height: 20) {late} }}.opacity(0.7)"), true),
            (format!("ZStack {{ {disc} }}.blur(2)"), false),
            (format!("{line}.blur(2)"), false),
            (format!(r#"{line}.blend("multiply")"#), false),
            (format!("ZStack {{ {line} {line}.offset(x: 9) }}.mask {{ Rect().fill(\"#ffffff\").cornerRadius(6).frame(width: 60, height: 40) }}"), true),
            (format!("ZStack {{ {row}.opacity(0.64) }}.frame(width: 200, height: 90).cornerRadius(8).clip()"), true),
            (format!("ZStack {{ {row}.opacity(0.64) }}.frame(width: 150, height: 60).cornerRadius(20).clip()"), false),
        ];
        let places = [(10.5, [0_f32, 0.], [0_f32, 0., 200., 100.]), (12.5, [10.4, 3.2], [60., 0., 70., 100.])];
        let mut report = String::new();
        for (scale, effects) in [(1_f32, true), (1.5, true), (1., false), (1.5, false)] {
            for (part, plays) in &shows {
                let plays = *plays && (effects || !part.contains(".mask"));
                let source = format!(r##"ZStack {{ Rect().fill("#ffffff").frame(width: 200, height: 100) {part} }}.frame(width: 200, height: 100)"##);
                let document = loom_compiler::compile(&source, &options).unwrap().document.encoded().unwrap();
                let config = text_page_config(f64::from(scale), 0, "", &[]);
                let page = loom_bridge::loom_page_open(document.as_ptr(), document.len(), 2, config.as_ptr(), config.len());
                assert_eq!(page.state, 0, "{part}");
                let handle = page.id;
                let surface = Surface { width: 200., height: 100., scale, effects };
                let mut capture = Capture::open(200., 100., scale).unwrap();
                capture.render(Revision { session: 1, display: 1, resources: 1 }, DisplayList::default()).unwrap();
                let drawn = |time: f64, is_whole: bool, [x, y]: [f32; 2], [left, top, width, height]: [f32; 4]| {
                    let tick = [b"LPI0".as_slice(), &time.to_le_bytes()].concat();
                    assert_eq!(loom_bridge::loom_page_advance(handle, tick.as_ptr(), tick.len()).state, 0);
                    let mut pages = DesktopPages::default();
                    pages.frame();
                    pages.begin_at(time);
                    stage::cycle::REFUSES.set(is_whole);
                    pages.draw(handle, surface).unwrap();
                    stage::begin(stage::rect(0., 0., 200., 100.), scale);
                    stage::loom_clip_push(left, top, width, height);
                    let placing = Placing { x, y, zoom: 1., opacity: 1., is_flat: true, background: 0 };
                    assert!(pages.place(handle, surface, placing).unwrap());
                    stage::loom_clip_pop();
                    stage::cycle::REFUSES.set(false);
                    (stage::end(), pages.wait(handle, time))
                };
                for (now, at, clip) in places {
                    let (first, wait) = drawn(now, false, at, clip);
                    let still = capture.present(first.clone()).unwrap();
                    let (mut same, mut changes) = (usize::from(still == capture.present(drawn(now, true, at, clip).0).unwrap()), 0);
                    for step in [0.3, 0.7, 1.1].into_iter().filter(|_| first.has_parts()) {
                        let moved = first.step(staged_at() + step).map(|scene| capture.present(scene).unwrap());
                        same += usize::from(moved.as_ref() == Some(&capture.present(drawn(now + step, true, at, clip).0).unwrap()));
                        changes += usize::from(moved.is_some_and(|moved| moved != still));
                    }
                    let is_right = if plays { first.has_parts() && wait.is_infinite() && same == 4 && changes > 0 } else { !first.has_parts() && (!effects || !wait.is_infinite() || part.ends_with("cornerRadius(20).clip()")) && same == 1 };
                    if !is_right { report += &format!("{part:.60}…{} at {scale} {effects} {at:?}: parts {} wait {wait:.3} same {same} changes {changes}\n", &part[part.len().saturating_sub(40)..], first.has_parts()); }
                }
                assert!(loom_bridge::loom_bridge_free(handle));
            }
        }
        crate::desktop::glass::reset();
        assert!(report.is_empty(), "\n{report}");
    }

    #[cfg(feature = "capture")]
    fn check_dust_composite(effect: &str, blink: Option<f64>) {
        use super::super::{Capture, DisplayList};
        use crate::desktop::window::{staged_at, tests::page_config, with_dust_pages};
        let _guard = exclusive();
        let options = loom_compiler::Options {
            trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
            resolver: None, source_id: None, lints: false, pixels: false,
        };
        let empty = blink == Some(0.75);
        let marker = if blink.is_some() { r#"Media("tick").frame(width: 8, height: 8).offset(x: 70)"# } else { "" };
        let source = format!(r##"ZStack {{
            Rect().fill("#ffffff").frame(width: 200, height: 100)
            {marker}
            ZStack {{ Media("dust").frame(width: 100, height: 80) }}.frame(width: 100, height: 80){effect}
        }}.frame(width: 200, height: 100)"##);
        let document = loom_compiler::compile(&source, &options).unwrap().document.encoded().unwrap();
        let config = page_config(1., 0, &[]);
        let handle = loom_bridge::loom_page_open(document.as_ptr(), document.len(), 2, config.as_ptr(), config.len()).id;
        let mut capture = Capture::open(200., 100., 1.).unwrap();
        capture.render(Revision { session: 1, display: 1, resources: 1 }, DisplayList::default()).unwrap();
        let word = loom_render::word_dust::HostedWord { rect: [0., 0., 64., 32.], births: 800., stream: 1, from: if empty { 0.75 } else { 0. }, until: 1. };
        let mut pages = DesktopPages::default();
        pages.frame();
        let now = staged_at();
        pages.begin_at(now);
        if let Some(age) = blink { pages.blink("tick", 0x0000ffff, now - age, 0.5); }
        assert!(pages.dust("dust", [100., 80.], 0xff0000ff, 0.75, false, word));
        use crate::desktop::stage;
        stage::begin(stage::rect(0., 0., 200., 100.), 1.);
        let surface = Surface { width: 200., height: 100., scale: 1., effects: false };
        let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: true, background: 0 };
        assert!(pages.place(handle, surface, placing).unwrap());
        let first = stage::end();
        assert!(first.next_turn().is_some());
        with_dust_pages(pages, || {
            let red = |image: &image::RgbaImage| image.pixels().any(|pixel| pixel[0] > pixel[1]);
            let original = capture.present(first.clone()).unwrap();
            assert_eq!(red(&original), !empty, "initial image of {effect}");
            let moved = first.step(now + 0.25).unwrap();
            let next = capture.present(moved.clone()).unwrap();
            assert!(red(&next), "second image of {effect}");
            assert!(original != next);
            let clear = moved.step(now + 1.5).unwrap();
            assert_eq!(clear.dust_tick(), None);
            let final_image = capture.present(clear.clone()).unwrap();
            assert!(!red(&final_image));
            if blink.is_some() {
                let later = capture.present(clear.step(now + 2.1).unwrap()).unwrap();
                assert!(later != final_image);
                assert!(!red(&later));
            } else {
                assert_eq!(clear.next_turn(), None);
            }
        });
        assert!(loom_bridge::loom_bridge_free(handle));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn hosted_dust_moves_and_clears_inside_a_blend() {
        check_dust_composite(r#".blend("multiply")"#, None);
    }

    #[cfg(feature = "capture")]
    #[test]
    fn hosted_dust_moves_and_clears_under_a_blur() {
        check_dust_composite(".blur(2)", None);
    }

    #[cfg(feature = "capture")]
    #[test]
    fn hosted_dust_moves_and_clears_under_a_rounded_clip() {
        check_dust_composite(".cornerRadius(36).clip()", None);
    }

    #[cfg(feature = "capture")]
    #[test]
    fn hosted_dust_appears_after_an_initially_hidden_blink() {
        check_dust_composite(".blur(2)", Some(0.75));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn hosted_dust_expiry_does_not_stop_a_neighboring_blink() {
        check_dust_composite(".blur(2)", Some(0.));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_cut_arc_next_to_a_blink_still_needs_its_page() {
        use crate::desktop::window::tests::open_page;
        let _guard = exclusive();
        let handle = open_page(concat!(
            "4c4f4f4d04000300047469636b0a746f704c656164696e67000000000004200005760000770003080a0003500b000350",
            "2c000310000200040a0003500b000350130003282a000201001700041d0005010a0003080b0003182c0003a001000200",
            "01020005020201020300000700",
        ), 1., false, false);
        let time = 10.15_f64;
        let tick = [b"LPI0".as_slice(), &time.to_le_bytes()].concat();
        assert_eq!(loom_bridge::loom_page_advance(handle, tick.as_ptr(), tick.len()).state, 0);
        let mut pages = DesktopPages::default();
        pages.frame();
        pages.begin_at(time);
        pages.blink("tick", 0xff0000ff, 10., 0.5);
        pages.draw(handle, Surface { width: 200., height: 100., scale: 1., effects: false }).unwrap();
        let scene = pages.last().unwrap().presenter.scene.as_ref().unwrap();
        assert!(scene.has_parts() && scene.arcs().is_empty());
        assert!(pages.wait(handle, time).is_finite());
        assert!(loom_bridge::loom_bridge_free(handle));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_named_effect_holds_its_picture_while_the_page_moves_it() {
        use crate::desktop::window::tests::open_page;
        use loom_render::runtime::effects::{Options, Plan, Running};
        let _guard = exclusive();
        let handle = open_page("4c4f4f4d0400030007236666303030300723303066663030000000000004110003110005010a00033c0b00033c00020001a400020100110003110005020a00033c0b00033c000100000201020300000700", 1., false, false);
        let source = loom_render::Frame { x: 0., y: 0., width: 40., height: 40. };
        let target = loom_render::Frame { x: 100., ..source };
        let plan = Plan::fly(source, target, &Options::default()).unwrap();
        let running = [Running::new(1 << 63 | 9, "sticker", plan, 0.)];
        let mut native = NativePage::default();
        let decoded = resources::DecodedPicture::rgba(2, 1, &[128; 8]).unwrap();
        ASKED.set(0);
        READY.take();
        loom_host_page_image_source(Some(answer));
        loom_bridge::with_page_snapshot(handle, |snapshot| {
            let at = |frame_seconds| Snapshot { effects: &running, frame_seconds, seconds: 0., ..snapshot };
            let mut shown = Vec::new();
            NativePage::play_effects(&mut native.players, &mut native.pictures, &mut shown, &at(0.), false);
            assert!(shown.is_empty());
            READY.set(HostPicture { id: decoded.handle().unwrap(), width: 40., height: 20., ..Default::default() });
            native.pictures.forget_checks();
            NativePage::play_effects(&mut native.players, &mut native.pictures, &mut shown, &at(0.), false);
            assert_eq!(shown.len(), 1);
            assert_eq!(shown[0].image, loom_render::Frame { x: 0., y: 10., width: 40., height: 20. });
            let asked = ASKED.get();
            let now = plan.duration / 2.;
            NativePage::play_effects(&mut native.players, &mut native.pictures, &mut shown, &at(now), false);
            assert_eq!(shown.len(), 2);
            assert_eq!(shown[1].shape.frame, plan.frame_at(now));
            assert_eq!(shown[1].handle, shown[0].handle);
            assert_eq!(ASKED.get(), asked);
            let changed = resources::DecodedPicture::rgba(1, 2, &[32; 8]).unwrap();
            READY.set(HostPicture { id: changed.handle().unwrap(), width: 20., height: 40., ..Default::default() });
            crate::desktop::media::named_pictures::loom_host_page_registered_image_changed();
            NativePage::play_effects(&mut native.players, &mut native.pictures, &mut shown, &at(now), false);
            assert_eq!(shown.len(), 3);
            assert_eq!(shown[2].handle, changed.handle().unwrap());
            assert_eq!(shown[2].shape.frame, shown[1].shape.frame);
            assert_eq!(ASKED.get(), asked + 1);
        }).unwrap();
        loom_host_page_image_source(None);
        READY.take();
        assert!(loom_bridge::loom_bridge_free(handle));
    }

    #[cfg(feature = "capture")]
    fn flight(name: &str, tint: &str, is_tintable: bool) -> Vec<[[u8; 4]; 2]> {
        use super::super::{Capture, Display, DisplayLayer, Op, RuntimeFrame};
        use crate::desktop::{media::frame_pictures::{loom_frames_deliver, loom_frames_opened, loom_frames_take_ask}, window::tests::text_page_config};
        use loom_compiler::{Options, Trust, libraries::Libraries};
        let source = format!(r##"import effects
            on fly() {{ effects.fly("{name}", [10, 30, 40, 40], "target", ["duration": 1, "elevation": 0, "scale": 1{tint}]) }}
            ZStack(alignment: .topLeading) {{
                VStack(spacing: 0) {{ Spacer().frame(width: 40, height: 40).id("target") }}.padding(top: 30, leading: 150)
            }}.fillWidth().fillHeight()"##);
        let options = Options { trust: Trust::App, prelude: None, libraries: &Libraries::standard(), resolver: None, source_id: None, lints: false, pixels: false };
        let document = loom_compiler::compile(&source, &options).unwrap().document.encoded().unwrap();
        let config = text_page_config(1., 4096 | 4194304, "", &[]);
        let page = loom_bridge::loom_page_open(document.as_ptr(), document.len(), 2, config.as_ptr(), config.len());
        assert_eq!(page.state, 0);
        let int = |n: i64| [vec![3], n.to_le_bytes().to_vec()].concat();
        let text = |s: &str| [vec![5], (s.len() as u32).to_le_bytes().to_vec(), s.as_bytes().to_vec()].concat();
        let list = |items: &[Vec<u8>]| [vec![6], (items.len() as u32).to_le_bytes().to_vec(), items.concat()].concat();
        let advance = |packet: &[u8]| {
            let reply = loom_bridge::loom_page_advance(page.id, packet.as_ptr(), packet.len());
            assert_eq!(reply.state, 0);
            if reply.id != 0 { assert!(loom_bridge::loom_bridge_free(reply.id)); }
        };
        let tick = |time: f64| advance(&[b"LPI0".as_slice(), &time.to_le_bytes()].concat());
        let answer = || loop {
            let mut key = [0u8; 16];
            let ask = loom_frames_take_ask(key.as_mut_slice().into());
            match ask.kind {
                0 => return,
                1 => loom_frames_opened(key[..ask.key_length as usize].into(), 40, 40, 60, 10, is_tintable),
                2 => {
                    let half = ask.width as usize / 2;
                    let row = [[0, 255, 0, 255].repeat(half), [0, 128, 0, 128].repeat(ask.width as usize - half)].concat();
                    let pixels = row.repeat(ask.height as usize * ask.count as usize);
                    assert!(loom_frames_deliver(ask, ask.width * 4, pixels.as_slice().into()));
                }
                _ => {}
            }
        };
        let binding = list(&[text("effects.fly"), int(1), int(0), int(3), int(4)]);
        advance(&[b"LPS1LPI1".to_vec(), list(&[text("bindings"), list(&[binding])])].concat());
        tick(10.);
        let event = list(&[int(1), text("fly"), list(&[])]);
        advance(&[b"LPS1LPI1".to_vec(), list(&[text("send"), [vec![4], 10f64.to_le_bytes().to_vec()].concat(), event])].concat());
        let viewport = loom_render::Frame { x: 0., y: 0., width: 200., height: 100. };
        let mut display = Display::default();
        display.layers.push(DisplayLayer { element: 0, instance: 0, frame: viewport, clip: viewport, opacity: 1., ops: 0 });
        display.ops.push(Op::Fill { frame: viewport, color: [0., 0., 0., 1.], radius: 0., ellipse: false });
        let mut native = NativePage::default();
        let mut capture = Capture::open(200., 100., 1.).unwrap();
        let mut play = || {
            let mut shown = Vec::new();
            loom_bridge::with_page_snapshot(page.id, |page| NativePage::play_effects(&mut native.players, &mut native.pictures, &mut shown, &page, false)).unwrap();
            shown
        };
        play();
        let mut seen = Vec::new();
        for (index, time) in [10.05, 10.5, 10.95].into_iter().enumerate() {
            tick(time);
            for _ in 0..3 {
                answer();
                play();
            }
            let shown = play();
            assert_eq!(shown.len(), 1, "{name} at {time}");
            let resources = Prepared { departing_pictures: &shown, ..Default::default() };
            let revision = Revision { session: 1, display: 1, resources: index as u64 + 1 };
            let frame = capture.render(revision, RuntimeFrame { display: &display, resources: &resources }).unwrap().unwrap();
            let left = shown[0].image.x as u32;
            seen.push([left + 10, left + 30].map(|x| frame.get_pixel(x, 50).0));
        }
        tick(11.1);
        assert!(play().is_empty());
        assert!(loom_bridge::loom_bridge_free(page.id));
        seen
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_flight_keeps_its_tint_and_the_alpha_of_its_frames_from_start_to_end() {
        let _guard = exclusive();
        let (green, red) = ([[0, 255, 0, 255], [0, 128, 0, 255]], [[255, 0, 0, 255], [128, 0, 0, 255]]);
        for mode in ["still", "loop", "once"] {
            let name = format!("frames:{mode}:{mode}");
            assert_eq!(flight(&name, "", true), [green; 3], "{mode}");
            assert_eq!(flight(&name, r##", "tint": "#ff0000""##, true), [red; 3], "{mode}");
            assert_eq!(flight(&name, r#", "tint": "nowhere""#, true), [green; 3], "{mode}");
            assert_eq!(flight(&name, r#", "tint": "clear""#, true), [green; 3], "{mode}");
        }
        assert_eq!(flight("frames:photo:loop", r##", "tint": "#ff0000""##, false), [green; 3]);
    }

    #[test]
    fn a_running_effect_is_left_out_of_the_public_scene_of_a_protected_page() {
        use crate::desktop::window::tests::open_page;
        use loom_render::runtime::effects::{Options, Plan, Running};
        let _guard = exclusive();
        let handle = open_page("4c4f4f4d0400030007236666303030300723303066663030000000000004110003110005010a00033c0b00033c00020001a400020100110003110005020a00033c0b00033c000100000201020300000700", 1., false, false);
        let plan = Plan::play(loom_render::Frame { x: 0., y: 0., width: 60., height: 60. }, &Options::default(), false).unwrap();
        let running = [Running::new(1 << 63 | 9, "frames:fx:loop", plan, 0.)];
        loom_bridge::with_page_snapshot(handle, |s| {
            let own = Snapshot { effects: &running, ..s };
            assert_eq!(protection::snapshot(&own, None).effects.len(), 1);
            assert!(protection::snapshot(&own, Some(own.display)).effects.is_empty());
        }).unwrap();
        assert!(loom_bridge::loom_bridge_free(handle));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_guarded_group_only_reaches_a_confirmed_surface() {
        use crate::desktop::window::tests::open_page;
        let _guard = exclusive();
        let handle = open_page("4c4f4f4d0400030007236666303030300723303066663030000000000004110003110005010a00033c0b00033c00020001a400020100110003110005020a00033c0b00033c000100000201020300000700", 1., false, false);
        let surface = Surface { width: 200., height: 100., scale: 1., effects: false };
        let mut pages = DesktopPages::default();
        for (step, covered) in [false, true, true, false, false, true, false].into_iter().enumerate() {
            if step == 2 {
                let config = crate::desktop::window::tests::page_config(2., 0, &[]);
                assert_eq!(loom_bridge::loom_page_advance(handle, config.as_ptr(), config.len()).state, 0);
                loom_bridge::with_page_snapshot(handle, |s| {
                    assert!(s.display.drawing().is_some() && s.display.layers.is_empty());
                }).unwrap();
            }
            pages.frame();
            pages.confirm_shield(covered);
            pages.draw(handle, surface).unwrap();
            assert!(pages.is_guarded());
            let (scene, source) = pages.finish_frame(Scene::default(), |_| None);
            assert!(source.is_none());
            let colors = scene.items().iter().filter_map(|item| match &item.shape {
                Shape::Quad(_, _, super::super::Fill::Solid(color), ..) => Some(*color),
                _ => None,
            }).collect::<Vec<_>>();
            assert!(colors.contains(&super::super::rgba(0x00ff00ff).into()), "{colors:?}");
            assert_eq!(colors.contains(&super::super::rgba(0xff0000ff).into()), covered, "{colors:?}");
        }
        assert!(loom_bridge::loom_bridge_free(handle));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_group_reused_for_a_private_row_keeps_its_public_neighbor() {
        use crate::desktop::window::tests::{open_page, page_config};
        let _guard = exclusive();
        let handle = open_page("4c4f4f4d040004000468656c64072366663030303007233030666630300001010100010101000005110003110005020a00033c0b00033c00020001a401000100110003110005030a00033c0b00033c00020001160004000000000000e83f01020100000201030400000700", 1., false, false);
        let mut pages = DesktopPages::default();
        for held in [true, false, true, true, false] {
            let mut config = page_config(1., 0, &[]);
            config.truncate(config.len() - 10);
            config.extend([6, 1, 0, 0, 0, 6, 3, 0, 0, 0]);
            config.extend([3, 0, 0, 0, 0, 0, 0, 0, 0].repeat(2));
            config.extend([if held { 2 } else { 1 }, 6, 0, 0, 0, 0]);
            assert_eq!(loom_bridge::loom_page_advance(handle, config.as_ptr(), config.len()).state, 0);
            pages.frame();
            pages.draw(handle, Surface { width: 200., height: 100., scale: 1., effects: false }).unwrap();
            assert_eq!(pages.is_guarded(), held);
            let (scene, _) = pages.finish_frame(Scene::default(), |_| None);
            assert!(!scene.items().is_empty());
            let private = scene.items().iter().any(|item| matches!(&item.shape,
                Shape::Quad(_, _, super::super::Fill::Solid(color), ..) if *color == super::super::rgba(0xff0000ff).into()));
            assert_eq!(private, !held);
        }
        assert!(loom_bridge::loom_bridge_free(handle));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn guarded_rows_keep_their_viewport_when_scrolling() {
        use crate::desktop::window::tests::{open_page, page_config};
        let _guard = exclusive();
        let handle = open_page(concat!(
            "4c4f4f4d04000200072366663030303000000002010200050200000308060400030006050005110003110005010a0003",
            "500b00030800020001a4010101001000022700063c03000302030403060308030a030c030e0310031203140316031803",
            "1a031c031e03200322032403260328032a032c032e03300332033403360338033a033c033e0340034203440346034803",
            "4a034c034e03500352035403560358035a035c035e03600362036403660368036a036c036e0370037203740376280100",
            "01010000010100030001020c000001030400000700",
        ), 1., false, false);
        let mut pages = DesktopPages::default();
        for covered in [false, true, false] {
            for distance in [20_i64, -20] {
                let mut config = page_config(1., 0, &[]);
                config.truncate(config.len() - 5);
                config.extend([6, 1, 0, 0, 0, 6, 2, 0, 0, 0]);
                for n in [0, distance] { config.push(3); config.extend(n.to_le_bytes()); }
                assert_eq!(loom_bridge::loom_page_advance(handle, config.as_ptr(), config.len()).state, 0);
                pages.frame();
                pages.confirm_shield(covered);
                pages.draw(handle, Surface { width: 200., height: 100., scale: 1., effects: false }).unwrap();
                assert!(pages.is_guarded());
                let (scene, _) = pages.finish_frame(Scene::default(), |_| None);
                let shown = scene.items().iter().filter(|item| matches!(&item.shape,
                    Shape::Quad(_, _, super::super::Fill::Solid(color), ..) if *color == super::super::rgba(0xff0000ff).into())).count();
                assert_eq!(shown, if covered { 25 } else if distance > 0 { 19 } else { 18 });
            }
        }
        assert!(loom_bridge::loom_bridge_free(handle));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn only_a_rejected_surface_can_reuse_the_last_public_scene() {
        use crate::desktop::window::tests::open_page;
        let _guard = exclusive();
        let handle = open_page("4c4f4f4d0400020007233030666630300000000000011100030a0003a0010b00033011000501000000000700", 1., false, false);
        let surface = Surface { width: 200., height: 100., scale: 1., effects: false };
        let mut pages = DesktopPages::default();
        pages.frame();
        pages.draw(handle, surface).unwrap();
        let (original, source) = pages.finish_frame(Scene::default(), |_| None);
        assert!(original.len() > 0 && source.is_some());
        for _ in 0..2 {
            pages.frame();
            let error = pages.draw(handle, Surface { scale: 0., ..surface }).unwrap_err();
            assert_eq!(error, Error::Surface);
            pages.failed(handle, error);
            let (held, key) = pages.finish_frame(Scene::default(), |candidate| (Some(candidate) == source).then(|| original.clone()));
            assert!(held.looks_like(&original));
            assert_eq!(key, source);
        }
        assert_eq!(pages.failures[&handle].2, 2);
        pages.failed(0, Error::Resource);
        pages.failed(handle, Error::Surface);
        assert_eq!(pages.failures[&handle].2, 3);
        use crate::desktop::stage;
        let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: false, background: 0 };
        pages.frame();
        stage::begin(stage::rect(0., 0., 200., 100.), 1.);
        assert!(pages.place(handle, surface, placing).unwrap());
        let scene = stage::end();
        let (stage, source) = pages.finish_frame(scene, |_| None);
        assert!(stage.len() > 0 && source.is_some());
        pages.frame();
        let error = pages.place(handle, Surface { scale: 0., ..surface }, placing).unwrap_err();
        pages.failed(handle, error);
        let (held, _) = pages.finish_frame(Scene::default(), |key| (source == Some(key)).then(|| stage.clone()));
        assert!(held.looks_like(&stage));
        pages.frame();
        pages.draw(handle, surface).unwrap();
        assert!(!pages.failures.contains_key(&handle));
        pages.pages[pages.last.unwrap()].2.root.guarded = true;
        assert!(pages.finish_frame(Scene::default(), |_| unreachable!()).1.is_none());
        pages.frame();
        assert_eq!(pages.finish_frame(Scene::default(), |_| unreachable!()).0.len(), 0);
        assert!(loom_bridge::loom_bridge_free(handle));
        pages.frame();
        let error = pages.draw(handle, Surface { scale: 0., ..surface }).unwrap_err();
        pages.failed(handle, error);
        assert_eq!(pages.finish_frame(Scene::default(), |_| unreachable!()).0.len(), 0);
    }

    #[cfg(feature = "capture")]
    #[test]
    fn repeated_page_tracks_reuse_the_scene_until_their_view_ranges_change() {
        use crate::desktop::{stage::{self, navigation::{LoomPageTrack, test_track}}, window::tests::page_config};
        use loom_compiler::{Options, Trust, libraries::Libraries};
        let _guard = exclusive();
        let source = r##"ZStack(alignment: .topLeading) {
            Rect().fill("#ff0000").frame(width: 100, height: 60)
            Rect().fill("#00ff00").frame(width: 60, height: 100)
        }.fillWidth().fillHeight()"##;
        let options = Options { trust: Trust::App, prelude: None, libraries: &Libraries::standard(), resolver: None, source_id: None, lints: false, pixels: false };
        let bytes = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
        let config = page_config(1., 0, &[]);
        let page = loom_bridge::loom_page_open(bytes.as_ptr(), bytes.len(), 2, config.as_ptr(), config.len());
        assert_eq!(page.state, 0);
        let surface = Surface { width: 200., height: 100., scale: 1., effects: true };
        let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: false, background: 0 };
        let mut pages = DesktopPages::default();
        let mut draw = |order: [usize; 2], time| {
            pages.frame();
            stage::begin(stage::rect(0., 0., 200., 100.), 1.);
            for (index, first) in order.into_iter().enumerate() {
                let spec = LoomPageTrack { view: index as u64, first, end: first + 1, views: 2, tracks: 2,
                    width: 200., height: 100., time, ..Default::default() };
                assert!(test_track(spec, [40., 200.][index], 0., 1.));
            }
            assert!(pages.place(page.id, surface, placing).unwrap());
            let cuts = stage::stage(|s| s.navigation.marks.clone());
            let frame = pages.last().unwrap().presenter.scene.as_ref().unwrap().frame.clone().unwrap();
            let _ = pages.finish_frame(stage::end(), |_| None);
            (cuts, frame)
        };
        let (first, start) = draw([0, 1], 10.);
        let (same, moved) = draw([0, 1], 10.1);
        let (flipped, back) = draw([1, 0], 10.2);
        assert!(!first.is_empty());
        assert_eq!(same, first);
        assert!(std::rc::Rc::ptr_eq(&start, &moved));
        assert_ne!(flipped, first);
        assert!(!std::rc::Rc::ptr_eq(&start, &back));
        assert!(loom_bridge::loom_bridge_free(page.id));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn the_log_counts_the_layout_of_a_page_and_its_copy() {
        use crate::desktop::{frame_log, stage, window::tests::open_page};
        let _guard = exclusive();
        frame_log::system::open(true);
        let handle = open_page("4c4f4f4d0400020007233030666630300000000000011100030a0003a0010b00033011000501000000000700", 1., false, false);
        let surface = Surface { width: 200., height: 100., scale: 1., effects: false };
        let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: false, background: 0 };
        let mut pages = DesktopPages::default();
        let logged = [(); 2].map(|_| {
            pages.frame();
            stage::begin(stage::rect(0., 0., 200., 100.), 1.);
            assert!(pages.place(handle, surface, placing).unwrap());
            assert_eq!(pages.finish_frame(stage::end(), |_| None).0.len(), 1);
            frame_log::shown(None);
            frame_log::system::lines().concat()
        });
        frame_log::system::open(false);
        assert!(loom_bridge::loom_bridge_free(handle));
        assert_eq!(logged, ["[] m=1 a=1 r=1 e=0 p=1 d=-1", "[] m=0 a=0 r=0 e=0 p=1 d=-1"]);
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_shader_without_its_image_still_draws() {
        use super::super::{Capture, Input};
        let _guard = exclusive();
        let source = r#"
        shader framed """
        LOOM_INSTANCE(framed) { return inputs.sample0(instance.cellUV) + half4(0, 0, 1, 1) * half(instance.cellRect.z); }
        """
        MetalView("framed", instances: [["x": 8, "y": 8, "width": 16, "height": 16, "cell": 1]], textures: [["asset": "missing", "grid": [2, 1]]]).frame(width: 16, height: 16)"#;
        let options = loom_compiler::Options {
            trust: loom_compiler::Trust::App, prelude: None, libraries: &loom_compiler::libraries::Libraries::standard(),
            resolver: None, source_id: None, lints: false, pixels: false,
        };
        let bytes = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
        for scale in [1., 2.] {
            let mut surface = PageSurface { viewport: Size { width: 16., height: 16. }, ..Default::default() };
            surface.grid.backing = scale;
            let mut page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut DesktopMeasurer::new(scale)).unwrap();
            page.set_scene_only(true);
            let mut native = NativePage::default();
            let snapshot = page.snapshot().unwrap();
            native.prepare(&snapshot, |_| false).unwrap();
            assert!(native.scenes.awaits());
            let scene = native.resources.scene(&snapshot, Prepared::default());
            let mut window = Capture::open(16., 16., scale as f32).unwrap();
            window.render(scene.revision(), Input::Runtime(scene.frame())).unwrap();
            assert!(window.expose().unwrap().pixels().all(|pixel| pixel.0 == [0, 0, 255, 255]));
        }
    }

    #[test]
    fn a_picture_that_comes_later_is_asked_for_again_and_drawn() {
        let _guard = exclusive();
        let hex = "4c4f4f4d040002000572697665720000000000020400031d0005010a0003500b000350000200020a0003500b00035001000100000700";
        let bytes: Vec<_> = (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap()).collect();
        let surface = PageSurface { viewport: Size { width: 40., height: 40. }, ..Default::default() };
        let page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut DesktopMeasurer::new(1.)).unwrap();
        let snapshot = page.snapshot().unwrap();
        let (mut native, mut presenter) = (NativePage::default(), Presenter::default());
        let mut show = || {
            let again = native.asks_again();
            native.prepare(&snapshot, |_| false).unwrap();
            let scene = native.resources.scene(&snapshot, Prepared::default()).with_scene_generation(native.generation());
            let screen = Surface { width: 40., height: 40., scale: 1., effects: false };
            presenter.update(screen, scene.revision(), scene.frame()).unwrap();
            let items = presenter.scene.as_ref().unwrap().items();
            (again, items.iter().filter(|item| matches!(item.shape, Shape::Image(_))).count())
        };
        loom_host_page_image_source(Some(answer));
        let before = [show(), show()];
        let decoded = resources::DecodedPicture::rgba(2, 2, &[128; 16]).unwrap();
        READY.set(HostPicture { id: decoded.handle().unwrap(), width: 40., height: 40., ..Default::default() });
        let after = [show(), show()];
        loom_host_page_image_source(None);
        READY.take();
        assert_eq!(before, [(false, 0), (false, 0)]);
        assert_eq!(after, [(true, 1), (false, 1)]);
    }

    #[test]
    fn a_picture_that_comes_while_its_page_changes_is_drawn_in_that_frame() {
        let _guard = exclusive();
        let image = bytes("4c4f4f4d040002000572697665720000000000020400031d0005010a0003500b000350000200020a0003500b00035001000100000700");
        let media = [&b"LOOM\x04\0\x02\0\x16lottie:data:mock:still\0\0\0\0\0\x01"[..], &[loom_render::Kind::Media as u8, 0, 1, 29, 0, 5, 1, 0, 0, 0, 0, 7, 0]].concat();
        let decoded = resources::DecodedPicture::rgba(2, 2, &[128; 16]).unwrap();
        let picture = HostPicture { id: decoded.handle().unwrap(), width: 40., height: 40., ..Default::default() };
        let mut host = DesktopMeasurer::new(1.);
        let shown = [image, media].map(|document| {
            loom_host_page_image_source(Some(answer));
            let mut page = Page::open_bytes(&document, Trust::App, &[], &[], window(), &mut host).unwrap();
            let mut native = NativePage::default();
            let mut show = |snapshot: Snapshot<'_, '_>| {
                native.asks_at(Revision::from(&snapshot));
                native.prepare(&snapshot, |_| false).unwrap();
                (Revision::from(&snapshot), [native.pictures.missing.len(), native.slots.len()])
            };
            show(page.snapshot().unwrap());
            let before = show(page.snapshot().unwrap());
            READY.set(picture);
            let taller = PageSurface { viewport: Size { width: 100., height: 240. }, ..window() };
            let after = show(page.step(&[], &[], taller, &mut host).unwrap());
            loom_host_page_image_source(None);
            READY.take();
            assert_ne!(before.0, after.0);
            [before.1, after.1]
        });
        assert_eq!(shown, [[[1, 0], [0, 0]], [[0, 0], [0, 1]]]);
    }

    #[cfg(feature = "capture")]
    #[test]
    fn a_picture_that_comes_between_the_parts_of_a_page_is_drawn_in_the_next_frame() {
        use crate::desktop::{stage, window::tests::open_page};
        let _guard = exclusive();
        let handle = open_page("4c4f4f4d0400040005526976657207236666303030300a746f704c656164696e670000000000031700031d0005010a0003500b00035000110004110005020a0003280b000328c9000200020003020005030a0003a0010b0003a0010200010200000700", 1., false, false);
        let surface = Surface { width: 200., height: 100., scale: 1., effects: false };
        let placing = Placing { x: 0., y: 0., zoom: 1., opacity: 1., is_flat: false, background: 0 };
        let mut pages = DesktopPages::default();
        let mut show = |arrives: Option<HostPicture>| {
            pages.frame();
            stage::begin(stage::rect(0., 0., 200., 100.), 1.);
            for part in 0..3 {
                if part == 1 && let Some(picture) = arrives { READY.set(picture); }
                pages.begin_at(0.);
                pages.split(Split { part, holds: 6 });
                pages.place(handle, surface, placing).unwrap();
            }
            stage::end().items().iter().filter(|item| matches!(item.shape, Shape::Image(_))).count()
        };
        loom_host_page_image_source(Some(answer));
        let before = show(None);
        let decoded = resources::DecodedPicture::rgba(2, 2, &[128; 16]).unwrap();
        let during = show(Some(HostPicture { id: decoded.handle().unwrap(), width: 40., height: 40., ..Default::default() }));
        let after = [show(None), show(None)];
        loom_host_page_image_source(None);
        READY.take();
        assert!(loom_bridge::loom_bridge_free(handle));
        assert_eq!((before, during, after), (0, 0, [1; 2]));
    }

    #[test]
    fn a_picture_fades_in_alone_when_the_one_before_it_never_came() {
        use loom_render::{list::Layer, runtime::{PageEvent, SlotId, StateInput}};
        let _guard = exclusive();
        let document = bytes("4c4f4f4d04000300046e616d65066c6174653a310001010502000101010000010400041d01000a0003500b0003507f000314000000000700");
        let decoded = resources::DecodedPicture::rgba(2, 2, &[128; 16]).unwrap();
        let picture = HostPicture { id: decoded.handle().unwrap(), width: 40., height: 40., ..Default::default() };
        let play = |first: &str, answers: [HostPicture; 5]| {
            loom_host_page_image_source(Some(answer));
            let mut host = DesktopMeasurer::new(1.);
            let mut page = Page::open_bytes(&document, Trust::App, &[], &[], window(), &mut host).unwrap();
            let mut native = NativePage::default();
            let shown = [first, first, "late:2", "late:2", "late:2"].iter().zip(answers).zip(0..).map(|((name, answer), second)| {
                READY.set(answer);
                let surface = PageSurface { now: f64::from(second) * 2., ..window() };
                let snapshot = page.step(&[PageEvent::Set(SlotId(0), StateInput::Text(name))], &[], surface, &mut host).unwrap();
                native.asks_at(Revision::from(&snapshot));
                native.prepare(&snapshot, |_| false).unwrap();
                let [layer] = &snapshot.display.layers[..] else { panic!() };
                let list = native.resources.images.drawing(layer, Revision::from(&snapshot)).unwrap();
                let progress = list.layers.iter().find_map(|layer| match layer {
                    Layer::CrossFade { progress, .. } => Some((progress * 1e4).round()),
                    _ => None,
                });
                (list.pictures.len(), progress)
            }).collect::<Vec<_>>();
            loom_host_page_image_source(None);
            READY.take();
            shown
        };
        let waits = HostPicture::default();
        let late = play("late:1", [waits, waits, waits, picture, picture]);
        assert_eq!(late, play("", [waits, waits, waits, picture, picture]));
        assert_eq!(late[2..].iter().map(|shown| shown.0).collect::<Vec<_>>(), [0, 1, 1]);
        let both = play("late:1", [picture; 5]);
        assert_eq!(both, [(1, None), (1, None), (1, None), (2, Some(2000.)), (2, Some(4000.))]);
    }

    struct Rows<'a> {
        page: Page<'a>,
        host: DesktopMeasurer,
        native: NativePage,
        presenter: Presenter,
        now: f64,
    }

    struct Frame {
        asks_again: bool,
        asked: usize,
        kept: usize,
        pictures: std::collections::HashSet<gpui::ImageId>,
    }

    fn window() -> PageSurface {
        PageSurface { viewport: Size { width: 100., height: 200. }, ..Default::default() }
    }

    impl<'a> Rows<'a> {
        fn open(bytes: &'a [u8]) -> Self {
            let mut host = DesktopMeasurer::new(1.);
            let mut page = Page::open_bytes(bytes, Trust::App, &[], &[], window(), &mut host).unwrap();
            page.set_scene_only(true);
            Self { page, host, native: NativePage::default(), presenter: Presenter::default(), now: 0. }
        }

        fn scroll(&mut self, distance: f64) -> Frame {
            let instance = {
                let s = self.page.snapshot().unwrap();
                let scrolls = |&i: &usize| s.layout.element(i).is_some_and(|e| s.layout.layout.tree.n(e).kind == loom_render::Kind::Scroll);
                (0..s.session.instances().len()).find(scrolls).unwrap() as u32
            };
            let snapshot = self.page.step(&[], &[Scroll { instance, distance }], PageSurface { now: self.now, ..window() }, &mut self.host).unwrap();
            ASKED.set(0);
            let asks_again = self.native.asks_again();
            let asked = ASKED.get();
            self.native.prepare(&snapshot, |_| false).unwrap();
            let scene = self.native.resources.scene(&snapshot, Prepared::default()).with_scene_generation(self.native.generation());
            let screen = Surface { width: 100., height: 200., scale: 1., effects: false };
            self.presenter.update(screen, scene.revision(), scene.frame()).unwrap();
            let items = self.presenter.scene.as_ref().unwrap().items();
            let pictures = items.iter().filter_map(|item| match &item.shape {
                Shape::Image(draw) => Some(draw.data.id),
                _ => None,
            }).collect();
            Frame { asks_again, asked, kept: snapshot.display.drawing().map_or(0, |scene| scene.kept_commands()), pictures }
        }
    }

    fn bytes(hex: &str) -> Vec<u8> {
        let hex = hex.trim();
        (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap()).collect()
    }

    #[test]
    fn hovering_one_button_damages_only_its_pixels() {
        use super::super::Damage;
        use loom_render::runtime::{PageEvent, PageInput, Point, SlotId, StateInput, Tap, TimedInput};

        let _guard = exclusive();
        let data = bytes(include_str!("../runtime/tests/fixtures/press-answers.txt"));
        let mut host = DesktopMeasurer::new(1.);
        let surface = PageSurface { viewport: Size { width: 100., height: 280. }, ..Default::default() };
        let mut page = Page::open_bytes(&data, Trust::App, &[], &[], surface, &mut host).unwrap();
        let mut native = NativePage::default();
        let mut presenter = Presenter::default();
        let screen = Surface { width: 100., height: 280., scale: 1., effects: false };
        let mut draw = |snapshot: Snapshot<'_, '_>| {
            native.prepare(&snapshot, |_| false).unwrap();
            let scene = native.resources.scene(&snapshot, Prepared::default()).with_scene_generation(native.generation());
            presenter.update(screen, scene.revision(), scene.frame()).unwrap()
        };
        let opened = draw(page.snapshot().unwrap());
        let taps = PageEvent::Set(SlotId(0), StateInput::Int(1));
        let unchanged = draw(page.step(&[taps], &[], surface, &mut host).unwrap());
        let event = PageInput::Hover { point: Point { x: 50., y: 60. }, leave_local: None, content_changed: false };
        let inputs = [TimedInput { time: 1., event }];
        let (snapshot, _) = page
            .step_inputs(&[], &inputs, PageSurface { now: 1., ..surface }, &mut host, |_, _, _| Tap::default())
            .unwrap();
        assert_eq!(
            [opened, unchanged, draw(snapshot)],
            [Damage::Full, Damage::None, Damage::Pixels { left: 0, top: 39, right: 100, bottom: 81 }]
        );
    }

    #[test]
    fn hovering_after_removing_a_shader_keeps_the_cached_program() {
        use super::super::Damage;
        use loom_render::runtime::{PageInput, Point, Tap, TimedInput};

        let _guard = exclusive();
        let data = bytes(concat!(
            "4c4f4f4d060017000573686f776e0723666630303030072330303030666604617267730576616c75650466616465077368616465",
            "727306636f6c6f7273046b696e64046c696e650770726f6772616d06736f75726365056c61796572016601670267760176016201",
            "6c017001729c014c4f4f4d5f4c415945525f454646454354286661646529207b0a20202020666c6f617432207630203d20666c6f",
            "6174322830293b0a202020207630203d20706f736974696f6e3b0a2020202072657475726e2068616c66342828666c6f61743428",
            "6c617965722e73616d706c652876302929202a20302e356629293b0a2020202072657475726e2068616c663428666c6f61743428",
            "3029293b0a7d0a0602040501070106060408090a0b0c050e0f100911041213141500010102000201000101010001010000000511",
            "0005110005020a0003c8010b0003507300050323030000110004110005020a0003c8010b00035087000800060005060013000001",
            "010f000126010101020000010100030002000304000008010802080303000600050d030408040601080506020604030003000600",
            "0602030c0300060203060604031203040603032203040602030803000602030004000000000000e03f0601035003000360060006",
            "00050d0302051600",
        ));
        let Rows { mut page, mut host, mut native, mut presenter, now: _ } = Rows::open(&data);
        let screen = Surface { width: 100., height: 200., scale: 1., effects: false };
        let mut draw = |snapshot: Snapshot<'_, '_>| {
            native.prepare(&snapshot, |_| false).unwrap();
            let scene = native.resources.scene(&snapshot, Prepared::default()).with_scene_generation(native.generation());
            let damage = presenter.update(screen, scene.revision(), scene.frame()).unwrap();
            (native.resources.effects.len(), native.scenes.generation(), damage)
        };
        assert_eq!(draw(page.snapshot().unwrap()), (1, 1, Damage::Full));
        let button = |page: &mut Page<'_>| {
            let frame = page.control_frame(1).unwrap();
            Point { x: frame.x + 50., y: frame.y + 20. }
        };
        let point = button(&mut page);
        let click = [
            TimedInput { time: 1., event: PageInput::ClickPress { point, clicks: 1 } },
            TimedInput { time: 1.1, event: PageInput::Release { point, window_local: None, cancelled: false } },
        ];
        let (removed, _) = page
            .step_inputs(&[], &click, PageSurface { now: 1.1, ..window() }, &mut host, |_, _, _| Tap::default())
            .unwrap();
        assert!(removed.display.drawing().unwrap().shaders.is_empty());
        draw(removed);
        let event = PageInput::Hover { point: button(&mut page), leave_local: None, content_changed: false };
        let (hovered, _) = page
            .step_inputs(&[], &[TimedInput { time: 2., event }], PageSurface { now: 2., ..window() }, &mut host, |_, _, _| Tap::default())
            .unwrap();
        let result = draw(hovered);
        assert!(matches!(result, (1, 1, Damage::Pixels { .. })), "{result:?}");
    }

    #[test]
    fn offscreen_list_arrivals_reuse_prepared_text_but_visible_changes_do_not() {
        use loom_render::runtime::{PageEvent, SlotId, StateInput};
        use loom_render::runtime::ListOp;
        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        let source = r#"
            state rows = []
            ScrollView {
                List {
                    for row in rows key row.id {
                        Text(row.text).font(size: 14).frame(height: 40).fillWidth()
                    }
                }
            }
        "#;
        let options = loom_compiler::Options {
            trust: loom_compiler::Trust::App, prelude: None,
            libraries: &loom_compiler::libraries::Libraries::standard(), resolver: None,
            source_id: None, lints: false, pixels: false,
        };
        let data = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
        let Rows { mut page, mut host, mut native, mut presenter, .. } = Rows::open(&data);
        let labels: Vec<_> = (0..100).map(|i| format!("Message {i}")).collect();
        let records: Vec<_> = labels.iter().enumerate().map(|(i, text)| [
            ("id", StateInput::Int(i as i64)), ("text", StateInput::Text(text)),
        ]).collect();
        let items: Vec<_> = records.iter().map(|record| StateInput::Record(record)).collect();
        let mut surface = PageSurface { now: 1., ..window() };
        let screen = Surface { width: 100., height: 200., scale: 1., effects: false };
        let mut draw = |snapshot: Snapshot<'_, '_>| {
            native.prepare(&snapshot, |_| false).unwrap();
            let scene = native.resources.scene(&snapshot, Prepared::default()).with_scene_generation(native.generation());
            let damage = presenter.update(screen, scene.revision(), scene.frame()).unwrap();
            (native.text_cache.reused_before(snapshot.session.revision()), damage)
        };
        draw(page.step(&[PageEvent::Set(SlotId(0), StateInput::List(&items))], &[], surface, &mut host).unwrap());
        surface.now = 3.;
        draw(page.step(&[], &[], surface, &mut host).unwrap());
        let before = page.snapshot().unwrap().session.revision();
        let arrival = [("id", StateInput::Int(100)), ("text", StateInput::Text("Arrival"))];
        let ops = [ListOp::Insert { at: 100, record: StateInput::Record(&arrival) }];
        fn event<'a>(ops: &'a [ListOp<'a>]) -> PageEvent<'a> { PageEvent::ListOps { slot: SlotId(0), field: None, generation: None, ops } }
        surface.now += 1.;
        let snapshot = page.step(&[event(&ops)], &[], surface, &mut host).unwrap();
        assert!(snapshot.session.revision() > before);
        assert!(snapshot.session.row_resources_follow(before));
        assert!(snapshot.display.drawing().unwrap().kept_commands() > 0);
        let (reused, _) = draw(snapshot);
        assert!(reused > 0, "the retained text should bypass the full request");
        let fields = [("text", StateInput::Text("Changed"))];
        let ops = [ListOp::Patch { key: StateInput::Int(0), at: Some(0), fields: &fields }];
        let before = page.snapshot().unwrap().session.revision();
        surface.now += 1.;
        let snapshot = page.step(&[event(&ops)], &[], surface, &mut host).unwrap();
        assert!(!snapshot.session.row_resources_follow(before));
        let (reused, damage) = draw(snapshot);
        assert_eq!(reused, 0);
        assert_ne!(damage, super::super::Damage::None);
    }

    #[test]
    fn a_picture_that_comes_later_replaces_the_symbol_of_a_kept_row() {
        let _guard = exclusive();
        let bytes = bytes(include_str!("../runtime/tests/fixtures/kept-symbols.txt"));
        let mut rows = Rows::open(&bytes);
        READY.set(HostPicture { miss: 1, ..Default::default() });
        loom_host_page_image_source(Some(answer));
        let symbols = [0., 2., 2., 2.].map(|distance| rows.scroll(distance));
        let decoded = resources::DecodedPicture::rgba(2, 2, &[128; 16]).unwrap();
        READY.set(HostPicture { id: decoded.handle().unwrap(), width: 16., height: 16., ..Default::default() });
        let pictures = [2., 2.].map(|distance| rows.scroll(distance));
        loom_host_page_image_source(None);
        READY.take();
        assert!(symbols[2..].iter().all(|frame| frame.kept > 0));
        assert_eq!(symbols.each_ref().map(|frame| (frame.asks_again, frame.asked, frame.pictures.len())), [(false, 0, 2), (false, 2, 2), (false, 2, 2), (false, 2, 2)]);
        assert_eq!(pictures.each_ref().map(|frame| (frame.asks_again, frame.pictures.len())), [(true, 1), (false, 1)]);
        assert!(pictures[0].pictures == pictures[1].pictures && pictures[0].pictures.is_disjoint(&symbols[3].pictures));
    }

    #[cfg(feature = "capture")]
    fn playback_scroll(source: &str, steps: &[(f64, f64)], arrival: Option<HostPicture>) -> Vec<(Vec<u8>, bool, f64, [bool; 2])> {
        use crate::desktop::media::{frame_pictures, runtime_samples};
        use loom_render::runtime::{PageInput, Point, TimedInput, WheelPhase as Phase};
        use loom_compiler::{Options, Trust, libraries::Libraries};
        let options = Options { trust: Trust::App, prelude: None, libraries: &Libraries::standard(), resolver: None, source_id: None, lints: false, pixels: false };
        let document = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
        let mut rows = Rows::open(&document);
        let samples = steps.iter().map(|&(now, dy)| {
            crate::desktop::window::set_test_time(Some(now));
            let event = PageInput::Wheel { point: Point { x: 50., y: 100. }, dx: 0., dy, phase: Phase::Changed,
                momentum: Phase::None, precise: true, modifiers: 0, inverted: true };
            let inputs = (dy != 0.).then_some(TimedInput { time: now, event });
            let (snapshot, _) = rows.page.step_inputs(&[], inputs.as_slice(), PageSurface { now, ..window() }, &mut rows.host, |_, _, _| Default::default()).unwrap();
            let native = &mut rows.native;
            native.tokens.time = now;
            if now == 1.01 && let Some(image) = arrival { READY.set(image); }
            native.asks_at(Revision::from(&snapshot));
            native.prepare_page(&snapshot, true, |name| now == 1. && name == "frames:scaled:loop").unwrap();
            frame_pictures::answer_frames(2, 20);
            let mut ids: Vec<_> = native.slots.iter().map(|(_, p)| p.handle).collect();
            if let Some(drawing) = snapshot.display.drawing() {
                PagePaint::new(snapshot.session).visit_texts(snapshot.layout, drawing, |layer, _, _, _| {
                    ids.extend(native.resources.text.attachments(&layer).unwrap().iter().map(|p| p.handle));
                }).unwrap();
            }
            let frames = ids.into_iter().filter(|&id| id != 0).filter_map(|id| {
                let pixels = runtime_samples::copy(id, runtime_samples::dimensions(id))?;
                Some(u8::from(pixels[1] == 0))
            }).collect();
            (frames, native.players.moves(), native.slots.iter().next().map_or(0., |(_, p)| p.time), [native.plays(), native.holds()])
        }).collect();
        crate::desktop::window::set_test_time(None);
        samples
    }

    #[cfg(feature = "capture")]
    #[test]
    fn playback_flick_holds_the_first_inline_reel_and_scaled_picture() {
        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        for (page, gap, step) in [
            (r#"ScrollView { List { for row in range(0, 100) key row {
                if row == 50 { Text(spans: [["emoji": "frames:gap:loop", "text": "x"]]).font(size: 16).frame(height: 40) }
                else { Text("plain").frame(height: 40) }
            } } }"#, -1700., -240.),
            (r#"ZStack { ScrollView { VStack(spacing: 0) {
                Rect().frame(height: 180); Media("frames:scaled:loop").frame(width: 20, height: 10); Rect().frame(height: 200)
            } }.frame(width: 50, height: 100).scale(2) }.fillWidth().fillHeight()"#, 0., -100.),
        ] {
            let p = playback_scroll(page, &[(1., 0.), (1.03, gap), (1.1, step), (1.101, 0.), (1.102, 0.), (1.185, 0.), (1.245, 0.), (1.26, 0.), (1.32, 0.)], None);
            assert!(p[5].0 == [0] && p[6].0 == [0] && p[6].1 && p[8].0 == [1], "{page}: {p:?}");
            assert!(p[6].3 == [false, true] && p[8].3 == [true, false], "a held picture asks for no frame, a playing one does: {page}: {p:?}");
        }
    }

    #[cfg(feature = "capture")]
    #[test]
    fn playback_late_picture_keeps_playing_through_the_next_wheel() {
        use crate::desktop::media;
        let _guard = exclusive();
        media::reset();
        let path = safer_ffi::char_p::new(media::tests::fixture("sample.gif"));
        let id = media::loom_image_open(path.as_ref());
        media::tests::wait_until(|| media::loom_image_state(id) == 1);
        READY.set(HostPicture { miss: 1, ..Default::default() });
        loom_host_page_image_source(Some(answer));
        let p = playback_scroll(r#"ScrollView { VStack(spacing: 0) {
            Media("gif:late:loop").frame(width: 64, height: 48)
            Rect().frame(height: 300)
        } }"#, &[(1., 0.), (1.01, 0.), (1.08, -10.), (1.14, 0.)], Some(HostPicture { id, width: 64., height: 48., ..Default::default() }));
        loom_host_page_image_source(None);
        READY.take();
        media::loom_image_close(id);
        assert!(p[1].1 && p[3].2 >= 0.1, "{p:?}");
    }

    #[test]
    fn the_icon_of_an_open_row_stays_while_the_list_scrolls() {
        use loom_render::runtime::{PageInput, Point, TimedInput, WheelPhase as Phase};
        let _guard = exclusive();
        crate::desktop::text::tests::install_bundled();
        let bytes = bytes(include_str!("../runtime/tests/fixtures/open-row.txt"));
        let decoded = resources::DecodedPicture::rgba(2, 2, &[128; 16]).unwrap();
        READY.set(HostPicture { id: decoded.handle().unwrap(), width: 16., height: 16., ..Default::default() });
        loom_host_page_image_source(Some(answer));
        let mut rows = Rows::open(&bytes);
        let closed = [0., 2., 2.].map(|distance| rows.scroll(distance));
        let wheel = |rows: &mut Rows, phase, dx, dy| {
            rows.now += 0.016;
            let point = Point { x: 50., y: 100. };
            let event = PageInput::Wheel { point, dx, dy, phase, momentum: Phase::None, precise: true, modifiers: 0, inverted: true };
            rows.page.step_inputs(&[], &[TimedInput { time: rows.now, event }], PageSurface { now: rows.now, ..window() }, &mut rows.host, |_, _, _| Default::default()).unwrap();
        };
        for dx in [-20.; 3] {
            wheel(&mut rows, Phase::Changed, dx, 0.);
        }
        wheel(&mut rows, Phase::Ended, 0., 0.);
        rows.now += 1.;
        let open = [2., 2., 2.].map(|distance| rows.scroll(distance));
        wheel(&mut rows, Phase::Changed, 0., -20.);
        rows.now += 1.;
        let after = rows.scroll(2.);
        loom_host_page_image_source(None);
        READY.take();
        assert!(closed[2].kept > 0 && closed.iter().all(|frame| frame.pictures.is_empty()));
        assert_eq!(open.each_ref().map(|frame| frame.pictures.len()), [1; 3]);
        assert!(open.iter().all(|frame| frame.pictures == open[0].pictures) && after.pictures.is_empty());
    }

    #[test]
    fn the_host_is_asked_only_for_the_pictures_of_the_last_frame() {
        let _guard = exclusive();
        let bytes = bytes(include_str!("../runtime/tests/fixtures/kept-names.txt"));
        let mut rows = Rows::open(&bytes);
        loom_host_page_image_source(Some(answer));
        rows.scroll(0.);
        let frames: Vec<_> = (0..800).map(|_| rows.scroll(100.)).collect();
        loom_host_page_image_source(None);
        assert!(frames.iter().filter(|frame| frame.kept > 0).count() > 700);
        let asked = |frames: &[Frame]| frames.iter().map(|frame| frame.asked).max();
        let [first, last] = [&frames[..20], &frames[770..790]].map(asked);
        assert_eq!(first, last);
        assert!((1..=16).contains(&last.unwrap()), "{last:?} questions for a frame");
    }

    #[test]
    fn a_ready_child_slot_only_suppresses_the_picture_on_its_own_page() {
        let _guard = exclusive();
        let mut bytes = b"LOOM\x04\0\x02\0\x16lottie:data:mock:still\0\0\0\0\0\x01".to_vec();
        bytes.extend([loom_render::Kind::Media as u8, 0, 1, 29, 0, 5, 1, 0, 0, 0, 0, 7, 0]);
        let surface = PageSurface { viewport: Size { width: 64., height: 48. }, ..Default::default() };
        let page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut DesktopMeasurer::new(1.)).unwrap();
        let snapshot = page.snapshot().unwrap();
        let (layer, _) = PagePaint::new(snapshot.session).presented_media(snapshot.layout, snapshot.display).next().unwrap().unwrap();
        let occurrence = snapshot.layout.identity(layer.element).0;
        let mut pages = DesktopPages::default();
        loom_host_page_image_source(Some(answer));
        let mut counts = Vec::new();
        for (child, mount) in [(12, Some(12)), (12, None), (13, Some(12)), (13, Some(13))] {
            pages.begin_at(0.);
            assert!(pages.child(if child == 12 { "first" } else { "second" }, child, 0, false));
            if let Some(owner) = mount { pages.child_ready(owner, occurrence); }
            let frame = pages.page(11).unwrap();
            ASKED.set(0);
            frame.root.prepare(&snapshot, |_| false).unwrap();
            let root_asks = ASKED.take();
            frame.children[0].2.prepare(&snapshot, |_| false).unwrap();
            counts.push((root_asks, ASKED.take()));
        }
        loom_host_page_image_source(None);
        assert_eq!(counts, [(1, 0), (1, 1), (1, 1), (1, 0)]);
    }

    #[test]
    fn one_attached_occurrence_keeps_the_other_picture_live() {
        let _guard = exclusive();
        let mut bytes = b"LOOM\x04\0\x02\0\x16lottie:data:mock:still\0\0\0\0\0\x03".to_vec();
        for _ in 0..2 {
            bytes.extend([loom_render::Kind::Media as u8, 0, 3, 29, 0, 5, 1, 10, 0, 3, 60, 11, 0, 3, 60, 0]);
        }
        bytes.extend([loom_render::Kind::ZStack as u8, 0, 0, 2, 0, 1, 2, 0, 0, 7, 0]);
        let surface = PageSurface { viewport: Size { width: 64., height: 48. }, ..Default::default() };
        let page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut DesktopMeasurer::new(1.)).unwrap();
        let snapshot = page.snapshot().unwrap();
        let mut native = NativePage::default();
        loom_host_page_image_source(Some(answer));
        let slots: Vec<_> = PagePaint::new(snapshot.session).presented_media(snapshot.layout, snapshot.display)
            .map(|entry| snapshot.layout.identity(entry.unwrap().0.element).0).collect();
        assert_eq!(slots.len(), 2);
        assert_ne!(slots[0], slots[1]);
        ASKED.set(0);
        let mut counts = Vec::new();
        for ready in [&slots[..1], &slots[..], &slots[1..], &slots[..0]] {
            native.attached = ready.iter().copied().collect();
            native.pictures.attachments_changed();
            assert!(!native.asks_again());
            native.prepare(&snapshot, |_| false).unwrap();
            counts.push(ASKED.take());
        }
        loom_host_page_image_source(None);
        assert_eq!(counts, [1, 0, 1, 1]);
    }

    #[test]
    fn a_delayed_media_slot_is_resolved_once_per_pass_until_the_child_draws() {
        let _guard = exclusive();
        let mut bytes = b"LOOM\x04\0\x02\0\x16lottie:data:mock:still\0\0\0\0\0\x01".to_vec();
        bytes.extend([loom_render::Kind::Media as u8, 0, 1, 29, 0, 5, 1, 0, 0, 0, 0, 7, 0]);
        let surface = PageSurface { viewport: Size { width: 64., height: 48. }, ..Default::default() };
        let page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut DesktopMeasurer::new(1.)).unwrap();
        let snapshot = page.snapshot().unwrap();
        let mut native = NativePage::default();
        loom_host_page_image_source(Some(answer));
        ASKED.set(0);
        native.prepare(&snapshot, |_| false).unwrap();
        assert_eq!(ASKED.take(), 1);
        assert!(!native.asks_again());
        native.prepare(&snapshot, |_| false).unwrap();
        let pending = ASKED.take();
        let (layer, _) = PagePaint::new(snapshot.session).presented_media(snapshot.layout, snapshot.display).next().unwrap().unwrap();
        native.attached.insert(snapshot.layout.identity(layer.element).0);
        native.prepare(&snapshot, |_| false).unwrap();
        assert!(!native.asks_again());
        let attached = ASKED.take();
        loom_host_page_image_source(None);
        assert_eq!((pending, attached), (1, 0));
    }

    #[test]
    fn a_delayed_media_slot_asks_again_when_its_picture_arrives() {
        let _guard = exclusive();
        let mut bytes = b"LOOM\x04\0\x02\0\x16lottie:data:mock:still\0\0\0\0\0\x01".to_vec();
        bytes.extend([loom_render::Kind::Media as u8, 0, 1, 29, 0, 5, 1, 0, 0, 0, 0, 7, 0]);
        let surface = PageSurface { viewport: Size { width: 64., height: 48. }, ..Default::default() };
        let page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut DesktopMeasurer::new(1.)).unwrap();
        let snapshot = page.snapshot().unwrap();
        let mut native = NativePage::default();
        loom_host_page_image_source(Some(answer));
        native.prepare(&snapshot, |_| false).unwrap();
        let before = (native.asks_again(), native.slots.len());
        let decoded = resources::DecodedPicture::rgba(2, 2, &[128; 16]).unwrap();
        READY.set(HostPicture { id: decoded.handle().unwrap(), width: 64., height: 48., ..Default::default() });
        let again = native.asks_again();
        native.prepare(&snapshot, |_| false).unwrap();
        let after = (again, native.slots.len());
        loom_host_page_image_source(None);
        READY.take();
        assert_eq!(before, (false, 0));
        assert_eq!(after, (true, 1));
    }

    #[cfg(feature = "capture")]
    #[test]
    fn fading_glass_at_fractional_device_offset_is_placed_without_losing_whole_fast_path() {
        use crate::desktop::window::tests::page_config;
        use crate::desktop::{glass, stage};
        use gpui::{EffectBinding, EffectStep};

        let _guard = exclusive();
        let was_effects = glass::loom_glass_supported();
        glass::set_window_effects(true);
        stage::reset();
        let doc = bytes(concat!(
            "4c4f4f4d060007000473686f7704636c6970086d6174657269616c0672616469757305676c6173730e7c666164652f312f6c696e656172",
            "020302030402030400010102000101010000060200030a000380010b00038001570008000205050340000200040a000380010b00038001",
            "5700080105050340330005060013000001010f0001260100010201000201000308c70003300200030200020a000380040b000380020104050000070000",
        ));
        let mut themed = page_config(1.25, 0, &[]);
        themed[5] = 5;
        themed[61] = 16;
        themed.extend([7, 1, 0, 0, 0, 9, 0, 0, 0]);
        themed.extend_from_slice(b"glassBase");
        themed.extend([6, 4, 0, 0, 0]);
        for c in [1.0_f64, 1., 1., 0.7] { themed.push(4); themed.extend(c.to_le_bytes()); }
        let opened = loom_bridge::loom_page_open(doc.as_ptr(), doc.len(), 0, themed.as_ptr(), themed.len());
        assert_eq!(opened.state, 0);
        let handle = opened.id;
        let advance = |bytes: &[u8]| assert_eq!(loom_bridge::loom_page_advance(handle, bytes.as_ptr(), bytes.len()).state, 0);
        let surface = Surface { width: 200., height: 100., scale: 1.25, effects: true };
        let placing = Placing { x: 90., y: 0., zoom: 1., opacity: 1., is_flat: false, background: 0 };
        let mut pages = DesktopPages::default();
        let mut place = |pages: &mut DesktopPages| {
            pages.frame();
            stage::begin(stage::rect(0., 0., 900., 640.), 1.25);
            (pages.place(handle, surface, placing), stage::end())
        };
        let (steady, steady_scene) = place(&mut pages);
        let steady_pose = pages.pages[pages.last.unwrap()].2.presenter.pose;
        let mut hide = page_config(1.25, 0, &[]);
        hide[61] = 16;
        hide.truncate(hide.len() - 10);
        hide.extend([6, 1, 0, 0, 0, 6, 3, 0, 0, 0]);
        hide.extend([3, 0, 0, 0, 0, 0, 0, 0, 0].repeat(2));
        hide.extend([1, 6, 0, 0, 0, 0]);
        advance(&hide);
        advance(&[b"LPI0".as_slice(), &10.5_f64.to_le_bytes()].concat());
        let (fading, scene) = place(&mut pages);
        assert!(loom_bridge::loom_bridge_free(handle));
        stage::reset();
        glass::set_window_effects(was_effects);
        assert_eq!(steady, Ok(true));
        assert!(!steady_scene.items().is_empty());
        assert!(steady_pose == super::super::Pose::default());
        assert_eq!(fading, Ok(true));
        let steps: Vec<_> = scene.items().iter().filter_map(|i| match &i.shape { Shape::Glass(g) => Some(&g.effect.steps), _ => None }).flatten().filter_map(|s| match s {
            EffectStep::Draw { fragment, bindings, .. } if matches!(*fragment, "keep_frag" | "tinted_rim_frag") => {
                let Some(EffectBinding::Uniform(v)) = bindings.last() else { panic!() };
                assert!((v[0] - v[0].round()).abs() <= 1e-4 && (v[1] - v[1].round()).abs() <= 1e-4);
                Some((*fragment, [v[0], v[1]]))
            }
            _ => None,
        }).collect();
        let [("keep_frag", kept), ("tinted_rim_frag", mixed)] = steps.as_slice() else { panic!("{steps:?}") };
        assert_eq!(kept, mixed);
    }
}
