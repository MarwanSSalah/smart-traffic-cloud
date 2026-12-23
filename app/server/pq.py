"""Post-quantum encryption / decryption (BONUS).

Scheme (hybrid KEM + AEAD, same idea as TLS X25519MLKEM768 / HPKE):
  1. The server owns an ML-KEM-768 key pair (NIST FIPS 203, "Kyber").
  2. The edge camera fetches the public (encapsulation) key.
  3. The camera runs ML-KEM Encaps -> (shared_secret, kem_ciphertext).
  4. shared_secret -> HKDF-SHA256 -> 32-byte AES key.
  5. The violation JSON is encrypted with AES-256-GCM.
  6. The server runs ML-KEM Decaps with its private key, derives the same
     AES key and DECRYPTS the violation record.

A quantum computer running Shor's algorithm breaks RSA / ECDH key exchange,
but not ML-KEM (lattice-based). AES-256 keeps ~128-bit security vs Grover.

Statelessness: the key pair is NOT generated per container. It is loaded from
AWS Secrets Manager (env PQ_EK_B64 / PQ_DK_B64), so every ECS task can decrypt
any request. Locally, a key pair is generated at start-up.
"""
import base64
import json
import os

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from kyber_py.ml_kem import ML_KEM_768

ALG = "ML-KEM-768 + HKDF-SHA256 + AES-256-GCM"
_INFO = b"smart-traffic-violation-v1"

_ek = None
_dk = None


def b64e(b):
    return base64.b64encode(b).decode()


def b64d(s):
    return base64.b64decode(s)


def generate_keypair():
    ek, dk = ML_KEM_768.keygen()
    return ek, dk


def load_keys():
    global _ek, _dk
    if _ek is not None:
        return _ek, _dk
    ek_b64, dk_b64 = os.getenv("PQ_EK_B64"), os.getenv("PQ_DK_B64")
    if ek_b64 and dk_b64:
        _ek, _dk = b64d(ek_b64), b64d(dk_b64)
    else:
        _ek, _dk = generate_keypair()
    return _ek, _dk


def public_key_b64():
    ek, _ = load_keys()
    return b64e(ek)


def _derive(shared_secret):
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=_INFO).derive(shared_secret)


def encrypt_for(ek_bytes, payload: dict) -> dict:
    """Client side (edge camera): encrypt a violation for the server."""
    shared, kem_ct = ML_KEM_768.encaps(ek_bytes)
    key = _derive(shared)
    nonce = os.urandom(12)
    ct = AESGCM(key).encrypt(nonce, json.dumps(payload).encode(), _INFO)
    return {"alg": ALG, "kem_ct": b64e(kem_ct), "nonce": b64e(nonce), "ciphertext": b64e(ct)}


def decrypt(envelope: dict) -> dict:
    """Server side: ML-KEM decapsulation + AES-GCM decryption."""
    _, dk = load_keys()
    shared = ML_KEM_768.decaps(dk, b64d(envelope["kem_ct"]))
    key = _derive(shared)
    pt = AESGCM(key).decrypt(b64d(envelope["nonce"]), b64d(envelope["ciphertext"]), _INFO)
    return json.loads(pt)
