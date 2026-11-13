"""WSGI endpoint. The hosting proxy supplies TLS and rate limiting."""
import base64
import hashlib
import io
import json
import os
import uuid
import zipfile
from datetime import datetime, timezone
from functools import lru_cache

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.serialization import pkcs7, pkcs12
from cryptography.x509.oid import NameOID
from PIL import Image, ImageDraw


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()


@lru_cache(maxsize=1)
def identity():
    key, cert, _ = pkcs12.load_key_and_certificates(
        base64.b64decode(os.environ["PASS_P12_BASE64"], validate=True),
        os.environ["PASS_P12_PASSWORD"].encode())
    issuer = x509.load_pem_x509_certificate(os.environ["WWDR_PEM"].encode())
    cert.verify_directly_issued_by(issuer)
    pass_id, team = os.environ["PASS_TYPE_ID"], os.environ["APPLE_TEAM_ID"]
    for oid, expected in [(NameOID.USER_ID, pass_id), (NameOID.ORGANIZATIONAL_UNIT_NAME, team)]:
        if [a.value for a in cert.subject.get_attributes_for_oid(oid)] != [expected]:
            raise ValueError("Certificate identity mismatch")
    if key.public_key().public_numbers() != cert.public_key().public_numbers():
        raise ValueError("Key mismatch")
    return key, cert, issuer, pass_id, team


@lru_cache(maxsize=3)
def icon(scale):
    image = Image.new("RGB", (29 * scale, 29 * scale), "#213346")
    pen = ImageDraw.Draw(image)
    for x, y in [(3, 3), (16, 3), (3, 16), (19, 19)]:
        pen.rectangle((x*scale, y*scale, (x+8)*scale-1, (y+8)*scale-1),
                      outline="white", width=2*scale)
    buf = io.BytesIO()
    image.save(buf, format="PNG")
    return buf.getvalue()


def parse_request(body):
    req = json.loads(body.decode("utf-8"))
    if not isinstance(req, dict) or req.get("passType") != "qrCode":
        raise ValueError()
    barcode = req["barcode"]
    if barcode["format"] != "PKBarcodeFormatQR":
        raise ValueError()
    message = barcode["message"]
    encoding = barcode.get("messageEncoding", "utf-8").lower()
    if encoding not in ("utf-8", "iso-8859-1") or not isinstance(message, str):
        raise ValueError()
    if not message.strip() or len(message.encode(encoding)) > 2000 or "\x00" in message:
        raise ValueError()
    serial = str(uuid.UUID(req["serialNumber"]))
    return serial, {"format": "PKBarcodeFormatQR", "message": message,
                    "messageEncoding": encoding}


def make_pass(serial, barcode):
    key, cert, issuer, pass_id, team = identity()
    now = datetime.now(timezone.utc)
    if any(not (c.not_valid_before_utc <= now <= c.not_valid_after_utc) for c in (cert, issuer)):
        raise ValueError("Certificate expired or not yet valid")
    document = {"formatVersion": 1, "organizationName": "QR Permanent",
                "description": "QR Code permanent", "logoText": "QR Permanent",
                "serialNumber": serial, "passTypeIdentifier": pass_id,
                "teamIdentifier": team, "backgroundColor": "rgb(33,51,70)",
                "foregroundColor": "rgb(255,255,255)", "labelColor": "rgb(205,220,235)",
                "generic": {"primaryFields": [{"key": "message", "label": "VOTRE QR CODE",
                                                  "value": "Toujours à portée de main"}]},
                "barcodes": [barcode]}
    files = {"pass.json": encode(document), "icon.png": icon(1),
             "icon@2x.png": icon(2), "icon@3x.png": icon(3)}
    manifest = encode({name: hashlib.sha1(data).hexdigest() for name, data in files.items()})
    files["manifest.json"] = manifest
    files["signature"] = (pkcs7.PKCS7SignatureBuilder().set_data(manifest)
                          .add_signer(cert, key, hashes.SHA256()).add_certificate(issuer)
                          .sign(serialization.Encoding.DER, [pkcs7.PKCS7Options.DetachedSignature,
                                                            pkcs7.PKCS7Options.Binary]))
    result = io.BytesIO()
    with zipfile.ZipFile(result, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in files.items():
            archive.writestr(name, data)
    return result.getvalue()


def application(env, start_response):
    def reply(status, data, mime="application/json", extra=()):
        start_response(status, [("Content-Type", mime), ("Content-Length", str(len(data))),
                                ("Cache-Control", "no-store"), *extra])
        return [data]

    def error(status, code):
        return reply(status, encode({"error": {"code": code}}))

    if env["PATH_INFO"] == "/health":
        if env["REQUEST_METHOD"] != "GET":
            return error("405 Method Not Allowed", "METHOD_NOT_ALLOWED")
        return reply("200 OK", encode({"status": "ok"}))
    if env["PATH_INFO"] != "/api/wallet/pass":
        return error("404 Not Found", "NOT_FOUND")
    if env["REQUEST_METHOD"] != "POST":
        return error("405 Method Not Allowed", "METHOD_NOT_ALLOWED")
    if env.get("CONTENT_TYPE", "").split(";")[0].strip().lower() != "application/json":
        return error("415 Unsupported Media Type", "JSON_REQUIRED")
    try:
        length = int(env.get("CONTENT_LENGTH") or 0)
        if length > 16384:
            return error("413 Payload Too Large", "PAYLOAD_TOO_LARGE")
        if length <= 0:
            raise ValueError()
        serial, barcode = parse_request(env["wsgi.input"].read(length))
    except (KeyError, TypeError, ValueError, AttributeError, RecursionError):
        return error("400 Bad Request", "INVALID_PAYLOAD")
    try:
        data = make_pass(serial, barcode)
    except Exception:
        return error("503 Service Unavailable", "SIGNING_SERVICE_UNAVAILABLE")
    return reply("200 OK", data, "application/vnd.apple.pkpass",
                 [("Content-Disposition", 'attachment; filename="qr-permanent.pkpass"')])
