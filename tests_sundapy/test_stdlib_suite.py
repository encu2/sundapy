import hashlib
import hmac
import secrets
import base64
import binascii
import struct
import json
import tomllib
import csv

def test_hashlib():
    # sha256 empty
    h_empty = hashlib.sha256(b"").hexdigest()
    assert h_empty == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    # sha256 with 0 args
    h_zero = hashlib.sha256()
    h_zero.update(b"")
    assert h_zero.hexdigest() == h_empty

    # sha256
    h256 = hashlib.sha256(b"hello world").hexdigest()
    assert h256 == "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9"
    # md5
    hmd5 = hashlib.md5(b"hello world").hexdigest()
    assert hmd5 == "5eb63bbbe01eeed093cb22bb8f5acdc3"
    # sha1
    hsha1 = hashlib.sha1(b"hello world").hexdigest()
    assert hsha1 == "2aae6c35c94fcfb415dbe95f408b9ce91ee846ed"
    # sha512
    h512 = hashlib.sha512(b"hello world").hexdigest()
    assert len(h512) == 128
    # blake2b
    hb2 = hashlib.blake2b(b"hello world").hexdigest()
    assert len(hb2) == 128

    # update & digest
    m = hashlib.sha256(b"")
    m.update(b"hello ")
    m.update(b"world")
    assert m.hexdigest() == h256
    assert len(m.digest()) == 32

    # hashlib.new (2 args)
    hn = hashlib.new("sha256", b"hello world").hexdigest()
    assert hn == h256

    # hashlib.new (1 arg)
    h_1arg = hashlib.new("sha256")
    h_1arg.update(b"hello")
    assert h_1arg.hexdigest() == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    print("test_hashlib: PASSED")

def test_hmac():
    key = b"secret_key"
    msg = b"message to authenticate"
    mac = hmac.new(key, msg, "sha256")
    hex_res = mac.hexdigest()
    assert len(hex_res) == 64
    assert hmac.compare_digest(hex_res, hex_res) == True
    assert hmac.compare_digest(hex_res, "wrong") == False

    # Long key (> 64 bytes)
    long_key = b"01234567890123456789012345678901234567890123456789012345678901234567890123456789"
    lmac = hmac.new(long_key, msg, "sha256")
    assert len(lmac.hexdigest()) == 64
    print("test_hmac: PASSED")

def test_secrets():
    tok = secrets.token_hex(16)
    assert len(tok) == 32
    raw = secrets.token_bytes(16)
    assert len(raw) == 16
    url = secrets.token_urlsafe(16)
    assert len(url) > 0
    rb = secrets.randbelow(10)
    assert rb >= 0
    assert rb < 10
    ch = secrets.choice([10, 20, 30])
    assert ch in [10, 20, 30]
    rbits = secrets.randbits(8)
    assert rbits >= 0
    assert rbits < 256
    assert secrets.compare_digest(b"match", b"match") == True
    assert secrets.compare_digest(b"match", b"other") == False
    print("test_secrets: PASSED")

def test_base64():
    data = b"Hello World!"
    b64 = base64.b64encode(data)
    assert b64 == b"SGVsbG8gV29ybGQh"
    dec = base64.b64decode(b64)
    assert dec == data

    # Empty
    assert base64.b64encode(b"") == b""
    assert base64.b64decode(b"") == b""

    # RFC 4648 test vectors
    assert base64.b64encode(b"f") == b"Zg=="
    assert base64.b64encode(b"fo") == b"Zm8="
    assert base64.b64encode(b"foo") == b"Zm9v"
    assert base64.b64decode(b"Zg==") == b"f"
    assert base64.b64decode(b"Zm8=") == b"fo"
    assert base64.b64decode(b"Zm9v") == b"foo"

    # standard_b64encode / decode
    assert base64.standard_b64encode(b"test") == b"dGVzdA=="
    assert base64.standard_b64decode(b"dGVzdA==") == b"test"

    # urlsafe
    url_b64 = base64.urlsafe_b64encode(data)
    url_dec = base64.urlsafe_b64decode(url_b64)
    assert url_dec == data

    # b16
    b16 = base64.b16encode(data)
    assert base64.b16decode(b16) == data

    # b32
    b32 = base64.b32encode(data)
    assert base64.b32decode(b32) == data
    print("test_base64: PASSED")

