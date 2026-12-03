//! `host.db` module — trait contract + Host impl.

use fluau::host_module;

use super::db;
use fluau::Host;

#[host_module(
    id = "db",
    summary = "Per-plugin key-value storage"
)]
pub trait HostDb {
    #[lua(name = "get")]
    fn get(&self, key: String) -> Option<String>;

    #[lua(name = "set")]
    fn set(&self, key: String, value: String) -> Result<(), String>;
}

impl HostDb for Host {
    fn get(&self, key: String) -> Option<String> {
        db::get(&self.plugin_id, &key).ok().flatten()
    }

    fn set(&self, key: String, value: String) -> Result<(), String> {
        db::set(&self.plugin_id, &key, &value)
    }
}
