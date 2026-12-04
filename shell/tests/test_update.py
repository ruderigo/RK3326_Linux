"""The migration runner and migration 0001, without a real card.

Exercises the guarantee that matters: an adopter's identity survives a
reflash, migrations are idempotent, and the schema is recorded.

    python3 tests/test_update.py
"""
import os
import subprocess
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
OVERLAY = os.path.join(HERE, "..", "..", "overlay")
MIGRATE = os.path.join(OVERLAY, "usr", "local", "sbin", "rk-migrate")
MIG_DIR = os.path.join(OVERLAY, "usr", "lib", "rk", "migrations")
MIG1 = os.path.join(MIG_DIR, "0001-state-to-data.sh")
MIG2 = os.path.join(MIG_DIR, "0002-firefly-identity-to-data.sh")


def run(cmd, env):
    e = dict(os.environ, **env)
    return subprocess.run(cmd, env=e, capture_output=True, text=True)


def fake_card(root):
    ark, data, roms = f"{root}/home/ark", f"{root}/data/ark", f"{root}/roms"
    os.makedirs(f"{ark}/firefly")
    os.makedirs(f"{ark}/.firefly")
    os.makedirs(f"{ark}/.reticulum")
    os.makedirs(f"{roms}/ports/stump_r36max")
    open(f"{ark}/firefly/identity", "w").write("IDENTITY-123")
    open(f"{ark}/.firefly/identity", "w").write("FIREFLY-ID-9")
    open(f"{ark}/.reticulum/config", "w").write("mesh")
    open(f"{roms}/ports/stump_r36max/keep", "w").write("drop")
    return {"RK_ARK": ark, "RK_DATA": data, "RK_ROMS": roms}


def test_migration_moves_state_to_data():
    with tempfile.TemporaryDirectory() as t:
        env = fake_card(t)
        assert run(["bash", MIG1], env).returncode == 0
        # the old path is now a symlink, the file is on /data, the content is intact
        assert os.path.islink(env["RK_ARK"] + "/firefly")
        assert os.path.isfile(env["RK_DATA"] + "/firefly/identity")
        assert open(env["RK_ARK"] + "/firefly/identity").read() == "IDENTITY-123"
        assert os.path.islink(env["RK_ROMS"] + "/ports/stump_r36max")


def test_idempotent():
    with tempfile.TemporaryDirectory() as t:
        env = fake_card(t)
        run(["bash", MIG1], env)
        assert run(["bash", MIG1], env).returncode == 0          # second run: no error
        assert open(env["RK_ARK"] + "/firefly/identity").read() == "IDENTITY-123"


def test_reflash_keeps_the_adopters_copy():
    with tempfile.TemporaryDirectory() as t:
        env = fake_card(t)
        run(["bash", MIG1], env)
        # a reflash: /data is kept, /home/ark is rebuilt with the image's default
        import shutil
        shutil.rmtree(env["RK_ARK"])
        os.makedirs(env["RK_ARK"] + "/firefly")
        open(env["RK_ARK"] + "/firefly/identity", "w").write("BAKED-DEFAULT")
        assert run(["bash", MIG1], env).returncode == 0
        # the adopter's identity on /data wins; the baked default is dropped
        assert os.path.islink(env["RK_ARK"] + "/firefly")
        assert open(env["RK_ARK"] + "/firefly/identity").read() == "IDENTITY-123"


def test_firefly_identity_to_data():
    with tempfile.TemporaryDirectory() as t:
        env = fake_card(t)
        assert run(["bash", MIG2], env).returncode == 0
        assert os.path.islink(env["RK_ARK"] + "/.firefly")
        assert open(env["RK_ARK"] + "/.firefly/identity").read() == "FIREFLY-ID-9"
        assert os.path.isfile(env["RK_DATA"] + "/.firefly/identity")
        # a fresh FireFly (no ~/.firefly yet) still gets a /data-backed link
        import shutil
        shutil.rmtree(env["RK_DATA"] + "/.firefly"); os.remove(env["RK_ARK"] + "/.firefly")
        assert run(["bash", MIG2], env).returncode == 0
        assert os.path.islink(env["RK_ARK"] + "/.firefly")


