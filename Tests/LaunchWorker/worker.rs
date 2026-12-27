#![allow(dead_code)]
extern crate self as idevice;
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
static CONNECTIONS: AtomicUsize = AtomicUsize::new(0);
static LISTS: AtomicUsize = AtomicUsize::new(0);
static REQUESTS: AtomicUsize = AtomicUsize::new(0);
mod tcp {
    pub mod handle {
        pub struct AdapterHandle;
    }
}
struct RsdHandshake(bool);
fn require_prepared_service(handshake: &RsdHandshake, _: &str) -> Result<(), ()> {
    handshake.0.then_some(()).ok_or(())
}
trait RsdService {
    fn rsd_service_name() -> String;
}
mod core_device {
    use super::*;
    pub struct AppListEntry {
        pub name: String,
        pub bundle_identifier: String,
        pub is_hidden: bool,
        pub is_internal: bool,
        pub is_app_clip: bool,
    }
    pub struct AppServiceClient;
    impl RsdService for AppServiceClient {
        fn rsd_service_name() -> String {
            "appservice".into()
        }
    }
    impl AppServiceClient {
        pub async fn list_apps(
            &mut self,
            clips: bool,
            removable: bool,
            hidden: bool,
            internal: bool,
            default_apps: bool,
        ) -> Result<Vec<AppListEntry>, ()> {
            LISTS.fetch_add(1, SeqCst);
            assert!(!clips && removable && !hidden && !internal && default_apps);
            Ok([
                ("Safari", "com.apple.mobilesafari", false),
                ("Calendar", "com.apple.mobilecal", false),
                ("\u{200e}WhatsApp", "net.whatsapp.WhatsApp", false),
                ("Sky App", "first", false),
                ("SkyApp", "second", false),
                ("Secret", "hidden", true),
                ("Notes", "notes.one", false),
                ("Notes", "notes.two", false),
            ].into_iter().map(|(name, bundle, hidden)| AppListEntry {
                name: name.into(),
                bundle_identifier: bundle.into(),
                is_hidden: hidden,
                is_internal: false,
                is_app_clip: false,
            }).collect())
        }

        pub async fn connect_rsd(
            _: &mut tcp::handle::AdapterHandle,
            _: &mut RsdHandshake,
        ) -> Result<Self, ()> {
            CONNECTIONS.fetch_add(1, SeqCst);
            Ok(Self)
        }
        pub async fn launch_application(
            &mut self,
            target: &str,
            args: &[&str],
            kill: bool,
            suspended: bool,
            _: Option<()>,
            _: Option<()>,
            _: Option<()>,
        ) -> Result<(), ()> {
            assert!(args.is_empty() && !kill && !suspended);
            assert!(matches!(target, "com.apple.mobiletimer" | "com.spotify.client"
                | "com.apple.mobilesafari" | "com.apple.Maps" | "com.apple.mobilecal" | "net.whatsapp.WhatsApp"));
            REQUESTS.fetch_add(1, SeqCst);
            if target == "com.apple.Maps" {
                std::future::pending().await
            } else {
                Ok(())
            }
        }
    }
}
include!("quick-launch.rs");

