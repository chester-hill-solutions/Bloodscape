# Agent workspace rubric — run 7

Frozen before baseline, 2026-10-31. The mounted surface is `BrowserRootView` →
`CooperationSection` (sidebar) + `AgentWorkPanel` → `BrowserTaskTraceView`.
The mounted conversation subviews PersonTaskStatusView and PersonConversationChooser are included.
The page, omnibox, terminal and review implementation are outside this run.

| Criterion | Weight | What 10 looks like |
|---|---|---|
| Task clarity | 20 | A person can identify the current page, their question, the agent's answer, and their next action in three seconds. Sharing page text and granting control remain distinct. |
| Visual hierarchy | 15 | The exchange leads; permission requests get priority when present; page identity and metadata support rather than compete with it. |
| Density and rhythm | 15 | Conversation and composer lead, with minimal instructional copy, no duplicate next-action helpers, readable 11–14 pt type, and useful chat space at the smallest window. |
| State coverage | 15 | Empty, draft, replied, long, disconnected, running and waiting states are intentional; a nine-step trace cannot consume the chat or composer. |
| Accessibility | 15 | Readable contrast, labelled controls of at least 24 pt, visible keyboard focus; scrolling reaches every answer, action, consent and trace detail. |
| Consistency | 10 | Uses ChromeColors and the existing native controls, typography and spacing; sidebar grants authority and the panel presents content. |
| Polish | 10 | No clipping, avoidable one-word wraps, unexplained blank regions, redundant dividers or abrupt sizing across viewports. |

Clarity has the highest weight because the workspace must make delegation understandable.
Hierarchy, density, state coverage and accessibility have equal weight because reading a conversation
while keeping the browser usable is the purpose of this surface.

## Fixed conditions

- Window frames: 900×650, 1280×800, 1600×1000 points, DPR 2, light appearance.
- States, in order: chat-empty, chat-draft, chat-reply, chat-long, chat-disconnected,
  task-running, task-long, task-needs-person. Disposable profile, loopback fixture, seeded models.
- Budget: 2 iterations / 30 minutes; at most 3 product files per iteration.
- Harness: `Sources/CrabApp/HillClimbCapture.swift`, `hillclimb/capture.sh`, fixture,
  rubric and critic prompt, digested in every run.json. No edits after baseline.
- Relative times and insertion cursors are incidental and must not affect scoring.

## Hard gates and decision

`hillclimb/gate.sh` must pass scope, the full `scripts/check.sh`, and the capture console gate.
Every capture must have all 24 screenshots, a key window, DPR 2 and no stray overlays.
Live input is blocked only in the disposable capture window; composer, recipient, context, turns,
conversation and consent must match their seeded snapshots before and after every shot. Empty means
a zero-byte draft in the manifest. A mutation fails capture rather than being scored.
Keep only a paired mean gain ≥2.0 points and no viewport regression. The user explicitly requested fewer info text and helpers. Repeated guidance, duplicate next-action
helpers and duplicate controls may be removed; essential consent, errors, source evidence, recovery,
recipient selection and browser-authority controls must remain accessible. Hiding unique task content
or required decisions is a regression. Layout may give content scrollable space;
all information and actions must remain reachable. The author never scores their own change;
independent critics see only this rubric and images, one viewport per critic.
