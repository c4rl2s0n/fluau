//! In-process Luau LSP message pump for fluau_ide.
//!
//! Embedded backend (no child process). Definition files are accepted the same
//! way luau-lsp CLI takes `--definitions`. Intelligence comes from vendored
//! **Luau.Analysis** (tag 0.709) via [`fluau_analysis_sys`].

use fluau_analysis_sys::AnalysisSession;
use lazy_static::lazy_static;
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
    analysis: Option<AnalysisSession>,
}

impl Session {
    fn new() -> Self {
        let analysis = AnalysisSession::new().ok();
        Self {
            definitions: HashMap::new(),
            documents: HashMap::new(),
            initialized: false,
            analysis,
        }
    }

    fn ensure_analysis(&mut self) -> Result<&mut AnalysisSession, String> {
        if self.analysis.is_none() {
            self.analysis = Some(AnalysisSession::new()?);
        }
        self.analysis
            .as_mut()
            .ok_or_else(|| "analysis session unavailable".into())
    }
}

/// Match Analysis ABI / Rust wrapper (2 MiB).
const MAX_SOURCE_BYTES: usize = 2 * 1024 * 1024;
/// JSON envelope overhead above a max-sized document.
const MAX_MESSAGE_BYTES: usize = MAX_SOURCE_BYTES + 64 * 1024;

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
    if content.len() > MAX_SOURCE_BYTES {
        return Err(format!(
            "definition too large: {} bytes (max {MAX_SOURCE_BYTES})",
            content.len()
        ));
    }
    let mut map = SESSIONS.lock().map_err(|e| e.to_string())?;
    let session = map
        .get_mut(&id)
        .ok_or_else(|| format!("unknown session {id}"))?;
    let analysis = session.ensure_analysis()?;
    analysis.load_definition(name, content)?;
    session
        .definitions
        .insert(name.to_string(), content.to_string());
    Ok(())
}

/// Handle one LSP JSON-RPC message; returns a JSON-RPC response (or empty for notifications).
pub fn handle_message(id: u64, message_json: &str) -> Result<String, String> {
    if message_json.len() > MAX_MESSAGE_BYTES {
        return Err(format!(
            "lsp message too large: {} bytes (max {MAX_MESSAGE_BYTES})",
            message_json.len()
        ));
    }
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
                    "serverInfo": { "name": "fluau-ide-lsp", "version": "0.2.0" }
                }),
                None,
            )
        }
        "initialized" | "exit" => return Ok(String::new()),
        "shutdown" => (JsonValue::Null, None),
        "textDocument/didOpen" => {
            apply_did_open(session, &params)?;
            let uri = params
                .pointer("/textDocument/uri")
                .and_then(|u| u.as_str())
                .unwrap_or("");
            let diags = analysis_diagnostics(session, uri);
            // Always return diagnostics side-channel so Dart `_notify` can absorb them
            // (notifications have no id — still include fluauDiagnostics).
            return Ok(json!({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": null,
                "fluauDiagnostics": { uri: diags }
            })
            .to_string());
        }
        "textDocument/didChange" => {
            apply_did_change(session, &params)?;
            let uri = params
                .pointer("/textDocument/uri")
                .and_then(|u| u.as_str())
                .unwrap_or("");
            let diags = analysis_diagnostics(session, uri);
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
                if let Some(a) = session.analysis.as_mut() {
                    let _ = a.remove_document(uri);
                }
            }
            (JsonValue::Null, None)
        }
        "textDocument/completion" => {
            let uri = params
                .pointer("/textDocument/uri")
                .and_then(|u| u.as_str())
                .unwrap_or("");
            let line = params
                .pointer("/position/line")
                .and_then(|n| n.as_u64())
                .unwrap_or(0) as u32;
            let character = params
                .pointer("/position/character")
                .and_then(|n| n.as_u64())
                .unwrap_or(0) as u32;
            let items = analysis_completion(session, uri, line, character);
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
                .unwrap_or(0) as u32;
            let character = params
                .pointer("/position/character")
                .and_then(|n| n.as_u64())
                .unwrap_or(0) as u32;
            let hover = analysis_hover(session, uri, line, character);
            (hover.unwrap_or(JsonValue::Null), None)
        }
        _ => {
            if req_id.is_none() {
                return Ok(String::new());
            }
            (JsonValue::Null, None)
        }
    };

    if req_id.is_none() && diagnostics_extra.is_none() {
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
    let _ = session.initialized;
    Ok(out.to_string())
}

