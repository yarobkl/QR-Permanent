import io
import json
import unittest
from PIL import Image
from wallet_service.app import PASS_PALETTES, parse_request, pass_assets

SERIAL = "a3811c52-07b5-4a9d-ab9e-f3fe8c760ff2"
RAW = {"passType": "qrCode", "serialNumber": SERIAL, "barcode": {
    "format": "PKBarcodeFormatQR", "message": "https://example.com/demo", "messageEncoding": "utf-8"}}

class WalletFinishTests(unittest.TestCase):
    def test_legacy_and_unknown_finish(self):
        self.assertEqual(parse_request(json.dumps(RAW).encode())[2], "blue")
        with self.assertRaises(ValueError):
            parse_request(json.dumps({**RAW, "finish": "red"}).encode())

    def test_theme_prefers_appearance_but_keeps_the_qr(self):
        for finish, (bg, label, _) in PASS_PALETTES.items():
            serial, barcode, selected = parse_request(json.dumps({**RAW, "finish": finish}).encode())
            files = pass_assets(serial, barcode, selected, "pass.example.demo", "TESTTEAM")
            manifest = json.loads(files["pass.json"])
            self.assertEqual(manifest["serialNumber"], SERIAL)
            self.assertEqual(manifest["backgroundColor"], bg)
            self.assertEqual(manifest["labelColor"], label)
            self.assertEqual(manifest["barcodes"], [RAW["barcode"]])
            self.assertNotIn("payment", manifest)
            for suffix, scale in (("", 1), ("@2x", 2), ("@3x", 3)):
                image = Image.open(io.BytesIO(files[f"logo{suffix}.png"]))
                self.assertEqual(image.size, (29 * scale, 29 * scale))

if __name__ == "__main__":
    unittest.main()
