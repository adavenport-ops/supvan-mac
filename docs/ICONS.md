# Icons

2,506 icons from [Lucide](https://lucide.dev) (ISC licence) and 3,263 brand marks from [Simple Icons](https://simpleicons.org) (CC0) ship inside `SupvanLabels`, pre-rendered to 1 bit at 16, 24, 32, 48, 64 and 88 dots. Nothing is scaled at print time: the dots you preview are the dots that print.

## Household pictograms

Open **Household** in the Designer icon picker. The 13 original pictograms cover storage (pantry jar, freezer bag, cable bin, seed packet, linen stack, parts drawer) and household care (dishwasher top rack, freezer safe, hand wash, microwave safe, no tumble dry, nut free and chili pepper). Search by the object, care task or contents, for example “screws”, “allergy” or “care”. A description such as `A label reading “Oats” with a pantry-jar icon` uses the same artwork. For templates, use a qualified ID such as `home:pantry-jar` or `home:nut-free`.

The editable 16-dot originals live in `Resources/Icons/home.txt`. Run `python3 scripts/gen-home-icons.py` to regenerate the six stored sizes.

## Find one

```sh
e11print icons battery          # name and tag search
e11print icons instrument       # tags work too: guitar, piano, drum...
e11print icons raspberry pi     # brand marks come back as brands:<slug>
```

A bare name resolves to Lucide first; brand marks are named `brands:github`, `brands:raspberrypi` and so on. Brand marks are trademarks of their owners: use them to label your own gear, nothing more. See [TRADEMARKS.md](https://github.com/adavenport-ops/supvan-mac/blob/main/TRADEMARKS.md).

Over MCP, `search_icons` returns the matches and a preview sheet. In code, `Icons.search("battery")` and `Icons.find("lucide:battery-full")`.

## Use one

```json
{ "type": "icon", "x": 4, "y": 4, "size": 88, "name": "wifi" }
```

`name` can be a field, `"{{icon}}"`, so a spreadsheet column can choose the icon per row. The `icon-label` starter does exactly that. `invert: true` draws a white icon on a black square. A `size` between stored sizes uses the next size down, centred in the box.

## Quality

- Rendered from Lucide's SVGs in Chromium and thresholded at 50 % coverage. No dithering, no grey.
- Strokes are widened at 16 dots so no line is thinner than 2 dots; thermal heads lose single-dot hairlines.
- 24 dots and up reads cleanly. At 16 dots detailed icons (cables, people, small text) blur together: use 16 for simple shapes only.
- Golden tests pin four icons by digest and check stroke width at every size.

## Regenerate

```sh
npm pack lucide-static@1.88.0 --ignore-scripts && mkdir lucide && tar -xzf lucide-static-1.88.0.tgz -C lucide
node scripts/gen-icons.mjs lucide lucide/package Sources/SupvanLabels/Resources/Icons/lucide.sif.z
```

Then update the golden digests in `Tests/SupvanLabelsTests/IconTests.swift` on purpose, and say why in the commit.

Brand marks are filled shapes, drawn as-is with no stroke widening. Wordmarks (a brand name spelled out) are wide, so in a square cell they come out small; prefer the symbol where a brand has one.

Regenerate the brands with `node scripts/gen-icons.mjs simple-icons <simple-icons/package> Sources/SupvanLabels/Resources/Icons/brands.sif.z`.

## Not included

SF Symbols: Apple's licence forbids redistribution. Simple Icons entries under their own licences (214 of them): see TRADEMARKS.md.
