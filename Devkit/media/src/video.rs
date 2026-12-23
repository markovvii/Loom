use super::{
    MAX_DURATION, MAX_FRAMES, MAX_INFO, MAX_PIXELS, Media, SECOND, Size, Source, frames::Frames,
    premultiply, process, read_bounded,
};
use ffmpeg_sidecar::command::FfmpegCommand;
use std::{
    io::{BufRead, BufReader, Read, Write},
    process::{ChildStderr, ChildStdout},
    sync::{
        Arc, LazyLock, Mutex, OnceLock, Weak,
        mpsc::{Receiver, Sender, channel},
    },
    thread,
    time::{Duration, Instant},
};
use tempfile::NamedTempFile;

const MAX_CLIP_FRAMES: usize = 18_000;
const MAX_TIMELINE: usize = 2 << 20;
const MAX_SKIP: usize = 60;
const MIN_SHOWN: usize = 16;
const MAX_REORDERED: usize = 16;
const DISCARDED: u32 = 4;
const IDLE: Duration = Duration::from_secs(2);

struct Input {
    file: NamedTempFile,
    demuxer: &'static str,
    decoder: &'static str,
    is_fragmented: bool,
}

fn has_fragments(mut data: &[u8]) -> bool {
    while let [a, b, c, d, kind @ ..] = data {
        if kind.starts_with(b"moof") {
            return true;
        }
        let size = match u32::from_be_bytes([*a, *b, *c, *d]) {
            1 => kind
                .get(4..12)
                .and_then(|long| Some(u64::from_be_bytes(long.try_into().ok()?))),
            size => Some(size.into()),
        };
        let next = size
            .filter(|size| *size >= 8)
            .and_then(|size| data.get(usize::try_from(size).ok()?..));
        let Some(next) = next else { return false };
        data = next;
    }
    false
}

impl Input {
    fn new(data: &[u8], demuxer: &'static str, decoder: &'static str) -> Option<Self> {
        let mut file = NamedTempFile::new().ok()?;
        file.write_all(data).ok()?;
        Some(Self {
            file,
            demuxer,
            decoder,
            is_fragmented: demuxer == "mov" && has_fragments(data),
        })
    }

    fn source(&self, from: Option<i64>, frames: usize) -> FfmpegCommand {
        let mut command = process::command();
        command
            .args(["-max_pixels", &MAX_PIXELS.to_string()])
            .args(["-codec_whitelist", self.decoder, "-threads", "1"])
            .args(["-f", self.demuxer, "-c:v", self.decoder]);
        if let Some(from) = from {
            command.args(["-ss", &format!("{from}us")]);
        }
        command
            .arg("-i")
            .arg(self.file.path())
            .args(["-map", "0:v:0", "-map_metadata", "-1", "-threads", "1"])
            .args(["-frames:v", &frames.to_string()]);
        command
    }

    fn command(&self, from: Option<i64>, frames: usize) -> FfmpegCommand {
        let mut command = self.source(from, frames);
        command
            .args(["-vf", "scale=round(iw*sar):ih"])
            .args(["-fps_mode", "passthrough", "-enc_time_base", "1:1000000"])
            .args(["-pix_fmt", "rgba", "-c:v", "rawvideo"]);
        command
    }

    fn open(self) -> Option<Media> {
        let count = Arc::new(OnceLock::new());
        let (whole, packets) = thread::scope(|scope| {
            let packets = scope.spawn(|| {
                let times = packet_times(&self.packets()?)?;
                let _ = count.set(times.len());
                Some(times)
            });
            let whole = self.whole(Arc::clone(&count));
            (whole, packets.join().ok().flatten())
        });
        let (frames, info) = whole?;
        if let Some(frames) = frames {
            return from_streams(&info, frames);
        }
        let shown = timeline(info.get(..=info.rfind('\n')?)?, MAX_CLIP_FRAMES)?;
        let timeline = self.timeline(packets, &shown)?;
        self.streamed(timeline)
    }

