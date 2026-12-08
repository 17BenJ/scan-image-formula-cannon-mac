#!/usr/bin/env python3
"""Dessine l'icône de ScanDuo (Resources/AppIcon.png, 1024 × 1024).

L'icône est déjà fournie dans le dépôt ; ce script ne sert qu'à la régénérer.
Dépendance : Pillow (pip install pillow).
"""
import os
import sys
from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
SCALE = 2  # dessin en double résolution puis réduction, pour des bords lisses
S = SIZE * SCALE


def rounded(draw, box, radius, fill):
    draw.rounded_rectangle([int(v) for v in box], radius=int(radius), fill=fill)


def main(output):
    image = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # Fond : carré arrondi avec dégradé vertical bleu.
    margin = 100 * SCALE
    gradient = Image.new("RGBA", (S, S))
    gdraw = ImageDraw.Draw(gradient)
    top, bottom = (58, 141, 255), (20, 78, 204)
    for y in range(S):
        t = y / (S - 1)
        gdraw.line([(0, y), (S, y)], fill=tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)) + (255,))
    mask = Image.new("L", (S, S), 0)
    rounded(ImageDraw.Draw(mask), (margin, margin, S - margin, S - margin), 185 * SCALE, 255)

    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    rounded(ImageDraw.Draw(shadow), (margin, margin + 14 * SCALE, S - margin, S - margin + 14 * SCALE), 185 * SCALE, (0, 0, 0, 90))
    shadow = shadow.filter(ImageFilter.GaussianBlur(18 * SCALE))
    image = Image.alpha_composite(image, shadow)
    image.paste(gradient, (0, 0), mask)

    # Deux feuilles superposées : la double sortie PDF + JPG.
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)

    def sheet(x, y, w, h, color, shadow_alpha=70):
        sh = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        rounded(ImageDraw.Draw(sh), (x, y + 10 * SCALE, x + w, y + h + 10 * SCALE), 34 * SCALE, (0, 0, 0, shadow_alpha))
        blurred = sh.filter(ImageFilter.GaussianBlur(12 * SCALE))
        layer.alpha_composite(blurred)
        rounded(draw, (x, y, x + w, y + h), 34 * SCALE, color)

    # Feuille arrière (image JPG).
    bx, by, bw, bh = 430 * SCALE, 250 * SCALE, 330 * SCALE, 430 * SCALE
    sheet(bx, by, bw, bh, (226, 238, 255, 255))
    draw = ImageDraw.Draw(layer)
    # Petit paysage : soleil et montagnes.
    draw.ellipse([bx + 215 * SCALE, by + 60 * SCALE, bx + 275 * SCALE, by + 120 * SCALE], fill=(255, 190, 60, 255))
    draw.polygon([(bx + 40 * SCALE, by + 330 * SCALE), (bx + 150 * SCALE, by + 190 * SCALE), (bx + 230 * SCALE, by + 290 * SCALE),
                  (bx + 262 * SCALE, by + 250 * SCALE), (bx + 300 * SCALE, by + 330 * SCALE)], fill=(74, 144, 245, 255))

    # Feuille avant (document PDF) avec lignes de texte.
    fx, fy, fw, fh = 264 * SCALE, 330 * SCALE, 330 * SCALE, 430 * SCALE
    sheet(fx, fy, fw, fh, (255, 255, 255, 255), shadow_alpha=95)
    draw = ImageDraw.Draw(layer)
    line_color = (150, 176, 214, 255)
    for index, width in enumerate([230, 250, 190, 250, 215, 140]):
        ly = fy + (70 + index * 52) * SCALE
        rounded(draw, (fx + 40 * SCALE, ly, fx + (40 + width) * SCALE, ly + 22 * SCALE), 11 * SCALE, line_color)

    # Faisceau de numérisation.
    beam_y = 560 * SCALE
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    rounded(ImageDraw.Draw(glow), (200 * SCALE, beam_y - 16 * SCALE, 824 * SCALE, beam_y + 16 * SCALE), 16 * SCALE, (80, 255, 190, 150))
    glow = glow.filter(ImageFilter.GaussianBlur(16 * SCALE))
    layer.alpha_composite(glow)
    draw = ImageDraw.Draw(layer)
    rounded(draw, (190 * SCALE, beam_y - 7 * SCALE, 834 * SCALE, beam_y + 7 * SCALE), 7 * SCALE, (120, 255, 205, 255))

    image = Image.alpha_composite(image, layer)
    image = image.resize((SIZE, SIZE), Image.LANCZOS)
    os.makedirs(os.path.dirname(output), exist_ok=True)
    image.save(output)
    print("Icône écrite :", output)


if __name__ == "__main__":
    default = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Resources", "AppIcon.png")
    main(os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else default))
