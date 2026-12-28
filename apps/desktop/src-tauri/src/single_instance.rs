use crate::adapters::paths::directory_path_is_outside_preview;
use crate::secure_fs::{create_private_new, ensure_private_dir, open_private_rw};
use fs4::{FileExt, TryLockError};
use serde::{Deserialize, Serialize};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use uuid::Uuid;

const LOCK_PREFIX: &str = "desktodo-tauri-instance-v2";
const MAX_MESSAGE_BYTES: usize = 256;
const SOCKET_IO_TIMEOUT: Duration = Duration::from_millis(800);
const DEFAULT_CLAIM_TIMING: ClaimTiming = ClaimTiming {
    total: Duration::from_secs(3),
    attempt: Duration::from_millis(1200),
    socket: Duration::from_millis(1100),
};
const ACTIVATION_RETRY_INTERVAL: Duration = Duration::from_millis(20);
const LISTENER_IDLE_SLEEP: Duration = Duration::from_millis(8);

/// Result returned by the primary's main-thread activation callback. Reaching
/// the existing main window (`Ok`) is the recovery criterion; focus is tracked
/// separately because some platforms deny focus stealing while the window is
/// still visible and reachable.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct ActivationReport {
    pub focused: bool,
}

pub type ActivationResult = Result<ActivationReport, String>;

#[derive(Clone, Copy, Debug)]
struct ClaimTiming {
    total: Duration,
    attempt: Duration,
    socket: Duration,
}

#[derive(Debug)]
pub enum Claim {
    Primary(InstanceGuard),
    Secondary {
        activated: bool,
    },
    /// A read-only preview whose preview scope covers every runtime candidate
    /// proceeds without disk-backed single-instance registration so opening
    /// the preview never writes inside that tree.
    SkippedPreview,
}

/// Holds the per-(mode, data directory) primary marker. The lock file itself
/// stays in place after release: removing a locked file would let another
/// process create a fresh inode and acquire a second primary lock.
#[derive(Debug)]
pub struct InstanceGuard {
    stop: Arc<AtomicBool>,
    response_gate: Arc<Mutex<()>>,
    listener_thread: Option<JoinHandle<()>>,
    info_path: PathBuf,
    _lock_file: File,
}

impl InstanceGuard {
    pub(crate) fn stop_signal(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.stop)
    }

    /// Marks exit as requested under the short response gate that serializes
    /// the exit state transition with the actual `ok` write. If exit wins the
    /// gate, any activation result not yet sent observes the flag and is
    /// denied so the secondary keeps waiting to take over; if an
    /// acknowledgement already holds the gate, that write completes before
    /// exit is recorded.
    pub(crate) fn begin_exit(&self) -> bool {
        let _gate = self
            .response_gate
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        !self.stop.swap(true, Ordering::SeqCst)
    }

    fn release(&mut self) {
        {
            let _gate = self
                .response_gate
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            self.stop.store(true, Ordering::SeqCst);
        }
        // The stop flag prevents any later connection from sending `ok`;
        // in-flight callbacks finish independently and observe it before ack.
        if let Some(handle) = self.listener_thread.take() {
            let _ = handle.join();
        }
        let _ = fs::remove_file(&self.info_path);
    }
}

impl Drop for InstanceGuard {
    fn drop(&mut self) {
        self.release();
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct InstanceInfo {
    token: String,
    port: u16,
}

/// Canonicalizes the longest existing prefix so paths with `..`, `.` or
/// symlinks map to the same instance key even before the directory exists.
fn canonical_key_path(directory: &Path) -> PathBuf {
    let absolute = if directory.is_absolute() {
        directory.to_path_buf()
    } else {
        std::env::current_dir().unwrap_or_default().join(directory)
    };
    let mut missing = Vec::new();
    let mut current = absolute.clone();
    loop {
        if let Ok(canonical) = fs::canonicalize(&current) {
            let mut resolved = canonical;
            for part in missing.iter().rev() {
                resolved.push(part);
            }
            return resolved;
        }
        let Some(name) = current.file_name().map(|name| name.to_os_string()) else {
            return absolute;
        };
        missing.push(name);
        if !current.pop() {
            return absolute;
        }
    }
}

fn fnv1a64(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

fn instance_key(mode: &str, data_directory: &Path) -> String {
    let canonical = canonical_key_path(data_directory);
    let mut raw = canonical.to_string_lossy().replace('\\', "/");
    if cfg!(windows) {
        raw = raw.to_ascii_lowercase();
    }
    format!("{mode}\n{raw}")
}

fn marker_paths(mode: &str, data_directory: &Path, runtime_dir: &Path) -> (PathBuf, PathBuf) {
    let hash = fnv1a64(instance_key(mode, data_directory).as_bytes());
    (
        runtime_dir.join(format!("{LOCK_PREFIX}-{hash:016x}.lock")),
        runtime_dir.join(format!("{LOCK_PREFIX}-{hash:016x}.json")),
    )
}

fn write_info_atomic(path: &Path, info: &InstanceInfo) -> io::Result<()> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("拒绝覆盖符号链接实例信息文件：{}", path.display()),
            ));
        }
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error),
    }
    let bytes = serde_json::to_vec(info).map_err(io::Error::other)?;
    let temp = path.with_extension(format!("json.tmp-{}", Uuid::new_v4().simple()));
    let write_result = (|| -> io::Result<()> {
        let mut file = create_private_new(&temp)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&temp, path)
    })();
    if write_result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    write_result
}

/// Reads one newline-terminated UTF-8 frame, looping over partial TCP reads
/// and enforcing a hard byte limit so a malformed peer cannot grow memory or
/// hang the primary's single-instance listener indefinitely.
#[cfg(test)]
fn read_limited_line<R: Read>(reader: &mut R, max_bytes: usize) -> io::Result<Option<String>> {
    read_limited_line_with(max_bytes, |chunk| reader.read(chunk))
}

