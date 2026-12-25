# C안(노란 스티커 메모 + 남색 체크 + 반짝임) -> 멀티 해상도 postit.ico
from PIL import Image, ImageFilter
import numpy as np, io, struct, os, cv2
SRC = "/workspace/team-postit/icons/postit_icon_C_desktop_sticker_check.png"
OUT_ICO = "/workspace/team-postit/src/postit.ico"
OUT_PNG = "/workspace/team-postit/icons/postit_icon_C_master_transparent.png"
SIZES = [256, 128, 64, 48, 32, 24, 16]

im = Image.open(SRC).convert("RGB")
rgb = np.asarray(im).astype(np.float32)
mn = rgb.min(axis=2); mx = rgb.max(axis=2)
# 스티커 본체: 노랑(채도 높음) 또는 남색 외곽선(어두움)
body = ((mx - mn) > 28) | (mn < 150)
body = cv2.morphologyEx(body.astype(np.uint8), cv2.MORPH_CLOSE, np.ones((9, 9), np.uint8))
# 바깥과 이어지지 않은 구멍(흰 반짝임)을 본체로 채움
ff = body.copy()
h, w = body.shape
mask = np.zeros((h + 2, w + 2), np.uint8)
cv2.floodFill(ff, mask, (0, 0), 2)          # 바깥 배경 = 2
inside = (ff != 2).astype(np.uint8)         # 본체 + 내부 구멍
# 가장자리 안티앨리어싱: 본체를 1px 넓히고 부드럽게
inside_d = cv2.dilate(inside, np.ones((3, 3), np.uint8))
alpha = cv2.GaussianBlur(inside_d.astype(np.float32), (0, 0), 1.0)
alpha = np.clip(alpha, 0, 1)
alpha[inside.astype(bool)] = 1.0

# 그림자: 본체 바깥의 회색 음영만 반투명 검정으로
bg = 253.0
shadow = np.clip((bg - mn) / (bg - 200.0), 0, 1) * 0.45
shadow[(mn >= 250) | (inside_d > 0)] = 0
shadow = cv2.GaussianBlur(shadow, (0, 0), 1.5)
out_rgb = rgb.copy()
only_shadow = (inside_d == 0)
for c in range(3):
    out_rgb[..., c][only_shadow] = (30, 30, 36)[c]
alpha_final = np.where(inside_d > 0, alpha, shadow)
out = np.dstack([out_rgb, alpha_final * 255]).astype(np.uint8)
res = Image.fromarray(out, "RGBA")

ys, xs = np.where(alpha_final > 0.04)
crop = res.crop((xs.min(), ys.min(), xs.max() + 1, ys.max() + 1))
side = int(max(crop.size) * 1.04)
master = Image.new("RGBA", (side, side), (0, 0, 0, 0))
master.paste(crop, ((side - crop.size[0]) // 2, (side - crop.size[1]) // 2), crop)
master = master.resize((512, 512), Image.LANCZOS)
master.save(OUT_PNG)

pngs = []
for s in SIZES:
    img = master.resize((s, s), Image.LANCZOS)
    if s <= 48:
        img = img.filter(ImageFilter.UnsharpMask(radius=0.7, percent=80, threshold=2))
    b = io.BytesIO(); img.save(b, format="PNG"); pngs.append(b.getvalue())
hdr = struct.pack("<HHH", 0, 1, len(SIZES))
entries = b""; offset = 6 + 16 * len(SIZES)
for s, p in zip(SIZES, pngs):
    entries += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(p), offset)
    offset += len(p)
open(OUT_ICO, "wb").write(hdr + entries + b"".join(pngs))
print("ico sizes:", sorted(Image.open(OUT_ICO).ico.sizes()), "bytes", os.path.getsize(OUT_ICO))

sheet = Image.new("RGBA", (760, 330), (255, 255, 255, 255))
from PIL import ImageDraw
d = ImageDraw.Draw(sheet)
d.rectangle([0, 165, 760, 330], fill=(32, 34, 40, 255))
for y in (8, 173):
    x = 10
    big = master.resize((150, 150), Image.LANCZOS); sheet.paste(big, (x, y), big); x += 165
    for s in (48, 32, 24, 16):
        ico = Image.open(OUT_ICO); ico.size = (s, s); img = ico.convert("RGBA")
        sheet.paste(img, (x, y + 150 - s), img)
        z = img.resize((s * 3, s * 3), Image.NEAREST)
        sheet.paste(z, (x + s + 8, y + 150 - s * 3), z)
        x += s + s * 3 + 26
sheet.save("/workspace/team-postit/icons/icon_C_ico_check.png")
