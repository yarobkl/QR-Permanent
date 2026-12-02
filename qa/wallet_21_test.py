import json
import unittest
from wallet_service.app import parse_request, pass_assets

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

if __name__ == "__main__":
    unittest.main()
