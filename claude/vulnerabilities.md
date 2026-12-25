# Vulnerability scan

Notes on `modules/services/vulnerabilities`. Last update: 2026-12-25.

- vulnix 1.12.5 was tried on the same package lists and dropped: it ignores the CPE's vendor and target software, so it
  called a fixed brotli exploited (the CVE's range for a Go module of that name). grype wasn't tried, its database host
  is not reachable from a cloud session.
- The NVD's ranges for the kernel end at the newest branch's fix, so every older branch looks open. OSV's `Linux` records
  have the fix of each branch: `matching.kernel_affected`.
- Since 2026 the NVD matches few CVEs to products, those on CISA's list among them. Expect the log's list to have gaps.
- To try the matching on real data without a VM: run `scripts/feeds.sh` with the defaults of `feeds.nix`, then `scan.py`
  against a small HTTP server that serves that directory and answers `/select/logsql/query` with lines of
  `{"_HOSTNAME", "_msg"}`. Package names come from `nix build --dry-run .#nixosConfigurations.<host>...toplevel`.
- The VM test runs without KVM in 6 minutes.
- Open: not deployed yet. Not tried on the real edge and monitoring VM: the way through the tunnel (`feeds.allow`), and
  the phone's tap on the message.
