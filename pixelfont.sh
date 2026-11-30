#!/system/bin/sh
# PixelFont core helper.
#
# Every command prints a single JSON value on stdout so the WebUI can parse it.
# It also works from a root shell:
#   su -c sh /data/adb/modules/pixelfont/pixelfont.sh help
#
# How it works: each chosen font is copied to /data/adb/pixelfont/active/<id>.
# Fonts are assigned to "areas" (roles): everywhere, clock, system UI, system UI
# text and apps. At post-fs-data (before zygote starts) the replacement files
# are written into the module's own system/ tree, so the root manager mounts
# them together with every other module, and they are also bind-mounted over
# the system font files directly. post-mount.sh (KernelSU/APatch) repairs any
# bind mount another module's overlay hid. Nothing in /system is modified, so
# "Reset" plus a reboot always brings back the stock font.

MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd)
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/pixelfont

DATA=${PF_DATA:-/data/adb/pixelfont}
LIB=$DATA/library
ACTIVE=$DATA/active
ROLES=$DATA/roles.conf        # role=<library id>, one per line
BOOTED=$DATA/booted.conf      # copy of roles.conf as it was at the last boot
OLD_STATE=$DATA/active.name   # v1.x single-font state, migrated on first run
BOOTCOUNT=$DATA/bootcount
TMPD=$DATA/tmp
CACHE=$DATA/cache
LOG=$DATA/pixelfont.log
TCACHE=$DATA/targets.cache    # font files to replace, cached per Android build
PREVIEW=${PF_PREVIEW:-$MODDIR/webroot/pv}   # temp preview fonts the WebUI loads by URL

FONT_DIRS=${PF_FONT_DIRS:-"/system/fonts /product/fonts /system/product/fonts /system_ext/fonts /my_product/fonts"}
XML_FILES=${PF_XML_FILES:-"/system/etc/font_fallback.xml /system/etc/fonts.xml /product/etc/fonts_customization.xml"}
FONT_CTX=u:object_r:system_file:s0
UA='Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36'
TAB=$(printf '\t')
BOOT_GUARD=3

# ---------------------------------------------------------------- utilities

BB=
for b in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
  [ -x "$b" ] && { BB=$b; break; }
done

xawk() {
  if [ -n "$BB" ]; then "$BB" awk "$@"; else awk "$@"; fi
}

log() {
  mkdir -p "$DATA"
  echo "$(date '+%F %T') $*" >> "$LOG"
  # keep the log small
  if [ "$(wc -l < "$LOG" 2>/dev/null || echo 0)" -gt 400 ]; then
    tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
  fi
}

jstr() { # JSON-escape a string (without surrounding quotes)
  printf '%s' "$1" | tr -d '\000-\010\013-\037' | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\t\n\r' '   '
}

die() {
  printf '{"ok":false,"error":"%s"}\n' "$(jstr "$*")"
  exit 1
}

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

sanitize() { # -> safe id / file stem
  s=$(printf '%s' "$1" | tr -c 'A-Za-z0-9_.-' '_' | sed 's/__*/_/g; s/^[._-]*//; s/[._-]*$//' | cut -c1-60)
  [ -n "$s" ] && printf '%s' "$s" || printf 'font'
}

sanitize_file() { # keep extension, lowercase it
  stem=${1%.*}
  ext=$(lower "${1##*.}")
  printf '%s.%s' "$(sanitize "$stem")" "$ext"
}

is_font() { # TrueType / OpenType (single fonts only, no .ttc collections)
  m=$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d ' \n')
  case "$m" in 00010000|4f54544f|74727565) return 0 ;; esac
  return 1
}

font_files() { # list .ttf/.otf files (basenames) in a dir
  [ -d "$1" ] || return 0
  ls "$1" 2>/dev/null | grep -iE '\.(ttf|otf)$'
}

set_ctx() {
  chown -R 0:0 "$1" 2>/dev/null
  chmod 0755 "$1" 2>/dev/null
  find "$1" -type f -exec chmod 0644 {} + 2>/dev/null
  chcon -R "$FONT_CTX" "$1" 2>/dev/null
}

root_impl() {
  if [ -d /data/adb/ap ] && [ -x /data/adb/ap/bin/busybox ]; then echo APatch
  elif [ -d /data/adb/ksu ]; then echo KernelSU
  elif [ -d /data/adb/magisk ]; then echo Magisk
  else echo Unknown; fi
}

update_desc() {
  prop=$MODDIR/module.prop
  [ -w "$prop" ] || return 0
  all=$(role_font all)
  if [ -n "$all" ]; then
    st="Font: $(font_name "$all")"
    [ "$(grep -vc '^all=' "$ROLES" 2>/dev/null)" -gt 0 ] && st="$st + custom areas"
  elif [ -s "$ROLES" ]; then
    st="custom fonts for some areas"
  else
    st="stock font"
  fi
  roles_pending && st="$st (reboot to apply)"
  st=$(printf '%s' "$st" | tr -d '|\n\\&')
  sed -i "s|^description=.*|description=⚠ Disable Umount modules for SystemUI, Pixel Launcher and Settings - or fonts will not apply correctly. Pick any font from Dafont in the WebUI. Status: $st.|" "$prop"
}

# ---------------------------------------------------------------- roles (areas)

ROLE_IDS="all clock ui text apps"

# Same classification in awk, used by plan(), status and the font check.
AWK_ROLE='
function role(b) {
  if (b ~ /[Cc]lock/) return "clock"
  if (b ~ /^(ArbutusSlab|Barlow|BigShoulders|Fraunces|Karla|Lato|Lustria|Rubik|ZillaSlab)/) return "clock"
  if (b ~ /^GoogleSansText/) return "text"
  if (b ~ /^GoogleSans/) return "ui"
  return "apps" }
'

valid_role() { case " $ROLE_IDS " in *" $1 "*) return 0 ;; esac; return 1; }

role_font() { sed -n "s/^$1=//p" "$ROLES" 2>/dev/null | head -n 1; }

roles_set() { # <role> <id or empty>
  touch "$ROLES"
  grep -v "^$1=" "$ROLES" > "$ROLES.tmp" 2>/dev/null
  [ -n "$2" ] && printf '%s=%s\n' "$1" "$2" >> "$ROLES.tmp"
  sort "$ROLES.tmp" > "$ROLES"
  rm -f "$ROLES.tmp"
  [ -s "$ROLES" ] || rm -f "$ROLES"
}

