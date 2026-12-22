//! Exercise each service through the installed JVide CLI contract.
fn service(name: &str) -> std::process::Command {
    let mut command = std::process::Command::new(env!("CARGO_BIN_EXE_jvide-daemon"));
    command.arg(name);
    command
}

#[path = "services/simplecc_protocol.rs"]
mod simplecc_protocol;
#[path = "services/simplefinder_eof.rs"]
mod simplefinder_eof;
#[path = "services/simplefinder_grep_file_cache.rs"]
mod simplefinder_grep_file_cache;
#[path = "services/simplegit_selected_line_preview.rs"]
mod simplegit_selected_line_preview;
#[path = "services/simpleline_backpressure.rs"]
mod simpleline_backpressure;
#[path = "services/simplemarkdown_backpressure.rs"]
mod simplemarkdown_backpressure;
#[path = "services/simplemarkdown_source_delta_wire.rs"]
mod simplemarkdown_source_delta_wire;
#[path = "services/simpletree_fsops.rs"]
mod simpletree_fsops;
#[path = "services/simpletree_git_cancel.rs"]
mod simpletree_git_cancel;
#[path = "services/simpletree_git_multi.rs"]
mod simpletree_git_multi;
#[path = "services/simpletree_observability.rs"]
mod simpletree_observability;
#[path = "services/simpletree_protocol.rs"]
mod simpletree_protocol;
#[path = "services/simpletree_v2.rs"]
mod simpletree_v2;
