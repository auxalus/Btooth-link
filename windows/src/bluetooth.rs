#![allow(non_snake_case)]

use std::collections::HashMap;
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use windows_sys::core::GUID;
use windows_sys::Win32::Devices::Bluetooth::{
    BluetoothFindDeviceClose, BluetoothFindFirstDevice, BluetoothFindNextDevice,
    BLUETOOTH_DEVICE_INFO, BLUETOOTH_DEVICE_SEARCH_PARAMS,
};
use windows_sys::Win32::Networking::WinSock::{
    closesocket, connect, ioctlsocket, recv, select, send, shutdown, socket, WSAStartup,
    FIONBIO, INVALID_SOCKET, SD_BOTH, SOCKET, SOCKET_ERROR, SOCK_STREAM, TIMEVAL, WSADATA,
    FD_SET,
};

const AF_BTH: u16 = 32;
const BTHPROTO_RFCOMM: i32 = 3;

use crate::protocol::{cmd, decode_packet, encode_frames, BatteryCell, Decoded, FrameDecoder, Packet};

const UUID_PRIMARY_079A: GUID = GUID {
    data1: 0x0000_079A,
    data2: 0xD102,
    data3: 0x11E1,
    data4: [0x9B, 0x23, 0x00, 0x02, 0x5B, 0x00, 0xA5, 0xA5],
};

const UUID_SECONDARY_1107: GUID = GUID {
    data1: 0x0000_1107,
    data2: 0xD102,
    data3: 0x11E1,
    data4: [0x9B, 0x23, 0x00, 0x02, 0x5B, 0x00, 0xA5, 0xA5],
};

const UUID_PLAIN_SPP_1101: GUID = GUID {
    data1: 0x0000_1101,
    data2: 0x0000,
    data3: 0x1000,
    data4: [0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB],
};

const UUID_FAST_PAIR: GUID = GUID {
    data1: 0xDF21_FE2C,
    data2: 0x2515,
    data3: 0x4FDB,
    data4: [0x88, 0x86, 0xF1, 0x2C, 0x4D, 0x67, 0x92, 0x7C],
};

/// `ws2bth.h` uses `#include <pshpack1.h>` for `SOCKADDR_BTH` (30 bytes exact).
#[repr(C, packed(1))]
#[derive(Clone, Copy)]
struct SockAddrBth {
    address_family: u16,
    bt_addr: u64,
    service_class_id: GUID,
    port: u32,
}

#[derive(Debug, Clone)]
pub struct PairedDevice {
    pub name: String,
    pub bt_addr: u64,
    pub connected: bool,
}

#[derive(Debug)]
pub enum TransportEvent {
    Packet(Decoded),
    FastPairBattery(Vec<BatteryCell>),
    Disconnected,
}

pub fn ensure_winsock_init() {
    static INIT: std::sync::Once = std::sync::Once::new();
    INIT.call_once(|| unsafe {
        let mut wsa: WSADATA = std::mem::zeroed();
        let _ = WSAStartup(0x0202, &mut wsa);
    });
}

pub fn find_preferred_connected_device() -> Option<PairedDevice> {
    ensure_winsock_init();
    let devices = enumerate_bluetooth_devices();
    let connected: Vec<PairedDevice> = devices.into_iter().filter(|d| d.connected).collect();
    if let Some(exact) = connected
        .iter()
        .find(|d| d.name.to_lowercase().contains("t310"))
    {
        return Some(exact.clone());
    }
    let keywords = ["realme", "oneplus", "oppo", "enco", "nord", "buds"];
    connected
        .into_iter()
        .find(|d| {
            let lower = d.name.to_lowercase();
            keywords.iter().any(|k| lower.contains(k))
        })
}

