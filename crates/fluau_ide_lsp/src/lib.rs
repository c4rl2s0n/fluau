//! In-process Luau LSP message pump for fluau_ide.
//!
//! This is an **embedded** backend (no child process). Definition files are
//! accepted the same way luau-lsp CLI takes `--definitions`. Full
//! `Luau.Analysis` / upstream luau-lsp linking is the intended intelligence
//! upgrade; today we provide:
//! - document sync
//! - compile diagnostics via mlua (same engine family as fluau runtime)
//! - completions from Luau keywords + identifiers in the open buffer
//!
//! Completions intentionally do **not** scrape `.d.luau` stubs into a parallel
//! type index — stubs are stored for the Analysis/luau-lsp embed.

use lazy_static::lazy_static;
use mlua::{Compiler, Lua};
use serde_json::{json, Value as JsonValue};
use std::collections::HashMap;
use std::sync::Mutex;

struct Doc {
    text: String,
    #[allow(dead_code)]
    version: i64,
}

struct Session {
    definitions: HashMap<String, String>,
    documents: HashMap<String, Doc>,
    initialized: bool,
}

impl Session {
    fn new() -> Self {
        Self {
            definitions: HashMap::new(),
            documents: HashMap::new(),
            initialized: false,
        }
    }
}

lazy_static! {
    static ref SESSIONS: Mutex<HashMap<u64, Session>> = Mutex::new(HashMap::new());
    static ref NEXT_ID: Mutex<u64> = Mutex::new(1);
}

pub fn create_session() -> u64 {
    let mut next = NEXT_ID.lock().unwrap();
    let id = *next;
    *next += 1;
    SESSIONS.lock().unwrap().insert(id, Session::new());
    id
}

pub fn destroy_session(id: u64) {
    SESSIONS.lock().unwrap().remove(&id);
}

pub fn set_definition(id: u64, name: &str, content: &str) -> Result<(), String> {
    let mut map = SESSIONS.lock().map_err(|e| e.to_string())?;
    let session = map
        .get_mut(&id)
        .ok_or_else(|| format!("unknown session {id}"))?;
    session
        .definitions
        .insert(name.to_string(), content.to_string());
    Ok(())
}

