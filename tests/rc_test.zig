const std = @import("std");
const testing = std.testing;
const zvalue = @import("zvalue");
const JSValue = zvalue.JSValue;
const GcLink = zvalue.GcLink;
const LeafRc = zvalue.LeafRc;
const Rc = zvalue.Rc;
const FailingAllocator = std.testing.FailingAllocator;

test "string value: single owner, deinit frees" {
    const s = try JSValue.newString(testing.allocator, "hello");
    s.deinit();
}

test "string value: retain twice, deinit twice, no leak" {
    const s = try JSValue.newString(testing.allocator, "hello");
    const s2 = s.retain();
    try testing.expect(s.asString() == s2.asString());
    try testing.expectEqual(@as(usize, 2), s.asString().refCount());

    s.deinit();
    try testing.expectEqual(@as(usize, 1), s2.asString().refCount());
    s2.deinit();
}

test "string value: content is preserved" {
    const s = try JSValue.newString(testing.allocator, "hola mundo");
    defer s.deinit();
    try testing.expectEqualStrings("hola mundo", s.asString().value.slice());
}

test "string value: uses real ZString UTF-16 semantics, not a raw byte count" {
    // A single emoji is 4 bytes in UTF-8 but 2 UTF-16 code units (surrogate
    // pair) — this only passes against the real z-string ZString.length(),
    // never against a naive byte-length placeholder.
    const s = try JSValue.newString(testing.allocator, "\u{1F600}");
    defer s.deinit();
    try testing.expectEqual(@as(usize, 2), s.asString().value.length());
}

test "retain on value types is a no-op (no box to touch)" {
    const n = JSValue.fromNumber(1.0);
    const n2 = n.retain();
    n.deinit();
    n2.deinit();
    try testing.expect(n2.asNumber() == 1.0);
}

// An unbalanced deinit() (releasing more times than retained) trips the
// std.debug.assert(count > 0) inside Rc.decref() — this only panics in
// Debug/ReleaseSafe builds; in ReleaseFast the assert compiles out and the
// underflow is undefined behavior. We don't (and can't portably) test the
// panic itself here, but this is documented in the README as a hard
// requirement: retain()/deinit() calls must always balance.

test "newString: OOM at any allocation leaks nothing" {
    // Payload (ZString bytes) first, then the Rc box.
    // Fails z-value's k-th allocation for k = 0, 1, ... until the call
    // succeeds; every failure must return OutOfMemory with nothing leaked
    // (testing.allocator also catches double frees, Rc's decref asserts
    // against underflow).
    var k: usize = 0;
    while (true) : (k += 1) {
        var fa = FailingAllocator.init(testing.allocator, .{});
        const a = fa.allocator();
        fa.fail_index = fa.alloc_index + k;
        const v = JSValue.newString(a, "hello world") catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqual(fa.allocated_bytes, fa.freed_bytes);
            continue;
        };
        v.deinit();
        try testing.expectEqual(fa.allocated_bytes, fa.freed_bytes);
        try testing.expect(k > 0); // at least one failure point was exercised
        break;
    }
}

const HookCounter = struct {
    destroyed: usize = 0,
    fn hook(ctx: *anyopaque, box: *anyopaque) void {
        _ = box;
        const self: *HookCounter = @ptrCast(@alignCast(ctx));
        self.destroyed += 1;
    }
};

test "GC hook still fires exactly once per box during an iterative release" {
    var counter: HookCounter = .{};
    var cur = JSValue.NULL;
    const depth = 10_000;
    for (0..depth) |_| {
        const outer = try JSValue.newArray(testing.allocator);
        outer.setGcHook(&counter, HookCounter.hook);
        _ = try outer.asArray().value.push(cur);
        const inner = try JSValue.newObject(testing.allocator);
        inner.setGcHook(&counter, HookCounter.hook);
        _ = try outer.asArray().value.push(inner);
        const leaf = try JSValue.newString(testing.allocator, "x");
        leaf.setGcHook(&counter, HookCounter.hook); // no-op on LeafRc
        _ = try outer.asArray().value.push(leaf);
        cur = outer;
    }
    cur.deinit();
    try testing.expectEqual(@as(usize, 2 * depth), counter.destroyed);
}

