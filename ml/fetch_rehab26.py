"""Fetch the author's original REHAB26 files and verify the record's published checksums."""

import argparse
import fcntl
import hashlib
from pathlib import Path
import subprocess

RECORD = "https://zenodo.org/records/23018128/files/"
MANIFEST = {
    "Error_types.csv": "2f89da48c2c26b4868a59deaa4fb3ed9",
    "Segmentation.csv": "3d1cf6b552f60ef03eb8f5db977c139f",
    "Segmentation.txt": "502475f709390d96b599da65fa45ffd3",
    "videos.zip": "f21dc596f4ef84e21060a43a65c2f30b",
}


def checksum(path):
    with path.open("rb") as src:
        return hashlib.file_digest(src, "md5").hexdigest()


def fetch(dest, name, digest):
    path = dest / name
    partial = dest / (name + ".part")
    if path.exists():
        if checksum(path) != digest:
            raise ValueError(f"Existing {path} differs from record 23018128. Move it aside before retrying.")
        print(f"Verified {path}")
        return
    if not partial.is_file() or checksum(partial) != digest:
        subprocess.run([
            "curl", "--fail", "--show-error", "--location", "--proto", "=https",
            "--proto-redir", "=https", "--retry", "2", "--continue-at", "-",
            "--output", str(partial), RECORD + name + "?download=1",
        ], check=True)
    if checksum(partial) != digest:
        raise ValueError(f"Incomplete or corrupt {partial}. Check the download before retrying.")
    partial.rename(path)
    print(f"Verified {path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dest", required=True, type=Path)
    parser.add_argument("--with-videos", action="store_true", help="Also download the 8.4 GB original video archive")
    args = parser.parse_args()
    args.dest.mkdir(parents=True, exist_ok=True)
    with (args.dest / ".rehab26-download.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for name, digest in MANIFEST.items():
            if name != "videos.zip" or args.with_videos:
                fetch(args.dest, name, digest)


if __name__ == "__main__":
    main()
