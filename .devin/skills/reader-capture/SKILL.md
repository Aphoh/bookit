---
name: reader-capture
description: Measure crop bounds and navigation keys for a new OCR reader profile
argument-hint: "[reader app or bundle id]"
allowed-tools:
  - read
  - grep
  - glob
  - exec
triggers:
  - user
  - model
---

Use this workflow when the user asks to calibrate a new reader for OCR export. Create and validate one JSON profile in `Profiles/`.

## Rules

- Tell the user before you test navigation keys.
- Use only navigation keys during calibration.
- Do not change application preferences or window sizes.
- Do not use `Cmd+Q`, `Cmd+W`, `Cmd+,`, or menu commands.
- Do not edit the capture scripts for a new profile.
- Do not use `--home` for cover navigation.
- Limit each key test to three attempts. Ask the user for help after three failed calibration cycles.

## 1. Identify the reader

1. Ask the user to open a page with body text and no dialogs.
2. Record the application name and bundle identifier.
3. Copy `Profiles/Generic.json` to `Profiles/<ReaderName>.json`.
4. Replace `bundleID` with the measured identifier.
5. Set `title` to the reader name.

## 2. Test navigation keys

Test the next-page key before the previous-page key. Compare captures before and after each key event. A valid key changes the page image and the OCR text.

Use these candidates in order:

| Action | Key | macOS key code |
| --- | --- | --- |
| Next | Right Arrow | `124` |
| Next | Down Arrow | `125` |
| Next | Page Down | `118` |
| Next | Space | `49` |
| Previous | Left Arrow | `123` |
| Previous | Up Arrow | `126` |
| Previous | Page Up | `117` |

For each candidate:

1. Capture the current page.
2. Tell the user which key you will test.
3. Send only that key event.
4. Capture the page again.
5. Record whether the page changed.
6. Restore the previous page if the reader has a known previous key.

Use `key code <number>` through System Events for these tests. Test `previousKey` after you find `nextKey`.

## 3. Measure the content frame

Use at least three page types when available:

- Body text
- Image-only content
- Blank content

For each page:

1. Inspect the uncropped image dimensions and pixel rows.
2. Locate the first row of book content.
3. Locate the last row of book content.
4. Exclude toolbars, section headers, page-number footers, and overlays.
5. Keep all text and figures inside the frame.

Calculate:

```text
cropTop = firstContentRow / imageHeight
cropBottom = lastContentRow / imageHeight
```

Use decimal values between `0.0` and `1.0`. Keep `cropTop` less than `cropBottom`. Do not estimate ratios from a scaled screenshot alone.

## 4. Write the profile

Set these fields in `Profiles/<ReaderName>.json`:

- `bundleID`
- `cropTop`
- `cropBottom`
- `nextKey`
- `previousKey`
- `ocrLanguages`
- `firstButtonText`
- `endMarkers`
- `splitSpreads`
- `title`

Use an empty string for `firstButtonText` if no first-page button exists. Use an empty array for `endMarkers` if the reader has no end screen. Set `splitSpreads` to `true` only when adjacent pages occur.

## 5. Validate the profile

Compile the current capture tool if needed:

```sh
swiftc -O -parse-as-library capture_pages.swift PaddleOCRClient.swift -o reader-capture
```

Run a three-page calibration:

```sh
./reader-capture --profile Profiles/<ReaderName>.json --pages 3 --no-fallback --out out/<ReaderName>-calibration/pages
```

Check all results:

- The output contains sequential page records.
- Adjacent pages have different OCR text.
- The crop excludes toolbars and page-number footers.
- Image-only pages remain in the output.
- Empty pages remain only when they are actual book pages.

If validation fails, adjust one profile value and repeat the test. Report the profile path, crop ratios, and navigation keys after success.
