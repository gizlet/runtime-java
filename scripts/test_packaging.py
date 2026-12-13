#!/usr/bin/env python3
"""Unit tests for Schema 3 Java runtime manifest, .gzl packaging, notice, and cacerts generation."""

import base64
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import zipfile

PROJECT = Path(__file__).resolve().parent.parent


class PackagingTests(unittest.TestCase):
    def test_manifest_omits_entry_and_sets_schema3_mount_names(self) -> None:
        with TemporaryDirectory() as tmp:
            out = Path(tmp) / "manifest.json"
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/manifest.py"), str(PROJECT / "gizlet.toml"), str(out)],
                check=True,
            )
            manifest = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(manifest["schema"], 3)
            self.assertEqual(manifest["kind"], "runtime")
            self.assertEqual(manifest["id"], "io.gizlet.runtime-java")
            self.assertEqual(manifest["runtime"], 1)
            self.assertEqual(manifest["target"], "aarch64-unknown-linux-gnu")
            self.assertEqual(manifest["tier"], "lite")
            self.assertEqual(manifest["rootfs"], "runtime.sqfs")
            self.assertEqual(
                manifest["mount_names"],
                [
                    "zulu17.squashfs",
                    "jre17.squashfs",
                    "zulu17.48.15-ca-jre17.0.10-linux.squashfs",
                    "zulu17.54.21-ca-jre17.0.13-linux.squashfs",
                ],
            )
            self.assertNotIn("entry", manifest)
            self.assertNotIn("license", manifest)
            self.assertNotIn("links", manifest)

    def test_pack_creates_valid_schema3_gzl_without_entry(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            stage = root / "stage"
            dist = root / "dist"
            stage.mkdir()
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/manifest.py"), str(PROJECT / "gizlet.toml"), str(stage / "manifest.json")],
                check=True,
            )
            (stage / "runtime.sqfs").write_bytes(b"hsqs" + b"\x00" * 64)
            (stage / "LICENSE").write_text("MIT\n", encoding="utf-8")
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/pack.py"), str(stage), str(dist)],
                check=True,
            )
            gzls = list(dist.glob("*.gzl"))
            self.assertEqual(len(gzls), 1)
            with zipfile.ZipFile(gzls[0]) as archive:
                names = set(archive.namelist())
                self.assertIn("manifest.json", names)
                self.assertIn("runtime.sqfs", names)
                self.assertIn("CHECKSUMS", names)
                manifest = json.loads(archive.read("manifest.json"))
                self.assertEqual(manifest["schema"], 3)
                self.assertNotIn("entry", manifest)

    def test_corresponding_source_matches_jre_and_static_launcher(self) -> None:
        directory = PROJECT / "debian/forky-jre"
        packages = json.loads((directory / "packages.lock.json").read_text())
        sources = json.loads((directory / "sources.lock.json").read_text())
        binaries = {item["name"] for item in packages["packages"]}
        self.assertEqual(set(sources["binary_to_source"]), binaries | {"musl-dev"})
        versions = {f"{item['name']}={item['version']}" for item in sources["sources"]}
        self.assertEqual(versions, set(sources["binary_to_source"].values()))

    def test_notice_includes_gpl_classpath_exception_and_pinned_debian_versions(self) -> None:
        with TemporaryDirectory() as tmp:
            out = Path(tmp) / "NOTICE.md"
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/notice.py"), str(PROJECT), "21.0.13.1-dev.1", str(out)],
                check=True,
            )
            text = out.read_text(encoding="utf-8")
            self.assertIn("GPL-2.0-only WITH Classpath-exception-2.0", text)
            self.assertIn("Classpath Exception", text)
            self.assertIn("openjdk-21-jre-headless", text)
            self.assertIn("fonts-dejavu-core", text)
            self.assertIn("musl-dev", text)
            self.assertIn("20261208T000000Z", text)
            self.assertIn("io.gizlet.runtime-java-21.0.13.1-dev.1-source.tar", text)

    def test_build_cacerts_is_deterministic_and_valid_jks(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            certs = root / "certs"
            certs.mkdir()
            fake_der = b"\x30\x82\x00\x10" + b"\x01" * 16
            pem = (
                "-----BEGIN CERTIFICATE-----\n"
                + base64.b64encode(fake_der).decode("ascii")
                + "\n-----END CERTIFICATE-----\n"
            )
            (certs / "Test_CA_Alpha.crt").write_text(pem, encoding="utf-8")
            (certs / "Test_CA_Beta.crt").write_text(pem, encoding="utf-8")

            out1 = root / "cacerts1"
            out2 = root / "cacerts2"
            for out in (out1, out2):
                subprocess.run(
                    [
                        sys.executable,
                        str(PROJECT / "runtime/build_cacerts.py"),
                        "--certs-dir",
                        str(certs),
                        "--output",
                        str(out),
                        "--epoch",
                        "1796688000",
                        "--min-certs",
                        "2",
                    ],
                    check=True,
                )

            raw1 = out1.read_bytes()
            raw2 = out2.read_bytes()
            self.assertEqual(raw1, raw2)
            magic, version, count = struct.unpack_from(">III", raw1, 0)
            self.assertEqual(magic, 0xFEEDFEED)
            self.assertEqual(version, 2)
            self.assertEqual(count, 2)

            body, trailer = raw1[:-20], raw1[-20:]
            expected = hashlib.sha1(b"changeit".decode("ascii").encode("utf-16-be") + b"Mighty Aphrodite" + body).digest()
            self.assertEqual(trailer, expected)


if __name__ == "__main__":
    unittest.main()
