"""Entry point for `mitmdump -s secret_gate/mitm_entry.py`. Not unit-tested (wiring only).

Absolute imports on purpose: mitmproxy loads this file as a standalone script. SIGHUP reloads
upstream-insecure.txt and every private key of the gate home without dropping connections (reload.py); the
resolver opens the enc:ref: registry per request, so references registered after start-up resolve without a
reload. `proxy.pid` tells the gate service's rpc server whom to send SIGHUP (proxy_pid.py).
"""

from secret_gate.mitm_compat import refuse_unverified

refuse_unverified()  # before anything that uses mitmproxy (mitm_compat.py)

from secret_gate.keystore import gate_home  # noqa: E402
from secret_gate.proxy_addon import SecretGateAddon  # noqa: E402
from secret_gate.proxy_pid import PidFileAddon  # noqa: E402
from secret_gate.reload import InsecureHostsReloader, initial_patterns  # noqa: E402
from secret_gate.resolver import Resolver  # noqa: E402
from secret_gate.upstream_tls import UpstreamTlsAddon  # noqa: E402

_home = gate_home()
_upstream_tls = UpstreamTlsAddon(initial_patterns(_home))
_gate = SecretGateAddon(Resolver.from_home(_home))
addons = [_upstream_tls, InsecureHostsReloader(_upstream_tls, _home, keys=_gate), _gate, PidFileAddon(_home)]