used_fonts() { sed -n 's/^[a-z]*=//p' "$ROLES" 2>/dev/null | sort -u; }

roles_pending() {
  [ -s "$ROLES" ] || [ -s "$BOOTED" ] || return 1
  ! cmp -s "$ROLES" "$BOOTED" 2>/dev/null
}

font_name() { cat "$LIB/$1/name.txt" 2>/dev/null || echo "$1"; }

ensure_active() { # <id>: fresh copy of a library font in ACTIVE/<id>
  id=${1:?}
  rm -rf "${ACTIVE:?}/$id.new"
  mkdir -p "$ACTIVE/$id.new"
  for f in $(font_files "$LIB/$id"); do cp "$LIB/$id/$f" "$ACTIVE/$id.new/$f"; done
  set_ctx "$ACTIVE/$id.new"
  rm -rf "${ACTIVE:?}/$id"
  mv "$ACTIVE/$id.new" "$ACTIVE/$id"
}

gc_active() { # remove copies of fonts no area uses any more
  used=" $(used_fonts | tr '\n' ' ') "
  for d in "${ACTIVE:?}"/*; do
    [ -e "$d" ] || continue
    case "$used" in *" ${d##*/} "*) ;; *) rm -rf "$d" ;; esac
  done
}

migrate_state() { # v1.x kept one font in active/ and its id in active.name
  [ -f "$OLD_STATE" ] || return 0
  old=$(cat "$OLD_STATE" 2>/dev/null)
  booted_old=$(cat "$DATA/booted.name" 2>/dev/null)
  rm -rf "${ACTIVE:?}"
  mkdir -p "$ACTIVE"
  rm -f "$ROLES" "$BOOTED"
  if [ -n "$old" ] && [ -d "$LIB/$old" ]; then
    ensure_active "$old"
    roles_set all "$old"
    [ "$booted_old" = "$old" ] && cp "$ROLES" "$BOOTED"
  fi
  rm -f "$OLD_STATE" "$DATA/booted.name"
}

# ---------------------------------------------------------------- networking

http_client() {
  if command -v curl >/dev/null 2>&1; then echo curl
  elif [ -n "$BB" ] && "$BB" wget --help >/dev/null 2>&1; then echo busybox-wget
  elif command -v wget >/dev/null 2>&1; then echo wget
  else echo none; fi
}

http_get() { # url out
  rm -f "$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 15 -m 180 -A "$UA" -e "https://www.dafont.com/" -o "$2" "$1" 2>/dev/null && [ -s "$2" ] && return 0
  fi
  if [ -n "$BB" ]; then
    "$BB" wget -q -T 30 -U "$UA" --header "Referer: https://www.dafont.com/" -O "$2" "$1" 2>/dev/null && [ -s "$2" ] && return 0
  fi
  if command -v wget >/dev/null 2>&1; then
    wget -q -T 30 -U "$UA" -O "$2" "$1" 2>/dev/null && [ -s "$2" ] && return 0
  fi
  rm -f "$2"
  return 1
}

xunzip() { # zip destdir
  mkdir -p "$2"
  if [ -n "$BB" ] && "$BB" unzip -o -q "$1" -d "$2" >/dev/null 2>&1; then return 0; fi
  if command -v unzip >/dev/null 2>&1 && unzip -o -q "$1" -d "$2" >/dev/null 2>&1; then return 0; fi
  return 1
}

# ---------------------------------------------------------------- targets

is_excluded() {
  case "$1" in
    *Emoji*|*emoji*|*Mono*|*mono*|*Symbol*|*symbol*|*Noto*|*CJK*|*Icon*|*icon*|*Material*|*Color*|*.ttc) return 0 ;;
  esac
  return 1
}

is_ui_font() { # known default UI font families (AOSP, Pixel and common OEM skins)
  case "$1" in
    Roboto-*|RobotoStatic-*|RobotoFlex-*|RobotoCondensed-*|\
    GoogleSans*|\
    SamsungOne*|SECRoboto*|\
    MiSans*|MiLanPro*|Mitype*|\
    OPSans*|OPPOSans*|OnePlusSans*|SysSans*|SysFont*|\
    HarmonyOS_Sans*|HONORSans*|\
    NothingFont*|LGSmHa*|Sony*Sans*|Moto*Sans*) return 0 ;;
  esac
  return 1
}

xml_font_names() {
  for x in $XML_FILES; do
    [ -f "$x" ] || continue
    case "$x" in
      *fonts_customization.xml)
        # Pixel: overlay families such as google-sans, google-sans-text, ...
        xawk '{ l=$0; while (match(l, /[A-Za-z0-9_.-]+\.(ttf|otf)/)) { print substr(l,RSTART,RLENGTH); l=substr(l,RSTART+RLENGTH) } }' "$x" ;;
      *)
        # AOSP/OEM: files used by the default "sans-serif" family
        xawk '/<family/ { inf = ($0 ~ /name="sans-serif"/) }
              inf { l=$0; while (match(l, /[A-Za-z0-9_.-]+\.(ttf|otf)/)) { print substr(l,RSTART,RLENGTH); l=substr(l,RSTART+RLENGTH) } }
              /<\/family>/ { inf=0 }' "$x" ;;
    esac
  done
}

# The font folders only change with a system update, so the scan is cached per
# build fingerprint. boot-mount always rescans.
list_targets() {
  key="v3|$(getprop ro.build.fingerprint 2>/dev/null)|$FONT_DIRS|$XML_FILES"
  if [ -s "$TCACHE" ] && [ "$(head -n 1 "$TCACHE")" = "$key" ]; then
    tail -n +2 "$TCACHE"
    return 0
  fi
  scan_targets > "$TCACHE.$$"
  { echo "$key"; cat "$TCACHE.$$"; } > "$TCACHE"
  cat "$TCACHE.$$"
  rm -f "$TCACHE.$$"
}

scan_targets() {
  {
    for d in $FONT_DIRS; do
      [ -d "$d" ] || continue
      for b in $(font_files "$d"); do
        is_excluded "$b" && continue
        is_ui_font "$b" && echo "$d/$b"
      done
    done
    for n in $(xml_font_names | sort -u); do
      is_excluded "$n" && continue
      for d in $FONT_DIRS; do
        [ -f "$d/$n" ] && echo "$d/$n"
      done
    done
  } | while read -r f; do
    [ -f "$f" ] || continue
    readlink -f "$f" 2>/dev/null || echo "$f"
  done | sort -u
}

