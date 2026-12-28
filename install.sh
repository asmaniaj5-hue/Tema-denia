#!/bin/bash
# Installer Tema Denia untuk Pterodactyl.
# Pakai:  bash <(curl -fsSL https://raw.githubusercontent.com/asmaniaj5-hue/Tema-denia/main/install.sh)
# Opsional (env): DENIA_AI_KEY, DENIA_AI_URL, PANEL (default /var/www/pterodactyl)
#
# Perbaikan dibanding versi lama:
#  - Lokasi file tema dicari otomatis (login.html boleh di src/, tema-denia/, atau langsung di root arsip),
#    jadi tidak lagi gagal "cp: cannot stat .../src/login.html".
#  - Arsip dicek dulu (rusak/kosong -> coba nama file cadangan), semua file wajib diverifikasi sebelum menyentuh panel.
#  - Izin storage/ & bootstrap/cache dikembalikan ke user web setelah artisan dijalankan
#    (penyebab panel 503 "tempnam(): file created in the system's temporary directory").
#  - Kalau ada langkah gagal, semua file panel dikembalikan seperti semula (exit 1).

BASE_URL="https://raw.githubusercontent.com/asmaniaj5-hue/Tema-denia/main"
ARCHIVES="tema-denia_tar.gz tema-denia.tar.gz"
P="${PANEL:-/var/www/pterodactyl}"
VER=0   # diisi otomatis dari hash widget.js + login.html (lihat bawah)

say(){ echo "[denia] $*"; }
die(){ echo "GAGAL: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "jalankan sebagai root"
[ -f "$P/artisan" ] || die "panel tidak ditemukan di $P"
command -v python3 >/dev/null 2>&1 || die "python3 belum terpasang"
command -v php >/dev/null 2>&1 || die "php belum terpasang"

TMP=$(mktemp -d) || die "gagal membuat folder sementara"
BK="/root/denia-backup-$(date +%s)"
mkdir -p "$BK"
TOUCHED=0
cleanup(){ rm -rf "$TMP"; }
trap cleanup EXIT

# ---------- 1. Ambil sumber tema ----------
find_src(){
  # cari folder yang berisi login.html + widget.js + server/ (kedalaman berapa pun)
  local f d
  while IFS= read -r f; do
    d=$(dirname "$f")
    if [ -f "$d/widget.js" ] && [ -f "$d/server/DeniaController.php" ]; then echo "$d"; return 0; fi
  done < <(find "$1" -type f -name login.html 2>/dev/null)
  return 1
}

SRC=""; FALLBACK=""
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)"
if [ -n "$HERE" ] && [ -f "$HERE/login.html" ] && [ -f "$HERE/widget.js" ]; then
  SRC="$HERE"; say "pakai file lokal di $SRC"
elif [ -n "$HERE" ] && [ -f "$HERE/tema-denia/login.html" ]; then
  SRC="$HERE/tema-denia"; say "pakai file lokal di $SRC"
else
  for a in $ARCHIVES; do
    say "mengunduh $a ..."
    rm -rf "$TMP/dl" "$TMP/x"; mkdir -p "$TMP/dl" "$TMP/x"
    curl -fsSL --retry 3 --max-time 180 -o "$TMP/dl/$a" "$BASE_URL/$a?nocache=$(date +%s)" || { say "  gagal unduh $a"; continue; }
    tar -tzf "$TMP/dl/$a" >/dev/null 2>&1 || { say "  $a bukan arsip tar.gz yang valid"; continue; }
    tar -xzf "$TMP/dl/$a" -C "$TMP/x" 2>/dev/null || { say "  gagal ekstrak $a"; continue; }
    if S=$(find_src "$TMP/x"); then
      say "  tema ketemu di: ${S#$TMP/x/}"
      if grep -q policePost "$S/server/DeniaController.php"; then SRC="$S"; break; fi
      if [ -z "$FALLBACK" ]; then
        say "  $a versi lama (tanpa Police AI), coba arsip lain dulu ..."
        FALLBACK="$TMP/keep"; rm -rf "$FALLBACK"; mkdir -p "$FALLBACK"; cp -a "$S/." "$FALLBACK/"
      fi
      continue
    fi
    say "  login.html/widget.js/server tidak ada di $a"
  done
  [ -n "$SRC" ] || { [ -n "$FALLBACK" ] && SRC="$FALLBACK" && say "pakai arsip versi lama (BELUM ada Police AI, unggah tema-denia_tar.gz terbaru ke repo)"; }
