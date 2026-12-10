"""Extend the process-wide TLS root store with extra CA certificates.

The Lambda filesystem is read-only except /tmp, so the runtime's own bundle
cannot be edited. Instead this merges the runtime's default CA bundle with every
*.pem in EXTRA_CA_CERTS_DIR (e.g. a TLS inspection root CA) into /tmp and points
OpenSSL (SSL_CERT_FILE) and requests (REQUESTS_CA_BUNDLE) at it. Call install()
once at import time, before any HTTPS connection is made.
"""

import glob
import json
import logging
import os
import ssl

logger = logging.getLogger(__name__)

DEFAULT_BUNDLE_PATH = "/tmp/ca-bundle.pem"


def install(extra_dir=None, system_bundle=None, out_path=DEFAULT_BUNDLE_PATH):
    """Write the merged bundle and export it. Returns the number of extra CAs added."""
    extra_dir = extra_dir or os.environ.get("EXTRA_CA_CERTS_DIR")
    if not extra_dir:
        return 0

    extras = sorted(glob.glob(os.path.join(extra_dir, "*.pem")))
    if not extras:
        logger.warning(json.dumps({"msg": "trust_store: no *.pem files found", "dir": extra_dir}))
        return 0

    # openssl_cafile is the compiled-in default and is unaffected by SSL_CERT_FILE,
    # so a re-run never merges our own output into itself.
    system_bundle = system_bundle or ssl.get_default_verify_paths().openssl_cafile
    parts = []
    if system_bundle and os.path.isfile(system_bundle):
        with open(system_bundle, encoding="utf-8") as f:
            parts.append(f.read())
    else:
        logger.warning(json.dumps({"msg": "trust_store: system bundle not found", "path": system_bundle}))

    for path in extras:
        with open(path, encoding="utf-8") as f:
            parts.append(f.read())

    tmp_path = out_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        f.write("\n".join(p.strip() for p in parts) + "\n")
    os.replace(tmp_path, out_path)

    os.environ["SSL_CERT_FILE"] = out_path
    os.environ["REQUESTS_CA_BUNDLE"] = out_path

    effective = default_context_trusts(extras)
    log = logger.info if effective else logger.warning
    log(json.dumps({
        "msg": "trust_store: extra CAs added",
        "extra_cas": [os.path.basename(p) for p in extras],
        "system_bundle": system_bundle,
        "bundle": out_path,
        "default_context_trusts_extra_cas": effective,
    }))
    return len(extras)


def _cert_ids(ctx):
    return {(str(c.get("subject")), c.get("serialNumber")) for c in ctx.get_ca_certs()}


def default_context_trusts(cert_files):
    """True if ssl.create_default_context() (what urllib uses) trusts every given cert.

    OpenSSL honours SSL_CERT_FILE; LibreSSL (e.g. Apple's system Python) does not.
    """
    wanted = set()
    for path in cert_files:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.load_verify_locations(cafile=path)
        wanted |= _cert_ids(ctx)
    return wanted <= _cert_ids(ssl.create_default_context())
