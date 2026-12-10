# Auth

Six credential kinds, strictly separated. No password login anywhere.

## 1. Web sessions — Google or Apple

- `GET /api/auth/login` → Google (Authorization Code + PKCE). The callback creates or updates the `users` row and creates a server-side session row.
  - A Google account is found by its Google `sub` (`users.google_sub`); email, name and avatar `picture` URL are refreshed on each sign-in.
- `GET /api/auth/apple/login` → Apple, the same session at the end (§ Sign in with Apple). It is what the App Store asks of an app that offers Google sign-in (guideline 4.8), and the web app offers it too, so an account made on the phone can sign in on the web.
  - The cookie is `HttpOnly; Secure; SameSite=Lax`. Its value is a random token stored **hashed** in `sessions`.
  - `Secure` is dropped in one case only: the dev login exists (below) and `APP_URL` is plain `http://`. The transient signed cookie follows the same rule. A desktop browser keeps a `Secure` cookie from `http://localhost`, but the iOS sign-in sheet (WebKit) drops it, and the app could not be tried against a local stack ([ios.md](./ios.md) § Signing in). No production deployment can meet the condition: the dev login does not exist there.
- **The locale rides along.** `?locale=` is parked in the transient signed cookie, and the callback returns the visitor to `WEB_URL/<locale>` — `/en` or `/zh-TW`, every locale having a prefix ([web.md](./web.md) § Search engines, *The locale in the URL*).
  - The web app's locale otherwise lives in its URL; Google is the one leg that drops it.
  - The locale is honoured only when it is one of the web app's locales, `en` or `zh-TW` (`WEB_LOCALES` in `apps/api/src/sightread/config.py`, mirroring `PAGE_LOCALES` in `apps/web/shared/seo.ts`). That is an allowlist, not a path fragment, so a crafted `?locale=` cannot become an open redirect.
  - Anything else returns the visitor to `WEB_URL` itself, whose bare root picks the language from the browser.
  - A connector flow's parked `/oauth/authorize` still wins over it.
- Logout deletes the session row.
- Sessions expire (30 d) and are revocable server-side.
- Deleting the account deletes every session of it (§ Deleting the account).
- **Local dev only:** `AUTH_DEV_MODE=true` **and** `APP_ENV=local` enables a `POST /api/auth/dev-login` that signs in as `dev@localhost` (returns `{user: {id, email}}`).
  - The route must hard-refuse to exist when `APP_ENV != local`.
  - It is CSRF-guarded like every mutation, which lets the web app probe for it without creating a session: no header → 403; absent → 404.
  - `POST /api/auth/dev-login/form` is the same sign-in for a page that cannot send a header: the button `/oauth/authorize` shows in place of Google (§ 4, *Without Google*). It exists under the same two conditions. Its form carries a one-time token kept in the transient signed cookie, as the consent form does, and it answers **303** to the parked `/oauth/authorize` request and nowhere else.
- **Owners join at sign-in** ([admin.md](./admin.md) § Groups). When the callback's ID token says `email_verified: true` and the address — trimmed, in any letter case — is one of `OWNER_EMAILS`, the account joins the operator console's built-in owner group, with its audit row.
  - The join happens in the transaction that creates the session: one commit for the user, the session and the membership.
  - A join already made changes nothing, and two sign-ins at once never fail.
  - An unverified address never joins. Any Google account may still sign in; the check is the owner join's alone.
  - The dev login does the same for `dev@localhost`, counted as verified — it exists only with `APP_ENV=local` — so `OWNER_EMAILS=dev@localhost` makes the local user an owner.
  - Taking an address out of `OWNER_EMAILS` revokes nothing.
- **The operator console takes the session and nothing else** ([admin.md](./admin.md) § Signing in).
  - Every `/api/admin` route answers **401** to a request that carries an `Authorization` header — an API key, an OAuth access token, an upload ticket — even beside a valid session cookie.
  - Every `/api/admin` route but `GET /api/admin/me` answers **403** `reauth_required` once the session is older than `ADMIN_REAUTH_HOURS` (12). `GET /api/admin/me` answers instead, with `reauth_required: true` in its body.
  - The age is measured from `sessions.created_at`, which the sign-in sets and nothing renews.
  - Signing in again creates a new session and starts the window over. The old session keeps working everywhere else until its own expiry, unless the web app signs it out first, which its *Sign in again* does.
  - Google is not asked to prompt again, so the window bounds what an old cookie can do, not what a stolen Google account can.
