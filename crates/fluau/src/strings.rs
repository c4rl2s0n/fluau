//! Plugin `strings` global: ARB-backed messages injected before sandbox.
//!
//! Patterns use ICU MessageFormat syntax (same as Dart `intl` MessageFormat).
//! Runtime formatting runs in-process here so Lua `render()` stays synchronous
//! inside an FRB call (no Dart re-entrancy).

use mlua::{Lua, Value};
use serde_json::Value as JsonValue;
use std::collections::HashMap;

/// Soft cap matching Dart `kFluauArbMaxChars` (approx).
const MAX_BUNDLE_CHARS: usize = 512 * 1024;

#[derive(Clone, Debug, Default)]
pub struct PluginStringBundle {
    pub default_locale: String,
    pub supported: Vec<String>,
    /// locale → raw ARB object
    pub catalogs: HashMap<String, JsonValue>,
}

impl PluginStringBundle {
    pub fn from_json(raw: &str) -> Result<Self, String> {
        if raw.len() > MAX_BUNDLE_CHARS * 4 {
            return Err("plugin strings bundle exceeds size limit".into());
        }
        let v: JsonValue =
            serde_json::from_str(raw).map_err(|e| format!("strings bundle JSON: {e}"))?;
        let obj = v
            .as_object()
            .ok_or_else(|| "strings bundle must be an object".to_string())?;
        let default_locale = obj
            .get("default")
            .and_then(|x| x.as_str())
            .unwrap_or("en")
            .to_string();
        let supported = obj
            .get("supported")
            .and_then(|x| x.as_array())
            .map(|a| {
                a.iter()
                    .filter_map(|x| x.as_str().map(|s| s.to_string()))
                    .collect()
            })
            .unwrap_or_default();
        let mut catalogs = HashMap::new();
        if let Some(c) = obj.get("catalogs").and_then(|x| x.as_object()) {
            for (k, v) in c {
                catalogs.insert(k.clone(), v.clone());
            }
        }
        Ok(Self {
            default_locale,
            supported,
            catalogs,
        })
    }

    pub fn resolve_locale(&self, preferred: Option<&str>) -> Option<String> {
        if self.catalogs.is_empty() {
            return None;
        }
        if let Some(p) = preferred {
            if self.catalogs.contains_key(p) {
                return Some(p.to_string());
            }
            let lang = p.split(['_', '-']).next().unwrap_or(p);
            if self.catalogs.contains_key(lang) {
                return Some(lang.to_string());
            }
            for key in self.catalogs.keys() {
                if key.starts_with(lang) {
                    return Some(key.clone());
                }
            }
        }
        if self.catalogs.contains_key(&self.default_locale) {
            return Some(self.default_locale.clone());
        }
        self.catalogs.keys().next().cloned()
    }
}

/// Inject global `strings` for the resolved locale. No-op when bundle empty/missing.
pub fn inject_strings(
    lua: &Lua,
    bundle: Option<&PluginStringBundle>,
    preferred_locale: Option<&str>,
) -> mlua::Result<()> {
    let Some(bundle) = bundle else {
        return Ok(());
    };
    let Some(locale) = bundle.resolve_locale(preferred_locale) else {
        return Ok(());
    };
    let Some(arb) = bundle.catalogs.get(&locale) else {
        return Ok(());
    };
    let Some(map) = arb.as_object() else {
        return Ok(());
    };

    let table = lua.create_table()?;
    for (key, value) in map {
        if key.starts_with('@') {
            continue;
        }
        let Some(pattern) = value.as_str() else {
            continue;
        };
        let parameterized = is_parameterized(map, key, pattern);
        if parameterized {
            let pattern = pattern.to_string();
            let locale = locale.clone();
            let f = lua.create_function(move |_lua, args: Value| {
                let named = lua_args_to_map(args)?;
                let out = format_message(&pattern, &locale, &named)
                    .map_err(mlua::Error::runtime)?;
                Ok(out)
            })?;
            table.set(key.as_str(), f)?;
        } else {
            table.set(key.as_str(), pattern)?;
        }
    }
    lua.globals().set("strings", table)?;
    Ok(())
}

