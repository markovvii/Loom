use crate::dictionary::{Dictionary, LONGEST_WORD};
use crate::letters::{Letters, composed, is_digit, is_letter, is_upper};
use std::ops::Range;

const LONGEST_RUN: usize = 256;
const MIDDLE_DOT: u16 = 0xB7;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Script {
    Latin,
    Greek,
    Cyrillic,
    Armenian,
    Hebrew,
    Arabic,
    Devanagari,
    Bengali,
    Gurmukhi,
    Gujarati,
    Tamil,
    Telugu,
    Kannada,
    Malayalam,
    Sinhala,
    Georgian,
    Hangul,
}

impl Script {
    pub fn from_tag_parts<'a>(parts: impl Iterator<Item = &'a str>) -> Option<Self> {
        let mut parts = parts.filter(|part| !part.is_empty());
        let language = parts.next()?;
        let mut cyrillic = false;
        let mut arabic = false;
        let mut mongolian = false;
        for part in std::iter::once(language).chain(parts) {
            if part.eq_ignore_ascii_case("latn") || part.eq_ignore_ascii_case("latin") {
                return Some(Self::Latin);
            }
            cyrillic |= part.eq_ignore_ascii_case("cyrl");
            arabic |= part.eq_ignore_ascii_case("arab");
            mongolian |= part.eq_ignore_ascii_case("mong");
        }
        if cyrillic {
            Some(Self::Cyrillic)
        } else if arabic {
            Some(Self::Arabic)
        } else if mongolian {
            None
        } else {
            Self::language(language)
        }
    }

    pub fn language(language: &str) -> Option<Self> {
        let lower;
        let language = if language.bytes().all(|c| c.is_ascii_lowercase()) {
            language
        } else {
            lower = language.to_lowercase();
            &lower
        };
        Some(match language {
            "el" => Self::Greek,
            "ru" | "uk" | "be" | "bg" | "mk" | "sr" | "kk" | "ky" | "tg" | "tt" | "mn" | "ba" | "cv" | "os"
            | "sah" | "rue" | "ce" | "kv" | "udm" => Self::Cyrillic,
            "hy" => Self::Armenian,
            "he" | "iw" | "yi" => Self::Hebrew,
            "ar" | "fa" | "ur" | "ug" | "ps" | "ckb" | "sd" => Self::Arabic,
            "hi" | "mr" | "ne" | "sa" | "bho" | "mai" => Self::Devanagari,
            "bn" | "as" => Self::Bengali,
            "pa" => Self::Gurmukhi,
            "gu" => Self::Gujarati,
            "ta" => Self::Tamil,
            "te" => Self::Telugu,
            "kn" => Self::Kannada,
            "ml" => Self::Malayalam,
            "si" => Self::Sinhala,
            "ka" => Self::Georgian,
            "ko" => Self::Hangul,
            "th" | "lo" | "km" | "my" | "bo" | "ja" | "zh" => return None,
            _ => Self::Latin,
        })
    }

    pub fn of(letter: u16) -> Option<Self> {
        Some(match letter {
            0x41..=0x5A | 0x61..=0x7A | 0xAA | 0xBA => Self::Latin,
            0xC0..=0xD6 | 0xD8..=0xF6 | 0xF8..=0x2AF => Self::Latin,
            0x1E00..=0x1EFF | 0xFB00..=0xFB06 => Self::Latin,
            0x370..=0x3FF | 0x1F00..=0x1FFF => Self::Greek,
            0x400..=0x52F | 0x1C80..=0x1C8F | 0x2DE0..=0x2DFF | 0xA640..=0xA69F => Self::Cyrillic,
            0x530..=0x58F => Self::Armenian,
            0x590..=0x5FF => Self::Hebrew,
            0x600..=0x6FF | 0x750..=0x77F | 0x8A0..=0x8FF => Self::Arabic,
            0xFB50..=0xFDFF | 0xFE70..=0xFEFC => Self::Arabic,
            0x900..=0x97F => Self::Devanagari,
            0x980..=0x9FF => Self::Bengali,
            0xA00..=0xA7F => Self::Gurmukhi,
            0xA80..=0xAFF => Self::Gujarati,
            0xB80..=0xBFF => Self::Tamil,
            0xC00..=0xC7F => Self::Telugu,
            0xC80..=0xCFF => Self::Kannada,
            0xD00..=0xD7F => Self::Malayalam,
            0xD80..=0xDFF => Self::Sinhala,
            0x10A0..=0x10FF | 0x1C90..=0x1CBF => Self::Georgian,
            0x1100..=0x11FF | 0x3130..=0x318F | 0xAC00..=0xD7AF => Self::Hangul,
            _ => return None,
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Word {
    pub range: Range<usize>,
    pub letters: Vec<u16>,
    pub script: Script,
    pub parts: Vec<Word>,
    joined: Option<Joined>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Joined {
    Whole,
    Suffixes(Box<[Word]>),
}

impl Dictionary {
    pub fn uses_middle_dot(&self) -> bool {
        self.rules.tried.contains(&MIDDLE_DOT)
    }
}

impl Word {
    pub fn joined(&self) -> &[Word] {
        match &self.joined {
            None => &[],
            Some(Joined::Whole) => std::slice::from_ref(self),
            Some(Joined::Suffixes(parts)) => parts,
        }
    }

    pub fn misspellings<'a>(
        &'a self,
        ranges: &mut Vec<Range<usize>>,
        uses_middle_dot: impl FnOnce() -> bool,
        mut accepts: impl FnMut(&'a Word) -> bool,
    ) {
        if self.joined.is_none() {
            return self.check_parts(ranges, &mut accepts);
        }
        let start = ranges.len();
        for piece in &self.parts {
            piece.check_parts(ranges, &mut accepts);
        }
        if ranges.len() == start {
            return;
        }
        let dotted = self.letters.contains(&MIDDLE_DOT);
        if dotted && !uses_middle_dot() {
            return;
        }
        if accepts(self) {
            ranges.truncate(start);
            return;
        }
        let mut wrong = ranges.split_off(start);
        for whole in self.joined() {
            let overlaps =
                |r: &Range<usize>| r.start < whole.range.end && whole.range.start < r.end;
            if !wrong.iter().any(overlaps) {
                continue;
            }
            let right = accepts(whole);
            if right || dotted {
                wrong.retain(|r| !overlaps(r));
                if !right {
                    wrong.push(whole.range.clone());
                }
            }
        }
        wrong.sort_unstable_by_key(|r| r.start);
        ranges.extend(wrong);
    }

    fn check_parts<'a>(
        &'a self,
        ranges: &mut Vec<Range<usize>>,
        accepts: &mut impl FnMut(&'a Word) -> bool,
    ) {
        if accepts(self) {
            return;
        }
        let before = ranges.len();
        for part in &self.parts {
            if part.letters.len() > 1 && !accepts(part) {
                ranges.push(part.range.clone());
            }
        }
        if ranges.len() == before {
            ranges.push(self.range.clone());
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Finished {
    pub word: Word,
    pub starts_sentence: bool,
}

pub fn surroundings(letters: &[u16], range: Range<usize>) -> Range<usize> {
    let mut start = range.start.min(letters.len());
    let mut end = range.end.clamp(start, letters.len());
    let first = start.saturating_sub(LONGEST_RUN + 1);
    let last = end.saturating_add(LONGEST_RUN + 1).min(letters.len());
    while start > first && !is_space(letters[start - 1]) {
        start -= 1;
    }
    while end < last && !is_space(letters[end]) {
        end += 1;
    }
    start..end
}

pub fn finished(letters: &[u16]) -> Option<Finished> {
    if !letters.last().copied().is_some_and(is_space) {
        return None;
    }
    let end = letters.len() - 1;
    let start = surroundings(letters, end..end).start;
    let word = words(letters, start..end).pop()?;
    if !word.parts.is_empty()
        || !letters[start..word.range.start].iter().copied().all(opens)
        || !letters[word.range.end..end].iter().copied().all(closes)
    {
        return None;
    }
    let before = letters[..start]
        .iter()
        .rev()
        .copied()
        .find(|&letter| !is_space(letter) && !is_quote(letter) && !matches!(letter, 0x29 | 0x5D));
    Some(Finished {
        word,
        starts_sentence: before.is_none_or(ends_sentence),
    })
}

pub fn words(letters: &[u16], range: Range<usize>) -> Vec<Word> {
    let end = range.end.min(letters.len());
    let mut result = Vec::new();
    let mut at = range.start.min(end);
    while at < end {
        let length = letters[at..end]
            .iter()
            .position(|&letter| is_space(letter))
            .unwrap_or(end - at);
        let run = at..at + length;
        if length > 0 && length <= LONGEST_RUN && !is_address(&letters[run.clone()]) {
            gather(letters, run, &mut result);
        }
        at += length + 1;
    }
    result
}

pub(crate) fn is_space(letter: u16) -> bool {
    matches!(
        letter,
        0x09..=0x0D
            | 0x20
            | 0x85
            | 0xA0
            | 0x1680
            | 0x2000..=0x200A
            | 0x2028
            | 0x2029
            | 0x202F
            | 0x205F
            | 0x3000
    )
}

fn is_quote(letter: u16) -> bool {
    matches!(
        letter,
        0x22 | 0x27 | 0xAB | 0xBB | 0x2018..=0x201F | 0x2039 | 0x203A
    )
}

fn ends_sentence(letter: u16) -> bool {
    matches!(letter, 0x2E | 0x21 | 0x3F | 0x2026)
}

fn opens(letter: u16) -> bool {
    is_quote(letter) || matches!(letter, 0x28 | 0x5B | 0x2013 | 0x2014)
}

fn closes(letter: u16) -> bool {
    is_quote(letter)
        || ends_sentence(letter)
        || matches!(letter, 0x2C | 0x3A | 0x3B | 0x29 | 0x5D)
}

fn is_address(run: &[u16]) -> bool {
    let mut slashes = 0;
    for (at, letter) in run.iter().enumerate() {
        match letter {
            0x40 | 0x23 | 0x5C => return true,
            0x2F => {
                slashes += 1;
                let is_path = run[..at].iter().all(|letter| matches!(letter, 0x2E | 0x7E));
                if is_path || slashes > 1 || run.get(at + 1) == Some(&0x2F) {
                    return true;
                }
            }
            0x2E => {
                let Some(&next) = run.get(at + 1) else {
                    continue;
                };
                let Some(&before) = at.checked_sub(1).and_then(|before| run.get(before)) else {
                    continue;
                };
                let starts_sentence =
                    is_upper(next) && !is_upper(before) && at > 1 && run.len() - at > 2;
                if is_letter(before) && is_letter(next) && !starts_sentence {
                    return true;
                }
            }
            _ => {}
        }
    }
    false
}

fn is_joiner(letter: u16) -> bool {
    matches!(
        letter,
        0x27 | 0x2019 | 0x2D | 0x2011 | 0xAD | 0x200C | 0x200D
    )
}

fn is_hyphen(letter: u16) -> bool {
    matches!(letter, 0x2D | 0x2011)
}

fn is_code(letter: u16) -> bool {
    is_digit(letter) || letter == 0x5F
}

fn is_sign(letter: u16) -> bool {
    matches!(letter, MIDDLE_DOT | 0x22 | 0x5F3 | 0x5F4)
}

fn joins(before: u16, sign: u16, after: u16) -> bool {
    if sign == MIDDLE_DOT {
        before | 0x20 == 0x6C && after | 0x20 == 0x6C
    } else {
        is_sign(sign)
            && Script::of(before) == Some(Script::Hebrew)
            && Script::of(after) == Some(Script::Hebrew)
    }
}

fn gather(letters: &[u16], run: Range<usize>, result: &mut Vec<Word>) {
    let mut at = run.start;
    while at < run.end {
        if !is_letter(letters[at]) {
            at += 1;
            continue;
        }
        let start = at;
        let mut first = start;
        let saved = result.len();
        at += 1;
        while at < run.end {
            let letter = letters[at];
            if is_letter(letter) {
                at += 1;
                continue;
            }
            if at + 1 == run.end || !is_letter(letters[at + 1]) {
                break;
            }
            if !is_joiner(letter) {
                if !joins(letters[at - 1], letter, letters[at + 1]) {
                    break;
                }
                piece(letters, first..at, &run, result);
                first = at + 1;
            }
            at += 2;
        }
        piece(letters, first..at, &run, result);
        if first != start
            && at - start <= LONGEST_WORD
            && result.len() > saved
            && let Some(joined) = joined(letters, start..at)
        {
            let script = result[saved].script;
            let mut whole = word(letters, start..at, script, result.split_off(saved));
            whole.joined = Some(joined);
            result.push(whole);
        }
    }
}

fn piece(letters: &[u16], range: Range<usize>, run: &Range<usize>, result: &mut Vec<Word>) {
    if range.start > run.start && is_code(letters[range.start - 1])
        || range.end < run.end && is_code(letters[range.end])
    {
        return;
    }
    let Some(script) = script(&letters[range.clone()]) else {
        return;
    };
    let mut parts = Vec::new();
    let mut first = range.start;
    for at in range.clone().filter(|&at| is_hyphen(letters[at])) {
        parts.push(word(letters, first..at, script, Vec::new()));
        first = at + 1;
    }
    if first != range.start {
        parts.push(word(letters, first..range.end, script, Vec::new()));
    }
    result.push(word(letters, range, script, parts));
}

fn joined(letters: &[u16], range: Range<usize>) -> Option<Joined> {
    let mut result = Vec::new();
    let mut start = range.start;
    for run in letters[range.clone()].split(|&letter| is_hyphen(letter)) {
        let end = start + run.len();
        let mut pieces = run.rsplit(|&letter| is_sign(letter));
        let mut first = end - pieces.next()?.len();
        for piece in pieces {
            first -= piece.len() + 1;
            if let Some(script) = script(&letters[first..end]) {
                if (first..end) == range && result.is_empty() {
                    return Some(Joined::Whole);
                }
                result.push(word(letters, first..end, script, Vec::new()));
            }
        }
        start = end + 1;
    }
    (!result.is_empty()).then(|| Joined::Suffixes(result.into_boxed_slice()))
}

fn word(letters: &[u16], range: Range<usize>, script: Script, parts: Vec<Word>) -> Word {
    let raw = &letters[range.clone()];
    let mut shown = if raw.iter().all(|&letter| letter < 0x300 && letter != 0xAD) {
        raw.to_vec()
    } else {
        composed(raw.iter().filter_map(|&letter| match letter {
            0xAD => None,
            0x2011 => Some(0x2D),
            0x5F3 => Some(0x27),
            0x5F4 => Some(0x22),
            _ => Some(letter),
        }))
    };
    if script == Script::Cyrillic {
        drop_stress(&mut shown);
    }
    Word {
        letters: shown,
        range,
        script,
        parts,
        joined: None,
    }
}

fn drop_stress(word: &mut Vec<u16>) {
    let mut before = 0;
    word.retain(|&letter| {
        let is_stress = matches!(letter, 0x300 | 0x301)
            && !matches!(Letters::usual().lower(before), 0x437 | 0x441);
        before = letter;
        !is_stress
    });
}

fn script(word: &[u16]) -> Option<Script> {
    let mut result = None;
    let (mut letters, mut capitals) = (0, 0);
    let cases = Letters::usual();
    for &letter in word.iter().filter(|&&letter| is_letter(letter)) {
        letters += 1;
        capitals += usize::from(cases.is_upper(letter));
        match Script::of(letter) {
            None if (0x300..=0x36F).contains(&letter) => {}
            None => return None,
            script if result.is_some() && result != script => return None,
            script => result = script,
        }
    }
    result.filter(|_| letters > 1 && (capitals < letters || letters > 5))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_wrong_piece_needs_the_joined_spelling() {
        let text: Vec<_> = "pel·lícula מנכ״ל-הגדררות ג׳ירפה".encode_utf16().collect();
        let mut asked = Vec::new();
        let mut wrong = Vec::new();
        for word in words(&text, 0..text.len()) {
            word.misspellings(
                &mut wrong,
                || panic!("no dot to check"),
                |part| {
                    let text = String::from_utf16_lossy(&part.letters);
                    let right = matches!(text.as_str(), "pel" | "lícula" | "מנכ\"ל" | "ג'ירפה");
                    asked.push(text);
                    right
                },
            );
        }
        assert_eq!(
            asked.join(" "),
            "pel lícula מנכ ל-הגדררות הגדררות מנכ\"ל-הגדררות מנכ\"ל ירפה ג'ירפה"
        );
        assert_eq!(wrong.len(), 1);
        assert_eq!(wrong[0], 17..24);
    }

    #[test]
    fn a_stress_mark_is_no_part_of_a_cyrillic_word() {
        let aff = b"SET UTF-8\nTRY \n";
        let dic = "7\nзамок\nбольшая\nсеверо-запад\nАнна\nїжак\nавиабилет\nкүн\n";
        let dictionary = Dictionary::read(aff, dic.as_bytes()).unwrap();
        let wrong = |text: &str| {
            let letters: Vec<_> = text.encode_utf16().collect();
            let mut found = Vec::new();
            for word in words(&letters, 0..letters.len()) {
                word.misspellings(
                    &mut found,
                    || false,
                    |part| dictionary.accepts(&String::from_utf16_lossy(&part.letters)),
                );
            }
            found
        };
        let right = "за\u{301}мок замо\u{301}к больша\u{301}я се\u{301}веро-за\u{301}пад А\u{301}нна ї\u{301}жак а\u{300}виабиле\u{301}т кү\u{301}н";
        assert_eq!(wrong(right), []);
        assert_eq!(wrong("за\u{301}мак замок"), [0..6]);
        assert_eq!(wrong("замок\u{301} замок"), [0..6]);
        let shown = |text: &str| {
            let letters: Vec<_> = text.encode_utf16().chain([0x20]).collect();
            let word = finished(&letters).unwrap().word;
            (word.range, String::from_utf16_lossy(&word.letters))
        };
        assert_eq!(shown("больша\u{301}я"), (0..8, "большая".into()));
        for kept in ["и\u{306}од", "з\u{301}еница", "x\u{301}yz", "замо\u{304}к"] {
            let (range, letters) = shown(kept);
            assert_eq!(range, 0..kept.encode_utf16().count());
            assert_eq!(letters.replace('й', "и\u{306}"), kept);
        }
    }

    #[test]
    fn signs_need_matching_neighbors() {
        let text: Vec<_> = "pel·pel car·le mal·lo PEL·LÍCULA no\"שלום-מנכ״ל מנכ״ל-שלום׳iraffe l·l"
            .encode_utf16()
            .collect();
        let found: Vec<_> = words(&text, 0..text.len())
            .into_iter()
            .map(|w| String::from_utf16_lossy(&w.letters))
            .collect();
        assert_eq!(
            found,
            [
                "pel",
                "pel",
                "car",
                "le",
                "mal·lo",
                "PEL·LÍCULA",
                "no",
                "שלום-מנכ\"ל",
                "מנכ\"ל-שלום",
                "iraffe"
            ]
        );
    }

    #[test]
    fn joined_spellings_stop_at_hyphens_and_the_word_limit() {
        let text: Vec<_> = "ב\"מנכ״ל-שלום".encode_utf16().collect();
        let found = words(&text, 0..text.len());
        let joined: Vec<_> = found[0]
            .joined()
            .iter()
            .map(|word| word.range.clone())
            .collect();
        assert_eq!(joined, [2..7, 0..7]);
        let text: Vec<_> = "pelkl·lel·la".encode_utf16().collect();
        let found = words(&text, 0..text.len());
        assert_eq!(found[0].joined()[0].range, 6..12);
        for length in [LONGEST_WORD, LONGEST_WORD + 1] {
            let text: Vec<_> = format!("{}l·lz", "a".repeat(length - 4))
                .encode_utf16()
                .collect();
            assert_eq!(
                words(&text, 0..length).len(),
                if length == LONGEST_WORD { 1 } else { 2 }
            );
        }
    }
}
