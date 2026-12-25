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


PASS_PALETTES = {
    "blue": ("rgb(16,83,157)", "rgb(219,234,254)", "#10539d"),
    "titanium": ("rgb(58,62,68)", "rgb(222,225,230)", "#3a3e44"),
    "matte-black": ("rgb(27,28,30)", "rgb(212,215,220)", "#1b1c1e"),
    "green": ("rgb(17,63,52)", "rgb(193,235,219)", "#113f34"),
}


@lru_cache(maxsize=12)
def finish_logo(finish, scale):
    _, _, base = PASS_PALETTES[finish]
    image = Image.new("RGBA", (29 * scale, 29 * scale))
    pen = ImageDraw.Draw(image)
    pen.rounded_rectangle((0, 0, 29 * scale - 1, 29 * scale - 1), radius=6 * scale, fill=base)
    for x, y in ((4, 4), (16, 4), (4, 16), (18, 18)):
        pen.rounded_rectangle((x*scale, y*scale, (x+8)*scale-1, (y+8)*scale-1),
                              radius=scale, outline="white", width=2*scale)
    result = io.BytesIO()
    image.save(result, format="PNG")
    return result.getvalue()


# New clients explicitly describe the card category. The finish is retained as a
# brand accent, with a bright paper background (except for the requested matte
# black finish). These are generic QR passes, not payment or loyalty passes.
CATEGORY_LABELS = {
    "link": "Lien",
    "wifi": "Wi-Fi",
    "businessCard": "Carte pro",
}

# paper, foreground, label, accent, artwork band, artwork glyph
CARD_PALETTES = {
    "blue": ("#f8faff", "#132e52", "#3b5678", "#10539d", "#e7f0fc", "#a0bde2"),
    "titanium": ("#f7f7f9", "#222831", "#434d59", "#4b5360", "#eaedf1", "#b2b9c3"),
    "matte-black": ("#20242a", "#f7f8fa", "#d0d5dd", "#454c57", "#2c333d", "#535e70"),
    "green": ("#f7fbf9", "#12372e", "#365c50", "#135b4d", "#e5f3ed", "#9ac8b5"),
}


def css_rgb(hex_color):
    return "rgb(%d,%d,%d)" % tuple(int(hex_color[index:index + 2], 16)
                                    for index in (1, 3, 5))


def png_bytes(image):
    result = io.BytesIO()
    image.save(result, format="PNG", optimize=True)
    return result.getvalue()


def normalized_points(box, coords):
    x, y, side = box
    return tuple(round((x if i % 2 == 0 else y) + value * side / 100)
                 for i, value in enumerate(coords))


