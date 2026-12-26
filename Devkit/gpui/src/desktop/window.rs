use super::{access, drag_out, drops, field, frame, glass, glide::Momentum, held_keys, media, panes, place, shield, stage, stages, stay, surface, text};
#[cfg(target_os = "linux")]
use super::webkit;
use gpui::{
    App, AppContext, AsyncApp, Bounds, ClipboardItem, Context, FocusHandle, InteractiveElement, IntoElement,
    KeyDownEvent, KeyUpEvent, Keystroke, Modifiers, ModifiersChangedEvent, MouseButton, MouseDownEvent, MouseExitEvent, MouseMoveEvent, MouseUpEvent,
    ParentElement, Render, ScrollDelta, ScrollEvent, Styled, Subscription, Task, TaskExt, Window, WindowBackgroundAppearance, WindowBounds,
    WindowHandle, WindowKind, WindowOptions, Pixels, canvas, div, px, size,
};
use futures::{StreamExt, channel::mpsc::UnboundedSender};
use safer_ffi::prelude::*;
use std::{
    cell::{Cell, RefCell},
    rc::Rc,
    sync::Mutex,
    time::{Duration, Instant},
};

#[derive(Clone, Copy)]
struct Hooks {
    frame: extern "C" fn(f32, f32, f32, f64),
    input: Option<Input>,
}

#[derive(Clone, Copy)]
struct Input {
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
}

#[derive(Default, PartialEq)]
struct Pending {
    redraw: bool,
    redraw_alone: bool,
    quit: bool,
    paste: bool,
    paste_selection: bool,
    wake: Option<f64>,
    pace: Option<f64>,
    link: Option<f64>,
    copy: Option<String>,
    selection: Option<String>,
    url: Option<String>,
    shield: Option<bool>,
    title: Option<String>,
    activate: bool,
    attention: bool,
    hide: bool,
    full_screen: Option<Option<bool>>,
    moves: Option<u32>,
    takes_mouse: Option<bool>,
}

#[derive(Default)]
struct Signals {
    waiting: bool,
    send: Option<UnboundedSender<()>>,
}

static SIGNALS: Mutex<Signals> = Mutex::new(Signals { waiting: false, send: None });

const EARLY: f64 = 0.004;

thread_local! {
    static ATTEND: Cell<Option<extern "C" fn()>> = const { Cell::new(None) };
    static IDENTITY: RefCell<Option<String>> = const { RefCell::new(None) };
    static PASTE: Cell<Option<extern "C" fn()>> = const { Cell::new(None) };
    static PRESENCE: RefCell<Vec<extern "C" fn(bool, bool)>> = const { RefCell::new(Vec::new()) };
    static SCROLL_START: Cell<Option<extern "C" fn()>> = const { Cell::new(None) };
    static SCROLL_CANCEL: Cell<Option<extern "C" fn()>> = const { Cell::new(None) };
    static SCROLL_MODIFIERS: Cell<u32> = const { Cell::new(0) };
    static LIFT: Cell<Option<extern "C" fn() -> bool>> = const { Cell::new(None) };
    static STEP: Cell<Option<extern "C" fn(f32, f32, f32, f32) -> bool>> = const { Cell::new(None) };
    static HOOKS: Cell<Option<Hooks>> = const { Cell::new(None) };
    static PENDING: RefCell<Pending> = RefCell::default();
    static GLIDE_GENERATION: Cell<u64> = const { Cell::new(0) };
    static MOMENTUM: Cell<Momentum> = const { Cell::new(Momentum::Fingers) };
    #[cfg(test)]
    static TEST_TIME: Cell<Option<f64>> = const { Cell::new(None) };
    static ACTIVE: Cell<bool> = const { Cell::new(false) };
    static START: Instant = Instant::now();
    static SHOWN: RefCell<Option<Shown>> = const { RefCell::new(None) };
    static NEXT: RefCell<Option<Shown>> = const { RefCell::new(None) };
    static STAGING: Cell<bool> = const { Cell::new(false) };
    static GENERATION: Cell<u64> = const { Cell::new(0) };
    static STAGED_AT: Cell<f64> = const { Cell::new(0.) };
    static REFRESH: Cell<f64> = const { Cell::new(0.) };
    static TURN_AT: Cell<Option<f64>> = const { Cell::new(None) };
    static PACED: Cell<Option<f64>> = const { Cell::new(None) };
    static LINKED: Cell<Option<f64>> = const { Cell::new(None) };
    static FOLLOWING: Cell<bool> = const { Cell::new(false) };
    #[cfg(feature = "capture")]
    static TICK: Cell<Option<extern "C" fn() -> f64>> = const { Cell::new(None) };
    #[cfg(feature = "capture")]
    static TICK_TIME: Cell<Option<f64>> = const { Cell::new(None) };
    #[cfg(feature = "capture")]
    static DUE: Cell<Option<f64>> = const { Cell::new(None) };
    #[cfg(feature = "capture")]
    static QUEUE: RefCell<Vec<Step>> = RefCell::default();
}

#[derive(Clone)]
struct Shown {
    window: gpui::AnyWindowHandle,
    view: gpui::EntityId,
    bounds: Bounds<Pixels>,
    scale: f32,
    scene: stage::Scene,
    steps: Option<Rc<stage::Steps>>,
}

#[derive(Default)]
pub struct Kept {
    modifiers: u32,
    pending: Pending,
    glide_generation: u64,
    momentum: Momentum,
    active: bool,
    shown: Option<Shown>,
    next: Option<Shown>,
    staging: bool,
    generation: u64,
    staged_at: f64,
    turn_at: Option<f64>,
    paced: Option<f64>,
    linked: Option<f64>,
    following: bool,
}

impl Kept {
    pub fn waits(&self) -> bool {
        self.pending != Pending::default()
    }

    pub fn redraw_alone(&mut self) {
        self.pending.redraw_alone = true;
    }
}

#[cfg(all(test, feature = "capture"))]
pub fn is_title_asked() -> bool {
    PENDING.with_borrow(|p| p.title.is_some())
}

#[cfg(all(test, feature = "capture"))]
pub fn is_shield_asked() -> bool {
    PENDING.with_borrow(|p| p.shield == Some(true))
}

pub fn asks() -> bool {
    PENDING.with_borrow(|asked| *asked != Pending::default())
}

pub fn swap(kept: &mut Kept) {
    use std::mem::swap;
    PENDING.with_borrow_mut(|v| swap(v, &mut kept.pending));
    SHOWN.with_borrow_mut(|v| swap(v, &mut kept.shown));
    NEXT.with_borrow_mut(|v| swap(v, &mut kept.next));
    kept.modifiers = SCROLL_MODIFIERS.replace(kept.modifiers);
    kept.glide_generation = GLIDE_GENERATION.replace(kept.glide_generation);
    kept.momentum = MOMENTUM.replace(kept.momentum);
    kept.active = ACTIVE.replace(kept.active);
    kept.staging = STAGING.replace(kept.staging);
    kept.generation = GENERATION.replace(kept.generation);
    kept.staged_at = STAGED_AT.replace(kept.staged_at);
    kept.turn_at = TURN_AT.replace(kept.turn_at);
    kept.paced = PACED.replace(kept.paced);
    kept.linked = LINKED.replace(kept.linked);
    kept.following = FOLLOWING.replace(kept.following);
}

pub fn share(kept: &mut Kept) {
    PENDING.with_borrow(|asked| {
        kept.pending.redraw |= asked.redraw;
        kept.pending.wake = kept.pending.wake.into_iter().chain(asked.wake).reduce(f64::min);
    });
}

fn stage_frame(bounds: Bounds<Pixels>, window: &mut Window, cx: &mut App) -> Option<stage::Scene> {
    media::sweep(cx, window);
    text::install(window.text_system().clone());
    glass::set_window_effects(window.supports_backdrop_effects() && glass::is_allowed());
    glass::ask_renderer(now(), || window.gpu_specs().map(|specs| specs.is_software_emulated));
    stage::begin(bounds, window.scale_factor());
    let (w, h) = (f32::from(bounds.size.width), f32::from(bounds.size.height));
    surface::set_visible(window.is_visible());
    ACTIVE.set(window.is_window_active());
    place::report(window, cx);
    let drawn = surface::measure(w, h);
    if drawn {
        let time = now();
        STAGED_AT.set(time);
        PACED.set(None);
        LINKED.set(None);
        REFRESH.set(window.refresh_interval(cx).map_or(0., |interval| interval.as_secs_f64()));
        #[cfg(feature = "capture")]
        DUE.set(None);
        #[cfg(feature = "capture")]
        stages::note(window, cx);
        access::begin(window, time);
        frame::begin(window);
        hooks(|hooks| (hooks.frame)(w, h, window.scale_factor(), time));
        media::read_asked();
        stage::sweep(cx, window);
    }
    let scene = stage::end();
    drawn.then_some(scene)
}

fn request_frame(window: &mut Window) {
    #[cfg(feature = "capture")]
    DUE.set(Some(f64::MIN));
    queue_frame(window);
}

fn queue_frame(window: &mut Window) {
    if SHOWN.with_borrow(Option::is_none) {
        window.refresh();
    } else if !STAGING.replace(true) {
        window.on_next_frame(|window, cx| {
            panes::enter(window);
            STAGING.set(false);
            advance(window, cx);
        });
    }
}

fn follow(window: &mut Window) {
    if !FOLLOWING.replace(true) {
        window.on_next_frame(|window, cx| {
            panes::enter(window);
            FOLLOWING.set(false);
            match PACED.get().into_iter().chain(LINKED.get()).reduce(f64::min) {
                Some(due) if now() < due => follow(window),
                Some(_) if !STAGING.get() && surface::request_redraw() => advance(window, cx),
                _ => {}
            }
        });
    }
}

fn rest_until(due: f64, window: &mut Window, cx: &mut App) {
    let wait = due - now();
    if wait <= REFRESH.get() {
        return follow(window);
    }
    window
        .spawn(cx, async move |cx| {
            cx.background_executor().timer(Duration::from_secs_f64(wait)).await;
            let _ = cx.update(|window, _| {
                panes::enter(window);
                if LINKED.get() == Some(due) {
                    follow(window);
                }
            });
        })
        .detach();
}

#[cfg(feature = "capture")]
fn idles() -> bool {
    let Some(tick) = TICK.get() else { return false };
    let time = tick();
    TICK_TIME.set(Some(time));
    let asked = PENDING.with_borrow_mut(|p| std::mem::take(&mut p.redraw) | std::mem::take(&mut p.redraw_alone));
    !asked && DUE.get().is_none_or(|due| time < due)
}

fn advance(window: &mut Window, cx: &mut App) {
    let _stage = stages::enter(stages::Stage::Frame);
    #[cfg(feature = "capture")]
    if idles() {
        if SHOWN.with_borrow(|shown| shown.as_ref().is_some_and(|shown| shown.scene.turns_by(now()))) {
            return turn_scene(window, cx);
        }
        surface::unchanged();
        return settle(window, cx);
    }
    restage(window, cx);
}

fn restage(window: &mut Window, cx: &mut App) {
    let Some(shown) = SHOWN.with_borrow(Option::clone)
        .filter(|s| s.window == window.window_handle() && s.scale == window.scale_factor())
    else {
        return window.refresh();
    };
    let Some(scene) = stage_frame(shown.bounds, window, cx) else { return };
    if scene == shown.scene && !field::moved() && !access::changed() {
        surface::unchanged();
        settle(window, cx);
    } else {
        NEXT.set(Some(Shown { scene, steps: None, ..shown }));
        window.refresh();
    }
}

pub fn staged_at() -> f64 {
    STAGED_AT.get()
}

fn next_turn() -> Option<f64> {
    SHOWN.with_borrow(|shown| shown.as_ref()?.scene.next_turn())
}

fn turn_scene(window: &mut Window, cx: &mut App) {
    if STAGING.get() || NEXT.with_borrow(Option::is_some) {
        return;
    }
    let time = now();
    let Some(shown) = SHOWN.with_borrow(Option::clone)
        .filter(|s| s.window == window.window_handle() && s.scale == window.scale_factor() && !window.is_a11y_active())
        .filter(|s| s.scene.turns_by(time))
    else {
        return restage(window, cx);
    };
    let steps = shown.steps.clone().unwrap_or_else(|| Rc::new(stage::Steps::new(&shown.scene, cx)));
    cx.notify(shown.view);
    NEXT.set(Some(Shown { scene: shown.scene.at(time), steps: Some(steps), ..shown }));
}

fn await_turn(window: &mut Window, cx: &mut App) {
    let Some(at) = next_turn() else { return };
    if TURN_AT.replace(Some(at)) == Some(at) {
        return;
    }
    let delay = Duration::from_secs_f64((at - now()).clamp(0.001, 3600.));
    window
        .spawn(cx, async move |cx| {
            cx.background_executor().timer(delay).await;
            let _ = cx.update(|window, _| {
                panes::enter(window);
                if TURN_AT.get() != Some(at) {
                    return;
                }
                if next_turn() != Some(at) || !surface::request_redraw() {
                    return TURN_AT.set(None);
                }
                window.on_next_frame(|window, cx| {
                    panes::enter(window);
                    TURN_AT.set(None);
                    turn_scene(window, cx);
                });
            });
        })
        .detach();
}

