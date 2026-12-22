mod hub;

use std::process::ExitCode;

const USAGE: &str = "\
Usage: jvide-daemon serve
       jvide-daemon <service> [arguments...]

serve                 multiplex Vim sessions on stdin/stdout
Interactive services  simplecc, simplefinder, simplegit, simpleline,
                      simplemarkdown, simpleminimap, simpleplug, simpletree,
                      simpletreesitter
Other commands        simpleclipboard, simpleclipboard-client, simpleremote

Use <service> --help for service-specific options.";

fn main() -> ExitCode {
    match std::env::args().nth(1).as_deref() {
        Some("--version" | "-V") => println!("jvide-daemon {}", env!("CARGO_PKG_VERSION")),
        Some("--help" | "-h") => println!("{USAGE}"),
        Some("serve") | None if std::env::args_os().len() <= 2 => {
            if let Err(error) = hub::run() {
                eprintln!("jvide-daemon: {error}");
                return ExitCode::FAILURE;
            }
        }
        Some("simplecc") => return simplecc::cli(),
        Some("simplefinder") => return simplefinder::cli(),
        Some("simplegit") => return simplegit::cli(),
        Some("simpleline") => return simpleline::cli(),
        Some("simplemarkdown") => return simplemarkdown::cli(),
        Some("simpleminimap") => return simpleminimap::cli(),
        Some("simpleplug") => return simpleplug::cli(),
        Some("simpletree") => return simpletree::cli(),
        Some("simpletreesitter") => return simpletreesitter::cli(),
        Some("simpleremote") => return simpleremote::cli(),
        Some("simpleclipboard") => return simpleclipboard::cli(),
        Some("simpleclipboard-client") => return simpleclipboard::client_cli(),
        _ => {
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    }
    ExitCode::SUCCESS
}
