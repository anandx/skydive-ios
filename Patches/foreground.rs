// Only the PID stays in this session. No screen contents or identifiers cross the bridge.
struct Foreground {
    adapter: tcp::handle::AdapterHandle,
    port: Option<u16>,
    channel: Option<ictl_ax::Session<Box<dyn idevice::ReadWrite>>>,
    last: Option<i64>,
    failures: u8,
}

impl Foreground {
    async fn read(&mut self, port: u16) -> Option<i64> {
        let budget = Duration::from_millis(800);
        if self.channel.is_none() {
            let stream: Box<dyn idevice::ReadWrite> = Box::new(self.adapter.connect(port).await.ok()?);
            self.channel = Some(ictl_ax::Session::connect(stream, budget).await.ok()?);
        }
        let pid = self.channel.as_ref()?.frontmost_app_within(budget).await.ok()?.pid;
        (pid > 0).then_some(pid)
    }

    // Keep this future alive across captures. Retry the read channel independently
    // of HID. A sustained outage after a successful bind suspends input.
    async fn next_change(mut self) -> (Self, bool) {
        let Some(port) = self.port else { return std::future::pending().await };
        loop {
            if self.last.is_some() || self.failures != 0 {
                tokio::time::sleep(Duration::from_millis(if self.failures >= 3 { 900 } else { 250 })).await;
            }
            let result = tokio::time::timeout(Duration::from_millis(1100), self.read(port)).await;
            if let Ok(Some(pid)) = result {
                let changed = self.last.replace(pid).is_some_and(|old| old != pid);
                let restored = self.failures >= 3;
                self.failures = 0;
                if changed || restored { return (self, true); }
            } else {
                self.channel = None;
                self.failures = self.failures.saturating_add(1);
                if self.failures == 3 && self.last.is_some() { return (self, false); }
            }
        }
    }
}

async fn stage_text(adapter: &mut tcp::handle::AdapterHandle, handshake: &mut RsdHandshake,
                    id: u64, text: &str) -> Result<(), ()> {
    use idevice::core_device::{PasteboardServiceClient, GENERAL_PASTEBOARD};
    let mut board = PasteboardServiceClient::connect_rsd(adapter, handshake).await.map_err(|_| ())?;
    if quick_launch::skydive_launch_poll(id, false) != 0 { return Err(()); }
    board.set_text(text, GENERAL_PASTEBOARD).await.map_err(|_| ())
}

// A single universal HID report with both bits can type a literal "v" on iOS.
// Use distinct Indigo edges and always attempt release, even on a partial write.
async fn paste_chord(hid: &mut IndigoHidClient<Box<dyn idevice::ReadWrite>>) -> Result<(), PublicFailure> {
    const COMMAND: u64 = 0xe3;
    const V: u64 = 0x19;
    modifier_chord(hid, COMMAND, V).await
}

// iOS can also interpret simultaneous Shift+8 as just 8. Keep modifier
// edges outside the key edges, and attempt both releases after errors.
async fn modifier_chord(hid: &mut IndigoHidClient<Box<dyn idevice::ReadWrite>>, modifier: u64, key: u64) -> Result<(), PublicFailure> {
    async fn edge(hid: &mut IndigoHidClient<Box<dyn idevice::ReadWrite>>, usage: u64, state: ButtonState) -> Result<(), PublicFailure> {
        tokio::time::timeout(Duration::from_millis(180), hid.send_keyboard(usage, state))
            .await.map_err(|_| input_service_connection_failed())?
            .map_err(|error| classify_hid_error(error, "keyboard_input"))
    }
    let pressed = edge(hid, modifier, ButtonState::Down).await;
    let typed = if pressed.is_ok() {
        let down = edge(hid, key, ButtonState::Down).await;
        if modifier == 0xe1 && down.is_ok() {
            tokio::time::sleep(Duration::from_millis(12)).await;
        }
        let up = edge(hid, key, ButtonState::Up).await;
        down.and(up)
    } else { pressed };
    let released = edge(hid, modifier, ButtonState::Up).await;
    // Indigo and the ordinary keyboard service have separate delivery queues.
    // Give iOS a release interval before the next plain key (notably * then 8,
    // which share a usage). Do not change the Command-V path or replay input.
    if modifier == 0xe1 && released.is_ok() && typed.is_ok() {
        tokio::time::sleep(Duration::from_millis(32)).await;
    }
    typed.and(released)
}
