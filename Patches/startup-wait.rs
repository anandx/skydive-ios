// Only for disposable network operations before input starts. Never wrap a
// pairing commit, a device mutation or the running control loop in this race.
async fn startup_wait<F: std::future::Future>(
    cancellation: &Option<tokio::sync::watch::Receiver<bool>>,
    work: F,
) -> Option<F::Output> {
    let Some(mut stop) = cancellation.clone() else {
        return Some(work.await);
    };
    tokio::select! {
        biased;
        _ = stop.wait_for(|stopped| *stopped) => None,
        output = work => Some(output),
    }
}

// Only the initial keyboard, before any input. The client is discarded on Stop.
// Give a pending reply a bounded drain without starting or retrying a request.
async fn initial_keyboard_wait<F: std::future::Future>(
    mut stop: tokio::sync::watch::Receiver<bool>,
    work: F,
) -> Option<F::Output> {
    tokio::pin!(work);
    let mut started = false;
    tokio::select! {
        biased;
        _ = stop.wait_for(|stopped| *stopped) => {
            if started {
                let _ = tokio::time::timeout(std::time::Duration::from_millis(500), &mut work).await;
            }
            None
        }
        output = async {
            started = true;
            (&mut work).await
        } => Some(output),
    }
}

#[cfg(test)]
mod startup_wait_tests {
    use super::startup_wait;
    use tokio::sync::watch;

    #[tokio::test]
    async fn stop_during_settle_skips_display_connection() {
        let (tx, rx) = watch::channel(false);
        let (settled, wait) = tokio::sync::oneshot::channel();
        let probe = async {
            wait.await.unwrap();
            panic!("display opened after stop");
        };
        let cancel = Some(rx);
        let pending = startup_wait(&cancel, probe);
        tokio::pin!(pending);
        tokio::select! {
            biased;
            _ = &mut pending => panic!("ended before cancellation"),
            _ = std::future::ready(()) => {}
        }
        tx.send(true).unwrap();
        settled.send(()).unwrap();
        assert_eq!(pending.await, None::<()>);
    }

    #[tokio::test]
    async fn stop_wins_before_poll_and_during_wait() {
        let (tx, rx) = watch::channel(false);
        let cancel = Some(rx);
        let pending = startup_wait(&cancel, std::future::pending::<()>());
        tokio::pin!(pending);
        tokio::select! {
            biased;
            _ = &mut pending => panic!("ended before cancellation"),
            _ = std::future::ready(()) => {}
        }
        tx.send(true).unwrap();
        assert_eq!(pending.await, None);
        assert_eq!(startup_wait(&cancel, async { panic!("polled after stop"); }).await, None::<()>);
    }

    #[tokio::test]
    async fn keep_errors_and_stop_on_owner_loss() {
        let (tx, rx) = watch::channel(false);
        let cancel = Some(rx);
        let error = Err::<(), _>("timeout");
        assert_eq!(startup_wait(&cancel, async { error }).await, Some(error));
        drop(tx);
        assert_eq!(startup_wait(&cancel, async { 42 }).await, None);
        assert_eq!(startup_wait(&None, async { 42 }).await, Some(42));
    }
}

#[cfg(test)]
mod initial_keyboard_tests {
    use super::initial_keyboard_wait;
    use std::time::Duration;
    use tokio::sync::watch;

    #[tokio::test]
    async fn never_start_after_stop_or_owner_loss() {
        let (tx, rx) = watch::channel(false);
        tx.send(true).unwrap();
        assert_eq!(initial_keyboard_wait(rx, async { panic!("late request") }).await, None::<()>);
        let (tx, rx) = watch::channel(false);
        drop(tx);
        assert_eq!(initial_keyboard_wait(rx, async { panic!("owner gone") }).await, None::<()>);
    }

    #[tokio::test]
    async fn cancellation_drains_once_and_discards_reply() {
        let (tx, rx) = watch::channel(false);
        let mut calls = 0;
        let mut replied = false;
        let result = initial_keyboard_wait(rx, async {
            calls += 1;
            tx.send(true).unwrap();
            tokio::task::yield_now().await;
            replied = true;
            42
        }).await;
        assert_eq!(result, None);
        assert!(replied);
        assert_eq!(calls, 1);
    }

    #[tokio::test]
    async fn only_stopped_requests_have_a_short_deadline() {
        let (tx, rx) = watch::channel(false);
        let slow = initial_keyboard_wait(rx.clone(), async {
            tokio::time::sleep(Duration::from_millis(600)).await;
            Err::<(), _>("original error")
        }).await;
        assert_eq!(slow, Some(Err("original error")));
        let stuck = initial_keyboard_wait(rx, async {
            tx.send(true).unwrap();
            std::future::pending::<()>().await
        });
        assert_eq!(tokio::time::timeout(Duration::from_secs(2), stuck).await.unwrap(), None);
    }
}
