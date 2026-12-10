"""Call ipinfo.io and log the egress identity. Standard library only."""

import json
import logging
import os
import urllib.request

import trust_store

logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Trust extra CAs (e.g. the TLS inspection root) before any HTTPS connection.
trust_store.install()

TARGET_URL = os.environ.get("TARGET_URL", "https://ipinfo.io/json")
TIMEOUT_SECONDS = 5


def lambda_handler(event, context):
    request = urllib.request.Request(
        TARGET_URL,
        headers={"Accept": "application/json", "User-Agent": "ipinfo-logger-lambda"},
    )
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response:
            body = json.loads(response.read().decode("utf-8"))
    except Exception as exc:
        logger.error(json.dumps({"msg": "ipinfo call failed", "url": TARGET_URL, "error": repr(exc)}))
        raise

    summary = {k: body.get(k) for k in ("ip", "city", "region", "country", "org")}
    logger.info(json.dumps({"msg": "ipinfo", **summary, "raw": body}))
    return summary
