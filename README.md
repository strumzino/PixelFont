# PixelFont

A root module (Magisk / KernelSU / APatch) that sets **any font from [Dafont](https://www.dafont.com)** as your system font, from a built-in WebUI. **Reset to default** brings the stock font back.

Built for the **Pixel 9** (Android 14–16, Google Sans + Roboto). It also works on most other phones running Android 8+.

## Features

- **Search Dafont inside the app.** Tap *Use as system font* and PixelFont downloads, installs and applies the font.
- **Browse dafont.com** in your browser instead, or paste a Dafont link.
- **Downloads tab:** any `.zip`, `.ttf` or `.otf` in your Download folder can be applied in one tap, from Dafont or anywhere else.
- **My fonts:** a library of fonts you've added.
- **Preview weights:** on any font (Dafont result, download or saved font), see every weight and italic it includes, each rendered in the real font. A badge says whether the font has several weights or only one.
- **Reset to default font:** goes back to the stock font.
- **Weight matching:** if the font ships Bold / Italic / Light files, they're mapped to the matching system weights. Weights are read from the font's own metadata (OS/2 table), with the filename as a fallback. Variable fonts are detected too.
- **Boot-loop guard:** if the phone fails to finish booting 3 times in a row with a custom font, PixelFont reverts to the stock font automatically.

## Install

1. Download `PixelFont.zip` from [Releases](https://github.com/strumzino/PixelFont/releases), or from the latest *Build module* workflow run.
2. Flash it in Magisk, KernelSU or APatch, then reboot.
3. Open the WebUI:
   - **KernelSU / APatch:** tap the module, then the WebUI button.
   - **Magisk:** Magisk has no built-in WebUI. Install [WebUI X](https://github.com/MMRLApp/WebUI-X-Portable) or [KSUWebUIStandalone](https://github.com/5ec1cff/KsuWebUIStandalone), then tap the module's **Action** button.
4. Pick a font and tap **Reboot now**.

## How it works

At `post-fs-data` (before zygote starts), the chosen font is **bind-mounted** over the system UI font files. Nothing in `/system` or `/product` is changed. These files are replaced:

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
su -c sh /data/adb/modules/pixelfont/pixelfont.sh search pixel
su -c sh /data/adb/modules/pixelfont/pixelfont.sh download pixel_operator "Pixel Operator"
su -c sh /data/adb/modules/pixelfont/pixelfont.sh import /sdcard/Download/myfont.zip
su -c sh /data/adb/modules/pixelfont/pixelfont.sh inspect dafont pixel_operator   # weights, as JSON
su -c sh /data/adb/modules/pixelfont/pixelfont.sh apply Pixel_Operator
su -c sh /data/adb/modules/pixelfont/pixelfont.sh reset
```

Data lives in `/data/adb/pixelfont` (library, active font, log). Uninstalling the module deletes it.

## Notes & limitations

- **A reboot is required** after changing the font, because zygote only loads fonts at boot.
- Apps that bundle their own fonts (some Google apps, games, browsers rendering web fonts) keep those fonts.
- Most Dafont fonts have a single weight. Bold text will then look the same as regular text, unless the zip also includes a Bold file. Use **Preview weights** to check before applying.
- Dafont fonts are often "free for personal use". Check each font's license.
- In-app search and download need an HTTPS client (the busybox in Magisk / KernelSU / APatch, or `curl`). If downloading fails, PixelFont opens the download in your browser, and you can then pick the file from the **Downloads** tab.
- If something goes wrong, use **Reset to default font**, disable the module, or just wait: the boot-loop guard reverts automatically.

## Build

```sh
./build.sh   # -> out/PixelFont.zip
```

Pushing a `v*` tag publishes a GitHub release with the zip.