pub fn forget() {
    PENDING.take();
    MOMENTUM.take();
    GLIDE_GENERATION.set(GLIDE_GENERATION.get().wrapping_add(1));
    GENERATION.set(GENERATION.get() + 1);
    SHOWN.set(None);
    NEXT.set(None);
    STAGING.set(false);
    TURN_AT.set(None);
    PACED.set(None);
    LINKED.set(None);
    FOLLOWING.set(false);
    #[cfg(feature = "capture")]
    {
        TICK.set(None);
        TICK_TIME.set(None);
        DUE.set(None);
    }
}

#[cfg(feature = "capture")]
enum Step {
    Input(gpui::PlatformInput),
    Text(u32, String, Option<std::ops::Range<usize>>),
}

fn now() -> f64 {
    #[cfg(test)]
    if let Some(time) = TEST_TIME.get() {
        return time;
    }
    #[cfg(feature = "capture")]
    if let Some(time) = TICK_TIME.get() {
        return time;
    }
    START.with(|s| s.elapsed().as_secs_f64())
}

fn hooks(f: impl FnOnce(Hooks)) {
    if let Some(hooks) = HOOKS.get() {
        f(hooks);
    }
}

fn input(f: impl FnOnce(Input)) {
    if let Some(input) = HOOKS.get().and_then(|h| h.input) {
        f(input);
    }
}

pub fn cancel_press() {
    input(|h| (h.mouse)(4, 0., 0., 0, 0, 0));
}

fn secondary(m: Modifiers) -> bool {
    if cfg!(target_os = "macos") { m.platform } else { m.control }
}

fn alt_gr(m: Modifiers) -> bool {
    cfg!(not(target_os = "macos")) && m.control && m.alt
}

pub(super) fn mask(m: Modifiers) -> u32 {
    u32::from(m.shift) | u32::from(m.control) << 1 | u32::from(m.alt) << 2 | u32::from(m.platform) << 3 | u32::from(secondary(m)) << 4
}

fn tell_modifiers(modifiers: Modifiers, window: &mut Window, cx: &mut App) {
    if held_keys::change_modifiers(mask(modifiers)) {
        input(|h| (h.key)(1, 0, mask(modifiers)));
        settle(window, cx);
    }
}

fn button(b: MouseButton) -> u32 {
    match b {
        MouseButton::Left => 0,
        MouseButton::Right => 1,
        MouseButton::Middle => 2,
        MouseButton::Navigate(_) => 3,
    }
}

fn paste(cx: &mut App) {
    if let Some(paste) = PASTE.get() {
        paste();
    } else if let Some(text) = cx.read_clipboard(gpui::ClipboardKind::Standard).and_then(|item| item.text()) {
        field::paste(&text);
    }
}

#[cfg(target_os = "linux")]
fn select(text: String, cx: &App) {
    cx.write_clipboard(gpui::ClipboardKind::Primary, ClipboardItem::new_string(text));
}

#[cfg(not(target_os = "linux"))]
fn select(_: String, _: &App) {}

#[cfg(target_os = "linux")]
fn selected(cx: &App) -> Option<String> {
    cx.read_clipboard(gpui::ClipboardKind::Primary)?.text()
}

#[cfg(not(target_os = "linux"))]
fn selected(_: &App) -> Option<String> {
    None
}

pub fn settle(window: &mut Window, cx: &mut App) {
    panes::enter(window);
    #[cfg(any(target_os = "linux", target_os = "windows"))]
    super::window_icon::show(panes::current(), window);
    if PENDING.with_borrow_mut(|p| std::mem::take(&mut p.paste)) {
        paste(cx);
    }
    if PENDING.with_borrow_mut(|p| std::mem::take(&mut p.paste_selection)) {
        if let Some(text) = selected(cx) {
            field::paste(&text);
        }
    }
    field::attend(window, cx);
    drag_out::settle(window);
    let pending = PENDING.take();
    panes::settle_others(cx);
    if let Some(text) = pending.copy {
        cx.write_clipboard(gpui::ClipboardKind::Standard, ClipboardItem::new_string(text));
    }
    if let Some(text) = pending.selection {
        select(text, cx);
    }
    if let Some(url) = pending.url {
        cx.open_url(&url);
    }
    if let Some(wanted) = pending.shield {
        shield::settle(window, cx, panes::shield(wanted));
    }
    if let Some(title) = pending.title {
        window.set_window_title(&title);
    }
    if pending.hide {
        window.minimize_window();
    }
    #[cfg(feature = "capture")]
    let turns = TICK.get().is_none();
    #[cfg(not(feature = "capture"))]
    let turns = true;
    if let Some(wanted) = pending.full_screen.filter(|_| turns) {
        place::turn(window, wanted);
    }
    if let Some(clicks) = pending.moves.filter(|_| turns) {
        if clicks == 2 { window.titlebar_double_click() } else { window.start_window_move() }
    }
    if let Some(takes) = pending.takes_mouse {
        window.set_input_region(if takes { None } else { Some(&[]) });
    }
    if pending.activate {
        #[cfg(target_os = "linux")]
        super::activation::activate(window);
        #[cfg(not(target_os = "linux"))]
        window.activate_window();
    }
    if pending.attention {
        window.request_attention();
    }
    if pending.quit {
        cx.quit();
    }
    if (pending.redraw || pending.redraw_alone) && surface::request_redraw() {
        request_frame(window);
    }
    let delay = pending.wake.into_iter().chain(access::next_update(now())).reduce(f64::min);
    let due = |wait: f64| STAGED_AT.get() + wait - EARLY;
    let paced = pending.pace.map(due);
    let linked = pending.link.filter(|wait| wait.is_finite()).map(due);
    if pending.link.is_some() {
        LINKED.set(linked);
    }
    #[cfg(feature = "capture")]
    if TICK.get().is_some() {
        let woken = delay.map(|delay| if delay <= 0.02 { f64::MIN } else { now() + delay });
        DUE.set(DUE.get().into_iter().chain(paced).chain(linked).chain(woken).reduce(f64::min));
        return queue_frame(window);
    }
    if paced.is_some() {
        PACED.set(paced);
        follow(window);
    } else if let Some(due) = linked {
        rest_until(due, window, cx);
    }
    await_turn(window, cx);
    let Some(delay) = delay else { return };
    let generation = GENERATION.get() + 1;
    GENERATION.set(generation);
    if delay <= 0.02 {
        if surface::request_redraw() {
            request_frame(window);
        }
        return;
    }
    window
        .spawn(cx, async move |cx| {
            cx.background_executor().timer(Duration::from_secs_f64(delay.min(3600.))).await;
            let _ = cx.update(|window, _| {
                panes::enter(window);
                if GENERATION.get() == generation && surface::request_redraw() {
                    request_frame(window);
                }
            });
        })
        .detach();
}

pub struct Screen {
    pane: u32,
    focus: FocusHandle,
    _visibility: Subscription,
    _activation: Subscription,
    _bounds: Subscription,
}

impl Drop for Screen {
    fn drop(&mut self) {
        panes::closed(self.pane);
        surface::closed();
    }
}

const NAMED: [&str; 62] = [
    "enter", "backspace", "delete", "left", "right", "up", "down", "home", "end", "tab", "escape", "pageup", "pagedown", "a",
    "c", "x", "z", "space", "b", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t", "u", "w",
    "y", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "menu",
    "'", ",", "-", ".", "/", ";", "=", "[", "\\", "]", "`", "f11",
];

fn letter_shortcut(modifiers: Modifiers) -> bool {
    secondary(modifiers) && (cfg!(target_os = "macos") || !modifiers.alt)
}

fn code(key: &str, modifiers: Modifiers) -> Option<u32> {
    let at = NAMED.iter().position(|n| *n == key)?;
    let sent = match at {
        0 | 2..13 => true,
        1 => !alt_gr(modifiers),
        13..17 => letter_shortcut(modifiers),
        17 => !modifiers.alt && !field::active(),
        49 => true,
        61 => modifiers == Modifiers::none(),
        39..49 if cfg!(target_os = "macos") && modifiers.control => true,
        _ if alt_gr(modifiers) => modifiers.number_of_modifiers() == 2 && matches!(key.as_bytes(), [b'1'..=b'9' | b'-']),
        50.. if cfg!(target_os = "macos") && !matches!(key, "," | "/" | "-" | "=" | "\\") => false,
        _ => letter_shortcut(modifiers),
    };
    sent.then_some(at as u32)
}

fn typed(event: &KeyDownEvent) -> Option<&str> {
    let held = event.keystroke.modifiers;
    let text = event.keystroke.key_char.as_deref().filter(|_| !held.platform && !held.function && !field::active())?;
    let types = if event.prefer_character_input {
        alt_gr(held) && text.chars().all(|c| c.is_lowercase() || c.is_uppercase())
    } else {
        !held.control && (cfg!(target_os = "macos") || !held.alt) && !text.chars().any(char::is_control)
    };
    (types && !text.is_empty()).then_some(text)
}

fn canonical(stroke: &Keystroke, shift_held: bool, shifted: impl Fn(&str) -> String) -> (&str, Modifiers) {
    let (control, shift) = (Modifiers::control(), Modifiers::shift());
    match stroke.key.as_str() {
        _ if cfg!(target_os = "macos") => (&stroke.key, stroke.modifiers),
        "y" if stroke.modifiers == control && field::active() => ("z", Modifiers::control_shift()),
        "copy" if stroke.modifiers == Modifiers::none() => ("c", control),
        "cut" if stroke.modifiers == Modifiers::none() => ("x", control),
        "paste" if stroke.modifiers == Modifiers::none() => ("v", control),
        "insert" if stroke.modifiers == control => ("c", control),
        "insert" if stroke.modifiers == shift => ("v", control),
        "delete" if stroke.modifiers == shift && field::active() => ("x", control),
        "f10" if stroke.modifiers == shift => ("menu", Modifiers::none()),
        key if shift_held && !stroke.modifiers.shift && letter_shortcut(stroke.modifiers) && key.chars().count() == 1 && !NAMED.contains(&key) => {
            NAMED[50..61].iter().chain(&NAMED[39..49]).copied().find(|base| shifted(base) == key)
                .map_or((key, stroke.modifiers), |base| (base, Modifiers { shift: true, ..stroke.modifiers }))
        }
        key => (key, stroke.modifiers),
    }
}

impl Render for Screen {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        panes::enter(window);
        drops::accept(div())
            .size_full()
            .track_focus(&self.focus)
            .on_key_down(cx.listener(|_, event: &KeyDownEvent, window, cx| {
                panes::enter(window);
                if drag_out::ends_with(&event.keystroke.key) {
                    return cx.stop_propagation();
                }
                #[cfg(target_os = "linux")]
                if webkit::takes(&event.keystroke, true, event.is_held, cx) {
                    cx.stop_propagation();
                    return settle(window, cx);
                }
                let (key, modifiers) = canonical(&event.keystroke, window.modifiers().shift, |base| {
                    let stroke = Keystroke { key: base.into(), key_char: None, modifiers: Modifiers::control_shift() };
                    cx.keyboard_mapper().map_key_equivalent(stroke, false).inner().key.clone()
                });
                let is_character = event.prefer_character_input;
                if !is_character && key == "v" && letter_shortcut(modifiers) {
                    paste(cx);
                } else if let Some(code) = code(key, modifiers).filter(|_| !is_character) {
                    held_keys::press(event, NAMED[code as usize]);
                    input(|h| (h.key)(0, code, mask(modifiers) | u32::from(event.is_held) << 5));
                } else if let Some(text) = typed(event) {
                    held_keys::press(event, text);
                    field::type_without_field(text, event.is_held);
                } else {
                    return;
                }
                cx.stop_propagation();
                settle(window, cx);
            }))
            .on_modifiers_changed(cx.listener(|_, event: &ModifiersChangedEvent, window, cx| {
                panes::enter(window);
                tell_modifiers(event.modifiers, window, cx);
            }))
            .on_key_up(cx.listener(|_, event: &KeyUpEvent, window, cx| {
                panes::enter(window);
                if held_keys::release(&event.keystroke.key) {
                    settle(window, cx);
                }
                #[cfg(target_os = "linux")]
                webkit::takes(&event.keystroke, false, false, cx);
            }))
            .child(
                access::Described(field::track(div().size_full()).child(
                canvas(
                    |bounds, window, cx| {
                        panes::enter(window);
                        let handle = window.window_handle();
                        let scale = window.scale_factor();
                        let matches = |s: &Shown| s.window == handle && s.bounds == bounds && s.scale == scale;
                        let next = NEXT.take().filter(|n| window.is_visible() && matches(n));
                        let staged = next.or_else(|| {
                            stage::expect_single_frame();
                            let scene = stage_frame(bounds, window, cx)?;
                            Some(Shown { window: handle, view: window.current_view(), bounds, scale, scene, steps: None })
                        });
                        let Some(shown) = staged else {
                            if !window.is_visible() {
                                return (SHOWN.with_borrow(Option::clone).filter(matches).map(|s| s.scene).unwrap_or_default(), None, frame::hitboxes(window, cx));
                            }
                            SHOWN.set(None);
                            return Default::default();
                        };
                        surface::painted(shown.scene.len());
                        SHOWN.set(Some(shown.clone()));
                        let stills = shown.steps.map(|steps| (steps.prepaint(bounds, window, cx), steps));
                        (shown.scene, stills, frame::hitboxes(window, cx))
                    },
                    |_, (scene, stills, zones), window, cx| {
                        panes::enter(window);
                        if PENDING.with_borrow_mut(|p| p.shield.take_if(|wanted| *wanted)).is_some() {
                            shield::settle(window, cx, panes::shield(true));
                        }
                        match stills {
                            Some((stills, steps)) => steps.paint(&scene, stills, window, cx),
                            None => scene.paint(window, cx),
                        }
                        frame::paint(&zones, window, cx);
                        listen(window);
                        drops::listen(window);
                        drag_out::listen(window, cx);
                        field::install(window, cx);
                        window.defer(cx, settle);
                    },
                )
                .size_full(),
                )),
            )
            .children(drag_out::layer())
    }
}

