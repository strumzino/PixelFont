#!/system/bin/sh
# PixelFont core helper.
#
# Every command prints a single JSON value on stdout so the WebUI can parse it.
# It also works from a root shell:
#   su -c sh /data/adb/modules/pixelfont/pixelfont.sh help
#
# How it works: the chosen font is copied to /data/adb/pixelfont/active and,
# at post-fs-data (before zygote starts), it is bind-mounted over the system's
# UI font files (Roboto*, Google Sans*, OEM sans fonts and whatever fonts.xml
# lists for "sans-serif"). Nothing in /system is modified, so "Reset" plus a
# reboot always brings back the stock font.

MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd)
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/pixelfont

DATA=${PF_DATA:-/data/adb/pixelfont}
LIB=$DATA/library
ACTIVE=$DATA/active
STATE=$DATA/active.name
BOOTED=$DATA/booted.name
BOOTCOUNT=$DATA/bootcount
TMPD=$DATA/tmp
CACHE=$DATA/cache
LOG=$DATA/pixelfont.log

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
  active=$(cat "$STATE" 2>/dev/null)
  booted=$(cat "$BOOTED" 2>/dev/null)
  if [ -n "$active" ]; then
    name=$(cat "$LIB/$active/name.txt" 2>/dev/null || echo "$active")
    st="Font: $name"
  else
    st="stock font"
  fi
  [ "$active" != "$booted" ] && st="$st (reboot to apply)"
  st=$(printf '%s' "$st" | tr -d '|\n\\&')
  sed -i "s|^description=.*|description=Pick any font from Dafont and make it your system font. Open the WebUI to choose a font. Status: $st.|" "$prop"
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

list_targets() {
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

plan() { # prints "source<TAB>target" for every target
  [ -d "$ACTIVE" ] || return 0
  mkdir -p "$TMPD"
  style_list "$ACTIVE" > "$TMPD/src.list"
  [ -s "$TMPD/src.list" ] || return 0
  list_targets > "$TMPD/tgt.list"
  # A variable font covers every weight, so it is a good (not perfect) match for any target.
  xawk -v A="$ACTIVE" "$AWK_STYLE"'
    FNR==NR { split($0, c, "\t"); n++; s[n]=c[1]; sw[n]=c[2]; si[n]=c[3]; sv[n]=c[4]; next }
    { b=$0; sub(/.*\//,"",b); w=wt(b); i=it(b); best=0; bs=1e9
      for (k=1; k<=n; k++) { sc=(sv[k] ? (d(sw[k],w) ? 50 : 0) : d(sw[k],w)) + (si[k]!=i ? 1000 : 0); if (sc<bs) { bs=sc; best=k } }
      if (best) print A "/" s[best] "\t" $0 }' "$TMPD/src.list" "$TMPD/tgt.list"
}

# ---------------------------------------------------------------- commands

cmd_status() {
  active=$(cat "$STATE" 2>/dev/null)
  booted=$(cat "$BOOTED" 2>/dev/null)
  aname=; [ -n "$active" ] && aname=$(cat "$LIB/$active/name.txt" 2>/dev/null || echo "$active")
  bname=; [ -n "$booted" ] && bname=$(cat "$LIB/$booted/name.txt" 2>/dev/null || echo "$booted")
  pending=false; [ "$active" != "$booted" ] && pending=true
  ntg=$(list_targets | wc -l | tr -d ' ')
  printf '{"ok":true,"active":"%s","activeName":"%s","booted":"%s","bootedName":"%s","pending":%s,"root":"%s","android":"%s","sdk":"%s","device":"%s","model":"%s","http":"%s","targets":%s,"version":"%s"}\n' \
    "$(jstr "$active")" "$(jstr "$aname")" "$(jstr "$booted")" "$(jstr "$bname")" "$pending" "$(root_impl)" \
    "$(jstr "$(getprop ro.build.version.release)")" "$(jstr "$(getprop ro.build.version.sdk)")" \
    "$(jstr "$(getprop ro.product.device)")" "$(jstr "$(getprop ro.product.model)")" "$(http_client)" "${ntg:-0}" "$(jstr "$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null)")"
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
  plan | while IFS="$TAB" read -r src tgt; do
    printf '%s{"source":"%s","target":"%s"}' "$sep" "$(jstr "${src##*/}")" "$(jstr "$tgt")"; sep=,
  done
  printf ']\n'
}

cmd_library() {
  active=$(cat "$STATE" 2>/dev/null)
  printf '['
  sep=
  for d in "$LIB"/*/; do
    [ -d "$d" ] || continue
    id=${d%/}; id=${id##*/}
    name=$(cat "$d/name.txt" 2>/dev/null || echo "$id")
    files=$(font_files "$d" | while read -r f; do printf '"%s",' "$(jstr "$f")"; done)
    isact=false; [ "$id" = "$active" ] && isact=true
    printf '%s{"id":"%s","name":"%s","active":%s,"files":[%s]}' "$sep" "$(jstr "$id")" "$(jstr "$name")" "$isact" "${files%,}"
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
  rm -rf "$work" "$2"; mkdir -p "$work/x" "$2"
  case "$(lower "$1")" in
    *.zip) xunzip "$1" "$work/x" || { rm -rf "$work" "$2"; die "Could not extract the zip file"; } ;;
    *.ttf|*.otf) cp "$1" "$work/x/" ;;
    *) rm -rf "$work" "$2"; die "Unsupported file (use .zip, .ttf or .otf)" ;;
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
  rm -rf "$work"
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
  rm -rf "$dest"; mv "$dest.new" "$dest"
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

