#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
npm pack --ignore-scripts --pack-destination "$tmp" katex@0.19.1 mermaid@12.4.1 >/dev/null
mkdir -p "$tmp/katex" "$tmp/mermaid"
tar -xzf "$tmp/katex-0.19.1.tgz" -C "$tmp/katex"
tar -xzf "$tmp/mermaid-12.4.1.tgz" -C "$tmp/mermaid"
mkdir -p PreviewResources/fonts
cp "$tmp/katex/package/dist/katex.min.js" "$tmp/katex/package/dist/katex.min.css" PreviewResources/
cp "$tmp/katex/package/dist/fonts/"* PreviewResources/fonts/
cp "$tmp/mermaid/package/dist/mermaid.min.js" PreviewResources/
for package in katex mermaid; do
  license=$(find "$tmp/$package/package" -maxdepth 1 -iname 'license*' -type f -print -quit)
  test -n "$license"
  if [[ "$package" == katex ]]; then name=KaTeX; else name=Mermaid; fi
  cp "$license" "PreviewResources/$name-LICENSE.txt"
done
test -s PreviewResources/katex.min.js
test -s PreviewResources/mermaid.min.js