fn read_limited_line_with<F>(max_bytes: usize, mut read_chunk: F) -> io::Result<Option<String>>
where
    F: FnMut(&mut [u8]) -> io::Result<usize>,
{
    let mut buffer: Vec<u8> = Vec::new();
    let mut chunk = [0u8; 64];
    loop {
        let read = read_chunk(&mut chunk)?;
        if read == 0 {
            return Ok(None);
        }
        for &byte in &chunk[..read] {
            if byte == b'\n' {
                let line = String::from_utf8(buffer).map_err(|error| {
                    io::Error::new(io::ErrorKind::InvalidData, error.to_string())
                })?;
                return Ok(Some(line.trim_end_matches('\r').to_string()));
            }
            if buffer.len() >= max_bytes {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "single-instance frame exceeds maximum size",
                ));
            }
            buffer.push(byte);
        }
    }
}

fn read_limited_line_until(
    stream: &mut TcpStream,
    max_bytes: usize,
    deadline: Instant,
) -> io::Result<Option<String>> {
    read_limited_line_with(max_bytes, |chunk| {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "single-instance frame read deadline exceeded",
            ));
        }
        stream.set_read_timeout(Some(remaining.min(SOCKET_IO_TIMEOUT)))?;
        stream.read(chunk)
    })
}

pub(crate) fn runtime_dir_candidates() -> Vec<PathBuf> {
    vec![
        crate::secure_fs::user_private_runtime_dir(),
        crate::secure_fs::user_private_temp_root().join("runtime"),
    ]
}

fn select_runtime_dir_from(
    candidates: &[PathBuf],
    preview_scope: Option<&Path>,
) -> Result<Option<PathBuf>, String> {
    match preview_scope {
        None => candidates
            .first()
            .cloned()
            .map(Some)
            .ok_or_else(|| "没有可用的单实例运行目录候选".to_string()),
        Some(preview) => Ok(candidates
            .iter()
            .find(|candidate| directory_path_is_outside_preview(candidate, preview))
            .cloned()),
    }
}

/// Claims the single-instance slot for one data mode and data directory.
/// Marker files live in a per-user private runtime directory; the first
/// process gets `Claim::Primary` and starts a loopback listener. A duplicate
/// launch connects with the ephemeral token from the private info file, asks
/// the primary to activate its existing window, and exits without opening a
/// second writable session. Each mode and canonical directory has its own key.
/// Read-only previews force the runtime directory outside the preview scope.
pub fn claim<F>(
    mode: &str,
    data_directory: &Path,
    preview_scope: Option<&Path>,
    on_activate: F,
) -> Result<Claim, String>
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    claim_from_candidates(
        mode,
        data_directory,
        &runtime_dir_candidates(),
        preview_scope,
        on_activate,
    )
}

pub(crate) fn claim_from_candidates<F>(
    mode: &str,
    data_directory: &Path,
    candidates: &[PathBuf],
    preview_scope: Option<&Path>,
    on_activate: F,
) -> Result<Claim, String>
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    claim_from_candidates_with_timing(
        mode,
        data_directory,
        candidates,
        preview_scope,
        DEFAULT_CLAIM_TIMING,
        on_activate,
    )
}

fn claim_from_candidates_with_timing<F>(
    mode: &str,
    data_directory: &Path,
    candidates: &[PathBuf],
    preview_scope: Option<&Path>,
    timing: ClaimTiming,
    on_activate: F,
) -> Result<Claim, String>
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    let Some(runtime_dir) = select_runtime_dir_from(candidates, preview_scope)? else {
        // Only read-only preview mode supplies a preview scope; skipping
        // disk-backed registration keeps the preview tree untouched while
        // writable modes keep their mandatory single-instance lock.
        return Ok(Claim::SkippedPreview);
    };
    claim_in_with_preview(
        mode,
        data_directory,
        &runtime_dir,
        preview_scope,
        timing,
        on_activate,
    )
}

#[cfg(test)]
fn claim_in_with<F>(
    mode: &str,
    data_directory: &Path,
    runtime_dir: &Path,
    timing: ClaimTiming,
    on_activate: F,
) -> Result<Claim, String>
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    claim_in_with_preview(mode, data_directory, runtime_dir, None, timing, on_activate)
}

type AckHook = Arc<dyn Fn() + Send + Sync>;

fn claim_in_with_preview<F>(
    mode: &str,
    data_directory: &Path,
    runtime_dir: &Path,
    preview_scope: Option<&Path>,
    timing: ClaimTiming,
    on_activate: F,
) -> Result<Claim, String>
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    claim_in_with_preview_hooked(
        mode,
        data_directory,
        runtime_dir,
        preview_scope,
        timing,
        on_activate,
        Arc::new(|| {}),
    )
}

fn claim_in_with_preview_hooked<F>(
    mode: &str,
    data_directory: &Path,
    runtime_dir: &Path,
    preview_scope: Option<&Path>,
    timing: ClaimTiming,
    on_activate: F,
    ack_hook: AckHook,
) -> Result<Claim, String>
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    if let Some(preview) = preview_scope {
        if !directory_path_is_outside_preview(runtime_dir, preview) {
            return Err(format!(
                "单实例运行目录位于只读预览范围内，拒绝写入：{}",
                runtime_dir.display()
            ));
        }
    }
    ensure_private_dir(runtime_dir).map_err(|error| format!("无法创建私有单实例目录：{error}"))?;
    let (lock_path, info_path) = marker_paths(mode, data_directory, runtime_dir);
    let lock_file =
        open_private_rw(&lock_path).map_err(|error| format!("无法打开单实例锁文件：{error}"))?;
    let deadline = Instant::now() + timing.total;
    loop {
        match FileExt::try_lock(&lock_file) {
            Ok(()) => return become_primary(&info_path, lock_file, timing, on_activate, ack_hook),
            Err(TryLockError::WouldBlock) => {
                let now = Instant::now();
                if now >= deadline {
                    return Ok(Claim::Secondary { activated: false });
                }
                let attempt_deadline = (now + timing.attempt).min(deadline);
                if notify_primary(&info_path, attempt_deadline, timing.socket) {
                    return Ok(Claim::Secondary { activated: true });
                }
                let now = Instant::now();
                if now >= deadline {
                    return Ok(Claim::Secondary { activated: false });
                }
                // The primary may be starting (info file not written yet) or
                // exiting (lock about to be released). Re-check the lock after
                // a short pause so startup/exit races resolve to either the
                // live primary or a fresh primary instead of a lost launch.
                thread::sleep(
                    Duration::from_millis(20).min(deadline.saturating_duration_since(now)),
                );
            }
            Err(TryLockError::Error(error)) => {
                return Err(format!("无法检查单实例锁：{error}"));
            }
        }
    }
}

