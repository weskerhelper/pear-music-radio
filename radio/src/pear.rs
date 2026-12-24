//! Identify the Pear Desktop media session and its audio processes.
pub fn session_id(id: &str) -> bool {
    let id = id.to_ascii_lowercase();
    id.contains("pear-desktop") || id.contains("peardesktop")
        || id.contains("youtube-music") || id.contains("youtubemusic")
        || id == "youtube music" || id == "pear"
}

pub fn process_name(name: &str) -> bool {
    name.eq_ignore_ascii_case("YouTube Music.exe")
        || name.eq_ignore_ascii_case("pear-desktop.exe")
        || name.eq_ignore_ascii_case("Pear Desktop.exe")
}
