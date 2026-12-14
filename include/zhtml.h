/*
 * z-html — Pure-Zig WHATWG HTML5 Living Standard C-ABI v1
 * Zero C dependencies, zero-libc static builds, 1:1 zcss_dom_vtable compatible.
 * License: MIT
 */

#ifndef ZHTML_H
#define ZHTML_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ZHTML_VERSION_MAJOR 0
#define ZHTML_VERSION_MINOR 1
#define ZHTML_VERSION_PATCH 1

typedef struct zhtml_document zhtml_document;
typedef struct zhtml_node zhtml_node;

typedef struct zhtml_str {
    const char *ptr;
    size_t len;
} zhtml_str;

typedef enum zhtml_status {
    ZHTML_OK = 0,
    ZHTML_ERR_NULL = 1,
    ZHTML_ERR_NOMEM = 2,
    ZHTML_ERR_INVALID = 3
} zhtml_status;

typedef enum zhtml_node_kind {
    ZHTML_NODE_DOCUMENT = 0,
    ZHTML_NODE_DOCTYPE = 1,
    ZHTML_NODE_ELEMENT = 2,
    ZHTML_NODE_TEXT = 3,
    ZHTML_NODE_COMMENT = 4
} zhtml_node_kind;

typedef enum zhtml_namespace {
    ZHTML_NS_HTML = 0,
    ZHTML_NS_SVG = 1,
    ZHTML_NS_MATHML = 2
} zhtml_namespace;

typedef enum zhtml_quirks_mode {
    ZHTML_NO_QUIRKS = 0,
    ZHTML_QUIRKS = 1,
    ZHTML_LIMITED_QUIRKS = 2
} zhtml_quirks_mode;

/* Binary-compatible 1:1 with `zcss_dom_vtable` from carlos-sweb/z-css. */
typedef struct zhtml_dom_vtable {
    zhtml_str (*tag_name)(void *ctx, const void *node);
    zhtml_str (*namespace_uri)(void *ctx, const void *node);
    zhtml_str (*id)(void *ctx, const void *node);
    int (*has_class)(void *ctx, const void *node, const char *cls, size_t len);
    zhtml_str (*get_attribute)(void *ctx, const void *node, const char *name, size_t name_len);
    const void *(*parent_element)(void *ctx, const void *node);
    const void *(*prev_element_sibling)(void *ctx, const void *node);
    const void *(*next_element_sibling)(void *ctx, const void *node);
    const void *(*first_element_child)(void *ctx, const void *node);
    int (*is_empty)(void *ctx, const void *node);
    int (*matches_pseudo_class)(void *ctx, const void *node, const char *name, size_t len);
} zhtml_dom_vtable;

/* Version & ABI */
uint32_t zhtml_abi_version(void);
const char *zhtml_version(void);

/* Document parsing & lifecycle */
zhtml_document *zhtml_parse_document(const char *html, size_t len);
zhtml_document *zhtml_parse_fragment(const char *html, size_t len, const char *context_tag, size_t context_len);
void zhtml_document_destroy(zhtml_document *doc);

const zhtml_node *zhtml_document_root(const zhtml_document *doc);
const zhtml_node *zhtml_document_html(const zhtml_document *doc);
const zhtml_node *zhtml_document_head(const zhtml_document *doc);
const zhtml_node *zhtml_document_body(const zhtml_document *doc);
zhtml_quirks_mode zhtml_document_quirks_mode(const zhtml_document *doc);
const zhtml_node *zhtml_document_get_element_by_id(const zhtml_document *doc, const char *id, size_t id_len);

/* Node inspection & traversal (zero-copy views valid until document destroy) */
zhtml_node_kind zhtml_node_get_kind(const zhtml_node *node);
zhtml_namespace zhtml_node_get_namespace(const zhtml_node *node);
zhtml_str zhtml_node_tag_name(const zhtml_node *node);
zhtml_str zhtml_node_data(const zhtml_node *node);
zhtml_str zhtml_node_get_attribute(const zhtml_node *node, const char *name, size_t name_len);
int zhtml_node_has_class(const zhtml_node *node, const char *cls, size_t cls_len);
size_t zhtml_node_attr_count(const zhtml_node *node);

const zhtml_node *zhtml_node_parent(const zhtml_node *node);
const zhtml_node *zhtml_node_first_child(const zhtml_node *node);
const zhtml_node *zhtml_node_last_child(const zhtml_node *node);
const zhtml_node *zhtml_node_prev_sibling(const zhtml_node *node);
const zhtml_node *zhtml_node_next_sibling(const zhtml_node *node);
const zhtml_node *zhtml_node_template_content(const zhtml_node *node);

/* Serialization (caller frees returned string with zhtml_string_destroy) */
zhtml_status zhtml_serialize_document(const zhtml_document *doc, char **out_ptr, size_t *out_len);
zhtml_status zhtml_node_outer_html(const zhtml_node *node, char **out_ptr, size_t *out_len);
zhtml_status zhtml_node_inner_html(const zhtml_node *node, char **out_ptr, size_t *out_len);
zhtml_status zhtml_node_text_content(const zhtml_node *node, char **out_ptr, size_t *out_len);
void zhtml_string_destroy(char *ptr, size_t len);

/* Zero-allocation DOM vtable compatible 1:1 with zcss_dom_vtable */
const zhtml_dom_vtable *zhtml_get_dom_vtable(void);

/* DOM Mutation API (nodes live in doc's arena until zhtml_document_destroy) */
zhtml_node *zhtml_document_create_element(zhtml_document *doc, const char *tag, size_t tag_len, zhtml_namespace ns);
zhtml_node *zhtml_document_create_text(zhtml_document *doc, const char *text, size_t text_len);
zhtml_node *zhtml_document_create_comment(zhtml_document *doc, const char *text, size_t text_len);
zhtml_node *zhtml_document_clone_node(zhtml_document *doc, const zhtml_node *node, int deep);
zhtml_status zhtml_node_append_child(zhtml_node *parent, zhtml_node *child);
zhtml_status zhtml_node_insert_before(zhtml_node *parent, zhtml_node *child, zhtml_node *ref);
zhtml_status zhtml_node_remove_child(zhtml_node *parent, zhtml_node *child);
zhtml_status zhtml_node_set_attribute(zhtml_document *doc, zhtml_node *node, const char *name, size_t name_len, const char *val, size_t val_len);
int zhtml_node_remove_attribute(zhtml_node *node, const char *name, size_t name_len);
zhtml_status zhtml_node_set_text_content(zhtml_document *doc, zhtml_node *node, const char *text, size_t text_len);
zhtml_status zhtml_node_set_inner_html(zhtml_document *doc, zhtml_node *node, const char *html, size_t html_len);

#ifdef __cplusplus
}
#endif

#endif /* ZHTML_H */