    fn timeline(&self, packets: Option<Vec<(i64, u64)>>, shown: &Timeline) -> Option<Timeline> {
        packets
            .and_then(|times| packet_timeline(&times, shown))
            .or_else(|| timeline(&self.decoded()?, MAX_CLIP_FRAMES))
    }

    fn whole(&self, count: Arc<OnceLock<usize>>) -> Option<(Option<Frames>, String)> {
        let mut command = self.command(None, MAX_FRAMES + 1);
        command.args([
            "-f",
            "tee",
            "[f=framecrc:flush_packets=1]pipe:2|[f=rawvideo]pipe:1",
        ]);
        let (send, size) = channel();
        let (frames, info) = process::run(
            command,
            move |output| read_frames(output, size, &count),
            |info| read_info(info, send),
        )?;
        Some((frames, String::from_utf8(info).ok()?))
    }

    fn packets(&self) -> Option<String> {
        let mut command = self.source(None, MAX_CLIP_FRAMES + 1);
        command.args(["-c:v", "copy"]);
        listed(command)
    }

    fn decoded(&self) -> Option<String> {
        listed(self.command(None, MAX_CLIP_FRAMES + 1))
    }

    fn streamed(self, timeline: Timeline) -> Option<Media> {
        let Timeline {
            size,
            first,
            starts,
            duration,
        } = timeline;
        (duration <= MAX_DURATION).then(|| Media {
            size,
            starts,
            duration,
            source: Source::Clip(Clip {
                input: self,
                first,
                player: Arc::default(),
            }),
        })
    }
}

fn listed(mut command: FfmpegCommand) -> Option<String> {
    command.args(["-f", "framecrc", "pipe:1"]);
    let (info, _) = process::run(
        command,
        |output| read_bounded(output, MAX_TIMELINE),
        |info| read_bounded(info, MAX_INFO),
    )?;
    String::from_utf8(info?).ok()
}

pub(super) fn decode(data: &[u8], demuxer: &'static str, decoder: &'static str) -> Option<Media> {
    Input::new(data, demuxer, decoder)?.open()
}

struct Player {
    frames: process::Frames,
    next: usize,
    pixels: Vec<u8>,
    used: Instant,
}

type Seat = Mutex<Option<Player>>;

static SEATS: LazyLock<Mutex<Vec<Weak<Seat>>>> = LazyLock::new(Default::default);

pub(super) struct Clip {
    input: Input,
    first: i64,
    player: Arc<Seat>,
}

impl Clip {
    pub(super) fn render(&self, index: usize, starts: &[u64], out: &mut [u8]) -> Option<()> {
        self.show(index, starts, out.len(), |pixels| {
            out.copy_from_slice(pixels);
        })
    }

    pub(super) fn take(&self, index: usize, starts: &[u64], bytes: usize) -> Option<Vec<u8>> {
        self.show(index, starts, bytes, std::mem::take)
    }

    fn show<T>(
        &self,
        index: usize,
        starts: &[u64],
        bytes: usize,
        hand: impl FnOnce(&mut Vec<u8>) -> T,
    ) -> Option<T> {
        let mut seat = self.player.lock().ok()?;
        let near = seat.as_ref().is_some_and(|player| {
            let first = player.next + usize::from(player.pixels.is_empty());
            (first..=player.next + MAX_SKIP).contains(&(index + 1))
        });
        let mut player = match seat.take() {
            Some(player) if near => player,
            _ => self.start(index, starts, bytes)?,
        };
        while player.next <= index {
            player.pixels = player.frames.next()?;
            player.next += 1;
            if player.next > index && self.input.decoder != "h264" {
                premultiply(&mut player.pixels);
            }
        }
        let shown = hand(&mut player.pixels);
        player.used = Instant::now();
        *seat = Some(player);
        Some(shown)
    }

