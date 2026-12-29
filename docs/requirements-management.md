# Requirements Management

**Proposed design.** A reader should be able to ask “What did we promise at this revision, what did we observe, and which questions remain open?” BBB owns the shared design. Each project owns its requirements and release decisions. Hekate #22 supplies a worked example. The library experiment is deferred. Selection of a smaller repository for the first end-to-end trial remains open. See the [adversarial review](requirements-management-review.md) for the comparison with existing practice. [Software Factory mandate](https://github.com/black-belt-badger/black-belt-badger/issues/2) · [Portable pilot](https://github.com/black-belt-badger/hekate/issues/22)

## Write the obligation where it is owned

Begin with a human goal, a concrete example and a borderline case. Ask the owner to predict the result. Record the decision, its scope and a stable requirement ID. An agent can propose wording and explore counterexamples. The owner resolves competing meanings. Preserve earlier decisions, including withdrawal or supersession, so a reader can recover the promise that applied at a previous release. A source edit alone supplies no evidence that a proposal was accepted. [Role and delegation policy work](https://github.com/black-belt-badger/black-belt-badger/issues/6)

For the Hekate pilot, the defining Haskell module holds the EARS sentence and ID beside the hand-written Quint definition in a marked Haddock block, the Liquid Haskell refinement, and the Haskell definition. Extract the tagged EARS text and Quint module verbatim. Check declaration ownership as well as ID uniqueness: moving an intact contract to the next function changes what it describes. Where one model covers several requirements, preserve the individual obligation and witness for each ID.

| Perspective | What its evidence establishes |
|---|---|
| EARS and the owner's decision | The agreed observable obligation, including its trigger and scope. |
| Quint | Which outcomes the model allows, under the recorded bounds and assumptions. Keep a reachable witness and a failing control. |
| Liquid Haskell | The refinement checked on the actual definition, with solver version, trusted conversions and outstanding obligations. |
| Hspec, QuickCheck and observed runs | What the public implementation did for named examples, generated inputs or a particular interaction. Preserve the original input, configuration and reproducible witness. |
| Checked-in infrastructure | The configuration declared for the selected environment. Observed deployment behavior needs separate evidence. |

At a candidate revision, compare the answers to the **same question**. Record any counterexample and which checks detected it. A missing proof, stale result and observed contradiction have different meanings. A release claiming agreement needs same-revision evidence and resolution of known contradictions. An independently derived boundary case can expose a mistake shared by several green checks.

## History and read models

The design draws on event sourcing, CQRS and polyglot persistence. **History** preserves explicit decisions and which earlier requirement revision each supersedes. **CQRS** puts changes through the owning requirement, implementation or configuration. Traceability tables, diagrams and Pages answer questions by projecting these sources and their evidence. **Polyglot persistence** allows the same history to support different representations, from a Git-tracked index to a queryable graph. The pilot can use Git, decision records and manifests without provisioning a journal or graph database.

| Owner | Inputs and versioned output |
|---|---|
| Repository | Regenerate `derived/repo/` from source, selected configuration, generator pins and scoped evidence. For each requirement record its ID, decision reference, owning declaration, input digest, check result and evidence locator. Include applicable formal extracts, generated documentation and diagrams. |
| Project | Pin member repository revisions and their evidence manifests in the project-owner repository. Generate `derived/project/` from those pins and link back to each member's detail. Keep libraries, simple demos and TUIs distinct. Publish the verified landed project revision to its Pages site. |
| Downstream application | Pin dependencies and document the application's own use of their interfaces. Link to the corresponding upstream project revision. A private application's topology and traces stay within its own publication boundary. |

Commit generated views with a regeneration command. CI stages a clean rebuild and compares content, including deleted files. Mark missing or obsolete evidence explicitly. A skipped check cannot inherit a prior success. Use content digests for source inputs and put the enclosing commit identity in the external receipt or consuming project's pin, avoiding a file that would have to contain its own commit hash. A diagram or rendered document can point to original evidence. Its agreement with another output of the same generator adds no independent check. [PlantUML](https://github.com/black-belt-badger/haskell-verification-tools/issues/15) · [C4](https://github.com/black-belt-badger/haskell-verification-tools/issues/16) · [Hekate adoption](https://github.com/black-belt-badger/hekate/issues/63)

## Worked change · Hekate Portable

**Recorded baseline.** Let B = 9,007,199,254,740,991. At Hekate revision `d3514a7`, the implementation accepts the original arbitrary-precision integer in the inclusive interval [−B, B], then converts it to the internal representation. The pilot proposes **HK-PORT-01** for acceptance and **HK-PORT-02** for reading back exactly the original integer on success. A separate disposable experiment moved narrowing before validation. Both +2⁶⁴ and −2⁶⁴ then passed as zero. The five existing examples still passed, while the independent Quint comparison detected both disagreements across ten observations. The experiment reported neither a Liquid Haskell proof nor a full release build. [Pinned implementation and schema](https://github.com/black-belt-badger/hekate/blob/d3514a7db9d3cca29e6c64786544ecc51ba29cb0/packages/hekate-shared/src/Hekate/Contract.hs#L24-L54) · [Recorded negative control](https://github.com/black-belt-badger/hekate/issues/22)

**Illustrative decision.** Suppose the owner decides to reserve the single value +B for future use. HK-PORT-01 now promises −B ≤ n < B. HK-PORT-02 still applies to every accepted value. This is a hypothetical compatibility change for this walkthrough. Hekate #22 preserves the actual public behavior. The labels A and B′ below identify example requirement revisions, not Git commits or published releases.

| Original input | Revision A | Revision B′ | Why keep this case? |
|---|---|---|---|
| −9,007,199,254,740,991 | Accept, return the input | Accept, return the input | Catches accidentally making both endpoints exclusive. |
| +9,007,199,254,740,990 | Accept, return the input | Accept, return the input | Checks the new largest accepted value and round trip. |
| +9,007,199,254,740,991 | Accept, return the input | Reject | Smallest distinguishing positive input for this decision. |
| +2⁶⁴ and −2⁶⁴ | Reject each | Reject each | Keeps the previously discovered conversion fault observable. |

1. **Record the change.** Retain HK-PORT-01, record the accepted decision superseding A, its owner and the +B witness. Change the EARS upper bound in the owning source. HK-PORT-02 keeps its identity and wording. Record that its accepted domain has changed.
2. **Expose the disagreement.** With only the obligation updated, the model and public function still accept +B. A fresh comparison against B′ reports that counterexample. An A proof or test receipt is stale for B′. Include the advertised numeric schema in the impact check: the pinned implementation also publishes an inclusive maximum.
3. **Reconcile independently.** Adjust the model, implementation and advertised schema to express the accepted decision. Check the original integer before conversion. Re-extract the marked definitions, run the four witness rows through the public interface using lossless integer inputs, exercise both sides with QuickCheck and check the refinement. Record assumptions or an open proof gap. A weakened round-trip check could pass merely because fewer inputs succeed.
4. **Regenerate the repository view.** The row for HK-PORT-01 now points to the new declaration and decision, lists +B as rejected and links the fresh model and implementation observations. State the actual proof status separately. The HK-PORT-02 row retains its promise and points to results for the revised domain. Commit the regenerated index and extracts beside the source change. Checking out the earlier inputs must reproduce A's view.
5. **Advance the project pin.** A project manifest still pinned to the old Hekate revision continues to display A, even after the library lands B′. In a separate project change, advance that member pin and evidence digest. The generated project diff now shows the changed upper endpoint, affected requirement and link to Hekate's exact repository evidence. Keep demo pins independent. If a demo still consumes A, display that revision beside it. Once the project change lands and its rebuild passes, publish that project view to Pages. An application pinned to the old release continues to refer to A.

**Pilot exit question.** Can a reader recover both promises, explain the first distinguishing input, and identify exactly which revision a demo consumes? Compare the extra defects detected, proof coverage and verification cost with two inexpensive regression examples for ±2⁶⁴. Hekate #22 owns those experimental results. The suggested views and publication flow above are a design for adoption. [Pilot acceptance criteria](https://github.com/black-belt-badger/hekate/issues/22)
