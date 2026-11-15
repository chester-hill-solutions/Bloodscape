"""Generate a local, self-signed TLS identity for opt-in loopback fixtures."""

from pathlib import Path
import os
import shutil
import ssl
import subprocess
import tempfile
import threading


ROOT = Path(__file__).resolve().parent
DEFAULT_CACHE_DIR = ROOT / ".cache" / "fixture-tls"
TLS_CERT_NAME = "tls-cert.pem"
TLS_KEY_NAME = "tls-key.pem"

_lock = threading.Lock()


def ensure_fixture_tls(cache_dir=DEFAULT_CACHE_DIR):
    """Return a valid local certificate/key pair, generating it on demand.

    The private key remains in an ignored, mode-0700 cache directory and is
    mode 0600. The certificate is self-signed and is never added to any trust
    store. Callers should use it only for the explicit loopback test route.
    """
    cache_dir = Path(cache_dir)
    with _lock:
        _ensure_private_directory(cache_dir)
        cert_path = cache_dir / TLS_CERT_NAME
        key_path = cache_dir / TLS_KEY_NAME
        if _pair_is_valid(cert_path, key_path):
            os.chmod(key_path, 0o600)
            return cert_path, key_path

        openssl = shutil.which("openssl")
        if not openssl:
            raise RuntimeError("openssl is required to create the local TLS fixture")

        with tempfile.TemporaryDirectory(prefix="fixture-tls-", dir=cache_dir) as temporary:
            staging = Path(temporary)
            staged_cert = staging / TLS_CERT_NAME
            staged_key = staging / TLS_KEY_NAME
            config = staging / "openssl.cnf"
            config.write_text(
                """[req]
distinguished_name = dn
prompt = no
x509_extensions = server_ext

[dn]
CN = localhost

[server_ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[alt_names]
DNS.1 = localhost
IP.1 = 127.0.0.1
""",
                encoding="ascii",
            )
            result = subprocess.run(
                [
                    openssl,
                    "req",
                    "-x509",
                    "-newkey",
                    "rsa:2048",
                    "-nodes",
                    "-sha256",
                    "-days",
                    "30",
                    "-config",
                    str(config),
                    "-keyout",
                    str(staged_key),
                    "-out",
                    str(staged_cert),
                ],
                check=False,
                capture_output=True,
                text=True,
                timeout=30,
            )
            if result.returncode != 0:
                raise RuntimeError(f"openssl fixture certificate generation failed: {result.stderr.strip()}")
            os.chmod(staged_key, 0o600)
            os.chmod(staged_cert, 0o644)
            if not _pair_is_valid(staged_cert, staged_key):
                raise RuntimeError("openssl generated an invalid fixture TLS pair")
            os.replace(staged_key, key_path)
            os.replace(staged_cert, cert_path)
        _ensure_private_directory(cache_dir)
        os.chmod(key_path, 0o600)
        return cert_path, key_path


def _ensure_private_directory(path):
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    if path.is_symlink() or not path.is_dir():
        raise RuntimeError(f"fixture TLS cache is not a real directory: {path}")
    os.chmod(path, 0o700)


def _pair_is_valid(cert_path, key_path):
    if not cert_path.is_file() or cert_path.is_symlink() or not key_path.is_file() or key_path.is_symlink():
        return False
    try:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certfile=cert_path, keyfile=key_path)
    except (OSError, ssl.SSLError):
        return False
    return True