fi
[ -n "$SRC" ] || die "file tema tidak ditemukan di arsip (cek isi repo: harus ada login.html, widget.js, server/, assets/)"

# versi cache-buster otomatis: berubah tiap isi widget.js / login.html berubah
VER=$(cat "$SRC/widget.js" "$SRC/login.html" 2>/dev/null | md5sum | cut -c1-10)
[ -n "$VER" ] || VER=$(date +%s)
say "versi tema: $VER"

for f in login.html widget.js server/DeniaController.php server/DeniaMaintenance.php server/patch.py server/routes.snippet; do
  [ -s "$SRC/$f" ] || die "file wajib tidak ada/kosong di arsip: $f"
done

# ---------- 2. Backup & rollback ----------
FILES="app/Http/Controllers/DeniaController.php app/Http/Middleware/DeniaMaintenance.php app/Http/Kernel.php routes/base.php resources/views/templates/wrapper.blade.php resources/views/layouts/admin.blade.php public/denia/widget.js public/denia/login.html"
for f in $FILES; do
  if [ -f "$P/$f" ]; then mkdir -p "$BK/$(dirname "$f")"; cp -p "$P/$f" "$BK/$f"; fi
done
HAD_DENIA_DIR=0; [ -d "$P/public/denia" ] && HAD_DENIA_DIR=1

rollback(){
  echo "GAGAL: $1 -> mengembalikan file seperti semula" >&2
  for f in $FILES; do
    if [ -f "$BK/$f" ]; then cp -p "$BK/$f" "$P/$f"
    elif [ "$TOUCHED" = 1 ]; then rm -f "$P/$f"; fi
  done
  [ "$HAD_DENIA_DIR" = 0 ] && rm -rf "$P/public/denia"
  fix_perms
  ( cd "$P" && sudo_web php artisan optimize:clear >/dev/null 2>&1 )
  echo "Backup: $BK" >&2
  exit 1
}

# user web (nginx / php-fpm / apache)
WU=$(ps -eo user:32,comm 2>/dev/null | awk '$2 ~ /^(php-fpm|nginx|apache2|httpd)/ && $1!="root"{print $1; exit}')
[ -n "$WU" ] || WU=www-data
id "$WU" >/dev/null 2>&1 || WU=www-data

sudo_web(){
  if command -v runuser >/dev/null 2>&1; then runuser -u "$WU" -- "$@"; else su -s /bin/bash "$WU" -c "$(printf '%q ' "$@")"; fi
}

fix_perms(){
  mkdir -p "$P/storage/framework/cache" "$P/storage/framework/sessions" "$P/storage/framework/views" "$P/storage/logs" "$P/bootstrap/cache" 2>/dev/null
  chown -R "$WU:$WU" "$P/storage" "$P/bootstrap/cache" 2>/dev/null
  find "$P/storage" "$P/bootstrap/cache" -type d -exec chmod 775 {} + 2>/dev/null
  find "$P/storage" "$P/bootstrap/cache" -type f -exec chmod 664 {} + 2>/dev/null
  [ -d "$P/public/denia" ] && { chown -R "$WU:$WU" "$P/public/denia" 2>/dev/null; chmod -R a+rX "$P/public/denia" 2>/dev/null; }
  chown "$WU:$WU" "$P/app/Http/Controllers/DeniaController.php" "$P/app/Http/Middleware/DeniaMaintenance.php" 2>/dev/null
  return 0
}

