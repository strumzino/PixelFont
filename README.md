# PixelFont

A root module (Magisk / KernelSU / APatch) that sets **any font from [Dafont](https://www.dafont.com)** as your system font, from a built-in WebUI. **Reset to default** brings the stock font back.

Built for the **Pixel 9** (Android 14–17, Google Sans + Roboto). It also works on most other phones running Android 8+.

## Features

- **Browse Dafont inside the app.** It opens on Dafont's **Top** fonts, has page arrows at the bottom of each page, and has a **Theme** dropdown with every Dafont category (Fancy, Techno, Gothic, Basic, Script, Pixel/bitmap, New fonts, …) plus search.
- **Live previews with no extra taps.** Each font is rendered in the real font as you scroll: a sample line, plus a chip for every weight and italic it includes. A badge flags single-weight fonts, where bold text will look the same as regular. Previews show the card's own preview text and size.
- **One tap to apply:** *Use font…* downloads, installs and applies the font. *Save* adds it to **My fonts**.
- **Different fonts for different areas.** When you use a font, you choose where it goes:
  - **Everywhere**
  - **Clock** (Google Sans Clock)
  - **System UI**: status bar, quick settings, headings (Google Sans)
  - **System UI text**: smaller system text (Google Sans Text)
  - **Apps** (Roboto or your phone's own font)

  Areas you don't set follow *Everywhere*. Only the areas your phone actually has are shown (Clock, System UI and System UI text are Pixel / Google Sans fonts).
- **Font check** (Settings → Advanced): lists every font file on the phone and whether your font is really in use for it right now, with a *Copy report* button for troubleshooting.
- **Downloads tab:** any `.zip`, `.ttf` or `.otf` in your Download folder, also previewed live.
- **Reset to default font:** goes back to the stock font.
- **Settings (cog, top right):**
  - Appearance: System, Light, Dark or **OLED Dark Mode** (pure black for OLED/AMOLED screens).
  - Preview text and size, and a switch to turn live previews off to save data.
  - Storage, add from a Dafont link, which system files get replaced, the log, and an About section.
- **No leftover files:** preview downloads are temporary. They're deleted whenever you leave the app, again when it starts (in case it was killed), and at every boot.
- **Weight matching:** if the font ships Bold / Italic / Light files, they're mapped to the matching system weights. Weights are read from the font's own metadata (OS/2 table), with the filename as a fallback. Variable fonts are detected too.
- **Boot-loop guard:** if the phone fails to finish booting 3 times in a row with a custom font, PixelFont reverts to the stock font automatically.

## Install

> **Important:** disable **Umount modules** for **System UI**, **Pixel Launcher** and **Settings** in your root manager, or fonts will not apply correctly. On KernelSU: Superuser → ⋮ → Show system apps → tap the app → App Profile → Custom → turn off *Umount modules* (or turn off *Umount modules by default*). On Magisk, keep those apps off the DenyList.

1. Download `PixelFont.zip` from [Releases](https://github.com/strumzino/PixelFont/releases), or from the latest *Build module* workflow run.
2. Flash it in Magisk, KernelSU or APatch, then reboot.
3. Open the WebUI:
   - **KernelSU / APatch:** tap the module, then the WebUI button.
   - **Magisk:** Magisk has no built-in WebUI. Install [WebUI X](https://github.com/MMRLApp/WebUI-X-Portable) or [KSUWebUIStandalone](https://github.com/5ec1cff/KsuWebUIStandalone), then tap the module's **Action** button.
4. Pick a font and tap **Reboot now**.

## How it works

Each chosen font is copied to `/data/adb/pixelfont/active/`. At `post-fs-data` (before zygote starts), PixelFont:

1. Writes the replacement files into the **module's own `system/` folder** (for example `system/product/fonts/GoogleSans-Regular.ttf`). Magisk, KernelSU or APatch then mount them together with every other module. This means another module that touches `/system` or `/product`, such as an emoji module, can no longer hide the font.
2. **Bind-mounts** the same files directly over the system font files, for files the module folder can't cover (e.g. `/my_product`).
3. On KernelSU / APatch, `post-mount.sh` runs after all modules are mounted and re-mounts anything that still isn't using your font.
4. Android can receive **newer versions of system fonts** (such as Google Sans) as updates in `/data/fonts/files`, and those take priority over the system files. If such an update exists for a UI font, PixelFont hides that folder at boot while a custom font is active, so Android uses the replaced system files. Nothing is deleted; Reset + reboot brings the updates back.

Nothing in `/system` or `/product` is changed. These files are replaced:

| Where | Files |
| --- | --- |
| AOSP / all devices | `Roboto-*`, `RobotoStatic-*`, `RobotoFlex-*`, plus whatever `fonts.xml` / `font_fallback.xml` lists for `sans-serif` |
| Pixel | `GoogleSans*` in `/product/fonts`, plus everything in `fonts_customization.xml` |
| OEM skins | `SamsungOne*`, `MiSans*`, `OPSans*`, `OPPOSans*`, `SysSans*`, `HarmonyOS_Sans*`, … |

Emoji, monospace, Noto (CJK and other scripts), Material Symbols and icon fonts are never touched. To see the exact list for your phone, open *My fonts → Which files get replaced?*.

This uses plain bind mounts, not the root manager's module mount (magic mount / overlayfs / KernelSU metamodules). That makes it behave the same on Magisk, KernelSU, KernelSU-Next and APatch.

### Why a root module and not Xposed/LSPosed?
Android loads system fonts once in zygote and every app inherits them. Replacing the font files before zygote starts covers every app and System UI at once. An Xposed hook would have to patch `Typeface` in every process and breaks more easily across Android versions.

## Command line

Everything the WebUI does is available from a root shell:

```sh
su -c sh /data/adb/modules/pixelfont/pixelfont.sh status
su -c sh /data/adb/modules/pixelfont/pixelfont.sh browse top
su -c sh /data/adb/modules/pixelfont/pixelfont.sh browse theme 501 2   # Basic > Sans serif, page 2
su -c sh /data/adb/modules/pixelfont/pixelfont.sh search pixel
su -c sh /data/adb/modules/pixelfont/pixelfont.sh download pixel_operator "Pixel Operator"
su -c sh /data/adb/modules/pixelfont/pixelfont.sh import /sdcard/Download/myfont.zip
su -c sh /data/adb/modules/pixelfont/pixelfont.sh inspect dafont pixel_operator   # weights, as JSON
su -c sh /data/adb/modules/pixelfont/pixelfont.sh apply Pixel_Operator
su -c sh /data/adb/modules/pixelfont/pixelfont.sh reset
su -c sh /data/adb/modules/pixelfont/pixelfont.sh cleanup   # delete temporary preview files
```

Data lives in `/data/adb/pixelfont` (library, active font, log). Uninstalling the module deletes it.

## Notes & limitations

- **A reboot is required** after changing the font, because zygote only loads fonts at boot.
- Apps that bundle their own fonts (some Google apps, games, browsers rendering web fonts) keep those fonts.
- Most Dafont fonts have a single weight. Bold text will then look the same as regular text, unless the zip also includes a Bold file. Use **Preview weights** to check before applying.
- Dafont fonts are often "free for personal use". Check each font's license.
- Browsing and live previews need an HTTPS client (the busybox in Magisk / KernelSU / APatch, or `curl`). Live previews download each font (usually 50–500 KB) as it scrolls into view; turn them off in Settings to save data. If a download fails, PixelFont opens it in your browser, and you can then pick the file from the **Downloads** tab.
- If something goes wrong, use **Reset to default font**, disable the module, or just wait: the boot-loop guard reverts automatically.

## Build

```sh
./build.sh   # -> out/PixelFont.zip
```

Pushing a `v*` tag publishes a GitHub release with the zip.