test "LeafRc omits GC hook and GcLink fields; GcLink link/unlink is O(1) and idempotent" {
    if (@sizeOf(usize) == 8) {
        try testing.expectEqual(@as(usize, 24), @sizeOf(GcLink));
        try testing.expectEqual(@as(usize, 80), @sizeOf(zvalue.Callable));
        try testing.expectEqual(@sizeOf(LeafRc(u64)) + 16 + @sizeOf(GcLink), @sizeOf(Rc(u64)));
    }

    var head: ?*GcLink = null;
    var a: GcLink = .{ .tag = 1 };
    var b: GcLink = .{ .tag = 2 };
    var c: GcLink = .{ .tag = 3 };

    try testing.expect(!a.isLinked());
    a.link(&head);
    a.link(&head); // idempotent
    b.link(&head);
    c.link(&head);
    try testing.expect(head == &c);
    try testing.expect(c.next == &b and b.prev == &c);
    try testing.expect(b.next == &a and a.prev == &b);

    // Unlink middle
    b.unlink(&head);
    b.unlink(&head); // idempotent
    try testing.expect(!b.isLinked());
    try testing.expect(c.next == &a and a.prev == &c);

    // Unlink head
    c.unlink(&head);
    try testing.expect(head == &a and a.prev == null);

    // Unlink last remaining node
    a.unlink(&head);
    try testing.expect(head == null and !a.isLinked());
}

test "ZString 32 B SSO in LeafRc (56 B) and JSValue.newExternalString teardown & OOM" {
    if (@sizeOf(usize) == 8) {
        try testing.expectEqual(@as(usize, 32), @sizeOf(zvalue.ZString));
        try testing.expectEqual(@as(usize, 56), @sizeOf(LeafRc(zvalue.ZString)));
    }

    // Long string (> 23 B): exercises both heap payload alloc and LeafRc alloc under OOM.
    const long_text = "0123456789_abcdefghijklmnopqrstuvwxyz";
    var k: usize = 0;
    while (true) : (k += 1) {
        var fa = FailingAllocator.init(testing.allocator, .{});
        const a = fa.allocator();
        fa.fail_index = fa.alloc_index + k;
        const v = JSValue.newString(a, long_text) catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqual(fa.allocated_bytes, fa.freed_bytes);
            continue;
        };
        try testing.expect(!v.asString().value.isInline());
        try testing.expectEqualStrings(long_text, v.asString().value.slice());
        v.deinit();
        try testing.expectEqual(fa.allocated_bytes, fa.freed_bytes);
        try testing.expectEqual(@as(usize, 2), k);
        break;
    }

    // External string: zero-copy pointer, finalizer runs exactly once on RC=0 and on OOM.
    const FinTracker = struct {
        calls: usize = 0,
        fn fin(_: [*]const u8, _: usize, ctx: ?*anyopaque) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.calls += 1;
        }
    };
    const ext_bytes = "external_jsvalue_payload";
    var tracker: FinTracker = .{};
    {
        const ext = try JSValue.newExternalString(testing.allocator, ext_bytes.ptr, ext_bytes.len, FinTracker.fin, &tracker);
        const ext2 = ext.retain();
        try testing.expectEqual(ext_bytes.ptr, ext.asString().value.slice().ptr);
        try testing.expectEqualStrings(ext_bytes, ext2.asString().value.slice());
        ext.deinit();
        try testing.expectEqual(@as(usize, 0), tracker.calls);
        ext2.deinit();
        try testing.expectEqual(@as(usize, 1), tracker.calls);
    }

    var ek: usize = 0;
    while (true) : (ek += 1) {
        var oom_tr: FinTracker = .{};
        var fa = FailingAllocator.init(testing.allocator, .{});
        const a = fa.allocator();
        fa.fail_index = fa.alloc_index + ek;
        const v = JSValue.newExternalString(a, ext_bytes.ptr, ext_bytes.len, FinTracker.fin, &oom_tr) catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqual(@as(usize, 1), oom_tr.calls);
            try testing.expectEqual(fa.allocated_bytes, fa.freed_bytes);
            continue;
        };
        try testing.expectEqual(@as(usize, 0), oom_tr.calls);
        v.deinit();
        try testing.expectEqual(@as(usize, 1), oom_tr.calls);
        try testing.expectEqual(fa.allocated_bytes, fa.freed_bytes);
        try testing.expectEqual(@as(usize, 2), ek);
        break;
    }
}
