#include "zhtml.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    assert(zhtml_abi_version() == 1);
    const char *ver = zhtml_version();
    assert(ver != NULL && strlen(ver) > 0);
    printf("z-html C-ABI v%u (%s)\n", zhtml_abi_version(), ver);

    /* NULL safety */
    zhtml_document_destroy(NULL);
    zhtml_string_destroy(NULL, 0);

    const char *src =
        "<!DOCTYPE html>"
        "<html><body>"
        "<section id=\"hero\" class=\"card active\" data-tier=\"1\">"
        "  <h1>Hello &amp; Welcome</h1>"
        "  <a id=\"lnk\" href=\"https://example.com\">Go</a>"
        "  <input id=\"chk\" type=\"checkbox\" checked disabled>"
        "  <div id=\"empty\"></div>"
        "</section>"
        "</body></html>";

    zhtml_document *doc = zhtml_parse_document(src, strlen(src));
    assert(doc != NULL);
    assert(zhtml_document_quirks_mode(doc) == ZHTML_NO_QUIRKS);

    const zhtml_node *hero = zhtml_document_get_element_by_id(doc, "hero", 4);
    assert(hero != NULL);
    assert(zhtml_node_get_kind(hero) == ZHTML_NODE_ELEMENT);
    assert(zhtml_node_get_namespace(hero) == ZHTML_NS_HTML);
    assert(zhtml_node_has_class(hero, "card", 4) == 1);
    assert(zhtml_node_has_class(hero, "active", 6) == 1);
    assert(zhtml_node_has_class(hero, "missing", 7) == 0);

    /* Verify all 11 zcss_dom_vtable callbacks */
    const zhtml_dom_vtable *vt = zhtml_get_dom_vtable();
    assert(vt != NULL);

    zhtml_str tag = vt->tag_name(NULL, hero);
    assert(tag.len == 7 && memcmp(tag.ptr, "section", 7) == 0);

    zhtml_str ns = vt->namespace_uri(NULL, hero);
    assert(ns.len == 28 && memcmp(ns.ptr, "http://www.w3.org/1999/xhtml", 28) == 0);

    zhtml_str id = vt->id(NULL, hero);
    assert(id.len == 4 && memcmp(id.ptr, "hero", 4) == 0);

    assert(vt->has_class(NULL, hero, "active", 6) == 1);

    zhtml_str tier = vt->get_attribute(NULL, hero, "data-tier", 9);
    assert(tier.len == 1 && tier.ptr[0] == '1');

    const void *parent = vt->parent_element(NULL, hero);
    assert(parent == zhtml_document_body(doc));

    const void *first_ch = vt->first_element_child(NULL, hero);
    assert(first_ch != NULL);
    zhtml_str h1_tag = vt->tag_name(NULL, first_ch);
    assert(h1_tag.len == 2 && memcmp(h1_tag.ptr, "h1", 2) == 0);

    const void *lnk = vt->next_element_sibling(NULL, first_ch);
    assert(lnk == zhtml_document_get_element_by_id(doc, "lnk", 3));
    assert(vt->prev_element_sibling(NULL, lnk) == first_ch);
    assert(vt->matches_pseudo_class(NULL, lnk, "link", 4) == 1);

    const void *chk = vt->next_element_sibling(NULL, lnk);
    assert(vt->matches_pseudo_class(NULL, chk, "checked", 7) == 1);
    assert(vt->matches_pseudo_class(NULL, chk, "disabled", 8) == 1);

    const void *empty = zhtml_document_get_element_by_id(doc, "empty", 5);
    assert(vt->is_empty(NULL, empty) == 1);
    assert(vt->is_empty(NULL, hero) == 0);

    assert(vt->matches_pseudo_class(NULL, zhtml_document_html(doc), "root", 4) == 1);

    /* Serialize & textContent */
    char *txt = NULL;
    size_t txt_len = 0;
    assert(zhtml_node_text_content((const zhtml_node *)first_ch, &txt, &txt_len) == ZHTML_OK);
    assert(txt_len == 15 && memcmp(txt, "Hello & Welcome", 15) == 0);
    zhtml_string_destroy(txt, txt_len);

    zhtml_document_destroy(doc);
    printf("z-html C-ABI + zcss_dom_vtable assertions OK!\n");
    return 0;
}
