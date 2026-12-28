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
