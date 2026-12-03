//! Out-of-band pause notifications and completion waiters for async Rust entrypoints.

use lazy_static::lazy_static;
use std::collections::HashMap;
use std::sync::mpsc::{self, Receiver, SyncSender};
use std::sync::{Arc, Mutex};

type PauseListener = Arc<dyn Fn(&str, &str) + Send + Sync>;

lazy_static! {
    static ref PAUSE_LISTENER: Mutex<Option<PauseListener>> = Mutex::new(None);
    static ref WAITERS: Mutex<HashMap<String, SyncSender<Result<String, String>>>> =
        Mutex::new(HashMap::new());
}

/// Replace the global pause listener (e.g. FRB StreamSink forwarder). Pass `None` to clear.
pub fn set_pause_listener(listener: Option<PauseListener>) {
    if let Ok(mut slot) = PAUSE_LISTENER.lock() {
        *slot = listener;
    }
}

pub fn notify_pause(plugin_id: &str, pause_json: &str) {
    if let Ok(slot) = PAUSE_LISTENER.lock() {
        if let Some(listener) = slot.as_ref() {
            listener(plugin_id, pause_json);
        }
    }
}

/// Prepare a oneshot waiter; caller blocks on the returned [`Receiver`] until
/// [`complete_waiter`] or [`cancel_waiter`].
pub fn prepare_waiter(plugin_id: &str) -> Receiver<Result<String, String>> {
    let (tx, rx) = mpsc::sync_channel(1);
    if let Ok(mut map) = WAITERS.lock() {
        map.insert(plugin_id.to_string(), tx);
    }
    rx
}

pub fn complete_waiter(plugin_id: &str, result: Result<String, String>) {
    if let Ok(mut map) = WAITERS.lock() {
        if let Some(tx) = map.remove(plugin_id) {
            let _ = tx.send(result);
        }
    }
}

pub fn cancel_waiter(plugin_id: &str) {
    if let Ok(mut map) = WAITERS.lock() {
        map.remove(plugin_id);
    }
}

pub fn has_waiter(plugin_id: &str) -> bool {
    WAITERS
        .lock()
        .ok()
        .map(|m| m.contains_key(plugin_id))
        .unwrap_or(false)
}
