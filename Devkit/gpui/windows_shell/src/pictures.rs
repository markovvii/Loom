use super::item;
use windows::Win32::{
    Foundation::{E_FAIL, SIZE},
    Graphics::Gdi::{BITMAP, BITMAPINFO, BITMAPINFOHEADER, DIB_RGB_COLORS, GetDC, GetDIBits, GetObjectW, HBITMAP, ReleaseDC},
    System::SystemServices::SFGAO_LINK,
    UI::{
        Controls::{IImageList, ILD_TRANSPARENT},
        Shell::{IShellItemImageFactory, SHGetImageList, SHIL_EXTRALARGE, SHIL_JUMBO, SIIGBF},
        WindowsAndMessaging::{GetIconInfo, ICONINFO},
    },
};
use windows::core::{Interface, Owned, Result};

const SIDE_LIMIT: i32 = 2048;

#[derive(Default)]
pub struct Picture {
    pub width: u32,
    pub height: u32,
    pub pixels: Vec<u8>,
}

impl Picture {
    fn read(bitmap: HBITMAP) -> Result<Self> {
        let mut details = BITMAP::default();
        unsafe { GetObjectW(bitmap.into(), size_of::<BITMAP>() as i32, Some((&raw mut details).cast())) };
        let (width, height) = (details.bmWidth, details.bmHeight);
        if !(1..=SIDE_LIMIT).contains(&width) || !(1..=SIDE_LIMIT).contains(&height) {
            return Err(E_FAIL.into());
        }
        let mut pixels = vec![0; width as usize * height as usize * 4];
        let size = size_of::<BITMAPINFOHEADER>() as u32;
        let top_down = BITMAPINFOHEADER { biSize: size, biWidth: width, biHeight: -height, biPlanes: 1, biBitCount: 32, ..Default::default() };
        let mut info = BITMAPINFO { bmiHeader: top_down, ..Default::default() };
        let screen = unsafe { GetDC(None) };
        let rows = unsafe { GetDIBits(screen, bitmap, 0, height as u32, Some(pixels.as_mut_ptr().cast()), &mut info, DIB_RGB_COLORS) };
        unsafe { ReleaseDC(None, screen) };
        if rows != height {
            return Err(E_FAIL.into());
        }
        pixels.chunks_exact_mut(4).for_each(|pixel| pixel.swap(0, 2));
        Ok(Self { width: width as u32, height: height as u32, pixels })
    }

    fn premultiply(mut self) -> Self {
        for pixel in self.pixels.chunks_exact_mut(4) {
            let alpha = u32::from(pixel[3]);
            pixel[..3].iter_mut().for_each(|channel| *channel = ((u32::from(*channel) * alpha + 127) / 255) as u8);
        }
        self
    }

    fn is_in_the_corner(&self) -> bool {
        let side = self.width as usize;
        self.pixels.chunks_exact(4).enumerate().all(|(place, pixel)| pixel[3] == 0 || (place % side).max(place / side) < side / 2)
    }
}

pub fn thumbnail(path: &str, side: i32, flags: i32) -> Result<Picture> {
    let item = item(path)?;
    if unsafe { item.GetAttributes(SFGAO_LINK)? }.contains(SFGAO_LINK) {
        return Err(E_FAIL.into());
    }
    let factory: IShellItemImageFactory = item.cast()?;
    let bitmap = unsafe { Owned::new(factory.GetImage(SIZE { cx: side, cy: side }, SIIGBF(flags))?) };
    Ok(Picture::read(*bitmap)?.premultiply())
}

fn listed(index: i32, list: u32) -> Result<Picture> {
    let list: IImageList = unsafe { SHGetImageList(list as i32)? };
    let icon = unsafe { Owned::new(list.GetIcon(index, ILD_TRANSPARENT.0)?) };
    let mut info = ICONINFO::default();
    let (color, _mask) = unsafe {
        GetIconInfo(*icon, &mut info)?;
        (Owned::new(info.hbmColor), Owned::new(info.hbmMask))
    };
    Ok(Picture::read(*color)?.premultiply())
}

pub fn icon(index: i32, side: u32) -> Result<Picture> {
    if side > 48 {
        let picture = listed(index, SHIL_JUMBO)?;
        if !picture.is_in_the_corner() {
            return Ok(picture);
        }
    }
    listed(index, SHIL_EXTRALARGE)
}
