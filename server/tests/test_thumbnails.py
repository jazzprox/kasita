"""Product photos have small copies for lists: ?w=96|160|320, made on first request and kept."""
import io
import os

from PIL import Image

from app.routers import products as pr
from app.services import identify as ident


def _photo():
    buf = io.BytesIO()
    # noise, not a flat colour: a flat picture compresses to a few hundred bytes at any size
    Image.frombytes("RGB", (1600, 2000), os.urandom(1600 * 2000 * 3)).save(buf, "JPEG", quality=80)
    return buf.getvalue()


def _stored_photo(client, jazz, monkeypatch):
    h, hid = jazz
    monkeypatch.setattr(ident, "ask_chatgpt", lambda db, hh, jpeg: {"name": "Rice 1 kg", "category": "Pantry"})
    url = client.post(f"/api/households/{hid}/products/identify", headers=h,
                      files={"file": ("p.jpg", _photo(), "image/jpeg")}).json()["image_url"]
    return hid, "/" + url.split("/", 3)[3]


def test_thumbnails_are_small_cached_and_only_in_fixed_sizes(client, jazz, monkeypatch):
    hid, path = _stored_photo(client, jazz, monkeypatch)
    full = client.get(path)
    assert full.status_code == 200 and Image.open(io.BytesIO(full.content)).size == (800, 1000)   # stored upright, 1000 px
    for w in ident.THUMB_WIDTHS:
        r = client.get(f"{path}?w={w}")
        assert r.status_code == 200 and r.headers["content-type"] == "image/jpeg"
        assert "immutable" in r.headers["cache-control"]
        img = Image.open(io.BytesIO(r.content))
        # the SHORT side is the width the app asked for (it crops to fill a square), the long side keeps the ratio
        assert img.size == (w, round(w * 1000 / 800)) and len(r.content) < len(full.content) / 3, (w, img.size, len(r.content))
    name = path.rsplit("/", 1)[1]
    thumbs = ident.product_images_dir(hid) / "thumbs"
    assert sorted(f.name for f in thumbs.iterdir()) == sorted(f"{name[:-4]}-{w}.jpg" for w in ident.THUMB_WIDTHS)
    again = client.get(f"{path}?w=160")                       # second time comes from the kept file
    assert again.status_code == 200 and again.content == client.get(f"{path}?w=160").content
    # a width that is not on the list never creates a file: the original comes back
    odd = client.get(f"{path}?w=123")
    assert odd.status_code == 200 and odd.content == full.content
    assert len(list(thumbs.iterdir())) == 3
    assert client.get("/api/product-images/" + hid + "/" + "0" * 32 + ".jpg?w=160").status_code == 404
    assert client.get(f"{path}?w=abc").status_code == 422     # not a number: FastAPI rejects it


def test_a_photo_smaller_than_the_width_is_served_as_it_is(client, jazz, monkeypatch):
    hid, path = _stored_photo(client, jazz, monkeypatch)
    # shrink the stored photo to 200 px: a 320 request must not upscale or make a copy
    name = path.rsplit("/", 1)[1]
    src = ident.product_images_dir(hid) / name
    Image.new("RGB", (200, 150), "blue").save(src, "JPEG")      # short side 150 < 320: nothing to shrink
    r = client.get(f"{path}?w=320")
    assert r.status_code == 200 and r.content == src.read_bytes()
    assert not (ident.product_images_dir(hid) / "thumbs" / f"{name[:-4]}-320.jpg").exists()


def test_deleting_a_photo_removes_its_thumbnails(client, jazz, monkeypatch):
    hid, path = _stored_photo(client, jazz, monkeypatch)
    for w in (96, 160):
        assert client.get(f"{path}?w={w}").status_code == 200
    name = path.rsplit("/", 1)[1]
    pr._drop_local_photo(f"https://kasita.example/api/product-images/{hid}/{name}")
    assert not (ident.product_images_dir(hid) / name).exists()
    assert list((ident.product_images_dir(hid) / "thumbs").glob(f"{name[:-4]}-*.jpg")) == []
    assert client.get(f"{path}?w=96").status_code == 404


def test_a_very_long_photo_is_capped_at_twice_the_width(client, jazz, monkeypatch):
    hid, path = _stored_photo(client, jazz, monkeypatch)
    name = path.rsplit("/", 1)[1]
    Image.frombytes("RGB", (300, 1500), os.urandom(300 * 1500 * 3)).save(ident.product_images_dir(hid) / name, "JPEG")
    img = Image.open(io.BytesIO(client.get(f"{path}?w=160").content))
    assert img.size == (64, 320)      # short side would be 160 -> long side 800: capped to 2 x 160 instead
