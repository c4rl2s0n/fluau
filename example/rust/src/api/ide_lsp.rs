//! FRB façade for the in-process fluau IDE Luau LSP pump.

#[flutter_rust_bridge::frb(sync)]
pub fn ide_lsp_create() -> u64 {
    fluau_ide_lsp::create_session()
}

#[flutter_rust_bridge::frb(sync)]
pub fn ide_lsp_destroy(session_id: u64) {
    fluau_ide_lsp::destroy_session(session_id);
}

#[flutter_rust_bridge::frb(sync)]
pub fn ide_lsp_set_definition(
    session_id: u64,
    name: String,
    content: String,
) -> Result<(), String> {
    fluau_ide_lsp::set_definition(session_id, &name, &content)
}

/// One LSP JSON-RPC message in, response JSON out (may be empty for notifications).
#[flutter_rust_bridge::frb(sync)]
pub fn ide_lsp_handle(session_id: u64, message_json: String) -> Result<String, String> {
    fluau_ide_lsp::handle_message(session_id, &message_json)
}
