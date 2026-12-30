# Read Later — ISA

Parent: [docs/isa/micropub-studio.md](./micropub-studio.md)

## Ideal State

I can save bookmarks privately from the app or the iOS/macOS Share Sheet, read them later in a dedicated Read Later list, and then choose to share a bookmark publicly (with an optional note and fresh publish time), reply to the original page, keep it private, or delete it.

Server protocol and visibility rules are defined in [micropub-cms `docs/read-later-client.md`](https://github.com/luther-io/micropub-cms/blob/main/docs/read-later-client.md) and [`docs/isa/visibility.md`](https://github.com/luther-io/micropub-cms/blob/main/docs/isa/visibility.md).

## Constraints

- Call `GET /micropub?q=config` and offer private posts **only** when `visibility` contains `private`. Older servers ignore `visibility` and publish publicly — never save privately when unsupported.
- `visibility` (`public`, `unlisted`, `private`) is separate from `post-status`. A Read Later bookmark is `published` and `private`, not a draft.
- Requires `create`, `update`, and `delete` scopes (`create` or `update` also permits reading private posts).
- Photos and videos keep public addresses even in a private post.
- There is no server-side "read" or "unread" state; leaving a bookmark private means keeping it.
- Failed requests (`400`, `401`, `403`, `404`, `409`, or network failure) must preserve the bookmark and any typed text and surface the server's `error_description`.

## Decisions

- 2026-12-30 — Adopted client criteria `read-later/ISC-1` through `read-later/ISC-7` verbatim from `luther-io/micropub-cms/docs/read-later-client.md`.

## Ideal State Criteria

- **read-later/ISC-1** — Saving a page creates a private bookmark (`visibility: ["private"]`). If `q=config` doesn't list `private`, the client explains why and sends nothing. — eval: test
- **read-later/ISC-2** — Read later lists every private bookmark across pages (`GET /micropub?q=source&visibility=private`), and no drafts, public posts, or other post types. — eval: test
- **read-later/ISC-3** — Share publishes the bookmark with an optional note and the current time (`visibility: ["public"]`, updated `published`), then removes it from Read later. — eval: test
- **read-later/ISC-4** — Reply creates a public reply (`in-reply-to`) to the original page, then deletes the bookmark. If creating the reply fails, the bookmark stays. — eval: test
- **read-later/ISC-5** — Delete asks for confirmation, then removes the bookmark (`action: "delete"`). — eval: test
- **read-later/ISC-6** — A failed request keeps the bookmark and the typed text, and shows the server's `error_description`. — eval: test
- **read-later/ISC-7** — A bookmark becomes public only after the owner chooses Share. — eval: test

## Status

- read-later/ISC-1 — untested
- read-later/ISC-2 — untested
- read-later/ISC-3 — untested
- read-later/ISC-4 — untested
- read-later/ISC-5 — untested
- read-later/ISC-6 — untested
- read-later/ISC-7 — untested
