#![allow(dead_code)]

use serde::Serialize;

pub const DEFAULT_FRAME_BUDGET: usize = 660;
pub const MAX_FRAME_LEN: usize = 4096;

pub mod cmd {
    pub const HANDSHAKE: u16 = 0x0100;
    pub const PRODUCT_ID: u16 = 0x0103;
    pub const FIRMWARE: u16 = 0x0105;
    pub const BATTERY: u16 = 0x0106;
    pub const GESTURES: u16 = 0x0108;
    pub const WEARING: u16 = 0x0109;
    pub const ANC_READ: u16 = 0x010C;
    pub const FEATURES_READ: u16 = 0x010D;
    pub const EQ_CURRENT: u16 = 0x010F;
    pub const DEVICES_READ: u16 = 0x0112;
    pub const EQ_CUSTOM_LIST: u16 = 0x0122;
    pub const BASS_BANDS_READ: u16 = 0x012C;

    pub const BROADCAST_QUERY: u16 = 0x0200;
    pub const REGISTER_ONE: u16 = 0x0201;
    pub const PUSH_EVENT: u16 = 0x0204;
    pub const SUBSCRIBE: u16 = 0x0205;

    pub const FIND_BUDS: u16 = 0x0400;
    pub const GESTURES_WRITE: u16 = 0x0401;
    pub const FEATURE_WRITE: u16 = 0x0403;
    pub const ANC_WRITE: u16 = 0x0404;
    pub const FIT_TEST: u16 = 0x0405;
    pub const EQ_SELECT: u16 = 0x0406;
    pub const VOLUME_ENHANCER: u16 = 0x0407;
    pub const DEVICE_ACTION: u16 = 0x040B;
    pub const DUAL_FOLLOWUP: u16 = 0x0413;
    pub const EQ_CUSTOM_SAVE: u16 = 0x0418;
    pub const BASS_SET: u16 = 0x041B;
    pub const SPATIAL_SOURCE: u16 = 0x041E;
    pub const DEVICE_MANAGER: u16 = 0x0429;

    pub const REQ_TIME: u16 = 0x0500;
    pub const PUSH_FEATURE_SYNC: u16 = 0x0503;
    pub const PUSH_EQ_CHANGED: u16 = 0x0504;
    pub const PUSH_CUSTOM_EQ_CHANGED: u16 = 0x0506;
    pub const PUSH_MULTI_CONNECT_CHANGED: u16 = 0x0507;
    pub const PUSH_BASS_BAND_CHANGED: u16 = 0x0508;
    pub const REQ_APP_LIST: u16 = 0x050C;
    pub const PUSH_SPATIAL_CHANGED: u16 = 0x0510;
    pub const REQ_CAPABILITIES: u16 = 0x051C;
    pub const REQ_SPATIAL_MODE: u16 = 0x051D;
}

pub mod feature {
    pub const LEGACY_PLACEHOLDER: u8 = 0x05;
    pub const GAME_MODE: u8 = 0x06;
    pub const VOCAL_ENHANCE: u8 = 0x09;
    pub const DUAL_CONNECTION: u8 = 0x11;
    pub const WIND_NOISE: u8 = 0x1A;
    pub const SPATIAL_AUDIO: u8 = 0x1B;
    pub const DYNAMIC_AUDIO: u8 = 0x1D;
    pub const GAME_MODE_MAIN: u8 = 0x28;
}

pub mod push {
    pub const BATTERY: u8 = 0x01;
    pub const WEARING: u8 = 0x02;
    pub const ANC: u8 = 0x03;
    pub const FIT_TEST: u8 = 0x04;
    pub const GAME_MODE: u8 = 0x05;
    pub const DUAL_DEVICES: u8 = 0x06;
    pub const LINKED_DEVICES: u8 = 0xF2;
    pub const DIAGNOSTIC_JSON: u8 = 0xF4;
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Packet {
    pub cmd: u16,
    pub seq: u8,
    pub payload: Vec<u8>,
}

impl Packet {
    pub fn is_response(&self) -> bool {
        (self.cmd & 0x8000) != 0
    }

