"""Call ipinfo.io and log the egress identity and whether TLS was inspected. Standard library only."""

import http.client
import json
import logging
import os
import ssl
from urllib.parse import urlsplit

import tls_inspection
import trust_store

logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Trust extra CAs (e.g. the TLS inspection root) before any HTTPS connection.
trust_store.install()

TARGET_URL = os.environ.get("TARGET_URL", "https://ipinfo.io/json")
TIMEOUT_SECONDS = 5

# Built once per cold start, after trust_store.install() has set SSL_CERT_FILE.
SSL_CONTEXT = ssl.create_default_context()
INSPECTION_CAS = tls_inspection.load_inspection_cas()
CA_NAMES = tls_inspection.ca_names(SSL_CONTEXT)


def fetch(url, context, inspection_cas, names):
    """GET a JSON URL over HTTPS. Returns (body, tls) where tls describes the connection's chain."""
    parts = urlsplit(url)
    if parts.scheme != "https":
        raise ValueError(f"TARGET_URL must be https: {url}")
    path = (parts.path or "/") + (f"?{parts.query}" if parts.query else "")

    conn = http.client.HTTPSConnection(parts.hostname, parts.port or 443, timeout=TIMEOUT_SECONDS, context=context)
    try:
        conn.connect()
        try:
            tls = tls_inspection.inspect(conn.sock, inspection_cas, names)
        except Exception as exc:  # detection must never break the call itself
            logger.warning(json.dumps({"msg": "tls inspection check failed", "error": repr(exc)}))
            tls = {"ssl_inspection": None, "tls": None}

        conn.request("GET", path, headers={"Accept": "application/json", "User-Agent": "ipinfo-logger-lambda"})
        response = conn.getresponse()
        data = response.read()
        if response.status >= 400:
            raise RuntimeError(f"HTTP {response.status} {response.reason}")
        return json.loads(data.decode("utf-8")), tls
    finally:
        conn.close()


def lambda_handler(event, context):
    try:
        body, tls = fetch(TARGET_URL, SSL_CONTEXT, INSPECTION_CAS, CA_NAMES)
    except Exception as exc:
        logger.error(json.dumps({"msg": "ipinfo call failed", "url": TARGET_URL, "error": repr(exc)}))
        raise

    summary = {k: body.get(k) for k in ("ip", "city", "region", "country", "org")}
    logger.info(json.dumps({"msg": "ipinfo", **summary, **tls, "raw": body}))
    return {**summary, "ssl_inspection": tls["ssl_inspection"]}
