#![forbid(unsafe_code)]

use crate::{DONE, LoomBridgeAnswer, REFUSED_ANSWER, bytes, find, keep};
use loom_spelling::{Checker, Dictionary, QuoteMarks, Script, Word};
use std::{collections::HashMap, ffi::c_char};

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct LoomSpellingRange {
    pub(crate) start: usize,
    pub(crate) end: usize,
    pub(crate) ok: bool,
}

impl LoomSpellingRange {
    pub(crate) const REFUSED: Self = Self {
        start: 0,
        end: 0,
        ok: false,
    };
}

pub(crate) fn words(text: Option<&[u16]>) -> LoomBridgeAnswer {
    bytes(|| {
        let text = text.filter(|text| u32::try_from(text.len()).is_ok())?;
        let places = loom_spelling::words(text, 0..text.len())
            .into_iter()
            .map(|word| word.range);
        let ends = places.flat_map(|place| [place.start, place.end]);
        Some(ends.flat_map(|end| (end as u32).to_le_bytes()).collect())
    })
}

pub(crate) fn open(affixes: Option<&[u8]>, words: Option<&[u8]>) -> LoomBridgeAnswer {
    keep(Dictionary::word_count, || {
        Dictionary::read(affixes?, words?)
    })
}

pub(crate) fn flags(dictionary: u64, _: &[u8], output: &mut [u8]) -> bool {
    let (Some(dictionary), [dots]) = (find::<Dictionary>(dictionary), output) else {
        return false;
    };
    *dots = u8::from(dictionary.uses_middle_dot());
    true
}

pub(crate) fn accepts_one(dictionary: u64, word: Option<&[c_char]>) -> bool {
    let Some((dictionary, word)) = find::<Dictionary>(dictionary).zip(word) else {
        return true;
    };
    if word.len() <= 64 {
        let mut bytes = [0u8; 64];
        for (dst, &src) in bytes.iter_mut().zip(word) {
            *dst = src as u8;
        }
        return std::str::from_utf8(&bytes[..word.len()])
            .is_ok_and(|text| dictionary.accepts(text));
    }
    let bytes: Vec<u8> = word.iter().map(|&byte| byte as u8).collect();
    std::str::from_utf8(&bytes).is_ok_and(|text| dictionary.accepts(text))
}

pub(crate) fn accepts(dictionaries: &[u64], words: &[u16], output: &mut [u8]) -> bool {
    let Some(words) = unpack(words) else {
        return false;
    };
    if words.len() != output.len() {
        return false;
    }
    let Some(kept) = dictionaries
        .iter()
        .map(|&id| find::<Dictionary>(id))
        .collect::<Option<Vec<_>>>()
    else {
        return false;
    };
    let mut checkers: Vec<_> = kept.iter().map(|dictionary| dictionary.checker()).collect();
    for (word, slot) in words.into_iter().zip(output) {
        *slot = u8::from(checkers.iter_mut().any(|checker| checker.accepts(word)));
    }
    true
}

