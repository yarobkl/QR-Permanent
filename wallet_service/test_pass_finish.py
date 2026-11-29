"""Synthetic local signing and dispatch tests. No Apple credentials, real QR content or network."""
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch
from zipfile import ZipFile

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID
from PIL import Image

from wallet_service.app import PASS_PALETTES, application, identity, parse_request

ROOT = Path(__file__).resolve().parents[1]
SERIAL = "a3811c52-07b5-4a9d-ab9e-f3fe8c760ff2"
PASS_ID = "pass.example.invalid.synthetic"
TEAM = "QA00000000"
RAW = {"passType": "qrCode", "serialNumber": SERIAL.upper(), "barcode": {
    "format": "PKBarcodeFormatQR", "message": "https://example.invalid/synthetic-wallet-qr", "messageEncoding": "utf-8"}}


def generate_fixture():
    now = datetime.now(timezone.utc)
    issuer_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    signer_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    issuer_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Synthetic Test Issuer")])
    signer_name = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, "Synthetic Wallet signer"),
        x509.NameAttribute(NameOID.USER_ID, PASS_ID),
        x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME, TEAM),
    ])
    def cert(subject, public_key, is_ca):
        return (x509.CertificateBuilder().subject_name(subject).issuer_name(issuer_name)
                .public_key(public_key).serial_number(x509.random_serial_number())
                .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=1))
                .add_extension(x509.BasicConstraints(ca=is_ca, path_length=None), critical=True)
                .sign(issuer_key, hashes.SHA256()))

    issuer = cert(issuer_name, issuer_key.public_key(), True)
    signer = cert(signer_name, signer_key.public_key(), False)
    password = b"synthetic-only"
    signing_bundle = pkcs12.serialize_key_and_certificates(
        b"demo", signer_key, signer, [], serialization.BestAvailableEncryption(password))
    return {"PASS_P12_BASE64": base64.b64encode(signing_bundle).decode(), "PASS_P12_PASSWORD": password.decode(),
            "PASS_TYPE_ID": PASS_ID, "APPLE_TEAM_ID": TEAM,
            "WWDR_PEM": issuer.public_bytes(serialization.Encoding.PEM).decode()}


def post(body):
    data = json.dumps(body).encode()
    response_headers = {}
    def start(status, headers):
        response_headers["status"] = status
        response_headers.update(headers)
    body = b"".join(application({"PATH_INFO": "/api/wallet/pass", "REQUEST_METHOD": "POST",
                                  "CONTENT_TYPE": "application/json", "CONTENT_LENGTH": str(len(data)),
                                  "wsgi.input": io.BytesIO(data)}, start))
    return response_headers, body


class WalletFinishTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.training = generate_fixture()

    def assert_valid_pass(self, request, finish):
        identity.cache_clear()
        try:
            with patch.dict(os.environ, self.training):
                response, body = post(request)
        finally:
            identity.cache_clear()
        self.assertEqual(response["status"], "200 OK")
        self.assertEqual(response["Cache-Control"], "no-store")
        self.assertEqual(response["Content-Type"], "application/vnd.apple.pkpass")
        with ZipFile(io.BytesIO(body)) as z:
            pass_json = json.loads(z.read("pass.json"))
            manifest = z.read("manifest.json")
            self.assertEqual(pass_json["passTypeIdentifier"], PASS_ID)
            self.assertEqual(pass_json["serialNumber"], SERIAL)
            self.assertEqual(pass_json["teamIdentifier"], TEAM)
            self.assertEqual(pass_json["backgroundColor"], PASS_PALETTES[finish][0])
            self.assertEqual(pass_json["labelColor"], PASS_PALETTES[finish][1])
            self.assertEqual(pass_json["foregroundColor"], "rgb(255,255,255)")
            self.assertEqual(pass_json["barcodes"], [RAW["barcode"]])
            self.assertIn("generic", pass_json)
            self.assertNotIn("posterGeneric", pass_json)
            self.assertNotIn("webServiceURL", pass_json)
            self.assertNotIn("authenticationToken", pass_json)
            names = set(z.namelist()) - {"manifest.json", "signature"}
            self.assertEqual(names, {"pass.json", "icon.png", "icon@2x.png", "icon@3x.png",
                                     "logo.png", "logo@2x.png", "logo@3x.png"})
            self.assertEqual(json.loads(manifest), {name: hashlib.sha1(z.read(name)).hexdigest() for name in names})
            for suffix, scale in (("", 1), ("@2x", 2), ("@3x", 3)):
                logo = Image.open(io.BytesIO(z.read(f"logo{suffix}.png")))
                self.assertEqual(logo.size, (29 * scale, 29 * scale))
            with tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp)
                (out / "issuer.pem").write_text(self.training["WWDR_PEM"])
                (out / "manifest.json").write_bytes(manifest)
                (out / "signature.der").write_bytes(z.read("signature"))
                good = subprocess.run([os.environ.get("OPENSSL_BIN", "openssl"), "cms", "-verify", "-binary", "-inform", "DER", "-in", "signature.der",
                                       "-content", "manifest.json", "-CAfile", "issuer.pem", "-purpose", "any"],
                                      cwd=out, capture_output=True)
                self.assertEqual(good.returncode, 0, good.stderr.decode())
                self.assertEqual(good.stdout, manifest)
            return pass_json

    def test_all_explicit_palettes_through_real_dispatch_and_signature(self):
        rendered = [self.assert_valid_pass({**RAW, "finish": finish}, finish) for finish in PASS_PALETTES]
        self.assertEqual(len({r["backgroundColor"] for r in rendered}), 4)

    def test_old_client_fallback_and_new_override(self):
        self.assertEqual(parse_request(json.dumps(RAW).encode())[2], "blue")
        self.assert_valid_pass(RAW, "blue")
        for unsupported in ("red", [], {}, 42, None):
            with self.subTest(unsupported=unsupported):
                response, _ = post({**RAW, "finish": unsupported})
                self.assertEqual(response["status"], "400 Bad Request")

    def test_wallet_transfer_has_a_single_explicit_confirmation_and_language_coverage(self):
        action = (ROOT / "QRPermanent/Views/QRCodeDetailView.swift").read_text().split("struct WalletAction: View", 1)[1]
        self.assertIn("WalletButton(action: { showingConsent = true }", action)
        self.assertEqual(action.count("await prepare()"), 1)
        self.assertRegex(action, r'\.confirmationDialog\("Ajouter à Apple Wallet",[^\n]+\{\s+Button\("Ajouter à Apple Wallet"\) \{ Task \{ await prepare\(\) \}\s+\}')
        self.assertIn('Button("Annuler", role: .cancel) {}', action)
        self.assertIn('JSONEncoder().encode(WalletPassRequest(serial: serial, payload: payload, finish: finish))', action)
        keys = ["Ajouter à Apple Wallet", "Annuler"] + re.findall(r'case \.[^:]+: return "([^"]+)"', action)
        self.assertEqual(len(keys), 5)
        for lang in ("fr", "en", "es", "pt-BR", "ar", "ln"):
            strings = (ROOT / f"QRPermanent/{lang}.lproj/Localizable.strings").read_text()
            for key in keys:
                self.assertIn(f'"{key}" = ', strings, (lang, key))

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler unavailable; run on Mac to verify the app encoder against signer")
    def test_actual_swift_app_request_to_signed_pass(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "wallet-wire-test"
            subprocess.run(["swiftc", str(ROOT / "QRPermanent/Services/WalletPassRequest.swift"),
                            str(ROOT / "qa/wallet/main.swift"), "-o", str(binary)], check=True)
            packets = json.loads(subprocess.check_output([str(binary)]))
            self.assertEqual([p["finish"] for p in packets], ["blue", "titanium", "matte-black", "green"])
            for packet in packets:
                self.assert_valid_pass(packet, packet["finish"])


if __name__ == "__main__":
    unittest.main()
