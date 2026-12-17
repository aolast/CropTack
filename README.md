# CropTack on GitHub Pages

[Project homepage](https://aolast.github.io/CropTack/) · [English](https://aolast.github.io/CropTack/?lang=en) · [简体中文](https://aolast.github.io/CropTack/?lang=zh) · [macOS source](https://github.com/aolast/CropTack/tree/main)

GitHub Pages serves `/docs` on the independent `codex/pages` branch. The app release workflow lives on `main`.

Edit the shared markup in `template.html` and both native string tables in `Resources`. Run these commands on macOS to validate the keys, render both pages, and preview the result.

```sh
python3 build.py
python3 -m http.server 8000 --bind 127.0.0.1 --directory docs
```

Visit [the local preview](http://127.0.0.1:8000/). Test the language menu, including the browser default. The first supported browser language wins, with English as the fallback. The menu stores a manual preference in local storage. A link with `?lang=zh` or `?lang=en` overrides that preference for the visit.

The scripts and stylesheet in `docs` are maintained directly. The SVG and six MP4 files are copies from `Design` and `Media` on the app branch. The sample editor works entirely in the browser on the bundled alpine illustration. Commit both rendered HTML files with any template or localization changes. Pushing this branch updates the site.
