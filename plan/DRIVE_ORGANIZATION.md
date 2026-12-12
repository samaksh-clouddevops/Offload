# Guided B/C — Drive organization boundaries

**Default build: read-only organization.** Keep Backups distinct from Organize Drive. A managed version stores relative paths in its recovery manifest; uploaded members may share a parent. A directly browsable hierarchy is a different feature, not a reason to rewrite existing versions.

## B · read-only preview

1. Label the inventory partial. Today `drive.file` and the recovery catalog expose managed backups, not all Drive content. Add approved Picker access separately. Broader scopes require a user-initiated flow, justification and applicable Google review; never change normal backup consent implicitly.
2. Exclude recovery folders and manifests, managed version internals, active uploads, pending recovery and any item whose protection or identity cannot be established. If no eligible items exist, say so rather than proposing moves for managed backups.
3. Compare existing and proposed trees. Show scope, reason, date source, ownership, capability, current and desired parent, conflicts, shortcuts and shared-drive exceptions. Preserve project structure. Edits only change the preview, never create a remote folder during review.

## C · separately approved moves

Persist plan revision, account, inventory, item IDs, previous and desired parents and per-row approval. Use the [guided states](GUIDED_STORAGE_PLAN.md#plan-states-and-controls). Recheck current identity, permissions, protected status and parent immediately before each operation. Preserve content and IDs. No remote deletion.

Journal intent before each move and the observed result after it. On interruption reconcile the actual parent: already at target means reconcile, still at original means revalidate before retry, anything else needs review. Do not blindly replay a batch. Undo only completed moves whose current parent still matches the applied target and whose original parent is accessible. Report partial and blocked outcomes individually. Plan History is separate from transfer history.

Before enabling writes, simulate concurrent moves, account switches, permission loss, collisions, journal failures and restart between remote success and journal update. Verify a fresh catalog import, interrupted upload retry and restore still work. See [core checks](TEST_PLAN.md).

## Implementation and release handoff

- **Selection:** `OFFLOAD_PICKER_URL` optionally sets a public HTTPS link at packaging time. This is a link to an independently approved Picker page, not a hosted Picker service in this repository. No page is configured by default. Use the same Google Cloud project and user, request only `drive.file`, and return a `picked` result containing `docs` with IDs. Never exchange credentials with the app through this link or the clipboard. A user copies only the selection result into Offload. Existing authorized IDs and links work without the bridge.
- **Inventory:** select up to 100 items, including source and destination folders and their parent chains below My Drive. Offload re-reads each item, checks ownership, capabilities, managed identifiers and visible sibling names. Folder access does not grant inventory of all descendants. Hidden project markers and collisions cannot be ruled out. An unavailable selection prevents approval.
- **Operations:** `OFFLOAD_DRIVE_ORGANIZATION_WRITES` is a compile-time gate, absent from normal builds. The account-scoped journal stores a snapshot and per-row intent and result. Restart never starts moves automatically. Resume reconciles uncertain writes first. Undo abandons the unstarted tail and rechecks completed rows. A missing strong ETag blocks a move.
- **Do not enable the gate** until separate product approval, live confirmation of conditional PATCH semantics and resolution of partial visibility and destination races. A source ETag cannot guarantee that another client did not create a name conflict in the destination. Neither full-Drive scopes nor delete operations are part of this implementation.