    pub fn base_cmd(&self) -> u16 {
        self.cmd & 0x7FFF
    }
}

pub fn encode_frames(packet: &Packet, budget: usize) -> Vec<Vec<u8>> {
    let pay_len = u16::try_from(packet.payload.len()).unwrap_or(u16::MAX);
    let mut inner = Vec::with_capacity(5 + pay_len as usize);
    inner.extend_from_slice(&packet.cmd.to_le_bytes());
    inner.push(packet.seq);
    inner.extend_from_slice(&pay_len.to_le_bytes());
    inner.extend_from_slice(&packet.payload[..pay_len as usize]);

    if frame_size(inner.len(), false) <= budget {
        return vec![build_frame(0x00, None, &inner)];
    }

    let per_slice = (1..=budget.max(1))
        .rev()
        .find(|&n| frame_size(n, true) <= budget)
        .unwrap_or(1);

    let chunks: Vec<&[u8]> = inner.chunks(per_slice).collect();
    let last = chunks.len().saturating_sub(1);
    chunks
        .into_iter()
        .enumerate()
        .map(|(i, chunk)| {
            let slice = if i == 0 {
                0x01
            } else if i == last {
                0x03
            } else {
                0x02
            };
            build_frame(slice, Some(i as u8), chunk)
        })
        .collect()
}

fn frame_size(data_len: usize, fragmented: bool) -> usize {
    let body = (if fragmented { 3 } else { 2 }) + data_len;
    1 + varint_size(body) + body
}

fn varint_size(mut n: usize) -> usize {
    let mut count = 0;
    loop {
        count += 1;
        n >>= 7;
        if n == 0 {
            return count;
        }
    }
}

fn build_frame(slice: u8, fsn: Option<u8>, data: &[u8]) -> Vec<u8> {
    let body_len = 2 + usize::from(fsn.is_some()) + data.len();
    let mut out = Vec::with_capacity(1 + varint_size(body_len) + body_len);
    out.push(0xAA);
    let mut v = body_len;
    loop {
        let mut b = (v & 0x7F) as u8;
        v >>= 7;
        if v > 0 {
            b |= 0x80;
        }
        out.push(b);
        if v == 0 {
            break;
        }
    }
    out.push(slice);
    out.push(0x00);
    if let Some(f) = fsn {
        out.push(f);
    }
    out.extend_from_slice(data);
    out
}

#[derive(Default)]
pub struct FrameDecoder {
    buf: Vec<u8>,
    slices: Option<Vec<u8>>,
}

impl FrameDecoder {
    pub fn feed(&mut self, bytes: &[u8]) -> Vec<Packet> {
        self.buf.extend_from_slice(bytes);
        let mut out = Vec::new();
        loop {
            let Some(start) = self.buf.iter().position(|&b| b == 0xAA) else {
                self.buf.clear();
                break;
            };
            if start > 0 {
                self.buf.drain(..start);
            }
            let Some((len, n)) = read_varint(&self.buf[1..]) else {
                if self.buf.len() >= 4 {
                    self.buf.remove(0);
                    continue;
                }
                break;
            };
            if len < 2 || len > MAX_FRAME_LEN {
                self.buf.remove(0);
                continue;
            }
            let end = 1 + n + len;
            if self.buf.len() < end {
                break;
            }
            let body: Vec<u8> = self.buf.drain(..end).skip(1 + n).collect();
            if let Some(pkt) = self.decode_body(&body) {
                out.push(pkt);
            }
        }
        out
    }

