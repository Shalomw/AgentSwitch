"""The parts of mitmproxy the gate takes that are not its API (mitm_compat.py): only from a version they were checked
with; another, or one whose version cannot be told, is refused before the proxy starts and in the process that loads
the gate (review #1069, #1210)."""

from __future__ import annotations

import argparse
import ast
import os
import socket
import subprocess
import sys
from pathlib import Path

import pytest

from secret_gate import cli, mitm_compat


@pytest.mark.parametrize("version,ok", [
    ("12.2.0", True), ("12.2.3", True), ("12.2.10.dev0", True),
    ("12.1.9", False), ("12.3.0", False), ("13.0.0", False), ("11.0.2", False), ("dev", False),
])
def test_only_the_versions_it_was_checked_with(version: str, ok: bool) -> None:
    assert mitm_compat.verified(version) is ok
    assert (mitm_compat.unverified_reason(version) is None) is ok


def test_the_mitmproxy_installed_here_is_one_and_has_what_is_taken_from_it() -> None:
    pytest.importorskip("mitmproxy")
    assert mitm_compat.unverified_reason() is None, mitm_compat.installed_version()
    stream, upstream = mitm_compat.tunnel_layers()
    assert isinstance(stream, type) and callable(getattr(upstream, "make", None))
    from mitmproxy.net import tls as net_tls
    assert mitm_compat.default_ciphers(net_tls.Version.TLS1_2)


def test_a_proxy_on_another_mitmproxy_is_not_started(monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    monkeypatch.setattr(mitm_compat, "installed_version", lambda: "13.0.0")
    started: list[object] = []
    monkeypatch.setattr(cli, "_mitmdump_in_process", lambda: started.append("in process") or None)
    monkeypatch.setattr(cli.os, "execv", lambda *a: started.append(a))
    assert cli._cmd_model_proxy(argparse.Namespace(port=0, confdir=None)) == 1
    assert started == []
    assert "13.0.0" in capsys.readouterr().err


@pytest.mark.parametrize("error", [ImportError("No module named 'mitmproxy'"), AttributeError("no VERSION")])
def test_a_mitmproxy_whose_version_cannot_be_told_is_refused(monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str], error: Exception) -> None:
    def cannot() -> str:
        raise error
    monkeypatch.setattr(mitm_compat, "installed_version", cannot)
    reason = mitm_compat.unverified_reason()
    assert reason is not None and "cannot tell" in reason and sys.executable in reason
    with pytest.raises(SystemExit):
        mitm_compat.refuse_unverified()
    started: list[object] = []
    monkeypatch.setattr(cli.os, "execv", lambda *a: started.append(a))
    assert cli._cmd_model_proxy(argparse.Namespace(port=0, confdir=None)) == 1
    assert started == [] and "cannot tell" in capsys.readouterr().err


@pytest.mark.skipif(sys.platform == "win32", reason="POSIX exec's; Windows runs mitmdump in this process")
def test_mitmdump_runs_on_this_interpreter_not_one_found_on_path(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """Another environment's mitmdump first on PATH, none beside this interpreter's name: what is exec'd is still this
    interpreter, the one whose mitmproxy was checked."""
    other = tmp_path / "other-env" / "bin"
    other.mkdir(parents=True)
    (other / "mitmdump").write_text("#!/bin/sh\nexit 0\n")
    (other / "mitmdump").chmod(0o755)
    monkeypatch.setenv("PATH", f"{other}{os.pathsep}{os.environ.get('PATH', '')}")
    monkeypatch.setattr(mitm_compat, "installed_version", lambda: "12.2.3")
    monkeypatch.setattr(cli, "_mitmdump_in_process", lambda: (lambda argv: 0))
    execs: list[tuple[str, list[str]]] = []
    monkeypatch.setattr(cli.os, "execv", lambda path, argv: execs.append((path, argv)))
    for command, entry in ((cli._cmd_model_proxy, "model_entry.py"), (cli._cmd_proxy, "mitm_entry.py")):
        monkeypatch.setattr(cli, "load_private_key", lambda home: None)
        assert command(argparse.Namespace(port=8123, confdir=str(tmp_path / "conf"))) == 0
        path, argv = execs.pop()
        assert path == sys.executable and argv[:4] == [sys.executable, "-P", "-c", cli.MITMDUMP_BOOT]
        assert str(other) not in " ".join(argv)
        assert argv[4:] == cli.mitmdump_argv("mitmdump", Path(cli.__file__).with_name(entry), 8123, confdir=str(tmp_path / "conf"))[1:]


def test_the_boot_line_is_this_interpreters_mitmdump() -> None:
    pytest.importorskip("mitmproxy")
    out = subprocess.run([sys.executable, "-P", "-c", cli.MITMDUMP_BOOT, "--version"], capture_output=True, text=True,
                         timeout=60, env={"HOME": "/nonexistent", "PATH": "/usr/bin:/bin"}, check=True).stdout
    assert f"Mitmproxy: {mitm_compat.installed_version()}" in out


@pytest.mark.parametrize("entry", ["mitm_entry.py", "model_entry.py"])
def test_the_mitmdump_scripts_refuse_first(entry: str) -> None:
    """In the process that loads the gate, before any module that uses mitmproxy."""
    body = ast.parse(Path(cli.__file__).with_name(entry).read_text(encoding="utf-8")).body
    body = [s for s in body if not (isinstance(s, ast.Expr) and isinstance(s.value, ast.Constant))]  # docstring
    first, second = body[0], body[1]
    assert isinstance(first, ast.ImportFrom) and first.module == "secret_gate.mitm_compat"
    assert [a.name for a in first.names] == ["refuse_unverified"]
    assert isinstance(second, ast.Expr) and isinstance(second.value, ast.Call)
    assert getattr(second.value.func, "id", None) == "refuse_unverified"


@pytest.mark.skipif(sys.platform == "win32", reason="POSIX")
def test_mitmdump_stops_when_its_script_refuses(tmp_path: Path) -> None:
    """mitmproxy's script loader catches Exception, not SystemExit: a refusing script ends mitmdump, which then does
    not listen. This checkout's mitm_compat by its file, told it runs on 13.0.0."""
    pytest.importorskip("mitmproxy")
    script = tmp_path / "entry.py"
    script.write_text("import importlib.util, sys\n"
                      f"spec = importlib.util.spec_from_file_location('mitm_compat_under_test', {mitm_compat.__file__!r})\n"
                      "mc = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(mc)\n"
                      "mc.installed_version = lambda: '13.0.0'\nmc.refuse_unverified()\naddons = []\n")
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    run = subprocess.run([sys.executable, "-P", "-c", cli.MITMDUMP_BOOT, "-q", "-s", str(script), "-p", str(port),
                          "--listen-host", "127.0.0.1", "--set", f"confdir={tmp_path / 'conf'}"],
                         capture_output=True, text=True, timeout=60,
                         env={"HOME": str(tmp_path), "PATH": "/usr/bin:/bin", "PYTHONDONTWRITEBYTECODE": "1"})
    assert run.returncode == 1
    assert "13.0.0" in run.stderr
