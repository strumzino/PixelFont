# Changelog

## v1.4.3
- Setup notice in the module description and at the top of the WebUI: disable **Umount modules** for System UI, Pixel Launcher and Settings, or fonts will not apply correctly. The WebUI notice can be dismissed permanently with ✕.

## v1.4.2
- **Font check now looks from inside System UI, the launcher and Settings:** which font files each app sees (yours or stock) and which font files it has loaded. If your root manager hides module files from those apps (KernelSU "Umount modules", Magisk DenyList, APatch exclusions), the check says so and shows how to fix it.
- The Google Fonts used by the Pixel lock-screen clock styles (Lato, Rubik, Barlow, Fraunces…) now belong to the **Clock** area instead of **Apps**.

## v1.4.1
- Browse now shows one page at a time with **page arrows at the bottom** (first ‹ previous · page X / Y · next › last), instead of endless scrolling. Changing page jumps back to the top of the list.

## v1.4.0
- **Much smoother UI:**
  - Live previews no longer send each font through the root-shell bridge as base64 text (up to ~1 MB per font). The WebView now loads fonts by URL from a temporary folder, and several previews share one root call.
  - Previews are cached in the page, so switching tabs is instant.
  - Off-screen cards skip layout, and the loading bar runs on the GPU.
  - Fixed the Top list being downloaded twice at startup.
- `status` builds its result in one pass (190 → 26 helper processes), and the system font scan is cached per Android build.
- **Google Sans fix attempt:** if Android has received an updated Google Sans (or another UI font) in `/data/fonts`, it overrides the system files. PixelFont now hides those updates at boot while a custom font is active.
- Font check: the copied report now includes the Pixel font configuration, font mounts and `/data/fonts` contents. Fixed the check failing when no font mounts exist.

## v1.3.0
- **Fix:** fonts in `/product` (Google Sans: status bar clock, quick settings) or `/system` could stay stock when another module's mount hid PixelFont's bind mounts. The font is now also shipped in the module's own `system/` tree, so the root manager mounts it with everything else. On KernelSU / APatch, `post-mount.sh` repairs anything still hidden.
- **Different fonts per area:** Everywhere, Clock, System UI, System UI text and Apps. Choose the area when you tap *Use font…*; clear an area with ✕ on the status card.
- **Font check** in Settings → Advanced: shows which font files really use your font right now, with a copyable report.
- Settings from v1.2 are migrated automatically.

## v1.2.0
- Browse Dafont entirely in the app: opens on **Top** fonts, infinite scroll, and a **Theme** dropdown with every Dafont category (verified IDs).
- Live previews load automatically as you scroll: the font itself plus a chip per weight/italic, with a single-weight warning. Shown in Browse, Downloads and My fonts.
- Font cards show author, license, size and download count.
- Settings sheet (cog, top right): System / Light / Dark / **OLED Dark Mode**, preview text and size, live-preview switch, storage, Dafont link, advanced info and About.
- Temporary preview files are deleted whenever you leave the app, on start and at boot.
- Dafont text (ISO-8859-1) is converted correctly, so names like "Type™" show properly.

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
