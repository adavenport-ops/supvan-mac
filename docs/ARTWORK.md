# Prepare artwork for the E11

In **File → Prepare Artwork…**, choose a photo, illustrations, or a folder of images. Folder preparation includes subfolders. Select the directory containing the finished label masters so proof sheets and alternate exports stay out of the batch.

1. Set the artwork height. **11 mm** produces 88 dots centred on the 96-dot head. The width follows the source proportions, including its white margins. A 55 × 11 mm illustration becomes 440 × 88 dots. A 50 × 11 mm illustration becomes 400 × 88. A narrow image is centred on a minimum 5 mm label.
2. Use **Illustration** for lettering and line work. Adjust the ink threshold while checking small letter openings. Use **Photo** to represent grey tones with a pattern of thermal dots. Use **Silhouette** to extract a 1-bit outline from photos of tools or drawer contents, adjusting the outline threshold until the shape reads cleanly. The E11 prints a single colour at 8 dots/mm.
3. Switch between **Fit** and **Native 1:1** in the preview header to inspect the exact printer dots at native size, step through the proofs and check the dimensions. Red marks ink in an area the selected printer profile can lose. **Add to Queue** saves the prepared dots and individual label lengths. The queue and history retain that rendering if the original image moves.
4. Use the queue to print. For an image previously added at source resolution, select its row and choose **Fit Artwork to Tape… → Replace Queued Image** to retain its position, copies and skip setting. **Add Images…** remains the direct route for printer-native PNGs.

For a calibration label with a 20 mm ruler, check that the outer tick centres measure 20 mm on continuous stock. Look at both the small type and the grey details before choosing a rendering for the full batch.

## Print and cut a batch

To check a queued batch on the real stock, choose **Print One Sample** below the queue estimate. It prints one copy of the first included label and waits for you to start the rest. A confirmed sample from a six-copy row leaves five copies queued. You can adjust the remaining artwork or print settings before continuing. If the printer loses contact during the sample, check the physical label before retrying.

With the printer connected, choose **File → Print Image Batch…** to print one copy of each selected, printer-ready image. A folder supplies its supported images in filename order. The picker starts in **Timed cut** with a 5-second wait by default. **Start Batch** prints the selected files and leaves other queued work in place. If any file contains ink outside the printable area, the app identifies the file before sending the first label.

Choose **Between labels** in the file picker or the main print settings.

- **Continuous** sends the queue without a cut pause.
- **Timed cut** shows the seconds remaining and the next label after each completed copy. Cut the label during the countdown. The app checks the tape and printer before sending the next copy. Set the wait from 1 to 60 seconds. A timed batch remembers your chosen wait for the next batch. **Pause Countdown** holds the batch at the next copy. **Resume Countdown** starts a full countdown for that copy. Time spent with the Mac asleep does not count towards the wait.
- **Manual cut** waits for you to cut the label and click **Print Next Label** after each completed copy.

### Sound cues

Choose **Sound cues** in **Print Settings** (Queue) or **Print defaults on this Mac** (Printer) to work at the printer without watching the screen. It is **Off** until you change it.

- **Chimes** plays a chime when the printer has confirmed a label and the batch is waiting for your cut, and when the batch ends. A lower tone marks a fault such as a cover opened mid-batch, a tape mismatch or an unconfirmed print.
- **Chimes and spoken faults** adds speech: "Printed 3 of 10. Cut now, 5 seconds.", "Batch complete. 12 labels. Cut the last label." and "Printer fault." followed by the printer's reason.

The cue follows the printer's confirmation, not the cut: the app cannot see the scissors, so it signals when a strip is ready. **End Batch**, **Pause**, **Cancel** and switching cues to Off cut off any speech in progress and silence the rest of that batch. Stopping a batch yourself is never announced as a fault. Cues use the Mac's output volume and are silent in the simulator tests.

The last copy ends the batch without a cut prompt. **End Batch** cancels a pending countdown or finishes the copy already in progress, leaving the remaining copies queued. On reopening the app, printed rows remain marked as printed.

## Export native PNGs offline

On macOS, the CLI uses the same preparation engine. Give it a new output directory. It preserves the source directory structure, emits one PNG per input and publishes the directory once the whole batch succeeds.

```sh
e11print prepare ~/Labels/masters --out ~/Labels/ready --height-mm 11 --mode photo
e11print prepare ~/Labels/tools --out ~/Labels/outlines --height-mm 10 --mode silhouette --threshold 144
e11print ~/Labels/ready/pack --simulate
```

The accepted formats are PNG, JPEG, HEIC/HEIF, BMP, GIF and TIFF. The first image or frame is used. The input aspect ratio and chosen height set the physical size. The source DPI tag is informational. A prepared label can be up to 300 mm long.

## On-device capture from photos, PDFs and tables

To crop a photo, scan or PDF page on-device, decode barcodes and OCR text into editable native fields, or import tab-separated rows copied from a table, choose **File → Capture & Import…** (`Shift-Command-I`). See [Capture and import](CAPTURE-IMPORT.md).
