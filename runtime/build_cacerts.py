#!/usr/bin/env python3
"""Builds a deterministic Java KeyStore (JKS v2) cacerts file from PEM certificates.

Format matches OpenJDK sun.security.provider.JavaKeyStore (magic 0xFEEDFEED,
version 2, trustedCertEntry tag 2, SHA-1 integrity digest with whitener).
"""

import argparse
import base64
import hashlib
from pathlib import Path
import re
import struct
import sys

JKS_MAGIC = 0xFEEDFEED
JKS_VERSION = 2
TAG_TRUSTED_CERT = 2
PEM_CERT_RE = re.compile(
    r"-----BEGIN CERTIFICATE-----\s*([A-Za-z0-9+/=\s]+?)\s*-----END CERTIFICATE-----",
    re.ASCII,
)


def encode_modified_utf8(value: str) -> bytes:
    """Encodes an ASCII/UTF-8 string for Java DataOutputStream.writeUTF."""
    encoded = value.encode("utf-8")
    if len(encoded) > 0xFFFF:
        raise ValueError(f"JKS string too long: {value!r}")
    return struct.pack(">H", len(encoded)) + encoded


def load_pem_certs(certs_dir: Path) -> list[tuple[str, bytes]]:
    entries: list[tuple[str, bytes]] = []
    seen_aliases: set[str] = set()
    for path in sorted(certs_dir.rglob("*.crt")):
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8", errors="strict")
        matches = PEM_CERT_RE.findall(text)
        if not matches:
            continue
        base_alias = re.sub(r"[^a-z0-9._-]+", "_", path.stem.lower()).strip("_") or "cert"
        for idx, b64_body in enumerate(matches):
            der = base64.b64decode("".join(b64_body.split()), validate=True)
            alias = base_alias if len(matches) == 1 else f"{base_alias}_{idx}"
            if alias in seen_aliases:
                suffix = 1
                while f"{alias}_{suffix}" in seen_aliases:
                    suffix += 1
                alias = f"{alias}_{suffix}"
            seen_aliases.add(alias)
            entries.append((alias, der))
    return entries


def build_jks(entries: list[tuple[str, bytes]], epoch_seconds: int, password: str = "changeit") -> bytes:
    timestamp_ms = epoch_seconds * 1000
    body = bytearray()
    body += struct.pack(">III", JKS_MAGIC, JKS_VERSION, len(entries))
    cert_type = encode_modified_utf8("X.509")
    for alias, der in entries:
        body += struct.pack(">I", TAG_TRUSTED_CERT)
        body += encode_modified_utf8(alias)
        body += struct.pack(">q", timestamp_ms)
        body += cert_type
        body += struct.pack(">I", len(der))
        body += der

    digest = hashlib.sha1()
    digest.update(password.encode("utf-16-be"))
    digest.update(b"Mighty Aphrodite")
    digest.update(body)
    body += digest.digest()
    return bytes(body)


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate deterministic JKS v2 cacerts from PEM files.")
    parser.add_argument("--certs-dir", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--epoch", required=True, type=int)
    parser.add_argument("--min-certs", type=int, default=50)
    args = parser.parse_args()

    entries = load_pem_certs(args.certs_dir)
    if len(entries) < args.min_certs:
        sys.exit(f"Expected at least {args.min_certs} CA certificates in {args.certs_dir}, found {len(entries)}")

    jks_bytes = build_jks(entries, args.epoch)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(jks_bytes)
    print(f"Wrote {args.output} ({len(entries)} CA certificates, {len(jks_bytes)} bytes)")


if __name__ == "__main__":
    main()
