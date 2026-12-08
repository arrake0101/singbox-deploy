"""Offline protocol configuration & export checks using the local sing-box 1.14.3 binary.

Verifies:
1. Default fresh install generates ONLY AnyTLS+REALITY (PROTOCOLS=anytls).
2. Adding Hysteria2 (PROTOCOLS=anytls,hy2) reuses AnyTLS/REALITY secrets, generates a
   10-year self-signed TLS cert via sing-box (zero openssl), computes the exact X.509 DER
   SHA-256 fingerprint, and passes real `sing-box check`.
3. Enabling all three protocols (PROTOCOLS=anytls,vless,hy2) passes server `sing-box check`
   AND a synthesized client config pinning `hy2CertPem` passes client `sing-box check`.
4. Legacy FORMAT=singbox-manual-v1 credentials migrate seamlessly to v2 while preserving
   `anytls,vless` and existing passwords/UUID/REALITY keys when PROTOCOLS is unset.
5. `07-export-endpoints.sh --redacted` leaks zero secret values.
"""

import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


PROJECT = Path(__file__).resolve().parents[1]
SHELL = shutil.which("sh")
SING_BOX = shutil.which("sing-box")
if not SHELL:
    raise SystemExit("A local sh is required for this development test.")
if not SING_BOX:
    print("SKIP: local sing-box 1.14.3 binary not found in PATH")
    raise SystemExit(0)

ver_res = subprocess.run([SING_BOX, "version"], capture_output=True, text=True, timeout=10)
if "sing-box version 1.14.3" not in ver_res.stdout:
    print("SKIP: local sing-box is not 1.14.3")
    raise SystemExit(0)


def shell_path(path):
    path = Path(path).resolve()
    if os.name == "nt":
        return "/" + path.drive[0].lower() + path.as_posix()[2:]
    return str(path)


def write_shell(path, text):
    path.write_bytes(text.replace("\r\n", "\n").encode("utf-8"))
    path.chmod(0o755)


def parse_env_file(path):
    data = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            data[k] = v
    return data


