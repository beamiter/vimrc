//! Bounded JSON-lines framing shared by JVide's asynchronous services.

use std::{io, process::ExitCode, time::Duration};
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tokio::time::{Instant, timeout_at};

/// Standalone subcommands own their runtime. The multiplexed daemon calls
/// `serve` directly, so one service never starts or shuts down another's pool.
pub fn run_cli(main: impl Future<Output = ExitCode>) -> ExitCode {
    let runtime = match tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
    {
        Ok(runtime) => runtime,
        Err(error) => {
            eprintln!("jvide-daemon: could not start runtime: {error}");
            return ExitCode::FAILURE;
        }
    };
    let exit = runtime.block_on(main);
    // A blocked stdio or filesystem call can outlive its async owner.
    runtime.shutdown_timeout(Duration::from_secs(1));
    exit
}

fn finish_request_line(mut bytes: Vec<u8>, too_long: bool, limit: usize) -> Result<String, String> {
    if bytes.last() == Some(&b'\r') {
        bytes.pop();
    }
    if too_long || bytes.len() > limit {
        return Err(format!("request line exceeds {limit} bytes"));
    }
    String::from_utf8(bytes).map_err(|_| "request line is not valid UTF-8".to_string())
}

/// Read one bounded JSONL record and discard the remainder of an oversized
/// record through its newline. The next valid request can then still be
/// processed; `AsyncBufReadExt::lines()` cannot provide either guarantee.
pub async fn read_request_line<R>(
    reader: &mut R,
    limit: usize,
) -> std::io::Result<Option<Result<String, String>>>
where
    R: AsyncBufRead + Unpin,
{
    let mut bytes = Vec::new();
    let mut too_long = false;

    loop {
        let available = reader.fill_buf().await?;
        if available.is_empty() {
            return if bytes.is_empty() && !too_long {
                Ok(None)
            } else {
                Ok(Some(finish_request_line(bytes, too_long, limit)))
            };
        }

        let newline = available.iter().position(|byte| *byte == b'\n');
        let content_len = newline.unwrap_or(available.len());
        let consumed = newline.map_or(available.len(), |position| position + 1);
        if !too_long {
            // CR in CRLF is framing, so retain one extra byte until the record
            // is finished and strip it before enforcing the documented limit.
            if bytes.len().saturating_add(content_len) > limit.saturating_add(1) {
                bytes.clear();
                too_long = true;
            } else {
                bytes.extend_from_slice(&available[..content_len]);
            }
        }
        reader.consume(consumed);

        if newline.is_some() {
            return Ok(Some(finish_request_line(bytes, too_long, limit)));
        }
    }
}

/// Keep the output task tied to its service. When a logical channel closes or
/// its handler is cancelled, a stalled writer must never retain the pipe.
pub struct EventWriter(JoinHandle<io::Result<()>>);

impl EventWriter {
    pub fn start(
        mut out: impl AsyncWrite + Unpin + Send + 'static,
        mut rx: mpsc::Receiver<String>,
    ) -> Self {
        Self(tokio::spawn(async move {
            while let Some(line) = rx.recv().await {
                out.write_all(line.as_bytes()).await?;
                out.write_all(b"\n").await?;
                out.flush().await?;
            }
            Ok(())
        }))
    }

    /// Drain queued replies once all event producers have released their senders.
    pub async fn finish(self) -> io::Result<()> {
        self.finish_by(Instant::now() + Duration::from_secs(2))
            .await
    }

    pub async fn finish_by(mut self, deadline: Instant) -> io::Result<()> {
        // An unresponsive reader is a normal session disconnect. Abandon
        // outstanding replies at the deadline without failing the CLI process.
        match timeout_at(deadline, &mut self.0).await {
            Ok(result) => result.map_err(io::Error::other)?,
            Err(_) => Ok(()),
        }
    }
}

impl Drop for EventWriter {
    fn drop(&mut self) {
        self.0.abort();
    }
}