    fn start(&self, index: usize, starts: &[u64], bytes: usize) -> Option<Player> {
        let mut seats = SEATS.lock().ok()?;
        seats.retain(|seat| {
            let Some(seat) = seat.upgrade() else {
                return false;
            };
            if Arc::ptr_eq(&seat, &self.player) {
                return false;
            }
            let Ok(mut player) = seat.try_lock() else {
                return true;
            };
            player.take_if(|player| player.used.elapsed() > IDLE);
            player.is_some()
        });
        seats.push(Arc::downgrade(&self.player));
        drop(seats);
        let shown = index
            .checked_sub(1)
            .map(|before| starts[before].midpoint(starts[index]));
        let earlier = shown
            .filter(|_| self.input.is_fragmented)
            .map(|_| starts[index.saturating_sub(MAX_REORDERED)]);
        let from = earlier.or(shown).map(|from| self.first + from as i64);
        let mut command = self.input.command(from, starts.len() - index);
        if let Some((from, shown)) = earlier.zip(shown) {
            command.args(["-ss", &format!("{}us", shown - from)]);
        }
        command.args(["-f", "rawvideo", "pipe:1"]);
        Some(Player {
            frames: process::Frames::start(command, bytes)?,
            next: index,
            pixels: Vec::new(),
            used: Instant::now(),
        })
    }
}

struct Timeline {
    size: Size,
    first: i64,
    starts: Vec<u64>,
    duration: u64,
}

impl Timeline {
    fn new(size: Size, times: &[(i64, u64)]) -> Option<Self> {
        let &(first, _) = times.first()?;
        let mut starts = Vec::with_capacity(times.len());
        for (time, _) in times {
            let start = u64::try_from(time.checked_sub(first)?).ok()?;
            if starts.last().is_some_and(|&previous| start <= previous) {
                return None;
            }
            starts.push(start);
        }
        let (&last, &(_, mut delay)) = (starts.last()?, times.last()?);
        if delay <= 1 {
            delay = starts
                .iter()
                .rev()
                .nth(1)
                .map_or(SECOND / 30, |&prev| last - prev);
        }
        Some(Self {
            size,
            first,
            starts,
            duration: last.checked_add(delay)?,
        })
    }
}

fn read_info(info: ChildStderr, size: Sender<Size>) -> Option<Vec<u8>> {
    let mut info = BufReader::new(info);
    let mut header = Vec::new();
    loop {
        let start = header.len();
        let mut line = info.by_ref().take((MAX_INFO - start) as u64);
        if line.read_until(b'\n', &mut header).ok()? == 0 {
            break;
        }
        if let Some(found) = dimensions(std::str::from_utf8(&header[start..]).ok()?) {
            size.send(found).ok()?;
            break;
        }
    }
    drop(size);
    read_bounded(header.as_slice().chain(info), MAX_INFO)
}

fn read_frames(
    mut output: ChildStdout,
    size: Receiver<Size>,
    count: &OnceLock<usize>,
) -> Option<Frames> {
    let mut frames = Frames::new(size.recv().ok()?);
    let mut frame = Vec::new();
    for shown in 0.. {
        frame.clear();
        let mut input = output.by_ref().take(frames.size.bytes as u64);
        let read = input.read_to_end(&mut frame).ok()?;
        if count.get().is_some_and(|&count| !frames.fits(count)) {
            if read == 0 || shown >= MIN_SHOWN {
                return None;
            }
            continue;
        }
        if read == 0 {
            return Some(frames);
        }
        frame = frames.push(frame)?;
    }
    None
}

fn dimensions(info: &str) -> Option<Size> {
    let dimensions = info
        .lines()
        .find_map(|line| line.strip_prefix("#dimensions 0: "))?;
    let (w, h) = dimensions.split_once('x')?;
    Size::new(w.parse().ok()?, h.parse().ok()?)
}

fn from_streams(info: &str, frames: Frames) -> Option<Media> {
    let timeline = timeline(info, MAX_FRAMES)?;
    Media::animation(timeline.starts, timeline.duration, frames)
}

fn timeline(info: &str, limit: usize) -> Option<Timeline> {
    let size = dimensions(info)?;
    if !info.lines().any(|line| line == "#tb 0: 1/1000000") {
        return None;
    }
    let mut times = Vec::new();
    for line in info.lines().filter(|s| !s.starts_with('#')) {
        let mut fields = line.split(',').map(str::trim);
        if fields.next()? != "0" || times.len() >= limit {
            return None;
        }
        let start = fields.nth(1)?.parse().ok()?;
        let delay = fields.next()?.parse().ok()?;
        if fields.next()?.parse::<usize>().ok()? != size.bytes {
            return None;
        }
        times.push((start, delay));
    }
    Timeline::new(size, &times)
}