def test_schema_runner_records_and_noops():
    with tempfile.TemporaryDirectory() as t:
        env = fake_card(t)
        schema = f"{t}/data/ark/.rk-schema"
        env.update(RK_MIG_DIR=MIG_DIR, RK_SCHEMA=schema)
        assert run(["bash", MIGRATE, "run"], env).returncode == 0
        assert open(schema).read().strip() == str(max(int(n[:4]) for n in os.listdir(MIG_DIR) if n[:4].isdigit()))
        # status shows nothing pending; a second run changes nothing
        out = run(["bash", MIGRATE, "status"], env).stdout
        assert "pending         : none" in out
        assert run(["bash", MIGRATE, "run"], env).returncode == 0



RK_UPDATE = os.path.join(OVERLAY, "usr", "local", "sbin", "rk-update")


def drive(script, root, env=None):
    """Source rk-update under a test root and run `script` against its functions."""
    body = f'RK_UPDATE_SOURCE=1 RK_ROOT="{root}" source "{RK_UPDATE}"\n{script}'
    e = dict(os.environ, RK_ROOT=root)
    if env:
        e.update(env)
    return subprocess.run(["bash", "-c", body], capture_output=True, text=True, env=e)


def fake_system(root):
    """A minimal installed system under root, and a source checkout to update from."""
    sysdirs = [f"{root}/usr/lib/python3/dist-packages/rkshell", f"{root}/usr/share/rk",
               f"{root}/usr/local/sbin", f"{root}/etc", f"{root}/data/ark"]
    for d in sysdirs:
        os.makedirs(d, exist_ok=True)
    open(f"{root}/usr/lib/python3/dist-packages/rkshell/__init__.py", "w").write("old-code")
    open(f"{root}/usr/share/rk/channel", "w").write("old")
    open(f"{root}/etc/os-release.rk", "w").write('RK_VERSION="0.9.0"\n')
    src = root + "/src"
    for d in (f"{src}/shell/rkshell", f"{src}/overlay/usr/share/rk", f"{src}/overlay/usr/local/sbin"):
        os.makedirs(d)
    open(f"{src}/shell/rkshell/__init__.py", "w").write("new-code")
    open(f"{src}/overlay/usr/share/rk/channel", "w").write("new")
    open(f"{src}/overlay/usr/local/sbin/rk-new", "w").write("#!/bin/sh\n")
    return src


RAIL = 'SOFT_OVERLAY="usr/local usr/share/rk"; bk=$(backup); install_soft "$SRC"; echo "I:$(installed_channel)"; restore "$bk"; echo "R:$(installed_channel)"'


def test_rail_install_and_rollback():
    with tempfile.TemporaryDirectory() as t:
        src = fake_system(t)
        r = drive(RAIL, t, env={"SRC": src})
        assert r.returncode == 0, r.stderr
        assert "I:new" in r.stdout and "R:old" in r.stdout, r.stdout
        # the swapped code was installed then restored
        assert open(f"{t}/usr/lib/python3/dist-packages/rkshell/__init__.py").read() == "old-code"


def test_version_ref_guard():
    with tempfile.TemporaryDirectory() as t:
        fake_system(t)
        out = drive('is_version_ref v1.2.0 && echo yes; is_version_ref rail-test || echo no; '
                    'is_version_ref 0.9.1 && echo yes2', t).stdout
        assert "yes" in out and "no" in out and "yes2" in out, out


def test_source_config_roundtrip():
    with tempfile.TemporaryDirectory() as t:
        fake_system(t)
        out = drive('conf_set source fork repo me/fork; echo "slug=$(repo_slug)"; '
                    'conf_set source official; echo "slug2=$(repo_slug)"', t).stdout
        assert "slug=me/fork" in out and "slug2=ruderigo/RK3326_Linux" in out, out


def test_installed_version_and_channel():
    with tempfile.TemporaryDirectory() as t:
        fake_system(t)
        out = drive('echo "v=$(installed_version) c=$(installed_channel)"', t).stdout
        assert "v=0.9.0 c=old" in out, out


def test_newest_tag_picks_highest_semver():
    with tempfile.TemporaryDirectory() as t:
        fake_system(t)
        # a fake `git` on PATH returns ls-remote output; newest_tag must pick v0.10.0
        gitdir = t + "/bin"
        os.makedirs(gitdir)
        fake_git = gitdir + "/git"
        open(fake_git, "w").write("#!/bin/sh\nprintf 'h\\trefs/tags/v0.9.0\\nh\\trefs/tags/v0.10.0\\nh\\trefs/tags/v0.9.1\\n'\n")
        os.chmod(fake_git, 0o755)
        out = drive('echo "newest=$(newest_tag)"', t, env={"PATH": gitdir + os.pathsep + os.environ["PATH"]}).stdout
        assert "newest=v0.10.0" in out, out
