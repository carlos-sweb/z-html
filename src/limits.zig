//! Safety limits to defend against hostile / fuzzed HTML documents.

pub const MAX_TREE_DEPTH: usize = 512;
pub const MAX_OPEN_ELEMENTS: usize = 512;
pub const MAX_ACTIVE_FORMATTING: usize = 256;
pub const MAX_ATTRIBUTES: usize = 1024;
pub const MAX_ADOPTION_OUTER_LOOPS: usize = 8;
pub const MAX_ADOPTION_INNER_LOOPS: usize = 3;
pub const MAX_DOM_WALK: usize = 65536;
