#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = ["cryptography"]
#
# [[tool.uv.index]]
# url = "https://pypi.org/simple"
# default = true
# ///
"""Decrypts a Cashcaval diagnostics file (.ccdg) into a folder.

    uv run scripts/decrypt_diagnostics.py <envelope.ccdg> <private-key.pem> <output-folder>

The envelope format is in docs/diagnostics.md. The private key is the developers' X25519 key
(PKCS#8 PEM). The output folder receives the files of the bundle: report.json and the files that
explain the failure, such as the decrypted statement. They hold real personal data: keep them on an
encrypted disk and delete them when the investigation ends.

uv installs the `cryptography` package that the script block above lists. To run the script with
plain Python, install that package first.
"""

import argparse
import hashlib
import io
import pathlib
import sys
import zipfile

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import (
    X25519PrivateKey,
    X25519PublicKey,
)
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

MAGIC = b"CCDG"
VERSION = 1
KEY_ID_LENGTH = 4
PUBLIC_KEY_LENGTH = 32
NONCE_LENGTH = 12
TAG_LENGTH = 16
HEADER_LENGTH = 4 + 1 + KEY_ID_LENGTH + PUBLIC_KEY_LENGTH + NONCE_LENGTH
HKDF_INFO = b"cashcaval-diagnostics-v1"


class EnvelopeError(Exception):
    pass


def public_key_bytes(private_key: X25519PrivateKey) -> bytes:
    return private_key.public_key().public_bytes(
        serialization.Encoding.Raw, serialization.PublicFormat.Raw
    )


def decrypt(envelope: bytes, private_key: X25519PrivateKey) -> bytes:
    """Returns the plain bytes of an envelope: the bundle's zip."""
    if len(envelope) < HEADER_LENGTH + TAG_LENGTH or envelope[:4] != MAGIC:
        raise EnvelopeError("This is not a Cashcaval diagnostics file.")
    if envelope[4] != VERSION:
        raise EnvelopeError(f"Unknown envelope version {envelope[4]}.")
    recipient = public_key_bytes(private_key)
    key_id = envelope[5 : 5 + KEY_ID_LENGTH]
    if key_id != hashlib.sha256(recipient).digest()[:KEY_ID_LENGTH]:
        raise EnvelopeError("The file is encrypted to a different key.")
    ephemeral = envelope[9 : 9 + PUBLIC_KEY_LENGTH]
    nonce = envelope[9 + PUBLIC_KEY_LENGTH : HEADER_LENGTH]
    header = envelope[:HEADER_LENGTH]
    shared = private_key.exchange(X25519PublicKey.from_public_bytes(ephemeral))
    key = HKDF(
        algorithm=hashes.SHA256(),
        length=32,
        salt=ephemeral + recipient,
        info=HKDF_INFO,
    ).derive(shared)
    try:
        return AESGCM(key).decrypt(nonce, envelope[HEADER_LENGTH:], header)
    except InvalidTag:
        raise EnvelopeError("The file was changed, or the key is wrong.") from None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("envelope", type=pathlib.Path, help="the .ccdg file")
    parser.add_argument("private_key", type=pathlib.Path, help="the private key, PKCS#8 PEM")
    parser.add_argument("output", type=pathlib.Path, help="a folder for the bundle's files")
    args = parser.parse_args()

    private_key = serialization.load_pem_private_key(args.private_key.read_bytes(), password=None)
    if not isinstance(private_key, X25519PrivateKey):
        print("The private key is not an X25519 key.", file=sys.stderr)
        return 2
    try:
        plain = decrypt(args.envelope.read_bytes(), private_key)
    except EnvelopeError as error:
        print(error, file=sys.stderr)
        return 1
    args.output.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(plain)) as bundle:
        for name in bundle.namelist():
            # A bundle is trusted only as far as its envelope; still, never write outside the folder.
            target = (args.output / name).resolve()
            if args.output.resolve() not in target.parents:
                print(f"Skipped {name}: it points outside the output folder.", file=sys.stderr)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(bundle.read(name))
            print(target)
    return 0


if __name__ == "__main__":
    sys.exit(main())
