#!/bin/bash
# Denia Asisten - Tema Login + Chat + Maintenance untuk Pterodactyl
# Pemakaian: bash install.sh   (atur REPO_RAW ke repo GitHub-mu; repo cukup berisi install.sh + tema-denia.tar.gz)
PANEL=/var/www/pterodactyl
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/asmaniaj5-hue/Tema-denia/main}"
cd "$PANEL" 2>/dev/null || { echo "Folder panel tidak ada: $PANEL"; exit 1; }

FILES="resources/views/templates/wrapper.blade.php routes/base.php app/Http/Kernel.php"
for f in $FILES; do [ -f "$f" ] || { echo "Tidak ditemukan: $f"; exit 1; }; done
command -v python3 >/dev/null || { echo "python3 diperlukan"; exit 1; }
command -v php >/dev/null || { echo "php diperlukan"; exit 1; }

# backup asli (sekali) + snapshot untuk rollback kalau gagal
for f in $FILES; do [ -f "$f.bak-denia" ] || cp "$f" "$f.bak-denia"; done
SNAP=$(mktemp -d); TMP=$(mktemp -d)
for f in $FILES; do mkdir -p "$SNAP/$(dirname $f)"; cp "$f" "$SNAP/$f"; done

rollback(){
  echo "GAGAL: $1 -> mengembalikan file seperti semula"
  for f in $FILES; do cp "$SNAP/$f" "$f"; done
  rm -f app/Http/Controllers/DeniaController.php app/Http/Middleware/DeniaMaintenance.php
  php artisan optimize:clear >/dev/null 2>&1
  exit 1
}

get(){ cp "$SRC/$1" "$2" && [ -s "$2" ] || rollback "file $1 tidak ada di arsip"; }

mkdir -p public/denia storage/app/denia "$TMP/server" "$TMP/src"
curl -fsSL "$REPO_RAW/tema-denia.tar.gz" -o "$TMP/t.tgz" || rollback "gagal download tema-denia.tar.gz (cek REPO_RAW dan nama file)"
tar xzf "$TMP/t.tgz" -C "$TMP/src" || rollback "arsip rusak"
SRC="$TMP/src"
get login.html            public/denia/login.html
get widget.js             public/denia/widget.js
get assets/bg.mp4         public/denia/bg.mp4
get assets/bg.jpg         public/denia/bg.jpg
get inject.html           "$TMP/inject.html"
get server/DeniaController.php  app/Http/Controllers/DeniaController.php
get server/DeniaMaintenance.php app/Http/Middleware/DeniaMaintenance.php
get server/routes.snippet "$TMP/server/routes.snippet"
get server/patch.py       "$TMP/server/patch.py"
get uninstall.sh          "$PANEL/denia-uninstall.sh"

python3 "$TMP/server/patch.py" "$PANEL" install || rollback "patch route/Kernel"

# sisipkan widget + tema login ke wrapper (hapus versi lama dulu)
W=resources/views/templates/wrapper.blade.php
sed -i '/<!-- DENIA LOGIN START -->/,/<!-- DENIA LOGIN END -->/d' "$W"
sed -i "/<\/body>/e cat $TMP/inject.html" "$W"
grep -q "DENIA LOGIN START" "$W" || rollback "wrapper.blade.php tidak punya </body>"

# cek sintaks + pastikan route dan class terbaca
for f in app/Http/Controllers/DeniaController.php app/Http/Middleware/DeniaMaintenance.php routes/base.php app/Http/Kernel.php; do
  php -l "$f" >/dev/null || rollback "sintaks PHP salah di $f"
done
chown -R www-data:www-data public/denia storage/app/denia app/Http/Controllers/DeniaController.php app/Http/Middleware/DeniaMaintenance.php 2>/dev/null
php artisan optimize:clear >/dev/null 2>&1
php artisan route:list --path=denia 2>/dev/null | grep -q "denia/state" || rollback "route /denia tidak terdaftar"
php -r "require 'vendor/autoload.php'; exit(class_exists('Pterodactyl\\\\Http\\\\Middleware\\\\DeniaMaintenance')?0:1);" || rollback "class middleware tidak terbaca autoload"

rm -rf "$SNAP" "$TMP"
echo "Selesai. ID admin utama = 1 (ubah MAIN_ID di app/Http/Controllers/DeniaController.php kalau beda)."
echo "Buka /auth/login lalu refresh (Ctrl+F5). Lepas tema: bash $PANEL/denia-uninstall.sh"
