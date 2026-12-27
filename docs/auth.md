# Authentication

Quark uses local username/password auth. No cloud, no OAuth required — your credentials live on your device.

The client derives a 32-byte **auth key** from the password and a 32-byte **recovery key** from the phrase, and
sends those in their place (#2430). An account made before auth keys, a **legacy** account, hands the Quark its raw
password once, beside its new auth key, at its next sign-in, and its raw phrase once, beside both new keys, if it
recovers before it has a recovery key; each moves the account to keys and clears the raw secret's hash. Every other
body carrying a raw `password`, `newPassword` or `recoveryPhrase` is what only an app from before auth keys sends,
and gets **426** with an `error` telling the user to update the app. A script derives the key first, with
[`quark auth-key`](#deriving-the-keys) (#2713).

The examples below use `http://localhost:8080`, which is what `make watch/backend` (or `make serve/backend`)
serves. If you're running the secure mode instead, the base URL is `https://localhost` and `curl` needs `-k`,
because the certificate is self-signed. The app does not skip the check the way `-k` does: it pins the
certificate a saved Quark presents on first use and refuses a different one (#2721).

## Deriving the keys

From a shell, `quark auth-key` does all of it: it asks the Quark for the account's salt, derives the key on your
machine, and prints it. The password never leaves the machine.

```bash
quark auth-key --host http://localhost:8080 -u you
```

It asks for the password without echoing it, or reads it from stdin when stdin is not a terminal
(`quark auth-key ... < password.txt`). The password is never a flag, where it would land in shell history and `ps`.
Only the key goes to stdout, so a script can capture it:

```bash
Q=http://localhost:8080
KEY="$(quark auth-key --host "$Q" -u you)"
curl -X POST "$Q/api/v1/auth/login" -H "Content-Type: application/json" -d "{\"username\": \"you\", \"authKey\": \"$KEY\"}"
curl -u "you:$KEY" "$Q/api/v1/auth/sessions"
```

`--recovery` reads the recovery phrase instead and prints its recovery key. `-k` skips the certificate check, as
`curl -k` does, for a Quark serving its self-signed certificate. The `<auth key>` and `<recovery key>` in the examples
below are what these print.

By hand, ask for the account's salt first; this needs no session:

```bash
curl 'http://localhost:8080/api/v1/auth/salt?username=you'
```

```json
{ "salt": "3q2+7wAAAAAAAAAAAAAAAA==", "legacy": false, "legacyRecovery": false }
```

`salt` is the standard base64 of 16 bytes. A username with no account gets a salt too, the same one every time, so
the answer does not say whether the account exists. Then:

```text
master  = Argon2id13(secret, salt, t=3, m=64 MiB, p=1), 32 bytes
authKey = HKDF-SHA256(ikm = master, salt = none, info = "auth"), 32 bytes             (secret = password)
recoveryKey = HKDF-SHA256(ikm = master, salt = none, info = "recovery-auth"), 32 bytes (secret = phrase, lowercased and trimmed)
```

The same `master` also yields the keys that wrap the account identity and the vault key on the client (`chat-wrap` and
`vault-wrap` for the password, `recovery-wrap` and `recovery-vault-wrap` for the phrase). They are never sent; see
[Chat security](chat-security.md#split-keys-2430), and [Encryption keys](architecture/keys.md) for everything they
open.

Each key is sent as the standard base64 of its 32 bytes; anything else is a 400. `ChatCrypto` in the app is the
reference implementation, and `authutil.DeriveKey`, which `quark auth-key` runs, is pinned to the same test vectors.

The Quark stores each key as `sha256:` and the hex SHA-256 of that base64 string, and compares in constant time
(#2765). Argon2id is the slow, memory-hard step in front of every password guess, so a second slow hash on the Quark
bought nothing and cost a core-second per HTTP Basic request. Only a value shaped like a key takes the fast hash. The
password and phrase hashes of a legacy account stay bcrypt until the account moves to keys. An auth key stored with
bcrypt before this change is verified with bcrypt once more, and that first correct key rewrites its row to SHA-256;
a build from before the change cannot verify a rewritten row.

`legacy` is `true` only when a legacy password hash is still stored with no auth key: the app upgrades it at the
next sign-in (see [Logging in](#logging-in)). `legacyRecovery` on `GET /auth/salt` is `true` only when a legacy
recovery phrase hash is still stored with no recovery key. Modern accounts with no recovery key yet (such as
admin-created accounts before first sign-in) read `false` for both here so unauthenticated salt queries cannot
fingerprint them (#2784), and receive `legacyRecovery: true` from `POST /auth/login` after authenticating
(see [Recovery keys](#recovery-keys)). An unknown username reads `false` for both.

## First boot

When you start Quark for the first time, there are no users. Everything is wide open until you run setup — so do that first.

```bash
curl -X POST http://localhost:8080/api/v1/auth/setup \
  -H "Content-Type: application/json" \
  -d '{"username": "you", "authKey": "<auth key>", "recoveryKey": "<recovery key>"}'
```

The app does this for you: it generates the recovery phrase, shows it to you once, and sends only the two keys. You
get back a session token. Write the phrase down somewhere safe: it's the only way to reset your password if you
forget it.

## Logging in

```bash
curl -X POST http://localhost:8080/api/v1/auth/login \
  -H "Content-Type: application/json" \
  -d '{"username": "you", "authKey": "<auth key>"}'
```

Returns a session token and `legacyRecovery`. Sessions last 30 days. A wrong key, or an account that has no auth key,
answers 401.

A legacy account signs in once with both credentials:

```bash
curl -X POST http://localhost:8080/api/v1/auth/login \
  -H "Content-Type: application/json" \
  -d '{"username": "you", "password": "<password>", "authKey": "<auth key>"}'
```

The password is checked against the stored hash, and on success the auth key, the salt `/auth/salt` returned and a
cleared password hash land in one write, so the password never signs in again and the next sign-in sends only the
key. If that write fails the sign-in is refused with 500 and the account stays as it was. An account that already has
an auth key is checked by the key, and a password beside it is ignored. The password with no `authKey` is a 426.

`/auth/request-account` takes the same `authKey` and `recoveryKey` as setup, and `POST /admin/users` takes `authKey`
for the account it adds. Wherever an action asks for the password again, or a request uses HTTP Basic, the client
sends the auth key as the password; a raw password there is a 426 too. HTTP Basic sits behind the same lockout as
`/auth/login`: wrong keys count toward it, and a locked-out request gets 429 with `Retry-After`, whatever key it sends.

## Using the token

Pass it as a Bearer token:

```bash
curl http://localhost:8080/api/v1/some-endpoint \
  -H "Authorization: Bearer <your-token>"
```

### In the browser: the session cookie

Every response that carries a new session token (`/auth/login`, `/auth/setup`, `/auth/recover`) also sets it as a
cookie, and the Quark accepts that cookie wherever it accepts the bearer token (#2156):

```text
Set-Cookie: session=<token>; Path=/; Max-Age=7776000; HttpOnly; SameSite=Strict   (+ Secure over TLS)
```

- **`HttpOnly`** keeps the token away from scripts, so an XSS on the Quark's origin cannot read it.
- **`Secure`** is set when the request arrived over TLS, or through a trusted proxy that says it did. A Quark on
  plain HTTP has to leave it off, or the browser would never send the cookie back.
- **`SameSite=Strict`** keeps the cookie off requests another site starts.
- **`Max-Age`** is 90 days, the longest a renewed session can live. The Quark still decides when a session ends.
- No `Domain`, so the cookie belongs to the one host that set it.

The web app served by the Quark relies on the cookie alone. It keeps no token: what it stores for that Quark is a
marker that says "signed in", it sends no `Authorization` header, and it puts no `?token=` in a media or WebSocket
URL, because the browser attaches the cookie to those itself. Native apps and the browser extension are unchanged:
they keep the token from the response body (in the platform's secure storage) and send it as a bearer.

**CSRF.** A cookie rides along on any request the browser makes to the Quark, so a request the cookie authenticates
is refused with 403 when it is a cross-origin write: a method other than `GET`, `HEAD` or `OPTIONS`, or a WebSocket
upgrade, sent from a page on another origin. `SameSite=Strict` alone stops other sites, but another port on the same
host is the same site, and this check stops that too. The Quark trusts the browser's `Sec-Fetch-Site` when it is
sent, and otherwise requires `Origin` to name the host the request was addressed to. A request with neither header
is not from a browser and passes, as does any request that carries its own bearer or `?token=`: a page that holds
the token is not borrowing the cookie.

**Developing the web app.** `make serve/frontend` serves the app from its own port, a different origin from the
backend on `:8080`. CORS allows any origin but never credentials, so the cookie does not travel there, and a debug
web build keeps doing what it did before: it holds the token, saves it in `localStorage`, and sends it as a bearer.
The same goes for a second Quark added by address in the web app. Only the Quark that serves the page gets the
cookie session.

## Logging out

```bash
curl -X POST http://localhost:8080/api/v1/auth/logout \
  -H "Authorization: Bearer <your-token>"
```

This kills the session server-side, whether it arrived as the bearer token, the cookie, or both, and clears the
cookie.

## Forgot your password?

Use your recovery phrase. The app derives its recovery key and the new password's auth key with the account's salt:

```bash
curl -X POST http://localhost:8080/api/v1/auth/recover \
  -H "Content-Type: application/json" \
  -d '{"username": "you", "recoveryKey": "<recovery key>", "newAuthKey": "<new auth key>"}'
```

This replaces the auth key, clears any password hash, invalidates all existing sessions, and gives you a fresh token.
Your recovery phrase stays the same. `/auth/recover/keys` takes the same `recoveryKey` and returns the chat keys to
re-wrap first, and `/auth/recover/vault-key` the wrapped vault key; `/auth/recover` takes them back re-wrapped as
`chatKeys` and `vaultKey`. A wrong key, an unknown username and an account with no recovery key all get the same 400.

An account with `legacyRecovery: true` and a phrase the Quark once made recovers with that phrase once:

```bash
curl -X POST http://localhost:8080/api/v1/auth/recover \
  -H "Content-Type: application/json" \
  -d '{"username": "you", "recoveryPhrase": "<phrase>", "newAuthKey": "<new auth key>", "newRecoveryKey": "<new phrase'"'"'s key>"}'
```

The phrase is checked against the stored hash, and the reset stores both new keys and clears the phrase and password
hashes, so the app shows the new phrase it generated. `/auth/recover/keys` takes the raw `recoveryPhrase` the same way,
for an account that has no recovery key. An account that has one refuses every raw phrase as a wrong phrase. A
`recoveryPhrase` without both new keys, or a `newPassword`, is a 426.

### Recovery keys

- **New accounts.** `/auth/setup` and `/auth/request-account` take `recoveryKey` beside `authKey`. The Quark never
  makes a phrase. An account made without one, and every account an admin adds, has no recovery credential until a
  sign-in gives it one.
- **Giving an account a key.** `PUT /api/v1/auth/recovery-key` with a session, body
  `{password, recoveryKey, chatKeys?, vaultKey?}`, stores the key and answers 204. `password` carries the caller's
  auth key, so a stolen session cannot replace the recovery credential; a wrong or missing one is a 403 and nothing
  is written. `chatKeys` and `vaultKey` are the account identity and the vault key re-wrapped under the new phrase,
  stored in the same transaction, as `/auth/recover` takes them. The login response carries `legacyRecovery: true`
  for an account with no recovery key, which tells the app to do this.
- **Phrase length.** The Quark never sees the phrase, so every body that carries a new recovery key (`/auth/setup`,
  `/auth/request-account`, `PUT /auth/recovery-key`, and `/auth/recover` beside `newRecoveryKey`) also takes
  `recoveryPhraseWords`, how many words that phrase had, from 0 to 64; anything else is a 400 (#3183). It is stored
  with the key, and missing is 0, unknown. `GET /auth/status` answers a signed-in caller with `shortRecoveryPhrase:
  true` when the account has a recovery key and fewer than 16 words, which covers every 6-word phrase from before
  #3141 and every key stored before #3183, and the app offers a new phrase through `PUT /auth/recovery-key`.
  `GET /admin/users` gives each account the same `shortRecoveryPhrase` flag, and the Users page shows it on the
  account's row, so an admin can see who still holds a short phrase. It never returns the key's hash.

### Changing a password

`PUT /api/v1/auth/password` with a session, body `{password, newAuthKey, chatKeys?, vaultKey?}`, answers 204.
`password` carries the auth key of the password the account has now, so a stolen session cannot change it; a wrong
or missing one is a 403, a raw password a 426, and nothing is written. `newAuthKey` is derived from the new password
and the salt `GET /auth/salt` returns, which the account keeps. `chatKeys` and `vaultKey` are the account identity and
the vault key re-wrapped under the new password, stored in the same transaction, as `/auth/recover` takes them.
Every other session of the account is signed out in that transaction and the caller's stays signed in (#3181), and
the route shares the sign-in rate limit (#3022).

## Check setup status

```bash
curl http://localhost:8080/api/v1/auth/status
```

Returns `{"setup": true}` or `{"setup": false}`. Useful for the frontend to know whether to show the onboarding flow.
A caller with a session also gets `username`, `userId`, `isAdmin` and `shortRecoveryPhrase` (see
[Recovery keys](#recovery-keys)).

## Notes

- The app asks for a password of at least 8 characters; the Quark only ever sees the key derived from it
- The API is wide open until setup is complete (so finish setup before exposing the port)
- A Quark can have many accounts; the first is an admin. See [Accounts and sharing](./guides/accounts-and-sharing.md)
