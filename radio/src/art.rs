//! The song's album cover as the wheel icon (`album_art = true` in vi_radio.toml; off by default). The media session
//! gives Spotify's cover as a thumbnail stream; it is decoded, cropped to the middle square, scaled to 256x256 RGBA and
//! handed to icon.rs, which shows it in place of the Spotify icon. A song with no cover shows the Spotify icon.
//!
//! Spotify can update the thumbnail a moment after the title, so each song's cover is read at once and then several
//! times in its first seconds (FETCH_AT). A read only decodes when the thumbnail's bytes differ from the last decoded
//! (a few ms otherwise); a read that gives the cover already shown changes nothing.
use crate::log;
use std::sync::{mpsc, Arc, Mutex};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};
use windows::Graphics::Imaging::{
    BitmapAlphaMode, BitmapBounds, BitmapDecoder, BitmapInterpolationMode, BitmapPixelFormat, BitmapTransform,
    ColorManagementMode, ExifOrientationMode,
};
use windows::Media::Control::GlobalSystemMediaTransportControlsSessionMediaProperties as Props;
use windows::Storage::Streams::{DataReader, DataWriter, InMemoryRandomAccessStream, IRandomAccessStream};
use windows_core::Interface;

/// When a song's cover is read, after the song is seen. The last read decides "no cover".
const FETCH_AT: [Duration; 9] = [Duration::ZERO, Duration::from_millis(400), Duration::from_millis(800),
    Duration::from_millis(1200), Duration::from_millis(1600), Duration::from_millis(2000), Duration::from_millis(3000),
    Duration::from_millis(4500), Duration::from_secs(6)];
/// Thumbnails bigger than this are not decoded (Spotify's are about 300x300 JPEGs, tens of KB).
const MAX_STREAM: u64 = 16 << 20;
const MAX_SIDE: u32 = 8192;
const SIDE: u32 = crate::icon::W as u32;
const PHONE_SIDE: u32 = 512;
const PHONE_PIXELS: usize = PHONE_SIDE as usize * PHONE_SIDE as usize * 4;
// Phone art is separate from the wheel texture. Hold the current image until
// the new album lookup resolves; Pear's media thumbnail is the fallback.
struct PhoneArt {
    key: String,
    media: Option<(u64, Vec<u8>)>,
    selected: Option<(u64, Vec<u8>)>,
    selected_is_current: bool,
    lookup_done: bool,
}
static PHONE_ART: Mutex<PhoneArt> = Mutex::new(PhoneArt {
    key: String::new(), media: None, selected: None, selected_is_current: false, lookup_done: false,
});

fn phone_cover(art: &PhoneArt) -> Option<&(u64, Vec<u8>)> { art.selected.as_ref() }

#[no_mangle]
pub unsafe extern "system" fn vi_phone_cover_hd_hash() -> u64 {
    PHONE_ART.try_lock().ok().and_then(|art| phone_cover(&art).map(|(hash, _)| *hash)).unwrap_or(0)
}

#[no_mangle]
pub unsafe extern "system" fn vi_phone_cover_hd(out: *mut u8, cap: usize) -> u64 {
    if out.is_null() || cap < PHONE_PIXELS { return 0; }
    let Ok(art) = PHONE_ART.try_lock() else { return 0 };
    let Some((hash, pixels)) = phone_cover(&art) else { return 0 };
    if pixels.len() != PHONE_PIXELS { return 0; }
    std::ptr::copy_nonoverlapping(pixels.as_ptr(), out, PHONE_PIXELS);
    *hash
}

pub struct Art {
    on: bool,
    key: String,
    started: Option<Instant>,
    next: usize,           // the next FETCH_AT entry for this song
    last_err: String,
    decoded: Option<(u64, u64)>, // the last decoded thumbnail: hash of its bytes, hash of its pixels
    catalog_key: String,
    catalog: Option<CatalogLookup>,
}

struct CatalogQuery { key: String, title: String, artist: String, album: String, generation: u64 }
enum CatalogMessage { Song(CatalogQuery), Stop }
struct CatalogLookup {
    tx: mpsc::Sender<CatalogMessage>,
    generation: Arc<AtomicU64>,
    worker: Option<JoinHandle<()>>,
}