def category_glyph(image, category, box, color):
    """Draw static decorative art only, never a barcode, title, payload or secret."""
    pen = ImageDraw.Draw(image)
    side = box[2]
    stroke = max(1, round(side * 0.065))
    def pts(*coords):
        return normalized_points(box, coords)
    if category == "wifi":
        # Three concentric radio arcs and the radio origin.
        for radius in (42, 30, 18):
            pen.arc(pts(50 - radius, 74 - radius, 50 + radius, 74 + radius),
                    start=226, end=314, fill=color, width=stroke)
        pen.ellipse(pts(45, 70, 55, 80), fill=color)
    elif category == "businessCard":
        pen.rounded_rectangle(pts(10, 23, 90, 77), radius=round(side * .10),
                              outline=color, width=stroke)
        pen.ellipse(pts(24, 34, 41, 51), fill=color)
        pen.rounded_rectangle(pts(19, 54, 46, 65), radius=round(side * .055), fill=color)
        for y, right in ((40, 78), (52, 72)):
            pen.rounded_rectangle(pts(55, y, right, y + 5), radius=max(1, stroke // 2),
                                  fill=color)
    elif category == "link":
        # Interlocking diagonal loops, drawn with native shapes on a transparent
        # temporary art layer. No network address or third-party logo is included.
        link = Image.new("RGBA", (side, side), (0, 0, 0, 0))
        glyph = ImageDraw.Draw(link)
        x = lambda v: round(v * side / 100)
        for left, right in ((8, 52), (48, 92)):
            glyph.rounded_rectangle((x(left), x(35), x(right), x(65)), radius=x(15),
                                    outline=color, width=stroke)
        glyph.rounded_rectangle((x(36), x(47), x(64), x(53)), radius=max(1, stroke // 2),
                                fill=color)
        link = link.rotate(42, resample=Image.Resampling.BICUBIC)
        image.alpha_composite(link, (round(box[0]), round(box[1])))
    else:
        raise ValueError("Unsupported category")


@lru_cache(maxsize=36)
def category_thumbnail(category, finish, scale):
    accent = CARD_PALETTES[finish][3]
    side = 90 * scale * 3
    image = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    pen = ImageDraw.Draw(image)
    pen.rounded_rectangle((0, 0, side - 1, side - 1), radius=round(side * .19), fill=accent)
    margin = round(side * .115)
    category_glyph(image, category, (margin, margin, side - 2 * margin), "#ffffff")
    return png_bytes(image.resize((90 * scale, 90 * scale), Image.Resampling.LANCZOS))


@lru_cache(maxsize=36)
def category_artwork(category, finish, scale):
    # Apple's poster-generic artwork canvas is 358 x 448 points. Keep the
    # illustration subtle and the lower barcode area plain. Wallet renders
    # the title and the actual barcode over the art in its own safe area.
    paper, _, _, _, band, glyph = CARD_PALETTES[finish]
    width, height = 358 * scale, 448 * scale
    factor = scale * 3
    image = Image.new("RGBA", (358 * factor, 448 * factor), paper)
    pen = ImageDraw.Draw(image)
    pen.rectangle((0, 87 * factor, 358 * factor - 1, 241 * factor), fill=band)
    pen.rounded_rectangle((231 * factor, 104 * factor, 335 * factor, 208 * factor),
                          radius=22 * factor, outline=glyph, width=2 * factor)
    category_glyph(image, category, (237 * factor, 110 * factor, 92 * factor), glyph)
    # A quiet, neutral lower area is reserved for Wallet's actual QR code.
    return png_bytes(image.resize((width, height), Image.Resampling.LANCZOS).convert("RGB"))


@lru_cache(maxsize=36)
def card_brand_asset(finish, points, scale):
    accent = CARD_PALETTES[finish][3]
    side = points * scale * 3
    image = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    pen = ImageDraw.Draw(image)
    pen.rounded_rectangle((0, 0, side - 1, side - 1), radius=round(side * .19), fill=accent)
    for x, y in ((19, 19), (54, 19), (19, 54)):
        box = normalized_points((0, 0, side), (x, y, x + 26, y + 26))
        pen.rounded_rectangle(box, radius=max(1, round(side * .03)), outline="#ffffff",
                              width=max(1, round(side * .07)))
    pen.ellipse(normalized_points((0, 0, side), (59, 59, 71, 71)), fill="#ffffff")
    return png_bytes(image.resize((points * scale, points * scale), Image.Resampling.LANCZOS))


def category_metadata(req):
    # Never derive display labels from barcode contents: a Wi-Fi password,
    # contact payload, URL query or arbitrary private data may be in the QR.
    category = req.get("category")
    category_label = req.get("categoryLabel")
    if category is None:
        if category_label is not None:
            raise ValueError("Category required for categoryLabel")
        return None, None
    if not isinstance(category, str) or category not in CATEGORY_LABELS:
        raise ValueError("Unsupported category")
    if category_label is None:
        return category, CATEGORY_LABELS[category]
    if not isinstance(category_label, str) or len(category_label.encode("utf-8")) > 256:
        raise ValueError("Invalid category label")
    if any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in category_label):
        raise ValueError("Invalid category label")
    category_label = " ".join(category_label.split())
    if not category_label or len(category_label) > 40:
        raise ValueError("Invalid category label")
    return category, category_label


def modern_pass_assets(serial, barcode, finish, pass_id, team, title, category, category_label):
    label = category_label or CATEGORY_LABELS[category]
    name = title or label
    short_name = name if len(name) <= 22 else name[:21].rstrip() + "…"
    paper, ink, muted, _, _, _ = CARD_PALETTES[finish]
    fields = {
        # The short name remains visible when cards are stacked in Wallet.
        "headerFields": [{"key": "card-name-short", "label": label, "value": short_name}],
        "primaryFields": [{"key": "card-name", "label": label, "value": name}],
        "backFields": [{"key": "support", "label": "QR Permanent", "value": "contact@yaroconsulting.fr"}],
    }
    document = {
        "formatVersion": 1, "organizationName": "QR Permanent",
        "description": name if name == label else f"{label} — {name}",
        "logoText": "QR Permanent",
        "serialNumber": serial, "passTypeIdentifier": pass_id, "teamIdentifier": team,
        "backgroundColor": css_rgb(paper), "foregroundColor": css_rgb(ink),
        "labelColor": css_rgb(muted),
        # iOS 26 and earlier render the generic pass. iOS 27 and newer may
        # use its native poster variant with the same fields and exact QR.
        "generic": fields, "posterGeneric": fields, "barcodes": [barcode],
    }
    files = {"pass.json": encode(document)}
    for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
        files[f"icon{suffix}.png"] = card_brand_asset(finish, 38, scale)
        files[f"logo{suffix}.png"] = card_brand_asset(finish, 50, scale)
        files[f"primaryLogo{suffix}.png"] = card_brand_asset(finish, 30, scale)
        files[f"thumbnail{suffix}.png"] = category_thumbnail(category, finish, scale)
        files[f"artwork{suffix}.png"] = category_artwork(category, finish, scale)
    return files


def parse_request(body, *, include_category=False):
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
    finish = req.get("finish", "blue")
    if not isinstance(finish, str) or finish not in PASS_PALETTES:
        raise ValueError("Unsupported finish")
    title = req.get("title")
    if title is not None:
        if not isinstance(title, str) or len(title.encode("utf-8")) > 2048:
            raise ValueError("Invalid title")
        title = " ".join(title.split())[:80]
        if any(ord(c) < 32 or ord(c) == 127 for c in title):
            raise ValueError("Invalid title")
    category, category_label = category_metadata(req)
    parsed = (serial, {"format": "PKBarcodeFormatQR", "message": message,
                       "messageEncoding": encoding}, finish, title)
    return (*parsed, category, category_label) if include_category else parsed


def pass_assets(serial, barcode, finish, pass_id, team, title=None, category=None, category_label=None):
    if category is not None:
        return modern_pass_assets(serial, barcode, finish, pass_id, team, title, category, category_label)
    background, label, _ = PASS_PALETTES[finish]
    document = {"formatVersion": 1, "organizationName": "QR Permanent",
                "description": "QR Code permanent", "logoText": "QR Permanent",
                "serialNumber": serial, "passTypeIdentifier": pass_id,
                "teamIdentifier": team, "backgroundColor": background,
                "foregroundColor": "rgb(255,255,255)", "labelColor": label,
                "generic": {"primaryFields": [{"key": "code", "label": "QR PERMANENT",
                                                  "value": title or "Votre QR Code"}]},
                "barcodes": [barcode]}
    # Older installs omit title and continue receiving the unchanged Generic pass.
    # Wallet chooses the presentation and barcode size; the QR payload never changes.
    if title is not None:
        document["posterGeneric"] = {"primaryFields": [
            {"key": "code", "label": "QR PERMANENT", "value": title or "Votre QR Code"}]}
    files = {"pass.json": encode(document), "icon.png": icon(1),
             "icon@2x.png": icon(2), "icon@3x.png": icon(3)}
    for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
        files[f"logo{suffix}.png"] = finish_logo(finish, scale)
    return files


def make_pass(serial, barcode, finish, title=None, category=None, category_label=None):
    key, cert, issuer, pass_id, team = identity()
    now = datetime.now(timezone.utc)
    if any(not (c.not_valid_before_utc <= now <= c.not_valid_after_utc) for c in (cert, issuer)):
        raise ValueError("Certificate expired or not yet valid")
    files = pass_assets(serial, barcode, finish, pass_id, team, title, category, category_label)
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

    if env["PATH_INFO"] == "/tools/png":
        from urllib.parse import parse_qs
        if env["REQUEST_METHOD"] != "POST":
            return error("405 Method Not Allowed", "METHOD_NOT_ALLOWED")
        try:
            length = int(env.get("CONTENT_LENGTH") or 0)
            if not 0 < length <= 3000000:
                raise ValueError()
            form = parse_qs(env["wsgi.input"].read(length).decode("ascii"))
            png = base64.b64decode(form["png"][0], validate=True)
            if png[:8] != bytes([137,80,78,71,13,10,26,10]):
                raise ValueError()
            width = int.from_bytes(png[16:20], "big")
            height = int.from_bytes(png[20:24], "big")
        except (ValueError, KeyError, UnicodeError):
            return error("400 Bad Request", "INVALID_PNG")
        return reply("200 OK", png, "image/png",
                     [("Content-Disposition", f'attachment; filename="QR-Permanent-{width}x{height}.png"')])

    if env["PATH_INFO"] == "/tools/screenshots":
        return reply("200 OK", "<!doctype html><html lang=\"fr\"><meta charset=\"utf-8\"><title>Extraction locale des captures</title><body><h1>Captures XCTest</h1><p>Traitement local dans le navigateur, sans envoi de l’archive. Le bouton Enregistrer transmet uniquement le PNG au service pour le télécharger.</p><input id=\"archive\" type=\"file\" accept=\".zip\"><div id=\"result\"></div><script>\ndocument.getElementById('archive').onchange=async e=>{\nconst out=document.getElementById('result');out.textContent='Extraction…';\ntry {const bytes=new Uint8Array(await e.target.files[0].arrayBuffer());const v=new DataView(bytes.buffer);\nlet end=bytes.length-22;while(end>=0&&v.getUint32(end,true)!==0x06054b50)end--;if(end<0)throw Error('ZIP invalide');\nlet p=v.getUint32(end+16,true),found=0,entries=0; const count=v.getUint16(end+10,true);out.textContent='';\nfor(let i=0;i<count;i++){\nif(v.getUint32(p,true)!==0x02014b50)throw Error('Répertoire ZIP invalide');\nconst method=v.getUint16(p+10,true),size=v.getUint32(p+20,true),nl=v.getUint16(p+28,true),el=v.getUint16(p+30,true),cl=v.getUint16(p+32,true),off=v.getUint32(p+42,true);\nconst name=new TextDecoder().decode(bytes.slice(p+46,p+46+nl));\nconst start=off+30+v.getUint16(off+26,true)+v.getUint16(off+28,true);\nlet raw=bytes.slice(start,start+size);if(method===8)raw=new Uint8Array(await new Response(new Blob([raw]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).arrayBuffer());else if(method!==0){p+=46+nl+el+cl;continue;}entries++;\nfor(let j=0;j+24<raw.length;j++){if(raw[j]!==137||raw[j+1]!==80||raw[j+2]!==78||raw[j+3]!==71||raw[j+4]!==13||raw[j+5]!==10||raw[j+6]!==26||raw[j+7]!==10)continue;\nlet k=j+8;const rv=new DataView(raw.buffer,raw.byteOffset,raw.byteLength);let complete=false;while(k+12<=raw.length){let len=rv.getUint32(k);if(k+12+len>raw.length)break;let type=new TextDecoder().decode(raw.slice(k+4,k+8));k+=12+len;if(type==='IEND'){complete=true;break;}}\nif(complete){let b=new Blob([raw.slice(j,k)],{type:'image/png'}),u=URL.createObjectURL(b);let a=document.createElement('a');a.href=u;a.download='capture-'+(++found)+'.png';a.textContent=a.download+' ('+rv.getUint32(j+16)+' × '+rv.getUint32(j+20)+')';let im=document.createElement('img');im.src=u;im.style.maxWidth='320px';const form=document.createElement('form');form.method='POST';form.action='/tools/png';const hidden=document.createElement('input');hidden.type='hidden';hidden.name='png';const array=new Uint8Array(await b.arrayBuffer());let binary='';for(let z=0;z<array.length;z++)binary+=String.fromCharCode(array[z]);hidden.value=btoa(binary);const save=document.createElement('button');save.textContent='Enregistrer '+rv.getUint32(j+16)+'x'+rv.getUint32(j+20);form.append(hidden,save);out.append(a,form,document.createElement('br'),im,document.createElement('hr'));j=k-1;}}\np+=46+nl+el+cl;}\nconst status=document.createElement('p');status.textContent=found+' captures PNG extraites dans '+entries+' entrées';out.prepend(status);\n}catch(err){out.textContent='Erreur : '+err.message;}\n};\n</script></body></html>".encode("utf-8"), "text/html; charset=utf-8")

    if env["PATH_INFO"] == "/privacy":
        if env["REQUEST_METHOD"] != "GET":
            return error("405 Method Not Allowed", "METHOD_NOT_ALLOWED")
        page = """<!doctype html><html lang="fr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Confidentialité — QR Permanent</title></head><body style="font:16px/1.6 system-ui;max-width:760px;margin:40px auto;padding:0 20px;color:#182330"><h1>Politique de confidentialité — QR Permanent</h1><p>Mise à jour : 13 novembre 2026</p><p>QR Permanent est proposé par Yaro Consulting. Contact : <a href="mailto:rodrinbakala@outlook.fr">rodrinbakala@outlook.fr</a>.</p><h2>Vos QR codes</h2><p>L’application crée et conserve vos QR codes sur votre appareil. Si la synchronisation iCloud est activée, vos données peuvent être synchronisées via votre compte Apple. La gestion de ce stockage dépend de vos réglages iCloud et des services d’Apple.</p><h2>Apple Wallet</h2><p>Si vous choisissez d’ajouter un code à Apple Wallet, son contenu est transmis à notre service hébergé par Vercel afin de créer et signer la carte. Ce contenu peut inclure des informations personnelles ou un mot de passe Wi-Fi ; l’application vous demande confirmation avant l’envoi. Le service traite le contenu en mémoire pour répondre à la demande. Des données techniques de connexion peuvent être traitées par l’hébergeur pour la sécurité et le fonctionnement du service.</p><h2>Partage et conservation</h2><p>Vous choisissez si vous souhaitez partager ou exporter vos codes. Vous pouvez supprimer vos codes depuis l’application ; les copies que vous avez exportées ou ajoutées à Wallet sont à gérer séparément. Les données conservées dans iCloud sont soumises aux réglages et services Apple.</p><h2>Vos droits</h2><p>Pour toute question ou demande relative à vos données, contactez-nous à l’adresse indiquée ci-dessus. Vous pouvez également vous adresser à l’autorité de protection des données compétente.</p></body></html>""".encode("utf-8")
        return reply("200 OK", page, "text/html; charset=utf-8")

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
        serial, barcode, finish, title, category, category_label = parse_request(
            env["wsgi.input"].read(length), include_category=True)
    except (KeyError, TypeError, ValueError, AttributeError, RecursionError):
        return error("400 Bad Request", "INVALID_PAYLOAD")
    try:
        data = make_pass(serial, barcode, finish, title, category, category_label)
    except Exception:
        return error("503 Service Unavailable", "SIGNING_SERVICE_UNAVAILABLE")
    return reply("200 OK", data, "application/vnd.apple.pkpass",
                 [("Content-Disposition", 'attachment; filename="qr-permanent.pkpass"')])
