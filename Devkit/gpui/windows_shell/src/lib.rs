#![allow(unsafe_code)]

mod pictures;
pub mod resources;

pub use pictures::{Picture, icon, thumbnail};
use std::ffi::{c_void, OsStr};
use std::os::windows::ffi::OsStrExt;
use std::sync::LazyLock;
use windows::ApplicationModel::DataTransfer::DataTransferManager;
use windows::Win32::{
    Foundation::{E_INVALIDARG, HANDLE, HWND},
    Globalization::LCIDToLocaleName,
    Media::Audio::{Endpoints::IAudioEndpointVolume, IMMDeviceEnumerator, MMDeviceEnumerator, eConsole, eRender},
    Storage::{
        EnhancedStorage::PKEY_AppUserModel_ID,
        Packaging::Appx::{APPLICATION_USER_MODEL_ID_MAX_LENGTH, GetApplicationUserModelId},
    },
    System::Com::{CLSCTX_ALL, CoCreateInstance, CoIncrementMTAUsage, CoTaskMemFree as free},
    UI::Input::KeyboardAndMouse::{GetKeyboardLayout, GetKeyboardLayoutList, HKL},
    UI::Shell::{
        ASSOCF_INIT_IGNOREUNKNOWN, ASSOCF_IS_PROTOCOL, ASSOCSTR_PROGID, AssocQueryStringW, BHID_Transfer, FOLDERID_RecycleBinFolder, IDataTransferManagerInterop, IShellItem,
        ITransferSource, KF_FLAG_DEFAULT, PropertiesSystem::{IPropertyStore, SHGetPropertyStoreForWindow}, SEE_MASK_FLAG_NO_UI, SEE_MASK_IDLIST, SEE_MASK_NOASYNC, SHCreateItemFromParsingName, SHELLEXECUTEINFOW, SHGetIDListFromObject,
        SHGetKnownFolderItem, SIGDN_FILESYSPATH, ShellExecuteExW, TSF_NORMAL,
    },
    UI::WindowsAndMessaging::InternalGetWindowText,
};
use windows::core::{HSTRING, PWSTR, Result, factory};

#[link(name = "shell32")]
unsafe extern "system" {
    fn SHParseDisplayName(
        name: *const u16,
        bind_context: *mut c_void,
        pidl: *mut *mut c_void,
        attributes_in: u32,
        attributes_out: *mut u32,
    ) -> i32;
    fn SHOpenFolderAndSelectItems(
        folder: *const c_void,
        count: u32,
        items: *const *const c_void,
        flags: u32,
    ) -> i32;
}

#[link(name = "ole32")]
unsafe extern "system" {
    fn CoTaskMemFree(value: *mut c_void);
}

fn wide(path: &str) -> Vec<u16> {
    OsStr::new(path).encode_wide().chain(std::iter::once(0)).collect()
}

pub fn reveal(folder: &str, files: &[String]) -> bool {
    unsafe {
        let folder_wide = wide(folder);
        let mut folder_pidl: *mut c_void = std::ptr::null_mut();
        if SHParseDisplayName(
            folder_wide.as_ptr(),
            std::ptr::null_mut(),
            &mut folder_pidl,
            0,
            std::ptr::null_mut(),
        ) < 0
            || folder_pidl.is_null()
        {
            return false;
        }
        let mut allocated: Vec<*mut c_void> = Vec::new();
        let mut items: Vec<*const c_void> = Vec::new();
        for file in files {
            let file_wide = wide(file);
            let mut pidl: *mut c_void = std::ptr::null_mut();
            if SHParseDisplayName(
                file_wide.as_ptr(),
                std::ptr::null_mut(),
                &mut pidl,
                0,
                std::ptr::null_mut(),
            ) >= 0
                && !pidl.is_null()
            {
                allocated.push(pidl);
                items.push(pidl);
            }
        }
        let result = if items.is_empty() {
            SHOpenFolderAndSelectItems(folder_pidl, 0, std::ptr::null(), 0)
        } else {
            SHOpenFolderAndSelectItems(folder_pidl, items.len() as u32, items.as_ptr(), 0)
        };
        for pidl in allocated {
            CoTaskMemFree(pidl);
        }
        CoTaskMemFree(folder_pidl);
        result >= 0
    }
}

static APARTMENT: LazyLock<bool> = LazyLock::new(|| unsafe { CoIncrementMTAUsage() }.is_ok());