impl CatalogLookup {
    fn start() -> Self {
        let (tx, rx) = mpsc::channel();
        let generation = Arc::new(AtomicU64::new(0));
        let current = Arc::clone(&generation);
        let worker = std::thread::Builder::new().name("pear cover lookup".into()).spawn(move || {
            let mut last_api = Instant::now() - Duration::from_secs(3);
            while let Ok(mut message) = rx.recv() {
                while let Ok(newer) = rx.try_recv() { message = newer; }
                let CatalogMessage::Song(query) = message else { break };
                if current.load(Ordering::Acquire) != query.generation { continue; }
                let pixels = catalog_cover(&query, &current, &mut last_api);
                if current.load(Ordering::Acquire) == query.generation {
                    if let Ok(mut art) = PHONE_ART.lock() {
                        if art.key == query.key {
                            if let Some(pixels) = pixels {
                                art.selected = Some((hash(&pixels), pixels));
                                art.selected_is_current = true;
                            } else {
                                art.lookup_done = true;
                                if !art.selected_is_current {
                                    art.selected = art.media.clone();
                                    art.selected_is_current = art.selected.is_some();
                                }
                                log("art: no verified album cover; using Pear's media thumbnail");
                            }
                        }
                    }
                }
            }
        }).ok();
        Self { tx, generation, worker }
    }

    fn ask(&self, key: &str, title: &str, artist: &str, album: &str) {
        let generation = self.generation.fetch_add(1, Ordering::AcqRel) + 1;
        let _ = self.tx.send(CatalogMessage::Song(CatalogQuery {
            key: key.into(), title: title.into(), artist: artist.into(), album: album.into(), generation,
        }));
    }
}

impl Drop for CatalogLookup {
    fn drop(&mut self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
        let _ = self.tx.send(CatalogMessage::Stop);
        if let Some(worker) = self.worker.take() { let _ = worker.join(); }
    }
}

impl Art {
    pub fn new(on: bool) -> Self {
        if on { log("art: album_art = true: the wheel icon shows the song's album cover"); }
        Art { on, key: String::new(), started: None, next: 0, last_err: String::new(), decoded: None,
            catalog_key: String::new(), catalog: if on { Some(CatalogLookup::start()) } else { None } }
    }

    /// A read is due now (the link loop wakes up for it). Only in the song's read window: a tick that never gets to
    /// tick() (Spotify closed) does not keep the loop awake after it.
    pub fn due(&self) -> bool {
        self.on && self.started.is_some_and(|s| self.next < FETCH_AT.len() && s.elapsed() >= FETCH_AT[self.next]
            && s.elapsed() < FETCH_AT[FETCH_AT.len() - 1] + Duration::from_secs(1))
    }

