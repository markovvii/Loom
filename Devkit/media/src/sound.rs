use super::{MAX_INFO, MAX_INPUT, process, read_bounded};
use std::io::{Read, Write};

pub const SOUND_RATE: u32 = 48_000;
const MAX_FRAMES: usize = SOUND_RATE as usize * 180;
const FULL_LEVEL_MONO: &str = "volume='if(eq(nb_channels,1),sqrt(2),1)'";

pub fn decode_sound(data: &[u8]) -> Option<Vec<f32>> {
    if data.is_empty() || data.len() > MAX_INPUT {
        return None;
    }
    if data.starts_with(b"RIFF")
        && let Some(samples) = Wave::parse(data).and_then(|wave| wave.samples())
    {
        return Some(samples);
    }
    let (demuxer, decoders) = format(data)?;
    let mut input = tempfile::NamedTempFile::new().ok()?;
    input.write_all(data).ok()?;
    let mut command = process::command();
    command
        .args(["-codec_whitelist", decoders, "-threads", "1", "-vn"])
        .args(["-f", demuxer])
        .arg("-i")
        .arg(input.path())
        .args(["-map", "0:a:0", "-map_metadata", "-1"])
        .args(["-af", FULL_LEVEL_MONO])
        .args(["-ac", "2", "-ar", &SOUND_RATE.to_string()])
        .args(["-c:a", "pcm_f32le", "-f", "f32le", "pipe:1"]);
    let (samples, _) = process::run(
        command,
        |output| read_samples(output, MAX_FRAMES),
        |info| read_bounded(info, MAX_INFO),
    )?;
    samples
}

fn read_samples(mut output: impl Read, max_frames: usize) -> Option<Vec<f32>> {
    let mut samples = Vec::new();
    let mut block = Vec::new();
    loop {
        let remaining = (max_frames * 2 - samples.len()) * 4;
        let mut part = output.by_ref().take((remaining + 1).min(64 << 10) as u64);
        block.clear();
        let bytes = part.read_to_end(&mut block).ok()?;
        if bytes == 0 {
            break;
        }
        if bytes > remaining || !bytes.is_multiple_of(8) {
            return None;
        }
        let (words, _) = block.as_chunks::<4>();
        samples.extend(words.iter().map(|&word| finite(f32::from_le_bytes(word))));
    }
    samples.shrink_to_fit();
    (!samples.is_empty()).then_some(samples)
}

fn finite(sample: f32) -> f32 {
    if sample.is_finite() { sample } else { 0. }
}

fn format(data: &[u8]) -> Option<(&'static str, &'static str)> {
    let mp3 = data.starts_with(b"ID3") || matches!(data, [0xff, second, ..] if second & 0xe6 == 0xe2);
    Some(match data {
        _ if data.starts_with(b"OggS") => ("ogg", "vorbis,opus,flac"),
        _ if data.starts_with(b"RIFF") && data.get(8..12) == Some(b"WAVE") => ("wav", "pcm_u8,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_f64le,pcm_alaw,pcm_mulaw,adpcm_ms,adpcm_ima_wav,mp3float"),
        _ if data.starts_with(b"fLaC") => ("flac", "flac"),
        _ if data.starts_with(b"caff") => ("caf", "pcm_s8,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_f64le,pcm_f64be,pcm_alaw,pcm_mulaw,adpcm_ima_qt,aac,alac,opus"),
        _ if data.starts_with(b"FORM") && matches!(data.get(8..12), Some(b"AIFF" | b"AIFC")) => ("aiff", "pcm_s8,pcm_u8,pcm_s16be,pcm_s16le,pcm_s24be,pcm_s32be,pcm_f32be,pcm_f64be,pcm_alaw,pcm_mulaw,adpcm_ima_qt"),
        _ if data.get(4..8) == Some(b"ftyp") => ("mov", "aac,alac,mp3float"),
        [0xff, second, ..] if second & 0xf6 == 0xf0 => ("aac", "aac"),
        _ if mp3 => ("mp3", "mp3float"),
        _ => return None,
    })
}

struct Wave<'a> {
    float: bool,
    channels: usize,
    rate: u32,
    width: usize,
    data: &'a [u8],
}

impl<'a> Wave<'a> {
    fn parse(data: &'a [u8]) -> Option<Self> {
        if data.get(8..12)? != b"WAVE" {
            return None;
        }
        let mut rest = data.get(12..)?;
        let mut format = None;
        loop {
            let size = u32::from_le_bytes(rest.get(4..8)?.try_into().ok()?) as usize;
            let body = &rest[8..];
            match &rest[..4] {
                b"fmt " => format = Some(body.get(..size)?),
                b"data" => return Self::new(format?, &body[..size.min(body.len())]),
                _ => {}
            }
            rest = body.get(size.checked_add(size & 1)?..)?;
        }
    }

    fn new(format: &[u8], data: &'a [u8]) -> Option<Self> {
        let half = |at: usize| Some(u16::from_le_bytes(format.get(at..at + 2)?.try_into().ok()?));
        let (bits, channels) = (half(14)?, usize::from(half(2)?));
        let kind = if half(0)? == 0xfffe { half(24)? } else { half(0)? };
        let float = match (kind, bits) {
            (1, 8 | 16 | 24 | 32) => false,
            (3, 32) => true,
            _ => return None,
        };
        let rate = u32::from_le_bytes(format.get(4..8)?.try_into().ok()?);
        let width = usize::from(bits / 8);
        (matches!(channels, 1 | 2) && (4_000..=384_000).contains(&rate) && usize::from(half(12)?) == width * channels)
            .then_some(Self { float, channels, rate, width, data })
    }

