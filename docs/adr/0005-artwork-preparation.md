# ADR 0005. Preparing high-resolution artwork

Status: proposed for the opt-in artwork workflow, 2026-12-06.

## Context

Native-size imports already encode one source pixel as one head dot. An 11 mm-high master at 1200 dpi contains about 520 rows. Applying the native importer crops most of that illustration and can request several times its intended tape length.

## Decision

Introduce a separate artwork preparation action before queueing. The operator chooses a physical height and sees the resulting printer dots and length before accepting. The converter honours orientation, composites onto white, and reduces the image to its final dimensions before converting it to one bit. Illustration mode uses a threshold. Photo mode uses serpentine Floyd–Steinberg diffusion. The CLI can export the same dots as ordinary native-size PNGs.

Preserve the original source, the existing native import contract in ADR 0003, and the verified E11 encoders. Store approved dots with the queue item so restart, source relocation and global threshold edits preserve the proof. Keep the physical edge estimate from ADR 0004 confined to warnings and previews.

## Evidence

Geometry, tone reproduction, transparency, orientation, oversized inputs, queue restoration and edge masking have synthetic regression coverage. A 440 × 88 dot calibration image was sent at density 5 to the E11 on 15 mm continuous tape. The job completed over BLE. The owner’s photograph shows an upright mascot, all three lines of text and both ruler endpoints. The smallest type is legible, with lighter strokes than the heading. The photograph has no independent scale reference for the 20 mm tick spacing.
