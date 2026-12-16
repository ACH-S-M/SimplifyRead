"""Create synthetic test images, then verify the PDF exported by scan_check.dart."""
from pathlib import Path
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont
import pypdfium2 as pdf

root = Path("build/scan")
root.mkdir(parents=True, exist_ok=True)
font_path = sys.argv[1]
font = ImageFont.truetype(font_path, 50)
for word in ["MERAPI17", "BROMO28", "RINJANI39"]:
    image = Image.new("RGB", (800, 400), "white")
    draw = ImageDraw.Draw(image)
    draw.text((80, 100), word, fill="black", font=font, anchor="lt")
    if word == "MERAPI17":
        draw.text((80, 220), "Rute 18", fill="black", font=font, anchor="lt")
    image.save(root / (word + ".jpg"), quality=95)

image = Image.new("RGB", (800, 520), "white")
image.save(root / "blank.png")
draw = ImageDraw.Draw(image)
draw.text((80, 100), "MERAPI17", fill="black", font=font)
draw.text((80, 430), "LUAR42", fill="black", font=font)
image.save(root / "crop.jpg", quality=95)
exif = Image.Exif()
exif[274] = 6
image.transpose(Image.Transpose.ROTATE_90).save(root / "exif.jpg", exif=exif)

subprocess.run([sys.argv[2] if len(sys.argv)>2 else "dart", "--enable-asserts",
                "tool/scan_check.dart", font_path], check=True)
with pdf.PdfDocument(root / "text.pdf") as text, pdf.PdfDocument(root / "image.pdf") as image:
    assert len(text) == len(image) == 3
    for index, word in enumerate(["RINJANI39", "MERAPI18", "BROMO28"]):
        page = text[index]
        layer = page.get_textpage()
        extracted = layer.get_text_bounded()
        assert word in extracted and "LAMA" not in extracted
        assert "MERAPI17" not in extracted and "Rute 18" not in extracted
        if index == 1:
            assert "Rute 19" in extracted
        left, bottom, right, top = layer.get_charbox(0)
        assert 80 < left < right < 412 and 340 < bottom < top < 500
        assert image[index].get_textpage().count_chars() == 0
        assert page.render().to_pil().tobytes() == image[index].render().to_pil().tobytes()
    text[1].render(scale=.55).to_pil().save(root / "check.png")
print("OK: 3 pages, corrected text, coordinates, image-only export and identical pixels.")
