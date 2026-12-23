#!/usr/bin/env python3
"""Edge camera simulator - plays the role of the roadside edge servers.

Sends violation events (with a generated plate photo) to the cloud API.

Examples:
  python tools/edge_simulator.py --url https://traffic.example.com -n 20
  python tools/edge_simulator.py --url https://traffic.example.com -n 5 --pq     # post-quantum encrypted
  python tools/edge_simulator.py --url http://localhost:8080 -n 50 --rate 10     # 10 req/s load test

Needs: pip install requests pillow kyber-py cryptography
"""
import argparse
import base64
import io
import json
import os
import random
import sys
import time

import requests

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "app", "server"))

INTERSECTIONS = ["Tahrir Sq / Qasr El Nil", "Ramses / 26 July", "6th October Bridge exit",
                 "Salah Salem / Autostrad", "Nasr City / Abbas El Akkad", "Corniche / Maspero",
                 "Heliopolis / Merghany", "Giza Sq / Murad"]
TYPES = ["SPEEDING", "RED_LIGHT", "BUS_LANE", "NO_SEATBELT"]


def load_plates():
    with open(os.path.join(HERE, "registered_plates.txt")) as f:
        plates = [p.strip() for p in f if p.strip()]
    return plates + ["XQZ 0001", "QQQ 9999"]          # a few unregistered plates


def plate_photo(plate, cam):
    """Generate a small JPEG that looks like a cropped plate image."""
    try:
        from PIL import Image, ImageDraw, ImageFont
    except ImportError:
        return None
    img = Image.new("RGB", (480, 200), (40, 44, 52))
    d = ImageDraw.Draw(img)
    d.rectangle([60, 50, 420, 150], fill=(245, 245, 245), outline=(20, 90, 200), width=6)
    d.rectangle([60, 50, 420, 72], fill=(20, 90, 200))
    try:
        font = ImageFont.truetype("DejaVuSans-Bold.ttf", 54)
        small = ImageFont.truetype("DejaVuSans.ttf", 16)
    except OSError:
        font = small = ImageFont.load_default()
    d.text((240, 112), plate, fill=(10, 10, 10), font=font, anchor="mm")
    d.text((10, 175), f"{cam}  {time.strftime('%Y-%m-%d %H:%M:%S')}", fill=(230, 230, 0), font=small)
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=80)
    return base64.b64encode(buf.getvalue()).decode()


def make_violation(plates, with_photo=True):
    vtype = random.choice(TYPES)
    cam = f"CAM-{random.randint(1, 2500):04d}"
    plate = random.choice(plates)
    v = {"camera_id": cam, "intersection": random.choice(INTERSECTIONS), "plate": plate, "type": vtype}
    if vtype == "SPEEDING":
        v["speed_limit"] = random.choice([60, 80, 100])
        v["speed"] = v["speed_limit"] + random.randint(10, 60)
    if with_photo:
        photo = plate_photo(plate, cam)
        if photo:
            v["image_b64"] = photo
    return v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True, help="base URL, e.g. https://traffic.example.com")
    ap.add_argument("-n", type=int, default=10, help="number of violations")
    ap.add_argument("--rate", type=float, default=2, help="requests per second")
    ap.add_argument("--pq", action="store_true", help="encrypt with ML-KEM-768 (post-quantum)")
    ap.add_argument("--no-photo", action="store_true")
    a = ap.parse_args()

    base = a.url.rstrip("/")
    s = requests.Session()
    s.headers["User-Agent"] = "SmartTraffic-EdgeNode/1.0"
    plates = load_plates()

    ek = None
    if a.pq:
        import pq
        info = s.get(base + "/api/pq/public-key", timeout=10).json()
        ek = base64.b64decode(info["public_key"])
        print(f"[pq] fetched server public key: {info['kem']} ({len(ek)} bytes)")

    ok = 0
    for i in range(a.n):
        v = make_violation(plates, with_photo=not a.no_photo)
        try:
            if ek:
                import pq
                env = pq.encrypt_for(ek, v)
                r = s.post(base + "/api/pq/violations", json=env, timeout=15)
                extra = f" kem_ct={len(base64.b64decode(env['kem_ct']))}B"
            else:
                r = s.post(base + "/api/violations", json=v, timeout=15)
                extra = ""
            body = r.json() if r.headers.get("content-type", "").startswith("application/json") else {}
            ok += r.status_code in (201, 202)
            print(f"{i+1:>3} {r.status_code} {v['plate']:<9} {v['type']:<11} "
                  f"{body.get('violation_id', '')} task={body.get('accepted_by', '-')}{extra}")
        except Exception as e:
            print(f"{i+1:>3} ERROR {e}")
        time.sleep(1 / a.rate)
    print(f"\nDone: {ok}/{a.n} accepted")


if __name__ == "__main__":
    main()
