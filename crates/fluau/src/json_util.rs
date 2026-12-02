//! Helpers to convert between Lua values and JSON.
//!
//! Untrusted text is never treated as JSON syntax without parse → validate →
//! re-serialize. Prefer Lua tables (`lua_to_json`) over string returns.

use mlua::{Lua, Result as LuaResult, Table, Value};
use serde_json::{Map as JsonMap, Number, Value as JsonValue};

/// Convert a serde_json value into an owned Lua value.
pub fn json_to_lua(lua: &Lua, value: &JsonValue) -> LuaResult<Value> {
    match value {
        JsonValue::Null => Ok(Value::Nil),
        JsonValue::Bool(b) => Ok(Value::Boolean(*b)),
        JsonValue::Number(n) => {
            // Luau uses i32 for Integer; fall back to Number for larger values.
            if let Some(i) = n.as_i64() {
                if let Ok(small) = i32::try_from(i) {
                    Ok(Value::Integer(small))
                } else {
                    Ok(Value::Number(i as f64))
                }
            } else if let Some(f) = n.as_f64() {
                Ok(Value::Number(f))
            } else {
                Ok(Value::Nil)
            }
        }
        JsonValue::String(s) => Ok(Value::String(lua.create_string(s)?)),
        JsonValue::Array(arr) => {
            let table = lua.create_table_with_capacity(arr.len(), 0)?;
            for (i, item) in arr.iter().enumerate() {
                table.set(i + 1, json_to_lua(lua, item)?)?;
            }
            Ok(Value::Table(table))
        }
        JsonValue::Object(obj) => {
            let table = lua.create_table_with_capacity(0, obj.len())?;
            for (k, v) in obj {
                table.set(k.as_str(), json_to_lua(lua, v)?)?;
            }
            Ok(Value::Table(table))
        }
    }
}

/// Convert a Lua value into JSON.
pub fn lua_to_json(value: Value) -> LuaResult<JsonValue> {
    match value {
        Value::Nil => Ok(JsonValue::Null),
        Value::Boolean(b) => Ok(JsonValue::Bool(b)),
        Value::Integer(i) => Ok(JsonValue::Number(Number::from(i))),
        Value::Number(n) => Ok(Number::from_f64(n)
            .map(JsonValue::Number)
            .unwrap_or(JsonValue::Null)),
        Value::String(s) => Ok(JsonValue::String(s.to_string_lossy().to_owned())),
        Value::Table(table) => lua_table_to_json(table),
        _ => Err(mlua::Error::runtime(
            "unsupported Lua value for JSON conversion",
        )),
    }
}

fn lua_array_index(key: &Value) -> Option<usize> {
    match key {
        Value::Integer(i) if *i >= 1 => Some(*i as usize),
        Value::Number(n) if n.is_finite() && *n >= 1.0 && n.fract() == 0.0 => {
            Some(*n as usize)
        }
        _ => None,
    }
}

fn lua_table_to_json(table: Table) -> LuaResult<JsonValue> {
    // Detect array-like tables (consecutive integer keys starting at 1).
    // Accept both Integer and whole Number keys (mlua may yield either).
    let mut max_index = 0usize;
    let mut is_array = true;
    let mut pair_count = 0usize;

    for pair in table.pairs::<Value, Value>() {
        let (key, _) = pair?;
        pair_count += 1;
        if let Some(i) = lua_array_index(&key) {
            max_index = max_index.max(i);
        } else {
            is_array = false;
        }
    }

    if is_array && pair_count > 0 && max_index == pair_count {
        let mut arr = Vec::with_capacity(max_index);
        for i in 1..=max_index {
            let v: Value = table.get(i)?;
            arr.push(lua_to_json(v)?);
        }
        return Ok(JsonValue::Array(arr));
    }

    let mut map = JsonMap::new();
    for pair in table.pairs::<Value, Value>() {
        let (key, value) = pair?;
        let key_str = match key {
            Value::String(s) => s.to_string_lossy().to_owned(),
            Value::Integer(i) => i.to_string(),
            Value::Number(n) => n.to_string(),
            _ => continue,
        };
        map.insert(key_str, lua_to_json(value)?);
    }
    Ok(JsonValue::Object(map))
}

/// Parse untrusted JSON text and re-serialize so string contents cannot act as syntax.
fn parse_reencode(text: &str) -> Result<JsonValue, String> {
    serde_json::from_str::<JsonValue>(text.trim())
        .map_err(|e| format!("invalid JSON: {e}"))
}

/// Normalize a Lua return value into an intents JSON array string.
pub fn value_to_intents_json(value: Value) -> LuaResult<String> {
    match value {
        Value::Nil => Ok("[]".to_string()),
        Value::String(s) => {
            let text = s.to_string_lossy();
            let trimmed = text.trim();
            if trimmed.is_empty() {
                return Ok("[]".to_string());
            }
            // Only attempt JSON when it looks like a container; otherwise empty intents.
            if !(trimmed.starts_with('[') || trimmed.starts_with('{')) {
                return Ok("[]".to_string());
            }
            let parsed = parse_reencode(trimmed).map_err(mlua::Error::runtime)?;
            match parsed {
                JsonValue::Array(_) => Ok(parsed.to_string()),
                JsonValue::Object(_) => Ok(JsonValue::Array(vec![parsed]).to_string()),
                _ => Err(mlua::Error::runtime(
                    "intents JSON string must be an array or object",
                )),
            }
        }
        other => {
            let json = lua_to_json(other)?;
            match json {
                JsonValue::Array(_) => Ok(json.to_string()),
                JsonValue::Object(_) => Ok(JsonValue::Array(vec![json]).to_string()),
                _ => Ok("[]".to_string()),
            }
        }
    }
}

