"""Makes the Context Engine's static tokens once: the admin, the card offer agent, and one connector per source.

Writes /state/tokens.env (read by the services that call the engine) and /state/static-tokens.json (read by the
engine when it starts). Kept on the `state` volume, so a restart keeps them; `./reset.sh` starts over.
"""
import json
import os
import secrets
from pathlib import Path

STATE = Path(os.environ.get("STATE_DIR", "/state"))
DEPTS = ["cards", "marketing", "core", "lending"]
SOURCES = DEPTS + ["documents", "ownership"]

env_file, json_file = STATE / "tokens.env", STATE / "static-tokens.json"
STATE.mkdir(parents=True, exist_ok=True)
if env_file.exists() and json_file.exists():
    print("engine tokens already made")
    raise SystemExit(0)

tok = {"ADMIN_TOKEN": secrets.token_hex(24), "AGENT_TOKEN": secrets.token_hex(24)}
for s in SOURCES:
    tok[f"{s.upper()}_CONNECTOR_TOKEN"] = secrets.token_hex(24)

# One fixed identity per token. Every record is shared with the card-agents group (the sources' audience mapping);
# the agent and the admin are in it, the connectors can only deliver.
tokens = [
    {"token": tok["ADMIN_TOKEN"], "issuer": "static://local", "subject": "local-admin", "kind": "user",
     "email": "admin@example.invalid", "groups": ["card-agents"],
     "bootstrapActions": ["engine.manage", "access.manage", "source.manage", "ingest.write", "context.read",
                          "evidence.read", "trace.read"]},
    {"token": tok["AGENT_TOKEN"], "issuer": "static://local", "subject": "card-offer-agent", "kind": "user",
     "email": "card-offer-agent@example.invalid", "groups": ["card-agents"]},
]
for s in SOURCES:
    tokens.append({"token": tok[f"{s.upper()}_CONNECTOR_TOKEN"], "issuer": "static://local",
                   "subject": f"{s}-connector", "kind": "service", "expiresAt": "2099-12-31T00:00:00Z"})

json_file.write_text(json.dumps({"version": "1", "tokens": tokens}, indent=2))
env_file.write_text("".join(f"{k}={v}\n" for k, v in tok.items()))
for f in (env_file, json_file):
    os.chmod(f, 0o644)      # read by the engine (uid 65534) and the services on the same volume; local demo only
print("engine tokens made")
