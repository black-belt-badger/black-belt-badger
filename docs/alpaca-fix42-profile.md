# Alpaca FIX 4.2 profile inventory

Broker #53 records the publicly documented profile and local fixture evidence. The inventory is based on revision 1.2.2 of the Alpaca message guide. Live and provisioned test-session coverage is deferred. [Alpaca FIX specification](https://docs.alpaca.markets/us/docs/fix-messages)

## Session and provisioning

Alpaca describes weekday equities sessions opening roughly 03:30–04:00 and closing roughly 20:00–20:15 in New York time. Confirm exact days, hours, holiday schedule and maintenance for the agreement. Session availability is separate from the market and order eligibility windows. Alpaca supplies the session CompIDs. Tag 49 is the sender and 56 the target, so their values reverse on replies. Tag 1 is the order account number. Omnibus routing may use the subaccount label in tag 109. Client order IDs (11), original client order IDs (41), Alpaca order IDs (37) and execution IDs (17) serve different correlation purposes. [Session overview](https://docs.alpaca.markets/us/docs/5f36ea05-b1b4-5fd1-91b5-ef51db361a4b) · [Message fields](https://docs.alpaca.markets/us/docs/fix-messages)

| Provisioning item | Status |
| --- | --- |
| FIX test session | **Deferred.** Request FIX-specific test access from Alpaca and confirm addresses, transport security, any network restrictions, CompIDs, test accounts and authentication expectations. REST AuthX, REST API keys and paper credentials are separate. No credentials were requested or used for this inventory. |
| Certification | **Deferred.** The public profile does not specify a complete test script or sign-off procedure. Confirm the test environment, enabled instruments, operating schedule, reset and recovery agreement, mandatory scenarios, expected evidence and approval owner with Alpaca before a supervised session. |
| Local evidence | Installed synthetic frames check selected field and framing contracts. The offline peer plan below defines the next execution work. |

## Message matrix

Every message has BeginString (8) set to FIX.4.2 and uses BodyLength (9), MsgType (35), sequence number (34), CompIDs (49, 56), UTC SendingTime (52), and CheckSum (10). The table selects notable fields and conditions. The linked profile governs the full dictionary.

| MsgType | Flow | Important fields and behavior |
| --- | --- | --- |
| `A` Logon | Initiator and acknowledgement | Use 98=0 and 108=30 for the documented profile. Optional 141=Y resets both directions to 1. Establish the reset policy before testing. |
| `0` Heartbeat | Either direction | Echo tag 112 when answering a Test Request. It is absent from ordinary idle heartbeats. |
| `1` Test Request | Either direction | Tag 112 identifies the probe and its matching heartbeat. |
| `2` Resend Request | Either direction | Tags 7 and 16 carry the requested sequence range. Verify replay and gap-fill coverage with the peer. |
| `3` Session Reject | Recipient to sender | Tag 45 identifies the rejected sequence. Tags 371, 372, 373 and 58 can provide field, type and reason details. |
| `4` Sequence Reset | Sender to recipient | Tag 36 advances the incoming sequence. Tag 123 distinguishes gap fill from reset; the profile rejects a decrease. |
| `5` Logout | Either direction | Expect the confirming Logout and bound the wait for shutdown. |
| `D` New Order Single | Client to Alpaca | Account 1, ClOrdID 11 (up to 48 characters), 21=1, order type 40, side 54, symbol 55, TIF 59 and time 60. Use share or cash quantity (38/152) as applicable. Limit and stop prices (44/99) are conditional. Single-leg options and extended hours carry extra fields. |
| `AB` New Order Multileg | Client to Alpaca | FIX 4.2 session with FIX 4.4-style leg body. Parent ClOrdID up to 64 characters. Tag 555 counts two or more legs. Per-leg keys include 600, 608, 623, 624 and 654, plus option-specific terms when applicable. Parent side is omitted. |
| `8` Execution Report | Alpaca to client | Use 37 and 17 for order and execution identity. 150 is the event and 39 the resulting order state. Cumulative and remaining quantities are 14 and 151. Last fill quantity and price are 32 and 31 where supplied. The profile also describes cancel/correct transactions (20 and original execution reference 19) and per-leg correlation (654). |
| `F` Order Cancel Request | Client to Alpaca | Account, new ClOrdID, OrigClOrdID, original side and symbol, and transaction time. For multileg, use the underlying and the documented MLEG marker. A pending-cancel report may precede the terminal outcome. Also handle a direct Order Cancel Reject. |
| `G` Order Cancel/Replace Request | Client to Alpaca | Single-leg replace with a new ClOrdID, OrigClOrdID and original identifying fields. Modified terms include the relevant quantity or price. |
| `AC` Multileg Order Cancel/Replace | Client to Alpaca | Repeat the complete leg group, omit parent side, and preserve the original order reference. Observe pending replace and final outcomes. |
| `9` Order Cancel Reject | Alpaca to client | Account, current and original client IDs, OrderID, OrdStatus, and 434 identifying the rejected operation. Reason code and text are optional. |

The multileg sections also mention Business Message Reject code 9001 for invalid groups. It is outside the profile's supported-message table. Confirm the actual envelope and fields in the provisioned test profile. The single-leg replace table specifies 21=1, while its inline example uses 21=3. Treat the field table as the fixture contract and confirm the discrepancy with Alpaca. [Message specification](https://docs.alpaca.markets/us/docs/fix-messages)

## Haskell candidates

| Candidate | Assessment |
| --- | --- |
| `fixhs` 0.1.4 | Haskell parser and serializer with generated FIX 4.2 types. Its package metadata is from 2012, lists GHC 7.0.3 and older dependencies, and declares LGPL-2.1-only. The metadata does not establish a current build, session engine or Alpaca dictionary support. Defer adoption pending a modern-toolchain and license review. [Package metadata](https://hackage-content.haskell.org/package/fixhs-0.1.4) |
| `alphaheavy-quickfix` in `quickfix-hs` | Historical Haskell bindings to the native QuickFIX engine with generated FIX 4.2 types and a C++ bridge. The inspected commit is from 2014. Treat the binding, toolchain, native dependencies, dictionary extensions and callback lifetimes as separate validation work. [Pinned source](https://github.com/fastquant/quickfix-hs/tree/1f022163a90682703ed1587ba2e1d60d0364a9d3) |
| QuickFIX | Native engine candidate for an independent local peer. Its documented version coverage includes FIX 4.2. It is not a Haskell implementation. Pin and test an isolated peer and venue dictionary before dependency selection. [Upstream](https://github.com/quickfix/quickfix) |

The inventory adds no dependency on these candidates. A future selection needs reproducible builds, mixed-version dictionary coverage, replay and storage behavior, operational transport controls, and a license assessment.

## Offline peer plan

1. **Frame and session startup.** Use two local peer roles, fictional asymmetric CompIDs and a fixed UTC clock. Pin SOH framing, byte count and checksum. Future peer assertions should cover segmented and coalesced frames, bad length and checksum, reversed CompIDs, heartbeat interval, TestReqID correlation and bounded Logout. Keep the peers within a loopback-only namespace.
2. **Recovery.** Persist inbound and outbound next sequence numbers separately, inject a disconnect and a gap, and restart on the same stores. Assert the resend range, duplicate suppression, forward gap fill, rejection of a backward reset and recovery within a fixed simulated deadline. Test a fresh store and an explicitly agreed reset separately. [Session rehearsal #54](https://github.com/black-belt-badger/black-belt-badger/issues/54)
3. **Order and reporting.** Script accepted, partial, filled, canceled, replaced and rejected outcomes. Assert client and broker ID correlation, exact partial and cumulative quantities, duplicate execution handling and cancel rejection without a state regression. Extend separately to corrections and entitlement-gated multileg fields and leg-level reports.
4. **Evidence and release gate.** Capture bounded redacted traces with synthetic IDs, session state, sequence changes and expected versus actual outputs. Stop on any external destination, unexpected message or live credential input. Record the approved test agreement and provisioned test evidence before claiming any Alpaca interoperability or releasing an adapter.

The installed `broker-fix-profile-rehearsal` is a fixture check for a small subset of this plan. It inspects synthetic Logon, Test Request, Heartbeat and partial-fill Execution Report frames, including invalid framing controls. It opens no connection and submits no orders.
