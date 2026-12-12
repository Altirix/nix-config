# Throwaway sops secrets for tests/web.nix: a fresh age key and $plain (the secrets as JSON) encrypted to it, the way
# a host's secrets.yaml is. The key sits in the store next to them, fine for a test VM and nowhere else.
mkdir -p "$out"
age-keygen -o "$out/key.txt" 2> /dev/null
recipient=$(age-keygen -y "$out/key.txt")
printf '%s' "$plain" > secrets.yaml
sops --encrypt --age "$recipient" secrets.yaml > "$out/secrets.yaml"
