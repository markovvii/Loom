use super::{Media, Pixmap, PixmapData, STORE, pixels};
use safer_ffi::{prelude::*, slice};

pub const HANDLE: u64 = u64::MAX;
const MAX_SIDE: u32 = 2048;
const FRAME_SLOTS: usize = 4096;
const SAMPLE_BYTES: usize = 16 * 1024;

fn hosted(items: &mut [Media], id: u32) -> Option<&mut Media> {
    items.get_mut(id.wrapping_sub(1) as usize).filter(|media| media.handle == HANDLE)
}

fn matching_frame(source: &mut Pixmap, width: u32, height: u32, rgba: &[u8]) -> Option<Pixmap> {
    if source.width != width || source.height != height {
        return None;
    }
    let matches = match &source.data {
        PixmapData::Rgba(bytes) => bytes == rgba,
        PixmapData::Shared(image) => {
            let bgra = image.as_bytes(0)?;
            bgra.len() == rgba.len()
                && bgra.as_chunks::<4>().0.iter()
                    .zip(rgba.as_chunks::<4>().0)
                    .all(|(&[b, g, r, a], pixel)| [r, g, b, a] == *pixel)
        }
    };
    if !matches {
        return None;
    }
    Some(Pixmap { width, height, data: PixmapData::Shared(source.neutral()?) })
}

#[ffi_export]
pub fn loom_image_create() -> u32 {
    STORE.with_borrow_mut(|s| {
        let media = Media { handle: HANDLE, frames: 1, ..Media::default() };
        if let Some(index) = s.vacant.pop() {
            s.items[index as usize] = media;
            return index + 1;
        }
        s.items.push(media);
        s.items.len() as u32
    })
}

#[ffi_export]
pub fn loom_image_push(id: u32, width: u32, height: u32, rgba: Option<slice::Ref<'_, u8>>) -> bool {
    let Some(rgba) = rgba else { return false };
    let sides = 1..=MAX_SIDE;
    if !sides.contains(&width) || !sides.contains(&height) || rgba.len() != width as usize * height as usize * 4 {
        return false;
    }
    STORE.with_borrow_mut(|s| {
        let Some(media) = hosted(&mut s.items, id) else { return false };
        let rgba = rgba.as_slice();
        let shared = if media.pixels.is_none() {
            s.hosted_frames.resize(FRAME_SLOTS, 0);
            let skip = rgba.len().saturating_sub(SAMPLE_BYTES) / 2;
            let slot = pixels::hash_key(width, 255, &rgba[skip..rgba.len() - skip]) as usize % FRAME_SLOTS;
            let previous = std::mem::replace(&mut s.hosted_frames[slot], id);
            hosted(&mut s.items, previous)
                .and_then(|media| media.pixels.as_mut())
                .and_then(|source| matching_frame(source, width, height, rgba))
        } else {
            None
        };
        let media = &mut s.items[id as usize - 1];
        media.size = (width, height);
        media.pixels = Some(shared.unwrap_or_else(|| Pixmap::from_rgba(width, height, rgba.to_vec())));
        media.tick += 1;
        media.reduced = None;
        media.reducing = false;
        media.texture = None;
        media.used.clear();
        s.retired.extend(media.prepared.drain().map(|(_, image)| image));
        true
    })
}

#[ffi_export]
pub fn loom_image_close(id: u32) {
    STORE.with_borrow_mut(|s| {
        let Some(media) = hosted(&mut s.items, id) else { return };
        let mut media = std::mem::take(media);
        s.retired.extend(media.prepared.drain().map(|(_, image)| image));
        media.retire_soft(&mut s.retired);
        media.retire_soft(&mut s.retired);
        s.vacant.push(id - 1);
    });
}

#[cfg(test)]
mod tests {
    use super::super::{
        apply, cpu_bytes, loom_image_height, loom_image_paint, loom_image_state, loom_image_width,
        prepare, reset, retire_idle, stage, tests::exclusive,
    };
    use super::*;
    use std::sync::Arc;

    fn push(id: u32, width: u32, height: u32, rgba: &[u8]) -> bool {
        loom_image_push(id, width, height, Some(rgba.into()))
    }

    fn shown(id: u32) -> Option<Vec<u8>> {
        STORE.with_borrow_mut(|s| s.items[id as usize - 1].pixels.as_mut()?.neutral()?.as_bytes(0).map(<[u8]>::to_vec))
    }

    #[test]
    fn equal_frames_share_storage_before_paint_and_keep_independent_lifetimes() {
        let _guard = exclusive();
        reset();
        let [first, second, third] = [0; 3].map(|_| loom_image_create());
        let rgba = [17, 33, 99, 255, 0, 0, 0, 0];
        for id in [first, second, third] {
            assert!(push(id, 2, 1, &rgba));
            assert_eq!(cpu_bytes(), rgba.len());
        }
        let storage = STORE.with_borrow_mut(|s| {
            let pixels = s.items[0].pixels.as_mut().unwrap();
            let image = prepare(pixels, 0, 255).unwrap();
            let tint = prepare(pixels, 0x123456ff, 255).unwrap();
            assert_eq!(tint.as_bytes(0).unwrap(), [86, 52, 18, 255, 0, 0, 0, 0]);
            Arc::downgrade(&image)
        });
        assert!(push(first, 1, 1, &[1, 2, 3, 255]));
        assert_eq!(cpu_bytes(), rgba.len() + 4);
        loom_image_close(third);
        let replacement = loom_image_create();
        assert_eq!(replacement, third);
        assert!(push(replacement, 2, 1, &[19, 33, 99, 255, 0, 0, 0, 0]));
        assert_eq!(shown(replacement).unwrap(), [99, 33, 19, 255, 0, 0, 0, 0]);
        assert_eq!(shown(second).unwrap(), [99, 33, 17, 255, 0, 0, 0, 0]);
        assert!(storage.upgrade().is_some());
        loom_image_close(second);
        assert!(storage.upgrade().is_none());
        assert_eq!(shown(first).unwrap(), [3, 2, 1, 255]);
        reset();
    }