if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_"):
            fn()
    print("update: ok")


RK_FINGERPRINT = os.path.join(OVERLAY, "usr", "local", "sbin", "rk-fingerprint")


def _rkshell(root, body):
    """A fake installed desktop with one .py of the given body; rk-fingerprint in place."""
    rk = f"{root}/usr/lib/python3/dist-packages/rkshell"
    os.makedirs(rk, exist_ok=True)
    open(f"{rk}/desktop.py", "w").write(body)
    os.makedirs(f"{root}/usr/local/sbin", exist_ok=True)
    import shutil
    shutil.copy(RK_FINGERPRINT, f"{root}/usr/local/sbin/rk-fingerprint")
    os.makedirs(f"{root}/etc", exist_ok=True)
    return rk


def test_fingerprint_stable_and_sensitive():
    with tempfile.TemporaryDirectory() as t:
        rk = _rkshell(t, "A = 1\n")
        a = subprocess.run(["python3", RK_FINGERPRINT, rk], capture_output=True, text=True).stdout.strip()
        b = subprocess.run(["python3", RK_FINGERPRINT, rk], capture_output=True, text=True).stdout.strip()
        assert a and a == b, (a, b)
        open(f"{rk}/desktop.py", "w").write("A = 2\n")
        c = subprocess.run(["python3", RK_FINGERPRINT, rk], capture_output=True, text=True).stdout.strip()
        assert c != a, (a, c)
        # a stray .pyc does not change the fingerprint
        os.makedirs(f"{rk}/__pycache__", exist_ok=True)
        open(f"{rk}/__pycache__/desktop.cpython-x.pyc", "wb").write(b"junk")
        d = subprocess.run(["python3", RK_FINGERPRINT, rk], capture_output=True, text=True).stdout.strip()
        assert d == c, (c, d)


def test_doctor_ok_and_mismatch():
    with tempfile.TemporaryDirectory() as t:
        rk = _rkshell(t, "A = 1\n")
        fp = subprocess.run(["python3", RK_FINGERPRINT, rk], capture_output=True, text=True).stdout.strip()
        open(f"{t}/etc/os-release.rk", "w").write(f'RK_VERSION="1.4.1"\nRK_CODE_FINGERPRINT="{fp}"\n')
        out = drive("doctor", t)
        assert "integrity : ok" in out.stdout and out.returncode == 0, out.stdout
        # the code drifts from what the stamp records -> mismatch, non-zero
        open(f"{rk}/desktop.py", "w").write("A = 999\n")
        out = drive("doctor", t)
        assert "integrity : mismatch" in out.stdout and out.returncode == 1, out.stdout
        # no fingerprint recorded (older build) -> not recorded, still zero exit
        open(f"{t}/etc/os-release.rk", "w").write('RK_VERSION="1.4.1"\n')
        out = drive("doctor", t)
        assert "not recorded" in out.stdout and out.returncode == 0, out.stdout


def test_set_release_key_records_fingerprint():
    with tempfile.TemporaryDirectory() as t:
        _rkshell(t, "A = 1\n")
        open(f"{t}/etc/os-release.rk", "w").write('RK_VERSION="1.4.1"\n')
        drive('set_release_key RK_CODE_FINGERPRINT abc123', t)
        txt = open(f"{t}/etc/os-release.rk").read()
        assert 'RK_CODE_FINGERPRINT="abc123"' in txt, txt
        drive('set_release_key RK_CODE_FINGERPRINT def456', t)
        txt = open(f"{t}/etc/os-release.rk").read()
        assert 'def456' in txt and 'abc123' not in txt, txt


def test_repair_refuses_non_release_version():
    with tempfile.TemporaryDirectory() as t:
        _rkshell(t, "A = 1\n")
        open(f"{t}/etc/os-release.rk", "w").write('RK_VERSION="dev"\n')
        out = drive("need_root() { :; }; online() { return 0; }; repair", t)
        assert out.returncode != 0 and "nothing to repair" in (out.stdout + out.stderr).lower(), (out.stdout, out.stderr)