    /// Each link tick with the song's media properties (`key`: loud::key of the song).
    pub fn tick(&mut self, props: &Props, key: &str, title: &str, artist: &str, album: &str) {
        if !self.on { return; }
        if key != self.key {
            self.key = key.to_string();
            self.started = Some(Instant::now());
            self.next = 0;
            if let Ok(mut art) = PHONE_ART.lock() {
                art.key = key.into(); art.media = None; art.selected_is_current = false; art.lookup_done = false;
            }
        }
        if key != self.catalog_key && !title.is_empty() && !artist.is_empty() {
            self.catalog_key = key.into();
            if let Some(catalog) = &self.catalog { catalog.ask(key, title, artist, album); }
        }
        if title.is_empty() || artist.is_empty() || self.catalog.is_none() {
            if let Ok(mut art) = PHONE_ART.try_lock() {
                if art.key == key { art.lookup_done = true; }
            }
        }
        let Some(start) = self.started else { return };
        if self.next >= FETCH_AT.len() || start.elapsed() < FETCH_AT[self.next] { return; }
        // skip reads that are already late (a stalled tick): one read now stands for them
        while self.next + 1 < FETCH_AT.len() && start.elapsed() >= FETCH_AT[self.next + 1] { self.next += 1; }
        let last = self.next + 1 == FETCH_AT.len();
        self.next += 1;
        // compared with what the wheel shows or is about to (icon.rs): a cover it could not make is asked for again
        let none = |last: bool| if last {
            if crate::icon::art_target().is_some() { crate::icon::show_art(None); }
        };
        let r = thumbnail(props).and_then(|t| match t {
            None => Ok(None),
            Some((raw, stream)) => {
                // the same bytes as the last decode, and that cover on the wheel: nothing to do
                let phone_missing = PHONE_ART.try_lock().is_ok_and(|art| art.key == key && art.media.is_none());
                if !phone_missing && self.decoded.is_some_and(|(r, p)| r == raw && crate::icon::art_target() == Some(p)) {
                    return Ok(Some(None));
                }
                let wheel = decode(&stream, true)?;
                let phone = if wheel.is_some() { decode_sized(&stream, true, PHONE_SIDE).ok().flatten() } else { None };
                Ok(wheel.map(|px| Some((raw, px, phone))))
            }
        });
        match r {
            Ok(Some(Some((raw, px, phone)))) => {
                let h = hash(&px);
                self.decoded = Some((raw, h));
                if let Ok(mut art) = PHONE_ART.lock() {
                    if art.key == key {
                        art.media = phone.map(|pixels| (h, pixels));
                        if let Some(media) = &art.media {
                            // On the first song there is no older image to hold.
                            // After a failed lookup, show the latest Pear image once.
                            if art.selected.is_none() || (art.lookup_done && !art.selected_is_current) {
                                art.selected = Some(media.clone());
                                art.selected_is_current = true;
                            }
                        }
                    }
                }
                if crate::icon::art_target() != Some(h) { crate::icon::show_art(Some((h, px))); }
            }
            Ok(Some(None)) => {}
            Ok(None) => none(last),
            Err(e) => {
                let s = format!("{e}");
                if s != self.last_err { log(&format!("art: cover not read: {s}")); self.last_err = s; }
                none(last);
            }
        }
    }
}

/// The session's thumbnail: a hash of its bytes and the stream (None: the song has no cover).
fn thumbnail(props: &Props) -> windows::core::Result<Option<(u64, IRandomAccessStream)>> {
    let Ok(thumb) = props.Thumbnail() else { return Ok(None) }; // no thumbnail: the call fails or gives null
    let stream = thumb.OpenReadAsync()?.join()?;
    let size = stream.Size()?;
    if size == 0 { return Ok(None); }
    if size > MAX_STREAM { return Err(windows::core::Error::new(windows::core::HRESULT(0x8007000Eu32 as i32), "thumbnail too big")); }
    let reader = DataReader::CreateDataReader(&stream.GetInputStreamAt(0)?)?;
    let n = reader.LoadAsync(size as u32)?.join()?;
    let mut bytes = vec![0u8; n as usize];
    reader.ReadBytes(&mut bytes)?;
    let _ = reader.DetachStream(); // the reader must not close the stream when it goes
    let mut h: u64 = 0xcbf29ce484222325;
    for &b in &bytes { h = (h ^ b as u64).wrapping_mul(0x100000001b3); }
    Ok(Some((h, stream.cast()?)))
}