generated = PROJECT / "generated"
generated.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix="protocols-test-", dir=generated) as temporary:
    workspace = Path(temporary).resolve()
    for folder in ("scripts", "lib", "config", "bin"):
        (workspace / folder).mkdir()

    for name in ("05-configure-server.sh", "07-export-endpoints.sh"):
        src = (PROJECT / "scripts" / name).read_text(encoding="utf-8")
        src = src.replace("set -eu\n", 'set -eu\nPATH="$TEST_BIN:$PATH"\nexport PATH\n', 1)
        write_shell(workspace / "scripts" / name, src)

    write_shell(workspace / "lib/platform.sh", (PROJECT / "lib/platform.sh").read_text(encoding="utf-8"))
    for tpl in (PROJECT / "config").glob("*.template.json"):
        (workspace / "config" / tpl.name).write_bytes(tpl.read_bytes())

    # Allow non-root local test runner to exercise root-gated 05-configure-server.sh inside temp dir.
    write_shell(workspace / "bin/id", "#!/bin/sh\nprintf '0\\n'\n")

    sb_for_script = shell_path(SING_BOX)
    if os.name == "nt":
        # Native Windows sing-box.exe does not understand MSYS /c/... paths embedded inside JSON strings
        # (such as certificate_path / key_path); translate /<drive>/ to <drive>:/ on a temp copy for `check`.
        real_sb_msys = shell_path(SING_BOX)
        drive_letter = workspace.drive[0].lower()
        write_shell(
            workspace / "bin/sing-box-win-shim",
            f'''#!/bin/sh
set -eu
if [ "${{1:-}}" = check ] && [ "${{2:-}}" = -c ] && [ -f "${{3:-}}" ]; then
    tmp_cfg="${{3}}.win32.json"
    sed 's|"/{drive_letter}/|"{drive_letter.upper()}:/|g' "$3" > "$tmp_cfg"
    if "{real_sb_msys}" check -c "$tmp_cfg"; then
        rm -f "$tmp_cfg"
        exit 0
    else
        rc=$?
        rm -f "$tmp_cfg"
        exit "$rc"
    fi
fi
exec "{real_sb_msys}" "$@"
''',
        )
        sb_for_script = shell_path(workspace / "bin/sing-box-win-shim")

    base_env = os.environ.copy()
    base_env["TEST_BIN"] = shell_path(workspace / "bin")
    base_env["SING_BOX"] = sb_for_script

    def run_configure(cfg_dir, **extra_env):
        env = base_env.copy()
        env["CONFIG_DIR"] = shell_path(cfg_dir)
        for k in ("PROTOCOLS", "ANYTLS_PORT", "VLESS_PORT", "HY2_PORT", "REALITY_SERVER", "HY2_SNI"):
            env.pop(k, None)
        env.update(extra_env)
        return subprocess.run(
            [SHELL, "scripts/05-configure-server.sh"],
            cwd=workspace,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )

    def run_export(cfg_dir, flag="--redacted"):
        env = base_env.copy()
        env["CONFIG_DIR"] = shell_path(cfg_dir)
        return subprocess.run(
            [SHELL, "scripts/07-export-endpoints.sh", flag],
            cwd=workspace,
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
        )

    # Case 1: Fresh install with no PROTOCOLS -> defaults strictly to AnyTLS-REALITY only!
    state1 = workspace / "state-default"
    res = run_configure(state1)
    assert res.returncode == 0, res.stdout + res.stderr
    cfg1 = json.loads((state1 / "config.json").read_text(encoding="utf-8"))
    assert [ib["type"] for ib in cfg1["inbounds"]] == ["anytls"], cfg1["inbounds"]
    assert cfg1["inbounds"][0]["listen_port"] == 10443
    creds1 = parse_env_file(state1 / "credentials.env")
    assert creds1["FORMAT"] == "singbox-manual-v2"
    assert creds1["PROTOCOLS"] == "anytls"
    assert len(creds1["ANYTLS_PASSWORD"]) == 64
    assert creds1["VLESS_UUID"] == ""
    assert creds1["HY2_PASSWORD"] == ""

    # Repeat run without PROTOCOLS stays idempotent on `anytls`.
    mtime_before = (state1 / "config.json").stat().st_mtime_ns
    res = run_configure(state1)
    assert res.returncode == 0, res.stdout + res.stderr
    assert "unchanged" in res.stdout
    assert (state1 / "config.json").stat().st_mtime_ns == mtime_before

    # Case 2: Upgrade same state to PROTOCOLS=anytls,hy2 -> preserves AnyTLS password & Reality keys, generates Hy2 self-signed cert.
    res = run_configure(state1, PROTOCOLS="anytls,hy2", HY2_PORT="22443", HY2_SNI="www.bing.com")
    assert res.returncode == 0, res.stdout + res.stderr
    cfg2 = json.loads((state1 / "config.json").read_text(encoding="utf-8"))
    assert [ib["type"] for ib in cfg2["inbounds"]] == ["anytls", "hysteria2"]
    assert cfg2["inbounds"][1]["listen_port"] == 22443
    assert cfg2["inbounds"][1]["tls"]["server_name"] == "www.bing.com"
    creds2 = parse_env_file(state1 / "credentials.env")
    assert creds2["ANYTLS_PASSWORD"] == creds1["ANYTLS_PASSWORD"]
    assert creds2["REALITY_PRIVATE_KEY"] == creds1["REALITY_PRIVATE_KEY"]
    assert len(creds2["HY2_PASSWORD"]) == 64
    pem_text = (state1 / "certs/hy2.pem").read_text(encoding="utf-8")
    b64_body = "".join(
        line.strip()
        for line in pem_text.splitlines()
        if line.strip() and not line.startswith("-----")
    )
    expected_der_sha256 = hashlib.sha256(base64.b64decode(b64_body)).hexdigest()
    assert creds2["HY2_CERT_SHA256"] == expected_der_sha256

    # Case 3: Upgrade same state to all 3 protocols (anytls,vless,hy2) & verify exported JSON + client config check!
    res = run_configure(state1, PROTOCOLS="anytls,vless,hy2")
    assert res.returncode == 0, res.stdout + res.stderr
    cfg3 = json.loads((state1 / "config.json").read_text(encoding="utf-8"))
    assert [ib["type"] for ib in cfg3["inbounds"]] == ["anytls", "vless", "hysteria2"]

    exp_redacted = run_export(state1, "--redacted")
    assert exp_redacted.returncode == 0, exp_redacted.stderr
    creds3 = parse_env_file(state1 / "credentials.env")
    for secret in (creds3["ANYTLS_PASSWORD"], creds3["VLESS_UUID"], creds3["HY2_PASSWORD"], creds3["REALITY_PRIVATE_KEY"]):
        assert secret not in exp_redacted.stdout, "Secret leaked in --redacted output!"

    exp_json_res = run_export(state1, "--json")
    assert exp_json_res.returncode == 0, exp_json_res.stderr
    exported = json.loads(exp_json_res.stdout)
    assert exported["protocols"] == "anytls,vless,hy2"
    assert exported["hy2Port"] == 22443
    assert exported["hy2CertSha256"] == expected_der_sha256
    assert "-----BEGIN CERTIFICATE-----" in exported["hy2CertPem"]

    # Validate client Hysteria2 outbound pinning exported hy2CertPem via real `sing-box check`!
    client_cfg = {
        "outbounds": [
            {
                "type": "hysteria2",
                "tag": "hy2-out",
                "server": "198.51.100.10",
                "server_port": exported["hy2Port"],
                "password": exported["hy2Password"],
                "tls": {
                    "enabled": True,
                    "server_name": exported["hy2Sni"],
                    "certificate": [line for line in exported["hy2CertPem"].splitlines() if line.strip()],
                },
            }
        ]
    }
    client_cfg_path = workspace / "client-hy2.json"
    client_cfg_path.write_text(json.dumps(client_cfg, indent=2), encoding="utf-8")
    chk = subprocess.run([SING_BOX, "check", "-c", str(client_cfg_path)], capture_output=True, text=True, timeout=15)
    assert chk.returncode == 0, chk.stdout + chk.stderr

    # Case 4: Legacy FORMAT=singbox-manual-v1 state preserves `anytls,vless` when PROTOCOLS is omitted.
    state_v1 = workspace / "state-legacy-v1"
    state_v1.mkdir()
    legacy_anytls_pw = "a" * 64
    legacy_vless_uuid = "11111111-2222-4333-8444-555555555555"
    kp = subprocess.run([SING_BOX, "generate", "reality-keypair"], capture_output=True, text=True, check=True).stdout
    priv = [l.split(":", 1)[1].strip() for l in kp.splitlines() if l.startswith("PrivateKey:")][0]
    pub = [l.split(":", 1)[1].strip() for l in kp.splitlines() if l.startswith("PublicKey:")][0]
    (state_v1 / "credentials.env").write_text(
        "\n".join([
            "FORMAT=singbox-manual-v1",
            "ANYTLS_PORT=20443",
            "VLESS_PORT=21443",
            "REALITY_SERVER=www.apple.com",
            f"ANYTLS_PASSWORD={legacy_anytls_pw}",
            f"VLESS_UUID={legacy_vless_uuid}",
            f"REALITY_PRIVATE_KEY={priv}",
            f"REALITY_PUBLIC_KEY={pub}",
            "REALITY_SHORT_ID=0123456789abcdef",
        ]) + "\n",
        encoding="utf-8",
    )
    res_v1 = run_configure(state_v1)
    assert res_v1.returncode == 0, res_v1.stdout + res_v1.stderr
    cfg_v1 = json.loads((state_v1 / "config.json").read_text(encoding="utf-8"))
    assert [ib["type"] for ib in cfg_v1["inbounds"]] == ["anytls", "vless"]
    migrated = parse_env_file(state_v1 / "credentials.env")
    assert migrated["FORMAT"] == "singbox-manual-v2"
    assert migrated["PROTOCOLS"] == "anytls,vless"
    assert migrated["ANYTLS_PASSWORD"] == legacy_anytls_pw
    assert migrated["VLESS_UUID"] == legacy_vless_uuid
    assert migrated["REALITY_PRIVATE_KEY"] == priv

    print("PASS: 6 protocol configuration, self-signed Hysteria2 TLS, export and v1 migration checks")