# Weight/italic matching shared by plan() and preview().
AWK_STYLE='
function wt(n,  s) { s=tolower(n); sub(/\.[a-z]+$/,"",s); gsub(/[^a-z]/,"",s)
  if (s ~ /(extra|ultra)bold/) return 800
  if (s ~ /(semi|demi)bold/) return 600
  if (s ~ /(extra|ultra)light/) return 200
  if (s ~ /black|heavy/) return 900
  if (s ~ /bold/) return 700
  if (s ~ /medium/) return 500
  if (s ~ /light/) return 300
  if (s ~ /thin|hairline/) return 100
  return 400 }
function it(n,  s) { s=tolower(n); return (s ~ /italic|oblique/) ? 1 : 0 }
function d(a,b) { return a>b ? a-b : b-a }
'

# Reads the font's own metadata: prints "<weight> <italic 0|1> <variable 0|1>".
# weight = OS/2 usWeightClass, italic = OS/2 fsSelection bit 0, variable = has an fvar table.
font_meta() {
  hdr=$(od -An -tu1 -v -N 1036 "$1" 2>/dev/null)
  # shellcheck disable=SC2116
  set -- "$1" $(echo $hdr | xawk '{
    n = $5*256 + $6; os2 = ""; fvar = 0
    for (i = 0; i < n && 12 + i*16 + 16 <= NF; i++) {
      b = 12 + i*16
      tag = sprintf("%c%c%c%c", $(b+1), $(b+2), $(b+3), $(b+4))
      if (tag == "OS/2") os2 = ((($(b+9)*256 + $(b+10))*256 + $(b+11))*256 + $(b+12))
      if (tag == "fvar") fvar = 1
    }
    print (os2 == "" ? -1 : os2), fvar }')
  [ "${2:--1}" -ge 0 ] 2>/dev/null || return 1
  od -An -tu1 -v -j "$2" -N 64 "$1" 2>/dev/null | tr -s ' \n' '  ' | xawk -v V="$3" '{
    w = $5*256 + $6; fs = $63*256 + $64
    if (w > 0 && w < 10) w *= 100          # some old fonts use a 1-9 scale
    if (w < 1 || w > 1000) w = 0
    print w, fs % 2, V }'
}

# Prints "<file><TAB><weight><TAB><italic><TAB><variable>" for every font in a dir.
# The font metadata wins; the filename is used when the metadata is missing or
# says "Regular" while the name clearly says otherwise (common in free fonts).
style_list() {
  for f in $(font_files "$1"); do
    printf '%s\t%s\n' "$f" "$(font_meta "$1/$f")"
  done | xawk -F '\t' "$AWK_STYLE"'{
    split($2, m, " "); w = m[1] + 0; i = m[2] + 0; v = m[3] + 0
    fw = wt($1)
    if (w == 0 || (w == 400 && fw != 400)) w = fw
    if (it($1)) i = 1
    printf "%s\t%d\t%d\t%d\n", $1, w, i, v }'
}