    #[test]
    fn a_matching_slot_requires_the_same_size_and_every_pixel() {
        let rgba = [1, 2, 3, 255, 4, 5, 6, 255];
        let mut frame = Pixmap::from_rgba(2, 1, rgba.to_vec());
        let mut other = rgba;
        other[6] += 1;
        assert!(matching_frame(&mut frame, 1, 2, &rgba).is_none());
        assert!(matching_frame(&mut frame, 2, 1, &other).is_none());
        assert!(matching_frame(&mut frame, 2, 1, &rgba).is_some());
        assert!(matching_frame(&mut frame, 2, 1, &other).is_none());
        assert!(matching_frame(&mut frame, 2, 1, &rgba).is_some());
    }

    #[test]
    fn a_shared_translucent_frame_survives_close_and_idle_retirement() {
        let _guard = exclusive();
        reset();
        let [first, second] = [0; 2].map(|_| loom_image_create());
        let rgba = [50, 25, 11, 101];
        assert!(push(first, 1, 1, &rgba));
        assert!(push(second, 1, 1, &rgba));
        let paint = |id| {
            stage::begin(stage::rect(0., 0., 1., 1.), 1.);
            assert!(loom_image_paint(id, 0., 0., 0., 1., 1., 0., 0., 1., 1., 0., 0., 0., 0., 0, 1.));
            drop(stage::end());
        };
        paint(first);
        paint(second);
        let storage = STORE.with_borrow_mut(|s| {
            retire_idle(s);
            let original = &s.items[0].prepared[&(0, 255)];
            assert!(Arc::ptr_eq(original, &s.items[1].prepared[&(0, 255)]));
            Arc::downgrade(original)
        });
        assert_eq!(cpu_bytes(), rgba.len());
        loom_image_close(first);
        let retired = apply(Vec::new());
        assert_eq!(retired.len(), 1);
        assert!(Arc::ptr_eq(&retired[0], &storage.upgrade().unwrap()));
        drop(retired);
        STORE.with_borrow_mut(retire_idle);
        drop(apply(Vec::new()));
        STORE.with_borrow(|s| assert!(s.items[1].prepared.is_empty()));
        paint(second);
        STORE.with_borrow_mut(|s| {
            let media = &mut s.items[1];
            let image = &media.prepared[&(0, 255)];
            assert!(Arc::ptr_eq(image, &storage.upgrade().unwrap()));
            assert_eq!(image.as_bytes(0).unwrap(), [11, 25, 50, 101]);
            let faded = prepare(media.pixels.as_mut().unwrap(), 0, 17).unwrap();
            assert_eq!(faded.as_bytes(0).unwrap(), [0, 1, 3, 6]);
        });
        loom_image_close(second);
        drop(apply(Vec::new()));
        assert!(storage.upgrade().is_none());
        reset();
    }

    #[test]
    fn a_host_picture_keeps_its_id_while_its_pixels_change() {
        let _guard = exclusive();
        reset();
        let id = loom_image_create();
        assert!(push(id, 1, 2, &[1, 2, 3, 255, 4, 5, 6, 255]));
        assert_eq!((loom_image_state(id), loom_image_width(id), loom_image_height(id)), (1, 1, 2));
        assert!(push(id, 2, 1, &[7, 8, 9, 255, 1, 1, 1, 255]));
        assert_eq!((loom_image_width(id), loom_image_height(id)), (2, 1));
        assert_eq!(shown(id).unwrap(), [9, 8, 7, 255, 1, 1, 1, 255]);
        STORE.with_borrow(|s| assert!(!s.items[0].needs(0)));
        reset();
    }

    #[test]
    fn a_closed_id_is_given_to_the_next_picture() {
        let _guard = exclusive();
        reset();
        let [first, second] = [0; 2].map(|_| loom_image_create());
        assert_ne!(first, second);
        assert!(push(first, 1, 1, &[0; 4]));
        loom_image_close(first);
        loom_image_close(first);
        assert!(!push(first, 1, 1, &[0; 4]));
        assert_eq!(loom_image_create(), first);
        assert!(shown(first).is_none());
        assert_eq!(loom_image_create(), 3);
        reset();
    }

    #[test]
    fn pixels_that_do_not_fill_the_size_are_refused() {
        let _guard = exclusive();
        reset();
        let id = loom_image_create();
        assert!(!push(id, 0, 1, &[]));
        assert!(!push(id, 2, 1, &[0; 4]));
        assert!(!push(id, MAX_SIDE + 1, 1, &[0; (MAX_SIDE as usize + 1) * 4]));
        assert!(!push(id + 1, 1, 1, &[0; 4]));
        reset();
    }
}