def test_binascii():
    data = b"hello"
    hexed = binascii.hexlify(data)
    assert hexed == b"68656c6c6f"
    assert binascii.unhexlify(hexed) == data
    assert binascii.hexlify(b"") == b""
    assert binascii.unhexlify(b"") == b""

    # b2a_base64 / a2b_base64
    b = binascii.b2a_base64(b"test")
    assert b == b"dGVzdA==\n"
    assert binascii.a2b_base64(b"dGVzdA==") == b"test"

    c0 = binascii.crc32(b"")
    assert c0 == 0
    c1 = binascii.crc32(data)
    assert c1 != 0
    print("test_binascii: PASSED")

def test_struct():
    assert struct.calcsize(">I") == 4
    assert struct.calcsize("<h") == 2
    assert struct.calcsize("!q") == 8

    packed_bytes = struct.pack(">I", 0x12345678)
    assert len(packed_bytes) == 4
    unpacked = struct.unpack(">I", packed_bytes)
    assert unpacked[0] == 0x12345678

    p_short = struct.pack("<h", 0x1234)
    assert len(p_short) == 2
    un_short = struct.unpack("<h", p_short)
    assert un_short[0] == 0x1234

    # Signed byte
    p_b = struct.pack("b", -12)
    assert struct.unpack("b", p_b)[0] == -12

    # Character
    p_c = struct.pack("c", b"Z")
    assert struct.unpack("c", p_c)[0] == b"Z"
    print("test_struct: PASSED")

def test_json():
    obj = {"name": "sundapy", "fast": True, "count": 42}
    dumped = json.dumps(obj)
    assert "sundapy" in dumped
    assert "fast" in dumped
    loaded = json.loads(dumped)
    assert loaded["name"] == "sundapy"
    assert loaded["count"] == 42

    arr_dump = json.dumps([1, 2, 3])
    arr_load = json.loads(arr_dump)
    assert len(arr_load) == 3
    assert arr_load[1] == 2

    null_load = json.loads('{"k": null}')
    assert null_load["k"] == None

    # Integer keys in dict
    int_dict = {1: "one", 2: "two"}
    int_dumped = json.dumps(int_dict)
    assert "one" in int_dumped
    assert "two" in int_dumped
    int_loaded = json.loads(int_dumped)
    assert int_loaded["1"] == "one"
    assert int_loaded["2"] == "two"
    print("test_json: PASSED")

def test_tomllib():
    toml_str = """title = "SundaPy"
count = 100
[package]
version = "1.0"
enabled = true
[owner.contact]
name = "Dev"
"""
    parsed = tomllib.loads(toml_str)
    assert parsed["title"] == "SundaPy"
    assert parsed["count"] == 100
    assert parsed["package"]["version"] == "1.0"
    assert parsed["owner"]["contact"]["name"] == "Dev"
    print("test_tomllib: PASSED")

def test_csv():
    data = """id,name,val
1,alice,100
2,bob,200
"""
    r = csv.reader(data)
    rows = []
    for row in r:
        rows.append(row)
    assert len(rows) == 3
    assert rows[0][0] == "id"
    assert rows[1][1] == "alice"
    assert rows[2][2] == "200"

    dict_rows = csv.DictReader(data)
    assert len(dict_rows) == 2
    assert dict_rows[0]["name"] == "alice"
    assert dict_rows[1]["val"] == "200"

    # CSV Writer
    w = csv.writer()
    w.writerow(["col1", "col2", "val"])
    w.writerow(["item", 42, 3.14])
    val_out = w.get_value()
    assert "col1" in val_out
    assert "item" in val_out
    assert "42" in val_out
    print("test_csv: PASSED")

def main():
    test_hashlib()
    test_hmac()
    test_secrets()
    test_base64()
    test_binascii()
    test_struct()
    test_json()
    test_tomllib()
    test_csv()
    print("ALL STANDARD LIBRARY MODULES PASSED SUCCESSFULLY!")

main()
