"""What the gate takes from mitmproxy beyond its addon hooks, in one place, for the versions it was checked with
(review #1069).

Two things are not mitmproxy's public API:

* `model_gate.ModelGate.next_layer` puts mitmproxy's own upstream-proxy layer into a tunnel (`HttpUpstreamProxy`, from
  a private module, made the way mitmproxy's upstream mode makes it);
* `upstream_tls.UpstreamTlsAddon` builds a server TLS context as mitmproxy's TlsConfig does (`_default_ciphers`).

Both are taken from here only, and only from a mitmproxy in VERIFIED: the range the offline contract tests ran
against (`tests/test_model_gate_upstream.py`, `tests/test_upstream_tls.py`, mitmdump run for real), which is what the
runtimes install, hash-pinned (packages/mac-app/scripts/python-constraints.txt, packages/linux/scripts/
python-requirements-*.txt). Another version is refused before the proxy starts (`cli.py`), saying so, rather than run on
a layout nobody checked. To move to a newer mitmproxy: change the pin and the constraints, run those tests, then widen
VERIFIED here and in pyproject.toml."""

from __future__ import annotations

import re
from typing import Any

#: Checked with: at least the first, below the second (major, minor).
VERIFIED: tuple[tuple[int, int], tuple[int, int]] = ((12, 2), (12, 3))


def installed_version() -> str:
    from mitmproxy.version import VERSION
    return VERSION


def verified(version: str) -> bool:
    m = re.match(r"(\d+)\.(\d+)", version)
    if not m:
        return False
    at = (int(m.group(1)), int(m.group(2)))
    return VERIFIED[0] <= at < VERIFIED[1]


def unverified_reason(version: str | None = None) -> str | None:
    """Why the proxy must not start on this mitmproxy, or None when it may."""
    try:
        version = version if version is not None else installed_version()
    except ImportError:
        return None  # not installed: said where mitmdump is looked for
    if verified(version):
        return None
    low, high = VERIFIED
    return (f"secret-gate is checked with mitmproxy {low[0]}.{low[1]}.x (below {high[0]}.{high[1]}); this is {version}. "
            "Install the version in packages/mac-app/scripts/python-constraints.txt, or run "
            "tests/test_model_gate_upstream.py and tests/test_upstream_tls.py on this one and widen "
            "secret_gate/mitm_compat.py VERIFIED.")


def default_ciphers(min_version: Any) -> Any:
    """The cipher list mitmproxy's TlsConfig gives a server connection of `min_version`."""
    from mitmproxy.addons.tlsconfig import _default_ciphers
    return _default_ciphers(min_version)


def tunnel_layers() -> tuple[type, type]:
    """(the stream that takes a CONNECT, the upstream-proxy layer), to tell where a tunnel is."""
    from mitmproxy.proxy.layers.http import HttpStream
    from mitmproxy.proxy.layers.http._upstream_proxy import HttpUpstreamProxy
    return HttpStream, HttpUpstreamProxy


def upstream_proxy_layer(context: Any) -> Any:
    """mitmproxy's upstream-proxy layer for `context`, as its upstream mode makes one for a tunnel."""
    _, upstream = tunnel_layers()
    return upstream.make(context, True)[0]