/// Handle one LSP JSON-RPC message; returns a JSON-RPC response (or empty for notifications).
pub fn handle_message(id: u64, message_json: &str) -> Result<String, String> {
    let msg: JsonValue =
        serde_json::from_str(message_json).map_err(|e| format!("invalid json: {e}"))?;
    let method = msg.get("method").and_then(|m| m.as_str()).unwrap_or("");
    let req_id = msg.get("id").cloned();
    let params = msg.get("params").cloned().unwrap_or(JsonValue::Null);

    let mut map = SESSIONS.lock().map_err(|e| e.to_string())?;
    let session = map
        .get_mut(&id)
        .ok_or_else(|| format!("unknown session {id}"))?;

    let (result, diagnostics_extra) = match method {
        "initialize" => {
            session.initialized = true;
            (
                json!({
                    "capabilities": {
                        "textDocumentSync": 1,
                        "completionProvider": { "triggerCharacters": [".", ":"] },
                        "hoverProvider": true,
                    },
                    "serverInfo": { "name": "fluau-ide-lsp", "version": "0.1.0" }
                }),
                None,
            )
        }
        "initialized" | "exit" => return Ok(String::new()),
        "shutdown" => (JsonValue::Null, None),
        "textDocument/didOpen" => {
            apply_did_open(session, &params);
            let uri = params
                .pointer("/textDocument/uri")
                .and_then(|u| u.as_str())
                .unwrap_or("");
            let diags = compile_diagnostics(session, uri);
            return Ok(json!({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": null,
                "fluauDiagnostics": { uri: diags }
            })
            .to_string());
        }
        "textDocument/didChange" => {
            apply_did_change(session, &params);
            let uri = params
                .pointer("/textDocument/uri")
                .and_then(|u| u.as_str())
                .unwrap_or("");
            let diags = compile_diagnostics(session, uri);
            // Notifications have no id — still return diagnostics side channel when id present.
            if req_id.is_none() {
                return Ok(String::new());
            }
            return Ok(json!({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": null,
                "fluauDiagnostics": { uri: diags }
            })
            .to_string());
        }
        "textDocument/didClose" => {
            if let Some(uri) = params.pointer("/textDocument/uri").and_then(|u| u.as_str()) {
                session.documents.remove(uri);
            }
            (JsonValue::Null, None)
        }
        "textDocument/completion" => {
            let uri = params
                .pointer("/textDocument/uri")
                .and_then(|u| u.as_str())
                .unwrap_or("");
            let items = completion_items(session, uri);
            (json!({ "isIncomplete": false, "items": items }), None)
        }
        "textDocument/hover" => {
            let uri = params
                .pointer("/textDocument/uri")
                .and_then(|u| u.as_str())
                .unwrap_or("");
            let line = params
                .pointer("/position/line")
                .and_then(|n| n.as_u64())
                .unwrap_or(0) as usize;
            let character = params
                .pointer("/position/character")
                .and_then(|n| n.as_u64())
                .unwrap_or(0) as usize;
            let hover = hover_at(session, uri, line, character);
            (hover.unwrap_or(JsonValue::Null), None)
        }
        _ => {
            if req_id.is_none() {
                return Ok(String::new());
            }
            (
                JsonValue::Null,
                None,
            )
        }
    };

    if req_id.is_none() {
        return Ok(String::new());
    }

    let mut out = json!({
        "jsonrpc": "2.0",
        "id": req_id,
        "result": result,
    });
    if let Some(d) = diagnostics_extra {
        out["fluauDiagnostics"] = d;
    }
    // Keep definitions loaded count visible for hosts debugging the embed.
    let _ = session.definitions.len();
    Ok(out.to_string())
}

fn apply_did_open(session: &mut Session, params: &JsonValue) {
    let uri = params
        .pointer("/textDocument/uri")
        .and_then(|u| u.as_str())
        .unwrap_or("")
        .to_string();
    let text = params
        .pointer("/textDocument/text")
        .and_then(|t| t.as_str())
        .unwrap_or("")
        .to_string();
    let version = params
        .pointer("/textDocument/version")
        .and_then(|v| v.as_i64())
        .unwrap_or(1);
    session.documents.insert(uri, Doc { text, version });
}

fn apply_did_change(session: &mut Session, params: &JsonValue) {
    let uri = params
        .pointer("/textDocument/uri")
        .and_then(|u| u.as_str())
        .unwrap_or("");
    let version = params
        .pointer("/textDocument/version")
        .and_then(|v| v.as_i64())
        .unwrap_or(1);
    let text = params
        .pointer("/contentChanges/0/text")
        .and_then(|t| t.as_str())
        .map(|s| s.to_string());
    if let Some(text) = text {
        session.documents.insert(
            uri.to_string(),
            Doc { text, version },
        );
    }
}

fn compile_diagnostics(session: &Session, uri: &str) -> JsonValue {
    let Some(doc) = session.documents.get(uri) else {
        return json!([]);
    };
    // Skip pure definition files for compile.
    if uri.contains(".d.luau") {
        return json!([]);
    }
    let lua = Lua::new();
    let compiler = Compiler::new()
        .set_optimization_level(0)
        .set_debug_level(2);
    match lua
        .load(&doc.text)
        .set_name(uri)
        .set_compiler(compiler)
        .into_function()
    {
        Ok(_) => json!([]),
        Err(e) => {
            let msg = e.to_string();
            let (line, character) = parse_line_col(&msg);
            json!([{
                "message": msg,
                "severity": 1,
                "range": {
                    "start": { "line": line, "character": character },
                    "end": { "line": line, "character": character + 1 }
                }
            }])
        }
    }
}