fn is_parameterized(
    arb: &serde_json::Map<String, JsonValue>,
    key: &str,
    pattern: &str,
) -> bool {
    let meta_key = format!("@{key}");
    if let Some(meta) = arb.get(&meta_key).and_then(|v| v.as_object()) {
        if let Some(ph) = meta.get("placeholders").and_then(|v| v.as_object()) {
            if !ph.is_empty() {
                return true;
            }
        }
    }
    pattern.contains('{')
        && pattern.chars().any(|c| c == '{' )
        && looks_like_placeholder(pattern)
}

fn looks_like_placeholder(pattern: &str) -> bool {
    let bytes = pattern.as_bytes();
    let mut i = 0;
    while i + 1 < bytes.len() {
        if bytes[i] == b'{' {
            let next = bytes[i + 1];
            if next == b'#' || (next as char).is_ascii_alphabetic() || next == b'_' {
                return true;
            }
        }
        i += 1;
    }
    false
}

fn lua_args_to_map(args: Value) -> mlua::Result<HashMap<String, JsonValue>> {
    let mut out = HashMap::new();
    match args {
        Value::Nil => {}
        Value::Table(t) => {
            for pair in t.pairs::<Value, Value>() {
                let (k, v) = pair?;
                let key = match k {
                    Value::String(s) => s.to_str()?.to_string(),
                    Value::Integer(i) => i.to_string(),
                    Value::Number(n) => n.to_string(),
                    _ => continue,
                };
                out.insert(key, lua_to_json(v)?);
            }
        }
        other => {
            return Err(mlua::Error::runtime(format!(
                "strings.* args must be a table, got {other:?}"
            )));
        }
    }
    Ok(out)
}

fn lua_to_json(v: Value) -> mlua::Result<JsonValue> {
    Ok(match v {
        Value::Nil => JsonValue::Null,
        Value::Boolean(b) => JsonValue::Bool(b),
        Value::Integer(i) => JsonValue::Number(i.into()),
        Value::Number(n) => serde_json::Number::from_f64(n)
            .map(JsonValue::Number)
            .unwrap_or(JsonValue::Null),
        Value::String(s) => JsonValue::String(s.to_str()?.to_string()),
        Value::Table(_) => JsonValue::String(format!("{v:?}")),
        _ => JsonValue::String(format!("{v:?}")),
    })
}

/// Minimal ICU MessageFormat (named args, plural, select) compatible with Dart intl.
pub fn format_message(
    pattern: &str,
    locale: &str,
    args: &HashMap<String, JsonValue>,
) -> Result<String, String> {
    format_pattern(pattern, locale, args, None)
}

fn format_pattern(
    pattern: &str,
    locale: &str,
    args: &HashMap<String, JsonValue>,
    pound_value: Option<f64>,
) -> Result<String, String> {
    let mut out = String::new();
    let chars: Vec<char> = pattern.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '\'' {
            // Apostrophe escaping (ICU): '' → '; 'X' quotes X when X needs quoting
            if i + 1 < chars.len() && chars[i + 1] == '\'' {
                out.push('\'');
                i += 2;
                continue;
            }
            if i + 1 < chars.len() && is_syntax(chars[i + 1]) {
                i += 1;
                while i < chars.len() && chars[i] != '\'' {
                    out.push(chars[i]);
                    i += 1;
                }
                if i < chars.len() {
                    i += 1; // closing '
                }
                continue;
            }
            out.push('\'');
            i += 1;
            continue;
        }
        if c == '#' {
            if let Some(v) = pound_value {
                out.push_str(&format_number(v));
            } else {
                out.push('#');
            }
            i += 1;
            continue;
        }
        if c == '{' {
            let (arg_name, body, next) = parse_braces(&chars, i)?;
            i = next;
            if body.is_empty() {
                // {name}
                out.push_str(&value_to_string(args.get(&arg_name)));
            } else if let Some(rest) = body.strip_prefix("plural") {
                let style = rest.trim_start_matches(',').trim();
                let n = args
                    .get(&arg_name)
                    .and_then(json_to_f64)
                    .unwrap_or(0.0);
                let (offset, clauses) = parse_plural_style(style)?;
                let selected = select_plural(locale, n - offset, &clauses);
                let sub = format_pattern(&selected, locale, args, Some(n - offset))?;
                out.push_str(&sub);
            } else if let Some(rest) = body.strip_prefix("select") {
                let style = rest.trim_start_matches(',').trim();
                let key = value_to_string(args.get(&arg_name));
                let clauses = parse_select_style(style)?;
                let selected = clauses
                    .get(key.as_str())
                    .or_else(|| clauses.get("other"))
                    .cloned()
                    .unwrap_or_default();
                let sub = format_pattern(&selected, locale, args, pound_value)?;
                out.push_str(&sub);
            } else {
                // {name, number, ...} / unknown → stringify arg
                out.push_str(&value_to_string(args.get(&arg_name)));
            }
            continue;
        }
        out.push(c);
        i += 1;
    }
    Ok(out)
}

