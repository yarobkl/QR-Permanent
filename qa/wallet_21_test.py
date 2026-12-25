import hashlib
import io
import json
import unittest
import zipfile
from datetime import datetime, timedelta, timezone
from unittest.mock import patch
from cryptography import x509
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs7
from cryptography.x509.oid import NameOID
from PIL import Image
from wallet_service.app import application, make_pass, parse_request, pass_assets, CATEGORY_LABELS, CARD_PALETTES

SERIAL = '8d600127-33dd-4170-990b-9301aebab410'
BARCODE = dict(format="PKBarcodeFormatQR", message="https://example.com/qr", messageEncoding="utf-8")

class Wallet21Test(unittest.TestCase):
    def manifest(self, **fields):
        raw = dict(passType="qrCode", barcode=BARCODE, serialNumber=SERIAL, finish="titanium", **fields)
        serial, barcode, finish, title = parse_request(json.dumps(raw).encode())
        return json.loads(pass_assets(serial, barcode, finish, "pass.example.qr", "ABCDE12345", title)["pass.json"])

    def test_existing_client_keeps_generic_only(self):
        manifest = self.manifest()
        self.assertNotIn("posterGeneric", manifest)
        self.assertEqual(manifest["generic"]["primaryFields"][0]["value"], "Votre QR Code")

    def test_named_poster_has_same_serial_and_qr_as_generic(self):
        old = self.manifest()
        new = self.manifest(title="Mon café")
        self.assertEqual(old["barcodes"], new["barcodes"])
        self.assertEqual(old["serialNumber"], new["serialNumber"])
        self.assertEqual(new["posterGeneric"]["primaryFields"][0]["value"], "Mon café")
        self.assertEqual(new["generic"]["primaryFields"][0]["value"], "Mon café")

    def test_title_is_bounded_and_invalid_types_are_rejected(self):
        self.assertEqual(len(self.manifest(title="X" * 150)["posterGeneric"]["primaryFields"][0]["value"]), 80)
        with self.assertRaises(ValueError):
            self.manifest(title=["invalid"])
        with self.assertRaises(ValueError):
            self.manifest(title="bad\x00title")