# Lists every face in a font with its weight / italic / variable flag and the
# font data (base64) so the WebUI can render each weight.
# Extracted files live in a per-call temp dir that is deleted before returning.
cmd_inspect() { # lib <id> | dafont <slug> | file <path>   [max bytes of font data]
  budget=${3:-8388608}
  case "$budget" in ''|*[!0-9]*) budget=8388608 ;; esac
  work=$TMPD/inspect.$$
  case "$1" in
    lib)
      d=$LIB/$2
      case "$2" in ''|*/*|.|..) die "Invalid id" ;; esac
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
    *) die "Usage: inspect lib <id> | dafont <slug> | file <path>" ;;
  esac
  mkdir -p "$work"
  style_list "$d" | sort -t "$TAB" -k3,3n -k2,2n > "$work/list"
  [ -s "$work/list" ] || { rm -rf "$work"; die "No usable .ttf/.otf font found"; }
  printf '{"ok":true,"files":['
  sep=
  while IFS="$TAB" read -r f w i v; do
    sz=$(stat -c %s "$d/$f" 2>/dev/null || echo 0)
    case "$f" in *.otf) mime=font/otf ;; *) mime=font/ttf ;; esac
    printf '%s{"file":"%s","weight":%s,"italic":%s,"variable":%s,"size":%s,"mime":"%s","data":"' \
      "$sep" "$(jstr "$f")" "$w" "$([ "$i" = 1 ] && echo true || echo false)" "$([ "$v" = 1 ] && echo true || echo false)" "$sz" "$mime"
    if [ "$sz" -le "$budget" ]; then
      budget=$((budget - sz))
      if command -v base64 >/dev/null 2>&1; then base64 < "$d/$f"; else "$BB" base64 < "$d/$f"; fi | tr -d '\n\r '
    fi
    printf '"}'
    sep=,
  done < "$work/list"
  printf ']}\n'
  rm -rf "$work"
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
  rm -rf "$CACHE" "$TMPD"
  mkdir -p "$TMPD"
  echo '{"ok":true}'
}

dir_kb() { [ -d "$1" ] && du -sk "$1" 2>/dev/null | cut -f1 || echo 0; }

cmd_storage() {
  printf '{"ok":true,"tempKB":%s,"libraryKB":%s}\n' "$(( $(dir_kb "$CACHE") + $(dir_kb "$TMPD") ))" "$(dir_kb "$LIB")"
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

cmd_apply() { # <library id>
  id=$1
  d=$LIB/$id
  [ -n "$id" ] && [ -d "$d" ] || die "Font '$id' is not in the library"
  [ -n "$(font_files "$d")" ] || die "Font '$id' has no font files"
  rm -rf "$ACTIVE.new"; mkdir -p "$ACTIVE.new"
  for f in $(font_files "$d"); do cp "$d/$f" "$ACTIVE.new/$f"; done
  set_ctx "$ACTIVE.new"
  rm -rf "$ACTIVE"; mv "$ACTIVE.new" "$ACTIVE"
  printf '%s' "$id" > "$STATE"
  echo 0 > "$BOOTCOUNT"
  update_desc
  log "applied '$id'"
  n=$(plan | wc -l | tr -d ' ')
  printf '{"ok":true,"id":"%s","targets":%s,"reboot":true}\n' "$(jstr "$id")" "${n:-0}"
}

do_reset() {
  rm -rf "$ACTIVE" "$ACTIVE.new"
  : > "$STATE"
  echo 0 > "$BOOTCOUNT"
}

cmd_reset() {
  mkdir -p "$DATA"
  do_reset
  update_desc
  log "reset to stock font"
  echo '{"ok":true,"reboot":true}'
}

cmd_delete() { # <library id>
  id=$1
  case "$id" in ''|*/*|.|..) die "Invalid id" ;; esac
  [ "$id" = "$(cat "$STATE" 2>/dev/null)" ] && die "This font is in use. Reset or pick another font first."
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

