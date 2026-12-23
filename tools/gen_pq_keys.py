#!/usr/bin/env python3
"""Create the ML-KEM-768 key pair and store it in AWS Secrets Manager.

Run in AWS CloudShell:
  pip3 install kyber-py
  python3 tools/gen_pq_keys.py            # creates secret tc/pq-keys

All API tasks read the same key pair from the secret (stateless design).
"""
import base64
import json
import subprocess

from kyber_py.ml_kem import ML_KEM_768

ek, dk = ML_KEM_768.keygen()
secret = json.dumps({"PQ_EK_B64": base64.b64encode(ek).decode(),
                     "PQ_DK_B64": base64.b64encode(dk).decode()})
with open("/tmp/pq-secret.json", "w") as f:
    f.write(secret)
print(f"ML-KEM-768 key pair generated: public {len(ek)} bytes, private {len(dk)} bytes")
out = subprocess.run(["aws", "secretsmanager", "create-secret", "--name", "tc/pq-keys",
                      "--description", "ML-KEM-768 key pair for post-quantum violation decryption",
                      "--secret-string", "file:///tmp/pq-secret.json",
                      "--query", "ARN", "--output", "text"], capture_output=True, text=True)
print(out.stdout or out.stderr)
subprocess.run(["rm", "-f", "/tmp/pq-secret.json"])
