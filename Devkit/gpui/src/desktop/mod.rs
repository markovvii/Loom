mod access;
#[cfg(target_os = "linux")]
mod activation;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod audio;
#[cfg(any(target_os = "linux", target_os = "windows"))]
mod camera;
#[cfg(target_os = "windows")]
mod appearance;
#[cfg(target_os = "windows")]
mod capabilities;
#[cfg(target_os = "windows")]
mod clipboard;
#[cfg(target_os = "windows")]
mod dialogs;
#[cfg(target_os = "windows")]
mod displays;
mod backdrop;
mod blend;
mod drops;
#[cfg(any(target_os = "windows", test))]
mod badge;
mod blur;
mod field;
#[cfg(target_os = "linux")]
mod files;
mod glass;
mod glide;
mod group;
mod idle;
#[cfg(target_os = "linux")]
mod keyboard;
#[cfg(target_os = "linux")]
mod launcher;
#[cfg(target_os = "windows")]
mod layouts;
#[cfg(feature = "capture")]
mod lifecycle;
mod loom_shader;
mod media;
#[cfg(target_os = "linux")]
mod monitors;
#[cfg(target_os = "windows")]
mod network;
#[cfg(target_os = "linux")]
mod parent;
mod passes;
#[cfg(target_os = "linux")]
mod pasteboard;
#[cfg(target_os = "windows")]
mod pictures;
mod pinch;
mod pointer;
#[cfg(target_os = "linux")]
mod notifications;
#[cfg(target_os = "windows")]
mod notify_icon;
#[cfg(target_os = "linux")]
mod player;
#[cfg(target_os = "linux")]
mod programs;
#[cfg(target_os = "linux")]
mod portal;
#[cfg(target_os = "linux")]
mod power;
#[cfg(target_os = "linux")]
mod previewer;
#[cfg(target_os = "windows")]
mod processes;
#[cfg(target_os = "windows")]
mod protection;
#[cfg(target_os = "windows")]
mod resources;
mod scroll;
#[cfg(target_os = "linux")]
mod search;
#[cfg(target_os = "linux")]
mod secrets;
mod shade;
mod shader;
#[cfg(target_os = "windows")]
mod share;
mod shield;
mod silhouette;
#[cfg(target_os = "linux")]
mod sound_player;
#[cfg(target_os = "windows")]
mod sounds;
mod stage;
mod surface;
#[cfg(target_os = "windows")]
mod taskbar;
mod text;
#[cfg(target_os = "linux")]
mod thumbnails;
#[cfg(target_os = "windows")]
mod toasts;
#[cfg(target_os = "windows")]
mod trace;
#[cfg(target_os = "linux")]
mod tray;
mod turn;
#[cfg(target_os = "windows")]
mod transport;
mod window;
#[cfg(target_os = "windows")]
mod window_handle;
#[cfg(target_os = "windows")]
mod workspace;

#[cfg(feature = "capture")]
pub fn surface_lifecycle() -> bool {
    lifecycle::check()
}
