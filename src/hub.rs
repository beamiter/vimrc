//! One editor, one process. Each logical session owns a pair of bounded
//! streams. Backends keep their original protocols (including minimap TSV).
//! Only the first two tabs on a line belong to the envelope.
//!
//! ```text
//!   + <TAB> id <TAB> service             open (some services greet first)
//!   service <TAB> id <TAB> payload      request or reply
//!   - <TAB> id <TAB> service             input EOF or final output EOF
//! ```
//!
//! A restart gets a fresh id, so draining replies never enter a new session.

use std::{
    collections::HashMap,
    io,
    pin::Pin,
    sync::Arc,
    task::{Context, Poll, ready},
    time::Duration,
};
use tokio::{
    io::{
        self as aio, AsyncBufReadExt, AsyncRead, AsyncWriteExt, BufReader, BufWriter, DuplexStream,
        ReadBuf,
    },
    sync::{Mutex, OwnedSemaphorePermit, Semaphore, mpsc, oneshot},
    task::JoinSet,
    time::timeout,
};
use tokio_util::io::SyncIoBridge;

// Tree-sitter accepts up to 32 MiB of source, possibly JSON-escaped as \uXXXX.
const MAX_FRAME: usize = 6 * 32 * 1024 * 1024 + 4096;
const PIPE_BYTES: usize = 64 * 1024;
const DRAIN: Duration = Duration::from_secs(3);
const SERVICES: &[&str] = &[
    "simplecc",
    "simplefinder",
    "simplegit",
    "simpleline",
    "simplemarkdown",
    "simpleminimap",
    "simpleplug",
    "simpletree",
    "simpletreesitter",
];

type Output = Arc<Mutex<BufWriter<aio::Stdout>>>;

pub fn run() -> io::Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()?;
    // Vim signals the process group on exit. Unwind service futures so
    // process guards can also stop children in separate process groups.
    let result = runtime.block_on(async {
        #[cfg(unix)]
        {
            use tokio::signal::unix::{SignalKind, signal};
            let mut term = signal(SignalKind::terminate())?;
            tokio::select! {
                result = dispatch() => result,
                _ = term.recv() => Ok(()),
            }
        }
        #[cfg(not(unix))]
        dispatch().await
    });
    // A hung language server or blocking filesystem call cannot hold up Vim exit.
    runtime.shutdown_timeout(Duration::from_millis(500));
    result
}

async fn service(name: &str, input: Inbox, output: DuplexStream) -> io::Result<()> {
    match name {
        "simplecc" => simplecc::serve(input, output).await,
        "simplefinder" => simplefinder::serve(input, output).await,
        "simplegit" => simplegit::serve(input, output).await,
        "simpleline" => simpleline::serve(input, output).await,
        "simplemarkdown" => simplemarkdown::serve(input, output).await,
        "simpleplug" => simpleplug::serve(input, output).await,
        "simpletree" => simpletree::serve(input, output).await,
        "simpleminimap" | "simpletreesitter" => {
            let minimap = name == "simpleminimap";
            tokio::task::spawn_blocking(move || {
                let input = SyncIoBridge::new(input);
                let output = SyncIoBridge::new(output);
                if minimap {
                    simpleminimap::serve(input, output)
                } else {
                    simpletreesitter::serve(input, output)
                }
            })
            .await
            .map_err(io::Error::other)?
        }
        _ => unreachable!("only registered services may start"),
    }
}

async fn closed(out: &Output, name: &str, id: u64) -> io::Result<()> {
    let mut writer = out.lock().await;
    writer
        .write_all(format!("-\t{id}\t{name}\n").as_bytes())
        .await?;
    writer.flush().await
}

// Removing a session closes its input and starts the cleanup deadline.
// Replacing a session is equivalent to closing the previous one.
struct Session {
    id: u64,
    budget: Arc<Semaphore>,
    sender: mpsc::UnboundedSender<Record>,
    _lifetime: oneshot::Sender<()>,
}

// A slow consumer must never stall stdin for the other eight services.
// Budget both the payload and the queue entry. Keep the permit until the
// complete line has been read, including its newline.
struct Record {
    bytes: Vec<u8>,
    offset: usize,
    _permit: OwnedSemaphorePermit,
}

impl Session {
    fn enqueue(&self, data: &str) -> bool {
        let Ok(permit) = self
            .budget
            .clone()
            .try_acquire_many_owned((data.len() + 128) as u32)
        else {
            return false;
        };
        let mut bytes = Vec::with_capacity(data.len() + 1);
        bytes.extend_from_slice(data.as_bytes());
        bytes.push(b'\n');
        self.sender
            .send(Record {
                bytes,
                offset: 0,
                _permit: permit,
            })
            .is_ok()
    }
}

struct Inbox {
    receiver: mpsc::UnboundedReceiver<Record>,
    current: Option<Record>,
}

