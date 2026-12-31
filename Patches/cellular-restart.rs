// A complete, geometry-checked stream frame buys a short pause between
// screenshots. The hard deadline keeps native orientation checks running.
#[derive(Default)]
struct StreamPacing {
    until: std::sync::Mutex<Option<tokio::time::Instant>>,
    wake: tokio::sync::Notify,
}
impl StreamPacing {
    fn update(&self, fresh: bool) {
        let mut lease = self.until.lock().unwrap();
        if fresh {
            *lease = Some(tokio::time::Instant::now() + std::time::Duration::from_millis(220));
        } else if lease.take().is_some() {
            self.wake.notify_one();
        }
    }
    async fn wait(&self, earliest: tokio::time::Instant) {
        let limit = earliest + std::time::Duration::from_millis(335);
        loop {
            let Some(end) = *self.until.lock().unwrap() else { return };
            if tokio::time::Instant::now() >= end.min(limit) { return }
            tokio::select! {
                _ = self.wake.notified() => (),
                _ = tokio::time::sleep_until(end.min(limit)) => (),
            }
        }
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn skyphone_stream_frame(token: u64, fresh: u32) {
    if let Ok(slot) = LINK.lock() {
        if let Some(link) = slot.as_ref().filter(|s| s.token == token && !s.idle && s.request.is_some()) {
            link.pacing.update(fresh == 1);
        }
    }
}
// One receiver for the one active local phone. No capture/HID
// clients survive while parked, only the previously authenticated transport.
struct ParkLink {
    pacing: std::sync::Arc<StreamPacing>,
    token: u64,
    // Revocation closes the channel immediately. Only Registration::drop
    // releases the slot, after the pinned launch worker has been dropped.
    request: Option<tokio::sync::watch::Sender<bool>>,
    idle: bool,
}
static LINK: std::sync::Mutex<Option<ParkLink>> = std::sync::Mutex::new(None);
static SERIAL: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
struct Registration(u64);
impl Drop for Registration {
    fn drop(&mut self) {
        if let Ok(mut slot) = LINK.lock() {
            if slot.as_ref().is_some_and(|s| s.token == self.0) {
                *slot = None;
            }
        }
    }
}

// 0 = identify, 1 = park, 2 = check parking complete, 3 = resume.
// Never let a stale app task wake a replacement connection.
#[unsafe(no_mangle)]
pub extern "C" fn skyphone_cellular_link(token: u64, operation: u32) -> u64 {
    let Ok(mut slot) = LINK.lock() else { return 0 };
    let Some(link) = slot.as_mut() else { return 0 };
    let Some(request) = &link.request else { return 0 };
    if operation == 0 {
        return link.token;
    }
    if link.token != token {
        return 0;
    }
    match operation {
        1 if !link.idle => request.send(true).is_ok() as u64,
        2 => link.idle as u64,
        3 if link.idle => {
            link.idle = false;
            request.send(false).is_ok() as u64
        }
        _ => 0,
    }
}

async fn run_parkable(
    readiness: &DeveloperReady,
    adapter: &mut tcp::handle::AdapterHandle,
    handshake: &mut RsdHandshake,
    emitter: &EventEmitter,
    mut controls: ControlGate,
    mut cancellation: tokio::sync::watch::Receiver<bool>,
) -> Result<(), PublicFailure> {
    let token = SERIAL.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let (request, mut park) = tokio::sync::watch::channel(false);
    let _owner = Registration(token);
    // The app has one active paired phone. Fail closed on overlapping sessions:
    // neither caller can park a different phone's adapter.
    {
        let mut slot = LINK.lock().unwrap();
        if let Some(incumbent) = slot.as_mut() {
            // A third connection must not enter during the first one's cleanup.
            incumbent.request = None;
            return Err(input_service_connection_failed());
        }
        *slot = Some(ParkLink {
            pacing: Default::default(),
            token,
            request: Some(request),
            idle: false,
        });
    }
    loop {
        if *cancellation.borrow() {
            return Ok(());
        }
        run_png_input_probe(
            readiness,
            adapter,
            handshake,
            emitter,
            &mut controls,
            &mut park,
            cancellation.clone(),
        )
        .await?;
        if *cancellation.borrow() || !*park.borrow_and_update() {
            return Ok(());
        }
        emitter.input_suspended()?;
        {
            let mut slot = LINK.lock().unwrap();
            let Some(link) = slot.as_mut().filter(|s| s.token == token && s.request.is_some()) else {
                return Ok(());
            };
            link.pacing.update(false);
            link.idle = true;
        }
        // Suspend all phone services until a new explicit start, even if
        // the UI task is delayed. Never retain a parked connection indefinitely.
        tokio::select! {
            biased;
            _ = cancellation.changed() => return Ok(()),
            _ = tokio::time::sleep(Duration::from_secs(46)) => return Ok(()),
            result = park.changed() => if result.is_err() || *park.borrow() { return Ok(()); }
        }
    }
}
