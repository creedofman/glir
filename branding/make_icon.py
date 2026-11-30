# Generates the Glir app icon as SVG (1024×1024, macOS icon grid).
import math

def star(cx, cy, long, short, points=8, rot=-90):
    pts = []
    for i in range(points * 2):
        r = long if i % 2 == 0 else short
        if i % 4 == 2: r = long * 0.55          # alternate arms shorter: 4 long + 4 medium
        a = math.radians(rot + i * 180 / points)
        pts.append(f"{cx + r*math.cos(a):.1f},{cy + r*math.sin(a):.1f}")
    return "M" + " L".join(pts) + " Z"

def wedge(cx, cy, r, a0, a1):
    p0 = (cx + r*math.cos(math.radians(a0)), cy + r*math.sin(math.radians(a0)))
    p1 = (cx + r*math.cos(math.radians(a1)), cy + r*math.sin(math.radians(a1)))
    return f"M{cx},{cy} L{p0[0]:.1f},{p0[1]:.1f} A{r},{r} 0 0,1 {p1[0]:.1f},{p1[1]:.1f} Z"

CX, CY, R = 498, 528, 292           # disc
HUB, HOLE = 104, 44

sheen = [(200, 250, "#ff8fd0"), (250, 300, "#ffe27a"), (300, 345, "#7af0ff"), (345, 390, "#b6a0ff"),
         (20, 70, "#ff8fd0"), (70, 120, "#ffe27a"), (120, 165, "#7af0ff"), (165, 205, "#b6a0ff")]
sheen_paths = "\n".join(f'<path d="{wedge(CX, CY, R, a, b)}" fill="{c}" opacity="0.55"/>' for a, b, c in sheen)

tiny_stars = [(232, 214, 2.6), (330, 168, 1.8), (612, 158, 2.2), (842, 330, 2.0), (180, 388, 1.6),
              (868, 210, 1.5), (420, 236, 1.4), (770, 160, 1.7), (205, 290, 1.3)]
dots = "\n".join(f'<circle cx="{x}" cy="{y}" r="{r}" fill="#dfe8ff" opacity="0.85"/>' for x, y, r in tiny_stars)

svg = f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs>
  <linearGradient id="sky" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="#0b1633"/><stop offset="0.55" stop-color="#173a6b"/><stop offset="1" stop-color="#2a6a8f"/>
  </linearGradient>
  <radialGradient id="glow" cx="0.5" cy="0.52" r="0.5">
    <stop offset="0" stop-color="#9fd8ff" stop-opacity="0.45"/><stop offset="1" stop-color="#9fd8ff" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="cliff" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="#0d2140"/><stop offset="1" stop-color="#071226"/>
  </linearGradient>
  <linearGradient id="fall" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="#bfe9ff" stop-opacity="0.9"/><stop offset="1" stop-color="#bfe9ff" stop-opacity="0.05"/>
  </linearGradient>
  <radialGradient id="silver" cx="0.42" cy="0.36" r="0.75">
    <stop offset="0" stop-color="#ffffff"/><stop offset="0.55" stop-color="#e3e8ef"/><stop offset="1" stop-color="#a9b3c2"/>
  </radialGradient>
  <linearGradient id="body" x1="0" y1="0" x2="0.3" y2="1">
    <stop offset="0" stop-color="#ffffff"/><stop offset="0.5" stop-color="#e4e9f0"/><stop offset="1" stop-color="#b9c2cf"/>
  </linearGradient>
  <radialGradient id="wheel" cx="0.4" cy="0.3" r="0.8">
    <stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#cdd4de"/>
  </radialGradient>
  <linearGradient id="screen" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="#1d4f86"/><stop offset="1" stop-color="#0d2a52"/>
  </linearGradient>
  <linearGradient id="artTile" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0" stop-color="#2a6a8f"/><stop offset="1" stop-color="#0b1633"/>
  </linearGradient>
  <linearGradient id="noteFill" x1="0" y1="0" x2="0.35" y2="1">
    <stop offset="0" stop-color="#8fe6ff"/><stop offset="0.45" stop-color="#2f9bf0"/><stop offset="1" stop-color="#0f4fbf"/>
  </linearGradient>
  <linearGradient id="gloss" x1="0" y1="0" x2="0" y2="1">
    <stop offset="0" stop-color="#ffffff" stop-opacity="0.75"/><stop offset="1" stop-color="#ffffff" stop-opacity="0"/>
  </linearGradient>
  <filter id="blur18"><feGaussianBlur stdDeviation="18"/></filter>
  <filter id="soft" x="-20%" y="-20%" width="140%" height="140%">
    <feDropShadow dx="0" dy="10" stdDeviation="14" flood-color="#000" flood-opacity="0.45"/>
  </filter>
  <filter id="tile" x="-10%" y="-10%" width="120%" height="125%">
    <feDropShadow dx="0" dy="12" stdDeviation="14" flood-color="#000" flood-opacity="0.35"/>
  </filter>
  <filter id="starGlow" x="-100%" y="-100%" width="300%" height="300%">
    <feGaussianBlur stdDeviation="9" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
  </filter>
  <clipPath id="tileClip"><rect x="100" y="100" width="824" height="824" rx="186"/></clipPath>
  <mask id="discMask">
    <circle cx="{CX}" cy="{CY}" r="{R}" fill="#fff"/><circle cx="{CX}" cy="{CY}" r="{HOLE}" fill="#000"/>
  </mask>
</defs>

<!-- tile: twilight over a hidden valley -->
<g filter="url(#tile)">
  <rect x="100" y="100" width="824" height="824" rx="186" fill="url(#sky)"/>
