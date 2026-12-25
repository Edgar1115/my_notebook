use fs4::{FileExt, TryLockError};
use serde::{Deserialize, Serialize};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use uuid::Uuid;

const LOCK_PREFIX: &str = "desktodo-tauri-instance-v1";
const INFO_RETRY_TIMEOUT: Duration = Duration::from_secs(2);
const INFO_POLL_INTERVAL: Duration = Duration::from_millis(40);
const SOCKET_TIMEOUT: Duration = Duration::from_millis(800);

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

fn marker_paths(mode: &str, data_directory: &Path) -> (PathBuf, PathBuf) {
    let hash = fnv1a64(instance_key(mode, data_directory).as_bytes());
    let directory = std::env::temp_dir();
    (
        directory.join(format!("{LOCK_PREFIX}-{hash:016x}.lock")),
        directory.join(format!("{LOCK_PREFIX}-{hash:016x}.json")),
    )
}

fn write_info_atomic(path: &Path, info: &InstanceInfo) -> io::Result<()> {
    let bytes = serde_json::to_vec(info).map_err(io::Error::other)?;
    let temp = path.with_extension(format!("json.tmp-{}", Uuid::new_v4().simple()));
    let write_result = (|| -> io::Result<()> {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp)?;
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

/// Claims the single-instance slot for one data mode and data directory.
/// The first process gets `Claim::Primary` and starts a loopback listener.
/// A duplicate launch connects to that listener with the ephemeral token from
/// the info file, asks the primary to activate its existing window, and gets
/// `Claim::Secondary` so it can exit without opening a second writable session.
/// Each mode (production/demo/test/readonly) and directory has its own key.
pub fn claim<F>(mode: &str, data_directory: &Path, on_activate: F) -> Result<Claim, String>
where
    F: Fn() + Send + Sync + 'static,
{
    let (lock_path, info_path) = marker_paths(mode, data_directory);
    let lock_file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&lock_path)
        .map_err(|error| format!("无法创建单实例锁文件：{error}"))?;
    match FileExt::try_lock(&lock_file) {
        Ok(()) => {
            let listener = TcpListener::bind(("127.0.0.1", 0))
                .map_err(|error| format!("无法启动单实例监听：{error}"))?;
            let port = listener
                .local_addr()
                .map_err(|error| format!("无法读取单实例监听地址：{error}"))?
                .port();
            let token = Uuid::new_v4().simple().to_string();
            write_info_atomic(
                &info_path,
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
            let listener_thread = thread::Builder::new()
                .name("desktodo-single-instance".into())
                .spawn(move || {
                    while !thread_stop.load(Ordering::SeqCst) {
                        match listener.accept() {
                            Ok((mut stream, _address)) => {
                                let _ = stream.set_read_timeout(Some(SOCKET_TIMEOUT));
                                let _ = stream.set_write_timeout(Some(SOCKET_TIMEOUT));
                                let mut buffer = [0u8; 128];
                                let read = stream.read(&mut buffer).unwrap_or(0);
                                let received =
                                    String::from_utf8_lossy(&buffer[..read]).trim().to_string();
                                if received == token {
                                    on_activate();
                                    let _ = stream.write_all(b"ok\n");
                                    let _ = stream.flush();
                                } else {
                                    let _ = stream.write_all(b"denied\n");
                                    let _ = stream.flush();
                                }
                            }
                            Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                                thread::sleep(Duration::from_millis(15));
                            }
                            Err(_) => thread::sleep(Duration::from_millis(40)),
                        }
                    }
                })
                .map_err(|error| format!("无法启动单实例监听线程：{error}"))?;
            Ok(Claim::Primary(InstanceGuard {
                stop,
                listener_thread: Some(listener_thread),
                info_path,
                _lock_file: lock_file,
            }))
        }
        Err(TryLockError::WouldBlock) => {
            let activated = notify_primary(&info_path);
            Ok(Claim::Secondary { activated })
        }
        Err(TryLockError::Error(error)) => Err(format!("无法检查单实例锁：{error}")),
    }
}

fn notify_primary(info_path: &Path) -> bool {
    let deadline = Instant::now() + INFO_RETRY_TIMEOUT;
    loop {
        if let Some((token, port)) = read_info(info_path) {
            if send_activation(token, port) {
                return true;
            }
        }
        if Instant::now() >= deadline {
            return false;
        }
        thread::sleep(INFO_POLL_INTERVAL);
    }
}

fn read_info(path: &Path) -> Option<(String, u16)> {
    let bytes = fs::read(path).ok()?;
    let info: InstanceInfo = serde_json::from_slice(&bytes).ok()?;
    if info.token.is_empty() || info.port == 0 {
        return None;
    }
    Some((info.token, info.port))
}

fn send_activation(token: String, port: u16) -> bool {
    let address = SocketAddr::from(([127, 0, 0, 1], port));
    let Ok(mut stream) = TcpStream::connect_timeout(&address, SOCKET_TIMEOUT) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(SOCKET_TIMEOUT));
    let _ = stream.set_write_timeout(Some(SOCKET_TIMEOUT));
    if stream.write_all(format!("{token}\n").as_bytes()).is_err() {
        return false;
    }
    let _ = stream.flush();
    let mut response = [0u8; 32];
    let Ok(read) = stream.read(&mut response) else {
        return false;
    };
    String::from_utf8_lossy(&response[..read]).trim() == "ok"
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;
    use std::sync::Mutex;

    // The tests share the process temp directory; the mutex serializes tests
    // that intentionally reuse the same directory identity.
    static TEST_SERIAL: Mutex<()> = Mutex::new(());

    #[test]
    fn second_claim_activates_primary_and_never_becomes_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let first_counter = Arc::clone(&activations);
        let first = claim("test", directory.path(), move || {
            first_counter.fetch_add(1, Ordering::SeqCst);
        })
        .unwrap();
        assert!(matches!(first, Claim::Primary(_)));

        let second = claim("test", directory.path(), || {}).unwrap();
        match second {
            Claim::Secondary { activated } => assert!(activated),
            Claim::Primary(_) => panic!("second claim must not become primary"),
        }
        assert_eq!(activations.load(Ordering::SeqCst), 1);

        // A third launch still reaches the original primary.
        let third = claim("test", directory.path(), || {}).unwrap();
        assert!(matches!(third, Claim::Secondary { activated: true }));
        assert_eq!(activations.load(Ordering::SeqCst), 2);
        drop(first);
    }

    #[test]
    fn modes_and_directories_are_isolated_and_release_allows_new_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let root = tempfile::tempdir().unwrap();
        let first_dir = root.path().join("first");
        let second_dir = root.path().join("second");
        fs::create_dir_all(&first_dir).unwrap();
        fs::create_dir_all(&second_dir).unwrap();

        let primary = claim("production", &first_dir, || {}).unwrap();
        assert!(matches!(primary, Claim::Primary(_)));

        // Different mode with the same directory is isolated.
        let other_mode = claim("test", &first_dir, || {}).unwrap();
        assert!(matches!(other_mode, Claim::Primary(_)));
        // Same mode with a different directory is isolated.
        let other_dir = claim("production", &second_dir, || {}).unwrap();
        assert!(matches!(other_dir, Claim::Primary(_)));
        drop(other_mode);
        drop(other_dir);

        // Path spelling with `..` resolves to the same instance key.
        let spelled_differently = first_dir.join("..").join("first");
        let duplicate = claim("production", &spelled_differently, || {}).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));

        drop(primary);
        let replacement = claim("production", &first_dir, || {}).unwrap();
        assert!(matches!(replacement, Claim::Primary(_)));
        let duplicate = claim("production", &first_dir, || {}).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));
    }

    #[test]
    fn wrong_token_is_rejected_and_does_not_activate_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let activations = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&activations);
        let primary = claim("readonly", directory.path(), move || {
            counter.fetch_add(1, Ordering::SeqCst);
        })
        .unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let (_, info_path) = marker_paths("readonly", directory.path());
        let (real_token, port) = read_info(&info_path).expect("primary info file");
        assert!(!real_token.is_empty());

        let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(1)))
            .unwrap();
        stream.write_all(b"wrong-token\n").unwrap();
        let mut response = [0u8; 16];
        let read = stream.read(&mut response).unwrap();
        assert_eq!(String::from_utf8_lossy(&response[..read]).trim(), "denied");
        assert_eq!(activations.load(Ordering::SeqCst), 0);

        let duplicate = claim("readonly", directory.path(), || {}).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));
        assert_eq!(activations.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn stale_info_without_a_lock_does_not_block_a_new_primary() {
        let _serial = TEST_SERIAL
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let directory = tempfile::tempdir().unwrap();
        let (_, info_path) = marker_paths("demo", directory.path());
        fs::write(&info_path, br#"{"token":"stale","port":9}"#).unwrap();
        let primary = claim("demo", directory.path(), || {}).unwrap();
        assert!(matches!(primary, Claim::Primary(_)));
        let duplicate = claim("demo", directory.path(), || {}).unwrap();
        assert!(matches!(duplicate, Claim::Secondary { activated: true }));
    }
}
