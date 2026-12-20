"""Add Cryptex1 support only to the disposable glide-pairing build tree."""
from hashlib import sha256
from pathlib import Path
import tarfile
from urllib.request import urlopen

project = Path(__file__).resolve().parents[1]
vendor = Path("Vendor")
crate = "idevice-0.1.68"
archive = vendor / f"{crate}.crate"
checksum = "f5d7799c8497cef60ddfd38f7d92e267b9fa5d0b18e7691d31041453007400ca"


def replace_once(path, before, after):
    source = path.read_text()
    if source.count(before) != 1:
        raise SystemExit(f"Unexpected source in {path}: {before}")
    path.write_text(source.replace(before, after))


# Keep Device Hub's patched pairing transport pinned. The newer, MIT-licensed
# client supplies only the missing Cryptex service and Apple's ticket protocol.
if not archive.exists() or sha256(archive.read_bytes()).hexdigest() != checksum:
    with urlopen(f"https://static.crates.io/crates/idevice/{crate}.crate", timeout=60) as response:
        data = response.read()
    if sha256(data).hexdigest() != checksum:
        raise SystemExit("Unexpected idevice archive checksum")
    archive.write_bytes(data)
with tarfile.open(archive) as source:
    source.extractall(vendor, filter="data")

# The upstream CLI uses HTTP. Require HTTPS and fixed origins in the app,
# including for personalization, and bound reads before parsing any response.
client = vendor / crate / "src"
# Backport jkcoxson/idevice@ded303b8. Image and nonce persistence are distinct.
replace_once(client / "services/cryptexd.rs",
             '"persistence": XPCObject::UInt64(request.nonce_persistence)',
             '"persistence": XPCObject::UInt64(request.persistence)')
replace_once(client / "tss.rs", "http://gs.apple.com/", "https://gs.apple.com/")
replace_once(client / "tss.rs", '''        debug!(
            "Sending TSS request: {}",
            crate::pretty_print_dictionary(&self.inner)
        );
        // The TSS controller is plain HTTP, so no TLS/crypto provider is needed.
''', "")
replace_once(client / "tss.rs", '        debug!("Apple responded with {res}");', "")
replace_once(client / "http.rs", "const MAX_REDIRECTS: usize = 10;", "const MAX_REDIRECTS: usize = 0;")
replace_once(client / "http.rs", "    let body = if chunked {", """
    if content_length.is_some_and(|n| n > 21_000_000) {
        return Err(IdeviceError::Http("Oversized response".into()));
    }
    let body = if chunked {""")
replace_once(client / "http.rs", "    buf.extend_from_slice(&tmp[..n]);", """
    if buf.len() + n > 22_000_000 {
        return Err(IdeviceError::Http("Oversized response".into()));
    }
    buf.extend_from_slice(&tmp[..n]);""")

ffi = Path("Rust/DeviceHubFFI")
replace_once(ffi / "Cargo.toml", "[dependencies]", f"""[dependencies]
ddi_client = {{ package = "idevice", path = "../../Vendor/{crate}", default-features = false, features = ["ring", "cryptexd"] }}
sha2 = "0.10" """.rstrip())
protocol = ffi / "src/protocol.rs"
replace_once(protocol, "    let snapshot = rsd_snapshot(&handshake, &operation.target)?;", """
    let mut snapshot = rsd_snapshot(&handshake, &operation.target)?;
    if matches!(operation.mode, RemoteMode::ScreenshotProbe)
        && developer_image::take_request(&operation.target.device_id)
        && !snapshot.screenshot_service_available
    {
        if !snapshot.operating_system_version.starts_with("27.") {
            return Err(developer_image_incompatible());
        }
        let mut cancel = cancellation.clone().ok_or_else(developer_image_unavailable)?;
        if *cancel.borrow() { return Ok(()); }
        let prepare = developer_image::prepare(&mut adapter, &mut handshake, rsd_port, &operation.target);
        handshake = tokio::select! {
            biased;
            _ = cancel.changed() => return Ok(()),
            result = tokio::time::timeout(Duration::from_secs(100), prepare) =>
                result.map_err(|_| developer_image_connection_failed())??,
        };
        snapshot = rsd_snapshot(&handshake, &operation.target)?;
    }""")
(ffi / "src/developer_image.rs").write_bytes((project / "Patches/developer-image.rs").read_bytes())
with protocol.open("a") as output:
    output.write('\ninclude!("developer_image.rs");\n')