- `GET /api/me` carries `console`: true while the console is on and the account holds any of its permissions, with no window. That is all the account menu needs to offer it.

### Sign in with Apple

Apple's web flow ([Sign in with Apple REST API](https://developer.apple.com/documentation/signinwithapplerestapi)), run by the server as Google's is. The web app uses it. The iOS app signs in with Apple natively instead and hands the server Apple's ID token (§ 4, *Native sign-in*); the account rules below are the same for both.

- **Configured** when `APPLE_TEAM_ID`, `APPLE_CLIENT_ID` (the Services ID), `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY` (the `.p8` key's PEM, its line breaks written as `\n` where `.env` cannot hold them) are all set. Otherwise `GET /api/auth/apple/login` answers **503** and no page offers Apple.
- **The request.** `response_type=code`, `response_mode=form_post`, `scope=name email`, a `state` and a `nonce`, both kept in the transient signed cookie. No PKCE: Apple's authorize endpoint documents none. The redirect URI is `APP_URL/api/auth/apple/callback`, registered on the Services ID.
- **Apple answers with a cross-site POST**, which carries no `SameSite=Lax` cookie, so the transient cookie that holds the state cannot be read there. `POST /api/auth/apple/callback` reads no cookie and writes none: it answers a page whose form, submitted by a line of script (a *Continue* button without script), posts the same `code` and `state`, or Apple's `error`, to `POST /api/auth/apple/finish`. That request is same-site, so the cookie rides along, and the code never lands in a URL, a history entry or an access log. The name Apple posts on the first sign-in only is not carried over: an Apple account's `name` stays empty.
- **`/api/auth/apple/finish`** checks the state, redeems the code at Apple's token endpoint with a client secret (an ES256 JWT signed with the key: `iss` the team, `sub` the Services ID, `aud` `https://appleid.apple.com`, five minutes long, made for each request), and verifies the ID token against Apple's published keys: issuer, audience, expiry and the nonce.
- **Which account.** The ID token's `sub` finds the account by `users.apple_sub`. A first Apple sign-in whose address Apple marks verified, that is not a private relay address (`is_private_email`), and that matches exactly one account with no Apple `sub` yet (trimmed, any letter case) whose address its own provider verified (`users.email_verified`), joins that account. Any other first sign-in makes a new account.
  - Google's first sign-in does the same the other way: a verified Google address joins the one Apple account with no Google `sub` and the same verified address.
  - The reason for both checks: an address the provider never verified could be anyone's, and joining on it would hand its account to whoever signs in next with that address.
  - The address and `email_verified` are refreshed on each sign-in, by whichever provider signs in. An account made before this column existed counts as unverified until its next sign-in.
- **The refresh token is kept, encrypted.** Apple asks that the account's tokens be revoked when it is deleted, and revocation needs one of them ([TN3194](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)). It is stored in `users.apple_refresh_token`, AES-256-GCM under a key derived from `SECRET_KEY` (HKDF-SHA256, its own `info`), replaced on each sign-in. The app's native sign-in gets its token as another client, `APPLE_BUNDLE_ID`, and it is kept apart in `users.apple_app_refresh_token`, the same way: one token per client, so neither replaces the other and each is revoked. Revocation names the client the token was issued to, and its client secret carries that client as `sub`. Changing `SECRET_KEY` leaves the stored tokens unreadable: a deletion then deletes the account and logs that Apple was not told.
- The rest is § 1's: the session, its cookie, the locale, the owner join (an Apple address counts as verified when the ID token says so) and the parked `/oauth/authorize` request.
- An Apple sign-in error (the reader pressed *Cancel*: `user_cancelled_authorize`) returns to the web app, or to the parked request's sign-in page, with nothing changed.

## 2. Project API keys (data plane)

- Format `sr_<32 random url-safe chars>`.
- Shown exactly once at creation.
- Stored as SHA-256 hash + display prefix (`sr_...abc4`).
- Sent as `Authorization: Bearer sr_...` on `/v1/*`. Looked up by its SHA-256 hash.
- Revocation = soft delete.

## 3. The upstream key — the operator's, never a user's

Every upstream call runs on the operator's own Kano Proxy key, `KANO_PROXY_API_KEY` in the server's `.env` ([billing.md](./billing.md) § Models and the operator's upstream, [deployment.md](./deployment.md)).

- The API and the worker read it from configuration and present it as `Authorization: Bearer`. A call to the Anthropic-format route (the `chat` and `check` agents) carries it as `x-api-key` as well.
- It is never stored in the database, never returned by a route, never logged.
- Users hold no upstream credential of their own.
- `auth/crypto.py` holds only two things:
  - the token hashing every stored credential uses (sessions, API keys, OAuth grant tokens, upload and document tickets);
  - the minting of the prefixed `sr_` / `srt_` / `srd_` tokens.

## 4. OAuth 2.1 authorization server — for Claude Connectors

Claude custom connectors assume OAuth 2.1 on remote MCP servers and attempt Dynamic Client Registration. Tokens in query strings are prohibited. So this app is also a minimal OAuth AS (Authlib):

- Discovery: `/.well-known/oauth-authorization-server` (RFC 8414) and `/.well-known/oauth-protected-resource` (RFC 9728, pointing at `/mcp`). The latter is also served under its path-suffixed form `/.well-known/oauth-protected-resource/mcp`, where a client that starts from `<origin>/mcp` looks first.
- `POST /oauth/register` — open DCR (RFC 7591). Redirect URIs are restricted to `https://`, plus `http://localhost` and `http://127.0.0.1` when `APP_ENV=local`, plus the iOS app's own redirect URI (below, *The iOS app*).
- `GET /oauth/authorize` — requires a web session (redirects to Google login and back if absent), renders the consent page, and issues a short-lived code bound to PKCE S256.
  - The consent page is server-rendered by FastAPI, not Nuxt.
  - It is one card carrying its own styles, mark and icon links inline. It may open in a stripped-down connector webview, so it makes no external request and cannot half-load while asking for account access.
  - Its palette is a narrowed copy of the web app's tokens ([web.md](./web.md)) — duplicated deliberately, since FastAPI cannot import the Nuxt stylesheet and consent must not depend on the web app being up.
  - English only; it is the one user-facing surface outside the i18n catalog.
- `POST /oauth/token` — code + PKCE → access token (opaque random, stored hashed, 1 h) + refresh token (30 d, rotating).
  - Access tokens authenticate `/mcp` and `/v1/*` like an API key, resolved to the same user.
  - Every live grant holds the three connector scopes (below), so a token reaches what an API key reaches, and no `/v1` or `/mcp` request is checked against a scope.
  - The iOS app's grant holds a fourth, `chat`, which is checked (below, *The iOS app*).

- `POST /oauth/revoke` — RFC 7009, for a client's sign-out. The form holds `token`, an access or a refresh token, and `client_id`.
  - A live token of that client's ends every live access and refresh token the client holds for that user.
  - Anything else — an unknown, expired or revoked token, another client's — changes nothing.
  - Always **200** `{}`, as the RFC asks, so the answer says nothing about a token.
  - Discovery names it as `revocation_endpoint`.

Result: adding the connector in Claude is "paste URL → Google login → consent" — no manual key copying.

Implementation notes:

- **Public clients only.** DCR issues no client secret, and `token_endpoint_auth_method` is `none`.
  - PKCE S256 is the only client authentication. That is what Claude does anyway, and it leaves no shared secret to leak.
  - Authlib supplies the PKCE primitives. Its Flask/Django authorization-server framework is sync, so the endpoints themselves are plain FastAPI routes over `oauth_grants`.
- **Three scopes, `parse`, `library` and `organize`.**
  - `parse` is the `parse` tool and the job routes.
  - `library` is reading the Files library and saving a document's text and notes — the library tools of the connector ([mcp.md](./mcp.md)) and `/v1/library*` ([api.md](./api.md) § The library on the data plane).
  - Filing is part of `library` ([mcp.md](./mcp.md) § Filing into Files): it adds documents and folders to the reader's own library and removes or overwrites nothing.
  - `organize` is putting the Files library in order: making folders, moving, renaming and copying items, moving them to the Trash and putting them back — the connector's organizing tools and `POST /v1/library/<tool>` ([mcp.md](./mcp.md) § The organizing tools). It is a scope of its own because it moves the reader's items and sends them to the Trash, which `library` promised it would not. Nothing it does deletes for good.
  - A grant is made for all three, whatever the client asks: `scopes_supported` lists them, and the token answer names what was granted. The reason is that the consent page says all three: *It will be able to submit documents and file them into your Files folders, read your Files library, save the text and notes of its documents, and organize your Files: make folders, move, rename and copy items, move them to the Trash and put them back. It cannot delete anything for good, or reach your settings, API keys or billing.*
  - A refresh keeps the scope of the grant it rotates, so every live grant holds all three scopes. A scope is never widened without the consent page, with one exception: the iOS app's native sign-in (below, *Native sign-in*).
  - So a grant approved before `organize` existed is revoked, with its codes, access and refresh tokens, by a data-only migration ([database.md](./database.md) § Migrations): its connector is answered 401 and goes through the consent page again, once. The grants approved before `library` existed went the same way.
  - An API key carries all three, as the account's own.
- **The iOS app** signs in through this server, as a public PKCE client of its own ([ios.md](./ios.md) § Signing in).
  - `OAUTH_APP_REDIRECT_URI` is the app's redirect URI: a private-use URI scheme of the app's (RFC 8252 § 7.1), such as `emapaper://oauth/callback`. Empty (the default) = no app sign-in, and nothing below applies.
  - The API refuses to start on a value whose scheme is `http` or `https`, or that carries a query or a fragment: this URI alone decides which grants hold `chat`, and a callback a connector could register must never be it.
  - **Emptying or changing it turns the app off.** `GET /oauth/authorize` checks the redirect URI against the value in effect as well as the client's registered list, so the old URI is handed no code. While it is empty a `chat` token opens no control-plane route. On `/v1` such a token still answers as a connector's does, until it expires or is revoked.
  - The registration answer's `scope` names the four scopes for a client that registered that URI.
  - `POST /oauth/register` accepts that one URI beside the `https://` ones, compared as a whole string. Any other scheme is refused as before.
  - An authorization request whose `redirect_uri` is that URI is the app's. Its consent page says what the app reaches, and its grant holds four scopes: the connector's three and `chat`.
  - `chat` is the reader's own account as the app shows it, the iOS app's: every control-plane route the web app uses — the library with *Delete Immediately* and *Empty Trash*, the conversations, the agent settings, skills, subagents and memories, the preferences, the API keys to list and revoke, the sandbox and the billing facts — but for the operator console, the web session's own `/api/auth/*` routes, the billing routes that start or manage a purchase or redeem a code, and creating an API key, since a leaked token, which lives about an hour, must not mint a credential that lives until revoked ([api.md](./api.md) § The app's bearer).
  - `chat` is checked: the control plane takes an access token only when its grant holds it. A connector's token and an API key are answered **401** there.
  - A connector cannot ask for `chat`: the scope follows the redirect URI, never the request's `scope`.
  - The app's consent page says: *It will be able to do what you do in Ema Paper, except buying: upload, edit, organize and delete your Files, talk to the agent about them, change your settings, skills and memories, and see and revoke your API keys. It can delete your account when you ask it to. It cannot create an API key, buy a plan or credits, redeem a code, or reach the operator console.*
  - So a grant holding `chat` that was approved before the app reached all of this, under a consent page that promised less, is revoked, with its codes, access and refresh tokens, by a data-only migration ([database.md](./database.md) § Migrations), as the grants approved before `organize` and `library` were. The app is answered **401** and signs in again, once. A native sign-in's grant holds `chat` too and goes the same way. What the app spends, it spends from the reader's own credits, as the web does.
  - **What the scheme does not prove.** Another app on the phone can claim the same URI scheme, and registration is open. PKCE keeps a code another app intercepts useless, since only the app that started the flow holds the verifier. An app that runs the whole flow itself still needs the reader to sign in with Google or Apple and approve the consent page, which names the client and what it reaches.
    - The residual risk: another app that registers the app's redirect URI and runs the whole web flow itself gets the app's reach — `chat` and the control plane above — once the reader approves its consent page. Nothing in the flow tells that app from the real one. What stands between them is the page: it names the client as it registered, and says what the grant reaches.
    - A native sign-in's ID token is bound by the provider's audience (`APPLE_BUNDLE_ID`, `GOOGLE_IOS_CLIENT_ID`): Apple issues one only to an app the operator's team signed, and Google's only to a sign-in the reader makes in front of the app that holds the iOS client ID (below, *What the token proves*).
- **Native sign-in (the iOS app).** The app signs in with Apple's system sheet (`ASAuthorizationAppleIDProvider`) or Google's sign-in page in the system's web authentication session (Google's flow for installed apps: the iOS client, PKCE, no secret), and trades the provider's ID token for its own tokens at `POST /oauth/token` with `grant_type=urn:ietf:params:oauth:grant-type:token-exchange` (RFC 8693). No page of this server opens, so no consent page either: the app is the operator's own, and the reader has just chosen to sign in to it.
  - The form: `client_id` (the app's registered client), `subject_token` (the ID token), `subject_token_type=urn:ietf:params:oauth:token-type:id_token`, `provider` (`apple` or `google`), `nonce` (the raw nonce the app made), and for Apple `authorization_code` (the code the system sheet returns), optional.
  - **The caller.** `OAUTH_APP_REDIRECT_URI` set, and `client_id` a client that registered it. An unknown client is **401** `invalid_client`; any other client is **400** `unauthorized_client`, in RFC form.
  - **Configured.** Apple when Sign in with Apple is configured (§ Sign in with Apple) and `APPLE_BUNDLE_ID` is set; Google when `GOOGLE_IOS_CLIENT_ID` is set. Otherwise that `provider` is **400** `invalid_request`.
  - **The ID token** is verified against the provider's published keys (`https://appleid.apple.com/auth/keys`, `https://www.googleapis.com/oauth2/v3/certs`, cached an hour): signature, `iss` (`https://appleid.apple.com`; `https://accounts.google.com` or `accounts.google.com`), `aud` (`APPLE_BUNDLE_ID`; `GOOGLE_IOS_CLIENT_ID`), `exp`, and `nonce`. The app sends the provider the nonce's SHA-256, hex, and the server compares the token's `nonce` with the SHA-256 of the raw one. A token without `sub` or `email` is refused. Every failure is **400** `invalid_grant`, with no detail.
  - **Which account** is the web flow's: Apple's rules (§ Sign in with Apple, *Which account*) and Google's (§ 1), name and picture from Google's claims, and the owner join on a verified address.
  - **Apple's refresh token.** With `authorization_code`, the server redeems it at Apple's token endpoint as the client `APPLE_BUNDLE_ID` (the client secret's `sub`), and keeps the refresh token in `users.apple_app_refresh_token`. The `id_token` of Apple's answer must carry the `sub` of the ID token the app sent, so a code issued to another Apple account is refused. A code Apple refuses refuses the sign-in. Without the code, the account keeps the token it held.
  - **The answer** is the code grant's: an access and a refresh token whose grant holds the app's four scopes, the refresh token rotating as any other. Sign-out and revocation are unchanged.
  - **What the token proves.** Apple issues a token with the bundle ID as audience only to an app signed by the operator's team. Google's iOS client ID is not secret, and an app that copies it can still only get a token by having the reader sign in to Google in front of it. The nonce ties a token to a sign-in the app started, so a token minted for another purpose is refused. The server issues no nonce of its own and keeps no record of the ones it has seen: a leaked token and its nonce could be traded again until the token expires, about an hour later. The ID token is checked with 60 s of leeway for clock drift.
  - The web sign-in sheet (`/oauth/authorize` with the app's redirect URI) still works: a local stack's dev login goes through it.
- **Error shapes.** `/oauth/register` and `/oauth/token` answer in RFC form (`{"error": "...", "error_description": "..."}`), because OAuth clients parse that.
  - The app's own error envelope stays on `/v1` and `/api`.
  - `/oauth/authorize` answers a browser, so it renders HTML or redirects.
- **Codes** live 5 min and are single use.
  - Redeeming a code or a refresh token locks its row, so two requests racing with one get one token pair; the other is answered `invalid_grant`.
  - A code is bound to client, user, PKCE challenge and the redirect URI it was issued for (`oauth_grants.redirect_uri`). A token request that sends `redirect_uri` must send that one; one that omits it is not checked against it.
  - A refused client or redirect URI never redirects — it renders an error page.
- **Consent CSRF**: the consent form carries a one-time token stored in the short-lived signed cookie; a cross-site form post cannot produce it.
  - That same cookie parks the authorize request while the user signs in with Google.
  - Only a path under `/oauth/authorize` is resumed.
- **Signing in first.** Without a session, `/oauth/authorize` parks the request and sends the browser to Google, as before, while Apple is not configured. With Apple configured it answers a page with the buttons instead, *Sign in with Apple* and *Sign in with Google* (when Google is configured), each the start of its flow (§ 1), and the dev login's button below them where it exists. The page is English, as every page the OAuth server renders is.
- **Without Google**: with neither Google nor Apple configured, `/oauth/authorize` answers 401 with a page instead of redirecting to a Google client that does not exist. Where the dev login exists (`AUTH_DEV_MODE=true` and `APP_ENV=local`), the page holds a *Continue as dev@localhost* button (§ 1) that signs in and returns to the request, so a connector or the iOS app can be tried with no web app in between; anywhere else it says sign-in is unavailable.
- **`resource` (RFC 8707)** is accepted and ignored: this AS protects exactly one resource, `APP_URL + /mcp`.

## 5. Upload tickets — single-use, job-scoped (the MCP `parse` tool)

A ticket lets an agent do exactly one upload — a parse, or the retry of a failed one — and then read the job that upload created, and nothing else. Only the MCP `parse` tool mints one ([mcp.md](./mcp.md)). The point is that an OAuth-connector agent never holds a durable credential, and a leaked ticket is worth one upload to one account for an hour, not an API key.

- Format `srt_<32 random url-safe chars>`; stored as a SHA-256 hash in `upload_tickets` ([database.md](./database.md)). Returned in the tool result exactly once.
- **Lifetime** `UPLOAD_TICKET_TTL_SECONDS` (default 3600). One TTL covers the upload and the reads.
  - Recovery from an expired ticket is minting a new one and re-uploading.
  - Dedup makes that free while the parse runs or is kept ([jobs.md](./jobs.md) § Dedup cache, [jobs.md](./jobs.md) § Dedup margin).
  - A failed parse is resumed by the retry upload ([jobs.md](./jobs.md) § Retrying failed pages).
- **Scope.**
  - An unspent ticket authenticates `POST /v1/parse` once.
  - When the upload creates a job (or hits the dedup cache, joins a parse in flight, or retries a failed one), the ticket binds to that `job_id` and is marked spent.
  - Two uploads racing on one ticket: the first to spend it gets its parse; the other gets the 401 below, with nothing queued, charged or kept.
  - From then on it authenticates only `GET /v1/jobs/{id}`, `/result`, `/result.md`, `/events` and `/figures/…` for that one job, and the `last` forms of all but `/events` (`/v1/jobs/last`, `…/result`, `…/result.md`, `…/figures/…`).
  - A request that fails before a job exists (413, 400, 402, 409, 429) does **not** spend the ticket.
  - `last` on an unspent ticket answers **409**: the ticket has created no parse yet (its upload still arriving, refused, or never sent), and a refused or unsent one can still upload. It does not answer with the expired copy below, which would send the agent to mint again for an upload that is still refused.
  - Every other endpoint — `/mcp` included — refuses `srt_` tokens.
- **Rejection copy is part of the contract.** A spent/expired/unknown ticket gets 401 with: `Upload ticket expired or already spent — call the parse tool again for a fresh ticket. Re-uploading the same file joins its parse while it runs and returns it once it has succeeded; a failed parse is resumed with the retry command.` That message is the agent's only recovery hint, so it lives in the response, not just here.
- **Mint rate limit:** `UPLOAD_TICKET_RATE_PER_HOUR` (default 30) per user; exceeding it is a 429-shaped tool error. Minting also deletes that user's expired tickets older than the rate window, so an expired ticket still counts for its hour: opportunistic cleanup, no sweeper involvement — the table stays small because every mint tidies up.
- **Where the upload goes.**
  - When the `parse` tool was given a `folder`, the ticket records that the upload is filed into Files (`into_library`) and where (`folder_id`, NULL the top level).
  - The destination is chosen at the mint, so the upload's own form cannot widen it: `folder` sent with a ticket is **400**.
  - Every ticket's `retry` retries a failed Files document where it is ([api.md](./api.md) § POST /v1/parse).
  - A ticket with `into_library` takes no `retry` (**400**, unspent), since a retry files nothing.
  - A filing refused after the intake gives the ticket back, unspent and unbound, unless another upload spent it on its own job meanwhile.
  - The folder is a foreign key `ON DELETE SET NULL`. A folder deleted for good before the upload leaves the ticket filing at the top level. A folder in the Trash refuses the upload with **404**, the ticket unspent.
- Never in query strings, like every other bearer.

## 6. Document tickets — short-lived, one document (the MCP library tools)

The connector's library tools hand the agent `curl` commands, as `parse` does, and the commands need a credential the agent can hold: a **document ticket**, for one document of the caller's. Only the `read_document` and `write_document` tools mint one ([mcp.md](./mcp.md) § The library tools). So an OAuth connector still never holds a durable credential, and a leaked ticket is worth one document for an hour.

- Format `srd_<32 random url-safe chars>`; stored as a SHA-256 hash in `document_tickets` with the `document_id` and the `scope` ([database.md](./database.md)). Returned in the tool result exactly once.
- **Scope.**
  - A `read` ticket authenticates the `GET` routes under `/v1/library/documents/{id}` of its own document: the row, `doc.md`, `notes.md`, the crops, the inserted images, the original and a library file's bytes.
  - A `write` ticket adds the two saves, `PUT …/doc.md` and `PUT …/notes.md`.
  - Neither is spent by use: within its lifetime it serves any number of requests, so a download fetches every crop on one ticket.
  - A ticket that expired, names another document, or is a `read` ticket on a save gets 401 *Document ticket expired or for another document — call read_document (or write_document to save) again for a fresh one.*
  - `GET /v1/library`, `GET /v1/library/trash` and the organizing routes (`POST /v1/library/<tool>`) refuse a ticket with a 401 that says to use an API key or the connector's tools: a ticket never lists the library or changes where anything is.
  - Every other endpoint — the job routes, `/v1/parse`, `/mcp` — refuses `srd_` as any unknown bearer (401; `/v1/jobs/last*` its 400 for anything but an upload ticket).
- **The ticket only names what the account may reach.** Each request still resolves the document as the account's own and live. A document put in the Trash after the mint answers 404. A document deleted for good takes its tickets with its row, and the ticket then gets the 401 above.
- **Lifetime** `DOCUMENT_TICKET_TTL_SECONDS` (default 3600). Recovery from an expired ticket is calling the tool again. The revision a save sends is the file's content hash, not the ticket's, so a copy downloaded on one ticket saves on another.
- **Mint rate limit:** `DOCUMENT_TICKET_RATE_PER_HOUR` (default 120) per user, counted apart from upload tickets; exceeding it is a 429-shaped tool error. Minting also deletes that user's expired document tickets older than the rate window, as upload tickets tidy up.
- Never in query strings, like every other bearer.

## Deleting the account

A user deletes their own account from the settings dialog's *Account* section ([web.md](./web.md) § Deleting the account): `DELETE /api/account` (session + CSRF). The iOS app deletes it from its Account tab with its own access token in place of the session ([api.md](./api.md) § The app's bearer, [ios.md](./ios.md)). It answers **204** with the session cookie cleared, as logout clears it.

Everything of the account is gone at once: its rows, its files, its sessions on every device (their next request answers 401) and its connectors' tokens. There is no grace period and no undo; the confirmation is the dialog's.

One request does all of it, in this order:

1. **Kano Pay is asked first**, before any lock, so no row waits on the network: with Pay configured the subscription is read fresh (`GET /v1/subscriptions/:subjectId`, the canonical fetch the webhook makes).
2. **The workspace lock**, which takes the backup lock shared ([workspace.md](./workspace.md) § Backups), so no write of the user's lands in between and a running backup is waited for. A workspace recovering from an unconfirmed shell command answers its 409, as every workspace route does.
3. **The user row, `FOR UPDATE`.**
4. **A subscription that still renews refuses**: **409** `subscription_active`, *Cancel your subscription first*.
   - A subscription renews while its `status` is not `canceled`, `expired` or `failed` and `cancel_at_period_end` is false. One set to end with its period is no obstacle.
   - The reason: Kano Pay has no cancel endpoint, the portal opens only from the account ([billing.md](./billing.md) § Kano Pay), and a later account is a new subject, so a subscription left renewing could never be cancelled from the app again. The reader cancels in the portal first.
   - Pay's answer from step 1 is written back as the webhook writes it — the newer version wins — and the stored row then decides. So a cancellation made a minute ago counts, and so does a notification written while the request waited for the locks.
   - Pay answering no subscription leaves the stored row as it is.
   - With Pay unreachable, a user who has a `subscriptions` or a `checkouts` row is answered **503** `pay_unavailable` — nothing can say the subscription ended — and one who has neither goes on.
   - With Pay unconfigured, the stored row decides.
5. **A checkout that can still be paid refuses**: **409** `checkout_open`, *A checkout you started can still be paid*.
   - It refuses with Pay configured, when the user's `checkouts` row is not completed and younger than `KANO_PAY_CHECKOUT_LIFETIME_SECONDS` (86400, Pay's checkout session lifetime).
   - The reason: paid after the account is gone, it would start a subscription for a subject no one can sign in as again.
   - Pay's answer in step 4 marks a paid checkout completed ([billing.md](./billing.md) § Kano Pay), so a paid one refuses only as its subscription does.
   - A `pack_checkouts` row refuses nothing: a pack paid after the account is gone renews nothing ([billing.md](./billing.md) § Kano Pay).
6. **Running work refuses**: **409** `invalid_request`, *A parse or an answer is still running; try again when it finishes*.
   - Running work is any job of the user `running`, or any chat turn of the user unfinished and not `queued` (`finished_at` NULL with `running`, or `cancelled` and not yet wound down by the worker).
   - The reason: it would go on writing files and usage as the account goes.
   - The user's `queued` jobs and turns are locked `FOR UPDATE` — the claim's `SKIP LOCKED` then passes them by — and go with the account, their credit reservations with the ledger.
7. **The sandbox VM is stopped** when a runner is configured (`POST /sandboxes/{user_id}/stop`, [sandbox.md](./sandbox.md)), best effort: a failure is logged and the deletion goes on.
8. **The marker.** The user's job ids and chat-attachment ids are collected, and `{WORKSPACES_DIR}/.repos/{user_id}.deleted` is written holding the job ids (JSON).
   - It is written whole, flushed to disk and renamed into place, its directory flushed after it, since the commit that follows is durable.
   - So a process that dies after the commit leaves the worker's sweep what it needs to finish ([workspace.md](./workspace.md) § Layout).
9. **The `users` row is deleted and the transaction committed.**
   - Every table with a `user_id` cascades from it, its group memberships of the operator console included.
   - `pay_events` keep their rows with `user_id` NULL, the console's audit rows keep theirs with `actor_id` NULL, and `oauth_clients`, shared, stay ([database.md](./database.md) § Rules).
   - Membership refuses nothing: deleting the last owner's account leaves the owner group empty until an `OWNER_EMAILS` address signs in again ([admin.md](./admin.md) § Groups).
10. **The files go**: the user's tree `{WORKSPACES_DIR}/{user_id}`, the git directory `.repos/{user_id}`, the originals `.repos/{user_id}.sources`, the images `.repos/{user_id}.images`, the lock files, the crop directories of every collected job (`FIGURES_DIR`) and the upload-directory files of those jobs and of the chat attachments; then the marker.
    - Every removal goes through `safe_io`'s descriptors and follows no link ([workspace.md](./workspace.md) § Revisions).
    - A failure — a crop directory that will not go included — is logged, not answered, and keeps the marker: the rows are gone, and the sweep finishes the files.
11. **Apple is told**, for an account that holds an Apple refresh token (§ Sign in with Apple): `POST https://appleid.apple.com/auth/revoke` with it (`token_type_hint=refresh_token`), as the client it was issued to: the Services ID for `users.apple_refresh_token`, `APPLE_BUNDLE_ID` for `users.apple_app_refresh_token`, each when held. Best effort and after the commit. A failure, a token that cannot be decrypted included, is logged without the token, and the deletion still answers 204. The tokens were read from the row before step 9.
12. **The user's Pay refresh stamp is dropped** from the API's memory ([billing.md](./billing.md) § Kano Pay, *Refresh*), and the answer is 204 with the cookie cleared.

- **The sweep finishes an interrupted deletion.** Every sweep ([jobs.md](./jobs.md) § Retention) lists `.repos/*.deleted`.
  - For a marker whose user row is gone, it removes what step 10 removes, the crops and uploads of the job ids the marker names included, and then the marker.
  - A marker whose user row still exists — the commit never landed — is removed alone, and the account stands.
  - A marker that cannot be read (empty, or not a JSON list of ids) is logged and read as naming no jobs: the account's directories still go, and the crops of its jobs are left for the operator.
  - Nothing else in the sweeper deletes a user's files by inference. So a process that was already waiting for the user's workspace lock when the account went — a sweep that listed the user before the commit — creates an empty `.repos/{user_id}.lock` again as it takes the lock, and that file stays.
  - A chat attachment's file left behind is the upload directory's, which the same sweep empties of anything older than `UPLOAD_MAX_AGE_SECONDS`.
- **Kano Pay goes on writing.** A deleted account's subscription still sends its ending events, and Pay retries a refused delivery for ever. So the webhook acknowledges an event whose subject has no account (200 `{}`) and records nothing. It is logged as a warning, since a deleted account's subscription that still bills is the operator's to cancel or refund in Pay ([billing.md](./billing.md) § Kano Pay).
- **Signing in again** with the same Google account later makes a new, empty account — a new `users.id`, never the old one — on Free from zero.
- **Backups.** The production backups keep the newest seven daily stamps ([deployment.md](./deployment.md)). The account's data leaves them as they rotate out, about a week later: a stamp goes when its seventh successor is published, and successive stamps are a day plus a pass apart.

## Logging rule

Log key **ids/prefixes** and auth outcomes, never credential material. None of these appears in logs or exceptions:

- session tokens;
- API keys;
- OAuth codes and tokens;
- upload and document tickets;
- client secrets;
- the operator's `KANO_PROXY_API_KEY`.