plan() { # prints "source<TAB>target<TAB>role" for every target that gets a font
  [ -s "$ROLES" ] || return 0
  mkdir -p "$TMPD"
  pt=$TMPD/plan.$$
  : > "$pt.src"
  for id in $(used_fonts); do
    style_list "$ACTIVE/$id" | sed "s|^|$id$TAB|" >> "$pt.src"
  done
  list_targets > "$pt.tgt"
  # A variable font covers every weight, so it is a good (not perfect) match for any target.
  xawk -v A="$ACTIVE" -v RF="$ROLES" -v SF="$pt.src" "$AWK_STYLE$AWK_ROLE"'
    FILENAME == RF { p = index($0, "="); if (p) R[substr($0, 1, p - 1)] = substr($0, p + 1); next }
    FILENAME == SF { split($0, c, "\t"); n++; f[n]=c[1]; s[n]=c[2]; sw[n]=c[3]; si[n]=c[4]; sv[n]=c[5]; next }
    { b=$0; sub(/.*\//,"",b); r=role(b)
      id = ((r in R) && R[r] != "") ? R[r] : R["all"]
      if (id == "") next
      w=wt(b); i=it(b); best=0; bs=1e9
      for (k=1; k<=n; k++) { if (f[k] != id) continue
        sc=(sv[k] ? (d(sw[k],w) ? 50 : 0) : d(sw[k],w)) + (si[k]!=i ? 1000 : 0); if (sc<bs) { bs=sc; best=k } }
      if (best) print A "/" id "/" s[best] "\t" $0 "\t" r }' "$ROLES" "$pt.src" "$pt.tgt"
  rm -f "$pt.src" "$pt.tgt"
}

# Writes the replacement files into the module's own system/ tree, so Magisk /
# KernelSU / APatch mount them together with all other modules. Without this,
# another module that touches /system or /product can hide our bind mounts.
sync_tree() {
  tree=${MODDIR:?}/system
  rm -rf "$tree"
  [ -s "$ROLES" ] || return 0
  plan | while IFS="$TAB" read -r src tgt role; do
    case "$tgt" in
      /system/*) rel=${tgt#/system/} ;;
      /product/*|/system_ext/*|/vendor/*|/odm/*) rel=${tgt#/} ;;
      *) continue ;;   # e.g. /my_product: bind mount only
    esac
    dst=$tree/$rel
    mkdir -p "${dst%/*}"
    ln "$src" "$dst" 2>/dev/null || cp "$src" "$dst"
  done
  if [ -d "$tree" ]; then
    find "$tree" -type d -exec chmod 0755 {} + 2>/dev/null
    set_ctx "$tree"
  fi
}

bind_mounts() { # [check]: bind-mount every planned file (with "check": only files not replaced yet)
  ok=0; fail=0; skip=0
  plan > "$TMPD/mounts.list"
  while IFS="$TAB" read -r src tgt role; do
    if [ -n "$1" ] && cmp -s "$src" "$tgt" 2>/dev/null; then skip=$((skip + 1)); continue; fi
    if mount -o bind "$src" "$tgt" 2>/dev/null; then ok=$((ok + 1)); else fail=$((fail + 1)); log "mount failed: $tgt"; fi
  done < "$TMPD/mounts.list"
  rm -f "$TMPD/mounts.list"
  echo "$ok mounted, $skip already replaced, $fail failed"
}

# ---------------------------------------------------------------- commands

# Builds the whole status in one awk pass: forking is slow on Android, and the
# WebUI calls this often.
cmd_status() {
  st=$TMPD/status.$$
  list_targets > "$st.tgt"
  for id in $(sed -n 's/^[a-z]*=//p' "$ROLES" "$BOOTED" 2>/dev/null | sort -u); do
    printf '%s\t%s\n' "$id" "$(font_name "$id")"
  done > "$st.names"
  [ -f "$ROLES" ] && cp "$ROLES" "$st.roles" || : > "$st.roles"
  [ -f "$BOOTED" ] && cp "$BOOTED" "$st.booted" || : > "$st.booted"
  xawk -F '\t' "$AWK_ROLE"'
    function js(x) { gsub(/\\/, "\\\\", x); gsub(/"/, "\\\"", x); gsub(/[\001-\037]/, " ", x); return x }
    FILENAME == NF_ { nm[$1] = $2; next }
    FILENAME == RF_ { p = index($0, "="); if (p) R[substr($0, 1, p - 1)] = substr($0, p + 1); rs = rs $0 "\n"; next }
    FILENAME == BF_ { p = index($0, "="); if (p) B[substr($0, 1, p - 1)] = substr($0, p + 1); bs = bs $0 "\n"; next }
    { b = $0; sub(/.*\//, "", b); c[role(b)]++; c["all"]++ }
    END {
      split("all clock ui text apps", ids, " ")
      L["all"] = "Everywhere"; L["clock"] = "Clock"; L["ui"] = "System UI"; L["text"] = "System UI text"; L["apps"] = "Apps"
      D["all"] = "Every replaced font, except areas below that have their own font"
      D["clock"] = "Lock screen clock and the clock styles in Wallpaper & style (Google Sans Clock and others)"
      D["ui"] = "Status bar, quick settings, notification and Settings headings (Google Sans)"
      D["text"] = "Smaller text in quick settings, notifications and system apps (Google Sans Text)"
      D["apps"] = "Text in most apps and anything else that uses the default font (Roboto or your phone\047s own font)"
      out = ""
      for (k = 1; k <= 5; k++) {
        r = ids[k]; f = R[r]; bf = B[r]
        out = out (k > 1 ? "," : "") sprintf("{\"id\":\"%s\",\"label\":\"%s\",\"desc\":\"%s\",\"font\":\"%s\",\"fontName\":\"%s\",\"booted\":\"%s\",\"bootedName\":\"%s\",\"targets\":%d}", \
          r, L[r], js(D[r]), js(f), js(f == "" ? "" : nm[f]), js(bf), js(bf == "" ? "" : nm[bf]), c[r] + 0)
      }
      pending = (rs != bs) ? "true" : "false"
      printf "{\"ok\":true,\"pending\":%s,\"roles\":[%s],\"root\":\"%s\",\"android\":\"%s\",\"sdk\":\"%s\",\"device\":\"%s\",\"model\":\"%s\",\"http\":\"%s\",\"version\":\"%s\"}\n", \
        pending, out, js(ROOT), js(AND), js(SDK), js(DEV), js(MODEL), js(HTTP), js(VER)
    }' NF_="$st.names" RF_="$st.roles" BF_="$st.booted" \
      ROOT="$(root_impl)" AND="$(getprop ro.build.version.release)" SDK="$(getprop ro.build.version.sdk)" \
      DEV="$(getprop ro.product.device)" MODEL="$(getprop ro.product.model)" HTTP="$(http_client)" \
      VER="$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)" \
      "$st.names" "$st.roles" "$st.booted" "$st.tgt"
  rm -f "$st.tgt" "$st.names" "$st.roles" "$st.booted"
}

cmd_targets() {
  printf '['
  sep=
  for t in $(list_targets); do printf '%s"%s"' "$sep" "$(jstr "$t")"; sep=,; done
  printf ']\n'
}

cmd_plan() {
  printf '['
  sep=
  plan | while IFS="$TAB" read -r src tgt role; do
    f=${src#"$ACTIVE"/}
    printf '%s{"font":"%s","source":"%s","target":"%s","role":"%s"}' "$sep" "$(jstr "${f%%/*}")" "$(jstr "${src##*/}")" "$(jstr "$tgt")" "$role"; sep=,
  done
  printf ']\n'
}

cmd_library() {
  printf '['
  sep=
  for d in "$LIB"/*/; do
    [ -d "$d" ] || continue
    id=${d%/}; id=${id##*/}
    name=$(cat "$d/name.txt" 2>/dev/null || echo "$id")
    files=$(font_files "$d" | while read -r f; do printf '"%s",' "$(jstr "$f")"; done)
    roles=$(grep "=$id\$" "$ROLES" 2>/dev/null | cut -d= -f1 | while read -r r; do printf '"%s",' "$r"; done)
    printf '%s{"id":"%s","name":"%s","roles":[%s],"files":[%s]}' "$sep" "$(jstr "$id")" "$(jstr "$name")" "${roles%,}" "${files%,}"
    sep=,
  done
  printf ']\n'
}

download_dir() {
  for d in /storage/emulated/0/Download /sdcard/Download /data/media/0/Download; do
    [ -d "$d" ] && { echo "$d"; return; }
  done
}

cmd_downloads() {
  dl=$(download_dir)
  [ -n "$dl" ] || { echo '[]'; return; }
  printf '['
  find "$dl" -maxdepth 2 -type f \( -iname '*.zip' -o -iname '*.ttf' -o -iname '*.otf' \) 2>/dev/null |
  while read -r f; do echo "$(stat -c '%Y' "$f" 2>/dev/null || echo 0)$TAB$f"; done |
  sort -rn | head -n 80 | {
    sep=
    while IFS="$TAB" read -r mt f; do
      sz=$(stat -c '%s' "$f" 2>/dev/null || echo 0)
      printf '%s{"path":"%s","name":"%s","size":%s,"mtime":%s}' "$sep" "$(jstr "$f")" "$(jstr "${f##*/}")" "$sz" "$mt"
      sep=,
    done
  }
  printf ']\n'
}

collect_fonts() { # <file.zip|ttf|otf> <destdir>: extract the usable fonts into destdir
  work=$TMPD/extract.$$
  rm -rf "${work:?}" "${2:?}"; mkdir -p "$work/x" "$2"
  case "$(lower "$1")" in
    *.zip) xunzip "$1" "$work/x" || { rm -rf "${work:?}" "${2:?}"; die "Could not extract the zip file"; } ;;
    *.ttf|*.otf) cp "$1" "$work/x/" ;;
    *) rm -rf "${work:?}" "${2:?}"; die "Unsupported file (use .zip, .ttf or .otf)" ;;
  esac
  find "$work/x" -type f 2>/dev/null | while read -r f; do
    case "$f" in */__MACOSX/*) continue ;; esac
    b=${f##*/}
    case "$(lower "$b")" in *.ttf|*.otf) ;; *) continue ;; esac
    is_font "$f" || continue
    cp "$f" "$2/$(sanitize_file "$b")"
  done
  # Prefer .ttf when a zip ships both .ttf and .otf of the same face
  for o in "$2"/*.otf; do
    [ -f "$o" ] && [ -f "${o%.otf}.ttf" ] && rm -f "$o"
  done
  rm -rf "${work:?}"
}

cmd_import() { # <file.zip|ttf|otf> [display name]
  src=$1
  [ -f "$src" ] || die "File not found: $src"
  base=${src##*/}; base=${base%.*}
  name=${2:-$base}
  id=$(sanitize "$name")
  dest=$LIB/$id
  collect_fonts "$src" "$dest.new"
  n=$(font_files "$dest.new" | wc -l | tr -d ' ')
  if [ "$n" = 0 ]; then rm -rf "$dest.new"; die "No usable .ttf/.otf font found in $base"; fi
  printf '%s' "$name" > "$dest.new/name.txt"
  rm -rf "${dest:?}"; mv "$dest.new" "$dest"
  log "imported '$name' ($n files) from $src"
  printf '{"ok":true,"id":"%s","name":"%s","files":%s}\n' "$(jstr "$id")" "$(jstr "$name")" "$n"
}