pub(crate) fn misspellings(
    dictionaries: Option<&[u64]>,
    scripts: Option<&[u8]>,
    text: Option<&[u16]>,
) -> LoomBridgeAnswer {
    bytes_or_empty(|| {
        let dictionaries = dictionaries?;
        let scripts = scripts?;
        let text = text.filter(|text| u32::try_from(text.len()).is_ok())?;
        if dictionaries.len() != scripts.len() {
            return None;
        }
        let kept: Vec<_> = dictionaries
            .iter()
            .zip(scripts)
            .map(|(&id, &code)| Some((script_from_code(code)?, find::<Dictionary>(id)?)))
            .collect::<Option<_>>()?;
        let mut by_script: [Vec<Checker<'_>>; 17] = std::array::from_fn(|_| Vec::new());
        for (script, dictionary) in &kept {
            by_script[usize::from(script_code(*script))].push(dictionary.checker());
        }
        let found = loom_spelling::words(text, 0..text.len());
        let mut seen = Vec::new();
        let mut seen_mask = 0u32;
        let mut known: HashMap<&[u16], bool> = HashMap::with_capacity(found.len().min(2048));
        let mut ranges = Vec::new();
        for word in &found {
            let dotted = || {
                kept.iter().any(|(script, dictionary)| {
                    *script == word.script && dictionary.uses_middle_dot()
                })
            };
            word.misspellings(&mut ranges, dotted, |piece| {
                let code = script_code(piece.script);
                if seen_mask & (1 << code) == 0 {
                    seen_mask |= 1 << code;
                    seen.push(code);
                }
                let checkers = &mut by_script[usize::from(code)];
                checkers.is_empty() || accepts_cached(&piece.letters, checkers, &mut known)
            });
        }
        let mut out = Vec::with_capacity(1 + seen.len() + ranges.len() * 8);
        out.push(seen.len() as u8);
        out.extend_from_slice(&seen);
        for range in ranges {
            out.extend_from_slice(&(range.start as u32).to_le_bytes());
            out.extend_from_slice(&(range.end as u32).to_le_bytes());
        }
        Some(out)
    })
}

pub(crate) fn suggestions(dictionary: u64, word: Option<&[u16]>, limit: usize) -> LoomBridgeAnswer {
    bytes_or_empty(|| {
        let (dictionary, word) = (find::<Dictionary>(dictionary)?, word?);
        let found = dictionary.suggestions_utf16(word, limit);
        let mut out = Vec::new();
        for item in found {
            push_utf8_u32(&item, &mut out);
        }
        Some(out)
    })
}

pub(crate) fn scan(text: Option<&[u16]>, start: usize, end: usize) -> LoomBridgeAnswer {
    bytes_or_empty(|| {
        let text = text.filter(|text| u32::try_from(text.len()).is_ok())?;
        let found = loom_spelling::words(text, start..end);
        let mut out = Vec::with_capacity(found.len() * 24);
        for word in &found {
            push_word(word, &mut out);
        }
        Some(out)
    })
}

pub(crate) fn surroundings(text: Option<&[u16]>, start: usize, end: usize) -> LoomSpellingRange {
    let Some(text) = text else {
        return LoomSpellingRange::REFUSED;
    };
    let found = loom_spelling::surroundings(text, start..end);
    LoomSpellingRange {
        start: found.start,
        end: found.end,
        ok: true,
    }
}

pub(crate) fn finished(text: Option<&[u16]>) -> LoomBridgeAnswer {
    bytes_or_empty(|| {
        let text = text.filter(|text| u32::try_from(text.len()).is_ok())?;
        let mut out = Vec::new();
        if let Some(found) = loom_spelling::finished(text) {
            out.push(u8::from(found.starts_sentence));
            push_word(&found.word, &mut out);
        }
        Some(out)
    })
}

pub(crate) fn may_change(word: Option<&[u16]>, starts_sentence: bool) -> bool {
    word.is_some_and(|word| loom_spelling::may_change_utf16(word, starts_sentence))
}

pub(crate) fn choice(word: Option<&[u16]>, candidates: Option<&[u16]>) -> LoomBridgeAnswer {
    bytes_or_empty(|| {
        let (word, candidates) = (word?, unpack(candidates?)?);
        let mut out = Vec::new();
        if let Some(chosen) = loom_spelling::choice_utf16(word, &candidates) {
            append_utf8(&chosen, &mut out);
        }
        Some(out)
    })
}

pub(crate) fn substitutions(letters: Option<&[u16]>, shift: usize, quotes: bool, dashes: bool, marks: Option<&[u16]>) -> LoomBridgeAnswer {
    bytes_or_empty(|| {
        let letters = letters.filter(|letters| u32::try_from(letters.len()).is_ok())?;
        let table = quote_marks(marks?)?;
        let marks = |script: Option<Script>| {
            let code = script.map_or(0, |script| u16::from(script_code(script)) + 1);
            table.iter().find(|entry| entry.0 == code).or(table.first()).map_or(PLAIN_MARKS, |entry| entry.1)
        };
        let mut found = if quotes { loom_spelling::quotes(letters, marks) } else { Vec::new() };
        if dashes {
            found.extend(loom_spelling::dashes(letters));
        }
        let mut out = Vec::new();
        for change in found.iter().filter(|change| change.location >= shift) {
            let head = [change.is_dash.into(), change.location as u32, change.length as u32, change.replacement.len() as u32];
            let units = change.replacement.iter().map(|&unit| u32::from(unit));
            out.extend(head.into_iter().chain(units).flat_map(u32::to_le_bytes));
        }
        Some(out)
    })
}

const PLAIN_MARKS: QuoteMarks<'static> = QuoteMarks { open: &[0x201C], close: &[0x201D], inner_open: &[0x2018], inner_close: &[0x2019] };

fn quote_marks(mut data: &[u16]) -> Option<Vec<(u16, QuoteMarks<'_>)>> {
    let mut table = Vec::new();
    while let Some((&code, rest)) = data.split_first() {
        data = rest;
        let mut next = || {
            let (&count, rest) = data.split_first()?;
            let (mark, rest) = rest.split_at_checked(count.into())?;
            data = rest;
            Some(mark)
        };
        table.push((code, QuoteMarks { open: next()?, close: next()?, inner_open: next()?, inner_close: next()? }));
    }
    Some(table)
}

fn bytes_or_empty(work: impl FnOnce() -> Option<Vec<u8>>) -> LoomBridgeAnswer {
    let Some(data) = work() else {
        return REFUSED_ANSWER;
    };
    if data.is_empty() {
        return LoomBridgeAnswer {
            id: 0,
            length: 0,
            state: DONE,
            reason: 0,
        };
    }
    bytes(|| Some(data))
}

fn accepts_cached<'a>(
    word: &'a [u16],
    checkers: &mut [Checker<'_>],
    known: &mut HashMap<&'a [u16], bool>,
) -> bool {
    if let Some(&answer) = known.get(word) {
        return answer;
    }
    let answer = checkers.iter_mut().any(|checker| checker.accepts(word));
    known.insert(word, answer);
    answer
}

fn unpack(mut data: &[u16]) -> Option<Vec<&[u16]>> {
    let mut result = Vec::new();
    while !data.is_empty() {
        if data.len() < 2 {
            return None;
        }
        let len = usize::try_from(u32::from(data[0]) | u32::from(data[1]) << 16).ok()?;
        let rest = &data[2..];
        if len > rest.len() {
            return None;
        }
        result.push(&rest[..len]);
        data = &rest[len..];
    }
    Some(result)
}

fn append_utf8(units: &[u16], out: &mut Vec<u8>) {
    let mut encoded = [0u8; 4];
    for ch in char::decode_utf16(units.iter().copied()) {
        let ch = ch.unwrap_or(char::REPLACEMENT_CHARACTER);
        if ch.is_ascii() {
            out.push(ch as u8);
        } else {
            out.extend_from_slice(ch.encode_utf8(&mut encoded).as_bytes());
        }
    }
}

fn push_utf8_u16(units: &[u16], out: &mut Vec<u8>) {
    let pos = out.len();
    out.extend_from_slice(&[0u8; 2]);
    let start = out.len();
    append_utf8(units, out);
    let len = (out.len() - start) as u16;
    out[pos..pos + 2].copy_from_slice(&len.to_le_bytes());
}

fn push_utf8_u32(units: &[u16], out: &mut Vec<u8>) {
    let pos = out.len();
    out.extend_from_slice(&[0u8; 4]);
    let start = out.len();
    append_utf8(units, out);
    let len = (out.len() - start) as u32;
    out[pos..pos + 4].copy_from_slice(&len.to_le_bytes());
}

fn push_word(word: &Word, out: &mut Vec<u8>) {
    let joined = word.joined();
    push_header(word, word.parts.len(), joined.len(), out);
    for part in &word.parts {
        push_word(part, out);
    }
    for whole in joined {
        push_header(whole, 0, 0, out);
    }
}

fn push_header(word: &Word, parts: usize, joined: usize, out: &mut Vec<u8>) {
    out.extend_from_slice(&(word.range.start as u32).to_le_bytes());
    out.extend_from_slice(&(word.range.end as u32).to_le_bytes());
    out.push(script_code(word.script));
    out.push(parts as u8);
    out.push(joined as u8);
    push_utf8_u16(&word.letters, out);
}

pub(crate) fn script(text: &str, tag: bool) -> u8 {
    let script = if !tag {
        Script::language(text)
    } else if text.is_ascii() {
        Script::from_tag_parts(text.split(['-', '_']))
    } else {
        let mut rest = text;
        Script::from_tag_parts(std::iter::from_fn(|| {
            if rest.is_empty() {
                return None;
            }
            let length = loom_strings::characters(rest)
                .take_while(|c| !matches!(*c, "-" | "_"))
                .map(str::len)
                .sum();
            let (part, tail) = rest.split_at(length);
            rest = tail.get(1..).unwrap_or_default();
            Some(part)
        }))
    };
    script.map_or(u8::MAX, script_code)
}

fn script_code(script: Script) -> u8 {
    match script {
        Script::Latin => 0,
        Script::Greek => 1,
        Script::Cyrillic => 2,
        Script::Armenian => 3,
        Script::Hebrew => 4,
        Script::Arabic => 5,
        Script::Devanagari => 6,
        Script::Bengali => 7,
        Script::Gurmukhi => 8,
        Script::Gujarati => 9,
        Script::Tamil => 10,
        Script::Telugu => 11,
        Script::Kannada => 12,
        Script::Malayalam => 13,
        Script::Sinhala => 14,
        Script::Georgian => 15,
        Script::Hangul => 16,
    }
}

fn script_from_code(code: u8) -> Option<Script> {
    Some(match code {
        0 => Script::Latin,
        1 => Script::Greek,
        2 => Script::Cyrillic,
        3 => Script::Armenian,
        4 => Script::Hebrew,
        5 => Script::Arabic,
        6 => Script::Devanagari,
        7 => Script::Bengali,
        8 => Script::Gurmukhi,
        9 => Script::Gujarati,
        10 => Script::Tamil,
        11 => Script::Telugu,
        12 => Script::Kannada,
        13 => Script::Malayalam,
        14 => Script::Sinhala,
        15 => Script::Georgian,
        16 => Script::Hangul,
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{DONE, REFUSED, free};

    fn units(text: &str) -> Vec<u16> {
        text.encode_utf16().collect()
    }

    fn chars(text: &str) -> Vec<c_char> {
        text.bytes().map(|byte| byte as c_char).collect()
    }

    fn pack(words: &[&str]) -> Vec<u16> {
        let mut out = Vec::new();
        for word in words {
            let u = units(word);
            let len = u.len() as u32;
            out.push(len as u16);
            out.push((len >> 16) as u16);
            out.extend_from_slice(&u);
        }
        out
    }

    fn take_bytes(answer: LoomBridgeAnswer) -> Vec<u8> {
        assert_eq!(answer.state, DONE);
        if answer.id == 0 {
            assert_eq!(answer.length, 0);
            return Vec::new();
        }
        let kept = find::<Vec<u8>>(answer.id).unwrap();
        let data = kept.as_slice().to_vec();
        assert_eq!(data.len(), answer.length);
        assert!(free(answer.id));
        data
    }

    #[test]
    fn dictionary_open_accepts_misspellings_and_suggestions_round_trip() {
        let aff = b"SET UTF-8\nTRY aehlorstw\nSFX S Y 1\nSFX S 0 s .\n";
        let dic = b"3\nhello\nworld/S\nthe\n";
        let opened = open(Some(aff), Some(dic));
        assert_eq!((opened.state, opened.length), (DONE, 3));
        assert_eq!(open(Some(b"SET KLINGON\n"), Some(dic)).state, REFUSED);
        assert_eq!(open(None, Some(dic)).state, REFUSED);

        assert!(accepts_one(opened.id, Some(&chars("hello"))));
        assert!(accepts_one(opened.id, Some(&chars("worlds"))));
        assert!(!accepts_one(opened.id, Some(&chars("wrold"))));
        assert!(accepts_one(opened.id, Some(&[])));
        assert!(accepts_one(999_999, Some(&chars("wrold"))));
        assert!(accepts_one(opened.id, None));

        let batch = pack(&["hello", "worlds", "wrold", ""]);
        let mut out = vec![0u8; 4];
        assert!(accepts(&[opened.id], &batch, &mut out));
        assert_eq!(out, vec![1, 1, 0, 1]);
        assert!(!accepts(&[999_999], &batch, &mut out));
        assert!(!accepts(&[opened.id], &batch, &mut [0u8; 3]));
        assert!(!accepts(&[opened.id], &[5], &mut [0u8; 1]));
        assert!(!accepts(&[opened.id], &[5, 0, 1], &mut [0u8; 1]));

        let text = units("hello wrold world-wrold привет");
        let raw = take_bytes(misspellings(
            Some(&[opened.id]),
            Some(&[script_code(Script::Latin)]),
            Some(&text),
        ));
        assert_eq!(raw[0], 2);
        assert_eq!(
            &raw[1..3],
            &[script_code(Script::Latin), script_code(Script::Cyrillic)]
        );
        let nums: Vec<u32> = raw[3..]
            .chunks_exact(4)
            .map(|c| u32::from_le_bytes([c[0], c[1], c[2], c[3]]))
            .collect();
        assert_eq!(nums, vec![6, 11, 18, 23]);
        assert_eq!(
            misspellings(Some(&[opened.id]), Some(&[99]), Some(&text)).state,
            REFUSED
        );
        assert_eq!(
            misspellings(Some(&[opened.id]), Some(&[]), Some(&text)).state,
            REFUSED
        );

        let sug = take_bytes(suggestions(opened.id, Some(&units("wrold")), 4));
        let len = u32::from_le_bytes([sug[0], sug[1], sug[2], sug[3]]) as usize;
        assert_eq!(std::str::from_utf8(&sug[4..4 + len]).unwrap(), "world");
        assert!(take_bytes(suggestions(opened.id, Some(&[]), 4)).is_empty());
        assert_eq!(
            suggestions(999_999, Some(&units("wrold")), 4).state,
            REFUSED
        );

        assert!(free(opened.id));

        let mut at_limit = vec![b' '; Dictionary::LARGEST_WORD_FILE];
        at_limit[..7].copy_from_slice(b"1\nhello");
        let big = open(Some(aff), Some(&at_limit));
        assert_eq!((big.state, big.length), (DONE, 1));
        assert!(accepts_one(big.id, Some(&chars("hello"))));
        assert!(free(big.id));
        at_limit.push(b' ');
        assert_eq!(open(Some(aff), Some(&at_limit)).state, REFUSED);
    }

    #[test]
    fn dots_follow_any_dictionary_of_the_same_script() {
        let plain = open(Some(b"SET UTF-8\n"), Some(b"1\npel\n"));
        let ca = open(
            Some("SET UTF-8\nTRY ·\n".as_bytes()),
            Some("1\npel·lícula\n".as_bytes()),
        );
        let mut flag = [0];
        assert!(!flags(ca.id, &[], &mut []));
        assert!(flags(ca.id, &[], &mut flag));
        assert_eq!(flag, [1]);
        let text = units("pel·lícula xpel·licula2 pel·licula-pelk");
        let check = |other| {
            let raw = take_bytes(misspellings(
                Some(&[plain.id, ca.id]),
                Some(&[0, script_code(other)]),
                Some(&text),
            ));
            let (ends, rest) = raw[2..].as_chunks::<4>();
            assert!(rest.is_empty());
            ends.iter()
                .copied()
                .map(u32::from_le_bytes)
                .collect::<Vec<_>>()
        };
        assert_eq!(check(Script::Hebrew), [4, 10, 11, 15, 28, 34, 35, 39]);
        assert_eq!(check(Script::Latin), [11, 22, 24, 34, 35, 39]);
        assert!(free(plain.id) && free(ca.id));
    }

    #[test]
    fn scan_surroundings_finished_and_correction_round_trip() {
        let text = units("one two-three, @four five");
        let around = surroundings(Some(&text), 6, 6);
        assert_eq!(
            around,
            LoomSpellingRange {
                start: 4,
                end: 14,
                ok: true
            }
        );
        assert_eq!(surroundings(None, 0, 0), LoomSpellingRange::REFUSED);

        let scanned = take_bytes(scan(Some(&text), 4, 20));
        assert!(!scanned.is_empty());
        assert_eq!(u32::from_le_bytes(scanned[0..4].try_into().unwrap()), 4);
        assert_eq!(u32::from_le_bytes(scanned[4..8].try_into().unwrap()), 13);
        assert_eq!(scanned[8], script_code(Script::Latin));
        assert_eq!(scanned[9], 2);

        let done = take_bytes(finished(Some(&units("One. Teh "))));
        assert_eq!(done[0], 1);
        assert_eq!(u32::from_le_bytes(done[1..5].try_into().unwrap()), 5);
        assert_eq!(u32::from_le_bytes(done[5..9].try_into().unwrap()), 8);
        assert!(take_bytes(finished(Some(&units("teh")))).is_empty());

        assert!(may_change(Some(&units("teh")), false));
        assert!(!may_change(Some(&units("Teh")), false));
        assert!(may_change(Some(&units("Teh")), true));
        assert!(!may_change(None, true));

        let picked = take_bytes(choice(
            Some(&units("teh")),
            Some(&pack(&["tech", "the", "eh"])),
        ));
        assert_eq!(std::str::from_utf8(&picked).unwrap(), "the");
        assert!(take_bytes(choice(Some(&units("teh")), Some(&pack(&[])))).is_empty());
        assert_eq!(choice(Some(&units("teh")), Some(&[3])).state, REFUSED);
    }
}