/// Extract widget JSON string from a Lua return value (widget constructors return JSON strings).
///
/// The string is parsed and re-serialized as a JSON **object** so plugin-authored
/// text cannot inject structure via raw pass-through.
pub fn value_to_widget_json(value: Value) -> Result<String, String> {
    match value {
        Value::String(s) => {
            let text = s.to_string_lossy();
            let parsed = parse_reencode(&text)?;
            match parsed {
                JsonValue::Object(_) => Ok(parsed.to_string()),
                _ => Err("render() widget JSON must be a JSON object".to_string()),
            }
        }
        _ => Err("render() must return a widget (JSON string from ui.*)".to_string()),
    }
}

/// Encode a capability / `dispatch` return value as a JSON text string.
///
/// Lua strings that look like JSON are parse+re-encoded; plain strings become
/// JSON string literals via serde.
pub fn value_to_capability_json(value: Value) -> Result<String, String> {
    match value {
        Value::Nil => Ok("null".to_string()),
        Value::String(s) => {
            let text = s.to_string_lossy();
            let trimmed = text.trim();
            if trimmed.starts_with('{') || trimmed.starts_with('[') {
                let parsed = parse_reencode(trimmed)?;
                match parsed {
                    JsonValue::Object(_) | JsonValue::Array(_) => Ok(parsed.to_string()),
                    _ => Err("capability JSON string must be an object or array".to_string()),
                }
            } else {
                serde_json::to_string(trimmed).map_err(|e| e.to_string())
            }
        }
        other => {
            let json = lua_to_json(other).map_err(|e| e.to_string())?;
            Ok(json.to_string())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use mlua::Lua;

    fn lua() -> Lua {
        Lua::new()
    }

    #[test]
    fn intents_string_round_trips_and_rejects_garbage() {
        let lua = lua();
        let ok = lua
            .create_string(r#"[{"type":"http","url":"https://x"}]"#)
            .unwrap();
        let out = value_to_intents_json(Value::String(ok)).unwrap();
        let v: JsonValue = serde_json::from_str(&out).unwrap();
        assert!(v.is_array());

        let evil = lua
            .create_string(r#"[{"type":"x"}]{"injected":true}"#)
            .unwrap();
        assert!(value_to_intents_json(Value::String(evil)).is_err());

        let quotes = lua
            .create_string(r#"[{"msg":"say \"hi\"\n{not:syntax}"}]"#)
            .unwrap();
        let out = value_to_intents_json(Value::String(quotes)).unwrap();
        let v: JsonValue = serde_json::from_str(&out).unwrap();
        assert_eq!(v[0]["msg"], "say \"hi\"\n{not:syntax}");
    }

    #[test]
    fn intents_object_string_wrapped_as_array() {
        let lua = lua();
        let obj = lua.create_string(r#"{"type":"http"}"#).unwrap();
        let out = value_to_intents_json(Value::String(obj)).unwrap();
        let v: JsonValue = serde_json::from_str(&out).unwrap();
        assert!(v.is_array());
        assert_eq!(v[0]["type"], "http");
    }

    #[test]
    fn widget_json_must_be_object_and_round_trips() {
        let lua = lua();
        let w = lua
            .create_string(r#"{"type":"Text","props":{"text":"a\"b"}}"#)
            .unwrap();
        let out = value_to_widget_json(Value::String(w)).unwrap();
        let v: JsonValue = serde_json::from_str(&out).unwrap();
        assert_eq!(v["props"]["text"], "a\"b");

        let arr = lua.create_string(r#"["not","a","widget"]"#).unwrap();
        assert!(value_to_widget_json(Value::String(arr)).is_err());

        let bad = lua.create_string(r#"{"type":"Text""#).unwrap();
        assert!(value_to_widget_json(Value::String(bad)).is_err());
    }

    #[test]
    fn capability_json_encodes_plain_and_structured_strings() {
        let lua = lua();
        let plain = lua.create_string(r#"hello "world""#).unwrap();
        let out = value_to_capability_json(Value::String(plain)).unwrap();
        assert_eq!(out, r#""hello \"world\"""#);

        let obj = lua.create_string(r#"{"ok":true}"#).unwrap();
        let out = value_to_capability_json(Value::String(obj)).unwrap();
        assert_eq!(serde_json::from_str::<JsonValue>(&out).unwrap()["ok"], true);

        let garbage = lua.create_string(r#"{"ok":true}trailing"#).unwrap();
        assert!(value_to_capability_json(Value::String(garbage)).is_err());
    }

    #[test]
    fn lua_table_string_values_survive_lua_to_json() {
        let lua = lua();
        let t = lua.create_table().unwrap();
        t.set("x", r#"{"not":"parsed"}"#).unwrap();
        let json = lua_to_json(Value::Table(t)).unwrap();
        assert_eq!(json["x"], r#"{"not":"parsed"}"#);
    }
}
