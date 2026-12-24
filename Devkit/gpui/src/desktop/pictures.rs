use super::workspace::{PATIENCE, worker};
use loom_win32_shell::Picture;
use safer_ffi::prelude::*;
use std::{
    cell::RefCell,
    collections::VecDeque,
    fs,
    os::windows::fs::MetadataExt,
    sync::{Mutex, MutexGuard, PoisonError, mpsc},
};
use winsafe::{GetDriveType, co};

const WORKERS: usize = 2;
const WAITING: usize = 256;
const CACHED: i32 = 0x10;
const ELSEWHERE: u32 = 0x1000 | 0x40_0000;

type Reply = extern "C" fn(u32, LoomShellPicture);

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LoomShellPicture {
    width: u32,
    height: u32,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LoomFileState {
    written: u64,
    size: u64,
    attributes: u32,
    known: bool,
}

struct Request {
    id: u32,
    path: String,
    side: i32,
    flags: i32,
    reply: Reply,
}

struct Queue {
    waiting: VecDeque<Request>,
    running: Vec<u32>,
}

impl Queue {
    fn run(&mut self, request: Request) -> bool {
        let id = request.id;
        let runs = worker(move || serve(request));
        if runs {
            self.running.push(id);
        }
        runs
    }

    fn leave(&mut self, id: u32) -> bool {
        let place = self.running.iter().position(|running| *running == id);
        place.map(|place| self.running.swap_remove(place)).is_some()
    }
}

static QUEUE: Mutex<Queue> = Mutex::new(Queue { waiting: VecDeque::new(), running: Vec::new() });

thread_local! {
    static PIXELS: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

fn queue() -> MutexGuard<'static, Queue> {
    QUEUE.lock().unwrap_or_else(PoisonError::into_inner)
}

fn serve(mut request: Request) {
    loop {
        let Request { id, path, side, flags, reply } = request;
        reply(id, hold(thumbnail(&path, side, flags)));
        let mut queue = queue();
        if !queue.leave(id) {
            return;
        }
        let Some(next) = queue.waiting.pop_front() else { return };
        queue.running.push(next.id);
        request = next;
    }
}

fn hold(picture: Option<Picture>) -> LoomShellPicture {
    let Picture { width, height, pixels } = picture.unwrap_or_default();
    PIXELS.set(pixels);
    LoomShellPicture { width, height }
}

fn state(path: &str) -> LoomFileState {
    let Some(root) = path.get(..3).filter(|root| root.ends_with(r":\")) else { return LoomFileState::default() };
    if GetDriveType(Some(root)) == co::DRIVE::REMOTE {
        return LoomFileState::default();
    }
    let Ok(details) = fs::symlink_metadata(path) else { return LoomFileState::default() };
    LoomFileState { written: details.last_write_time(), size: details.file_size(), attributes: details.file_attributes(), known: true }
}

fn thumbnail(path: &str, side: i32, flags: i32) -> Option<Picture> {
    let picture = loom_win32_shell::thumbnail(path, side, flags).ok()?;
    let large = picture.width.max(picture.height) >= side as u32;
    (large || flags & CACHED == 0 || state(path).attributes & ELSEWHERE != 0).then_some(picture)
}

#[ffi_export]
pub fn loom_file_state(path: char_p::Ref<'_>) -> LoomFileState {
    state(path.to_str())
}

#[ffi_export]
pub fn loom_file_icon_picture(index: i32, side: u32) -> LoomShellPicture {
    let (send, answer) = mpsc::channel();
    worker(move || _ = send.send(loom_win32_shell::icon(index, side).ok()));
    hold(answer.recv_timeout(PATIENCE).ok().flatten())
}

#[ffi_export]
pub fn loom_thumbnail_start(id: u32, path: char_p::Ref<'_>, side: i32, flags: i32, reply: extern "C" fn(u32, LoomShellPicture)) -> bool {
    let request = Request { id, path: path.to_string(), side, flags, reply };
    let mut queue = queue();
    if queue.running.len() < WORKERS {
        return queue.run(request);
    }
    let fits = queue.waiting.len() < WAITING;
    if fits {
        queue.waiting.push_back(request);
    }
    fits
}

#[ffi_export]
pub fn loom_thumbnail_cancel(id: u32) {
    let mut queue = queue();
    queue.waiting.retain(|request| request.id != id);
    if queue.leave(id)
        && let Some(next) = queue.waiting.pop_front()
    {
        queue.run(next);
    }
}

#[ffi_export]
pub fn loom_picture_read(mut bytes: c_slice::Mut<'_, u8>) -> bool {
    let pixels = PIXELS.take();
    let fits = pixels.len() == bytes.len();
    if fits {
        bytes.copy_from_slice(&pixels);
    }
    fits
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgba, RgbaImage};
    use std::{env, path::PathBuf, process, thread, time::Duration};
    use winsafe::{CoCreateInstance, IPersistFile, IShellLink, IUnknown, SHGetFileInfo, SetFileAttributes, prelude::*};

    const ONLY: i32 = 0x08;

    struct Folder(PathBuf);

    impl Folder {
        fn new(name: &str) -> Self {
            let path = env::temp_dir().join(format!("loom-{}-{name}", process::id()));
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }

        fn path(&self, name: &str) -> String {
            self.0.join(name).to_str().unwrap().to_owned()
        }

        fn picture(&self, name: &str, width: u32, height: u32) -> String {
            let path = self.path(name);
            let color = |_, y| if y < height / 2 { Rgba([255, 0, 0, 255]) } else { Rgba([0, 0, 255, 128]) };
            RgbaImage::from_fn(width, height, color).save(&path).unwrap();
            path
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn shell<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> T {
        let (send, done) = mpsc::channel();
        assert!(worker(move || send.send(work()).unwrap()));
        done.recv().unwrap()
    }

    fn made(path: &str, side: i32, flags: i32) -> Option<Picture> {
        let path = path.to_owned();
        shell(move || thumbnail(&path, side, flags))
    }

    fn drawn(path: &str, side: u32) -> Picture {
        let path = path.to_owned();
        shell(move || {
            let (_, found) = SHGetFileInfo(&path, co::FILE_ATTRIBUTE::NORMAL, co::SHGFI::SYSICONINDEX).unwrap();
            loom_win32_shell::icon(found.iIcon, side).unwrap()
        })
    }

    fn ends(picture: &Picture) -> Vec<u8> {
        [&picture.pixels[..4], &picture.pixels[picture.pixels.len() - 4..]].concat()
    }

    #[test]
    fn a_thumbnail_is_upright_premultiplied_and_no_larger_than_asked() {
        let folder = Folder::new("thumbnails");
        let (clear, solid) = (folder.picture("Отчёт #1.png", 200, 100), folder.path("東京.bmp"));
        let header = [15054, 0, 54, 40, 100, 50, 1 | 24 << 16, 0, 0, 0, 0, 0, 0].iter().copied().flat_map(u32::to_le_bytes);
        let rows = [[255, 0, 0].repeat(100 * 25), [0, 0, 255].repeat(100 * 25)].concat();
        fs::write(&solid, b"BM".iter().copied().chain(header).chain(rows).collect::<Vec<_>>()).unwrap();
        for (path, last, width) in [(clear, [0, 0, 128, 128], 200), (solid, [0, 0, 255, 255], 100)] {
            for side in [16, 64, 100, 1024] {
                let picture = made(&path, side, ONLY).unwrap();
                assert_eq!((picture.width, picture.height), (width.min(side as u32), width.min(side as u32) / 2), "{path} {side}");
                let ends = ends(&picture);
                let near = ends.iter().zip([[255, 0, 0, 255], last].concat()).all(|(channel, expected)| channel.abs_diff(expected) <= 2);
                assert!(near, "{path} {side} {ends:?}");
            }
        }
    }

    #[test]
    fn a_small_cached_thumbnail_is_enough_only_for_a_file_that_is_elsewhere() {
        let folder = Folder::new("cached");
        let path = folder.picture("a.png", 1000, 500);
        let width = |side, flags| made(&path, side, flags).map(|picture| picture.width);
        assert_eq!(width(64, ONLY | CACHED), None);
        assert_eq!(width(64, ONLY), Some(64));
        assert_eq!(width(64, ONLY | CACHED), Some(64));
        assert_eq!(width(256, ONLY | CACHED), None);
        SetFileAttributes(&path, co::FILE_ATTRIBUTE::OFFLINE).unwrap();
        assert!(width(256, ONLY | CACHED).is_some_and(|width| (64..256).contains(&width)));
    }

    #[test]
    fn a_text_a_missing_file_and_a_shortcut_have_no_thumbnail() {
        let folder = Folder::new("without");
        let (picture, shortcut, text) = (folder.picture("a.png", 64, 64), folder.path("a.lnk"), folder.path("a.txt"));
        fs::write(&text, "text").unwrap();
        let target = shortcut.clone();
        shell(move || {
            let link = CoCreateInstance::<IShellLink>(&co::CLSID::ShellLink, None::<&IUnknown>, co::CLSCTX::INPROC_SERVER).unwrap();
            link.SetPath(&picture).unwrap();
            link.QueryInterface::<IPersistFile>().unwrap().Save(Some(&target), true).unwrap();
        });
        for path in [text, shortcut, folder.path("missing.png")] {
            assert!(made(&path, 64, ONLY).is_none(), "{path}");
        }
    }

    #[test]
    fn large_icons_have_the_size_of_their_list() {
        let folder = Folder::new("icons");
        let text = folder.path("текст.txt");
        fs::write(&text, "text").unwrap();
        for path in [&text, folder.0.to_str().unwrap(), r"C:\Windows\explorer.exe"] {
            for side in [48, 256] {
                let picture = drawn(path, side);
                assert_eq!((picture.width, picture.height), (side, side), "{path}");
                let alpha = || picture.pixels.iter().skip(3).step_by(4);
                assert!(alpha().any(|alpha| *alpha == 255) && alpha().any(|alpha| *alpha == 0), "{path} {side}");
                assert!(picture.pixels.chunks_exact(4).all(|pixel| pixel[..3].iter().all(|channel| *channel <= pixel[3])), "{path} {side}");
            }
        }
        let small = drawn(&folder.picture("small.ico", 48, 48), 256);
        assert_eq!((small.width, ends(&small)), (48, vec![255, 0, 0, 255, 0, 0, 128, 128]));
        assert_eq!(loom_file_icon_picture(-1, 48), LoomShellPicture::default());
    }

    #[test]
    fn an_icon_without_alpha_is_cut_out() {
        let folder = Folder::new("mask");
        let path = folder.path("old.ico");
        let header = [0, 1, 1, 0x3030, 0, 1, 24, 7336, 0, 22, 0, 40, 0, 48, 0, 96, 0, 1, 24].into_iter().chain([0; 12]).flat_map(u16::to_le_bytes);
        let (colors, mask) = ([[0, 0, 255].repeat(48 * 24), [0; 3].repeat(48 * 24)].concat(), [[0; 8 * 24], [255; 8 * 24]].concat());
        fs::write(&path, header.chain(colors).chain(mask).collect::<Vec<_>>()).unwrap();
        assert_eq!(ends(&drawn(&path, 48)), [0, 0, 0, 0, 255, 0, 0, 255]);
    }

    #[test]
    fn the_state_of_a_file_is_known_only_on_this_computer() {
        let folder = Folder::new("state");
        let path = folder.path("файл.txt");
        fs::write(&path, "four").unwrap();
        let found = state(&path);
        assert!(found.known && found.size == 4 && found.written > 0);
        assert!(state(folder.0.to_str().unwrap()).attributes & co::FILE_ATTRIBUTE::DIRECTORY.raw() != 0);
        for path in [folder.path("missing"), r"\\localhost\C$\Windows\win.ini".into(), "win.ini".into(), "é:".into(), String::new()] {
            assert_eq!(state(&path), LoomFileState::default(), "{path}");
        }
    }

    #[test]
    fn a_full_queue_refuses_and_a_cancelled_request_makes_room() {
        static GATE: Mutex<()> = Mutex::new(());
        static ANSWERS: Mutex<Vec<(u32, u32)>> = Mutex::new(Vec::new());
        extern "C" fn reply(id: u32, picture: LoomShellPicture) {
            if id < WORKERS as u32 {
                drop(GATE.lock());
            }
            ANSWERS.lock().unwrap().push((id, picture.width));
        }
        let answered = |ids: Vec<u32>| {
            while ANSWERS.lock().unwrap().len() < ids.len() || !queue().running.is_empty() {
                thread::sleep(Duration::from_millis(5));
            }
            let mut answers = ANSWERS.lock().unwrap().clone();
            answers.sort_unstable();
            assert_eq!(answers, ids.into_iter().map(|id| (id, 0)).collect::<Vec<_>>());
        };
        let path = char_p::new(r"C:\loom-missing\file.png");
        let start = |id| loom_thumbnail_start(id, path.as_ref(), 64, ONLY, reply);
        let gate = GATE.lock().unwrap();
        let (stuck, last) = (WORKERS as u32, (WORKERS + WAITING) as u32);
        assert!((0..last).all(start));
        assert!(!start(last));
        loom_thumbnail_cancel(stuck);
        assert!(ANSWERS.lock().unwrap().is_empty());
        (0..stuck).for_each(|id| loom_thumbnail_cancel(id));
        answered((stuck + 1..last).collect());
        drop(gate);
        answered((0..last).filter(|id| *id != stuck).collect());
    }

    #[test]
    fn pixels_are_read_once_and_only_whole() {
        assert_eq!(hold(Some(Picture { width: 1, height: 1, pixels: vec![1, 2, 3, 4] })), LoomShellPicture { width: 1, height: 1 });
        let mut pixels = [0; 4];
        assert!(loom_picture_read(pixels.as_mut_slice().into()) && pixels == [1, 2, 3, 4]);
        assert!(!loom_picture_read(pixels.as_mut_slice().into()));
        hold(Some(Picture { width: 1, height: 1, pixels: vec![1, 2, 3, 4] }));
        assert!(!loom_picture_read([0; 3].as_mut_slice().into()));
    }
}
