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
- Look up page titles on-device via `LPMetadataProvider` (creating a fresh instance per URL) as soon as a URL is pasted into an editable title field; never replace a title the owner typed, ignore results for a URL that has since changed, and never delay saving for a lookup.
- Treat site-name-only titles (such as `"X"`) as no title and omit `name` when no title is available; display the `bookmark-of` address for bookmarks without `name`.

## Decisions

- 2026-12-30 — Adopted client criteria `read-later/ISC-1` through `read-later/ISC-7` verbatim from `luther-io/micropub-cms/docs/read-later-client.md`.
- 2026-12-30 — Added client-side `LPMetadataProvider` title lookup and criteria `read-later/ISC-8` through `read-later/ISC-10` from `luther-io/micropub-cms/docs/read-later-client.md`.

## Ideal State Criteria

- **read-later/ISC-1** — Saving a page creates a private bookmark (`visibility: ["private"]`). If `q=config` doesn't list `private`, the client explains why and sends nothing. — eval: test
- **read-later/ISC-2** — Read later lists every private bookmark across pages (`GET /micropub?q=source&visibility=private`), and no drafts, public posts, or other post types. — eval: test
- **read-later/ISC-3** — Share publishes the bookmark with an optional note and the current time (`visibility: ["public"]`, updated `published`), then removes it from Read later. — eval: test
- **read-later/ISC-4** — Reply creates a public reply (`in-reply-to`) to the original page, then deletes the bookmark. If creating the reply fails, the bookmark stays. — eval: test
- **read-later/ISC-5** — Delete asks for confirmation, then removes the bookmark (`action: "delete"`). — eval: test
- **read-later/ISC-6** — A failed request keeps the bookmark and the typed text, and shows the server's `error_description`. — eval: test
- **read-later/ISC-7** — A bookmark becomes public only after the owner chooses Share. — eval: test
- **read-later/ISC-8** — Pasting a URL fills in the page's title, and saving sends it as `name`. A title the owner typed is never replaced. — eval: test
- **read-later/ISC-9** — Saving never waits for the title. If the lookup is unfinished, fails or returns only the site's name, the client saves without `name`. — eval: test
- **read-later/ISC-10** — If the URL changes during a lookup, the old page's title is never used. — eval: test

## Status

- read-later/ISC-1 — pass — 2026-12-30 (`ReadLaterClientTests.isc1SavePrivateBookmarkAndConfigGating`)
- read-later/ISC-2 — pass — 2026-12-30 (`ReadLaterClientTests.isc2PaginatedPrivateBookmarkFiltering`)
- read-later/ISC-3 — pass — 2026-12-30 (`ReadLaterClientTests.isc3ShareBookmarkWithAndWithoutNote`)
- read-later/ISC-4 — pass — 2026-12-30 (`ReadLaterClientTests.isc4ReplyThenDeleteAndFailurePreservation`)
- read-later/ISC-5 — pass — 2026-12-30 (`ReadLaterClientTests.isc5DeleteBookmark`)
- read-later/ISC-6 — pass — 2026-12-30 (`ReadLaterClientTests.isc6ErrorDescriptionsPreserved`)
- read-later/ISC-7 — pass — 2026-12-30 (`ReadLaterClientTests.isc7PrivateVisibilityGuardInDraftAndSync`)
- read-later/ISC-8 — pass — 2026-12-30 (`ReadLaterClientTests.isc8PasteURLFillsTitleAndNeverReplacesTypedTitle`)
- read-later/ISC-9 — pass — 2026-12-30 (`ReadLaterClientTests.isc9SavingNeverWaitsAndDropsSiteNameOnlyTitles`)
- read-later/ISC-10 — pass — 2026-12-30 (`ReadLaterClientTests.isc10URLChangeIgnoresStaleLookupResult`)