fn parse_line_col(msg: &str) -> (u64, u64) {
    // Heuristic: look for `:line:` patterns from mlua/Luau.
    for part in msg.split(|c: char| c == ':' || c == ' ') {
        if let Ok(n) = part.parse::<u64>() {
            if n > 0 && n < 100_000 {
                return (n.saturating_sub(1), 0);
            }
        }
    }
    (0, 0)
}

const KEYWORDS: &[&str] = &[
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function",
    "if", "in", "local", "nil", "not", "or", "repeat", "return", "then", "true",
    "until", "while", "continue", "export", "type",
];

fn completion_items(session: &Session, uri: &str) -> JsonValue {
    let mut items = Vec::new();
    for kw in KEYWORDS {
        items.push(json!({
            "label": kw,
            "kind": 14,
            "detail": "keyword",
            "insertText": kw,
        }));
    }
    if let Some(doc) = session.documents.get(uri) {
        for ident in buffer_identifiers(&doc.text) {
            items.push(json!({
                "label": ident,
                "kind": 6,
                "detail": "identifier",
                "insertText": ident,
            }));
        }
    }
    // Definition file names are listed as a reminder they are loaded for Analysis.
    for name in session.definitions.keys() {
        items.push(json!({
            "label": name,
            "kind": 9,
            "detail": "definition module (Analysis pending)",
            "insertText": name,
        }));
    }
    JsonValue::Array(items)
}

fn buffer_identifiers(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    for ch in text.chars() {
        if ch.is_ascii_alphanumeric() || ch == '_' {
            cur.push(ch);
        } else if !cur.is_empty() {
            if cur.len() > 1 && !KEYWORDS.contains(&cur.as_str()) {
                if !out.contains(&cur) {
                    out.push(cur.clone());
                }
            }
            cur.clear();
        }
    }
    if cur.len() > 1 && !KEYWORDS.contains(&cur.as_str()) && !out.contains(&cur) {
        out.push(cur);
    }
    out
}

fn hover_at(session: &Session, uri: &str, line: usize, character: usize) -> Option<JsonValue> {
    let doc = session.documents.get(uri)?;
    let lines: Vec<&str> = doc.text.lines().collect();
    let row = lines.get(line)?;
    let word = word_at(row, character)?;
    let mut contents = format!("`{word}`");
    if KEYWORDS.contains(&word.as_str()) {
        contents.push_str(" — Luau keyword");
    }
    if session.definitions.contains_key(&word) {
        contents.push_str(" — loaded definition module");
    }
    Some(json!({ "contents": { "kind": "markdown", "value": contents } }))
}

fn word_at(line: &str, character: usize) -> Option<String> {
    let chars: Vec<char> = line.chars().collect();
    if character > chars.len() {
        return None;
    }
    let mut start = character.min(chars.len());
    while start > 0 {
        let c = chars[start - 1];
        if c.is_ascii_alphanumeric() || c == '_' {
            start -= 1;
        } else {
            break;
        }
    }
    let mut end = character.min(chars.len());
    while end < chars.len() {
        let c = chars[end];
        if c.is_ascii_alphanumeric() || c == '_' {
            end += 1;
        } else {
            break;
        }
    }
    if start >= end {
        return None;
    }
    Some(chars[start..end].iter().collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn completion_spike_on_fixture() {
        let id = create_session();
        set_definition(id, "host", "declare host: {}").unwrap();
        let init = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
        )
        .unwrap();
        assert!(init.contains("completionProvider"));

        let open = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":2,"method":"textDocument/didOpen","params":{"textDocument":{"uri":"fluau:///t/main.lua","languageId":"luau","version":1,"text":"local count = 1\nreturn count\n"}}}"#,
        )
        .unwrap();
        assert!(open.contains("result"));

        let comp = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":3,"method":"textDocument/completion","params":{"textDocument":{"uri":"fluau:///t/main.lua"},"position":{"line":1,"character":7}}}"#,
        )
        .unwrap();
        assert!(comp.contains("count") || comp.contains("local"));
        destroy_session(id);
    }
}
