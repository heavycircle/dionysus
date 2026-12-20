"""Signs files as minisign does, with a fixed test key: for tests/cli.sh's
`dino update` cases, which can't rely on minisign being installed. Ed25519 is
the RFC 8032 reference code; minisign's format is
https://jedisct1.github.io/minisign/#signature-format.

    minisign_sign.py public          # the public key, as DINO_UPDATE_PUBLIC_KEY
    minisign_sign.py sign <file> [trusted comment]   # writes <file>.minisig
"""
import base64
import hashlib
import sys

p = 2**255 - 19
q = 2**252 + 27742317777372353535851937790883648493


def inv(x):
    return pow(x, p - 2, p)


d = -121665 * inv(121666) % p
sqrt_m1 = pow(2, (p - 1) // 4, p)


def add(P, Q):
    A, B = (P[1] - P[0]) * (Q[1] - Q[0]) % p, (P[1] + P[0]) * (Q[1] + Q[0]) % p
    C, D = 2 * P[3] * Q[3] * d % p, 2 * P[2] * Q[2] % p
    E, F, G, H = B - A, D - C, D + C, B + A
    return (E * F, G * H, F * G, E * H)


def mul(s, P):
    Q = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            Q = add(Q, P)
        P = add(P, P)
        s >>= 1
    return Q


def recover_x(y, sign):
    x2 = (y * y - 1) * inv(d * y * y + 1)
    x = pow(x2, (p + 3) // 8, p)
    if (x * x - x2) % p != 0:
        x = x * sqrt_m1 % p
    if (x & 1) != sign:
        x = p - x
    return x


gy = 4 * inv(5) % p
gx = recover_x(gy, 0)
G = (gx, gy, 1, gx * gy % p)


def compress(P):
    zi = inv(P[2])
    x, y = P[0] * zi % p, P[1] * zi % p
    return int.to_bytes(y | ((x & 1) << 255), 32, "little")


def expand(seed):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a, h[32:]


def public(seed):
    return compress(mul(expand(seed)[0], G))


def sign(seed, msg):
    a, prefix = expand(seed)
    A = compress(mul(a, G))
    r = int.from_bytes(hashlib.sha512(prefix + msg).digest(), "little") % q
    R = compress(mul(r, G))
    h = int.from_bytes(hashlib.sha512(R + A + msg).digest(), "little") % q
    return R + int.to_bytes((r + h * a) % q, 32, "little")


SEED = bytes(range(32))
KEY_ID = b"dinotest"


def b64(data):
    return base64.b64encode(data).decode()


if __name__ == "__main__":
    if sys.argv[1:] == ["public"]:
        print(b64(b"Ed" + KEY_ID + public(SEED)))
    elif len(sys.argv) in (3, 4) and sys.argv[1] == "sign":
        path = sys.argv[2]
        with open(path, "rb") as f:
            digest = hashlib.blake2b(f.read()).digest()
        sig = sign(SEED, digest)
        trusted = sys.argv[3] if len(sys.argv) == 4 else "timestamp:0\tfile:" + path.rsplit("/", 1)[-1] + "\thashed"
        with open(path + ".minisig", "w") as f:
            f.write("untrusted comment: dino test key\n")
            f.write(b64(b"ED" + KEY_ID + sig) + "\n")
            f.write("trusted comment: " + trusted + "\n")
            f.write(b64(sign(SEED, sig + trusted.encode())) + "\n")
    else:
        sys.exit(__doc__)
