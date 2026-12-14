"""The parts of mitmproxy the gate takes that are not its API (mitm_compat.py): only from a version they were checked
with; another is refused before the proxy starts (review #1069)."""

from __future__ import annotations

import argparse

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
    monkeypatch.setattr(cli, "_find_mitmdump", lambda: started.append("found") or None)
    monkeypatch.setattr(cli, "_mitmdump_in_process", lambda: started.append("in process") or None)
    assert cli._cmd_model_proxy(argparse.Namespace(port=0, confdir=None)) == 1
    assert started == []
    assert "13.0.0" in capsys.readouterr().err
