# Prepare artwork for the E11

In **File → Prepare Artwork…**, choose a photo, illustrations, or a folder of images. Folder preparation includes subfolders. Select the directory containing the finished label masters so proof sheets and alternate exports stay out of the batch.

1. Set the artwork height. **11 mm** produces 88 dots centred on the 96-dot head. The width follows the source proportions, including its white margins. A 55 × 11 mm illustration becomes 440 × 88 dots. A 50 × 11 mm illustration becomes 400 × 88. A narrow image is centred on a minimum 5 mm label.
2. Use **Illustration** for lettering and line work. Adjust the ink threshold while checking small letter openings. Use **Photo** to represent grey tones with a pattern of thermal dots. The E11 prints a single colour at 8 dots/mm.
3. Step through the proofs and check the size. Red marks ink in an area the selected printer profile can lose. **Add to Queue** saves the prepared dots and individual label lengths. The queue and history retain that rendering if the original image moves.
4. Use the queue to print. For an image previously added at source resolution, select its row and choose **Fit Artwork to Tape… → Replace Queued Image** to retain its position, copies and skip setting. **Add Images…** remains the direct route for printer-native PNGs.

For a calibration label with a 20 mm ruler, check that the outer tick centres measure 20 mm on continuous stock. Look at both the small type and the grey details before choosing a rendering for the full batch.

## Export native PNGs offline

On macOS, the CLI uses the same preparation engine. Give it a new output directory. It preserves the source directory structure, emits one PNG per input and publishes the directory once the whole batch succeeds.

```sh
e11print prepare ~/Labels/masters --out ~/Labels/ready --height-mm 11 --mode photo
e11print ~/Labels/ready/pack --simulate
```

The accepted formats are PNG, JPEG, HEIC/HEIF, BMP, GIF and TIFF. The first image or frame is used. The input aspect ratio and chosen height set the physical size. The source DPI tag is informational. A prepared label can be up to 300 mm long.