fn is_syntax(c: char) -> bool {
    matches!(c, '{' | '}' | '#')
}

fn parse_braces(chars: &[char], start: usize) -> Result<(String, String, usize), String> {
    // start points at '{'
    let mut i = start + 1;
    let mut depth = 1;
    let mut name = String::new();
    let mut body = String::new();
    let mut in_name = true;
    while i < chars.len() {
        let c = chars[i];
        if c == '{' {
            depth += 1;
            if in_name {
                in_name = false;
            }
            body.push(c);
            i += 1;
            continue;
        }
        if c == '}' {
            depth -= 1;
            if depth == 0 {
                return Ok((name.trim().to_string(), body.trim().to_string(), i + 1));
            }
            body.push(c);
            i += 1;
            continue;
        }
        if in_name {
            if c == ',' {
                in_name = false;
                i += 1;
                // skip spaces after comma into body
                while i < chars.len() && chars[i].is_whitespace() {
                    i += 1;
                }
                continue;
            }
            name.push(c);
        } else {
            body.push(c);
        }
        i += 1;
    }
    Err("unclosed '{' in message pattern".into())
}

fn parse_plural_style(style: &str) -> Result<(f64, HashMap<String, String>), String> {
    let mut offset = 0.0;
    let mut s = style.trim();
    if let Some(rest) = s.strip_prefix("offset:") {
        let rest = rest.trim_start();
        let mut end = 0;
        let bytes = rest.as_bytes();
        if bytes.first() == Some(&b'-') {
            end = 1;
        }
        while end < bytes.len() && (bytes[end].is_ascii_digit() || bytes[end] == b'.') {
            end += 1;
        }
        offset = rest[..end].parse().unwrap_or(0.0);
        s = rest[end..].trim();
    }
    let clauses = parse_selector_clauses(s)?;
    Ok((offset, clauses))
}

fn parse_select_style(style: &str) -> Result<HashMap<String, String>, String> {
    parse_selector_clauses(style.trim())
}

fn parse_selector_clauses(style: &str) -> Result<HashMap<String, String>, String> {
    let chars: Vec<char> = style.chars().collect();
    let mut i = 0;
    let mut out = HashMap::new();
    while i < chars.len() {
        while i < chars.len() && chars[i].is_whitespace() {
            i += 1;
        }
        if i >= chars.len() {
            break;
        }
        let mut sel = String::new();
        while i < chars.len() && !chars[i].is_whitespace() && chars[i] != '{' {
            sel.push(chars[i]);
            i += 1;
        }
        while i < chars.len() && chars[i].is_whitespace() {
            i += 1;
        }
        if i >= chars.len() || chars[i] != '{' {
            return Err(format!("expected '{{' after plural/select selector '{sel}'"));
        }
        let mut depth = 0;
        let mut body = String::new();
        while i < chars.len() {
            let c = chars[i];
            if c == '{' {
                depth += 1;
                if depth > 1 {
                    body.push(c);
                }
                i += 1;
                continue;
            }
            if c == '}' {
                depth -= 1;
                if depth == 0 {
                    i += 1;
                    break;
                }
                body.push(c);
                i += 1;
                continue;
            }
            body.push(c);
            i += 1;
        }
        out.insert(sel, body);
    }
    Ok(out)
}