/// Decode the built-in station PNG on the calling thread, preserving its transparency.
/// The startup thread does not otherwise use COM; balance our initialization after all WinRT objects drop.
pub(crate) fn decode_icon(bytes: &[u8]) -> windows::core::Result<Option<Vec<u8>>> {
    use windows::Win32::System::Com::{CoIncrementMTAUsage, CoInitializeEx, CoUninitialize, COINIT_MULTITHREADED};
    // The process's MTA kept for good (the cookie is never given back). Where this thread's CoUninitialize below is the
    // MTA's last, COM tears it down while the decoder's own thread-pool work may still run: the unit test crashed so on
    // a PC without another COM user (#30). In the game other threads keep the MTA anyway.
    static KEEP_MTA: std::sync::Once = std::sync::Once::new();
    KEEP_MTA.call_once(|| unsafe { let _ = CoIncrementMTAUsage(); });
    let initialized = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
    if initialized == windows::Win32::Foundation::RPC_E_CHANGED_MODE {
        // A development caller may already be STA. Keep its apartment and decode on a fresh MTA worker instead.
        let failed = |message: String| windows::core::Error::new(windows::core::HRESULT(0x80004005u32 as i32), message);
        return std::thread::scope(|scope| {
            let worker = std::thread::Builder::new().name("icon decode".to_string())
                .spawn_scoped(scope, || decode_icon(bytes)).map_err(|e| failed(format!("icon worker: {e}")))?;
            worker.join().map_err(|_| failed("icon worker panicked".to_string()))?
        });
    }
    initialized.ok()?;
    struct Apartment;
    impl Drop for Apartment { fn drop(&mut self) { unsafe { CoUninitialize(); } } }
    let _apartment = Apartment;
    let stream = InMemoryRandomAccessStream::new()?;
    let writer = DataWriter::CreateDataWriter(&stream)?;
    writer.WriteBytes(bytes)?;
    writer.StoreAsync()?.join()?;
    writer.DetachStream()?;
    decode(&stream.cast()?, false)
}

/// A picture as 256x256 RGBA8, row-major (None: no usable picture).
fn decode(stream: &IRandomAccessStream, opaque: bool) -> windows::core::Result<Option<Vec<u8>>> {
    decode_sized(stream, opaque, SIDE)
}

fn decode_sized(stream: &IRandomAccessStream, opaque: bool, side: u32) -> windows::core::Result<Option<Vec<u8>>> {
    stream.Seek(0)?;
    let dec = BitmapDecoder::CreateAsync(stream)?.join()?;
    let (w, h) = (dec.PixelWidth()?, dec.PixelHeight()?);
    // a strip (wider than 4:1) is no cover; its scaled size would also be huge
    if w == 0 || h == 0 || w > MAX_SIDE || h > MAX_SIDE || w.max(h) > 4 * w.min(h) { return Ok(None); }
    if side == PHONE_SIDE { log(&format!("art: media thumbnail {w}x{h}; phone copy {side}x{side}")); }
    let (sw, sh, x, y) = crop_sized(w, h, side);
    let t = BitmapTransform::new()?;
    t.SetScaledWidth(sw)?;
    t.SetScaledHeight(sh)?;
    t.SetInterpolationMode(BitmapInterpolationMode::Fant)?;
    t.SetBounds(BitmapBounds { X: x, Y: y, Width: side, Height: side })?;
    let data = dec.GetPixelDataTransformedAsync(BitmapPixelFormat::Rgba8, BitmapAlphaMode::Straight, &t,
                                                ExifOrientationMode::IgnoreExifOrientation, ColorManagementMode::DoNotColorManage)?
        .join()?.DetachPixelData()?;
    if data.len() != side as usize * side as usize * 4 { return Ok(None); }
    let mut px = data.to_vec();
    if opaque { for a in px.iter_mut().skip(3).step_by(4) { *a = 255; } } // album covers stay opaque
    Ok(Some(px))
}

/// Scale (w, h) so the short side is SIDE, and the middle SIDE x SIDE square of that: (scaled w, scaled h, x, y).
fn crop(w: u32, h: u32) -> (u32, u32, u32, u32) {
    crop_sized(w, h, SIDE)
}

fn crop_sized(w: u32, h: u32, side: u32) -> (u32, u32, u32, u32) {
    let short = w.min(h) as u64;
    let sw = ((w as u64 * side as u64 + short / 2) / short).max(side as u64) as u32;
    let sh = ((h as u64 * side as u64 + short / 2) / short).max(side as u64) as u32;
    (sw, sh, (sw - side) / 2, (sh - side) / 2)
}

fn hash(px: &[u8]) -> u64 {
    // FNV-1a over every 4th pixel: enough to tell covers apart
    let mut h: u64 = 0xcbf29ce484222325;
    for c in px.chunks_exact(16) { for &b in &c[..3] { h = (h ^ b as u64).wrapping_mul(0x100000001b3); } }
    h
}

