# Sign in with ChatGPT

AnswerBar can run on your ChatGPT plan instead of a paid API key. It uses OpenAI's documented "Sign in with ChatGPT" flow for third-party apps: OAuth 2.0 with OpenID Connect, dynamic client registration, PKCE and a loopback redirect. AnswerBar never uses browser cookies, copied ChatGPT session tokens, borrowed client IDs or private ChatGPT endpoints.

## Who can use it

OpenAI's documentation lists ChatGPT Plus and Pro (some pages also list Go and Business). Business workspaces need the admin to allow "Use ChatGPT plan" for external apps. Requests count against your plan's usage limits (for Plus, a five-hour limit shared with your other apps). You can set a weekly cap for AnswerBar in ChatGPT → Settings → Usage.

## Flow

1. **Discovery.** AnswerBar loads `https://auth.openai.com/.well-known/openid-configuration` and refuses to continue unless the issuer is exactly `https://auth.openai.com` and every endpoint is HTTPS on `auth.openai.com`.
2. **Loopback listener.** A one-shot HTTP listener starts on `127.0.0.1` (port 1455, or a free port), bound to the loopback interface only, before the browser opens. It knows this attempt's `state`: a request without it or with another value gets `400 Bad Request` and the listener keeps waiting, so another local program cannot end the sign-in by calling first.
3. **Authorization request** in your default browser:
   - `response_type=code`, `scope=openid profile email offline_access resource.invoke chatgpt.tokens.use.direct`, `resource=https://api.openai.com/v1`
   - `code_challenge` (PKCE S256) from a fresh 48-byte (384-bit) random verifier; fresh random `state` and `nonce`
   - first sign-in: `client_id=dynamic_agent_client`, `agent_name_hint=AnswerBar` and a persistent per-Mac `ext_agent_host_id`; OpenAI registers AnswerBar as a client and returns its `client_id` with the callback. Later sign-ins reuse that client ID.
4. **Callback.** `state` is compared in constant time again by the app before anything else. `error=access_denied` stops the flow.
5. **Token exchange** (form POST) with the code, the PKCE verifier, the same redirect URI and resource.
6. **ID token verification.** Signature against OpenAI's JWKS (RS256 or ES256 only), issuer, audience (the issued client ID), authorized party (`azp`, required when there are several audiences and checked whenever present), expiry, not-before and nonce (mandatory), with five minutes of clock leeway. Refreshed ID tokens are not stored. The access token is not used unless the granted scopes include `chatgpt.tokens.use.direct`.
7. **Storage.** Access, refresh and ID tokens, the client ID, expiry, granted scopes, and the account subject, e-mail and name are stored as one Keychain item (`AnswerBar – ChatGPT sign-in`), never in settings, logs or history.

## Using the plan

Requests go to the public Responses API (`POST https://api.openai.com/v1/responses`) with `Authorization: Bearer <access token>`, `stream: true` and `store: false`, as the plan route requires. A result counts only after `response.completed`; `response.failed` and interrupted streams are errors. The model list comes from `GET /v1/models` for your account.

## Refresh and sign-out

- Access tokens last about an hour. AnswerBar refreshes when less than two minutes remain. Refreshes are serialized, because each refresh rotates the refresh token.
- If the refresh token is rejected (`invalid_grant` and related errors), the stored tokens are deleted and the menu shows **Sign in again**. AnswerBar never falls back to an API key or another provider.
- **Sign Out** asks OpenAI's revocation endpoint to revoke the refresh token (best effort) and deletes the Keychain item.
- If signing in again fails while you are already signed in, the existing sign-in is kept and the error is shown under it.

## Errors you may see

| Message | Cause |
| --- | --- |
| Your ChatGPT plan is not eligible | `subscription_sharing_user_not_eligible`, or a Business workspace without permission |
| ChatGPT usage limit reached | `subscription_sharing_usage_limit_exceeded`; wait for the limit to reset or raise AnswerBar's cap |
| ChatGPT plan usage is temporarily unavailable | `subscription_sharing_usage_unavailable` (503) |
| This feature is not available with ChatGPT sign-in | `subscription_sharing_unsupported_capability`; AnswerBar retries without the feature (for example web search) once |
| Sign in again | refresh token expired, revoked or reused |

## Verification status

- Implemented and unit-tested: PKCE (RFC 7636 test vector), state and nonce handling, the loopback listener's state check (real 127.0.0.1 requests), ID token verification with generated RSA and EC keys, form encoding, error mapping, streamed response parsing.
- **Not yet tested end to end.** A real sign-in needs your ChatGPT account and your consent in the browser, and each analysis uses your plan allowance. It has not been run.