pub fn audible() -> Result<bool> {
    LazyLock::force(&APARTMENT);
    unsafe {
        let devices: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        let volume: IAudioEndpointVolume = devices.GetDefaultAudioEndpoint(eRender, eConsole)?.Activate(CLSCTX_ALL, None)?;
        Ok(!volume.GetMute()?.as_bool() && volume.GetMasterVolumeLevelScalar()? > 0.)
    }
}

fn item(path: &str) -> Result<IShellItem> {
    if path.split('\\').any(|name| name.ends_with(['.', ' '])) {
        return Err(E_INVALIDARG.into());
    }
    unsafe { SHCreateItemFromParsingName(&HSTRING::from(path), None) }
}

pub fn open(path: &str) -> Result<()> {
    unsafe {
        let list = SHGetIDListFromObject(&item(path)?)?;
        let opened = ShellExecuteExW(&mut SHELLEXECUTEINFOW {
            cbSize: size_of::<SHELLEXECUTEINFOW>() as u32,
            fMask: SEE_MASK_FLAG_NO_UI | SEE_MASK_IDLIST | SEE_MASK_NOASYNC,
            nShow: 1,
            lpIDList: list.cast(),
            ..Default::default()
        });
        free(Some(list.cast()));
        opened
    }
}

pub fn recycle(path: &str) -> Result<String> {
    unsafe {
        let item = item(path)?;
        let bin: IShellItem = SHGetKnownFolderItem(&FOLDERID_RecycleBinFolder, KF_FLAG_DEFAULT, None)?;
        let source: ITransferSource = item.GetParent()?.BindToHandler(None, &BHID_Transfer)?;
        let name = source.RecycleItem(&item, &bin, TSF_NORMAL.0 as u32)?.GetDisplayName(SIGDN_FILESYSPATH)?;
        let path = name.to_string();
        free(Some(name.0.cast()));
        Ok(path?)
    }
}

pub fn program(scheme: &str) -> Option<String> {
    let mut text = [0; 256];
    let mut length = text.len() as u32;
    let found = unsafe { AssocQueryStringW(ASSOCF_IS_PROTOCOL | ASSOCF_INIT_IGNOREUNKNOWN, ASSOCSTR_PROGID, &HSTRING::from(scheme), None, Some(PWSTR(text.as_mut_ptr())), &mut length) };
    (found.0 == 0).then(|| String::from_utf16_lossy(&text[..length as usize]).trim_end_matches('\0').to_owned())
}

pub fn process_app(process: u64) -> Option<String> {
    let mut text = [0; APPLICATION_USER_MODEL_ID_MAX_LENGTH as usize];
    let mut length = text.len() as u32;
    let found = unsafe { GetApplicationUserModelId(HANDLE(process as _), &mut length, Some(PWSTR(text.as_mut_ptr()))) };
    found.is_ok().then(|| String::from_utf16_lossy(&text[..length as usize]).trim_end_matches('\0').to_owned())
}

pub fn window_app(window: u64) -> Result<String> {
    LazyLock::force(&APARTMENT);
    let id = unsafe { SHGetPropertyStoreForWindow::<IPropertyStore>(HWND(window as _))?.GetValue(&PKEY_AppUserModel_ID)? };
    Ok(id.to_string())
}

pub fn window_title(window: u64) -> String {
    let mut text = [0; 1024];
    let length = unsafe { InternalGetWindowText(HWND(window as _), &mut text) };
    String::from_utf16_lossy(&text[..length as usize])
}

fn described(layout: HKL) -> (u64, String) {
    let handle = layout.0 as u64;
    let mut name = [0; 85];
    let length = unsafe { LCIDToLocaleName(handle as u32 & 0xffff, Some(&mut name), 0) };
    (handle, String::from_utf16_lossy(&name[..length as usize]).trim_end_matches('\0').to_owned())
}

pub fn layouts() -> Vec<(u64, String)> {
    let mut layouts = vec![HKL::default(); unsafe { GetKeyboardLayoutList(None) } as usize];
    let count = unsafe { GetKeyboardLayoutList(Some(&mut layouts)) };
    layouts.into_iter().take(count as usize).map(described).collect()
}

pub fn active_layout() -> (u64, String) {
    described(unsafe { GetKeyboardLayout(0) })
}

pub fn share_manager(window: u64) -> Result<DataTransferManager> {
    unsafe { factory::<DataTransferManager, IDataTransferManagerInterop>()?.GetForWindow(HWND(window as _)) }
}

pub fn show_share(window: u64) -> Result<()> {
    unsafe { factory::<DataTransferManager, IDataTransferManagerInterop>()?.ShowShareUIForWindow(HWND(window as _)) }
}
