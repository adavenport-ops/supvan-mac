# Capture and import (photos, scans, PDFs and copied tables)

**Capture & Import…** turns local photos, scans, multi-page PDFs and copied tables into reviewed, printer-ready labels. Everything runs on-device using Apple Vision, ImageIO, CoreGraphics and PDFKit. Photos and scans never leave this Mac, original files are never modified, and nothing enters the print queue or prints until you explicitly confirm.

## Where to open it

- Click **Capture & Import…** at the top of the workspace window.
- Choose **File → Capture & Import…** (`Shift-Command-I`) or **Edit → Paste Table (TSV)…**.
- Choose **Capture & Import…** from the Queue toolbar menu, empty Queue state, or menu bar extra.
- In Designer, choose **Add to Queue → From copied table (TSV)…** to open the Table tab with your current template selected.

## Photo, scan and PDF capture

1. **Load a local source.** Choose a PNG, JPEG, HEIC/HEIF, TIFF, BMP, GIF or PDF, drop a file onto the tray, click **Paste Image**, or use macOS Continuity Camera (**Import from iPhone** when available in the Edit/Services menu).
2. **Navigate pages and segment label sheets.** For multi-page PDFs, step through pages without altering the original file. For a scanned sheet or multi-label page, choose **Sheet → Auto-Detect Labels** or pick a regular grid (`2 × 2`, `2 × 4`, `3 × 5`), then click any detected region to crop directly to it.
3. **Adjust your source crop.** Drag the corner handles or move the crop rectangle to isolate the target label, then click **Re-scan Crop** (or **Reset Crop** to return to the full page).
4. **Review OCR text and decoded barcodes.**
   - **Ambiguous text:** Any OCR line with low confidence, alternate readings, or confusable code characters (`0`/`O`, `1`/`l`/`I`) displays the actual source image crop directly beside the editable field so you can compare letters pixel-for-pixel and click an alternate candidate or type an explicit correction.
   - **Exact barcodes:** QR codes and Code 128 barcodes (including 90°, 180° and 270° rotated symbols) decode on-device and preserve their exact raw payload verbatim. Choose **Use as QR** or **Use as Code 128** to re-encode crisp 1:1 native dots rather than printing a noisy photo.
5. **Choose an output and confirm explicitly.**
   - **Native Fields:** Edit Title, Subtitle, Barcode kind/payload, Typeface (**Sans** or **Hyperlegible**), Border and Length, inspect the true-dot proof, then choose **Open in Designer** or **Add to Queue**.
   - **Artwork Crop:** Prepare the cropped image in **Illustration**, **Photo** or **Silhouette** mode at 1–12 mm height and click **Add Artwork to Queue**.
   - **Lines to Batch:** Send your reviewed OCR lines directly into the shared spreadsheet row review to map onto any template and inspect per-row proofs before queueing.

## Copied table (TSV) capture

1. Copy tab-separated rows with a header row from Numbers, Excel, Google Sheets or Notes.
2. Switch to **Table (TSV)** (or choose **Edit → Paste Table (TSV)…** / **Designer → Add to Queue → From copied table (TSV)…**) and click **Paste Table from Clipboard**.
3. Empty, non-tab or malformed tables show an inline error and stage nothing.
4. Pick a target template and review columns, per-row quantities, exclusions and 1-bit dot proofs in the shared row review before clicking **Add to Queue**. Saved column matches remain compatible with CSV/XLSX spreadsheet imports.