fn enumerate_bluetooth_devices() -> Vec<PairedDevice> {
    let mut out = Vec::new();
    unsafe {
        let params = BLUETOOTH_DEVICE_SEARCH_PARAMS {
            dwSize: std::mem::size_of::<BLUETOOTH_DEVICE_SEARCH_PARAMS>() as u32,
            fReturnAuthenticated: 1,
            fReturnRemembered: 1,
            fReturnUnknown: 0,
            fReturnConnected: 1,
            fIssueInquiry: 0,
            cTimeoutMultiplier: 0,
            hRadio: std::ptr::null_mut(),
        };
        let mut info: BLUETOOTH_DEVICE_INFO = std::mem::zeroed();
        info.dwSize = std::mem::size_of::<BLUETOOTH_DEVICE_INFO>() as u32;

        let handle = BluetoothFindFirstDevice(&params, &mut info);
        if handle.is_null() {
            return out;
        }

        loop {
            let len = info
                .szName
                .iter()
                .position(|&c| c == 0)
                .unwrap_or(info.szName.len());
            let name = String::from_utf16_lossy(&info.szName[..len]);
            let bt_addr = info.Address.Anonymous.ullLong;
            out.push(PairedDevice {
                name,
                bt_addr,
                connected: info.fConnected != 0,
            });
            if BluetoothFindNextDevice(handle, &mut info) == 0 {
                break;
            }
        }
        BluetoothFindDeviceClose(handle);
    }
    out
}

pub struct RfcommTransport {
    socket: Arc<Mutex<Option<SOCKET>>>,
    next_seq: Mutex<u8>,
    pending: Arc<Mutex<HashMap<u8, (u16, mpsc::Sender<Result<Vec<u8>, String>>)>>>,
}

