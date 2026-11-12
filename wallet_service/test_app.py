"""Exercise pass creation with a temporary signing identity, never a real Apple key."""

import base64
import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
import uuid
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

import app


PASS_ID = "pass.com.yaroconsulting.qrpermanent"
TEAM_ID = "UK4UQCQ57G"


def signing_environment():
    now = datetime.now(timezone.utc)
    issuer_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    issuer_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Test WWDR")])
    issuer = (
        x509.CertificateBuilder().subject_name(issuer_name).issuer_name(issuer_name)
        .public_key(issuer_key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=1))
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .sign(issuer_key, hashes.SHA256())
    )
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    subject = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, "Test Pass"),
        x509.NameAttribute(NameOID.USER_ID, PASS_ID),
        x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME, TEAM_ID),
    ])
    cert = (
        x509.CertificateBuilder().subject_name(subject).issuer_name(issuer_name)
        .public_key(key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=1))
        .sign(issuer_key, hashes.SHA256())
    )
    return {
        "PASS_P12_BASE64": base64.b64encode(pkcs12.serialize_key_and_certificates(
            b"test", key, cert, [issuer], serialization.BestAvailableEncryption(b"test-only")
        )).decode(),
        "PASS_P12_PASSWORD": "test-only",
        "WWDR_PEM": issuer.public_bytes(serialization.Encoding.PEM).decode(),
        "PASS_TYPE_ID": PASS_ID,
        "APPLE_TEAM_ID": TEAM_ID,
    }


def request(payload, content_type="application/json"):
    body = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
    captured = {}

    def respond(status, headers):
        captured["status"] = status
        captured["headers"] = dict(headers)

    result = b"".join(app.application({
        "PATH_INFO": "/api/wallet/pass", "REQUEST_METHOD": "POST",
        "CONTENT_TYPE": content_type, "CONTENT_LENGTH": str(len(body)),
        "wsgi.input": io.BytesIO(body),
    }, respond))
    return captured["status"], captured["headers"], result


class WalletPassTests(unittest.TestCase):
    def setUp(self):
        app.identity.cache_clear()

    def tearDown(self):
        app.identity.cache_clear()

    def test_signed_pass_contains_exact_qr_payload_and_valid_signature(self):
        serial = str(uuid.uuid4())
        message = "WIFI:T:WPA;S:Café;P:example-test;;"
        payload = {"passType": "qrCode", "serialNumber": serial, "barcode": {
            "format": "PKBarcodeFormatQR", "message": message, "messageEncoding": "utf-8"}}
        with patch.dict(os.environ, signing_environment()):
            status, headers, result = request(payload)
            self.assertEqual(status, "200 OK")
            self.assertEqual(headers["Content-Type"], "application/vnd.apple.pkpass")
            with zipfile.ZipFile(io.BytesIO(result)) as archive:
                names = set(archive.namelist())
                self.assertEqual(names, {"pass.json", "manifest.json", "signature",
                                         "icon.png", "icon@2x.png", "icon@3x.png"})
                document = json.loads(archive.read("pass.json"))
                self.assertEqual(document["serialNumber"], serial)
                self.assertEqual(document["passTypeIdentifier"], PASS_ID)
                self.assertEqual(document["barcodes"][0]["message"], message)
                manifest = json.loads(archive.read("manifest.json"))
                self.assertEqual(manifest, {name: hashlib.sha1(archive.read(name)).hexdigest()
                                            for name in names - {"manifest.json", "signature"}})
                with tempfile.TemporaryDirectory() as directory:
                    path = Path(directory)
                    (path / "signature").write_bytes(archive.read("signature"))
                    (path / "manifest.json").write_bytes(archive.read("manifest.json"))
                    subprocess.run(["openssl", "cms", "-verify", "-binary", "-inform", "DER",
                                    "-in", str(path / "signature"), "-content", str(path / "manifest.json"),
                                    "-noverify", "-out", os.devnull], check=True, capture_output=True)

    def test_malformed_utf8_is_a_client_error(self):
        status, _, result = request(b"\xff")
        self.assertEqual(status, "400 Bad Request")
        self.assertEqual(json.loads(result)["error"]["code"], "INVALID_PAYLOAD")

    def test_wrong_team_never_signs(self):
        environment = signing_environment()
        environment["APPLE_TEAM_ID"] = "WRONGTEAM"
        with patch.dict(os.environ, environment):
            status, _, _ = request({"passType": "qrCode", "serialNumber": str(uuid.uuid4()),
                                    "barcode": {"format": "PKBarcodeFormatQR", "message": "https://example.com"}})
        self.assertEqual(status, "503 Service Unavailable")


if __name__ == "__main__":
    unittest.main()
