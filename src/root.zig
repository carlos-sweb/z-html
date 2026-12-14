//! `z-html` — Pure-Zig 0.17 WHATWG HTML5 Living Standard parser, DOM,
//! serializer, and zero-libc C-ABI v1 (0 C dependencies).

pub const limits = @import("limits.zig");
pub const tags = @import("tags.zig");
pub const entities = @import("entities.zig");
pub const tokenizer = @import("tokenizer.zig");
pub const dom = @import("dom.zig");
pub const tree_builder = @import("tree_builder.zig");
pub const serializer = @import("serializer.zig");
pub const dom_vtable = @import("dom_vtable.zig");

pub const Document = dom.Document;
pub const Node = dom.Node;
pub const NodeKind = dom.NodeKind;
pub const Namespace = dom.Namespace;
pub const QuirksMode = dom.QuirksMode;
pub const Attribute = dom.Attribute;
pub const Tokenizer = tokenizer.Tokenizer;
pub const Token = tokenizer.Token;
pub const DomVTable = dom_vtable.DomVTable;

pub const parseDocument = tree_builder.parseDocument;
pub const parseFragment = tree_builder.parseFragment;
pub const serializeDocument = serializer.serializeDocument;
pub const outerHtml = serializer.outerHtml;
pub const innerHtml = serializer.innerHtml;
pub const domVTable = dom_vtable.domVTable;

pub const version = "0.1.2";
pub const abi_version: u32 = 1;