impl RfcommTransport {
    pub fn new() -> Self {
        Self {
            socket: Arc::new(Mutex::new(None)),
            next_seq: Mutex::new(1),
            pending: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn is_open(&self) -> bool {
        self.socket.lock().map(|g| g.is_some()).unwrap_or(false)
    }

    pub fn close(&self) {
        if let Ok(mut guard) = self.socket.lock() {
            if let Some(sock) = guard.take() {
                unsafe {
                    shutdown(sock, SD_BOTH);
                    closesocket(sock);
                }
            }
        }
        if let Ok(mut p) = self.pending.lock() {
            for (_, (_, tx)) in p.drain() {
                let _ = tx.send(Err("Not connected".into()));
            }
        }
    }

    pub fn open(
        &self,
        bt_addr: u64,
        events: mpsc::Sender<TransportEvent>,
    ) -> Result<(), String> {
        self.close();
        ensure_winsock_init();

        let candidates = [UUID_PRIMARY_079A, UUID_SECONDARY_1107, UUID_PLAIN_SPP_1101];
        for guid in candidates {
            if let Ok(sock) = connect_rfcomm_guid(bt_addr, guid, Duration::from_secs(4)) {
                *self.socket.lock().unwrap() = Some(sock);
                self.spawn_reader(sock, events);
                return Ok(());
            }
        }

        // Fallback: read-only Fast Pair Message Stream for battery if main RFCOMM is unavailable
        if let Ok(fp_sock) = connect_rfcomm_guid(bt_addr, UUID_FAST_PAIR, Duration::from_secs(3)) {
            Self::spawn_fast_pair_reader(fp_sock, events);
        }

        Err("Could not open RFCOMM control channel on earbuds.".into())
    }

    pub fn request(&self, command: u16, payload: Vec<u8>, timeout: Duration) -> Result<Vec<u8>, String> {
        let sock = self
            .socket
            .lock()
            .unwrap()
            .ok_or_else(|| "Earbuds are not connected.".to_string())?;

        let seq = {
            let mut s = self.next_seq.lock().unwrap();
            let current = *s;
            *s = if current >= 0xBF { 1 } else { current + 1 };
            current
        };

        let (tx, rx) = mpsc::channel();
        self.pending.lock().unwrap().insert(seq, (command, tx));

        let pkt = Packet {
            cmd: command,
            seq,
            payload,
        };
        if let Err(e) = send_packet(sock, &pkt) {
            self.pending.lock().unwrap().remove(&seq);
            return Err(e);
        }

        let raw = rx
            .recv_timeout(timeout)
            .map_err(|_| format!("Timed out waiting for response to 0x{command:04X}"))??;

        let Some(&status) = raw.first() else {
            return Ok(Vec::new());
        };
        if status != 0x00 {
            if command == cmd::ANC_WRITE && status == 0x0E {
                return Err("Put at least one earbud in your ear to switch Noise Control.".into());
            }
            return Err(format!("Earbuds rejected command 0x{command:04X} (status 0x{status:02X})"));
        }
        Ok(raw)
    }

    fn spawn_reader(&self, sock: SOCKET, events: mpsc::Sender<TransportEvent>) {
        let socket_ref = Arc::clone(&self.socket);
        let pending_ref = Arc::clone(&self.pending);

        std::thread::spawn(move || {
            let mut decoder = FrameDecoder::default();
            let mut buf = [0u8; 2048];
            loop {
                let n = unsafe { recv(sock, buf.as_mut_ptr(), buf.len() as i32, 0) };
                if n <= 0 {
                    break;
                }
                for pkt in decoder.feed(&buf[..n as usize]) {
                    if pkt.is_response() {
                        let mut map = pending_ref.lock().unwrap();
                        if let Some((expected_cmd, tx)) = map.remove(&pkt.seq) {
                            if expected_cmd == pkt.base_cmd() {
                                let _ = tx.send(Ok(pkt.payload));
                                continue;
                            } else {
                                map.insert(pkt.seq, (expected_cmd, tx));
                            }
                        } else if map.len() == 1 {
                            if let Some((&k, (expected_cmd, _))) = map.iter().next() {
                                if *expected_cmd == pkt.base_cmd() {
                                    if let Some((_, tx)) = map.remove(&k) {
                                        let _ = tx.send(Ok(pkt.payload));
                                        continue;
                                    }
                                }
                            }
                        }
                    }

                    // Device-initiated request or push event
                    if let Some(decoded) = decode_packet(&pkt) {
                        if let Decoded::Request(req_cmd) = decoded {
                            handle_device_request(sock, &pkt, req_cmd);
                        } else {
                            let _ = events.send(TransportEvent::Packet(decoded));
                        }
                    }
                }
            }

            if let Ok(mut guard) = socket_ref.lock() {
                if *guard == Some(sock) {
                    *guard = None;
                }
            }
            if let Ok(mut map) = pending_ref.lock() {
                for (_, (_, tx)) in map.drain() {
                    let _ = tx.send(Err("Connection closed".into()));
                }
            }
            let _ = events.send(TransportEvent::Disconnected);
        });
    }

    fn spawn_fast_pair_reader(sock: SOCKET, events: mpsc::Sender<TransportEvent>) {
        std::thread::spawn(move || {
            let mut buf = [0u8; 512];
            loop {
                let n = unsafe { recv(sock, buf.as_mut_ptr(), buf.len() as i32, 0) };
                if n <= 0 {
                    break;
                }
                let data = &buf[..n as usize];
                let mut i = 0;
                while i + 4 <= data.len() {
                    let group = data[i];
                    let code = data[i + 1];
                    let len = u16::from_be_bytes([data[i + 2], data[i + 3]]) as usize;
                    i += 4;
                    if i + len > data.len() {
                        break;
                    }
                    let body = &data[i..i + len];
                    i += len;
                    if group == 0x03 && code == 0x03 && body.len() >= 3 {
                        let cells = [0, 1, 2]
                            .map(|idx| {
                                let raw = body[idx];
                                let pct = raw & 0x7F;
                                BatteryCell {
                                    part: (idx + 1) as u8,
                                    level: if pct <= 100 { pct } else { 0 },
                                    charging: (raw & 0x80) != 0,
                                }
                            })
                            .to_vec();
                        let _ = events.send(TransportEvent::FastPairBattery(cells));
                    }
                }
            }
            unsafe { closesocket(sock) };
        });
    }
}

fn handle_device_request(sock: SOCKET, pkt: &Packet, req_cmd: u16) {
    let payload: Option<Vec<u8>> = match req_cmd {
        cmd::REQ_TIME => {
            let secs = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs() as u32;
            let b = secs.to_le_bytes();
            Some(vec![0x00, b[0], b[1], b[2], b[3]])
        }
        cmd::REQ_APP_LIST => Some(vec![0x00, 0x01, 0x00]),
        cmd::REQ_CAPABILITIES => Some(vec![0x00, 0x00, 0x00]),
        cmd::REQ_SPATIAL_MODE => Some(vec![0x01]),
        0xF2 => Some(vec![0x00, 0xF2]),
        0xF4 => {
            let mut v = vec![0x00, 0xF4];
            v.extend_from_slice(format!("{{\"cmd\":{}}}", pkt.cmd).as_bytes());
            Some(v)
        }
        _ => None,
    };

    if let Some(body) = payload {
        let reply = Packet {
            cmd: pkt.cmd | 0x8000,
            seq: pkt.seq,
            payload: body,
        };
        let _ = send_packet(sock, &reply);
    }
}

fn send_packet(sock: SOCKET, pkt: &Packet) -> Result<(), String> {
    for frame in encode_frames(pkt, crate::protocol::DEFAULT_FRAME_BUDGET) {
        let mut sent = 0usize;
        while sent < frame.len() {
            let n = unsafe {
                send(
                    sock,
                    frame[sent..].as_ptr(),
                    (frame.len() - sent) as i32,
                    0,
                )
            };
            if n == SOCKET_ERROR || n <= 0 {
                return Err("Failed writing to Bluetooth RFCOMM socket".into());
            }
            sent += n as usize;
        }
    }
    Ok(())
}

fn connect_rfcomm_guid(bt_addr: u64, guid: GUID, timeout: Duration) -> Result<SOCKET, String> {
    unsafe {
        let sock = socket(AF_BTH as i32, SOCK_STREAM as i32, BTHPROTO_RFCOMM as i32);
        if sock == INVALID_SOCKET {
            return Err("Failed creating AF_BTH socket".into());
        }

        let mut non_blocking: u32 = 1;
        let _ = ioctlsocket(sock, FIONBIO as i32, &mut non_blocking);

        let addr = SockAddrBth {
            address_family: AF_BTH,
            bt_addr,
            service_class_id: guid,
            port: 0,
        };

        let rc = connect(
            sock,
            (&addr as *const SockAddrBth).cast(),
            std::mem::size_of::<SockAddrBth>() as i32,
        );

        if rc == SOCKET_ERROR {
            let mut write_fds: FD_SET = std::mem::zeroed();
            write_fds.fd_count = 1;
            write_fds.fd_array[0] = sock;
            let tv = TIMEVAL {
                tv_sec: timeout.as_secs() as i32,
                tv_usec: (timeout.subsec_micros()) as i32,
            };
            let ready = select(0, std::ptr::null_mut(), &mut write_fds, std::ptr::null_mut(), &tv);
            if ready <= 0 {
                closesocket(sock);
                return Err("Bluetooth RFCOMM connection timed out".into());
            }
        }

        // Restore blocking mode for clean reader loop
        let mut blocking: u32 = 0;
        let _ = ioctlsocket(sock, FIONBIO as i32, &mut blocking);
        Ok(sock)
    }
}

#[cfg(test)]
mod tests {
    use super::SockAddrBth;

    #[test]
    fn sockaddr_bth_matches_win32_packed_layout() {
        assert_eq!(std::mem::size_of::<SockAddrBth>(), 30);
    }
}
