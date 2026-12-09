# Issue #316: Retry and Show Destination on the Transfers screen

Rendered from `TransfersView` (a cloud's Transfers tab) with a seeded
`TransferStore`: one active copy, one completed copy, one cancelled drop and
one failed sync, all started in this session.

| Image | Screen | State |
|---|---|---|
| `transfers-light.png` | Cloud > Transfers tab | Light mode, default text size |
| `transfers-dark.png` | Cloud > Transfers tab | Dark mode, default text size |

What to look for: the failed and cancelled rows have a Retry button; the
completed row and the active row don't. Retry and Show Destination in the
row context menus aren't captured (a context menu can't be rendered offscreen).
