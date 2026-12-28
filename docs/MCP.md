# Remote MCP server (`/mcp`)

The server can expose the diary to Claude over MCP (Streamable HTTP), with its
own OAuth 2.1 authorization server. **Off by default**: while `MCP_ENABLED` is
false none of the routes below exist.

## Enabling

```bash
MCP_ENABLED=true
MCP_PUBLIC_URL=https://diet.example.com   # the public origin, no path
```

`MCP_PUBLIC_URL` is the OAuth issuer and the base of the resource identifier
(`<url>/mcp`). It is never derived from request headers; the server refuses to
start if it is missing or not an https origin (http is accepted for localhost).
Changing it invalidates issued tokens. Also make sure `JWT_SECRET` is a real
secret: consent and CSRF signing keys are derived from it.

Restart, then check:

```bash
curl -i -X POST https://diet.example.com/mcp          # 401 + WWW-Authenticate
curl https://diet.example.com/.well-known/oauth-protected-resource/mcp
curl https://diet.example.com/.well-known/oauth-authorization-server
```

## Connecting

- **claude.ai / Desktop / mobile**: Settings → Connectors → Add custom
  connector, URL `https://diet.example.com/mcp`. Leave client id/secret empty.
  Sign in with your Diet Tracker account and allow access.
- **Claude Code, OAuth**:
  `claude mcp add --transport http diet https://diet.example.com/mcp`, then
  `/mcp` to sign in.
- **Claude Code, Personal Access Token**:
  `claude mcp add --transport http diet https://diet.example.com/mcp --header "Authorization: Bearer pat_…"`

## Tools

| Tool | Does |
|---|---|
| `search_food` | Catalog search; macros per 100 g/ml |
| `log_meal` | Items are `food_id` + `grams`, or `label` + **total** macros of the portion (stored per 100; without `grams` the line is "1 portion"). `request_id` makes retries safe |
| `get_day` | One day's meals and totals |

## Turning it off and rolling back

To turn it off, set `MCP_ENABLED=false` and redeploy. Nothing else is needed.

Going back to an image from before migration `0013` needs a database downgrade
first: [DEPLOY §9a](DEPLOY.md).

## Endpoints

| Path | Purpose |
|---|---|
| `/mcp` | Streamable HTTP, stateless, JSON responses |
| `/.well-known/oauth-protected-resource[/mcp]` | RFC 9728 |
| `/.well-known/oauth-authorization-server` | RFC 8414 |
| `/oauth/authorize`, `/oauth/consent` | Authorization code + PKCE S256, login and consent |
| `/oauth/token`, `/oauth/revoke` | Exchange, refresh, RFC 7009 |
| `/oauth/register` | RFC 7591 dynamic registration |

The reverse proxy must forward all of these (a whole-origin tunnel does), and
any bot protection or access policy in front must let Anthropic's servers through:
discovery, `/oauth/token`, `/oauth/register` and `/mcp` are called
server-to-server, so a challenge page breaks the connection. With the default
CIMD setting this server also needs outbound https to `claude.ai`; if it cannot
have that, set `MCP_CIMD_HOSTS=` and Claude registers dynamically instead.

## Security model

- **Clients** are public (PKCE, no secrets). Two ways to identify: a Client ID
  Metadata Document, fetched only from `MCP_CIMD_HOSTS` (default `claude.ai`;
  no redirects, public addresses only, no query string, size and time capped,
  cached; the last good copy is served if a refetch fails), or
  dynamic registration.
- **Redirect URIs** are limited to `MCP_REDIRECT_URIS`: Claude's callback and
  `/callback` on localhost / 127.0.0.1 (any port).
- **Tokens**: access 1 h, refresh 30 days, rotated on every use, stored as
  SHA-256. Reusing a code or a rotated refresh token revokes the whole grant.
  A consent lasts at most 90 days (`MCP_GRANT_TTL_SECONDS`).
- **Separation**: OAuth tokens do not work on `/api/v1`; login JWTs do not work
  on `/mcp`; PATs work on both.
- **Account changes**: suspension and deletion apply on the next request, and
  deleting the account deletes its grants, codes and tokens. A
  password change does not revoke OAuth grants, just as it does not revoke
  sessions or PATs. A password reset by email revokes all three (docs/EMAIL.md).
- **Ending access**: removing the connector in Claude revokes if the client
  calls `/oauth/revoke`. An operator can force it, effective immediately:

  ```sql
  UPDATE dietapp.oauth_grants SET revoked_at = now()
   WHERE user_id = (SELECT id FROM dietapp.users WHERE username = 'alice');
  ```

## Rate limits behind a proxy

Limits are in-process and, except where noted, keyed on the socket peer. Behind
a tunnel or docker proxy without `TRUST_PROXY_HEADERS` / `FORWARDED_ALLOW_IPS`
([DEPLOY §8](DEPLOY.md)), **every visitor shares one address**. Setting both, as in
[PLAY_DEPLOY §2](PLAY_DEPLOY.md), removes every effect in the last column:

| Budget | Key | Shared-IP effect |
|---|---|---|
| consent sign-in, `LOGIN_RATE_LIMIT_MAX` | IP (same bucket as `/api/v1/login`) | a stranger can lock sign-in for a window |
| `/oauth/register`, `MCP_REGISTER_RATE_MAX` | IP | registration pauses for everyone |
| `/oauth/authorize`, `consent`, `token`, `revoke`, `RATE_LIMIT_MAX` each | IP | a flood can delay token refreshes |
| `/mcp` after authentication, `RATE_LIMIT_MAX` | user | unaffected |
| `/mcp` failed token, `MCP_AUTH_FAIL_RATE_MAX` | IP | OAuth clients unaffected; a PAT not yet used since the restart can be blocked for a window |
| `/mcp` without a token, `RATE_LIMIT_MAX` | IP | a flood can delay new connections |

Registration is additionally bounded in storage: at most `MCP_MAX_CLIENTS`
rows; when full, the oldest client without a live grant is dropped, and if every
slot is in use new registrations are refused. Clients using a metadata document
(Claude) are not stored and are unaffected.