    fn sample(&self, frame: usize, channel: usize) -> f32 {
        let at = (frame * self.channels + channel) * self.width;
        match self.data[at..at + self.width] {
            [a] => (f32::from(a) - 128.) / 128.,
            [a, b] => f32::from(i16::from_le_bytes([a, b])) / 32_768.,
            [a, b, c] => i32::from_le_bytes([0, a, b, c]) as f32 / 2_147_483_648.,
            [a, b, c, d] if self.float => finite(f32::from_le_bytes([a, b, c, d])),
            [a, b, c, d] => i32::from_le_bytes([a, b, c, d]) as f32 / 2_147_483_648.,
            _ => 0.,
        }
    }

    fn samples(&self) -> Option<Vec<f32>> {
        let frames = self.data.len() / (self.width * self.channels);
        let count = (frames as u64 * u64::from(SOUND_RATE)).div_ceil(u64::from(self.rate)) as usize;
        if frames == 0 || count > MAX_FRAMES {
            return None;
        }
        let step = f64::from(self.rate) / f64::from(SOUND_RATE);
        let mut samples = Vec::with_capacity(count * 2);
        for index in 0..count {
            let place = index as f64 * step;
            let from = (place as usize).min(frames - 1);
            let (to, part) = ((from + 1).min(frames - 1), place.fract() as f32);
            for side in 0..2 {
                let channel = side.min(self.channels - 1);
                let start = self.sample(from, channel);
                samples.push(start + (self.sample(to, channel) - start) * part);
            }
        }
        Some(samples)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stereo_frames_survive_short_reads_and_keep_channel_order() {
        let frame = [0.25f32, -0.5].map(f32::to_le_bytes);
        let mut bytes = frame.as_flattened().repeat(8193);
        bytes.extend(f32::NAN.to_le_bytes());
        bytes.extend(f32::INFINITY.to_le_bytes());
        let mut expected = [0.25, -0.5].repeat(8193);
        expected.extend([0., 0.]);
        for split in [1, 4, 7, 65535, 65537] {
            let input = bytes[..split].chain(&bytes[split..]);
            assert_eq!(read_samples(input, 8194).unwrap(), expected);
        }
    }

    #[test]
    fn only_complete_stereo_frames_up_to_the_limit_are_accepted() {
        for length in 0..=24 {
            let bytes = &[0u8; 24][..length];
            assert_eq!(
                read_samples(bytes, 2).is_some(),
                matches!(length, 8 | 16),
                "{length}"
            );
        }
    }

    fn wave(kind: u16, channels: u16, rate: u32, bits: u16, data: &[u8]) -> Vec<u8> {
        let block = channels * bits / 8;
        let mut wave = b"RIFF\0\0\0\0WAVELIST\x03\0\0\0abc\0fmt \x10\0\0\0".to_vec();
        wave.extend(kind.to_le_bytes());
        wave.extend(channels.to_le_bytes());
        wave.extend(rate.to_le_bytes());
        wave.extend((rate * u32::from(block)).to_le_bytes());
        wave.extend(block.to_le_bytes());
        wave.extend(bits.to_le_bytes());
        wave.extend(b"data");
        wave.extend((data.len() as u32).to_le_bytes());
        wave.extend(data);
        wave
    }

    fn read(kind: u16, channels: u16, rate: u32, bits: u16, data: &[u8]) -> Option<Vec<f32>> {
        Wave::parse(&wave(kind, channels, rate, bits, data))?.samples()
    }

    #[test]
    fn every_plain_width_reads_as_the_same_level() {
        let half = 0.5f32.to_le_bytes();
        for (kind, bits, data) in [(1, 8, &[192][..]), (1, 16, &[0, 64]), (1, 24, &[0, 0, 64]), (1, 32, &[0, 0, 0, 64]), (3, 32, &half)] {
            assert_eq!(read(kind, 1, 48_000, bits, data), Some(vec![0.5, 0.5]), "{bits}");
        }
    }

    #[test]
    fn sides_stay_apart_and_other_rates_are_stretched() {
        assert_eq!(read(1, 2, 48_000, 8, &[0, 192]), Some(vec![-1., 0.5]));
        assert_eq!(read(1, 1, 24_000, 8, &[128, 192]), Some(vec![0., 0., 0.25, 0.25, 0.5, 0.5, 0.5, 0.5]));
        assert_eq!(read(1, 1, 96_000, 8, &[128, 0, 192, 0]), Some(vec![0., 0., 0.5, 0.5]));
    }

    #[test]
    fn broken_waves_are_refused() {
        let whole = wave(1, 1, 48_000, 16, &[0, 64]);
        for length in 0..whole.len() - 2 {
            assert!(Wave::parse(&whole[..length]).and_then(|wave| wave.samples()).is_none(), "{length}");
        }
        for (kind, channels, rate, bits) in [(2, 1, 48_000, 16), (1, 0, 48_000, 16), (1, 3, 48_000, 16), (1, 1, 0, 16), (1, 1, 48_000, 12), (3, 1, 48_000, 16)] {
            assert!(read(kind, channels, rate, bits, &[0; 24]).is_none());
        }
        assert!(read(1, 1, 4_000, 8, &vec![0; 4_000 * 181]).is_none());
    }

    #[test]
    fn unknown_and_empty_data_is_no_sound() {
        for data in [&b""[..], b"not a sound", b"\x89PNG\r\n\x1a\n", b"OggS", b"RIFF\0\0\0\0WAVE"] {
            assert!(decode_sound(data).is_none());
        }
    }
}
