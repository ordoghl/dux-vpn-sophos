"""Print the current TOTP code (RFC 6238) for a secret read on stdin.

The secret is never taken from argv, so it does not show up in /proc.

Accepted input:
  - base32 secret, e.g. JBSWY3DPEHPK3PXP (case, spaces and dashes ignored; 0 and 8 read as O and B)
  - hex secret, e.g. 3132333435363738393031323334353637383930, or with a hex: prefix
  - otpauth://totp/...?secret=...&digits=...&period=...&algorithm=...
  - otpauth-migration://offline?data=... (Google Authenticator export, one TOTP account)

Usage: totp.py check|fresh
  check  print the code for the current time step
  fresh  if fewer than 5 seconds of the current step are left, wait for the next one first

OTP_VPN_TIME overrides the clock (tests only).
"""

import base64
import hashlib
import hmac
import os
import re
import struct
import sys
import time
import urllib.parse

B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
# Whitespace of any kind plus zero-width characters that come along when copying from web pages.
JUNK = re.compile(r"[\s\u200b\u200c\u200d\u2060\ufeff-]")


class Bad(Exception):
    pass


def describe(c):
    if c == "1":
        return "the digit 1, which base32 does not use: it is probably the letter I or L"
    if c.isdigit():
        return "a digit that base32 does not use"
    if c.isalpha():
        return "a letter outside A-Z"
    return "the symbol %r" % c


def b32(up):
    if len(up) % 8 in (1, 3, 6):
        raise Bad("%d characters is not a valid base32 length; a character may be missing" % len(up))
    return base64.b32decode(up + "=" * (-len(up) % 8))


def decode_secret(text):
    s = JUNK.sub("", text)
    if not s:
        raise Bad("the secret is empty")
    if s.lower().startswith("hex:"):
        try:
            return bytes.fromhex(s[4:])
        except ValueError:
            raise Bad("the part after hex: is not valid hex")
    up = s.upper().rstrip("=")
    if re.fullmatch(r"[A-Z2-7]+", up):
        return b32(up)
    if re.fullmatch(r"[0-9A-Fa-f]+", s) and len(s) % 2 == 0:
        return bytes.fromhex(s)
    # Base32 leaves out 0 and 8 because they look like O and B, but they get typed
    # anyway when a secret is copied by hand. 1 stays an error: it could be I or L.
    fixed = up.replace("0", "O").replace("8", "B")
    if re.fullmatch(r"[A-Z2-7]+", fixed):
        return b32(fixed)
    i = next(i for i, c in enumerate(up) if c not in B32)
    raise Bad(
        "character %d of %d is %s. Expected a base32 secret (A-Z, 2-7), a hex secret (0-9, A-F) "
        "or an otpauth:// link" % (i + 1, len(up), describe(up[i]))
    )


def varint(buf, i):
    shift = value = 0
    while True:
        if i >= len(buf):
            raise Bad("the export link is truncated")
        b = buf[i]
        i += 1
        value |= (b & 0x7F) << shift
        if not b & 0x80:
            return value, i
        shift += 7


def protobuf_fields(buf):
    """Yield (field number, value) pairs; enough for Google Authenticator's export format."""
    i = 0
    while i < len(buf):
        key, i = varint(buf, i)
        num, wire = key >> 3, key & 7
        if wire == 0:
            value, i = varint(buf, i)
        elif wire == 2:
            length, i = varint(buf, i)
            value, i = buf[i:i + length], i + length
        elif wire == 1:
            value, i = buf[i:i + 8], i + 8
        elif wire == 5:
            value, i = buf[i:i + 4], i + 4
        else:
            raise Bad("the export link is not a Google Authenticator export")
        yield num, value


def from_migration(link):
    q = urllib.parse.parse_qs(urllib.parse.urlparse(link).query)
    # parse_qs turns a raw "+" into a space; QR decoders often leave "+" unescaped.
    data = q.get("data", [""])[0].replace(" ", "+")
    try:
        payload = base64.b64decode(data + "=" * (-len(data) % 4))
    except ValueError:
        raise Bad("the data in the export link is not valid base64")
    accounts = []
    for num, value in protobuf_fields(payload):
        if num != 1:
            continue
        acc = {"secret": b"", "name": "", "issuer": "", "algo": 1, "digits": 1, "type": 2}
        for f, v in protobuf_fields(value):
            if f == 1:
                acc["secret"] = v
            elif f == 2:
                acc["name"] = v.decode("utf-8", "replace")
            elif f == 3:
                acc["issuer"] = v.decode("utf-8", "replace")
            elif f == 4:
                acc["algo"] = v
            elif f == 5:
                acc["digits"] = v
            elif f == 6:
                acc["type"] = v
        accounts.append(acc)
    totp = [a for a in accounts if a["type"] == 2]
    if len(totp) != 1:
        names = ", ".join((a["issuer"] + ": " if a["issuer"] else "") + a["name"] for a in totp) or "none"
        raise Bad(
            "the export link has %d TOTP accounts (%s). Export only the VPN account "
            "from Google Authenticator and paste that link" % (len(totp), names)
        )
    a = totp[0]
    algo = {1: "SHA1", 2: "SHA256", 3: "SHA512"}.get(a["algo"])
    if not algo:
        raise Bad("the exported account uses an unsupported algorithm")
    return a["secret"], {1: 6, 2: 8}.get(a["digits"], 6), 30, algo


def parse(raw):
    raw = raw.strip()
    low = raw.lower()
    if low.startswith("otpauth-migration://"):
        key, digits, period, algo = from_migration(raw)
    elif low.startswith("otpauth://"):
        u = urllib.parse.urlparse(raw)
        if u.netloc.lower() != "totp":
            raise Bad("only otpauth://totp/ links are supported, not %s" % u.netloc)
        q = {k.lower(): v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        key = decode_secret(q.get("secret", ""))
        try:
            digits = int(q.get("digits", 6))
            period = int(q.get("period", 30))
        except ValueError:
            raise Bad("digits and period in the link must be numbers")
        algo = q.get("algorithm", "SHA1").upper()
    else:
        key, digits, period, algo = decode_secret(raw), 6, 30, "SHA1"
    if algo not in ("SHA1", "SHA256", "SHA512"):
        raise Bad("unsupported algorithm %s" % algo)
    if not 6 <= digits <= 10 or period <= 0:
        raise Bad("unsupported digits or period")
    if not key:
        raise Bad("the secret is empty")
    return key, digits, period, algo


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "check"
    try:
        key, digits, period, algo = parse(sys.stdin.read())
    except Bad as e:
        sys.exit("Invalid TOTP secret: %s" % e)
    fixed = os.environ.get("OTP_VPN_TIME")
    now = int(fixed) if fixed else time.time()
    if mode == "fresh" and not fixed and period - now % period < 5:
        time.sleep(period - now % period + 0.5)
        now = time.time()
    mac = hmac.new(key, struct.pack(">Q", int(now // period)), getattr(hashlib, algo.lower())).digest()
    off = mac[-1] & 15
    code = (struct.unpack(">I", mac[off:off + 4])[0] & 0x7FFFFFFF) % 10 ** digits
    print(str(code).zfill(digits))


if __name__ == "__main__":
    main()
