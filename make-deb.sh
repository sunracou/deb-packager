#!/bin/sh
# make-deb.sh : construit un paquet .deb pour n'importe quelle application.
# Usage : make-deb.sh [dossier]   (par défaut : dossier courant, contenant deb.conf)
# Attention : deb.conf est exécuté comme un script shell.
set -eu
umask 022
die() { printf 'Erreur : %s\n' "$1" >&2; exit 1; }

SRC=$(CDPATH= cd -- "${1:-.}" && pwd)
[ -f "$SRC/deb.conf" ] || die "deb.conf absent de $SRC"
command -v dpkg-deb >/dev/null 2>&1 || die 'dpkg-deb introuvable'
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Valeurs par défaut, puis lecture de la configuration
PACKAGE= VERSION= ARCH=all MAINTAINER= SUMMARY= DESCRIPTION= HOMEPAGE=
SECTION=misc DEPENDS= RECOMMENDS= SUGGESTS= INSTALL_DIR= COMMAND= EXEC=
APP_NAME= COMMENT= COMMENT_FR= ICON= CATEGORIES='Utility;' TERMINAL=false
LICENSE= EXCLUDE=
tr -d '\r' < "$SRC/deb.conf" > "$WORK/conf"
. "$WORK/conf"

for v in PACKAGE VERSION MAINTAINER SUMMARY; do
    eval "[ -n \"\$$v\" ]" || die "$v manquant dans deb.conf"
done
printf '%s' "$PACKAGE" | grep -Eqx '[a-z0-9][a-z0-9+.-]+' || die "PACKAGE invalide : $PACKAGE"
case $VERSION in [0-9]*) ;; *) die "VERSION doit commencer par un chiffre" ;; esac
: "${INSTALL_DIR:=/usr/share/$PACKAGE}" "${COMMAND:=$PACKAGE}"
[ -z "$ICON" ] || [ -f "$SRC/$ICON" ] || die "icône introuvable : $ICON"

BUILD="$WORK/root"
DOC="$BUILD/usr/share/doc/$PACKAGE"
mkdir -p "$BUILD/DEBIAN" "$DOC"

add() {  # add <destination>   (fichier courant : $f)
    if [ -x "$SRC/$f" ]; then mode=755; else mode=644; fi
    install -Dm$mode "$SRC/$f" "$BUILD$1"
    printf '  + %-35s -> %s\n' "$f" "$1"
}
excluded() {  # motifs EXCLUDE de deb.conf
    set -f
    for p in $EXCLUDE; do
        case $f in $p|$p/*) set +f; return 0 ;; esac
    done
    set +f; return 1
}

( cd "$SRC" && find . -mindepth 1 \
    \( -name '.*' -o -name __pycache__ -o -path ./deb-scripts \
       -o -path ./debian -o -path ./pool -o -path ./dists \) -prune \
    -o \( -type f -o -type l \) ! -name '*.pyc' ! -name '*~' ! -name '*.bak' ! -name '*.swp' \
       ! -name '*.deb' ! -name '*.tar*' ! -name '*.zip' \
       ! -path ./deb.conf ! -path ./make-deb.sh -print ) | sed 's|^\./||' | sort > "$WORK/files"

echo 'Fichiers ajoutés :'
while IFS= read -r f; do
    if excluded || [ "$f" = "$ICON" ]; then continue; fi
    case $f in
        rootfs/*)         add "/${f#rootfs/}" ;;      # copié tel quel à la racine
        lang/*/*.mo)      l=${f#lang/}
                          add "/usr/share/locale/${l%%/*}/LC_MESSAGES/${f##*/}" ;;
        README*|LICENSE*|COPYING*|CHANGELOG*) add "/usr/share/doc/$PACKAGE/${f##*/}" ;;
        *)                add "$INSTALL_DIR/$f" ;;
    esac
done < "$WORK/files"

# Commande de lancement
if [ -n "$EXEC" ]; then
    mkdir -p "$BUILD/usr/bin"
    printf '#!/bin/sh\nexec %s "$@"\n' "$EXEC" > "$BUILD/usr/bin/$COMMAND"
    chmod 755 "$BUILD/usr/bin/$COMMAND"
fi

# Icône (PNG carré ou SVG)
if [ -n "$ICON" ]; then
    case $ICON in
        *.svg) dir=scalable ;;
        *.png) set -- $(od -An -j16 -N4 -tu1 "$SRC/$ICON")
               size=$(( $1*16777216 + $2*65536 + $3*256 + $4 ))
               dir=${size}x$size ;;
        *) die 'ICON doit être un fichier .png ou .svg' ;;
    esac
    install -Dm644 "$SRC/$ICON" "$BUILD/usr/share/icons/hicolor/$dir/apps/$COMMAND.${ICON##*.}"
fi

# Entrée de menu (seulement si APP_NAME est renseigné)
if [ -n "$APP_NAME" ]; then
    [ -n "$EXEC" ] || die 'APP_NAME demande aussi EXEC'
    mkdir -p "$BUILD/usr/share/applications"
    {
        printf '[Desktop Entry]\nType=Application\nName=%s\n' "$APP_NAME"
        printf 'Comment=%s\n' "${COMMENT:-$SUMMARY}"
        [ -z "$COMMENT_FR" ] || printf 'Comment[fr]=%s\n' "$COMMENT_FR"
        printf 'Exec=%s\nTerminal=%s\nCategories=%s\n' "$COMMAND" "$TERMINAL" "$CATEGORIES"
        [ -z "$ICON" ] || printf 'Icon=%s\n' "$COMMAND"
    } > "$BUILD/usr/share/applications/$COMMAND.desktop"
fi

[ -z "$LICENSE" ] || printf 'License: %s\n' "$LICENSE" > "$DOC/copyright"

# Scripts de maintenance facultatifs
for s in preinst postinst prerm postrm; do
    [ ! -f "$SRC/deb-scripts/$s" ] || {
        tr -d '\r' < "$SRC/deb-scripts/$s" > "$BUILD/DEBIAN/$s"; chmod 755 "$BUILD/DEBIAN/$s"; }
done
# Les fichiers sous /etc sont préservés lors des mises à jour
[ ! -d "$BUILD/etc" ] || ( cd "$BUILD" && find etc -type f | sed 's|^|/|' > DEBIAN/conffiles )

# Fichier control
{
    printf 'Package: %s\nVersion: %s\nArchitecture: %s\n' "$PACKAGE" "$VERSION" "$ARCH"
    printf 'Maintainer: %s\nSection: %s\nPriority: optional\n' "$MAINTAINER" "$SECTION"
    printf 'Installed-Size: %s\n' "$(du -sk --exclude=DEBIAN "$BUILD" | cut -f1)"
    for pair in "Homepage:$HOMEPAGE" "Depends:$DEPENDS" "Recommends:$RECOMMENDS" "Suggests:$SUGGESTS"; do
        [ -z "${pair#*:}" ] || printf '%s: %s\n' "${pair%%:*}" "${pair#*:}"
    done
    printf 'Description: %s\n' "$SUMMARY"
    [ -z "$DESCRIPTION" ] || printf '%s\n' "$DESCRIPTION" | sed 's/^[[:space:]]*$/./; s/^/ /'
} > "$BUILD/DEBIAN/control"
( cd "$BUILD" && find . -type f ! -path './DEBIAN/*' -printf '%P\0' | xargs -0r md5sum > DEBIAN/md5sums )

chmod 755 "$BUILD"
OUT="$SRC/${PACKAGE}_${VERSION}_${ARCH}.deb"
dpkg-deb --root-owner-group --build "$BUILD" "$OUT"