fn packet_times(info: &str) -> Option<Vec<(i64, u64)>> {
    let (seconds, ticks) = info
        .lines()
        .find_map(|line| line.strip_prefix("#tb 0: "))?
        .split_once('/')?;
    let (seconds, ticks): (u32, u32) = (seconds.parse().ok()?, ticks.parse().ok()?);
    let scale = i128::from(seconds) * i128::from(SECOND);
    let ticks = i128::from(ticks);
    let micros = |time: i64| {
        let scaled = i128::from(time) * scale;
        let half = ticks / 2 * scaled.signum();
        i64::try_from((scaled + half).checked_div(ticks)?).ok()
    };
    let mut times = Vec::new();
    for line in info.lines().filter(|s| !s.starts_with('#')) {
        let fields: Vec<_> = line.split(',').map(str::trim).collect();
        let flags = fields.iter().find_map(|field| field.strip_prefix("F=0x"));
        if fields[0] != "0" || times.len() >= MAX_CLIP_FRAMES {
            return None;
        }
        if u32::from_str_radix(flags.unwrap_or("0"), 16).ok()? & DISCARDED != 0 {
            continue;
        }
        let start = micros(fields.get(2)?.parse().ok()?)?;
        let delay = u64::try_from(micros(fields.get(3)?.parse().ok()?)?).ok()?;
        times.push((start, delay));
    }
    times.sort_unstable();
    Some(times)
}

