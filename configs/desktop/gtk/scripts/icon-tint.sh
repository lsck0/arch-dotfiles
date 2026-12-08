#!/usr/bin/env bash
# icon-tint.sh <source theme dir> <dest theme dir> <#accent>
# A child of the source icon theme holding only its folder icons, their accent class recolored. KDE tints breeze's
# icons to the color scheme at load; gtk draws breeze's stock blue, so gtk gets this child instead.
set -euo pipefail
src=${1:?source theme dir}
dest=${2:?dest theme dir}
accent=${3:?accent color}
[[ $accent =~ ^#[0-9a-fA-F]{6}$ ]] || {
    echo "icon-tint: not a #rrggbb color: $accent" >&2
    exit 2
}
[[ -f $src/index.theme ]] || {
    echo "icon-tint: no index.theme in $src" >&2
    exit 2
}

name=$(basename "$dest")
mkdir -p "$(dirname "$dest")"
tmp=$(mktemp -d "$(dirname "$dest")/.$name.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# the scaled dirs (16@2x) are links to their 1x dir and folder-* names are often links to folder.svg: both kept as links
cp -a "$src/places" "$tmp/places"
find "$tmp/places" -type f ! -name 'folder*' -delete
find "$tmp/places" -type l ! -name 'folder*' ! -name '*@*' -delete
find "$tmp/places" -type f -name 'folder*.svg' -exec \
    sed -z -i -E "s/(\.ColorScheme-Accent[[:space:]]*\{[[:space:]]*color:[[:space:]]*)#[0-9a-fA-F]{6}/\1$accent/g" {} +

# a breeze whose folders no longer carry the accent class would leave gtk with stock icons under the new name
grep -rqiF -- "$accent" "$tmp/places" || {
    echo "icon-tint: no folder icon in $src/places carries .ColorScheme-Accent" >&2
    exit 1
}

sed -E -e "s/^Name=.*/Name=$name/" -e "s/^Inherits=.*/Inherits=$(basename "$src")/" "$src/index.theme" > "$tmp/index.theme"

rm -rf "$dest"
mv "$tmp" "$dest"
trap - EXIT
