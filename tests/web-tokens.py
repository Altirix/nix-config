# Throwaway OAuth for tests/web.nix: a signing key, its JWK set (jwks.json), and access tokens shaped like Kanidm's
# (sub a UUID, aud the client, the scopes in one string), each in a file named after it. Run at build time. `user`
# and `user2` hold Switchboard's scope `sb`, `nosb` does not.
import base64
import json
import os
import sys

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

out, issuer = sys.argv[1], sys.argv[2]
os.makedirs(out)


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


key = ec.generate_private_key(ec.SECP256R1())
public = key.public_key().public_numbers()
with open(f"{out}/jwks.json", "w") as f:
    json.dump({"keys": [{"kty": "EC", "crv": "P-256", "kid": "test", "alg": "ES256", "use": "sig",
                         "x": b64(public.x.to_bytes(32, "big")), "y": b64(public.y.to_bytes(32, "big"))}]}, f)


def token(scope, aud="mcp", exp=4102444800, sub="00000000-0000-4000-8000-000000000001"):
    header = b64(json.dumps({"alg": "ES256", "kid": "test", "typ": "JWT"}).encode())
    claims = b64(json.dumps({"iss": issuer, "aud": aud, "sub": sub,
                             "scope": scope, "iat": 1700000000, "exp": exp}).encode())
    r, s = decode_dss_signature(key.sign(f"{header}.{claims}".encode(), ec.ECDSA(hashes.SHA256())))
    return f"{header}.{claims}." + b64(r.to_bytes(32, "big") + s.to_bytes(32, "big"))


tokens = {
    "user": token("openid sb"),
    "user2": token("openid sb", sub="00000000-0000-4000-8000-000000000002"),
    "nosb": token("openid"),
    # Another client's token, and one that ran out.
    "other": token("openid sb", aud="other"),
    "expired": token("openid sb", exp=1700000600),
}
for name, value in tokens.items():
    with open(f"{out}/{name}", "w") as f:
        f.write(value)
