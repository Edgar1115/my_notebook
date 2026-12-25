use crate::secure_fs::{create_private_new, ensure_private_dir, open_private_rw};
use fs4::{FileExt, TryLockError};
use serde::{Deserialize, Serialize};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use uuid::Uuid;

const LOCK_PREFIX: &str = "desktodo-tauri-instance-v2";
const MAX_MESSAGE_BYTES: usize = 256;
const SOCKET_IO_TIMEOUT: Duration = Duration::from_millis(800);
const DEFAULT_CLAIM_TIMING: ClaimTiming = ClaimTiming {
    total: Duration::from_secs(3),
    attempt: Duration::from_millis(500),
    socket: Duration::from_millis(400),
};

#[derive(Clone, Copy, Debug)]
struct ClaimTiming {
    total: Duration,
    attempt: Duration,
    socket: Duration,
}

#[derive(Debug)]
pub enum Claim {
    Primary(InstanceGuard),
    Secondary { activated: bool },
}

/// Holds the per-(mode, data directory) primary marker. The lock file itself
/// stays in place after release: removing a locked file would let another
/// process create a fresh inode and acquire a second primary lock.
#[derive(Debug)]
pub struct InstanceGuard {
    stop: Arc<AtomicBool>,
    listener_thread: Option<JoinHandle<()>>,
    info_path: PathBuf,
    _lock_file: File,
}

