# Changelog

## v1.1.0
- New **Preview weights** button on Dafont results, Downloads and My fonts: shows every weight/italic the font includes, rendered in the real font, with a "single weight" warning.
- Weights are now read from the font's metadata (OS/2 table) instead of only the filename, so mapping to system weights is more accurate.
- Variable fonts are detected and used for every weight.
- Dafont downloads are cached, so previewing then applying downloads only once.

## v1.0.0
- First release.
- WebUI: search Dafont, download and apply a font in one tap.
- Import fonts (.zip / .ttf / .otf) from your Download folder.
- Font library with live preview.
- Reset to default font.
- Boot-loop guard: reverts to the stock font automatically after 3 failed boots.
