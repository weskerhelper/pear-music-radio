#include <windows.h>
#include <cstdio>
#include <cstring>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>
#include <winhttp.h>
#include "../third_party/vise.h"
#pragma comment(lib, "winhttp.lib")

namespace {
const vise_host_api_v1* host = nullptr;
vise_handle_t tick{}, command_sub{}, hud{}, key_sub{};
using Command = unsigned (WINAPI*)(unsigned);
using Status = size_t (WINAPI*)(char*, size_t);
using Cover = unsigned long long (WINAPI*)(unsigned char*, size_t);
using CoverHash = unsigned long long (WINAPI*)();
using PhoneOpen = void (WINAPI*)(unsigned);
using PromptValue = unsigned (WINAPI*)();
using PadActivity = unsigned long long (WINAPI*)();
using WheelHint = unsigned (WINAPI*)();
using VolumeStep = unsigned (WINAPI*)(unsigned);
Command command = nullptr;
Status status = nullptr;
Cover cover = nullptr;
CoverHash cover_hash = nullptr;
Cover cover_hd = nullptr;
CoverHash cover_hd_hash = nullptr;
PhoneOpen phone_open = nullptr;
PromptValue pad_kind = nullptr, prompt_override = nullptr;
PadActivity pad_activity = nullptr;
WheelHint wheel_hint = nullptr;
WheelHint volume_state = nullptr;
VolumeStep volume_step = nullptr;
bool volume_shown = false;
std::atomic<unsigned> newer_version{0};
HANDLE update_worker = nullptr;
constexpr unsigned installed_version = 400; // v0.4.0; raise with each published build

DWORD WINAPI check_release(void*) {
    HINTERNET session = WinHttpOpen(L"PearMusic/0.4.0", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
        WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) return 0;
    WinHttpSetTimeouts(session, 3000, 3000, 3000, 3000);
    HINTERNET connection = WinHttpConnect(session, L"api.github.com", INTERNET_DEFAULT_HTTPS_PORT, 0);
    HINTERNET request = connection ? WinHttpOpenRequest(connection, L"GET",
        L"/repos/weskerhelper/pear-music-radio/releases/latest", nullptr,
        WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE) : nullptr;
    if (request) {
        const wchar_t* headers = L"Accept: application/vnd.github+json\r\nX-GitHub-Api-Version: 2022-11-28";
        if (WinHttpSendRequest(request, headers, -1, nullptr, 0, 0, 0) && WinHttpReceiveResponse(request, nullptr)) {
            DWORD status = 0, size = sizeof(status);
            if (WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                    WINHTTP_HEADER_NAME_BY_INDEX, &status, &size, WINHTTP_NO_HEADER_INDEX) && status == 200) {
                std::string body;
                char chunk[2048];
                DWORD got = 0;
                while (body.size() < 65536 && WinHttpReadData(request, chunk, sizeof(chunk), &got) && got) {
                    body.append(chunk, got);
                }
                const auto key = body.find("\"tag_name\"");
                if (key != std::string::npos) {
                    const auto quote = body.find('"', body.find(':', key) + 1);
                    if (quote != std::string::npos) {
                        unsigned major = 0, minor = 0, patch = 0;
                        char tail = 0;
                        if (std::sscanf(body.c_str() + quote + 1, "v%u.%u.%u%c", &major, &minor, &patch, &tail) == 4 &&
                            tail == '"' && major < 100 && minor < 100 && patch < 100) {
                            const unsigned found = major * 10000 + minor * 100 + patch;
                            if (found > installed_version) newer_version.store(found);
                        }
                    }
                }
            }
        }
        WinHttpCloseHandle(request);
    }
    if (connection) WinHttpCloseHandle(connection);
    WinHttpCloseHandle(session);
    return 0;
}
bool wheel_hint_shown = false;
std::atomic<bool> open{false};
std::atomic<unsigned> active_input{0}; // 0 unknown, 1 Xbox, 2 PlayStation, 3 keyboard, 4 generic pad
std::atomic<unsigned long long> keyboard_at{0}, pad_event_at{0};
double elapsed = 0;
SRWLOCK state_lock = SRWLOCK_INIT;
char title[256] = "Open Pear and start a playlist once";
char artist[256] = "";
bool playing = false;
bool has_cover = false;
bool phone_visible = false;
float phone_x = 0, phone_y = 0, phone_w = 0, phone_h = 0;
unsigned long long sent_cover = ~0ULL;
unsigned sent_side = 0;
unsigned char pending_rgba[256*256*4]{};
unsigned char pending_rgba_hd[512*512*4]{};
unsigned char cover_rgba[256*256*4]{};
unsigned long long uploaded_cover = ~0ULL;
uint32_t canvas_id = 0;
// Prefix of ViseUiDrawBridge through the live-canvas functions.
struct UiBridge {
    uint32_t size; void* ctx;
    void* earlier[20];
    uint32_t (VISE_CALL* create_canvas)(void*, uint32_t, uint32_t);
    int (VISE_CALL* update_canvas)(void*, uint32_t, const uint8_t*, size_t, uint32_t);
    int (VISE_CALL* draw_canvas)(void*, uint32_t, float, float, float, float, float, float, float, float);
    void (VISE_CALL* destroy_canvas)(void*, uint32_t);
    void* get_viewport_size;
    void (VISE_CALL* push_clip_rect)(void*, float, float, float, float);
    void (VISE_CALL* pop_clip_rect)(void*);
    void* later[3];
    void (VISE_CALL* draw_text_px)(void*, float, float, const char*, float, int32_t,
                                    float, float, float, float, int32_t);
};
UiBridge ui{};
bool ui_checked = false;
void bind_ui() {
    if (ui_checked) return;
    ui_checked = true;
    HMODULE core = GetModuleHandleW(L"vise_core.dll");
    if (!core) return;
    using GetBridge = int (VISE_CALL*)(void*, uint32_t);
    const auto get_bridge = reinterpret_cast<GetBridge>(GetProcAddress(core, "vise_core_get_ui_bridge"));
    if (!get_bridge || !get_bridge(&ui, sizeof(ui)) ||
        ui.size < offsetof(UiBridge, destroy_canvas) + sizeof(ui.destroy_canvas) ||
        !ui.create_canvas || !ui.update_canvas || !ui.draw_canvas || !ui.destroy_canvas) {
        ui = {};
    }
}
unsigned long long position_ms = 0, duration_ms = 0;
vise_str_view_t view(const char* s) { return {s, std::strlen(s)}; }
bool save_phone_cover(unsigned long long hash, const unsigned char* rgba, uint32_t width) {
    wchar_t module_path[MAX_PATH]{};
    const auto module = GetModuleHandleW(L"pear_phone_bridge.asi");
    const auto length = module ? GetModuleFileNameW(module, module_path, MAX_PATH) : 0;
    if (!length || length >= MAX_PATH) return false;
    std::wstring root(module_path, length);
    auto slash = root.find_last_of(L"\\/");
    if (slash == std::wstring::npos) return false;
    root.resize(slash); // plugins
    slash = root.find_last_of(L"\\/");
    if (slash == std::wstring::npos) return false;
    root.resize(slash); // launcher folder
    wchar_t filename[40]{};
    std::swprintf(filename, 40, width == 512 ? L"cover-hd-%016llx.bmp" : L"cover-%016llx.bmp", hash);
    const auto path = root + L"\\scripts\\pear_phone\\" + filename;
    if (GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES) return true;

    if (width != 256 && width != 512) return false;
    const uint32_t height = width, stride = width * 3;
    const uint32_t size = 54 + stride * height;
    std::vector<unsigned char> bmp(size, 0);
    auto put16 = [&](size_t offset, uint16_t v) {
        bmp[offset] = static_cast<unsigned char>(v);
        bmp[offset + 1] = static_cast<unsigned char>(v >> 8);
    };
    auto put32 = [&](size_t offset, uint32_t v) {
        for (int i = 0; i < 4; ++i) bmp[offset + i] = static_cast<unsigned char>(v >> (8 * i));
    };
    bmp[0] = 'B'; bmp[1] = 'M'; put32(2, size); put32(10, 54);
    put32(14, 40); put32(18, width); put32(22, height);
    put16(26, 1); put16(28, 24); put32(34, stride * height);
    for (uint32_t y = 0; y < height; ++y) {
        const auto* source = rgba + (height - 1 - y) * width * 4;
        auto* dest = bmp.data() + 54 + y * stride;
        for (uint32_t x = 0; x < width; ++x) {
            dest[x * 3] = source[x * 4 + 2];
            dest[x * 3 + 1] = source[x * 4 + 1];
            dest[x * 3 + 2] = source[x * 4];
        }
    }
    const auto temporary = path + L".tmp";
    const auto file = CreateFileW(temporary.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                                  FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    const bool saved = WriteFile(file, bmp.data(), size, &written, nullptr) && written == size;
    CloseHandle(file);
    if (!saved || !MoveFileExW(temporary.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING)) {
        DeleteFileW(temporary.c_str());
        return false;
    }
    return true;
}
void preview(const char* source, char* out, size_t cap, size_t max_bytes) {
    const size_t length = std::strlen(source);
    size_t n = length < max_bytes ? length : max_bytes;
    if (n < length) while (n && (static_cast<unsigned char>(source[n]) & 0xC0) == 0x80) --n;
    if (n + 4 > cap) n = cap - 4;
    std::memcpy(out, source, n);
    if (n < length) { std::memcpy(out+n,"...",3); n += 3; }
    out[n] = 0;
}
void field(const char* json, const char* key, char* out, size_t cap) {
    char needle[64]; std::snprintf(needle, sizeof(needle), "\"%s\":\"", key);
    const char* p = std::strstr(json, needle);
    if (!p) return;
    p += std::strlen(needle);
    size_t n = 0;
    while (*p && *p != '"' && n + 1 < cap) {
        if (*p == '\\' && p[1]) ++p;
        out[n++] = *p++;
    }
    out[n] = 0;
}

void bind_radio() {
    if (command && status) return;
    HMODULE mod = GetModuleHandleW(L"ytm_pear_radio.asi");
    if (!mod) return;
    command = reinterpret_cast<Command>(GetProcAddress(mod, "vi_phone_command"));
    status = reinterpret_cast<Status>(GetProcAddress(mod, "vi_phone_status"));
    cover = reinterpret_cast<Cover>(GetProcAddress(mod, "vi_phone_cover"));
    cover_hash = reinterpret_cast<CoverHash>(GetProcAddress(mod, "vi_phone_cover_hash"));
    cover_hd = reinterpret_cast<Cover>(GetProcAddress(mod, "vi_phone_cover_hd"));
    cover_hd_hash = reinterpret_cast<CoverHash>(GetProcAddress(mod, "vi_phone_cover_hd_hash"));
    phone_open = reinterpret_cast<PhoneOpen>(GetProcAddress(mod, "vi_phone_open"));
    pad_kind = reinterpret_cast<PromptValue>(GetProcAddress(mod, "vi_phone_pad_kind"));
    prompt_override = reinterpret_cast<PromptValue>(GetProcAddress(mod, "vi_phone_prompt_override"));
    pad_activity = reinterpret_cast<PadActivity>(GetProcAddress(mod, "vi_phone_pad_activity_ms"));
    wheel_hint = reinterpret_cast<WheelHint>(GetProcAddress(mod, "vi_pear_wheel_hint"));
    volume_state = reinterpret_cast<WheelHint>(GetProcAddress(mod, "vi_pear_volume_state"));
    volume_step = reinterpret_cast<VolumeStep>(GetProcAddress(mod, "vi_pear_volume_step"));
}

void VISE_CALL on_key(void*, uint32_t, int32_t down, uint32_t modifiers) {
    if (down && !(modifiers & VISE_KEY_MOD_REPEAT)) keyboard_at.store(GetTickCount64(), std::memory_order_relaxed);
}

void VISE_CALL on_command(void*, vise_str_view_t, vise_str_view_t payload) {
    if (!payload.data) return;
    // The Luau tile reports the actual phone-screen rectangle. Refuse to
    // render until that rectangle has arrived for the open phone.
    if (payload.len > 6 && payload.len < 96 && payload.data[0] == '"' &&
        std::memcmp(payload.data + 1, "rect:", 5) == 0) {
        char value[96]{};
        std::memcpy(value, payload.data + 1, payload.len - 2);
        float rx, ry, rw, rh;
        char end;
        if (std::sscanf(value, "rect:%f,%f,%f,%f%c", &rx, &ry, &rw, &rh, &end) == 4 &&
            rx >= 0 && ry >= 0 && rw > 0 && rh > 0 &&
            rx + rw <= 1.001f && ry + rh <= 1.001f) {
            AcquireSRWLockExclusive(&state_lock);
            phone_x = rx; phone_y = ry; phone_w = rw; phone_h = rh;
            phone_visible = true;
            ReleaseSRWLockExclusive(&state_lock);
        }
        return;
    }
    const auto is = [&](const char* s) { return payload.len == std::strlen(s) + 2 && payload.data[0] == '"' &&
        std::memcmp(payload.data + 1, s, std::strlen(s)) == 0 && payload.data[payload.len - 1] == '"'; };
    if (is("open")) { open = true; elapsed = 1; sent_cover = ~0ULL; sent_side = 0; bind_radio(); if (phone_open) phone_open(1); return; }
    if (is("close")) {
        open = false;
        AcquireSRWLockExclusive(&state_lock);
        phone_visible = false;
        ReleaseSRWLockExclusive(&state_lock);
        if (phone_open) phone_open(0);
        return;
    }
    if (is("input_xbox")) { active_input = 1; pad_event_at = GetTickCount64(); return; }
    if (is("input_playstation")) { active_input = 2; pad_event_at = GetTickCount64(); return; }
    if (is("input_keyboard")) { active_input = 3; keyboard_at = GetTickCount64(); return; }
    if (is("input_gamepad")) { active_input = 4; pad_event_at = GetTickCount64(); return; }
    if (is("wheel_previous") || is("wheel_next")) {
        bind_radio();
        if (command && wheel_hint && wheel_hint()) command(is("wheel_previous") ? 3 : 4);
        return;
    }
    if (is("volume_up") || is("volume_down")) {
        bind_radio();
        if (volume_step) volume_step(is("volume_up") ? 1 : 2);
        return;
    }
    if (!open) return;
    bind_radio();
    if (phone_open) phone_open(1);
    if (!command) return;
    if (is("play")) command(1);
    else if (is("pause")) command(2);
    else if (is("previous")) command(3);
    else if (is("next")) command(4);
}

void VISE_CALL on_tick(void*, double dt) {
    if (!host) return;
    elapsed += dt;
    if (elapsed < 0.25) return;
    elapsed = 0;
    bind_radio();
    const bool show_hint = wheel_hint && wheel_hint() != 0;
    if (show_hint || show_hint != wheel_hint_shown) {
        const unsigned override_kind = prompt_override ? prompt_override() : 0;
        const auto from_pad = pad_activity ? pad_activity() : 0;
        const auto from_script = pad_event_at.load();
        const auto last_pad = from_pad > from_script ? from_pad : from_script;
        const auto last_keyboard = keyboard_at.load();
        const unsigned detected = (override_kind == 1 || override_kind == 2) ?
            override_kind : (pad_kind ? pad_kind() : 0);
        const unsigned kind = last_keyboard > last_pad ? 0 : detected;
        char event[96];
        std::snprintf(event, sizeof(event), "{\"show\":%s,\"pad\":%u,\"update\":%u}",
            show_hint ? "true" : "false", kind, newer_version.load());
        host->emit_event(host->ctx, view("pear_radio:wheel_hint"), view(event), VISE_EVENT_EMIT_NONE);
    }
    wheel_hint_shown = show_hint;
    const unsigned encoded_volume = volume_state ? volume_state() : 0;
    if (encoded_volume || volume_shown) {
        const unsigned override_kind = prompt_override ? prompt_override() : 0;
        const auto from_pad = pad_activity ? pad_activity() : 0;
        const auto from_script = pad_event_at.load();
        const unsigned detected = (override_kind == 1 || override_kind == 2) ?
            override_kind : (pad_kind ? pad_kind() : 0);
        const unsigned kind = keyboard_at.load() > (from_pad > from_script ? from_pad : from_script) ? 0 : detected;
        char event[96];
        std::snprintf(event, sizeof(event), "{\"show\":%s,\"level\":%u,\"pad\":%u}",
            encoded_volume ? "true" : "false", encoded_volume ? encoded_volume - 1 : 0, kind);
        host->emit_event(host->ctx, view("pear_radio:volume"), view(event), VISE_EVENT_EMIT_NONE);
    }
    volume_shown = encoded_volume != 0;
    if (!open && !show_hint) return;
    if (open && phone_open) phone_open(1);
    char json[1024] = {};
    if (!status || !status(json, sizeof(json))) return;
    AcquireSRWLockExclusive(&state_lock);
    field(json, "title", title, sizeof(title));
    field(json, "artist", artist, sizeof(artist));
    playing = std::strstr(json, "\"playing\":true") != nullptr;
    const char* pos = std::strstr(json, "\"position_ms\":");
    const char* dur = std::strstr(json, "\"duration_ms\":");
    position_ms = pos ? _strtoui64(pos + 14, nullptr, 10) : 0;
    duration_ms = dur ? _strtoui64(dur + 14, nullptr, 10) : 0;
    ReleaseSRWLockExclusive(&state_lock);
    host->emit_event(host->ctx, view("pear_phone:state"), view(json), VISE_EVENT_EMIT_NONE);
    if (!open) return;
    if (cover_hash && cover) {
        const bool has_hd = cover_hd_hash && cover_hd;
        const auto hd_hash = has_hd ? cover_hd_hash() : 0;
        const uint32_t side = has_hd ? 512 : 256;
        const auto hash = has_hd ? hd_hash : cover_hash();
        if (hash != sent_cover || side != sent_side) {
            const auto* pixels = side == 512 ? pending_rgba_hd : pending_rgba;
            if (hash && side == 512 && cover_hd(pending_rgba_hd,sizeof(pending_rgba_hd)) != hash) return;
            if (hash && side == 256 && cover(pending_rgba,sizeof(pending_rgba)) != hash) return;
            if (hash && !save_phone_cover(hash, pixels, side)) {
                if (host) host->log(host->ctx, VISE_LOG_WARN,
                                    view("pear_phone: could not save cover for handset"));
                return;
            }
            sent_cover = hash;
            sent_side = side;
            AcquireSRWLockExclusive(&state_lock);
            if (hash && side == 256) {
                std::memcpy(cover_rgba,pending_rgba,sizeof(cover_rgba));
            }
            has_cover = hash != 0;
            ReleaseSRWLockExclusive(&state_lock);
            if (host) host->log(host->ctx,VISE_LOG_INFO,view(hash ? "pear_phone: cover ready for handset" : "pear_phone: no cover for current song"));
            char event[150];
            if (hash)
                std::snprintf(event, sizeof(event),
                    side == 512 ? "{\"hash\":\"%016llx\",\"path\":\"pear_phone/cover-hd-%016llx.bmp\"}" :
                                  "{\"hash\":\"%016llx\",\"path\":\"pear_phone/cover-%016llx.bmp\"}", hash, hash);
            else
                std::strcpy(event, "{\"hash\":\"0\",\"path\":\"\"}");
            host->emit_event(host->ctx, view("pear_phone:art"), view(event), VISE_EVENT_EMIT_NONE);
        }
    }
}

void VISE_CALL on_hud(void*, const vise_draw_api_v1* d) {
    if (!open || !d || d->size < sizeof(*d)) return;
    bind_ui();
    if (ui.size < offsetof(UiBridge, pop_clip_rect) + sizeof(ui.pop_clip_rect) ||
        !ui.push_clip_rect || !ui.pop_clip_rect) return;
    AcquireSRWLockShared(&state_lock);
    const bool visible = phone_visible;
    const float sx = phone_x, sy = phone_y, sw = phone_w, sh = phone_h;
    ReleaseSRWLockShared(&state_lock);
    if (!visible) return;
    const float px = sx * d->viewport_width, py = sy * d->viewport_height;
    const float pw = sw * d->viewport_width, ph = sh * d->viewport_height;
    if (pw < 64 || ph < 96) return;
    const float scale = (pw / 410.f < ph / 575.f) ? pw / 410.f : ph / 575.f;
    const float w = 410.f * scale, h = 575.f * scale;
    const float x = px + (pw - w) / 2.f, y = py + (ph - h) / 2.f;
    ui.push_clip_rect(ui.ctx, px, py, pw, ph);
    d->draw_rect(d->ctx, px, py, pw, ph, .035f, .035f, .055f, 1.f, 0.f);
    const auto rect = [&](float rx, float ry, float rw, float rh, float r, float g, float b, float a, float round) {
        d->draw_rect(d->ctx, x+rx*scale, y+ry*scale, rw*scale, rh*scale, r,g,b,a,round*scale);
    };
    const auto label = [&](float tx, float ty, const char* s, float size, float r, float g, float b) {
        d->draw_text(d->ctx, x+tx*scale, y+ty*scale, view(s), size*scale, r,g,b,1,VISE_TEXT_ALIGN_LEFT);
    };
    const auto centered = [&](float tx, float ty, const char* s, float size, float r, float g, float b) {
        d->draw_text(d->ctx, x+tx*scale, y+ty*scale, view(s), size*scale, r,g,b,1,VISE_TEXT_ALIGN_CENTER);
    };
    const auto type = [&](float tx, float ty, const char* s, float px, int weight,
                          float r, float g, float b, int align = VISE_TEXT_ALIGN_LEFT) {
        const float dx=x+tx*scale, dy=y+ty*scale;
        if (ui.size >= offsetof(UiBridge, draw_text_px)+sizeof(ui.draw_text_px) && ui.draw_text_px)
            ui.draw_text_px(ui.ctx,dx,dy,s,px*scale,weight,r,g,b,1,align);
        else d->draw_text(d->ctx,dx,dy,view(s),px*scale/16.f,r,g,b,1,align);
    };
    const auto badge = [&](float bx, float by, float bw, float bh, const char* glyph,
                           bool round, float r, float g, float b, float glyph_px = 16.f) {
        rect(bx,by,bw,bh,r,g,b,1,round ? bh/2.f : 6.f);
        d->draw_rect_outline(d->ctx,x+bx*scale,y+by*scale,bw*scale,bh*scale,
                             1,1,1,.92f,(round ? bh/2.f : 6.f)*scale,2.f*scale);
        type(bx+bw/2.f,by+(bh-glyph_px)/2.f-1.f,glyph,glyph_px,2,1,1,1,VISE_TEXT_ALIGN_CENTER);
    };
    const auto ps_face = [&](float bx, float by, float side, bool cross) {
        rect(bx,by,side,side,cross?.08f:.72f,cross?.34f:.08f,cross?.70f:.19f,1,side/2.f);
        d->draw_rect_outline(d->ctx,x+bx*scale,y+by*scale,side*scale,side*scale,
                             1,1,1,.92f,side*scale/2.f,2.f*scale);
        if (cross) {
            const float inset=side*.32f;
            d->draw_line(d->ctx,x+(bx+inset)*scale,y+(by+inset)*scale,
                         x+(bx+side-inset)*scale,y+(by+side-inset)*scale,1,1,1,1,2.5f*scale);
            d->draw_line(d->ctx,x+(bx+side-inset)*scale,y+(by+inset)*scale,
                         x+(bx+inset)*scale,y+(by+side-inset)*scale,1,1,1,1,2.5f*scale);
        } else {
            const float inset=side*.28f;
            d->draw_rect_outline(d->ctx,x+(bx+inset)*scale,y+(by+inset)*scale,
                (side-2*inset)*scale,(side-2*inset)*scale,1,1,1,1,
                (side/2.f-inset)*scale,2.f*scale);
        }
    };
    // Artwork uploads only when the song changes; each frame draws one cached image.
    rect(0,0,410,575,.035f,.035f,.055f,.96f,20);
    rect(0,0,410,6,.91f,.09f,.19f,1,3);
    rect(24,27,42,42,.92f,.10f,.19f,1,12);
    type(45,37,">",22,2,1,1,1,VISE_TEXT_ALIGN_CENTER);
    type(80,30,"PEAR MUSIC",20,2,1,1,1);
    type(80,56,"PEAR RADIO",12,0,.67f,.67f,.72f);
    rect(24,94,362,230,.09f,.08f,.12f,1,12);
    AcquireSRWLockShared(&state_lock);
    const bool show_cover = has_cover;
    ReleaseSRWLockShared(&state_lock);
    bool cover_drawn = false;
    if (show_cover) {
        bind_ui();
        if (ui.create_canvas && !canvas_id) canvas_id = ui.create_canvas(ui.ctx,256,256);
        if (canvas_id) {
            AcquireSRWLockShared(&state_lock);
            const auto current_cover = sent_cover;
            if (uploaded_cover != current_cover) {
                if (ui.update_canvas(ui.ctx,canvas_id,cover_rgba,sizeof(cover_rgba),256*4))
                    uploaded_cover = current_cover;
            }
            ReleaseSRWLockShared(&state_lock);
            if (uploaded_cover == current_cover)
                cover_drawn = ui.draw_canvas(ui.ctx,canvas_id,x+90.f*scale,y+94.f*scale,
                                             230.f*scale,230.f*scale,1,1,1,1) != 0;
        }
    }
    if (!cover_drawn) {
        rect(90,94,230,230,.20f,.04f,.09f,1,12);
        rect(116,120,178,178,.78f,.07f,.17f,1,20);
        rect(180,180,50,50,1,1,1,1,25);
        label(199,188,">",1.55f,.78f,.07f,.17f);
    }
    type(25,340,"NOW PLAYING",13,2,.96f,.31f,.39f);
    AcquireSRWLockShared(&state_lock);
    char shown_title[49], shown_artist[57];
    preview(title,shown_title,sizeof(shown_title),34);
    preview(artist,shown_artist,sizeof(shown_artist),48);
    type(25,366,shown_title,24,2,1,1,1);
    type(25,399,shown_artist,17,0,.72f,.72f,.77f);
    const bool is_playing = playing;
    const auto pos_ms = position_ms, dur_ms = duration_ms;
    ReleaseSRWLockShared(&state_lock);
    rect(24,441,362,4,.32f,.30f,.35f,1,2);
    if (dur_ms > 0) rect(24,441,362.f*static_cast<float>(pos_ms < dur_ms ? pos_ms : dur_ms)/static_cast<float>(dur_ms),4,.91f,.09f,.19f,1,2);
    char times[64];
    if (dur_ms > 0) std::snprintf(times,sizeof(times),"%llu:%02llu  /  %llu:%02llu",
        pos_ms/60000,(pos_ms/1000)%60,dur_ms/60000,(dur_ms/1000)%60);
    else std::strcpy(times,"--:--  /  --:--");
    type(24,449,times,12,0,.70f,.70f,.75f);
    rect(27,481,102,55,.16f,.15f,.19f,1,17);
    rect(141,473,128,69,.89f,.10f,.20f,1,19);
    rect(281,481,102,55,.16f,.15f,.19f,1,17);
    unsigned prompts = prompt_override ? prompt_override() : 0;
    if (prompts == 0 || prompts > 3) {
        const unsigned input = active_input.load();
        const auto from_script = pad_event_at.load();
        const auto from_pad = pad_activity ? pad_activity() : 0;
        const auto last_pad = from_script > from_pad ? from_script : from_pad;
        const auto last_keyboard = keyboard_at.load();
        if (last_keyboard > last_pad) prompts = 3;
        else if (last_pad) {
            prompts = from_script >= from_pad && (input == 1 || input == 2) ? input :
                      pad_kind ? pad_kind() : 0;
            if (prompts == 0) prompts = input == 2 ? 2 : 1;
        } else {
            prompts = input >= 1 && input <= 3 ? input : pad_kind ? pad_kind() : 3;
            if (prompts == 0) prompts = 3;
        }
    }
    if (prompts == 2) {
        badge(36,496,33,24,"L1",false,.16f,.15f,.19f);
        type(81,500,"Prev",18,2,1,1,1);
        ps_face(154,493,28,true);
        type(193,499,is_playing?"Pause":"Play",19,2,1,1,1);
        type(293,500,"Next",18,2,1,1,1);
        badge(344,496,33,24,"R1",false,.16f,.15f,.19f);
        ps_face(27,544,22,false);
        type(57,547,"Back",13,1,.72f,.72f,.77f);
    } else if (prompts == 3) {
        badge(36,496,33,24,"J",false,.16f,.15f,.19f);
        type(81,500,"Prev",18,2,1,1,1);
        badge(146,495,51,24,"SPACE",false,.16f,.15f,.19f,11);
        type(205,499,is_playing?"Pause":"Play",18,2,1,1,1);
        type(293,500,"Next",18,2,1,1,1);
        badge(344,496,33,24,"L",false,.16f,.15f,.19f);
        badge(27,544,37,22,"ESC",false,.16f,.15f,.19f,12);
        type(72,547,"Back",13,1,.72f,.72f,.77f);
    } else {
        badge(36,496,33,24,"LB",false,.16f,.15f,.19f);
        type(81,500,"Prev",18,2,1,1,1);
        badge(154,493,28,28,"A",true,.08f,.57f,.29f);
        type(193,499,is_playing?"Pause":"Play",19,2,1,1,1);
        type(293,500,"Next",18,2,1,1,1);
        badge(344,496,33,24,"RB",false,.16f,.15f,.19f);
        badge(27,544,22,22,"B",true,.76f,.13f,.19f);
        type(57,547,"Back",13,1,.72f,.72f,.77f);
    }
    ui.pop_clip_rect(ui.ctx);
}
}

