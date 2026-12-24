import os
from PIL import Image, ImageDraw

os.makedirs("assets/icon", exist_ok=True)

img = Image.new("RGB", (1024, 1024), color="#311B92")
draw = ImageDraw.Draw(img)

# Gold circular border
draw.ellipse([100, 100, 924, 924], outline="#FFD700", width=32)
draw.ellipse([140, 140, 884, 884], fill="#4527A0")

# Inner decorative badge
draw.rectangle([320, 380, 704, 644], fill="#FFD700")
draw.rectangle([360, 420, 664, 604], fill="#311B92")

# Central star / crown representation
draw.polygon([(512, 220), (580, 340), (710, 360), (610, 460), (640, 590), (512, 520), (384, 590), (414, 460), (314, 360), (444, 340)], fill="#FFD700")

img.save("assets/icon/winnerlife_logo.png")
print("WinnerLife Guinea Icon generated successfully!")