fn await_rest(position: gpui::Point<Pixels>, window: &mut Window) {
    let generation = GLIDE_GENERATION.get();
    window.on_next_frame(move |window, cx| {
        panes::enter(window);
        let momentum = MOMENTUM.get();
        if GLIDE_GENERATION.get() != generation || !matches!(momentum, Momentum::Moves(_)) {
            return;
        }
        if momentum.continues(now()) {
            return await_rest(position, window);
        }
        MOMENTUM.take();
        step(position.x.into(), position.y.into(), 0., 0.);
        settle(window, cx);
    });
}

fn step(x: f32, y: f32, dx: f32, dy: f32) -> bool {
    STEP.get().map_or_else(
        || {
            input(|h| (h.scroll)(x, y, dx, dy, true));
            true
        },
        |step| step(x, y, dx, dy),
    )
}

pub(super) fn left(window: &mut Window, cx: &mut App) {
    input(|h| (h.mouse)(3, -1., -1., 0, 0, 0));
    settle(window, cx);
}

pub(super) fn close(window: &mut Window) {
    if !stay::takes_close(panes::current(), window) {
        window.remove_window();
    }
}

fn listen(window: &mut Window) {
    super::pinch::listen(window);
    super::idle::listen(window);
    super::touch::listen(window);
    window.on_mouse_event(|e: &MouseMoveEvent, phase, window, cx| {
        if phase.bubble() && !cx.has_active_drag() && !drag_out::takes_moves() {
            panes::enter(window);
            if drag_out::lost_release(e.pressed_button) {
                cancel_press();
                settle(window, cx);
            }
            if frame::moved(e.position, e.pressed_button.is_some(), window, cx) {
                return;
            }
            let held = e.pressed_button.map_or(0, |b| button(b) + 1);
            input(|h| (h.mouse)(0, e.position.x.into(), e.position.y.into(), held, 0, mask(e.modifiers)));
            settle(window, cx);
        }
    });
    window.on_mouse_event(|e: &MouseDownEvent, phase, window, cx| {
        if phase.bubble() && !drag_out::replaying() {
            panes::enter(window);
            if frame::press(e.position, e.button, e.click_count, window, cx) {
                input(|h| (h.mouse)(5, -1., -1., button(e.button), 1, mask(e.modifiers)));
                settle(window, cx);
                return window.prevent_default();
            }
            #[cfg(target_os = "linux")]
            super::pointer_lock::pressed(window);
            if e.button == MouseButton::Left {
                drag_out::pressed(e.position);
            }
            let clicks = e.click_count as u32;
            input(|h| (h.mouse)(1, e.position.x.into(), e.position.y.into(), button(e.button), clicks, mask(e.modifiers)));
            settle(window, cx);
            window.prevent_default();
        }
    });
    window.on_mouse_event(|e: &MouseUpEvent, phase, window, cx| {
        if phase.bubble() && e.button == MouseButton::Left {
            drag_out::released();
        }
        if phase.bubble() && !cx.has_active_drag() {
            panes::enter(window);
            if frame::release(e.position, window, cx) {
                return;
            }
            let clicks = e.click_count as u32;
            input(|h| (h.mouse)(2, e.position.x.into(), e.position.y.into(), button(e.button), clicks, mask(e.modifiers)));
            settle(window, cx);
        }
    });
    window.on_mouse_event(|e: &MouseExitEvent, phase, window, cx| {
        if phase.bubble() {
            panes::enter(window);
            frame::exited(window);
            input(|h| (h.mouse)(3, e.position.x.into(), e.position.y.into(), 0, 0, 0));
            settle(window, cx);
        }
    });
    window.on_mouse_event(|e: &ScrollEvent, phase, window, cx| {
        if phase.bubble() {
            panes::enter(window);
            if frame::covers(e.position, window, cx) {
                return;
            }
            if e.touch_phase == gpui::TouchPhase::Cancelled {
                MOMENTUM.take();
                if let Some(cancel) = SCROLL_CANCEL.get() {
                    cancel();
                    settle(window, cx);
                }
                return;
            }
            let unit = match e.delta {
                ScrollDelta::Pixels(d) => super::scroll::ScrollUnit::Pixels { dx: d.x.into(), dy: d.y.into() },
                ScrollDelta::Lines(d) => super::scroll::ScrollUnit::Lines { dx: d.x, dy: d.y },
                ScrollDelta::Pages(d) => {
                    let page = window.viewport_size();
                    let line = super::scroll::DEFAULT_LINE_HEIGHT_PX;
                    super::scroll::ScrollUnit::Lines { dx: d.x * f32::from(page.width) / line, dy: d.y * f32::from(page.height) / line }
                }
            };
            let normalized = super::scroll::normalize(unit, super::scroll::DEFAULT_LINE_HEIGHT_PX);
            let momentum = MOMENTUM.take();
            let (x, y) = (e.position.x.into(), e.position.y.into());
            let is_finger = e.source == gpui::ScrollSource::Touch;
            if is_finger && e.touch_phase == gpui::TouchPhase::Ended && momentum.continues(now()) {
                if matches!(momentum, Momentum::Moves(_)) {
                    if !normalized.is_zero() {
                        step(x, y, normalized.dx, normalized.dy);
                    }
                    step(x, y, 0., 0.);
                    settle(window, cx);
                }
                return;
            }
            let momentum_arrives = is_finger || cfg!(any(target_os = "macos", target_os = "windows"));
            if momentum_arrives && normalized.precise && e.touch_phase == gpui::TouchPhase::Moved && momentum.continues(now()) {
                let next = momentum.next(normalized.is_zero(), now(), || step(x, y, normalized.dx, normalized.dy));
                MOMENTUM.set(next);
                if cfg!(target_os = "windows") && !is_finger && matches!((momentum, next), (Momentum::Waits(_), Momentum::Moves(_))) {
                    await_rest(e.position, window);
                }
                return settle(window, cx);
            }
            if (is_finger || cfg!(target_os = "windows")) && matches!(momentum, Momentum::Moves(_)) {
                step(x, y, 0., 0.);
            }
            let started = normalized.precise && e.touch_phase == gpui::TouchPhase::Started;
            if started && let Some(start) = SCROLL_START.get() {
                start();
            }
            if !normalized.is_zero() {
                SCROLL_MODIFIERS.set(mask(e.modifiers));
                input(|h| (h.scroll)(x, y, normalized.dx, normalized.dy, normalized.precise));
            }
            if started || !normalized.is_zero() {
                settle(window, cx);
            }
            let lifted = normalized.precise && e.touch_phase == gpui::TouchPhase::Ended;
            if lifted {
                let taken = LIFT.get().is_some_and(|lift| lift()) || is_finger && cfg!(target_os = "linux");
                MOMENTUM.set(Momentum::lifted(taken, now()));
                settle(window, cx);
            }
        }
    });
}

