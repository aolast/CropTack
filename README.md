# CropTack on GitHub Pages

[Project homepage](https://aolast.github.io/CropTack/) · [English](https://aolast.github.io/CropTack/?lang=en) · [简体中文](https://aolast.github.io/CropTack/?lang=zh) · [macOS source](https://github.com/aolast/CropTack/tree/main)

GitHub Pages serves `/docs` on the independent `codex/pages` branch. The app release workflow lives on `main`.

Edit the shared markup in `template.html` and both native string tables in `Resources`. Run these commands on macOS to validate the keys, render both pages, and preview the result.

```sh
python3 build.py
python3 -m http.server 8000 --bind 127.0.0.1 --directory docs
```

Visit [the local preview](http://127.0.0.1:8000/). Test the language menu, including the browser default. The first supported browser language wins, with English as the fallback. The menu stores a manual preference in local storage. A link with `?lang=zh` or `?lang=en` overrides that preference for the visit.

The scripts and stylesheet in `docs` are maintained directly. The two SVGs and six MP4 files are copies from `Design` and `Media` on the app branch. Commit both rendered HTML files with any template or localization changes. Pushing this branch updates the site.

## Mac download

The download link in `template.html` points directly to a known release DMG. Refresh that fallback when publishing a new version. On page load, `docs/site.js` checks GitHub for a newer stable release and uses its versioned arm64 DMG if available. The footer links to the release history and checksums.

## Interactive desktop

The sample runs locally in the browser. It draws a fictitious hotel reservation and a note on a simulated Mac desktop. All screenshot pixels come from this scene. It uses known text positions for selection, needs no screen recording permission and never reads the system clipboard. A normal paste into the note works. The insert button uses the last text copied within the demo.

- `docs/workspace.js` draws the sample windows and records text positions.
- `docs/desktop.js` handles capture, pinning, keyboard input, selection, clipboard writes and export.
- `docs/markup.js` draws annotations and manages the tool strip.
- `docs/desktop.css` follows the layout in `Sources/CaptureTools.swift` and `Sources/SelectionAids.swift`. Update matching labels from the app string tables when the native controls change.

To check a release, try both locales on desktop and a narrow touchscreen. Pin with Return or the blue pin, select the booking number, copy and paste it into the note. Try a smaller rectangle around only the first few characters. Verify PNG size, reviewing the text with Shift-Command-E, cancelling with Escape, copying a corrected draft with Return, the magnifier crosshair during a drag, arrow undo, editing with Command-E, scroll zoom, Control-scroll opacity and double-click to close. The browser demo illustrates a subset of the app. The videos show the native UI, including actual recognition and code scanning.

For the automated screenshot and text-selection regression test, use Chrome and Playwright. With the preview running, run `SITE=http://127.0.0.1:8000/ node test.cjs`. The tests use a temporary clipboard writer and a simulated download. They check the bundled DMG link with unavailable or stale release data, a newer release, and that the page stays open on download. They also cover Option-A, grouped tools, pen size and opacity on the canvas, straight and freehand segments in one stroke, square and round brushes, lettered markers, undo, and selection on narrow screens.