fn packet_timeline(times: &[(i64, u64)], shown: &Timeline) -> Option<Timeline> {
    let timeline = Timeline::new(shown.size, times)?;
    (timeline.first == shown.first && timeline.starts.starts_with(&shown.starts))
        .then_some(timeline)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::MAX_OUTPUT;

    fn black(count: usize) -> Frames {
        let mut frames = Frames::new(Size::new(1, 1).unwrap());
        for _ in 0..count {
            frames.push(vec![0; 4]).unwrap();
        }
        frames
    }

    #[test]
    fn variable_pts_and_malformed_output() {
        let header = "#dimensions 0: 1x1\n#tb 0: 1/1000000\n";
        let valid = format!("{header}0,0,90,10,4,0\n0,0,100,35,4,0\n0,0,135,25,4,0");
        let media = from_streams(&valid, black(3)).unwrap();
        assert_eq!(media.starts, [0, 10, 45]);
        assert_eq!(media.duration, 70);
        assert!(from_streams(&valid, black(2)).is_none());
        for bad in [
            "",
            "0,0,0,10,4,0\n0,0,-1,10,4,0",
            "0,0,0,10,7,0",
            "0,0,-1,10,4,0\n0,0,9223372036854775807,10,4,0",
            "0,0,0,10,4,0\n0,0,5,18446744073709551615,4,0",
        ] {
            assert!(from_streams(&format!("{header}{bad}"), black(2)).is_none());
        }
    }

    #[test]
    #[cfg(unix)]
    fn a_partial_last_frame_is_refused() {
        for (bytes, count) in [("12345678", Some(2)), ("1234567", None)] {
            let mut child = std::process::Command::new("printf")
                .arg(bytes)
                .stdout(std::process::Stdio::piped())
                .spawn()
                .unwrap();
            let (send, size) = channel();
            send.send(Size::new(1, 1).unwrap()).unwrap();
            let frames = read_frames(child.stdout.take().unwrap(), size, &OnceLock::new());
            assert_eq!(frames.map(|frames| frames.len()), count);
            child.wait().unwrap();
        }
    }

    fn decoded_timeline(input: &Input) -> Option<Timeline> {
        timeline(&input.decoded()?, MAX_CLIP_FRAMES)
    }

    fn streamed(input: Input) -> Option<Media> {
        let timeline = decoded_timeline(&input)?;
        input.streamed(timeline)
    }

    #[test]
    #[cfg(unix)]
    fn a_clip_known_to_be_long_is_not_kept() {
        for (packets, count) in [(5, Some(5)), (MAX_FRAMES, Some(5)), (MAX_FRAMES + 1, None)] {
            let mut child = std::process::Command::new("printf")
                .arg("12345678901234567890")
                .stdout(std::process::Stdio::piped())
                .spawn()
                .unwrap();
            let (send, size) = channel();
            send.send(Size::new(1, 1).unwrap()).unwrap();
            let known = OnceLock::from(packets);
            let frames = read_frames(child.stdout.take().unwrap(), size, &known);
            assert_eq!(frames.map(|frames| frames.len()), count);
            child.wait().unwrap();
        }
    }

    fn trimmed(ticks: u32) -> Vec<u8> {
        let mut data = include_bytes!("../fixtures/long.mp4").to_vec();
        let edit = data.windows(4).position(|name| name == b"elst").unwrap() + 16;
        let start = u32::from_be_bytes(data[edit..edit + 4].try_into().unwrap()) + ticks;
        data[edit..edit + 4].copy_from_slice(&start.to_be_bytes());
        data
    }

    #[test]
    fn packets_give_the_times_of_the_decoded_frames() {
        let long = include_bytes!("../fixtures/long.mp4").to_vec();
        let (cut, uneven) = (trimmed(512 * 7), trimmed(512 * 130 + 100));
        let short = include_bytes!("../fixtures/sample.mp4").to_vec();
        let webm = include_bytes!("../fixtures/sample.webm").to_vec();
        for (data, demuxer, decoder, count) in [
            (long, "mov", "h264", 660),
            (cut, "mov", "h264", 653),
            (uneven, "mov", "h264", 529),
            (short, "mov", "h264", 5),
            (webm, "matroska", "libvpx-vp9", 5),
        ] {
            let input = Input::new(&data, demuxer, decoder).unwrap();
            let decoded = decoded_timeline(&input).unwrap();
            let packets = input
                .packets()
                .and_then(|info| packet_timeline(&packet_times(&info)?, &decoded))
                .unwrap();
            assert_eq!(packets.starts.len(), count);
            assert_eq!(packets.starts, decoded.starts);
            assert_eq!(packets.first, decoded.first);
            assert_eq!(packets.duration, decoded.duration);
        }
    }

    #[test]
    fn packets_are_sorted_rounded_and_checked_against_the_shown_frames() {
        let shown = |first, starts: &[u64]| Timeline {
            size: Size::new(1, 1).unwrap(),
            first,
            starts: starts.to_vec(),
            duration: 0,
        };
        let packets = "#tb 0: 1/90000\n#dimensions 0: 9x9\n0,-2,-3,1,70,0,F=0x5\n0,-1,0,1,9,0\n0,0,4,1,9,0,F=0x0\n0,1,1,2,9,0,F=0x0";
        let read = |shown| packet_timeline(&packet_times(packets)?, &shown);
        let timeline = read(shown(0, &[0, 11])).unwrap();
        assert_eq!(timeline.starts, [0, 11, 44]);
        assert_eq!((timeline.first, timeline.duration), (0, 55));
        assert_eq!(timeline.size.bytes, 4);
        assert!(read(shown(0, &[0, 12])).is_none());
        assert!(read(shown(0, &[0, 11, 44, 55])).is_none());
        assert!(read(shown(11, &[0, 11])).is_none());
        for (from, to) in [
            ("1/90000", "1/0"),
            ("0,1,1,", "0,1,4,"),
            ("0,1,1,", "0,1,NOPTS,"),
            ("0,1,1,", "1,1,1,"),
            ("0,1,1,2,", "0,1,1,-2,"),
            ("F=0x0\n", "F=0xyz\n"),
        ] {
            assert!(packets.contains(from));
            let times = packet_times(&packets.replacen(from, to, 1));
            assert!(
                times
                    .and_then(|times| packet_timeline(&times, &shown(0, &[0])))
                    .is_none()
            );
        }
    }

    #[test]
    fn a_long_clip_with_a_cut_start_opens_and_plays_from_the_cut() {
        let (whole, cut) = (include_bytes!("../fixtures/long.mp4"), trimmed(512 * 7));
        let (whole, cut) = (Media::open(whole).unwrap(), Media::open(&cut).unwrap());
        assert!(matches!(cut.source, Source::Clip(_)));
        assert_eq!(cut.starts.len(), 653);
        let (mut expected, mut out) = (vec![0; whole.size.bytes], vec![0; cut.size.bytes]);
        for index in [0, 1, 300, 652, 5] {
            whole
                .render(
                    whole.starts[index + 7] as f64 / SECOND as f64,
                    &mut expected,
                )
                .unwrap();
            cut.render(cut.starts[index] as f64 / SECOND as f64, &mut out)
                .unwrap();
            assert!(out == expected, "{index}");
        }
    }

    #[test]
    fn only_packets_that_miss_the_shown_frames_are_decoded_again() {
        let data = include_bytes!("../fixtures/long.mp4");
        let input = Input::new(data, "mov", "h264").unwrap();
        let decoded = decoded_timeline(&input).unwrap();
        let shown = || {
            let times: Vec<_> = decoded.starts[..16]
                .iter()
                .map(|&at| (at as i64, 1))
                .collect();
            Timeline::new(decoded.size, &times).unwrap()
        };
        let mut times = packet_times(&input.packets().unwrap()).unwrap();
        times.pop();
        let trusted = input.timeline(Some(times.clone()), &shown()).unwrap();
        assert_eq!(trusted.starts, decoded.starts[..659]);
        times.remove(3);
        for packets in [Some(times), None] {
            let checked = input.timeline(packets, &shown()).unwrap();
            assert_eq!(checked.starts, decoded.starts);
            assert_eq!(checked.duration, decoded.duration);
        }
    }

    fn assert_streams_like_whole(
        name: &str,
        demuxer: &'static str,
        decoder: &'static str,
        order: &[usize],
    ) {
        let data = std::fs::read(format!("fixtures/{name}")).unwrap();
        let input = Input::new(&data, demuxer, decoder).unwrap();
        let mut command = input.command(None, MAX_CLIP_FRAMES);
        command.args(["-f", "rawvideo", "pipe:1"]);
        let mut whole = process::run(
            command,
            |output| read_bounded(output, MAX_OUTPUT),
            |info| read_bounded(info, MAX_INFO),
        )
        .unwrap()
        .0
        .unwrap();
        premultiply(&mut whole);
        let clip = streamed(input).unwrap();
        let bytes = clip.size.bytes;
        assert_eq!(whole.len(), bytes * clip.starts.len());
        let mut out = vec![0; bytes];
        for index in (0..clip.starts.len()).chain(order.iter().copied()) {
            clip.render(clip.starts[index] as f64 / SECOND as f64, &mut out)
                .unwrap_or_else(|| panic!("{name} {index}"));
            assert!(
                out == whole[index * bytes..(index + 1) * bytes],
                "{name} {index}"
            );
        }
    }

    #[test]
    fn a_clip_plays_the_same_frames_in_any_order() {
        assert_streams_like_whole(
            "long.mp4",
            "mov",
            "h264",
            &[0, 0, 1, 59, 400, 399, 120, 119, 658, 659, 2],
        );
        assert_streams_like_whole("sample.mp4", "mov", "h264", &[3, 1, 4, 0]);
        assert_streams_like_whole("sample.webm", "matroska", "libvpx-vp9", &[3, 1, 4, 0]);
    }

    #[test]
    fn a_taken_frame_is_the_rendered_one_and_can_be_shown_again() {
        let open = || Media::open(include_bytes!("../fixtures/long.mp4")).unwrap();
        let (taken, rendered) = (open(), open());
        let mut out = vec![0; rendered.size.bytes];
        for index in [0, 1, 2, 2, 40, 41, 300, 299, 659, 659, 0] {
            let seconds = rendered.starts[index] as f64 / SECOND as f64;
            rendered.render(seconds, &mut out).unwrap();
            let pixels = taken.take(seconds).unwrap();
            assert!(pixels == out, "{index}");
            assert_eq!(pixels.capacity(), out.len());
            let Source::Clip(clip) = &taken.source else {
                unreachable!()
            };
            assert!(
                clip.player
                    .lock()
                    .unwrap()
                    .as_ref()
                    .unwrap()
                    .pixels
                    .is_empty()
            );
            if index % 2 == 0 {
                taken.render(seconds, &mut out).unwrap();
                assert!(pixels == out, "{index}");
            }
        }
        assert!(taken.take(f64::NAN).is_none());
    }

    #[test]
    fn a_fragmented_clip_starts_before_a_key_frame_at_the_asked_frame() {
        let mut command = process::command();
        command
            .args(["-i", "fixtures/long.mp4", "-c", "copy"])
            .args(["-movflags", "frag_keyframe+empty_moov", "-f", "mp4", "pipe:1"]);
        let (data, _) = process::run(
            command,
            |output| read_bounded(output, MAX_OUTPUT),
            |info| read_bounded(info, MAX_INFO),
        )
        .unwrap();
        let whole = Media::open(include_bytes!("../fixtures/long.mp4")).unwrap();
        let fragmented = Media::open(&data.unwrap()).unwrap();
        assert_eq!(fragmented.starts, whole.starts);
        assert_eq!(
            [&whole, &fragmented].map(|media| matches!(&media.source, Source::Clip(clip) if clip.input.is_fragmented)),
            [false, true]
        );
        let (mut expected, mut out) = (vec![0; whole.size.bytes], vec![0; whole.size.bytes]);
        for index in [359, 119, 239, 118, 480, 121, 658] {
            let seconds = whole.starts[index] as f64 / SECOND as f64;
            whole.render(seconds, &mut expected).unwrap();
            fragmented.render(seconds, &mut out).unwrap();
            assert!(out == expected, "{index}");
        }
    }

    #[test]
    fn fragments_are_found_only_as_whole_boxes() {
        let sized = |size: u32, kind: &[u8], body: &[u8]| [&size.to_be_bytes()[..], kind, body].concat();
        let moof = sized(8, b"moof", b"");
        let long = sized(1, b"free", &[&20u64.to_be_bytes()[..], b"moof"].concat());
        assert!(has_fragments(&[sized(12, b"ftyp", b"isom"), moof.clone()].concat()));
        assert!(has_fragments(&[long.clone(), moof.clone()].concat()));
        assert!(!has_fragments(&long));
        assert!(!has_fragments(&sized(16, b"mdat", &moof)));
        for size in [0, 7, u32::MAX] {
            assert!(!has_fragments(&[sized(size, b"free", b""), moof.clone()].concat()));
        }
        assert!(!has_fragments(b""));
    }

    #[test]
    fn a_clip_over_the_frame_limit_opens_with_its_whole_timeline() {
        let media = Media::open(include_bytes!("../fixtures/long.mp4")).unwrap();
        assert!(matches!(media.source, Source::Clip(_)));
        assert_eq!((media.starts.len(), media.duration), (660, 22 * SECOND));
    }

    #[test]
    fn an_idle_clip_gives_up_its_decoder_and_plays_on() {
        let data = include_bytes!("../fixtures/long.mp4");
        let open = || streamed(Input::new(data, "mov", "h264").unwrap()).unwrap();
        let playing = |media: &Media| matches!(&media.source, Source::Clip(clip) if clip.player.lock().unwrap().is_some());
        let (first, second, third) = (open(), open(), open());
        let (mut before, mut after) = (vec![0; first.size.bytes], vec![0; first.size.bytes]);
        first.render(9., &mut before).unwrap();
        second.render(0., &mut after).unwrap();
        assert!(playing(&first) && playing(&second));
        if let Source::Clip(clip) = &first.source {
            clip.player.lock().unwrap().as_mut().unwrap().used -= IDLE * 2;
        }
        third.render(0., &mut after).unwrap();
        assert!(!playing(&first) && playing(&second) && playing(&third));
        first.render(9., &mut after).unwrap();
        assert!(before == after);
    }
}
