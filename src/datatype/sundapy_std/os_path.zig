const posixpath = @import("posixpath.zig");

pub const curdir = posixpath.curdir;
pub const pardir = posixpath.pardir;
pub const extsep = posixpath.extsep;
pub const sep = posixpath.sep;
pub const pathsep = posixpath.pathsep;
pub const defpath = posixpath.defpath;
pub const altsep = posixpath.altsep;
pub const devnull = posixpath.devnull;

pub const isabs = posixpath.isabs;
pub const exists = posixpath.exists;
pub const isfile = posixpath.isfile;
pub const isdir = posixpath.isdir;
pub const getsize = posixpath.getsize;
pub const commonprefix = posixpath.commonprefix;
pub const split = posixpath.split;
pub const splitext = posixpath.splitext;
pub const basename = posixpath.basename;
pub const dirname = posixpath.dirname;
pub const join = posixpath.join;
pub const normpath = posixpath.normpath;
pub const abspath = posixpath.abspath;
pub const expanduser = posixpath.expanduser;

pub const builtin_getattr = posixpath.builtin_getattr;
pub const _is_abi = posixpath._is_abi;
pub const __sundapy_module_init = posixpath.__sundapy_module_init;
