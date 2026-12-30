# bookit

These scripts capture an open application and produce two EPUB files. Apple Vision performs the first OCR pass. PaddleOCR-VL handles lines with confidence below `1.0`. Image-only pages remain in the output. The pipeline supports two-page spreads and runs in the background.

## Requirements

- macOS on Apple silicon. The M3 is tested.
- A macOS application.
- Xcode Command Line Tools.
- Python 3.
- Screen Recording and Accessibility permissions for the terminal.
- About 3 GB of free memory for the model and runtime.

## Install

1. Install Xcode Command Line Tools:

   ```sh
   xcode-select --install
   ```

2. Create the Python environment and install the runtime:

   ```sh
   python3 -m venv .venv-ocr
   source .venv-ocr/bin/activate
   pip install "mlx==0.32.5" "mlx-vlm==0.8.2"
   ```

3. Start the persistent PaddleOCR server:

   ```sh
   source .venv-ocr/bin/activate
   mlx_vlm.server --host 127.0.0.1 --port 8766 --model mlx-community/PaddleOCR-VL-1.8-8bit --max-num-seqs 8
   ```

4. Wait for the model to load:

   ```sh
   curl http://127.0.0.1:8766/health
   ```

   The response must contain `"model_ready":true`.

5. Enable **Screen & System Audio Recording** for the terminal in System Settings.
6. Enable **Accessibility** for the terminal in System Settings.
7. Compile the capture tools:

   ```sh
   swiftc -O -parse-as-library capture_pages.swift PaddleOCRClient.swift -o reader-capture
   ```

## Application profiles

`Profiles/Generic.json` is a template. Copy it to create a profile for your application. Use `--profile` to select a profile.

## Export a book

1. Open the book in your application and go to the cover.
2. Keep the application window visible on the current Space. Do not minimize it.
3. Start the capture:

   ```sh
   ./reader-capture --profile Profiles/<ApplicationName>.json --pages 100 --out out/book/pages
   ```

   A large page count stops at the end screen. Use the exact page count if the book has no end screen.

4. Build both EPUB files:

   ```sh
   python3 build_epub.py out/book/pages out/book/book.epub --title "Example Book" --language en
   ```

   The `--title` and `--language` options control EPUB metadata.

The outputs are `book-reflowable.epub` and `book-fixed.epub`. The reflowable file contains OCR text. The fixed-layout file contains the cropped page images.

## Capture options

| Option | Meaning |
| --- | --- |
| `--profile FILE` | Read bundle, crop, language, and navigation settings from a JSON profile. |
| `--pages N` | Maximum number of output pages. Default: `10`. |
| `--start-index N` | First output page index. Default: `1`. |
| `--out DIR` | Output directory for PNG and JSON files. |
| `--scale N` | Capture scale factor. Default: `2`. |
| `--background` | Keep the application in the background. This is the default. |
| `--foreground` | Activate the application for capture and page turns. |
| `--no-fallback` | Disable PaddleOCR requests and keep only Apple Vision text. |
| `--first-button` | Click the first-page button on the end screen before capture. |
| `--home` | Attempt left navigation. This is not reliable in two-page mode. |

Start at the cover manually. Do not rely on `--home` for cover navigation.

## Calibrate a new application

Invoke `/reader-capture` in Devin. The skill guides an agent through these tasks:

- Identify the application bundle identifier.
- Test next-page and previous-page keys.
- Measure `cropTop` and `cropBottom` from pixel rows.
- Write a profile in `Profiles/`.
- Validate three sequential pages.

The workflow is defined at `.devin/skills/reader-capture/SKILL.md`.

## Output and audit

- Each page has a PNG and a JSON file.
- `originalText` stores the Apple Vision text for fallback lines.
- `ocrEngine` stores `paddle` after a fallback replacement.
- `fallbackError` marks a missing label or an empty fallback result.
- The fixed-layout EPUB is the reference for OCR corrections.

## Limits

- Start at the cover manually. Automatic cover navigation can fail in two-page mode.
- OCR errors remain. Check the reflowable text against the fixed-layout images.
- Composite fallback can introduce new errors. It does not guarantee better text.
- Do not minimize the application or move it to another Space. Capture will fail.
- Automatic stop expects end-screen markers. Use an exact page count if the book has no end screen.