#[tokio::test(start_paused = true)]
async fn connection_reuse_and_timeout() {
    use quick_launch::*;
    let worker = tokio::spawn(serve(tcp::handle::AdapterHandle, RsdHandshake(true)));
    tokio::task::yield_now().await;
    for target in [1, 2, 3, 1] {
        let id = skydive_launch_begin(target);
        assert_ne!(id, 0);
        tokio::task::yield_now().await;
        if target == 3 {
            assert_eq!(CONNECTIONS.load(SeqCst), 1);
            tokio::time::advance(std::time::Duration::from_secs(3)).await;
            tokio::task::yield_now().await;
        }
        assert_eq!(
            skydive_launch_poll(id, true),
            if target == 3 { -4 } else { 1 }
        );
    }
    assert_eq!(REQUESTS.load(SeqCst), 4);
    assert_eq!(CONNECTIONS.load(SeqCst), 2);
    for (name, status) in [
        ("Safari", 1),
        ("CALENDAR", 1),
        ("WhatsApp", 1),
        ("Whats App", 1),
        ("Notes", -5),
        ("Whats", -5),
        ("SkyApp", -5),
        ("Notes", -5),
        ("Secret", -5),
        ("com.apple.mobilecal", -5),
    ] {
        if name == "Whats" {
            assert_eq!(LISTS.load(SeqCst), 1);
            tokio::time::advance(std::time::Duration::from_secs(11)).await;
        }
        let id = unsafe { skydive_launch_begin_named(name.as_ptr(), name.len()) };
        assert_ne!(id, 0);
        tokio::task::yield_now().await;
        assert_eq!(skydive_launch_poll(id, true), status);
    }
    assert_eq!(REQUESTS.load(SeqCst), 8);
    assert_eq!(CONNECTIONS.load(SeqCst), 2);
    assert_eq!(LISTS.load(SeqCst), 4);
    let stage = |bytes: &[u8]| unsafe { skyphone_stage_text(bytes.as_ptr(), bytes.len()) };
    for invalid in [b"".as_slice(), b"a\nb", b"a\0b", &[0xff], &[b'a';4097]] {
        assert_eq!(stage(invalid), 0);
    }
    let text = "Café 東京 👋".as_bytes();
    let id = stage(text);
    assert_ne!(id, 0);
    assert_eq!(skydive_launch_begin(1), 0);
    tokio::task::yield_now().await;
    assert_eq!(skydive_launch_poll(id,false),1);
    assert_eq!(stage(text), 0, "no overlap before key release");
    assert_eq!(skydive_launch_poll(id,true),1);
    assert_eq!(PASTES.load(SeqCst),1);
    let cancelled = stage(text);
    assert_ne!(cancelled,0);
    skydive_launch_poll(cancelled,true);
    tokio::task::yield_now().await;
    assert_eq!(PASTES.load(SeqCst),1);
    let next = stage(text);
    assert_ne!(next, 0);
    tokio::task::yield_now().await;
    assert_eq!(skydive_launch_poll(next, false), 0, "wait for previous restore");
    tokio::time::advance(std::time::Duration::from_millis(400)).await;
    tokio::task::yield_now().await;
    assert_eq!(skydive_launch_poll(next, true), 1);
    assert_eq!(PASTES.load(SeqCst), 2);
    // The capture loop drops the launch worker on suspension. A pending
    // request must neither survive that drop nor wake up in its replacement.
    let queued = skydive_launch_begin(1);
    assert_ne!(queued, 0);
    worker.abort();
    let _ = worker.await;
    assert!(!skydive_launch_available());
    assert_eq!(skydive_launch_poll(queued, false), -1);
    assert_eq!(skydive_launch_begin(1), 0);
    let replacement = tokio::spawn(serve(tcp::handle::AdapterHandle, RsdHandshake(true)));
    tokio::task::yield_now().await;
    assert_eq!(REQUESTS.load(SeqCst), 8);
    let fresh = skydive_launch_begin(2);
    assert_ne!(fresh, 0);
    tokio::task::yield_now().await;
    assert_eq!(skydive_launch_poll(fresh, true), 1);
    assert_eq!(REQUESTS.load(SeqCst), 9);
    replacement.abort();
    let _ = replacement.await;
    verify_suspended_receipts().await;
}

async fn verify_suspended_receipts() {
    use quick_launch::*;
    let mut receipt = SessionReceipt::default();
    let new_worker = || serve(tcp::handle::AdapterHandle, RsdHandshake(true));
    let launches = new_worker();
    tokio::pin!(launches);
    macro_rules! tick {
        () => { tokio::select! { biased; _ = &mut launches => panic!(), _ = tokio::task::yield_now() => {} } };
    }
    tick!();
    let before = REQUESTS.load(SeqCst);
    for clear_first in [true, false] {
        let id = skydive_launch_begin(1);
        tick!();
        assert_eq!(skydive_launch_poll(id, false), 1);
        receipt.before_suspend();
        if clear_first { assert_eq!(skydive_launch_poll(id, true), 1); }
        launches.set(new_worker());
        tick!();
        assert_eq!(skydive_launch_poll(id + 1, true), -1);
        if !clear_first {
            assert!(skydive_launch_ms(id, true) >= 0);
            assert_eq!(skydive_launch_poll(id, true), 1);
        }
        assert_eq!(skydive_launch_poll(id, false), -1);
    }
    let pending = skydive_launch_begin(3);
    tick!();
    assert_eq!(skydive_launch_poll(pending, false), 0);
    receipt.before_suspend();
    launches.set(new_worker());
    tick!();
    assert_eq!(skydive_launch_poll(pending, false), -1);
    let text = "Café 東京 👋".as_bytes();
    let paste = unsafe { skyphone_stage_text(text.as_ptr(), text.len()) };
    tick!();
    assert_eq!(skydive_launch_poll(paste, false), 1);
    receipt.before_suspend();
    launches.set(new_worker());
    tick!();
    assert_eq!(skydive_launch_poll(paste, false), -1);
    let last = skydive_launch_begin(2);
    tick!();
    receipt.before_suspend();
    launches.set(new_worker());
    assert_eq!(skydive_launch_poll(last, false), 1);
    drop(receipt);
    assert_eq!(skydive_launch_poll(last, false), -1);
    assert_eq!(REQUESTS.load(SeqCst), before + 4);
}

