# AgentSwitch push relay

What lets a Mac's service reach the user's iPhone while its app is suspended (`docs/push-v0.md`): the Mac seals a
Live Activity's state or a notification for the phone alone and hands it here with a handle the phone made; the relay
checks the handle and passes the payload on to Apple's push service with the developer team's key. It cannot read
what it passes on, keeps nothing per phone (only the ids of phones that gave their permission up, for 31 days), and
logs only counts.

Node 24 or later, no dependencies: `node src/main.ts`. HTTP on `HOST:PORT` with a proxy (Caddy) doing HTTPS in front,
for a domain name; or, for a server with none, HTTPS itself with a certificate of its own, whose fingerprint each Mac
keeps when the relay is saved there and tells its phones.

## Settings (environment)

| Name | |
|---|---|
| `RELAY_SECRETS` | `1:<base64>[,2:<base64>…]`: the master secret of each epoch, at least 32 bytes (`openssl rand -base64 32`). Required. |
| `RELAY_EPOCH` | The epoch new phones get; default the highest. To change the secret, add an epoch, and remove the old one 31 days later. |
| `APNS_KEY_FILE`, `APNS_KEY_ID`, `APNS_TEAM_ID` | The team's push key (`AuthKey_<id>.p8`) and its ids. Without them permissions are given and pushes refused (503). |
| `APNS_TOPIC` | The app's bundle id; default `com.agentswitch.ios`. |
| `HOST`, `PORT` | Default `127.0.0.1`, `8787`. |
| `STATE_DIR` | Where the revocations are kept; without it, in memory only. |
| `TRUST_PROXY` | `1`: the caller's address is the last in `X-Forwarded-For` (for the limits). Only behind a proxy that sets it. |
| `TLS_CERT_FILE`, `TLS_KEY_FILE` | HTTPS on `HOST:PORT` itself, with this certificate and key (PEM). Its fingerprint is logged at start. |

## The push key

Only the developer team's account holder or an admin can make it, once:

1. developer.apple.com › Certificates, Identifiers & Profiles › Keys › ＋.
2. A name; tick Apple Push Notifications service (APNs); environment Sandbox & Production.
3. Register, then Download: `AuthKey_<Key ID>.p8`. Apple gives it out once; keep it out of chats and repositories.
4. `APNS_KEY_ID` is the Key ID shown with it, `APNS_TEAM_ID` the team id (top right of the page).

The app's identifier (Identifiers › `com.agentswitch.ios`) needs Push Notifications ticked; Xcode's automatic signing
usually does it. One key serves the sandbox (builds run from Xcode) and production (TestFlight, the App Store): the
relay picks Apple's host from the environment the phone said its token is for.

## Deploying

With Docker, on a server the Macs reach directly. First, in either case:

```sh
cd packages/push-relay/deploy
cp relay.env.example relay.env && chmod 600 relay.env   # fill it in
cp ~/Downloads/AuthKey_XXXXXXXXXX.p8 AuthKey.p8 && chmod 600 AuthKey.p8
printf 'RELAY_UID=%s\nRELAY_GID=%s\n' "$(id -u)" "$(id -g)" > .env   # the relay runs as you, to read those
```

A domain name pointing at the server (ports 80 and 443; Caddy gets the certificate):

```sh
sed -i 's/push.example.com/<your domain>/' Caddyfile
docker compose up -d --build
curl https://<your domain>/v1/health   # {"ok":true,"version":"…","pushing":true}
```

Then on each Mac: Settings › General › Push › Relay, with `https://<your domain>`.

No domain name (port 8443, the relay's own certificate):

```sh
./make-cert.sh    # prints the certificate's fingerprint; keep it
docker compose -f docker-compose.direct.yml up -d --build
curl -k https://<server's address>:8443/v1/health
```

Then on each Mac: Settings › General › Push › Relay, with `https://<server's address>:8443`. The Mac shows the
fingerprint it took the first time: it should be the one `make-cert.sh` printed (the same at each Mac). A new
certificate (`make-cert.sh` after moving `tls/` away) means saving the relay again on every Mac.

Docker Hub out of reach or slow (a server in mainland China): pull the base image through a mirror, name it as the
Dockerfile does, and build without pulling — `docker pull docker.m.daocloud.io/library/node:24-alpine && docker tag
docker.m.daocloud.io/library/node:24-alpine node:24-alpine`, then `up -d --build --pull never`.

Without Docker: `deploy/agentswitch-push-relay.service` (systemd) and Caddy with `deploy/Caddyfile`
(`reverse_proxy 127.0.0.1:8787`), or `TLS_CERT_FILE`/`TLS_KEY_FILE` in place of Caddy.

## API

- `GET /v1/health` → `{ok, version, pushing}`
- `POST /v1/phones` → `{phone, secret}`: a phone's permission (10 an hour from one address).
- `POST /v1/phones/revoke` `{phone, proof}` → 204.
- `POST /v1/push` `{handle, priority, payload, collapseId?, expiration?}` → `{sent: true}`, `{sent: false, gone: true}`
  (the token is no more: forget the handle), or an error `{error}`: 400 `bad-handle` / `bad-priority` / `bad-payload` /
  `wrong-kind` / …, 410 `expired` / `revoked`, 413 `too-large`, 429 `too-many` (`Retry-After`), 502 `{sent: false, reason}`
  (Apple's), 503 `no-apns-key`.

The formats, byte for byte: `docs/push-v0.md` §2 and `packages/ios-app/Tests/Fixtures/push/vectors.json`.

`npm test` (node's own runner); `npm run typecheck` uses the daemon's TypeScript.