</g>
<g clip-path="url(#tileClip)">
  <rect x="100" y="100" width="824" height="824" fill="url(#glow)"/>
  {dots}
  <path d="M100,690 C150,660 190,600 230,610 C262,618 270,700 300,760 L330,924 L100,924 Z" fill="url(#cliff)"/>
  <path d="M924,640 C880,628 846,580 806,598 C770,614 770,700 742,770 L700,924 L924,924 Z" fill="url(#cliff)"/>
  <rect x="771" y="612" width="7" height="312" fill="url(#fall)" opacity="0.8"/>
  <rect x="782" y="640" width="3" height="284" fill="url(#fall)" opacity="0.5"/>
  <path d="M100,860 C300,830 720,830 924,860 L924,924 L100,924 Z" fill="#06101f" opacity="0.65"/>
  <!-- top sheen of the tile -->
  <rect x="100" y="100" width="824" height="300" fill="url(#gloss)" opacity="0.10"/>
</g>

<!-- the player: generic click-wheel MP3 player (Y2-style), no logos -->
<g filter="url(#soft)" transform="translate(36 0)">
  <rect x="262" y="176" width="330" height="668" rx="58" fill="url(#body)"/>
  <rect x="262" y="176" width="330" height="668" rx="58" fill="none" stroke="#7d889b" stroke-width="4"/>
  <rect x="270" y="184" width="314" height="652" rx="52" fill="none" stroke="#ffffff" stroke-width="4" opacity="0.7"/>
  <rect x="254" y="300" width="10" height="70" rx="4" fill="#aeb7c4" stroke="#7d889b" stroke-width="2"/>
  <!-- screen -->
  <rect x="292" y="214" width="270" height="226" rx="14" fill="#0b1633" stroke="#5a6578" stroke-width="3"/>
  <rect x="300" y="222" width="254" height="210" rx="10" fill="url(#screen)"/>
  <rect x="316" y="244" width="78" height="78" rx="8" fill="url(#artTile)"/>
  <path d="{star(355, 283, 20, 5)}" fill="#ffffff" opacity="0.95"/>
  <rect x="408" y="252" width="128" height="14" rx="7" fill="#dcecff" opacity="0.9"/>
  <rect x="408" y="278" width="96" height="11" rx="5.5" fill="#9cc3ea" opacity="0.8"/>
  <rect x="408" y="300" width="112" height="11" rx="5.5" fill="#9cc3ea" opacity="0.55"/>
  <rect x="316" y="356" width="222" height="10" rx="5" fill="#26466f"/>
  <rect x="316" y="356" width="132" height="10" rx="5" fill="#7fd0ff"/>
  <circle cx="448" cy="361" r="9" fill="#ffffff"/>
  <rect x="300" y="222" width="254" height="96" rx="10" fill="url(#gloss)" opacity="0.18"/>
  <!-- click wheel -->
  <circle cx="427" cy="646" r="140" fill="url(#wheel)" stroke="#8d97a8" stroke-width="3"/>
  <circle cx="427" cy="646" r="128" fill="none" stroke="#ffffff" stroke-width="3" opacity="0.6"/>
  <circle cx="427" cy="646" r="52" fill="url(#body)" stroke="#8d97a8" stroke-width="3"/>
  <path d="M407,544 h40" stroke="#7d889b" stroke-width="5" stroke-linecap="round"/>
  <path d="M402,739 l16,11 l-16,11 z M426,740 h6 v20 h-6 z M437,740 h6 v20 h-6 z" fill="#7d889b"/>
  <path d="M326,636 l-14,10 l14,10 z M312,636 v20 M528,636 l14,10 l-14,10 z M542,636 v20" stroke="#7d889b" stroke-width="4" fill="#7d889b" stroke-linejoin="round"/>
</g>

<!-- the note, with an elven leaf for a flag -->
<g filter="url(#soft)" transform="translate(300 200) scale(0.74)">
  <g id="note">
    <ellipse cx="438" cy="690" rx="82" ry="60" transform="rotate(-22 438 690)" fill="url(#noteFill)"/>
    <rect x="497" y="312" width="27" height="380" rx="10" fill="url(#noteFill)"/>
    <path d="M500,322 C585,268 712,330 724,506 C672,500 590,470 522,430 Z" fill="url(#noteFill)"/>
  </g>
  <!-- outline + leaf vein + gloss -->
  <ellipse cx="438" cy="690" rx="82" ry="60" transform="rotate(-22 438 690)" fill="none" stroke="#0a3a8e" stroke-width="5"/>
  <path d="M500,322 C585,268 712,330 724,506 C672,500 590,470 522,430 Z" fill="none" stroke="#0a3a8e" stroke-width="5" stroke-linejoin="round"/>
  <path d="M497,326 L497,690 M524,432 L524,690" stroke="#0a3a8e" stroke-width="5"/>
  <path d="M516,352 C600,362 676,420 716,498" fill="none" stroke="#d9f6ff" stroke-width="5" stroke-linecap="round" opacity="0.9"/>
  <path d="M566,358 L596,318 M566,358 L586,410 M622,378 L660,336 M622,378 L636,436 M670,414 L700,384 M670,414 L676,462" stroke="#d9f6ff" stroke-width="3.2" stroke-linecap="round" opacity="0.65"/>
  <ellipse cx="418" cy="668" rx="44" ry="20" transform="rotate(-22 418 668)" fill="url(#gloss)" opacity="0.9"/>
  <rect x="502" y="330" width="8" height="330" rx="4" fill="#fff" opacity="0.45"/>
</g>

<!-- the evening star -->
<g filter="url(#starGlow)">
  <path d="{star(762, 250, 70, 15)}" fill="#ffffff"/>
  <circle cx="762" cy="250" r="11" fill="#ffffff"/>
</g>
</svg>
'''
open("glir-icon.svg", "w").write(svg)
print("ok")