fn invoke_activation_bounded<F>(
    on_activate: &Arc<F>,
    deadline: Instant,
    stop: &AtomicBool,
) -> ActivationResult
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    if stop.load(Ordering::SeqCst) {
        return Err("主实例正在退出".to_string());
    }
    let remaining = deadline.saturating_duration_since(Instant::now());
    if remaining.is_zero() {
        return Err("激活请求超过处理时限".to_string());
    }
    let (result_tx, result_rx) = mpsc::sync_channel(1);
    let callback = Arc::clone(on_activate);
    thread::Builder::new()
        .name("desktodo-activate".into())
        .spawn(move || {
            let result = callback();
            let _ = result_tx.send(result);
        })
        .map_err(|error| format!("无法调度窗口激活回调：{error}"))?;
    match result_rx.recv_timeout(remaining) {
        Ok(_result) if stop.load(Ordering::SeqCst) => Err("主实例正在退出".to_string()),
        Ok(result) => result,
        Err(mpsc::RecvTimeoutError::Timeout) => Err("窗口激活回调超时".to_string()),
        Err(mpsc::RecvTimeoutError::Disconnected) => Err("窗口激活回调未返回结果".to_string()),
    }
}

fn write_connection_response(
    stream: &mut TcpStream,
    response: &str,
    deadline: Instant,
    socket_timeout: Duration,
) {
    let now = Instant::now();
    if now < deadline {
        let _ = stream.set_write_timeout(Some(
            deadline.saturating_duration_since(now).min(socket_timeout),
        ));
        let _ = stream.write_all(format!("{response}\n").as_bytes());
        let _ = stream.flush();
    }
}

struct ConnectionParams<F> {
    expected_frame: String,
    deadline: Instant,
    socket_timeout: Duration,
    on_activate: Arc<F>,
    stop: Arc<AtomicBool>,
    activation_gate: Arc<Mutex<()>>,
    response_gate: Arc<Mutex<()>>,
    ack_hook: AckHook,
}

fn handle_connection<F>(mut stream: TcpStream, params: ConnectionParams<F>)
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    let ConnectionParams {
        expected_frame,
        deadline,
        socket_timeout,
        on_activate,
        stop,
        activation_gate,
        response_gate,
        ack_hook,
    } = params;
    // Accepted sockets can inherit the listener's non-blocking flag on some
    // platforms; force blocking mode before applying bounded timeouts.
    let _ = stream.set_nonblocking(false);
    let _ = stream.set_write_timeout(Some(socket_timeout));
    let valid_frame = matches!(
        read_limited_line_until(&mut stream, MAX_MESSAGE_BYTES, deadline),
        Ok(Some(message)) if message == expected_frame
    );
    if !valid_frame {
        write_connection_response(&mut stream, "denied", deadline, socket_timeout);
        return;
    }

    // Serialize activation callbacks, but do not make exit wait for a slow
    // callback: exit records its state under the short response gate, and the
    // actual ok write is performed while holding that same gate only after
    // rechecking the exit flag.
    let _activation = activation_gate
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let response = if stop.load(Ordering::SeqCst) {
        "denied"
    } else {
        match invoke_activation_bounded(&on_activate, deadline, &stop) {
            Ok(report) => {
                if !report.focused {
                    eprintln!("主窗口已恢复可见，但焦点未被授予");
                }
                // If exit begins while the acknowledgement is still unsent,
                // it records stop here before the response gate is checked,
                // so the secondary retries and takes over instead of seeing
                // a stale success.
                ack_hook();
                if stop.load(Ordering::SeqCst) {
                    "denied"
                } else {
                    "ok"
                }
            }
            Err(error) => {
                eprintln!("未能确认主窗口已恢复：{error}");
                "denied"
            }
        }
    };
    {
        let _response = response_gate
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let response = if response == "ok" && stop.load(Ordering::SeqCst) {
            "denied"
        } else {
            response
        };
        write_connection_response(&mut stream, response, deadline, socket_timeout);
    }
}

fn become_primary<F>(
    info_path: &Path,
    lock_file: File,
    timing: ClaimTiming,
    on_activate: F,
    ack_hook: AckHook,
) -> Result<Claim, String>
where
    F: Fn() -> ActivationResult + Send + Sync + 'static,
{
    let listener = TcpListener::bind(("127.0.0.1", 0))
        .map_err(|error| format!("无法启动单实例监听：{error}"))?;
    let port = listener
        .local_addr()
        .map_err(|error| format!("无法读取单实例监听地址：{error}"))?
        .port();
    let token = Uuid::new_v4().simple().to_string();
    write_info_atomic(
        info_path,
        &InstanceInfo {
            token: token.clone(),
            port,
        },
    )
    .map_err(|error| format!("无法写入单实例信息：{error}"))?;
    listener
        .set_nonblocking(true)
        .map_err(|error| format!("无法设置单实例监听：{error}"))?;
    let stop = Arc::new(AtomicBool::new(false));
    let thread_stop = Arc::clone(&stop);
    let activation_gate = Arc::new(Mutex::new(()));
    let thread_gate = Arc::clone(&activation_gate);
    let response_gate = Arc::new(Mutex::new(()));
    let thread_response_gate = Arc::clone(&response_gate);
    let on_activate = Arc::new(on_activate);
    let expected_frame = format!("activate {token}");
    let info_path_for_thread = info_path.to_path_buf();
    let listener_thread = thread::Builder::new()
        .name("desktodo-single-instance".into())
        .spawn(move || {
            while !thread_stop.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((stream, _address)) => {
                        let expected_frame = expected_frame.clone();
                        let on_activate = Arc::clone(&on_activate);
                        let stop = Arc::clone(&thread_stop);
                        let activation_gate = Arc::clone(&thread_gate);
                        let response_gate = Arc::clone(&thread_response_gate);
                        let ack_hook = Arc::clone(&ack_hook);
                        let deadline = Instant::now() + timing.socket;
                        let _ = thread::Builder::new()
                            .name("desktodo-single-instance-conn".into())
                            .spawn(move || {
                                handle_connection(
                                    stream,
                                    ConnectionParams {
                                        expected_frame,
                                        deadline,
                                        socket_timeout: timing.socket,
                                        on_activate,
                                        stop,
                                        activation_gate,
                                        response_gate,
                                        ack_hook,
                                    },
                                );
                            });
                    }
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                        thread::sleep(LISTENER_IDLE_SLEEP);
                    }
                    Err(_) => thread::sleep(Duration::from_millis(40)),
                }
            }
        });
    let listener_thread = match listener_thread {
        Ok(handle) => handle,
        Err(error) => {
            let _ = fs::remove_file(&info_path_for_thread);
            return Err(format!("无法启动单实例监听线程：{error}"));
        }
    };
    Ok(Claim::Primary(InstanceGuard {
        stop,
        response_gate,
        listener_thread: Some(listener_thread),
        info_path: info_path_for_thread,
        _lock_file: lock_file,
    }))
}