fn apply_did_open(session: &mut Session, params: &JsonValue) -> Result<(), String> {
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
    if text.len() > MAX_SOURCE_BYTES {
        return Err(format!(
            "document too large: {} bytes (max {MAX_SOURCE_BYTES})",
            text.len()
        ));
    }
    let version = params
        .pointer("/textDocument/version")
        .and_then(|v| v.as_i64())
        .unwrap_or(1);
    if !uri.is_empty() {
        if let Ok(a) = session.ensure_analysis() {
            a.update_document(&uri, &text)?;
        }
    }
    session.documents.insert(uri, Doc { text, version });
    Ok(())
}

fn apply_did_change(session: &mut Session, params: &JsonValue) -> Result<(), String> {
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
        if text.len() > MAX_SOURCE_BYTES {
            return Err(format!(
                "document too large: {} bytes (max {MAX_SOURCE_BYTES})",
                text.len()
            ));
        }
        if !uri.is_empty() {
            if let Ok(a) = session.ensure_analysis() {
                a.update_document(uri, &text)?;
            }
        }
        session
            .documents
            .insert(uri.to_string(), Doc { text, version });
    }
    Ok(())
}

fn analysis_diagnostics(session: &mut Session, uri: &str) -> JsonValue {
    if uri.contains(".d.luau") {
        return json!([]);
    }
    let Some(doc) = session.documents.get(uri).map(|d| d.text.clone()) else {
        return json!([]);
    };
    let Ok(analysis) = session.ensure_analysis() else {
        return json!([]);
    };
    let _ = analysis.update_document(uri, &doc);
    match analysis.check(uri) {
        Ok(raw) => serde_json::from_str(&raw).unwrap_or_else(|_| json!([])),
        Err(e) => json!([{
            "message": e,
            "severity": "error",
            "range": {
                "start": { "line": 0, "character": 0 },
                "end": { "line": 0, "character": 1 }
            }
        }]),
    }
}

fn analysis_completion(session: &mut Session, uri: &str, line: u32, character: u32) -> JsonValue {
    let Ok(analysis) = session.ensure_analysis() else {
        return json!([]);
    };
    match analysis.autocomplete(uri, line, character) {
        Ok(raw) => {
            let parsed: JsonValue = serde_json::from_str(&raw).unwrap_or(json!([]));
            map_completion_items(parsed)
        }
        Err(_) => json!([]),
    }
}

fn map_completion_items(parsed: JsonValue) -> JsonValue {
    let Some(arr) = parsed.as_array() else {
        return json!([]);
    };
    let items: Vec<JsonValue> = arr
        .iter()
        .filter_map(|item| {
            let label = item.get("label")?.as_str()?;
            let detail = item.get("detail").and_then(|d| d.as_str());
            let insert = item
                .get("insertText")
                .and_then(|d| d.as_str())
                .unwrap_or(label);
            let kind_str = item.get("kind").and_then(|k| k.as_str()).unwrap_or("text");
            let kind = match kind_str {
                "keyword" => 14,
                "variable" | "binding" => 6,
                "property" => 5,
                "function" => 3,
                "class" | "type" => 7,
                "module" => 9,
                _ => 1,
            };
            Some(json!({
                "label": label,
                "kind": kind,
                "detail": detail,
                "insertText": insert,
            }))
        })
        .collect();
    JsonValue::Array(items)
}

