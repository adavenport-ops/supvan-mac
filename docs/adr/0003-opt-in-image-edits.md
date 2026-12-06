# ADR 0003: Opt-in edits on imported images

- Status: Proposed (needs the owner's sign-off: it reads AGENTS.md section 1 narrowly)
- Date: 2026-12-06
- Issue: #26

## Context

The project's promise is 1:1: an 88 to 96 px PNG prints dot for dot, with one hard threshold and no resampling, smoothing or dithering (AGENTS.md section 1). People also import images that are not ready: a screenshot with white margins, a 44 px logo, a hairline drawing that vanishes on thermal paper, black-on-white art they want reversed.

## Decision

1. **Default unchanged.** An import with no edits prints the file 1:1, exactly as before. Nothing is applied automatically.
2. **Edits are per item and opt-in**, switched on in the preview: crop to ink, thicken (grow ink by one dot), invert, and scale by a whole number from 1 to 4.
3. **Edits act on the 1-bit bitmap after the threshold**, never on the source pixels. None interpolates:
   - crop removes blank rows and columns and leaves every remaining dot as it was;
   - invert flips each dot;
   - thicken ORs each dot with its four neighbours;
   - scale repeats each dot as an n x n block.
   No fractional scale and no downscale exist, so no dot is ever averaged or invented between two others.
4. **The preview shows the result**, with the size change (`120 x 44 → 240 x 88`) and a Reset.
5. **`ImageEdits` lives in SupvanLabels** and is tested on Linux.

## Consequences

- "No resampling" now means "no interpolation". Whole-number dot repeat, done on purpose by the person, is allowed. If the owner reads the rule strictly, scale comes out and the other three edits stay. They are lossless or plainly reversible.
- Thicken stays inside the current frame: ink touching an edge does not grow past it.
- Pasting (Command-V) writes the clipboard's PNG or TIFF data to `~/Library/Caches/SupvanMac/Pasted/` unchanged and imports it like a file. Pasted text becomes a Quick Label.
