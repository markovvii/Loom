#![allow(unsafe_code)]

use crate::audio::{self, LoomAudioBounds, LoomAudioResult};
use crate::mac_display::fits::{self, BitmapInfo, Placement};
use crate::mixer::{self, LoomMixerPlacement, LoomMixerPoint, LoomMusicDecks};
use crate::terrain_particles as scene;
use crate::vectors::LoomVectorPoint;
use loom_vectors::{geometry::Rect as LoomVectorRect, keyframe_mask::Planar as LoomVectorPlanar};
use crate::{
    DONE, FAILED, FAILED_ANSWER, LoomBridgeAnswer, REFUSED, REFUSED_ANSWER, ascii_3d,
    asset_values::{self, LoomAssetLimits},
    charts, clock, find, free, glass, gltf,
    grid_path::{self, LoomGridPath, LoomGridQuestion},
    nav_grid::{self, LoomNavAnswer, LoomNavFrame, LoomNavSegment},
    physics_2d::{self, LoomPhysicsBody},
    pixels, radial, raster, read, regex, shader, shapes, signatures, spelling, split, svg, text_tools, tile_gids,
    tiled, wire_bytes,
};
use loom_physics_2d::Kernels;
use loom_physics_ffi::{
    LONGEST_INPUT, LOOM_PHYSICS_ERR_BUFFER_TOO_SMALL, LOOM_PHYSICS_ERR_INVALID_ARGS,
    LOOM_PHYSICS_ERR_PANIC, LOOM_PHYSICS_OK, protocol,
};
use loom_wire_bytes::document::{Limits, read as read_json};
use std::{
    mem::forget,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr::{NonNull, null},
    slice,
};

trait Number: Copy {}

macro_rules! numbers {
    ($($number:ty)*) => { $(impl Number for $number {})* };
}

numbers!(usize u8 u16 u32 u64 i8 i16 i32 i64 f32 f64);

use crate::reels::{self, LoomReel, LoomReelAsk};

fn guard<R>(failed: R, work: impl FnOnce() -> R) -> R {
    catch_unwind(AssertUnwindSafe(work)).unwrap_or_else(|payload| {
        forget(payload);
        failed
    })
}

fn is_whole<T>(data: *const T, length: usize) -> bool {
    !data.is_null() && data.is_aligned() && length <= isize::MAX as usize / size_of::<T>()
}

fn lend<T: Number, R>(data: *const T, length: usize, work: impl FnOnce(Option<&[T]>) -> R) -> R {
    if length == 0 {
        work((!data.is_null()).then_some(&[]))
    } else {
        work(is_whole(data, length).then(|| unsafe { slice::from_raw_parts(data, length) }))
    }
}

fn lend_mut<T: Number, R>(
    data: *mut T,
    length: usize,
    work: impl FnOnce(Option<&mut [T]>) -> R,
) -> R {
    if length != 0 && is_whole(data, length) {
        unsafe { data.write_bytes(0, length) };
    }
    lend_written(data, length, work)
}

fn lend_written<T: Number, R>(
    data: *mut T,
    length: usize,
    work: impl FnOnce(Option<&mut [T]>) -> R,
) -> R {
    if length == 0 {
        work((!data.is_null()).then_some(&mut []))
    } else {
        work(is_whole(data, length).then(|| unsafe { slice::from_raw_parts_mut(data, length) }))
    }
}

fn overlaps<I, O>(input: *const I, count: usize, output: *mut O, length: usize) -> bool {
    let end = |start: usize, count: usize, size| start.saturating_add(count.saturating_mul(size));
    let ends =
        end(input.addr(), count, size_of::<I>()).min(end(output.addr(), length, size_of::<O>()));
    input.addr().max(output.addr()) < ends
}

fn fill<I: Number, O: Number>(
    input: *const I,
    count: usize,
    output: *mut O,
    length: usize,
    work: impl FnOnce(&[I], &mut [O]) -> bool,
) -> u32 {
    fill_from_two(
        (input, count),
        (no_input(), 0),
        (output, length),
        |input, _, output| work(input, output),
    )
}

fn no_input() -> *const u8 {
    NonNull::dangling().as_ptr()
}

fn fill_from_two<I: Number, J: Number, O: Number>(
    first: (*const I, usize),
    second: (*const J, usize),
    output: (*mut O, usize),
    work: impl FnOnce(&[I], &[J], &mut [O]) -> bool,
) -> u32 {
    let work =
        |first: &[I], second: &[J], _: [&[u8]; 0], output: &mut [O]| work(first, second, output);
    fill_from_many(first, second, [], output, work)
}

fn fill_from_many<I: Number, J: Number, O: Number, const N: usize>(
    first: (*const I, usize),
    second: (*const J, usize),
    buffers: [(*const u8, usize); N],
    output: (*mut O, usize),
    work: impl FnOnce(&[I], &[J], [&[u8]; N], &mut [O]) -> bool,
) -> u32 {
    let work = |first: &[I], second: &[J], _: &[u8], buffers: [&[u8]; N], output: &mut [O]| {
        work(first, second, buffers, output)
    };
    pass(first, second, (no_input(), 0), buffers, output, true, work)
}

fn change<I: Number, J: Number, K: Number, O: Number>(
    first: (*const I, usize),
    second: (*const J, usize),
    third: (*const K, usize),
    output: (*mut O, usize),
    work: impl FnOnce(&[I], &[J], &[K], &mut [O]) -> bool,
) -> u32 {
    let work = |first: &[I], second: &[J], third: &[K], _: [&[u8]; 0], output: &mut [O]| {
        work(first, second, third, output)
    };
    pass(first, second, third, [], output, false, work)
}

fn pass<I: Number, J: Number, K: Number, O: Number, const N: usize>(
    (first, count): (*const I, usize),
    (second, second_count): (*const J, usize),
    (third, third_count): (*const K, usize),
    buffers: [(*const u8, usize); N],
    (output, length): (*mut O, usize),
    empties: bool,
    work: impl FnOnce(&[I], &[J], &[K], [&[u8]; N], &mut [O]) -> bool,
) -> u32 {
    guard(FAILED, || {
        if overlaps(first, count, output, length)
            || overlaps(second, second_count, output, length)
            || overlaps(third, third_count, output, length)
            || buffers
                .iter()
                .any(|&(p, n)| !is_whole(p, n) || overlaps(p, n, output, length))
        {
            return REFUSED;
        }
        lend(first, count, |first| {
            lend(second, second_count, |second| {
                lend(third, third_count, |third| {
                    let (Some(first), Some(second), Some(third)) = (first, second, third) else {
                        return REFUSED;
                    };
                    let slices = buffers.map(|(p, n)| {
                        if n == 0 {
                            &[][..]
                        } else {
                            unsafe { slice::from_raw_parts(p, n) }
                        }
                    });
                    let finish = |output: Option<&mut [O]>| {
                        let is_done =
                            output.is_some_and(|output| work(first, second, third, slices, output));
                        if is_done { DONE } else { REFUSED }
                    };
                    if empties {
                        lend_mut(output, length, finish)
                    } else {
                        lend_written(output, length, finish)
                    }
                })
            })
        })
    })
}

type Place = (*mut u8, usize, *mut usize);

fn send<R>(
    (input, count): (*const u8, usize),
    (output, capacity, length): Place,
    work: impl FnOnce(Option<(&[u8], &dyn Fn(&[u8]) -> bool)>) -> R,
) -> R {
    let is_apart = !overlaps(input, count, output, capacity)
        && !overlaps(input, count, length, 1)
        && !overlaps(length, 1, output, capacity);
    if !is_apart || !is_whole(length, 1) || (capacity > 0 && !is_whole(output, capacity)) {
        return work(None);
    }
    let write = |answer: &[u8]| {
        let is_enough = answer.len() <= capacity;
        unsafe {
            length.write(answer.len());
            if is_enough && !answer.is_empty() {
                output.copy_from(answer.as_ptr(), answer.len());
            }
        }
        is_enough
    };
    lend_short(input, count, |input| {
        work(input.map(|input| (input, &write as &dyn Fn(&[u8]) -> bool)))
    })
}

fn lend_short<R>(data: *const u8, length: usize, work: impl FnOnce(Option<&[u8]>) -> R) -> R {
    match length {
        0 => work(Some(&[])),
        1..=LONGEST_INPUT => lend(data, length, work),
        _ => work(None),
    }
}

fn physics(
    input: (*const u8, usize),
    place: Place,
    work: impl FnOnce(&[u8], &dyn Fn(&[u8]) -> i32) -> i32,
) -> i32 {
    send(input, place, |lent| {
        let Some((input, write)) = lent else {
            return LOOM_PHYSICS_ERR_INVALID_ARGS;
        };
        work(input, &|answer| {
            if write(answer) {
                LOOM_PHYSICS_OK
            } else {
                LOOM_PHYSICS_ERR_BUFFER_TOO_SMALL
            }
        })
    })
}

#[macro_export]
macro_rules! border {
    ($(answer $name:ident = $work:expr;)*) => {
        $(#[unsafe(no_mangle)]
        extern "C" fn $name(id: u64, input: *const u8, count: usize) -> $crate::LoomBridgeAnswer {
            unsafe { $crate::answer(id, (input, count), $work) }
        })*
    };
    ($(fill $name:ident = $work:expr;)*) => {
        $(#[unsafe(no_mangle)]
        extern "C" fn $name(
            id: u64,
            input: *const u8,
            count: usize,
            output: *mut u8,
            length: usize,
        ) -> u32 {
            unsafe { $crate::answer_into(id, (input, count), (output, length), $work) }
        })*
    };
}

#[doc(hidden)]
pub unsafe fn answer(
    id: u64,
    (input, count): (*const u8, usize),
    work: impl FnOnce(u64, &[u8]) -> LoomBridgeAnswer,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(input, count, |input| {
            input.map_or(REFUSED_ANSWER, |input| work(id, input))
        })
    })
}

#[doc(hidden)]
pub unsafe fn answer_into(
    id: u64,
    (input, count): (*const u8, usize),
    (output, length): (*mut u8, usize),
    work: impl FnOnce(u64, &[u8], &mut [u8]) -> bool,
) -> u32 {
    fill(input, count, output, length, |input, output| {
        work(id, input, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_bridge_read(id: u64, buffer: *mut u8, length: usize) -> bool {
    guard(false, || {
        if crate::page::host::is_fast_id(id) {
            return crate::page::host::with_fast_request(id, |bytes| {
                bytes.len() == length
                    && fill(bytes.as_ptr(), bytes.len(), buffer, length, read) == DONE
            })
            .unwrap_or(false);
        }
        crate::with::<Vec<u8>, _>(id, |bytes| {
            bytes.len() == length && fill(bytes.as_ptr(), bytes.len(), buffer, length, read) == DONE
        })
        .unwrap_or(false)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_bridge_read_numbers(id: u64, buffer: *mut u32, count: usize) -> bool {
    guard(false, || {
        crate::with::<Vec<u8>, _>(id, |bytes| {
            bytes.len() / 4 == count
                && fill(
                    bytes.as_ptr(),
                    bytes.len(),
                    buffer,
                    count,
                    crate::read_numbers,
                ) == DONE
        })
        .unwrap_or(false)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_bridge_free(id: u64) -> bool {
    guard(false, || free(id))
}

crate::border! {
    fill loom_color_parse = crate::page::color::parse;
    fill loom_markdown_parse = crate::markdown::parse;
    fill loom_markdown_runs = crate::markdown::runs;
}

crate::border! {
    answer loom_page_fill = crate::page::fill;
    answer loom_compiler_highlight = crate::compiler::highlight;
    answer loom_code_literal = crate::code_editor::literal;
    answer loom_cli_move = crate::language_server::plan_move;
    answer loom_cli_request = crate::language_server::request;
    answer loom_compiler_format = crate::compiler::format;
    answer loom_compiler_symbols = crate::compiler::symbols::scan;
    answer loom_browser = crate::compiler::browser::browser;
    answer loom_library_docs = crate::compiler::completion::library_docs;
    answer loom_completion_index = crate::compiler::completion::index;
    answer loom_symbol_query = crate::compiler::symbols::query;
    answer loom_doc_index = crate::compiler::documentation::index;
    answer loom_doc_query = crate::compiler::documentation::query;
    answer loom_shader_source = crate::shader::metal_source;
    answer loom_shader_diagnostic = crate::shader::metal_diagnostic;
    answer loom_page_compile_plan = crate::page::compile_plan;
    answer loom_color_transform = crate::page::color::transform;
    answer loom_expression_reads = crate::page::dependencies::inspect;
    answer loom_property_aliases = crate::page::style::aliases;
    answer loom_document_lists = crate::page::document::lists;
    answer loom_document_function_uses = crate::page::document::function_uses;
    answer loom_expression_prepare = crate::page::expression::prepare;
    answer loom_markdown_rich = crate::markdown::rich;
    answer loom_spans_parse = crate::page::spans::parse;
    answer loom_text_feature_tags = crate::page::fonts::features;
    answer loom_text_weights = crate::page::fonts::weights;
    answer loom_spans_highlight = crate::markdown::highlight;
    answer loom_markdown_template = crate::markdown::template;
    answer loom_markdown_insert = crate::markdown::insert;
    answer loom_markdown_substitute = crate::markdown::substitute;
}

#[unsafe(no_mangle)]
extern "C" fn loom_compiler_run(call: Option<crate::page::host::Call>) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || compiler_call(call, crate::compiler::request))
}

crate::border! {
    answer loom_screen_inputs = crate::compiler::screens::inputs;
}

fn compiler_call(
    call: Option<crate::page::host::Call>,
    run: impl FnOnce(&[u8], &dyn Fn(u32, Vec<u8>) -> Option<Vec<u8>>) -> Option<Vec<u8>>,
) -> LoomBridgeAnswer {
    crate::bytes(|| {
        let host = crate::page::host::Asker::new(0, call?);
        let input = host.ask_with(0, &mut Vec::new(), |bytes| Some(bytes.to_vec()))?;
        run(&input, &|kind, mut request| {
            host.ask_with(kind, &mut request, |bytes| Some(bytes.to_vec()))
        })
    })
}

crate::border! {
    fill loom_code_colors = crate::code_editor::colors;
    fill loom_code_images = crate::code_editor::images;
    fill loom_cli_run = crate::language_server::run;
}

#[unsafe(no_mangle)]
extern "C" fn loom_markdown_marks(
    text: *const u16,
    length: usize,
    code: *const usize,
    count: usize,
    output: *mut u8,
    capacity: usize,
) -> u32 {
    fill_from_two(
        (text, length),
        (code, count),
        (output, capacity),
        crate::markdown::links,
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_markdown_plain_runs(
    id: u64,
    text: *const u8,
    length: usize,
    marked: bool,
    emphasize: bool,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(text, length, |text| {
            crate::markdown::plain_runs(id, text, marked, emphasize)
        })
    })
}

use loom_wire_bytes::sha256::{self, Hasher as LoomWireSHA256State};

numbers!(LoomWireSHA256State);

const _: () = assert!(size_of::<LoomWireSHA256State>() == 104);

#[unsafe(no_mangle)]
extern "C" fn loom_wire_sha256_init(state: *mut LoomWireSHA256State) -> u32 {
    fill(no_input(), 0, state, 1, |_, state| {
        state[0] = LoomWireSHA256State::new();
        true
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_sha256_update(
    state: *mut LoomWireSHA256State,
    bytes: *const u8,
    count: usize,
) -> u32 {
    change(
        (bytes, count),
        (no_input(), 0),
        (no_input(), 0),
        (state, 1),
        |bytes, _, _, state| {
            state[0].update(bytes);
            true
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_sha256_finish(
    state: LoomWireSHA256State,
    output: *mut u8,
    length: usize,
) -> u32 {
    fill(no_input(), 0, output, length, |_, output| {
        wire_bytes::write_digest(output, || state.finalize())
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_sha256_digest(
    bytes: *const u8,
    count: usize,
    output: *mut u8,
    length: usize,
) -> u32 {
    fill(bytes, count, output, length, |bytes, output| {
        wire_bytes::write_digest(output, || sha256::digest(bytes))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_sha256_hmac(
    key: *const u8,
    key_length: usize,
    bytes: *const u8,
    count: usize,
    output: *mut u8,
    length: usize,
) -> u32 {
    fill_from_two(
        (key, key_length),
        (bytes, count),
        (output, length),
        |key, bytes, output| wire_bytes::write_digest(output, || sha256::hmac(key, bytes)),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_audio_decode_file(
    input: *const u8,
    length: usize,
    limits: LoomAudioBounds,
    wave_only: bool,
) -> LoomAudioResult {
    guard(LoomAudioResult::FAILED, || {
        lend(input, length, |bytes| {
            bytes.map_or(LoomAudioResult::FAILED, |bytes| audio::decode(bytes, limits, wave_only))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_audio_copy_samples(id: u64, output: *mut f32, count: usize) -> bool {
    guard(false, || {
        let Some(samples) = find::<Vec<f32>>(id).filter(|s| s.len() == count) else {
            return false;
        };
        lend_written(output, count, |out| {
            out.is_some_and(|out| {
                out.copy_from_slice(&samples);
                true
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_bytes_unpack(
    kind: u32,
    input: *const u8,
    count: usize,
    expected: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(input, count, |input| {
            wire_bytes::unpack(kind, input, expected)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_bytes_unpack_into(
    kind: u32,
    input: *const u8,
    count: usize,
    output: *mut u8,
    length: usize,
) -> u32 {
    fill(input, count, output, length, |input, output| {
        wire_bytes::unpack_into(kind, input, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_bytes_checksum(
    kind: u32,
    bytes: *const u8,
    count: usize,
    start: usize,
    end: usize,
    sum: *mut u64,
) -> u32 {
    fill(bytes, count, sum, 1, |bytes, sum| {
        wire_bytes::checksum(kind, &bytes[start..end], sum)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_wire_bytes_json(
    bytes: *mut u8,
    count: usize,
    nodes: usize,
    depth: usize,
    is_strict: bool,
    words: *mut u64,
    length: usize,
) -> usize {
    guard(0, || {
        if overlaps(bytes, count, words, length) {
            return 0;
        }
        let limits = Limits {
            nodes,
            depth,
            is_strict,
        };
        lend_written(bytes, count, |bytes| {
            lend_written(words, length, |words| {
                let (bytes, words) = bytes.zip(words)?;
                read_json(bytes, limits, words)
            })
        })
        .unwrap_or(0)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_script(text: *const c_char, length: usize, tag: bool) -> u8 {
    guard(u8::MAX, || code_text(text.cast(), length, u8::MAX, |text| spelling::script(text, tag)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_words(text: *const u16, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(text, length, spelling::words))
}

#[unsafe(no_mangle)]
extern "C" fn loom_asset_values_json(
    input: *const u8,
    length: usize,
    limits: LoomAssetLimits,
    requires_record: bool,
    unique_keys: bool,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(input, length, |input| {
            asset_values::json(input, limits, requires_record, unique_keys)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_asset_values_store(
    input: *const u8,
    length: usize,
    limits: LoomAssetLimits,
    is_blob: bool,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(input, length, |input| {
            asset_values::store(input, limits, is_blob)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_asset_values_check(
    payload: *const u8,
    length: usize,
    limits: LoomAssetLimits,
) -> bool {
    guard(false, || {
        lend(payload, length, |payload| {
            asset_values::check(payload, limits)
        })
    })
}

fn state(done: Option<()>) -> u32 {
    done.map_or(REFUSED, |()| DONE)
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_new() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, mixer::new)
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_stage(mixer: u64) -> u64 {
    guard(0, || mixer::stage(mixer).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_render(stage: u64, output: *mut f32, length: usize) -> u32 {
    guard(FAILED, || {
        lend_mut(output, length, |output| state(mixer::render(stage, output)))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_add_graph(mixer: u64) -> u64 {
    guard(0, || mixer::add_graph(mixer).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_add_player(mixer: u64, graph: u64, kind: u32) -> u64 {
    guard(0, || {
        mixer::add_player(mixer, graph, kind).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_send(
    mixer: u64,
    order: u32,
    target: u64,
    values: *const f32,
    count: usize,
) -> u32 {
    guard(FAILED, || {
        lend(values, count, |values| {
            state(mixer::send(mixer, order, target, values))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_load(mixer: u64, player: u64, clip: u64, loops: u32, offset: f64) -> u32 {
    guard(FAILED, || {
        state(mixer::load(mixer, player, clip, loops != 0, offset))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_bytes(mixer: u64, player: u64) -> usize {
    guard(0, || mixer::bytes(mixer, player).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_sweep(mixer: u64, all: u32) -> bool {
    guard(false, || mixer::sweep(mixer, all != 0).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_clip(channels: u32, rate: u32, frames: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || mixer::clip(channels, rate, frames))
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_clip_add(clip: u64, samples: *const f32, count: usize) -> u32 {
    guard(FAILED, || {
        lend(samples, count, |samples| {
            state(mixer::add_samples(clip, samples))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_clip_read(
    clip: u64,
    channel: u32,
    start: usize,
    samples: *mut f32,
    count: usize,
) -> u32 {
    guard(FAILED, || {
        lend_mut(samples, count, |samples| {
            state(mixer::read(clip, channel, start, samples))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_synth(name: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(name, length, mixer::synth))
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_music(
    music: LoomMusicDecks,
    order: u32,
    flag: u32,
    now: f64,
    time: f64,
    duration: f64,
    volume: f32,
) -> LoomMusicDecks {
    guard(music, || {
        mixer::music(music, order, flag, now, time, duration, volume)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_placement(
    pan: f32,
    offset: LoomMixerPoint,
    range: f32,
    rolloff: f32,
) -> LoomMixerPlacement {
    guard(LoomMixerPlacement::default(), || {
        mixer::placement(pan, offset, range, rolloff)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mixer_point(
    pan: f32,
    position: LoomMixerPoint,
    forward: LoomMixerPoint,
    up: LoomMixerPoint,
) -> LoomMixerPoint {
    guard(position, || mixer::point(pan, position, forward, up))
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_scan(
    text: *const u16,
    length: usize,
    start: usize,
    end: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(text, length, |text| spelling::scan(text, start, end))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_surroundings(
    text: *const u16,
    length: usize,
    start: usize,
    end: usize,
) -> spelling::LoomSpellingRange {
    guard(spelling::LoomSpellingRange::REFUSED, || {
        lend(text, length, |text| {
            spelling::surroundings(text, start, end)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_finished(text: *const u16, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(text, length, spelling::finished))
}

crate::border! {
    fill loom_dictionary_flags = spelling::flags;
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_open(
    affixes: *const u8,
    affixes_length: usize,
    words: *const u8,
    words_length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(affixes, affixes_length, |affixes| {
            lend(words, words_length, |words| spelling::open(affixes, words))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_accepts_one(
    dictionary: u64,
    word: *const std::ffi::c_char,
    length: usize,
) -> bool {
    guard(true, || {
        lend(word, length, |word| spelling::accepts_one(dictionary, word))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_accepts(
    dictionaries: *const u64,
    dictionary_count: usize,
    words: *const u16,
    words_length: usize,
    output: *mut u8,
    output_length: usize,
) -> u32 {
    fill_from_two(
        (dictionaries, dictionary_count),
        (words, words_length),
        (output, output_length),
        spelling::accepts,
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_misspellings(
    dictionaries: *const u64,
    scripts: *const u8,
    dictionary_count: usize,
    text: *const u16,
    text_length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(dictionaries, dictionary_count, |dictionaries| {
            lend(scripts, dictionary_count, |scripts| {
                lend(text, text_length, |text| {
                    spelling::misspellings(dictionaries, scripts, text)
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_suggestions(
    dictionary: u64,
    word: *const u16,
    length: usize,
    limit: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(word, length, |word| {
            spelling::suggestions(dictionary, word, limit)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_may_change(
    word: *const u16,
    length: usize,
    starts_sentence: bool,
) -> bool {
    guard(false, || {
        lend(word, length, |word| {
            spelling::may_change(word, starts_sentence)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_spelling_choice(
    word: *const u16,
    word_length: usize,
    candidates: *const u16,
    candidates_length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(word, word_length, |word| {
            lend(candidates, candidates_length, |candidates| {
                spelling::choice(word, candidates)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_program(
    pattern: *const u8,
    length: usize,
    group: i64,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(pattern, length, |pattern| regex::program(pattern, group))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_matches(program: u64, text: *const u8, length: usize) -> i32 {
    guard(-1, || {
        lend(text, length, |text| regex::matches(program, text)).map_or(-1, i32::from)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_extract(program: u64, text: *const u8, length: usize) -> u32 {
    guard(0, || {
        lend(text, length, |text| regex::extract(program, text)).unwrap_or(0)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_find_all(
    program: u64,
    text: *const u8,
    length: usize,
    places: *mut u32,
    count: usize,
) -> u32 {
    fill(text, length, places, count, |text, places| {
        regex::find_all(program, text, places).is_some()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_filter(pattern: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(pattern, length, regex::filter))
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_allows(filter: u64, text: *const u8, length: usize) -> i32 {
    guard(-1, || {
        lend(text, length, |text| regex::allows(filter, text)).map_or(-1, i32::from)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_cost(input: usize, pattern: *const u8, length: usize) -> usize {
    guard(0, || {
        lend(pattern, length, |pattern| regex::cost(input, pattern))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_regex_problem(pattern: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(pattern, length, regex::problem))
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_effect(
    source: *const u8,
    count: usize,
    numbers: *const f64,
    number_count: usize,
    output: *mut u8,
    length: usize,
) -> u32 {
    fill_from_two(
        (source, count),
        (numbers, number_count),
        (output, length),
        crate::vectors::effect,
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_scaling(text: *const u8, length: usize, scaling: *mut u8) -> u32 {
    fill(text, length, scaling, 1, crate::vectors::scaling)
}

use crate::vectors::{LoomVectorPlan, LoomVectorSample, LoomVectorTableEntry};
use loom_vectors::text_path::{self, Cluster, Glyph, Layout, Pen, TextBox, TextPath};

numbers!(Cluster Glyph Layout Pen LoomVectorSample);

#[unsafe(no_mangle)]
extern "C" fn loom_vector_table_open(bytes: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(bytes, length, crate::vectors::table_open)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_table_names(
    table: u64,
    bytes: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(bytes, length, |bytes| {
            crate::vectors::table_names(table, bytes)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_table_contains(
    table: u64,
    bytes: *const u8,
    length: usize,
    name: *const u8,
    name_length: usize,
) -> bool {
    guard(false, || {
        lend(bytes, length, |bytes| {
            lend(name, name_length, |name| {
                crate::vectors::table_contains(table, bytes, name)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_table_lookup(
    table: u64,
    bytes: *const u8,
    length: usize,
    name: *const u8,
    name_length: usize,
) -> LoomVectorTableEntry {
    guard(LoomVectorTableEntry::default(), || {
        lend(bytes, length, |bytes| {
            lend(name, name_length, |name| {
                crate::vectors::table_lookup(table, bytes, name)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_table_is_valid_name(name: *const u8, length: usize) -> bool {
    guard(false, || {
        lend(name, length, crate::vectors::table_is_valid_name)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_table_encode(input: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(input, length, crate::vectors::table_encode)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_layouts(
    text: TextBox,
    pens: *const Pen,
    pen_count: usize,
    glyphs: *const Glyph,
    count: usize,
    tracking: f64,
    output: *mut Layout,
    length: usize,
) -> usize {
    guard(0, || {
        let mut written = 0;
        fill_from_two(
            (pens, pen_count),
            (glyphs, count),
            (output, length),
            |pens, glyphs, out| {
                if out.len() != glyphs.len() {
                    return false;
                }
                let layouts = text_path::layouts(&text, pens, glyphs, 1, tracking);
                out[..layouts.len()].copy_from_slice(&layouts);
                written = layouts.len();
                true
            },
        );
        written
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_plan(
    path: TextPath,
    clusters: *const Cluster,
    count: usize,
    animate: bool,
    carried: f64,
    output: *mut LoomVectorSample,
    length: usize,
) -> LoomVectorPlan {
    guard(
        LoomVectorPlan {
            state: FAILED,
            ..Default::default()
        },
        || {
            let mut result = LoomVectorPlan::default();
            result.state = fill(clusters, count, output, length, |clusters, output| {
                if let Some(plan) = crate::vectors::plan(path, clusters, animate, carried, output) {
                    result = plan;
                    true
                } else {
                    false
                }
            });
            result
        },
    )
}

numbers!(LoomVectorPoint LoomVectorPlanar LoomVectorRect);

#[unsafe(no_mangle)]
extern "C" fn loom_vector_mask_frames(
    rects: *const LoomVectorRect,
    count: usize,
    bounds: LoomVectorRect,
    anchor: LoomVectorPoint,
    matrices: *const LoomVectorPlanar,
    matrix_count: usize,
    origin: LoomVectorPoint,
    output: *mut LoomVectorPoint,
    length: usize,
) -> u32 {
    change(
        (rects, count),
        (matrices, matrix_count),
        (no_input(), 0),
        (output, length),
        |rects, matrices, _, output| {
            crate::vectors::mask_frames(rects, bounds, anchor, matrices, origin, output)
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_mask_polygon(
    rect: LoomVectorRect,
    bounds: LoomVectorRect,
    anchor: LoomVectorPoint,
    matrix: LoomVectorPlanar,
    output: *mut LoomVectorPoint,
    length: usize,
) -> usize {
    guard(0, || {
        lend_written(output, length, |output| {
            output.map_or(0, |output| {
                crate::vectors::mask_polygon(rect, bounds, anchor, matrix, output)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_pad_vertices(
    points: *const LoomVectorPoint,
    count: usize,
    origin: LoomVectorPoint,
    output: *mut LoomVectorPoint,
    length: usize,
) -> u32 {
    change(
        (points, count),
        (no_input(), 0),
        (no_input(), 0),
        (output, length),
        |points, _, _, output| crate::vectors::pad_vertices(points, origin, output),
    )
}

use crate::vectors::{LoomVectorEncoded, LoomVectorHead, LoomVectorNode, Parts};
use loom_vectors::vector::Limits as LoomVectorLimits;

numbers!(LoomVectorNode);

#[unsafe(no_mangle)]
extern "C" fn loom_vector_open(
    bytes: *const u8,
    length: usize,
    start: usize,
    limits: LoomVectorLimits,
    is_checked: bool,
    nodes: *mut LoomVectorNode,
    count: usize,
) -> LoomVectorHead {
    guard(LoomVectorHead::failed(), || {
        let mut head = LoomVectorHead::default();
        head.state = change(
            (bytes, length),
            (no_input(), 0),
            (no_input(), 0),
            (nodes, count),
            |bytes, _, _, nodes| {
                head = crate::vectors::open(bytes, start, &limits, is_checked, nodes);
                head.state == DONE
            },
        );
        head
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_words(
    bytes: *const u8,
    length: usize,
    start: usize,
    head: LoomVectorHead,
    limits: LoomVectorLimits,
    output: *mut u32,
    count: usize,
) -> u32 {
    change(
        (bytes, length),
        (no_input(), 0),
        (no_input(), 0),
        (output, count),
        |bytes, _, _, output| crate::vectors::words(bytes, start, &head, &limits, output),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_floats(
    bytes: *const u8,
    length: usize,
    start: usize,
    output: *mut f32,
    count: usize,
) -> u32 {
    change(
        (bytes, length),
        (no_input(), 0),
        (no_input(), 0),
        (output, count),
        |bytes, _, _, output| crate::vectors::floats(bytes, start, output),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_refusal(
    bytes: *const u8,
    length: usize,
    start: usize,
    limits: LoomVectorLimits,
    is_checked: bool,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(bytes, length, |bytes| {
            bytes.map_or(REFUSED_ANSWER, |bytes| {
                crate::vectors::refusal(bytes, start, &limits, is_checked)
            })
        })
    })
}

type VectorFloats = *const [u8; 4];

fn vector_parts(
    head: &LoomVectorHead,
    verbs: *const u8,
    points: VectorFloats,
    [transforms, dashes]: [VectorFloats; 2],
    nodes: *const LoomVectorNode,
    words: *const u32,
    output: (*mut u8, usize),
    work: impl FnOnce(Parts, &mut [u8]) -> bool,
) -> u32 {
    let floats = |data: VectorFloats, count: usize| (data.cast(), count.saturating_mul(4));
    pass(
        (points, head.points.count),
        (nodes, head.clip_nodes.saturating_add(head.nodes)),
        (words, head.words),
        [
            (verbs, head.verbs.count),
            floats(transforms, head.transforms.count),
            floats(dashes, head.dashes.count),
        ],
        output,
        false,
        |points, nodes, words, [verbs, transforms, dashes], output| {
            let parts = Parts {
                head,
                verbs,
                points,
                transforms: transforms.as_chunks().0,
                dashes: dashes.as_chunks().0,
                nodes,
                words,
            };
            work(parts, output)
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_encode(
    head: LoomVectorHead,
    verbs: *const u8,
    points: VectorFloats,
    transforms: VectorFloats,
    dashes: VectorFloats,
    nodes: *const LoomVectorNode,
    words: *const u32,
    output: *mut u8,
    length: usize,
    start: usize,
) -> LoomVectorEncoded {
    guard(LoomVectorEncoded::failed(), || {
        let mut encoded = LoomVectorEncoded::default();
        let floats = [transforms, dashes];
        let output = (output, length);
        encoded.state = vector_parts(
            &head,
            verbs,
            points,
            floats,
            nodes,
            words,
            output,
            |parts, output| {
                let answer = output
                    .get_mut(start..)
                    .and_then(|output| parts.encode(output));
                answer.map(|answer| encoded = answer).is_some()
            },
        );
        encoded
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vector_problem(
    head: LoomVectorHead,
    verbs: *const u8,
    points: VectorFloats,
    transforms: VectorFloats,
    dashes: VectorFloats,
    nodes: *const LoomVectorNode,
    words: *const u32,
    limits: LoomVectorLimits,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        let mut problem = REFUSED_ANSWER;
        let floats = [transforms, dashes];
        let nothing = ([0; 0].as_mut_ptr(), 0);
        vector_parts(
            &head,
            verbs,
            points,
            floats,
            nodes,
            words,
            nothing,
            |parts, _| {
                parts
                    .problem(&limits)
                    .map(|answer| problem = answer)
                    .is_some()
            },
        );
        problem
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_series(values: *const f64, count: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(values, count, charts::series))
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_data(
    x: *const f64,
    count: usize,
    series: *const u64,
    series_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(x, count, |x| {
            lend(series, series_count, |series| charts::data(x, series))
        })
    })
}

use charts::LoomChartRun;
use loom_charts::{HitTest, Span};

numbers!(LoomChartRun);

#[unsafe(no_mangle)]
extern "C" fn loom_charts_runs(
    x: *const f64,
    length: usize,
    first: usize,
    end: usize,
    lower: f64,
    upper: f64,
    columns: usize,
    runs: *mut LoomChartRun,
    capacity: usize,
) -> usize {
    guard(0, || {
        let mut count = 0;
        fill(x, length, runs, capacity, |x, out| {
            count = charts::runs(x, first..end, lower, upper, columns, out);
            true
        });
        count
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_samples(
    y: *const f64,
    length: usize,
    runs: *const LoomChartRun,
    count: usize,
    endpoints: bool,
    samples: *mut usize,
    capacity: usize,
) -> usize {
    guard(0, || {
        let mut written = 0;
        fill_from_two(
            (y, length),
            (runs, count),
            (samples, capacity),
            |y, runs, out| {
                written = charts::samples(y, runs, endpoints, out);
                true
            },
        );
        written
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_limits(
    data: u64,
    kind: u32,
    first: usize,
    end: usize,
    dual_axis: bool,
    weights: *const f64,
    count: usize,
    limits: *mut f64,
    length: usize,
) -> u32 {
    fill(weights, count, limits, length, |weights, limits| {
        charts::limits(data, kind, first, end, dual_axis, weights, limits)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_layout() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, charts::layout)
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_plot(
    layout: u64,
    data: u64,
    frame: charts::LoomChartFrame,
    weights: *const f64,
    count: usize,
    output: *mut f64,
    length: usize,
) -> u32 {
    change(
        (weights, count),
        (no_input(), 0),
        (no_input(), 0),
        (output, length / size_of::<f64>()),
        |weights, _, _, output| charts::plot(layout, data, frame, weights, output),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_next(
    layout: u64,
    weights: *const f64,
    count: usize,
    output: *mut f64,
    length: usize,
) -> charts::LoomChartPoint {
    guard(charts::LAST, || {
        let mut following = None;
        change(
            (weights, count),
            (no_input(), 0),
            (no_input(), 0),
            (output, length / size_of::<f64>()),
            |weights, _, _, output| {
                following = charts::next(layout, weights, output);
                following.is_some()
            },
        );
        following.unwrap_or(charts::LAST)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_buckets(
    data: u64,
    first: usize,
    end: usize,
    buckets: usize,
    step: f64,
    weights: *const f64,
    count: usize,
    numbers: *mut f64,
    length: usize,
) -> u32 {
    fill(weights, count, numbers, length, |weights, numbers| {
        charts::buckets(data, first..end, buckets, step, weights, numbers)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_bands(
    data: u64,
    first: usize,
    end: usize,
    buckets: usize,
    normalized: bool,
    weights: *const f64,
    count: usize,
    bands: *mut f64,
    length: usize,
) -> u32 {
    fill(weights, count, bands, length, |weights, bands| {
        charts::bands(data, first, end, buckets, normalized, weights, bands)
    })
}

fn chart_window(
    x: *const f64,
    length: usize,
    work: impl FnOnce(&[f64]) -> std::ops::Range<usize>,
) -> LoomChartRun {
    lend(x, length, |x| x.map_or(0..0, work).into())
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_window(
    x: *const f64,
    length: usize,
    lower: f64,
    upper: f64,
    leading: f64,
    bleed: usize,
) -> LoomChartRun {
    guard((0..0).into(), || {
        chart_window(x, length, |x| {
            loom_charts::visible_window(x, Span::new(lower, upper), bleed, leading)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_scale_window(
    x: *const f64,
    length: usize,
    lower: f64,
    upper: f64,
    leading: f64,
) -> LoomChartRun {
    guard((0..0).into(), || {
        chart_window(x, length, |x| {
            loom_charts::scale_window(x, Span::new(lower, upper), leading)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_scale(
    lower: f64,
    upper: f64,
    height: f64,
    percent: bool,
) -> charts::LoomChartScale {
    guard(charts::LoomChartScale::default(), || {
        charts::scale(Span::new(lower, upper), height, percent)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_ticks(
    x: *const f64,
    length: usize,
    axis: charts::LoomChartAxis,
    ticks: *mut usize,
    capacity: usize,
) -> usize {
    guard(0, || {
        let mut count = None;
        fill(x, length, ticks, capacity, |x, ticks| {
            count = charts::ticks(x, axis, ticks);
            count.is_some()
        });
        count.unwrap_or(0)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_hit(
    x: *const f64,
    length: usize,
    lower: f64,
    upper: f64,
    position: f64,
    step: f64,
    midpoint: bool,
    leading: f64,
) -> charts::LoomChartPoint {
    guard(charts::LAST, || {
        let test = HitTest {
            range: Span::new(lower, upper),
            normalized_x: position,
            step_interval: step,
            midpoint,
            leading_interval: leading,
        };
        lend(x, length, |x| {
            x.map_or(charts::LAST, |x| charts::hit(x, test))
        })
    })
}

use loom_charts::{PieCircle, PieSlice, SlicePlace};

numbers!(PieSlice LoomChartPoint);

const _: () = {
    assert!(size_of::<PieSlice>() == 48);
    assert!(size_of::<PieCircle>() == 32);
    assert!(size_of::<SlicePlace>() == 40);
};

#[unsafe(no_mangle)]
extern "C" fn loom_charts_slices(
    data: u64,
    lower: f64,
    upper: f64,
    selected: usize,
    weights: *const f64,
    count: usize,
    slices: *mut PieSlice,
    capacity: usize,
) -> usize {
    guard(0, || {
        let mut made = 0;
        fill(weights, count, slices, capacity, |weights, slices| {
            made = charts::slices(data, Span::new(lower, upper), selected, weights, slices);
            true
        });
        made
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_slice_window(index: i64, count: usize) -> LoomChartRun {
    guard((1..0).into(), || {
        loom_charts::zoom_window(index, count).unwrap_or(1..0).into()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_slice_hit(
    point: LoomChartPoint,
    center: LoomChartPoint,
    radius: f64,
    angles: *const LoomChartPoint,
    count: usize,
) -> usize {
    guard(usize::MAX, || {
        lend(angles, count, |angles| {
            charts::slice_hit(point, center, radius, angles?)
        })
        .unwrap_or(usize::MAX)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_slice_place(
    circle: PieCircle,
    start: f64,
    end: f64,
    fraction: f64,
    count: usize,
    raised: f64,
) -> SlicePlace {
    guard(SlicePlace::default(), || {
        circle.place([start, end], fraction, count, raised)
    })
}

use charts::{LoomChartDrag, LoomChartPress, LoomChartSpan, LoomChartStrip};
use loom_charts::ValueTick;

numbers!(ValueTick);

const _: () = assert!(size_of::<ValueTick>() == 32);

#[unsafe(no_mangle)]
extern "C" fn loom_charts_value_ticks(
    axis: charts::LoomChartValueAxis,
    ticks: *mut ValueTick,
    capacity: usize,
) -> charts::LoomChartValueTicks {
    guard(charts::LoomChartValueTicks::default(), || {
        lend_mut(ticks, capacity, |ticks| {
            ticks.map_or_else(Default::default, |ticks| charts::value_ticks(axis, ticks))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_x_format(x: *const f64, length: usize, format: u32, step: f64) -> u32 {
    guard(1, || {
        lend(x, length, |x| {
            charts::shown_format(x.unwrap_or_default(), format, step)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_range_title(
    x: *const f64,
    length: usize,
    lower: f64,
    upper: f64,
    format: u32,
    step: f64,
    kind: u32,
    dual_axis: bool,
) -> LoomChartSpan {
    guard(LoomChartSpan::default(), || {
        lend(x, length, |x| {
            let range = Span::new(lower, upper);
            charts::title(x.unwrap_or_default(), range, format, step, kind, dual_axis)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_range(lower: f64, upper: f64, least: f64) -> LoomChartPoint {
    guard(charts::LAST, || {
        loom_charts::clamped_range(lower, upper, least).into()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_page(index: i64, count: usize) -> LoomChartPoint {
    guard(charts::LAST, || {
        loom_charts::page_range(index, count).into()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_page_at(center: f64, count: usize) -> usize {
    guard(0, || loom_charts::page_index(center, count))
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_strip_hit(strip: LoomChartStrip, paged: bool) -> u32 {
    guard(3, || strip.hit(paged))
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_strip_press(
    strip: LoomChartStrip,
    clicks: usize,
    paged: bool,
) -> LoomChartPress {
    guard(LoomChartPress::default(), || {
        strip.press(clicks, paged).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_strip_drag(
    strip: LoomChartStrip,
    drag: LoomChartDrag,
    least: f64,
) -> LoomChartSpan {
    guard(LoomChartSpan::default(), || {
        strip.drag(drag, least).unwrap_or_default()
    })
}

use charts::{LoomChartPoint, LoomPieCount, LoomPieFrame, LoomPieLabel, LoomPieTotal};
use loom_charts::{Life, Sector};

numbers!(LoomPieCount Sector Life);

const _: () = {
    assert!(size_of::<Sector>() == 40);
    assert!(size_of::<Life>() == 24);
};

#[unsafe(no_mangle)]
extern "C" fn loom_charts_pie_counts(counts: *mut LoomPieCount, count: usize, steps: i64) -> u32 {
    change(
        (no_input(), 0),
        (no_input(), 0),
        (no_input(), 0),
        (counts, count),
        |_, _, _, counts| charts::pie_counts(counts, steps),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_pie_hover(
    selection: *const f64,
    shrinks: *const f64,
    count: usize,
    selected: usize,
    step: f64,
    frames: *mut f64,
    length: usize,
) -> usize {
    guard(0, || {
        let mut made = 0;
        fill_from_two(
            (selection, count),
            (shrinks, count),
            (frames, length),
            |selection, shrinks, frames| {
                made = charts::pie_hover(selection, shrinks, selected, step, frames);
                true
            },
        );
        made
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_pie_sectors(
    frame: LoomPieFrame,
    sectors: *mut Sector,
    count: usize,
) -> LoomPieTotal {
    guard(LoomPieTotal::default(), || {
        let mut total = LoomPieTotal::default();
        change(
            (no_input(), 0),
            (no_input(), 0),
            (no_input(), 0),
            (sectors, count),
            |_, _, _, sectors| {
                total = charts::pie_sectors(frame, sectors);
                true
            },
        );
        total
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_pie_hit(
    frame: LoomPieFrame,
    x: f64,
    y: f64,
    sectors: *const Sector,
    count: usize,
) -> usize {
    guard(usize::MAX, || {
        lend(sectors, count, |sectors| {
            charts::pie_hit(frame, x, y, sectors?)
        })
        .unwrap_or(usize::MAX)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_pie_tooltip(frame: LoomPieFrame, middle: f64) -> LoomChartPoint {
    guard(charts::LAST, || charts::pie_tooltip(frame, middle))
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_pie_label(middle: f64, radius: f64) -> LoomPieLabel {
    guard(LoomPieLabel::default(), || charts::pie_label(middle, radius))
}

#[unsafe(no_mangle)]
extern "C" fn loom_charts_pie_lives(lives: *mut Life, count: usize) -> u32 {
    fill(no_input(), 0, lives, count, |_, lives| charts::pie_lives(lives))
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_mask(
    data: *mut u8, length: usize, width: usize, height: usize, stride: usize, colored: bool,
) -> loom_render::text::glyph_mask::Crop {
    guard(Default::default(), || {
        lend_written(data, length, |bytes| {
            bytes.and_then(|b| loom_render::text::glyph_mask::pack(b, width, height, stride, colored)).unwrap_or_default()
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_masks_touch(
    first: *const u8, count: usize, width: usize, height: usize,
    second: *const u8, length: usize, other_width: usize, other_height: usize,
    dx: isize, dy: isize,
) -> bool {
    guard(false, || {
        lend(first, count, |a| lend(second, length, |b| {
            a.zip(b).is_some_and(|(a, b)| loom_render::text::glyph_mask::touches(a, [width, height], b, [other_width, other_height], [dx, dy]))
        }))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_position(glyph: u16, x: f64, y: f64, height: f64, steps: u32, color_offset: f64) -> loom_render::text::glyph_mask::Position {
    guard(Default::default(), || loom_render::text::glyph_mask::position(glyph, x, y, height, steps, color_offset))
}

use loom_render::text::paint;

impl Number for paint::Range {}

#[unsafe(no_mangle)]
extern "C" fn loom_text_steps(plan: paint::Paint, output: *mut u32, capacity: usize) -> usize {
    guard(0, || lend_written(output, capacity, |out| {
        let Some(out) = out else { return 0 };
        let mut count = 0;
        plan.walk(|step| {
            if let Some(slot) = out.get_mut(count) { *slot = step as u32; }
            count += 1;
        });
        if count <= capacity { count } else { 0 }
    }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_line_paint(line: paint::Line, colors: *const paint::Range, count: usize) -> paint::LinePaint {
    guard(Default::default(), || lend(colors, count, |ranges| {
        ranges.map(|r| line.paint(r)).unwrap_or_default()
    }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_image_place(
    frame: paint::Bounds, width: usize, height: usize, image_scale: f64, scale: f64, shown: bool, only: bool, spoiler: bool,
) -> paint::Bounds {
    guard(Default::default(), || frame.image([width, height], image_scale, scale, shown, only, spoiler))
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_figure(
    frame: paint::Bounds, width: f64, height: f64, scale: f64, radius: f64, columns: f64, header: bool, color: u32,
) -> loom_render::text::figure::Figure {
    guard(Default::default(), || frame.figure([width, height], scale, radius, columns, header, color))
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_playback(visible: bool, foreground: bool, covered: bool, background: bool, hosts: usize) -> paint::Playback {
    guard(Default::default(), || paint::playback(visible, foreground, covered, background, hosts))
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_start(playing: bool, playable: bool, leaves: bool, since: f64, now: f64, dwell: f64, budget: isize) -> paint::Start {
    guard(Default::default(), || paint::start(playing, playable, leaves, since, now, dwell, budget))
}

impl Number for text_tools::LoomPieceGlyph {}
impl Number for text_tools::LoomPieceSpan {}

#[unsafe(no_mangle)]
extern "C" fn loom_text_piece_spans(
    glyphs: *const text_tools::LoomPieceGlyph,
    count: usize,
    start: i64,
    end: i64,
    slabs: bool,
    token: bool,
    edge: f64,
    spans: *mut text_tools::LoomPieceSpan,
) -> usize {
    guard(0, || {
        let mut used = 0;
        let state = fill(glyphs, count, spans, count, |glyphs, spans| {
            used = text_tools::piece(glyphs, start..end, slabs, token, edge, spans);
            true
        });
        if state == DONE { used } else { 0 }
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_piece_clip(
    left: f64, right: f64, edge: f64, origin: f64, scale: f64, offset: f64,
    inverse: f64, underline: bool, y: f64, height: f64,
) -> text_tools::LoomPieceClip {
    guard(text_tools::LoomPieceClip::default(), || {
        text_tools::piece_clip(left, right, edge, origin, scale, offset, inverse, underline, y, height)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_window(
    old: *const u16,
    old_count: usize,
    new: *const u16,
    new_count: usize,
    spaces: bool,
) -> text_tools::LoomTextWindow {
    guard(text_tools::LoomTextWindow::default(), || {
        compare_text(old, old_count, new, new_count, |a, b| loom_text_tools::window(a, b, spaces))
    })
}

fn compare_text(
    old: *const u16,
    old_count: usize,
    new: *const u16,
    new_count: usize,
    compare: impl FnOnce(&[u16], &[u16]) -> loom_text_tools::Window,
) -> text_tools::LoomTextWindow {
    lend(old, old_count, |old| {
        lend(new, new_count, |new| match (old, new) {
            (Some(a), Some(b)) => compare(a, b).into(),
            _ => text_tools::LoomTextWindow::default(),
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_pairs(
    old: *const u16,
    old_count: usize,
    new: *const u16,
    new_count: usize,
    window: text_tools::LoomTextWindow,
    whole: bool,
    matches: *mut u32,
    count: usize,
) -> u32 {
    fill_from_two(
        (old, old_count),
        (new, new_count),
        (matches, count),
        |a, b, out| text_tools::pairs(a, b, window, whole, out),
    )
}

use crate::text_morph::{
    self, LoomTextMorphChange, LoomTextMorphEdit, LoomTextMorphLetter, LoomTextMorphLine,
    LoomTextMorphRaster, LoomTextMorphSize, LoomTextMorphSlice, LoomTextMorphTiming,
    LoomTextMorphTrack,
};

numbers!(LoomTextMorphLine LoomTextMorphSlice LoomTextMorphLetter LoomTextMorphTrack);

#[unsafe(no_mangle)]
extern "C" fn loom_page_text_slides(id: u64, instance: u32) -> bool {
    guard(false, || crate::with_page_snapshot(id, |s| {
        s.layout.element(instance as usize).is_some_and(|e| s.layout.slides(e))
    }).unwrap_or(false))
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_morph_edit(
    units: *const u16,
    count: usize,
    lines: *const LoomTextMorphLine,
    line_count: usize,
    size: LoomTextMorphSize,
) -> LoomTextMorphEdit {
    guard(LoomTextMorphEdit::default(), || {
        lend(units, count, |units| {
            lend(lines, line_count, |lines| text_morph::edit(units?, lines?, size))
        })
        .unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_morph_slices(
    units: *const u16,
    count: usize,
    lines: *const LoomTextMorphLine,
    line_count: usize,
    carets: *const f64,
    caret_count: usize,
    size: LoomTextMorphSize,
    old: LoomTextMorphRaster,
    new: LoomTextMorphRaster,
    x: f64,
    y: f64,
    bands: bool,
    output: *mut LoomTextMorphSlice,
    capacity: usize,
) -> isize {
    guard(-1, || {
        let mut found = None;
        change(
            (units, count),
            (lines, line_count),
            (carets, caret_count),
            (output, capacity),
            |units, lines, carets, output| {
                found = text_morph::slices(units, lines, carets, size, [old, new], [x, y], bands, output);
                found.is_some()
            },
        );
        found.map_or(-1, |count| count as isize)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_morph_tracks(
    units: *const u16,
    count: usize,
    letters: *const LoomTextMorphLetter,
    letter_count: usize,
    kept: *const f64,
    kept_count: usize,
    motion: LoomTextMorphChange,
    output: *mut LoomTextMorphTrack,
    capacity: usize,
) -> LoomTextMorphTiming {
    guard(LoomTextMorphTiming::default(), || {
        let mut timing = None;
        change(
            (units, count),
            (letters, letter_count),
            (kept, kept_count),
            (output, capacity),
            |units, letters, kept, output| {
                timing = text_morph::tracks(units, letters, kept, motion, output);
                timing.is_some()
            },
        );
        timing.unwrap_or_default()
    })
}

impl Number for text_tools::LoomTextEditMark {}

fn lend_optional<T: Number, R>(
    data: *const T,
    length: usize,
    work: impl FnOnce(Option<&[T]>) -> R,
) -> R {
    if length == 0 {
        work(Some(&[]))
    } else {
        lend(data, length, work)
    }
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_edits(
    text: *const u8,
    length: usize,
    marks: *const text_tools::LoomTextEditMark,
    count: usize,
    replacements: *const u8,
    replacement_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        crate::bytes(|| {
            lend_optional(text, length, |text| {
                lend_optional(marks, count, |marks| {
                    lend_optional(replacements, replacement_count, |replacements| {
                        text_tools::edits(text?, marks?, replacements?)
                    })
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_field_text_runs(
    text: *const u8,
    length: usize,
    starts: *const i64,
    count: usize,
    backwards: *const i64,
    backwards_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        crate::bytes(|| {
            lend_optional(text, length, |text| {
                lend_optional(starts, count, |starts| {
                    lend_optional(backwards, backwards_count, |backwards| {
                        text_tools::field_runs(text?, starts?, backwards?)
                    })
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_glyph_count(text: *const u8, length: usize) -> isize {
    guard(-1, || {
        shown_string(text, length, loom_runtime::glyph_count).map_or(-1, |count| count as isize)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_links(
    text: *const u16,
    length: usize,
    answer: *mut u32,
    count: usize,
) -> u32 {
    fill(text, length, answer, count, text_tools::links)
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_link_batch(
    text: *const u16,
    length: usize,
    start: usize,
    answer: *mut u32,
    count: usize,
) -> usize {
    guard(0, || {
        if overlaps(text, length, answer, count) {
            return 0;
        }
        lend(text, length, |text| {
            lend_mut(answer, count, |answer| match (text, answer) {
                (Some(text), Some(answer)) => text_tools::link_batch(text, start, answer),
                _ => 0,
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_text_has_complete_link_tail(
    text: *const u16,
    length: usize,
    start: usize,
    end: usize,
) -> bool {
    guard(false, || {
        lend(text, length, |text| {
            text.is_some_and(|text| loom_text_tools::has_complete_tail(text, start..end))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_grid_path_new() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, grid_path::new)
}

#[unsafe(no_mangle)]
extern "C" fn loom_grid_path_find(
    id: u64,
    blocked: *const u8,
    length: usize,
    question: LoomGridQuestion,
    cells: *mut i32,
    capacity: usize,
) -> LoomGridPath {
    guard(LoomGridPath::default(), || {
        let mut found = LoomGridPath::default();
        fill(blocked, length, cells, capacity, |blocked, cells| {
            found = grid_path::find_path(id, blocked, &question, cells);
            true
        });
        found
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_grid_path_cells(id: u64, cells: *mut i32, length: usize) -> u32 {
    fill(no_input(), 0, cells, length, |_, cells| {
        grid_path::cells(id, cells)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_grid_path_line_is_clear(
    blocked: *const u8,
    length: usize,
    question: LoomGridQuestion,
) -> bool {
    guard(false, || {
        lend(blocked, length, |blocked| {
            grid_path::line_is_clear(blocked, &question)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_new(frame: LoomNavFrame) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || nav_grid::new(&frame))
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_frame(id: u64) -> LoomNavFrame {
    guard(LoomNavFrame::default(), || nav_grid::frame(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_update(
    id: u64,
    shapes: *const f32,
    length: usize,
    blocked: usize,
) -> LoomNavAnswer {
    guard(LoomNavAnswer::default(), || {
        lend(shapes, length, |shapes| {
            nav_grid::update(id, shapes, blocked)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_shapes(id: u64, open: bool) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || nav_grid::shapes(id, open))
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_clearances(id: u64, clearances: *mut f32, length: usize) -> u32 {
    fill(no_input(), 0, clearances, length, |_, clearances| {
        nav_grid::clearances(id, clearances)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_clearance(id: u64, x: f32, z: f32) -> LoomNavAnswer {
    guard(LoomNavAnswer::default(), || nav_grid::clearance(id, [x, z]))
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_path(
    id: u64,
    segment: LoomNavSegment,
    expanded: i64,
    smoothing: i64,
) -> LoomNavAnswer {
    guard(LoomNavAnswer::default(), || {
        nav_grid::path(id, &segment, expanded, smoothing)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_points(id: u64, points: *mut f32, length: usize) -> u32 {
    fill(no_input(), 0, points, length, |_, points| {
        nav_grid::points(id, points)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_reachable(id: u64, segment: LoomNavSegment) -> LoomNavAnswer {
    guard(LoomNavAnswer::default(), || {
        nav_grid::reachable(id, &segment)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_nearest_free(id: u64, x: f32, z: f32, radius: f32) -> LoomNavAnswer {
    guard(LoomNavAnswer::default(), || {
        nav_grid::nearest_free(id, [x, z], radius)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_is_clear(
    id: u64,
    segment: LoomNavSegment,
    from_room: f32,
    to_room: f32,
) -> LoomNavAnswer {
    guard(LoomNavAnswer::default(), || {
        nav_grid::is_clear(id, &segment, [from_room, to_room])
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_nav_grid_cells(
    id: u64,
    segment: LoomNavSegment,
    cells: *mut i32,
    length: usize,
) -> u32 {
    fill(no_input(), 0, cells, length, |_, cells| {
        nav_grid::cells(id, &segment, cells)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_svg_compile(
    source: *const u8,
    length: usize,
    limits: *const u64,
    count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(source, length, |source| {
            lend(limits, count, |limits| svg::compile(source, limits))
        })
    })
}

crate::border! {
    fill loom_tiled_cells = crate::tiled::cells;
}

#[unsafe(no_mangle)]
extern "C" fn loom_tiled_read(
    map: *const u8,
    length: usize,
    resources: *const u8,
    count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(map, length, |map| {
            lend(resources, count, |resources| tiled::read(map, resources))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_tilt_focus(center: f32, band: f32, blur: f32) -> ascii_3d::tilt::Focus {
    guard(ascii_3d::tilt::Focus::default(), || ascii_3d::tilt::Focus::new(center, band, blur))
}

#[unsafe(no_mangle)]
extern "C" fn loom_tilt_enabled(focus: ascii_3d::tilt::Focus) -> bool {
    guard(false, || focus.enabled())
}

#[unsafe(no_mangle)]
extern "C" fn loom_tilt_sigma(focus: ascii_3d::tilt::Focus, y: f32, scale: f32) -> f32 {
    guard(0., || focus.sigma(y, scale))
}

#[unsafe(no_mangle)]
extern "C" fn loom_tilt_ramp(focus: ascii_3d::tilt::Focus, y: f32) -> f32 {
    guard(0., || focus.ramp(y))
}

#[unsafe(no_mangle)]
extern "C" fn loom_tilt_rows(focus: ascii_3d::tilt::Focus, height: isize) -> ascii_3d::tilt::Rows {
    guard(ascii_3d::tilt::Rows::default(), || focus.rows(height))
}

#[unsafe(no_mangle)]
extern "C" fn loom_tilt_level(sigma: f32) -> f32 {
    guard(0., || ascii_3d::tilt::level(sigma))
}

#[unsafe(no_mangle)]
extern "C" fn loom_tilt_count(sigma: f32, width: isize, height: isize) -> isize {
    guard(0, || ascii_3d::tilt::count(sigma, width, height))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_lab(r: f32, g: f32, b: f32, linear: bool) -> ascii_3d::Lab {
    guard(ascii_3d::Lab::default(), || {
        let [l, a, b] = loom_ascii_3d::oklab([r, g, b], linear);
        ascii_3d::Lab { l, a, b }
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_normalize(values: *mut f32, length: usize) -> bool {
    guard(false, || lend_written(values, length, |words| words.is_some_and(ascii_3d::normalize)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_new() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, ascii_3d::make)
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_bytes(id: u64) -> usize {
    guard(0, || ascii_3d::bytes(id).unwrap_or(0))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_byte(value: f32) -> u8 {
    guard(0, || loom_ascii_3d::byte(value))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_display(linear: f32) -> u8 {
    guard(0, || loom_ascii_3d::display_byte(linear))
}

#[unsafe(no_mangle)]
extern "C" fn loom_glyph_level_bytes() -> usize {
    guard(0, || loom_raster_3d::Glyph::ALPHA_BYTES)
}

#[unsafe(no_mangle)]
extern "C" fn loom_glyph_levels(alpha: *const u8, count: usize, output: *mut u8, length: usize) -> u32 {
    fill(alpha, count, output, length, loom_raster_3d::Glyph::alpha_levels)
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_grid(
    settings: *const u32,
    count: usize,
    budget: usize,
    output: *mut u32,
    length: usize,
) -> u32 {
    fill(settings, count, output, length, |settings, output| {
        ascii_3d::grid(settings, budget, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_projection(width: usize, height: usize, w: usize, h: usize) -> ascii_3d::Projection {
    guard(ascii_3d::Projection::default(), || ascii_3d::projection(width, height, w, h))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_detail_count(level: usize, parents: *const u8, bytes: usize) -> usize {
    guard(0, || lend(parents, bytes, |data| data.map_or(0, |v| ascii_3d::detail_count(level, v))))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_bounds(input: *const f32, count: usize, output: *mut f32, length: usize) -> u32 {
    guard(FAILED, || fill(input, count, output, length, ascii_3d::bounds))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_region(
    level: isize,
    cw: usize,
    ch: usize,
    cols: usize,
    rows: usize,
    w: usize,
    h: usize,
    rects: *const f32,
    floats: usize,
    output: *mut f32,
    capacity: usize,
) -> loom_ascii_3d::FineRegion {
    guard(Default::default(), || {
        let mut region = None;
        fill(rects, floats, output, capacity, |rects, output| {
            region = ascii_3d::fine(level, [cw, ch, cols, rows, w, h], rects, output);
            region.is_some()
        });
        region.unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_sample(
    pixels: *const u8,
    size: usize,
    width: usize,
    height: usize,
    u: f32,
    v: f32,
    output: *mut f32,
    length: usize,
) -> u32 {
    fill(pixels, size, output, length, |pixels, output| {
        ascii_3d::sample(pixels, width, height, u, v, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_ascii_3d_render(
    id: u64,
    settings: *const u32,
    count: usize,
    depth: *const f32,
    depths: usize,
    pixels: *const u8,
    size: usize,
    info: *const u8,
    info_bytes: usize,
    alpha: *const u8,
    alpha_bytes: usize,
    small: *const u8,
    small_bytes: usize,
    parents: *const u8,
    parent_bytes: usize,
    children: *const u8,
    child_bytes: usize,
    output: *mut u8,
    length: usize,
) -> u32 {
    guard(FAILED, || {
        fill_from_many(
            (settings, count),
            (depth, depths),
            [
                (pixels, size),
                (info, info_bytes),
                (alpha, alpha_bytes),
                (small, small_bytes),
                (parents, parent_bytes),
                (children, child_bytes),
            ],
            (output, length),
            |words, depth, buffers, output| {
                ascii_3d::render(id, words, depth, buffers, output).is_some()
            },
        )
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_tile_gids_encode(gids: *const u32, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(gids, length, tile_gids::encode))
}

#[unsafe(no_mangle)]
extern "C" fn loom_signatures_verify(
    signature: *const u8,
    signature_length: usize,
    digest: *const u8,
    digest_length: usize,
    certificate: *const u8,
    certificate_length: usize,
) -> bool {
    guard(false, || {
        lend(signature, signature_length, |signature| {
            lend(digest, digest_length, |digest| {
                lend(certificate, certificate_length, |certificate| {
                    signatures::verify(signature, digest, certificate)
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_signatures_record(message: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(message, length, signatures::record))
}

#[unsafe(no_mangle)]
extern "C" fn loom_tile_gids_decode(
    text: *const u8,
    length: usize,
    gids: *mut u32,
    count: usize,
) -> u32 {
    fill(text, length, gids, count, tile_gids::decode)
}

use crate::morph::{self, LoomModelVertex3D, LoomMorphDelta};

numbers!(LoomModelVertex3D LoomMorphDelta);

const _: () = {
    assert!(size_of::<LoomModelVertex3D>() == 64);
    assert!(size_of::<LoomMorphDelta>() == 28);
};

#[unsafe(no_mangle)]
extern "C" fn loom_morph_target(
    vertices: usize,
    positions: *const f32,
    position_count: usize,
    normals: *const f32,
    normal_count: usize,
    base: *const f32,
    base_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(positions, position_count, |positions| {
            lend(normals, normal_count, |normals| {
                lend(base, base_count, |base| match (positions, normals, base) {
                    (Some(positions), Some(normals), Some(base)) => {
                        morph::target(vertices, positions, normals, base)
                    }
                    _ => REFUSED_ANSWER,
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_morph_make(
    targets: *const u64,
    rest: *const f32,
    count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(targets, count, |targets| {
            lend(rest, count, |rest| match (targets, rest) {
                (Some(targets), Some(rest)) => morph::make(targets, rest),
                _ => REFUSED_ANSWER,
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_morph_deltas(target: u64, output: *mut LoomMorphDelta, count: usize) -> u32 {
    fill(no_input(), 0, output, count, |_, out| {
        morph::deltas(target, out)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_morph_apply(
    id: u64,
    weights: *const f32,
    count: usize,
    base: *const LoomModelVertex3D,
    output: *mut LoomModelVertex3D,
    vertices: usize,
) -> u32 {
    change(
        (weights, count),
        (base, vertices),
        (no_input(), 0),
        (output, vertices),
        |weights, base, _, output| morph::apply(id, weights, base, output),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_gains() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, raster::gains)
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_vignette(
    id: u64,
    strength: f32,
    width: usize,
    height: usize,
    pixels: *mut u8,
    length: usize,
) -> usize {
    guard(0, || {
        lend_written(pixels, length, |p| {
            p.and_then(|p| raster::vignette(id, strength, width, height, p)).unwrap_or(0)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_renderer() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, raster::renderer)
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_mesh_data(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || scene_primitives::raster_mesh_data(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_mesh(
    kind: u32,
    vertices: *const u32,
    words: usize,
    indices: *const u32,
    count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(vertices, words, |v| {
            lend(indices, count, |i| raster::mesh(kind, v, i))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_texture(
    kind: u32,
    width: usize,
    height: usize,
    pixels: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(pixels, length, |p| raster::texture(kind, width, height, p))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_bytes(renderer: u64) -> usize {
    guard(0, || raster::bytes(renderer))
}

fn fill_picture(
    (input, count): (*const u32, usize),
    (pixels, length): (*mut u8, usize),
    (depth, info, samples): (*mut f32, *mut u8, usize),
    work: impl FnOnce(&[u32], &mut [u8], &mut [f32], &mut [[u8; 4]]) -> bool,
) -> u32 {
    if count > 64 << 20 || length > 256 << 20 || samples > (256 << 20) / 12 {
        return REFUSED;
    }
    let bytes = samples * 4;
    if samples != 0
        && (!is_whole(depth, samples)
            || !is_whole(info, bytes)
            || overlaps(input, count, depth, samples)
            || overlaps(input, count, info, bytes)
            || overlaps(pixels, length, depth, samples)
            || overlaps(pixels, length, info, bytes)
            || overlaps(depth, samples, info, bytes))
    {
        return REFUSED;
    }
    change(
        (input, count),
        (no_input(), 0),
        (no_input(), 0),
        (pixels, length),
        |frame, _, _, pixels| {
            if samples == 0 {
                return work(frame, pixels, &mut [], &mut []);
            }
            lend_written(depth, samples, |depth| {
                lend_written(info, bytes, |info| {
                    depth.zip(info).is_some_and(|(z, meta)| {
                        work(frame, pixels, z, meta.as_chunks_mut::<4>().0)
                    })
                })
            })
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_draw(
    renderer: u64,
    frame: *const u32,
    words: usize,
    pixels: *mut u8,
    length: usize,
    depth: *mut f32,
    info: *mut u8,
    samples: usize,
) -> u64 {
    guard(u64::from(FAILED), || {
        let mut flags = None;
        let state = fill_picture(
            (frame, words),
            (pixels, length),
            (depth, info, samples),
            |frame, pixels, depth, info| {
                flags = raster::draw(renderer, frame, pixels, depth, info);
                flags.is_some()
            },
        );
        u64::from(state) | u64::from(flags.unwrap_or_default()) << 32
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_materials(
    id: u64,
    words: *const u32,
    count: usize,
    ids: *const u32,
    length: usize,
    colors: *const u32,
    paints: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        if length > 8_000_000
            || (paints != 0 && paints != length)
            || count > (64 << 20) - length - paints
        {
            return REFUSED_ANSWER;
        }
        lend(words, count, |src| {
            lend(ids, length, |keys| {
                lend(colors, paints, |flat| {
                    raster::materials(id, src, keys, flat)
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_owners(
    id: u64,
    lane: usize,
    band: usize,
    output: *mut u32,
    length: usize,
) -> u32 {
    guard(FAILED, || {
        if length > 4 * 16 * loom_raster_3d::MAX_SIDE {
            return REFUSED;
        }
        lend_mut(output, length, |dst| {
            if dst.is_some_and(|dst| raster::owners(id, lane, band, dst)) {
                DONE
            } else {
                REFUSED
            }
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_raster_resolve(
    id: u64,
    lane: usize,
    band: usize,
    colors: *const u32,
    count: usize,
    output: *mut u8,
    length: usize,
) -> u32 {
    guard(FAILED, || {
        if (count != 0 && count != length) || length > 4 * 16 * loom_raster_3d::MAX_SIDE {
            return REFUSED;
        }
        fill(colors, count, output, length, |colors, output| {
            raster::resolve(id, lane, band, colors, output)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_schema(document: *const u8, length: usize, trust: u32) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(document, length, |bytes| crate::page::schema(bytes, trust))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_translations(data: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(data, length, crate::page::translations)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_page_open(
    document: *const u8,
    length: usize,
    trust: u32,
    config: *const u8,
    config_length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(document, length, |doc| {
            lend(config, config_length, |settings| {
                crate::page::open(doc, trust, settings)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_open_hosted(
    document: *const u8,
    length: usize,
    trust: u32,
    config: *const u8,
    config_length: usize,
    host: u64,
    call: Option<extern "C" fn(u64, u32, u64, usize)>,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        let Some(call) = call else {
            return REFUSED_ANSWER;
        };
        let asker = crate::page::host::Asker::new(host, call);
        lend(document, length, |doc| {
            lend(config, config_length, |settings| {
                crate::page::open_hosted(doc, trust, settings, asker)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_expression_evaluate(
    id: u64,
    expr: u32,
    app: bool,
    input: *const u8,
    length: usize,
    call: Option<extern "C" fn(u64, u32, u64, usize)>,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        let Some(call) = call else { return REFUSED_ANSWER; };
        lend(input, length, |args| {
            crate::page::expression::evaluate(id, expr, app, args, crate::page::host::Asker::new(id, call))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_answer(request: u64, answer: *const u8, length: usize) -> bool {
    guard(false, || {
        lend(answer, length, |bytes| {
            crate::page::host::answer(request, bytes)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_element(id: u64, instance: u32) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::element(id, instance))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_element_into(
    id: u64,
    instance: u32,
    buffer: *mut u8,
    capacity: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend_written(buffer, capacity, |dst| {
            dst.map_or(REFUSED_ANSWER, |dst| crate::page::element_into(id, instance, dst))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_scene_asset(id: u64, width: usize, height: usize, input: *const u8, count: usize) -> bool {
    guard(false, || count <= 128 << 20 && lend(input, count, |data| {
        data.is_some_and(|data| crate::mac_display::files::deliver(id, width, height, data)
            || crate::mac_display::panels::deliver(id, width, height, data))
    }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_open() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, crate::mac_display::open)
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_open_direct() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::mac_display::open_with_controls(true))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_present(handle: u64, page: u64, scale: f64, context: usize, sink: Option<crate::mac_display::Sink>) -> u32 {
    guard(FAILED, || sink.and_then(|sink| crate::mac_display::present(handle, page, scale, context, sink)).unwrap_or(FAILED))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_bitmap_info(handle: u64, page: u64, element: u32, width: usize, height: usize) -> BitmapInfo {
    guard(BitmapInfo::default(), || fits::bitmap_info(handle, page, element, [width, height]).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_pattern_fit(width: f64, height: f64, w: usize, h: usize, flags: u32) -> fits::PatternFit {
    guard(fits::PatternFit::default(), || fits::pattern_fit(width, height, [w, h], flags).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_path_fit(x: f64, y: f64, width: f64, height: f64, w: f64, h: f64) -> Placement {
    guard(Placement::default(), || fits::path_fit([x, y, width, height], [w, h]))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_raise_in_scrolls(handle: u64, enabled: bool) -> bool {
    guard(false, || crate::mac_display::raise_in_scrolls(handle, enabled).is_some())
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_route(handle: u64, page: u64, index: u32, node: u32, ordinal: u32) -> bool {
    guard(false, || {
        let element = (node != u32::MAX).then_some((node, ordinal));
        crate::mac_display::route(handle, page, index as usize, element).is_some()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_hold(handle: u64, identity: u64, holds: bool) -> u64 {
    guard(0, || crate::mac_display::hold(handle, identity, holds).unwrap_or(0))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_letters(handle: u64, page: u64, node: u32, ordinal: u32) -> u64 {
    guard(0, || crate::mac_display::letters(handle, page, node, ordinal).unwrap_or(0))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_native(id: u64, enabled: bool) -> bool {
    guard(false, || {
        loom_page_scene_passes(id, enabled, false)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_passes(id: u64, enabled: bool, ascii: bool) -> bool {
    guard(false, || {
        crate::page::with_page_snapshot(id, |s| {
            loom_render::scene_pictures::metal::select_passes(s.session, enabled, ascii)
        }).unwrap_or(false)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_frame(id: u64, identity: u64, previous: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| {
        crate::page::with_page_snapshot(id, |s| {
            loom_render::scene_pictures::metal::read(s.session, identity, |draw| {
                Some(if draw.generation() == previous { Vec::new() } else { draw.bytes().to_vec() })
            })
        })?
    }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_resource(id: u64, identity: u64, generation: u64, index: usize, slot: u32) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| {
        crate::page::with_page_snapshot(id, |s| {
            loom_render::scene_pictures::metal::read(s.session, identity, |draw| draw.resource(generation, index, slot))
        })?
    }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_model_pixels(id: u64, w: f32, h: f32, width: usize, height: usize, data: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend(data, length, |payload| crate::bytes(|| {
        crate::page::with_page_snapshot(id, |s| {
            loom_render::scene_pictures::model_pixels(&s, [w, h], [width, height], payload?)
        })?
    })))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_call(id: u64, data: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || lend_short(data, length, |b| crate::page::scene_call(id, b)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_fixed(id: u64, now: f64) -> f64 {
    guard(0., || crate::with_page_snapshot(id, |s| s.session.scene_fixed(now)).flatten().unwrap_or(0.))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_pointer(id: u64, phase: u32, x: f64, y: f64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::scene_pointer(id, phase, x, y))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_scene_clock(id: u64, tick: bool) -> f64 {
    guard(0., || crate::with_page_snapshot(id, |s| {
        if tick && !s.session.has_scene() {
            s.display.drawing()?.take_physics_tick()
        } else {
            s.session.scene_clock(tick)
        }
    }).flatten().unwrap_or(0.))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_audio(id: u64, allowed: u8) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::audio::orders(id, match allowed { 2 => None, n => Some(n == 1) }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_last(handle: u64, page: u64, scroll: u32) -> u64 {
    guard(0, || crate::mac_display::last_layer(handle, page, scroll).unwrap_or(0))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_motion(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::motion(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_slide(
    handle: u64,
    page: u64,
    scroll: u32,
    distance: f64,
    scale: f64,
    context: usize,
    sink: Option<crate::mac_display::Sink>,
) -> bool {
    guard(false, || {
        sink.and_then(|sink| crate::mac_display::slide(handle, page, scroll, distance, scale, context, sink)) == Some(true)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_ca_inside(handle: u64, page: u64, node: u32, ordinal: u32, context: usize, sink: Option<crate::mac_display::Sink>) -> bool {
    guard(false, || sink.and_then(|sink| crate::mac_display::inside(handle, page, node, ordinal, context, sink)).is_some())
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_requirements(
    document: *const u8,
    length: usize,
    trust: u32,
    config: *const u8,
    config_length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(document, length, |doc| {
            lend(config, config_length, |settings| {
                crate::page::requirements(doc, trust, settings)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_vectors(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::vectors(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_accessibility_action(
    id: u64,
    revision: u64,
    row: u32,
    action: u32,
    data: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(data, length, |input| {
            crate::page::interaction::accessibility_action(id, revision, row, action, input)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_observe(id: u64, request: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(request, length, |data| crate::page::observe(id, data))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_accessibility(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::accessibility(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_told(id: u64, sensitive: bool, x: f64, y: f64, width: f64, height: f64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::accessibility_in(id, sensitive, loom_runtime::model::Frame { x, y, width, height }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_speech(id: u64, frame: u32, time: f64, covered: bool) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::speech(id, frame, time, covered))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_announce(id: u64, text: *const u8, length: usize) -> bool {
    guard(false, || {
        lend(text, length, |data| {
            let text = data.and_then(|data| std::str::from_utf8(data).ok());
            text.and_then(|text| crate::page::announce(id, text)).is_some()
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_frame(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::page::frame(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_refresh_environment(
    id: u64,
    config: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(config, length, |data| {
            crate::page::refresh_environment(id, data)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_input(id: u64, commands: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(commands, length, |data| {
            crate::page::interaction::dispatch(id, data)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_point_out(id: u64, commands: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(commands, length, |data| {
            crate::page::interaction::point_out(id, data)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_turn(id: u64, commands: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        if length == 0 {
            return crate::page::step(id, Some(&[]), crate::page::Output::Host);
        }
        lend(commands, length, |data| {
            crate::page::step(id, data, crate::page::Output::Host)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_step(id: u64, commands: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(commands, length, |data| {
            crate::page::step(id, data, crate::page::Output::Display)
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_page_advance(id: u64, commands: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(commands, length, |data| {
            crate::page::step(id, data, crate::page::Output::Advance)
        })
    })
}

#[cfg(target_arch = "x86_64")]
pub fn physics_2d_kernels() -> Kernels {
    if is_x86_feature_detected!("avx2") && is_x86_feature_detected!("fma") {
        unsafe { Kernels::fused() }
    } else {
        Kernels::default()
    }
}

#[cfg(not(target_arch = "x86_64"))]
pub fn physics_2d_kernels() -> Kernels {
    Kernels::default()
}

use crate::physics_2d::plans::{self as body_plans, Collider, Limits as BodyLimits, Outline, Placement as BodyPlacement, Plan, Settings};

#[unsafe(no_mangle)]
extern "C" fn loom_physics_settings(bytes: *const u8, length: usize, limits: BodyLimits) -> Settings {
    guard(Settings::default(), || {
        lend(bytes, length, |raw| raw.and_then(|b| body_plans::settings(b, limits)).unwrap_or_default())
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_plan(bytes: *const u8, length: usize, place: BodyPlacement) -> Plan {
    guard(Plan::default(), || {
        lend(bytes, length, |raw| raw.and_then(|b| body_plans::plan(b, place)).unwrap_or_default())
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_outline(spec: Collider, width: f64, height: f64, scale: f32, circle: bool, corner: f64) -> Outline {
    guard(Outline::default(), || spec.outline([width, height], scale, circle, corner).unwrap_or_default())
}

use crate::physics_2d::budget::{self as budget_2d, Budget, BudgetInput, RunStats, Usage};

#[unsafe(no_mangle)]
extern "C" fn loom_page_physics_budget(page: u64, enabled: bool, limits: Budget, input: BudgetInput) -> bool {
    guard(false, || crate::page::physics_budget(page, enabled.then_some(limits), input).is_some())
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_physics_run(page: u64, game: bool) -> RunStats {
    guard(RunStats::default(), || {
        crate::page::with_page_snapshot(page, |s| s.display.drawing()?.physics_run(game)).flatten().unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_page_physics_usage(page: u64) -> Usage {
    guard(Usage::default(), || {
        crate::page::with_page_snapshot(page, |s| s.display.drawing()?.physics_usage()).flatten().unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_run_open() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, budget_2d::open)
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_run_reset(id: u64) {
    guard((), || { budget_2d::update(id, |r| r.reset()); })
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_run_begin(id: u64, input: BudgetInput, game: bool) -> RunStats {
    guard(budget_2d::stopped(), || budget_2d::update(id, |r| { r.admit(input, game); }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_run_charge(id: u64, limits: Budget, game: bool, actions: u64, seconds: f64, steps: usize, ms: f64) -> RunStats {
    guard(budget_2d::stopped(), || budget_2d::update(id, |r| { r.account(&limits, game, actions, seconds, steps, ms); }))
}

use crate::physics_2d::letters::{self as letters_2d, Placement as LetterPlacement, State as LetterState};

impl Number for [f64; 4] {}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_letters(
    world: u64, place: LetterPlacement, spec: *const u8, length: usize,
    rects: *const [f64; 4], ids: *mut i32, count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        let mut result = REFUSED_ANSWER;
        fill_from_two((spec, length), (rects, count), (ids, count), |bytes, frames, ids| {
            result = letters_2d::begin(world, place, bytes, frames, ids);
            result.state == DONE
        });
        result
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_letter_poses(
    world: u64, id: u64, alpha: f32, clock: f64, poses: *mut [f64; 4], count: usize,
) -> LetterState {
    guard(LetterState::default(), || {
        lend_written(poses, count, |out| letters_2d::step(world, id, alpha, clock, out?)).unwrap_or_default()
    })
}

use crate::physics_2d::movement::{self as motion_2d, Motion as Motion2D, Plan as MotionPlan};
numbers!(Motion2D);

#[unsafe(no_mangle)]
extern "C" fn loom_drive_plan(world: u64, old: Motion2D, request: MotionPlan) -> Motion2D {
    guard(old, || motion_2d::plan(world, old, request).unwrap_or(old))
}

#[unsafe(no_mangle)]
extern "C" fn loom_drive_step(world: u64, entries: *mut Motion2D, count: usize, scale: f32, step: f32, gliding: bool) -> bool {
    guard(false, || {
        lend_written(entries, count, |v| motion_2d::advance(world, v?, scale, step, gliding)).unwrap_or_default()
    })
}

use crate::physics_2d::links::{self as links_2d, Attachment as LinkAttachment, Installed as LinkInstalled};

#[unsafe(no_mangle)]
extern "C" fn loom_link_install(world: u64, place: LinkAttachment, spec: *const u8, count: usize) -> LinkInstalled {
    guard(LinkInstalled::failed(), || {
        lend(spec, count, |data| links_2d::install(world, place, data?)).unwrap_or_else(LinkInstalled::failed)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_link_ids(id: u64, output: *mut i32, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| state(out.and_then(|v| links_2d::ids(id, v))))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_link_solve(world: u64, id: u64, step: f32) -> f32 {
    guard(0., || links_2d::solve(world, id, step).unwrap_or_default())
}

use crate::physics_2d::camera::{
    self as camera_2d, Frame as CameraFrame2D, Motion as CameraMotion2D, Point as CameraPoint2D,
    Profile as CameraProfile2D,
};

#[unsafe(no_mangle)]
extern "C" fn loom_camera2d_open(
    previous: u64,
    spec: *const u8,
    count: usize,
    width: f64,
    height: f64,
    frame: CameraFrame2D,
    seed: u64,
    paused: bool,
) -> CameraProfile2D {
    guard(CameraProfile2D::failed(), || {
        lend(spec, count, |bytes| {
            camera_2d::open(previous, bytes?, [width, height], frame, seed, paused)
        }).unwrap_or_else(CameraProfile2D::failed)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_camera2d_step(id: u64, frame: CameraFrame2D, dt: f32) -> CameraMotion2D {
    guard(CameraMotion2D::default(), || camera_2d::step(id, frame, dt))
}

#[unsafe(no_mangle)]
extern "C" fn loom_camera2d_resize(id: u64, frame: CameraFrame2D, paused: bool) -> CameraMotion2D {
    guard(CameraMotion2D::default(), || camera_2d::resize(id, frame, paused))
}

#[unsafe(no_mangle)]
extern "C" fn loom_camera2d_shake(id: u64, amount: f32) -> CameraMotion2D {
    guard(CameraMotion2D::default(), || camera_2d::shake(id, amount))
}

#[unsafe(no_mangle)]
extern "C" fn loom_camera2d_show(id: u64, frame: CameraFrame2D, alpha: f32, scale: f64) -> CameraPoint2D {
    guard(CameraPoint2D::default(), || camera_2d::show(id, frame, alpha, scale))
}

#[unsafe(no_mangle)]
extern "C" fn loom_camera2d_size(width: f64, height: f64) -> CameraPoint2D {
    guard(CameraPoint2D::default(), || camera_2d::size(width, height))
}

#[unsafe(no_mangle)]
extern "C" fn loom_camera2d_measure(id: u64, x: f64, y: f64, scale: f64) -> CameraPoint2D {
    guard(CameraPoint2D::default(), || camera_2d::measure(id, [x, y], scale))
}

use crate::physics_2d::controller::{
    self, Opened as ControllerOpened, Input as ControllerInput, Record as ControllerRecord, Setup as ControllerSetup,
    State as ControllerState,
};

#[unsafe(no_mangle)]
extern "C" fn loom_controller_open(setup: ControllerSetup, spec: *const u8, count: usize) -> ControllerOpened {
    guard(ControllerOpened::failed(), || {
        lend(spec, count, |args| args.and_then(|b| controller::open(setup, b)).unwrap_or_else(ControllerOpened::failed))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_controller_keys(keys: *const u8, count: usize) -> ControllerInput {
    guard(ControllerInput::default(), || {
        lend(keys, count, |data| data.and_then(controller::keys).unwrap_or_default())
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_controller_step(
    id: u64,
    world: u64,
    dt: f32,
    keys: bool,
    input: ControllerInput,
    held: ControllerInput,
) -> ControllerState {
    guard(ControllerState::default(), || {
        controller::step(id, world, dt, keys, input, held).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_controller_velocity(id: u64, x: f32, y: f32, scale: f32, add: bool) -> ControllerState {
    guard(ControllerState::default(), || {
        controller::velocity(id, x, y, scale, add).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_controller_record(id: u64, x: f32, y: f32, scale: f32) -> ControllerRecord {
    guard(ControllerRecord::default(), || {
        controller::record(id, x, y, scale).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_open() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || physics_2d::open(physics_2d_kernels()))
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_run(
    id: u64,
    commands: *const u32,
    count: usize,
    answer: *mut u32,
    length: usize,
) -> u32 {
    change(
        (commands, count),
        (no_input(), 0),
        (no_input(), 0),
        (answer, length),
        |commands, _, _, answer| physics_2d::run(id, commands, answer),
    )
}

numbers!(LoomPhysicsBody);

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_bodies(
    id: u64,
    commands: *const u32,
    count: usize,
    bodies: *mut LoomPhysicsBody,
    slots: usize,
) -> u32 {
    change(
        (commands, count),
        (no_input(), 0),
        (no_input(), 0),
        (bodies, slots),
        |commands, _, _, bodies| physics_2d::bodies(id, commands, bodies),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_physics_2d_list(id: u64, what: u32) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || physics_2d::list(id, what))
}

pub fn physics_kernels() -> loom_physics_ffi::Kernels {
    #[cfg(target_arch = "x86_64")]
    if is_x86_feature_detected!("avx") && is_x86_feature_detected!("fma") {
        return unsafe { loom_physics_ffi::Kernels::fused() };
    }
    loom_physics_ffi::Kernels::default()
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_limits(trust: u8) -> protocol::SettingsLimits {
    protocol::SettingsLimits::preset(trust)
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_same_limits(a: protocol::SettingsLimits, b: protocol::SettingsLimits) -> bool {
    a == b
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_defaults() -> protocol::Settings {
    protocol::Settings::default()
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_validated(settings: protocol::Settings) -> protocol::Settings {
    settings.validated()
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_snapshot(data: *const u8, length: usize) -> protocol::Snapshot {
    guard(protocol::Snapshot::default(), || {
        lend(data, length, |bytes| {
            bytes.and_then(|b| protocol::describe_snapshot(b).ok()).unwrap_or_default()
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_world_create(input: *const u8, count: usize) -> u64 {
    guard(0, || {
        lend_short(input, count, |input| {
            input.map_or(0, |input| {
                protocol::world_create(input, physics_kernels()).unwrap_or(0)
            })
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_world_destroy(id: u64) -> i32 {
    guard(LOOM_PHYSICS_ERR_PANIC, || protocol::world_destroy(id))
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_world_exec(
    id: u64,
    input: *const u8,
    count: usize,
    output: *mut u8,
    capacity: usize,
    length: *mut usize,
) -> i32 {
    guard(LOOM_PHYSICS_ERR_PANIC, || {
        physics(
            (input, count),
            (output, capacity, length),
            |input, write| {
                protocol::world_exec_decoded(id, protocol::decode_world_batch(input), write)
            },
        )
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_world_update(
    id: u64,
    input: *const u8,
    count: usize,
    snapshot: *mut u8,
    capacity: usize,
) -> usize {
    guard(0, || {
        if overlaps(input, count, snapshot, capacity) {
            return 0;
        }
        lend_short(input, count, |input| {
            let Some(input) = input else { return 0 };
            lend_written(snapshot, capacity, |output| {
                output.map_or(0, |out| protocol::world_update(id, input, out))
            })
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_world_read_out(
    id: u64,
    output: *mut u8,
    capacity: usize,
    length: *mut usize,
) -> i32 {
    guard(LOOM_PHYSICS_ERR_PANIC, || {
        physics((null(), 0), (output, capacity, length), |_, write| {
            protocol::world_read_out(id, write)
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_deformable_create(
    input: *const u8,
    count: usize,
    output: *mut u8,
    capacity: usize,
    length: *mut usize,
) -> u64 {
    guard(0, || {
        send((input, count), (output, capacity, length), |lent| {
            let Some((input, write)) = lent else {
                return 0;
            };
            protocol::decode_deformable_spec(input).map_or(0, |spec| {
                protocol::deformable_create_decoded(spec, |answer| {
                    write(answer);
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_deformable_destroy(id: u64) -> i32 {
    guard(LOOM_PHYSICS_ERR_PANIC, || protocol::deformable_destroy(id))
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_deformable_exec(
    id: u64,
    input: *const u8,
    count: usize,
    output: *mut u8,
    capacity: usize,
    length: *mut usize,
) -> i32 {
    guard(LOOM_PHYSICS_ERR_PANIC, || {
        physics(
            (input, count),
            (output, capacity, length),
            |input, write| {
                protocol::deformable_exec_decoded(
                    id,
                    protocol::decode_deformable_batch(input),
                    write,
                )
            },
        )
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_deformable_read_out(
    id: u64,
    output: *mut u8,
    capacity: usize,
    length: *mut usize,
) -> i32 {
    guard(LOOM_PHYSICS_ERR_PANIC, || {
        physics((null(), 0), (output, capacity, length), |_, write| {
            protocol::deformable_read_out(id, write)
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn loom_physics_stateless_exec(
    input: *const u8,
    count: usize,
    output: *mut u8,
    capacity: usize,
    length: *mut usize,
) -> i32 {
    guard(LOOM_PHYSICS_ERR_PANIC, || {
        physics(
            (input, count),
            (output, capacity, length),
            |input, write| {
                protocol::stateless_exec(input).map_or_else(|code| code, |answer| write(&answer))
            },
        )
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_radial_glyph(kind: u32, diameter: f64, inner: f64, value: f64) -> shapes::LoomRadialShape {
    guard(Default::default(), || shapes::glyph(kind, diameter, inner, value))
}

#[unsafe(no_mangle)]
extern "C" fn loom_radial_flow_path(diameter: f64, x: f64, y: f64, radius: f64, output: *mut f64, length: usize) -> u32 {
    guard(FAILED, || {
        if length != 841 {
            return REFUSED;
        }
        fill(no_input(), 0, output, length, |_, out| shapes::flow_path(diameter, x, y, radius, out))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_blur_frames(width: f64, height: f64, shown: f64, edge: f64, top: bool) -> shapes::LoomBlurFrames {
    guard(Default::default(), || shapes::blur_frames(width, height, shown, edge, top))
}

#[unsafe(no_mangle)]
extern "C" fn loom_blur_stops(output: *mut f64, length: usize) -> u32 {
    guard(FAILED, || {
        if length != 180 {
            return REFUSED;
        }
        fill(no_input(), 0, output, length, |_, out| shapes::blur_stops(out))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_radial_change(
    kind: u32,
    time: f64,
    glyph: f64,
    progress: f64,
    flags: u32,
    model: *mut f64,
    length: usize,
) -> u32 {
    guard(FAILED, || {
        lend_written(model, length, |model| {
            let done =
                model.and_then(|model| radial::change(kind, [time, glyph, progress], flags, model));
            done.map_or(REFUSED, |()| DONE)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_radial_frames(
    kind: u32,
    time: f64,
    model: *const f64,
    count: usize,
    output: *mut f64,
    length: usize,
) -> u32 {
    fill(model, count, output, length, |model, output| {
        radial::frames(kind, time, model, output).is_some()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_draw(
    program: *const f64,
    count: usize,
    images: *const u8,
    image_length: usize,
    mask: *const f32,
    mask_count: usize,
    pixels: *mut u8,
    length: usize,
) -> u32 {
    change(
        (program, count),
        (images, image_length),
        (mask, mask_count),
        (pixels, length),
        pixels::draw,
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_coverage(
    program: *const f64,
    count: usize,
    mask: *const f32,
    mask_count: usize,
    values: *mut f32,
    length: usize,
) -> u32 {
    fill_from_two(
        (program, count),
        (mask, mask_count),
        (values, length),
        pixels::coverage,
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_bounds(
    path: *const f64,
    count: usize,
    bounds: *mut f64,
    length: usize,
) -> u32 {
    fill(path, count, bounds, length, pixels::bounds)
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_box_blur(
    pixels: *mut u8,
    length: usize,
    width: usize,
    height: usize,
    stride: usize,
    kernel: usize,
    passes: usize,
) -> u32 {
    change(
        (no_input(), 0),
        (no_input(), 0),
        (no_input(), 0),
        (pixels, length),
        |_, _, _, pixels| {
            loom_pixels::box_blur(pixels, width, height, stride, kernel, passes);
            true
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_blur(
    pixels: *mut f32,
    length: usize,
    width: usize,
    height: usize,
    look: pixels::LoomPixelBlur,
) -> u32 {
    change(
        (no_input(), 0),
        (no_input(), 0),
        (no_input(), 0),
        (pixels, length),
        |_, _, _, pixels| look.apply(pixels, width, height),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_convolve(
    pixels: *mut f32,
    length: usize,
    width: usize,
    height: usize,
    horizontal: bool,
    kernel: *const f32,
    count: usize,
    extends_edges: bool,
) -> u32 {
    change(
        (kernel, count),
        (no_input(), 0),
        (no_input(), 0),
        (pixels, length),
        |kernel, _, _, pixels| {
            loom_pixels::convolve(pixels, width, height, horizontal, kernel, extends_edges)
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_kernel(
    sigma: f32,
    paired: bool,
    weights: *mut f32,
    length: usize,
) -> usize {
    guard(0, || {
        lend_mut(weights, length, |output| {
            let values = if paired {
                loom_pixels::taps(sigma)
            } else {
                loom_pixels::kernel(sigma)
            };
            let Some(out) = output.and_then(|out| out.get_mut(..values.len())) else {
                return 0;
            };
            out.copy_from_slice(&values);
            values.len()
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_floats(
    bytes: *const u8,
    count: usize,
    width: usize,
    height: usize,
    stride: usize,
    pixels: *mut f32,
    length: usize,
) -> u32 {
    fill(bytes, count, pixels, length, |bytes, pixels| {
        length <= 4096 * 4096 * 4 && loom_pixels::floats_into(bytes, width, height, stride, pixels)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_pixels_bytes(
    pixels: *const f32,
    count: usize,
    bytes: *mut u8,
    length: usize,
) -> u32 {
    fill(pixels, count, bytes, length, loom_pixels::bytes_into)
}

use loom_terrain_particles::tiles::{FULL_INDICES, QUAD_INDICES, STRIP_INDICES};
use scene::terrain::{
    LoomTerrainBrush, LoomTerrainEntry, LoomTerrainGrid, LoomTerrainHeightEdit, LoomTerrainNoise,
    LoomTerrainSource, LoomTerrainStop,
};

numbers!(LoomTerrainEntry LoomTerrainHeightEdit LoomTerrainSource LoomTerrainStop);

#[repr(C)]
struct LoomTerrainSculptResult {
    status: u32,
    edits: usize,
    dirty: usize,
}

#[repr(C)]
struct LoomTerrainEditedPage {
    data: LoomBridgeAnswer,
    edited: bool,
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_height(noise: LoomTerrainNoise, x: f32, z: f32) -> f32 {
    guard(0., || scene::terrain::height(noise, x, z))
}

const TERRAIN_MISS: LoomRigQuaternion = LoomRigQuaternion { x: 0., y: 0., z: 0., w: f32::NAN };

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_contact(
    grid: LoomTerrainGrid,
    heights: *const f32,
    count: usize,
    origin: LoomRigVector,
    direction: LoomRigVector,
    ray: bool,
) -> LoomRigQuaternion {
    guard(TERRAIN_MISS, || {
        lend(heights, count, |samples| {
            samples
                .and_then(|h| scene::terrain::contact(grid, h, origin, ray.then_some(direction)))
                .unwrap_or(TERRAIN_MISS)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_color(
    grid: LoomTerrainGrid,
    stops: *const LoomTerrainStop,
    stop_count: usize,
    heights: *const f32,
    count: usize,
    height: f32,
    up: f32,
) -> u32 {
    guard(0, || {
        lend(stops, stop_count, |colors| {
            lend(heights, count, |samples| {
                colors.zip(samples)
                    .and_then(|(s, h)| scene::terrain::color(grid, s, h, height, up))
                    .unwrap_or_default()
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_make_heights(
    noise: LoomTerrainNoise,
    width: u32,
    depth: u32,
    cell: f32,
    output: *mut f32,
    length: usize,
) -> u32 {
    fill(&0_u8, 0, output, length, |_, output| {
        scene::terrain::make_heights(noise, width, depth, cell, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_sculpt(
    grid: LoomTerrainGrid,
    brush: LoomTerrainBrush,
    samples: *const f32,
    sample_count: usize,
    edits: *mut LoomTerrainHeightEdit,
    edit_count: usize,
    dirty: *mut u32,
    dirty_count: usize,
) -> LoomTerrainSculptResult {
    guard(
        LoomTerrainSculptResult {
            status: FAILED,
            edits: 0,
            dirty: 0,
        },
        || {
            if overlaps(samples, sample_count, dirty, dirty_count)
                || overlaps(edits, edit_count, dirty, dirty_count)
            {
                return LoomTerrainSculptResult {
                    status: REFUSED,
                    edits: 0,
                    dirty: 0,
                };
            }
            let mut counts = None;
            let status = fill(
                samples,
                sample_count,
                edits,
                edit_count,
                |samples, edits| {
                    lend_mut(dirty, dirty_count, |dirty| {
                        counts = dirty.and_then(|dirty| {
                            scene::terrain::sculpt(grid, brush, samples, edits, dirty)
                        });
                        counts.is_some()
                    })
                },
            );
            let (edits, dirty) = counts.unwrap_or_default();
            LoomTerrainSculptResult {
                status,
                edits,
                dirty,
            }
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_smooth_page(
    grid: LoomTerrainGrid,
    stops: *const LoomTerrainStop,
    stop_count: usize,
    indices: *const u32,
    count: usize,
    samples: *const f32,
    sample_count: usize,
    words: *mut u32,
    word_count: usize,
    entries: *mut LoomTerrainEntry,
) -> u32 {
    guard(FAILED, || {
        if overlaps(stops, stop_count, words, word_count)
            || overlaps(stops, stop_count, entries, count)
            || overlaps(indices, count, entries, count)
            || overlaps(samples, sample_count, entries, count)
            || overlaps(words, word_count, entries, count)
        {
            return REFUSED;
        }
        lend(stops, stop_count, |stops| {
            lend_mut(entries, count, |entries| {
                let Some((stops, entries)) = stops.zip(entries) else {
                    return REFUSED;
                };
                fill_from_two(
                    (indices, count),
                    (samples, sample_count),
                    (words, word_count),
                    |indices, samples, words| {
                        scene::terrain::smooth_page(grid, stops, indices, samples, words, entries)
                            .is_some()
                    },
                )
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_edited_page(
    grid: LoomTerrainGrid,
    stops: *const LoomTerrainStop,
    stop_count: usize,
    sources: *const LoomTerrainSource,
    count: usize,
    samples: *const f32,
    sample_count: usize,
    original: *const f32,
    original_count: usize,
    entries: *mut LoomTerrainEntry,
) -> LoomTerrainEditedPage {
    guard(
        LoomTerrainEditedPage {
            data: FAILED_ANSWER,
            edited: false,
        },
        || {
            let mut edited = false;
            let data = crate::bytes(|| {
                if overlaps(stops, stop_count, entries, count)
                    || overlaps(sources, count, entries, count)
                    || overlaps(samples, sample_count, entries, count)
                    || overlaps(original, original_count, entries, count)
                {
                    return None;
                }
                lend(stops, stop_count, |stops| {
                    lend(sources, count, |sources| {
                        lend(samples, sample_count, |samples| {
                            lend(original, original_count, |original| {
                                lend_mut(entries, count, |entries| {
                                    let (bytes, is_edited) = scene::terrain::edited_page(
                                        grid, stops?, sources?, samples?, original?, entries?,
                                    )?;
                                    edited = is_edited;
                                    Some(bytes)
                                })
                            })
                        })
                    })
                })
            });
            LoomTerrainEditedPage { data, edited }
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_mesh_entries(
    grid: LoomTerrainGrid,
    stops: *const LoomTerrainStop,
    stop_count: usize,
    indices: *const u32,
    count: usize,
    samples: *const f32,
    sample_count: usize,
    packed: bool,
    entries: *mut LoomTerrainEntry,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        crate::bytes(|| {
            if overlaps(stops, stop_count, entries, count)
                || overlaps(indices, count, entries, count)
                || overlaps(samples, sample_count, entries, count)
            {
                return None;
            }
            lend(stops, stop_count, |stops| {
                lend(indices, count, |indices| {
                    lend(samples, sample_count, |samples| {
                        lend_mut(entries, count, |entries| {
                            scene::terrain::mesh_entries(
                                grid, stops?, indices?, samples?, packed, entries?,
                            )
                        })
                    })
                })
            })
        })
    })
}

fn terrain_indices<T: Number>(indices: &[T], output: &mut [T]) -> bool {
    if output.len() != indices.len() {
        return false;
    }
    output.copy_from_slice(indices);
    true
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_triangle_indices(output: *mut u32, count: usize) -> u32 {
    fill(
        FULL_INDICES.as_ptr(),
        FULL_INDICES.len(),
        output,
        count,
        terrain_indices,
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_strip_indices(output: *mut u16, count: usize) -> u32 {
    fill(
        STRIP_INDICES.as_ptr(),
        STRIP_INDICES.len(),
        output,
        count,
        terrain_indices,
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_terrain_quad_indices(output: *mut u16, count: usize) -> u32 {
    fill(
        QUAD_INDICES.as_ptr(),
        QUAD_INDICES.len(),
        output,
        count,
        terrain_indices,
    )
}

use scene::primitives::{self as scene_primitives, LoomVoxelModelAnswer, Primitive};

#[unsafe(no_mangle)]
extern "C" fn loom_3d_box() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || scene_primitives::mesh(Primitive::Box))
}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_card() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || scene_primitives::mesh(Primitive::Card))
}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_card_grid(cells: isize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        scene_primitives::mesh(Primitive::CardGrid { cells })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_plane() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || scene_primitives::mesh(Primitive::Plane))
}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_sphere(segments: isize, rings: isize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        scene_primitives::mesh(Primitive::Sphere { segments, rings })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_cylinder(segments: isize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        scene_primitives::mesh(Primitive::Cylinder { segments })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_voxel_mesh(
    sx: usize,
    sy: usize,
    sz: usize,
    scale: f32,
    palette: *const u32,
    palette_count: usize,
    cells: *const u8,
    cell_count: usize,
    shaded: bool,
) -> scene_primitives::LoomVoxelSurface {
    guard(scene_primitives::LoomVoxelSurface::empty(FAILED_ANSWER), || {
        lend(palette, palette_count, |palette| {
            lend(cells, cell_count, |cells| {
                let Some((palette, cells)) = palette.zip(cells) else {
                    return scene_primitives::LoomVoxelSurface::empty(REFUSED_ANSWER);
                };
                scene_primitives::voxel_mesh([sx, sy, sz], scale, palette, cells, shaded)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_voxel_write(
    id: u64,
    vertices: *mut loom_terrain_particles::Vertex,
    vertex_count: usize,
    indices: *mut u32,
    index_count: usize,
) -> bool {
    guard(false, || {
        if overlaps(vertices, vertex_count, indices, index_count) {
            return false;
        }
        let Some(surface) = find::<loom_render::scene_pictures::VoxelQuads>(id) else {
            return false;
        };
        if vertex_count != surface.count() * 4 || index_count != surface.count() * 6 {
            return false;
        }
        lend_written(vertices, vertex_count, |v| {
            lend_written(indices, index_count, |i| {
                v.zip(i).is_some_and(|(v, i)| surface.write(v, i))
            })
        })
    })
}

impl Number for loom_terrain_particles::Vertex {}

#[unsafe(no_mangle)]
extern "C" fn loom_3d_voxels(
    sx: u32,
    sy: u32,
    sz: u32,
    scale: f32,
    palette: *const u32,
    palette_count: usize,
    grid: *const u8,
    grid_count: usize,
) -> LoomVoxelModelAnswer {
    guard(LoomVoxelModelAnswer::empty(FAILED_ANSWER), || {
        lend(palette, palette_count, |palette| {
            lend(grid, grid_count, |grid| {
                let Some((palette, grid)) = palette.zip(grid) else {
                    return LoomVoxelModelAnswer::empty(REFUSED_ANSWER);
                };
                scene_primitives::voxel_model(
                    [sx as usize, sy as usize, sz as usize],
                    scale,
                    palette,
                    grid,
                )
            })
        })
    })
}

use loom_runtime::display::confetti::{
    self as paper, Particle as PaperParticle, Sample as PaperSample,
};
use scene::confetti::{
    self, Batch as ConfettiBatch, Emission, Instance as ConfettiInstance, Seed as ConfettiSeed,
};

numbers!(ConfettiInstance ConfettiSeed PaperSample);
const _: () = assert!(size_of::<PaperParticle>() == 56 && size_of::<PaperSample>() == 36);

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_open() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || confetti::open())
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_limit(trust: u8) -> usize {
    guard(0, || confetti::limit(trust))
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_count(value: f64, burst: bool) -> usize {
    guard(0, || paper::emission_count(Some(value), burst))
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_power(value: f64) -> f32 {
    guard(0., || paper::burst_power(Some(value)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_point(value: f64) -> f32 {
    guard(f32::NAN, || {
        paper::particle_point(Some(value)).unwrap_or(f32::NAN)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_start(
    emission: Emission,
    draws: LoomRigQuaternion,
) -> LoomRigQuaternion {
    guard(LoomRigQuaternion::default(), || emission.point(draws))
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_step(id: u64, dt: f32, x: f32, y: f32, floor: f32) -> ConfettiBatch {
    guard(ConfettiBatch::default(), || {
        confetti::step(id, dt, x, y, floor).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_clear(id: u64) -> ConfettiBatch {
    guard(ConfettiBatch::default(), || {
        confetti::clear(id).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_particle(id: u64, index: usize) -> PaperParticle {
    guard(PaperParticle::default(), || {
        confetti::particle(id, index).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_emit(
    id: u64,
    count: usize,
    limit: usize,
    colors: *const u32,
    color_count: usize,
    emission: Emission,
    seed: u64,
) -> ConfettiBatch {
    guard(ConfettiBatch::default(), || {
        lend(colors, color_count, |palette| {
            palette
                .and_then(|items| confetti::emit(id, count, limit, items, emission, seed))
                .unwrap_or_default()
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_spawn(
    id: u64,
    limit: usize,
    colors: *const u32,
    color_count: usize,
    seeds: *const ConfettiSeed,
    count: usize,
) -> ConfettiBatch {
    guard(ConfettiBatch::default(), || {
        lend(colors, color_count, |palette| {
            lend(seeds, count, |points| {
                palette
                    .zip(points)
                    .and_then(|(items, starts)| confetti::spawn(id, limit, items, starts))
                    .unwrap_or_default()
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_instances(id: u64, output: *mut ConfettiInstance, count: usize) -> u32 {
    fill(no_input(), 0, output, count, |_, out| {
        confetti::instances(id, out).is_some()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_confetti_samples(id: u64, output: *mut PaperSample, count: usize) -> u32 {
    fill(no_input(), 0, output, count, |_, out| {
        confetti::samples(id, out).is_some()
    })
}

use scene::emitter::{self, LoomEmitterInfo, LoomEmitterState};
use loom_render::scene_pictures::EmitterInstance;

use crate::terrain_particles::cloud::{self as particle_cloud, Cloud as ParticleCloud, GlyphList};

#[unsafe(no_mangle)]
extern "C" fn loom_glyph_codes(
    text: *const u8,
    length: usize,
    assigned: *const u32,
    count: usize,
    extended: bool,
    limit: usize,
) -> GlyphList {
    guard(GlyphList::default(), || {
        lend(text, length, |t| {
            lend(assigned, count, |a| {
                t.and_then(|s| particle_cloud::codes(s, a.unwrap_or_default(), extended, limit)).unwrap_or_default()
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_settings(
    input: *const u8,
    length: usize,
    assigned: *const u32,
    count: usize,
    extended: bool,
) -> ParticleCloud {
    guard(ParticleCloud::failed(), || {
        lend(input, length, |v| {
            lend(assigned, count, |a| {
                v.and_then(|b| particle_cloud::settings(b, a.unwrap_or_default(), extended)).unwrap_or_else(ParticleCloud::failed)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_codes(input: *const u8, length: usize) -> particle_cloud::Packed {
    guard(particle_cloud::Packed::default(), || {
        lend(input, length, |codes| {
            particle_cloud::Packed(loom_terrain_particles::particles::pack_glyphs(codes.unwrap_or_default()))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_letters(codes: particle_cloud::Packed, count: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| {
        Some(codes.0.into_iter().flat_map(u32::to_le_bytes).take(count).collect())
    }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_budget(trust: u8) -> usize {
    guard(0, || particle_cloud::budget(trust))
}

use crate::terrain_particles::{character, vehicle};

#[unsafe(no_mangle)]
extern "C" fn loom_vehicle_open(data: *const u8, count: usize, body: i32, extent: f32) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend_short(data, count, |bytes| {
            bytes.map_or(REFUSED_ANSWER, |b| vehicle::create(b, body, extent))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vehicle_wheel(
    id: u64,
    index: usize,
    mount: LoomRigVector,
    base: LoomRigQuaternion,
    radius: f32,
    drive: bool,
    steer: bool,
) {
    guard((), || {
        vehicle::update(id, |car| car.wheel(index, mount.into(), base.into(), radius, drive, steer));
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vehicle_remove_wheel(id: u64, index: usize) {
    guard((), || {
        vehicle::update(id, |car| car.remove_wheel(index));
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vehicle_drive(id: u64, throttle: f32, steer: f32, brake: f32) {
    guard((), || {
        vehicle::update(id, |car| car.drive([throttle, steer, brake]));
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_vehicle_step(world: u64, id: u64, dt: f32) {
    guard((), || vehicle::step(world, id, dt))
}

#[unsafe(no_mangle)]
extern "C" fn loom_vehicle_placement(
    id: u64,
    index: usize,
    p: LoomRigVector,
    q: LoomRigQuaternion,
) -> LoomRigPose {
    guard(LoomRigPose::default(), || vehicle::placement(id, index, p, q))
}

#[unsafe(no_mangle)]
extern "C" fn loom_vehicle_stats(id: u64, velocity: LoomRigVector, rotation: LoomRigQuaternion) -> vehicle::Stats {
    guard(vehicle::Stats::default(), || vehicle::stats(id, velocity, rotation))
}

#[unsafe(no_mangle)]
extern "C" fn loom_character_open(
    bytes: *const u8,
    count: usize,
    half: LoomRigVector,
    offset: LoomRigVector,
    mask: u32,
    extent: f32,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(bytes, count, |input| {
            input.map_or(REFUSED_ANSWER, |s| {
                character::create(s, half, offset, mask, extent)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_character_walk(id: u64, x: f32, z: f32) {
    guard((), || {
        character::update(id, |v| v.walk(x, z));
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_character_jump(id: u64, speed: f32, standard: bool) {
    guard((), || {
        character::update(id, |v| v.jump((!standard).then_some(speed)));
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_character_placed(id: u64) {
    guard((), || {
        character::update(id, |v| v.placed());
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_character_grounded(id: u64) -> bool {
    guard(false, || {
        character::update(id, |v| v.grounded()).unwrap_or(false)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_character_step(world: u64, body: i32, id: u64, dt: f32) {
    guard((), || character::step(world, body, id, dt))
}

use crate::terrain_particles::grass::{self, DustState, Field as GrassField};
use loom_render::scene_pictures::GrassBlade;

numbers!(GrassBlade);
const _: () = assert!(size_of::<GrassBlade>() == 6 * size_of::<f32>());

#[unsafe(no_mangle)]
extern "C" fn loom_grass_budget(trust: u8) -> usize {
    guard(0, || emitter::trust(trust).detail_limits().grass)
}

#[unsafe(no_mangle)]
extern "C" fn loom_grass_field(
    input: *const u8,
    length: usize,
    glyphs: *const u8,
    count: usize,
    budget: usize,
) -> GrassField {
    guard(GrassField::failed(), || {
        lend(input, length, |bytes| {
            lend(glyphs, count, |codes| {
                bytes.zip(codes)
                    .and_then(|(b, g)| grass::field(b, g, budget))
                    .unwrap_or_else(GrassField::failed)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_grass_blades(id: u64, output: *mut GrassBlade, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| {
            if out.is_some_and(|v| grass::blades(id, v)) { DONE } else { REFUSED }
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_dust_open() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, grass::dust)
}

#[unsafe(no_mangle)]
extern "C" fn loom_dust_spawn(id: u64, point: LoomRigVector, color: u32, time: f64) -> DustState {
    guard(DustState::default(), || grass::spawn(id, point, color, time))
}

#[unsafe(no_mangle)]
extern "C" fn loom_dust_cards(id: u64, time: f64, output: *mut GrassBlade, count: usize) -> usize {
    guard(0, || {
        lend_written(output, count, |out| out.map_or(0, |v| grass::cards(id, time, v)))
    })
}

numbers!(EmitterInstance);
const _: () = assert!(size_of::<EmitterInstance>() == 16 * size_of::<f32>());

#[unsafe(no_mangle)]
extern "C" fn loom_emitter_open() -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, emitter::open)
}

#[unsafe(no_mangle)]
extern "C" fn loom_emitter_update(id: u64, input: *const u8, length: usize) -> LoomEmitterInfo {
    guard(LoomEmitterInfo::failed(), || {
        lend(input, length, |bytes| {
            bytes.and_then(|b| emitter::update(id, b)).unwrap_or_else(LoomEmitterInfo::failed)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_emitter_budget(trust: u8) -> usize {
    guard(0, || emitter::budget(trust))
}

#[unsafe(no_mangle)]
extern "C" fn loom_emitter_advance(
    id: u64,
    seconds: f32,
    world: LoomRigMatrix,
    budget: usize,
) -> LoomEmitterState {
    guard(LoomEmitterState::default(), || {
        emitter::advance(id, seconds, world, budget).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_emitter_instances(id: u64, output: *mut EmitterInstance, count: usize) -> u32 {
    guard(FAILED, || {
        if count > emitter::budget(2) {
            return REFUSED;
        }
        lend_written(output, count, |out| {
            if out.is_some_and(|items| emitter::instances(id, items)) { DONE } else { REFUSED }
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_emitter_sample(id: u64, index: usize, velocity: u32) -> LoomRigQuaternion {
    guard(LoomRigQuaternion::default(), || {
        emitter::sample(id, index, velocity != 0).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_cards(
    time: f64,
    view: *const f32,
    view_count: usize,
    systems: *const f32,
    system_values: usize,
    codes: *const u32,
    code_values: usize,
    samples: *const f32,
    sample_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(view, view_count, |view| {
            lend(systems, system_values, |systems| {
                lend(codes, code_values, |codes| {
                    lend(samples, sample_count, |samples| {
                        crate::bytes(|| {
                            scene::particles::card_bytes(time, view?, systems?, codes?, samples?)
                        })
                    })
                })
            })
        })
    })
}

use crate::terrain_particles::terrain::Square as ParticleSquare;

#[unsafe(no_mangle)]
extern "C" fn loom_particle_square(x: f32, z: f32, cell: f32) -> ParticleSquare {
    guard(ParticleSquare::default(), || ParticleSquare::centered(x, z, cell).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_cell(
    grid: ParticleSquare,
    x: f32,
    z: f32,
    extent: f32,
    time: f64,
    last: LoomRigVector,
    previous: f64,
) -> f32 {
    guard(0., || grid.next([x, z], extent, time, last, previous).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_elevation(square: ParticleSquare, samples: *const f32, count: usize, x: f32, z: f32) -> f32 {
    guard(0., || {
        lend(samples, count, |v| v.and_then(|s| scene::terrain::elevation(square, s, x, z)).unwrap_or_default())
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_project(
    square: ParticleSquare,
    grid: LoomTerrainGrid,
    heights: *const f32,
    count: usize,
    world: LoomRigMatrix,
    obstacles: *const f32,
    obstacle_count: usize,
    output: *mut f32,
    length: usize,
) -> u32 {
    fill_from_two(
        (heights, count),
        (obstacles, obstacle_count),
        (output, length),
        |samples, objects, result| scene::terrain::project(square, grid, samples, world, objects, result).is_some(),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_rebuild_grid(
    x: f32,
    z: f32,
    cell: f32,
    obstacles: *const f32,
    obstacle_count: usize,
    samples: *const f32,
    sample_count: usize,
    output: *mut f32,
    length: usize,
) -> u32 {
    fill_from_two(
        (obstacles, obstacle_count),
        (samples, sample_count),
        (output, length),
        |obstacles, samples, output| {
            let grid = loom_terrain_particles::particles::Grid {
                origin: [x, z],
                cell,
            };
            scene::particles::rebuild_grid(grid, obstacles, samples, output)
        },
    )
}

use scene::rules::{
    self, LoomParticleArea, LoomParticleCellRates, LoomParticleFade, LoomParticleKeyframe,
    LoomParticlePoint, LoomParticleRate, LoomParticleRateF32,
};

const _: () = {
    assert!(size_of::<LoomParticleCellRates>() == 3 * size_of::<f64>());
    assert!(size_of::<LoomParticleKeyframe>() == 5 * size_of::<f64>());
    assert!(size_of::<LoomParticleRate>() == 2 * size_of::<f64>());
    assert!(size_of::<LoomParticleRateF32>() == 2 * size_of::<f32>());
};

numbers!(LoomParticleCellRates LoomParticleKeyframe LoomParticleRate LoomParticleRateF32);

#[unsafe(no_mangle)]
extern "C" fn loom_particle_seed(bytes: *const u8, count: usize) -> u64 {
    guard(0, || lend(bytes, count, |data| data.map_or(0, rules::seed)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_area(
    width: f64,
    height: f64,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
) -> LoomParticleArea {
    guard(LoomParticleArea::default(), || {
        rules::area(width, height, x, y, w, h)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_circle(
    x: f64,
    y: f64,
    width: f64,
    angle: f64,
    fraction: f64,
) -> LoomParticlePoint {
    guard(LoomParticlePoint::default(), || {
        rules::circle(x, y, width, angle, fraction)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_radians(degrees: f64) -> f64 {
    guard(0.0, || rules::radians(degrees))
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_duration(value: f64) -> f64 {
    guard(0.0, || rules::duration(value))
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_burst_duration(value: f64, maximum: f64) -> f64 {
    guard(0.0, || rules::burst_duration(value, maximum))
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_clamp_cells(
    input: *const LoomParticleCellRates,
    count: usize,
    max_duration: f64,
    has_max_life: bool,
    max_life: f64,
    output: *mut LoomParticleCellRates,
) -> u32 {
    fill(input, count, output, count, |cells, output| {
        rules::clamp_cells(
            cells,
            max_duration,
            has_max_life.then_some(max_life),
            output,
        )
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_cell_rate_scale(
    input: *const LoomParticleRate,
    count: usize,
    limit: f64,
) -> f64 {
    guard(0.0, || {
        lend(input, count, |rates| {
            rates.map_or(0.0, |rates| rules::cell_rate_scale(rates, limit))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_cell_rate_scale_f32(
    input: *const LoomParticleRateF32,
    count: usize,
    limit: f32,
) -> f32 {
    guard(0.0, || {
        lend(input, count, |rates| {
            rates.map_or(0.0, |rates| rules::cell_rate_scale_f32(rates, limit))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_even_times(output: *mut f64, count: usize) -> u32 {
    guard(FAILED, || {
        lend_mut(output, count, |output| {
            let Some(output) = output else {
                return REFUSED;
            };
            rules::even_times(output);
            DONE
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_normalized_times(
    input: *const f64,
    count: usize,
    output: *mut f64,
) -> u32 {
    fill(input, count, output, count, rules::normalized_times)
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_keyframes(
    input: *const LoomParticleKeyframe,
    count: usize,
    has_times: bool,
    output: *mut LoomParticleKeyframe,
) -> u32 {
    fill(input, count, output, count, |frames, output| {
        rules::keyframes(has_times, frames, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_particle_fade(
    input: *const LoomParticleKeyframe,
    count: usize,
    lifetime: f64,
) -> LoomParticleFade {
    guard(LoomParticleFade::default(), || {
        lend(input, count, |frames| {
            frames.map_or_else(LoomParticleFade::default, |frames| {
                rules::fade(frames, lifetime)
            })
        })
    })
}

use crate::pose::{
    self, LoomJointKey, LoomJointTrack, LoomPoseBounds, LoomPoseJoint,
    LoomPoseSample,
};
use loom_terrain_particles::rig_math::Mat4;

numbers!(LoomJointTrack LoomJointKey LoomPoseBounds LoomPoseJoint LoomPoseSample Mat4 [u8; 4]);

use crate::pose::playback::{self, Status as PlaybackStatus, Track as AnimationTrack};
numbers!(AnimationTrack);

#[unsafe(no_mangle)]
extern "C" fn loom_playback_open(durations: *const f32, count: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(durations, count, |values| {
            values.map_or(REFUSED_ANSWER, playback::open)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_play(
    id: u64,
    clip: usize,
    looped: bool,
    blend: f32,
    speed: f32,
    start: f32,
) -> bool {
    guard(false, || {
        playback::play(id, clip, looped, blend, speed, start)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_stop(id: u64) {
    guard((), || playback::stop(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_speed(id: u64, value: f32) {
    guard((), || playback::speed(id, value))
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_time(id: u64, value: f32) {
    guard((), || playback::time(id, value))
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_walk(id: u64, clip: i32, weight: f32) {
    guard((), || playback::walk(id, clip, weight))
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_layers(id: u64, layers: *const AnimationTrack, count: usize) {
    guard((), || {
        lend(layers, count, |values| {
            if let Some(values) = values {
                playback::layers(id, values)
            }
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_layer(id: u64, index: usize) -> AnimationTrack {
    guard(AnimationTrack::default(), || playback::layer(id, index))
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_events(
    id: u64,
    times: *const f32,
    count: usize,
    base: usize,
    extra: usize,
) {
    guard((), || {
        lend(times, count, |values| {
            if let Some(values) = values {
                playback::events(id, values, base, extra)
            }
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_markers(id: u64, indices: *mut u32, count: usize) -> u32 {
    fill(no_input(), 0, indices, count, |_, out| {
        playback::markers(id, out)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_playback_advance(
    id: u64,
    dt: f32,
    pending: usize,
    samples: *mut LoomPoseSample,
    count: usize,
) -> PlaybackStatus {
    guard(PlaybackStatus::default(), || {
        let mut result = PlaybackStatus::default();
        let state = fill(no_input(), 0, samples, count, |_, out| {
            if let Some(status) = playback::advance(id, dt, pending, out) {
                result = status;
                true
            } else {
                false
            }
        });
        if state == DONE {
            result
        } else {
            PlaybackStatus::default()
        }
    })
}

numbers!(LoomRigVector);

use pose::mesh::{self, Info as MeshInfo, Order as MeshOrder, Summary as MeshSummary};

numbers!(MeshOrder);

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_begin(joints: *const LoomPoseJoint, count: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(joints, count, |joints| joints.map_or(REFUSED_ANSWER, mesh::begin))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_finish(id: u64, clips: *const u64, durations: *const f32, count: usize) -> MeshSummary {
    guard(MeshSummary::failed(), || {
        lend(clips, count, |clips| {
            lend(durations, count, |durations| mesh::finish(id, clips?, durations?))
        }).unwrap_or_else(MeshSummary::failed)
    })
}

macro_rules! mesh_attributes {
    ([$($names:ident),*], $next:ident, $count:ident, $($other:tt)*) => {
        lend($next, $count, |$next| mesh_attributes!([$($names,)* $next], $($other)*))
    };
    ([$($names:ident),*], $id:ident, $morph:ident) => {
        mesh::prepare($id, $morph, mesh::Attributes { $($names: $names?),* })
    };
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_prepare(
    id: u64,
    morph: u64,
    positions: *const f32,
    positions_count: usize,
    normals: *const f32,
    normals_count: usize,
    indices: *const u32,
    indices_count: usize,
    uv: *const f32,
    uv_count: usize,
    colors: *const u8,
    colors_count: usize,
    cards: *const f32,
    cards_count: usize,
    weights: *const f32,
    weights_count: usize,
    joints: *const u16,
    joints_count: usize,
    tracks: *const f32,
    tracks_count: usize,
) -> MeshInfo {
    guard(MeshInfo::failed(), || {
        mesh_attributes!([],
            positions, positions_count,
            normals, normals_count,
            indices, indices_count,
            uv, uv_count,
            colors, colors_count,
            cards, cards_count,
            weights, weights_count,
            joints, joints_count,
            tracks, tracks_count,
            id, morph
        ).unwrap_or_else(MeshInfo::failed)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_order(id: u64, output: *mut MeshOrder, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| state(out.and_then(|v| mesh::order(id, v))))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_global(id: u64, output: *mut Mat4, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| state(out.and_then(|v| mesh::global(id, v))))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_vertices(id: u64, output: *mut LoomModelVertex3D, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| state(out.and_then(|v| mesh::vertices(id, v))))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_indices(id: u64, output: *mut u32, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| state(out.and_then(|v| mesh::indices(id, v))))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_offsets(id: u64, output: *mut u32, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| state(out.and_then(|v| mesh::offsets(id, v))))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_mesh_bounds(id: u64, output: *mut LoomRigVector, count: usize) -> u32 {
    guard(FAILED, || {
        lend_written(output, count, |out| state(out.and_then(|v| mesh::bounds(id, v))))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_robot(binary: bool) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| Some(loom_gltf::robot(binary))))
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_demo(rig: bool) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| Some(loom_render::scene_pictures::demo_model(rig))))
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_clip(
    tracks: *const LoomJointTrack,
    count: usize,
    values: *const f32,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(tracks, count, |tracks| {
            lend(values.cast::<[u8; 4]>(), length, |values| {
                match (tracks, values) {
                    (Some(tracks), Some(values)) => pose::clip(tracks, values),
                    _ => REFUSED_ANSWER,
                }
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_keys(
    clip: u64,
    joint: u32,
    output: *mut LoomJointKey,
    count: usize,
) -> u32 {
    fill(no_input(), 0, output, count, |_, out| {
        pose::keys(clip, joint, out)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_evaluate(
    id: u64,
    samples: *const LoomPoseSample,
    count: usize,
    snapshot: *const LoomRigPose,
    saved: usize,
    output: *mut LoomRigPose,
    length: usize,
) -> u32 {
    change(
        (samples, count),
        (snapshot, saved),
        (no_input(), 0),
        (output, length),
        |samples, snapshot, _, out| pose::evaluate(id, samples, snapshot, out, None),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_frame(
    id: u64,
    samples: *const LoomPoseSample,
    count: usize,
    snapshot: *const LoomRigPose,
    saved: usize,
    output: *mut LoomRigPose,
    globals: *mut Mat4,
    skins: *mut Mat4,
    length: usize,
) -> u32 {
    guard(FAILED, || {
        if [globals, skins].iter().any(|&matrices| {
            overlaps(samples, count, matrices, length)
                || overlaps(snapshot, saved, matrices, length)
                || overlaps(output, length, matrices, length)
        }) || overlaps(globals, length, skins, length)
        {
            return REFUSED;
        }
        change(
            (samples, count),
            (snapshot, saved),
            (no_input(), 0),
            (output, length),
            |samples, snapshot, _, out| {
                lend_written(globals, length, |globals| {
                    lend_written(skins, length, |skins| {
                        let matrices = globals.zip(skins);
                        matrices.is_some() && pose::evaluate(id, samples, snapshot, out, matrices)
                    })
                })
            },
        )
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_compose(
    id: u64,
    local: *const LoomRigPose,
    globals: *mut Mat4,
    length: usize,
) -> u32 {
    change(
        (local, length),
        (no_input(), 0),
        (no_input(), 0),
        (globals, length),
        |local, _, _, globals| pose::compose(id, local, globals),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_skin(
    id: u64,
    globals: *const Mat4,
    skins: *mut Mat4,
    length: usize,
) -> u32 {
    change(
        (globals, length),
        (no_input(), 0),
        (no_input(), 0),
        (skins, length),
        |globals, _, _, skins| pose::skin(id, globals, skins),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_pose_bounds(
    id: u64,
    skins: *const Mat4,
    count: usize,
    hidden: *const u8,
    submeshes: usize,
    output: *mut LoomPoseBounds,
) -> u32 {
    fill_from_two(
        (skins, count),
        (hidden, submeshes),
        (output, 1),
        |skins, hidden, out| {
            pose::bounds(id, skins, hidden)
                .map(|bounds| out[0] = bounds)
                .is_some()
        },
    )
}

use scene::rig::{
    self as rig_3d, LoomRigBinding, LoomRigChain, LoomRigFrame, LoomRigHit, LoomRigJoint,
    LoomRigLocomotion, LoomRigMatrix, LoomRigMotion, LoomRigOptionalFloat, LoomRigPlayback,
    LoomRigPose, LoomRigQuaternion, LoomRigQueries, LoomRigResult, LoomRigSpring,
    LoomRigSpringBinding, LoomRigSpringInput, LoomRigVector,
};

numbers!(LoomRigChain LoomRigHit LoomRigJoint LoomRigMatrix LoomRigPose LoomRigSpring);
numbers!(LoomRigSpringBinding LoomRigSpringInput);

const _: () = {
    assert!(size_of::<LoomRigHit>() == 5 * size_of::<u32>());
    assert!(size_of::<LoomRigJoint>() == 11 * size_of::<u32>());
    assert!(size_of::<LoomRigPose>() == 10 * size_of::<u32>());
    assert!(size_of::<LoomRigMatrix>() == 16 * size_of::<u32>());
    assert!(size_of::<LoomRigChain>() == (4 + 11 * 6) * size_of::<u32>());
    assert!(size_of::<LoomRigSpring>() == 9 * size_of::<u32>());
    assert!(size_of::<LoomRigSpringBinding>() == (3 + 11 * 5) * size_of::<u32>());
    assert!(size_of::<LoomRigSpringInput>() == 10 * size_of::<u32>());
};

#[unsafe(no_mangle)]
extern "C" fn loom_rig_make(
    binding: LoomRigBinding,
    joints: *const LoomRigJoint,
    joint_count: usize,
    indices: *const u32,
    index_count: usize,
    springs: *const LoomRigSpringInput,
    spring_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(joints, joint_count, |joints| {
            lend(indices, index_count, |indices| {
                lend(springs, spring_count, |springs| {
                    match (joints, indices, springs) {
                        (Some(joints), Some(indices), Some(springs)) => {
                            rig_3d::make(binding, joints, indices, springs)
                        }
                        _ => REFUSED_ANSWER,
                    }
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_rebind(
    id: u64,
    binding: LoomRigBinding,
    joints: *const LoomRigJoint,
    joint_count: usize,
    indices: *const u32,
    index_count: usize,
    springs: *const LoomRigSpringInput,
    spring_count: usize,
) -> u32 {
    guard(FAILED, || {
        lend(joints, joint_count, |joints| {
            lend(indices, index_count, |indices| {
                lend(springs, spring_count, |springs| {
                    match (joints, indices, springs) {
                        (Some(joints), Some(indices), Some(springs))
                            if rig_3d::rebind(id, binding, joints, indices, springs) =>
                        {
                            DONE
                        }
                        _ => REFUSED,
                    }
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_update_springs(id: u64, springs: *const LoomRigSpring, count: usize) -> u32 {
    guard(FAILED, || {
        lend(springs, count, |springs| {
            if springs.is_some_and(|springs| rig_3d::update_springs(id, springs)) {
                DONE
            } else {
                REFUSED
            }
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_spring_bindings(
    id: u64,
    output: *mut LoomRigSpringBinding,
    count: usize,
) -> u32 {
    fill(
        NonNull::<u8>::dangling().as_ptr(),
        0,
        output,
        count,
        |_, output| rig_3d::spring_bindings(id, output),
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_step_locomotion(id: u64, frame: LoomRigLocomotion) -> LoomRigMotion {
    guard(
        LoomRigMotion {
            state: FAILED,
            ..LoomRigMotion::default()
        },
        || {
            rig_3d::step_locomotion(id, frame).unwrap_or(LoomRigMotion {
                state: REFUSED,
                ..LoomRigMotion::default()
            })
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_release_locomotion(id: u64, speed: LoomRigOptionalFloat) -> LoomRigPlayback {
    guard(LoomRigPlayback::default(), || {
        rig_3d::release_locomotion(id, speed)
    })
}

#[repr(C)]
struct ShaderColor(f32, f32, f32, f32);

type Sample = extern "C" fn(u64, u32, f32, f32, bool, f32) -> ShaderColor;

fn sampler(
    sample: Option<Sample>,
    context: u64,
) -> impl FnMut(loom_shader_program::Image, [f32; 2], loom_shader_program::Detail) -> [f32; 4] {
    move |image, uv, detail| {
        let Some(sample) = sample else {
            return [0.; 4];
        };
        let level = match detail {
            loom_shader_program::Detail::Level(level) => Some(level),
            loom_shader_program::Detail::Step { .. } => None,
        };
        let ShaderColor(r, g, b, a) = sample(
            context,
            image as u32,
            uv[0],
            uv[1],
            level.is_some(),
            level.unwrap_or_default(),
        );
        [r, g, b, a]
    }
}

use crate::shader::{LoomGlyphCell, LoomGlyphGrid, LoomGlyphMeasure};

numbers!(LoomGlyphMeasure LoomGlyphCell);

#[unsafe(no_mangle)]
pub(super) extern "C" fn loom_shader_glyph_plan(
    input: *const LoomGlyphMeasure,
    count: usize,
    outlines: bool,
    scale: f64,
    output: *mut LoomGlyphCell,
    capacity: usize,
) -> LoomGlyphGrid {
    guard(LoomGlyphGrid::default(), || {
        if count > 256 || capacity != count {
            return LoomGlyphGrid::default();
        }
        let mut grid = None;
        fill(input, count, output, capacity, |input, output| {
            grid = shader::glyph_plan(input, outlines, scale, output);
            grid.is_some()
        });
        grid.unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_program(words: *const u64, count: usize, mode: u8) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(words, count, |data| shader::program(data, mode))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_fields(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || shader::fields(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_work(id: u64) -> f64 {
    guard(f64::INFINITY, || shader::work(id).unwrap_or(f64::INFINITY))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_metal(id: u64, name: *const u8, count: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(name, count, |name| match name {
            Some(name) => shader::source(id, Some(name)),
            None => crate::bytes(|| None),
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_wgsl(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || shader::source(id, None))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_words(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || shader::words(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_machine(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || shader::machine(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_info(id: u64, out: *mut u64, length: usize) -> u32 {
    guard(FAILED, || {
        if length != 3 {
            return REFUSED;
        }
        fill(
            NonNull::<u8>::dangling().as_ptr(),
            0,
            out,
            length,
            |_, out| shader::info(id, out),
        )
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_run(
    id: u64,
    changes: u64,
    slots: *const f32,
    count: usize,
    mode: u32,
    out: *mut f32,
    length: usize,
    sample: Option<Sample>,
    context: u64,
) -> u32 {
    guard(FAILED, || {
        if length != 16 {
            return REFUSED;
        }
        fill(slots, count, out, length, |slots, out| {
            shader::run(id, changes, slots, mode, out, &mut sampler(sample, context))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_draw(
    id: u64,
    changes: u64,
    slots: *const f32,
    count: usize,
    width: usize,
    out: *mut f32,
    length: usize,
    budget: f64,
    sample: Option<Sample>,
    context: u64,
) -> u32 {
    guard(FAILED, || {
        if length > 4 * shader::MAX_PIXELS {
            return REFUSED;
        }
        fill(slots, count, out, length, |slots, out| {
            shader::draw(
                id,
                changes,
                slots,
                width,
                out,
                budget,
                &mut sampler(sample, context),
            )
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_layer(width: usize, height: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || shader::layer(width, height))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_allocated(id: u64) -> usize {
    guard(0, || shader::allocated(id).unwrap_or_default())
}

#[derive(Default)]
#[repr(C)]
struct ShaderTile {
    start: usize,
    width: usize,
    count: usize,
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_tiles(id: u64, index: usize, out: *mut f32, floats: usize) -> ShaderTile {
    guard(ShaderTile::default(), || {
        lend_written(out, floats, |out| {
            out.and_then(|out| shader::tile(id, index, out))
                .map(|(start, width, count)| ShaderTile {
                    start,
                    width,
                    count,
                })
                .unwrap_or_default()
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_coverage(
    width: usize,
    height: usize,
    x: f32,
    y: f32,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || shader::coverage(width, height, [x, y]))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_add(
    id: u64,
    placer: u64,
    count: usize,
    time: f32,
    args: *const f32,
    length: usize,
) -> bool {
    guard(false, || {
        length == 32
            && lend(args, length, |args| {
                args.is_some_and(|args| shader::add(id, placer, count, time, args))
            })
    })
}

fn edit<I: Number, O: Number>(
    input: *const I,
    count: usize,
    output: *mut O,
    length: usize,
    work: impl FnOnce(&[I], &mut [O]) -> bool,
) -> u32 {
    edit_from_two(
        (input, count),
        (no_input(), 0),
        (output, length),
        |input, _, out| work(input, out),
    )
}

fn edit_from_two<I: Number, J: Number, O: Number>(
    first: (*const I, usize),
    second: (*const J, usize),
    output: (*mut O, usize),
    work: impl FnOnce(&[I], &[J], &mut [O]) -> bool,
) -> u32 {
    if output.1 == 0 {
        return REFUSED;
    }
    change(first, second, (no_input(), 0), output, |a, b, _, out| {
        work(a, b, out)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_sprites(
    fragment: u64,
    placer: u64,
    count: usize,
    width: usize,
    height: usize,
    x: f32,
    y: f32,
    time: f32,
    args: *const f32,
    length: usize,
    layer: u64,
    out: *mut f32,
    floats: usize,
    sample: Option<Sample>,
    context: u64,
) -> u32 {
    guard(FAILED, || {
        let job = shader::Sprites {
            fragment,
            placer,
            count,
            width,
            height,
            size: [x, y],
            time,
        };
        if length > 32 || !length.is_multiple_of(4) {
            return REFUSED;
        }
        let mut sample = sampler(sample, context);
        if layer != 0 {
            let drawn = out.is_null()
                && floats == 0
                && lend(args, length, |a| {
                    a.is_some_and(|a| job.layer(a, layer, &mut sample))
                });
            return if drawn { DONE } else { REFUSED };
        }
        if floats > 4 * shader::MAX_PIXELS
            || width.checked_mul(height).and_then(|n| n.checked_mul(4)) != Some(floats)
        {
            return REFUSED;
        }
        edit(args, length, out, floats, |args, out| {
            job.draw(
                args,
                loom_shader_program::Target::Dense(out.as_chunks_mut::<4>().0),
                &mut sample,
            )
        })
    })
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct LoomShaderWork {
    count: usize,
    boxes: f64,
    covered: f64,
}

#[unsafe(no_mangle)]
extern "C" fn loom_shader_records(
    id: u64,
    x: f32,
    y: f32,
    width: usize,
    params: *const f32,
    count: usize,
    packed: *const f32,
    length: usize,
    texture: *const u8,
    bytes: usize,
    columns: usize,
    linear: bool,
    allow_nonfinite_args: bool,
    out: *mut f32,
    floats: usize,
    sample: Option<Sample>,
    context: u64,
) -> u32 {
    guard(FAILED, || {
        if bytes > (4 << 20) || count > 33 || length > 20 * 16384 || floats > 4 * shader::MAX_PIXELS {
            return REFUSED;
        }
        change(
            (params, count),
            (packed, length),
            (if bytes == 0 { no_input() } else { texture }, bytes),
            (out, floats),
            |params, packed, pixels, out| {
                shader::records(
                    id,
                    [x, y],
                    width,
                    params,
                    packed,
                    shader::Atlas { pixels, width: columns, linear, allow_nonfinite_args },
                    out,
                    &mut sampler(sample, context),
                )
            },
        )
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_prepare(
    id: u64,
    frame: LoomRigFrame,
    animated: *const LoomRigPose,
    count: usize,
) -> LoomRigQueries {
    guard(
        LoomRigQueries {
            state: FAILED,
            ..LoomRigQueries::default()
        },
        || {
            lend(animated, count, |animated| {
                animated
                    .and_then(|animated| rig_3d::prepare(id, frame, animated))
                    .unwrap_or(LoomRigQueries {
                        state: REFUSED,
                        ..LoomRigQueries::default()
                    })
            })
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_finish(
    id: u64,
    hits: *const LoomRigHit,
    hit_count: usize,
    output: *mut LoomRigPose,
    count: usize,
) -> LoomRigResult {
    guard(
        LoomRigResult {
            state: FAILED,
            ..LoomRigResult::default()
        },
        || {
            let mut result = LoomRigResult::default();
            result.state = fill(hits, hit_count, output, count, |hits, output| {
                if let Some(pose) = rig_3d::finish(id, hits, output) {
                    result = pose;
                    true
                } else {
                    false
                }
            });
            result
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_apply(
    id: u64,
    frame: LoomRigFrame,
    animated: *const LoomRigPose,
    animated_count: usize,
    output: *mut LoomRigPose,
    count: usize,
) -> LoomRigResult {
    guard(
        LoomRigResult {
            state: FAILED,
            ..LoomRigResult::default()
        },
        || {
            let mut result = LoomRigResult::default();
            result.state = fill(
                animated,
                animated_count,
                output,
                count,
                |animated, output| {
                    if let Some(pose) = rig_3d::apply(id, frame, animated, output) {
                        result = pose;
                        true
                    } else {
                        false
                    }
                },
            );
            result
        },
    )
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_globals(id: u64, output: *mut LoomRigMatrix, count: usize) -> u32 {
    fill(no_input(), 0, output, count, |_, output| {
        rig_3d::globals(id, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_chains(id: u64, output: *mut LoomRigChain, count: usize) -> u32 {
    fill(no_input(), 0, output, count, |_, output| {
        rig_3d::chains(id, output)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_rig_from_to(from: LoomRigVector, to: LoomRigVector) -> LoomRigQuaternion {
    guard(
        LoomRigQuaternion {
            w: 1.0,
            ..LoomRigQuaternion::default()
        },
        || rig_3d::from_to(from, to),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{bytes, keep};
    use std::{
        panic::panic_any,
        ptr::{null_mut, without_provenance},
    };

    #[test]
    fn scroll_offsets_and_end_anchors() {
        assert_eq!(loom_scroll_offset(-10., 200., 100.), 0.);
        assert_eq!(loom_scroll_offset(150., 200., 100.), 100.);
        assert_eq!(loom_scroll_offset(10., 50., 100.), 0.);
        let anchor = |name: &str| loom_scroll_anchor(name.as_ptr(), name.len());
        for name in ["bottom", "trailing", "end"] {
            assert_eq!(anchor(name), 3, "{name}");
        }
        assert_ne!(anchor("leading"), 3);
    }

    #[test]
    fn a_finished_scroll_flight_has_no_time_left() {
        assert_eq!(loom_scroll_left(10., 12.), 0.);
    }

    #[test]
    fn a_pager_keeps_the_leading_offset_in_a_right_to_left_strip() {
        let cell = ControlRect { x: 150., y: 0., width: 40., height: 20. };
        let view = ControlRect { x: 0., y: 0., width: 100., height: 50. };
        let content = ControlRect { x: 20., ..view };
        let leading = loom_scroll_anchor(b"leading".as_ptr(), 7);
        let target = |pager| loom_scroll_target(cell, view, content, 0., 0., true, true, pager, leading, 8.);
        assert_eq!(target(false), 102.);
        assert_eq!(target(true), 178.);
    }

    #[test]
    fn span_plan_rejects_aliasing_short_buffers_and_invalid_lengths() {
        let mark = SpanFields { start: 1, length: 1, slots: [1, 2, 3, 4, 5, 6] };
        let mut output = [mark; 4];
        let ptr = output.as_mut_ptr();
        assert_eq!(loom_span_plan(3, ptr, 1, ptr, 3), 0);
        assert_eq!(loom_span_plan(3, &mark, 1, ptr, 2), 0);
        assert_eq!(loom_span_plan(3, &mark, usize::MAX, ptr, 3), 0);
        assert_eq!(loom_span_plan(3, &mark, 1, ptr, usize::MAX), 0);
        assert_eq!(loom_span_plan(3, &mark, 1, null_mut(), 3), 0);
        assert_eq!(loom_span_plan(3, null(), 1, ptr, 3), 0);
        assert_eq!(loom_span_plan(3, &mark, 0, ptr, 1), 1);
        assert_eq!(output[0], SpanFields { length: 3, ..Default::default() });
        assert_eq!(loom_span_plan(3, &mark, 1, ptr, 3), 3);
        assert_eq!(output[1], mark);
        assert_eq!(output[3], mark);
    }

    #[test]
    fn tab_reorder_keeps_the_selection_if_either_endpoint_is_gone() {
        for (source, destination, moved) in [(0, 2, 0), (3, 1, 2)] {
            assert_eq!(loom_tab_reordered_index(1, source, destination, 4), moved);
            assert_eq!(loom_tab_reordered_index(1, source, destination, 2), 1);
        }
        assert_eq!(loom_tab_reordered_index(0, 0, 2, 0), 0);
        assert_eq!(loom_tab_reordered_index(1, -1, 2, 4), 1);
        assert_eq!(loom_tab_reordered_index(1, 3, -1, 4), 1);
        assert_eq!(loom_tab_reordered_index(-1, 0, 2, 4), -1);
    }

    #[test]
    fn reel_calls_leave_refused_buffers_untouched() {
        let mut output = [17u64, 42];
        let numbers = output.as_mut_ptr();
        let bytes = numbers.cast::<u8>().wrapping_add(3);
        assert_eq!(loom_reel_show(1, bytes, 8, 4, 4, true, false, numbers, 2).count, 0);
        assert_eq!(output, [17, 42]);
        assert!(!loom_reel_delivered(1, 4, bytes, 8, numbers, 2));
        assert_eq!(output, [17, 42]);
    }

    #[test]
    fn page_navigation_matches_the_swift_recording() {
        nav::replay::compare(loom_nav_back, loom_nav_swipe);
    }

    #[test]
    fn editing_an_initialized_buffer_keeps_the_background_and_checks_both_ranges() {
        let mut out = [4u32, 9];
        let at = out.as_mut_ptr();
        let blend = |a: &[u32], b: &mut [u32]| {
            b[0] += a[0];
            true
        };
        let src = [2u32];
        assert_eq!(edit(at, 1, at, 2, blend), REFUSED);
        assert_eq!(edit(null(), 1, at, 2, blend), REFUSED);
        assert_eq!(edit(src.as_ptr(), 1, null_mut(), 2, blend), REFUSED);
        assert_eq!(
            edit(src.as_ptr(), 1, at.wrapping_byte_add(1), 1, blend),
            REFUSED
        );
        assert_eq!(edit(src.as_ptr(), 1, at, usize::MAX, blend), REFUSED);
        assert_eq!(edit(src.as_ptr(), 1, at, 2, |_, _| panic!("test")), FAILED);
        assert_eq!(edit(src.as_ptr(), 1, at, 2, blend), DONE);
        assert_eq!(out, [6, 9]);
    }

    #[test]
    fn shader_handles_are_typed_and_a_frame_is_bounded_before_execution() {
        const L: u64 = 1 << 32;
        let words = [
            3,
            L,
            L,
            L + 1,
            2 * L + 5,
            0,
            L,
            48,
            L + 1,
            L + 2,
            3,
            L + 3,
            13,
            48,
            L + 2,
            0,
            1,
        ];
        assert_eq!(loom_shader_program(null(), 1, 0).state, REFUSED);
        for n in 0..words.len() {
            assert_eq!(loom_shader_program(words.as_ptr(), n, 0).state, REFUSED);
        }
        let p = loom_shader_program(words.as_ptr(), words.len(), 0);
        assert_eq!((p.state, p.length), (DONE, 0));
        assert!(loom_shader_work(p.id).is_finite());
        let text = loom_shader_metal(p.id, b"s".as_ptr(), 1);
        assert!(
            find::<Vec<u8>>(text.id)
                .unwrap()
                .starts_with(b"LOOM_FILL(s)")
        );
        assert!(free(text.id));
        assert_eq!(loom_shader_metal(p.id, null(), 1).state, REFUSED);
        let m = loom_shader_machine(p.id);
        assert_eq!(m.state, DONE);
        assert_eq!(loom_shader_wgsl(m.id).state, REFUSED);
        assert!(free(p.id));
        assert_eq!(loom_shader_machine(p.id).state, REFUSED);
        let slots = [0.; 468];
        let mut pixels = [0.; 44];
        let mut draw = |width, budget| {
            loom_shader_draw(
                m.id,
                0,
                slots.as_ptr(),
                slots.len(),
                width,
                pixels.as_mut_ptr(),
                pixels.len(),
                budget,
                None,
                0,
            )
        };
        assert_eq!(draw(0, 1000.), REFUSED);
        assert_eq!(draw(11, f64::INFINITY), REFUSED);
        assert_eq!(draw(11, f64::NAN), REFUSED);
        assert_eq!(draw(11, 0.), REFUSED);
        assert_eq!(draw(11, 1000.), DONE);
        assert_eq!(pixels, [1.; 44]);
        assert!(free(m.id));
        assert!(!free(m.id));
    }

    fn state(text: *const u16, length: usize) -> u32 {
        let answer = loom_spelling_words(text, length);
        assert_eq!(loom_bridge_free(answer.id), answer.state == DONE);
        answer.state
    }

    #[test]
    fn a_null_pointer_and_a_length_that_is_too_large_are_refused() {
        let text = [0x61, 0x62];
        for length in [0, 1, usize::MAX] {
            assert_eq!(state(null(), length), REFUSED);
        }
        for length in [isize::MAX as usize / 2 + 1, isize::MAX as usize, usize::MAX] {
            assert_eq!(state(text.as_ptr(), length), REFUSED);
        }
        assert_eq!(state(text.as_ptr(), 2), DONE);
    }

    #[test]
    fn a_pointer_between_two_elements_is_refused() {
        let (text, numbers) = ([0x61, 0x62], [1.0, 2.0]);
        assert_eq!(state(text.as_ptr().wrapping_byte_add(1), 1), REFUSED);
        for shift in 0..=8 {
            let number = numbers.as_ptr().wrapping_byte_add(shift);
            let first = lend::<f64, _>(number, 1, |numbers| numbers.map(|numbers| numbers[0]));
            assert_eq!(first.is_some(), shift % 8 == 0);
        }
    }

    #[test]
    fn copied_hashes_keep_their_own_partial_block() {
        let mut state = LoomWireSHA256State::new();
        assert_eq!(loom_wire_sha256_update(&mut state, b"ab".as_ptr(), 2), DONE);
        let mut copy = state;
        assert_eq!(loom_wire_sha256_update(&mut state, b"c".as_ptr(), 1), DONE);
        assert_eq!(loom_wire_sha256_update(&mut copy, b"d".as_ptr(), 1), DONE);
        let mut output = [0; 33];
        for length in [31, 33] {
            assert_eq!(
                loom_wire_sha256_finish(state, output.as_mut_ptr(), length),
                REFUSED
            );
        }
        for (hash, text) in [(state, b"abc"), (copy, b"abd"), (state, b"abc")] {
            assert_eq!(loom_wire_sha256_finish(hash, output.as_mut_ptr(), 32), DONE);
            assert_eq!(output[..32], sha256::digest(text));
        }
    }

    #[test]
    fn a_glass_crest_requires_a_complete_bar_and_five_arcs() {
        let model = loom_glass::wave::WaveModel::new(3, Some(7));
        let values = model.parameters(400., &loom_glass::wave::WaveSpec::default());
        let mut arcs = [GlassWaveArc::default(); 5];
        let mut crest = |count, index, length| {
            let area = GlassWaveArea { width: 400., center_x: 200., center_y: 50., rest: 35., amplitude: 20., disc: false };
            loom_glass_wave_crest(values.as_ptr(), count, index, area, arcs.as_mut_ptr(), length)
        };
        assert_eq!(crest(81, 0, 5).opacity, 0.);
        assert_eq!(crest(82, 3, 5).opacity, 0.);
        assert_eq!(crest(82, 0, 4).opacity, 0.);
        let ink = crest(82, 0, 5);
        assert_eq!([ink.low, ink.high, ink.opacity], [0., 400., 0.35]);
        assert!((arcs[0].start[0] - 17.5).abs() < 0.001);
        assert!((arcs[4].end[0] - 382.5).abs() < 0.001);
        assert!(arcs.windows(2).all(|pair| pair[0].end == pair[1].start));
    }

    #[test]
    fn each_wave_writes_only_its_whole_parameter_buffer() {
        let bar = loom_wave_bar(3, -1, true);
        let disc = loom_wave_disc(-1, true);
        for (model, count) in [(bar, 82), (disc, 104)] {
            let mut out = [5.; 105];
            let write = |id, out: &mut [f32]| {
                loom_wave_parameters(id, 100., wave::Settings::default().normalized(), false, out.as_mut_ptr(), out.len())
            };
            assert!(!write(model.id, &mut out[..count - 1]));
            assert!(!write(model.id, &mut out[..count + 1]));
            assert_eq!(out, [5.; 105]);
            assert!(write(model.id, &mut out[..count]));
            assert_eq!(out[count], 5.);
            assert!(loom_bridge_free(model.id));
            assert!(!write(model.id, &mut out[..count]));
        }
    }

    #[test]
    fn a_call_writes_straight_into_a_buffer() {
        let double = |input: &[u16], output: &mut [f32]| {
            assert!(input != [0], "a panic on purpose");
            let is_whole = input.len() == output.len();
            for (place, &number) in output.iter_mut().zip(input).filter(|_| is_whole) {
                *place = f32::from(number) * 2.0;
            }
            is_whole
        };
        let (input, mut output) = ([1, 2, 3], [7.0; 3]);
        let place = output.as_mut_ptr();
        assert_eq!(fill(input.as_ptr(), 3, place, usize::MAX, double), REFUSED);
        assert_eq!(fill(null(), 3, place, 3, double), REFUSED);
        assert_eq!(fill(input.as_ptr(), 3, null_mut(), 3, double), REFUSED);
        assert_eq!(output, [7.0; 3]);
        let place = output.as_mut_ptr();
        assert_eq!(fill([0].as_ptr(), 1, place, 1, double), FAILED);
        assert_eq!(output, [0.0, 7.0, 7.0]);
        assert_eq!(
            fill(input.as_ptr(), 2, output.as_mut_ptr(), 3, double),
            REFUSED
        );
        assert_eq!(output, [0.0; 3]);
        assert_eq!(
            fill(input.as_ptr(), 3, output.as_mut_ptr(), 3, double),
            DONE
        );
        assert_eq!(output, [2.0, 4.0, 6.0]);
    }

    #[test]
    fn glass_fit_preserves_the_original_transform_for_an_animation_frame() {
        let n = f64::to_bits;
        let mut input = vec![n(10.), n(20.), n(8.), n(4.), 2, 0, 0, 0, 1, n(2.), n(2.)];
        let source = &input[4..];
        let mut bounds = [0.; 4];
        assert_eq!(loom_glass_bounds(source.as_ptr(), source.len(), bounds.as_mut_ptr(), 4), DONE);
        assert_eq!(bounds, [0., 0., 2., 2.]);
        input.extend([1, 2, 0, n(1.), 0, 1, n(2.), n(1.)]);
        let mut values = [0.; 11];
        let fit = |words: &[u64], out: &mut [f64]| {
            loom_glass_fit(words.as_ptr(), words.len(), out.as_mut_ptr(), out.len())
        };
        assert_eq!(fit(&input, &mut values[..10]), DONE);
        assert_eq!(&values[..10], &[14., 20., 2., 2., 0., 14., 20., 1., 16., 22.]);
        assert_eq!(fit(&input, &mut values[..9]), REFUSED);
        assert_eq!(fit(&input, &mut values), REFUSED);
        assert_eq!(fit(&input[1..], &mut values[..10]), REFUSED);
        input.push(0);
        assert_eq!(fit(&input, &mut values[..10]), REFUSED);
        input.pop();
        input[5] = 5;
        assert_eq!(fit(&input, &mut values[..10]), REFUSED);
    }

    #[test]
    fn glass_masks_keep_original_coordinates_and_expire_with_the_outline() {
        let n = f64::to_bits;
        let input = [
            n(1.), n(1.), n(2.), n(2.), 0, 0, n(4.), n(4.), n(1.), n(1.), n(1.),
            5, 0, n(1.), n(1.), 1, n(3.), n(1.), 1, n(3.), n(3.), 1, n(1.), n(3.), 4,
        ];
        let mut values = [0.; 21];
        let make = |count, out: &mut [f64]| {
            loom_glass_outline(input.as_ptr(), count, out.as_mut_ptr(), out.len())
        };
        assert_eq!(make(input.len() - 1, &mut values).state, REFUSED);
        assert_eq!(make(input.len(), &mut values[..20]).state, REFUSED);
        let shape = make(input.len(), &mut values);
        assert_eq!(shape.state, DONE);
        assert_eq!(&values[..8], &[0., 0., 2., 2., -1., -1., 4., 4.]);
        assert_eq!(&values[8..], &[0., 0., 0., 1., 2., 0., 1., 2., 2., 1., 0., 2., 4.]);
        let ring = [0, 0, n(4.), n(4.), n(1.), 4, n(1.), n(1.), n(3.), n(1.), n(3.), n(3.), n(1.), n(3.)];
        for mask in [
            loom_glass_outline_mask(shape.id, 4, 4),
            loom_glass_ring_mask(ring.as_ptr(), ring.len(), 4, 4),
        ] {
            assert_eq!(mask.state, DONE);
            let mut out = [0; 16];
            assert!(loom_bridge_read(mask.id, out.as_mut_ptr(), out.len()));
            assert_eq!(out, [0, 0, 0, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 0, 0, 0]);
            assert!(loom_bridge_free(mask.id));
        }
        assert_eq!(loom_glass_ring_mask(ring.as_ptr(), ring.len() - 1, 4, 4).state, REFUSED);
        assert_eq!(loom_glass_outline_mask(shape.id, 4097, 1).state, REFUSED);
        assert!(loom_bridge_free(shape.id));
        assert_eq!(loom_glass_outline_mask(shape.id, 4, 4).state, REFUSED);
    }

    #[test]
    fn an_input_and_an_output_that_overlap_are_refused() {
        let mut shared = [1u32, 2, 3, 4];
        let start = shared.as_mut_ptr();
        for (shift, count, expected) in
            [(0, 2, REFUSED), (2, 1, REFUSED), (4, 2, DONE), (0, 0, DONE)]
        {
            let input = start.cast::<u16>().wrapping_add(shift);
            assert_eq!(fill(input, count, start, 2, |_, _| true), expected);
        }
        let input = start.cast::<u16>().wrapping_add(3);
        assert_eq!(
            fill(input, 2, start.wrapping_add(2), 2, |_, _| true),
            REFUSED
        );
        assert_eq!(fill(input, 1, start.wrapping_add(2), 2, |_, _| true), DONE);
        assert_eq!(shared, [0; 4]);
    }

    #[test]
    fn a_buffer_that_was_never_written_is_filled_before_the_call() {
        let mut buffer = Box::<[u32; 4]>::new_uninit();
        let sum = |_: &[u8], output: &mut [u32]| {
            output[0] = output.iter().sum::<u32>() + 1;
            true
        };
        assert_eq!(
            fill([1].as_ptr(), 1, buffer.as_mut_ptr().cast(), 4, sum),
            DONE
        );
        assert_eq!(*unsafe { buffer.assume_init() }, [1, 0, 0, 0]);
    }

    #[test]
    fn a_document_is_read_in_place_only_from_two_whole_buffers() {
        let (mut bytes, mut words) = (*b"[\"\\n\"]", [7u64; 5]);
        let (text, place) = (bytes.as_mut_ptr(), words.as_mut_ptr());
        let read = |text, count, place, length| {
            loom_wire_bytes_json(text, count, 9, 9, false, place, length)
        };
        assert_eq!(read(null_mut(), 6, place, 5), 0);
        assert_eq!(read(text, 6, null_mut(), 5), 0);
        assert_eq!(read(text, 6, place.wrapping_byte_add(1), 4), 0);
        assert_eq!(read(place.cast(), 6, place, 5), 0);
        assert_eq!(read(text, 5, place, 5), 0);
        assert_eq!(read(text, 6, place, 3), 4);
        assert_eq!(bytes, *b"[\"\\n\"]");
        assert_eq!(read(bytes.as_mut_ptr(), 6, words.as_mut_ptr(), 5), 4);
        assert_eq!(bytes, *b"[\"\nn\"]");
        assert_eq!(words, [4, 23, 22, 2, 7]);
    }

    #[test]
    fn each_of_two_inputs_is_checked() {
        let (words, mut shared) = ([1u16, 2], [3u32, 4, 5, 6]);
        let (start, free) = (shared.as_mut_ptr(), (words.as_ptr(), 2));
        let add = |words: &[u16], numbers: &[u32], output: &mut [u32]| {
            output[0] = u32::from(words[1]) + numbers[1];
            true
        };
        let ask = |first, second| fill_from_two(first, second, (start, 2), add);
        assert_eq!(ask(free, (start.wrapping_add(1).cast_const(), 2)), REFUSED);
        assert_eq!(
            ask((start.cast_const().cast(), 2), (start.wrapping_add(2), 2)),
            REFUSED
        );
        assert_eq!(ask(free, (null(), 2)), REFUSED);
        assert_eq!(
            ask(free, (start.wrapping_add(2).wrapping_byte_add(1), 1)),
            REFUSED
        );
        assert_eq!(ask(free, (start.wrapping_add(2), usize::MAX)), REFUSED);
        assert_eq!(shared, [3, 4, 5, 6]);
        let start = shared.as_mut_ptr();
        let second = (start.wrapping_add(2).cast_const(), 2);
        assert_eq!(fill_from_two(free, second, (start, 2), add), DONE);
        assert_eq!(shared, [8, 0, 5, 6]);
    }

    #[test]
    fn values_of_assets_need_a_whole_input_and_known_limits() {
        let limits = |nodes| LoomAssetLimits {
            input_bytes: 64 << 10,
            nodes,
            depth: 24,
        };
        let (text, stored) = (b"[", [6u8, 0]);
        let states = |input, length, nodes| {
            [
                loom_asset_values_json(input, length, limits(nodes), false, false),
                loom_asset_values_store(input, length, limits(nodes), false),
            ]
            .map(|answer| {
                assert_eq!(loom_bridge_free(answer.id), answer.state == DONE);
                answer.state
            })
        };
        assert_eq!(states(stored.as_ptr(), 2, 8192), [REFUSED, DONE]);
        assert_eq!(states(stored.as_ptr(), 2, 8191), [REFUSED; 2]);
        assert_eq!(states(text.as_ptr(), 1, 8192), [REFUSED; 2]);
        for (input, length) in [
            (null(), 0),
            (null(), 2),
            (without_provenance(1), 0),
            (stored.as_ptr(), usize::MAX),
        ] {
            assert_eq!(states(input, length, 8192), [REFUSED; 2]);
            assert!(!loom_asset_values_check(input, length, limits(8192)));
        }
        let answer = loom_asset_values_json(b"[]".as_ptr(), 2, limits(8192), false, false);
        let reply = find::<Vec<u8>>(answer.id).unwrap();
        assert!(loom_bridge_free(answer.id));
        let check = |nodes| loom_asset_values_check(reply.as_ptr(), reply.len(), limits(nodes));
        assert!(check(8192));
        assert!(!check(8193));
    }

    #[test]
    fn a_change_keeps_the_numbers_in_the_buffer() {
        let (words, bytes, floats, mut shared) = ([1u16, 2], [3u8, 4], [0.5f32], [5u32, 6, 7]);
        let start = shared.as_mut_ptr();
        let add = |words: &[u16], bytes: &[u8], floats: &[f32], output: &mut [u32]| {
            assert_ne!(bytes[0], 0, "a panic on purpose");
            output[0] += u32::from(words[1]) + u32::from(bytes[1]);
            output[0] = (output[0] as f32 * floats[0]) as u32;
            floats.len() == 1
        };
        let (first, second, third) = (
            (words.as_ptr(), 2),
            (bytes.as_ptr(), 2),
            (floats.as_ptr(), 1),
        );
        let output = (start, 2);
        let overlap = start.cast_const().wrapping_add(1);
        assert_eq!(
            change((overlap.cast(), 2), second, third, output, add),
            REFUSED
        );
        assert_eq!(
            change(first, (overlap.cast(), 2), third, output, add),
            REFUSED
        );
        assert_eq!(
            change(first, second, (overlap.cast(), 1), output, add),
            REFUSED
        );
        assert_eq!(change(first, second, (null(), 1), output, add), REFUSED);
        assert_eq!(change(first, second, third, (null_mut(), 2), add), REFUSED);
        assert_eq!(change(first, ([0].as_ptr(), 1), third, output, add), FAILED);
        assert_eq!(shared, [5, 6, 7]);
        let output = (shared.as_mut_ptr(), 2);
        assert_eq!(change(first, second, third, output, add), DONE);
        assert_eq!(shared, [5, 6, 7]);
        let output = (shared.as_mut_ptr(), 2);
        assert_eq!(
            change(first, second, ([1.0].as_ptr(), 1), output, add),
            DONE
        );
        assert_eq!(shared, [11, 6, 7]);
    }

    #[test]
    fn each_part_of_a_signature_is_checked() {
        let (bytes, free) = ([0x30u8, 0], without_provenance(1));
        let check = |first, second, third| loom_signatures_verify(first, 2, second, 2, third, 2);
        for part in [bytes.as_ptr(), null()] {
            assert!(!check(part, bytes.as_ptr(), bytes.as_ptr()));
            assert!(!check(bytes.as_ptr(), part, bytes.as_ptr()));
            assert!(!check(bytes.as_ptr(), bytes.as_ptr(), part));
        }
        assert!(!loom_signatures_verify(free, 0, free, 0, free, 0));
        for (message, length) in [
            (bytes.as_ptr(), 2),
            (null(), 2),
            (free, 0),
            (free, usize::MAX),
        ] {
            assert_eq!(loom_signatures_record(message, length).state, REFUSED);
        }
    }

    #[test]
    fn a_length_of_0_never_reads_the_pointer() {
        assert_eq!(state(without_provenance(1), 0), DONE);
        let empty = loom_spelling_words(without_provenance(2), 0);
        assert_eq!((empty.length, empty.state), (0, DONE));
        assert!(!loom_bridge_read(empty.id, null_mut(), 0));
        assert!(loom_bridge_read(empty.id, std::ptr::dangling_mut(), 0));
        assert!(loom_bridge_free(empty.id));
    }

    #[test]
    fn mesh_bytes_use_the_shared_lifetime_and_an_exact_read() {
        let answer = loom_3d_box();
        assert_eq!(answer.state, DONE);
        assert_eq!(answer.length, 4 * (8 + 24 * 5 + 36));
        let mut bytes = vec![7; answer.length];
        assert!(!loom_bridge_read(
            answer.id,
            bytes.as_mut_ptr(),
            answer.length - 1
        ));
        assert!(!loom_bridge_read(answer.id, null_mut(), answer.length));
        assert!(bytes.iter().all(|&byte| byte == 7));
        assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
        assert_eq!(bytes[..8], [24, 0, 0, 0, 36, 0, 0, 0]);
        assert!(loom_bridge_free(answer.id));
        assert!(!loom_bridge_free(answer.id));
        assert!(!loom_bridge_read(
            answer.id,
            bytes.as_mut_ptr(),
            bytes.len()
        ));
    }

    #[test]
    fn round_meshes_outside_their_limits_are_empty() {
        let wrong = [isize::MIN, -1, 0, 1, 2, 257, isize::MAX];
        let spheres = wrong.map(|segments| loom_3d_sphere(segments, 16));
        let rings = wrong.map(|rings| loom_3d_sphere(24, if rings == 2 { 1 } else { rings }));
        let cylinders = wrong.map(|segments| loom_3d_cylinder(segments));
        for answer in [spheres, rings, cylinders].into_iter().flatten() {
            assert_eq!(answer.state, DONE);
            assert_eq!(*find::<Vec<u8>>(answer.id).unwrap(), [0; 32]);
            assert!(loom_bridge_free(answer.id));
        }
        for answer in [
            loom_3d_sphere(3, 2),
            loom_3d_sphere(256, 256),
            loom_3d_cylinder(3),
            loom_3d_cylinder(256),
        ] {
            assert!(answer.length > 32);
            assert!(loom_bridge_free(answer.id));
        }
    }

    #[test]
    fn invalid_scene_inputs_are_refused_without_a_handle() {
        let empty = std::ptr::dangling();
        let codes = std::ptr::dangling();
        for answer in [
            loom_particle_cards(0., null(), 9, empty, 0, codes, 0, empty, 0),
            loom_particle_cards(0., [0.; 9].as_ptr(), 9, empty, 0, codes, 0, null(), 1),
            loom_particle_cards(0., [0.; 9].as_ptr(), 9, empty, 0, null(), 1, empty, 0),
            loom_3d_voxels(1, 1, 1, 1., [0].as_ptr(), 1, null(), 1).data,
            loom_3d_voxels(1, 1, 1, 1., null(), 1, [0].as_ptr(), 1).data,
        ] {
            assert_eq!((answer.state, answer.id, answer.length), (REFUSED, 0, 0));
        }
        let mut result = [7.; 4];
        let out = result.as_mut_ptr();
        assert_eq!(
            loom_particle_rebuild_grid(0., 0., 1., empty, 0, out, 1, out, 4),
            REFUSED
        );
        assert_eq!(result, [7.; 4]);
    }

    #[test]
    fn an_answer_goes_only_into_a_whole_buffer_until_it_is_freed() {
        let answer = loom_spelling_words([0x61, 0x62].as_ptr(), 2);
        let mut buffer = [7; 9];
        assert_eq!(answer.length, 8);
        assert!(!loom_bridge_read(answer.id, null_mut(), 8));
        for length in [0, 7, 9, isize::MAX as usize + 1, usize::MAX] {
            assert!(!loom_bridge_read(answer.id, buffer.as_mut_ptr(), length));
        }
        assert_eq!(buffer, [7; 9]);
        assert!(loom_bridge_read(answer.id, buffer.as_mut_ptr(), 8));
        assert_eq!(buffer, [0, 0, 0, 0, 2, 0, 0, 0, 7]);
        assert!(loom_bridge_free(answer.id));
        assert!(!loom_bridge_free(answer.id));
        assert!(!loom_bridge_read(answer.id, buffer.as_mut_ptr(), 8));
    }

    #[test]
    fn an_answer_is_read_as_its_whole_little_endian_numbers() {
        let pattern = [0xff, 0x00, 0x80, 0x01, 0x7f, 0xfe, 0x00];
        for length in 0..=1025 {
            let sent = (0..length)
                .map(|at| pattern[at % 7] ^ (at / 7) as u8)
                .collect::<Vec<u8>>();
            let expected = (0..length / 4)
                .map(|at| {
                    (0..4).fold(0, |number, byte| {
                        number | u32::from(sent[at * 4 + byte]) << (8 * byte)
                    })
                })
                .collect::<Vec<u32>>();
            let answer = bytes(|| Some(sent));
            let count = expected.len();
            let mut numbers = vec![7; count + 1];
            let start = numbers.as_mut_ptr();
            assert!(!loom_bridge_read_numbers(answer.id, null_mut(), count));
            for other in [count + 1, count.wrapping_sub(1), usize::MAX] {
                assert!(!loom_bridge_read_numbers(answer.id, start, other));
            }
            assert!(numbers.iter().all(|&number| number == 7));
            assert!(loom_bridge_read_numbers(
                answer.id,
                numbers.as_mut_ptr(),
                count
            ));
            assert_eq!(numbers[..count], expected);
            assert_eq!(numbers[count], 7);
            assert!(loom_bridge_free(answer.id));
            assert!(!loom_bridge_read_numbers(
                answer.id,
                numbers.as_mut_ptr(),
                count
            ));
        }
    }

    #[test]
    fn a_buffer_that_overlaps_the_answer_is_refused() {
        let answer = bytes(|| Some(vec![1, 2, 3, 4]));
        let kept = find::<Vec<u8>>(answer.id).unwrap();
        let start = kept.as_ptr().cast_mut();
        assert!(!loom_bridge_read(answer.id, start, 4));
        assert!(loom_bridge_free(answer.id));
    }

    #[test]
    fn an_answer_of_unknown_length_is_written_only_when_it_fits() {
        let (input, mut output, mut length) = ([3, 4], [7; 4], 9);
        let twice = |input: *const u8, count, place: Place| {
            send((input, count), place, |lent| {
                lent.map(|(input, write)| write(&[input, input].concat()))
            })
        };
        let (place, count) = (output.as_mut_ptr(), &raw mut length);
        assert_eq!(twice(input.as_ptr(), 2, (place, 3, count)), Some(false));
        assert_eq!((output, length), ([7; 4], 4));
        assert_eq!(twice(input.as_ptr(), 2, (place, 4, count)), Some(true));
        assert_eq!((output, length), ([3, 4, 3, 4], 4));
        assert_eq!(twice(null(), 0, (null_mut(), 0, count)), Some(true));
        assert_eq!(length, 0);
        for refused in [
            twice(null(), 1, (place, 4, count)),
            twice(input.as_ptr(), LONGEST_INPUT + 1, (place, 4, count)),
            twice(input.as_ptr(), 2, (null_mut(), 4, count)),
            twice(input.as_ptr(), 2, (place, usize::MAX, count)),
            twice(input.as_ptr(), 2, (place, 4, null_mut())),
            twice(input.as_ptr(), 2, (place, 4, count.wrapping_byte_add(1))),
            twice(place.wrapping_add(3), 1, (place, 4, count)),
            twice(count.cast_const().cast(), 1, (place, 4, count)),
            twice(input.as_ptr(), 2, (count.cast(), 4, count)),
        ] {
            assert_eq!(refused, None);
        }
        assert_eq!((output, length), ([3, 4, 3, 4], 0));
    }

    #[test]
    fn a_model_is_changed_in_place_and_refused_as_a_whole() {
        const LENGTH: usize = loom_motion::RadialProgress::NUMBERS;
        let mut model = [7.0; LENGTH];
        let place = model.as_mut_ptr();
        let start = |model, length| loom_radial_change(0, 0.0, 0.0, 0.0, 0, model, length);
        for length in [0, 1, LENGTH - 1, usize::MAX] {
            assert_eq!(start(place, length), REFUSED);
        }
        assert_eq!(start(null_mut(), LENGTH), REFUSED);
        assert_eq!(start(place.wrapping_byte_add(1), LENGTH - 1), REFUSED);
        assert_eq!(model, [7.0; LENGTH]);
        assert_eq!(start(model.as_mut_ptr(), LENGTH), DONE);
        let made = model;
        for (kind, glyph) in [
            (3, 0.0),
            (u32::MAX, 0.0),
            (2, -1.0),
            (2, 0.5),
            (2, f64::NAN),
        ] {
            let state = loom_radial_change(kind, 1.0, glyph, 0.5, 2, model.as_mut_ptr(), LENGTH);
            assert_eq!((state, model), (REFUSED, made));
        }
        let set = loom_radial_change(2, 1.0, 2.0, 0.5, 2, model.as_mut_ptr(), LENGTH);
        assert!(set == DONE && model != made);
    }

    #[test]
    fn frames_go_only_into_a_buffer_of_their_size() {
        const LENGTH: usize = loom_motion::RadialProgress::NUMBERS;
        const FRAME: usize = loom_motion::Frame::NUMBERS;
        let mut model = [0.0; LENGTH];
        let mut frames = [7.0; 7 * FRAME];
        let start = loom_radial_change(0, 0.0, 0.0, 0.0, 0, model.as_mut_ptr(), LENGTH);
        let set = loom_radial_change(2, 1.0, 1.0, 0.5, 2, model.as_mut_ptr(), LENGTH);
        assert_eq!((start, set), (DONE, DONE));
        let mut ask = |kind, model: &[f64], length| {
            let place = frames.as_mut_ptr();
            let state = loom_radial_frames(kind, 1.1, model.as_ptr(), model.len(), place, length);
            (
                state,
                frames.chunks(FRAME).filter(|frame| frame[0] == 1.0).count(),
            )
        };
        for kind in [0, 1] {
            assert_eq!(ask(kind, &model, FRAME), (DONE, 1));
            for length in [0, 1, FRAME - 1, FRAME + 1, 2 * FRAME] {
                assert_eq!(ask(kind, &model, length).0, REFUSED);
            }
        }
        assert_eq!(ask(2, &model, 7 * FRAME), (DONE, 2));
        assert_eq!(ask(2, &model, FRAME).0, REFUSED);
        assert_eq!(ask(3, &model, FRAME).0, REFUSED);
        assert_eq!(ask(1, &model[1..], FRAME).0, REFUSED);
        model[7] = f64::NAN;
        assert_eq!(ask(1, &model, FRAME).0, REFUSED);
        model[7] = 1.0;
        for time in [f64::NAN, f64::INFINITY, -f64::INFINITY] {
            let (input, output) = (model.as_ptr(), frames.as_mut_ptr());
            assert_eq!(
                loom_radial_frames(2, time, input, LENGTH, output, 7 * FRAME),
                DONE
            );
        }
    }

    #[test]
    fn a_panic_becomes_an_error() {
        struct Fragile;
        impl Drop for Fragile {
            fn drop(&mut self) {
                panic!("a panic on purpose");
            }
        }
        let failed = guard(FAILED_ANSWER, || bytes(|| panic!("a panic on purpose")));
        assert_eq!(failed, FAILED_ANSWER);
        assert_eq!(guard(FAILED, || panic_any(Fragile)), FAILED);
        let fragile = keep(|_| 0, || Some(Fragile));
        assert!(!loom_bridge_free(fragile.id));
        assert!(find::<Fragile>(fragile.id).is_none());
        assert_eq!(state([0x61, 0x62].as_ptr(), 2), DONE);
    }

    #[test]
    fn all_extra_buffers_are_checked_before_writing() {
        let mut output = [9u8; 4];
        let start = output.as_mut_ptr();
        let input = [7u8; 4];
        let ask = |buffers| {
            fill_from_many(
                ([1u32].as_ptr(), 1),
                ([1f32].as_ptr(), 1),
                buffers,
                (start, 4),
                |_, _, parts, out| {
                    assert_eq!(parts, [&input[..]; 6]);
                    out.copy_from_slice(parts[5]);
                    true
                },
            )
        };
        let valid = [(input.as_ptr(), 4); 6];
        for i in 0..6 {
            for bad in [
                (null(), 0),
                (null(), 1),
                (input.as_ptr(), usize::MAX),
                (start.wrapping_add(3).cast_const(), 1),
            ] {
                let mut buffers = valid;
                buffers[i] = bad;
                assert_eq!(ask(buffers), REFUSED);
                assert_eq!(output, [9; 4]);
            }
        }
        assert_eq!(ask(valid), DONE);
        assert_eq!(output, [7; 4]);
        let failed = fill_from_many(
            ([1u32].as_ptr(), 1),
            ([1f32].as_ptr(), 1),
            valid,
            (output.as_mut_ptr(), 4),
            |_, _, _, _| panic!("a panic on purpose"),
        );
        assert_eq!(failed, FAILED);
        assert_eq!(output, [0; 4]);
    }

    #[test]
    fn a_scene_reuses_the_pass_and_refuses_incomplete_frames_and_freed_handles() {
        let pass = loom_ascii_3d_new();
        assert_eq!(pass.state, DONE);
        let mut words = [0u32; 42];
        words[1..10].fill(1);
        words[12] = u32::from_le_bytes([10, 6, 6, 3]);
        words[14] = 1;
        words[26] = 0.12f32.to_bits();
        words[27] = 1f32.to_bits();
        words[28] = 0.15f32.to_bits();
        let pixels = [128, 128, 128, 255];
        let info = [128, 0, 0, 128];
        let alpha = [255; 32];
        let draw = |settings: &[u32], n, out: &mut [u8]| {
            loom_ascii_3d_render(
                pass.id,
                settings.as_ptr(),
                settings.len(),
                [0.5].as_ptr(),
                1,
                pixels.as_ptr(),
                n,
                info.as_ptr(),
                4,
                alpha.as_ptr(),
                alpha.len(),
                alpha.as_ptr(),
                0,
                alpha.as_ptr(),
                0,
                alpha.as_ptr(),
                0,
                out.as_mut_ptr(),
                out.len(),
            )
        };
        let mut out = [0; 4];
        for n in 0..words.len() {
            assert_eq!(draw(&words[..n], 4, &mut out), REFUSED);
        }
        for (at, bad) in [
            (0, 5),
            (1, 0),
            (2, 16385),
            (3, 2),
            (7, 5),
            (12, 0),
            (14, 512),
            (15, 65),
            (39, 9),
            (40, 1),
            (41, u32::MAX),
        ] {
            let mut invalid = words;
            invalid[at] = bad;
            assert_eq!(draw(&invalid, 4, &mut out), REFUSED);
        }
        assert_eq!(draw(&words, 3, &mut out), REFUSED);
        assert_eq!(draw(&words, 4, &mut out[..3]), REFUSED);
        assert_eq!(draw(&words, 4, &mut out), DONE);
        assert_eq!(out, [180, 180, 180, 255]);
        let bytes = loom_ascii_3d_bytes(pass.id);
        assert!(bytes > 0);
        assert_eq!(draw(&words, 4, &mut out), DONE);
        assert_eq!(loom_ascii_3d_bytes(pass.id), bytes);
        assert!(loom_bridge_free(pass.id));
        assert_eq!(draw(&words, 4, &mut out), REFUSED);
        assert_eq!(loom_ascii_3d_bytes(pass.id), 0);
    }
}

#[cfg(test)]
mod raster_tests {
    use super::*;
    use std::ptr::null_mut;

    #[test]
    fn picture_checks_every_pair_of_buffers_and_contains_panics() {
        let mut input = [1_u32; 2];
        let mut pixels = [0_u32; 2];
        let mut depth = [0_f32; 2];
        let mut info = [0_u8; 8];
        let (a, b, c, d) = (
            input.as_mut_ptr(),
            pixels.as_mut_ptr().cast::<u8>(),
            depth.as_mut_ptr(),
            info.as_mut_ptr(),
        );
        let call = |w, p, z, i, n| fill_picture((w, 2), (p, 8), (z, i, n), |_, _, _, _| true);
        assert_eq!(call(a, b, c, d, 2), DONE);
        assert_eq!(call(a, b, null_mut(), null_mut(), 0), DONE);
        for (p, z, i) in [
            (a.cast(), c, d),
            (b, a.cast(), d),
            (b, c, a.cast()),
            (b, b.cast(), d),
            (b, c, b),
            (b, c, c.cast()),
            (b, c.wrapping_byte_add(1), d),
            (b, null_mut(), d),
            (b, c, null_mut()),
        ] {
            assert_eq!(call(a, p, z, i, 2), REFUSED);
        }
        assert_eq!(call(a, b, c, d, usize::MAX), REFUSED);
        assert_eq!(
            fill_picture((a, 2), (b, 8), (c, d, 2), |_, _, _, _| panic!("picture")),
            FAILED
        );
    }

    fn empty_scene(background: u32, ascii: bool) -> Vec<u32> {
        let mut words = vec![4, 3, 1, u32::from(ascii), background, 10];
        words.resize(49, 0);
        words
    }

    #[test]
    fn independent_windows_reject_truncated_and_extra_words() {
        std::thread::scope(|scope| {
            for color in [0xff112233, 0xffabcdef] {
                scope.spawn(move || {
                    let window = loom_raster_renderer();
                    assert_eq!(window.state, DONE);
                    let mut input = empty_scene(color, false);
                    let mut pixels = [0; 48];
                    let draw = |data: &[u32], out: &mut [u8]| {
                        loom_raster_draw(
                            window.id,
                            data.as_ptr(),
                            data.len(),
                            out.as_mut_ptr(),
                            out.len(),
                            null_mut(),
                            null_mut(),
                            0,
                        ) as u32
                    };
                    for n in 0..input.len() {
                        assert_eq!(draw(&input[..n], &mut pixels), REFUSED);
                    }
                    input.push(0);
                    assert_eq!(draw(&input, &mut pixels), REFUSED);
                    input.pop();
                    assert_eq!(draw(&input, &mut pixels[..47]), REFUSED);
                    for lanes in [1, 6, 0] {
                        input[2] = lanes;
                        assert_eq!(draw(&input, &mut pixels), DONE);
                        assert_eq!(pixels.as_slice(), color.to_le_bytes().repeat(12));
                    }
                    input[3] = 1;
                    assert_eq!(draw(&input, &mut pixels), REFUSED);
                    let mut depth = [0_f32; 12];
                    let mut info = [0_u8; 48];
                    assert_eq!(
                        loom_raster_draw(
                            window.id,
                            input.as_ptr(),
                            input.len(),
                            pixels.as_mut_ptr(),
                            48,
                            depth.as_mut_ptr(),
                            info.as_mut_ptr(),
                            12
                        ) as u32,
                        DONE
                    );
                    assert!(loom_bridge_free(window.id));
                    assert!(!loom_bridge_free(window.id));
                    input[3] = 0;
                    assert_eq!(draw(&input, &mut pixels), REFUSED);
                });
            }
        });
    }

    #[test]
    fn only_live_mesh_handles_can_be_drawn() {
        let vertices = [0_u32; 15];
        let indices = [0_u32, 1, 2];
        let make =
            |length, count| loom_raster_mesh(0, vertices.as_ptr(), length, indices.as_ptr(), count);
        assert_eq!(make(14, 3).state, REFUSED);
        assert_eq!(make(10, 3).state, REFUSED);
        assert_eq!(make(15, 2).state, REFUSED);
        let mesh = make(15, 3);
        assert_eq!(mesh.state, DONE);
        let texture = loom_raster_texture(0, 1, 1, [255; 4].as_ptr(), 4);
        assert_eq!(texture.state, DONE);
        let window = loom_raster_renderer();
        let mut words = empty_scene(0, false);
        words[47] = 1;
        words.resize(70, 0);
        let mut pixels = [0; 48];
        let mut draw = |id: u64| {
            words[48] = id as u32;
            words[49] = (id >> 32) as u32;
            loom_raster_draw(
                window.id,
                words.as_ptr(),
                words.len(),
                pixels.as_mut_ptr(),
                48,
                null_mut(),
                null_mut(),
                0,
            ) as u32
        };
        assert_eq!(draw(texture.id), REFUSED);
        assert_eq!(draw(mesh.id), DONE);
        assert!(loom_bridge_free(mesh.id));
        assert_eq!(draw(mesh.id), REFUSED);
        assert!(loom_bridge_free(texture.id));
        assert!(loom_bridge_free(window.id));
    }
}

#[cfg(test)]
mod page_tests {
    use super::*;

    fn document() -> Vec<u8> {
        let hex = "4c4f4f4d040004000473697a6507236666303030300467726f770001010328000201010003010000030a06000101000001011100030a01000b00031411000502000001030000000700";
        (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect()
    }

    fn list(items: &[Vec<u8>]) -> Vec<u8> {
        let mut bytes = vec![6];
        bytes.extend_from_slice(&(items.len() as u32).to_le_bytes());
        for item in items {
            bytes.extend_from_slice(item);
        }
        bytes
    }

    fn int(n: i64) -> Vec<u8> {
        let mut b = vec![3];
        b.extend_from_slice(&n.to_le_bytes());
        b
    }
    fn packet(events: Vec<u8>, slots: Vec<u8>) -> Vec<u8> {
        let surface = list(&[
            int(100),
            int(80),
            int(0),
            int(1),
            int(1),
            int(0),
            vec![0],
            int(0),
        ]);
        let mut bytes = b"LPI1".to_vec();
        bytes.extend(list(&[surface, list(&[]), events, slots]));
        bytes
    }
    fn read(answer: LoomBridgeAnswer) -> Vec<u8> {
        assert_eq!(answer.state, DONE);
        let mut bytes = vec![0; answer.length];
        assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
        assert!(loom_bridge_free(answer.id));
        bytes
    }
    fn frame(answer: LoomBridgeAnswer) -> Vec<u8> {
        let bytes = read(answer);
        assert!(bytes.starts_with(b"LPF1"));
        bytes
    }

    fn packed(fields: &[Vec<u8>]) -> Vec<u8> {
        [b"LPI1".to_vec(), list(fields)].concat()
    }

    mod selection;
    mod search_focus;

    #[test]
    fn glass_press_answers_include_the_pressed_pane_and_its_frame() {
        let id = crate::page::motion_tests::test_page(r##"state taps = 0
        ZStack {
            if true { Rect().frame(width: 40, height: 30).glass(interactive: true, ancestorPress: true) }
        }.frame(width: 90, height: 60).ripple("#00000000").onTap { taps += 1 }.onLongPress { taps += 10 }"##);
        let send = |event, time| {
            let input = packed(&[b"\x05\x12\0\0\0pointerWithRipples".to_vec(), event, int(170), int(680), int(0), int(time), vec![2], int(3), int(0)]);
            let packet = [b"LPS1".to_vec(), input].concat();
            read(crate::page::step(id, Some(&packet), crate::page::Output::Advance))
        };
        let down = || list(&[int(0), int(170), int(680), int(1)]);
        let up = || list(&[int(1), int(170), int(680), vec![0], vec![1]]);
        let answer = send(down(), 1);
        let pane = &answer[answer.len() - 41..];
        assert_eq!(pane[0], 1);
        for (i, expected) in [190., 665., 40., 30.].into_iter().enumerate() {
            let at = 9 + i * 8;
            assert_eq!(f64::from_le_bytes(pane[at..at + 8].try_into().unwrap()), expected);
        }
        let changed = |reply: Vec<u8>| u32::from_le_bytes(reply[12..16].try_into().unwrap());
        send(list(&[int(7)]), 1);
        assert_eq!(changed(send(up(), 1)), 0);
        send(down(), 2);
        assert_eq!(changed(send(list(&[int(12), int(170), int(680)]), 3)), 1);
        assert_eq!(changed(send(up(), 3)), 0);
        send(down(), 4);
        assert_eq!(changed(send(up(), 4)), 1);
        assert!(crate::free(id));
    }

    #[test]
    fn a_notice_of_the_host_is_read_back_until_its_time_is_over() {
        let doc = document();
        let surface = list(&[int(100), int(80), int(0), int(1), int(1), int(8), vec![0], int(0)]);
        let config = packed(&[surface, list(&[]), list(&[]), list(&[])]);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, config.as_ptr(), config.len());
        assert_eq!(page.state, DONE);
        let silent = b"LPA1\0\0\0\0\0".to_vec();
        assert_eq!(read(loom_page_speech(page.id, 1, 1., false)), silent);
        assert!(loom_page_announce(page.id, b"Sent".as_ptr(), 4));
        assert!(!loom_page_announce(page.id, [0xff].as_ptr(), 1));
        assert!(!loom_page_announce(page.id, std::ptr::null(), 1));
        let told = [b"LPA1\x01\0\0\0\xfe\xff\xff\xff\x04\0\0\0Sent\x01".as_slice(), &4f64.to_le_bytes()].concat();
        assert_eq!(read(loom_page_speech(page.id, 2, 2., false)), told);
        assert_eq!(read(loom_page_speech(page.id, 3, 4., false)), silent);
        assert!(loom_bridge_free(page.id));
        assert_ne!(loom_page_speech(page.id, 4, 5., false).state, DONE);
        assert!(!loom_page_announce(page.id, b"Late".as_ptr(), 4));
    }

    #[test]
    fn accessibility_rejects_held_rows_after_a_sibling_reorders_or_removes_them() {
        use loom_runtime::session::{Input, packet::page};
        let doc = crate::page::motion_tests::test_document(r#"
            state rows = [1,2]
            state count = 0
            VStack(spacing: 0) {
                for row in rows key row {
                    Text("Same").frame(width: 100, height: 40).accessibilityAction(["Swap", "Hide", "Choose"]) {
                        if action == 0 { rows = [2,1] } else if action == 1 { rows = [1] } else { count += row }
                    }
                }
                Text("private").accessibility(role: "sensitive")
                Spacer()
            }"#);
        let id = crate::page::host::tests::hosted_document(&doc, 1);
        let exposes = |sensitive| read(loom_page_told(id, sensitive, 0., 0., 200., 100.)).windows(7).any(|s| s == b"private");
        assert!(exposes(true));
        assert!(!exposes(false));
        let rows = || {
            let data = read(loom_page_told(id, false, 0., 0., 200., 54.));
            let revision = u64::from_le_bytes(data[..8].try_into().unwrap());
            let items = page(&data[12..], |packet| {
                let Input::List(rows) = packet else { panic!() };
                rows.iter().filter_map(|&row| {
                    let Input::List(fields) = row else { panic!() };
                    let (Input::Int(id), Input::Int(0), Input::Double(height), Input::Text("Same")) =
                        (fields[0], fields[1], fields[10], fields[12]) else { return None };
                    Some((id, height))
                }).collect::<Vec<_>>()
            }).unwrap();
            (revision, items)
        };
        let press = |revision, identity, command| {
            let query = packed(&[int(identity), vec![1], int(command)]);
            loom_page_accessibility_action(id, revision, 0, 15, query.as_ptr(), query.len())
        };
        let (first, original) = rows();
        let [(a, 40.), (b, 14.)] = original[..] else { panic!("{original:?}") };
        assert_ne!(a, b);
        read(press(first, a, 0));
        let stale = press(first, b, 2);
        assert_eq!((stale.state, stale.reason), (REFUSED, 3));
        let (next, swapped) = rows();
        assert_eq!(swapped, [(b, 40.), (a, 14.)]);
        read(press(next, a, 1));
        assert_eq!(press(next, b, 2).reason, 3);
        let (last, remaining) = rows();
        assert_eq!(remaining, [(a, 40.)]);
        read(press(last, a, 2));
        assert_eq!(crate::with_page_snapshot(id, |s| s.session.state()[1]), Some(loom_runtime::model::Value::Int(1)));
        assert!(loom_bridge_free(id));
    }

    #[test]
    fn native_pointer_key_and_accessibility_share_the_live_page() {
        let doc = [
            76, 79, 79, 77, 4, 0, 4, 0, 4, 116, 97, 112, 115, 8, 80, 114, 101, 115, 115, 32, 109,
            101, 3, 104, 105, 116, 0, 1, 1, 3, 0, 0, 1, 3, 1, 0, 0, 3, 2, 6, 0, 1, 1, 0, 0, 0, 1,
            17, 0, 5, 10, 0, 3, 160, 1, 11, 0, 3, 140, 1, 35, 3, 0, 49, 0, 5, 2, 48, 0, 5, 3, 0, 0,
            0, 0, 7, 0,
        ];
        let surface = list(&[
            int(350),
            int(660),
            int(0),
            int(1),
            int(1),
            int(8),
            int(4),
            int(0),
        ]);
        let cfg = packed(&[surface.clone(), list(&[]), list(&[]), list(&[])]);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        let ax = read(loom_page_accessibility(page.id));
        assert_eq!(&ax[..4], b"LPX1");
        assert_eq!(&ax[20..24], &1u32.to_le_bytes());
        assert!(ax.windows(8).any(|s| s == b"Press me"));
        let send = |events: &[Vec<u8>]| {
            let cfg = packed(&[
                surface.clone(),
                list(&[]),
                list(&[int(40), int(35), int(0)]),
                list(events),
            ]);
            loom_page_input(page.id, cfg.as_ptr(), cfg.len())
        };
        let count = || crate::with_page_snapshot(page.id, |s| s.session.state()[0]).unwrap();
        let event = |entries: &[i64]| list(&entries.iter().copied().map(int).collect::<Vec<_>>());
        assert_eq!(
            send(&[event(&[0, 40, 35, 1]), event(&[200])]).state,
            REFUSED
        );
        let down = event(&[0, 40, 35, 1]);
        let up = list(&[int(1), int(40), int(35), vec![0], vec![1]]);
        let hover = list(&[int(2), int(40), int(35), vec![0], vec![1]]);
        assert!(read(send(&[hover, down, up])).starts_with(b"LPU1"));
        assert_eq!(count(), loom_runtime::model::Value::Int(1));
        let mut key = vec![5, 6, 0, 0, 0];
        key.extend(b"return");
        read(send(&[list(&[int(5), vec![2]]), list(&[int(4), key])]));
        assert_eq!(count(), loom_runtime::model::Value::Int(2));
        read(send(&[list(&[
            int(3),
            int(40),
            int(35),
            int(0),
            int(-1),
            int(4),
            int(0),
            vec![2],
            int(0),
            vec![1],
        ])]));
        let coords = packed(&[int(40), int(35), int(40), int(35)]);
        let revision = crate::with_page_snapshot(page.id, |s| s.revision).unwrap();
        let activate =
            |rev| loom_page_accessibility_action(page.id, rev, 0, 0, coords.as_ptr(), coords.len());
        let stale = activate(revision - 1);
        assert_eq!(stale.state, REFUSED);
        assert_eq!(stale.reason, 3);
        assert_eq!(count(), loom_runtime::model::Value::Int(2));
        assert!(read(activate(revision)).starts_with(b"LPF1"));
        assert_eq!(count(), loom_runtime::model::Value::Int(3));
        assert!(loom_bridge_free(page.id));
        assert_eq!(loom_page_accessibility(page.id).state, REFUSED);
    }

    #[test]
    fn a_sign_is_drawn_by_the_next_step_and_a_wrong_one_is_refused() {
        use loom_runtime::display::{Effect, Step};
        let hex = include_str!("../../runtime/tests/fixtures/press-answers.txt").trim();
        let doc: Vec<_> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let packed = |fields: &[Vec<u8>]| [b"LPI1".to_vec(), list(fields)].concat();
        let surface = list(&[100, 280, 0, 1, 1, 8, 4, 0].map(int));
        let cfg = packed(&[surface, list(&[]), list(&[]), list(&[])]);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        let text = |s: &str| [&[5], &(s.len() as u32).to_le_bytes()[..], s.as_bytes()].concat();
        let ask = |signs: &[Vec<u8>]| {
            let data = packed(signs);
            let answer = loom_page_point_out(page.id, data.as_ptr(), data.len());
            assert_eq!((answer.id, answer.length), (0, 0));
            answer.state
        };
        let shown = || {
            let motion = loom_page_motion(page.id);
            let mut bytes = vec![0; motion.length];
            assert!(loom_bridge_read(motion.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(motion.id));
            let faded = crate::with_page_snapshot(page.id, |s| {
                let commands = &s.display.drawing().unwrap().commands;
                commands.iter().filter(|c| matches!(c.step, Step::Group { effect: Effect::Opacity(_), .. })).count()
            });
            let due = f64::from_le_bytes(bytes[1..9].try_into().unwrap());
            (bytes[0] == 1, due.is_finite(), faded.unwrap())
        };
        let advance = |time: f64| {
            let idle = [&b"LPI0"[..], &time.to_le_bytes()].concat();
            assert_eq!(loom_page_advance(page.id, idle.as_ptr(), idle.len()).state, DONE);
        };
        let gone = || text("gone");
        for wrong in [
            vec![],
            vec![list(&[int(0), gone(), text("now")])],
            vec![list(&[int(1), gone(), int(1)])],
            vec![list(&[int(2), int(1), int(1)])],
            vec![list(&[int(3), gone()]), list(&[int(4), gone()])],
            vec![list(&[int(3), gone()]); 33],
        ] {
            assert_eq!(ask(&wrong), REFUSED);
        }
        assert_eq!(shown(), (false, false, 0));
        let signs = [
            list(&[int(0), gone(), int(0)]),
            list(&[int(1), text("nobody"), vec![2]]),
            list(&[int(2), gone(), int(0)]),
            list(&[int(3), gone()]),
        ];
        assert_eq!(ask(&signs), DONE);
        assert_eq!(shown(), (true, false, 0));
        advance(0.5);
        assert_eq!(shown(), (false, true, 1));
        advance(1.);
        assert_eq!(shown(), (false, false, 0));
        assert!(loom_bridge_free(page.id));
        assert_eq!(ask(&signs), REFUSED);
    }

    #[test]
    fn named_actions_are_told_and_performed_by_their_place() {
        let hex = include_str!("../../runtime/tests/fixtures/named-actions.txt").trim();
        let doc: Vec<_> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let packed = |fields: &[Vec<u8>]| [b"LPI1".to_vec(), list(fields)].concat();
        let read = |answer: LoomBridgeAnswer| {
            assert_eq!(answer.state, DONE);
            let mut bytes = vec![0; answer.length];
            assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(answer.id));
            bytes
        };
        let surface = list(&[350, 660, 0, 1, 1, 8, 4, 0].map(int));
        let cfg = packed(&[surface, list(&[]), list(&[]), list(&[])]);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        let tree = read(loom_page_accessibility(page.id));
        let told = |actions: &[(u32, &str)]| {
            let mut bytes = (actions.len() as u32).to_le_bytes().to_vec();
            for (index, name) in actions {
                bytes.push(3);
                bytes.extend(index.to_le_bytes());
                bytes.extend((name.len() as u32).to_le_bytes());
                bytes.extend(name.as_bytes());
            }
            tree.windows(bytes.len()).any(|part| part == bytes)
        };
        assert!(told(&[(1, "Ann")]) && told(&[(0, "Reset")]) && told(&[(1, "Second")]));
        assert!(told(&[(0, "Call"), (1, "Write")]) && !told(&[(0, ""), (1, "Ann")]));
        let perform = |action, fields: &[Vec<u8>]| {
            let data = packed(fields);
            let revision = crate::with_page_snapshot(page.id, |s| s.revision).unwrap();
            loom_page_accessibility_action(page.id, revision, 0, action, data.as_ptr(), data.len())
        };
        let chosen = || {
            crate::with_page_snapshot(page.id, |s| s.session.values().text(s.session.state()[0]))
                .unwrap()
                .unwrap()
        };
        for (action, fields) in [
            (3, vec![int(0)]),
            (3, vec![int(2)]),
            (3, vec![int(-1)]),
            (3, vec![int(1); 4]),
            (3, vec![]),
            (0, vec![int(1)]),
            (4, vec![int(1)]),
            (5, vec![int(0)]),
            (5, vec![int(2)]),
            (6, vec![int(0)]),
        ] {
            assert_eq!(perform(action, &fields).state, REFUSED);
        }
        assert_eq!(chosen(), "");
        assert!(read(perform(3, &[int(1)])).starts_with(b"LPF1"));
        assert_eq!(chosen(), "card 1");
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn moves_swipes_and_names_are_told_in_their_order_and_performed() {
        let hex = include_str!("../../runtime/tests/fixtures/row-actions.txt").trim();
        let doc: Vec<_> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let packed = |fields: &[Vec<u8>]| [b"LPI1".to_vec(), list(fields)].concat();
        let read = |answer: LoomBridgeAnswer| {
            assert_eq!(answer.state, DONE);
            let mut bytes = vec![0; answer.length];
            assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(answer.id));
            bytes
        };
        let surface = list(&[350, 660, 0, 1, 1, 8, 4, 0].map(int));
        let cfg = packed(&[surface, list(&[]), list(&[]), list(&[])]);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        let tree = read(loom_page_accessibility(page.id));
        let mut told = 4u32.to_le_bytes().to_vec();
        for (action, index, name) in [(5, 1u32, "Move Down"), (4, 0, "Pin"), (4, 2, "Delete"), (3, 1, "Open")] {
            told.push(action);
            told.extend(index.to_le_bytes());
            told.extend((name.len() as u32).to_le_bytes());
            told.extend(name.as_bytes());
        }
        assert!(tree.windows(told.len()).any(|part| part == told));
        let perform = |action, index| {
            let data = packed(&[int(index)]);
            let revision = crate::with_page_snapshot(page.id, |s| s.revision).unwrap();
            loom_page_accessibility_action(page.id, revision, 0, action, data.as_ptr(), data.len())
        };
        for (action, index) in [(3, 0), (4, 1), (4, 3), (5, 0)] {
            assert_eq!(perform(action, index).state, REFUSED);
        }
        for (action, index, log) in [(3, 1, "named 1"), (4, 2, "delete"), (5, 1, "0 1")] {
            assert!(read(perform(action, index)).starts_with(b"LPF1"));
            let shown = crate::with_page_snapshot(page.id, |s| s.session.values().text(s.session.state()[0]));
            assert_eq!(shown.unwrap().unwrap(), log);
        }
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn the_links_of_a_text_are_told_and_opened() {
        let hex = include_str!("../../runtime/tests/fixtures/text-links.txt").trim();
        let doc: Vec<_> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let packed = |fields: &[Vec<u8>]| [b"LPI1".to_vec(), list(fields)].concat();
        let read = |answer: LoomBridgeAnswer| {
            assert_eq!(answer.state, DONE);
            let mut bytes = vec![0; answer.length];
            assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(answer.id));
            bytes
        };
        let surface = list(&[350, 660, 0, 1, 1, 8, 4, 0].map(int));
        let text = |words: &str| [&[5][..], &(words.len() as u32).to_le_bytes(), words.as_bytes()].concat();
        let texts = [(1, "See [the **rules**](rules) or [help](help)"), (2, "[Site](site)")];
        let measured = [350, 90].map(|width| {
            texts.map(|(instance, words)| {
                list(&[int(0), int(instance), text(words), int(0), int(width), int(90), int(16), vec![2]])
            })
        });
        let cfg = packed(&[surface, list(&measured.concat()), list(&[]), list(&[])]);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        let tree = read(loom_page_accessibility(page.id));
        let told = |links: &[(u32, &str, &str)], is_answered: u8| {
            let mut bytes = (links.len() as u32).to_le_bytes().to_vec();
            for (start, text, target) in links {
                bytes.extend(start.to_le_bytes());
                bytes.extend((text.len() as u32).to_le_bytes());
                for part in [text, target] {
                    bytes.extend((part.len() as u32).to_le_bytes());
                    bytes.extend(part.as_bytes());
                }
                bytes.push(is_answered);
            }
            tree.windows(bytes.len()).any(|part| part == bytes)
        };
        assert!(told(&[(4, "the rules", "rules"), (17, "help", "help")], 1));
        assert!(told(&[(0, "Site", "site")], 0));
        let perform = |row, action, fields: &[Vec<u8>]| {
            let data = packed(fields);
            let revision = crate::with_page_snapshot(page.id, |s| s.revision).unwrap();
            loom_page_accessibility_action(page.id, revision, row, action, data.as_ptr(), data.len())
        };
        let at = [0; 4].map(int);
        for (row, action, fields) in [(0, 6, &[int(2)][..]), (1, 6, &[int(0)]), (1, 0, &at), (0, 6, &at)] {
            assert_eq!(perform(row, action, fields).state, REFUSED);
        }
        for (index, target) in [(1, "help"), (0, "rules")] {
            assert!(read(perform(0, 6, &[int(index)])).starts_with(b"LPF1"));
            let shown = crate::with_page_snapshot(page.id, |s| s.session.values().text(s.session.state()[0]));
            assert_eq!(shown.unwrap().unwrap(), target);
        }
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn the_segments_of_a_row_are_told_and_selected() {
        let hex = "4c4f4f4d0400040003746162014101420001010300000000011a000341000602050205032502000a00039003000000000700";
        let doc: Vec<_> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let packed = |fields: &[Vec<u8>]| [b"LPI1".to_vec(), list(fields)].concat();
        let read = |answer: LoomBridgeAnswer| {
            assert_eq!(answer.state, DONE);
            let mut bytes = vec![0; answer.length];
            assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(answer.id));
            bytes
        };
        let surface = list(&[350, 660, 0, 1, 1, 8, 4, 0].map(int));
        let cfg = packed(&[surface, list(&[]), list(&[]), list(&[])]);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        let tells = |selected: usize| {
            let mut told = (1u32 << 5 | 1 << 12).to_le_bytes().to_vec();
            told.extend(2u32.to_le_bytes());
            for (index, title) in [b'A', b'B'].into_iter().enumerate() {
                told.extend(1u32.to_le_bytes());
                told.extend([title, u8::from(index == selected), 0]);
            }
            assert!(read(loom_page_accessibility(page.id)).ends_with(&told));
        };
        let select = |index| {
            let data = packed(&[int(index)]);
            let revision = crate::with_page_snapshot(page.id, |s| s.revision).unwrap();
            loom_page_accessibility_action(page.id, revision, 0, 7, data.as_ptr(), data.len())
        };
        tells(0);
        assert_eq!(select(2).state, REFUSED);
        assert!(read(select(1)).starts_with(b"LPF1"));
        tells(1);
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn host_palette_reaches_the_open_page_and_refreshes_in_place() {
        let doc = document();
        let palette = |red| {
            let mut record = vec![7, 1, 0, 0, 0, 7, 0, 0, 0];
            record.extend(b"surface");
            record.extend(list(&[int(red), int(0), int(1), int(1)]));
            let mut bytes = packet(list(&[]), list(&[]));
            bytes[5..9].copy_from_slice(&5u32.to_le_bytes());
            bytes.extend(record);
            bytes
        };
        let open = palette(0);
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, open.as_ptr(), open.len());
        assert_eq!(page.state, DONE);
        let colors = || {
            crate::with_page_snapshot(page.id, |s| {
                (
                    s.resources,
                    s.layout.theme.token("surface"),
                    s.layout.theme.token("background"),
                )
            })
            .unwrap()
        };
        let (revision, first, background) = colors();
        assert_eq!(first, [0., 0., 1., 1.]);
        assert_eq!(background, [1.; 4]);
        let invalid = palette(2);
        assert_eq!(
            loom_page_refresh_environment(page.id, invalid.as_ptr(), invalid.len()).state,
            REFUSED
        );
        assert_eq!(colors().0, revision);
        let refresh = palette(1);
        frame(loom_page_refresh_environment(
            page.id,
            refresh.as_ptr(),
            refresh.len(),
        ));
        assert_eq!(colors(), (revision + 1, [1., 0., 1., 1.], background));
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn opening_source_answers_follow_arguments_and_notify_the_document() {
        let doc = [
            76, 79, 79, 77, 4, 0, 6, 0, 6, 112, 101, 114, 105, 111, 100, 5, 116, 105, 99, 107, 115,
            4, 115, 101, 101, 110, 8, 116, 105, 109, 101, 46, 110, 111, 119, 6, 99, 104, 97, 110,
            103, 101, 0, 3, 1, 3, 2, 2, 3, 0, 3, 3, 0, 1, 4, 3, 1, 1, 0, 3, 2, 0, 0, 5, 2, 6, 5, 1,
            1, 1, 1, 1, 7, 1, 1, 0, 2, 2, 0, 1, 17, 0, 2, 10, 0, 3, 60, 11, 0, 3, 60, 0, 0, 1, 5,
            1, 0, 1, 1, 0, 1, 0, 7, 0,
        ];
        let name = |s: &str| {
            let mut bytes = vec![5];
            bytes.extend((s.len() as u32).to_le_bytes());
            bytes.extend(s.as_bytes());
            bytes
        };
        let binding = list(&[name("time.now"), int(2), int(0), int(0), int(1)]);
        let answer = |period, value| {
            list(&[
                name("source"),
                name("time.now"),
                list(&[int(period)]),
                int(value),
            ])
        };
        let cfg = packet(list(&[binding]), list(&[answer(2, 32), answer(1, 19)]));
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        let state = || crate::with_page_snapshot(page.id, |s| s.session.state().to_vec()).unwrap();
        let turn = |event| {
            let batch = packet(list(&[event]), list(&[]));
            frame(loom_page_step(page.id, batch.as_ptr(), batch.len()));
        };
        use loom_runtime::model::Value::Int;
        assert_eq!(state(), [Int(1), Int(19), Int(19)]);
        turn(list(&[int(0), int(0), int(2)]));
        assert_eq!(state(), [Int(2), Int(19), Int(19)]);
        turn(list(&[int(4), int(1), int(2), int(42)]));
        assert_eq!(state(), [Int(2), Int(42), Int(42)]);
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn list_deltas_and_source_handlers_cross_the_same_page_turn() {
        let doc = [
            76, 79, 79, 77, 6, 0, 6, 0, 4, 114, 111, 119, 115, 4, 114, 101, 115, 116, 4, 116, 105,
            99, 107, 8, 116, 105, 109, 101, 46, 110, 111, 119, 8, 114, 101, 99, 101, 105, 118, 101,
            100, 1, 1, 2, 0, 2, 1, 8, 0, 6, 0, 3, 3, 0, 1, 4, 1, 1, 2, 0, 1, 1, 4, 5, 1, 0, 1, 17,
            0, 2, 10, 0, 3, 60, 11, 0, 3, 60, 0, 0, 1, 5, 1, 0, 1, 1, 0, 0, 7, 0, 0,
        ];
        let string = |s: &str| {
            let mut v = vec![5];
            v.extend((s.len() as u32).to_le_bytes());
            v.extend(s.as_bytes());
            v
        };
        let binding = list(&[string("time.now"), int(2), int(0), int(0), int(2)]);
        let cfg = packet(list(&[binding]), list(&[]));
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        let generation = crate::with_page_snapshot(page.id, |s| match s.session.effects()[0] {
            loom_runtime::host::Effect::Subscribe { generation, .. } => generation as i64,
            _ => panic!("expected subscription"),
        })
        .unwrap();
        let delta = |ops: &[Vec<u8>]| list(&[int(7), int(0), string("rest"), vec![0], list(ops)]);
        let handler = |n| list(&[int(8), int(1), int(n), string("received"), list(&[int(42)])]);
        let send = |events: &[Vec<u8>]| {
            let commands = packet(list(events), list(&[]));
            loom_page_step(page.id, commands.as_ptr(), commands.len())
        };
        let insert = list(&[int(0), int(0), string("row")]);
        let invalid = list(&[int(2), string("row"), int(0), vec![0]]);
        assert_eq!(send(&[delta(&[insert.clone(), invalid])]).state, REFUSED);
        let result = frame(send(&[delta(&[insert]), handler(generation)]));
        assert!(result.windows(8).any(|s| s == b"received"));
        let state = crate::with_page_snapshot(page.id, |s| {
            let values = s.session.values();
            let loom_runtime::model::Value::Record(id) = s.session.state()[0] else {
                panic!()
            };
            let (_, fields) = values.record(id).unwrap();
            let loom_runtime::model::Value::List(rows) = fields[0] else {
                panic!()
            };
            values
                .list(rows)
                .unwrap()
                .iter()
                .map(|&v| values.text(v).unwrap())
                .collect::<Vec<_>>()
        })
        .unwrap();
        assert_eq!(state, ["row"]);
        let stale = send(&[handler(generation + 1)]);
        assert_eq!((stale.id, stale.state), (0, DONE));
        let packet = [b"LPS1".to_vec(), packed(&[string("send"), int(1), handler(generation + 1)])].concat();
        let stale = crate::page::step(page.id, Some(&packet), crate::page::Output::Advance);
        assert_eq!((stale.id, stale.state, stale.reason), (0, REFUSED, 3));
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn a_host_turn_returns_only_scheduling_and_effects_and_reuses_an_idle_frame() {
        let doc = [
            76, 79, 79, 77, 4, 0, 4, 0, 5, 99, 111, 117, 110, 116, 12, 115, 99, 114, 101, 101, 110,
            82, 101, 115, 117, 108, 116, 4, 115, 105, 122, 101, 0, 1, 1, 3, 40, 0, 2, 1, 1, 0, 1,
            2, 0, 1, 2, 0, 0, 1, 4, 2, 1, 0, 1, 17, 0, 2, 10, 1, 0, 11, 0, 3, 40, 0, 0, 1, 3, 1, 0,
            0, 7, 0,
        ];
        let cfg = packet(list(&[]), list(&[]));
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        let read = |answer: LoomBridgeAnswer| {
            assert_eq!(answer.state, DONE);
            let mut bytes = vec![0; answer.length];
            assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(answer.id));
            bytes
        };
        let initial = read(loom_page_turn(page.id, std::ptr::null(), 0));
        assert!(initial.starts_with(b"LPH1"));
        assert_eq!(&initial[28..], &[0; 6]);
        let mut handler = vec![5, 4, 0, 0, 0];
        handler.extend(b"size");
        let turn = packet(
            list(&[list(&[int(1), handler, list(&[int(52)])])]),
            list(&[]),
        );
        let next = read(loom_page_turn(page.id, turn.as_ptr(), turn.len()));
        let mut effects = vec![1, 0, 0, 0, 3, 12, 0, 0, 0];
        effects.extend(b"screenResult");
        effects.extend(1u32.to_le_bytes());
        effects.extend(int(52));
        assert_eq!(&next[30..], effects);
        let display = frame(loom_page_frame(page.id));
        assert_eq!(&display[4..30], &next[4..30]);
        let mut idle = b"LPI0".to_vec();
        idle.extend(0f64.to_le_bytes());
        let idle = loom_page_turn(page.id, idle.as_ptr(), idle.len());
        assert_eq!((idle.id, idle.length, idle.state), (0, 0, DONE));
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn a_host_action_changes_the_live_session_before_the_next_display() {
        let doc = document();
        let cfg = packet(list(&[]), list(&[list(&[int(0), int(40)])]));
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        let transact = |args: &[Vec<u8>]| {
            let mut data = b"LPS1LPI1".to_vec();
            data.extend(list(args));
            let result = loom_page_advance(page.id, data.as_ptr(), data.len());
            assert_eq!(result.state, DONE);
            let mut bytes = vec![0; result.length];
            assert!(loom_bridge_read(result.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(result.id));
            bytes
        };
        let label = |word: &[u8; 4]| [b"\x05\x04\0\0\0".as_slice(), word].concat();
        let read = || transact(&[label(b"read"), int(0)]);
        let send = |event| transact(&[label(b"send"), int(1), event]);
        let revision = || crate::with_page_snapshot(page.id, |s| s.revision).unwrap();
        let first = revision();
        assert_eq!(read(), int(40));
        let changed = send(list(&[int(9), int(0), list(&[])]));
        assert_eq!(&changed[12..], &[1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
        let next = read();
        assert_ne!(next, int(40));
        assert_eq!(revision(), first);
        let unchanged = send(list(&[int(0), int(0), next.clone()]));
        assert_eq!(&unchanged[12..], &[0; 8]);
        let empty = packet(list(&[]), list(&[]));
        frame(loom_page_step(page.id, empty.as_ptr(), empty.len()));
        assert_ne!(revision(), first);
        assert_eq!(next, read());
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn page_replies_separate_a_miss_busy_stale_malformed_and_empty() {
        let doc = document();
        let cfg = packet(list(&[]), list(&[]));
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        let ask = |p: &[u8]| loom_page_observe(page.id, p.as_ptr(), p.len());
        let refused = |answer: LoomBridgeAnswer, reason| {
            assert_eq!((answer.state, answer.reason, answer.id, answer.length), (REFUSED, reason, 0, 0));
        };
        let empty = packed(&[b"\x05\x0a\0\0\0glideOwner".to_vec()]);
        let scope = packed(&[b"\x05\x05\0\0\0scope".to_vec()]);
        let original = read(ask(&scope));
        let step = |data: &[u8]| loom_page_step(page.id, data.as_ptr(), data.len());
        crate::with_page_snapshot(page.id, |_| {
            refused(ask(&empty), 2);
            refused(step(&cfg), 2);
        }).unwrap();
        let mut edit = packet(list(&[list(&[int(0), int(0), int(91)])]), list(&[]));
        edit.push(0);
        refused(step(&edit), 5);
        refused(step(&[b"LPI0".as_slice(), &f64::NAN.to_le_bytes()].concat()), 5);
        assert_eq!(read(ask(&scope)), original);
        assert!(read(ask(&empty)).is_empty());
        refused(ask(&packed(&[b"\x05\x05\0\0\0frame".to_vec(), b"\x05\x04\0\0\0gone".to_vec()])), 1);
        assert!(loom_bridge_free(page.id));
        refused(ask(&scope), 3);
        refused(step(&cfg), 3);
    }

    #[test]
    fn host_observations_share_the_frame_revision_and_preserve_page_state() {
        let doc = document();
        let cfg = packet(list(&[]), list(&[list(&[int(0), int(40)])]));
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        let observe = |slots: &[Vec<u8>]| {
            let mut request = b"LPI1".to_vec();
            request.extend(list(&[vec![2], list(slots)]));
            loom_page_observe(page.id, request.as_ptr(), request.len())
        };
        let read = || {
            let ans = observe(&[int(0)]);
            assert_eq!(ans.state, DONE);
            let mut data = vec![0; ans.length];
            assert!(loom_bridge_read(ans.id, data.as_mut_ptr(), data.len()));
            assert!(loom_bridge_free(ans.id));
            data
        };
        let first = read();
        assert!(first.starts_with(b"LPO1"));
        assert!(first.ends_with(&int(40)));
        assert_eq!(observe(&[int(-1)]).state, REFUSED);
        assert_eq!(read(), first);
        let update = packet(list(&[list(&[int(0), int(0), int(51)])]), list(&[]));
        frame(loom_page_step(page.id, update.as_ptr(), update.len()));
        let next = read();
        assert!(next.ends_with(&int(51)));
        assert_ne!(first[4..12], next[4..12]);
        assert!(loom_bridge_free(page.id));
        assert_eq!(observe(&[]).state, REFUSED);
    }

    #[test]
    fn pages_share_a_language_table_and_can_switch_independently() {
        let doc = [
            76, 79, 79, 77, 4, 0, 3, 0, 4, 110, 97, 109, 101, 5, 84, 105, 116, 108, 101, 0, 1, 1,
            5, 2, 0, 1, 2, 1, 0, 9, 13, 1, 0, 1, 17, 0, 1, 48, 1, 0, 0, 0, 0, 0, 7, 0,
        ];
        let table = |translation: &str| {
            let mut bytes = b"LPI1".to_vec();
            bytes.extend_from_slice(&[7, 1, 0, 0, 0, 5, 0, 0, 0]);
            bytes.extend_from_slice(b"Title");
            bytes.push(5);
            bytes.extend_from_slice(&(translation.len() as u32).to_le_bytes());
            bytes.extend_from_slice(translation.as_bytes());
            let answer = loom_page_translations(bytes.as_ptr(), bytes.len());
            assert_eq!(answer.state, DONE);
            answer.id
        };
        let table_id = table("Chats");
        let mut cfg = packet(list(&[]), list(&[]));
        cfg[5..9].copy_from_slice(&7u32.to_le_bytes());
        cfg.extend(list(&[]));
        cfg.extend(list(&[]));
        cfg.extend(int(table_id as i64));
        let open = || loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        let first = open();
        let second = open();
        assert_eq!((first.state, second.state), (DONE, DONE));
        assert!(loom_bridge_free(table_id));
        assert_eq!(open().state, REFUSED);
        let in_language = |id, expected: &[u8]| {
            frame(loom_page_frame(id))
                .windows(expected.len())
                .any(|w| w == expected)
        };
        assert!(in_language(first.id, b"Chats"));
        let other = table("Discussions");
        let mut refresh = packet(list(&[]), list(&[]));
        refresh[5..9].copy_from_slice(&5u32.to_le_bytes());
        refresh.extend(int(other as i64));
        let updated = frame(loom_page_refresh_environment(
            first.id,
            refresh.as_ptr(),
            refresh.len(),
        ));
        assert!(updated.windows(11).any(|w| w == b"Discussions"));
        assert!(loom_bridge_free(other));
        assert!(in_language(second.id, b"Chats"));
        assert!(loom_bridge_free(first.id) && loom_bridge_free(second.id));
    }

    #[test]
    fn native_number_fields_survive_open_and_can_be_supplied_with_a_state_change() {
        let doc = [
            0x4c, 0x4f, 0x4f, 0x4d, 7, 0, 2, 0, 1, 0x6e, 0, 0, 1, 1, 3, 0x8e, 0xda, 0x96, 1, 0, 1,
            2, 1, 0, 9, 55, 1, 0, 1, 17, 0, 1, 48, 1, 0, 0, 0, 0, 0, 7, 0, 0,
        ];
        let format_row = |n, value: &str| {
            let mut text = vec![5];
            text.extend_from_slice(&(value.len() as u32).to_le_bytes());
            text.extend_from_slice(value.as_bytes());
            list(&[int(55), list(&[int(n)]), list(&[text])])
        };
        let extended = |events, formats| {
            let mut bytes = packet(events, list(&[]));
            bytes[5..9].copy_from_slice(&6u32.to_le_bytes());
            bytes.extend(list(&[]));
            bytes.extend(formats);
            bytes
        };
        let cfg = extended(list(&[]), list(&[]));
        let req = loom_page_requirements(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(req.state, DONE);
        let mut query = vec![0; req.length];
        assert!(loom_bridge_read(req.id, query.as_mut_ptr(), query.len()));
        assert!(loom_bridge_free(req.id));
        let mut expected = b"LPB1\x01\0\0\0\x37\x01\0\0\0".to_vec();
        expected.extend(int(1234567));
        assert_eq!(query, expected);
        let cfg = extended(list(&[]), list(&[format_row(1234567, "1,234,567")]));
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        drop(cfg);
        let initial = frame(loom_page_frame(page.id));
        assert!(initial.windows(9).any(|v| v == b"1,234,567"));
        let set = list(&[list(&[int(0), int(0), int(7654321)])]);
        let row = format_row(7654321, "7,654,321");
        let invalid = extended(set.clone(), list(&[row.clone(), row.clone()]));
        let rejected = loom_page_step(page.id, invalid.as_ptr(), invalid.len());
        assert_eq!(rejected.state, REFUSED);
        assert_eq!(initial, frame(loom_page_frame(page.id)));
        let update = extended(set, list(&[row]));
        let changed = frame(loom_page_step(page.id, update.as_ptr(), update.len()));
        assert!(changed.windows(9).any(|v| v == b"7,654,321"));
        let refreshed = packet(list(&[]), list(&[format_row(7654321, "7.654.321")]));
        let refreshed = frame(loom_page_refresh_environment(
            page.id,
            refreshed.as_ptr(),
            refreshed.len(),
        ));
        assert!(refreshed.windows(9).any(|v| v == b"7.654.321"));
        assert!(!refreshed.windows(9).any(|v| v == b"7,654,321"));
        assert!(loom_bridge_free(page.id));
    }

    #[test]
    fn a_preparation_batch_can_supply_a_native_library_reply() {
        let hex = "4c4f4f4d09000600086d656173757265640c746578742e6d65617375726501330473697a6507236666303030300000010100010202080005030003160c01040d000200030004000302060d040005030003160c01040d00020101000001011100040a01000b000318110005050b070000000000070000";
        let doc: Vec<_> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let surface = list(&[
            int(90),
            int(60),
            int(0),
            int(1),
            int(1),
            int(0),
            vec![0],
            int(0),
        ]);
        let base = [surface, list(&[]), list(&[]), list(&[])];
        let packed = |fields: &[Vec<u8>]| {
            let mut data = b"LPI1".to_vec();
            data.extend(list(fields));
            data
        };
        let answer = |cfg: &[u8]| {
            let answer =
                loom_page_requirements(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
            assert_eq!(answer.state, DONE);
            let mut bytes = vec![0; answer.length];
            assert!(loom_bridge_read(answer.id, bytes.as_mut_ptr(), bytes.len()));
            assert!(loom_bridge_free(answer.id));
            bytes
        };
        let request = answer(&packed(&base));
        assert_eq!(&request[..8], b"LPQ1\x01\x00\x00\x00");
        let mut fields = base.to_vec();
        let mut name = vec![5];
        name.extend(&request[8..24]);
        let mut args = vec![6];
        args.extend(&request[24..]);
        fields.push(list(&[list(&[
            name,
            args,
            list(&[int(12), int(15), int(1)]),
        ])]));
        let cfg = packed(&fields);
        assert_eq!(answer(&cfg), b"LPM1\0\0\0\0");
        let page = loom_page_open(doc.as_ptr(), doc.len(), 2, cfg.as_ptr(), cfg.len());
        assert_eq!(page.state, DONE);
        drop(cfg);
        assert!(
            crate::with_page_snapshot(page.id, |s| {
                assert!(matches!(
                    s.session.state()[0],
                    loom_runtime::model::Value::List(_)
                ));
                assert_eq!(loom_page_frame(page.id).state, REFUSED);
                assert!(crate::with_page_snapshot(page.id, |_| ()).is_none());
            })
            .is_some()
        );
        assert!(loom_bridge_free(page.id));
        assert!(crate::with_page_snapshot(page.id, |_| ()).is_none());
    }

    #[test]
    fn a_c_page_keeps_its_state_across_events_and_rejects_bad_packets() {
        for access in [0, 2] {
            let config = packet(list(&[]), list(&[]));
            let doc = document();
            let page = loom_page_open(
                doc.as_ptr(),
                doc.len(),
                access,
                config.as_ptr(),
                config.len(),
            );
            assert_eq!(page.state, DONE);
            let vectors = loom_page_vectors(page.id);
            assert_eq!(vectors.state, DONE);
            let mut table = vec![0; vectors.length];
            assert!(loom_bridge_read(
                vectors.id,
                table.as_mut_ptr(),
                table.len()
            ));
            assert_eq!(table, b"LPV1\0\0\0\0");
            assert!(loom_bridge_free(vectors.id));
            drop(doc);
            let first = frame(loom_page_frame(page.id));
            let mut idle = b"LPI0".to_vec();
            idle.extend_from_slice(&0f64.to_le_bytes());
            let same = loom_page_step(page.id, idle.as_ptr(), idle.len());
            assert_eq!((same.id, same.length, same.state), (0, 0, DONE));
            let change = packet(list(&[list(&[int(0), int(0), int(36)])]), list(&[]));
            assert_eq!(
                loom_page_step(page.id, change.as_ptr(), change.len() - 1).state,
                REFUSED
            );
            let next = frame(loom_page_step(page.id, change.as_ptr(), change.len()));
            assert_eq!(first[4..12], next[4..12]);
            assert_ne!(first[12..20], next[12..20]);
            assert_ne!(first[30..], next[30..]);
            assert_eq!(next, frame(loom_page_frame(page.id)));
            let change = packet(list(&[list(&[int(0), int(0), int(47)])]), list(&[]));
            let advanced = loom_page_advance(page.id, change.as_ptr(), change.len());
            assert_eq!((advanced.id, advanced.length, advanced.state), (0, 0, DONE));
            assert_eq!(
                crate::with_page_snapshot(page.id, |s| s.session.state()[0]),
                Some(loom_runtime::model::Value::Int(47))
            );
            assert!(loom_bridge_free(page.id));
            assert_eq!(loom_page_frame(page.id).state, REFUSED);
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_quote_slice(
    width: usize,
    height: usize,
    w: f64,
    h: f64,
    radius: f64,
    line: f64,
    title: f64,
    fill: u32,
    header: u32,
    tint: u32,
    secondary: u64,
    tertiary: u64,
    x: f64, y: f64, wide: f64, tall: f64,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| {
        crate::picture::quote_slice(width, height, [w, h], radius, line, title, fill, header, tint, secondary, tertiary, [x, y, wide, tall])
    }))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_vector(
    width: usize,
    height: usize,
    current: u32,
    tint: u64,
    vector: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(vector, length, |source| {
            crate::bytes(|| crate::picture::vector(width, height, current, tint, source?))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_png(
    rows: crate::picture::Rows,
    rgba: bool,
    pixels: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(pixels, length, |data| {
            crate::bytes(|| {
                loom_wire_bytes::encode_png_rows(
                    u32::try_from(rows.width).ok()?,
                    u32::try_from(rows.height).ok()?,
                    rows.stride,
                    data?,
                    rgba,
                )
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_bgra(
    width: usize,
    height: usize,
    stride: usize,
    pixels: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(pixels, length, |pixels| {
            crate::picture::upload(width, height, stride, pixels)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_draw(
    width: usize,
    height: usize,
    opaque: bool,
    program: *const f64,
    count: usize,
    images: *const u64,
    image_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        picture_program(
            crate::picture::Destination::Empty(width, height),
            opaque,
            program,
            count,
            images,
            image_count,
        )
    })
}

fn picture_program(
    destination: crate::picture::Destination,
    opaque: bool,
    program: *const f64,
    count: usize,
    images: *const u64,
    image_count: usize,
) -> LoomBridgeAnswer {
    lend(program, count, |program| {
        lend(images, image_count, |images| {
            crate::picture::draw(
                destination,
                opaque,
                if count == 0 { Some(&[]) } else { program },
                if image_count == 0 { Some(&[]) } else { images },
            )
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_paint(
    id: u64,
    opaque: bool,
    clip: crate::picture::ClipBounds,
    mask: *const f32,
    mask_count: usize,
    program: *const f64,
    count: usize,
    images: *const u64,
    image_count: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(mask, mask_count, |mask| {
            if mask_count != 0 && mask.is_none() {
                return FAILED_ANSWER;
            }
            picture_program(
                crate::picture::Destination::Clipped(id, clip, mask.filter(|_| mask_count > 0)),
                opaque,
                program,
                count,
                images,
                image_count,
            )
        })
    })
}

fn readable_empty<T>(data: *const T, count: usize) -> *const T {
    if count == 0 {
        NonNull::dangling().as_ptr()
    } else {
        data
    }
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_draw_into(
    rows: crate::picture::Rows,
    opaque: bool,
    program: *const f64,
    count: usize,
    images: *const u64,
    image_count: usize,
    output: *mut u8,
    length: usize,
) -> bool {
    guard(false, || {
        rows.holds(length)
            && fill_from_two(
                (readable_empty(program, count), count),
                (readable_empty(images, image_count), image_count),
                (output, length),
                |program, ids, cleared| {
                    crate::picture::with_images(ids, |images| {
                        rows.draw(opaque, program, images, cleared)
                    })
                    .unwrap_or(false)
                },
            ) == DONE
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_draw_one(
    rows: crate::picture::Rows,
    opaque: bool,
    program: *const f64,
    count: usize,
    source: crate::picture::Rows,
    pixels: *const u8,
    pixel_count: usize,
    output: *mut u8,
    length: usize,
) -> bool {
    guard(false, || {
        rows.holds(length)
            && source.holds(pixel_count)
            && fill_from_two(
                (readable_empty(program, count), count),
                (pixels, pixel_count),
                (output, length),
                |program, pixels, cleared| {
                    loom_render::picture::PictureImage::new(
                        pixels,
                        source.width,
                        source.height,
                        source.stride,
                    )
                    .is_some_and(|image| rows.draw(opaque, program, &[image], cleared))
                },
            ) == DONE
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_coverage(
    width: usize,
    height: usize,
    even_odd: bool,
    program: *const f64,
    count: usize,
    output: *mut f32,
    length: usize,
) -> bool {
    guard(false, || {
        use loom_render::picture::PictureBitmap;
        let size = [width, height];
        if PictureBitmap::byte_count(size).map(|n| n / 4) != Ok(length) {
            return false;
        }
        let program = readable_empty(program, count);
        fill(program, count, output, length, |program, output| {
            let Ok(values) = PictureBitmap::coverage(size, even_odd, program) else {
                return false;
            };
            output.copy_from_slice(&values);
            true
        }) == DONE
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_read(id: u64, output: *mut u8, length: usize) -> bool {
    guard(false, || {
        let Some(bitmap) = find::<loom_render::picture::PictureBitmap>(id) else {
            return false;
        };
        let pixels = bitmap.bgra();
        pixels.len() == length && fill(pixels.as_ptr(), length, output, length, read) == DONE
    })
}

#[cfg(test)]
mod picture_tests {
    use super::*;

    #[test]
    fn immediate_pictures_write_padded_rows_and_refuse_aliases() {
        use crate::picture::Rows;
        let rows = Rows {
            width: 1,
            height: 2,
            stride: 8,
        };
        let mut result = [9; 16];
        assert!(loom_picture_draw_into(
            rows,
            true,
            null(),
            0,
            null(),
            0,
            result.as_mut_ptr(),
            16
        ));
        assert_eq!(
            result,
            [0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255]
        );
        assert!(!loom_picture_draw_one(
            rows,
            false,
            null(),
            0,
            rows,
            result.as_ptr(),
            16,
            result.as_mut_ptr(),
            16
        ));
        assert!(!loom_picture_draw_into(
            rows,
            false,
            null(),
            0,
            null(),
            0,
            result.as_mut_ptr(),
            8
        ));
        let bgra = [5; 16];
        assert!(loom_picture_draw_one(
            rows,
            false,
            null(),
            0,
            rows,
            bgra.as_ptr(),
            16,
            result.as_mut_ptr(),
            16
        ));
        assert_eq!(result, [0; 16]);
    }

    #[test]
    fn joined_picture_masks_preserve_fractional_edges_and_winding() {
        let place = [1., 0., 0., 1., 0., 0.];
        let bounds = [0.25, 0., 2., 1., 1.125, 0.5, 1.75, 1.];
        let mut shape = Vec::from(place);
        shape.extend(place);
        shape.push(0.);
        shape.extend(bounds);
        shape.extend(&bounds[..4]);
        let mut coverage = [0.; 2];
        let draw = |program: &[f64], odd, values: &mut [f32]| {
            loom_picture_coverage(
                2,
                1,
                odd,
                program.as_ptr(),
                program.len(),
                values.as_mut_ptr(),
                values.len(),
            )
        };
        assert!(draw(&shape, false, &mut coverage));
        assert_eq!(coverage, [0.75, 1.]);
        shape.extend_from_within(..);
        assert!(draw(&shape, true, &mut coverage));
        assert_eq!(coverage, [0., 0.]);
        assert!(!draw(&shape, false, &mut coverage[..1]));
        assert!(!draw(&shape[..5], false, &mut coverage));
        assert!(loom_picture_coverage(
            2,
            1,
            false,
            null(),
            0,
            coverage.as_mut_ptr(),
            2
        ));
        assert_eq!(coverage, [0., 0.]);
    }

    #[test]
    fn incremental_paint_preserves_the_source_and_checks_mask_bounds() {
        let original = [0, 0, 0, 255, 0, 0, 0, 255];
        let start = loom_picture_bgra(2, 1, 8, original.as_ptr(), 8);
        let mut program = vec![0., 1., 1., 1., 1., 0., 0., 1.];
        for _ in 0..2 {
            program.extend([1., 0., 0., 1., 0., 0.]);
        }
        program.extend([0., 0., 0., 2., 1., 1., 0.5, 2., 1., 0., 0., 2., 1.]);
        let mask = [1.0, 0.5];
        let clip = crate::picture::ClipBounds {
            first_column: 1,
            end_column: 2,
            first_row: 0,
            end_row: 1,
            crisp: true,
        };
        let paint = |count| {
            loom_picture_paint(
                start.id,
                false,
                clip,
                mask.as_ptr(),
                count,
                program.as_ptr(),
                program.len(),
                std::ptr::null(),
                0,
            )
        };
        assert_eq!(paint(1).state, REFUSED);
        let painted = paint(2);
        assert_eq!(painted.state, DONE);
        let mut bytes = [0; 8];
        assert!(loom_picture_read(start.id, bytes.as_mut_ptr(), 8));
        assert_eq!(bytes, original);
        assert!(loom_picture_read(painted.id, bytes.as_mut_ptr(), 8));
        assert_eq!(bytes, [0, 0, 0, 255, 128, 0, 0, 255]);
        assert!(loom_bridge_free(start.id));
        assert!(loom_bridge_free(painted.id));
    }

    #[test]
    fn pictures_have_typed_lifetimes_and_packed_rows() {
        let bgra = [3, 2, 1, 4, 9, 9, 7, 6, 5, 8, 9, 9];
        let image = loom_picture_bgra(1, 2, 6, bgra.as_ptr(), bgra.len());
        assert_eq!((image.state, image.length), (DONE, 8));
        let mut packed = [0; 8];
        assert!(loom_picture_read(
            image.id,
            packed.as_mut_ptr(),
            packed.len()
        ));
        assert_eq!(packed, [3, 2, 1, 4, 7, 6, 5, 8]);
        let blank = loom_picture_draw(1, 1, true, std::ptr::null(), 0, &image.id, 1);
        assert_eq!(blank.state, DONE);
        assert!(loom_bridge_free(image.id));
        assert!(!loom_picture_read(
            image.id,
            packed.as_mut_ptr(),
            packed.len()
        ));
        assert_eq!(
            loom_picture_draw(1, 1, false, std::ptr::null(), 0, &image.id, 1).state,
            REFUSED
        );
        assert!(!loom_picture_read(
            blank.id,
            packed.as_mut_ptr(),
            packed.len()
        ));
        assert!(loom_picture_read(blank.id, packed.as_mut_ptr(), 4));
        assert_eq!(&packed[..4], &[0, 0, 0, 255]);
        assert!(loom_bridge_free(blank.id));
        assert_eq!(
            loom_picture_draw(8193, 1, false, std::ptr::null(), 0, std::ptr::null(), 0).state,
            REFUSED
        );
    }
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_host_frame(
    frame: crate::picture_layer::Rect,
    ax: f64,
    ay: f64,
    transform: crate::picture_layer::Transform,
    dx: f64,
    dy: f64,
    played: crate::picture_layer::Rect,
) -> crate::picture_layer::Rect {
    loom_render::picture_layer::host::motion(frame.into(), [ax, ay], transform.into(), [dx, dy], played.into()).1.into()
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_host_view(
    own: crate::picture_layer::Rect,
    frame: crate::picture_layer::Rect,
    ax: f64,
    ay: f64,
    transform: crate::picture_layer::Transform,
    transforms: bool,
    played: crate::picture_layer::Rect,
    pressed: crate::picture_layer::Rect,
    slot: crate::picture_layer::Transform,
    follows: bool,
) -> crate::picture_layer::Rect {
    loom_render::picture_layer::host::HostPose {
        own: own.into(),
        frame: frame.into(),
        anchor: [ax, ay],
        transform: transform.into(),
        transforms,
        played: played.into(),
        pressed: pressed.into(),
        slot: follows.then(|| slot.into()),
    }.offset_and_scale().into()
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_host_fit(kind: u32, w: f64, h: f64, width: f64, height: f64) -> crate::picture_layer::Rect {
    loom_render::picture_layer::host::fitted(kind, [w, h], [width, height]).into()
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_host_align(frame: crate::picture_layer::Rect, scale: f64) -> crate::picture_layer::Rect {
    loom_render::picture_layer::host::whole(frame.into(), scale).into()
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_host_scale(requested: f64, width: f64, height: f64) -> f64 {
    loom_render::picture_layer::host::scale(requested, width, height).unwrap_or(0.)
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_host_area(
    host: u64,
    read: crate::picture_layer::host::Read,
    snapshot: bool,
    visible: crate::picture_layer::Rect,
    scale: f64,
) -> crate::picture_layer::host::Area {
    guard(Default::default(), || {
        crate::picture_layer::host::area(host, read, snapshot, visible, scale)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_host_draw(
    host: u64,
    read: crate::picture_layer::host::Read,
    draw: crate::picture_layer::host::Draw,
    canvas: u64,
    transform: crate::picture_layer::Transform,
    opacity: f32,
    capture: bool,
    snapshot: bool,
) -> bool {
    guard(false, || {
        crate::picture_layer::host::draw(host, read, draw, canvas, transform, opacity, capture, snapshot)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_tiles_open() -> LoomBridgeAnswer {
    guard(REFUSED_ANSWER, crate::picture_layer::tiles::open)
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_tiles_stale(id: u64) -> bool {
    guard(false, || crate::picture_layer::tiles::with(id, |t| t.stale()))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_tiles_invalidate(id: u64, whole: bool, rect: crate::picture_layer::Rect) {
    guard((), || crate::picture_layer::tiles::with(id, |t| t.invalidate((!whole).then(|| rect.into()))))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_tiles_prepare(id: u64, width: f64, height: f64, scale: f64, planned: bool, view: crate::picture_layer::Rect) {
    guard((), || crate::picture_layer::tiles::with(id, |t| t.prepare([width, height], scale, planned.then(|| view.into()))))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_tiles_next(id: u64) -> crate::picture_layer::tiles::Tile {
    guard(Default::default(), || crate::picture_layer::tiles::next(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_tiles_painted(id: u64, canvas: u64) {
    guard((), || crate::picture_layer::tiles::painted(id, canvas))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_tiles_read(id: u64, key: u64, out: *mut u8, length: usize) -> u32 {
    fill(no_input(), 0, out, length, |_, out| {
        crate::picture_layer::tiles::with(id, |t| t.read(key, out))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_open(frame: crate::picture_layer::Rect) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::picture_layer::open(frame))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_image(
    id: u64,
    image: u64,
    frame: crate::picture_layer::Rect,
    transform: crate::picture_layer::Transform,
    flags: u32,
    tint: u32,
    clip: crate::picture_layer::Corners,
) -> bool {
    guard(false, || {
        crate::picture_layer::image(id, image, frame, transform, flags, tint, clip)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_border(
    id: u64,
    transform: crate::picture_layer::Transform,
    outer: crate::picture_layer::Corners,
    width: f64,
    color: crate::picture_layer::Pixel,
) -> bool {
    guard(false, || {
        crate::picture_layer::border(id, transform, outer, width, color)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_image_color(
    id: u64,
    bitmap: u64,
    frame: crate::picture_layer::Rect,
    transform: crate::picture_layer::Transform,
    flags: u32,
    tint: crate::picture_layer::Pixel,
    clip: crate::picture_layer::Corners,
) -> bool {
    guard(false, || {
        crate::picture_layer::image_color(id, bitmap, frame, transform, flags, tint, clip)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_gradient(
    id: u64,
    transform: crate::picture_layer::Transform,
    clip: crate::picture_layer::Corners,
    line: crate::picture_layer::GradientLine,
    rgba: *const f32,
    components: usize,
    places: *const f64,
    stops: usize,
) -> bool {
    guard(false, || {
        lend(readable_empty(rgba, components), components, |colors| {
            lend(readable_empty(places, stops), stops, |places| {
                colors.zip(places).is_some_and(|(colors, places)| {
                    crate::picture_layer::gradient(id, transform, clip, line, colors, places)
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_path(
    id: u64,
    transform: crate::picture_layer::Transform,
    style: crate::picture_layer::PathStyle,
    program: *const f64,
    count: usize,
) -> bool {
    guard(false, || {
        lend(readable_empty(program, count), count, |program| {
            program.is_some_and(|p| crate::picture_layer::path(id, transform, style, p))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_corners(
    id: u64,
    transform: crate::picture_layer::Transform,
    clip: crate::picture_layer::Corners,
) -> bool {
    guard(false, || crate::picture_layer::corners(id, transform, clip))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_group(id: u64, operation: u32, opacity: f32) -> bool {
    guard(false, || {
        crate::picture_layer::group(id, operation, opacity)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_copy(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::picture_layer::copy(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_mask(id: u64, data: *const f64, length: usize) -> bool {
    guard(false, || {
        lend(data, length, |data| {
            data.is_some_and(|runs| crate::picture_layer::mask(id, runs))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_keep_round(
    id: u64,
    inverse: crate::picture_layer::Transform,
    unit: f64,
    clip: crate::picture_layer::Corners,
) -> bool {
    guard(false, || {
        crate::picture_layer::keep_round(id, inverse, unit, clip)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_read(id: u64, out: *mut u8, length: usize) -> u32 {
    fill(no_input(), 0, out, length, |_, out| {
        crate::picture_layer::read(id, out)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_clear(id: u64) -> bool {
    guard(false, || crate::picture_layer::clear(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_combine(
    id: u64,
    other: u64,
    operation: u32,
    opacity: f32,
    rect: crate::picture_layer::Rect,
) -> bool {
    guard(false, || {
        crate::picture_layer::combine(id, other, operation, opacity, rect)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_ink_state(id: u64, operation: u32, value: f64, color: crate::picture_layer::Pixel) -> bool {
    guard(false, || crate::picture_layer::context::state(id, operation, value, color))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_ink_transform(id: u64, transform: crate::picture_layer::Transform) -> bool {
    guard(false, || crate::picture_layer::context::transform(id, transform))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_ink_bounds(id: u64) -> crate::picture_layer::context::Bounds {
    guard(Default::default(), || crate::picture_layer::context::bounds(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_ink_shape(
    id: u64,
    operation: u32,
    kind: u32,
    frame: crate::picture_layer::Rect,
    width: f64,
    numbers: *const f64,
    count: usize,
) -> bool {
    guard(false, || {
        lend(readable_empty(numbers, count), count, |path| {
            path.is_some_and(|path| crate::picture_layer::context::shape(id, operation, kind, frame, width, path))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_pixels(
    id: u64,
    rows: crate::picture::Rows,
    pixels: *const u8,
    length: usize,
    frame: crate::picture_layer::Rect,
    transform: crate::picture_layer::Transform,
    flags: u32,
    tint: crate::picture_layer::Pixel,
    clip: crate::picture_layer::Corners,
) -> bool {
    guard(false, || {
        lend(pixels, length, |bytes| {
            bytes
                .and_then(|data| {
                    loom_pixels::Image::new(data, rows.width, rows.height, rows.stride)
                })
                .is_some_and(|image| {
                    crate::picture_layer::image_pixels(
                        id, image, frame, transform, flags, tint, clip,
                    )
                })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_ink_image(
    id: u64,
    rows: crate::picture::Rows,
    pixels: *const u8,
    length: usize,
    operation: u32,
    frame: crate::picture_layer::Rect,
) -> bool {
    guard(false, || {
        lend(pixels, length, |bytes| {
            bytes
                .and_then(|data| {
                    loom_pixels::Image::new(data, rows.width, rows.height, rows.stride)
                })
                .is_some_and(|image| {
                    crate::picture_layer::context::image(id, image, operation, frame)
                })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_coverage(
    rect: crate::picture_layer::Rect,
    even_odd: bool,
    points: *const f64,
    count: usize,
    out: *mut f32,
    length: usize,
) -> u32 {
    fill(points, count, out, length, |points, out| {
        crate::picture_layer::coverage(rect, even_odd, points, out)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_picture_layer_bitmap(id: u64) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::picture_layer::bitmap(id))
}

#[unsafe(no_mangle)]
extern "C" fn loom_clock_timeline_new() -> u64 {
    guard(0, clock::create)
}

#[unsafe(no_mangle)]
extern "C" fn loom_clock_timeline_free(handle: u64) -> bool {
    guard(false, || clock::destroy(handle))
}

border! {
    fill loom_clock_timeline_step = clock::step;
}

#[unsafe(no_mangle)]
extern "C" fn loom_glass_program(
    words: *const u64,
    count: usize,
    pixels: *const u8,
    length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(words, count, |words| {
            lend(pixels, length, |pixels| glass::build(words, pixels))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_reel_show(element: u64, name: *const u8, length: usize, width: u32, height: u32, is_shown: bool, is_reduced: bool, numbers: *mut u64, count: usize) -> LoomReel {
    guard(LoomReel::default(), || {
        if count == 0 || overlaps(name, length, numbers, count) {
            return LoomReel::default();
        }
        lend(name, length, |name| {
            lend_mut(numbers, count, |numbers| {
                let (Some(Ok(name)), Some(numbers)) = (name.map(std::str::from_utf8), numbers) else { return LoomReel::default() };
                reels::show(element, name, width, height, is_shown, is_reduced, numbers)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_reel_forget(element: u64) {
    guard((), || reels::forget(element));
}

#[unsafe(no_mangle)]
extern "C" fn loom_reel_take_ask(key: *mut u8, length: usize) -> LoomReelAsk {
    guard(LoomReelAsk::default(), || lend_mut(key, length, |key| key.map(reels::take_ask).unwrap_or_default()))
}

#[unsafe(no_mangle)]
extern "C" fn loom_reel_opened(key: *const u8, length: usize, width: u32, height: u32, frames: usize, rate: u32, tintable: bool) {
    guard((), || {
        lend(key, length, |key| {
            let info = (frames > 0).then_some(loom_motion::FrameInfo { width, height, frames, rate, tintable });
            if let Some(key) = key {
                reels::opened(key, info);
            }
        })
    });
}

#[unsafe(no_mangle)]
extern "C" fn loom_reel_delivered(request: u64, row_bytes: usize, bytes: *const u8, length: usize, numbers: *mut u64, count: usize) -> bool {
    guard(false, || {
        if count == 0 || overlaps(bytes, length, numbers, count) {
            return false;
        }
        lend(bytes, length, |bytes| {
            lend_mut(numbers, count, |numbers| {
                let (Some(bytes), Some(numbers)) = (bytes, numbers) else { return false };
                reels::delivered(request, row_bytes, bytes, numbers)
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_reel_failed(request: u64) {
    guard((), || reels::failed(request));
}

#[unsafe(no_mangle)]
extern "C" fn loom_reel_released(numbers: *mut u64, count: usize) -> usize {
    guard(0, || lend_mut(numbers, count, |numbers| numbers.map(reels::released).unwrap_or_default()))
}

#[cfg(test)]
mod spelling_tests {
    use super::*;
    use std::ptr::{null, null_mut};

    #[test]
    fn dictionary_tags_choose_one_script_and_preserve_character_boundaries() {
        let read = |s: &str, tag| loom_spelling_script(s.as_ptr().cast(), s.len(), tag);
        assert_eq!(read("sR-LATIN-rs", true), 0);
        assert_eq!(read("el_Mong_Cyrl_Arab_Latn", true), 0);
        assert_eq!(read("el_Mong_Arab_cyrL", true), 2);
        assert_eq!(read("el_Mong_Arab", true), 5);
        assert_eq!(read("mn-Mong", true), u8::MAX);
        assert_eq!(read("___el--GR", true), 1);
        assert_eq!(read("ru-\u{301}", true), 0);
        assert_eq!(read("ru-🇺🇸", true), 2);
        assert_eq!(read("Ko", true), 16);
        assert_eq!(read("sr-Cyrl", false), 0);
        assert_eq!(read("sr-Cyrl", true), 2);
        assert_eq!(read("zh", false), u8::MAX);
        assert_eq!(read("-_", true), u8::MAX);
        assert_eq!(read("", true), u8::MAX);
        assert_eq!(read("", false), 0);
        assert_eq!(loom_spelling_script(null(), 1, false), u8::MAX);
        assert_eq!(loom_spelling_script([0xff_u8].as_ptr().cast(), 1, true), u8::MAX);
    }

    #[test]
    fn spelling_c_entry_points_refuse_null_and_round_trip() {
        let aff = b"SET UTF-8\nTRY aehlorstw\n";
        let dic = b"2\nhello\nworld\n";
        assert_eq!(
            loom_spelling_open(null(), 0, dic.as_ptr(), dic.len()).state,
            REFUSED
        );
        assert_eq!(
            loom_spelling_open(aff.as_ptr(), aff.len(), null(), 0).state,
            REFUSED
        );
        let opened = loom_spelling_open(aff.as_ptr(), aff.len(), dic.as_ptr(), dic.len());
        assert_eq!((opened.state, opened.length), (DONE, 2));

        let hello: Vec<std::ffi::c_char> =
            b"hello".iter().map(|&b| b as std::ffi::c_char).collect();
        let wrold: Vec<std::ffi::c_char> =
            b"wrold".iter().map(|&b| b as std::ffi::c_char).collect();
        assert!(loom_spelling_accepts_one(
            opened.id,
            hello.as_ptr(),
            hello.len()
        ));
        assert!(!loom_spelling_accepts_one(
            opened.id,
            wrold.as_ptr(),
            wrold.len()
        ));
        assert!(loom_spelling_accepts_one(opened.id, null(), 1));

        let word: Vec<u16> = "wrold".encode_utf16().collect();
        let ids = [opened.id];
        let scripts = [0u8];
        let mut out = [7u8; 1];
        assert_eq!(
            loom_spelling_accepts(null(), 1, word.as_ptr(), word.len(), out.as_mut_ptr(), 1),
            REFUSED
        );
        assert_eq!(
            loom_spelling_accepts(ids.as_ptr(), 1, word.as_ptr(), word.len(), null_mut(), 1),
            REFUSED
        );
        let packed = [
            5u16,
            0,
            b'h' as u16,
            b'e' as u16,
            b'l' as u16,
            b'l' as u16,
            b'o' as u16,
        ];
        assert_eq!(
            loom_spelling_accepts(
                ids.as_ptr(),
                1,
                packed.as_ptr(),
                packed.len(),
                out.as_mut_ptr(),
                1
            ),
            DONE
        );
        assert_eq!(out, [1]);

        assert_eq!(
            loom_spelling_misspellings(null(), scripts.as_ptr(), 1, word.as_ptr(), word.len())
                .state,
            REFUSED
        );
        assert_eq!(
            loom_spelling_suggestions(opened.id, null(), 1, 4).state,
            REFUSED
        );
        assert_eq!(loom_spelling_scan(null(), 1, 0, 1).state, REFUSED);
        assert_eq!(
            loom_spelling_surroundings(null(), 1, 0, 1),
            spelling::LoomSpellingRange::REFUSED
        );
        assert_eq!(
            loom_spelling_surroundings(word.as_ptr(), word.len(), 2, 2),
            spelling::LoomSpellingRange {
                start: 0,
                end: 5,
                ok: true
            }
        );
        assert_eq!(loom_spelling_finished(null(), 1).state, REFUSED);
        assert!(!loom_spelling_may_change(null(), 1, true));
        assert!(loom_spelling_may_change(word.as_ptr(), word.len(), false));
        assert_eq!(
            loom_spelling_choice(null(), 1, word.as_ptr(), word.len()).state,
            REFUSED
        );

        let sug = loom_spelling_suggestions(opened.id, word.as_ptr(), word.len(), 4);
        assert_eq!(sug.state, DONE);
        assert!(loom_bridge_free(sug.id));
        assert!(loom_bridge_free(opened.id));
    }
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_components(kind: *const u8, length: usize) -> usize {
    guard(1, || {
        lend(kind, length, |data| {
            data.and_then(|s| std::str::from_utf8(s).ok()).map_or(1, loom_gltf::writer_components)
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_bounds(values: *const f32, count: usize, output: *mut f32, length: usize) -> u32 {
    guard(FAILED, || fill(values, count, output, length, loom_gltf::write_bounds))
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_write(json: *const u8, length: usize, bin: *const u8, size: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(json, length, |json| {
            lend(bin, size, |bin| crate::bytes(|| loom_gltf::write_glb(json?, bin?)))
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_read(
    model: *const u8,
    length: usize,
    numbers: *const u64,
    count: usize,
    files: *const u8,
    files_length: usize,
) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        lend(model, length, |model| {
            lend(numbers, count, |numbers| {
                lend(files, files_length, |files| {
                    gltf::read(model, numbers, files)
                })
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_floats(id: u64, index: usize, output: *mut f32, length: usize) -> bool {
    guard(false, || {
        lend_mut(output, length, |output| gltf::floats(id, index, output))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_indices(id: u64, index: usize, output: *mut u32, length: usize) -> bool {
    guard(false, || {
        lend_mut(output, length, |output| gltf::indices(id, index, output))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_joints(id: u64, index: usize, output: *mut u16, length: usize) -> bool {
    guard(false, || {
        lend_mut(output, length, |output| gltf::joints(id, index, output))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_colors(id: u64, index: usize, output: *mut u8, length: usize) -> bool {
    guard(false, || {
        lend_mut(output, length, |output| gltf::colors(id, index, output))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_range(id: u64, offset: usize, output: *mut u8, length: usize) -> bool {
    guard(false, || {
        lend_mut(output, length, |output| gltf::range(id, offset, output))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_gltf_picture(id: u64, index: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || gltf::picture(id, index))
}

use crate::scroll::{
    self, GlideResult, ScrollBar, ScrollEdges, ScrollPress, WheelSample, WheelStep,
};
use loom_motion::{GlidePlan, GlideSamples};
use loom_runtime::controls::scroll::Scroller;

macro_rules! control_calls {
    ($(fn $name:ident($($arg:ident:$ty:ty),*) -> $output:ty = $fallback:expr, $work:expr;)*) => {
        $(#[unsafe(no_mangle)]
        extern "C" fn $name($($arg:$ty),*) -> $output {
            guard($fallback, || $work)
        })*
    };
}

control_calls! {
    fn loom_stroke_outlines() -> LoomBridgeAnswer = FAILED_ANSWER, crate::vectors::new_tracer();
    fn loom_stroke_box(id:u64,frame:crate::scroll::ControlRect,inset:f64,tl:f64,tr:f64,br:f64,bl:f64,verbs:*mut u8,n:usize,points:*mut f32,m:usize) -> usize = 0, {
        if overlaps(verbs, n, points, m) { return 0; }
        lend_written(verbs, n, |verbs| lend_written(points, m, |points| {
            crate::vectors::stroke_box(id, frame.into(), inset, [tl, tr, br, bl], verbs?, points?)
        })).unwrap_or_default()
    };
    fn loom_stroke_shifted(dash:*const f64,count:usize,phase:f64,scale:f64) -> bool = false,
        lend(dash, count, |dash| dash.is_some_and(|dash| loom_render::stroke::Trim { dash, phase, scale, ..Default::default() }.is_shifted()));
    fn loom_stroke_trace(id:u64,part:crate::vectors::StrokePart,verbs:*const u8,n:usize,points:*const f32,m:usize,dash:*const f64,count:usize,commands:*mut u8,v:usize,coordinates:*mut f32,p:usize) -> crate::vectors::StrokeSize = Default::default(),
    {
        if overlaps(verbs, n, coordinates, p) || overlaps(points, m, coordinates, p)
            || overlaps(dash, count, coordinates, p) || overlaps(commands, v, coordinates, p)
            || overlaps(verbs, n, commands, v) || overlaps(points, m, commands, v)
            || overlaps(dash, count, commands, v) { return Default::default(); }
        lend(verbs, n, |verbs| lend(points, m, |points| lend(dash, count, |dash| {
            lend_written(commands, v, |commands| lend_written(coordinates, p, |coordinates| {
                crate::vectors::trace(id, part, verbs?, points?, dash?, commands?, coordinates?)
            }))
        }))).unwrap_or_default()
    };
}

control_calls! {
    fn loom_shader_workload(packed:*const f32,length:usize,width:usize,height:usize,x:f32,y:f32) -> LoomShaderWork = LoomShaderWork::default(), {
        if length > 20 * 16384 || !length.is_multiple_of(20) { return LoomShaderWork::default() }
        lend(packed, length, |items| {
            let (count, boxes, covered) = shader::workload(items.unwrap_or_default(), width, height, [x, y]);
            LoomShaderWork { count, boxes, covered }
        })
    };
    fn loom_shader_bgra(rgba:*const f32,count:usize,covers:bool,bytes:*mut u8,length:usize) -> u32 = FAILED, {
        if count != length || length > 4 * shader::MAX_PIXELS { return REFUSED }
        edit_from_two((rgba, count), (no_input(), 0), (bytes, length), |rgba, _, out| shader::bgra(rgba, covers, out))
    };
}

control_calls! {
    fn loom_compiler_build(call:Option<crate::page::host::Call>) -> LoomBridgeAnswer = FAILED_ANSWER,
        compiler_call(call, crate::compiler::screens::build);
}

use crate::shader::Grid;
use loom_motion::surface;
use crate::surface_menu;

control_calls! {
    fn loom_surface_morph_settings() -> surface::MorphSettings = Default::default(), Default::default();
    fn loom_surface_menu_settings() -> surface::MenuSettings = Default::default(), Default::default();
    fn loom_surface_morph_settings_equal(a:surface::MorphSettings,b:surface::MorphSettings) -> bool = Default::default(), a == b;
    fn loom_surface_spring_step(v:surface::Value,delta:f64) -> surface::Value = Default::default(), v.spring.step(v,delta);
    fn loom_surface_spring_unit(spring:surface::Spring,time:f64) -> f64 = Default::default(), spring.unit(time);
    fn loom_surface_kick(kick:surface::Kick,time:f64,speed:f64) -> f64 = Default::default(), kick.offset(time,speed);
    fn loom_surface_kick_share(settings:surface::MorphSettings,height:f64) -> f64 = Default::default(), settings.share(height);
    fn loom_surface_shape_rect(shape:surface::Shape) -> loom_motion::Rect = Default::default(), shape.rect();
    fn loom_surface_shape_content(shape:surface::Shape,height:f64,lens:f64) -> loom_motion::Point = Default::default(), shape.content(height,lens);
    fn loom_surface_opacity(value:f64) -> f64 = Default::default(), surface::unit(value);
    fn loom_surface_morph(source:loom_motion::Rect,destination:loom_motion::Rect,radius:f64,settings:surface::MorphSettings,shown:bool) -> surface::Morph = Default::default(), surface::Morph::new(source,destination,radius,settings,shown);
    fn loom_surface_morph_rest(morph:surface::Morph) -> bool = Default::default(), morph.at_rest();
    fn loom_surface_morph_present(morph:surface::Morph,shown:bool) -> surface::Morph = Default::default(), {let mut m = morph; m.present(shown); m};
    fn loom_surface_morph_advance(morph:surface::Morph,delta:f64) -> surface::Morph = Default::default(), {let mut m = morph; m.advance(delta); m};
    fn loom_surface_morph_frame(morph:surface::Morph) -> surface::MorphFrame = Default::default(), morph.frame(morph.destination);
    fn loom_surface_scaled(spring:surface::Spring,factor:f64) -> surface::Spring = spring, spring.scaled(factor);
    fn loom_surface_menu(morph:surface::Morph,count:isize,reduced:bool,settings:surface::MenuSettings) -> LoomBridgeAnswer = FAILED_ANSWER,
        surface_menu::store(surface::Menu::new(morph,count,reduced,settings));
    fn loom_surface_menu_copy(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, surface_menu::store(surface_menu::access(id, |m| *m));
    fn loom_surface_menu_rest(id:u64) -> bool = false, surface_menu::access(id, |m| m.at_rest());
    fn loom_surface_menu_rect(id:u64) -> loom_motion::Rect = Default::default(), surface_menu::access(id, |m| m.rect());
    fn loom_surface_menu_row(id:u64,point:loom_motion::Point) -> isize = -1, surface_menu::access(id, |m| m.row(point));
    fn loom_surface_menu_frame(id:u64) -> surface::MenuFrame = Default::default(), surface_menu::access(id, |m| m.frame());
    fn loom_surface_menu_morph(id:u64) -> surface::Morph = Default::default(), surface_menu::access(id, |m| m.morph);
    fn loom_surface_menu_config(id:u64,settings:surface::MenuSettings) -> () = (), surface_menu::access(id, |m| m.settings = settings);
    fn loom_surface_menu_step(id:u64,action:u8,point:loom_motion::Point,row:isize,delta:f64) -> surface_menu::Status = Default::default(),
        surface_menu::access(id, |m| { m.act(action,point,row,delta); surface_menu::Status::from(&*m) });
}


control_calls! {
    fn loom_shader_grid(w:f64,h:f64,b:f64,limit:usize) -> Grid = Grid::default(),
        Grid::new(w,h,b,limit);
    fn loom_shader_scatter(w:f64,h:f64,b:f64,requested:f32,trusted:bool) -> Grid = Grid::default(),
        Grid::new(w,h,b,loom_runtime::display::scatter_limit(requested, trusted));
    fn loom_shader_valid_name(text:*const u8,count:usize) -> bool = false,
        lend_optional(text, count, |bytes| bytes.and_then(|s| str::from_utf8(s).ok())
            .is_some_and(loom_shader_program::Program::valid_name));
}

use crate::code_editor as code;
use loom_code_editor::preview as stage;

control_calls! {
    fn loom_code_device(preset:u8) -> code::Device = Default::default(), code::device(preset);
    fn loom_code_stage(width:f64,height:f64,preset:u8,preview_width:f64,has_width:bool,zoom:f64) -> stage::StageLayout = Default::default(),
        stage::StageLayout::new(stage::Size::new(width, height), code::preset(preset), has_width.then_some(preview_width), zoom);
    fn loom_code_zoom(value:f64) -> f64 = 1.0, stage::StageLayout::zoom(value);
    fn loom_code_preset(width:f64,has_width:bool,current:u8) -> u8 = u8::MAX,
        stage::StageLayout::preset(has_width.then_some(width), code::preset(current)).map_or(u8::MAX, |preset| preset as u8);
    fn loom_code_inspector_label(width:f64,x:f64,y:f64,w:f64,h:f64,bw:f64,bh:f64) -> stage::Rect = Default::default(),
        stage::StageLayout::inspector_label(stage::Size::new(width, 0.0), stage::Rect::new(x, y, w, h), stage::Size::new(bw, bh));
    fn loom_code_performance_label(width:f64,bw:f64,bh:f64) -> stage::Rect = Default::default(),
        stage::StageLayout::performance_label(width, stage::Size::new(bw, bh));
}

use loom_code_editor::sheet::{SheetCell, SheetGrid};

numbers!(SheetCell);

control_calls! {
    fn loom_code_sheet_budget() -> i64 = 0, SheetGrid::PIXEL_BUDGET;
    fn loom_code_sheet(cells:*mut SheetCell,count:usize) -> SheetGrid = Default::default(),
        lend_written(cells, count, |cells| cells.and_then(SheetGrid::layout).unwrap_or_default());
    fn loom_code_sheet_label(grid:SheetGrid,index:isize) -> stage::Rect = Default::default(), grid.label(index as i64);
    fn loom_code_sheet_flip(grid:SheetGrid,frame:stage::Rect) -> stage::Rect = Default::default(), grid.top_down(frame);
    fn loom_code_sheet_fits(width:f64,height:f64,scale:f64,used:i64) -> bool = false,
        SheetGrid::fits(stage::Size::new(width, height), scale, used);
}

numbers!(code::Span code::Piece code::Frame code::MapBar);

fn code_text<R>(text: *const u8, length: usize, failed: R, work: impl FnOnce(&str) -> R) -> R {
    lend(text, length, |text| match text.map(str::from_utf8) {
        Some(Ok(text)) => work(text),
        _ => failed,
    })
}

use crate::language_server::clock as mock_clock;

control_calls! {
    fn loom_mock_open() -> LoomBridgeAnswer = FAILED_ANSWER, mock_clock::open();
    fn loom_mock_schedule(id:u64,time:f64) -> u64 = 0, mock_clock::schedule(id, time);
    fn loom_mock_cancel(id:u64,token:u64) -> () = (), mock_clock::cancel(id, token);
    fn loom_mock_pick(id:u64,key:*const u8,length:usize,count:usize,repeat:u8) -> usize = 0,
        code_text(key, length, 0, |key| mock_clock::pick(id, key, count, repeat != 0));
    fn loom_mock_empty(key:*const u8,length:usize) -> u8 = 0, code_text(key, length, 0, mock_clock::empty);
    fn loom_mock_reset(id:u64,scripts:u8) -> () = (), mock_clock::reset(id, scripts != 0);
    fn loom_mock_report(id:u64,key:*const u8,length:usize) -> u8 = 0,
        code_text(key, length, 0, |key| u8::from(mock_clock::report(id, key)));
    fn loom_mock_envelope(value:bool,reply:bool,replies:bool,publish:bool,error:bool) -> mock_clock::Envelope = Default::default(),
        mock_clock::envelope(value, reply, replies, publish, error);
    fn loom_mock_sleep(millis:f64) -> f64 = 0., mock_clock::sleep(millis);
    fn loom_mock_end(time:f64,millis:f64) -> f64 = f64::NAN, mock_clock::end(time, millis);
    fn loom_mock_live(id:u64) -> mock_clock::Due = Default::default(), mock_clock::live(id);
    fn loom_mock_next(id:u64,end:f64,delivered:usize) -> mock_clock::Due = Default::default(), mock_clock::next(id, end, delivered);
    fn loom_code_palette(dark:bool) -> code::palette::Palette = Default::default(), code::palette::palette(dark);
    fn loom_code_chrome(dark:bool) -> LoomBridgeAnswer = FAILED_ANSWER, code::chrome(dark);
    fn loom_code_hex(text:*const u8,length:usize) -> code::palette::ColorValue = code::INVALID_COLOR,
        code_text(text, length, code::INVALID_COLOR, |text| code::palette::parse_hex(text).unwrap_or(code::INVALID_COLOR));
    fn loom_code_format_hex(r:f64,g:f64,b:f64,alpha:f64) -> LoomBridgeAnswer = FAILED_ANSWER, code::format_hex(r,g,b,alpha);
    fn loom_code_lines(text:*const u8,length:usize,starts:*mut usize,count:usize) -> code::LineInfo = Default::default(),
        if overlaps(text, length, starts, count) { Default::default() } else {
            code_text(text, length, Default::default(), |s| lend_mut(starts, count, |a| code::line_starts(s, a.unwrap_or_default())))
        };
    fn loom_code_lines_edit(starts:*mut usize,count:usize,old:usize,range:code::Span,text:*const u8,length:usize,new:usize) -> code::LineInfo = Default::default(),
        if overlaps(text, length, starts, count) { Default::default() } else {
            code_text(text, length, Default::default(), |s| lend_written(starts, count, |a| code::line_edit(a.unwrap_or_default(), old, range, s, new)))
        };
    fn loom_code_lines_locate(starts:*const usize,count:usize,length:usize,offset:usize) -> usize = 1,
        lend(starts, count, |a| loom_code_editor::LineOffsetIndex::locate(a.unwrap_or_default(), length, offset));
    fn loom_code_map_width() -> f64 = 0., loom_code_editor::DEFAULT_WIDTH;
    fn loom_code_map_info(text:*const u8,length:usize,width:f64) -> code::MapInfo = Default::default(),
        code_text(text, length, Default::default(), |text| code::map_info(text, width));
    fn loom_code_map_rows(text:*const u8,length:usize,width:f64,bars:*mut code::MapBar,count:usize) -> usize = 0,
        if overlaps(text, length, bars, count) { Default::default() } else {
            code_text(text, length, 0, |text| lend_mut(bars, count, |rows| code::map_rows(text, width, rows.unwrap_or_default())))
        };
    fn loom_code_map_layout(lines:usize,width:f64,height:f64) -> code::MapLayout = Default::default(), code::MapLayout::new(lines, width, height);
    fn loom_code_map_diagnostic(layout:code::MapLayout,line:usize) -> code::Frame = Default::default(), layout.diagnostic(line);
    fn loom_code_map_slider(layout:code::MapLayout,height:f64,visible:code::Frame) -> code::Frame = Default::default(), layout.slider(height, visible);
    fn loom_code_map_offset(layout:code::MapLayout,y:f64,height:f64,visible:f64) -> f64 = 0., layout.offset(y, height, visible);
    fn loom_code_copy(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, code::copy(id);
    fn loom_code_buffer_new(syntax:u8,text:*const u8,length:usize) -> LoomBridgeAnswer = FAILED_ANSWER,
        code_text(text, length, REFUSED_ANSWER, |text| code::buffer(syntax, text));
    fn loom_code_buffer_act(id:u64,action:u8,first:isize,second:isize,extending:bool,text:*const u8,length:usize) -> code::State = code::State::default(),
        code_text(text, length, code::State::default(), |text| code::act(id, action, first, second, extending, text));
    fn loom_code_buffer_text(id:u64,start:usize,length:usize) -> LoomBridgeAnswer = FAILED_ANSWER, code::text(id, start, length);
    fn loom_code_buffer_change(id:u64) -> code::Change = code::Change::default(), code::change(id);
    fn loom_code_buffer_characters(id:u64) -> code::Span = code::Span::default(), code::characters(id);
    fn loom_code_buffer_unit(id:u64,clicks:usize,offset:isize) -> code::Span = code::Span::default(), code::unit(id, clicks, offset);
    fn loom_code_buffer_content(id:u64,offset:isize) -> code::Span = code::Span::default(), code::content(id, offset);
    fn loom_code_buffer_line(id:u64,offset:isize) -> usize = 0, code::line(id, offset);
    fn loom_code_buffer_line_start(id:u64,line:isize) -> usize = 0, code::line_start(id, line);
    fn loom_code_buffer_brackets(id:u64,search:code::Brackets,ignored:bool) -> code::Brackets = code::NO_BRACKETS, code::brackets(id, search, ignored);
    fn loom_code_typing(syntax:u8,action:u8,text:*const u16,count:usize,location:isize,length:isize,typed:*const u8,size:usize) -> code::Edit = code::NO_EDIT,
        code_text(typed, size, code::NO_EDIT, |typed| lend(text, count, |text| {
            text.map_or(code::NO_EDIT, |text| code::typing(syntax, action, text, (location, length), typed))
        }));
    fn loom_code_typing_brackets(text:*const u16,count:usize,caret:isize,search:code::Brackets,ignored:bool) -> code::Brackets = code::NO_BRACKETS,
        lend(text, count, |text| code::text_brackets(text.unwrap_or_default(), caret, search, ignored));
    fn loom_code_snippet_caret(snippet:*const u8,length:usize) -> isize = -1,
        code_text(snippet, length, -1, |snippet| loom_code_editor::CodeTyping::caret_in_inserted(snippet).map_or(-1, |caret| caret as isize));
    fn loom_code_layout_new(buffer:u64,width:f64,advance:f64) -> LoomBridgeAnswer = FAILED_ANSWER, code::layout(buffer, width, advance);
    fn loom_code_layout_replace(id:u64,buffer:u64,change:code::Change) -> usize = 0, code::relayout(id, buffer, change);
    fn loom_code_layout_row(id:u64,row:usize) -> code::Row = code::Row::default(), code::row(id, row);
    fn loom_code_layout_row_at(id:u64,offset:isize,line:isize) -> usize = 0, code::row_at(id, offset, line);
    fn loom_code_layout_x(id:u64,offset:isize,row:usize) -> f64 = 0., code::x(id, offset, row);
    fn loom_code_layout_offset(id:u64,row:usize,x:f64) -> usize = 0, code::offset_in_row(id, row, x);
    fn loom_code_layout_character(id:u64,x:f64,y:f64) -> isize = -1, code::character(id, x, y);
    fn loom_code_layout_pieces(id:u64,row:usize,pieces:*mut code::Piece,count:usize) -> usize = 0,
        lend_mut(pieces, count, |pieces| code::pieces(id, row, pieces.unwrap_or_default()));
    fn loom_code_layout_frames(id:u64,location:isize,length:isize,first:usize,last:usize,breaks:bool,frames:*mut code::Frame,count:usize) -> usize = 0,
        lend_mut(frames, count, |frames| code::frames(id, (location, length), (first, last), breaks, frames.unwrap_or_default()));
    fn loom_code_layout_string(id:u64,start:usize,end:usize,text:*mut u8,length:usize) -> usize = 0,
        lend_mut(text, length, |text| code::string(id, start, end, text.unwrap_or_default()));
    fn loom_code_matches_new(buffer:u64,query:*const u8,length:usize) -> LoomBridgeAnswer = FAILED_ANSWER,
        code_text(query, length, REFUSED_ANSWER, |query| code::matches(buffer, query));
    fn loom_code_matches_replace(id:u64,buffer:u64,change:code::Change) -> usize = 0, code::rematch(id, buffer, change);
    fn loom_code_matches_ranges(id:u64,ranges:*mut code::Span,count:usize) -> usize = 0,
        lend_mut(ranges, count, |ranges| code::ranges(id, ranges.unwrap_or_default()));
}

control_calls! {
    fn loom_document_valid_name(name:*const u8,count:usize,limit:usize,dotted:bool) -> bool = false, code_text(name,count,false,|name|loom_runtime::binary::valid_name(name,limit,dotted));
    fn loom_binary_long(input:*const u8,len:usize,start:usize) -> crate::page::document::Read = crate::page::document::INVALID,
        lend(input,len,|data|data.map_or(crate::page::document::INVALID,|d|crate::page::document::read(loom_runtime::binary::long_varint(d,start))));
    fn loom_binary_children(input:*const u8,len:usize,start:usize,nodes:u32,count:usize,output:*mut i32,slots:usize) -> crate::page::document::Read = crate::page::document::INVALID, {
        if overlaps(input,len,output,slots) { return crate::page::document::INVALID; }
        lend(input,len,|d|lend_written(output,slots,|o| Some(crate::page::document::read(loom_runtime::binary::child_indices(d?,start,nodes,count,o?))))).unwrap_or(crate::page::document::INVALID)
    };
    fn loom_document_fingerprint(input:*const u8,count:usize,start:usize,end:usize) -> u64 = 0,
        lend(input,count,|d|d.and_then(|s|s.get(start..end)).map_or(0,crate::page::document::fingerprint));
    fn loom_document_equal(input:*const u8,count:usize,a:usize,b:usize,length:usize) -> bool = false, lend(input,count,|d|{
        let data = d?;
        Some(data.get(a..)?.get(..length)? == data.get(b..)?.get(..length)?)
    }).unwrap_or_default();
    fn loom_prop_plan(nodes:usize,used:usize) -> crate::page::document::PoolPlan = Default::default(), crate::page::document::pool_plan(nodes,used);
    fn loom_prop_list(input:*const u8,count:usize,state:*mut u32,len:usize,start:usize,end:usize,properties:usize,budget:usize,node:usize) -> crate::page::document::Reuse = crate::page::document::MISS, {
        if overlaps(input,count,state,len) { return crate::page::document::MISS; }
        lend(input,count,|data|lend_written(state,len,|storage| crate::page::document::reuse(data?,storage?,start,end,properties,budget,node))).unwrap_or(crate::page::document::MISS)
    };
    fn loom_handler_arguments(parameters:usize,supplied:usize) -> crate::page::document::Arguments = crate::page::document::arguments(0,0), crate::page::document::arguments(parameters,supplied);
    fn loom_document_async(exclusive:bool,actions:u32) -> bool = true, crate::page::document::asynchronous(exclusive,actions);
    fn loom_document_run(children:*const i32,count:usize) -> u16 = 0, lend(children,count,|d|d.map_or(0,crate::page::document::run));
    fn loom_document_index_slots(count:usize) -> bool = false, count > 12;
    fn loom_binary_version(requested:u16,uses:crate::page::document::Uses,asynchronous:bool,shapes:bool,vectors:bool) -> u16 = requested, crate::page::document::version(requested,uses,asynchronous,shapes,vectors);
    fn loom_binary_instruction(version:u16,tag:u8,operand:u8) -> bool = false, version >= loom_runtime::document::instruction_version(tag,operand);
    fn loom_binary_action(version:u16,tag:u8) -> bool = false, version >= loom_runtime::document::action_version(tag);
    fn loom_binary_timer(kind:u8,keyed:bool) -> bool = false, loom_runtime::document::valid_timer(kind,keyed);
    fn loom_document_property_count() -> usize = 0, crate::page::document::property_count();
    fn loom_document_matching(fields:*const u16,count:usize,keys:*const u16,len:usize,output:*mut i32,capacity:usize) -> usize = 0, {
        if overlaps(fields,count,output,capacity) || overlaps(keys,len,output,capacity) { return 0; }
        lend(fields,count,|p|lend(keys,len,|k|lend_written(output,capacity,|o|crate::page::document::matching(p?,k?,o?)))).unwrap_or_default()
    };
    fn loom_host_blur_limit(trust:u8) -> f64 = 0.0, crate::page::library::blur_limit(trust);
    fn loom_host_reason(code:u8) -> LoomBridgeAnswer = FAILED_ANSWER, crate::page::library::sensitive_reason(code);
    fn loom_host_allows(trust:u8,access:u8) -> bool = false, crate::page::library::allows(trust,access);
    fn loom_host_restricted(access:u8) -> bool = true, crate::page::library::restricted(access);
    fn loom_host_grants(kind:u8,access:u8,sensitive:bool) -> u64 = u64::MAX, crate::page::library::grants(kind,access,sensitive);
    fn loom_document_validate(input:*const i32,count:usize,root:i32,limit:usize) -> i64 = 1, lend(input,count,|data| data.map_or(1,|d|crate::page::document::validate(d,root,limit)));
    fn loom_document_branches(input:*const i32,count:usize,output:*mut u8,capacity:usize) -> u32 = FAILED, fill(input,count,output,capacity,crate::page::document::branches);
    fn loom_document_secrets(input:*const i32,count:usize,output:*mut u8,capacity:usize) -> u32 = FAILED, fill(input,count,output,capacity,crate::page::document::secrets);
    fn loom_shape_policy() -> crate::page::merge::ShapePolicy = Default::default(), crate::page::merge::shape_policy();
    fn loom_shape_plan(count:usize,size:usize,next:u32) -> crate::page::merge::ShapePlan = Default::default(), crate::page::merge::shape_plan(count,size,next);
    fn loom_shape_recent(count:usize) -> usize = 0, crate::page::merge::recent_slot(count);
    fn loom_shape_pair_slot(occupied:usize,id:u32) -> usize = 0, crate::page::merge::pair_slot(occupied,id);
    fn loom_list_lookup(inserted:usize,old:usize) -> u8 = 0, crate::page::merge::lookup_strategy(inserted,old);
    fn loom_list_retention(matched:*mut isize,count:usize,removed:*mut isize,len:usize) -> usize = 0, {
        if overlaps(matched,count,removed,len) { return 0; }
        lend_written(matched,count,|m|lend_written(removed,len,|r|crate::page::merge::retention(m?,r?))).unwrap_or_default()
    };
    fn loom_list_patch_limit(old:usize,new:usize) -> usize = 0, crate::page::merge::patch_limit(old,new);
    fn loom_list_subsequence(input:*const isize,count:usize,output:*mut isize,capacity:usize) -> u32 = FAILED, fill(input,count,output,capacity,crate::page::merge::subsequence);
    fn loom_list_placements(removed:*const isize,count:usize,pairs:*const isize,length:usize,output:*mut isize,capacity:usize) -> u32 = FAILED, fill_from_two((removed,count),(pairs,length),(output,capacity),crate::page::merge::placements);
    fn loom_color_short(mode:u64,head:u64,tail:u64,len:usize) -> u64 = u64::MAX, crate::page::color::short(mode,head,tail,len);
    fn loom_color_hex(value:u32) -> crate::page::color::Hex = Default::default(), crate::page::color::hex(value);
    fn loom_style_features(input:*const u8,len:usize) -> u16 = 0, lend(input,len,|b| b.map_or(0,crate::page::style::features));
    fn loom_style_feature_names(id:u16) -> LoomBridgeAnswer = FAILED_ANSWER, crate::page::style::feature_names(id);
    fn loom_style_inherited(font:crate::page::style::Font) -> crate::page::style::Inherited = Default::default(), crate::page::style::inherited(font);
    fn loom_style_line_height(value:f64,points:bool,positive:bool) -> u16 = 0, crate::page::style::line_height(value,points,positive);
    fn loom_style_read_height(bits:u16,points:bool) -> f64 = f64::NAN, crate::page::style::read_height(bits,points);
    fn loom_color_pack(c:crate::page::color::Components) -> u32 = 0, loom_runtime::environment::pack_components(c.0);
    fn loom_style_edges(id:u16,n:f64,sides:crate::page::style::Edges) -> crate::page::style::Edges = Default::default(), crate::page::style::edges(id,n,sides);
    fn loom_style_count(id:u16,n:isize,present:bool) -> isize = 0, crate::page::style::count(id,present.then_some(n));
    fn loom_style_crossfade(seconds:f64,present:bool,boolean:bool) -> f64 = 0., crate::page::style::crossfade(seconds,present,boolean);
    fn loom_style_markdown(enabled:bool,links:bool,custom:bool) -> u8 = 0, crate::page::style::markdown(enabled,links,custom);
    fn loom_style_scalar(id:u16,n:f64) -> f64 = f64::NAN, crate::page::style::scalar(id,n);
    fn loom_style_choice(id:u16,text:*const u8,len:usize) -> u8 = 0, code_text(text,len,0,|s|crate::page::style::choice(id,s));
    fn loom_style_short_choice(id:u16,head:u64,tail:u64,len:usize) -> u8 = 0, crate::page::style::short_text(head,tail,len,|name|crate::page::style::choice(id,name));
    fn loom_style_invalidate(subtree:bool,root:bool) -> crate::page::style::Invalidation = crate::page::style::invalidate(true,true), crate::page::style::invalidate(subtree,root);
    fn loom_style_place_child(kind:u8,hidden:bool) -> u8 = 0, crate::page::style::place_child(kind,hidden);
    fn loom_style_row_height(height:f64,estimate:f64,header:f64,grid:bool) -> f64 = 0.0, crate::page::style::row_height(height,estimate,header,grid);
    fn loom_style_page_distance(height:f64,top:f64,bottom:f64) -> f64 = 1.0, (height-top-bottom-24.0).max(1.0);
    fn loom_style_scrolls(kind:u8,pager:bool,disabled:bool,width:f64,height:f64,content_width:f64,content_height:f64) -> bool = false, crate::page::style::scrolls(kind,pager,disabled,width,height,content_width,content_height);
    fn loom_style_page_index(value:f64,count:usize) -> usize = 0, loom_runtime::layout::tree::Tree::page_index(value,count);
    fn loom_style_order_rows(indices:*const i64,count:usize,order:*mut usize) -> bool = false, {
        if overlaps(indices,count,order,count) { return false; }
        lend(indices,count,|data|lend_written(order,count,|out|Some(crate::page::style::order_rows(data?,out?)))).unwrap_or(false)
    };
    fn loom_style_row_estimate(estimate:f64) -> f64 = 0., crate::page::style::row_estimate(estimate);
    fn loom_format_builtin(op:u8) -> bool = false, matches!(op,81..=87 | 102 | 103);
    fn loom_format_locale(name:*const u8,n:usize) -> u8 = 0, code_text(name,n,0,crate::page::library::locale_flags);
    fn loom_format_template(name:*const u8,n:usize) -> bool = false, code_text(name,n,false,loom_runtime::environment::template);
    fn loom_format_names_zone(name:*const u8,n:usize) -> bool = false, code_text(name,n,false,|s|s.contains(['z','v','V']));
    fn loom_format_date(seconds:f64) -> bool = false, loom_runtime::environment::valid_date(seconds);
    fn loom_format_time(hours:i64,minutes:i64) -> bool = false, loom_runtime::environment::valid_time(hours,minutes);
    fn loom_format_duration(seconds:f64) -> isize = -2, crate::page::library::duration(seconds);
    fn loom_format_digits(digits:isize) -> isize = 0, digits.clamp(0,12);
    fn loom_format_degrees(celsius:f64,fahrenheit:bool) -> f64 = 0.0, (if fahrenheit { celsius*9.0/5.0+32.0 } else { celsius }).round_ties_even()+0.0;
    fn loom_format_lms(r:f64,g:f64,b:f64) -> crate::page::color::Components = crate::page::color::Components([0.0;4]), {
        let [x,y,z] = loom_runtime::environment::lms([r,g,b]);
        crate::page::color::Components([x,y,z,0.0])
    };
    fn loom_format_fields(name:*const u8,n:usize) -> LoomBridgeAnswer = FAILED_ANSWER, code_text(name,n,FAILED_ANSWER,crate::page::library::fields);
    fn loom_format_replacing(name:*const u8,n:usize,fields:*const u8,len:usize) -> LoomBridgeAnswer = FAILED_ANSWER, code_text(name,n,FAILED_ANSWER,|s|lend(fields,len,|d|d.map_or(FAILED_ANSWER,|values|crate::page::library::replace(s,values))));
    fn loom_format_calendar(pattern:usize,missing:bool,name:*const u8,n:usize) -> u8 = 0, code_text(name,n,0,|s|crate::page::library::calendar(pattern,missing,s));
    fn loom_format_zone_field(name:*const u8,n:usize) -> u8 = 0, code_text(name,n,0,crate::page::library::zone_field);
    fn loom_style_pointers(kind:u8,hover:bool,cursor:bool,actions:bool,markup:bool,selectable:bool) -> u8 = 0, crate::page::style::pointers(kind,hover,cursor,actions,markup,selectable);
    fn loom_style_rtl_align(value:u8,natural:bool) -> u8 = value, crate::page::style::rtl_align(value,natural);
    fn loom_style_toggle(key:u16,missing:bool,enabled:bool) -> bool = false, crate::page::style::toggle(key,missing,enabled);
    fn loom_style_layers(enabled:bool,in_scroll:bool) -> u8 = 0, crate::page::style::layers(enabled,in_scroll);
    fn loom_style_radius(numeric:bool,value:f64,missing:bool,truth:bool) -> f64 = -1.0, crate::page::style::radius(numeric,value,missing,truth);
    fn loom_style_extent(text:*const u8,len:usize) -> crate::page::style::Extent = Default::default(), code_text(text,len,Default::default(),crate::page::style::extent);
    fn loom_style_short_extent(head:u64,tail:u64,len:usize) -> crate::page::style::Extent = Default::default(), crate::page::style::short_text(head,tail,len,crate::page::style::extent);
    fn loom_style_coordinate(value:f64,length:bool) -> f64 = f64::NAN, crate::page::style::coordinate(value,length);
    fn loom_style_drop_kinds(input:*const u8,len:usize) -> u8 = 7, lend(input,len,|b| b.map_or(7,crate::page::style::drop_kinds));
    fn loom_style_node(name:*const u8,len:usize) -> u8 = u8::MAX, code_text(name,len,u8::MAX,crate::page::style::node);
    fn loom_style_property(name:*const u8,len:usize) -> u16 = u16::MAX, code_text(name,len,u16::MAX,crate::page::style::property);
    fn loom_style_kind_flags(id:u8) -> u16 = 0, crate::page::style::kind_flags(id);
    fn loom_style_property_flags(id:u16) -> u8 = 0, crate::page::style::property_flags(id);
    fn loom_style_anchor(name:*const u8,len:usize,rtl:bool) -> u8 = 5, code_text(name,len,5,|s|crate::page::style::anchor(s,rtl));
}

#[cfg(test)]
mod callers;
mod frame_clock;
mod inline_media;
use loom_render::text::letters;
use crate::clock::ParsedCurve;

control_calls! {
    fn loom_host_keyframes(input:*const u8,count:usize,copies:bool,out:*mut u8,capacity:usize) -> LoomBridgeAnswer = FAILED_ANSWER, {
        let Some(data) = lend(input, count, |input| crate::page::keyframes::frames(input?,copies)) else { return REFUSED_ANSWER };
        let length = data.len();
        if length > capacity { return crate::bytes(|| Some(data)) }
        lend_mut(out, capacity, |out| {
            let Some(dest) = out.and_then(|v| v.get_mut(..length)) else { return FAILED_ANSWER };
            dest.copy_from_slice(&data);
            LoomBridgeAnswer { length, ..LoomBridgeAnswer::empty(DONE) }
        })
    };
    fn loom_frame_grid(start:f64,end:f64,step:f64,limit:usize,out:*mut f64) -> usize = 0, {
        if limit == 0 || limit > 1 << 20 { 0 } else {
            lend_mut(out, limit, |target| {
                let Some(target) = target else { return 0; };
                let grid = loom_runtime::display::frame_plan::grid(start,end,step,limit);
                target[..grid.len()].copy_from_slice(&grid);
                grid.len()
            })
        }
    };
    fn loom_match_timing(style:bool,seconds:f64,limit:f64,update:bool,duration:f64) -> loom_motion::layer_motion::MatchTiming = Default::default(),
        loom_motion::layer_motion::match_timing(style, seconds, limit, update, duration);
    fn loom_match_copy(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, clock::copy_matches(id);
    fn loom_match_begin(id:u64,leaving:bool) -> () = (), {
        clock::matches(id, |views| views.begin(leaving));
    };
    fn loom_match_add(id:u64,left:bool,key:*const u8,length:usize,link:u64,place:usize) -> bool = false,
        code_text(key, length, false, |name| clock::matches(id, |views| {
            if left { views.add_left(name,link,place); !name.is_empty() }
            else { views.note(name,link,place); true }
        }).unwrap_or(false));
    fn loom_match_take(id:u64,key:*const u8,length:usize,flags:*const u8,count:usize) -> clock::Selection = clock::Selection::default(),
        code_text(key, length, clock::Selection::default(), |name| lend(flags,count,|flags| {
            clock::matches(id, |views| views.take_with(name, |_, index| {
                flags.and_then(|items| items.get(index)).is_some_and(|&flag| flag != 0)
            })).flatten().map(|(index, retain)| clock::Selection { index: index + 1, retain }).unwrap_or_default()
        }));
    fn loom_match_taken(id:u64,link:u64) -> bool = false, clock::matches(id, |views| views.is_taken(link)).unwrap_or(false);
    fn loom_host_timing(name:*const u8,count:usize) -> clock::HostTiming = clock::HostTiming::default(),
        code_text(name, count, clock::HostTiming::default(), |text| clock::HostTiming {
            points: loom_motion::Timing::named(text).control_points(),
        });
    fn loom_timing_value(a:f64,b:f64,c:f64,d:f64,progress:f64) -> f64 = 0.,
        loom_motion::TimingCurve::new([a,b,c,d]).value(progress);
    fn loom_host_spring(omega:f64,damping:f64) -> clock::HostSpring = clock::HostSpring::new(loom_motion::SpringCurve::new(0.,1.)),
        clock::HostSpring::new(loom_motion::SpringCurve::new(omega,damping));
    fn loom_host_settling_spring(mass:f64,stiffness:f64,damping:f64,duration:f64) -> clock::HostSpring = clock::HostSpring::new(loom_motion::SpringCurve::new(0.,1.)),
        clock::HostSpring::new(loom_motion::SpringCurve::settling_in(mass,stiffness,damping,duration));
    fn loom_host_spring_duration(mass:f64,stiffness:f64,damping:f64) -> f64 = 0., loom_motion::SpringCurve::duration(mass,stiffness,damping);
    fn loom_host_spring_remaining(spring:clock::HostSpring,time:f64) -> f64 = 0., spring.curve.remaining(time);
    fn loom_host_spring_impulse(spring:clock::HostSpring,time:f64) -> f64 = 0., spring.impulse(time);
    fn loom_host_spring_settle(spring:clock::HostSpring,distance:f64,tolerance:f64,rate:f64,limit:f64) -> f64 = 0., spring.curve.settling_time(distance,tolerance,rate,limit);
    fn loom_curve_name(text:*const u8,count:usize,timing:bool) -> ParsedCurve = ParsedCurve::default(),
        lend_optional(text, count, |bytes| ParsedCurve::name(bytes, timing));
    fn loom_curve_value(data:*const u8,count:usize) -> ParsedCurve = ParsedCurve::default(),
        lend_optional(data, count, ParsedCurve::value);
    fn loom_curve_bezier(a:f64,b:f64,c:f64,d:f64) -> ParsedCurve = ParsedCurve::default(),
        ParsedCurve::bezier([a, b, c, d]);
    fn loom_curve_continue(curve:ParsedCurve,distance:f64,remaining:f64,next:f64) -> ParsedCurve = ParsedCurve::default(),
        curve.continuing(distance, remaining, next);
}

control_calls! {
    fn loom_letter_frame(x:f64,y:f64,lead:f64,baseline:f64,left:f64,right:f64,ascent:f64,descent:f64)
        -> paint::Bounds = paint::Bounds::default(), letters::frame(x,y,lead,baseline,left,right,ascent,descent);
    fn loom_letter_turn(frame:paint::Bounds,dx:f64,dy:f64,cos:f64,sin:f64)
        -> letters::Turn = letters::Turn::default(), letters::turn(frame,dx,dy,cos,sin);
    fn loom_inline_band(left:f64,right:f64,ascent:f64,descent:f64,x:f64,y:f64,emoji:bool,height:f64,fixed:bool,font_height:f64)
        -> paint::Bounds = paint::Bounds::default(), {
            use loom_render::inline::Band;
            Band { origin: [x, y], ascent, descent }.placement(left, right, emoji, fixed.then_some(height), font_height)
        };
    fn loom_inline_picture(frame:paint::Bounds,width:f64,height:f64)
        -> paint::Bounds = paint::Bounds::default(), frame.inline_picture(width, height);
    fn loom_inline_pixels(frame:paint::Bounds,scale:f64)
        -> paint::Bounds = paint::Bounds::default(), frame.on_pixels(scale);
}

use loom_runtime::controls::{editing, input_keys};
use std::ffi::{CStr, c_char};

control_calls! {
    fn loom_editor_command(mac:bool, windows:bool, code:u16, letter:u8, flags:u32) -> *const c_char = std::ptr::null(), {
        let system = if mac { input_keys::System::Mac } else if windows { input_keys::System::Windows } else { input_keys::System::Linux };
        let byte = [letter];
        input_keys::editor_selector(system, code, std::str::from_utf8(&byte).ok(), flags)
            .map_or(std::ptr::null(), CStr::as_ptr)
    };
    fn loom_field_key_count() -> usize = 0, editing::FIELD_KEYS.len();
    fn loom_field_key_selector(index:usize) -> *const c_char = c"".as_ptr(),
        editing::FIELD_KEYS.get(index).map_or(c"", |entry| entry.0).as_ptr();
    fn loom_field_key_value(index:usize) -> *const c_char = c"".as_ptr(),
        editing::FIELD_KEYS.get(index).map_or(c"", |entry| entry.1).as_ptr();
}

mod field_edit {
    use super::{code_text, find, guard, lend, LoomBridgeAnswer, FAILED_ANSWER};
    use crate::page::interaction::field_rules;
    use loom_runtime::controls::field::{EditKind, EditResult, FieldEditor, FieldInput};
    use std::sync::Mutex;

    type Editor = Mutex<FieldEditor>;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Input {
        action: u32,
        multiline: bool,
        checked: bool,
        session: u64,
        limit: usize,
        start: i64,
        end: i64,
        position: i64,
        count: i64,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Output {
        text: LoomBridgeAnswer,
        anchor: usize,
        caret: usize,
        start: usize,
        end: usize,
        undo: usize,
        commits: u64,
        batch: usize,
        session: u64,
        typing: bool,
        deleting: bool,
        redo: bool,
        revertible: bool,
        accepted: bool,
        changed: bool,
        selected: bool,
        marked: bool,
        committed: bool,
        rejected: bool,
    }

    const FAILED: Output = Output {
        text: FAILED_ANSWER, anchor: 0, caret: 0, start: 0, end: 0, undo: 0, commits: 0, batch: 0, session: 0,
        typing: false, deleting: false, redo: false, revertible: false, accepted: false,
        changed: false, selected: false, marked: false, committed: false, rejected: true,
    };

    fn open(id: u64, text: &str, session: u64, context: u64) -> LoomBridgeAnswer {
        crate::keep(|_| 0, || {
            let editor = if id == 0 {
                FieldEditor::new(text, false, 0, session)
            } else {
                find::<Editor>(id)?.lock().ok()?.clone()
            };
            let editor = if context == u64::MAX {
                editor
            } else {
                let mut base = if context == 0 {
                    FieldEditor::new("", false, 0, session)
                } else {
                    find::<Editor>(context)?.lock().ok()?.clone()
                };
                base.edit = editor.edit;
                base
            };
            Some(Mutex::new(editor))
        })
    }

    fn command(id: u64, input: Input, text: &str, allowed: &str, pairs: &[usize]) -> Option<Output> {
        let object = find::<Editor>(id)?;
        let editor = &mut *object.lock().ok()?;
        let rules = field_rules(None);
        editor.edit.limit = input.limit;
        editor.edit.multiline = input.multiline;
        if editor.edit.allow != allowed {
            allowed.clone_into(&mut editor.edit.allow);
        }
        let previous = editor.edit.shared_text();
        let Input { start, end, position, count, session, action, .. } = input;
        let index = |x: i64| x.max(0) as usize;
        let range = || index(start)..index(end);
        let target = || (end >= 0).then(range);
        let mut accepted = true;
        let mut result = EditResult::default();
        match action {
            1 => editor.edit.select(index(start), index(end)),
            2 => editor.edit.reset(text),
            3..=5 => {
                let kind = [EditKind::Typing, EditKind::Deleting, EditKind::Other][(action - 3) as usize];
                accepted = editor.edit.replace_range(&rules, target(), text, kind).ok()?;
            }
            6 => accepted = editor.edit.drop_text(&rules, text, index(position), target()).ok()?,
            7 => editor.edit.mark_range(target(), text, (count >= 0).then(|| index(position)..index(count))),
            8 => editor.edit.compose(&rules, range()).ok()?,
            9 => editor.edit.unmark(&rules).ok()?,
            10 => editor.edit.cancel(),
            11 => editor.edit.delete(&pairs.chunks_exact(2).map(|p| p[0]..p[1]).collect::<Vec<_>>()),
            12 => editor.edit.undo(),
            13 => editor.edit.redo(),
            14 => editor.begin_session(&rules, session).ok()?,
            _ => {
                let event = match action {
                    15 => FieldInput::BeginBatch,
                    16 => FieldInput::EndBatch,
                    17 => FieldInput::Reset(text),
                    18 => FieldInput::Select { start, end },
                    19 => FieldInput::Compose { text, cursor: position },
                    20 => FieldInput::Commit { text, cursor: position },
                    21 => FieldInput::ComposeRegion { start, end },
                    22 => FieldInput::Replace { start, end, text, cursor: position },
                    23 | 24 => FieldInput::DeleteSurrounding { before: start, after: end, keeping_composition: action == 23 },
                    25 => FieldInput::DeleteCodePoints { before: start, after: end },
                    26 => FieldInput::FinishComposition,
                    27 => FieldInput::EndSession,
                    28 => FieldInput::Undo,
                    29 => FieldInput::Redo,
                    _ => return None,
                };
                result = editor.event(&rules, input.checked.then_some(session), event).ok()?;
            }
        }
        let edit = &editor.edit;
        let text = if previous.as_ref() == edit.text() {
            LoomBridgeAnswer::empty(crate::DONE)
        } else {
            crate::bytes(|| Some(edit.text().as_bytes().to_vec()))
        };
        let mark = edit.marked().unwrap_or(usize::MAX..usize::MAX);
        Some(Output {
            text, anchor: edit.anchor(), caret: edit.caret(), start: mark.start, end: mark.end,
            undo: edit.undo_depth(), commits: editor.commit_count, batch: editor.batch_depth(), session: editor.session,
            typing: edit.is_typing(), deleting: edit.is_deleting(), redo: edit.can_redo(), revertible: edit.revertible(),
            accepted, changed: result.text_changed, selected: result.selection_changed, marked: result.marked_changed,
            committed: result.committed, rejected: result.rejected,
        })
    }

    fn equal(a: u64, b: u64, full: bool) -> Option<bool> {
        let copy = find::<Editor>(a)?.lock().ok()?.clone();
        let object = find::<Editor>(b)?;
        let other = object.lock().ok()?;
        Some(if full { copy == *other } else { copy.edit == other.edit })
    }

    control_calls! {
        fn loom_field_edit_open(id: u64, text: *const u8, len: usize, session: u64, context: u64) -> LoomBridgeAnswer = FAILED_ANSWER,
            code_text(text, len, FAILED_ANSWER, |s| open(id, s, session, context));
        fn loom_field_edit_equal(a: u64, b: u64, full: bool) -> bool = false, a == b || equal(a, b, full).unwrap_or(false);
        fn loom_field_edit_committed(id: u64) -> LoomBridgeAnswer = FAILED_ANSWER,
            crate::bytes(|| Some(find::<Editor>(id)?.lock().ok()?.edit.committed_text().as_bytes().to_vec()));
        fn loom_field_edit(id: u64, request: Input, text: *const u8, len: usize, allow: *const u8, size: usize, pairs: *const usize, count: usize) -> Output = FAILED,
            code_text(text, len, FAILED, |s| code_text(allow, size, FAILED, |a| lend(pairs, count, |p|
                p.and_then(|p| command(id, request, s, a, p)).unwrap_or(FAILED))));
    }
}

mod caret_line {
    use super::{FAILED_ANSWER, LoomBridgeAnswer, Number, find, guard, lend, lend_written};
    use loom_runtime::controls::caret_places::{CaretPlaces, Letter, Place};

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Input {
        start: usize,
        end: usize,
        leading: f64,
        trailing: f64,
        rtl: u8,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Location {
        index: usize,
        x: f64,
    }

    impl Number for Input {}
    impl Number for Location {}

    const NONE: Location = Location { index: usize::MAX, x: 0. };

    fn location(place: Place) -> Location {
        Location { index: place.unit, x: place.x }
    }

    fn line(input: &[Input], rtl: bool, continued: bool, output: &mut [Location]) -> Option<CaretPlaces> {
        let letters: Vec<_> = input.iter().map(|i| Letter {
            start: i.start, end: i.end, leading: i.leading, trailing: i.trailing, rtl: i.rtl != 0,
        }).collect();
        let row = CaretPlaces::new(&letters, rtl, continued);
        let slots = output.get_mut(..row.places().len())?;
        for (to, place) in slots.iter_mut().zip(row.places()) {
            *to = location(*place);
        }
        Some(row)
    }

    control_calls! {
        fn loom_caret_line(input: *const Input, count: usize, rtl: bool, continued: bool, output: *mut Location, capacity: usize) -> LoomBridgeAnswer = FAILED_ANSWER,
            lend(input, count, |letters| lend_written(output, capacity, |result|
                crate::keep(|row: &CaretPlaces| row.places().len(), || line(letters?, rtl, continued, result?))));
        fn loom_caret_place(id: u64, unit: usize) -> Location = NONE,
            find::<CaretPlaces>(id).and_then(|row| row.place(unit)).map_or(NONE, location);
        fn loom_caret_stop(id: u64, unit: usize, x: f64, right: bool) -> Location = NONE,
            find::<CaretPlaces>(id).and_then(|row| row.stop((unit != usize::MAX).then_some(unit), x, right)).map_or(NONE, location);
    }
}

mod editor_selection {
    use super::{c_char, editing, guard, shown_string};
    use loom_runtime::{controls::Point, model::Frame};

    #[repr(C)]
    #[derive(Default)]
    struct Goal {
        x: f64,
        y: f64,
    }

    control_calls! {
        fn loom_editor_motion(selector: *const c_char, length: usize) -> editing::Motion = editing::Motion::default(),
            shown_string(selector.cast(), length, editing::Motion::selector).unwrap_or_default();
        fn loom_editor_direction(anchor: usize, head: usize, positive: bool, rtl: bool, extending: bool)
            -> editing::Direction = editing::Direction::default(), editing::direction(anchor, head, positive, rtl, extending);
        fn loom_editor_line_end(limit: usize, trailing: usize, length: usize) -> editing::Caret = editing::Caret::default(),
            editing::line_end(limit, trailing, length);
        fn loom_editor_vertical(x: f64, y: f64, height: f64, has_goal: bool, goal_x: f64, goal_y: f64,
                                down: bool, page: bool, used_height: f64, visible_height: f64, line_height: f64)
            -> Goal = Goal::default(), {
                let caret = Frame { x, y, width: 0., height };
                let goal = has_goal.then_some(Point { x: goal_x, y: goal_y });
                let metrics = editing::PageMetrics { used_height, visible_height, line_height };
                let (point, _) = editing::vertical_goal(caret, goal, down, page, metrics);
                Goal { x: point.x, y: point.y }
            };
    }
}

mod token_renderer {
    use super::{ControlRect, Number, c_char, fill_from_two, guard, readable_empty, shown_string};
    use loom_runtime::controls::{token_input::{self, Label, PreviousPart}, tokens::Key};

    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    struct Slot {
        part: u32,
        frame: ControlRect,
        title: ControlRect,
        clear: ControlRect,
    }

    numbers!(PreviousPart Label Slot);

    #[repr(C)]
    #[derive(Default)]
    struct Strip {
        input: ControlRect,
        height: f64,
        last: u32,
        added: bool,
    }

    #[repr(C)]
    #[derive(Default)]
    struct Scroll {
        overflow: f64,
        origin: f64,
        reveal: f64,
    }

    control_calls! {
        fn loom_chip_strip(previous: *const PreviousPart, before: usize, labels: *const Label, count: usize,
                           last: u32, width: f64, mirrored: bool, output: *mut Slot, capacity: usize)
            -> Strip = Strip::default(), {
                if capacity != count { return Strip::default(); }
                let mut strip = Strip::default();
                let out = if count == 0 { std::ptr::NonNull::dangling().as_ptr() } else { output };
                fill_from_two((readable_empty(previous, before), before), (readable_empty(labels, count), count),
                              (out, capacity), |previous, labels, output| {
                    let placed = token_input::render_strip(previous, labels, last, width, mirrored, |i, part, frame, title, clear| {
                        output[i] = Slot { part, frame: frame.into(), title: title.into(), clear: clear.into() };
                    });
                    strip = Strip { input: placed.input.into(), height: placed.height, last: placed.last, added: placed.added };
                    true
                });
                strip
            };
        fn loom_chip_scroll(height: f64, padding: f64, top: f64, visible: f64, offset: f64, y: f64)
            -> Scroll = Scroll::default(), {
                let (offset, overflow) = token_input::scroll(height, padding, visible, offset);
                Scroll { overflow, origin: top - offset, reveal: token_input::reveal(offset, overflow, top, y, visible) }
            };
        fn loom_chip_key(name: *const c_char, length: usize, mirrored: bool, selected: bool, empty: bool, rtl: bool)
            -> u8 = 0, match shown_string(name.cast(), length, |name| token_input::step_key(name, mirrored, selected, empty, || rtl)).flatten() {
                Some(Key::Left) => 1,
                Some(Key::Right) => 2,
                Some(Key::Backspace) => 3,
                Some(Key::Newline) => 4,
                None => 0,
            };
    }
}

control_calls! {
    fn loom_text_commit_window(old: *const u16, old_count: usize, new: *const u16, new_count: usize, start: usize, length: usize)
        -> text_tools::LoomTextWindow = text_tools::LoomTextWindow::default(), {
            let mark = (start != isize::MAX as usize).then_some(start..start.saturating_add(length));
            compare_text(old, old_count, new, new_count, |a, b| loom_text_tools::unit_window(a, b, mark))
        };
    fn loom_text_mark_ranges(total: usize, start: isize, length: isize, fallback: usize, count: usize, inserted: usize, clause: isize, span: isize)
        -> text_tools::LoomTextWindow = text_tools::LoomTextWindow::default(),
        text_tools::mark_ranges(total, (start, length), (fallback, count), inserted, (clause, span));
}

use loom_runtime::display::glass_wave::{Arc as GlassWaveArc, WaveArea};

numbers!(GlassWaveArc);

#[repr(C)]
struct GlassWaveArea {
    width: f64,
    center_x: f64,
    center_y: f64,
    rest: f64,
    amplitude: f64,
    disc: bool,
}

#[derive(Default)]
#[repr(C)]
struct GlassWaveInk {
    low: f64,
    high: f64,
    opacity: f64,
}

control_calls! {
    fn loom_glass_wave_crest(values: *const f32, count: usize, index: usize, area: GlassWaveArea,
                             arcs: *mut GlassWaveArc, length: usize) -> GlassWaveInk = GlassWaveInk::default(), {
        let area = if area.disc {
            WaveArea::Disc { center: [area.center_x, area.center_y] }
        } else {
            WaveArea::Bar { width: area.width, rest: area.rest, amplitude: area.amplitude }
        };
        if length != area.arc_count() || count != area.parameter_count() {
            return GlassWaveInk::default();
        }
        let mut ink = GlassWaveInk::default();
        let state = fill(values, count, arcs, length, |values, arcs| {
            let Some(([low, high], opacity)) = area.crest(values, index, arcs) else { return false };
            ink = GlassWaveInk { low, high, opacity };
            true
        });
        if state == DONE { ink } else { GlassWaveInk::default() }
    };
}

control_calls! {
    fn loom_glass_bounds(words:*const u64, count:usize, output:*mut f64, length:usize) -> u32 = FAILED, fill(words, count, output, length, glass::geometry::bounds);
    fn loom_glass_fit(words:*const u64, count:usize, output:*mut f64, length:usize) -> u32 = FAILED, fill(words, count, output, length, |data, dst| glass::geometry::fit(data, dst).is_some());
    fn loom_glass_outline(words:*const u64, count:usize, output:*mut f64, length:usize) -> LoomBridgeAnswer = FAILED_ANSWER, {
        let mut shape = None;
        let status = fill(words, count, output, length, |data, dst| {
            shape = glass::geometry::make(data, dst);
            shape.is_some()
        });
        if status == FAILED { FAILED_ANSWER } else { crate::keep(|_| 0, || shape) }
    };
    fn loom_glass_outline_mask(id:u64, width:usize, height:usize) -> LoomBridgeAnswer = FAILED_ANSWER,
        crate::bytes(|| find::<loom_glass::outline::Outline>(id)?.coverage(width, height));
    fn loom_glass_ring_mask(words:*const u64, count:usize, width:usize, height:usize) -> LoomBridgeAnswer = FAILED_ANSWER,
        lend(words, count, |data| crate::bytes(|| glass::geometry::rings(data?, width, height)));
}

use glass::fields;
use loom_glass::sdf as glass_sdf;

numbers!(fields::Stage fields::Member fields::Part fields::Bounds);

control_calls! {
    fn loom_glass_group_update(existing:f64,present:bool,spacing:f64,factory:bool,host:bool) -> loom_glass::group::Update = Default::default(),
        loom_glass::group::update(present.then_some(existing), spacing, factory, host);
    fn loom_glass_group_ancestor(depth:usize,spacing:f64,interactive:bool) -> loom_glass::group::Ancestor = Default::default(),
        loom_glass::group::ancestor(depth, spacing, interactive);
    fn loom_glass_group_neighbor(own:fields::Bounds,target:fields::Bounds,loom:bool,member:bool) -> loom_glass::group::Neighbor = Default::default(),
        loom_glass::group::neighbor(own.into(), target.into(), loom, member);
    fn loom_glass_margin_entry(dark:bool,index:usize) -> fields::Margin = Default::default(), fields::margin(dark, index);
    fn loom_glass_margin(side:f64,dark:bool) -> f64 = 0., glass_sdf::margin(side, dark);
    fn loom_glass_group_clamp(side:f64,spacing:f64,dark:bool) -> f64 = 0., glass_sdf::group_clamp(side, spacing, dark);
    fn loom_glass_image_rect(rect:fields::Bounds,dark:bool) -> fields::Bounds = Default::default(),
        glass_sdf::image_rect(rect.into(), dark).into();
    fn loom_glass_group_image_rect(rect:fields::Bounds,side:f64,spacing:f64,dark:bool) -> fields::Bounds = Default::default(),
        glass_sdf::group_image_rect(rect.into(), side, spacing, dark).into();
    fn loom_glass_field_size(width:f64,height:f64,scale:f64) -> fields::Pixels = Default::default(), fields::pixels(width, height, scale);
    fn loom_glass_affordable(width:i64,height:i64,segments:i64) -> bool = false, glass_sdf::affordable(width, height, segments);
    fn loom_glass_half_bits(value:f32) -> u16 = 0, glass_sdf::half_bits(value);
    fn loom_glass_halves(values:*const f32,count:usize,bytes:*mut u8,length:usize) -> u32 = FAILED, {
        if count.checked_mul(2) != Some(length) { return REFUSED; }
        fill(values, count, bytes, length, glass_sdf::halves_into)
    };
    fn loom_glass_jumps(width:i64,height:i64,output:*mut i64,length:usize) -> usize = 0, {
        let jumps = glass_sdf::jumps(width, height);
        if length < jumps.len() || length > i64::BITS as usize { return 0; }
        lend_mut(output, length, |out| {
            let Some(out) = out else { return 0 };
            out[..jumps.len()].copy_from_slice(&jumps);
            jumps.len()
        })
    };
    fn loom_glass_crossings(values:*const f32,count:usize,limit:usize) -> isize = -1,
        lend(values, count, |data| glass_sdf::intersections(data?, limit)).map_or(-1, |n| n as isize);
    fn loom_glass_fillable(words:*const u64,count:usize,scale:f64) -> bool = false,
        lend(words, count, |data| fields::path(data?)).is_some_and(|path| glass_sdf::fillable(&path, scale));
    fn loom_glass_field_exact(words:*const u64,count:usize,width:i64,height:i64) -> bool = false,
        lend(words, count, |data| fields::path(data?)).is_some_and(|path| fields::exact(&path, width, height));
    fn loom_glass_field_buildable(words:*const u64,count:usize,width:i64,height:i64,scale:f64) -> bool = false,
        lend(words, count, |data| fields::path(data?)).is_some_and(|path| fields::exact(&path, width, height) || glass_sdf::fillable(&path, scale));
    fn loom_glass_segments(words:*const u64,count:usize,tolerance:f64,limit:usize) -> LoomBridgeAnswer = FAILED_ANSWER,
        lend(words, count, |data| data.map_or(REFUSED_ANSWER, |input| fields::segments(input, tolerance, limit)));
    fn loom_glass_segments_read(id:u64,values:*mut f32,length:usize) -> bool = false, {
        let Some(v) = find::<fields::Segments>(id).filter(|v| v.0.len() == length) else { return false };
        lend_mut(values, length, |out| out.map(|o| o.copy_from_slice(&v.0)).is_some())
    };
    fn loom_glass_field_schedule(words:*const u64,count:usize,width:i64,height:i64,stages:*mut fields::Stage,length:usize) -> LoomBridgeAnswer = FAILED_ANSWER, {
        if length > i64::BITS as usize + 10 { return REFUSED_ANSWER; }
        let mut plan = None;
        let status = fill(words, count, stages, length, |words, out| {
            plan = fields::schedule(words, width, height, out);
            plan.is_some()
        });
        if status == FAILED { FAILED_ANSWER } else { plan.unwrap_or(REFUSED_ANSWER) }
    };
    fn loom_glass_field_blur(blur:f64,scale:f64) -> fields::Blur = Default::default(), fields::blur(blur, scale);
    fn loom_glass_field_layout(boxes:*const fields::Bounds,count:usize,spacing:f64,dark:bool,rects:*mut fields::Bounds,length:usize) -> fields::Layout = Default::default(), {
        if length != count { return Default::default(); }
        let mut layout = None;
        fill(boxes, count, rects, length, |boxes, dst| {
            layout = fields::layout(boxes, spacing, dark, dst);
            layout.is_some()
        });
        layout.unwrap_or_default()
    };
    fn loom_glass_field_union(members:*const fields::Member,count:usize,rect:fields::Bounds,smoothness:f64,clamp:f64,scale:f64,parts:*mut fields::Part,length:usize) -> fields::Union = Default::default(), {
        if length != count { return Default::default(); }
        let mut plan = None;
        fill(members, count, parts, length, |members, dst| {
            plan = fields::union(members, rect, smoothness, clamp, scale, dst);
            plan.is_some()
        });
        plan.unwrap_or_default()
    };
}

use loom_runtime::span_storage::{SpanFields, span_plan};

numbers!(SpanFields);

control_calls! {
    fn loom_span_clip(from:isize,count:isize,location:isize,length:isize) -> loom_runtime::span_storage::SpanPart = loom_runtime::span_storage::SpanPart::default(),
        loom_runtime::span_storage::SpanPart { start: from, length: count }.clipped(location, length);
    fn loom_span_region(start:isize,length:isize,end:isize,limit:isize) -> u8 = 0,
        loom_runtime::span_storage::SpanPart { start, length }.action(end, limit);
    fn loom_markdown_marker(byte:u8) -> bool = false, loom_runtime::span_storage::marker(byte);
    fn loom_markdown_needs(text:*const u8,length:usize,bold:bool) -> bool = false,
        code_text(text,length,false,|text| loom_text_tools::needs_parsing(text, bold));
    fn loom_markdown_may_hold(text:*const u8,length:usize,rich:bool,bold:bool) -> bool = false,
        lend(text,length,|bytes| bytes.is_some_and(|bytes| crate::markdown::may_hold(bytes,rich,bold)));
    fn loom_span_plan(length:isize, marks:*const SpanFields, count:usize, output:*mut SpanFields, capacity:usize) -> usize = 0, {
        let mut written = None;
        let status = fill(marks, count, output, capacity, |marks, output| {
            written = span_plan(length, marks, output);
            written.is_some()
        });
        if status == DONE { written.unwrap_or(0) } else { 0 }
    };
}

control_calls! {
    fn loom_trackpad_new(edges:ScrollEdges, origin:f64, scale:f64, event:WheelSample) -> LoomBridgeAnswer = FAILED_ANSWER, scroll::trackpad(edges,origin,scale,event);
    fn loom_trackpad_origin(id:u64) -> f64 = 0., scroll::observe(id, |g| g.origin());
    fn loom_trackpad_stretched(id:u64) -> bool = false, scroll::observe(id, |g| g.is_stretched());
    fn loom_trackpad_velocity(id:u64) -> f64 = 0., scroll::observe(id, |g| g.release_velocity());
    fn loom_trackpad_receive(id:u64, event:WheelSample, momentum:bool) -> () = (), scroll::receive(id,event,momentum);
    fn loom_trackpad_step(id:u64, edges:ScrollEdges, origin:f64, lift:bool) -> WheelStep = WheelStep::stationary(origin), scroll::step(id,edges,origin,lift).unwrap_or(WheelStep::stationary(origin));
    fn loom_trackpad_freezes(id:u64, shown:f64) -> bool = false, scroll::freezes(id,shown);
    fn loom_wheel_distance(x:f64,y:f64,precise:bool,strip:bool,offset:f64,limit:f64,horizontal_only:bool,passes:bool,rtl:bool,pager:bool) -> f64 = 0., scroll::distance(x,y,precise,strip,offset,limit,horizontal_only,passes,rtl,pager);
    fn loom_stretch_advance(id:u64,tick:scroll::StretchTick) -> scroll::StretchStep = scroll::StretchStep::EMPTY, scroll::advance(id,tick);
    fn loom_stretch_plan(id:u64) -> scroll::StretchPlan = scroll::StretchPlan::EMPTY, scroll::snapshot(id);
    fn loom_stretch_settling(id:u64) -> bool = false, scroll::settling(id);
    fn loom_stretches(track:scroll::ScrollEdges,y:f64) -> bool = false, loom_runtime::controls::stretch::stretches(track.into(),y);
    fn loom_stretch_reaches(track:scroll::ScrollEdges,y:f64) -> bool = false, loom_runtime::controls::stretch::reaches(track.into(),y);
    fn loom_stretch_held(track:scroll::ScrollEdges,y:f64) -> f64 = y, loom_runtime::controls::stretch::held(track.into(),y);
    fn loom_glide_frame(target:f64,now:f64,period:f64) -> f64 = now, scroll::frame(target,now,period);
    fn loom_glide_blends(owned:bool,divisor:isize,period:f64,tracking:bool,over:f64) -> bool = false, !owned && divisor > 1 && period > 0. && !tracking && over == 0.;
    fn loom_glide_matches(moved:f64,requested:f64,present:bool) -> bool = false, moved.abs() > 0.5 && (!present || (moved-requested).abs()<0.5);
    fn loom_glide_blend_start(target:f64,period:f64,divisor:isize,now:f64) -> f64 = now, (target-period/divisor as f64).max(now);
    fn loom_glide_refresh(now:f64,interval:f64,fraction:f64,until:f64) -> bool = false, now+interval*fraction/2. >= until;
    fn loom_glide_reach(travel:f64,speed:f64,interval:f64,remaining:f64,forward:bool) -> f64 = 0., scroll::reach(travel,speed,interval,remaining,forward);
    fn loom_glide_shifted(moved:f64,limit:f64,previous:f64) -> bool = false, moved.abs()>1e-6 || limit!=previous;
    fn loom_glide_rebase(old:f64,new:f64,rest:f64,next:f64,moved:f64,lazy:bool) -> scroll::Rebase = scroll::Rebase::NONE, scroll::rebase(old,new,rest,next,moved,lazy);
    fn loom_tracking_blend(from:f64,begin:f64,duration:f64,now:f64) -> f64 = 0., scroll::blend(from,begin,duration,now);
    fn loom_glide_new(time:f64,anchor:f64,velocity:f64,edges:ScrollEdges,scale:f64,phase:f64,period:f64) -> GlideResult = GlideResult::MISSING, scroll::glide(time,anchor,velocity,edges,scale,phase,period);
    fn loom_glide_translate(id:u64,delta:f64,limit:f64) -> GlideResult = GlideResult::MISSING, scroll::translate(id,delta,limit);
    fn loom_glide_offset(id:u64,time:f64) -> f64 = 0., crate::with::<GlidePlan,_>(id,|p|p.offset(time)).unwrap_or_default();
    fn loom_glide_speed(id:u64,time:f64) -> f64 = 0., crate::with::<GlidePlan,_>(id,|p|p.speed(time)).unwrap_or_default();
    fn loom_glide_arrival(id:u64,offset:f64) -> f64 = f64::INFINITY, crate::with::<GlidePlan,_>(id,|p|p.time_reaching(offset)).unwrap_or(f64::INFINITY);
    fn loom_glide_momentum_end(id:u64,time:f64) -> f64 = time, crate::with::<GlidePlan,_>(id,|p|p.momentum_end_sample_time(time)).unwrap_or(time);
    fn loom_glide_bouncing(id:u64,time:f64) -> bool = false, crate::with::<GlidePlan,_>(id,|p|p.is_bouncing(time)).unwrap_or_default();
    fn loom_glide_samples(id:u64,start:f64,limit:f64) -> LoomBridgeAnswer = FAILED_ANSWER, scroll::samples(id,start,limit);
    fn loom_scroll_bend_length() -> usize = 0, 4 + 2 * loom_motion::scroll_bend::profile().points.len();
    fn loom_scroll_bend(view:scroll::BendView,clips:*const f64,count:usize,geometry:*mut f32,length:usize) -> scroll::BendPlan = Default::default(), {
        let mut plan = scroll::BendPlan::default();
        fill(clips, count, geometry, length, |input, output| {
            plan = view.plan(input, output).unwrap_or_default();
            plan.valid
        });
        plan
    };
    fn loom_bar_needed(bar:ScrollBar) -> bool = false, Scroller::from(bar).needed();
    fn loom_bar_length(bar:ScrollBar,offset:f64) -> f64 = 0., Scroller::from(bar).length(offset);
    fn loom_bar_position(bar:ScrollBar,offset:f64,length:f64) -> f64 = 0., Scroller::from(bar).position(offset,length);
    fn loom_bar_offset(bar:ScrollBar,point:f64,grab:f64,length:f64) -> f64 = 0., Scroller::from(bar).offset(point,grab,length);
    fn loom_bar_strength(age:f64,hold:f64,fade:f64) -> f64 = 0., Scroller::strength(age,hold,fade);
    fn loom_bar_press(point:f64,knob:f64,length:f64,jumps:bool,page:f64) -> ScrollPress = ScrollPress{amount:0.,holds:false,moves:false}, scroll::press(point,knob,length,jumps,page);
}

#[unsafe(no_mangle)]
extern "C" fn loom_glide_read(id: u64, times: *mut f64, offsets: *mut f64, count: usize) -> bool {
    guard(false, || {
        let Some(s) = find::<GlideSamples>(id) else {
            return false;
        };
        if count != s.times.len()
            || count != s.offsets.len()
            || overlaps(times, count, offsets, count)
        {
            return false;
        }
        lend_written(times, count, |t| {
            lend_written(offsets, count, |o| {
                let (Some(t), Some(o)) = (t, o) else {
                    return false;
                };
                t.copy_from_slice(&s.times);
                o.copy_from_slice(&s.offsets);
                true
            })
        })
    })
}

#[cfg(test)]
mod scroller;

mod glass_touch {
    use super::guard;
    use loom_runtime::controls::{Point, tab_feedback::Stretch};

    #[repr(C)]
    struct Pull {
        scale_x: f64,
        scale_y: f64,
        tx: f64,
        ty: f64,
    }

    const REST: Pull = Pull { scale_x: 1., scale_y: 1., tx: 0., ty: 0. };

    fn pull(stretch: Stretch) -> Pull {
        Pull {
            scale_x: stretch.scale.x,
            scale_y: stretch.scale.y,
            tx: stretch.translation.x,
            ty: stretch.translation.y,
        }
    }

    control_calls! {
        fn loom_glass_touch_stretch(width:f64, height:f64, x:f64, y:f64, lift:f64) -> Pull = REST,
            pull(Stretch::tracking(Point { x: width, y: height }, Point { x, y }, lift));
        fn loom_glass_bar_stretch(width:f64, height:f64, start_x:f64, start_y:f64, x:f64, y:f64) -> Pull = REST,
            pull(Stretch::bar(Point { x: width, y: height }, Point { x: start_x, y: start_y }, Point { x, y }));
    }

    #[cfg(test)]
    mod tests {
        use super::{loom_glass_bar_stretch, loom_glass_touch_stretch};

        #[test]
        fn a_still_touch_lifts_evenly_and_a_sideways_drag_widens() {
            let still = loom_glass_touch_stretch(200., 50., 0., 0., 4.);
            assert_eq!([still.scale_x, still.scale_y, still.tx, still.ty], [1.02, 1.02, 0., 0.]);
            let right = loom_glass_touch_stretch(200., 50., 40., 0., 4.);
            assert!(right.scale_x > 1.02 && right.scale_y < 1.02 && right.tx > 0. && right.ty == 0.);
            let down = loom_glass_touch_stretch(200., 50., 0., 40., 4.);
            assert!(down.scale_x < 1.02 && down.scale_y > 1.02 && down.tx == 0. && down.ty > 0.);
        }

        #[test]
        fn a_bar_pull_moves_toward_the_pointer() {
            let rest = loom_glass_bar_stretch(354., 62., 53., 31., 53., 31.);
            let lift = 1. + (16. - 12. * (18. / 116.)) / 354.;
            assert_eq!([rest.scale_x, rest.scale_y, rest.tx, rest.ty], [lift, lift, 0., 0.]);
            let left = loom_glass_bar_stretch(354., 62., 53., 31., 13., 31.);
            assert!(left.scale_x > rest.scale_x && left.scale_y < rest.scale_y && left.tx < 0. && left.ty == 0.);
        }
    }
}

use loom_glass::{
    Point as GlassPoint, Rect as GlassRect, Size as GlassSize,
    press::{Press as GlassPress, PressDisplay, PressMotion, PressState, PressTiming},
    segments::{SegmentPill, SegmentSize, SegmentedLayout},
    spring::{Spring as GlassSpring, SpringValue as GlassSpringValue},
};

control_calls! {
    fn loom_glass_spring_value(s:GlassSpringValue, t:f64, stepped:bool, steps:i64) -> f64 = 0.0, s.value_at_step(t, stepped.then_some(steps));
    fn loom_glass_spring_raw(s:GlassSpringValue, t:f64, stepped:bool, steps:i64) -> f64 = 0.0, s.raw_value_at_step(t, stepped.then_some(steps));
    fn loom_glass_spring_ended(s:GlassSpringValue, t:f64, stepped:bool, steps:i64) -> bool = false, s.ended_at_step(t, stepped.then_some(steps));
    fn loom_glass_spring_velocity(s:GlassSpringValue, t:f64) -> f64 = 0.0, s.velocity(t);
    fn loom_glass_spring_retarget(s:GlassSpringValue, target:f64, spring:GlassSpring, t:f64, quantum:f64) -> GlassSpringValue = s, {
        let mut next = s;
        next.retarget(target, spring, t, quantum);
        next
    };
    fn loom_glass_spring_set(s:GlassSpringValue, x:f64, velocity:f64, t:f64) -> GlassSpringValue = s, {
        let mut next = s;
        next.set(x, velocity, t);
        next
    };
    fn loom_glass_spring_displacement(s:GlassSpringValue, age:f64) -> f64 = 0.0, s.displacement(age);
    fn loom_glass_spring_settled(s:GlassSpringValue, t:f64, eps:f64) -> bool = false, s.is_settled(t, eps);
}

control_calls! {
    fn loom_glass_press_initial() -> PressMotion = PressMotion::default(), PressMotion::default();
    fn loom_glass_press_begin(m:PressMotion, p:GlassPoint, t:f64, timing:PressTiming, lead:f64, instant:bool) -> PressMotion = m, {
        let mut next = m;
        next.press(p, t, timing, lead, instant);
        next
    };
    fn loom_glass_press_drag(m:PressMotion, p:GlassPoint, t:f64, distance:f64) -> PressMotion = m, {
        let mut next = m;
        next.drag(p, t, distance);
        next
    };
    fn loom_glass_press_end(m:PressMotion, p:GlassPoint, t:f64, timing:PressTiming, cutoff:f64) -> PressMotion = m, {
        let mut next = m;
        next.release(p, t, timing, (!cutoff.is_nan()).then_some(cutoff));
        next
    };
    fn loom_glass_press_state(m:PressMotion, t:f64, d:PressDisplay) -> PressState = PressState::REST, m.state(t, d);
    fn loom_glass_press_cutoff(w:f64) -> f64 = f64::NAN, GlassPress::release_cutoff_for(w).unwrap_or(f64::NAN);
    fn loom_glass_press_side(w:f64, h:f64) -> f64 = 0.0, GlassPress::glow_side(w, h);
    fn loom_glass_press_scale(w:f64, h:f64) -> f64 = 1.0, GlassPress::pressed_scale_for(w, h);
    fn loom_glass_press_levels(w:f64) -> GlassPoint = GlassPoint::default(), {
        let (little, big) = GlassPress::glow_levels(w);
        GlassPoint::new(little, big)
    };
    fn loom_glass_press_shadow(side:f64) -> GlassPoint = GlassPoint::default(), {
        let (sigma, amplitude) = GlassPress::little_glow_shadow(side);
        GlassPoint::new(sigma, amplitude)
    };
    fn loom_glass_lens_source(r:GlassRect, scale:f64) -> GlassSize = GlassSize::default(), GlassPress::lens_source_size(r, scale);
    fn loom_glass_tab_source(r:GlassRect, stretch:GlassSize, canvas:GlassSize, scale:f64) -> GlassSize = GlassSize::default(),
        GlassPress::tab_lens_source_size(r, Some(stretch), canvas, scale);
}

#[derive(Default)]
#[repr(C)]
struct SegmentMetrics {
    height: f64,
    inset: f64,
    padding: f64,
    gap: f64,
    pill_height: f64,
    lift_x: f64,
    lift_y: f64,
    displacement: f64,
}

fn segment_size(kind: u8) -> SegmentSize {
    match kind {
        1 => SegmentSize::ExtraLarge,
        2 => SegmentSize::Large,
        _ => SegmentSize::Regular,
    }
}

control_calls! {
    fn loom_glass_segment_name(bytes:*const u8, count:usize) -> u8 = 0, lend(bytes, count, |text| {
        match text.and_then(|b| std::str::from_utf8(b).ok()).and_then(SegmentSize::from_name) {
            Some(SegmentSize::ExtraLarge) => 1,
            Some(SegmentSize::Large) => 2,
            Some(SegmentSize::Regular) => 3,
            None => 0,
        }
    });
    fn loom_glass_segment_metrics(kind:u8) -> SegmentMetrics = SegmentMetrics::default(), {
        let size = segment_size(kind);
        SegmentMetrics {
            height: size.height(),
            inset: size.pill_inset(),
            padding: size.label_padding(),
            gap: size.pill_gap(),
            pill_height: size.pill_height(),
            lift_x: size.lift_outset_x(),
            lift_y: size.lift_outset_y(),
            displacement: size.displacement_height(),
        }
    };
    fn loom_glass_segment_pill(kind:u8, x:f64, advance:f64) -> SegmentPill = SegmentPill::default(), segment_size(kind).pill(x, advance);
    fn loom_glass_segment_width(kind:u8, next:f64, empty:bool) -> f64 = 0.0, segment_size(kind).control_width(next, empty);
    fn loom_glass_segment_pressed(kind:u8, r:GlassRect, i:isize, selected:isize, count:usize) -> GlassRect = r,
        segment_size(kind).pressed_frame(r, i, selected, count);
    fn loom_glass_segment_lifted(kind:u8, r:GlassRect) -> GlassRect = r, segment_size(kind).lifted(r);
    fn loom_glass_segment_distance(r:GlassRect, x:f64) -> f64 = f64::INFINITY, SegmentedLayout::distance(r, x);
    fn loom_glass_segment_anchor(kind:u8, slot:GlassRect) -> GlassPoint = GlassPoint::default(), segment_size(kind).clone_anchor(slot);
    fn loom_glass_segment_slot(kind:u8, first:bool, prior:GlassRect, last:bool, frame:GlassRect, width:f64) -> GlassRect = GlassRect::default(),
        segment_size(kind).slot_frame((!first).then_some(prior), (!last).then_some(frame), width);
    fn loom_glass_segment_text(kind:u8, r:GlassRect, width:f64) -> GlassRect = r, segment_size(kind).label_text_box(r, width);
}

use crate::color_picker;

control_calls! {
    fn loom_picker_unpack(rgb:u32) -> color_picker::Color = Default::default(), color_picker::Color::unpack(rgb);
    fn loom_picker_pack(color:color_picker::Color) -> u32 = 0, color.pack();
    fn loom_picker_hex(rgb:u32) -> color_picker::Hex = Default::default(), color_picker::Hex { digits: pickers::hex(rgb) };
    fn loom_picker_new() -> color_picker::Selection = color_picker::Selection::new(), color_picker::Selection::new();
    fn loom_picker_show(state:color_picker::Selection,rgb:u32) -> color_picker::Selection = state, state.show(rgb);
    fn loom_picker_press(state:color_picker::Selection,x:f64,y:f64,width:f64,height:f64,has_pointer:bool,pointer:ControlRect) -> color_picker::Selection = state, state.press(x,y,width,height,has_pointer.then_some(pointer));
    fn loom_picker_drag(state:color_picker::Selection,x:f64,y:f64,width:f64,height:f64) -> color_picker::Selection = state, state.drag(x,y,width,height);
    fn loom_picker_end(state:color_picker::Selection,cancel:bool) -> color_picker::Selection = state, state.end(cancel);
    fn loom_picker_layout(width:f64,height:f64) -> color_picker::Layout = color_picker::Layout::default(), color_picker::Layout::new(width,height);
    fn loom_picker_knob(layout:color_picker::Layout,color:color_picker::Color) -> ControlRect = ControlRect::default(), layout.geometry().knob(color.into()).into();
    fn loom_picker_pointer(layout:color_picker::Layout,brightness:f64) -> ControlRect = ControlRect::default(), layout.geometry().pointer(brightness).into();
    fn loom_picker_triangles(frame:ControlRect) -> color_picker::Triangles = color_picker::Triangles::default(), color_picker::triangles(frame);
    fn loom_picker_on_bar(layout:color_picker::Layout,x:f64,y:f64,pointer:ControlRect) -> bool = false, layout.on_bar(x,y,pointer);
    fn loom_picker_pick(layout:color_picker::Layout,bar:bool,x:f64,y:f64,color:color_picker::Color) -> color_picker::Color = color, layout.pick(bar,x,y,color);
}

use crate::scroll::{ControlRect, JumpPlan};
use loom_motion::NavigationPlan;

control_calls! {
    fn loom_scroll_jump(old:f64, shown:f64, target:f64, height:f64, limit:f64, replacing:bool, position:f64, duration:f64, now:f64) -> JumpPlan = JumpPlan::default(), scroll::jump(old,shown,target,height,limit,replacing,position,duration,now);
    fn loom_scroll_settled(offset:f64,target:f64) -> bool = false, NavigationPlan::is_settled(offset,target);
    fn loom_scroll_ignore(animated:bool,overscroll:f64,offset:f64,target:f64,limit:f64) -> bool = false, NavigationPlan::ignores_overscroll(animated,overscroll,offset,target,limit);
    fn loom_scroll_displacement(from:f64,to:f64,scale:f64) -> f64 = 0., NavigationPlan::displacement(from,to,scale);
    fn loom_scroll_clamped(offset:f64,limit:f64) -> f64 = 0., loom_motion::clamped(offset,limit);
    fn loom_scroll_reveal(row:ControlRect,view:ControlRect,current:f64,top:f64,bottom:f64,gap:f64) -> f64 = f64::NAN, scroll::reveal(row,view,current,top,bottom,gap);
    fn loom_scroll_target(row:ControlRect,view:ControlRect,content:ControlRect,top:f64,bottom:f64,horizontal:bool,rtl:bool,pager:bool,anchor:u32,offset:f64) -> f64 = f64::NAN, scroll::target(row,view,content,top,bottom,horizontal,rtl,pager,anchor,offset);
}

#[unsafe(no_mangle)]
extern "C" fn loom_scroll_anchor(name: *const u8, length: usize) -> u32 {
    guard(0, || {
        if length > 8 { return 0; }
        lend(name, length, |bytes| bytes.map_or(0, scroll::anchor))
    })
}

use crate::glass::lens as glass_lens;
use loom_glass::lens_plan;

control_calls! {
    fn loom_lens_reading(frame:GlassRect,progress:f64,scale:f64) -> lens_plan::Input = Default::default(), lens_plan::input(frame, progress, scale);
    fn loom_lens_visible(frame:GlassRect,amount:f64) -> bool = false, lens_plan::visible(frame, amount);
    fn loom_lens_render_bounds(canvas:GlassRect,frame:GlassRect,outset:f64) -> GlassRect = Default::default(), lens_plan::render_bounds(canvas, frame, outset);
    fn loom_lens_mask(canvas:GlassRect,frame:GlassRect) -> lens_plan::Mask = Default::default(), lens_plan::mask(canvas, frame);
    fn loom_lens_advance(stage:lens_plan::Stage,present:bool,progress:f64) -> lens_plan::Stage = Default::default(), stage.advance(present.then_some(progress));
    fn loom_lens_removal(stage:lens_plan::Stage,duration:f64,has_surface:bool) -> lens_plan::Removal = Default::default(), stage.removal(duration, has_surface);
    fn loom_lens_removes(stage:lens_plan::Stage,generation:isize) -> bool = false, stage.removes(generation);
}

numbers!(glass_lens::Pill);

fn lens_list<T: Number, R>(ptr: *const T, count: usize, work: impl FnOnce(&[T]) -> R) -> Option<R> {
    if count == 0 {
        return Some(work(&[]));
    }
    lend(ptr, count, |list| list.map(work))
}

control_calls! {
    fn loom_glass_lens_new(layout:glass_lens::Layout, pills:*const glass_lens::Pill, count:usize) -> LoomBridgeAnswer = FAILED_ANSWER,
        lens_list(pills, count, |values| layout.open(values)).unwrap_or(REFUSED_ANSWER);
    fn loom_glass_lens_layout(id:u64, layout:glass_lens::Layout, pills:*const glass_lens::Pill, count:usize) -> () = (),
        lens_list(pills, count, |values| layout.update(id, values)).unwrap_or_default();
    fn loom_glass_lens_grid(id:u64, grid:glass_lens::Grid, known:*const f64, count:usize, links:*const f64, length:usize) -> () = (), {
        let _ = lens_list(known, count, |targets| lens_list(links, length, |times| grid.update(id, targets, times)));
    };
    fn loom_glass_lens_clear_grid(id:u64) -> () = (), glass_lens::with(id, |lens| lens.set_frame_grid(None));
    fn loom_glass_lens_configure(id:u64, options:glass_lens::Options) -> () = (), options.update(id);
    fn loom_glass_lens_latency(id:u64, latency:loom_glass::lens::Latency) -> () = (), glass_lens::with(id, |lens| lens.latency = latency);
    fn loom_glass_lens_status(id:u64) -> glass_lens::Status = Default::default(), glass_lens::status(id);
    fn loom_glass_lens_advance(id:u64, time:f64, resume:bool) -> isize = -1, glass_lens::advance(id, time, resume);
    fn loom_glass_lens_release_time(id:u64) -> f64 = f64::NAN, glass_lens::with(id, |lens| lens.release_time()).unwrap_or(f64::NAN);
    fn loom_glass_lens_move(id:u64, x:f64, time:loom_glass::lens::InputTime) -> bool = false, glass_lens::with(id, |lens| lens.pointer_moved(x, time));
    fn loom_glass_lens_exit(id:u64, time:loom_glass::lens::InputTime) -> bool = false, glass_lens::with(id, |lens| lens.pointer_exited(time));
    fn loom_glass_lens_down(id:u64, x:f64, y:f64, time:loom_glass::lens::InputTime) -> () = (), glass_lens::with(id, |lens| lens.mouse_down(x, y, time));
    fn loom_glass_lens_drag(id:u64, x:f64, y:f64, time:loom_glass::lens::InputTime) -> () = (), glass_lens::with(id, |lens| lens.mouse_dragged(x, y, time));
    fn loom_glass_lens_up(id:u64, x:f64, y:f64, time:loom_glass::lens::InputTime) -> () = (), glass_lens::with(id, |lens| lens.mouse_up(x, y, time));
    fn loom_glass_lens_cancel(id:u64, time:loom_glass::lens::InputTime) -> () = (), glass_lens::with(id, |lens| lens.cancel(time));
    fn loom_glass_lens_select(id:u64, index:isize, animated:bool, time:loom_glass::lens::InputTime, frames:i64, has_frames:bool) -> () = (),
        glass_lens::with(id, |lens| lens.set_selected(index as usize, animated, time, has_frames.then_some(frames)));
    fn loom_glass_lens_state(id:u64, time:loom_glass::lens::InputTime) -> glass_lens::State = Default::default(), glass_lens::with(id, |lens| lens.state(time).into());
}

use crate::menu;
mod selection_geometry {
    use super::{ControlRect, guard, lend_written};
    use loom_runtime::controls::{Point, selection_geometry::{self as geometry, Band, Caret}};

    #[repr(C)]
    struct EditorBand {
        line: ControlRect,
        dx: f64,
        dy: f64,
        continues: bool,
        rtl: bool,
    }

    impl EditorBand {
        fn band(self) -> Band {
            Band {
                line: self.line.into(),
                origin: Point { x: self.dx, y: self.dy },
                continues: self.continues,
                rtl: self.rtl,
            }
        }
    }

    #[repr(C)]
    #[derive(Default)]
    struct Pair {
        first: ControlRect,
        second: ControlRect,
        paired: bool,
    }

    control_calls! {
        fn loom_editor_band(band:EditorBand,bounds:ControlRect) -> Pair = Pair::default(), {
            let (first, second) = band.band().single(bounds.into());
            Pair { first: first.into(), second: second.unwrap_or_default().into(), paired: second.is_some() }
        };
        fn loom_editor_parts(band:EditorBand,parts:*mut ControlRect,count:usize) -> usize = 0,
            lend_written(parts, count, |rows| rows.map_or(0, |rows| band.band().parts(rows)));
        fn loom_editor_wrap_caret(line:ControlRect,width:f64,trailing:f64) -> ControlRect = ControlRect::default(),
            Caret::Wrap(trailing).frame(line.into(), width).into();
        fn loom_editor_bidi_caret(line:ControlRect,width:f64,primary:f64,secondary:f64,upstream:bool) -> ControlRect = ControlRect::default(),
            Caret::Bidi { primary, secondary, upstream }.frame(line.into(), width).into();
        fn loom_editor_line_caret(line:ControlRect,width:f64,x:f64,relative:bool) -> ControlRect = ControlRect::default(), {
            let caret = if relative { Caret::Glyph(x) } else { Caret::Trailing(x) };
            caret.frame(line.into(), width).into()
        };
        fn loom_editor_past_end(y:f64,bottom:f64,empty:ControlRect) -> bool = false,
            geometry::past_end(y, bottom, empty.into());
        fn loom_editor_snap(start:usize,length:usize,fraction:f64) -> usize = start,
            geometry::snap(start, length, fraction);
        fn loom_editor_upstream(x:f64,y:f64,caret_x:f64,caret_y:f64,other_x:f64,soft:bool) -> bool = false,
            geometry::upstream(Point { x, y }, Point { x: caret_x, y: caret_y }, other_x, soft);
    }
    #[test]
    fn mixed_boxes_reuse_the_input_buffer_and_preserve_the_tail() {
        let line = ControlRect { x: 0., y: 8., width: 100., height: 20. };
        let band = EditorBand { line, dx: 4., dy: -2., continues: true, rtl: false };
        let mut parts = [
            ControlRect { x: 55., width: 10., ..line },
            ControlRect { x: 10., width: 20., ..line },
            ControlRect { x: 10., width: 55., ..line },
            ControlRect { x: 999., ..line },
        ];
        assert_eq!(loom_editor_parts(band, parts.as_mut_ptr(), 3), 2);
        assert_eq!((parts[0].x, parts[0].y, parts[0].width, parts[0].height), (14., 6., 20., 20.));
        assert_eq!((parts[1].x, parts[1].width), (59., 45.));
        assert_eq!(parts[3].x, 999.);
    }

}

mod text_checking {
    use super::{FAILED_ANSWER, LoomBridgeAnswer, guard, lend, lend_optional, lend_written, spelling};
    use loom_runtime::controls::text_checking::{self as checking, CORRECTION, DASH, DOT, QUOTE, REPLACEMENT, Span};

    #[repr(C)]
    #[derive(Default)]
    struct Flags { count: usize, skips: bool, skipped: Span }

    #[repr(C)]
    #[derive(Default)]
    struct Dots { y: f64, size: f64, count: usize }

    control_calls! {
        fn loom_checking_clamp(range:Span,length:isize) -> Span = Span::default(), range.clamp(length);
        fn loom_checking_record(waits:bool,pending:Span,edited:Span,delta:isize,length:isize) -> Span = Span::default(),
            checking::record_edit(waits.then_some(pending), edited, delta, length);
        fn loom_checking_rechecks(skipped:Span,selection:Span) -> bool = false, checking::rechecks(skipped, selection);
        fn loom_checking_classify(rows:*mut isize,count:usize,typing:bool,caret:isize,length:isize) -> Flags = Flags::default(),
            lend_written(rows, count.saturating_mul(4), |rows| {
                let (count, skipped) = checking::classify(rows.unwrap_or_default(), typing.then_some(caret), length);
                Flags { count, skips: skipped.is_some(), skipped: skipped.unwrap_or_default() }
            });
        fn loom_checking_mark(state:isize) -> isize = 0, checking::mark(state);
        fn loom_checking_next(locations:*const isize,count:usize,selection:Span) -> isize = -1,
            lend_optional(locations, count, |locations| checking::next(locations?, selection))
                .and_then(|found| isize::try_from(found).ok()).unwrap_or(-1);
        fn loom_checking_dots(line_min_y:f64,line_max_y:f64,baseline:f64,min_x:f64,max_x:f64,inset:f64,origin_y:f64,places:*mut f64,count:usize)
            -> Dots = Dots::default(), lend_written(places, count, |places| {
                let (y, count) = checking::dots([line_min_y, line_max_y], baseline, [min_x, max_x], inset, origin_y, places.unwrap_or_default());
                Dots { y, size: DOT, count }
            });
        fn loom_typing_kinds(quote:bool,separator:bool,quotes:bool,dashes:bool,corrections:bool,replacements:bool) -> u32 = 0, {
            let settings = [(quotes, QUOTE), (dashes, DASH), (corrections, CORRECTION), (replacements, REPLACEMENT)];
            checking::typing_kinds(quote, separator, settings.iter().filter(|kind| kind.0).fold(0, |all, kind| all | kind.1))
        };
        fn loom_typing_plan(rows:*const isize,count:usize,caret:isize,typed:isize,order:*mut usize) -> usize = 0,
            lend_optional(rows, count.saturating_mul(3), |rows| lend_written(order, count, |order| {
                Some(checking::plan(rows?, caret, typed, order?))
            })).unwrap_or(0);
        fn loom_typing_caret(caret:isize,rows:*const isize,count:usize,length:isize) -> isize = caret,
            lend_optional(rows, count.saturating_mul(3), |rows| rows.map(|rows| checking::adjusted_caret(caret, rows, length))).unwrap_or(caret);
        fn loom_typing_substitutions(letters:*const u16,count:usize,shift:usize,quotes:bool,dashes:bool,marks:*const u16,marks_count:usize)
            -> LoomBridgeAnswer = FAILED_ANSWER, lend(letters, count, |letters| lend_optional(marks, marks_count, |marks| {
                spelling::substitutions(letters, shift, quotes, dashes, marks)
            }));
    }

    #[test]
    fn rows_are_read_in_place_and_null_buffers_only_count() {
        let mut rows = [1, 0, 2, 3, 2, 10, 1, 2, 1, 0, 30, 4, 7, 7, 7, 7];
        let found = loom_checking_classify(rows.as_mut_ptr(), 3, true, 31, 20);
        assert_eq!((found.count, found.skips, found.skipped), (2, true, Span::new(30, 4)));
        assert_eq!(rows[..8], [1, 2, 3, 0, 2, 11, 2, 0]);
        assert_eq!(rows[12..], [7, 7, 7, 7]);
        assert_eq!(loom_checking_classify(std::ptr::null_mut(), 2, false, 0, 20).count, 0);
        let counted = loom_checking_dots(10., 30., 14., 0., 20., 0., 0., std::ptr::null_mut(), 0);
        let mut places = [0.; 6];
        let filled = loom_checking_dots(10., 30., 14., 0., 20., 0., 0., places.as_mut_ptr(), 6);
        assert_eq!((counted.count, counted.y, counted.size), (5, 26., 2.5));
        assert_eq!((filled.count, places), (5, [0., 4., 8., 12., 16., 0.]));
        assert_eq!(loom_checking_next(std::ptr::null(), 0, Span::default()), -1);
        assert_eq!(loom_checking_next([5, 15].as_ptr(), 2, Span::new(18, 2)), 0);
        let mut order = [9; 3];
        let plan = [2, 0, 4, 0, 4, 1, 1, 2, 2];
        assert_eq!(loom_typing_plan(plan.as_ptr(), 3, 5, 1, order.as_mut_ptr()), 2);
        assert_eq!(order, [1, 0, 9]);
        assert_eq!(loom_typing_plan(std::ptr::null(), 3, 5, 1, order.as_mut_ptr()), 0);
        assert_eq!(loom_typing_caret(10, [0, 3, 5, 10, 2, 9].as_ptr(), 2, 99), 19);
        assert_eq!(loom_typing_kinds(false, true, true, true, true, false), 6);
    }
}

mod search_field {
    use super::{ControlRect, guard, lend_optional};
    use loom_render::search_icon::SearchIcon;
    use loom_runtime::controls::{
        Point,
        search::{self, Binding, CaretMove, Layout, Replacement, Search},
    };

    #[repr(C)]
    #[derive(Default)]
    struct Visibility { empty: bool, text: bool, spinner: bool, clear: bool, clears: bool }

    #[repr(C)]
    #[derive(Default)]
    struct Validation { at_start: bool, blank: bool, newline: bool, accepted: bool }

    #[repr(C)]
    #[derive(Default)]
    struct Changes { replaces: bool, closes: bool }

    #[repr(C)]
    #[derive(Default)]
    struct Span { start: usize, length: usize }

    #[repr(C)]
    struct Movement { location: usize, length: usize, head: usize, anchor: isize, moving: isize }

    #[repr(C)]
    struct Metrics {
        width: f64, height: f64, prompt_width: f64, prompt_height: f64,
        icon_width: f64, icon_height: f64, clear_width: f64, clear_height: f64,
        tokens: f64, leading: f64, trailing: f64, left: bool, bare: bool,
    }

    impl Metrics {
        fn layout(self) -> Layout {
            Layout {
                size: Point { x: self.width, y: self.height },
                placeholder_size: Point { x: self.prompt_width, y: self.prompt_height },
                image_size: Point { x: self.icon_width, y: self.icon_height },
                clear_size: Point { x: self.clear_width, y: self.clear_height },
                tokens_width: self.tokens,
                left: self.left,
                bare_insets: self.bare.then_some((self.leading, self.trailing)),
            }
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy, Debug, Default, PartialEq)]
    pub(super) struct Slide { target: f64, from: f64, start: f64, offset: f64, known: bool, focused: bool }

    impl Slide {
        fn moved(self, x: f64, focused: bool, still: bool, time: f64) -> Self {
            let mut slide = loom_render::search_slide::Slide::resumed(self.known.then_some(self.target), self.focused, self.from, self.start);
            let offset = slide.offset(x, focused, still, time);
            Self { target: x, from: slide.from, start: slide.start, offset, known: true, focused }
        }
    }

    #[repr(C)]
    #[derive(Debug, Default, PartialEq)]
    pub(super) struct Step { ax: f64, ay: f64, bx: f64, by: f64, x: f64, y: f64, verb: u8 }

    impl Step {
        fn at(solid: bool, index: usize) -> Self {
            let icon = if solid { SearchIcon::Clear } else { SearchIcon::Magnifier };
            icon.step(index).map_or(Self { verb: u8::MAX, ..Self::default() }, |(verb, [ax, ay, bx, by, x, y])| Self { ax, ay, bx, by, x, y, verb })
        }
    }

    #[repr(C)]
    #[derive(Default)]
    struct Frames {
        holder: ControlRect, icon: ControlRect, prompt: ControlRect,
        input: ControlRect, spinner: ControlRect, inset: f64,
    }

    fn string<T: Default>(text: *const u8, count: usize, work: impl FnOnce(&str) -> T) -> T {
        lend_optional(text, count, |bytes| {
            bytes.and_then(|b| std::str::from_utf8(b).ok()).map(work).unwrap_or_default()
        })
    }

    control_calls! {
        fn loom_search_trim(text:*const u8,count:usize,single:bool,focused:bool) -> Span = Span::default(), string(text, count, |s| {
            let query = if single {
                search::single_line(s)
            } else {
                Search { focused, ..Search::default() }.reported(s, false).query
            };
            let start = if query.is_empty() { 0 } else { query.as_ptr().addr() - s.as_ptr().addr() };
            Span { start, length: query.len() }
        });
        fn loom_search_replacement(text:*const u8,count:usize,present:bool,start:usize,length:usize,empty:bool) -> Validation = Validation::default(), string(text, count, |s| {
            let r = Replacement::new(present.then_some(s), start..start.saturating_add(length), empty);
            Validation { at_start: r.at_start, blank: r.blank, newline: r.newline, accepted: r.accepted() }
        });
        fn loom_search_changes(matches:bool,empty:bool,focused:bool,responder:bool) -> Changes = Changes::default(), {
            let (replaces, closes) = Binding::changes(matches, empty, focused, responder);
            Changes { replaces, closes }
        };
        fn loom_search_step(text:*const u8,count:usize) -> u8 = 0, string(text, count, |s| {
            CaretMove::step(s).map_or(0, |(right, extending)| 1 + u8::from(right) + 2 * u8::from(extending))
        });
        fn loom_search_move(start:usize,length:usize,anchor:isize,forward:bool,extending:bool,neighbor:isize) -> Movement = Movement { location: start, length, head: start, anchor, moving: -1 }, {
            let mut moving = -1;
            let step = CaretMove::new(start..start.saturating_add(length), anchor.try_into().ok(), forward, extending, |index| {
                moving = index as isize;
                neighbor.try_into().ok()
            });
            Movement {
                location: step.selection.start, length: step.selection.len(), head: step.head,
                anchor: step.anchor.map_or(-1, |a| a as isize), moving,
            }
        };
        fn loom_search_visibility(flags:Search) -> Visibility = Visibility::default(), Visibility {
            empty: flags.empty(), text: flags.shows_text(), spinner: flags.spinner(), clear: flags.clear(),
            clears: flags.cancellation() == search::Cancellation::Clear,
        };
        fn loom_search_action(flags:Search,event:*const u8,count:usize,responder:bool) -> u8 = 0, string(event, count, |s| flags.editor_action(s, responder) as u8);
        fn loom_search_press(flags:Search,x:f64,y:f64,metrics:Metrics,scale:f64) -> bool = false, flags.presses_clear(Point { x, y }, metrics.layout(), scale);
        fn loom_search_release(flags:Search,x:f64,y:f64,pressed:bool,responder:bool,metrics:Metrics,scale:f64) -> u8 = 0, flags.release(Point { x, y }, pressed, responder, metrics.layout(), scale) as u8;
        fn loom_search_frames(metrics:Metrics) -> Frames = Frames::default(), {
            let layout = metrics.layout();
            Frames {
                holder: layout.holder().into(), icon: layout.icon().into(), prompt: layout.placeholder().into(),
                input: layout.input().into(), spinner: layout.spinner().into(), inset: layout.inset(),
            }
        };
        fn loom_search_slide(slide:Slide,x:f64,focused:bool,still:bool,time:f64) -> Slide = Slide { offset: 0., ..slide }, slide.moved(x, focused, still, time);
        fn loom_search_outline(solid:bool,index:usize) -> Step = Step { verb: u8::MAX, ..Step::default() }, Step::at(solid, index);
        fn loom_search_clear(metrics:Metrics,scale:f64,zone:bool) -> ControlRect = ControlRect::default(), {
            let layout = metrics.layout();
            if zone { layout.clear_zone(scale).into() } else { layout.clear(scale).into() }
        };
    }

    #[test]
    fn the_icon_outlines_are_read_step_by_step_until_the_end_mark() {
        use loom_render::search_icon::PAINT;
        let point = |x, y, verb| Step { x, y, verb, ..Step::default() };
        assert_eq!(loom_search_outline(false, 0), point(13., 8.5, 0));
        assert_eq!((loom_search_outline(false, 9).verb, loom_search_outline(false, 12).verb), (PAINT, PAINT));
        assert_eq!((loom_search_outline(false, 10), loom_search_outline(false, 11)), (point(11.5, 11.5, 0), point(15.5, 15.5, 1)));
        assert_eq!(loom_search_outline(false, 13), Step { verb: u8::MAX, ..Step::default() });
        assert_eq!(loom_search_outline(true, 0), point(15., 8., 0));
        assert_eq!((loom_search_outline(true, 5).verb, loom_search_outline(true, 22).verb, loom_search_outline(true, 23).verb), (4, 4, PAINT));
        assert_eq!((loom_search_outline(true, 24).verb, loom_search_outline(true, usize::MAX).verb), (u8::MAX, u8::MAX));
    }

    #[test]
    fn the_prompt_slides_from_where_it_was_only_when_the_focus_changes() {
        let step = |slide, x, focused, still, time| loom_search_slide(slide, x, focused, still, time);
        let first = step(Slide::default(), 110., false, false, 0.);
        assert_eq!(first, Slide { target: 110., known: true, ..Slide::default() });
        let moved = step(first, 90., false, false, 1.);
        assert_eq!((moved.offset, moved.target), (0., 90.));
        let opened = step(moved, 10., true, false, 2.);
        assert_eq!(opened, Slide { target: 10., from: 80., start: 2., offset: 80., known: true, focused: true });
        let middle = step(opened, 10., true, false, 2.1);
        assert!(middle.offset > 1. && middle.offset < 40., "{}", middle.offset);
        let back = step(middle, 90., false, false, 2.1);
        assert_eq!((back.offset, back.start), (middle.offset - 80., 2.1));
        assert_eq!(step(back, 90., false, false, 2.3).offset, 0.);
        assert_eq!(step(back, 10., true, true, 3.), Slide { target: 10., start: 2.1, known: true, focused: true, ..Slide::default() });
    }
}

use loom_runtime::controls::{menu as keyboard_menu, menu_events};

control_calls! {
    fn loom_menu_route(code:u32,context:menu::Context,interacted:bool) -> menu::Route = menu::Route::default(), menu::route(code,context,interacted);
    fn loom_menu_handoff(blocks:bool,expanded:bool,inside:bool,parent:bool,code:u32) -> bool = false, menu_events::hands_off(blocks,expanded,inside,parent,menu::event(code));
    fn loom_menu_monitor(same:bool,drag:bool,up:bool) -> u32 = 0, menu::monitor(same,drag,up);
    fn loom_menu_activate(flags:u8,mouse:bool) -> u32 = 0, menu::activate(flags,mouse);
    fn loom_popover_present(parent:bool,descendant:bool,superview:bool,anchor:bool,width:f64,height:f64) -> bool = false, keyboard_menu::can_present_popover(parent,descendant,superview,anchor,width,height);
    fn loom_popover_clip(rect:ControlRect,bounds:ControlRect) -> ControlRect = ControlRect::default(), menu::clip(rect,bounds);
}

fn menu_rows<T>(rows: *const u8, count: usize, missing: T, work: impl FnOnce(&[u8]) -> T) -> T {
    if count > 200_000 { return missing; }
    lend(rows, count, |data| data.map_or(missing, work))
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_press(key: menu::Key, text: *const u8, size: usize, lengths: *const u32, count: usize) -> menu::Action {
    guard(menu::Action::PASS, || {
        if count > 3 * 65536 + 3 { return menu::Action::PASS; }
        shown_string(text, size, |s| {
            lend(lengths, count, |lengths| menu::press(key, s, lengths?))
        }).unwrap_or(menu::Action::PASS)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_arm(flags: u8, row: isize, current: isize, handles: bool) -> isize {
    guard(-1, || menu::arm(flags, row, current, handles))
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_move(hover_flags: u8, highlight_flags: u8, hovered: isize, highlighted: isize, selected: isize, child: isize) -> menu::Move {
    guard(menu::Move::NONE, || menu::pointer(hover_flags, highlight_flags, hovered, highlighted, selected, child))
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_step(rows: *const u8, count: usize, selected: isize, forward: bool, wrap: bool) -> isize {
    guard(-1, || menu_rows(rows, count, -1, |r| menu::step(r, selected, forward, wrap)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_size(width: f64, height: f64, min: f64, max: f64, screen_width: f64, screen_height: f64, limits: *const f64, count: usize) -> menu::Dimensions {
    guard(menu::Dimensions::default(), || {
        if count > 200_000 { return menu::Dimensions::default(); }
        lend(limits, count, |data| menu::size(width, height, min, max, screen_width, screen_height, data.unwrap_or_default()))
    })
}

mod token_layout {
    use super::{ControlRect, Number, guard, lend_written};
    use loom_runtime::controls::{Point, tokens::{self, Motion, Resize, Slot}};

    numbers!(Slot);

    #[repr(C)]
    #[derive(Default)]
    struct Chip {
        width: f64, height: f64, title: ControlRect, clear: ControlRect,
    }

    #[repr(C)]
    #[derive(Default)]
    struct Editor {
        frame: ControlRect, x: f64, y: f64,
    }

    fn editor(end: Point, width: f64) -> Editor {
        let (frame, hint) = tokens::editor(end, width);
        Editor { frame: frame.into(), x: hint.x, y: hint.y }
    }

    #[repr(C)]
    #[derive(Default)]
    struct Layout {
        x: f64, y: f64, height: f64, editor: Editor,
        fresh: Motion, kept: Motion, opacity: f32,
    }

    control_calls! {
        fn loom_token_layout(slots:*mut Slot,count:usize,width:f64,animated:bool,reduced:bool) -> Layout = Layout::default(), {
            lend_written(slots, count, |rows| {
                if count != 0 && rows.is_none() { return Layout::default() }
                let rows = rows.unwrap_or_default();
                let end = tokens::place(rows, width);
                Layout {
                    x: end.x, y: end.y, height: tokens::content_height(end), editor: editor(end, width),
                    fresh: Motion::new(true, animated, reduced), kept: Motion::new(false, animated, reduced),
                    opacity: if rows.is_empty() { 1. } else { 0. },
                }
            })
        };
        fn loom_token_chip(width:f64,height:f64,clear_width:f64,clear_height:f64,rasterized:bool) -> Chip = Chip::default(), {
            let chip = tokens::chip(Point { x: width, y: height }, Point { x: clear_width, y: clear_height }, rasterized);
            Chip { width: chip.size.x, height: chip.size.y, title: chip.title.into(), clear: chip.clear.into() }
        };
        fn loom_token_editor(x:f64,y:f64,width:f64) -> Editor = Editor::default(), editor(Point { x, y }, width);
        fn loom_token_transition(fresh:bool,animated:bool,reduced:bool) -> Motion = Motion::default(), Motion::new(fresh, animated, reduced);
        fn loom_token_resize(content:f64,previous:f64,first:bool,animated:bool) -> Resize = Resize::default(),
            tokens::resize(content, (!first).then_some(previous), animated);
    }
}

mod token_input {
    use super::{ControlRect, guard, lend_optional, lend_written};
    use loom_runtime::controls::{Point, tokens::{self, Action, Caret, Click, Difference, Field, Hit, Ink, Key, Press, Scroll}};

    #[repr(C)]
    #[derive(Default)]
    struct TokenAction {
        index: isize,
        tag: u8,
        handled: bool,
    }

    fn action((value, handled): (Action, bool)) -> TokenAction {
        let (tag, index) = match value {
            Action::Keep => (0, -1),
            Action::Select(index) => (1, index.map_or(-1, |i| i as isize)),
            Action::Edit => (2, -1),
            Action::Remove(i) => (3, i as isize),
            Action::RemoveAtStart => (4, -1),
        };
        TokenAction { index, tag, handled }
    }

    #[repr(C)]
    #[derive(Default)]
    struct Position { x: f64, y: f64, height: f64 }

    #[repr(C)]
    #[derive(Default)]
    struct Changes { added: usize, removed: usize, rearranged: bool }

    #[repr(C)]
    #[derive(Default)]
    struct Character { location: usize, length: usize }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Viewport { offset: f64, content: f64, width: f64, height: f64 }

    impl Viewport {
        fn scroll(self) -> Scroll {
            Scroll {
                offset: self.offset,
                content: self.content,
                size: Point { x: self.width, y: self.height },
            }
        }
    }

    control_calls! {
        fn loom_token_step(key:u8,enabled:bool,start:usize,length:usize,selected:isize,count:usize,removes:bool) -> TokenAction = TokenAction::default(), {
            let key = match key {
                1 => Some(Key::Left),
                2 => Some(Key::Right),
                3 => Some(Key::Backspace),
                4 => Some(Key::Newline),
                _ => None,
            };
            action(tokens::step(key, enabled, start..start.saturating_add(length), selected.try_into().ok(), count, removes))
        };
        fn loom_token_after_removing(index:usize,count:usize) -> TokenAction = TokenAction::default(), action((tokens::after_removing(index, count), true));
        fn loom_token_advance(x:f64,y:f64,item:f64,next:f64,more:bool,width:f64) -> Position = Position::default(), {
            let end = tokens::advance(Point { x, y }, item, more.then_some(next), width);
            Position { x: end.x, y: end.y, height: tokens::content_height(end) }
        };
        fn loom_token_changes(old:*const i64,before:usize,list:*const i64,after:usize,same_prefix:bool,output:*mut i64,capacity:usize) -> Changes = Changes::default(), {
            let mut diff = Difference::default();
            lend_optional(old, before, |old| lend_optional(list, after, |list| {
                if let (Some(old), Some(list)) = (old, list) {
                    diff.update_ids(old, list, same_prefix);
                }
            }));
            let added = diff.added.len();
            let removed = diff.removed.len();
            if added + removed > capacity {
                return Changes::default();
            }
            if added + removed == 0 {
                return Changes { added, removed, rearranged: diff.rearranged };
            }
            lend_written(output, added + removed, |out| {
                let Some(out) = out else { return Changes::default() };
                for (dst, &index) in out.iter_mut().zip(diff.added.iter().chain(&diff.removed)) {
                    *dst = index as i64;
                }
                Changes { added, removed, rearranged: diff.rearranged }
            })
        };
        fn loom_token_removed(old:*const i64,before:usize,list:*const i64,after:usize,output:*mut i64,capacity:usize) -> usize = 0, {
            let removed = lend_optional(old, before, |old| lend_optional(list, after, |list| {
                Some(Difference::removed_ids(old?, list?))
            }));
            let Some(indices) = removed else { return 0 };
            if indices.len() > capacity || indices.is_empty() {
                return 0;
            }
            lend_written(output, indices.len(), |out| {
                let Some(out) = out else { return 0 };
                for (dst, &index) in out.iter_mut().zip(&indices) {
                    *dst = index as i64;
                }
                indices.len()
            })
        };
        fn loom_token_text(changed:bool,matches:bool) -> u8 = 0, Field::text_change(changed, matches) as u8;
        fn loom_token_forward(previous:isize,start:usize) -> bool = false, {
            let mut caret = Caret::default();
            caret.moved(usize::try_from(previous).ok().map(|p| p..p), start..start);
            caret.forward
        };
        fn loom_token_character(forward:bool,start:usize,length:usize,focused:bool,count:usize) -> Character = Character::default(), {
            let range = Caret { forward }.character(start..start.saturating_add(length), focused, count);
            Character { location: range.start, length: range.len() }
        };
        fn loom_token_line(text:f64,width:f64,padding:f64) -> f64 = width, Caret::line_width(text, width, padding);
        fn loom_token_offset(character:ControlRect,padding:f64,from:f64,width:f64,line:f64) -> f64 = from, Caret::offset(character.into(), padding, from, width, line);
        fn loom_token_ink(selected:bool,failed:bool) -> u8 = 0, Ink::new(selected, failed) as u8;
        fn loom_token_lighter(component:f64) -> f64 = component, Ink::lighter(component);
        fn loom_token_focuses(hit:bool,enabled:bool,placeholder:bool) -> bool = false, Press::focuses(hit, enabled, placeholder);
        fn loom_token_click(same:bool,down:bool,up:bool) -> u8 = 0, {
            match Press::click(Hit { token: 0, clear: down }, Hit { token: u64::from(!same), clear: up }) {
                None => 0,
                Some(Click::Select(_)) => 1,
                Some(Click::Remove(_)) => 2,
            }
        };
        fn loom_token_limit(view:Viewport) -> f64 = 0., view.scroll().limit();
        fn loom_token_overflows(view:Viewport) -> bool = false, view.scroll().overflows();
        fn loom_token_bounds(view:Viewport) -> ControlRect = ControlRect::default(), view.scroll().bounds().into();
        fn loom_token_knob(view:Viewport) -> ControlRect = ControlRect::default(), view.scroll().knob().map(Into::into).unwrap_or_default();
        fn loom_token_move(view:Viewport,y:f64) -> f64 = view.offset, {
            let mut scroll = view.scroll();
            scroll.move_to(y);
            scroll.offset
        };
        fn loom_token_wheel(view:Viewport,delta:f64,precise:bool) -> f64 = view.offset, view.scroll().wheel_target(delta, precise);
        fn loom_token_host(view:Viewport,rect:ControlRect,frame:ControlRect) -> ControlRect = ControlRect::default(), view.scroll().host_rect(rect.into(), frame.into()).into();
        fn loom_token_visible(view:Viewport,rect:ControlRect,frame:ControlRect) -> ControlRect = ControlRect::default(), view.scroll().visible_rect(rect.into(), frame.into()).map(Into::into).unwrap_or_default();
    }
    #[test]
    fn token_changes_require_capacity_for_both_lists() {
        let old = [i64::MIN, 5, 6];
        let new = [6, i64::MAX];
        let mut output = [-1; 3];
        let convert = |out: &mut [i64]| loom_token_changes(
            old.as_ptr(), old.len(), new.as_ptr(), new.len(), false, out.as_mut_ptr(), out.len(),
        );
        let short = convert(&mut output[..2]);
        assert_eq!((short.added, short.removed), (0, 0));
        assert_eq!(output, [-1; 3]);
        let changes = convert(&mut output);
        assert_eq!((changes.added, changes.removed), (1, 2));
        assert_eq!(output, [1, 0, 1]);
        let remove = |out: &mut [i64]| loom_token_removed(
            old.as_ptr(), old.len(), new.as_ptr(), new.len(), out.as_mut_ptr(), out.len(),
        );
        assert_eq!(remove(&mut output[..1]), 0);
        assert_eq!(output, [1, 0, 1]);
        assert_eq!(remove(&mut output), 2);
        assert_eq!(output, [0, 1, 1]);
    }

}

use loom_runtime::controls::shown_text;

#[repr(C)]
#[derive(Clone, Copy)]
struct ShownRange {
    start: isize,
    end: isize,
}

const NO_RANGE: ShownRange = ShownRange { start: -1, end: -1 };

fn shown_string<T>(text: *const u8, length: usize, work: impl FnOnce(&str) -> Option<T>) -> Option<T> {
    if length > 16 * 1024 * 1024 { return None; }
    lend(text, length, |data| work(std::str::from_utf8(data?).ok()?))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shown_holds(start: isize, length: isize, limit: isize) -> bool {
    guard(false, || shown_text::holds(start, length, limit))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shown_range(text: *const u8, count: usize, offset: isize, utf16: bool, paragraph: bool) -> ShownRange {
    guard(NO_RANGE, || shown_string(text, count, |s| {
        let range = if paragraph {
            shown_text::paragraph(s, offset.max(0) as usize, utf16)
        } else {
            if utf16 && offset < 0 { return None; }
            shown_text::word(s, offset.max(0) as usize, utf16)?
        };
        Some(ShownRange { start: range.start as isize, end: range.end as isize })
    }).unwrap_or(NO_RANGE))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shown_copy(text: *const u8, count: usize, start: isize, end: isize, utf16: bool) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| shown_string(text, count, |s| {
        let range = usize::try_from(start).ok()?..usize::try_from(end).ok()?;
        Some(shown_text::copy(s, range, utf16)?.as_bytes().to_vec())
    })))
}

#[unsafe(no_mangle)]
extern "C" fn loom_shown_matches(text: *const u8, count: usize, query: *const u8, length: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || crate::bytes(|| shown_string(text, count, |s| {
        shown_string(query, length, |q| {
            let mut bytes = Vec::new();
            shown_text::matches(s, q, |range| {
                bytes.extend_from_slice(&(range.start as u32).to_le_bytes());
                bytes.extend_from_slice(&(range.len() as u32).to_le_bytes());
            });
            Some(bytes)
        })
    })))
}

use loom_render::text::{block_layout, line_metrics, stack as label_stack};

numbers!(block_layout::Block block_layout::Flow);

control_calls! {
    fn loom_block_begin(options:block_layout::Options, blocks:*const block_layout::Block, count:usize)
        -> block_layout::Flow = block_layout::Flow { done: true, ..Default::default() },
        lend(blocks, count, |items| block_layout::Flow::new(&options, items.unwrap_or_default()));
    fn loom_block_advance(flow:*mut block_layout::Flow, options:block_layout::Options,
                          blocks:*const block_layout::Block, count:usize, length:isize, width:f64, rtl:bool) -> bool = false,
        edit(blocks, count, flow, 1, |items, output| {
            output[0].advance(&options, items, length, width, rtl);
            true
        }) == DONE;
}

control_calls! {
    fn loom_label_tabs(clusters:*mut line_fit::Shaped, count:usize, rtl:bool) -> () = (),
        lend_written(clusters, count, |cs| {
            if let Some(cs) = cs {
                line_fit::resolve_tabs(cs, rtl);
            }
        });
    fn loom_label_settle(clusters:*const line_fit::Shaped, count:usize, start:usize, rtl:bool,
                         levels:*mut isize, length:usize) -> bool = false, {
        change((clusters, count), (no_input(), 0), (no_input(), 0), (levels, length), |cs, _, _, levels| {
            cs.get(start..).and_then(|line| line.get(..length)).is_some_and(|line| line_metrics::settle(line, rtl, levels))
        }) == DONE
    };
    fn loom_label_measure(clusters:*const line_fit::Shaped, count:usize, start:usize, length:usize, rtl:bool,
                          levels:*const isize, directions:usize, order:*mut usize) -> line_metrics::Metrics = Default::default(), {
        let mut metrics = None;
        change((clusters, count), (levels, directions), (no_input(), 0), (order, directions), |cs, levels, _, order| {
            metrics = cs.get(start..).and_then(|line| line.get(..length))
                .and_then(|line| line_metrics::measure(line, rtl, levels, order));
            metrics.is_some()
        });
        metrics.unwrap_or_default()
    };
    fn loom_label_step(stack:label_stack::Stack, line:isize, remaining:isize, count:isize) -> u32 = label_stack::STOP,
        stack.step(line, remaining, count);
    fn loom_label_placement(stack:label_stack::Stack, lines:usize, alignment:u8,
                            height:f64, spacing:f64, lift:f64) -> label_stack::Placement = Default::default(),
        stack.placement(lines, alignment, height, spacing, lift);
    fn loom_label_lift(height:f64, spacing:f64, cap:f64, reference_height:f64, reference_cap:f64) -> f64 = 0.,
        label_stack::lift(height, spacing, cap, reference_height, reference_cap);
    fn loom_label_cut_width(width:f64, limit:f64, measured:f64, attempt:usize) -> f64 = 0.,
        label_stack::cut_width(width, limit, measured, attempt);
    fn loom_label_last(ink:f64, width:f64, room:f64, mark:f64) -> u32 = label_stack::FITS,
        label_stack::last_line(ink, width, room, mark);
    fn loom_label_clip(clusters:*const line_fit::Shaped, count:usize, levels:*const isize, length:usize,
                       room:f64, truncation:u8, rtl:bool) -> label_stack::Clip = Default::default(),
        lend(clusters, count, |cs| lend(levels, length, |levels| {
            cs.zip(levels).map(|(cs, levels)| label_stack::clip(cs, levels, room, truncation, rtl)).unwrap_or_default()
        }));
}

use loom_render::text::glyph_reuse;
use loom_render::text::line_geometry::{self, Caret, Extent, Hit, Placed, Row, Run};
numbers!(Placed Run Row);

control_calls! {
    fn loom_label_place(clusters:*const line_fit::Shaped, count:usize, rtl:bool, levels:*const isize, directions:usize,
                        order:*const usize, start:f64, placed:*mut Placed) -> isize = -1, {
        let mut kept = None;
        change((clusters, count), (levels, directions), (order, directions), (placed, count), |cs, levels, order, placed| {
            kept = line_geometry::place(cs, rtl, levels, order, start, placed);
            kept.is_some()
        });
        kept.map_or(-1, |kept| kept as isize)
    };
    fn loom_glyph_plain(unit:u16) -> bool = false, glyph_reuse::plain(unit);
    fn loom_glyph_reuse(text:*const u8, length:usize, borders:*const isize, count:usize) -> bool = false,
        lend(text, length, |bytes| lend(borders, count, |edges| {
            bytes.zip(edges).is_some_and(|(bytes, edges)| glyph_reuse::keeps_glyphs(bytes, edges))
        }));
    fn loom_label_caret(placed:*const Placed, count:usize, logical:usize, location:isize, length:isize, index:isize) -> Caret = Caret::default(),
        lend(placed, count, |gs| gs.map(|gs| line_geometry::caret(gs, logical, location, length, index)).unwrap_or_default());
    fn loom_label_character(placed:*const Placed, count:usize, x:f64, fallback:isize) -> isize = fallback,
        lend(placed, count, |gs| gs.map_or(fallback, |gs| line_geometry::character(gs, x, fallback)));
    fn loom_label_glyph(placed:*const Placed, count:usize, x:f64) -> Hit = Hit::default(),
        lend(placed, count, |gs| gs.map(|gs| line_geometry::glyph(gs, x)).unwrap_or_default());
    fn loom_label_extent(placed:*const Placed, count:usize, location:isize, length:isize) -> Extent = Extent::default(),
        lend(placed, count, |gs| gs.map(|gs| line_geometry::extent(gs, location, length)).unwrap_or_default());
    fn loom_label_runs(placed:*const Placed, count:usize, runs:*mut Run) -> isize = -1, {
        let mut found = None;
        change((placed, count), (no_input(), 0), (no_input(), 0), (runs, count), |gs, _, _, runs| {
            found = line_geometry::runs(gs, runs);
            found.is_some()
        });
        found.map_or(-1, |found| found as isize)
    };
    fn loom_label_row_at(rows:*const Row, count:usize, y:f64) -> isize = -1,
        lend(rows, count, |rows| rows.and_then(|rows| line_geometry::row_at(rows, y)).map_or(-1, |row| row as isize));
    fn loom_label_row_of(rows:*const Row, count:usize, index:isize, length:isize) -> isize = -1,
        lend(rows, count, |rows| rows.and_then(|rows| line_geometry::row_of(rows, index, length)).map_or(-1, |row| row as isize));
}

#[cfg(test)]
#[test]
fn loom_label_geometry_refuses_missing_and_short_buffers() {
    let cs = [(0, 4.), (1, 6.)].map(|(location, advance)| line_fit::Shaped { location, advance, length: 1, ..Default::default() });
    let mut placed = [Placed::default(); 2];
    let none = std::ptr::null();
    assert_eq!(loom_label_place(cs.as_ptr(), 2, false, [].as_ptr(), 0, [].as_ptr(), 0., placed.as_mut_ptr()), 2);
    assert_eq!((placed[1].x, placed[1].logical), (4., 1));
    assert_eq!(loom_label_place(cs.as_ptr(), 2, false, [].as_ptr(), 0, [].as_ptr(), 0., std::ptr::null_mut()), -1);
    assert_eq!(loom_label_place(cs.as_ptr(), 2, false, [0].as_ptr(), 1, [0].as_ptr(), 0., placed.as_mut_ptr()), -1);
    assert_eq!(loom_label_caret(placed.as_ptr(), 2, 2, 0, 2, 1), Caret { primary: 4., secondary: 4. });
    assert_eq!(loom_label_caret(placed.as_ptr(), 2, 9, 0, 2, 1), Caret::default());
    assert_eq!(loom_label_caret(none, 2, 2, 0, 2, 1), Caret::default());
    assert_eq!((loom_label_character(placed.as_ptr(), 2, 9., -1), loom_label_character(none, 2, 9., -7)), (2, -7));
    assert_eq!((loom_label_glyph(placed.as_ptr(), 2, 3.), loom_label_glyph(none, 2, 3.)), (Hit { location: 0, found: true }, Hit::default()));
    assert_eq!(loom_label_extent(placed.as_ptr(), 2, 0, 2), Extent { min: 0., max: 10., found: true });
    assert_eq!(loom_label_extent(none, 2, 0, 2), Extent::default());
    let mut runs = [Run::default(); 2];
    assert_eq!((loom_label_runs(placed.as_ptr(), 2, runs.as_mut_ptr()), runs[0].max), (1, 10.));
    assert_eq!(loom_label_runs(placed.as_ptr(), 2, std::ptr::null_mut()), -1);
    let rows = [Row { y: 0., location: 0, length: 2 }, Row { y: 10., location: 2, length: 1 }];
    assert_eq!((loom_label_row_at(rows.as_ptr(), 2, 5.), loom_label_row_at(std::ptr::null(), 2, 5.), loom_label_row_at(rows.as_ptr(), 0, 5.)), (1, -1, -1));
    assert_eq!((loom_label_row_of(rows.as_ptr(), 2, 3, 3), loom_label_row_of(rows.as_ptr(), 2, 4, 3), loom_label_row_of(std::ptr::null(), 2, 1, 3)), (1, -1, -1));
}

#[cfg(test)]
#[test]
fn loom_label_measure_uses_only_the_requested_slice() {
    let cs = [5., 7., 8., 20.].map(|advance| line_fit::Shaped { advance, ..Default::default() });
    let mut order = [0; 2];
    let levels = [1, 1];
    let measure = |start, order: &mut [usize; 2]| {
        loom_label_measure(cs.as_ptr(), cs.len(), start, 2, false, levels.as_ptr(), 2, order.as_mut_ptr())
    };
    assert_eq!(measure(1, &mut order).width, 15.);
    assert_eq!(order, [1, 0]);
    assert_eq!(measure(3, &mut order), line_metrics::Metrics::default());
    assert_eq!(measure(usize::MAX, &mut order), line_metrics::Metrics::default());
}

use crate::access;
use loom_runtime::access::Role;

control_calls! {
    fn loom_access_role(kind:u8,traits:access::Traits) -> u8 = 255, access::role(kind,traits);
    fn loom_access_text(actions:bool,parent:bool,press:bool,links:bool,single:bool) -> u8 = 255, Role::text(actions,parent,press,links,single).map_or(255,|r|r as u8);
    fn loom_access_actions(kind:u8,disabled:bool,interactive:bool,slider:bool,press:bool,link:bool,adjust:bool) -> access::Actions = access::Actions::default(), access::actions(kind,disabled,interactive,slider,press,link,adjust);
    fn loom_access_part(kind:u8,hidden:bool,sensitive:bool,reads:bool,owns:bool,native:bool,scroll:bool,pager:bool) -> u8 = 0, access::part(kind,hidden,sensitive,reads,owns,native,scroll,pager);
    fn loom_access_distance(start:f64,end:f64,low:f64,high:f64) -> f64 = f64::NAN, access::distance(start,end,low,high);
}

#[unsafe(no_mangle)]
extern "C" fn loom_access_named(name: *const u8, length: usize) -> u8 {
    guard(255, || {
        if length > 32 { return 255; }
        shown_string(name, length, Role::named).map_or(255, |r| r as u8)
    })
}

use crate::tab_lens as tab;
use loom_runtime::controls::tabs;

numbers!(tab::Pixels);

fn tab_times<T: Default>(values: *const f64, count: usize, work: impl FnOnce(&[f64]) -> T) -> T {
    if count == 0 {
        return work(&[]);
    }
    lend(values, count, |list| list.map(work).unwrap_or_default())
}

control_calls! {
    fn loom_tab_reordered_index(index:isize, source:isize, destination:isize, count:isize) -> isize = index,
        if index < 0 || source < 0 || destination < 0 || count <= 0 { index }
        else { tabs::reordered_index(index as usize, source as usize, destination as usize, count as usize) as isize };
    fn loom_tab_motion_new(tabs:bool) -> LoomBridgeAnswer = FAILED_ANSWER, tab::new(tabs);
    fn loom_tab_motion_copy(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, tab::copy(id);
    fn loom_tab_motion_follows(id:u64, tabs:bool) -> () = (), tab::with(id, |s| s.follows_tabs = tabs);
    fn loom_tab_motion_place(id:u64, target:ControlRect, progress:f64) -> () = (), tab::place(id, target, progress);
    fn loom_tab_motion_move(id:u64, target:ControlRect, progress:f64, receipt:f64) -> () = (), tab::move_to(id, target, progress, receipt);
    fn loom_tab_motion_remove(id:u64) -> () = (), tab::with(id, |s| s.remove());
    fn loom_tab_motion_until(id:u64, time:f64) -> bool = false, tab::with(id, |s| { s.start(time); s.has_queued() });
    fn loom_tab_motion_settled(id:u64, time:f64) -> bool = false, tab::with(id, |s| s.is_settled(time));
    fn loom_tab_motion_start(id:u64, start:tab::Start, clock:tab::Clock, known:*const f64, count:usize) -> tab::Queue = Default::default(),
        tab_times(known, count, |targets| tab::start(id, start, clock, targets));
    fn loom_tab_motion_spring(delta:f64, from:f64, to:f64) -> tab::Spring = Default::default(), tab::spring(delta, from, to);
    fn loom_tab_motion_hold() -> f64 = 0., loom_glass::lens_motion::TAB_HOLD;
    fn loom_tab_motion_sample(id:u64, mode:u32, time:f64, input:ControlRect, clock:tab::Clock,
                              known:*const f64, count:usize, links:*const f64, length:usize) -> tab::Sample = Default::default(),
        tab_times(known, count, |targets| tab_times(links, length, |times| tab::sample(id, mode, time, input, clock, targets, times)));
    fn loom_tab_motion_follow(id:u64, center:f64, start:f64, width:f64, height:f64, lifted:bool, time:f64, period:f64) -> () = (),
        tab::with(id, |s| s.flex().follow(center, start, loom_glass::Size::new(width, height), lifted, time, period));
    fn loom_tab_motion_centers(id:u64, center:f64, start:f64, progress:f64, time:f64, period:f64, has_period:bool) -> () = (),
        tab::with(id, |s| s.follow_centers(center, start, progress, time, has_period.then_some(period)));
    fn loom_tab_motion_apply(id:u64, input:ControlRect, time:f64) -> ControlRect = input, tab::apply(id, input, time);
    fn loom_tab_motion_soft(value:f64, lower:f64, upper:f64) -> f64 = value, loom_glass::lens_motion::soft(value, (lower, upper));
    fn loom_tab_flex_settled(id:u64, time:f64) -> bool = false, tab::with(id, |s| s.flex().is_settled(time));
    fn loom_tab_lift() -> f64 = 0., loom_glass::tab_lens::TabLens::LIFT;
    fn loom_tab_appearance(height:f64, optics:f64, progress:f64) -> tab::Appearance = Default::default(), tab::appearance(height, optics, progress);
    fn loom_tab_pixels(input:ControlRect, scale:f64) -> tab::Pixels = Default::default(), tab::pixels(input, scale);
    fn loom_tab_edges(input:ControlRect, scale:f64, area:tab::Pixels, out:*mut tab::Pixels, capacity:usize) -> usize = 0, {
        if capacity != 4 { return 0; }
        lend_written(out, capacity, |edges| edges.map_or(0, |slots| tab::edges(input, scale, area, slots)))
    };
    fn loom_tab_ink_blur() -> f64 = 0., loom_glass::tab_ink::HIGHLIGHT_BLUR;
    fn loom_tab_ink_matrix(mode:u32, dark:bool, color:*const f64, count:usize, source:*const f64, length:usize,
                           amount:f64, out:*mut f64, capacity:usize) -> bool = false,
        capacity == 20 && fill_from_two((color,count), (source,length), (out,capacity),
            |rgb, matrix, output| tab::ink(mode, dark, rgb, matrix, amount, output)) == DONE;
}

use crate::navigation::{self as nav, DragInput};
use loom_motion::pages::{PageMetrics, StageGeometry, SwipeTracker};

use loom_runtime::controls::text_drop::{self, Transfer};

control_calls! {
    fn loom_drop_local(flags:u32) -> text_drop::Offer = Default::default(), text_drop::Offer::local(flags);
    fn loom_drag_offer(within:bool,editable:bool) -> text_drop::DragOffer = Default::default(), text_drop::offer(within,editable);
    fn loom_drop_action(copy:bool,movable:bool,generic:bool,same:bool) -> u8 = 0, text_drop::Offer{copy,movable,generic}.action(same) as u8;
    fn loom_drop_inside(index:usize,start:isize,count:usize) -> bool = false, text_drop::inside(index,text_tools::dragged(start,count).as_ref());
    fn loom_drop_target(index:usize,start:isize,count:usize,same:bool) -> isize = -1,
        text_drop::target(index,text_tools::dragged(start,count).as_ref(),same).map_or(-1, |i| i as isize);
    fn loom_drop_removed(start:isize,count:usize,moved:bool,length:usize) -> bool = false,
        text_drop::removed(text_tools::dragged(start,count),moved,length).is_some();
    fn loom_drop_after(index:usize,start:usize,count:usize) -> usize = index, text_drop::after_removal(index,&(start..start.saturating_add(count)));
    fn loom_drop_follow(start:usize,count:usize,location:usize,length:usize,delta:isize) -> isize = -1,
        text_tools::follow_drag(start,count,location,length,delta).unwrap_or(-1);
    fn loom_drop_begin(index:usize,start:isize,count:usize,moving:bool,length:usize) -> Transfer = Transfer{finished:true,..Default::default()},
        Transfer::new(index,text_drop::removed(text_tools::dragged(start,count),moving,length));
    fn loom_drop_reply(step:Transfer,accepted:bool) -> Transfer = Transfer{finished:true,..Default::default()}, step.reply(accepted);
    fn loom_text_service(sends:bool,send_ok:bool,returns:bool,return_ok:bool,selected:bool,editable:bool) -> bool = false,
        text_drop::service(sends.then_some(send_ok),returns.then_some(return_ok),selected,editable);
}

control_calls! {
    fn loom_route_kept(keep:f64,width:f64) -> f64 = 0., PageMetrics{keep_left:keep,..PageMetrics::default()}.kept_left(width);
    fn loom_route_width(stage:nav::Stage) -> f64 = 0., StageGeometry::from(stage).slot_width();
    fn loom_route_duration(stage:nav::Stage,base:f64) -> f64 = base, StageGeometry::from(stage).scaled(base);
    fn loom_route_x(x:f64,width:f64,container:f64,rtl:bool) -> f64 = x, StageGeometry::new(container).page_x(x,width,rtl);
    fn loom_route_retreat(width:f64,depth:f64,full:bool,shift:f64) -> f64 = 0., nav::retreat(width,depth,full,shift);
    fn loom_route_transition(stage:nav::Stage,push:bool,incoming:nav::Route,outgoing:nav::Route,from:f64,interactive:f64,shift:f64) -> nav::Positions = nav::Positions::default(), nav::transition(stage,push,incoming,outgoing,from,interactive,shift);
    fn loom_route_swipe(width:f64,depth:f64,delta:f64,active:f64,previous:f64,full:bool) -> nav::PositionsAtSwipe = nav::PositionsAtSwipe::default(), nav::swipe(width,depth,delta,active,previous,full);
    fn loom_swipe_begins(x:f64,y:f64) -> bool = false, SwipeTracker::begins(x,y);
    fn loom_swipe_delta(x:f64,inverted:bool,rtl:bool) -> f64 = 0., SwipeTracker::finger_delta(x,inverted,rtl);
    fn loom_swipe_track(state:nav::Sample,delta:f64,now:f64) -> nav::Sample = state, state.track(delta,now);
    fn loom_swipe_commit(state:nav::Sample,width:f64,now:f64,cancelled:bool,flings:bool) -> bool = false, state.tracker().should_commit(width,now,cancelled,flings);
    fn loom_reveal_center(viewport:f64,top:f64,bottom:f64,content:f64,scale:f64,row:f64,height:f64) -> f64 = f64::NAN, nav::center(viewport,top,bottom,content,scale,row,height);
    fn loom_reorder_lift(drag:DragInput,x:f64,y:f64) -> bool = false, drag.lift(x,y);
    fn loom_reorder_hold(drag:DragInput,x:f64,y:f64) -> bool = false, drag.finish(x,y);
    fn loom_reorder_position(drag:DragInput,x:f64,y:f64,ox:f64,oy:f64,cx:f64,cy:f64,start:f64) -> ControlRect = ControlRect::default(), drag.position(x,y,ox,oy,cx,cy,start);
    fn loom_reorder_scroll(drag:DragInput,x:f64,y:f64,frame:ControlRect) -> f64 = 0., drag.scroll(x,y,frame);
}

use loom_render::text::line_fit;

numbers!(isize line_fit::Shaped line_fit::Scalar line_fit::Reading);

control_calls! {
    fn loom_cluster_prepare(clusters:*mut line_fit::Shaped, count:usize, kept:usize,
                            units:*const u16, length:usize, offset:isize, breaks:*const isize,
                            total:usize, fallback:*const line_fit::Scalar, scalars:usize) -> line_fit::Breaks = Default::default(), {
        let mut plan = None;
        change((units, length), (breaks, total), (fallback, scalars), (clusters, count), |units, breaks, fallback, cs| {
            plan = line_fit::prepare(cs, kept, units, offset, breaks, fallback);
            plan.is_some()
        });
        plan.unwrap_or_default()
    };
    fn loom_cluster_unchanged(parts:*const line_fit::Reading,count:usize,earlier:*const line_fit::Reading,total:usize) -> isize = 0,
        lend(parts, count, |a| lend(earlier, total, |b| a.zip(b).map_or(0, |(a,b)| line_fit::Reading::unchanged(a, b))));
    fn loom_cluster_rtl(parts:*const line_fit::Reading,count:usize,start:isize) -> bool = false,
        lend(parts, count, |parts| parts.is_some_and(|ps| line_fit::Reading::right_to_left(ps, start)));
    fn loom_cluster_index(clusters:*const line_fit::Shaped,count:usize,start:isize) -> usize = 0,
        lend(clusters, count, |cs| cs.map_or(0, |cs| line_fit::index_at(cs, start)));
    fn loom_cluster_levels(parts:*const line_fit::Reading,count:usize,clusters:*const line_fit::Shaped,total:usize,first:usize,out:*mut isize,length:usize) -> u32 = FAILED,
        fill_from_two((parts,count), (clusters,total), (out,length), |ps,cs,levels| {
            cs.get(first..).and_then(|rest| rest.get(..length)).is_some_and(|range| line_fit::Reading::levels(ps, range, levels))
        });
    fn loom_cluster_line(clusters:*const line_fit::Shaped,count:usize,parts:*const line_fit::Reading,total:usize,length:isize,start:isize,width:f64,wrap:bool)
        -> line_fit::LineRange = Default::default(),
        lend(clusters, count, |cs| lend(parts, total, |ps| {
            cs.zip(ps).map(|(cs,ps)| line_fit::line_range(cs, ps, length, start, width, wrap)).unwrap_or_default()
        }));
    fn loom_text_span_font(data:*const u8,count:usize,scalar:bool,out:*mut u32,length:usize) -> usize = 0,
        if overlaps(data,count,out,length) { 0 } else {
            lend(data,count,|data|lend_mut(out,length,|out|data.zip(out).and_then(|(data,out)|crate::page::fonts::merge(data,scalar,out)).unwrap_or(0)))
        };
    fn loom_text_limits() -> loom_runtime::environment::TextLimits = Default::default(), loom_runtime::environment::LIMITS;
    fn loom_text_ink_scale(scale:f64) -> f64 = 0., loom_runtime::environment::ink_scale(scale).unwrap_or(0.);
    fn loom_text_container(width:f64) -> f64 = 0., loom_runtime::environment::positive_width(width)
        .filter(|w| *w < f64::MAX).map(loom_runtime::environment::container_room).unwrap_or(0.);
    fn loom_text_width(width:f64) -> f64 = f64::MAX, loom_runtime::environment::positive_width(width).unwrap_or(f64::MAX);
    fn loom_text_limit(count:i64) -> i64 = 0, loom_runtime::environment::line_limit(count);
    fn loom_text_outline(x:f64,y:f64,width:f64,height:f64,scale:f64) -> loom_runtime::environment::InkBounds = Default::default(),
        loom_runtime::environment::outline(x, y, width, height, scale);
    fn loom_text_measurement(key:*const u8,length:usize,spans:bool,rendered:bool) -> loom_runtime::environment::TextMeasurement = Default::default(),
        code_text(key, length, Default::default(), |name| loom_runtime::environment::TextMeasurement::new(name, spans, rendered).unwrap_or_default());
    fn loom_text_answer_width(plan:loom_runtime::environment::TextMeasurement,width:f64,height:f64,lines:i64) -> f64 = -1.,
        plan.width(width, height, lines).unwrap_or(-1.);
    fn loom_text_font_size(n:f64) -> f64 = 13., crate::page::fonts::size(n);
    fn loom_text_font(n:f64,kern:f64,name:usize,style:usize,markdown:usize,design:*const u8,d:usize,truncation:*const u8,t:usize)
        -> crate::page::fonts::Font = Default::default(),
        lend(design,d,|a|lend(truncation,t,|b|crate::page::fonts::font(n,kern,name,style,markdown,a.unwrap_or_default(),b.unwrap_or_default())));
    fn loom_cluster_fit(clusters:*const line_fit::Shaped, count:usize, start:usize, width:f64,
                        rtl:bool, wrap:bool) -> line_fit::Fit = Default::default(),
        lend(clusters, count, |cs| cs.map(|cs| line_fit::fit(cs, start, width, rtl, wrap)).unwrap_or_default());
    fn loom_cluster_retreat(clusters:*const line_fit::Shaped, count:usize, start:usize, end:usize) -> usize = start,
        lend(clusters, count, |cs| cs.map_or(start, |cs| line_fit::retreat(cs, start, end)));
    fn loom_cluster_widths(clusters:*const line_fit::Shaped, count:usize, start:usize,
                           ends:*const isize, lines:usize, width:f64) -> line_fit::Widths = Default::default(),
        lend(clusters, count, |cs| lend(ends, lines, |ends| {
            cs.zip(ends).and_then(|(cs, ends)| line_fit::widths(cs, start, ends, width)).unwrap_or_default()
        }));
}

#[cfg(test)]
mod cluster_tests {
    use super::*;

    #[test]
    fn loom_cluster_prepare_rejects_missing_or_overlapping_storage() {
        let mut cs = [line_fit::Shaped { length: 1, tab: 1, ..Default::default() }];
        let ptr = cs.as_mut_ptr();
        let fallback = [line_fit::Scalar::default()];
        let prepare = |input| loom_cluster_prepare(ptr, 1, 0, input, 1, 0, [1].as_ptr(), 1, fallback.as_ptr(), 0);
        assert!(!prepare(null()).tabs);
        assert!(!prepare(ptr.cast()).tabs);
        assert_eq!(cs[0].allowed, 0);
        assert!(prepare([9].as_ptr()).tabs);
        assert_eq!(cs[0].allowed, 1);
    }

    #[test]
    fn loom_cluster_fit_and_reuse_require_readable_clusters() {
        let cs = [line_fit::Shaped { length: 1, advance: 7., ..Default::default() }];
        let ends = [1];
        assert_eq!(loom_cluster_fit(null(), 1, 0, 7., false, true).end, 0);
        assert_eq!(loom_cluster_fit(cs.as_ptr(), 1, 0, 7., false, true).end, 1);
        assert_eq!(loom_cluster_widths(cs.as_ptr(), 1, 0, null(), 1, 7.).upper, 0.);
        assert_eq!(loom_cluster_widths(cs.as_ptr(), 1, 0, ends.as_ptr(), 1, 7.).lower, 7.);
        assert_eq!(loom_cluster_retreat(cs.as_ptr(), 1, 0, usize::MAX), 0);
    }
}

use crate::find_text;

numbers!(find_text::Glyph);

#[unsafe(no_mangle)]
extern "C" fn loom_find_segments(glyphs: *const find_text::Glyph, count: usize) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER, || {
        if count>1_048_576 { return REFUSED_ANSWER; }
        crate::bytes(|| lend(glyphs,count,|gs| find_text::segments(gs?)))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_find_glyphs(glyphs: *const find_text::Glyph,count:usize, start:isize, length:isize, join:bool, result:*mut find_text::Glyph, capacity:usize) -> usize {
    guard(0, || {
        if count>1_048_576 || capacity!=count || overlaps(glyphs,count,result,capacity) {return 0;}
        lend(glyphs,count,|gs| {
            let Some(gs)=gs else {return 0;};
            let found=find_text::visible(gs,start,length,join);
            lend_written(result,capacity,|output| {
                let Some(target)=output.and_then(|o|o.get_mut(..found.len())) else {return 0;};
                target.copy_from_slice(&found);
                found.len()
            })
        })
    })
}

control_calls! {
    fn loom_shown_unit(clicks:isize,whole:bool) -> u8 = 0, find_text::unit(clicks,whole);
    fn loom_shown_extend(start:isize,end:isize,index:isize) -> ShownRange = NO_RANGE, if index < 0 {ShownRange{start,end}} else {ShownRange{start:start.min(index),end:end.max(index)}};
    fn loom_shown_pressed(x:f64,y:f64,px:f64,py:f64) -> bool = false, find_text::pressed(x,y,px,py);
    fn loom_shown_origin(content:ControlRect,width:f64,height:f64,center:bool,end:bool) -> ControlRect = ControlRect::default(), find_text::origin(content,width,height,center,end);
    fn loom_find_omission(laid:bool,secret:bool,empty:bool,displayed:bool,plain:bool) -> u8 = 0, find_text::omission(laid,secret,empty,displayed,plain);
    fn loom_find_entry(current:bool,index:isize,count:isize,start:isize,length:isize,limit:isize) -> bool = false, current && index>=0 && index<count && length>0 && shown_text::holds(start,length,limit);
}

use loom_runtime::access as spoken;

control_calls! {
    fn loom_access_chevron(point:u32) -> bool = false, char::from_u32(point).is_some_and(spoken::is_chevron);
    fn loom_access_shown_frame(clipped:bool,offscreen:bool,trusted:bool,visible:bool) -> u8 = 0, if trusted && !clipped && (offscreen || visible) {1} else if visible {2} else {0};
    fn loom_access_allowed(disabled:bool,hidden:bool,handler:bool,offered:bool) -> bool = false, !disabled && !hidden && handler && offered;
    fn loom_access_slider(kind:u8,disabled:bool,interactive:bool) -> bool = false, access::actions(kind,disabled,false,interactive,false,false,false).edit;
    fn loom_access_index(index:f64,length:usize) -> isize = -1, if index>=0. && index.fract()==0. && index<length as f64 {index as isize} else {-1};
}

#[unsafe(no_mangle)]
extern "C" fn loom_access_flags(name:*const u8,length:usize) -> u8 {
    guard(1, || {
        if length>32 {return 0;}
        shown_string(name,length,|s|Some(match s {
            "none"=>1,
            "sensitive"=>2,
            "tabGroup"=>4,
            _ if Role::exposes_children(s)=>12,
            _=>0,
        })).unwrap_or(1)
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_access_trim(text:*const u8,length:usize,chevrons:bool) -> LoomBridgeAnswer {
    guard(FAILED_ANSWER,|| crate::bytes(|| shown_string(text,length,|s| {
        Some(if chevrons {spoken::trimmed(s)} else {spoken::trim_text(s.to_owned())}.into_bytes())
    })))
}

#[unsafe(no_mangle)]
extern "C" fn loom_access_single_link(text:*const u8,length:usize,start:isize,count:isize) -> bool {
    guard(false, || shown_string(text,length,|s|{
        let from=usize::try_from(start).ok()?;
        let end=from.checked_add(usize::try_from(count).ok()?)?;
        Some(spoken::is_single_link(s,from..end))
    }).unwrap_or(false))
}
use crate::flight;

numbers!(ControlRect);

control_calls! {
    fn loom_flight_prune(count:isize) -> bool = false, flight::prune(count);
    fn loom_reorder_offset(index:isize,delta:isize,low:isize,high:isize) -> isize = -1, nav::reorder_offset(index,delta,low,high);
    fn loom_reorder_spring(drag:DragInput,followed:bool) -> bool = false, drag.springs(followed);
}

control_calls! {
    fn loom_glass_uniforms(kind:u32,words:*const u64,count:usize,values:*mut f32,length:usize) -> u32 = FAILED, {
        if count > glass::uniforms::MAX_WORDS || length > loom_glass::layout::COUNT {
            REFUSED
        } else {
            fill(words, count, values, length, |input, out| glass::uniforms::pack(kind, input, out))
        }
    };
    fn loom_glass_union(frames:*const f64,count:usize) -> loom_glass::Rect = loom_glass::Rect::default(),
        lend(frames, count, |input| glass::plan::union(input.unwrap_or_default()));
    fn loom_glass_capture(frame:loom_glass::Rect,margin:f64,scale:f64,snap:*const u8,length:usize) -> loom_glass::Capture = loom_glass::Capture::default(),
        lend(snap, length, |text| loom_glass::Capture::for_frame(frame, margin, scale, loom_glass::Snap::parse(text.and_then(|t| str::from_utf8(t).ok()).unwrap_or_default())));
    fn loom_glass_pyramid(request:glass::plan::Request,format:*const u8,length:usize,numbers:*const f64,count:usize,low:u64,high:u64)
        -> loom_glass::PyramidPlan = loom_glass::PyramidPlan::default(),
        lend(format, length, |text| lend(numbers, count, |v|
            request.plan(glass::plan::inputs(v.unwrap_or_default(), low, high), text.and_then(|t| str::from_utf8(t).ok()).unwrap_or_default())));
    fn loom_glass_max_blur(numbers:*const f64,count:usize,low:u64,high:u64) -> f64 = 0.,
        lend(numbers, count, |v| loom_glass::PyramidPlan::max_blur_radius_points(&glass::plan::inputs(v.unwrap_or_default(), low, high)));
    fn loom_glass_pyramid_equal(a:loom_glass::PyramidPlan,b:loom_glass::PyramidPlan) -> bool = false, a == b;
    fn loom_glass_lossy(w:i64,h:i64) -> bool = false, loom_glass::PyramidPlan::lossy_bounds([w,h]);
    fn loom_glass_geometry(plan:loom_glass::PyramidPlan) -> loom_glass::Capture = loom_glass::Capture::default(), plan.geometry();
    fn loom_glass_skips_pyramid(plan:loom_glass::PyramidPlan) -> bool = false, plan.skips_pyramid();
    fn loom_glass_pyramid_bounds(plan:loom_glass::PyramidPlan) -> glass::plan::Pixels = glass::plan::Pixels::default(), glass::plan::Pixels::from(plan.pyramid_bounds());
    fn loom_glass_capture_lossy_by_rule(plan:loom_glass::PyramidPlan) -> bool = false, plan.capture_lossy_by_rule();
    fn loom_glass_pyramid_lossy_by_rule(plan:loom_glass::PyramidPlan) -> bool = false, plan.pyramid_lossy_by_rule();
    fn loom_glass_tex_coord_base(plan:loom_glass::PyramidPlan) -> glass::plan::Pixels = glass::plan::Pixels::default(), glass::plan::Pixels::from(plan.tex_coord_base());
    fn loom_glass_cap_origin_canvas(plan:loom_glass::PyramidPlan) -> glass::plan::Pixels = glass::plan::Pixels::default(), glass::plan::Pixels::from(plan.cap_origin_canvas());
    fn loom_glass_l0_origin_canvas(plan:loom_glass::PyramidPlan) -> glass::plan::Pixels = glass::plan::Pixels::default(), glass::plan::Pixels::from(plan.l0_origin_canvas());
    fn loom_glass_stored_size(plan:loom_glass::PyramidPlan) -> glass::plan::Pixels = glass::plan::Pixels::default(), glass::plan::Pixels::from(plan.stored_size());
    fn loom_glass_model(words:*const u64,count:usize,pixels:*const u8,length:usize) -> LoomBridgeAnswer = FAILED_ANSWER,
        lend(words, count, |input| lend(pixels, length, |pixels| glass::code::read(input, pixels)));
    fn loom_glass_recipe(input:*const f64,count:usize,values:*mut f64,length:usize) -> u32 = FAILED, {
        if length > glass::recipe::SCENE { REFUSED }
        else { fill(input, count, values, length, glass::recipe::write) }
    };
    fn loom_glass_edge_highlight(scale:f64) -> f64 = 0., loom_glass::Recipe::edge_highlight(scale);
    fn loom_glass_composite(input:*const f64,count:usize,rows:*mut f64,length:usize) -> u32 = FAILED, {
        if !matches!(count, 3 | 7) || length != 24 {
            REFUSED
        } else {
            fill(input, count, rows, length, glass::uniforms::composite)
        }
    };
    fn loom_glass_blur_fill(lighten:f64,darken:f64,normal:f64) -> glass::uniforms::Fill = glass::uniforms::Fill::default(),
        glass::uniforms::blur_fill(lighten, darken, normal);
    fn loom_glass_shadow_vibrancy(opacity:f64,contribution:f64) -> f64 = 0., loom_glass::shadow_vibrancy(opacity, contribution);
    fn loom_glass_half(x:f32) -> f32 = x, loom_glass::half_round(x);
    fn loom_glass_variant(c:bool,r:bool,e:bool,out:*mut u8,length:usize) -> usize = 0, {
        let name = loom_glass::Variant { c, r, e }.name();
        lend_mut(out,length,|bytes| {
            let Some(dest) = bytes.and_then(|b|b.get_mut(..name.len())) else {return 0};
            dest.copy_from_slice(name.as_bytes());
            name.len()
        })
    };
    fn loom_glass_layout() -> LoomBridgeAnswer = FAILED_ANSWER, crate::bytes(|| {
        use loom_glass::layout::{COUNT, FIELDS, MAX_ELEMENTS};
        let mut data = Vec::with_capacity(2048);
        for count in [COUNT, MAX_ELEMENTS, FIELDS.len()] {
            data.extend(u32::try_from(count).ok()?.to_le_bytes());
        }
        for (name, offset) in FIELDS {
            data.extend(u32::try_from(name.len()).ok()?.to_le_bytes());
            data.extend_from_slice(name.as_bytes());
            data.extend(u32::try_from(offset).ok()?.to_le_bytes());
        }
        Some(data)
    });
    fn loom_glass_hdr_scale(maximum:f64,headroom:f64) -> f64 = 1., loom_glass::hdr_scale(maximum, headroom);
}

control_calls! {
    fn loom_find_scan(total:isize,processed:isize,rows:isize,glyphs:isize,results:isize,omitted:bool) -> find_text::Scan = find_text::Scan::default(), find_text::scan(total,processed,rows,glyphs,results,omitted);
    fn loom_find_supports(code:u8,pager:bool,width:f64,height:f64) -> bool = false, find_text::supports(code,pager,width,height);
    fn loom_find_style(plain:bool,counter_empty:bool,roll_null:bool,effects:bool,frames:bool,above:bool,below:bool) -> bool = false, plain && counter_empty && roll_null && !effects && !frames && !above && !below;
    fn loom_find_keep(complete:bool,size:isize,room:isize) -> bool = false, complete && size<=room;
    fn loom_find_notify(observed:bool,notifying:bool) -> bool = false, observed && !notifying;
}

control_calls! {
    fn loom_selection_press(clicks:isize,shift:bool,native:bool,disabled:bool,whole:bool) -> find_text::SelectionPress = find_text::SelectionPress::default(), find_text::selection(clicks,shift,native,disabled,whole);
    fn loom_selection_hit(x:f64,y:f64,width:f64,height:f64) -> bool = false, crate::page::selection::hit(x,y,width,height);
    fn loom_selection_word(index:isize,lower:isize,upper:isize,length:isize) -> isize = -1, index.min(upper.saturating_sub(1)).max(lower).min(length.saturating_sub(1));
    fn loom_selection_union(a:isize,b:isize,c:isize,d:isize) -> ShownRange = NO_RANGE, {
        let range = crate::page::selection::union(a..b,c..d);
        ShownRange { start: range.start, end: range.end }
    };
    fn loom_selection_piece(previous:ShownRange,line:isize,lower:isize,upper:isize,a:isize,i:isize,b:isize,j:isize) -> ShownRange = NO_RANGE, find_text::select_piece((previous.start,previous.end),line,(lower,upper),(a,i),(b,j)).map_or(NO_RANGE,|(start,end)|ShownRange{start,end});
    fn loom_selection_stale(has_box:bool,unchanged:bool) -> bool = false, has_box && !unchanged;
}
control_calls! {
    fn loom_scroll_fraction(view:scroll::Viewport) -> f64 = 0., view.position().scrolled_percent();
    fn loom_scroll_page_percent(view:scroll::Viewport) -> f64 = 100., view.position().page_percent();
    fn loom_scroll_page_length(view:scroll::Viewport) -> f64 = 1., view.position().page_length;
    fn loom_scroll_turn(view:scroll::Viewport,direction:u8) -> f64 = f64::NAN, view.turn(direction);
    fn loom_scroll_at_percent(view:scroll::Viewport,percent:f64) -> f64 = f64::NAN, view.position().at_percent(percent);
    fn loom_scroll_move(view:scroll::Viewport,delta:f64) -> f64 = f64::NAN, view.motion(delta);
    fn loom_scroll_bottom(value:f64,limit:f64) -> bool = false, value>=limit-0.5;
    fn loom_glide_tick(id:u64,time:f64,current:f64,limit:f64,prepare:bool) -> scroll::GlideTick = scroll::GlideTick::new(current,true,current,limit,false), crate::with::<GlidePlan,_>(id,|p|scroll::GlideTick::at(p,time,current,limit,prepare)).unwrap_or_else(||scroll::GlideTick::new(current,true,current,limit,false));
}
control_calls! {
    fn loom_scroll_ratio(view:scroll::Viewport) -> f64 = 0., { let p=view.position(); if p.furthest>0. { p.value/p.furthest } else {0.} };
    fn loom_wheel_policy(phase:u64,momentum:u64,precise:bool,can_defer:bool,hold:bool) -> scroll::WheelPolicy = scroll::WheelPolicy::default(), scroll::WheelPolicy::event(phase,momentum,precise,can_defer,hold);
    fn loom_wheel_direct(period:f64,divisor:f64,elapsed:f64) -> bool = false, scroll::steps_directly(period,divisor,elapsed);
    fn loom_wheel_frame_end(active:bool,queued:bool,dirty:bool,tracking:bool,gliding:bool,rendered:bool,elapsed:f64,gesture:f64,idle:f64) -> u8 = 0, scroll::frame_end(active,queued,dirty,tracking,gliding,rendered,elapsed,gesture,idle);
    fn loom_wheel_autoscroll(rendered:bool,limit:f64,y:f64,top:f64,height:f64) -> f64 = 0., scroll::autoscroll(rendered,limit,y,top,height);
    fn loom_wheel_sync(dirty:bool,rendered:bool) -> u8 = 0, if dirty { 1 + u8::from(rendered) } else { 0 };
}

#[unsafe(no_mangle)]
extern "C" fn loom_glide_index(times:*const f64,count:usize,offsets:usize,time:f64)->isize{
    guard(-1,|| lend(times,count.min(offsets),|values| {
        values.and_then(|v|loom_runtime::controls::track::GlideTrack::sample_index(v,time)).map_or(-1,|i|i as isize)
    }))
}

control_calls! {
    fn loom_glide_value(sample:f64,translation:f64,position:f64,lead:f64) -> f64 = 0., scroll::glide_value(sample,translation,position,lead);
}
control_calls! {
    fn loom_scroll_start(plan:JumpPlan,far:bool) -> f64 = 0., loom_motion::NavigationPlan::from(plan).start(far);
    fn loom_scroll_far(plan:JumpPlan,presented:f64,settled:f64,viewport:f64) -> bool = false, loom_motion::NavigationPlan::from(plan).is_far_after_settling(presented,settled,viewport);
    fn loom_scroll_remaining(deadline:f64,now:f64,duration:f64,has_deadline:bool) -> f64 = duration, loom_motion::NavigationPlan::remaining(has_deadline.then_some(deadline),now,duration);
    fn loom_scroll_left(end:f64,now:f64) -> f64 = 0., (end-now).max(0.);
    fn loom_scroll_spring(duration:f64,settle:f64) -> ControlRect = ControlRect::default(), scroll::spring_parameters(duration,settle);
    fn loom_scroll_max(content:f64,viewport:f64) -> f64 = 0., (content-viewport).max(0.);
    fn loom_scroll_offset(value:f64,content:f64,viewport:f64) -> f64 = 0., loom_motion::clamped(value,(content-viewport).max(0.));
    fn loom_scroll_leading(value:f64,limit:f64,horizontal:bool,rtl:bool,pager:bool) -> f64 = value, if horizontal && rtl && !pager {limit-value} else {value};
}

control_calls! {
    fn loom_indicator_width(style:scroll::IndicatorStyle,hover:bool) -> f64 = 3., style.width(hover);
    fn loom_indicator_inset(style:scroll::IndicatorStyle) -> f64 = 2., style.inset();
    fn loom_indicator_radius(style:scroll::IndicatorStyle,width:f64,hover:bool) -> f64 = 0., style.radius(width,hover);
    fn loom_indicator_insets(style:scroll::IndicatorStyle,top:f64,bottom:f64,chrome_top:f64,chrome_bottom:f64) -> ControlRect = ControlRect::default(), style.insets(top,bottom,chrome_top,chrome_bottom);
    fn loom_indicator_track(style:scroll::IndicatorStyle,height:f64,content:f64,top:f64,bottom:f64,chrome_top:f64,chrome_bottom:f64,margin:f64,minimum:f64) -> scroll::Track = scroll::Track::default(), scroll::indicator_track(style,height,content,top,bottom,chrome_top,chrome_bottom,margin,minimum);
    fn loom_indicator_frame(knob:scroll::Knob,expanded:bool,scale:f64) -> ControlRect = ControlRect::default(), knob.frame(expanded,scale);
    fn loom_indicator_contains(knob:scroll::Knob,x:f64,y:f64,top:f64,length:f64) -> bool = false, knob.contains(x,y,top,length);
    fn loom_indicator_drag(knob:scroll::Knob,y:f64,grab:f64,scale:f64) -> f64 = 0., knob.drag(y,grab,scale);
}

use loom_motion::menu as placement;

control_calls! {
    fn loom_menu_fit(at:f64,length:f64,limit:f64,margin:f64) -> f64 = at, placement::fit(at,length,limit,margin);
    fn loom_menu_root(trigger:ControlRect,button:ControlRect,size:ControlRect,bottom:bool,rtl:bool) -> ControlRect = ControlRect::default(), placement::root_frame(trigger.menu_point(),button.optional(),size.menu_size(),bottom,rtl).into();
    fn loom_menu_submenu(item:ControlRect,item_size:ControlRect,size:ControlRect,rtl:bool) -> ControlRect = ControlRect::default(), placement::submenu_frame(item.menu_rect(),item_size.menu_size(),size.menu_size(),rtl).into();
    fn loom_menu_adjust(rect:ControlRect,visible:ControlRect,full:bool,parent:ControlRect,rtl:bool) -> ControlRect = rect, placement::adjusted(rect.menu_rect(),visible.menu_rect(),full,parent.optional(),rtl).into();
    fn loom_menu_anchor(rect:ControlRect,cursor:ControlRect,button:ControlRect) -> ControlRect = cursor, placement::anchor(rect.menu_rect(),cursor.menu_point(),button.optional()).into();
    fn loom_menu_child_anchor(rect:ControlRect,item:ControlRect,panel:ControlRect) -> ControlRect = ControlRect::default(), placement::submenu_anchor(rect.menu_rect(),item.menu_rect(),panel.menu_rect()).into();
    fn loom_menu_panel(menu:ControlRect,size:ControlRect,extra:f64,outer:bool) -> ControlRect = ControlRect::default(), placement::top_panel_frame(menu.menu_rect(),size.menu_size(),extra,outer).into();
    fn loom_menu_panel_anchor(menu:ControlRect,frame:ControlRect,cursor:ControlRect) -> ControlRect = cursor, placement::top_panel_anchor(menu.menu_rect(),frame.menu_rect(),cursor.menu_point()).into();
    fn loom_menu_origin(anchor:ControlRect,bounds:ControlRect,position:ControlRect,flipped:bool) -> ControlRect = anchor, placement::appearance_origin(anchor.menu_point(),bounds.menu_rect(),position.menu_point(),flipped).into();
    fn loom_menu_resize(frame:ControlRect,size:ControlRect) -> ControlRect = frame, placement::resized_frame(frame.menu_rect(),size.menu_size()).into();
    fn loom_menu_constrain(rect:ControlRect,visible:ControlRect,top:bool) -> ControlRect = rect, placement::constrained(rect.menu_rect(),visible.menu_rect(),top).into();
}

numbers!(menu::Identity);

#[unsafe(no_mangle)]
extern "C" fn loom_menu_changes(entries:*const menu::Identity,count:usize,previous:*const menu::Identity,old_count:usize,level:usize,child:isize,selected:isize,hovered:isize)->menu::Changes {
    guard(menu::Changes::default(),||{
        if count>1_048_576 || old_count>1_048_576 {return menu::Changes::default();}
        lend(entries,count,|new|lend(previous,old_count,|old| Some(menu::changes(new?,old?,level,child,selected,hovered)))).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_path(levels:*mut i64,count:usize,row:isize)->usize {
    guard(0,|| {
        if count>1_048_576{return 0;}
        lend_written(levels,count,|parents| parents.map_or(0,|p|menu::path(p,row)))
    })
}

control_calls! {
    fn loom_menu_loaded(row:isize,flags:u8,nonempty:bool,same_source:bool,has_source:bool,same_title:bool) -> bool = false, menu::loading(row,flags,nonempty,same_source,has_source,same_title);
    fn loom_menu_focus(row:isize,revision:isize,now:isize,hovered:isize,selected:isize) -> u8 = 0, menu::focus(row,revision,now,hovered,selected);
    fn loom_menu_dismiss(level:isize,count:isize,selected:isize,row:isize) -> isize = -1, menu::dismiss(level,count,selected,row);
    fn loom_menu_width(screen:f64,minimum:f64) -> f64 = f64::NAN, loom_runtime::controls::submenu::width_limit(screen,minimum).unwrap_or(f64::NAN);
}

control_calls! {
    fn loom_access_tree(id:u64,sensitive:bool,surface:crate::page::SpokenSurface,x:f64,y:f64,focus:u64) -> LoomBridgeAnswer = FAILED_ANSWER, crate::page::spoken_tree(id,sensitive,surface,x,y,focus);
    fn loom_access_commands(item:crate::page::SpokenItem) -> LoomBridgeAnswer = FAILED_ANSWER, crate::bytes(|| crate::page::spoken_commands(item));
    fn loom_access_bounds(item:crate::page::SpokenItem,surface:crate::page::SpokenSurface,clipped:bool) -> ControlRect = ControlRect::default(), crate::page::spoken_bounds(item,surface,clipped).unwrap_or_default();
}

control_calls! {
    fn loom_access_press(disabled:bool,text:bool,link:bool,handler:bool,single:bool,field:bool,toggle:bool) -> u8 = 0, access::press(disabled,text,link,handler,single,field,toggle);
}

control_calls! {
    fn loom_bubble_duration() -> f64 = 0.2, menu::bubble_duration();
    fn loom_menu_frames(seconds:f64,n:usize) -> usize = 2, menu::frame_count(seconds,n);
    fn loom_bubble_open(i:usize,n:usize) -> f64 = 1., menu::open(i,n);
    fn loom_bubble_opacity(t:f64) -> f64 = 1., menu::opacity(t);
    fn loom_bubble_pill(r:f64,w:f64,h:f64) -> f64 = r, menu::pill(r,w,h);
    fn loom_bubble_key(t:f64,f:f64,s:f64,p:f64,r:f64) -> menu::Bubble = menu::Bubble::default(), menu::bubble(t,f,s,p,r);
    fn loom_bubble_frame(t:f64,s:f64,r:f64,w:f64,h:f64) -> menu::Bubble = menu::Bubble::default(), menu::frame(t,s,r,w,h);
    fn loom_bubble_fade(t:f64) -> f64 = -1., menu::fade(t);
    fn loom_menu_unfold(f:f64,share:f64) -> f64 = 1., menu::unfold(f,share);
    fn loom_menu_reveal(i:usize,n:usize,r:ControlRect,l:bool,u:bool,c:bool,s:ControlRect) -> menu::Reveal = menu::Reveal::default(), menu::reveal(i,n,r,l,u,c,s);
    fn loom_menu_fade(y:f64,upper:bool,band:f64) -> ControlRect = ControlRect::default(), menu::fade_band(y,upper,band);
    fn loom_menu_owner(inside:bool,full:bool) -> bool = false, inside || full;
    fn loom_menu_direction(x:f64,y:f64,shape:ControlRect) -> u8 = 0, u8::from(x<=shape.x+shape.width*0.5) | (u8::from(y<=shape.y+shape.height*0.5)<<1);
}

control_calls! {
    fn loom_menu_row(i:isize,rect:ControlRect,x:f64,y:f64,highlight:bool,hovered:isize,highlighted:isize) -> menu::HitRow = menu::HitRow::default(), menu::hit_row(i,rect,x,y,highlight,hovered,highlighted);
    fn loom_menu_selectable(separator:bool,inert:bool) -> bool = false, !separator && !inert;
    fn loom_menu_has_submenu(empty:bool,loader:bool) -> bool = false, !empty || loader;
    fn loom_menu_opens(children:bool,same:bool,source:bool,title:bool) -> bool = false, children && same && (source || title);
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_match(rows:*const u8,count:usize,kind:u8,selected:isize,repeat:bool,plain:bool)->isize {
    guard(-1, || menu_rows(rows,count,-1,|bits| menu::match_index(bits,kind,selected,repeat,plain)))
}

control_calls! {
    fn loom_route_wheel(p:u64,m:u64,t:bool,r:bool,coasting:bool,c:bool,hit:i8) -> scroll::WheelRoute = scroll::WheelRoute::default(), scroll::route(p,m,t,r,coasting,c,hit);
    fn loom_wheel_delta_x(x:f64,rtl:bool) -> f64 = x, if rtl {-x} else {x};
    fn loom_scroll_destination(to:f64,shown:f64,current:f64,limit:f64,bottom:bool,aim:f64,explicit:bool) -> f64 = to, scroll::destination(to,shown,current,limit,bottom,aim,explicit);
    fn loom_scroll_decision(target:f64,old:f64,animated:bool,duration:f64) -> scroll::ScrollDecision = scroll::ScrollDecision::default(), scroll::decision(target,old,animated,duration);
    fn loom_scroll_install(d:f64,r:f64) -> bool = false, d!=0. && r>0.;
    fn loom_scroll_visible(y:f64,residual:f64) -> f64 = y, y+residual;
    fn loom_scroll_rate(rate:isize,present:bool) -> isize = 60, if present {rate} else {60};
    fn loom_scroll_area(scroll:bool,pager:bool,limit:f64) -> bool = false, scroll && !pager && limit>0.;
    fn loom_scroll_elastic(value:f64,limit:f64) -> f64 = 0., value-loom_motion::clamped(value,limit);
    fn loom_scroll_settle(view:scroll::Viewport) -> i8 = -1, { let mut p=view.position(); if p.horizontal {-1} else { p.settle(p.value); i8::from(p.sticks_to_bottom) } };
    fn loom_charts_align(left:usize,right:usize,show_left:bool,show_right:bool)
        -> charts::AxisCounts = charts::AxisCounts::default(), charts::aligned(left, right, show_left, show_right);
    fn loom_charts_number(kind:u8,value:f64,rate:f64,out:*mut u8,length:usize) -> usize = 0, {
        let text = charts::number(kind, value, rate);
        lend_mut(out, length, |dest| {
            if let Some(bytes) = dest.and_then(|v| v.get_mut(..text.len())) {
                bytes.copy_from_slice(text.as_bytes());
            }
        });
        text.len()
    };
    fn loom_span_place(bounds:scroll::PinBounds,offset:f64,scale:f64,viewport:f64,leaders:*const scroll::PinBounds,count:usize,path:*const f64,length:usize,relative:bool,spot:f64)
        -> scroll::PinPlacement = scroll::PinPlacement { leader: -1, ..Default::default() },
        lend(leaders, count, |values| lend(path, length, |steps| bounds.along(offset, scale, viewport, values.unwrap_or_default().iter().copied(), steps.unwrap_or_default(), relative, spot)));
    fn loom_span_layer(start:f64,end:f64,height:f64,origin:f64,viewport:f64,
        first:isize,target:isize,before:bool,lower:bool,level:isize,rule:scroll::PinBounds) -> scroll::PinLayer = scroll::PinLayer::default(), {
        scroll::PinLayer::resolve(start, end, height, origin, viewport, first, target,
            before, lower, level, rule).unwrap_or_default()
    };
    fn loom_span_leaders(layers:*const scroll::PinLayer,count:usize,index:usize,out:*mut usize) -> usize = 0, {
        let mut size = 0;
        let result = fill(layers, count, out, count, |layers, output| {
            let Some(layer) = layers.get(index) else { return false };
            size = layer.leaders(layers, output);
            true
        });
        if result == DONE { size } else { 0 }
    };
    fn loom_span_moved(from:f64,old_end:f64,offset:f64,end:f64,handler:bool) -> bool = false,
        scroll::PinLayer::moved(from, old_end, offset, end, handler);
    fn loom_span_keeps(origin:f64,at:f64,old:f64,previous:f64,distance:f64) -> bool = false,
        scroll::PinLayer::keeps(origin, at, old, previous, distance);
    fn loom_span_range(offsets:*const f64,heights:*const f64,count:usize,origin:f64,top:f64,bottom:f64,window:bool,previous:usize,old:scroll::PinRange)
        -> scroll::PinRange = scroll::PinRange::default(), {
            lend(offsets, count, |ys| lend(heights, count, |hs| {
                let range = scroll::PinBounds::rows(ys.unwrap_or_default(), hs.unwrap_or_default(), origin, top, bottom, window.then_some((previous, old.first..old.end)));
                scroll::PinRange { first: range.start, end: range.end }
            }))
        };
    fn loom_span_turns(bounds:scroll::PinBounds,leaders:*const scroll::PinBounds,count:usize,out:*mut f64,length:usize) -> usize = 0, {
        let mut n = 0;
        let result = fill(leaders, count, out, length, |input, output| {
            bounds.turns(input.iter().copied(), |t| {
                if let Some(value) = output.get_mut(n) { *value = t; }
                n += 1;
            });
            true
        });
        if result == DONE { n } else { 0 }
    };
    fn loom_span_motion(bounds:scroll::PinBounds,old:scroll::PinBounds,from:f64,known:bool,end:f64,release:bool,out:*mut f64,length:usize) -> usize = 0, {
        if length != 10 { 0 } else {
            lend_mut(out, length, |output| {
                let Some(v) = output else { return 0 };
                let mut n = 0;
                bounds.motion(old, known.then_some(from), release.then_some(end), |t, y| {
                    v[n] = t;
                    v[n + 5] = y;
                    n += 1;
                });
                n
            })
        }
    };
    fn loom_pin_state(held:bool,bottom:bool,sticky:bool,rtl:bool,value:f64,limit:f64,height:f64,lead:f64,top:f64,end:f64,padding:f64) -> scroll::Pin = scroll::Pin::default(), scroll::pin(held,bottom,sticky,rtl,value,limit,height,lead,top,end,padding);
    fn loom_pin_target(value:f64,before:f64,after:f64,elastic:bool,rtl:bool,old:f64,new:f64) -> f64 = value, scroll::pin_target(value,before,after,elastic,rtl,old,new);
    fn loom_pin_rows(edge:bool,held:bool) -> bool = false, !edge && !held;
    fn loom_pin_bottom(edge:bool,bottom:bool,populated:bool) -> bool = false, edge && bottom && populated;
    fn loom_pin_placed(count:isize,laid:bool,offsets:isize,heights:isize) -> bool = false, count>0 && laid && offsets==count && heights==count;
}

#[unsafe(no_mangle)]
extern "C" fn loom_glide_project(times:*mut f64,count:usize,offsets:*mut f64,length:usize,position:f64,hold:f64)->f64 {
    guard(f64::NAN,||{
        if count<2 || count>1_000_001 || length>1_000_000 || overlaps(times,count,offsets,length) {return f64::NAN;}
        lend_written(times,count,|times|{
            lend_written(offsets,length,|offsets|{
                times.zip(offsets).and_then(|(times,offsets)|loom_runtime::controls::track::GlideTrack::project(times,offsets,position,hold)).unwrap_or(f64::NAN)
            })
        })
    })
}

control_calls! {
    fn loom_pin_steps(span:f64) -> usize = 1, loom_runtime::controls::track::pin_steps(span);
    fn loom_pin_time(begin:f64,span:f64,i:usize,count:usize) -> f64 = begin, begin+span*i as f64/count as f64;
    fn loom_pin_offset(from:f64,progress:f64) -> f64 = 0., -from*(1.-progress);
    fn loom_glide_blend_from(moved:f64,from:f64,begin:f64,duration:f64,start:f64) -> f64 = moved, moved+scroll::blend(from,begin,duration,start);
    fn loom_trail_match(t:f64,old:f64,y:f64,position:f64,base:f64) -> bool = false, !((t-old).abs()>0.000001 || (y+base-position).abs()>0.001);
    fn loom_trail_span(last:f64,first:f64) -> f64 = 0., (last-first).max(1./240.);
    fn loom_trail_step(base:f64,previous:f64) -> f64 = 0., previous-base;
}

control_calls! {
    fn loom_find_clip(plain:bool,root:bool,clips:bool,scroll:bool,scrolled:bool,viewport:bool,radius:f64) -> find_text::Clip = find_text::Clip::default(), find_text::clip(plain,root,clips,scroll,scrolled,viewport,radius);
    fn loom_find_cut(rect:ControlRect,clip:ControlRect,x:f64,y:f64,glyph:bool) -> ControlRect = ControlRect::default(), find_text::clipped(rect,clip,x,y,glyph);
    fn loom_find_upright(x:f64,y:f64,xy:f64,yx:f64) -> bool = false, (xy-y).abs()<0.0001 && (yx-x).abs()<0.0001;
    fn loom_find_visit(budget:isize,hidden:bool,opacity:f64,lazy:bool,children:isize,rows:isize,text:bool) -> find_text::Visit = find_text::Visit::default(), find_text::visit(budget,hidden,opacity,lazy,children,rows,text);
    fn loom_find_budget(maximum:isize) -> isize = 0, maximum.clamp(0,1_048_576);
    fn loom_find_current(pending:bool,same:bool) -> bool = false, !pending && same;
    fn loom_find_access(trusted:bool,pending:bool,hidden:bool,blocked:bool) -> bool = false, trusted && !pending && !hidden && !blocked;
    fn loom_find_valid(same:bool,theme:isize,previous:isize,generation:u64,initial:u64,width:f64,height:f64,w:f64,h:f64) -> bool = false, same && theme==previous && generation==initial && width==w && height==h;
    fn loom_find_first_line(height:f64,viewport:f64,bottom:f64) -> bool = false, height>viewport-bottom;
    fn loom_find_center(mid:f64,view:f64,content:f64,offset:f64) -> f64 = 0., find_text::center(mid,view,content,offset);
    fn loom_find_record(i:isize,n:isize) -> bool = false, i>=0 && i<n;
}

control_calls! {
    fn loom_find_scope(lazy:bool,inactive:bool,list:bool,grid:bool,resources:bool) -> bool = false, lazy && !inactive && list && !grid && !resources;
    fn loom_find_visible(hidden:bool,opacity:f64,pager:bool) -> bool = false, !hidden && opacity>0. && !pager;
    fn loom_find_moving(effects:bool,scale:f64,x:f64,y:f64,angle:f64) -> bool = true, effects || scale!=1. || x!=1. || y!=1. || angle!=0.;
    fn loom_find_static(moves:bool,clip:bool,scroll:bool) -> bool = false, !moves && (!clip || scroll);
    fn loom_find_row_target(row:f64,top:f64,position:f64,height:f64) -> f64 = position, row-top+position-height/2.;
    fn loom_find_cache(observed:bool,evaluate:bool,image:bool) -> bool = false, observed && !evaluate && !image;
}

control_calls! {
    fn loom_nav_push(animated:bool,depth:isize,clear:bool,empty:bool,immediate:bool,always:bool,primary:bool,main:bool) -> nav::Stack = nav::Stack::default(), nav::push(animated,depth,clear,empty,immediate,always,primary,main);
    fn loom_nav_change(attached:bool,motion:bool,push:bool,swiping:bool,remove:bool,inset:f64) -> nav::Stack = nav::Stack::default(), nav::change(attached,motion,push,swiping,remove,inset);
    fn loom_nav_back(animated:bool,empty:bool,always:bool,forced:bool) -> bool = false, forced || always || (animated && !empty);
    fn loom_nav_key(locked:bool,covered:bool,depth:isize) -> nav::KeyRoute = nav::KeyRoute::default(), nav::key_route(locked,covered,depth);
    fn loom_nav_depart(in_stack:bool,animated:bool,left:f64,previous:f64,known:bool) -> u8 = 1, nav::departure(in_stack,animated,left,previous,known);
    fn loom_nav_release(shown:bool,replaced:bool,animated:bool) -> u8 = 0, if !shown || !replaced {0} else if animated {2} else {1};
    fn loom_nav_target(close:bool,empty:bool,index:isize,specified:bool,depth:isize,locked:bool,at_root:bool) -> isize = -1, nav::target(close,empty,index,specified,depth,locked,at_root);
    fn loom_nav_remove(root:bool,index:isize,specified:bool,depth:isize,opens:bool) -> u8 = 0, nav::removal(root,index,specified,depth,opens);
    fn loom_nav_kept(index:isize) -> isize = 1, index.saturating_add(1);
    fn loom_nav_frame(input:nav::Layout) -> nav::PageFrame = nav::PageFrame::default(), input.frame();
    fn loom_nav_initial(frame:ControlRect,left:f64,top:f64) -> ControlRect = ControlRect::default(), nav::initial(frame,left,top);
    fn loom_nav_columns(w:f64,l:f64,t:f64,k:f64,rtl:bool,own:f64,host:f64,reserved:bool,hosted:bool) -> nav::Columns = nav::Columns::default(), nav::columns(w,l,t,k,rtl,own,host,reserved,hosted);
    fn loom_nav_advance(sample:nav::Sample,phase:u8,event:u64,x:f64,y:f64,time:f64,inverted:bool,rtl:bool,width:f64,flings:bool) -> nav::SwipeUpdate = nav::SwipeUpdate::default(), nav::advance(sample,phase,event,x,y,time,inverted,rtl,width,flings);
    fn loom_nav_swipe(back:bool,phase:u8,previous:u8,answer:bool) -> u8 = 0, nav::navigate(back,phase,previous,answer);
    fn loom_nav_backward(delta:f64,time:f64) -> bool = false, nav::backward(delta,time);
    fn loom_nav_moved(phase:u8) -> bool = false, nav::moved(phase);
    fn loom_nav_settle(sample:nav::Sample,phase:u8,distance:f64) -> f64 = 0., nav::settle(sample,phase,distance);
    fn loom_nav_end(sample:nav::Sample,phase:u8,width:f64,time:f64,cancelled:bool,flings:bool) -> u8 = 4, nav::end(sample,phase,width,time,cancelled,flings);
}

control_calls! {
    fn loom_nav_stage(push:bool,interactive:bool,duration:f64) -> nav::FadePlan = nav::FadePlan::default(), nav::staging(push,interactive,duration);
    fn loom_nav_park(push:bool,attached:bool) -> bool = false, loom_motion::pages::Staging::new(push,false,0.).parks_before_attach(attached);
    fn loom_nav_step(current:ControlRect,target:ControlRect,animated:bool,layer:bool) -> u8 = 0, nav::frame_step(current,target,animated,layer);
    fn loom_nav_resize(y:f64,shown:ControlRect,placed_y:f64,placed:ControlRect) -> u8 = 0, nav::frame_change(y,shown,placed_y,placed);
    fn loom_nav_back_plan(stage:nav::Stage,active:nav::Route,previous:nav::Route,shift:f64) -> nav::BackPlan = nav::BackPlan::default(), nav::back(stage,active,previous,shift);
}

control_calls! {
    fn loom_nav_stage_change(m:f64,t:f64,r:bool,f:f64,d:f64,a:bool) -> u8 = 0, nav::stage_change(m,t,r,f,d,a);
    fn loom_nav_header(reserved:f64,bottom:f64,height:f64,real:f64) -> nav::Header = nav::Header::default(), nav::header(reserved,bottom,height,real);
    fn loom_nav_dismiss(top:f64,height:f64) -> f64 = f64::NAN, loom_motion::pages::HeaderRows::dismissal(top,height).unwrap_or(f64::NAN);
    fn loom_nav_corners(bl:bool,br:bool,tr:bool,tl:bool,r:f64,s:f64) -> ControlRect = ControlRect::default(), nav::corners(bl,br,tr,tl,r,s);
    fn loom_nav_landing(frame:ControlRect,viewport:ControlRect,area:f64,x:f64,y:f64) -> f64 = 0., nav::landing(frame,viewport,area,x,y);
    fn loom_nav_moves(w:f64,h:f64) -> bool = false, loom_motion::modal::ModalMorphRun::moves_content(loom_motion::Size{width:w,height:h});
    fn loom_nav_morph(reduced:bool,content:bool,control:ControlRect,modal:ControlRect) -> bool = false, loom_motion::modal::ModalMorphRun::can_start(reduced,content,control.menu_rect(),modal.menu_rect());
    fn loom_nav_stop(g:isize,now:isize,opening:bool,lands:bool) -> u8 = 0, if g!=now{0}else if opening || lands {2}else{1};
}

#[unsafe(no_mangle)]
extern "C" fn loom_row_range(index:isize,count:isize,reach:isize,first:isize,rows:*const u8,n:usize,lazy:bool,headers:*const usize,h:usize)->nav::RowRange {
    guard(nav::NO_RANGE,||lend(rows,n,|rows|lend(headers,h,|headers|{
        let (Some(rows),Some(headers))=(rows,headers) else{return nav::NO_RANGE};
        nav::row_range(index,count,reach,first,rows,lazy.then_some(headers))
    })))
}

#[unsafe(no_mangle)]
extern "C" fn loom_row_target(x:f64,y:f64,mirror:f64,leading:f64,top:f64,horizontal:bool,grid:bool,lazy:bool,hole:isize,slots:*const ControlRect,n:usize)->nav::RowHit {
    guard(nav::NO_HIT,||lend(slots,n,|slots|slots.map_or(nav::NO_HIT,|slots|nav::row_target(x,y,mirror,leading,top,horizontal,grid,lazy,hole,slots))))
}

#[unsafe(no_mangle)]
extern "C" fn loom_lift_extent(slots:*const ControlRect,n:usize)->ControlRect {
    guard(ControlRect::default(),||lend(slots,n,|slots|slots.map_or_else(ControlRect::default,nav::lift_extent)))
}

control_calls! {
    fn loom_next_row(index:isize,hole:isize,low:isize,high:isize,lazy:bool) -> isize = hole, nav::next_row(index,hole,low,high,lazy);
    fn loom_row_fate(busy:bool,current:bool,phase:u8) -> u8 = 0, nav::row_fate(busy,current,phase);
    fn loom_row_emit(emit:bool,from:isize,to:isize,current:bool) -> bool = false, emit && from!=to && current;
    fn loom_lift_shift(x:f64,y:f64,dx:f64,dy:f64) -> ControlRect = ControlRect::default(), ControlRect{x:x-dx,y:y-dy,..ControlRect::default()};
}

control_calls! {
    fn loom_wheel_motion(policy:scroll::WheelPolicy,same:bool,ended:bool,direct:bool,can_defer:bool,holds:bool,tracking:bool,gliding:bool,primed:bool) -> scroll::WheelMotion = scroll::WheelMotion::default(), policy.motion(same,ended,direct,can_defer,holds,tracking,gliding,primed);
    fn loom_wheel_move(value:f64,limit:f64,delta:f64) -> scroll::WheelMove = scroll::WheelMove::default(), scroll::wheel_move(value,limit,delta);
    fn loom_wheel_place(value:f64,limit:f64,y:f64,force:bool) -> u8 = 0, if y==value && !force {0}else if y<0. || y>limit {2}else{1};
    fn loom_wheel_release(value:f64,limit:f64,v:f64) -> f64 = f64::NAN, scroll::release_bounce(value,limit,v);
    fn loom_scroll_placed(over:f64,old:f64,offset:f64,placed:f64) -> bool = false, (over-old).abs()<0.5 && (over!=0. || offset==placed);
    fn loom_scroll_bounce_speed(delta:f64,now:f64,last:f64) -> f64 = 0., scroll::bounce_speed(delta,now,last);
    fn loom_scroll_shown(value:f64,delta:f64,limit:f64) -> f64 = 0., loom_motion::clamped(value+delta,limit);
}

control_calls! {
    fn loom_scroll_stretches(edges:ScrollEdges,vertical:bool,offset:f64,delta:f64) -> bool = false, scroll::stretches(edges,vertical,offset,delta);
}

#[unsafe(no_mangle)]
extern "C" fn loom_popover_open(data:*const u8,count:usize)->LoomBridgeAnswer{
    guard(FAILED_ANSWER,||{
        if count>1048576{return FAILED_ANSWER;}
        lend(data,count,|bytes|bytes.map_or(FAILED_ANSWER,menu::open_floating))
    })
}

control_calls! {
    fn loom_popover_position(id:u64,width:f64,height:f64,anchor:ControlRect,w:f64,h:f64,edge:u8,arrow:bool,radius:f64) -> menu::Popover = menu::Popover::default(), menu::place_popover(id,width,height,anchor,w,h,edge,arrow,radius).unwrap_or_default();
    fn loom_popover_origin(body:ControlRect,arrow:ControlRect) -> ControlRect = ControlRect::default(), menu::arrow_origin(body,arrow);
    fn loom_popover_source(window:bool,same:bool) -> bool = false, menu::source(window,same);
}

control_calls! {
    fn loom_menu_pose(opened:f64,closed:f64,time:f64,still:bool,radius:f64,width:f64,height:f64) -> menu::Bubble = menu::Bubble::default(), menu::pose(opened,closed,time,still,radius,width,height);
    fn loom_panel_look(wants_glass:bool,veil:bool,glass:bool,dark:bool,hosts:bool,raster:bool) -> menu::Panel = menu::Panel::default(), menu::panel(wants_glass,veil,glass,dark,hosts,raster);
    fn loom_menu_time(seconds:f64) -> f64 = 0., seconds.max(0.);
}

numbers!(find_text::Mark);

#[unsafe(no_mangle)]
extern "C" fn loom_selection_marks(kind:u8,rects:*const ControlRect,count:usize,a:f64,b:f64,output:*mut find_text::Mark,capacity:usize)->usize{
    guard(0,||{
        if count>1_048_576 || capacity>4_194_304 || overlaps(rects,count,output,capacity) {return 0;}
        lend(rects,count,|input|lend_written(output,capacity,|out|{
            let (Some(input),Some(out))=(input,out) else{return 0;};
            let marks=find_text::marks(kind,input,a,b);
            let Some(to)=out.get_mut(..marks.len()) else{return 0;};
            to.copy_from_slice(&marks);
            marks.len()
        }))
    })
}

control_calls! {
    fn loom_selection_radius(height:f64) -> f64 = 0., loom_render::selection_shape::radius(height);
    fn loom_selection_band(baseline:f64,height:f64,descent:f64,leading:f64) -> ControlRect = ControlRect::default(), find_text::selection_band(baseline,height,descent,leading);
}

#[unsafe(no_mangle)]
extern "C" fn loom_pin_survivor(positions:*const f64,count:usize,grid:bool)->isize{
    guard(-1,||{
        if count>1_048_576 {return -1;}
        lend(positions,count,|ys|ys.map_or(-1,|ys|scroll::pin_survivor(ys,grid)))
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_follow_samples(times:*const f64,offsets:*const f64,count:usize,origin:f64,kinks:*const f64,length:usize)->LoomBridgeAnswer{
    guard(FAILED_ANSWER,||{
        if count>1_048_576 || length>1_048_576 {return FAILED_ANSWER;}
        lend(times,count,|t|lend(offsets,count,|y|lend(kinks,length,|k|{
            let (Some(t),Some(y),Some(k))=(t,y,k) else{return FAILED_ANSWER;};
            scroll::follow(t,y,origin,k)
        })))
    })
}

control_calls! {
    fn loom_pin_window(offset:f64,top:f64,rtl:bool,width:f64,height:f64,across:bool) -> ControlRect = ControlRect::default(), scroll::pin_window(offset,top,rtl,width,height,across);
    fn loom_pin_visible(offset:f64,height:f64,first:f64,sticky:bool,header:bool) -> bool = false, loom_runtime::layout::page::PageLayout::can_pin_row(offset,height,first,sticky,header);
    fn loom_pin_unmeasured(enabled:bool,empty:bool,first:f64,total:f64) -> u8 = 0, if !enabled || !empty || first<0. {0} else if first>=total {1} else {2};
    fn loom_pin_shift(current:f64,offset:f64) -> f64 = 0., current-offset;
    fn loom_course_time(id:u64,from:f64,v:f64,top:f64,bottom:f64,height:f64,now:f64) -> f64 = f64::INFINITY, scroll::course(id,from,v,top,bottom,height,now);
    fn loom_course_interval(value:f64) -> f64 = 0.25, if value.is_finite(){value.max(1./60.)}else{0.25};
    fn loom_follow_fraction(time:f64,start:f64,span:f64) -> f64 = 0., (time-start)/span;
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_last_level(rows:*const u8,count:usize,enabled:bool)->isize {
    guard(-1, || menu_rows(rows,count,-1,|bits| menu::last_level(bits,enabled)))
}
#[unsafe(no_mangle)]
extern "C" fn loom_menu_purify(rows:*const u8,count:usize,kept:*mut u8)->bool {
    guard(false, || !overlaps(rows,count,kept,count) && menu_rows(rows,count,false,|bits| lend_mut(kept,count,|out|out.is_some_and(|out|menu::purify(bits,out)))))
}
control_calls! {
    fn loom_menu_main(took:bool,active:bool,same:bool,visible:bool,previous:menu::Window,key:menu::Window) -> u8 = 0, menu::restore(took,active,same,visible,previous,key);
    fn loom_menu_eligible(window:menu::Window) -> bool = false, window.candidate().eligible();
    fn loom_menu_visible(closed:bool,excluded:bool) -> bool = false, loom_runtime::controls::menu::shown(closed,excluded);
    fn loom_menu_title(length:usize,remove:bool) -> usize = 0, if remove && length>loom_runtime::controls::menu::TITLE_LIMIT {loom_runtime::controls::menu::TITLE_LIMIT} else {0};
    fn loom_menu_equal(title:bool,state:bool) -> bool = false, title && state;
    fn loom_menu_return(down:bool,key:u16) -> bool = false, down && matches!(key,36|76);
    fn loom_menu_command(first:u32,length:usize,key:u16,command:bool) -> u8 = 0, menu::command(first,length,key,command);
}

control_calls! {
    fn loom_slide_delta(current:f64,x:f64,y:f64,horizontal:bool,anchor:f64,top:f64,leading:f64) -> f64 = f64::NAN, scroll::slide_delta(current,x,y,horizontal,anchor,top,leading);
    fn loom_slide_step(distance:f64,missing:bool,moved:bool,vertical:bool,bounce:f64,scale:f64) -> scroll::Slide = scroll::Slide::default(), scroll::Slide::step(distance,missing,moved,vertical,bounce,scale);
    fn loom_slide_request(distance:f64,bounce:f64) -> f64 = 0., scroll::slide_request(distance,bounce);
    fn loom_slide_wake(current:f64,limit:f64,distance:f64,shown:f64) -> f64 = f64::NAN, scroll::wake_offset(current,limit,distance,shown);
    fn loom_slide_adopt(offset:f64,overscroll:f64,vertical:bool) -> f64 = 0., if vertical {offset + overscroll} else {offset};
    fn loom_slide_align(distance:f64,scale:f64) -> f64 = 0., scroll::align_bounce(distance,scale);
    fn loom_slide_due(moving:bool,deadline:f64,now:f64) -> bool = false, moving || (deadline.is_finite() && deadline<=now);
    fn loom_glide_course(owned:bool,now:f64,finish:f64,tracking:bool,ended:bool,last:f64,delay:f64) -> u8 = 0, if owned {u8::from(now<finish)} else if tracking && !ended && now-last<delay {2} else {0};
    fn loom_glide_period(rate:f64) -> f64 = 1./60., 1./rate.max(1.);
    fn loom_glide_shift(current:f64,previous:f64) -> f64 = 0., current-previous;
}

use crate::editor_history::{self, State as HistoryState};

control_calls! {
    fn loom_history_limit() -> usize = 0, loom_runtime::controls::history::LIMIT;
    fn loom_history_owner() -> u64 = 0, editor_history::owner();
    fn loom_history_new() -> u64 = 0, editor_history::new();
    fn loom_history_continues(kind:u8,prior:u8,end:isize,start:usize,length:usize,empty:bool) -> bool = false,
        editor_history::continues(kind,prior,end,start,length,empty);
    fn loom_history_group(id:u64,begin:bool) -> HistoryState = HistoryState::default(), editor_history::update(id, |s| s.group(begin));
    fn loom_history_add(id:u64,owner:u64,action:u64) -> HistoryState = HistoryState::default(), editor_history::update(id, |s| s.add(owner,action));
    fn loom_history_remove(id:u64,owner:u64) -> HistoryState = HistoryState::default(), editor_history::update(id, |s| s.remove(owner));
    fn loom_history_start(id:u64,undo:bool) -> HistoryState = HistoryState::default(), editor_history::update(id, |s| s.start(undo));
    fn loom_history_next(id:u64) -> HistoryState = HistoryState::default(), editor_history::update(id, editor_history::Stack::next);
    fn loom_history_discarded(id:u64) -> u64 = 0, editor_history::update(id, |_| 0).discarded;
}

control_calls! {
    fn loom_selection_context(permission:i8,key:i8,hosted:bool,selected:bool) -> find_text::SelectionContext = find_text::SelectionContext::default(), find_text::selection_context(permission,key,hosted,selected);
    fn loom_selection_set(element:bool,permitted:bool,start:isize,length:isize,limit:isize) -> u8 = 0, find_text::set_selection(element,permitted,start,length,limit);
    fn loom_selection_active(element:bool,start:isize) -> bool = false, element && start!=isize::MAX;
    fn loom_selection_clear(same:bool,anchor:bool) -> bool = false, same || anchor;
    fn loom_selection_selected(permitted:bool,length:isize,same:bool) -> bool = false, permitted && length>0 && same;
    fn loom_selection_copy(permitted:bool,hosted:bool) -> u8 = 0, if !permitted {0} else if hosted {1} else {2};
    fn loom_selection_attributed(start:isize,length:isize,limit:isize) -> bool = false, length>0 && shown_text::holds(start,length,limit);
    fn loom_text_menu_kind(text:bool,hidden:bool,local:bool,parent:bool,selectable:bool) -> u8 = 0, find_text::menu_kind(text,hidden,local,parent,selectable);
    fn loom_text_menu_plan(anywhere:bool,start:isize,length:isize,limit:isize,link:bool,header:bool,selection:bool,native:bool) -> find_text::CopyPlan = find_text::CopyPlan::default(), find_text::copy_plan(anywhere,start,length,limit,link,header,selection,native);
    fn loom_text_menu_present(paragraph:bool,selection:bool,disabled:bool) -> u8 = 0, if !paragraph && !selection {1} else if disabled {0} else {2};
    fn loom_text_menu_select(selectable:bool,same:bool) -> bool = false, selectable && !same;
}

control_calls! {
    fn loom_flight_drop(scale:f64,duration:f64,fade:f64,spring:bool,elapsed:f64) -> flight::DropLook = flight::DropLook::default(), flight::drop_look(scale,duration,fade,spring,elapsed);
    fn loom_flight_visible(frame:ControlRect) -> bool = false, flight::visible(frame);
    fn loom_flight_wait(timeout:f64) -> f64 = 0.05, timeout.max(0.05);
    fn loom_flight_end(since:f64,hold:f64,timeout:f64) -> f64 = since, since+hold+timeout;
    fn loom_flight_poll(empty:bool,polling:bool) -> bool = false, !empty && !polling;
    fn loom_flight_due(now:f64,until:f64) -> bool = false, now>=until;
    fn loom_flight_snapshot(snapshot:bool,picture:bool) -> bool = false, snapshot || picture;
    fn loom_flight_same(id:bool,window:bool) -> bool = false, id && window;
    fn loom_flight_mask(radius:f64) -> bool = false, radius>0.;
    fn loom_flight_release(overlay:bool,animation:bool) -> bool = false, !overlay && !animation;
}

control_calls! {
    fn loom_row_group(row:u8,parent:u8,handler:bool) -> bool = false, handler && loom_runtime::controls::reorder::row_group(row,parent);
    fn loom_row_descend(kind:u8) -> bool = false, nav::descendant(kind);
    fn loom_row_horizontal(kind:u8) -> bool = false, nav::row_direction(kind);
    fn loom_row_slot(slot:ControlRect,frame:ControlRect,mirror:f64) -> ControlRect = slot, nav::row_slot(slot,frame,mirror);
    fn loom_row_empty(slot:ControlRect,end:f64,horizontal:bool) -> ControlRect = slot, nav::row_empty(slot,end,horizontal);
    fn loom_row_state(phase:u8,from:isize,hole:isize) -> nav::DragState = nav::DragState::default(), nav::drag_state(phase,from,hole);
    fn loom_row_grid(lazy:bool,grid:bool,count:usize) -> bool = false, lazy || grid && count==1;
    fn loom_row_current(parent:bool,index:isize,hole:isize,order:bool,root:bool) -> bool = false, parent && index==hole && order && root;
    fn loom_row_start(horizontal:bool,frame:ControlRect,x:f64,y:f64) -> f64 = 0., if horizontal {frame.x-x}else{frame.y-y};
    fn loom_row_corner(radius:f64,width:f64,height:f64) -> f64 = 0., radius.min(width/2.).min(height/2.);
}

control_calls! {
    fn loom_find_walk(processed:isize,total:isize,first:isize,rows:isize,glyphs:isize,results:isize,now:f64,deadline:f64) -> isize = -2, find_text::walk(processed,total,first,rows,glyphs,results,now,deadline);
    fn loom_find_within(start:isize,count:isize,offset:isize,length:isize,total:isize) -> isize = -1, find_text::within(start,count,offset,length,total);
    fn loom_find_balance(glyphs:isize,spent:isize) -> isize = 0, glyphs.saturating_sub(spent);
    fn loom_find_reuse(cost:isize,glyphs:isize) -> bool = false, cost<=glyphs;
    fn loom_find_retain(cached:bool,spoiler:bool) -> bool = false, !cached && !spoiler;
    fn loom_find_strip_delta(mid:f64,parent:f64) -> f64 = 0., mid-parent;
}

control_calls! {
    fn loom_wheel_batch(queued:f64,same:bool,dy:f64,deferred:bool,offset:f64,limit:f64) -> scroll::Batch = scroll::Batch::default(), scroll::batch(queued,same,dy,deferred,offset,limit);
    fn loom_wheel_activity(phase:u8,live:bool,handles:bool,same:bool,rest:f64) -> scroll::Activity = scroll::Activity::default(), scroll::activity(phase,live,handles,same,rest);
    fn loom_wheel_frame(queued:bool,dirty:bool,gliding:bool) -> bool = false, queued || dirty || gliding;
    fn loom_wheel_flush(rendered:bool,delta:f64) -> bool = false, rendered && delta!=0.;
    fn loom_wheel_track(horizontal:bool,shown:bool) -> bool = false, !horizontal && shown;
    fn loom_bar_down(knob:scroll::Knob,y:f64,top:f64,scale:f64,jumps:bool,page:f64) -> scroll::KnobPress = scroll::KnobPress::default(), knob.down(y,top,scale,jumps,page);
    fn loom_bar_drag(knob:scroll::Knob,y:f64,top:f64,scale:f64,grab:f64) -> f64 = 0., knob.drag(y-top,grab,scale.max(1.));
}

control_calls! {
    fn loom_glide_drift(owned:bool,same:bool,setting:bool,base:f64,current:f64,previous:f64,delta:f64,explicit:bool,limit:f64,last_limit:f64) -> scroll::Drift = scroll::Drift::default(), scroll::drift(owned,same,setting,base,current,previous,delta,explicit,limit,last_limit);
    fn loom_glide_caught(current:f64,previous:f64,track:f64,tracked:bool,limit:f64) -> scroll::GlideTick = scroll::GlideTick::new(current,false,current,limit,false), scroll::sample_glide(current,previous,track,tracked,limit);
    fn loom_glide_recover(value:f64,limit:f64,touching:bool) -> f64 = f64::NAN, scroll::settle_after_stop(value,limit,touching);
    fn loom_glide_launch(rendered:bool,horizontal:bool,live:bool,vertical:bool) -> bool = false, rendered && !horizontal && (live || vertical);
    fn loom_glide_runs(finish:f64,now:f64) -> bool = false, finish>now;
    fn loom_glide_attached(rendered:bool,live:bool,layer:bool,issued:bool,track:bool) -> u8 = 0, if !rendered || (!live && !layer){0}else if issued && !track{1}else{2};
}

control_calls! {
    fn loom_scroll_displayed(old:f64,residual:f64,start:f64,duration:f64,now:f64) -> scroll::LiveFlight = scroll::LiveFlight::default(), scroll::displayed(old,residual,start,duration,now);
    fn loom_scroll_jump_displacement(old:f64,shown:f64,target:f64,viewport:f64,limit:f64,replacing:bool,settled:f64,scale:f64) -> f64 = 0., scroll::jump_displacement(old,shown,target,viewport,limit,replacing,settled,scale);
}

#[unsafe(no_mangle)]
extern "C" fn loom_scroll_enqueue(page:u64, id:*const u8, count:usize, kind:u8, anchor:*const u8, length:usize, value:f64, animated:bool, queues:bool)->crate::page::ScrollJump{
    guard(crate::page::ScrollJump::default(), || shown_string(id,count,|name|shown_string(anchor,length,|a|{
        let (number, previous) = if matches!(kind, 5 | 6) {
            match crate::page::reveal_location(page, a, u32::MAX) {
                Some(row) => (row.frame.height, None),
                None => (0., (!a.is_empty()).then_some(a)),
            }
        } else { (value, None) };
        crate::page::request_scroll(page,scroll::request(name,kind,a,number,animated)?,previous,queues)
    })).unwrap_or_default())
}

control_calls! {
    fn loom_menu_selection(old:isize,next:isize,reveal:bool) -> menu::Selection = menu::Selection::default(), menu::selection(old,next,reveal);
    fn loom_menu_shortcut(closed:bool,active:bool,revision:isize,current:isize) -> bool = false, !closed && active && revision==current;
    fn loom_menu_way(way:menu::Way,x:f64,y:f64,submenu:ControlRect) -> menu::Way = menu::Way::default(), menu::way(way,x,y,submenu);
    fn loom_menu_delay(kind:u8) -> f64 = 0., menu::delay(kind);
    fn loom_menu_ready(closed:bool,present:bool,row:isize,actual:isize,count:isize) -> bool = false, menu::ready(closed,present,row,actual,count);
    fn loom_menu_cancel(revision:isize,current:isize,index:isize,inside:bool,parent:isize,hit:isize) -> bool = false, menu::cancel(revision,current,index,inside,parent,hit);
    fn loom_menu_exit(inside:bool,pending:bool) -> u8 = 0, menu::hover_close(inside,pending);
    fn loom_menu_child(closed:bool,index:isize,count:isize,parent:isize,row:isize,length:isize) -> u8 = 0, menu::child(closed,index,count,parent,row,length);
    fn loom_menu_child_source(empty:bool,can_load:bool,pending:isize,row:isize) -> u8 = 0, menu::child_source(empty,can_load,pending,row);
}

#[unsafe(no_mangle)]
extern "C" fn loom_selection_matches(source:*const u8,n:usize,shown:*const u8,count:usize)->bool{
    guard(false, || n==count && shown_string(source,n,|a|shown_string(shown,count,|b|Some(a==b))).unwrap_or(false))
}
control_calls! {
    fn loom_selection_release(clicks:isize,shift:bool,native:bool,anchored:bool,pressed:bool,same:bool,length:isize,selected:bool) -> find_text::Release = find_text::Release::default(), find_text::release(clicks,shift,native,anchored,pressed,same,length,selected);
    fn loom_selection_source(hosted:bool,paragraph:bool,original:bool,matching:bool) -> u8 = 0, find_text::copy_source(hosted,paragraph,original,matching);
    fn loom_selection_links(library:bool,markdown:bool) -> u8 = 0, find_text::copy_links(library,markdown);
    fn loom_selection_box(text:bool,hidden:bool) -> bool = false, text && !hidden;
    fn loom_selection_spans(host:bool,empty:bool) -> bool = false, !host && !empty;
    fn loom_selection_local(x:f64,y:f64,left:f64,top:f64) -> scroll::ControlRect = scroll::ControlRect::default(), scroll::ControlRect{x:x-left,y:y-top,..Default::default()};
    fn loom_text_menu_passive(text:bool,selectable:bool,disabled:bool,direct:bool) -> bool = false, find_text::menu_passive(text,selectable,disabled,direct);
    fn loom_text_menu_yields(opens:bool,yields:bool) -> bool = false, opens && yields;
}

control_calls! {
    fn loom_find_simple(page:u64) -> bool = false, find_text::simple_text(page);
    fn loom_find_ready(live:bool,deferred:bool,simple:bool,rows:bool,pending:bool,working:bool) -> bool = false, find_text::ready(live,deferred,simple,rows,pending,working);
    fn loom_find_plane(hidden:bool,opacity:f64,mask:bool,shader:bool,filters:bool,affine:bool,identity:bool) -> bool = false, find_text::plane(hidden,opacity,mask,shader,filters,affine,identity);
    fn loom_find_node(count:usize,kind:u8,pager:bool,width:f64,height:f64,plain:bool,runs:bool) -> u8 = 0, find_text::supported_node(count,kind,pager,width,height,plain,runs);
    fn loom_find_runs(images:bool,host:bool) -> bool = false, images && !host;
}

control_calls! {
    fn loom_access_rights(item:crate::page::SpokenItem, direction:i32) -> crate::page::SpokenRights = crate::page::SpokenRights::default(), crate::page::spoken_rights(item, direction).unwrap_or_default();
}

control_calls! {
    fn loom_reveal_shows(row:f64,height:f64,offset:f64,top:f64,bottom:f64,viewport:f64) -> bool = false, loom_runtime::layout::request::shows(row,height,offset,top,bottom,viewport);
    fn loom_reveal_launch(shown:f64,target:f64,viewport:f64,limit:f64) -> nav::RevealEdge = nav::RevealEdge::default(), nav::launch(shown,target,viewport,limit);
    fn loom_reveal_minimal(row:f64,height:f64,viewport:f64,offset:f64,content:f64,top:f64,bottom:f64,limit:f64,start:bool,previous:f64) -> nav::RevealEdge = nav::RevealEdge::default(), nav::minimal(row,height,viewport,offset,content,top,bottom,limit,start,previous);
}

#[unsafe(no_mangle)]
extern "C" fn loom_reveal_location(page:u64, id:*const u8, count:usize, scroll:u32)->crate::page::RevealLocation{
    guard(crate::page::RevealLocation::default(), || shown_string(id,count,|name|crate::page::reveal_location(page,name,scroll)).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_reveal_ready(page:u64,id:*const u8,count:usize)->bool{
    guard(false, || shown_string(id,count,|name|crate::page::reveal_ready(page,name)).unwrap_or(false))
}

control_calls! {
    fn loom_reveal_pending(minimal:bool,same:bool,matching:bool,waiting:bool,answer:u8) -> u8 = 0, nav::pending(minimal,same,matching,waiting,answer);
    fn loom_reveal_due(minimal:bool,waiting:bool) -> bool = false, minimal && !waiting;
}

control_calls! {
    fn loom_row_content(page:u64,instance:u32,slide:crate::page::Slide) -> ControlRect = ControlRect::default(), nav::row_content(page,instance,slide).unwrap_or(ControlRect{x:f64::NAN,..Default::default()});
    fn loom_row_gap(animated:bool,old:ControlRect,new:ControlRect) -> bool = false, animated && old.width==new.width && old.height==new.height;
    fn loom_row_timer(current:bool,phase:u8) -> bool = false, current && phase==0;
}

numbers!(scroll::PathFrame);
#[unsafe(no_mangle)]
extern "C" fn loom_path_at(stops:*const f64,length:usize,at:f64)->scroll::PathFrame {
    guard(scroll::PathFrame::default(),||{
        if length>5_242_880 {return scroll::PathFrame::default();}
        lend(stops,length,|s|s.and_then(|s|scroll::path_at(s,at))).unwrap_or_default()
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_path_run(stops:*const f64,length:usize,base:f64,times:*const f64,offsets:*const f64,count:usize,out:*mut scroll::PathFrame)->scroll::PathRun {
    guard(scroll::PathRun::default(), || {
        let mut run=scroll::PathRun::default();
        if length>5_242_880 || count>1_048_576 {return run;}
        let status=change((stops,length),(times,count),(offsets,count),(out,count),|stops,times,offsets,output|{
            let Some(result)=scroll::path_run(stops,base,times,offsets,output) else{return false;};
            run=result;
            true
        });
        if status==DONE {run} else {scroll::PathRun::default()}
    })
}

control_calls! {
    fn loom_bar_at(page:u64,x:f64,y:f64) -> u64 = u64::MAX, crate::page::bar_at(page,x,y).unwrap_or(u64::MAX);
    fn loom_paging_blocked(page:u64,x:f64,y:f64,slide:crate::page::Slide) -> bool = false, crate::page::paging_blocked(page,x,y,slide).unwrap_or(false);
    fn loom_wheel_blocked(page:u64,x:f64,y:f64,paging:bool,slide:crate::page::Slide) -> bool = false, crate::page::wheel_blocked(page,x,y,paging,slide).unwrap_or(false);
    fn loom_scroll_frame(page:u64,scroll:u32,slide:crate::page::Slide) -> ControlRect = ControlRect{x:f64::NAN,..Default::default()}, crate::page::scroll_frame(page,scroll,slide).unwrap_or(ControlRect{x:f64::NAN,..Default::default()});
    fn loom_wheel_hit(page:u64,x:f64,y:f64,horizontal:bool,bounce:bool,slide:crate::page::Slide) -> isize = -1, crate::page::wheel_hit(page,x,y,horizontal,bounce,slide).unwrap_or(-1);
    fn loom_wheel_defer(holds:bool,frames:bool) -> bool = false, holds && frames;
    fn loom_wheel_catch(gesture:bool,owned:bool) -> bool = false, !gesture && owned;
}

#[unsafe(no_mangle)]
extern "C" fn loom_scroll_instance(page:u64,id:*const u8,count:usize,named:bool)->isize{
    guard(-1, || shown_string(id,count,|name|crate::page::scroll_instance(page,named.then_some(name))).unwrap_or(-1))
}

#[unsafe(no_mangle)]
extern "C" fn loom_popover_anchor(page:u64,id:*const u8,count:usize,visible:ControlRect)->ControlRect {
    guard(ControlRect::default(), || shown_string(id,count,|name|crate::page::popover_anchor(page,name,visible)).unwrap_or_default())
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_rows(page:u64,rows:*const u8,count:usize,x:f64,y:f64,highlight:bool)->menu::HitRow {
    guard(menu::HitRow::EMPTY, || menu_rows(rows,count,menu::HitRow::EMPTY,|bits|menu::live_rows(page,bits,x,y,highlight)))
}

control_calls! {
    fn loom_menu_numbered(kind:isize) -> bool = false, menu::numbered_event(kind);
    fn loom_menu_opening(count:usize,kind:isize,numbered:bool,hover:bool,stay:bool,motion:bool) -> menu::Opening = menu::Opening::default(), menu::opening(count,kind,numbered,hover,stay,motion);
    fn loom_menu_panel_bounds(rect:ControlRect,owner:ControlRect,screen:ControlRect,parent:ControlRect,inside:bool,full:bool,rtl:bool,keep:bool,stay:bool) -> ControlRect = rect, menu::panel_bounds(rect,owner,screen,parent,inside,full,rtl,keep,stay);
}

control_calls! {
    fn loom_scroll_event(phase:u8,vertical:bool,follows:bool,current:bool,offset:f64,previous:f64) -> u8 = 0, scroll::live_event(phase,vertical,follows,current,offset,previous);
}

control_calls! {
    fn loom_selection_copier(after:u8,rich:bool,plain:bool) -> u8 = 0, find_text::copier(after,rich,plain);
}

numbers!(find_text::Match);
#[unsafe(no_mangle)]
extern "C" fn loom_find_groups(hits:*const find_text::Match,count:usize,ends:*mut i64,capacity:usize)->usize{
    guard(0, || {
        if count>1_048_576 || capacity!=count || overlaps(hits,count,ends,capacity) {return 0;}
        lend(hits,count,|data|lend_mut(ends,capacity,|out|data.zip(out).map_or(0,|(hits,ends)|find_text::runs(hits,ends))))
    })
}
#[unsafe(no_mangle)]
extern "C" fn loom_find_validate(hits:*const find_text::Match,count:usize,selection:find_text::Match,lengths:*const i64,size:usize)->bool{
    guard(false, || {
        if count>1_048_576 || size>1_048_576 {return false;}
        lend(hits,count,|data|lend(lengths,size,|limits|data.zip(limits).is_some_and(|(hits,lengths)|find_text::accepts(hits,selection,lengths))))
    })
}

control_calls! {
    fn loom_horizontal_open(segments:bool) -> LoomBridgeAnswer = REFUSED_ANSWER, scroll::router(segments);
    fn loom_horizontal_lookup(id:u64,phase:u64,momentum:u64,present:bool) -> bool = false, scroll::lookup(id,phase,momentum,present).unwrap_or(false);
    fn loom_horizontal_turn(id:u64,event:scroll::TurnInput) -> scroll::TurnStep = scroll::TurnStep::default(), scroll::turn(id,event).unwrap_or_default();
}

control_calls! {
    fn loom_menu_frame(page:u64,row:usize) -> ControlRect = ControlRect::default(), crate::page::menu_frame(page,row).unwrap_or_default();
}
#[unsafe(no_mangle)]
extern "C" fn loom_menu_child_focus(keyboard:bool,row:isize,parent:isize,flags:*const u8,count:usize,wrap:bool)->isize{
    guard(-2, || menu_rows(flags,count,-2,|bits|menu::child_focus(keyboard,row,parent,bits,wrap)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_access_segment(item:crate::page::SpokenItem,index:usize,text:*const u8,count:usize)->crate::page::SpokenSegment{
    guard(Default::default(), || shown_string(text,count,|title| crate::page::spoken_segment(item,index,title)).unwrap_or_default())
}

control_calls! {
    fn loom_segment_target(page:u64,x:f64,y:f64,slide:crate::page::Slide) -> crate::page::SegmentTarget = Default::default(), crate::page::segment_target(page,x,y,slide).unwrap_or_default();
    fn loom_segment_turn(target:crate::page::SegmentTarget,x:f64,y:f64,shift:bool) -> u8 = 0, crate::page::turn_segments(target,x,y,shift).unwrap_or(0);
}

control_calls! {
    fn loom_reveal_probe(event:scroll::RevealInput) -> scroll::RevealDecision = Default::default(), scroll::probe_reveal(event);
    fn loom_reveal_turn(event:scroll::RevealInput,present:bool,rtl:bool,same:bool,active:bool,open:bool) -> scroll::RevealDecision = Default::default(), scroll::reveal_turn(event,present,rtl,same,active,open);
}

use crate::glass::wave;
use loom_glass::wave::WaveRandom;

control_calls! {
    fn loom_wave_settings(settings: wave::Settings) -> wave::Settings = Default::default(), settings.normalized();
    fn loom_wave_overflow(settings: wave::Settings) -> f64 = 0., settings.spec(false).overflow();
    fn loom_wave_edge_inset(settings: wave::Settings, width:f64) -> f64 = 0., settings.spec(false).edge_inset(width);
    fn loom_wave_disc_side(disc:f64) -> f64 = 0., loom_glass::wave::DiscModel::side(disc);
    fn loom_wave_ease(progress:f64) -> f64 = 0., loom_glass::wave::WaveModel::ease(progress);
    fn loom_wave_random(seed:i64, seeded:bool) -> WaveRandom = WaveRandom::new(Some(0)), WaveRandom::new(seeded.then_some(seed));
    fn loom_wave_bar(crests:usize, seed:i64, seeded:bool) -> LoomBridgeAnswer = FAILED_ANSWER, wave::bar(crests, seeded.then_some(seed));
    fn loom_wave_disc(seed:i64, seeded:bool) -> LoomBridgeAnswer = FAILED_ANSWER, wave::disc(seeded.then_some(seed));
    fn loom_wave_copy(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, wave::copy(id);
    fn loom_wave_next(state:WaveRandom) -> wave::Draw = wave::Draw { state, value: 0. }, wave::next(state);
    fn loom_wave_state(id:u64) -> wave::State = Default::default(), wave::state(id);
    fn loom_wave_set_level(id:u64, level:f64) -> bool = false, wave::level(id, level);
    fn loom_wave_set_active(id:u64, active:bool) -> bool = false, wave::active(id, active);
    fn loom_wave_advance(id:u64, seconds:f64) -> bool = false, wave::advance(id, seconds);
    fn loom_wave_parameters(id:u64, width:f64, settings:wave::Settings, flat:bool, output:*mut f32, count:usize) -> bool = false, {
        let Some(values) = wave::parameters(id, width, settings, flat).filter(|v| v.len() == count) else {
            return false;
        };
        lend_mut(output, count, |out| out.is_some_and(|out| {
            out.copy_from_slice(&values);
            true
        }))
    };
}

control_calls! {
    fn loom_paging_open(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, scroll::paging_open(id);
    fn loom_paging_handle(id:u64,phase:u64,momentum:u64,dx:f64,dy:f64,time:f64,inverted:bool,answer:u8) -> scroll::PagingStep = Default::default(), scroll::paging_handle(id,phase,momentum,dx,dy,time,inverted,answer);
    fn loom_paging_active(id:u64) -> bool = false, scroll::paging_active(id);
    fn loom_paging_record(id:u64,now:f64,delta:f64) -> () = (), scroll::paging_record(id,now,delta);
    fn loom_paging_speed(id:u64,now:f64) -> f64 = 0., scroll::paging_speed(id,now);
    fn loom_paging_release(start:i64,selected:i64,count:i64,disabled:bool,offset:f64,width:f64,speed:f64) -> i64 = selected, scroll::paging_release(start,selected,count,disabled,offset,width,speed);
    fn loom_paging_offset(current:f64,delta:f64,selected:i64,count:i64,width:f64) -> f64 = current, loom_runtime::controls::paging::offset(current,delta,selected,count,width);
    fn loom_paging_neighbor(selected:i64,offset:f64) -> i64 = selected, loom_runtime::controls::paging::neighbor(selected,offset).unwrap_or(selected);
    fn loom_paging_target(selected:i64,offset:f64,width:f64,speed:f64) -> i64 = selected, loom_runtime::controls::paging::target(selected,offset,width,speed);
    fn loom_fling_open(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, scroll::fling_open(id);
    fn loom_fling_track(id:u64,x:f64,y:f64,time:f64) -> () = (), scroll::fling_track(id,x,y,time);
    fn loom_fling_lift(id:u64,time:f64,scale:f64) -> bool = false, scroll::fling_lift(id,time,scale);
    fn loom_fling_step(id:u64,time:f64,advance:bool) -> scroll::FlingStep = Default::default(), scroll::fling_step(id,time,advance);
    fn loom_fling_moving(id:u64) -> bool = false, scroll::fling_moving(id);
    fn loom_swipe_open(id:u64) -> LoomBridgeAnswer = FAILED_ANSWER, scroll::swipe_open(id);
    fn loom_swipe_configure(id:u64,p:scroll::SwipeConfig) -> bool = false, scroll::swipe_configure(id,p);
    fn loom_swipe_command(id:u64,action:u8,a:f64,b:f64,c:f64,flag:bool,second:bool) -> bool = false, scroll::swipe_command(id,action,a,b,c,flag,second);
    fn loom_swipe_parameters(id:u64) -> scroll::SwipeConfig = Default::default(), scroll::swipe_parameters(id);
    fn loom_swipe_info(id:u64) -> scroll::SwipeInfo = Default::default(), scroll::swipe_info(id);
    fn loom_swipe_sample(id:u64,index:usize,track:u8) -> scroll::SwipeSample = Default::default(), scroll::swipe_sample(id,index,track);
}

impl Number for scroll::ChainTarget {}

control_calls! {
    fn loom_scroll_identity(id:u64,instance:usize,node:u32) -> u64 = u64::MAX,
        crate::with_page_snapshot(id, |page| page.session.instances().get(instance).filter(|item| item.node.0 == node).map(|item| item.identity.0)).flatten().unwrap_or(u64::MAX);
    fn loom_wheel_add(roll:scroll::WheelRoll,distance:f64,now:f64) -> scroll::RollStep = Default::default(), scroll::RollStep::add(roll,distance,now);
    fn loom_wheel_advance(roll:scroll::WheelRoll,view:scroll::Viewport,now:f64,scale:f64) -> scroll::RollStep = Default::default(), scroll::RollStep::advance(roll,view,now,scale);
    fn loom_chain_begin(timeout:f64,claim:bool,time:f64) -> scroll::ChainState = Default::default(), scroll::ChainState::begin(timeout,claim,time);
    fn loom_chain_status(state:scroll::ChainState,time:f64) -> u8 = 0, state.status(time);
    fn loom_chain_route(state:scroll::ChainState,targets:*mut scroll::ChainTarget,count:usize,dx:f64,dy:f64,precise:bool,time:f64) -> scroll::ChainResult = Default::default(),
        lend_written(targets,count,|rows|rows.map_or_else(Default::default,|rows|state.route(rows,dx,dy,precise,time)));
    fn loom_chain_page(offset:f64,limit:f64,viewport:f64,direction:f64) -> f64 = 0., loom_runtime::controls::chain::Router::page_offset(offset,limit,viewport,direction);
}

impl Number for scroll::SwipeLabel {}
impl Number for scroll::PinBounds {}
impl Number for scroll::PinLayer {}
#[unsafe(no_mangle)]
extern "C" fn loom_swipe_layout(p:scroll::SwipePlacement,labels:*const scroll::SwipeLabel,count:usize)->LoomBridgeAnswer{
    guard(FAILED_ANSWER, || {
        if count>16384{return REFUSED_ANSWER;}
        lend(labels,count,|rows|rows.map_or(REFUSED_ANSWER,|rows|scroll::swipe_layout(p,rows)))
    })
}

control_calls! {
    fn loom_swipe_header(layout:u64,motion:u64) -> scroll::SwipeHeader = Default::default(), scroll::swipe_header(layout,motion).unwrap_or_default();
    fn loom_swipe_button(layout:u64,motion:u64,index:usize,distance:f64) -> scroll::SwipeButtonFrame = Default::default(), scroll::swipe_button(layout,motion,index,distance).unwrap_or_default();
    fn loom_swipe_icon(layout:u64,motion:u64,index:usize,playing:bool) -> bool = false, scroll::swipe_icon(layout,motion,index,playing).unwrap_or(false);
}

control_calls! {
    fn loom_wheel_handler(page:u64,x:f64,y:f64,slide:crate::page::Slide) -> u64 = u64::MAX, crate::page::wheel_target(page,x,y,None,slide).unwrap_or(u64::MAX);
    fn loom_pinch_handler(page:u64,x:f64,y:f64,rotate:bool,slide:crate::page::Slide) -> u64 = u64::MAX, crate::page::pinch_handler(page,x,y,rotate,slide).unwrap_or(u64::MAX);
    fn loom_swipe_target(page:u64,x:f64,y:f64,row:bool,slide:crate::page::Slide) -> u64 = u64::MAX, crate::page::swipe_target(page,x,y,row,slide).unwrap_or(u64::MAX);
}

control_calls! {
    fn loom_view_swipe(phase:u64,dx:f64,dy:f64,distance:f64,active:bool,enabled:bool,rtl:bool) -> scroll::ViewSwipe = scroll::ViewSwipe::default(), scroll::view_swipe(phase,dx,dy,distance,active,enabled,rtl);
}

numbers!(find_text::Line);

#[unsafe(no_mangle)]
extern "C" fn loom_selection_lines(input:*const find_text::Line,count:usize,width:f64,join:f64,side:f64,top:f64,bottom:f64,output:*mut ControlRect) -> bool {
    guard(false, || {
        if count>1_048_576 || overlaps(input,count,output,count) {return false;}
        lend(input,count,|input|lend_written(output,count,|out|{
            let (Some(lines),Some(rects))=(input,out) else{return false;};
            find_text::line_rects(lines,rects,width,join,side,top,bottom);
            true
        }))
    })
}

numbers!(find_text::Ink find_text::Run find_text::Exclusion);

#[unsafe(no_mangle)]
extern "C" fn loom_find_ink(text:*const u16,units:usize,hidden:*const find_text::Exclusion,exclusions:usize,runs:*const find_text::Run,lines:usize,ink:*const find_text::Ink,count:usize,output:*mut find_text::Glyph,capacity:usize)->usize {
    guard(0, || {
        if units > 16*1024*1024 || exclusions > 1_048_576 || count > 1_048_576 || lines > count || capacity != count
            || overlaps(text,units,output,capacity) || overlaps(hidden,exclusions,output,capacity)
            || overlaps(runs,lines,output,capacity) || overlaps(ink,count,output,capacity) {return 0;}
        lend(text,units,|text| lend(hidden,exclusions,|hidden| lend(runs,lines,|runs| lend(ink,count,|ink| {
            lend_written(output,capacity,|output| find_text::ink(text?,hidden?,runs?,ink?,output?))
        })))).unwrap_or(0)
    })
}

control_calls! {
    fn loom_menu_slider(low:f64,high:f64,value:f64,has_mid:bool,mid:f64) -> menu::SliderBounds = menu::SliderBounds::default(), menu::slider(low,high,value,has_mid,mid);
    fn loom_menu_tile_size(size:f64) -> f64 = 26., if size.is_finite() && size > 0. { size } else { 26. };
    fn loom_menu_shadow(glass:bool,supports:bool) -> bool = false, glass && supports;
    fn loom_menu_element_opens(has_menu:bool,disabled:bool) -> bool = false, has_menu && !disabled;
    fn loom_menu_point(frame:ControlRect,has_local:bool,lx:f64,ly:f64) -> ControlRect = ControlRect::default(), menu::menu_point(frame,has_local,lx,ly);
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_segment(x:f64,frames:*const ControlRect,count:usize)->isize {
    guard(-1, || if count > 65_536 { -1 } else { lend(frames, count, |f| f.map_or(-1, |f| menu::segment_slot(x, f))) })
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_reveal_valid(values:*const f64,count:usize,band:f64)->bool {
    guard(false, || count <= 480 && lend(values, count, |v| v.is_some_and(|v| menu::reveal_valid(v, band))))
}

#[unsafe(no_mangle)]
extern "C" fn loom_menu_typed(text:*const u8,count:usize)->menu::Span {
    guard(menu::Span::default(), || if count > 1_048_576 { menu::Span::default() } else { shown_string(text, count, |s| Some(menu::typed_span(s))).unwrap_or_default() })
}

numbers!(split::LoomSplitInsets);

#[unsafe(no_mangle)]
extern "C" fn loom_split_token(id: u64, name: *const u8, length: usize, value: f64) {
    guard((), || lend(name, length, |name| split::set_token(id, name, value)))
}

#[unsafe(no_mangle)]
extern "C" fn loom_split_arrange(id: u64, insets: *const split::LoomSplitInsets, count: usize) {
    guard((), || lend(insets, count, |insets| split::arrange(id, insets)))
}

control_calls! {
    fn loom_split_new() -> LoomBridgeAnswer = FAILED_ANSWER, split::new();
    fn loom_split_next(id:u64) -> split::LoomSplitStep = Default::default(), split::with(id, |split| split.next_step().map(Into::into).unwrap_or_default());
    fn loom_split_plan(id:u64) -> split::LoomSplitPlan = Default::default(), split::plan(id);
    fn loom_split_name(id:u64) -> u64 = 0, split::with(id, |split| split.name());
    fn loom_split_host(id:u64,host:split::LoomSplitHost) -> () = (), split::with(id, |split| split.set_host(host.into()));
    fn loom_split_tokens(id:u64) -> () = (), split::reset_tokens(id);
    fn loom_split_mode(id:u64,mode:i64) -> () = (), split::set_mode(id,mode);
    fn loom_split_range(id:u64,mode:i64,min:f64,max:f64) -> () = (), split::set_range(id,mode,min,max);
    fn loom_split_insert(id:u64,index:isize,min:f64,max:f64,frame:ControlRect) -> u64 = 0, split::insert(id,index,min,max,frame);
    fn loom_split_remove(id:u64,pane:u64) -> () = (), split::with(id, |split| split.remove(pane));
    fn loom_split_lose(id:u64,pane:u64) -> () = (), split::with(id, |split| split.lose(pane));
    fn loom_split_proportion(id:u64,pane:u64,min:f64,max:f64) -> () = (), split::set_proportion(id,pane,min,max);
    fn loom_split_fixed(id:u64,pane:u64,fixed:bool) -> () = (), split::with(id, |split| split.set_fixed(pane,fixed));
    fn loom_split_accessory(id:u64,pane:u64,trails:bool,width:f64,collapsed:f64) -> () = (), split::set_accessory(id,pane,trails,width,collapsed);
    fn loom_split_fold(id:u64) -> () = (), split::with(id, |split| split.fold());
    fn loom_split_follow_width(id:u64) -> () = (), split::with(id, |split| split.follow_width());
    fn loom_split_follow_panes(id:u64) -> () = (), split::with(id, |split| split.follow_panes());
    fn loom_split_place(id:u64,index:usize) -> split::LoomSplitPlace = Default::default(), split::place(id,index);
    fn loom_split_draw(id:u64) -> split::LoomSplitDrawing = Default::default(), split::draw(id);
    fn loom_split_slide(id:u64,animated:bool,folds:bool) -> () = (), split::with(id, |split| split.slide(animated,folds));
    fn loom_split_begin_slide(id:u64) -> () = (), split::with(id, |split| split.begin_slide());
    fn loom_split_step(id:u64) -> () = (), split::with(id, |split| split.step());
    fn loom_split_drag(id:u64,begins:bool,x:f64,y:f64,dx:f64,dy:f64,allowed:bool) -> split::LoomSplitDragged = Default::default(), split::drag(id,begins,[x,y],[dx,dy],allowed);
    fn loom_split_folds_at(id:u64,x:f64) -> i8 = 0, split::folds_at(id,x);
    fn loom_split_release(id:u64) -> bool = false, split::with(id, |split| split.release());
    fn loom_split_resize_point(id:u64,x:f64,y:f64) -> split::LoomSplitDragged = Default::default(), split::resize_point(id,x,y);
    fn loom_split_can_show(id:u64,width:f64,minimum:f64) -> bool = false, split::with(id, |split| split.can_show_trailing(width,minimum));
    fn loom_split_request(id:u64,request:split::LoomSplitRequest,docked:split::LoomSplitDocked) -> () = (), split::request(id,request,docked);
    fn loom_split_queued(id:u64) -> split::LoomSplitRequest = Default::default(), split::queued(id);
    fn loom_split_holds(id:u64,pane:u64) -> bool = false, split::with(id, |split| split.holds(pane));
    fn loom_split_dock(id:u64,width:f64,height:f64,top:f64,insets:split::LoomSplitInsets,is_split:bool) -> ControlRect = ControlRect::default(), split::dock(id,width,height,top,insets,is_split);
    fn loom_split_undock(id:u64) -> bool = false, split::with(id, |split| split.undock());
    fn loom_split_replace(id:u64) -> () = (), split::with(id, |split| split.replace());
    fn loom_split_shift(id:u64,pane:u64,width:f64) -> f64 = 0., split::with(id, |split| split.shift(pane,width));
}

use crate::step_slider::{self, Change, Edges, State, Track};
use loom_runtime::controls::step_slider::{Geometry, StepSlider};

control_calls! {
    fn loom_step_track(size:LoomVectorPoint,count:isize,edges:Edges,titled:bool,markers:*const f64,length:usize,scale:f64) -> Track = Default::default(),
        lend(markers, length, |markers| Track::new(size,count,edges,titled,markers.unwrap_or_default(),scale));
    fn loom_step_same(a:Track,b:Track) -> bool = false, a == b;
    fn loom_step_index(value:f64,count:isize) -> isize = 0, StepSlider::index(value,step_slider::step(count)) as isize;
    fn loom_step_passed(index:isize,position:f64) -> bool = false, Geometry::passed(step_slider::step(index),position);
    fn loom_step_marks(track:Track) -> isize = 0, track.geometry().marks().end as isize;
    fn loom_step_stride(track:Track) -> isize = 1, track.geometry().stride() as isize;
    fn loom_step_center(track:Track,index:isize) -> f64 = 0., track.geometry().center(step_slider::step(index));
    fn loom_step_center_at(track:Track,position:f64) -> f64 = 0., track.geometry().center_x(position);
    fn loom_step_remainder(track:Track,position:f64) -> f64 = 0., track.geometry().remainder(position);
    fn loom_step_position(track:Track,x:f64) -> f64 = 0., track.geometry().position(x);
    fn loom_step_line(track:Track) -> ControlRect = Default::default(), track.geometry().line().into();
    fn loom_step_square(track:Track,index:isize) -> ControlRect = Default::default(), track.geometry().square(step_slider::step(index)).into();
    fn loom_step_dot(track:Track,index:isize) -> ControlRect = Default::default(), track.geometry().dot(step_slider::step(index)).into();
    fn loom_step_marker(track:Track,index:isize,size:LoomVectorPoint) -> ControlRect = Default::default(), track.marker(index,size);
    fn loom_step_caption(track:Track,size:LoomVectorPoint) -> ControlRect = Default::default(), track.caption(size);
    fn loom_step_title_room(previous:ControlRect,title:ControlRect,image:ControlRect,has_image:bool) -> LoomVectorPoint = Default::default(),
        step_slider::title_room(previous,title,has_image.then_some(image));
    fn loom_step_title(track:Track,index:isize,title:LoomVectorPoint,image:LoomVectorPoint,has_image:bool,room:LoomVectorPoint,has_room:bool) -> step_slider::Title = Default::default(),
        track.title(index,title,has_image.then_some(image),has_room.then_some(room));
    fn loom_step_thumb(track:Track,position:f64) -> ControlRect = Default::default(), track.geometry().thumb(position).into();
    fn loom_step_lifted(rest:ControlRect) -> ControlRect = rest, Geometry::lifted(rest.into()).into();
    fn loom_step_press_area(track:Track) -> ControlRect = Default::default(), track.press_area();
    fn loom_step_rect(track:Track,index:isize) -> ControlRect = Default::default(), track.step_rect(index);
    fn loom_step_target(state:State) -> f64 = 0., state.slider().target();
    fn loom_step_place(state:State,time:f64) -> f64 = 0., state.slider().position(time);
    fn loom_step_settles(state:State,time:f64) -> bool = false, state.slider().settle(time).is_some();
    fn loom_step_settled(from:f64,to:f64,begin:f64,time:f64) -> f64 = to, step_slider::settled(from,to,begin,time);
    fn loom_step_lens(state:State,installed:bool,reduce_motion:bool,enabled:bool) -> i8 = 0, state.lens(installed,reduce_motion,enabled);
    fn loom_step_pose(state:State,track:Track,previous:ControlRect,has_previous:bool) -> step_slider::Pose = Default::default(),
        state.pose(track,has_previous.then_some(previous));
    fn loom_step_show(state:State,value:f64,count:isize,changed:bool,time:f64) -> Change = state.rejected(), state.show(value,count,changed,time);
    fn loom_step_press(state:State,track:Track,point:LoomVectorPoint,lifts:bool,reduce_motion:bool,time:f64) -> Change = state.rejected(),
        state.press(track,point,lifts,reduce_motion,time);
    fn loom_step_drag(state:State,track:Track,x:f64) -> Change = state.rejected(), state.drag(track,x);
    fn loom_step_release(state:State,reduce_motion:bool,time:f64) -> Change = state.rejected(), state.release(reduce_motion,time);
    fn loom_step_cancel(state:State) -> Change = state.rejected(), state.cancel();
    fn loom_step_drop(state:State) -> Change = state.rejected(), state.drop_commit();
    fn loom_step_report(state:State,index:isize) -> Change = state.rejected(), state.report(index);
    fn loom_step_nudge(state:State,delta:isize) -> Change = state.rejected(), state.nudge(delta);
}

use crate::segments::{self, Look};

control_calls! {
    fn loom_segments_height(look:Look) -> f64 = 0., look.height();
    fn loom_segments_widths(look:Look,widths:*mut f64,count:usize) -> () = (),
        lend_written(widths, count, |widths| look.widths(widths.unwrap_or_default()));
    fn loom_segments_maximum(look:Look,labels:*const f64,count:usize) -> f64 = 0.,
        lend(labels, count, |labels| look.maximum(labels.unwrap_or_default()));
    fn loom_segments_slots(look:Look,labels:*const f64,count:usize,offset:f64,slots:*mut ControlRect,length:usize) -> usize = 0, {
        if overlaps(labels, count, slots, length) { return 0; }
        lend(labels, count, |labels| lend_written(slots, length, |slots| {
            look.slots(labels.unwrap_or_default(), offset, slots.unwrap_or_default())
        }))
    };
    fn loom_segments_hit(look:Look,x:f64,slots:*const ControlRect,count:usize) -> isize = -1,
        lend(slots, count, |slots| look.hit(x, slots.unwrap_or_default()));
    fn loom_segments_label(look:Look,size:LoomVectorPoint,slot:ControlRect,scale:f64) -> ControlRect = Default::default(),
        look.label(size, slot, scale);
    fn loom_segments_text(look:Look,size:LoomVectorPoint,label:LoomVectorPoint,scale:f64) -> ControlRect = Default::default(),
        look.text(size, label, scale);
    fn loom_segments_icon(look:Look,index:isize,text_width:f64,label:LoomVectorPoint,scale:f64) -> ControlRect = Default::default(),
        look.icon(index, text_width, label, scale);
    fn loom_segments_fit(widths:*mut f64,count:usize,space:f64,allowance:f64) -> bool = false,
        lend_written(widths, count, |widths| segments::fit(widths.unwrap_or_default(), space, allowance));
    fn loom_segments_selection(position:f64,slots:*const ControlRect,count:usize) -> ControlRect = Default::default(),
        lend(slots, count, |slots| segments::selection(position, slots.unwrap_or_default()));
    fn loom_segments_position(x:f64,slots:*const ControlRect,count:usize) -> f64 = 0.,
        lend(slots, count, |slots| segments::position(x, slots.unwrap_or_default()));
}

use crate::segments::state::{Picked, Record, Step, whole};

control_calls! {
    fn loom_segments_follow(state:Record,changed:bool,overlapping:bool,index:isize,has_index:bool,titles:isize,shown:isize) -> Step = state.rejected(),
        state.follow(changed, overlapping, whole(index, has_index), titles, shown);
    fn loom_segments_apply(state:Record,look:Look,labels:*const f64,count:usize,index:isize,has_index:bool,position:f64,has_position:bool,titles:isize,resets:bool,clears:bool) -> Step = state.rejected(),
        lend(labels, count, |labels| state.apply(look, labels.unwrap_or_default(), whole(index, has_index), has_position.then_some(position), titles, resets, clears));
    fn loom_segments_reveal(state:Record,look:Look,labels:*const f64,count:usize,position:f64) -> Step = state.rejected(),
        lend(labels, count, |labels| state.reveal(look, labels.unwrap_or_default(), position));
    fn loom_segments_scroll(state:Record,look:Look,labels:*const f64,count:usize,offset:f64) -> Step = state.rejected(),
        lend(labels, count, |labels| state.scroll(look, labels.unwrap_or_default(), offset));
    fn loom_segments_viewport(state:Record,look:Look,labels:*const f64,count:usize) -> Step = state.rejected(),
        lend(labels, count, |labels| state.viewport(look, labels.unwrap_or_default()));
    fn loom_segments_select(state:Record,look:Look,spring:f64,position:f64,animated:bool,now:f64,reduce_motion:bool) -> Step = state.rejected(),
        state.select(look, spring, position, animated, now, reduce_motion);
    fn loom_segments_press(state:Record,look:Look,labels:*const f64,count:usize,point:LoomVectorPoint,slots:*mut ControlRect,length:usize) -> Step = state.rejected(), {
        if overlaps(labels, count, slots, length) { return state.rejected(); }
        lend(labels, count, |labels| lend_written(slots, length, |slots| {
            state.press(look, labels.unwrap_or_default(), point, slots.unwrap_or_default())
        }))
    };
    fn loom_segments_lift(state:Record,permitted:bool) -> Step = state.rejected(), state.lift(permitted);
    fn loom_segments_drag(state:Record,look:Look,labels:*const f64,count:usize,slots:*const ControlRect,length:usize,point:LoomVectorPoint) -> Step = state.rejected(),
        lend(labels, count, |labels| lend(slots, length, |slots| {
            state.drag(look, labels.unwrap_or_default(), slots.unwrap_or_default(), point)
        }));
    fn loom_segments_release(state:Record,look:Look,labels:*const f64,count:usize,slots:*const ControlRect,length:usize,point:LoomVectorPoint) -> Picked = state.unpicked(),
        lend(labels, count, |labels| lend(slots, length, |slots| {
            state.release(look, labels.unwrap_or_default(), slots.unwrap_or_default(), point)
        }));
    fn loom_segments_cancel(state:Record) -> Step = state.rejected(), state.cancel();
}

use crate::time_picker::{self, ClockFields, PickerEdit};
use loom_runtime::controls::pickers;

control_calls! {
    fn loom_time_metrics() -> time_picker::Metrics = Default::default(), time_picker::metrics();
    fn loom_time_frames(size:LoomVectorPoint,colon:LoomVectorPoint,hours:LoomVectorPoint,minutes:LoomVectorPoint,seconds:LoomVectorPoint,has_seconds:bool) -> time_picker::Frames = Default::default(),
        time_picker::frames(size,colon,[hours,minutes,seconds],has_seconds);
    fn loom_time_contains(field:ControlRect,x:f64,y:f64) -> bool = false, time_picker::contains(field,x,y);
    fn loom_time_setting(time:ClockFields,field:isize,value:i64) -> ClockFields = time, pickers::TimeValue::from(time).set(field as usize,value).into();
    fn loom_time_limit(field:isize) -> isize = 0, pickers::TimeValue::limit(field as usize) as isize;
    fn loom_time_key(code:u16,shift:bool,busy:bool,enabled:bool) -> i8 = -4, time_picker::key(pickers::time_key(code,shift,busy,enabled));
    fn loom_time_key_name(name:*const u8,count:usize,shift:bool,busy:bool,enabled:bool) -> i8 = -4,
        shown_string(name,count,|s| Some(time_picker::key(pickers::time_key_name(s,shift,busy,enabled)))).unwrap_or(-4);
    fn loom_time_press(state:PickerEdit,code:u16,shift:bool,busy:bool,enabled:bool) -> time_picker::Press = state.ignored(),
        state.press(pickers::time_key(code,shift,busy,enabled));
    fn loom_time_press_name(state:PickerEdit,name:*const u8,count:usize,shift:bool,busy:bool,enabled:bool) -> time_picker::Press = state.ignored(),
        shown_string(name,count,|s| Some(state.press(pickers::time_key_name(s,shift,busy,enabled)))).unwrap_or_else(|| state.ignored());
    fn loom_time_begin(state:PickerEdit,field:isize,enabled:bool) -> PickerEdit = state.rejected(),
        state.begin(field, enabled);
    fn loom_time_end(state:PickerEdit) -> PickerEdit = state.rejected(), state.update(|p| { p.end(); true });
    fn loom_time_select(state:PickerEdit,field:isize) -> PickerEdit = state.rejected(), state.update(|p| p.select(field as usize));
    fn loom_time_show(state:PickerEdit,time:ClockFields) -> PickerEdit = state.rejected(), state.update(|p| p.show(time.into()));
    fn loom_time_apply(state:PickerEdit,time:ClockFields) -> PickerEdit = state.rejected(), state.update(|p| { p.apply(time.into()); true });
    fn loom_time_neighbor(state:PickerEdit,right:bool) -> isize = 0, state.picker().neighbor(right) as isize;
    fn loom_time_tabs_out(state:PickerEdit,forward:bool) -> bool = false, state.picker().tabs_out(forward);
    fn loom_time_digit(state:PickerEdit,digit:u8,busy:bool,enabled:bool,commit:bool) -> PickerEdit = state.rejected(),
        state.edit(|p| if commit { p.type_digit(digit,busy,enabled).map(|t| (t,false)) } else { p.digit(digit,busy,enabled) });
    fn loom_time_adjust(state:PickerEdit,field:isize,up:bool,busy:bool,enabled:bool,commit:bool) -> PickerEdit = state.rejected(),
        state.edit(|p| if commit { p.step(field as usize,up,busy,enabled) } else { p.adjust(field as usize,up,busy,enabled) }.map(|t| (t,false)));
    fn loom_time_enter(state:PickerEdit,field:isize,value:f64,busy:bool,enabled:bool,commit:bool) -> PickerEdit = state.rejected(),
        state.edit(|p| if commit { p.set_field(field as usize,value,busy,enabled) } else { p.enter(field as usize,value,busy,enabled) }.map(|t| (t,false)));
}

use loom_runtime::controls::editor_menu;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct EditorSelection {
    start: usize,
    end: usize,
    update_typing: bool,
}

control_calls! {
    fn loom_editor_guess_count(count:usize) -> usize = 0, count.min(editor_menu::MAX_GUESSES);
    fn loom_editor_run_end(start:usize,prefix:usize) -> usize = start, editor_menu::mapped_run(start,prefix).end;
}

#[unsafe(no_mangle)]
extern "C" fn loom_editor_allows(name: *const u8, length: usize, editable: bool, text_length: usize, speaking: bool) -> i8 {
    guard(-1, || shown_string(name, length, |s| Some(editor_menu::allows(s, editable, text_length, speaking).map_or(-1, i8::from))).unwrap_or(-1))
}

#[unsafe(no_mangle)]
extern "C" fn loom_editor_valid_lookup(text: *const u8, length: usize) -> bool {
    guard(false, || shown_string(text, length, |s| Some(editor_menu::valid_lookup(s))).unwrap_or(false))
}

#[unsafe(no_mangle)]
extern "C" fn loom_editor_replacement_order(pairs: *const usize, count: usize, scope_start: usize, scope_length: usize, out: *mut u32) -> usize {
    guard(0, || {
        if count > 1 << 24 || overlaps(pairs, count.saturating_mul(2), out, count) { return 0; }
        lend_optional(pairs, count * 2, |pairs| {
            lend_mut(out, count, |out| {
                let (Some(pairs), Some(out)) = (pairs, out) else { return 0 };
                let ranges: Vec<_> = pairs.chunks_exact(2).map(|p| p[0]..p[0].saturating_add(p[1])).collect();
                let mut order = Vec::new();
                editor_menu::replacement_order(&ranges, scope_start..scope_start.saturating_add(scope_length), &mut order);
                for (slot, index) in out.iter_mut().zip(&order) { *slot = *index as u32; }
                order.len().min(out.len())
            })
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn loom_editor_selection(initial_start: usize, initial_length: usize, scope_start: usize, scope_length: usize, edits: *const usize, count: usize) -> EditorSelection {
    guard(EditorSelection::default(), || {
        if count > 1 << 24 { return EditorSelection::default(); }
        lend_optional(edits, count * 3, |edits| {
            let Some(edits) = edits else { return EditorSelection::default() };
            let chosen = editor_menu::adjusted(
                initial_start..initial_start.saturating_add(initial_length),
                scope_start..scope_start.saturating_add(scope_length),
                edits.chunks_exact(3).map(|e| (e[0]..e[0].saturating_add(e[1]), e[2])),
            );
            EditorSelection { start: chosen.range.start, end: chosen.range.end, update_typing: chosen.update_typing }
        })
    })
}

use crate::counter_roll as roll;

numbers!(roll::Part roll::Glyph roll::Action);

control_calls! {
    fn loom_counter_slide(old:f64, next:f64, widest:f64) -> f64 = 0.,
        loom_motion::counter_roll::slide(old, next, widest).unwrap_or_default();
    fn loom_counter_change(id:u64, parts:*const roll::Part, count:usize, text:*const u8, length:usize, split:usize, old:roll::Line, next:roll::Line, reversed:bool, time:f64) -> roll::State = roll::State::EMPTY,
        lend(parts, count, |parts| lend(text, length, |bytes| {
            roll::change(id, parts?, bytes?, split, old, next, reversed, time)
        })).unwrap_or(roll::State::EMPTY);
    fn loom_counter_glyphs(id:u64, time:f64, glyphs:*mut roll::Glyph, count:usize, text:*mut u8, length:usize) -> usize = 0, {
        if overlaps(glyphs, count, text, length) { return 0; }
        lend_written(glyphs, count, |output| lend_written(text, length, |bytes| {
            Some(roll::glyphs(id, time, output?, bytes?))
        })).unwrap_or_default()
    };
    fn loom_counter_plan(parts:*const roll::Part, count:usize, text:*const u8, length:usize, old:usize, leaving:usize, animated:bool, reversed:bool, steps:*mut roll::Action, capacity:usize) -> roll::Summary = roll::Summary::default(), {
        if overlaps(parts, count, steps, capacity) || overlaps(text, length, steps, capacity) { return roll::Summary::default(); }
        lend(parts, count, |parts| lend(text, length, |bytes| lend_mut(steps, capacity, |output| {
            roll::plan(parts?, bytes?, old, leaving, animated, reversed, output?)
        }))).unwrap_or_default()
    };
}
