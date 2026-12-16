# AI Providers

AnswerBar talks to each provider's documented public HTTPS API directly (no SDKs, no private endpoints). Every provider implements `AIProvider` and declares its capabilities, so the analysis engine can adapt: structured output when supported, otherwise strict JSON validation; provider web search when supported, otherwise the optional Brave Search pass.

| Provider | Auth | Endpoint | Vision | Structured output | Web search | Status |
| --- | --- | --- | --- | --- | --- | --- |
| OpenAI – Sign in with ChatGPT | OAuth (your ChatGPT plan) | `POST https://api.openai.com/v1/responses` (streamed, `store: false`) | `input_image` | `text.format` json_schema | `web_search` tool, subject to account policy | Implemented; end-to-end sign-in not yet tested (needs your account) |
| OpenAI – API key | API key | `POST https://api.openai.com/v1/responses` | `input_image` | `text.format` json_schema | `web_search` tool | Implemented; live call not run (paid) |
| Anthropic | API key | `POST https://api.anthropic.com/v1/messages` | image block | `output_config.format` json_schema | `web_search_20260209` server tool (`web_search_20250305` on older models) | Implemented; live call not run (paid) |
| Google Gemini | API key | `POST https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent` | inline image | `responseJsonSchema` | `google_search` grounding | Implemented from the documentation; **unverified**: Google endpoints were unreachable from the build network |
| OpenRouter | API key | `POST https://openrouter.ai/api/v1/chat/completions` | `image_url` | `response_format` json_schema + `require_parameters` | `web` plugin | Implemented; live call not run (paid) |

## Models

Each provider's model list is loaded from its models endpoint and cached for an hour. When you do not pick a model, AnswerBar chooses by performance mode:

| Mode | Image size (longest edge) | Reasoning | Corrective retries | Typical choice |
| --- | --- | --- | --- | --- |
| Accuracy (default) | up to 2560 px | high | up to 2 | the provider's top vision model |
| Balanced | up to 2048 px | medium | 1 | the mid-tier model |
| Fast | up to 1600 px | low | 1 | the small, fast model |

A corrective retry happens only when the model's JSON fails validation (unknown option, wrong number of answers, invented question number); the model gets the validation errors and one more chance.

OpenRouter always needs an explicit model choice.

## Anthropic server-side refusal fallback

On Claude models that support it, AnswerBar enables Anthropic's documented server-side refusal fallback (`fallbacks: "default"`, beta `server-side-fallback-2026-07-01`). If the chosen model declines a request, another Claude model continues on Anthropic's side instead of the capture failing. The answer can then come from a different Claude model than the one you picked. The provider settings page says so, and the model that actually answered is shown with each result and stored in History. If the whole chain declines, the questions stay unresolved.

## Web verification

- When **Web verification** is on and the provider supports search, the model is asked to search and cite sources.
- **Cost guard:** API-key providers bill each search on top of the tokens. AnswerBar asks them to search only when **Also use web search with API-key providers** is on (off by default). With multi-model verification, one API-key model among the participants is enough to need that switch. Sign in with ChatGPT is not affected.
- An answer is marked **Web verified** only when it cites a URL that is exactly one of the pages the provider's search returned (or one of AnswerBar's own Brave results), after normalising `www.`, scheme and trailing slashes. A citation that only matches the same site is listed as a source but does not make the answer web verified. This matters for Gemini, whose grounding returns redirect links labelled with the site name: Gemini answers show their sources but are rarely marked web verified. A model claiming it searched is not enough.
- **Search fallback** (off by default): if the provider did not search, AnswerBar can query Brave Search itself. Only short question text is sent to Brave, never the screenshot. It needs a Brave Search API key.

## Multi-model verification

Optional (Settings → Verification). Up to three additional models answer independently. If they disagree, an adjudicator model (the primary model unless you choose another) sees all answers and decides. A question stays unresolved if the adjudicator cannot decide. Each extra model is a separate paid request.

If the primary model's account cannot be used (not connected, key rejected, sign-in expired, ChatGPT plan limit or API quota reached), the capture fails with that error and the other requests are cancelled. The additional models never quietly stand in for the provider you chose. Temporary failures of the primary (timeout, network, server error) still fall back to the other models, with a note in the result.

## Errors

Provider errors are mapped to clear states in the menu bar and menu: not configured, invalid credentials, sign-in expired, rate limited, usage limit reached, model unavailable, unsupported capability, network or timeout. AnswerBar never switches to another provider or to a paid API key on its own.

## Connection test

Settings → AI Providers → Test Connection sends one small generated image with a random five-character code and checks that the model reads it back. This checks key, model access and vision in one request. It is a real (small) paid request.