cmd_download() { # <dafont slug> [display name]
  slug=$1
  case "$slug" in ''|*[!a-z0-9_]*) die "Invalid Dafont font id: $slug" ;; esac
  z=$(dafont_zip "$slug") || die "$z"
  out=$(cmd_import "$z" "${2:-$slug}")
  rc=$?
  rm -f "$z"
  echo "$out"
  return $rc
}

dafont_zip() { # <slug> -> path of the downloaded zip (cached, so preview + use downloads once)
  mkdir -p "$CACHE"
  z=$CACHE/$1.zip
  [ -s "$z" ] && { echo "$z"; return 0; }
  part=$z.$$.part
  http_get "https://dl.dafont.com/dl/?f=$1" "$part" || { echo "Download failed (no network access or no HTTPS client)"; return 1; }
  [ "$(head -c 2 "$part")" = "PK" ] || { rm -f "$part"; echo "Dafont did not return a zip file"; return 1; }
  mv -f "$part" "$z"
  echo "$z"
}

# Lists every face in a font with its weight / italic / variable flag.
# Default ("url" mode): the font files are placed in the WebUI folder (webroot/pv)
# and only their URLs are returned, so the WebView loads them itself instead of
# receiving megabytes of base64 through the shell bridge (which is slow).
# "b64" mode embeds the data instead, as a fallback.
cmd_inspect() { # lib <id> | dafont <slug> | file <path>   [url|b64]
  mode=${3:-url}
  budget=3145728
  work=$TMPD/inspect.$$
  case "$1" in
    lib)
      case "$2" in ''|*/*|.|..) die "Invalid id" ;; esac
      d=$LIB/$2
      [ -d "$d" ] || die "Font '$2' is not in the library" ;;
    dafont)
      case "$2" in ''|*[!a-z0-9_]*) die "Invalid Dafont font id: $2" ;; esac
      z=$(dafont_zip "$2") || die "$z"
      d=$work/fonts
      collect_fonts "$z" "$d" ;;
    file)
      [ -f "$2" ] || die "File not found: $2"
      d=$work/fonts
      collect_fonts "$2" "$d" ;;
    *) die "Usage: inspect lib <id> | dafont <slug> | file <path> [url|b64]" ;;
  esac
  mkdir -p "$work"
  style_list "$d" | sort -t "$TAB" -k3,3n -k2,2n > "$work/list"
  [ -s "$work/list" ] || { rm -rf "${work:?}"; die "No usable .ttf/.otf font found"; }
  if [ "$mode" = url ]; then
    key=$(date +%s)$$
    pv=$PREVIEW/$key
    mkdir -p "$pv"
  fi
  printf '{"ok":true,"files":['
  sep=
  while IFS="$TAB" read -r f w i v; do
    sz=$(stat -c %s "$d/$f" 2>/dev/null || echo 0)
    case "$f" in *.otf) mime=font/otf ;; *) mime=font/ttf ;; esac
    printf '%s{"file":"%s","weight":%s,"italic":%s,"variable":%s,"size":%s,"mime":"%s"' \
      "$sep" "$(jstr "$f")" "$w" "$([ "$i" = 1 ] && echo true || echo false)" "$([ "$v" = 1 ] && echo true || echo false)" "$sz" "$mime"
    if [ "$mode" = url ]; then
      ln "$d/$f" "$pv/$f" 2>/dev/null || cp "$d/$f" "$pv/$f"
      chmod 0644 "$pv/$f" 2>/dev/null
      printf ',"url":"pv/%s/%s"' "$key" "$f"
    elif [ "$sz" -le "$budget" ]; then
      budget=$((budget - sz))
      printf ',"data":"'
      if command -v base64 >/dev/null 2>&1; then base64 < "$d/$f"; else "$BB" base64 < "$d/$f"; fi | tr -d '\n\r '
      printf '"'
    fi
    printf '}'
    sep=,
  done < "$work/list"
  printf ']}\n'
  rm -rf "${work:?}"
}

# Several inspects in one call, run in parallel: inspect-many <kind> <arg> [<kind> <arg> ...]
# One root shell instead of one per font keeps the WebUI responsive.
cmd_inspect_many() {
  m=$TMPD/many.$$
  mkdir -p "$m"
  n=0
  while [ $# -ge 2 ]; do
    sh "$MODDIR/pixelfont.sh" inspect "$1" "$2" > "$m/$n" 2>/dev/null &
    n=$((n + 1))
    shift 2
  done
  wait
  printf '{"ok":true,"results":['
  k=0; sep=
  while [ $k -lt $n ]; do
    r=$(cat "$m/$k" 2>/dev/null)
    [ -n "$r" ] || r='{"ok":false,"error":"No output"}'
    printf '%s%s' "$sep" "$r"
    sep=,
    k=$((k + 1))
  done
  printf ']}\n'
  rm -rf "${m:?}"
}

# Lists one page of Dafont fonts.
#   browse top|new|bitmap [page]
#   browse theme <cat> [page]
#   browse search <url-encoded query> [page]
cmd_browse() {
  kind=$1; [ $# -gt 0 ] && shift
  case "$kind" in
    top|new|bitmap) url="https://www.dafont.com/$kind.php?"; page=$1 ;;
    theme)
      case "$1" in ''|*[!0-9]*) die "Invalid theme" ;; esac
      url="https://www.dafont.com/theme.php?cat=$1&"; page=$2 ;;
    search)
      case "$1" in ''|*[!A-Za-z0-9%._~+-]*) die "Invalid search query" ;; esac
      url="https://www.dafont.com/search.php?q=$1&"; page=$2 ;;
    *) die "Usage: browse top|new|bitmap|theme <cat>|browse top|new|bitmap|theme <cat>|search <query> [page] | cleanup | storage | config | config-set <key> <value>" ;;
  esac
  case "$page" in ''|*[!0-9]*) page=1 ;; esac
  mkdir -p "$TMPD"
  h=$TMPD/browse.$$.html
  http_get "${url}page=$page" "$h" || die "Could not reach dafont.com"
  xawk -v PAGE="$page" -v Q="'" -v HI="$(high_bytes)" '
    BEGIN {
      for (k = 1; k <= 128; k++) W[k] = 127 + k
      # Windows-1252 characters in the 0x80-0x9F range
      split("8364 0 8218 402 8222 8230 8224 8225 710 8240 352 8249 338 0 381 0 0 8216 8217 8220 8221 8226 8211 8212 732 8482 353 8250 339 0 382 376", C, " ")
      for (k = 1; k <= 32; k++) if (C[k] + 0 > 0) W[k] = C[k] + 0
    }
    # JSON-escape; Latin-1/CP1252 bytes become \uXXXX so the output is pure ASCII
    function js(s,  o, i, c, k) { gsub(/\\/,"\\\\",s); gsub(/"/,"\\\"",s); gsub(/[\001-\037]/," ",s)
      o = ""
      for (i = 1; i <= length(s); i++) { c = substr(s, i, 1); k = index(HI, c); o = o (k > 0 ? sprintf("\\u%04x", W[k]) : c) }
      return o }
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function grab(b, re,  m) { if (match(b, re)) return substr(b, RSTART, RLENGTH); return "" }
    { html = html $0 " " }
    END {
      s = html; pages = PAGE + 0
      while (match(s, /[?&]page=[0-9]+/)) { v = substr(s, RSTART, RLENGTH); sub(/.*=/, "", v); if (v + 0 > pages) pages = v + 0; s = substr(s, RSTART + RLENGTH) }
      n = split(html, B, /<div class="lv1left/)
      printf "{\"ok\":true,\"page\":%d,\"pages\":%d,\"fonts\":[", PAGE, pages
      sep = ""
      for (k = 2; k <= n; k++) {
        b = B[k]
        slug = grab(b, "dl[.]dafont[.]com/dl/[?]f=[A-Za-z0-9_]+"); sub(/.*f=/, "", slug)
        if (slug == "" || (slug in seen)) continue
        seen[slug] = 1
        name = grab(b, "<strong>[^<]*</strong>"); gsub(/<[^>]*>/, "", name); name = trim(name)
        if (name == "") { name = slug; gsub(/_/, " ", name) }
        author = grab(b, " by <a [^>]*>[^<]*</a>"); sub(/<\/a>$/, "", author); sub(/.*>/, "", author)
        lic = grab(b, "class=\"tdn help black\"[^>]*>[^<]*"); sub(/.*>/, "", lic)
        size = grab(b, "class=\"dl\" title=\"[^\"]*\""); sub(/.*title="/, "", size); sub(/"$/, "", size)
        prev = grab(b, "background-image:url[(][^)]*[)]"); sub(/^background-image:url\(/, "", prev); sub(/\)$/, "", prev)
        gsub(/"/, "", prev); gsub(Q, "", prev)
        if (prev ~ /^\//) prev = "https://www.dafont.com" prev
        dls = grab(b, "[0-9,]+ downloads"); sub(/ downloads/, "", dls)
        printf "%s{\"slug\":\"%s\",\"name\":\"%s\",\"author\":\"%s\",\"license\":\"%s\",\"size\":\"%s\",\"downloads\":\"%s\",\"preview\":\"%s\"}", \
          sep, js(slug), js(name), js(trim(author)), js(trim(lic)), js(size), js(dls), js(prev)
        sep = ","
      }
      printf "]}\n"
    }' "$h"
  rm -f "$h"
}

high_bytes() { # the 128 bytes 0x80..0xFF, in order
  i=128
  while [ $i -le 255 ]; do
    # shellcheck disable=SC2059
    printf "\\$(printf %o $i)"
    i=$((i + 1))
  done
}

# Deletes every temporary file (preview downloads, extracted fonts, scratch lists).
cmd_cleanup() {
  rm -rf "${CACHE:?}" "${TMPD:?}" "${PREVIEW:?}"
  mkdir -p "$TMPD"
  echo '{"ok":true}'
}

dir_kb() { [ -d "$1" ] && du -sk "$1" 2>/dev/null | cut -f1 || echo 0; }

cmd_storage() {
  printf '{"ok":true,"tempKB":%s,"libraryKB":%s}\n' "$(( $(dir_kb "$CACHE") + $(dir_kb "$TMPD") + $(dir_kb "$PREVIEW") ))" "$(dir_kb "$LIB")"
}

# WebUI settings, stored as key=value lines in $DATA/ui.conf
CONF=$DATA/ui.conf
cmd_config() {
  printf '{"ok":true'
  [ -f "$CONF" ] && while IFS= read -r line; do
    k=${line%%=*}; v=${line#*=}
    case "$k" in ''|*[!a-z_]*) continue ;; esac
    printf ',"%s":"%s"' "$k" "$(jstr "$v")"
  done < "$CONF"
  printf '}\n'
}

cmd_config_set() { # <key> <value>
  case "$1" in ''|*[!a-z_]*) die "Invalid setting name" ;; esac
  v=$(printf '%s' "$2" | tr -d '\n\r' | cut -c1-200)
  touch "$CONF"
  grep -v "^$1=" "$CONF" > "$CONF.tmp" 2>/dev/null
  printf '%s=%s\n' "$1" "$v" >> "$CONF.tmp"
  mv -f "$CONF.tmp" "$CONF"
  echo '{"ok":true}'
}

cmd_apply() { # <library id> [role, default: all]
  id=$1; role=${2:-all}
  valid_role "$role" || die "Unknown area: $role"
  case "$id" in ''|*/*|.|..) die "Invalid id" ;; esac
  d=$LIB/$id
  [ -d "$d" ] || die "Font '$id' is not in the library"
  [ -n "$(font_files "$d")" ] || die "Font '$id' has no font files"
  ensure_active "$id"
  roles_set "$role" "$id"
  gc_active
  sync_tree
  echo 0 > "$BOOTCOUNT"
  update_desc
  log "applied '$id' to $role"
  n=$(plan | grep -c "^$ACTIVE/$id/")
  printf '{"ok":true,"id":"%s","role":"%s","targets":%s,"reboot":true}\n' "$(jstr "$id")" "$role" "${n:-0}"
}

