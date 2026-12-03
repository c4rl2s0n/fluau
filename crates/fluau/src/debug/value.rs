//! Serialized debug values (JSON-safe).

use serde_json::Value as JsonValue;

/// A local binding visible to the inspector.
#[derive(Clone, Debug, serde::Serialize)]
pub struct LocalValue {
    pub name: String,
    pub value: JsonValue,
    /// `"local"` or `"upvalue"`.
    pub kind: String,
}