// TheAudioDB's public API identifies the song's album and supplies that
// album's cover. Network and image decoding stay off the game tick. Only
// original album images with at least 500 source pixels are used.
fn catalog_cover(query: &CatalogQuery, generation: &AtomicU64, last_api: &mut Instant) -> Option<Vec<u8>> {
    use windows::Win32::System::Com::{CoInitializeEx, CoUninitialize, COINIT_MULTITHREADED};
    let com = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
    if com.is_err() { return None; }
    struct Apartment;
    impl Drop for Apartment { fn drop(&mut self) { unsafe { CoUninitialize(); } } }
    let _apartment = Apartment;

    let album = if query.album.is_empty() {
        let path = format!("/api/v1/json/123/searchtrack.php?s={}&t={}", url_encode(&query.artist), url_encode(&query.title));
        let data = api_json(&path, query.generation, generation, last_api)?;
        matching_track_album(&data, &query.title, &query.artist)?
    } else { query.album.clone() };
    if generation.load(Ordering::Acquire) != query.generation { return None; }
    if album.is_empty() { return None; }
    let path = format!("/api/v1/json/123/searchalbum.php?s={}&a={}", url_encode(&query.artist), url_encode(&album));
    let data = api_json(&path, query.generation, generation, last_api)?;
    let url = matching_album(&data, &album, &query.artist)?;
    let pixels = catalog_image(&url)?;
    log("art: verified 500px+ album cover for the phone");
    Some(pixels)
}

fn api_json(path: &str, wanted: u64, generation: &AtomicU64, last_api: &mut Instant) -> Option<Vec<u8>> {
    if let Some(wait) = Duration::from_millis(2100).checked_sub(last_api.elapsed()) {
        std::thread::sleep(wait);
    }
    if generation.load(Ordering::Acquire) != wanted { return None; }
    *last_api = Instant::now();
    http_get("www.theaudiodb.com", path, 256_000)
}

fn normalized(s: &str) -> String { s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect() }

fn matching_track_album(json: &[u8], title: &str, artist: &str) -> Option<String> {
    let data = serde_json::from_slice::<serde_json::Value>(json).ok()?;
    let tracks = data.get("track")?.as_array()?;
    for track in tracks {
        let field = |key| track.get(key).and_then(|v| v.as_str()).unwrap_or("");
        if normalized(field("strTrack")) == normalized(title) && normalized(field("strArtist")) == normalized(artist) {
            return Some(field("strAlbum").to_owned()).filter(|v| !v.is_empty());
        }
    }
    None
}

fn matching_album(json: &[u8], album: &str, artist: &str) -> Option<String> {
    let data = serde_json::from_slice::<serde_json::Value>(json).ok()?;
    let albums = data.get("album")?.as_array()?;
    for item in albums {
        let field = |key| item.get(key).and_then(|v| v.as_str()).unwrap_or("");
        if normalized(field("strAlbum")) == normalized(album) && normalized(field("strArtist")) == normalized(artist) {
            return Some(field("strAlbumThumb").to_owned()).filter(|v| !v.is_empty());
        }
    }
    None
}

fn catalog_path(url: &str) -> Option<&str> {
    let path = url.strip_prefix("https://r2.theaudiodb.com/")?;
    if !path.starts_with("images/media/album/thumb/") || !(path.ends_with(".jpg") || path.ends_with(".png")) { return None; }
    if path.split('/').any(|part| part == "." || part == "..") { return None; }
    if !path.bytes().all(|b| b.is_ascii_alphanumeric() || b"/-_.".contains(&b)) { return None; }
    Some(path)
}

fn catalog_image(url: &str) -> Option<Vec<u8>> {
    let path = catalog_path(url)?;
    let bytes = http_get("r2.theaudiodb.com", &format!("/{path}"), 2_000_000)?;
    decode_catalog_bytes(&bytes)
}

fn url_encode(s: &str) -> String {
    let mut out = String::new();
    for byte in s.bytes() {
        if byte.is_ascii_alphanumeric() || b"-_.~".contains(&byte) { out.push(byte as char); }
        else { out.push_str(&format!("%{byte:02X}")); }
    }
    out
}

