# Per-page sessions — one chat per page, shared context through the browser

Status: design, 2026-10-29. **H1–H5 are landed.** This is the answer to the session gap noticed while testing
the field and frame work: a one-shot `crab exec` gets a throwaway transport session, and its tabs are
reclaimed when the CLI disconnects. A co-op browser needs a **durable page session** that outlives a
single command, and the page — not the shell — is the natural unit.

**Landed 2026-10-29:** `PageSession`, `SharedPageContext`, `PageSessionStore` and `PageSessionRouter`; old `ConversationRecord` archives decode without page metadata; private sessions and private shared contexts are excluded from persistence; routing tests prove one page per transport, tab-mismatch refusal, explicit sharing, and navigation invalidation. Tests: `PageSessionTests`, `PageChatTests` (two tabs keep separate threads; a question and its unread answer stay on their page), `PageSessionRoutingTests` and `PageSessionTransportTests` (one transport serves two pages without losing either thread; `noPageSession` and `wrongConversation` are explicit), `PageContextShareTests` and `PageContextAuditTests` (share, stale-on-navigation, remove, and an id-only audit), and `PageSessionLifetimeTests` (a tab survives its transport, the next session reads it, and a person close still archives).

## 1. The model

```
PageSession (durable, per tab)
  ├── tabID: SidebarItemID          the page this chat belongs to
  ├── profileID                     inherited from the tab; never crosses profiles
  ├── turns: [PersonTurn]           person ↔ agent, same shape as today's conversation
  ├── context: PageContext          the page's own snapshot (title, url, text digest)
  ├── sharedContexts: [SharedPage]  other pages explicitly attached to this chat
  ├── attachments: [SessionID]      transport sessions currently serving this chat
  └── lastActiveAt, isPrivate
```

A **page session is not a transport session**. The transport session (`as_…`) is a connection; the
page session (`ps_…`) is the conversation. One transport may serve several page sessions, and a page
session may outlive every transport. That separation is what makes "open a tab with `crab exec`, then
read it with the next `crab exec`" work without weakening the boundary: the tab belongs to the page
session, not to the shell invocation.

## 2. What "shared context" means

Default: **a page session sees only its own page.** Sharing is explicit and recorded:

- The person can press **Share this page** on a tab, which attaches that page's `PageContext` to the
  current chat (or to a chosen chat).
- An agent may request a share only for a tab it already holds `read:page` on; the person confirms.
- A share is a snapshot plus a document generation, not a live channel. A navigation invalidates it;
  the UI says "this context is from the previous page" rather than silently reading the new one.
- A share is scoped to the page session and expires when the chat is closed or the person removes it.
  It never widens the transport's tab authority.

This is the "shareable context through the browser" part: the browser is the broker, the share is
visible in the UI, and it is recorded in the audit log as an explicit act — not inferred from what
the agent happened to read.

## 3. Transport and routing

- The agent surface gains a page-session identity on `initialize` or a `select_page_session` call.
  Until then, a call that needs a page session is refused with `noPageSession`.
- `ask_user`, `get_person_turns`, `answer_turn` and `submit_work` route by page session. A question
  appears in the chat for the page it is about, not in a global inbox.
- A transport may attach to one page session at a time by default. Attaching to a second is explicit
  and shows both in the person's UI.
- `list_tabs` and the page verbs keep their current authority; the page session is a conversation
  scope, not a second authorization layer.

## 4. Persistence and privacy

- Reuse `ConversationStore`; add `pageID`/`tabID` and `sharedContexts` to `ConversationRecord` rather
  than creating a second archive.
- A private/incognito page session is never persisted. The in-memory thread is discarded on close.
- A page session inherits the tab's profile. A shared context from another profile is refused, not
  copied; cross-profile sharing is a separate decision and is not in this design.
- **One owner for the whole file.** `SharedPageSessions` holds the one router every window reads and
  writes. Per-window copies were the audit's `#38`: the window that saved last deleted the rows it
  had not loaded.
- Deleting a tab archives its page session with the tab; it does not delete the conversation unless
  the person chooses that.

## 5. UI

- A chat affordance on each pane/tab: a small bubble that opens the page's thread, with an unread
  count when the agent asks something.
- The thread shows the page it belongs to, the turns, and a **Context** strip listing the page itself
  and any explicit shares. A share can be removed from the strip.
- The agent's work items (`submit_work`) appear in the same thread, so review is per page rather than
  a separate inbox.
- A global "All chats" view remains for search and for pages that are closed.

## 6. Phases

| Phase | Work | Acceptance |
|---|---|---|
| P1 | `PageSession` model + store migration (`pageID`, `sharedContexts`), no UI | Old archives decode; a session round-trips; private sessions are not persisted |
| P2 | Per-page chat panel and unread bubble; attach the existing person-turn flow | Two tabs have separate threads; a question appears only in its page's thread |
| P3 | Agent `select_page_session` + routing of the conversation tools; page session in `capabilities` | A transport serves two pages in sequence without losing either thread; `noPageSession` is explicit |
| P4 | Explicit share/remove context, with document-generation invalidation and audit | A shared page's text appears in the chat; a navigation marks it stale; removal stops future reads |
| P5 | Reclaim policy: page-session tabs persist across transport disconnect; person close still archives | `crab exec open_tab` then `crab exec get_field` on the same tab works; closing the tab still archives it |

P5 is the piece that answers the original observation directly. It changes today's
`agentReclaimTabs` behavior from "reclaim on transport close" to "reclaim on page-session close",
which is a product decision worth making explicitly: the agent's tabs live in the isolated Agent
profile, so persistence is safe, and the person still has the archive and the close command.

## 7. Tests to write first

1. `PageSessionStoreTests`: migration from v1 conversations, private exclusion, round-trip.
2. `PageSessionRoutingTests`: a question is delivered only to its page session; two transports
   attached to one page session see the same turns; a transport cannot read another page's thread.
3. `SharedContextTests`: a share is explicit, scoped, invalidated by navigation, and refused across
   profiles; the audit records the share, not the page text.
4. `ReclaimPolicyTests`: a transport disconnect leaves page-session tabs; a page-session close
   archives them; a person close archives them immediately.

## 8. Open decisions

- **DEC-6:** does a new tab start a new page session automatically, or does the person open a chat?
  Recommended: automatically, with the chat collapsed until used.
- **DEC-7:** when a page session has no attached transport, does an agent's question wait (and for
  how long), or is it refused? Recommended: wait while the page is open, with a visible "no agent
  attached" state after a timeout.
- **DEC-8:** should a page session survive a tab navigation? Recommended: yes for the thread, but the
  page context is marked stale and the next turn starts from the new document.
