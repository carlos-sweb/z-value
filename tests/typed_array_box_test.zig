const std = @import("std");
const testing = std.testing;
const zvalue = @import("zvalue");
const JSValue = zvalue.JSValue;

test "typeof a typed array is object" {
    const buf = try JSValue.newArrayBuffer(testing.allocator, 4);
    defer buf.deinit();
    const ta = try JSValue.newTypedArray(testing.allocator, buf.retain(), 0, 4, .u8);
    defer ta.deinit();
    try testing.expectEqualStrings("object", ta.typeOf());
}

test "TypedKind.elemSize / isBigInt" {
    try testing.expectEqual(@as(usize, 1), zvalue.TypedKind.u8.elemSize());
    try testing.expectEqual(@as(usize, 1), zvalue.TypedKind.u8_clamped.elemSize());
    try testing.expectEqual(@as(usize, 4), zvalue.TypedKind.f32.elemSize());
    try testing.expectEqual(@as(usize, 8), zvalue.TypedKind.i64.elemSize());
    try testing.expect(zvalue.TypedKind.i64.isBigInt());
    try testing.expect(zvalue.TypedKind.u64.isBigInt());
    try testing.expect(!zvalue.TypedKind.f64.isBigInt());
}

test "typed arrays compare by identity, not by content" {
    const buf = try JSValue.newArrayBuffer(testing.allocator, 4);
    defer buf.deinit();
    const a = try JSValue.newTypedArray(testing.allocator, buf.retain(), 0, 4, .u8);
    defer a.deinit();
    const b = try JSValue.newTypedArray(testing.allocator, buf.retain(), 0, 4, .u8);
    defer b.deinit();
    try testing.expect(!zvalue.equality.strictEquals(a, b));
    try testing.expect(zvalue.equality.strictEquals(a, a));
}

test "deinit releases the owning ArrayBuffer reference (refcount, not a leak/crash)" {
    const buf = try JSValue.newArrayBuffer(testing.allocator, 4);
    try testing.expectEqual(@as(usize, 1), buf.asArrayBuffer().refCount());
    const ta = try JSValue.newTypedArray(testing.allocator, buf.retain(), 0, 4, .u8);
    try testing.expectEqual(@as(usize, 2), buf.asArrayBuffer().refCount());
    ta.deinit();
    try testing.expectEqual(@as(usize, 1), buf.asArrayBuffer().refCount());
    buf.deinit();
}

test "newTypedArray validates alignment and bounds, doesn't just trust its args" {
    const buf = try JSValue.newArrayBuffer(testing.allocator, 4);
    defer buf.deinit();
    // byte_offset 1 isn't a multiple of i32's element size (4).
    try testing.expectError(error.Misaligned, JSValue.newTypedArray(testing.allocator, buf.retain(), 1, 1, .i32));
    // 2 elements of i32 (8 bytes) doesn't fit in a 4-byte buffer.
    try testing.expectError(error.OutOfBounds, JSValue.newTypedArray(testing.allocator, buf.retain(), 0, 2, .i32));
}

test "an out-of-bounds constructor attempt doesn't leak the owner reference" {
    const buf = try JSValue.newArrayBuffer(testing.allocator, 4);
    defer buf.deinit();
    try testing.expectEqual(@as(usize, 1), buf.asArrayBuffer().refCount());
    _ = JSValue.newTypedArray(testing.allocator, buf.retain(), 0, 99, .i32) catch {};
    try testing.expectEqual(@as(usize, 1), buf.asArrayBuffer().refCount()); // the extra retain() was released
}

test "newResizableArrayBuffer, newGrowableSharedArrayBuffer, and length-tracking TypedArrayBox" {
    const rab = try JSValue.newResizableArrayBuffer(testing.allocator, 6, 16);
    defer rab.deinit();
    try testing.expect(rab.asArrayBuffer().value.isResizable());
    try testing.expectEqual(@as(usize, 16), rab.asArrayBuffer().value.maxByteLength());

    const ta_auto = try JSValue.newTypedArray(testing.allocator, rab.retain(), 0, null, .i32);
    defer ta_auto.deinit();
    const ta_fixed = try JSValue.newTypedArray(testing.allocator, rab.retain(), 0, 1, .i32);
    defer ta_fixed.deinit();

    try testing.expect(ta_auto.asTypedArray().value.is_length_tracking);
    try testing.expect(!ta_fixed.asTypedArray().value.is_length_tracking);
    try testing.expectEqual(@as(usize, 1), ta_auto.asTypedArray().value.length());
    try testing.expectEqual(@as(usize, 4), ta_auto.asTypedArray().value.byteLength());

    try rab.asArrayBuffer().value.resize(12);
    try testing.expectEqual(@as(usize, 3), ta_auto.asTypedArray().value.length());
    try testing.expectEqual(@as(usize, 1), ta_fixed.asTypedArray().value.length());

    try rab.asArrayBuffer().value.resize(2);
    try testing.expect(ta_fixed.asTypedArray().value.isOutOfBounds());
    try testing.expectEqual(@as(usize, 0), ta_fixed.asTypedArray().value.length());
    try testing.expect(!ta_auto.asTypedArray().value.isOutOfBounds());
    try testing.expectEqual(@as(usize, 0), ta_auto.asTypedArray().value.length());

    const gsab = try JSValue.newGrowableSharedArrayBuffer(testing.allocator, 4, 16);
    defer gsab.deinit();
    try testing.expect(gsab.asArrayBuffer().value.isGrowable());
    try gsab.asArrayBuffer().value.grow(8);
    try testing.expectEqual(@as(usize, 8), gsab.asArrayBuffer().value.byteLength());
}
