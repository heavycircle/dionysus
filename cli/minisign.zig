//! Verifies minisign signatures (https://jedisct1.github.io/minisign/), the
//! format Zig's own releases are signed in. Only the default prehashed ("ED")
//! signatures: legacy ones sign the whole file and need it in memory.
const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Blake2b512 = std.crypto.hash.blake2.Blake2b512;

pub const Error = error{ BadEncoding, UnsupportedAlgorithm, WrongKey, BadSignature };

pub const PublicKey = struct {
    id: [8]u8,
    key: Ed25519.PublicKey,

    /// From the base64 line of a minisign .pub file.
    pub fn parse(text: []const u8) Error!PublicKey {
        var raw: [42]u8 = undefined;
        try decode(&raw, std.mem.trim(u8, text, " \t\r\n"));
        if (!std.mem.eql(u8, raw[0..2], "Ed")) return error.UnsupportedAlgorithm;
        return .{ .id = raw[2..10].*, .key = Ed25519.PublicKey.fromBytes(raw[10..42].*) catch return error.BadEncoding };
    }
};

/// Checks `sig_file`, a .minisig, against `message` and returns its trusted
/// comment, which the signature covers too.
pub fn verify(key: PublicKey, sig_file: []const u8, message: []const u8) Error![]const u8 {
    var digest: [Blake2b512.digest_length]u8 = undefined;
    Blake2b512.hash(message, &digest, .{});
    return verifyDigest(key, sig_file, &digest);
}

fn verifyDigest(key: PublicKey, sig_file: []const u8, digest: *const [Blake2b512.digest_length]u8) Error![]const u8 {
    var lines = std.mem.splitScalar(u8, sig_file, '\n');
    const untrusted = trimCr(lines.next() orelse "");
    const sig_line = trimCr(lines.next() orelse "");
    const trusted_line = trimCr(lines.next() orelse "");
    const global_line = trimCr(lines.next() orelse "");
    const trusted_prefix = "trusted comment: ";
    if (!std.mem.startsWith(u8, untrusted, "untrusted comment: ") or !std.mem.startsWith(u8, trusted_line, trusted_prefix))
        return error.BadEncoding;

    var sig: [74]u8 = undefined;
    try decode(&sig, sig_line);
    if (!std.mem.eql(u8, sig[0..2], "ED")) return error.UnsupportedAlgorithm;
    if (!std.mem.eql(u8, sig[2..10], &key.id)) return error.WrongKey;
    const signature: Ed25519.Signature = .fromBytes(sig[10..74].*);
    signature.verify(digest, key.key) catch return error.BadSignature;

    const trusted = trusted_line[trusted_prefix.len..];
    var global: [64]u8 = undefined;
    try decode(&global, global_line);
    var signed: [64 + 1024]u8 = undefined;
    if (trusted.len > 1024) return error.BadEncoding;
    @memcpy(signed[0..64], sig[10..74]);
    @memcpy(signed[64..][0..trusted.len], trusted);
    const global_signature: Ed25519.Signature = .fromBytes(global);
    global_signature.verify(signed[0 .. 64 + trusted.len], key.key) catch return error.BadSignature;
    return trusted;
}

fn trimCr(line: []const u8) []const u8 {
    return std.mem.trimEnd(u8, line, "\r");
}

/// Base64 that must fill `out` exactly.
fn decode(out: []u8, text: []const u8) Error!void {
    const decoder = std.base64.standard.Decoder;
    const len = decoder.calcSizeForSlice(text) catch return error.BadEncoding;
    if (len != out.len) return error.BadEncoding;
    decoder.decode(out, text) catch return error.BadEncoding;
}

// minisign 0.12's own release: minisign-0.12-linux.tar.gz, its .minisig and
// the author's published key; the digest is the archive's BLAKE2b-512.
const vector = struct {
    const key = "RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3";
    const sig = "untrusted comment: signature from minisign secret key\n" ++
        "RUQf6LRCGA9i51+vFPSVJsPgR4eqpoQSwrDeyS6ZjSiKVYmcyNzZvI5GrBSeAip2d2WC66JGJD8Yd8kcHWwrYBjIuJPyLHahrwQ=\n" ++
        "trusted comment: timestamp:1737030580\tfile:minisign-0.12-linux.tar.gz\thashed\n" ++
        "fvukCLJv91XcKTSSFFksyWOFz/3qwhRs3bXTW7TtSX2AQVFPx7IRjwEvXkMNsPoF3UXG9rSb+uSg0nOb55v6CQ==\n";
    const digest = "1b2f5c4b31cfd76ff7fab663c5dd796a2869b4e5ec29ae9d1049d7f8c281ed2b89992a0c1d180b7022ff5278c41038fd8d5613d041d2c6c4d1e8963a32e1c5e8";
};

test verifyDigest {
    const key: PublicKey = try .parse(vector.key);
    var digest: [64]u8 = undefined;
    _ = try std.fmt.hexToBytes(&digest, vector.digest);
    try std.testing.expectEqualStrings("timestamp:1737030580\tfile:minisign-0.12-linux.tar.gz\thashed", try verifyDigest(key, vector.sig, &digest));

    // Another file, an edited trusted comment, CRLF line ends, another key.
    var other = digest;
    other[0] ^= 1;
    try std.testing.expectError(error.BadSignature, verifyDigest(key, vector.sig, &other));
    const edited = try std.mem.replaceOwned(u8, std.testing.allocator, vector.sig, "hashed", "hashes");
    defer std.testing.allocator.free(edited);
    try std.testing.expectError(error.BadSignature, verifyDigest(key, edited, &digest));
    const crlf = try std.mem.replaceOwned(u8, std.testing.allocator, vector.sig, "\n", "\r\n");
    defer std.testing.allocator.free(crlf);
    _ = try verifyDigest(key, crlf, &digest);
    var wrong = key;
    wrong.id[0] ^= 1;
    try std.testing.expectError(error.WrongKey, verifyDigest(wrong, vector.sig, &digest));
    try std.testing.expectError(error.BadEncoding, PublicKey.parse("RWQf6LRC"));
}