cmd_unset() { # <role>: the area goes back to following "Everywhere" (or the stock font for "all")
  valid_role "$1" || die "Unknown area: $1"
  roles_set "$1" ""
  gc_active
  sync_tree
  update_desc
  log "cleared font for $1"
  echo '{"ok":true,"reboot":true}'
}

do_reset() {
  rm -rf "${ACTIVE:?}" "${MODDIR:?}/system"
  rm -f "$ROLES"
  mkdir -p "$ACTIVE"
  echo 0 > "$BOOTCOUNT"
}

cmd_reset() {
  do_reset
  update_desc
  log "reset to stock font"
  echo '{"ok":true,"reboot":true}'
}

cmd_delete() { # <library id>
  id=$1
  case "$id" in ''|*/*|.|..) die "Invalid id" ;; esac
  grep -q "=$id\$" "$ROLES" 2>/dev/null && die "This font is in use. Pick another font for that area or reset first."
  rm -rf "${LIB:?}/$id"
  echo '{"ok":true}'
}

cmd_open() { # <https url>  open in the default browser
  case "$1" in https://*) ;; *) die "Only https links can be opened" ;; esac
  am start -a android.intent.action.VIEW -d "$1" >/dev/null 2>&1 || die "Could not open a browser"
  echo '{"ok":true}'
}

cmd_reboot() {
  echo '{"ok":true}'
  sync
  (sleep 1; svc power reboot 2>/dev/null || reboot) >/dev/null 2>&1 &
}

cmd_log() {
  printf '{"ok":true,"log":"'
  tail -n 80 "$LOG" 2>/dev/null | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\t' ' ' | xawk '{ printf "%s\\n", $0 }'
  printf '"}\n'
}

# Font check: every font file on the device, whether PixelFont targets it, and
# whether the replacement is really live right now. Runs in init's mount
# namespace when possible, so it sees exactly what apps see.
cmd_check() {
  if [ -z "$PF_INNER" ] && [ "$(readlink /proc/self/ns/mnt 2>/dev/null)" != "$(readlink /proc/1/ns/mnt 2>/dev/null)" ]; then
    for ns in nsenter "$BB nsenter"; do
      # shellcheck disable=SC2086
      out=$(PF_INNER=1 $ns -t 1 -m -- sh "$0" check 2>/dev/null) && [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
    done
  fi
  ns_note=app
  [ "$(readlink /proc/self/ns/mnt 2>/dev/null)" = "$(readlink /proc/1/ns/mnt 2>/dev/null)" ] && ns_note=global
  ck=$TMPD/check.$$
  rm -f "$TCACHE"
  plan > "$ck.plan"
  list_targets > "$ck.tgt"
  {
    for d in $FONT_DIRS; do
      for b in $(font_files "$d"); do readlink -f "$d/$b" 2>/dev/null || echo "$d/$b"; done
    done
    find /data/fonts/files -type f \( -name '*.ttf' -o -name '*.otf' \) 2>/dev/null
  } | sort -u > "$ck.all"
  # path<TAB>role-if-targeted<TAB>planned source
  xawk -v PF="$ck.plan" -v TF="$ck.tgt" "$AWK_ROLE"'
    FILENAME == PF { split($0, c, "\t"); src[c[2]] = c[1]; next }
    FILENAME == TF { tg[$0] = 1; next }
    { b = $0; sub(/.*\//, "", b); print $0 "\t" (($0 in tg) ? role(b) : "") "\t" src[$0] }' "$ck.plan" "$ck.tgt" "$ck.all" > "$ck.rows"
  # What the apps that draw the clock, quick settings and app names really see.
  # Module mounts can be removed inside app processes (e.g. KernelSU "Umount
  # modules"), and fonts that are not preloaded are opened later by each app.
  procs=
  : > "$ck.procdiag"
  for pkg in com.android.systemui com.google.android.apps.nexuslauncher com.android.launcher3 com.android.settings; do
    pid=$(pidof "$pkg" 2>/dev/null | cut -d' ' -f1)
    [ -n "$pid" ] && [ -d "/proc/$pid/root" ] || continue
    yours=0; stock=0
    : > "$ck.stock"
    while IFS="$TAB" read -r src tgt role; do
      if cmp -s "$src" "/proc/$pid/root$tgt" 2>/dev/null; then yours=$((yours + 1)); else stock=$((stock + 1)); echo "  stock: $tgt" >> "$ck.stock"; fi
    done < "$ck.plan"
    pm=$(grep -c '/fonts/' "/proc/$pid/mountinfo" 2>/dev/null); pm=${pm:-0}
    {
      echo "== $pkg (pid $pid): $yours files show your font, $stock show stock, $pm font mounts visible"
      head -n 20 "$ck.stock"
      echo "  font files loaded:"
      grep -oE '/[^ ]+\.(ttf|otf|ttc)' "/proc/$pid/maps" 2>/dev/null | sort -u | head -n 25 | sed 's/^/    /'
      grep -oE '/[^ ]+\.apk' "/proc/$pid/maps" 2>/dev/null | sort -u | head -n 8 | sed 's/^/    apk: /'
    } >> "$ck.procdiag"
    procs="$procs{\"pkg\":\"$pkg\",\"yours\":$yours,\"stock\":$stock,\"mounts\":$pm},"
  done

  # Raw details for troubleshooting (shown in the copied report)
  {
    echo "fingerprint: $(getprop ro.build.fingerprint)"
    for x in $XML_FILES /product/etc/fonts_customization.xml /system_ext/etc/fonts_customization.xml; do
      [ -f "$x" ] || continue
      echo "== $x"
      case "$x" in
        *customization*) grep -oE '<family[^>]*>|[A-Za-z0-9_.-]+\.(ttf|otf)' "$x" 2>/dev/null | head -n 80 ;;
        *) xawk '/<family/ { inf = ($0 ~ /name="sans-serif"/) } inf' "$x" 2>/dev/null | grep -oE '<family[^>]*>|[A-Za-z0-9_.-]+\.(ttf|otf)' | head -n 30 ;;
      esac
    done | xawk '!seen[$0]++'
    echo "== font mounts"
    grep -E ' /[^ ]*fonts' /proc/self/mounts 2>/dev/null | cut -d' ' -f1-3 | head -n 60
    echo "== /data/fonts"
    find /data/fonts -maxdepth 3 2>/dev/null | head -n 40
    cat "$ck.procdiag" 2>/dev/null
  } > "$ck.diag" 2>/dev/null
  diag=$(sed 's/\\/\\\\/g; s/"/\\"/g' "$ck.diag" | tr -d '\r' | xawk '{ printf "%s\\n", $0 }')
  mc=$(grep -c ' /[a-z_/]*fonts/' /proc/self/mounts 2>/dev/null); mc=${mc:-0}
  printf '{"ok":true,"namespace":"%s","mounts":%s,"root":"%s","procs":[%s],"diag":"%s","files":[' "$ns_note" "$mc" "$(root_impl)" "${procs%,}" "$diag"
  sep=
  while IFS="$TAB" read -r f role src; do
    if [ -n "$src" ]; then
      if cmp -s "$src" "$f" 2>/dev/null; then st=replaced; else st=not_replaced; fi
    elif [ -n "$role" ]; then st=stock
    else st=untouched; fi
    printf '%s{"path":"%s","role":"%s","status":"%s","source":"%s"}' "$sep" "$(jstr "$f")" "$role" "$st" "$(jstr "${src##*/}")"
    sep=,
  done < "$ck.rows"
  printf ']}\n'
  rm -f "$ck.plan" "$ck.tgt" "$ck.all" "$ck.rows" "$ck.diag" "$ck.procdiag" "$ck.stock"
}