impl InstanceGuard {
    fn release(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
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
fn read_limited_line<R: Read>(reader: &mut R, max_bytes: usize) -> io::Result<Option<String>> {
    let mut buffer: Vec<u8> = Vec::new();
    let mut chunk = [0u8; 64];
    loop {
        let read = reader.read(&mut chunk)?;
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

/// Claims the single-instance slot for one data mode and data directory.
/// Marker files live in a per-user private runtime directory; the first
/// process gets `Claim::Primary` and starts a loopback listener. A duplicate
/// launch connects with the ephemeral token from the private info file, asks
/// the primary to activate its existing window, and exits without opening a
/// second writable session. Each mode and canonical directory has its own key.
pub fn claim<F>(mode: &str, data_directory: &Path, on_activate: F) -> Result<Claim, String>
where
    F: Fn() + Send + Sync + 'static,
{
    let runtime_dir = crate::secure_fs::user_private_runtime_dir();
    claim_in_with(
        mode,
        data_directory,
        &runtime_dir,
        DEFAULT_CLAIM_TIMING,
        on_activate,
    )
}

fn claim_in_with<F>(
    mode: &str,
    data_directory: &Path,
    runtime_dir: &Path,
    timing: ClaimTiming,
    on_activate: F,
) -> Result<Claim, String>
where
    F: Fn() + Send + Sync + 'static,
{
    ensure_private_dir(runtime_dir).map_err(|error| format!("无法创建私有单实例目录：{error}"))?;
    let (lock_path, info_path) = marker_paths(mode, data_directory, runtime_dir);
    let lock_file =
        open_private_rw(&lock_path).map_err(|error| format!("无法打开单实例锁文件：{error}"))?;
    let deadline = Instant::now() + timing.total;
    loop {
        match FileExt::try_lock(&lock_file) {
            Ok(()) => return become_primary(&info_path, lock_file, on_activate),
            Err(TryLockError::WouldBlock) => {
                let now = Instant::now();
                if now >= deadline {
                    return Ok(Claim::Secondary { activated: false });
                }
                let attempt = timing.attempt.min(deadline.saturating_duration_since(now));
                if !attempt.is_zero() && notify_primary(&info_path, attempt, timing.socket) {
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
                    Duration::from_millis(30).min(deadline.saturating_duration_since(now)),
                );
            }
            Err(TryLockError::Error(error)) => {
                return Err(format!("无法检查单实例锁：{error}"));
            }
        }
    }
}

fn become_primary<F>(info_path: &Path, lock_file: File, on_activate: F) -> Result<Claim, String>
where
    F: Fn() + Send + Sync + 'static,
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
    let on_activate = Arc::new(on_activate);
    let expected_frame = format!("activate {token}");
    let info_path_for_thread = info_path.to_path_buf();
    let listener_thread = thread::Builder::new()
        .name("desktodo-single-instance".into())
        .spawn(move || {
            while !thread_stop.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((mut stream, _address)) => {
                        // Accepted sockets can inherit the listener's
                        // non-blocking flag on some platforms; force blocking
                        // mode before applying bounded read/write timeouts.
                        let _ = stream.set_nonblocking(false);
                        let _ = stream.set_read_timeout(Some(SOCKET_IO_TIMEOUT));
                        let _ = stream.set_write_timeout(Some(SOCKET_IO_TIMEOUT));
                        let response = match read_limited_line(&mut stream, MAX_MESSAGE_BYTES) {
                            Ok(Some(message)) if message == expected_frame => {
                                on_activate();
                                "ok"
                            }
                            _ => "denied",
                        };
                        let _ = stream.write_all(format!("{response}\n").as_bytes());
                        let _ = stream.flush();
                    }
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(15));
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
        listener_thread: Some(listener_thread),
        info_path: info_path_for_thread,
        _lock_file: lock_file,
    }))
}

fn notify_primary(info_path: &Path, attempt: Duration, socket_timeout: Duration) -> bool {
    let deadline = Instant::now() + attempt;
    loop {
        if let Some((token, port)) = read_info(info_path) {
            if send_activation(&token, port, socket_timeout) {
                return true;
            }
        }
        let now = Instant::now();
        if now >= deadline {
            return false;
        }
        thread::sleep(Duration::from_millis(40).min(deadline.saturating_duration_since(now)));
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

fn send_activation(token: &str, port: u16, timeout: Duration) -> bool {
    let address = SocketAddr::from(([127, 0, 0, 1], port));
    let Ok(mut stream) = TcpStream::connect_timeout(&address, timeout) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(timeout));
    let _ = stream.set_write_timeout(Some(timeout));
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
        read_limited_line(&mut stream, 64),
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
        total: Duration::from_secs(2),
        attempt: Duration::from_millis(250),
        socket: Duration::from_millis(180),
    };

    fn claim_in<F>(
        mode: &str,
        directory: &Path,
        runtime: &Path,
        on_activate: F,
    ) -> Result<Claim, String>
    where
        F: Fn() + Send + Sync + 'static,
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
        })
        .unwrap();
        assert!(matches!(first, Claim::Primary(_)));

        let second = claim_in("test", directory.path(), runtime.path(), || {}).unwrap();
        match second {
            Claim::Secondary { activated } => assert!(activated),
            Claim::Primary(_) => panic!("second claim must not become primary"),
        }
        assert_eq!(activations.load(Ordering::SeqCst), 1);

        let third = claim_in("test", directory.path(), runtime.path(), || {}).unwrap();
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

        let primary = claim_in("production", &first_dir, runtime.path(), || {}).unwrap();
        assert!(matches!(primary, Claim::Primary(_)));

        let other_mode = claim_in("test", &first_dir, runtime.path(), || {}).unwrap();
        assert!(matches!(other_mode, Claim::Primary(_)));
        let other_dir = claim_in("production", &second_dir, runtime.path(), || {}).unwrap();
        assert!(matches!(other_dir, Claim::Primary(_)));
        drop(other_mode);
        drop(other_dir);

        let spelled_differently = first_dir.join("..").join("first");
        let duplicate =
            claim_in("production", &spelled_differently, runtime.path(), || {}).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));

        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            let alias = root.path().join("alias-first");
            symlink(&first_dir, &alias).unwrap();
            let aliased = claim_in("production", &alias, runtime.path(), || {}).unwrap();
            assert!(matches!(aliased, Claim::Secondary { activated: true }));
        }

        drop(primary);
        let replacement = claim_in("production", &first_dir, runtime.path(), || {}).unwrap();
        assert!(matches!(replacement, Claim::Primary(_)));
        let duplicate = claim_in("production", &first_dir, runtime.path(), || {}).unwrap();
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
        let primary = claim_in("test", directory.path(), &runtime, move || {
            counter.fetch_add(1, Ordering::SeqCst);
        })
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

        let duplicate = claim_in("readonly", directory.path(), runtime.path(), || {}).unwrap();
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
        let primary = claim_in("demo", directory.path(), runtime.path(), || {}).unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let duplicate = claim_in("demo", directory.path(), runtime.path(), || {}).unwrap();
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
                        total: Duration::from_secs(3),
                        attempt: Duration::from_millis(200),
                        socket: Duration::from_millis(150),
                    },
                    move || {
                        activations.fetch_add(1, Ordering::SeqCst);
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
        assert_eq!(activations.load(Ordering::SeqCst), 5);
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
            || {},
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
                || {},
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
}
