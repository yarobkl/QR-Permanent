# QR Permanent 2.1 • English App Store draft

Keep the existing name and French localization. English US/UK draft:

- Subtitle: **Create QR Codes & Sign PDFs**
- Promotional text: **Create lasting QR codes. Scan, sign and compress PDFs. No ads or account required. Completely free.**
- Screenshot 1: **Your QR, ready in Apple Wallet**. Use an actual signed pass on iPhone with a fictional name and URL. Verify readability and scanning of the iOS 27 Poster Generic and the compatible Generic presentation. Do not depict an unverified barcode size.
- Screenshot 2: **Place your signature anywhere**. Use an actual iPhone capture of the PDF editor with a fictitious multi-page file, showing the placed handwritten signature and sizing controls.
- Preserve the remaining QR and PDF capability screenshots; replace only outdated images.
- Release notes: Rename saved QR codes without changing their content. Add named passes to Apple Wallet. Place and resize your signature on any PDF page, use it more than once in the same document, and compare the same page before and after compression.

## Verification before release

1. Rename a saved link, Wi-Fi QR and contact; check the image and encoded content are unchanged and the name survives relaunch. Check that viewing the QR content makes no network request.
2. On two supported iOS versions, check the signed Wallet pass title, QR scan and re-adding a renamed pass. Production signer deployment is **not** bundled with this branch. Apple Wallet controls barcode dimensions.
3. On a two-page synthetic PDF, place the same signature on both pages; drag, pinch, then remove only the selected annotation. Verify the exported copy, compare on a rotated page and ensure the original is untouched.
4. Compress a two-page synthetic PDF; switch between input/output on page 2 and zoom. Verify reported bytes and that Share exports the output.
5. The signature is a handwritten visual mark, not a certificate-based digital signature. Saving a reusable signature is opt-in and device-only; test remove and relaunch.