# Called from post-fs-data.sh: before zygote starts and before the root manager
# mounts module files.
cmd_boot_mount() {
  c=$(cat "$BOOTCOUNT" 2>/dev/null); case "$c" in ''|*[!0-9]*) c=0 ;; esac
  if [ "$c" -ge "$BOOT_GUARD" ]; then
    log "boot guard: $c boots did not complete, reverting to the stock font"
    do_reset
    rm -f "$BOOTED"
    update_desc
    return 0
  fi
  if [ ! -s "$ROLES" ]; then
    rm -rf "${MODDIR:?}/system"
    rm -f "$BOOTED"
    echo 0 > "$BOOTCOUNT"
    update_desc
    return 0
  fi
  echo $((c + 1)) > "$BOOTCOUNT"
  rm -f "$TCACHE"
  chcon -R "$FONT_CTX" "$ACTIVE" 2>/dev/null
  sync_tree
  log "boot: $(tr '\n' ' ' < "$ROLES")- $(bind_mounts)"
  hide_updated_fonts
  cp "$ROLES" "$BOOTED"
  update_desc
}

# Android can receive newer versions of system fonts (e.g. Google Sans) as
# "updatable fonts" in /data/fonts/files, and prefers them over the files in
# /system and /product, so replacing the system files has no effect for them.
# If such an update exists for a UI font, hide the folder behind an empty one
# for this boot (nothing is deleted; it comes back after Reset + reboot).
hide_updated_fonts() {
  [ -d /data/fonts/files ] || return 0
  hit=$(find /data/fonts/files -type f \( -name '*.ttf' -o -name '*.otf' \) 2>/dev/null | while read -r f; do
    b=${f##*/}
    is_excluded "$b" && continue
    is_ui_font "$b" && echo "$b"
  done | sort -u | tr '\n' ' ')
  [ -n "$hit" ] || return 0
  e=$DATA/no_font_updates
  mkdir -p "$e"
  chown 1000:1000 "$e" 2>/dev/null
  chmod 0700 "$e"
  chcon u:object_r:font_data_file:s0 "$e" 2>/dev/null
  if mount -o bind "$e" /data/fonts/files 2>/dev/null; then
    log "hid updated system fonts in /data/fonts so your font is used: $hit"
  else
    log "could not hide updated system fonts in /data/fonts: $hit"
  fi
}

# Called from post-mount.sh (KernelSU / APatch) after all modules are mounted:
# re-mount anything another module's overlay hid.
cmd_boot_remount() {
  [ -s "$ROLES" ] || return 0
  log "post-mount: $(bind_mounts check)"
}

# Called from service.sh once boot has completed.
cmd_boot_done() {
  echo 0 > "$BOOTCOUNT"
  rm -rf "${TMPD:?}" "${CACHE:?}" "${PREVIEW:?}" 2>/dev/null
  update_desc
}

usage() {
  cat <<'EOF'
{"ok":true,"usage":"pixelfont.sh status | library | downloads | targets | plan | browse top|new|bitmap|theme <cat>|search <query> [page] | cleanup | storage | config | config-set <key> <value> | download <dafont_id> [name] | import <file> [name] | apply <id> [all|clock|ui|text|apps] | unset <area> | check | reset | delete <id> | inspect lib <id>|dafont <slug>|file <path> | open <https-url> | reboot | log"}
EOF
}

mkdir -p "$DATA" "$LIB" "$TMPD" "$ACTIVE"
migrate_state
cmd=$1; [ $# -gt 0 ] && shift
case "$cmd" in
  status) cmd_status ;;
  library|list) cmd_library ;;
  downloads) cmd_downloads ;;
  targets) cmd_targets ;;
  plan) cmd_plan ;;
  browse) cmd_browse "$@" ;;
  search) cmd_browse search "$@" ;;
  cleanup) cmd_cleanup ;;
  storage) cmd_storage ;;
  config) cmd_config ;;
  config-set) cmd_config_set "$@" ;;
  download) cmd_download "$@" ;;
  import|install) cmd_import "$@" ;;
  apply|set) cmd_apply "$@" ;;
  unset) cmd_unset "$@" ;;
  check) cmd_check ;;
  reset) cmd_reset ;;
  delete|remove) cmd_delete "$@" ;;
  inspect|preview) cmd_inspect "$@" ;;
  inspect-many) cmd_inspect_many "$@" ;;
  open) cmd_open "$@" ;;
  reboot) cmd_reboot ;;
  log) cmd_log ;;
  boot-mount) cmd_boot_mount ;;
  boot-remount) cmd_boot_remount ;;
  boot-done) cmd_boot_done ;;
  *) usage ;;
esac
