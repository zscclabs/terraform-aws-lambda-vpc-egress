"""Detect TLS inspection from the certificate chain of a live connection.

A connection is inspected when the chain OpenSSL verified ends at (or contains)
one of the extra CAs packaged with the function (EXTRA_CA_CERTS_DIR/*.pem, e.g.
the Zscaler root CA). Certificates are matched by SHA-256 fingerprint, not by
name. Needs Python 3.13+ for SSLSocket.get_verified_chain(). Standard library only.
"""

import glob
import hashlib
import os
import re
import ssl

PEM_RE = re.compile(r"-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\s]+?-----END CERTIFICATE-----")


def sha256(der):
    return hashlib.sha256(der).hexdigest()


def load_inspection_cas(extra_dir=None):
    """Return {sha256: name} for every certificate in <extra_dir>/*.pem.

    The name is the file name without its extension (zscaler-root-ca.pem -> zscaler-root-ca).
    Without a directory (EXTRA_CA_CERTS_DIR unset) nothing can be detected and {} is returned.
    """
    extra_dir = extra_dir or os.environ.get("EXTRA_CA_CERTS_DIR")
    cas = {}
    if not extra_dir:
        return cas
    for path in sorted(glob.glob(os.path.join(extra_dir, "*.pem"))):
        name = os.path.splitext(os.path.basename(path))[0]
        with open(path, encoding="utf-8") as f:
            for pem in PEM_RE.findall(f.read()):
                cas[sha256(ssl.PEM_cert_to_DER_cert(pem))] = name
    return cas


def _name(rdns):
    """Common name (or organization) from a getpeercert()/get_ca_certs() subject or issuer."""
    attrs = dict(attr for rdn in rdns or () for attr in rdn)
    name = attrs.get("commonName") or attrs.get("organizationName")
    return name.strip() if name else None  # Zscaler pads some names with a trailing space


def ca_names(context):
    """Return {sha256: name} for every CA loaded in an SSLContext's trust store."""
    ders = context.get_ca_certs(binary_form=True)
    infos = context.get_ca_certs()
    return {sha256(der): _name(info.get("subject")) for der, info in zip(ders, infos)}


def inspect(sock, inspection_cas, names=None):
    """Describe the verified chain of a connected SSLSocket.

    Returns {"ssl_inspection": bool, "tls": {...}} ready to merge into a log line.
    """
    chain = sock.get_verified_chain()
    fingerprints = [sha256(der) for der in chain]
    inspected_by = next((inspection_cas[fp] for fp in fingerprints if fp in inspection_cas), None)
    root_fp = fingerprints[-1] if fingerprints else None
    names = ca_names(sock.context) if names is None else names
    leaf = sock.getpeercert() or {}
    return {
        "ssl_inspection": inspected_by is not None,
        "tls": {
            "inspected_by": inspected_by,
            "leaf_issuer": _name(leaf.get("issuer")),
            "root": names.get(root_fp),
            "root_sha256": root_fp,
            "chain_length": len(chain),
            "version": sock.version(),
        },
    }