fn notify_primary(info_path: &Path, attempt_deadline: Instant, socket_timeout: Duration) -> bool {
    loop {
        if Instant::now() >= attempt_deadline {
            return false;
        }
        if let Some((token, port)) = read_info(info_path) {
            if send_activation(&token, port, socket_timeout, attempt_deadline) {
                return true;
            }
        }
        let now = Instant::now();
        if now >= attempt_deadline {
            return false;
        }
        thread::sleep(
            ACTIVATION_RETRY_INTERVAL.min(attempt_deadline.saturating_duration_since(now)),
        );
    }
}

fn read_info(path: &Path) -> Option<(String, u16)> {
    let bytes = fs::read(path).ok()?;
    let info: InstanceInfo = serde_json::from_slice(&bytes).ok()?;
    if info.token.is_empty() || info.token.len() > MAX_MESSAGE_BYTES || info.port == 0 {
        return None;
    }
    Some((info.token, info.port))
}

fn send_activation(
    token: &str,
    port: u16,
    socket_timeout: Duration,
    attempt_deadline: Instant,
) -> bool {
    let connection_deadline = attempt_deadline.min(Instant::now() + socket_timeout);
    let connect_remaining = connection_deadline.saturating_duration_since(Instant::now());
    if connect_remaining.is_zero() {
        return false;
    }
    let address = SocketAddr::from(([127, 0, 0, 1], port));
    let Ok(mut stream) = TcpStream::connect_timeout(&address, connect_remaining) else {
        return false;
    };
    let write_remaining = connection_deadline.saturating_duration_since(Instant::now());
    if write_remaining.is_zero() {
        return false;
    }
    let _ = stream.set_write_timeout(Some(write_remaining));
    if stream
        .write_all(format!("activate {token}\n").as_bytes())
        .is_err()
    {
        return false;
    }
    if stream.flush().is_err() {
        return false;
    }
    matches!(
        read_limited_line_until(&mut stream, 64, connection_deadline),
        Ok(Some(response)) if response == "ok"
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Cursor, Read};
    use std::sync::atomic::AtomicUsize;
    use std::sync::{Barrier, Mutex};

    static TEST_SERIAL: Mutex<()> = Mutex::new(());

    const TEST_TIMING: ClaimTiming = ClaimTiming {
        total: Duration::from_secs(5),
        attempt: Duration::from_millis(1000),
        socket: Duration::from_millis(600),
    };

    fn ready() -> ActivationResult {
        Ok(ActivationReport { focused: true })
    }

    fn claim_in<F>(
        mode: &str,
        directory: &Path,
        runtime: &Path,
        on_activate: F,
    ) -> Result<Claim, String>
    where
        F: Fn() -> ActivationResult + Send + Sync + 'static,
    {
        claim_in_with(mode, directory, runtime, TEST_TIMING, on_activate)
    }

    struct ChunkedReader<'a> {
        data: &'a [u8],
        chunk: usize,
    }

    impl Read for ChunkedReader<'_> {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            if self.data.is_empty() {
                return Ok(0);
            }
            let count = self.chunk.min(buf.len()).min(self.data.len());
            buf[..count].copy_from_slice(&self.data[..count]);
            self.data = &self.data[count..];
            Ok(count)
        }
    }

    #[test]
    fn read_limited_line_handles_partial_reads_eof_and_oversized_frames() {
        let payload = b"activate abc123\n";
        let mut reader = ChunkedReader {
            data: payload,
            chunk: 1,
        };
        assert_eq!(
            read_limited_line(&mut reader, MAX_MESSAGE_BYTES).unwrap(),
            Some("activate abc123".to_string())
        );

        let mut eof = Cursor::new(b"no-newline".to_vec());
        assert_eq!(read_limited_line(&mut eof, 64).unwrap(), None);

        let mut oversized = ChunkedReader {
            data: &[b'a'; 300],
            chunk: 7,
        };
        assert!(read_limited_line(&mut oversized, 64).is_err());
    }

    #[test]
    fn second_claim_activates_primary_and_never_becomes_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let first_counter = Arc::clone(&activations);
        let first = claim_in("test", directory.path(), runtime.path(), move || {
            first_counter.fetch_add(1, Ordering::SeqCst);
            ready()
        })
        .unwrap();
        assert!(matches!(first, Claim::Primary(_)));

        let second = claim_in("test", directory.path(), runtime.path(), ready).unwrap();
        match second {
            Claim::Secondary { activated } => assert!(activated),
            Claim::Primary(_) | Claim::SkippedPreview => {
                panic!("second claim must not become primary or skip registration")
            }
        }
        assert_eq!(activations.load(Ordering::SeqCst), 1);

        let third = claim_in("test", directory.path(), runtime.path(), ready).unwrap();
        assert!(matches!(third, Claim::Secondary { activated: true }));
        assert_eq!(activations.load(Ordering::SeqCst), 2);
        drop(first);
    }

    #[test]
    fn modes_and_directories_are_isolated_and_aliases_share_an_instance() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let root = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let first_dir = root.path().join("first");
        let second_dir = root.path().join("second");
        fs::create_dir_all(&first_dir).unwrap();
        fs::create_dir_all(&second_dir).unwrap();

        let primary = claim_in("production", &first_dir, runtime.path(), ready).unwrap();
        assert!(matches!(primary, Claim::Primary(_)));

        let other_mode = claim_in("test", &first_dir, runtime.path(), ready).unwrap();
        assert!(matches!(other_mode, Claim::Primary(_)));
        let other_dir = claim_in("production", &second_dir, runtime.path(), ready).unwrap();
        assert!(matches!(other_dir, Claim::Primary(_)));
        drop(other_mode);
        drop(other_dir);

        let spelled_differently = first_dir.join("..").join("first");
        let duplicate = claim_in("production", &spelled_differently, runtime.path(), || {
            ready()
        })
        .unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));

        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            let alias = root.path().join("alias-first");
            symlink(&first_dir, &alias).unwrap();
            let aliased = claim_in("production", &alias, runtime.path(), ready).unwrap();
            assert!(matches!(aliased, Claim::Secondary { activated: true }));
        }

        drop(primary);
        let replacement = claim_in("production", &first_dir, runtime.path(), ready).unwrap();
        assert!(matches!(replacement, Claim::Primary(_)));
        let duplicate = claim_in("production", &first_dir, runtime.path(), ready).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));
    }

    #[test]
    fn marker_files_are_private_and_partial_tcp_frames_are_accepted() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime_root = tempfile::tempdir().unwrap();
        let runtime = runtime_root.path().join("runtime");
        let activations = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&activations);
        let primary = claim_in_with(
            "test",
            directory.path(),
            &runtime,
            ClaimTiming {
                total: Duration::from_secs(3),
                attempt: Duration::from_secs(1),
                socket: Duration::from_secs(2),
            },
            move || {
                counter.fetch_add(1, Ordering::SeqCst);
                ready()
            },
        )
        .unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let (lock_path, info_path) = marker_paths("test", directory.path(), &runtime);

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            for path in [&runtime, &lock_path, &info_path] {
                let mode = fs::metadata(path).unwrap().permissions().mode() & 0o777;
                assert_eq!(
                    mode & 0o077,
                    0,
                    "marker path leaked permissions: {} {mode:o}",
                    path.display()
                );
            }
        }

        let (real_token, port) = read_info(&info_path).expect("primary info file");
        let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(1)))
            .unwrap();
        let frame = format!("activate {real_token}\n");
        for byte in frame.as_bytes() {
            stream.write_all(&[*byte]).unwrap();
            stream.flush().unwrap();
            thread::sleep(Duration::from_millis(1));
        }
        let mut response = [0u8; 32];
        let read = stream.read(&mut response).unwrap();
        assert_eq!(String::from_utf8_lossy(&response[..read]).trim(), "ok");
        assert_eq!(activations.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn wrong_token_and_oversized_frames_are_rejected_without_activation() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&activations);
        let primary = claim_in("readonly", directory.path(), runtime.path(), move || {
            counter.fetch_add(1, Ordering::SeqCst);
            ready()
        })
        .unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let (_, info_path) = marker_paths("readonly", directory.path(), runtime.path());
        let (real_token, port) = read_info(&info_path).expect("primary info file");
        assert!(!real_token.is_empty());

        for frame in [b"activate wrong-token\n".as_slice(), [b'x'; 400].as_slice()] {
            let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(1)))
                .unwrap();
            let _ = stream.write_all(frame);
            let _ = stream.flush();
            if !frame.ends_with(b"\n") {
                let _ = stream.shutdown(std::net::Shutdown::Write);
            }
            let mut response = [0u8; 32];
            let read = stream.read(&mut response).unwrap_or(0);
            assert_eq!(String::from_utf8_lossy(&response[..read]).trim(), "denied");
        }
        assert_eq!(activations.load(Ordering::SeqCst), 0);

        let duplicate = claim_in("readonly", directory.path(), runtime.path(), ready).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));
        assert_eq!(activations.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn stale_info_without_a_lock_does_not_block_a_new_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        ensure_private_dir(runtime.path()).unwrap();
        let (_, info_path) = marker_paths("demo", directory.path(), runtime.path());
        fs::write(&info_path, br#"{"token":"stale","port":9}"#).unwrap();
        let primary = claim_in("demo", directory.path(), runtime.path(), ready).unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let duplicate = claim_in("demo", directory.path(), runtime.path(), ready).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));
    }

    #[test]
    fn concurrent_launches_elect_exactly_one_primary_and_activate_it() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let barrier = Arc::new(Barrier::new(6));
        let mut threads = Vec::new();
        for _ in 0..6 {
            let path = directory.path().to_path_buf();
            let runtime_path = runtime.path().to_path_buf();
            let barrier = Arc::clone(&barrier);
            let activations = Arc::clone(&activations);
            threads.push(thread::spawn(move || {
                barrier.wait();
                claim_in_with(
                    "test",
                    &path,
                    &runtime_path,
                    ClaimTiming {
                        total: Duration::from_secs(4),
                        attempt: Duration::from_millis(1000),
                        socket: Duration::from_millis(600),
                    },
                    move || {
                        activations.fetch_add(1, Ordering::SeqCst);
                        ready()
                    },
                )
                .unwrap()
            }));
        }
        let claims: Vec<Claim> = threads
            .into_iter()
            .map(|thread| thread.join().unwrap())
            .collect();
        let primaries = claims
            .iter()
            .filter(|claim| matches!(claim, Claim::Primary(_)))
            .count();
        let activated = claims
            .iter()
            .filter(|claim| matches!(claim, Claim::Secondary { activated: true }))
            .count();
        assert_eq!(primaries, 1);
        assert_eq!(activated, 5);
        // A slow runner may time out a connection after the primary already
        // ran the activation callback, so the bounded retry can legitimately
        // invoke it again. Every successful secondary must have invoked it.
        assert!(activations.load(Ordering::SeqCst) >= 5);
    }

    #[test]
    fn activation_failure_is_reported_and_exit_race_can_become_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        ensure_private_dir(runtime.path()).unwrap();
        let (lock_path, info_path) = marker_paths("test", directory.path(), runtime.path());

        // Simulate a stale primary marker: lock is held, but the advertised
        // port is closed, so activation cannot be confirmed.
        let dead_port = {
            let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
            listener.local_addr().unwrap().port()
        };
        fs::write(
            &info_path,
            format!(r#"{{"token":"unreachable","port":{dead_port}}}"#),
        )
        .unwrap();
        let held_lock = open_private_rw(&lock_path).unwrap();
        FileExt::try_lock(&held_lock).unwrap();
        let failed = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            ClaimTiming {
                total: Duration::from_millis(140),
                attempt: Duration::from_millis(40),
                socket: Duration::from_millis(30),
            },
            ready,
        )
        .unwrap();
        assert!(matches!(failed, Claim::Secondary { activated: false }));

        // While the old lock is still held the secondary keeps retrying; once
        // the exiting primary releases it, the same launch becomes primary.
        let path = directory.path().to_path_buf();
        let runtime_path = runtime.path().to_path_buf();
        let rusher = thread::spawn(move || {
            claim_in_with(
                "test",
                &path,
                &runtime_path,
                ClaimTiming {
                    total: Duration::from_secs(2),
                    attempt: Duration::from_millis(60),
                    socket: Duration::from_millis(40),
                },
                ready,
            )
            .unwrap()
        });
        thread::sleep(Duration::from_millis(90));
        drop(held_lock);
        let claim = rusher.join().unwrap();
        assert!(
            matches!(claim, Claim::Primary(_)),
            "a launch racing with primary exit must acquire the released lock"
        );
    }

    #[test]
    fn runtime_directory_race_without_existing_dir_elects_one_primary_repeatedly() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        for iteration in 0..5 {
            let directory = tempfile::tempdir().unwrap();
            let runtime_root = tempfile::tempdir().unwrap();
            let runtime = runtime_root.path().join("nested").join("runtime");
            assert!(!runtime.exists(), "iteration {iteration} must start fresh");
            let activations = Arc::new(AtomicUsize::new(0));
            let barrier = Arc::new(Barrier::new(6));
            let mut threads = Vec::new();
            for _ in 0..6 {
                let path = directory.path().to_path_buf();
                let runtime_path = runtime.clone();
                let barrier = Arc::clone(&barrier);
                let activations = Arc::clone(&activations);
                threads.push(thread::spawn(move || {
                    barrier.wait();
                    claim_in_with(
                        "test",
                        &path,
                        &runtime_path,
                        ClaimTiming {
                            total: Duration::from_secs(4),
                            attempt: Duration::from_millis(1000),
                            socket: Duration::from_millis(600),
                        },
                        move || {
                            activations.fetch_add(1, Ordering::SeqCst);
                            ready()
                        },
                    )
                    .unwrap_or_else(|error| panic!("iteration {iteration}: {error}"))
                }));
            }
            let claims: Vec<Claim> = threads
                .into_iter()
                .map(|thread| thread.join().unwrap())
                .collect();
            let primaries = claims
                .iter()
                .filter(|claim| matches!(claim, Claim::Primary(_)))
                .count();
            let activated = claims
                .iter()
                .filter(|claim| matches!(claim, Claim::Secondary { activated: true }))
                .count();
            assert_eq!(primaries, 1, "iteration {iteration}");
            assert_eq!(activated, 5, "iteration {iteration}");
            assert!(
                activations.load(Ordering::SeqCst) >= 5,
                "iteration {iteration}"
            );
            drop(claims);
        }
    }

    #[test]
    fn only_valid_existing_runtime_directories_enter_lock_contention() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let root = tempfile::tempdir().unwrap();

        let legal = root.path().join("legal-runtime");
        fs::create_dir(&legal).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&legal, fs::Permissions::from_mode(0o700)).unwrap();
        }
        let primary = claim_in("test", directory.path(), &legal, ready).unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        drop(primary);

        let ordinary_file = root.path().join("ordinary-file");
        fs::write(&ordinary_file, b"not a directory").unwrap();
        let file_error = claim_in("test", directory.path(), &ordinary_file, ready).unwrap_err();
        assert!(file_error.contains("不是普通目录"), "{file_error}");
        assert_eq!(fs::read(&ordinary_file).unwrap(), b"not a directory");

        #[cfg(unix)]
        {
            use std::os::unix::fs::{symlink, PermissionsExt};
            let target = root.path().join("target-dir");
            fs::create_dir(&target).unwrap();
            fs::set_permissions(&target, fs::Permissions::from_mode(0o700)).unwrap();
            let link = root.path().join("runtime-link");
            symlink(&target, &link).unwrap();
            let link_error = claim_in("test", directory.path(), &link, ready).unwrap_err();
            assert!(link_error.contains("不是普通目录"), "{link_error}");
            assert!(target.is_dir());

            let broad = root.path().join("broad-runtime");
            fs::create_dir(&broad).unwrap();
            fs::set_permissions(&broad, fs::Permissions::from_mode(0o755)).unwrap();
            let broad_primary = claim_in("test", directory.path(), &broad, ready).unwrap();
            assert!(matches!(broad_primary, Claim::Primary(_)));
            assert_eq!(
                fs::metadata(&broad).unwrap().permissions().mode() & 0o077,
                0,
                "existing ordinary runtime directory must be tightened before use"
            );
            drop(broad_primary);

            let inaccessible = root.path().join("inaccessible-runtime");
            fs::create_dir(&inaccessible).unwrap();
            fs::set_permissions(&inaccessible, fs::Permissions::from_mode(0o000)).unwrap();
            let inaccessible_error =
                claim_in("test", directory.path(), &inaccessible, ready).unwrap_err();
            assert!(
                inaccessible_error.contains("权限不安全"),
                "{inaccessible_error}"
            );
            fs::set_permissions(&inaccessible, fs::Permissions::from_mode(0o700)).unwrap();
        }
    }

    #[test]
    fn activation_retries_injected_failures_until_reachable_and_reports_bounded_failure() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let attempts = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&attempts);
        let primary = claim_in("test", directory.path(), runtime.path(), move || {
            let attempt = counter.fetch_add(1, Ordering::SeqCst) + 1;
            match attempt {
                1 => Err("主线程队列失败".to_string()),
                2 => Err("主窗口尚未就绪".to_string()),
                3 => Err("窗口显示失败".to_string()),
                _ => Ok(ActivationReport { focused: false }),
            }
        })
        .unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let secondary = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            ClaimTiming {
                total: Duration::from_secs(2),
                attempt: Duration::from_millis(300),
                socket: Duration::from_millis(120),
            },
            ready,
        )
        .unwrap();
        assert!(matches!(secondary, Claim::Secondary { activated: true }));
        assert!(
            attempts.load(Ordering::SeqCst) >= 4,
            "secondary must confirm only after main-thread recovery succeeds"
        );
        drop(primary);

        let attempts = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&attempts);
        let primary = claim_in("test", directory.path(), runtime.path(), move || {
            counter.fetch_add(1, Ordering::SeqCst);
            Err("窗口显示失败".to_string())
        })
        .unwrap();
        let started = Instant::now();
        let secondary = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            ClaimTiming {
                total: Duration::from_millis(180),
                attempt: Duration::from_millis(60),
                socket: Duration::from_millis(40),
            },
            ready,
        )
        .unwrap();
        assert!(matches!(secondary, Claim::Secondary { activated: false }));
        assert!(started.elapsed() < Duration::from_millis(1200));
        assert!(attempts.load(Ordering::SeqCst) >= 1);
        drop(primary);
    }

    #[test]
    fn partial_frame_timeout_and_slow_activation_do_not_block_later_activation() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&activations);
        let timing = ClaimTiming {
            total: Duration::from_secs(2),
            attempt: Duration::from_millis(250),
            socket: Duration::from_millis(120),
        };
        let primary = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            timing,
            move || {
                counter.fetch_add(1, Ordering::SeqCst);
                ready()
            },
        )
        .unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let (_, info_path) = marker_paths("test", directory.path(), runtime.path());
        let (_, port) = read_info(&info_path).expect("primary info");

        // Send an incomplete frame and keep the socket open. The per-frame
        // deadline must expire without blocking a fresh activation.
        let mut slow_client = TcpStream::connect(("127.0.0.1", port)).unwrap();
        slow_client.write_all(b"activate partial").unwrap();
        slow_client.flush().unwrap();
        thread::sleep(Duration::from_millis(170));
        let started = Instant::now();
        let normal =
            claim_in_with("test", directory.path(), runtime.path(), timing, ready).unwrap();
        assert!(matches!(normal, Claim::Secondary { activated: true }));
        assert!(started.elapsed() < Duration::from_millis(600));
        assert_eq!(activations.load(Ordering::SeqCst), 1);
        drop(slow_client);
        drop(primary);

        // A callback that exceeds the activation attempt deadline must be
        // reported as failure within the bounded claim window; a later
        // activation still succeeds.
        let slow = Arc::new(AtomicBool::new(true));
        let slow_callback = Arc::clone(&slow);
        let primary = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            ClaimTiming {
                total: Duration::from_secs(2),
                attempt: Duration::from_millis(150),
                socket: Duration::from_millis(90),
            },
            move || {
                if slow_callback.load(Ordering::SeqCst) {
                    thread::sleep(Duration::from_millis(400));
                    Err("慢回调失败".to_string())
                } else {
                    Ok(ActivationReport { focused: false })
                }
            },
        )
        .unwrap();
        let started = Instant::now();
        let failed = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            ClaimTiming {
                total: Duration::from_millis(220),
                attempt: Duration::from_millis(70),
                socket: Duration::from_millis(50),
            },
            ready,
        )
        .unwrap();
        assert!(matches!(failed, Claim::Secondary { activated: false }));
        assert!(started.elapsed() < Duration::from_millis(1200));
        slow.store(false, Ordering::SeqCst);
        let recovered = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            ClaimTiming {
                total: Duration::from_secs(1),
                attempt: Duration::from_millis(500),
                socket: Duration::from_millis(250),
            },
            ready,
        )
        .unwrap();
        assert!(matches!(recovered, Claim::Secondary { activated: true }));
        drop(primary);
    }

    #[test]
    fn preview_overlap_rejects_runtime_writes_and_selects_safe_candidate() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let root = tempfile::tempdir().unwrap();
        let preview = root.path().join("preview");
        fs::create_dir_all(&preview).unwrap();
        let runtime_inside = preview.join("runtime");
        let safe_runtime = root.path().join("safe-runtime");
        let directory = tempfile::tempdir().unwrap();
        let error = claim_in_with_preview(
            "readonly",
            directory.path(),
            &runtime_inside,
            Some(&preview),
            TEST_TIMING,
            ready,
        )
        .unwrap_err();
        assert!(error.contains("预览范围"), "{error}");
        assert!(
            !runtime_inside.exists(),
            "rejected preview runtime directory must not be created"
        );
        assert_eq!(
            select_runtime_dir_from(
                &[runtime_inside.clone(), safe_runtime.clone()],
                Some(&preview)
            )
            .unwrap(),
            Some(safe_runtime.clone())
        );
        assert_eq!(
            select_runtime_dir_from(&[runtime_inside.clone(), preview.clone()], Some(&preview))
                .unwrap(),
            None,
            "all candidates inside the preview scope mean no disk runtime is available"
        );
        let skipped = claim_from_candidates_with_timing(
            "readonly",
            directory.path(),
            &[runtime_inside.clone(), preview.clone()],
            Some(&preview),
            TEST_TIMING,
            ready,
        )
        .unwrap();
        assert!(matches!(skipped, Claim::SkippedPreview));
        assert!(
            !runtime_inside.exists(),
            "skipped preview registration must not create any runtime directory"
        );

        // A normal safe candidate still gets selected and becomes primary.
        let safe_primary = claim_from_candidates_with_timing(
            "readonly",
            directory.path(),
            &[runtime_inside.clone(), safe_runtime.clone()],
            Some(&preview),
            TEST_TIMING,
            ready,
        )
        .unwrap();
        assert!(matches!(safe_primary, Claim::Primary(_)));
        assert!(safe_runtime.is_dir());
        assert!(!runtime_inside.exists());
        drop(safe_primary);
        let safe_check = select_runtime_dir_from(
            &[runtime_inside.clone(), safe_runtime.clone()],
            Some(&preview),
        )
        .unwrap();
        assert_eq!(safe_check, Some(safe_runtime));
        assert!(
            select_runtime_dir_from(&[runtime_inside], Some(&preview))
                .unwrap()
                .is_none(),
            "preview-covered candidates remain unselectable"
        );
    }

    #[test]
    fn exit_begun_after_confirmation_before_ack_denies_and_secondary_takes_over() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&activations);
        let (ack_entered_tx, ack_entered_rx) = mpsc::channel::<()>();
        let (ack_resume_tx, ack_resume_rx) = mpsc::channel::<()>();
        let resume_rx = Arc::new(Mutex::new(Some(ack_resume_rx)));
        let primary = claim_in_with_preview_hooked(
            "test",
            directory.path(),
            runtime.path(),
            None,
            ClaimTiming {
                total: Duration::from_secs(2),
                attempt: Duration::from_millis(500),
                socket: Duration::from_millis(700),
            },
            move || {
                counter.fetch_add(1, Ordering::SeqCst);
                ready()
            },
            Arc::new(move || {
                let _ = ack_entered_tx.send(());
                if let Some(receiver) = resume_rx
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .take()
                {
                    let _ = receiver.recv_timeout(Duration::from_millis(800));
                }
            }),
        )
        .unwrap();
        let Claim::Primary(primary_guard) = primary else {
            panic!("first claim must be primary");
        };

        let path = directory.path().to_path_buf();
        let runtime_path = runtime.path().to_path_buf();
        let secondary = thread::spawn(move || {
            claim_in_with_preview(
                "test",
                &path,
                &runtime_path,
                None,
                ClaimTiming {
                    total: Duration::from_secs(2),
                    attempt: Duration::from_millis(500),
                    socket: Duration::from_millis(700),
                },
                ready,
            )
            .unwrap()
        });
        ack_entered_rx
            .recv_timeout(Duration::from_secs(1))
            .expect("callback confirmed recovery and reached ack stage");

        // Exit begins after the main-thread callback confirmed the window
        // restored but before the ok acknowledgement was actually sent. The
        // unsent result must not produce a stale success: the response
        // becomes denied and the secondary keeps waiting for the runtime lock.
        assert!(primary_guard.begin_exit());
        let _ = ack_resume_tx.send(());
        drop(primary_guard);
        let claim = secondary.join().unwrap();
        assert_eq!(activations.load(Ordering::SeqCst), 1);
        let Claim::Primary(new_primary) = claim else {
            panic!("secondary must take over instead of accepting an unsent acknowledgement");
        };
        let (lock_path, info_path) = marker_paths("test", directory.path(), runtime.path());
        assert!(read_info(&info_path).is_some());
        drop(new_primary);
        assert!(
            !info_path.exists(),
            "exited primary must remove its instance information marker"
        );
        let lock_check = open_private_rw(&lock_path).unwrap();
        assert!(
            FileExt::try_lock(&lock_check).is_ok(),
            "runtime lock must be acquirable after exit"
        );
    }

    #[test]
    fn exit_begun_before_ack_denies_activation_and_secondary_becomes_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&activations);
        let primary = claim_in_with_preview(
            "test",
            directory.path(),
            runtime.path(),
            None,
            ClaimTiming {
                total: Duration::from_secs(2),
                attempt: Duration::from_millis(300),
                socket: Duration::from_millis(400),
            },
            move || {
                counter.fetch_add(1, Ordering::SeqCst);
                ready()
            },
        )
        .unwrap();
        let Claim::Primary(primary_guard) = primary else {
            panic!("first claim must be primary");
        };
        assert!(primary_guard.begin_exit());
        assert!(!primary_guard.begin_exit());

        let path = directory.path().to_path_buf();
        let runtime_path = runtime.path().to_path_buf();
        let secondary = thread::spawn(move || {
            claim_in_with_preview(
                "test",
                &path,
                &runtime_path,
                None,
                ClaimTiming {
                    total: Duration::from_secs(2),
                    attempt: Duration::from_millis(300),
                    socket: Duration::from_millis(200),
                },
                ready,
            )
            .unwrap()
        });
        thread::sleep(Duration::from_millis(90));
        drop(primary_guard);
        let claim = secondary.join().unwrap();
        assert_eq!(
            activations.load(Ordering::SeqCst),
            0,
            "an exit already in effect must not report a successful activation"
        );
        let Claim::Primary(new_primary) = claim else {
            panic!("secondary must keep waiting and take over the released runtime lock");
        };
        let (lock_path, info_path) = marker_paths("test", directory.path(), runtime.path());
        assert!(read_info(&info_path).is_some());
        drop(new_primary);
        assert!(!info_path.exists());
        let lock_check = open_private_rw(&lock_path).unwrap();
        assert!(FileExt::try_lock(&lock_check).is_ok());
    }

    #[test]
    fn exit_during_inflight_activation_hands_off_lock_and_cleans_markers() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let runtime = tempfile::tempdir().unwrap();
        let (entered_tx, entered_rx) = mpsc::channel::<()>();
        let (release_tx, release_rx) = mpsc::channel::<()>();
        let release_rx = Arc::new(Mutex::new(Some(release_rx)));
        let primary = claim_in_with(
            "test",
            directory.path(),
            runtime.path(),
            ClaimTiming {
                total: Duration::from_secs(2),
                attempt: Duration::from_millis(200),
                socket: Duration::from_millis(400),
            },
            move || {
                let _ = entered_tx.send(());
                if let Some(receiver) = release_rx
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .take()
                {
                    let _ = receiver.recv_timeout(Duration::from_secs(1));
                }
                Err("主实例正在退出".to_string())
            },
        )
        .unwrap();
        assert!(matches!(primary, Claim::Primary(_)));

        let path = directory.path().to_path_buf();
        let runtime_path = runtime.path().to_path_buf();
        let secondary = thread::spawn(move || {
            claim_in_with(
                "test",
                &path,
                &runtime_path,
                ClaimTiming {
                    total: Duration::from_secs(3),
                    attempt: Duration::from_millis(150),
                    socket: Duration::from_millis(100),
                },
                ready,
            )
            .unwrap()
        });
        entered_rx
            .recv_timeout(Duration::from_secs(1))
            .expect("secondary reached primary activation callback");
        let drop_thread = thread::spawn(move || drop(primary));
        thread::sleep(Duration::from_millis(60));
        let _ = release_tx.send(());
        drop_thread.join().unwrap();
        let claim = secondary.join().unwrap();
        match claim {
            Claim::Primary(new_primary) => {
                let (lock_path, info_path) = marker_paths("test", directory.path(), runtime.path());
                assert!(read_info(&info_path).is_some());
                drop(new_primary);
                assert!(
                    !info_path.exists(),
                    "new primary must remove its instance info marker on exit"
                );
                let lock_check = open_private_rw(&lock_path).unwrap();
                assert!(FileExt::try_lock(&lock_check).is_ok());
            }
            Claim::Secondary { activated: true } => {
                panic!("primary exited during activation; secondary must take the released lock");
            }
            Claim::Secondary { activated: false } => {
                panic!("secondary must either confirm recovery or become the new primary");
            }
            Claim::SkippedPreview => {
                panic!("writable test mode must not skip single-instance registration");
            }
        }
    }
}
