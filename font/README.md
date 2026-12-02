# Font subset

`jbmono-subset.woff2` is JetBrains Mono Regular (SIL Open Font License 1.1, see `OFL.txt`), cut down to the characters the page uses. It is embedded in `www/index.html` as base64, so this file is only the source.

Regenerate it (fontTools, from any JetBrains Mono TTF):

```sh
pyftsubset JetBrainsMono-Regular.ttf \
  --unicodes="U+0020-007E,U+00A0,U+00B0,U+00B7,U+2026,U+2190-2193,U+2500-257F,U+2580-259F,U+25CF,U+2800-28FF" \
  --layout-features='' --no-hinting --desubroutinize --flavor=woff2 \
  --output-file=jbmono-subset.woff2
```

Then replace the base64 data in the `@font-face` rule of `www/index.html` (`base64 -w0 jbmono-subset.woff2`).