static PASTES: AtomicUsize = AtomicUsize::new(0);
async fn stage_text(_: &mut tcp::handle::AdapterHandle, _: &mut RsdHandshake, id: u64, text: &str) -> Result<(), ()> {
    assert_eq!(text, "Café 東京 👋");
    PASTES.fetch_add(1, SeqCst);
    quick_launch::finish(id, 1);
    tokio::time::sleep(std::time::Duration::from_millis(350)).await;
    Ok(())
}

// Exercise the production admission guard and launch worker together. The
// transport may still be releasing touches after its park sender is revoked.
use std::time::Duration;
use tokio::sync::watch;
struct DeveloperReady;
struct EventEmitter;
struct ControlGate;
type PublicFailure = ();
fn input_service_connection_failed() {}
impl EventEmitter {
    fn input_suspended(&self) -> Result<(), ()> { Ok(()) }
}
async fn run_png_input_probe(
    _: &DeveloperReady,
    _: &mut tcp::handle::AdapterHandle,
    handshake: &mut RsdHandshake,
    _: &EventEmitter,
    _: &mut ControlGate,
    park: &mut watch::Receiver<bool>,
    mut cancel: watch::Receiver<bool>,
) -> Result<(), ()> {
    let launches = quick_launch::serve(tcp::handle::AdapterHandle, RsdHandshake(handshake.0));
    tokio::pin!(launches);
    tokio::select! {
        biased;
        _ = cancel.changed() => return Ok(()),
        result = park.changed() => {
            if result.is_err() { tokio::time::sleep(Duration::from_millis(150)).await; }
        }
        _ = &mut launches => unreachable!(),
    }
    Ok(())
}
include!("cellular-restart.rs");

fn session(service: bool) -> (watch::Sender<bool>, tokio::task::JoinHandle<Result<(), ()>>) {
    let (tx, rx) = watch::channel(false);
    let task = tokio::spawn(async move {
        run_parkable(&DeveloperReady, &mut tcp::handle::AdapterHandle,
                     &mut RsdHandshake(service), &EventEmitter, ControlGate, rx).await
    });
    (tx, task)
}

#[tokio::test(start_paused = true)]
async fn exclusive_until_cleanup_finishes() {
    use quick_launch::*;
    let (stop, first) = session(true);
    assert_eq!(skyphone_launch_state(), 0);
    tokio::task::yield_now().await;
    assert_eq!(skyphone_launch_state(), 1);
    let token = skyphone_cellular_link(0, 0);
    assert_ne!(token, 0);
    assert_eq!(skyphone_cellular_link(token, 1), 1);
    tokio::task::yield_now().await;
    assert_eq!(skyphone_launch_state(), 0);
    assert_eq!(skyphone_cellular_link(token, 3), 1);
    tokio::task::yield_now().await;
    assert!(skydive_launch_available());

    let (_b, second) = session(true);
    assert!(second.await.unwrap().is_err());
    assert_eq!(skyphone_cellular_link(0, 0), 0);
    assert_eq!(skyphone_cellular_link(token, 1), 0);
    assert_eq!(skyphone_cellular_link(token, 3), 0);
    let (_c, third) = session(true);
    tokio::task::yield_now().await;
    assert!(!first.is_finished());
    assert!(third.is_finished(), "must refuse rather than queue a replacement");
    assert!(third.await.unwrap().is_err());
    first.await.unwrap().unwrap();
    drop(stop);
    assert_eq!(skyphone_launch_state(), 0);

    let (stop, next) = session(true);
    tokio::task::yield_now().await;
    assert!(skydive_launch_available());
    let queued = skydive_launch_begin(1);
    assert_ne!(queued, 0);
    let now = tokio::time::Instant::now();
    stop.send(true).unwrap();
    next.await.unwrap().unwrap();
    assert_eq!(now, tokio::time::Instant::now());
    assert_eq!(skydive_launch_poll(queued, false), -1);
    assert_eq!(skyphone_launch_state(), 0);
}

#[tokio::test(start_paused = true)]
async fn missing_service_and_cancel() {
    use quick_launch::*;
    let (_tx, missing) = session(false);
    tokio::task::yield_now().await;
    assert_eq!(skyphone_launch_state(), 2);
    assert!(!skydive_launch_available());
    assert_eq!(skydive_launch_begin(1), 0);
    missing.abort();
    assert!(missing.await.unwrap_err().is_cancelled());
    assert_eq!(skyphone_launch_state(), 0);
    assert_eq!(skyphone_cellular_link(0, 0), 0);
    let (_tx, healthy) = session(true);
    tokio::task::yield_now().await;
    assert!(skydive_launch_available());
    healthy.abort();
    let _ = healthy.await;
    assert_eq!(skyphone_launch_state(), 0);
}