    fn decode_body(&mut self, body: &[u8]) -> Option<Packet> {
        if body.len() < 2 {
            return None;
        }
        match body[0] {
            0x00 | 0x08 => {
                self.slices = None;
                parse_inner(&body[2..])
            }
            0x01 if body.len() >= 3 => {
                self.slices = Some(body[3..].to_vec());
                None
            }
            0x02 if body.len() >= 3 => {
                if let Some(acc) = self.slices.as_mut() {
                    acc.extend_from_slice(&body[3..]);
                }
                None
            }
            0x03 if body.len() >= 3 => {
                let mut acc = self.slices.take()?;
                acc.extend_from_slice(&body[3..]);
                parse_inner(&acc)
            }
            _ => None,
        }
    }
}

fn read_varint(bytes: &[u8]) -> Option<(usize, usize)> {
    let mut val = 0usize;
    for (i, &b) in bytes.iter().take(3).enumerate() {
        val |= ((b & 0x7F) as usize) << (7 * i);
        if b & 0x80 == 0 {
            return Some((val, i + 1));
        }
    }
    None
}

fn parse_inner(data: &[u8]) -> Option<Packet> {
    if data.len() < 5 {
        return None;
    }
    let cmd = u16::from_le_bytes([data[0], data[1]]);
    let seq = data[2];
    let pay_len = u16::from_le_bytes([data[3], data[4]]) as usize;
    let rest = &data[5..];
    let payload = rest[..pay_len.min(rest.len())].to_vec();
    Some(Packet { cmd, seq, payload })
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct BatteryCell {
    pub part: u8,
    pub level: u8,
    pub charging: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct WearEntry {
    pub part: u8,
    pub state: u8,
}

impl WearEntry {
    pub fn is_out_of_box(&self) -> bool {
        (self.state & 0x03) != 0
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct DualDeviceEntry {
    pub raw_mac: Vec<u8>,
    pub display_mac: String,
    pub name: String,
    pub connected: bool,
    pub this_device: bool,
    pub is_laptop: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct GestureBinding {
    pub device: u8,
    pub button: u8,
    pub action: u8,
    pub function: u8,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct CustomEQPreset {
    pub id: u8,
    pub name: String,
    pub selected: bool,
    pub min_gain: i8,
    pub max_gain: i8,
    pub bands: Vec<(u16, i8)>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AncValue {
    Mode(u32),
    HoldCycle { kind: u8, mask: u32 },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Decoded {
    ProductId(String),
    Firmware(String),
    OfferedCodes(Vec<u8>),
    Battery(Vec<BatteryCell>),
    Wearing(Vec<WearEntry>),
    Anc(AncValue),
    Features(Vec<(u8, u8)>),
    EqCurrent(u8),
    EqCustom(Vec<CustomEQPreset>),
    BassBands(Vec<(u8, i8)>),
    Spatial(u8),
    GameMode(bool),
    DualDevices(Vec<DualDeviceEntry>),
    MultiConnectChanged,
    FitTest { left: Option<u8>, right: Option<u8> },
    Gestures(Vec<GestureBinding>),
    Request(u16),
}

pub fn decode_packet(pkt: &Packet) -> Option<Decoded> {
    let p = &pkt.payload;
    if pkt.cmd == cmd::PUSH_EVENT {
        return decode_push(p);
    }

    match pkt.cmd {
        0x8103 if p.len() >= 4 && p[0] == 0x00 => {
            Some(Decoded::ProductId(format!("{:02X}{:02X}{:02X}", p[3], p[2], p[1])))
        }
        0x8105 if p.len() >= 2 && p[0] == 0x00 => {
            let txt = String::from_utf8_lossy(&p[2..]);
            let parts: Vec<&str> = txt.split(',').map(|s| s.trim()).collect();
            let v2: Vec<&str> = parts
                .chunks_exact(3)
                .filter(|c| c[1] == "2")
                .map(|c| c[2])
                .collect();
            (!v2.is_empty()).then(|| Decoded::Firmware(v2.join(".")))
        }
        0x8200 if p.len() >= 2 && p[0] == 0x00 => {
            let n = p[1] as usize;
            Some(Decoded::OfferedCodes(p[2..p.len().min(2 + n)].to_vec()))
        }
        0x8106 => {
            let body = ok_body(p)?;
            Some(Decoded::Battery(parse_battery(body)?))
        }
        0x8109 => {
            if let Some(pairs) = parse_pairs(p) {
                if pairs.iter().all(|(part, _)| (1..=3).contains(part)) {
                    return Some(Decoded::Wearing(
                        pairs.into_iter().map(|(part, s)| WearEntry { part, state: s & 0x07 }).collect(),
                    ));
                }
            }
            let body = ok_body(p)?;
            let pairs = parse_pairs(body)?;
            if pairs.iter().all(|(part, _)| (1..=3).contains(part)) {
                Some(Decoded::Wearing(
                    pairs.into_iter().map(|(part, s)| WearEntry { part, state: s & 0x07 }).collect(),
                ))
            } else {
                None
            }
        }
        0x810C => {
            let body = ok_body(p)?;
            Some(Decoded::Anc(parse_anc(body)?))
        }
        0x8108 if p.len() >= 2 && p[0] == 0x00 => {
            let count = p[1] as usize;
            let list: Vec<GestureBinding> = p[2..]
                .chunks_exact(4)
                .take(count)
                .map(|c| GestureBinding {
                    device: c[0],
                    button: c[1],
                    action: c[2],
                    function: c[3],
                })
                .collect();
            (!list.is_empty()).then_some(Decoded::Gestures(list))
        }
        0x810D => Some(Decoded::Features(parse_pairs(ok_body(p)?)?)),
        0x810F => ok_body(p)?.first().copied().map(Decoded::EqCurrent),
        0x8122 => Some(Decoded::EqCustom(parse_custom_presets(ok_body(p)?)?)),
        0x812C => Some(Decoded::BassBands(parse_bass_bands(ok_body(p)?)?)),
        0x8112 => Some(Decoded::DualDevices(parse_devices(ok_body(p)?)?)),
        cmd::PUSH_FEATURE_SYNC => Some(Decoded::Features(parse_pairs(p)?)),
        cmd::PUSH_EQ_CHANGED => p.first().copied().map(Decoded::EqCurrent),
        cmd::PUSH_CUSTOM_EQ_CHANGED => Some(Decoded::EqCustom(parse_custom_presets(p)?)),
        cmd::PUSH_MULTI_CONNECT_CHANGED => Some(Decoded::MultiConnectChanged),
        cmd::PUSH_BASS_BAND_CHANGED if p.len() >= 4 => {
            Some(Decoded::BassBands(vec![(p[3], p[2] as i8)]))
        }
        cmd::PUSH_SPATIAL_CHANGED => p.first().copied().map(Decoded::Spatial),
        c if (c & 0x8000) == 0 => Some(Decoded::Request(c)),
        _ => None,
    }
}

fn decode_push(p: &[u8]) -> Option<Decoded> {
    let (&code, rest) = p.split_first()?;
    match code {
        push::BATTERY => Some(Decoded::Battery(parse_battery(rest)?)),
        push::WEARING => {
            let pairs = parse_pairs(rest)?;
            if !pairs.iter().all(|(part, _)| (1..=3).contains(part)) {
                return None;
            }
            Some(Decoded::Wearing(
                pairs.into_iter().map(|(part, s)| WearEntry { part, state: s & 0x07 }).collect(),
            ))
        }
        push::ANC => Some(Decoded::Anc(parse_anc(rest)?)),
        push::FIT_TEST => {
            let mut left = None;
            let mut right = None;
            for pair in rest.chunks_exact(2) {
                if pair[0] == 1 {
                    left = Some(pair[1]);
                } else if pair[0] == 2 {
                    right = Some(pair[1]);
                }
            }
            (left.is_some() || right.is_some()).then_some(Decoded::FitTest { left, right })
        }
        push::GAME_MODE => rest.first().map(|&v| Decoded::GameMode(v != 0)),
        push::DUAL_DEVICES => Some(Decoded::DualDevices(parse_devices(rest)?)),
        push::LINKED_DEVICES | push::DIAGNOSTIC_JSON => Some(Decoded::Request(u16::from(code))),
        _ => None,
    }
}

fn ok_body(p: &[u8]) -> Option<&[u8]> {
    (p.first() == Some(&0x00)).then(|| &p[1..])
}

fn parse_pairs(bytes: &[u8]) -> Option<Vec<(u8, u8)>> {
    let (&n, rest) = bytes.split_first()?;
    let count = n as usize;
    if count == 0 || rest.len() < count * 2 {
        return None;
    }
    Some(
        rest.chunks_exact(2)
            .take(count)
            .map(|c| (c[0], c[1]))
            .collect(),
    )
}

fn parse_battery(bytes: &[u8]) -> Option<Vec<BatteryCell>> {
    Some(
        parse_pairs(bytes)?
            .into_iter()
            .map(|(part, raw)| BatteryCell {
                part,
                level: raw & 0x7F,
                charging: (raw & 0x80) != 0,
            })
            .collect(),
    )
}

fn parse_anc(bytes: &[u8]) -> Option<AncValue> {
    if bytes.len() < 3 {
        return None;
    }
    let mut mask = 0u32;
    for (i, &b) in bytes[2..].iter().take(4).enumerate() {
        mask |= (b as u32) << (i * 8);
    }
    match (bytes[0], bytes[1]) {
        (0x01, 0x01) => Some(AncValue::Mode(mask)),
        (0x02, kind) => Some(AncValue::HoldCycle { kind, mask }),
        _ => None,
    }
}

fn parse_bass_bands(bytes: &[u8]) -> Option<Vec<(u8, i8)>> {
    let (&n, rest) = bytes.split_first()?;
    let count = n as usize;
    if count == 0 || rest.len() < count * 4 {
        return None;
    }
    Some(
        rest.chunks_exact(4)
            .take(count)
            .map(|c| (c[3], c[2] as i8))
            .collect(),
    )
}

fn parse_custom_presets(bytes: &[u8]) -> Option<Vec<CustomEQPreset>> {
    let (&n, mut rest) = bytes.split_first()?;
    let mut out = Vec::new();
    for _ in 0..n {
        if rest.len() < 6 {
            return None;
        }
        let selected = rest[0] == 0x01;
        let min_gain = rest[1] as i8;
        let max_gain = rest[2] as i8;
        let id = rest[3];
        let name_len = rest[4] as usize;
        rest = &rest[5..];
        if rest.len() <= name_len {
            return None;
        }
        let name = String::from_utf8_lossy(&rest[..name_len]).into_owned();
        let band_count = rest[name_len] as usize;
        rest = &rest[name_len + 1..];
        if rest.len() < band_count * 3 {
            return None;
        }
        let bands = rest[..band_count * 3]
            .chunks_exact(3)
            .map(|c| (u16::from_le_bytes([c[0], c[1]]), c[2] as i8))
            .collect();
        rest = &rest[band_count * 3..];
        out.push(CustomEQPreset {
            id,
            name,
            selected,
            min_gain,
            max_gain,
            bands,
        });
    }
    Some(out)
}

fn parse_devices(bytes: &[u8]) -> Option<Vec<DualDeviceEntry>> {
    let (&n, mut rest) = bytes.split_first()?;
    let mut out = Vec::new();
    for _ in 0..n {
        if rest.len() < 10 {
            return None;
        }
        let raw_mac = rest[..6].to_vec();
        let state = rest[7];
        let flags = rest[8];
        let name_len = rest[9] as usize;
        rest = &rest[10..];
        if rest.len() < name_len {
            return None;
        }
        let name = String::from_utf8_lossy(&rest[..name_len]).into_owned();
        let lower = name.to_lowercase();
        let is_laptop = lower.contains("mac")
            || lower.contains("book")
            || lower.contains("pc")
            || lower.contains("win")
            || lower.contains("laptop");
        let display_mac = raw_mac
            .iter()
            .map(|b| format!("{:02X}", b))
            .collect::<Vec<_>>()
            .join(":");
        rest = &rest[name_len..];
        out.push(DualDeviceEntry {
            raw_mac,
            display_mac,
            name,
            connected: state == 0x02,
            this_device: (flags & 0x01) != 0,
            is_laptop,
        });
    }
    Some(out)
}

pub fn anc_mask_for(mode: &str, depth: &str) -> u16 {
    match mode {
        "ANC" => match depth {
            "Light" => 0x04,
            "Medium" => 0x10,
            _ => 0x08, // Deep
        },
        "Transparency" => 0x02,
        _ => 0x01, // Off
    }
}

pub fn hold_cycle_payload(mask: u32) -> Vec<u8> {
    let mut bytes = vec![0x02, 0x01];
    let byte_count = (2..=4)
        .rev()
        .find(|&n| ((mask >> ((n - 1) * 8)) & 0xFF) != 0)
        .unwrap_or(1);
    for i in 0..byte_count {
        bytes.push(((mask >> (i * 8)) & 0xFF) as u8);
    }
    bytes
}

pub fn decode_anc_mask(mask: u32) -> (&'static str, &'static str) {
    if (mask & 0x02) != 0 {
        ("Transparency", "Deep")
    } else if (mask & 0x04) != 0 {
        ("ANC", "Light")
    } else if (mask & 0x10) != 0 {
        ("ANC", "Medium")
    } else if (mask & 0x08) != 0 {
        ("ANC", "Deep")
    } else {
        ("Off", "Deep")
    }
}

/// Shared earbud state serialized directly to the WebView2 UI.
#[derive(Debug, Clone, Serialize)]
pub struct AppState {
    pub connection_status: String,
    pub is_preview: bool,
    pub device_name: String,
    pub firmware: Option<String>,
    pub banner: Option<String>,

    pub raw_left: Option<u8>,
    pub raw_right: Option<u8>,
    pub raw_case: Option<u8>,
    pub left_charging: bool,
    pub right_charging: bool,
    pub case_charging: bool,
    pub wear_entries: Vec<WearEntry>,

    pub visible_left: Option<String>,
    pub visible_right: Option<String>,
    pub visible_case: Option<String>,
    pub tray_battery: Option<u8>,

    pub noise_mode: String,
    pub anc_depth: String,
    pub wind_noise: bool,
    pub hold_cycle_mask: u32,

    pub dynamic_audio: bool,
    pub bass_bands: [i8; 3],
    pub eq_preset_id: u8,
    pub custom_eq_presets: Vec<CustomEQPreset>,
    pub spatial_audio: bool,
    pub volume_enhancer: bool,

    pub dual_device: bool,
    pub dual_devices: Vec<DualDeviceEntry>,
    pub game_mode: bool,
    pub gestures: Vec<GestureBinding>,
    pub fit_state: String,
    pub fit_left: Option<u8>,
    pub fit_right: Option<u8>,
    pub ringing: bool,
    pub startup_enabled: bool,
}

impl Default for AppState {
    fn default() -> Self {
        Self {
            connection_status: "Disconnected".into(),
            is_preview: false,
            device_name: "realme Buds T310".into(),
            firmware: None,
            banner: None,
            raw_left: None,
            raw_right: None,
            raw_case: None,
            left_charging: false,
            right_charging: false,
            case_charging: false,
            wear_entries: Vec::new(),
            visible_left: None,
            visible_right: None,
            visible_case: None,
            tray_battery: None,
            noise_mode: "Off".into(),
            anc_depth: "Deep".into(),
            wind_noise: false,
            hold_cycle_mask: 0x0A,
            dynamic_audio: false,
            bass_bands: [0, 0, 0],
            eq_preset_id: 3,
            custom_eq_presets: Vec::new(),
            spatial_audio: false,
            volume_enhancer: false,
            dual_device: true,
            dual_devices: Vec::new(),
            game_mode: false,
            gestures: Vec::new(),
            fit_state: "idle".into(),
            fit_left: None,
            fit_right: None,
            ringing: false,
            startup_enabled: false,
        }
    }
}

impl AppState {
    pub fn apply_battery(&mut self, cells: &[BatteryCell]) {
        let mut l = None;
        let mut r = None;
        let mut c = None;
        for cell in cells {
            match cell.part {
                1 => l = Some((cell.level, cell.charging)),
                2 => r = Some((cell.level, cell.charging)),
                3 => c = Some((cell.level, cell.charging)),
                _ => {}
            }
        }
        match l {
            Some((lvl, ch)) if lvl > 0 => {
                self.raw_left = Some(lvl);
                self.left_charging = ch;
            }
            _ => {
                self.raw_left = None;
                self.left_charging = false;
            }
        }
        match r {
            Some((lvl, ch)) if lvl > 0 => {
                self.raw_right = Some(lvl);
                self.right_charging = ch;
            }
            _ => {
                self.raw_right = None;
                self.right_charging = false;
            }
        }
        match c {
            Some((lvl, ch)) if lvl > 0 => {
                self.raw_case = Some(lvl);
                self.case_charging = ch;
            }
            _ => {
                self.raw_case = None;
                self.case_charging = false;
            }
        }
        self.recompute_visible_battery();
    }

    pub fn apply_wearing(&mut self, entries: Vec<WearEntry>) {
        self.wear_entries = entries;
        self.recompute_visible_battery();
    }

    pub fn recompute_visible_battery(&mut self) {
        let in_box = |part: u8, charging: bool| -> bool {
            if charging {
                return true;
            }
            if self.wear_entries.is_empty() {
                return false;
            }
            match self.wear_entries.iter().find(|e| e.part == part) {
                Some(entry) => !entry.is_out_of_box(),
                None => true,
            }
        };

        let left_in = in_box(1, self.left_charging);
        let right_in = in_box(2, self.right_charging);
        let left_out = self.raw_left.unwrap_or(0) > 0 && !left_in;
        let right_out = self.raw_right.unwrap_or(0) > 0 && !right_in;

        let show_l = self.raw_left.filter(|&v| v > 0 && !(left_in && right_out));
        let show_r = self.raw_right.filter(|&v| v > 0 && !(right_in && left_out));

        self.visible_left = show_l.map(|v| {
            if self.left_charging {
                format!("L {v}%⚡")
            } else {
                format!("L {v}%")
            }
        });
        self.visible_right = show_r.map(|v| {
            if self.right_charging {
                format!("R {v}%⚡")
            } else {
                format!("R {v}%")
            }
        });
        self.visible_case = self.raw_case.filter(|&v| v > 0).map(|v| {
            if self.case_charging {
                format!("Case {v}%⚡")
            } else {
                format!("Case {v}%")
            }
        });
        self.tray_battery = [show_l, show_r].into_iter().flatten().min();
    }

    pub fn enter_preview(&mut self) {
        self.is_preview = true;
        self.connection_status = "Preview".into();
        self.device_name = "realme Buds T310".into();
        self.wear_entries = vec![WearEntry { part: 1, state: 1 }, WearEntry { part: 2, state: 1 }];
        self.apply_battery(&[
            BatteryCell { part: 1, level: 100, charging: false },
            BatteryCell { part: 2, level: 100, charging: false },
            BatteryCell { part: 3, level: 85, charging: false },
        ]);
        self.dual_devices = vec![
            DualDeviceEntry {
                raw_mac: vec![0x80, 0x47, 0x15, 0xD5, 0x61, 0x91],
                display_mac: "80:47:15:D5:61:91".into(),
                name: "Windows PC".into(),
                connected: true,
                this_device: true,
                is_laptop: true,
            },
            DualDeviceEntry {
                raw_mac: vec![0x70, 0x28, 0x7D, 0x92, 0x16, 0x06],
                display_mac: "70:28:7D:92:16:06".into(),
                name: "Pixel 10a".into(),
                connected: true,
                this_device: false,
                is_laptop: false,
            },
        ];
        self.gestures = vec![
            GestureBinding { device: 1, button: 1, action: 2, function: 0x01 },
            GestureBinding { device: 1, button: 1, action: 3, function: 0x06 },
            GestureBinding { device: 1, button: 1, action: 4, function: 0x08 },
            GestureBinding { device: 2, button: 1, action: 2, function: 0x01 },
            GestureBinding { device: 2, button: 1, action: 3, function: 0x06 },
            GestureBinding { device: 2, button: 1, action: 4, function: 0x08 },
        ];
        self.banner = Some("Preview mode active — UI controls simulated".into());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frame_roundtrip_and_t310_push_flag() {
        let pkt = Packet {
            cmd: 0x0418,
            seq: 5,
            payload: (0..40).collect(),
        };
        let frames = encode_frames(&pkt, 18);
        assert!(frames.len() > 2);
        let mut dec = FrameDecoder::default();
        let mut stream = vec![0x99, 0x88];
        for f in frames {
            stream.extend_from_slice(&f);
        }
        let out = dec.feed(&stream);
        assert_eq!(out, vec![pkt]);

        let t310_fit = [0xAA, 0x0C, 0x08, 0x00, 0x04, 0x02, 0x42, 0x05, 0x00, 0x04, 0x01, 0x01, 0x02, 0x01];
        let parsed = dec.feed(&t310_fit);
        assert_eq!(parsed.len(), 1);
        assert_eq!(decode_packet(&parsed[0]), Some(Decoded::FitTest { left: Some(1), right: Some(1) }));
    }

    #[test]
    fn single_bud_in_box_hides_docked_bud() {
        let mut state = AppState::default();
        state.apply_wearing(vec![
            WearEntry { part: 1, state: 4 },
            WearEntry { part: 2, state: 1 },
        ]);
        state.apply_battery(&[
            BatteryCell { part: 1, level: 95, charging: true },
            BatteryCell { part: 2, level: 100, charging: false },
            BatteryCell { part: 3, level: 40, charging: false },
        ]);
        assert_eq!(state.visible_left, None);
        assert_eq!(state.visible_right.as_deref(), Some("R 100%"));
        assert_eq!(state.visible_case.as_deref(), Some("Case 40%"));
        assert_eq!(state.tray_battery, Some(100));

        // Lid closed -> left omitted, case 0
        state.apply_battery(&[
            BatteryCell { part: 2, level: 100, charging: false },
            BatteryCell { part: 3, level: 0, charging: false },
        ]);
        assert_eq!(state.visible_left, None);
        assert_eq!(state.visible_right.as_deref(), Some("R 100%"));
        assert_eq!(state.visible_case, None);

        assert_eq!(hold_cycle_payload(0x0A), vec![0x02, 0x01, 0x0A]);
    }
}