fn analysis_hover(
    session: &mut Session,
    uri: &str,
    line: u32,
    character: u32,
) -> Option<JsonValue> {
    let analysis = session.ensure_analysis().ok()?;
    let raw = analysis.hover(uri, line, character).ok()?;
    let parsed: JsonValue = serde_json::from_str(&raw).ok()?;
    let contents = parsed.get("contents")?.as_str()?;
    if contents.is_empty() {
        return None;
    }
    Some(json!({ "contents": { "kind": "markdown", "value": format!("```luau\n{contents}\n```") } }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn analysis_diagnostics_unknown_then_defined() {
        let id = create_session();
        handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
        )
        .unwrap();

        let open = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":2,"method":"textDocument/didOpen","params":{"textDocument":{"uri":"fluau:///t/main.luau","languageId":"luau","version":1,"text":"local x = host.ping()\nreturn x\n"}}}"#,
        )
        .unwrap();
        assert!(
            open.contains("fluauDiagnostics"),
            "expected diagnostics side-channel: {open}"
        );
        assert!(
            open.contains("host") || open.contains("Unknown") || open.contains("TypeError"),
            "expected unknown-global style diagnostic: {open}"
        );

        set_definition(id, "host", "declare host: { ping: () -> string }\n").unwrap();
        let change = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":3,"method":"textDocument/didChange","params":{"textDocument":{"uri":"fluau:///t/main.luau","version":2},"contentChanges":[{"text":"local x = host.ping()\nreturn x\n"}]}}"#,
        )
        .unwrap();
        // After defs + recheck, diagnostics array for uri should be empty.
        let v: JsonValue = serde_json::from_str(&change).unwrap();
        let diags = v
            .get("fluauDiagnostics")
            .and_then(|m| m.get("fluau:///t/main.luau"))
            .cloned()
            .unwrap_or(json!([]));
        assert_eq!(diags, json!([]), "expected clean diagnostics: {change}");

        destroy_session(id);
    }

    #[test]
    fn completion_and_hover_from_analysis() {
        let id = create_session();
        set_definition(id, "host", "declare host: { ping: () -> string }\n").unwrap();
        handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
        )
        .unwrap();
        handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":2,"method":"textDocument/didOpen","params":{"textDocument":{"uri":"fluau:///t/main.luau","languageId":"luau","version":1,"text":"local x = host.\nreturn x\n"}}}"#,
        )
        .unwrap();

        let comp = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":3,"method":"textDocument/completion","params":{"textDocument":{"uri":"fluau:///t/main.luau"},"position":{"line":0,"character":15}}}"#,
        )
        .unwrap();
        assert!(
            comp.contains("ping"),
            "expected host.ping completion: {comp}"
        );

        let hover = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":4,"method":"textDocument/hover","params":{"textDocument":{"uri":"fluau:///t/main.luau"},"position":{"line":0,"character":11}}}"#,
        )
        .unwrap();
        assert!(
            hover.contains("contents"),
            "expected hover contents: {hover}"
        );

        destroy_session(id);
    }

    #[test]
    fn malformed_json_returns_err() {
        let id = create_session();
        let err = handle_message(id, "{not-json").unwrap_err();
        assert!(err.contains("invalid json"), "got {err}");
        destroy_session(id);
    }

    #[test]
    fn oversized_message_and_definition_rejected() {
        let id = create_session();
        let big = "a".repeat(MAX_SOURCE_BYTES + 1);
        let err = set_definition(id, "host", &big).unwrap_err();
        assert!(err.contains("too large"), "got {err}");

        let msg = format!(
            r#"{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":"u","text":"{big}"}}}}}}"#
        );
        // Message itself may exceed MAX_MESSAGE_BYTES or document cap.
        let err2 = handle_message(id, &msg).unwrap_err();
        assert!(
            err2.contains("too large"),
            "expected size reject, got {err2}"
        );
        destroy_session(id);
    }

    #[test]
    fn missing_params_and_extreme_position_do_not_panic() {
        let id = create_session();
        handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#,
        )
        .unwrap();
        // didOpen with empty/missing params should not panic.
        let open = handle_message(
            id,
            r#"{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{}}"#,
        )
        .unwrap();
        assert!(open.contains("fluauDiagnostics") || open.is_empty() || open.contains("result"));

        let comp = handle_message(
            id,
            r#"{"jsonrpc":"2.0","id":2,"method":"textDocument/completion","params":{"textDocument":{"uri":"fluau:///missing.luau"},"position":{"line":4294967295,"character":4294967295}}}"#,
        )
        .unwrap();
        assert!(comp.contains("items"), "expected completion result: {comp}");
        destroy_session(id);
    }
}