VISE_PLUGIN_ENTRY(const vise_host_api_v1* api, vise_plugin_info_v1* info) {
    if (!vise_host_compatible(api) || !info) return VISE_ERR_ABI_MISMATCH;
    host = api;
    *info = {sizeof(*info), VISE_ABI_MAJOR, VISE_ABI_MINOR, view("Pear Music Phone"), view("0.4.0"), view("Pear Music contributors")};
    if (api->subscribe_event(api->ctx, view("pear_phone:command"), on_command, nullptr, &command_sub) != VISE_OK)
        return VISE_ERR_UNAVAILABLE;
    if (api->register_tick(api->ctx, on_tick, nullptr, &tick) != VISE_OK) {
        api->unsubscribe_event(api->ctx, command_sub);
        return VISE_ERR_UNAVAILABLE;
    }
    // The Luau phone script paints the handset's render target. Registering
    // this old HUD callback would show a second, floating player panel.
    api->register_key(api->ctx, on_key, nullptr, &key_sub);
    update_worker = CreateThread(nullptr, 0, check_release, nullptr, 0, nullptr);
    return VISE_OK;
}
VISE_PLUGIN_SHUTDOWN(const vise_host_api_v1* api) {
    if (update_worker) { WaitForSingleObject(update_worker, INFINITE); CloseHandle(update_worker); update_worker = nullptr; }
    if (phone_open) phone_open(0);
    if (vise_handle_valid(hud)) api->unregister_hud(api->ctx, hud);
    if (vise_handle_valid(key_sub)) api->unregister_key(api->ctx, key_sub);
    if (canvas_id && ui.destroy_canvas) ui.destroy_canvas(ui.ctx, canvas_id);
    canvas_id = 0;
    if (vise_handle_valid(tick)) api->unregister_tick(api->ctx, tick);
    if (vise_handle_valid(command_sub)) api->unsubscribe_event(api->ctx, command_sub);
    host = nullptr; command = nullptr; status = nullptr; cover = nullptr; cover_hash = nullptr;
    cover_hd = nullptr; cover_hd_hash = nullptr; phone_open = nullptr;
    pad_kind = nullptr; prompt_override = nullptr; pad_activity = nullptr; wheel_hint = nullptr;
    volume_state = nullptr; volume_step = nullptr; volume_shown = false;
    wheel_hint_shown = false; open = false; phone_visible = false;
}