fn select_plural(locale: &str, n: f64, clauses: &HashMap<String, String>) -> String {
    let exact = format!("={}", if n.fract() == 0.0 { n as i64 } else { n as i64 });
    // try =N first (integer)
    let exact_key = format!("={}", n as i64);
    if let Some(v) = clauses.get(&exact_key).or_else(|| clauses.get(&exact)) {
        return v.clone();
    }
    let category = plural_category(locale, n);
    clauses
        .get(category)
        .or_else(|| clauses.get("other"))
        .cloned()
        .unwrap_or_default()
}

fn plural_category(locale: &str, n: f64) -> &'static str {
    let lang = locale.split(['_', '-']).next().unwrap_or(locale);
    // English-like one/other; enough for v1 demos. Full CLDR can come later.
    match lang {
        "en" | "de" | "nl" | "sv" | "no" | "da" | "fi" | "it" | "es" | "pt" => {
            if n == 1.0 {
                "one"
            } else {
                "other"
            }
        }
        "fr" | "pt_BR" => {
            if n == 0.0 || n == 1.0 {
                "one"
            } else {
                "other"
            }
        }
        _ => {
            if n == 1.0 {
                "one"
            } else {
                "other"
            }
        }
    }
}

fn json_to_f64(v: &JsonValue) -> Option<f64> {
    match v {
        JsonValue::Number(n) => n.as_f64(),
        JsonValue::String(s) => s.parse().ok(),
        JsonValue::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        _ => None,
    }
}

fn value_to_string(v: Option<&JsonValue>) -> String {
    match v {
        None | Some(JsonValue::Null) => String::new(),
        Some(JsonValue::String(s)) => s.clone(),
        Some(JsonValue::Bool(b)) => b.to_string(),
        Some(JsonValue::Number(n)) => n.to_string(),
        Some(other) => other.to_string(),
    }
}

fn format_number(v: f64) -> String {
    if v.fract() == 0.0 {
        (v as i64).to_string()
    } else {
        v.to_string()
    }
}

/// Inject from a prebuilt locale payload: `{locale, messages: {id: {t,v}}}`.
#[allow(dead_code)]
pub fn inject_from_payload(lua: &Lua, payload: &JsonValue) -> mlua::Result<()> {
    let Some(obj) = payload.as_object() else {
        return Ok(());
    };
    let locale = obj
        .get("locale")
        .and_then(|v| v.as_str())
        .unwrap_or("en")
        .to_string();
    let Some(messages) = obj.get("messages").and_then(|v| v.as_object()) else {
        return Ok(());
    };
    let table = lua.create_table()?;
    for (key, spec) in messages {
        let Some(spec_obj) = spec.as_object() else {
            continue;
        };
        let t = spec_obj.get("t").and_then(|v| v.as_str()).unwrap_or("s");
        let v = spec_obj
            .get("v")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if t == "p" {
            let pattern = v;
            let locale = locale.clone();
            let f = lua.create_function(move |_lua, args: Value| {
                let named = lua_args_to_map(args)?;
                let out = format_message(&pattern, &locale, &named)
                    .map_err(mlua::Error::runtime)?;
                Ok(out)
            })?;
            table.set(key.as_str(), f)?;
        } else {
            table.set(key.as_str(), v)?;
        }
    }
    lua.globals().set("strings", table)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn simple_placeholder() {
        let mut args = HashMap::new();
        args.insert("name".into(), JsonValue::String("Ada".into()));
        assert_eq!(
            format_message("Hello, {name}!", "en", &args).unwrap(),
            "Hello, Ada!"
        );
    }

    #[test]
    fn plural_one_other() {
        let mut args = HashMap::new();
        args.insert("count".into(), JsonValue::from(1));
        let p = "{count, plural, one {# item} other {# items}}";
        assert_eq!(format_message(p, "en", &args).unwrap(), "1 item");
        args.insert("count".into(), JsonValue::from(3));
        assert_eq!(format_message(p, "en", &args).unwrap(), "3 items");
    }
}
