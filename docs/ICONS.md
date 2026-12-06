# Icons

2,506 icons from [Lucide](https://lucide.dev) (ISC licence) ship inside `SupvanLabels`, pre-rendered to 1 bit at 16, 24, 32, 48, 64 and 88 dots. Nothing is scaled at print time: the dots you preview are the dots that print.

## Find one

```sh
e11print icons battery          # name and tag search
e11print icons instrument       # tags work too: guitar, piano, drum...
```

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
node scripts/gen-icons.mjs lucide/package Sources/SupvanLabels/Resources/Icons/lucide.sif.z
```

Then update the golden digests in `Tests/SupvanLabelsTests/IconTests.swift` on purpose, and say why in the commit.

## Not included

SF Symbols: Apple's licence forbids redistribution. Brand logos (Simple Icons) are tracked in #17 and will carry a trademark notice.