# ---------- 3. Pasang file ----------
TOUCHED=1
say "memasang file tema ..."
mkdir -p "$P/public/denia" "$P/storage/app/denia" || rollback "tidak bisa membuat folder tema"
cp -f "$SRC/server/DeniaController.php"  "$P/app/Http/Controllers/DeniaController.php" || rollback "salin DeniaController.php"
cp -f "$SRC/server/DeniaMaintenance.php" "$P/app/Http/Middleware/DeniaMaintenance.php" || rollback "salin DeniaMaintenance.php"
cp -f "$SRC/widget.js"  "$P/public/denia/widget.js"  || rollback "salin widget.js"
python3 "$SRC/server/lang.py" "$P" || say "peringatan: teks Activity Police AI gagal ditambahkan"
cp -f "$SRC/login.html" "$P/public/denia/login.html" || rollback "salin login.html"
if [ -d "$SRC/assets" ]; then
  # file aset (bg.mp4, bg.jpg, denia.jpg, music.mp3); jangan timpa kalau sudah dipakai
  for a in "$SRC"/assets/*; do
    [ -f "$a" ] || continue
    [ -f "$P/public/denia/$(basename "$a")" ] || cp -f "$a" "$P/public/denia/" || rollback "salin aset $(basename "$a")"
  done
fi
mkdir -p "$P/public/denia/custom"

# ---------- 4. Route + middleware ----------
python3 "$SRC/server/patch.py" "$P" install || rollback "patch route/middleware (routes/base.php atau Kernel.php tidak cocok)"

# ---------- 5. Kode tema di halaman login (wrapper) ----------
W="$P/resources/views/templates/wrapper.blade.php"
[ -f "$W" ] || rollback "wrapper.blade.php tidak ditemukan"
sed -i '/<!-- DENIA LOGIN START -->/,/<!-- DENIA LOGIN END -->/d' "$W"
python3 - "$W" "$VER" <<'PY' || rollback "gagal menyisipkan kode tema ke wrapper.blade.php"
import sys
p, ver = sys.argv[1], sys.argv[2]
blk = '''<!-- DENIA LOGIN START -->
@verbatim
<script>
(function(){
  if(location.pathname.replace(/\\/+$/,'')!=='/auth/login')return;
  var rk='';
  try{var c=window.SiteConfiguration;if(c&&c.recaptcha&&c.recaptcha.enabled){rk=c.recaptcha.siteKey||'';if(!rk)return;}}catch(e){}
  var f=document.createElement('iframe');
  f.src='/denia/login.html?v=''' + ver + '''&'+(rk?'rk='+encodeURIComponent(rk):'');f.title='Login';f.setAttribute('allow','autoplay');
  f.style.cssText='position:fixed;top:0;left:0;width:100%;height:100%;border:0;z-index:2147483647;background:#05070d';
  document.body.appendChild(f);
})();
</script>
@endverbatim
<script src="/denia/widget.js?v=''' + ver + '''" charset="utf-8" defer></script>
<!-- DENIA LOGIN END -->
'''
s = open(p, encoding='utf-8').read()
i = s.rfind('</body>')
s = (s[:i] + blk + s[i:]) if i != -1 else (s + '\n' + blk)
open(p, 'w', encoding='utf-8').write(s)
PY

# ---------- 6. Halaman admin (opsional) ----------
A="$P/resources/views/layouts/admin.blade.php"
if [ -f "$A" ]; then
  sed -i '/<!-- DENIA ADMIN START -->/,/<!-- DENIA ADMIN END -->/d' "$A"
  python3 - "$A" "$VER" <<'PY' || rollback "gagal menyisipkan kode tema ke layouts/admin.blade.php"
import sys
p, ver = sys.argv[1], sys.argv[2]
blk = '<!-- DENIA ADMIN START -->\n<script src="/denia/widget.js?v=' + ver + '" charset="utf-8" defer></script>\n<!-- DENIA ADMIN END -->\n'
s = open(p, encoding='utf-8').read()
i = s.rfind('</body>')
s = (s[:i] + blk + s[i:]) if i != -1 else (s + '\n' + blk)
open(p, 'w', encoding='utf-8').write(s)
PY
else
  say "peringatan: layouts/admin.blade.php tidak ada, tema belum ikut ke halaman admin"
fi

# ---------- 7. Kunci AI (opsional, digabung ke config.json yang sudah ada) ----------
if [ -n "$DENIA_AI_KEY" ] || [ -n "$DENIA_AI_URL" ]; then
  python3 - "$P/storage/app/denia/config.json" <<'PY' || say "peringatan: gagal menulis config.json"
import json, os, sys
p = sys.argv[1]
try: c = json.load(open(p))
except Exception: c = {}
if not isinstance(c, dict): c = {}
if os.environ.get('DENIA_AI_KEY'): c['ai_key'] = os.environ['DENIA_AI_KEY']
if os.environ.get('DENIA_AI_URL'): c['ai_url'] = os.environ['DENIA_AI_URL']
json.dump(c, open(p, 'w'), ensure_ascii=False, indent=2)
PY
fi

# ---- AI multi-provider (Nova + Claude Pro + Worm) ----
if [ -f "$SRC/set-ai.sh" ]; then
  PANEL="$P" bash "$SRC/set-ai.sh" || say "peringatan: gagal mengisi pengaturan AI"
else
  # set-ai.sh tidak ada di arsip -> isi bawaan langsung dari installer (tidak menimpa nilai yang sudah ada)
  C="$P/storage/app/denia/config.json"
  python3 - "$C" "$SRC/server/ai-defaults.json" <<'PY' || say "peringatan: gagal mengisi pengaturan AI"
import json, sys
p, dfl = sys.argv[1], sys.argv[2]
try: c = json.load(open(p))
except Exception: c = {}
if not isinstance(c, dict): c = {}
try: d = json.load(open(dfl))
except Exception: d = {"nova_url": "https://api.yonz.cloud", "nova_key": "yonzapi-404", "cuki_key": ""}
for k, v in d.items():
    if v and not c.get(k): c[k] = v
json.dump(c, open(p, 'w'), ensure_ascii=False, indent=2)
print('AI: nova=%s worm=%s' % ('aktif' if c.get('nova_key') else 'mati', 'aktif' if c.get('cuki_key') else 'mati'))
PY
  chown --reference="$P/artisan" "$P/storage/app/denia/config.json" 2>/dev/null || true
fi

# ---------- 8. Izin + cache (artisan dijalankan sebagai user web, bukan root) ----------
fix_perms
cd "$P" || rollback "tidak bisa masuk $P"
rm -f bootstrap/cache/*.php 2>/dev/null
for c in view:clear config:clear route:clear cache:clear; do sudo_web php artisan "$c" >/dev/null 2>&1; done
fix_perms
PHPV="php$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')-fpm"
systemctl reload "$PHPV" >/dev/null 2>&1 || systemctl reload php-fpm >/dev/null 2>&1 || true
systemctl reload nginx >/dev/null 2>&1 || true

# ---------- 9. Cek panel masih hidup, kalau error -> rollback ----------
URL=$(grep -E '^APP_URL=' .env 2>/dev/null | head -1 | cut -d= -f2- | tr -d "\"'" | sed 's#/*$##')
HOST=$(echo "$URL" | sed -E 's#^https?://##; s#[:/].*##'); [ -n "$HOST" ] || HOST=localhost
CODE=$(curl -sk --max-time 25 --resolve "$HOST:443:127.0.0.1" --resolve "$HOST:80:127.0.0.1" -o /dev/null -w '%{http_code}' "${URL:-http://$HOST}/auth/login")
case "$CODE" in
  2*|3*) ;;
  *) rollback "panel membalas HTTP $CODE setelah tema dipasang" ;;
esac

# cek file yang benar-benar disajikan web server = file tema baru (kalau beda berarti ada cache di server/Cloudflare)
NEWSUM=$(md5sum "$P/public/denia/widget.js" | cut -c1-32)
SERVED=$(curl -sk --max-time 25 --resolve "$HOST:443:127.0.0.1" --resolve "$HOST:80:127.0.0.1" "${URL:-http://$HOST}/denia/widget.js?v=$VER" 2>/dev/null | md5sum | cut -c1-32)
if [ "$NEWSUM" = "$SERVED" ]; then say "cek: widget.js yang disajikan panel sudah versi terbaru (v$VER) OK"
else say "peringatan: widget.js yang disajikan panel BEDA dengan yang terpasang -> bersihkan cache Cloudflare/nginx, lalu buka panel pakai Ctrl+F5"; fi
say "Kalau tampilan di HP/browser belum berubah: hapus cache browser atau buka lewat tab incognito (Cloudflare bisa menyimpan file lama)."

if grep -q policePost "$P/app/Http/Controllers/DeniaController.php"; then say "Police AI: terpasang (ketik /help di chat global)"; else say "peringatan: Police AI BELUM ada di file yang terpasang"; fi
bash "$SRC/cepat.sh" || echo "peringatan: pengaturan PHP-FPM dilewati"
say "Tema Denia terpasang (panel HTTP $CODE). Backup: $BK"
exit 0
