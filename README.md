# z-html

Pure-Zig 0.17 implementation of the **WHATWG HTML5 Living Standard** parser, Arena DOM, serializer, and zero-libc **C-ABI v1** (`libzhtml`).

## Features

- **Zero C dependencies & zero-libc static builds** — Written from scratch in Zig 0.17.0 using `std.heap.smp_allocator`.
- **WHATWG HTML5 Tokenizer (§13.2.5) & Entities (§13.5):**
  - Data, RCDATA (`<title>`, `<textarea>`), RAWTEXT (`<style>`, `<xmp>`, `<iframe>`), Script data (escaped/double-escaped), PLAINTEXT, Comments, DOCTYPE, CDATA (foreign content).
  - Numeric (`&#123;`, `&#x1F600;`), Windows-1252 C1 replacements (`0x80..0x9F`), and HTML5 named character references.
- **WHATWG HTML5 Tree Builder (§13.2.6) & Arena DOM:**
  - Implicit closing (`<p>`, `<li>`, `<dt>`, `<dd>`, `<tr>`, `<td>`, `<th>`, `<option>`), void elements, `<template>` document fragments, Quirks / Limited-Quirks / No-Quirks mode.
  - **Adoption Agency Algorithm** for misnested formatting tags (`<b><i>a</b>b</i>`).
  - **Foster Parenting** in tables (`<table>foo<tr><td>bar</td></tr></table>`).
  - **Foreign content** (`<svg>`, `<math>`) with SVG tag/attribute casing adjustment (`viewBox`, `linearGradient`, etc.) and `parseFragment` (`innerHTML`).
- **HTML5 Serializer (§13.3):** `serializeDocument`, `outerHtml`, `innerHtml`, `textContent`.
- **1:1 `zcss_dom_vtable` Bridge (Zero Allocations):**
  - `zhtml_get_dom_vtable()` exposes the exact 11-callback vtable expected by [`carlos-sweb/z-css`](https://github.com/carlos-sweb/z-css) with **zero coupling** between the two repos.
- **Unified Multi-Target Release:** 9 static targets (Linux musl, macOS, FreeBSD, Windows x64/ARM64) + 5 dynamic targets (Linux GNU `.so` + Windows `.dll`) in a single `libzhtml-v0.1.0.tar.gz`.

## Building & Testing

```bash
# Run all 5 test layers (100% offline, 0 leaks, C-ABI -Werror)
zig build test

# Build unified release archive (9 static + 5 dynamic targets)
bash scripts/build-release.sh
```

## License

MIT — see [LICENSE](LICENSE).