fn http_get(host: &str, path: &str, limit: usize) -> Option<Vec<u8>> {
    use windows::core::{w, PCWSTR};
    use windows::Win32::Networking::WinHttp::*;
    use std::ffi::c_void;
    struct Handle(*mut c_void);
    impl Drop for Handle { fn drop(&mut self) { if !self.0.is_null() { unsafe { let _ = WinHttpCloseHandle(self.0); } } } }
    let wide_host: Vec<u16> = host.encode_utf16().chain(std::iter::once(0)).collect();
    let wide_path: Vec<u16> = path.encode_utf16().chain(std::iter::once(0)).collect();
    unsafe {
        let session = Handle(WinHttpOpen(w!("PearMusicRadio/0.4.1 (+https://github.com/weskerhelper/pear-music-radio)"),
            WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, PCWSTR::null(), PCWSTR::null(), 0));
        if session.0.is_null() { return None; }
        let _ = WinHttpSetTimeouts(session.0, 3000, 3000, 3000, 3000);
        let connection = Handle(WinHttpConnect(session.0, PCWSTR(wide_host.as_ptr()), 443, 0));
        if connection.0.is_null() { return None; }
        let request = Handle(WinHttpOpenRequest(connection.0, w!("GET"), PCWSTR(wide_path.as_ptr()),
            PCWSTR::null(), PCWSTR::null(), std::ptr::null(), WINHTTP_FLAG_SECURE));
        if request.0.is_null() { return None; }
        WinHttpSendRequest(request.0, None, None, 0, 0, 0).ok()?;
        WinHttpReceiveResponse(request.0, std::ptr::null_mut()).ok()?;
        let mut status = 0u32;
        let mut size = std::mem::size_of_val(&status) as u32;
        let mut index = 0u32;
        WinHttpQueryHeaders(request.0, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            PCWSTR::null(), Some((&mut status as *mut u32).cast()), &mut size, &mut index).ok()?;
        if status != 200 { return None; }
        let mut body = Vec::new();
        let mut chunk = [0u8; 8192];
        loop {
            let mut got = 0u32;
            WinHttpReadData(request.0, chunk.as_mut_ptr().cast(), chunk.len() as u32, &mut got).ok()?;
            if got == 0 { break; }
            if body.len() + got as usize > limit { return None; }
            body.extend_from_slice(&chunk[..got as usize]);
        }
        Some(body)
    }
}

