# Changelog

## v1.0.0 — first release

**Root module (Magisk / KernelSU / APatch) that sets any Dafont font as your system font, with a built-in WebUI. Built for the Pixel 9; works on most phones running Android 8+.**

### Browse & preview
- Browse Dafont inside the app: opens on **Top** fonts, with a **Theme** dropdown covering every Dafont category, search, and page arrows.
- **Live previews** as you scroll: each font is drawn in the real font, with a chip for every weight and italic, and a warning for single-weight fonts.
- Font cards show author, license, size and download count.
- **Downloads** tab: use any `.zip`, `.ttf` or `.otf` from your Download folder.
- **My fonts** library.

### Applying fonts
- **Different fonts per area:** Everywhere, Clock (including the lock-screen clock styles), System UI (Google Sans), System UI text and Apps (Roboto / your phone's font).
- Weights are read from the font's own metadata and matched to system weights; variable fonts are supported.
- **Reset to default font**, and a boot-loop guard that reverts to stock after 3 failed boots.
- Fonts are shipped in the module's own `system/` tree and also bind-mounted. On KernelSU / APatch, `post-mount.sh` repairs mounts that other modules hide. Updated system fonts in `/data/fonts` are hidden at boot if they would override your font.

### Settings
- System / Light / Dark / **OLED Dark** themes, preview text and size, a live-preview switch, and storage info.
- **Font check:** shows which font files use your font, including what System UI, the launcher and Settings themselves see, with a copyable report.
- Temporary preview files are deleted whenever you leave the app.

### Important
Disable **Umount modules** for **System UI**, **Pixel Launcher** and **Settings** in your root manager, or fonts will not apply correctly.
