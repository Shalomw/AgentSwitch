"""mitmdump script of `secret-gate model-proxy` (model_gate.py): the table comes on stdin."""

from secret_gate.mitm_compat import refuse_unverified

refuse_unverified()  # before anything that uses mitmproxy (mitm_compat.py)

from secret_gate.model_gate import ModelGate  # noqa: E402

addons = [ModelGate()]
