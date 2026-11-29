#!/usr/bin/env python3
"""Compose approved text above an unmodified native App Store screenshot."""
from pathlib import Path
import base64
import math
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

raw_artifacts, output = Path(sys.argv[1]), Path(sys.argv[2])
expected = {"iphone-6-9": (1320, 2868), "ipad-13": (2064, 2752)}
copy = {
    "fr": ("QR codes illimités", "Scannez, signez et compressez vos PDF"),
    "en": ("Unlimited QR Codes", "Scan, sign, and compress PDFs"),
}
regular = Path("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")
bold = Path("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf")

def pick(draw, text, fontfile, guess, maxwidth):
    size = guess
    while size > 16:
        font = ImageFont.truetype(str(fontfile), size)
        if draw.textlength(text, font=font) <= maxwidth: return font
        size -= 2
    return font

def prepare(screenshot, path, lang, platform):
    im = Image.open(screenshot).convert("RGB")
    w, h = im.size
    assert im.size == expected[platform], (screenshot, im.size, expected[platform])
    hero = Image.new("RGB", (w//4, h//4))
    # Restrained navy surround, with a visual accent behind the true screen.
    pixels = hero.load()
    for y in range(hero.height):
        v = y / max(1,hero.height-1)
        for x in range(hero.width):
            u = x / max(1,hero.width-1)
            glow = math.exp(-10*((u-.55)**2 + (v-.42)**2))
            pixels[x,y] = (int(11+10*v+8*glow),int(21+14*v+19*glow),int(44+20*v+38*glow))
    hero = hero.resize((w,h),Image.Resampling.BICUBIC)
    scale = min(0.83, (h * 0.765) / im.height, (w * 0.91) / im.width)
    shot = im.resize((round(im.width*scale),round(im.height*scale)),Image.Resampling.LANCZOS)
    sx=(w-shot.width)//2
    sy=int(h*0.206)
    mask=Image.new("L",(w,h))
    ImageDraw.Draw(mask).rectangle((sx+3,sy+13,sx+shot.width+3,sy+shot.height+13),fill=155)
    shadow=Image.new("RGB",(w,h),"#030816")
    hero.paste(shadow,(0,0),mask.filter(ImageFilter.GaussianBlur(w*0.013)))
    draw = ImageDraw.Draw(hero)
    draw.rectangle((sx-2,sy-2,sx+shot.width+1,sy+shot.height+1),fill="#7185ae")
    hero.paste(shot,(sx,sy))
    # Keep all copy above the screen; no masks, device mockups, or redraw of interface.
    title, line = copy[lang]
    eyebrow_font=pick(draw,"QR PERMANENT",bold,round(w*.020),w*.80)
    t_font=pick(draw,title,bold,round(w*.068),w*.90)
    l_font=pick(draw,line,regular,round(w*.033),w*.89)
    draw.text((w/2,h*.044),"QR PERMANENT",anchor="mm",font=eyebrow_font,fill="#a3c4ff")
    draw.text((w/2,h*.090),title,anchor="mm",font=t_font,fill="#ffffff")
    draw.text((w/2,h*.145),line,anchor="mm",font=l_font,fill="#dce7fa")
    path.parent.mkdir(parents=True,exist_ok=True)
    hero.save(path,"PNG",optimize=True)

results=[]
for device in expected:
    for lang in copy:
        paths=[p for p in raw_artifacts.rglob("01-create.png")
               if p.parent.name == lang and device in p.parts]
        assert len(paths)==1,(device,lang,paths)
        target=output/device/lang/"01-create-hero.png"
        prepare(paths[0],target,lang,device)
        results.append((device,lang,target))
        print(f"HERO_OK {device} {lang} {expected[device]} {target.stat().st_size} bytes")
sheet=Image.new("RGB",(844,390),"#e8edf4")
draw=ImageDraw.Draw(sheet)
for i,(device,lang,path) in enumerate(results):
    im=Image.open(path).convert("RGB"); im.thumbnail((188,346),Image.Resampling.LANCZOS)
    x=i*208+14
    sheet.paste(im,(x+(188-im.width)//2,8))
    draw.text((x+12,363),f"{device} · {lang.upper()}",fill="#1d2d49")
preview=output/"hero-contact-sheet.jpg"
sheet.save(preview,"JPEG",quality=80,optimize=True)
data=base64.b64encode(preview.read_bytes()).decode()
for i in range(0,len(data),2200): print(f"QR_HERO_{i//2200:03d}: {data[i:i+2200]}")