class WalletCategoryTest(unittest.TestCase):
    def request(self, **fields):
        raw = dict(passType="qrCode", barcode=BARCODE, serialNumber=SERIAL, finish="titanium")
        raw.update(fields)
        return json.dumps(raw, ensure_ascii=False).encode()

    def assets(self, **fields):
        serial, barcode, finish, title, category, label = parse_request(
            self.request(**fields), include_category=True)
        return pass_assets(serial, barcode, finish, "pass.example.qr", "ABCDE12345",
                           title, category, label)

    def test_legacy_manifests_are_byte_identical(self):
        for fields, expected in (
            ({}, "55713b266d3b99fce6fe7d2d266735c88e3429c98cbd15247e12c5adf5682f62"),
            ({"title": "Mon café"}, "c291aca37c9465af497773b085a9ed94fc1ad47fe30fbcd9f803399521144775"),
            ({"title": ""}, "2e12b66c161233427d1e52519a93a9ecaecee7cb0e97cc5ce6b8427090afc644"),
        ):
            with self.subTest(fields=fields):
                assets = self.assets(**fields)
                self.assertEqual(hashlib.sha256(assets["pass.json"]).hexdigest(), expected)
                self.assertEqual(set(assets), {"pass.json", *(f"{name}{suffix}.png" for name in
                    ("icon", "logo") for suffix in ("", "@2x", "@3x"))})

    def test_all_category_finish_combinations(self):
        for category, label in CATEGORY_LABELS.items():
            for finish in CARD_PALETTES:
                with self.subTest(category=category, finish=finish):
                    assets = self.assets(category=category, finish=finish, title="Example QR")
                    doc = json.loads(assets["pass.json"])
                    self.assertEqual(doc["generic"], doc["posterGeneric"])
                    self.assertEqual(doc["generic"]["headerFields"][0]["value"], "Example QR")
                    self.assertEqual(doc["generic"]["primaryFields"][0]["label"], label)
                    self.assertEqual(doc["generic"]["primaryFields"][0]["value"], "Example QR")
                    self.assertEqual(doc["serialNumber"], SERIAL)
                    self.assertEqual(doc["barcodes"], [BARCODE])
                    self.assertFalse(set(doc) & {"storeCard", "boardingPass", "eventTicket", "coupon", "nfc"})
                    self.assertEqual(len(assets), 16)
                    self.assertLess(sum(map(len, assets.values())), 500_000)
                    for name, dimensions in {"icon": (38, 38), "logo": (50, 50),
                            "primaryLogo": (30, 30), "thumbnail": (90, 90),
                            "artwork": (358, 448)}.items():
                        for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
                            with Image.open(io.BytesIO(assets[f"{name}{suffix}.png"])) as img:
                                self.assertEqual(img.size, tuple(n * scale for n in dimensions))
                                img.verify()

    def test_private_payload_is_unchanged_and_not_in_art(self):
        private = {"format": "PKBarcodeFormatQR",
                   "message": r"WIFI:T:WPA;S:Café fictif;P:synthetic-secret;H:false;;",
                   "messageEncoding": "iso-8859-1"}
        first = self.assets(category="wifi", title="Invités", barcode=private)
        second = self.assets(category="wifi", title="Different", barcode=BARCODE)
        pass_doc = json.loads(first["pass.json"])
        self.assertEqual(pass_doc.pop("barcodes"), [private])
        self.assertNotIn("synthetic-secret", json.dumps(pass_doc))
        self.assertNotIn("Café fictif", json.dumps(pass_doc))
        self.assertEqual({k:v for k,v in first.items() if k != "pass.json"},
                         {k:v for k,v in second.items() if k != "pass.json"})
        self.assertNotEqual(first["thumbnail.png"], self.assets(category="link")["thumbnail.png"])
        self.assertNotEqual(first["artwork.png"], self.assets(category="businessCard")["artwork.png"])

    def test_category_validation_and_safe_localized_label(self):
        for fields in ({"category": "payment"}, {"category": []}, {"category": 123},
                       {"categoryLabel": "Wi-Fi"}, {"category": "wifi", "categoryLabel": []},
                       {"category": "wifi", "categoryLabel": "  "},
                       {"category": "wifi", "categoryLabel": "x"*41},
                       {"category": "wifi", "categoryLabel": "net\x00work"},
                       {"category": "wifi", "categoryLabel": "net\x85work"}):
            with self.subTest(fields=fields), self.assertRaises((ValueError, TypeError)):
                parse_request(self.request(**fields), include_category=True)
        for label in ("Contact", "Visitenkarte", "Cartão profissional", "Tarjeta profesional", "Bótáli"):
            with self.subTest(label=label):
                doc = json.loads(self.assets(category="businessCard", categoryLabel=label)["pass.json"])
                self.assertEqual(doc["generic"]["primaryFields"][0]["value"], label)
        longtitle = "A"*80
        doc = json.loads(self.assets(category="link", title=longtitle)["pass.json"])
        self.assertEqual(doc["generic"]["primaryFields"][0]["value"], longtitle)
        self.assertEqual(len(doc["generic"]["headerFields"][0]["value"]), 22)

    def test_palette_contrast(self):
        def luminance(color):
            channels = [int(color[i:i+2],16)/255 for i in (1,3,5)]
            return sum(c*k for c,k in zip(
                [c/12.92 if c <= .04045 else ((c+.055)/1.055)**2.4 for c in channels],
                (.2126,.7152,.0722)))
        def ratio(one, two):
            a,b = sorted((luminance(one),luminance(two)))
            return (b+.05)/(a+.05)
        for finish,(paper,ink,label,accent,band,glyph) in CARD_PALETTES.items():
            with self.subTest(finish=finish):
                for a,b in ((paper,ink),(paper,label),(band,ink),(band,label),("#ffffff",accent)):
                    self.assertGreaterEqual(ratio(a,b),4.5)

    def test_endpoint_validates_before_signing_and_never_caches(self):
        def serve(**fields):
            body=self.request(**fields)
            env={"PATH_INFO":"/api/wallet/pass","REQUEST_METHOD":"POST",
                 "CONTENT_TYPE":"application/json","CONTENT_LENGTH":str(len(body)),
                 "wsgi.input":io.BytesIO(body)}
            response=[]
            data=application(env, lambda status, headers: response.extend((status,dict(headers))))
            return response, data
        with patch("wallet_service.app.make_pass", return_value=b"synthetic-pkpass") as signer:
            response, data = serve(category="unknown")
            self.assertEqual(response[0], "400 Bad Request")
            self.assertEqual(response[1]["Cache-Control"], "no-store")
            signer.assert_not_called()
            response, data=serve(category="wifi", categoryLabel="Réseau", title="Example")
            self.assertEqual(response[0],"200 OK")
            self.assertEqual(response[1]["Content-Type"],"application/vnd.apple.pkpass")
            self.assertEqual(response[1]["Cache-Control"],"no-store")
            self.assertEqual(data, [b"synthetic-pkpass"])
            signer.assert_called_once_with(SERIAL,BARCODE,"titanium","Example","wifi","Réseau")

    def test_signed_archive_with_disposable_test_cert_only(self):
        key = rsa.generate_private_key(public_exponent=65537,key_size=2048)
        now = datetime.now(timezone.utc)
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,"Synthetic QA")])
        cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                .public_key(key.public_key()).serial_number(x509.random_serial_number())
                .not_valid_before(now-timedelta(days=1)).not_valid_after(now+timedelta(days=1))
                .sign(key,hashes.SHA256()))
        with patch("wallet_service.app.identity",return_value=(key,cert,cert,"pass.example.qr","ABCDE12345")):
            archive = make_pass(SERIAL,BARCODE,"blue","Example","link","Link")
        with zipfile.ZipFile(io.BytesIO(archive)) as z:
            manifest = json.loads(z.read("manifest.json"))
            self.assertEqual(set(manifest), set(z.namelist())-{"manifest.json","signature"})
            self.assertEqual({k:hashlib.sha1(z.read(k)).hexdigest() for k in manifest}, manifest)
            self.assertTrue(pkcs7.load_der_pkcs7_certificates(z.read("signature")))
            self.assertEqual(json.loads(z.read("pass.json"))["barcodes"],[BARCODE])


if __name__ == "__main__":
    unittest.main()
