#define _POSIX_C_SOURCE 200809L
#include "zhtml.h"
#include "lexbor/html/html.h"
#include "lexbor/html/serialize.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

static int cmp_double(const void *a, const void *b) {
    double da = *(const double *)a;
    double db = *(const double *)b;
    return (da > db) - (da < db);
}

static double median(double *vals, size_t n) {
    qsort(vals, n, sizeof(double), cmp_double);
    if (n % 2 == 1) return vals[n / 2];
    return 0.5 * (vals[n / 2 - 1] + vals[n / 2]);
}

static size_t count_zhtml_elements(const zhtml_node *node) {
    size_t count = 0;
    if (zhtml_node_get_kind(node) == ZHTML_NODE_ELEMENT) count = 1;
    for (const zhtml_node *ch = zhtml_node_first_child(node); ch != NULL; ch = zhtml_node_next_sibling(ch)) {
        count += count_zhtml_elements(ch);
    }
    return count;
}

static size_t count_lxb_elements(lxb_dom_node_t *node) {
    size_t count = 0;
    if (node->type == LXB_DOM_NODE_TYPE_ELEMENT) count = 1;
    for (lxb_dom_node_t *ch = node->first_child; ch != NULL; ch = ch->next) {
        count += count_lxb_elements(ch);
    }
    return count;
}

static lxb_status_t lxb_ser_cb(const lxb_char_t *data, size_t len, void *ctx) {
    (void)data;
    size_t *acc = (size_t *)ctx;
    *acc += len;
    return LXB_STATUS_OK;
}

static char *generate_html(size_t repeat, size_t *out_len) {
    const char *head =
        "<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\">"
        "<title>z-html vs lexbor &amp; benchmark</title>"
        "<style>:root{--c:#ff6347}.card{color:var(--c);width:124px}</style>"
        "</head><body><main id=\"app\">";
    const char *block =
        "<article class=\"card featured\" data-id=\"42\">"
        "<!-- comment block -->"
        "<header><h2>Article &amp; Benchmark &copy; 2026</h2></header>"
        "<p>Pure Zig <b>HTML5</b> parser with <a href=\"https://example.com/?a=1&amp;b=2\">links</a>.</p>"
        "<table><tbody><tr><td>Cell 1</td><td>Cell 2</td><td>Cell 3</td></tr></tbody></table>"
        "<ul><li class=\"item\">One</li><li class=\"item\">Two</li><li class=\"item\">Three</li></ul>"
        "</article>";
    const char *tail = "</main><script>const x = 1 < 2 ? 'ok' : 'no';</script></body></html>";

    size_t hlen = strlen(head), blen = strlen(block), tlen = strlen(tail);
    size_t total = hlen + blen * repeat + tlen;
    char *buf = (char *)malloc(total + 1);
    if (!buf) return NULL;
    char *p = buf;
    memcpy(p, head, hlen); p += hlen;
    for (size_t i = 0; i < repeat; i++) {
        memcpy(p, block, blen); p += blen;
    }
    memcpy(p, tail, tlen); p += tlen;
    *p = '\0';
    *out_len = total;
    return buf;
}

static void bench_payload(const char *label, const char *html, size_t len, size_t warmup, size_t iters) {
    /* 1. Differential parity check */
    zhtml_document *zdoc = zhtml_parse_document(html, len);
    size_t z_elems = count_zhtml_elements(zhtml_document_root(zdoc));

    lxb_html_document_t *ldoc = lxb_html_document_create();
    lxb_html_document_parse(ldoc, (const lxb_char_t *)html, len);
    size_t l_elems = count_lxb_elements(lxb_dom_interface_node(ldoc));

    printf("  %-18s bytes=%-7zu | z-html elems=%-6zu | lexbor elems=%-6zu | parity=%s\n",
           label, len, z_elems, l_elems, (z_elems == l_elems) ? "EXACT" : "DIFF");

    /* 2. Parse + Destroy benchmark */
    double *zt = (double *)malloc(iters * sizeof(double));
    double *lt = (double *)malloc(iters * sizeof(double));
    volatile size_t sink = 0;

    for (size_t i = 0; i < warmup + iters; i++) {
        double t0 = now_ms();
        zhtml_document *d = zhtml_parse_document(html, len);
        sink += (size_t)(uintptr_t)zhtml_document_body(d);
        zhtml_document_destroy(d);
        double dt = now_ms() - t0;
        if (i >= warmup) zt[i - warmup] = dt;
    }

    for (size_t i = 0; i < warmup + iters; i++) {
        double t0 = now_ms();
        lxb_html_document_t *d = lxb_html_document_create();
        lxb_html_document_parse(d, (const lxb_char_t *)html, len);
        sink += (size_t)(uintptr_t)lxb_html_document_body_element(d);
        lxb_html_document_destroy(d);
        double dt = now_ms() - t0;
        if (i >= warmup) lt[i - warmup] = dt;
    }

    double zm = median(zt, iters);
    double lm = median(lt, iters);
    double z_mbs = ((double)len / (1024.0 * 1024.0)) / (zm / 1000.0);
    double l_mbs = ((double)len / (1024.0 * 1024.0)) / (lm / 1000.0);
    double ratio = zm / lm;

    printf("    PARSE:     z-html %6.2f ms (%6.1f MB/s) | lexbor %6.2f ms (%6.1f MB/s) | ratio z/l = %.2f (%s)\n",
           zm, z_mbs, lm, l_mbs, ratio, ratio < 1.0 ? "z-html faster" : "lexbor faster");

    /* 3. Serialize benchmark */
    for (size_t i = 0; i < warmup + iters; i++) {
        double t0 = now_ms();
        char *out = NULL;
        size_t olen = 0;
        zhtml_serialize_document(zdoc, &out, &olen);
        sink += olen;
        zhtml_string_destroy(out, olen);
        double dt = now_ms() - t0;
        if (i >= warmup) zt[i - warmup] = dt;
    }

    for (size_t i = 0; i < warmup + iters; i++) {
        double t0 = now_ms();
        size_t olen = 0;
        lxb_html_serialize_deep_cb(lxb_dom_interface_node(ldoc), lxb_ser_cb, &olen);
        sink += olen;
        double dt = now_ms() - t0;
        if (i >= warmup) lt[i - warmup] = dt;
    }

    double szm = median(zt, iters);
    double slm = median(lt, iters);
    double sz_mbs = ((double)len / (1024.0 * 1024.0)) / (szm / 1000.0);
    double sl_mbs = ((double)len / (1024.0 * 1024.0)) / (slm / 1000.0);
    double sratio = szm / slm;

    printf("    SERIALIZE: z-html %6.2f ms (%6.1f MB/s) | lexbor %6.2f ms (%6.1f MB/s) | ratio z/l = %.2f (%s)\n",
           szm, sz_mbs, slm, sl_mbs, sratio, sratio < 1.0 ? "z-html faster" : "lexbor faster");

    (void)sink;
    free(zt);
    free(lt);
    lxb_html_document_destroy(ldoc);
    zhtml_document_destroy(zdoc);
}

int main(void) {
    printf("=== z-html vs lexbor v2.6.0 (CLOCK_MONOTONIC, warmup 3, iters 20, median) ===\n");
    size_t len_s = 0, len_l = 0;
    char *small_html = generate_html(10, &len_s);
    char *large_html = generate_html(1200, &len_l);

    bench_payload("small (~4KB)", small_html, len_s, 3, 20);
    bench_payload("large (~500KB)", large_html, len_l, 3, 20);

    free(small_html);
    free(large_html);
    return 0;
}
