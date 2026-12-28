# IMAP issue report: #321–#324

Tested locally with Dart 3.14.4 on Linux using the repository’s mock IMAP server.

| Issue | Finding | Fix and regression coverage | Commit |
| --- | --- | --- | --- |
| [#321](https://github.com/Enough-Software/enough_mail/issues/321) | Reproduced: a response timeout let the next command run while the timed-out command’s untagged replies could still arrive. | Close the connection on response timeout, fail queued commands, and reject commands sent before reconnecting. Tests cover a late FETCH reply and a command already in the queue. | `2f569fa` |
| [#322](https://github.com/Enough-Software/enough_mail/issues/322) | Reproduced: invalid FETCH `UID`, `MODSEQ`, and `FLAGS` and invalid SEARCH IDs were silently accepted; live `VANISHED` during FETCH was lost. | Fail malformed FETCH and SEARCH results with `ImapException`, but wait for the tagged reply before advancing the queue. Deliver live `VANISHED` as an event and retain `VANISHED (EARLIER)` in the FETCH result. Tests cover each field, response isolation, and both forms of `VANISHED`. | `ff7ca37` |
| [#323](https://github.com/Enough-Software/enough_mail/issues/323) | Reproduced: unknown FETCH items and unclosed lists printed server text even with client logging off. | Remove unconditional parser output; opt-in client logging still logs server responses. Tests capture `print` output for both cases and verify silence. | `d9a73da` |
| [#324](https://github.com/Enough-Software/enough_mail/issues/324) | Confirmed by code inspection: the old limit applied to each range, not to the total expansion. The reported memory-exhaustion example was not run. | Cap each parsed sequence at 1,000,000 stored entries, counting repeated IDs and ranges. Ranges are checked against the remaining budget before expansion. Tests exercise the boundary with a small limit and verify that normal multi-range COPYUID mappings retain their order. The COPYUID getter throws `InvalidArgumentException` if either sequence exceeds the limit. | `66d4287` |

## Validation

- `dart test -r expanded`: all 727 tests passed.
- `dart analyze`: exited successfully with four pre-existing informational findings and no warnings or errors.