fn decode_catalog_bytes(bytes: &[u8]) -> Option<Vec<u8>> {
    let stream = InMemoryRandomAccessStream::new().ok()?;
    let writer = DataWriter::CreateDataWriter(&stream).ok()?;
    writer.WriteBytes(bytes).ok()?;
    writer.StoreAsync().ok()?.join().ok()?;
    writer.DetachStream().ok()?;
    let dec = BitmapDecoder::CreateAsync(&stream).ok()?.join().ok()?;
    let (w, h) = (dec.PixelWidth().ok()?, dec.PixelHeight().ok()?);
    if w.min(h) < 500 || w.max(h) > w.min(h) * 5 / 4 { return None; }
    decode_sized(&stream.cast().ok()?, true, PHONE_SIDE).ok().flatten()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_icon_from_sta() {
        use windows::Win32::System::Com::{CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED};
        unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok().unwrap(); }
        struct Apartment;
        impl Drop for Apartment { fn drop(&mut self) { unsafe { CoUninitialize(); } } }
        let _apartment = Apartment;
        let pixels = decode_icon(include_bytes!("../assets/icon.png")).unwrap().unwrap();
        assert_eq!(pixels.len(), crate::icon::PIXELS);
        // The helper must leave the caller's STA initialized, without changing its apartment.
        assert_eq!(unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED) }, windows::core::HRESULT(1));
        unsafe { CoUninitialize(); }
    }

    #[test]
    fn crops_to_the_middle_square() {
        assert_eq!(crop(300, 300), (256, 256, 0, 0));
        assert_eq!(crop(640, 640), (256, 256, 0, 0));
        assert_eq!(crop(600, 300), (512, 256, 128, 0));
        assert_eq!(crop(300, 400), (256, 341, 0, 42));
        assert_eq!(crop(1, 1), (256, 256, 0, 0));
        assert_eq!(crop(8192, 2048), (1024, 256, 384, 0));
        assert_eq!(crop_sized(600, 300, PHONE_SIDE), (1024, 512, 256, 0));
    }

    #[test]
    fn hash_tells_covers_apart() {
        let a = vec![0u8; crate::icon::PIXELS];
        let mut b = a.clone(); b[0] = 1;
        assert_ne!(hash(&a), hash(&b));
        assert_eq!(hash(&a), hash(&a.clone()));
    }

    #[test]
    fn catalog_match_and_image_host() {
        let track = br#"{"track":[{"strTrack":"Misery Business","strArtist":"Paramore","strAlbum":"RIOT!",
            "strTrackThumb":"https://r2.theaudiodb.com/images/media/track/thumb/cover.jpg"}]}"#;
        assert_eq!(matching_track_album(track, "Misery Business", "Paramore"), Some("RIOT!".into()));
        assert_eq!(matching_track_album(track, "Other Song", "Paramore"), None);
        assert_eq!(catalog_path("https://r2.theaudiodb.com/images/media/track/thumb/cover.jpg"), None);
        assert_eq!(catalog_path("https://r2.theaudiodb.com/images/media/album/thumb/cover.jpg"),
            Some("images/media/album/thumb/cover.jpg"));
        assert_eq!(catalog_path("https://elsewhere.invalid/images/media/track/thumb/cover.jpg"), None);
        assert_eq!(catalog_path("https://r2.theaudiodb.com/images/media/../cover.jpg"), None);
        assert_eq!(url_encode("A & B"), "A%20%26%20B");
    }

    #[test]
    #[ignore]
    fn live_catalog_cover() {
        let generation = AtomicU64::new(1);
        let query = CatalogQuery { key: "test".into(), title: "My Humps".into(),
            artist: "The Black Eyed Peas".into(), album: String::new(), generation: 1 };
        let pixels = catalog_cover(&query, &generation, &mut (Instant::now() - Duration::from_secs(3)))
            .expect("verified 500px+ image");
        assert_eq!(pixels.len(), PHONE_PIXELS);
    }

}

/// Live check (not in the game): VI_ART_OUT=<file> cargo test --lib art::live -- --ignored --nocapture
/// writes the current Spotify song's cover as 256x256 RGBA.
#[cfg(test)]
mod live {
    #[test]
    #[ignore]
    fn current_cover() {
        use windows::Media::Control::GlobalSystemMediaTransportControlsSessionManager as Manager;
        let mgr = Manager::RequestAsync().unwrap().join().unwrap();
        let sessions = mgr.GetSessions().unwrap();
        for i in 0..sessions.Size().unwrap() {
            let s = sessions.GetAt(i).unwrap();
            if !s.SourceAppUserModelId().unwrap().to_string().to_lowercase().contains("spotify") { continue; }
            let p = s.TryGetMediaPropertiesAsync().unwrap().join().unwrap();
            let t0 = std::time::Instant::now();
            let (raw, stream) = super::thumbnail(&p).unwrap().expect("a thumbnail");
            let t1 = t0.elapsed();
            let px = super::decode(&stream, true).unwrap();
            println!("{} / {}: bytes hash {raw:#x} read in {t1:?}; {:?} decoded in {:?}", p.Title().unwrap(), p.Artist().unwrap(),
                     px.as_ref().map(|v| v.len()), t0.elapsed() - t1);
            let (raw2, _) = super::thumbnail(&p).unwrap().unwrap();
            assert_eq!(raw, raw2, "the same thumbnail reads the same");
            if let (Some(px), Ok(out)) = (px, std::env::var("VI_ART_OUT")) { std::fs::write(out, px).unwrap(); }
            return;
        }
        println!("Spotify not running");
    }
}