# Called from post-fs-data.sh, before zygote starts.
cmd_boot_mount() {
  mkdir -p "$DATA"
  c=$(cat "$BOOTCOUNT" 2>/dev/null); case "$c" in ''|*[!0-9]*) c=0 ;; esac
  if [ "$c" -ge "$BOOT_GUARD" ]; then
    log "boot guard: $c boots did not complete, reverting to the stock font"
    do_reset
    : > "$BOOTED"
    update_desc
    return 0
  fi
  if [ ! -s "$STATE" ] || [ -z "$(font_files "$ACTIVE")" ]; then
    : > "$BOOTED"; echo 0 > "$BOOTCOUNT"
    update_desc
    return 0
  fi
  echo $((c + 1)) > "$BOOTCOUNT"
  chcon -R "$FONT_CTX" "$ACTIVE" 2>/dev/null
  ok=0; fail=0
  plan > "$TMPD/mounts.list"
  while IFS="$TAB" read -r src tgt; do
    if mount -o bind "$src" "$tgt" 2>/dev/null; then ok=$((ok + 1)); else fail=$((fail + 1)); log "mount failed: $tgt"; fi
  done < "$TMPD/mounts.list"
  cp "$STATE" "$BOOTED"
  log "boot: mounted $(cat "$STATE") over $ok font files ($fail failed)"
  update_desc
}

# Called from service.sh once boot has completed.
cmd_boot_done() {
  echo 0 > "$BOOTCOUNT"
  rm -rf "$TMPD" "$CACHE" 2>/dev/null
  update_desc
}

usage() {
  cat <<'EOF'
{"ok":true,"usage":"pixelfont.sh status | library | downloads | targets | plan | browse top|new|bitmap|theme <cat>|search <query> [page] | cleanup | storage | config | config-set <key> <value> | download <dafont_id> [name] | import <file> [name] | apply <id> | reset | delete <id> | inspect lib <id>|dafont <slug>|file <path> | open <https-url> | reboot | log"}
EOF
}

mkdir -p "$DATA" "$LIB" "$TMPD"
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
  reset) cmd_reset ;;
  delete|remove) cmd_delete "$@" ;;
  inspect|preview) cmd_inspect "$@" ;;
  open) cmd_open "$@" ;;
  reboot) cmd_reboot ;;
  log) cmd_log ;;
  boot-mount) cmd_boot_mount ;;
  boot-done) cmd_boot_done ;;
  *) usage ;;
esac