pub(super) fn bundled_fonts() -> Vec<std::borrow::Cow<'static, [u8]>> {
    #[cfg(target_os = "linux")]
    let fonts: &[&'static [u8]] = &[
        include_bytes!("../../fonts/IBMPlexSans-Regular.ttf"),
        include_bytes!("../../fonts/IBMPlexSans-Italic.ttf"),
        include_bytes!("../../fonts/IBMPlexSans-Medium.ttf"),
        include_bytes!("../../fonts/IBMPlexSans-SemiBold.ttf"),
        include_bytes!("../../fonts/IBMPlexSans-SemiBoldItalic.ttf"),
    ];
    #[cfg(target_os = "windows")]
    let fonts: &[&'static [u8]] = &[include_bytes!("../../fonts/LoomFlags.ttf"), include_bytes!("../../fonts/LoomEmoji.ttf")];
    #[cfg(target_os = "macos")]
    let fonts: &[&'static [u8]] = &[];
    fonts.iter().copied().map(Into::into).collect()
}

#[cfg(any(target_os = "linux", target_os = "windows"))]
pub fn load_fonts(cx: &mut App) {
    if let Err(e) = cx.text_system().add_fonts(bundled_fonts()) {
        eprintln!("Loom fonts: {e}");
    }
}

#[cfg(target_os = "macos")]
pub fn load_fonts(cx: &mut App) {
    cx.set_font_smoothing(false);
}

fn report_presence(window: &Window) {
    let (active, visible) = panes::report(window);
    for changed in PRESENCE.with_borrow(Vec::clone) {
        changed(active, visible);
    }
    #[cfg(target_os = "windows")]
    super::window_handle::report(window);
}

pub fn screen_view(window: &mut Window, cx: &mut Context<Screen>) -> Screen {
    pane_view(panes::free(), window, cx)
}

pub(super) fn pane_view(pane: u32, window: &mut Window, cx: &mut Context<Screen>) -> Screen {
    panes::opened(pane, window);
    #[cfg(any(target_os = "linux", target_os = "windows"))]
    super::window_icon::show(pane, window);
    place::scale(pane, window, cx);
    surface::opened();
    surface::set_visible(window.is_visible());
    if let Some(id) = IDENTITY.with_borrow(Option::clone) {
        window.set_app_id(&id);
    }
    let focus = cx.focus_handle();
    field::start(&focus);
    held_keys::forget();
    window.focus(&focus, cx);
    let visibility = window.observe_window_visibility(|visibility, window, _| {
        panes::enter(window);
        surface::set_visible(visibility.is_visible());
        report_presence(window);
        if visibility.is_visible() {
            window.refresh();
        }
    });
    let activation = cx.observe_window_activation(window, move |_, window, cx| {
        panes::enter(window);
        stay::seen(pane, window);
        if !window.is_window_active() {
            super::pointer_lock::loom_pointer_unlock();
            tell_modifiers(Modifiers::none(), window, cx);
        }
        report_presence(window);
        #[cfg(target_os = "linux")]
        super::monitors::follow(pane, window, cx);
        if !window.is_window_active() && held_keys::release_all() {
            settle(window, cx);
        }
        #[cfg(target_os = "linux")]
        if window.is_window_active() && panes::windows().len() > 1 {
            let handle = window.window_handle();
            cx.spawn(async move |_, cx| super::parent::name(handle, cx).await).detach();
        }
        window.refresh();
    });
    window.on_window_should_close(cx, move |window, cx| {
        panes::enter(window);
        if stay::takes_close(pane, window) {
            return false;
        }
        let closes = panes::may_close(pane);
        settle(window, cx);
        cx.defer(open_asked);
        closes
    });
    let bounds = cx.observe_window_bounds(window, |_, window, cx| {
        panes::enter(window);
        place::moved(window, cx);
        #[cfg(target_os = "windows")]
        super::web::moved();
    });
    report_presence(window);
    #[cfg(target_os = "linux")]
    {
        super::monitors::follow(pane, window, cx);
        cx.observe_window_display(window, move |_, window, cx| super::monitors::follow(pane, window, cx)).detach();
    }
    Screen { pane, focus, _visibility: visibility, _activation: activation, _bounds: bounds }
}

fn signals() -> futures::channel::mpsc::UnboundedReceiver<()> {
    let (send, receive) = futures::channel::mpsc::unbounded();
    if let Ok(mut signals) = SIGNALS.lock() {
        if signals.waiting {
            let _ = send.unbounded_send(());
        }
        signals.send = Some(send);
    }
    receive
}

fn attend() {
    if let Ok(mut signals) = SIGNALS.lock() {
        signals.waiting = false;
    }
    if let Some(work) = ATTEND.get() {
        panes::enter_front();
        work();
        panes::share_requests();
    }
}

#[ffi_export]
pub fn loom_host_identify(id: char_p::Ref<'_>) {
    IDENTITY.set(Some(id.to_str().to_owned()));
}

#[ffi_export]
pub fn loom_host_title(text: char_p::Ref<'_>) {
    PENDING.with_borrow_mut(|p| p.title = Some(text.to_str().to_owned()));
}

#[ffi_export]
pub fn loom_host_attend(work: extern "C" fn()) {
    ATTEND.set(Some(work));
}

#[ffi_export]
pub fn loom_host_takes_mouse(takes: bool) {
    PENDING.with_borrow_mut(|p| p.takes_mouse = Some(takes));
}

#[ffi_export]
pub fn loom_host_signal() {
    let Ok(mut signals) = SIGNALS.lock() else { return };
    if !std::mem::replace(&mut signals.waiting, true) {
        if let Some(send) = &signals.send {
            let _ = send.unbounded_send(());
        }
    }
}

pub fn screen(window: &mut Window, cx: &mut App) -> gpui::Entity<Screen> {
    cx.new(|cx| screen_view(window, cx))
}

pub(super) fn ask_full_screen(wanted: Option<bool>) {
    PENDING.with_borrow_mut(|p| p.full_screen = Some(wanted));
    loom_host_signal();
}

pub(super) fn ask_move(clicks: u32) {
    PENDING.with_borrow_mut(|p| p.moves = Some(clicks));
}

pub(super) fn change_windows(cx: &mut App) {
    open_asked(cx);
    panes::close_asked(cx);
}

pub(super) fn open_asked(cx: &mut App) {
    for asked in panes::asked() {
        let near = if cfg!(target_os = "macos") { None } else { panes::front_display(cx) };
        let options = match place::floating(asked.id, cx) {
            Some((frame, kind)) => floating_options(frame, kind),
            None => options(asked.id, asked.title, place::extent(asked.width, asked.height), near, cx),
        };
        let window = cx.open_window(options, move |window, cx| cx.new(|cx| pane_view(asked.id, window, cx)));
        await_later(asked.id, window, cx);
    }
}

fn await_later(id: u32, window: Task<gpui::Result<WindowHandle<Screen>>>, cx: &mut App) {
    cx.spawn(async move |cx| {
        let window = opened(window, cx).await;
        cx.update(|cx| {
            if window.is_some() {
                return change_windows(cx);
            }
            panes::failed(id);
            if panes::windows().is_empty() && !panes::is_opening() {
                refuse(cx);
            }
        });
    })
    .detach();
}

fn floating_options(frame: Bounds<Pixels>, kind: WindowKind) -> WindowOptions {
    let (frame, display_id) = place::destination(frame);
    WindowOptions {
        display_id,
        window_bounds: Some(WindowBounds::Windowed(frame)),
        titlebar: None,
        focus: false,
        kind,
        is_resizable: false,
        window_background: WindowBackgroundAppearance::Transparent,
        ..Default::default()
    }
}

fn options(id: u32, title: String, extent: gpui::Size<Pixels>, near: Option<gpui::DisplayId>, cx: &App) -> WindowOptions {
    let titlebar = Some(place::title_bar(id, title));
    let (bounds, least, display_id) = place::opening(id, extent, near, cx);
    WindowOptions {
        window_bounds: Some(bounds),
        display_id,
        window_min_size: least,
        titlebar,
        #[cfg(feature = "capture")]
        is_resizable: TICK.get().is_none(),
        ..Default::default()
    }
}

thread_local! {
    static REFUSED: Cell<bool> = const { Cell::new(false) };
}

async fn opened(window: Task<gpui::Result<WindowHandle<Screen>>>, cx: &mut AsyncApp) -> Option<WindowHandle<Screen>> {
    let window = match cx.update(|cx| cx.compositor_name()) {
        "headless" if std::env::var_os("GPUI_HEADLESS").is_none() => {
            Err("there is no display, neither WAYLAND_DISPLAY nor DISPLAY names one".to_owned())
        }
        _ => window.await.map_err(|error| format!("{error:#}")),
    };
    window.inspect_err(|reason| eprintln!("Loom window: {reason}")).ok()
}

fn refuse(cx: &mut App) {
    REFUSED.set(true);
    cx.quit();
}

#[ffi_export]
pub fn loom_host_run(
    title: char_p::Ref<'_>,
    width: f32,
    height: f32,
    frame: extern "C" fn(f32, f32, f32, f64),
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
) -> bool {
    HOOKS.set(Some(Hooks { frame, input: Some(Input { mouse, scroll, key }) }));
    #[cfg(target_os = "windows")]
    super::trace::install();
    let title = title.to_str().to_owned();
    let extent = place::extent(width, height);
    REFUSED.set(false);
    let ended = std::panic::catch_unwind(|| {
        let platform = gpui_platform::current_platform(false);
        text::install_platform(platform.text_system());
        let app = gpui::Application::with_platform(platform).with_quit_mode(gpui::QuitMode::LastWindowClosed);
        app.run(move |cx: &mut App| {
            load_fonts(cx);
            #[cfg(target_os = "windows")]
            super::displays::watch(cx);
            #[cfg(target_os = "windows")]
            super::notify_icon::watch(cx);
            #[cfg(target_os = "windows")]
            super::taskbar::watch(cx);
            #[cfg(target_os = "windows")]
            super::window_handle::watch(cx);
            #[cfg(target_os = "windows")]
            super::workspace::watch(cx);
            #[cfg(target_os = "linux")]
            super::monitors::watch(cx);
            #[cfg(target_os = "linux")]
            super::keyboard::watch(cx);
            #[cfg(target_os = "windows")]
            super::layouts::watch(cx);
            super::idle::watch(cx);
            let first = options(0, title, extent, None, cx);
            let window = cx.open_window(first, screen);
            let mut ready = futures::stream::select(media::notify().map(|_| false), signals().map(|_| true));
            cx.spawn(async move |cx| {
                let Some(window) = opened(window, cx).await else {
                    cx.update(refuse);
                    return Ok(());
                };
                window.update(cx, |_, window, _| glass::prepare(window))?;
                #[cfg(target_os = "linux")]
                window.update(cx, |_, window, cx| super::activation::follow(window, cx))?;
                #[cfg(target_os = "linux")]
                cx.spawn(async move |cx| super::parent::name(window.into(), cx).await).detach();
                #[cfg(feature = "capture")]
                if TICK.get().is_some() {
                    window.update(cx, |_, window, _| window.resize(extent))?;
                }
                while let Some(signalled) = ready.next().await {
                    if signalled {
                        attend();
                    }
                    let switched = signalled && super::screen_reader::changed();
                    cx.update(|cx| {
                        change_windows(cx);
                        place::move_asked(cx);
                        for handle in panes::windows() {
                            let _ = handle.update(cx, |_, window, cx| {
                                panes::enter(window);
                                place::scale(panes::current(), window, cx);
                                if switched {
                                    if !super::screen_reader::is_running() {
                                        access::withdraw(window, cx);
                                    }
                                    window.refresh();
                                }
                                if signalled {
                                    settle(window, cx);
                                } else if surface::request_redraw() {
                                    request_frame(window);
                                }
                            });
                        }
                        stay::settle(cx);
                    });
                }
                gpui::Result::<()>::Ok(())
            })
            .detach_and_log_err(cx);
            cx.activate(true);
        });
        #[cfg(target_os = "linux")]
        super::pasteboard::keep();
    });
    ended.is_ok() && !REFUSED.get()
}

#[cfg(feature = "capture")]
thread_local! {
    static CUT: std::cell::Cell<Option<[u32; 4]>> = const { std::cell::Cell::new(None) };
    static CAPTURE_FONTS: std::cell::OnceCell<std::sync::Arc<dyn gpui::PlatformTextSystem>> = const { std::cell::OnceCell::new() };
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_cut(x: u32, y: u32, width: u32, height: u32) {
    CUT.set(Some([x, y, width, height]));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_capture(
    path: char_p::Ref<'_>,
    width: f32,
    height: f32,
    scale: f32,
    frame: extern "C" fn(f32, f32, f32, f64),
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
    step: extern "C" fn(u32) -> bool,
) -> bool {
    HOOKS.set(Some(Hooks { frame, input: Some(Input { mouse, scroll, key }) }));
    CUT.set(None);
    drag_out::released();
    let result = (|| -> gpui::Result<()> {
        let loaded = CAPTURE_FONTS.with(|fonts| fonts.get().is_some());
        let fonts = CAPTURE_FONTS.with(|fonts| fonts.get_or_init(gpui_platform::current_text_system).clone());
        text::install_platform(fonts.clone());
        let mut cx = gpui::TestAppContext::builder().with_text_system(fonts).with_renderer_factory(gpui_platform::current_headless_renderer).build();
        if !loaded || cfg!(target_os = "macos") {
            cx.update(load_fonts);
        }
        let extent = size(px(width.clamp(16., 8192.)), px(height.clamp(16., 8192.)));
        let window: gpui::AnyWindowHandle = cx.open_headless_window(extent, screen)?.into();
        cx.platform().window(window).unwrap().simulate_scale_factor_change(scale.clamp(1., 4.));
        let draw = |cx: &mut gpui::TestAppContext| -> gpui::Result<()> {
            for _ in 0..16 {
                cx.update_window(window, |_, window, cx| {
                    window.refresh();
                    window.draw(cx).clear(cx);
                })?;
                if !media::wait() {
                    break;
                }
            }
            Ok(())
        };
        draw(&mut cx)?;
        for index in 0.. {
            if !step(index) {
                break;
            }
            for step in QUEUE.take() {
                cx.update_window(window, |_, window, cx| match step {
                    Step::Input(gpui::PlatformInput::KeyDown(event)) => {
                        let keystroke = event.keystroke.with_simulated_ime();
                        let text = keystroke.key_char.clone();
                        if !window.dispatch_keystroke(keystroke, cx) && let Some(text) = text {
                            field::replay(0, &text, None, window, cx);
                        }
                    }
                    Step::Input(event) => {
                        window.dispatch_event(event, cx);
                    }
                    Step::Text(kind, text, selected) => field::replay(kind, &text, selected, window, cx),
                })?;
                draw(&mut cx)?;
            }
            draw(&mut cx)?;
        }
        panes::drop_asked();
        let image = cx.update_window(window, |_, window, _| window.render_to_image())??;
        let extent = image.size();
        let mut pixels = image.into_bytes();
        for p in pixels.chunks_exact_mut(4) {
            p.swap(0, 2);
        }
        let (width, height) = (extent.width.0 as u32, extent.height.0 as u32);
        let Some([x, y, w, h]) = CUT.take() else {
            image::save_buffer(path.to_str(), &pixels, width, height, image::ColorType::Rgba8)?;
            return Ok(());
        };
        if w > 0 && h > 0 {
            let whole = image::RgbaImage::from_raw(width, height, pixels).ok_or_else(|| std::io::Error::other("a frame without all of its pixels"))?;
            image::imageops::crop_imm(&whole, x, y, w, h).to_image().save(path.to_str())?;
        }
        Ok(())
    })();
    surface::recycle();
    if let Err(e) = &result {
        eprintln!("Loom capture: {e:#}");
    }
    result.is_ok()
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_mouse(kind: u32, x: f32, y: f32, secondary: bool, clicks: u32) {
    let position = gpui::point(px(x), px(y));
    let button = if secondary { MouseButton::Right } else { MouseButton::Left };
    let modifiers = Modifiers::default();
    let click_count = clicks as usize;
    let event = match kind {
        0 | 3 => gpui::PlatformInput::MouseMove(MouseMoveEvent { position, pressed_button: (kind == 3).then_some(button), modifiers }),
        1 => gpui::PlatformInput::MouseDown(MouseDownEvent { button, position, modifiers, click_count, first_mouse: false }),
        _ => gpui::PlatformInput::MouseUp(MouseUpEvent { button, position, modifiers, click_count }),
    };
    QUEUE.with_borrow_mut(|q| q.push(Step::Input(event)));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_files(x: f32, y: f32, paths: char_p::Ref<'_>, released: bool) {
    let position = gpui::point(px(x), px(y));
    let paths = gpui::ExternalPaths(paths.to_str().split('\n').map(Into::into).collect());
    let last = if released { gpui::FileDropEvent::Submit { position } } else { gpui::FileDropEvent::Exited };
    QUEUE.with_borrow_mut(|q| {
        for event in [gpui::FileDropEvent::Entered { position, paths }, gpui::FileDropEvent::Pending { position }, last] {
            q.push(Step::Input(gpui::PlatformInput::FileDrop(event)));
        }
    });
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_text(kind: u32, text: char_p::Ref<'_>, start: u32, end: u32) {
    let step = Step::Text(kind, text.to_str().to_owned(), field::range(start, end));
    QUEUE.with_borrow_mut(|q| q.push(step));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_scroll(x: f32, y: f32, dx: f32, dy: f32) {
    let event = ScrollEvent {
        position: gpui::point(px(x), px(y)),
        delta: ScrollDelta::Pixels(gpui::point(px(dx), px(dy))),
        ..Default::default()
    };
    QUEUE.with_borrow_mut(|q| q.push(Step::Input(gpui::PlatformInput::Scroll(event))));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_swipe(x: f32, y: f32, dx: f32) {
    loom_host_send_scroll(x, y, dx, 0.);
    let lift = ScrollEvent {
        position: gpui::point(px(x), px(y)),
        delta: ScrollDelta::Pixels(gpui::Point::default()),
        touch_phase: gpui::TouchPhase::Ended,
        ..Default::default()
    };
    QUEUE.with_borrow_mut(|q| q.push(Step::Input(gpui::PlatformInput::Scroll(lift))));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_pinch(x: f32, y: f32, scale: f32) {
    let position = gpui::point(px(x), px(y));
    let steps = [(gpui::TouchPhase::Started, 0.), (gpui::TouchPhase::Moved, scale - 1.), (gpui::TouchPhase::Ended, 0.)];
    QUEUE.with_borrow_mut(|q| {
        for (phase, delta) in steps {
            q.push(Step::Input(gpui::PlatformInput::Pinch(gpui::PinchEvent { position, delta, phase, ..Default::default() })));
        }
    });
}

#[cfg(all(feature = "capture", target_os = "macos"))]
const HOST: gpui::OperatingSystem = gpui::OperatingSystem::Mac;
#[cfg(all(feature = "capture", target_os = "windows"))]
const HOST: gpui::OperatingSystem = gpui::OperatingSystem::Windows;
#[cfg(all(feature = "capture", not(any(target_os = "macos", target_os = "windows"))))]
const HOST: gpui::OperatingSystem = gpui::OperatingSystem::Linux;

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_key(text: char_p::Ref<'_>, typed: bool, held: bool) -> bool {
    let text = text.to_str();
    let keystroke = if typed {
        Ok(gpui::Keystroke { modifiers: Modifiers::default(), key: text.to_lowercase(), key_char: Some(text.to_owned()) })
    } else {
        gpui::Keystroke::parse_with_os(text, HOST)
    };
    let Ok(keystroke) = keystroke else { return false };
    let up = (!held).then(|| Step::Input(gpui::PlatformInput::KeyUp(KeyUpEvent { keystroke: keystroke.clone() })));
    let down = KeyDownEvent { keystroke, is_held: false, prefer_character_input: false };
    QUEUE.with_borrow_mut(|q| {
        q.push(Step::Input(gpui::PlatformInput::KeyDown(down)));
        q.extend(up);
    });
    true
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_send_key_up(text: char_p::Ref<'_>) -> bool {
    let Ok(keystroke) = gpui::Keystroke::parse_with_os(text.to_str(), HOST) else { return false };
    QUEUE.with_borrow_mut(|q| q.push(Step::Input(gpui::PlatformInput::KeyUp(KeyUpEvent { keystroke }))));
    true
}

#[cfg(feature = "capture")]
pub fn install_hooks(
    frame: extern "C" fn(f32, f32, f32, f64),
    mouse: extern "C" fn(u32, f32, f32, u32, u32, u32),
    scroll: extern "C" fn(f32, f32, f32, f32, bool),
    key: extern "C" fn(u32, u32, u32),
) {
    HOOKS.set(Some(Hooks { frame, input: Some(Input { mouse, scroll, key }) }));
}

#[cfg(feature = "capture")]
pub fn request_redraw() {
    let _ = surface::request_redraw();
}

#[cfg(feature = "capture")]
pub fn paint_probe(width: f32, height: f32) {
    let radius = width.min(height) * 0.28;
    super::stage::loom_quad(0., 0., width, height, 0., 0., 0., 0., 0x1b1f2a, 0., 0);
    super::stage::loom_quad(
        width * 0.5 - radius,
        height * 0.5 - radius,
        radius * 2.,
        radius * 2.,
        radius,
        radius,
        radius,
        radius,
        0xf4a12a,
        0.,
        0,
    );
}

#[cfg(feature = "capture")]
pub fn retain_probe_text() -> u32 {
    text::loom_text_begin();
    text::loom_text_span(
        c"Loom".into(),
        c"IBM Plex Sans".into(),
        16.,
        400.,
        0,
        0xffffffff,
        0.,
        0.,
    );
    text::loom_text_line(0, u32::MAX, false, 0, 0);
    text::loom_text_end()
}

pub fn redraw_alone() {
    PENDING.with_borrow_mut(|p| p.redraw_alone = true);
}

#[ffi_export]
pub fn loom_host_redraw() {
    PENDING.with_borrow_mut(|p| p.redraw = true);
}

#[ffi_export]
pub fn loom_host_drawing() {
    panes::share_requests();
    PENDING.with_borrow_mut(|p| (p.redraw, p.redraw_alone) = (false, false));
}

#[ffi_export]
pub fn loom_host_refresh() -> f64 {
    REFRESH.get()
}

#[cfg(not(feature = "capture"))]
#[ffi_export]
pub fn loom_host_lifecycle() -> bool {
    false
}

#[ffi_export]
pub fn loom_host_active() -> bool {
    ACTIVE.get()
}

#[ffi_export]
pub fn loom_host_presence(changed: extern "C" fn(bool, bool)) {
    PRESENCE.with_borrow_mut(|heard| heard.push(changed));
}

#[ffi_export]
pub fn loom_host_activate() {
    activate(stay::comes_back(panes::current() == stay::MAIN));
}

#[ffi_export]
pub fn loom_host_activate_main() {
    activate(stay::comes_back(true));
}

fn activate(comes_back: bool) {
    PENDING.with_borrow_mut(|p| (p.activate, p.hide) = (!comes_back, false));
    loom_host_signal();
}

#[ffi_export]
pub fn loom_host_hide() {
    PENDING.with_borrow_mut(|p| (p.activate, p.hide) = (false, !stay::hides_current()));
    loom_host_signal();
}

#[ffi_export]
pub fn loom_host_attention() {
    PENDING.with_borrow_mut(|p| p.attention = true);
    loom_host_signal();
}

#[ffi_export]
pub fn loom_host_wake(seconds: f64) {
    if seconds.is_finite() {
        PENDING.with_borrow_mut(|p| p.wake = Some(p.wake.map_or(seconds, |w| w.min(seconds)).max(0.)));
    }
}

#[ffi_export]
pub fn loom_host_pace(seconds: f64) {
    if seconds.is_finite() {
        PENDING.with_borrow_mut(|p| p.pace = Some(p.pace.map_or(seconds, |pace| pace.min(seconds)).max(0.)));
    }
}

#[ffi_export]
pub fn loom_host_link(seconds: f64) {
    PENDING.with_borrow_mut(|p| p.link = Some(seconds));
}

#[cfg(feature = "capture")]
#[ffi_export]
pub fn loom_host_on_tick(tick: extern "C" fn() -> f64) {
    TICK.set(Some(tick));
}

#[ffi_export]
pub fn loom_host_on_paste(paste: extern "C" fn()) {
    PASTE.set(Some(paste));
}

#[ffi_export]
pub fn loom_host_on_glide(step: extern "C" fn(f32, f32, f32, f32) -> bool) {
    STEP.set(Some(step));
}

#[ffi_export]
pub fn loom_host_on_lift(lift: extern "C" fn() -> bool) {
    LIFT.set(Some(lift));
}

#[ffi_export]
pub fn loom_host_scroll_modifiers() -> u32 {
    SCROLL_MODIFIERS.get()
}

#[ffi_export]
pub fn loom_host_on_scroll_start(start: extern "C" fn()) {
    SCROLL_START.set(Some(start));
}

#[ffi_export]
pub fn loom_host_on_scroll_cancel(cancel: extern "C" fn()) {
    SCROLL_CANCEL.set(Some(cancel));
}

#[ffi_export]
pub fn loom_host_paste() {
    PENDING.with_borrow_mut(|p| p.paste = true);
}

#[ffi_export]
pub fn loom_host_paste_selection() {
    PENDING.with_borrow_mut(|p| p.paste_selection = true);
}

#[ffi_export]
pub fn loom_host_select(text: char_p::Ref<'_>) {
    PENDING.with_borrow_mut(|p| p.selection = Some(text.to_str().to_owned()));
}

#[ffi_export]
pub fn loom_host_copy(text: char_p::Ref<'_>) {
    PENDING.with_borrow_mut(|p| p.copy = Some(text.to_str().to_owned()));
}

#[ffi_export]
pub fn loom_host_open_url(url: char_p::Ref<'_>) {
    let url = url.to_str();
    if url.starts_with("https://") || url.starts_with("http://") {
        PENDING.with_borrow_mut(|p| p.url = Some(url.to_owned()));
    }
}

pub fn shield_unless_asked(wanted: bool) {
    PENDING.with_borrow_mut(|p| p.shield = p.shield.or(Some(wanted)));
}

#[ffi_export]
pub fn loom_host_shield(wanted: bool) {
    PENDING.with_borrow_mut(|p| p.shield = Some(wanted));
}

#[ffi_export]
pub fn loom_host_quit() {
    stay::quits();
    PENDING.with_borrow_mut(|p| p.quit = true);
}

#[cfg(all(test, target_os = "linux"))]
mod start_tests;
#[cfg(all(test, target_os = "linux"))]
mod sway_tests;
#[cfg(all(test, target_os = "linux"))]
pub mod x11_tests;

#[cfg(all(test, feature = "capture"))]
mod step_tests;
#[cfg(all(test, feature = "capture"))]
mod touch_tests;

#[cfg(all(test, feature = "capture"))]
mod tests {
    use super::*;
    use gpui::TestAppContext;

    #[derive(Clone, Copy, Debug, PartialEq)]
    enum Received {
        Key(&'static str, u32),
        Paste,
    }

    thread_local! {
        static RECEIVED: RefCell<Vec<Received>> = RefCell::default();
    }

    extern "C" fn frame(_: f32, _: f32, _: f32, _: f64) {}
    extern "C" fn mouse(_: u32, _: f32, _: f32, _: u32, _: u32, _: u32) {}
    extern "C" fn scroll(_: f32, _: f32, _: f32, _: f32, _: bool) {}
    extern "C" fn key(_: u32, key: u32, modifiers: u32) {
        RECEIVED.with_borrow_mut(|r| r.push(Received::Key(NAMED[key as usize], modifiers)));
    }
    extern "C" fn paste() {
        RECEIVED.with_borrow_mut(|r| r.push(Received::Paste));
    }

    fn received(strokes: &[&'static str]) -> Vec<Vec<Received>> {
        pressed(strokes, false)
    }

    fn pressed(strokes: &[&'static str], is_held: bool) -> Vec<Vec<Received>> {
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scroll, key);
        PASTE.set(Some(paste));
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        strokes
            .iter()
            .map(|stroke| {
                let event = KeyDownEvent { keystroke: Keystroke::parse(stroke).unwrap(), is_held, prefer_character_input: false };
                cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(gpui::PlatformInput::KeyDown(event), cx)).unwrap();
                RECEIVED.take()
            })
            .collect()
    }

    #[test]
    fn a_held_letter_reaches_the_screen_as_repeated_text() {
        thread_local! {
            static KINDS: RefCell<Vec<u32>> = RefCell::default();
        }
        extern "C" fn edited(kind: u32, _: u32, _: u32, _: u32, _: char_p::Raw, _: u32, _: u32) {
            KINDS.with_borrow_mut(|kinds| kinds.push(kind));
        }
        extern "C" fn rect(_: u32, _: u32, _: u32) -> field::LoomHostRect {
            field::LoomHostRect::default()
        }
        extern "C" fn index(_: u32, _: f32, _: f32) -> u32 {
            u32::MAX
        }

        field::reset();
        field::loom_host_text_input(edited, rect, index);
        pressed(&["w->w"], false);
        pressed(&["w->w"], true);
        assert_eq!(KINDS.take(), [0, 9]);
    }

    #[test]
    fn a_moving_screen_is_described_ten_times_a_second_and_once_more_when_it_stops() {
        thread_local! {
            static DESCRIBED: RefCell<Vec<bool>> = RefCell::default();
            static MOVING: Cell<bool> = const { Cell::new(true) };
        }
        extern "C" fn animate(_: f32, _: f32, _: f32, _: f64) {
            DESCRIBED.with_borrow_mut(|d| d.push(access::loom_access_active()));
            if MOVING.get() {
                loom_host_redraw();
            }
        }

        let _guard = media::tests::exclusive();
        forget();
        surface::recycle();
        MOVING.set(true);
        install_hooks(animate, mouse, scroll, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
        visual.simulate_accessibility_activation();
        visual.update(|window, _| window.activate_window());
        visual.run_until_parked();
        visual.update(|window, cx| window.draw(cx).clear(cx));
        visual.run_until_parked();
        DESCRIBED.take();
        let show = |visual: &mut gpui::VisualTestContext, time: f64| {
            TEST_TIME.set(Some(time));
            visual.platform_window().simulate_scheduled_frame();
            visual.run_until_parked();
        };
        for frame in 0..25 {
            show(&mut visual, 10. + f64::from(frame) / 100.);
        }
        let described = DESCRIBED.take();
        assert_eq!((described.len(), described.iter().filter(|&&d| d).count()), (25, 3));

        MOVING.set(false);
        show(&mut visual, 10.25);
        TEST_TIME.set(Some(10.35));
        visual.advance_clock(Duration::from_millis(100));
        visual.run_until_parked();
        show(&mut visual, 10.35);
        assert_eq!(DESCRIBED.take(), [false, true]);

        visual.advance_clock(Duration::from_secs(1));
        visual.run_until_parked();
        show(&mut visual, 11.35);
        assert!(DESCRIBED.take().is_empty(), "a still screen wakes no more");

        TEST_TIME.set(None);
        drop(visual);
        drop(cx);
        forget();
        surface::recycle();
    }

    thread_local! {
        static PREPARED: Cell<u32> = const { Cell::new(0) };
        static FRAME_REDRAWS: Cell<bool> = const { Cell::new(false) };
        static MOUSE_REDRAWS: Cell<bool> = const { Cell::new(false) };
        static PACES: Cell<bool> = const { Cell::new(false) };
        static STEPS: Cell<bool> = const { Cell::new(false) };
    }

    extern "C" fn animated_frame(_: f32, _: f32, _: f32, _: f64) {
        PREPARED.set(PREPARED.get() + 1);
        if STEPS.get() {
            loom_host_redraw();
            loom_host_drawing();
        }
        stage::loom_quad(PREPARED.get() as f32, 0., 10., 10., 0., 0., 0., 0., 0xff00_00ff, 0., 0);
        if FRAME_REDRAWS.get() {
            loom_host_redraw();
        }
        if PACES.get() {
            loom_host_pace(1. / 60.);
        } else {
            loom_host_wake(0.008);
        }
    }

    extern "C" fn animated_mouse(_: u32, _: f32, _: f32, _: u32, _: u32, _: u32) {
        if MOUSE_REDRAWS.get() {
            loom_host_redraw();
        }
    }

    struct Animated {
        frame_redraws: bool,
        mouse_redraws: Option<bool>,
        is_described: bool,
    }

    fn prepared_and_shown(animated: Animated) -> Vec<(u32, u32)> {
        let _guard = media::tests::exclusive();
        forget();
        surface::recycle();
        PREPARED.set(0);
        FRAME_REDRAWS.set(animated.frame_redraws);
        MOUSE_REDRAWS.set(animated.mouse_redraws == Some(true));
        TEST_TIME.set(Some(10.));
        install_hooks(animated_frame, animated_mouse, scroll, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
        if animated.is_described {
            visual.simulate_accessibility_activation();
        }
        visual.update(|window, _| window.activate_window());
        visual.run_until_parked();
        visual.update(|window, cx| window.draw(cx).clear(cx));
        visual.run_until_parked();
        let counts = (1..=6)
            .map(|frame| {
                let before = (PREPARED.get(), surface::snapshot().frames);
                if animated.mouse_redraws.is_some() {
                    let position = gpui::point(px(20. + frame as f32), px(40.));
                    let event = MouseMoveEvent { position, pressed_button: None, modifiers: Modifiers::default() };
                    visual.update(|window, cx| window.dispatch_event(gpui::PlatformInput::MouseMove(event), cx));
                }
                TEST_TIME.set(Some(10. + f64::from(frame) / 120.));
                visual.platform_window().simulate_scheduled_frame();
                visual.run_until_parked();
                (PREPARED.get() - before.0, surface::snapshot().frames - before.1)
            })
            .collect();
        TEST_TIME.set(None);
        drop(visual);
        drop(cx);
        forget();
        surface::recycle();
        counts
    }

    #[test]
    fn a_redraw_and_a_short_wake_prepare_one_frame() {
        let counts = prepared_and_shown(Animated { frame_redraws: true, mouse_redraws: None, is_described: false });
        assert_eq!(counts, [(1, 1); 6]);
    }

    #[test]
    fn a_pointer_redraw_between_animation_frames_prepares_no_second_frame() {
        let counts = prepared_and_shown(Animated { frame_redraws: false, mouse_redraws: Some(true), is_described: false });
        assert_eq!(counts, [(1, 1); 6]);
    }

    #[test]
    fn pointer_input_keeps_the_next_animation_frame_for_a_screen_reader() {
        let counts = prepared_and_shown(Animated { frame_redraws: false, mouse_redraws: Some(false), is_described: true });
        assert_eq!(counts, [(1, 1); 6]);
    }

    #[test]
    fn a_change_before_the_drawing_prepares_no_second_frame() {
        (PACES.set(true), STEPS.set(true));
        let counts = prepared_and_shown(Animated { frame_redraws: false, mouse_redraws: None, is_described: false });
        (PACES.set(false), STEPS.set(false));
        assert_eq!(counts, [(0, 0), (1, 1), (0, 0), (1, 1), (0, 0), (1, 1)]);
    }

    #[test]
    fn a_link_that_ends_prepares_no_frame_and_leaves_the_pace_of_the_picture() {
        thread_local! {
            static LINKS: Cell<bool> = const { Cell::new(false) };
        }
        extern "C" fn linked(_: f32, _: f32, _: f32, _: f64) {
            PREPARED.set(PREPARED.get() + 1);
            if LINKS.get() {
                loom_host_link(1. / 120.);
            }
            if PACES.get() {
                loom_host_pace(3. / 120.);
            }
        }
        extern "C" fn unlink(_: u32, _: f32, _: f32, _: u32, _: u32, _: u32) {
            LINKS.set(false);
            loom_host_link(f64::INFINITY);
        }
        for (paces, expected) in [(false, [1, 1, 0, 0, 0, 0]), (true, [1, 1, 0, 0, 1, 0])] {
            let _guard = media::tests::exclusive();
            forget();
            surface::recycle();
            PREPARED.set(0);
            (LINKS.set(true), PACES.set(paces));
            TEST_TIME.set(Some(10.));
            install_hooks(linked, unlink, scroll, key);
            let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
            let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
            let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
            visual.update(|window, _| window.activate_window());
            visual.run_until_parked();
            visual.update(|window, cx| window.draw(cx).clear(cx));
            visual.run_until_parked();
            let counts = [1, 2, 3, 4, 5, 6].map(|frame| {
                let before = PREPARED.get();
                if frame == 3 {
                    let event = MouseMoveEvent { position: gpui::point(px(20.), px(40.)), pressed_button: None, modifiers: Modifiers::default() };
                    visual.update(|window, cx| window.dispatch_event(gpui::PlatformInput::MouseMove(event), cx));
                }
                TEST_TIME.set(Some(10. + f64::from(frame) / 120.));
                visual.platform_window().simulate_scheduled_frame();
                visual.run_until_parked();
                PREPARED.get() - before
            });
            (TEST_TIME.set(None), PACES.set(false));
            assert_eq!(counts, expected, "{paces}");
        }
        forget();
        surface::recycle();
    }

    #[test]
    fn a_slow_link_sleeps_until_its_frame() {
        extern "C" fn slow(_: f32, _: f32, _: f32, _: f64) {
            PREPARED.set(PREPARED.get() + 1);
            loom_host_link(0.1);
        }
        let _guard = media::tests::exclusive();
        forget();
        surface::recycle();
        PREPARED.set(0);
        TEST_TIME.set(Some(10.));
        install_hooks(slow, mouse, scroll, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
        visual.update(|window, _| window.activate_window());
        visual.run_until_parked();
        visual.update(|window, cx| window.draw(cx).clear(cx));
        visual.run_until_parked();
        let first = PREPARED.get();
        let states = [0.05, 0.1].map(|time| {
            TEST_TIME.set(Some(10. + time));
            visual.advance_clock(Duration::from_millis(50));
            visual.run_until_parked();
            let follows = FOLLOWING.get();
            visual.platform_window().simulate_scheduled_frame();
            visual.run_until_parked();
            (follows, PREPARED.get() - first)
        });
        TEST_TIME.set(None);
        drop(visual);
        drop(cx);
        forget();
        surface::recycle();
        assert_eq!(states, [(false, 0), (true, 1)]);
    }

    #[test]
    fn a_paced_picture_prepares_only_its_own_frames() {
        PACES.set(true);
        let counts = prepared_and_shown(Animated { frame_redraws: false, mouse_redraws: None, is_described: false });
        let touched = prepared_and_shown(Animated { frame_redraws: false, mouse_redraws: Some(true), is_described: false });
        PACES.set(false);
        assert_eq!(counts, [(0, 0), (1, 1), (0, 0), (1, 1), (0, 0), (1, 1)]);
        assert_eq!(touched, [(1, 1); 6]);
    }

    #[test]
    fn a_ticked_window_paints_only_when_a_frame_is_asked_for() {
        thread_local! {
            static TICKS: Cell<u32> = const { Cell::new(0) };
        }
        extern "C" fn tick() -> f64 {
            TICKS.set(TICKS.get() + 1);
            if TICKS.get() == 3 {
                loom_host_redraw();
            }
            f64::from(TICKS.get()) / 120.
        }
        extern "C" fn still(_: f32, _: f32, _: f32, _: f64) {
            PREPARED.set(PREPARED.get() + 1);
            stage::loom_quad(PREPARED.get() as f32, 0., 10., 10., 0., 0., 0., 0., 0xff00_00ff, 0., 0);
            if TICKS.get() == 3 {
                loom_host_pace(1. / 60.);
            }
        }
        let _guard = media::tests::exclusive();
        forget();
        surface::recycle();
        PREPARED.set(0);
        TICKS.set(0);
        install_hooks(still, mouse, scroll, key);
        loom_host_on_tick(tick);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
        visual.update(|window, _| window.activate_window());
        visual.run_until_parked();
        visual.update(|window, cx| window.draw(cx).clear(cx));
        visual.run_until_parked();
        let counts: Vec<u32> = (0..7)
            .map(|_| {
                let before = PREPARED.get();
                visual.platform_window().simulate_scheduled_frame();
                visual.run_until_parked();
                PREPARED.get() - before
            })
            .collect();
        drop(visual);
        drop(cx);
        forget();
        surface::recycle();
        assert_eq!((TICKS.get(), counts), (7, vec![0, 0, 1, 0, 1, 0, 0]));
    }

    #[test]
    fn a_text_is_staged_once_more_when_its_scale_stands_still() {
        thread_local! {
            static SCALE: Cell<f32> = const { Cell::new(1.) };
            static STAGED: Cell<u32> = const { Cell::new(0) };
        }
        extern "C" fn zoom(_: f32, _: f32, _: f32, _: f64) {
            STAGED.set(STAGED.get() + 1);
            stage::loom_text_paint(1, 0, 10., 30., SCALE.get(), 1., false, 0);
        }

        let _guard = media::tests::exclusive();
        forget();
        surface::recycle();
        install_hooks(zoom, mouse, scroll, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
        visual.update(|window, _| window.activate_window());
        visual.run_until_parked();
        visual.update(|window, cx| window.draw(cx).clear(cx));
        visual.run_until_parked();
        let staged = [1., 0.9, 0.9, 1.].map(|scale| {
            SCALE.set(scale);
            STAGED.set(0);
            visual.update(|window, _| request_frame(window));
            for _ in 0..5 {
                visual.platform_window().simulate_scheduled_frame();
                visual.run_until_parked();
            }
            STAGED.get()
        });
        assert_eq!(staged, [1, 2, 1, 1]);

        SCALE.set(0.8);
        STAGED.set(0);
        visual.update(|window, cx| {
            window.refresh();
            window.draw(cx).clear(cx);
        });
        for _ in 0..5 {
            visual.platform_window().simulate_scheduled_frame();
            visual.run_until_parked();
        }
        assert_eq!(STAGED.get(), 1, "a picture on its own is exact");

        drop(visual);
        drop(cx);
        forget();
        surface::recycle();
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn control_alt_letters_do_not_edit_the_focused_field() {
        field::loom_host_field(
            1,
            c"abc".into(),
            false,
            0,
            3,
            u32::MAX,
            u32::MAX,
            0.,
            0.,
            1.,
            16.,
        );
        let events = received(&[
            "ctrl-alt-a",
            "ctrl-alt-c",
            "ctrl-alt-x",
            "ctrl-alt-z",
            "ctrl-alt-shift-z",
            "ctrl-alt-v",
        ]);
        field::reset();
        assert!(events.iter().all(Vec::is_empty), "{events:?}");
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn alternate_editing_shortcuts_reach_the_screen_as_the_usual_ones() {
        let usual = received(&["ctrl-shift-z", "ctrl-c", "ctrl-v", "ctrl-x"]);
        assert_eq!(usual, [[Received::Key("z", 19)], [Received::Key("c", 18)], [Received::Paste], [Received::Key("x", 18)]]);
        let keys = ["ctrl-y", "ctrl-insert", "shift-insert", "shift-delete"];
        assert_eq!(
            received(&keys),
            [[Received::Key("y", 18)], [Received::Key("c", 18)], [Received::Paste], [Received::Key("delete", 1)]]
        );
        field::loom_host_field(1, c"a".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
        assert_eq!(received(&keys), usual);
        field::reset();
    }

    #[test]
    fn dedicated_clipboard_keys_use_the_existing_editing_commands() {
        let keys = ["copy", "cut", "paste"];
        let usual = if cfg!(target_os = "macos") {
            vec![vec![], vec![], vec![]]
        } else {
            received(&["ctrl-c", "ctrl-x", "ctrl-v"])
        };
        assert_eq!(received(&keys), usual);
        field::loom_host_field(1, c"a".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
        assert_eq!(received(&keys), usual);
        assert!(received(&["alt-copy", "ctrl-cut", "shift-paste"]).iter().all(Vec::is_empty));
        field::reset();
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn the_menu_key_and_shift_f10_reach_the_screen() {
        assert_eq!(received(&["menu", "shift-f10"]), [[Received::Key("menu", 0)], [Received::Key("menu", 0)]]);
        assert!(received(&["f10", "ctrl-f10", "alt-f10", "ctrl-shift-f10"]).iter().all(Vec::is_empty));
    }

    #[test]
    fn f11_reaches_the_screen_without_modifiers() {
        assert_eq!(received(&["f11"]), [[Received::Key("f11", 0)]]);
        field::loom_host_field(1, c"a".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
        assert_eq!(received(&["f11"]), [[Received::Key("f11", 0)]]);
        field::reset();
        assert!(received(&["shift-f11", "ctrl-f11", "alt-f11", "alt-f4", "f5"]).iter().all(Vec::is_empty));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn alternate_editing_shortcuts_stay_off_on_macos() {
        assert_eq!(
            received(&["ctrl-y", "ctrl-insert", "shift-insert", "shift-delete"]),
            [vec![], vec![], vec![], vec![Received::Key("delete", 1)]]
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn command_letters_digits_and_signs_reach_the_screen() {
        assert_eq!(
            received(&["cmd-f", "cmd-shift-k", "cmd-alt-1", "cmd-0", "ctrl-2", "cmd-,", "cmd-/"]),
            [
                [Received::Key("f", 24)],
                [Received::Key("k", 25)],
                [Received::Key("1", 28)],
                [Received::Key("0", 24)],
                [Received::Key("2", 2)],
                [Received::Key(",", 24)],
                [Received::Key("/", 24)]
            ]
        );
        assert!(received(&["f", "shift-f", "1", ",", "alt-f", "ctrl-f", "cmd-."]).iter().all(Vec::is_empty));
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn control_letters_digits_and_signs_reach_the_screen() {
        assert_eq!(
            received(&["ctrl-f", "ctrl-shift-j", "ctrl-0", "ctrl-9", "ctrl-,"]),
            [[Received::Key("f", 18)], [Received::Key("j", 19)], [Received::Key("0", 18)], [Received::Key("9", 18)], [Received::Key(",", 18)]]
        );
        assert_eq!(
            received(&["ctrl-alt-1", "ctrl-alt-2", "ctrl-alt-3", "ctrl-alt-4", "ctrl-alt-5", "ctrl-alt-6", "ctrl-alt-7", "ctrl-alt-8", "ctrl-alt-9", "ctrl-alt--"]),
            ["1", "2", "3", "4", "5", "6", "7", "8", "9", "-"].map(|key| [Received::Key(key, 22)])
        );
        assert!(received(&["f", "shift-f", "1", "alt-f", "ctrl-alt-f", "ctrl-alt-0", "ctrl-alt-=", "ctrl-alt-shift-2", "ctrl-alt-."]).iter().all(Vec::is_empty));
        assert!(NAMED.iter().enumerate().all(|(at, name)| NAMED.iter().position(|n| n == name) == Some(at)));
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn control_signs_reach_the_screen_once() {
        let (control, both) = (Modifiers::control(), Modifiers::control_shift());
        for (base, with_shift, stroke, key, modifiers) in [
            ("/", "?", "ctrl-?", "/", both),
            ("-", "?", "ctrl-?", "-", both),
            ("'", "\"", "ctrl-\"", "'", both),
            ("`", "~", "ctrl-~", "`", both),
            ("1", "!", "ctrl-!", "1", both),
            ("2", "@", "ctrl-@", "2", both),
            ("7", "&", "ctrl-&", "7", both),
            ("0", ")", "ctrl-)", "0", both),
            ("7", "/", "ctrl-/", "/", control),
            ("'", "4", "ctrl-4", "4", control),
            (",", ";", "ctrl-;", ";", control),
            ("/", "?", "ctrl-!", "!", control),
        ] {
            let stroke = Keystroke::parse(stroke).unwrap();
            let layout = |key: &str| if key == base { with_shift.to_owned() } else { key.to_owned() };
            assert_eq!(canonical(&stroke, true, layout), (key, modifiers));
            assert_eq!(canonical(&stroke, false, layout), (stroke.key.as_str(), control));
        }
        let quote = Keystroke::parse("ctrl-\"").unwrap();
        let layout = |key: &str| if matches!(key, "'" | "2") { "\"".to_owned() } else { key.to_owned() };
        assert_eq!(canonical(&quote, true, layout), ("'", both));
        let alt_gr = Keystroke::parse("ctrl-alt-\"").unwrap();
        assert_eq!(canonical(&alt_gr, true, layout), ("\"", alt_gr.modifiers));
        assert_eq!(NAMED[50..61].concat(), "',-./;=[\\]`");
        let signs = ["ctrl-\\", "ctrl-/", "ctrl-shift-[", "ctrl-shift-=", "ctrl-shift-1"];
        let sent = |held: u32| [("\\", 18), ("/", 18), ("[", 19), ("=", 19), ("1", 19)].map(|(key, modifiers)| [Received::Key(key, modifiers | held)]);
        assert_eq!(received(&signs), sent(0));
        assert_eq!(pressed(&signs, true), sent(32));
        assert!(received(&["/", "shift-?", "alt-/", "ctrl-alt-["]).iter().all(Vec::is_empty));
        field::loom_host_field(1, c"a".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
        assert_eq!(received(&signs), sent(0));
        assert!(received(&["/", "shift-?", "ctrl-alt-["]).iter().all(Vec::is_empty));
        field::reset();
    }

    #[test]
    fn space_reaches_the_screen_unless_a_field_or_the_window_menu_needs_it() {
        assert_eq!(received(&["space", "shift-space", "alt-space"]), [vec![Received::Key("space", 0)], vec![Received::Key("space", 1)], vec![]]);
        field::loom_host_field(1, c"a".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
        assert_eq!(received(&["space", "left"]), [vec![], vec![Received::Key("left", 0)]]);
        field::reset();
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn the_screen_hears_a_lift_once() {
        thread_local! {
            static LIFTS: Cell<u32> = const { Cell::new(0) };
        }
        extern "C" fn taken() -> bool {
            LIFTS.set(LIFTS.get() + 1);
            true
        }
        extern "C" fn left() -> bool {
            LIFTS.set(LIFTS.get() + 1);
            loom_host_redraw();
            false
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scroll, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        for hook in [taken as extern "C" fn() -> bool, left] {
            loom_host_on_lift(hook);
            LIFTS.set(0);
            let mut send = |dx: f32, touch_phase| {
                let event = ScrollEvent {
                    position: gpui::point(px(50.), px(50.)),
                    delta: ScrollDelta::Pixels(gpui::point(px(dx), px(0.))),
                    touch_phase,
                    ..Default::default()
                };
                cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(gpui::PlatformInput::Scroll(event), cx)).unwrap();
                std::thread::sleep(Duration::from_millis(5));
            };
            for _ in 0..4 {
                send(-40., gpui::TouchPhase::Moved);
            }
            assert_eq!(LIFTS.get(), 0);
            send(0., gpui::TouchPhase::Ended);
            assert_eq!(LIFTS.get(), 1);
            assert!(!PENDING.with_borrow(|p| p.redraw));
        }
        LIFT.set(None);
    }

    #[cfg(any(target_os = "macos", target_os = "windows"))]
    #[test]
    fn momentum_glides_until_the_screen_stops_it_or_fingers_return() {
        use gpui::TouchPhase::{Ended, Moved, Started};
        #[derive(Debug, PartialEq)]
        enum Got {
            Start,
            Scroll(f32),
            Glide(f32),
        }
        thread_local! {
            static GOT: RefCell<Vec<Got>> = RefCell::default();
            static TAKES: Cell<bool> = const { Cell::new(false) };
        }
        extern "C" fn started() {
            GOT.with_borrow_mut(|got| got.push(Got::Start));
        }
        extern "C" fn scrolled(_: f32, _: f32, _: f32, dy: f32, _: bool) {
            GOT.with_borrow_mut(|got| got.push(Got::Scroll(dy)));
        }
        extern "C" fn glided(_: f32, _: f32, _: f32, dy: f32) -> bool {
            GOT.with_borrow_mut(|got| got.push(Got::Glide(dy)));
            dy.abs() > 1.
        }
        extern "C" fn lifted() -> bool {
            TAKES.get()
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scrolled, key);
        loom_host_on_scroll_start(started);
        loom_host_on_lift(lifted);
        loom_host_on_glide(glided);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        let mut got = |takes: bool, events: &[(f64, f32, gpui::TouchPhase)]| {
            TAKES.set(takes);
            MOMENTUM.take();
            for (time, dy, touch_phase) in events {
                TEST_TIME.set(Some(*time));
                let event = ScrollEvent {
                    position: gpui::point(px(50.), px(50.)),
                    delta: ScrollDelta::Pixels(gpui::point(px(0.), px(*dy))),
                    touch_phase: *touch_phase,
                    ..Default::default()
                };
                cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(gpui::PlatformInput::Scroll(event), cx)).unwrap();
            }
            GOT.take()
        };
        let flick = [(0., -9., Started), (0.01, -8., Moved), (0.02, 0., Ended)];
        let with = |events: &[(f64, f32, gpui::TouchPhase)]| [&flick[..], events].concat();
        let fingers = || vec![Got::Start, Got::Scroll(-9.), Got::Scroll(-8.)];
        let after = |events: Vec<Got>| fingers().into_iter().chain(events).collect::<Vec<_>>();
        assert_eq!(got(false, &with(&[(0.03, 0., Moved), (0.04, -7., Moved), (0.05, -6., Moved), (0.06, 0., Moved), (0.07, -5., Moved)])),
            after(vec![Got::Glide(-7.), Got::Glide(-6.), Got::Glide(0.)]));
        assert_eq!(got(false, &with(&[(0.03, -1., Moved), (0.04, -7., Moved)])), after(vec![Got::Glide(-1.)]));
        assert_eq!(got(true, &with(&[(0.03, -7., Moved), (0.2, -6., Moved), (0.4, -5., Moved)])), fingers());
        assert_eq!(got(true, &with(&[(0.03, -7., Moved), (0.04, 0., Started), (0.05, -3., Moved)])), after(vec![Got::Start, Got::Scroll(-3.)]));
        assert_eq!(got(false, &with(&[(0.5, -7., Moved)])), after(vec![Got::Scroll(-7.)]));
        TEST_TIME.set(None);
        SCROLL_START.set(None);
        LIFT.set(None);
        STEP.set(None);
        forget();
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn momentum_that_falls_silent_or_is_touched_comes_to_rest() {
        use gpui::TouchPhase::{Ended, Moved, Started};
        thread_local! {
            static GOT: RefCell<Vec<(bool, f32)>> = RefCell::default();
        }
        extern "C" fn scrolled(_: f32, _: f32, _: f32, dy: f32, _: bool) {
            GOT.with_borrow_mut(|got| got.push((false, dy)));
        }
        extern "C" fn glided(_: f32, _: f32, _: f32, dy: f32) -> bool {
            GOT.with_borrow_mut(|got| got.push((true, dy)));
            true
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scrolled, key);
        loom_host_on_glide(glided);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        let mut got = |events: &[(f64, f32, gpui::TouchPhase)], frames: &[f64]| {
            MOMENTUM.take();
            cx.update_window(handle.into(), |_, window, cx| {
                for (time, dy, touch_phase) in events {
                    TEST_TIME.set(Some(*time));
                    let event = ScrollEvent {
                        position: gpui::point(px(50.), px(50.)),
                        delta: ScrollDelta::Pixels(gpui::point(px(0.), px(*dy))),
                        touch_phase: *touch_phase,
                        ..Default::default()
                    };
                    window.dispatch_event(gpui::PlatformInput::Scroll(event), cx);
                }
                for time in frames {
                    TEST_TIME.set(Some(*time));
                    window.run_next_frame_callbacks(cx);
                }
            })
            .unwrap();
            GOT.take()
        };
        let flick = [(0., -9., Started), (0.01, 0., Ended), (0.02, -7., Moved), (0.03, -6., Moved)];
        let glide = [(false, -9.), (true, -7.), (true, -6.)];
        assert_eq!(got(&flick, &[0.04, 0.2]), glide);
        assert_eq!(got(&flick, &[0.04, 0.2, 0.3, 0.31, 0.6]), [&glide[..], &[(true, 0.)]].concat());
        assert_eq!(got(&[&flick[..], &[(0.04, -4., Started)]].concat(), &[0.05, 0.3, 0.6]), [&glide[..], &[(true, 0.), (false, -4.)]].concat());
        TEST_TIME.set(None);
        STEP.set(None);
        forget();
    }

    #[test]
    fn a_wheel_that_turns_pages_is_no_trackpad() {
        thread_local! {
            static GOT: RefCell<Vec<(f32, bool)>> = RefCell::default();
        }
        extern "C" fn scrolled(_: f32, _: f32, _: f32, dy: f32, precise: bool) {
            GOT.with_borrow_mut(|got| got.push((dy, precise)));
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scrolled, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        cx.update_window(handle.into(), |_, window, cx| {
            let event = ScrollEvent { position: gpui::point(px(50.), px(50.)), delta: ScrollDelta::Pages(gpui::point(0., -1.)), ..Default::default() };
            window.dispatch_event(gpui::PlatformInput::Scroll(event), cx);
            assert_eq!(GOT.take(), [(-f32::from(window.viewport_size().height), false)]);
        })
        .unwrap();
        forget();
    }

    #[test]
    fn scroll_starts_without_a_delta_and_cancellation_reports_neither_delta_nor_lift() {
        use gpui::TouchPhase::{Cancelled, Ended, Moved, Started};
        thread_local! {
            static EVENTS: RefCell<Vec<gpui::TouchPhase>> = RefCell::default();
        }
        extern "C" fn moved(_: f32, _: f32, _: f32, _: f32, _: bool) {
            EVENTS.with_borrow_mut(|events| events.push(Moved));
        }
        extern "C" fn started() {
            EVENTS.with_borrow_mut(|events| events.push(Started));
        }
        extern "C" fn cancelled() {
            EVENTS.with_borrow_mut(|events| events.push(Cancelled));
        }
        extern "C" fn lifted() -> bool {
            EVENTS.with_borrow_mut(|events| events.push(Ended));
            true
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, moved, key);
        loom_host_on_scroll_start(started);
        loom_host_on_lift(lifted);
        loom_host_on_scroll_cancel(cancelled);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        for (dx, touch_phase) in [(0., Started), (60., Moved), (0., Cancelled), (30., Started), (5., Cancelled), (-60., Moved), (0., Ended)] {
            let event = ScrollEvent {
                position: gpui::point(px(50.), px(50.)),
                delta: ScrollDelta::Pixels(gpui::point(px(dx), px(0.))),
                touch_phase,
                ..Default::default()
            };
            cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(gpui::PlatformInput::Scroll(event), cx)).unwrap();
        }
        LIFT.set(None);
        SCROLL_START.set(None);
        SCROLL_CANCEL.set(None);
        assert_eq!(EVENTS.take(), [Started, Moved, Cancelled, Started, Moved, Cancelled, Moved, Ended]);
    }

    #[test]
    fn a_scroll_reports_the_keys_held_with_it() {
        thread_local! {
            static HELD: RefCell<Vec<u32>> = RefCell::default();
        }
        extern "C" fn scrolled(_: f32, _: f32, _: f32, _: f32, _: bool) {
            HELD.with_borrow_mut(|held| held.push(loom_host_scroll_modifiers()));
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scrolled, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        let held = [Modifiers::alt(), Modifiers::shift(), Modifiers::alt() | Modifiers::shift(), Modifiers::none()];
        for modifiers in held {
            let event = ScrollEvent {
                position: gpui::point(px(50.), px(50.)),
                delta: ScrollDelta::Lines(gpui::point(0., -1.)),
                modifiers,
                ..Default::default()
            };
            cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(gpui::PlatformInput::Scroll(event), cx)).unwrap();
        }
        assert_eq!(HELD.take(), [4, 1, 5, 0]);
    }

    #[test]
    fn a_held_key_is_marked_as_repeated() {
        assert_eq!(pressed(&["down", "shift-down"], true), [[Received::Key("down", 32)], [Received::Key("down", 33)]]);
    }

    #[test]
    fn pointer_and_key_input_is_reported_before_the_screen_handles_it() {
        thread_local! {
            static COUNT: Cell<u32> = const { Cell::new(0) };
        }
        extern "C" fn count() {
            COUNT.set(COUNT.get() + 1);
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scroll, key);
        super::super::idle::loom_input_observe(count);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        cx.update(super::super::idle::watch);
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        let position = gpui::point(px(20.), px(20.));
        let mut reported = |input| {
            COUNT.set(0);
            cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(input, cx)).unwrap();
            COUNT.get() > 0
        };
        let pressed = |stroke| gpui::PlatformInput::KeyDown(KeyDownEvent { keystroke: Keystroke::parse(stroke).unwrap(), is_held: false, prefer_character_input: false });
        assert!(reported(gpui::PlatformInput::MouseMove(MouseMoveEvent { position, pressed_button: None, modifiers: Modifiers::default() })));
        assert!(reported(gpui::PlatformInput::Scroll(ScrollEvent { position, ..Default::default() })));
        assert!(reported(pressed("down")));
        assert!(reported(pressed("q")));
        assert!(!reported(gpui::PlatformInput::MouseExited(MouseExitEvent { position, pressed_button: None, modifiers: Modifiers::default() })));
    }

    #[test]
    fn text_typed_without_a_field_has_no_session() {
        thread_local! {
            static TYPED: RefCell<Vec<(u32, u32)>> = RefCell::default();
        }
        extern "C" fn edited(kind: u32, session: u32, _: u32, _: u32, _: char_p::Raw, _: u32, _: u32) {
            TYPED.with_borrow_mut(|typed| typed.push((kind, session)));
        }
        extern "C" fn rect(_: u32, _: u32, _: u32) -> field::LoomHostRect {
            field::LoomHostRect::default()
        }
        extern "C" fn index(_: u32, _: f32, _: f32) -> u32 {
            0
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scroll, key);
        field::reset();
        field::loom_host_text_input(edited, rect, index);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.update_window(handle.into(), |_, window, cx| window.draw(cx).clear(cx)).unwrap();
        cx.run_until_parked();
        let mut press = |key: &str, text: Option<&str>, modifiers: Modifiers| {
            let keystroke = Keystroke { modifiers, key: key.into(), key_char: text.map(Into::into) };
            let event = KeyDownEvent { keystroke, is_held: false, prefer_character_input: text.is_some() && modifiers.alt };
            cx.update_window(handle.into(), |_, window, cx| window.dispatch_event(gpui::PlatformInput::KeyDown(event), cx)).unwrap();
            TYPED.take()
        };
        assert_eq!(press("/", Some("/"), Modifiers::default()), [(0, 0)]);
        assert_eq!(press("/", Some("?"), Modifiers::shift()), [(0, 0)]);
        assert_eq!(press("d", Some("d"), Modifiers::default()), [(0, 0)]);
        assert_eq!(press("d", Some("D"), Modifiers::shift()), [(0, 0)]);
        assert!(press("d", Some("d"), Modifiers::control()).is_empty());
        assert!(press("tab", Some("\t"), Modifiers::default()).is_empty());
        assert!(press("f5", None, Modifiers::default()).is_empty());
        assert!(press("space", Some(" "), Modifiers::default()).is_empty());
        RECEIVED.take();
        #[cfg(not(target_os = "macos"))]
        {
            let alt_gr = Modifiers { alt: true, ..Modifiers::control() };
            assert_eq!(press("l", Some("ł"), alt_gr), [(0, 0)]);
            assert!(press("2", Some("ˇ"), alt_gr).is_empty(), "a dead key waits for its letter");
            field::loom_host_field(1, c"a".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
            assert!(press("2", Some("@"), alt_gr).is_empty());
            assert!(press("-", Some("\\"), alt_gr).is_empty());
            assert!(press("a", Some("ą"), alt_gr).is_empty(), "the window types into a field");
            assert!(RECEIVED.take().is_empty());
        }
        field::loom_host_offer_field(7);
        assert_eq!(press("d", Some("d"), Modifiers::default()), [(0, 0)]);
        assert!(press("space", Some(" "), Modifiers::default()).is_empty());
        assert_eq!(RECEIVED.take(), [Received::Key("space", 0)]);
        field::loom_host_field(7, c"語".into(), false, 1, 1, u32::MAX, u32::MAX, 0., 0., 1., 16.);
        assert!(press("d", Some("d"), Modifiers::default()).is_empty(), "the window types into the field that took the keyboard");
        field::loom_host_offer_field(7);
        let composed = Keystroke { modifiers: Modifiers::control(), key: "f13".into(), key_char: Some("語".into()) };
        cx.update_window(handle.into(), |_, window, cx| window.dispatch_keystroke(composed, cx)).unwrap();
        assert_eq!(TYPED.take(), [(0, 7)], "an input method writes into the offered field");
        field::reset();
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn backspace_with_control_and_alt_erases_nothing() {
        assert_eq!(
            received(&["ctrl-alt-backspace", "ctrl-backspace", "alt-backspace"]),
            [vec![], vec![Received::Key("backspace", 18)], vec![Received::Key("backspace", 4)]]
        );
    }

    #[test]
    fn shortcuts_with_other_modifiers_keep_their_meaning() {
        assert_eq!(
            received(&["delete", "insert", "ctrl-alt-y", "ctrl-shift-insert"]),
            [vec![Received::Key("delete", 0)], vec![], vec![], vec![]]
        );
    }

    #[test]
    fn the_title_follows_the_screen() {
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        loom_host_title(c"Settings".into());
        cx.update_window(handle.into(), |_, window, cx| settle(window, cx)).unwrap();
        let mut visual = gpui::VisualTestContext::from_window(handle.into(), &cx);
        assert_eq!(visual.window_title().as_deref(), Some("Settings"));
        visual.update(settle);
        assert_eq!(visual.window_title().as_deref(), Some("Settings"));
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn a_window_reopens_on_the_screen_where_it_was_left() {
        use super::super::displays::{loom_displays_place, loom_displays_reset};
        thread_local! { static SEEN: RefCell<Vec<(gpui::DisplayId, Bounds<Pixels>, Option<gpui::DisplayId>, Bounds<Pixels>)>> = const { RefCell::new(Vec::new()) }; }
        gpui_platform::application().run(|cx| {
            let screens = cx.displays();
            let overlap = screens.iter().enumerate().any(|(at, screen)| screens[..at].iter().any(|other| other.bounds().intersects(&screen.bounds())));
            let recovered = cx.primary_display().map(|screen| {
                let work = screen.visible_bounds();
                (screen, work, place::LoomWindowPlace { state: 0, x: 100_000., y: 0., width: work.size.width.into(), height: 8192. })
            });
            let primary = cx.primary_display();
            cx.spawn(async move |cx| {
                let kept = screens.into_iter().filter(|_| !overlap).map(|screen| {
                    let left = Bounds::centered_at(screen.visible_bounds().center(), size(px(500.), px(400.)));
                    (screen, left, place::LoomWindowPlace { state: 0, x: left.origin.x.into(), y: left.origin.y.into(), width: 500., height: 400. })
                });
                let shifted = primary.into_iter().map(|screen| {
                    let app = |frame: Bounds<Pixels>| place::LoomWindowPlace {
                        state: 0, x: f32::from(frame.left()) + 300., y: frame.top().into(), width: frame.size.width.into(), height: frame.size.height.into(),
                    };
                    let work = screen.visible_bounds();
                    loom_displays_place(0, 0, 1., app(screen.bounds()), app(work));
                    let left = Bounds::new(work.origin + gpui::point(px(40.), px(40.)), size(px(300.), px(200.)));
                    (screen, left, app(left))
                });
                for (screen, left, place) in kept.chain(recovered).chain(shifted) {
                    let window = cx.update(|cx| {
                        place::loom_host_place_window(90, place);
                        let options = options(90, String::new(), size(px(300.), px(200.)), None, cx);
                        cx.open_window(WindowOptions { show: false, focus: false, ..options }, |_, cx| cx.new(|_| gpui::Empty))
                    });
                    if let Ok(window) = window.await {
                        let _ = window.update(cx, |_, window, cx| {
                            let shown = window.display(cx).map(|shown| shown.id());
                            SEEN.with_borrow_mut(|seen| seen.push((screen.id(), left, shown, window.bounds())));
                        });
                    }
                }
                loom_displays_reset();
                cx.update(|cx| cx.quit());
            })
            .detach();
        });
        for (screen, left, shown, bounds) in SEEN.take() {
            let shift = [bounds.origin.x - left.origin.x, bounds.origin.y - left.origin.y, bounds.size.width - left.size.width, bounds.size.height - left.size.height];
            assert_eq!(shown, Some(screen), "{bounds:?} instead of {left:?}");
            assert!(shift.into_iter().all(|shift| shift.abs() <= px(1.)), "{bounds:?} instead of {left:?}");
        }
    }

    #[test]
    fn requests_reach_a_window_that_draws_no_frames() {
        thread_local! { static SEEN: RefCell<Vec<(bool, bool)>> = const { RefCell::new(Vec::new()) }; }
        extern "C" fn seen(active: bool, visible: bool) {
            SEEN.with_borrow_mut(|s| s.push((active, visible)));
        }
        loom_host_presence(seen);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.run_until_parked();
        let any = handle.into();
        SEEN.take();
        cx.platform().window(any).unwrap().simulate_visibility_change(gpui::WindowVisibility::Hidden);
        gpui::VisualTestContext::from_window(any, &cx).deactivate_window();
        assert_eq!(SEEN.take().last(), Some(&(false, false)));

        loom_host_hide();
        loom_host_activate();
        loom_host_attention();
        assert!(PENDING.with_borrow(|p| p.activate && p.attention && !p.hide && !p.redraw));
        cx.update_window(any, |_, window, cx| settle(window, cx)).unwrap();
        cx.run_until_parked();
        assert_eq!(SEEN.take(), [(true, false)]);
        assert!(PENDING.with_borrow(|p| !p.activate && !p.attention && !p.hide));
        cx.platform().window(any).unwrap().simulate_visibility_change(gpui::WindowVisibility::Visible);
        assert_eq!(SEEN.take(), [(true, true)]);
        PRESENCE.take();
    }

    #[test]
    fn a_protection_is_there_before_the_frame_that_asks_for_it_is_shown() {
        extern "C" fn protected(_: f32, _: f32, _: f32, _: f64) {
            loom_host_shield(true);
        }
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scroll, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.run_until_parked();
        assert!(!shield::tests::is_wanted());
        install_hooks(protected, mouse, scroll, key);
        cx.update_window(handle.into(), |_, window, cx| {
            window.refresh();
            let drawn = window.draw(cx);
            assert!(shield::tests::is_wanted());
            drawn.clear(cx);
        })
        .unwrap();
    }

    #[test]
    fn a_protection_asked_for_between_frames_wakes_the_host_and_needs_no_frame() {
        let _guard = media::tests::exclusive();
        install_hooks(frame, mouse, scroll, key);
        let mut cx = TestAppContext::builder().with_text_system(gpui_platform::current_text_system()).build();
        let handle = cx.open_window(size(px(480.), px(320.)), screen_view);
        cx.run_until_parked();
        let mut woken = signals();
        while woken.try_recv().is_ok() {}
        attend();
        loom_host_shield(true);
        loom_host_signal();
        assert!(woken.try_recv().is_ok());
        cx.update_window(handle.into(), |_, window, cx| {
            settle(window, cx);
            assert!(shield::tests::is_wanted());
        })
        .unwrap();
        if let Ok(mut signals) = SIGNALS.lock() {
            signals.send = None;
        }
    }
}
