//! `host.log` module — trait contract + Host impl.

use fluau::host_module;
use fluau::Host;

#[host_module(id = "log", summary = "Diagnostic logging to the host")]
pub trait HostLog {
    #[lua(name = "debug")]
    fn debug(&self, message: String);

    #[lua(name = "info")]
    fn info(&self, message: String);

    #[lua(name = "warn")]
    fn warn(&self, message: String);

    #[lua(name = "error")]
    fn error(&self, message: String);
}

impl HostLog for Host {
    fn debug(&self, message: String) {
        log::debug!(target: "fluau.plugin", "[{}] {message}", self.plugin_id);
    }

    fn info(&self, message: String) {
        log::info!(target: "fluau.plugin", "[{}] {message}", self.plugin_id);
    }

    fn warn(&self, message: String) {
        log::warn!(target: "fluau.plugin", "[{}] {message}", self.plugin_id);
    }

    fn error(&self, message: String) {
        log::error!(target: "fluau.plugin", "[{}] {message}", self.plugin_id);
    }
}
