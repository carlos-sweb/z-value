const zvalue = @import("zvalue.zig");
const JSValue = zvalue.JSValue;

/// The 11 JS-visible TypedArray element kinds. `u8`/`u8_clamped` share
/// the SAME storage (`zbuffer.TypedArrayView(u8)`) -- they differ only
/// in write-coercion (`Uint8ClampedArray` clamps, `Uint8Array` wraps
/// modulo 256) and JS identity (distinct constructors/prototypes,
/// `new Uint8ClampedArray() instanceof Uint8Array` is `false` in real
/// JS). Deliberately NOT in z-buffer: "clamped" is JS-TypedArray-
/// specific framing, not a general buffer concept.
pub const TypedKind = enum {
    i8,
    u8,
    u8_clamped,
    i16,
    u16,
    i32,
    u32,
    f32,
    f64,
    i64,
    u64,

    pub fn elemSize(self: TypedKind) usize {
        return switch (self) {
            .i8, .u8, .u8_clamped => 1,
            .i16, .u16 => 2,
            .i32, .u32, .f32 => 4,
            .f64, .i64, .u64 => 8,
        };
    }

    pub fn isBigInt(self: TypedKind) bool {
        return self == .i64 or self == .u64;
    }
};

/// A JS TypedArray instance: an element-count/byte-offset window into an
/// `.array_buffer` JSValue, plus which of the 11 kinds it is. Same
/// convention as `DataViewBox`/`Proxy`: `owner` is OWNED once stored
/// (released in `deinit`), but the constructor does NOT retain it for
/// you -- the caller must `.retain()` the `.array_buffer` value first.
pub const TypedArrayBox = struct {
    owner: JSValue,
    byte_offset: usize,
    len: usize, // element count, not bytes (unused when is_length_tracking is true)
    kind: TypedKind,
    is_length_tracking: bool = false,

    pub fn deinit(self: *TypedArrayBox) void {
        self.owner.deinit();
    }

    /// True if the backing buffer is detached or has shrunk past this view's bounds.
    pub fn isOutOfBounds(self: *const TypedArrayBox) bool {
        const buf = &self.owner.asArrayBuffer().value;
        if (buf.isDetached()) return true;
        const avail = buf.byteLength();
        if (self.is_length_tracking) return self.byte_offset > avail;
        const needed = @import("std").math.mul(usize, self.len, self.kind.elemSize()) catch return true;
        return self.byte_offset > avail or needed > avail - self.byte_offset;
    }

    /// Live element count (0 when detached or out-of-bounds).
    pub fn length(self: *const TypedArrayBox) usize {
        if (self.isOutOfBounds()) return 0;
        if (self.is_length_tracking) {
            const buf = &self.owner.asArrayBuffer().value;
            return (buf.byteLength() - self.byte_offset) / self.kind.elemSize();
        }
        return self.len;
    }

    /// Live byte length (0 when detached or out-of-bounds).
    pub fn byteLength(self: *const TypedArrayBox) usize {
        return self.length() * self.kind.elemSize();
    }
};
