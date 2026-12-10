"""Unit tests for src/trust_store.py. Run from examples/ipinfo-logger:

    python3 -m unittest discover -s tests -v
"""

import os
import re
import ssl
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "src"))

import trust_store  # noqa: E402

CERT_FILE = os.path.join(HERE, "..", "certs", "zscaler-root-ca.crt")
PEM_RE = re.compile(r"-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\s]+-----END CERTIFICATE-----")


def zscaler_pem():
    with open(CERT_FILE, encoding="utf-8") as f:
        return PEM_RE.search(f.read()).group(0) + "\n"


def subjects(cafile):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cafile=cafile)
    return [dict(x[0] for x in c["subject"]).get("commonName") for c in ctx.get_ca_certs()]


class TrustStoreTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.saved_env = {k: os.environ.get(k) for k in ("SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "EXTRA_CA_CERTS_DIR")}
        os.environ.pop("EXTRA_CA_CERTS_DIR", None)

        # Fake "system" bundle: whatever CA bundle this machine's Python uses.
        self.system = ssl.get_default_verify_paths().openssl_cafile
        if not (self.system and os.path.isfile(self.system)):
            import certifi  # fall back on machines without a system bundle file
            self.system = certifi.where()

        self.certs = os.path.join(self.tmp, "certs")
        os.makedirs(self.certs)
        with open(os.path.join(self.certs, "zscaler-root-ca.pem"), "w", encoding="utf-8") as f:
            f.write(zscaler_pem())
        self.out = os.path.join(self.tmp, "ca-bundle.pem")

    def tearDown(self):
        for k, v in self.saved_env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v

    def test_noop_without_env(self):
        self.assertEqual(trust_store.install(out_path=self.out), 0)
        self.assertFalse(os.path.exists(self.out))

    def test_merges_system_and_extra(self):
        added = trust_store.install(extra_dir=self.certs, system_bundle=self.system, out_path=self.out)
        self.assertEqual(added, 1)
        names = subjects(self.out)
        self.assertIn("Zscaler Root CA", names)
        self.assertGreater(len(names), 10, "system roots must be kept")
        self.assertEqual(os.environ["SSL_CERT_FILE"], self.out)
        self.assertEqual(os.environ["REQUESTS_CA_BUNDLE"], self.out)

    @unittest.skipIf(ssl.OPENSSL_VERSION.startswith("LibreSSL"),
                     "LibreSSL ignores SSL_CERT_FILE; the Lambda runtime uses OpenSSL")
    def test_default_context_uses_bundle(self):
        trust_store.install(extra_dir=self.certs, system_bundle=self.system, out_path=self.out)
        ctx = ssl.create_default_context()
        names = [dict(x[0] for x in c["subject"]).get("commonName") for c in ctx.get_ca_certs()]
        self.assertIn("Zscaler Root CA", names)
        self.assertTrue(trust_store.default_context_trusts([os.path.join(self.certs, "zscaler-root-ca.pem")]))

    def test_reads_dir_from_env(self):
        os.environ["EXTRA_CA_CERTS_DIR"] = self.certs
        self.assertEqual(trust_store.install(system_bundle=self.system, out_path=self.out), 1)


if __name__ == "__main__":
    unittest.main()