impl AsyncRead for Inbox {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        if self.current.is_none() {
            self.current = ready!(self.receiver.poll_recv(cx));
        }
        if let Some(record) = &mut self.current {
            let n = buf.remaining().min(record.bytes.len() - record.offset);
            buf.put_slice(&record.bytes[record.offset..record.offset + n]);
            record.offset += n;
            if record.offset == record.bytes.len() {
                self.current = None;
            }
        }
        Poll::Ready(Ok(()))
    }
}

async fn session(
    name: &'static str,
    id: u64,
    input: Inbox,
    end: oneshot::Receiver<()>,
    out: Output,
) -> io::Result<()> {
    let (reader, output) = aio::duplex(PIPE_BYTES);
    let task = tokio::spawn(async move {
        // EOF normally releases the backend. A blocked request (e.g. LSP
        // initialization) must not keep a replaced session alive forever.
        let deadline = async {
            let _ = end.await;
            tokio::time::sleep(Duration::from_secs(8)).await;
        };
        tokio::select! {
            result = service(name, input, output) => result,
            () = deadline => Err(io::Error::new(io::ErrorKind::TimedOut, "service did not exit")),
        }
    });
    let mut reader = BufReader::new(reader);
    let prefix = format!("{name}\t{id}\t");
    let mut line = Vec::new();
    while reader.read_until(b'\n', &mut line).await? != 0 {
        // Hold the shared writer only for one complete frame.
        let mut writer = out.lock().await;
        writer.write_all(prefix.as_bytes()).await?;
        writer.write_all(&line).await?;
        if !line.ends_with(b"\n") {
            writer.write_all(b"\n").await?;
        }
        writer.flush().await?;
        line.clear();
    }
    if let Err(error) = task.await.map_err(io::Error::other).and_then(|r| r) {
        eprintln!("{name} session {id}: {error}");
    }
    closed(&out, name, id).await
}

fn parse(line: &str) -> Option<(&str, u64, &str)> {
    let (kind, rest) = line.split_once('\t')?;
    let (id, data) = rest.split_once('\t')?;
    let id = id.parse::<u64>().ok()?;
    (id > 0).then_some((kind, id, data))
}

async fn dispatch() -> io::Result<()> {
    let mut reader = BufReader::new(aio::stdin());
    let out = Arc::new(Mutex::new(BufWriter::new(aio::stdout())));
    let mut active = HashMap::new();
    let mut sessions = JoinSet::new();
    while let Some(frame) = jvide_io::read_request_line(&mut reader, MAX_FRAME).await? {
        while let Some(result) = sessions.try_join_next() {
            result.map_err(io::Error::other)??;
        }
        let Ok(line) = frame else {
            eprintln!("jvide-daemon: invalid or oversized frame");
            continue;
        };
        let Some((kind, id, data)) = parse(&line) else {
            eprintln!("jvide-daemon: malformed frame");
            continue;
        };
        match kind {
            "+" => {
                let Some(&name) = SERVICES.iter().find(|&&s| s == data) else {
                    eprintln!("jvide-daemon: unsupported service");
                    continue;
                };
                // Bound concurrent draining sessions even if a peer loops on restart.
                if sessions.len() >= 32 {
                    closed(&out, name, id).await?;
                    continue;
                }
                let (sender, receiver) = mpsc::unbounded_channel();
                let input = Inbox {
                    receiver,
                    current: None,
                };
                let (lifetime, end) = oneshot::channel();
                active.insert(
                    name,
                    Session {
                        id,
                        budget: Arc::new(Semaphore::new(MAX_FRAME + 128)),
                        sender,
                        _lifetime: lifetime,
                    },
                );
                sessions.spawn(session(name, id, input, end, out.clone()));
            }
            "-" => {
                if active.get(data).is_some_and(|session| session.id == id) {
                    active.remove(data);
                }
            }
            name => {
                if let Some(session) = active.get(name)
                    && session.id == id
                    && !session.enqueue(data)
                {
                    eprintln!("{name} session {id}: input queue full or closed");
                    active.remove(name);
                }
            }
        }
    }
    drop(active);
    timeout(DRAIN, async {
        while let Some(result) = sessions.join_next().await {
            result.map_err(io::Error::other)??;
        }
        io::Result::Ok(())
    })
    .await
    .unwrap_or(Ok(()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frame_keeps_payload_tabs_and_rejects_invalid_ids() {
        assert_eq!(
            parse("simpleminimap\t23\tP\t4"),
            Some(("simpleminimap", 23, "P\t4"))
        );
        assert_eq!(parse("+\t0\tsimplecc"), None);
        assert_eq!(parse("-\t2"), None);
        assert_eq!(parse("simplegit\t-1\tgarbage"), None);
    }
}
