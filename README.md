# Black Belt Badger

Black Belt Badger is the public home for **Requirements Management** across our projects. We are building a Software Factory and testing it in engineering work across BBB projects. Our aim is for another team to be able to replay a real decision, inspect the evidence and judge which practices to adopt. The [Requirements Management design](docs/requirements-management.md) traces a changed obligation from its source to the evidence a package user can inspect. The [adversarial review](docs/requirements-management-review.md) asks how much of that approach earns its place in a Haskell package. The [Testing and Verification research](docs/testing-and-verification.md) proposes linking requirements to executable evidence across the full test pyramid. [Software Factory mandate](https://github.com/black-belt-badger/black-belt-badger/issues/2) · [Project board](https://github.com/orgs/black-belt-badger/projects/21)

## Contributing

Use the [maintainer, delegation and review policy](docs/maintainer-policy.md) to decide what you can do within an assignment, who owns a change in direction, and what evidence to bring to a release decision.

[Replay a merge and a squash](workflow-replay/README.md) with `stack run workflow-replay`. The offline examples show why a closed issue can still be waiting for CI on the landed commit.

[Audit project cards](board-audit/README.md) against repository issues. Start with the synthetic offline example. The command can preview status changes and has no write mode.

[Register a run and hand it off](storage-audit/HANDOFF.md) before starting expensive work. Use the same procedure for a change and a local experiment. [Audit storage](storage-audit/README.md) without deleting anything.

[Check the Counter model](counter/README.md) with `./counter/verify.sh` to exercise the public Quint runner from a separate Stack project.

[Replay the joint archive consumer](checks/joint/README.md) to verify which Ollama and SEC/EDGAR archives an installed caller actually used.

## Start with a question that can change the answer

For each requirement, ask the owner for a goal, an example and a boundary case. Have an independent reader predict the boundary result before seeing the implementation. If two readings predict different outcomes, record the owner’s decision, the stable requirement ID, its scope and the revision it supersedes. An agent can propose wording, write a model and investigate a disagreement. A change to what was promised needs an explicit decision.

A project owns its contracts, code, tests and deployment configuration. BBB owns the shared method and decisions that span projects. The Hekate experiment proposes keeping an EARS sentence (a structured statement of expected behavior), its independently written Quint obligation, the Liquid Haskell refinement and the function together at the owning declaration. Extract the EARS index and Quint text from that revision. Review the theorem and its assumptions before interpreting a passing proof.

| Question a reader can ask | Evidence to show |
|---|---|
| What did we agree should happen? | The EARS obligation, decision owner, revision and example that distinguishes the competing readings. |
| What does the model allow? | A Quint property, its bounds, a reachable witness and a deliberately wrong case the check detects. |
| What was proved about the implementation? | The Liquid Haskell refinement on the actual function, with trusted conversions, assumptions and outstanding obligations. |
| What happened through the public interface? | An Hspec example, a reproducible QuickCheck counterexample or a trace from a named configuration. Infrastructure checked into the repository can establish the declared configuration. |

## How a change reaches its readers

**Event sourcing** suggests keeping the decision history. A reader should be able to recover the promise that applied to a particular release. **CQRS** separates changing that promise at its source from querying a read model such as a traceability table or diagram. **Polyglot persistence** lets different representations answer different questions from the same pinned evidence. The first experiment can use Git and manifests. A journal or query database can earn its place later through a concrete need.

- **Repository.** Version regenerated documentation, formal extracts, diagrams and their provenance under `derived/` in each pilot repository. Record the source inputs, configuration and generator version. Rebuild them in CI and surface stale evidence, deleted edges and unresolved disagreements.
- **Release.** Check navigation from the exact unpacked archive and from the anonymously hosted documentation. Family views and Pages are options for a later decision.
- **Downstream application.** Document the application’s own behavior and reference dependencies at the versions it consumes. A private application keeps its topology and traces within its own publication boundary.

The human reader is also a read model. An explanation can omit enough detail to be useful and still go stale. The *lens* analogy gives us a practical test: ask for a focused change, read back its effect, and exercise a neighboring behavior that should survive. Record which revision informed the reader’s prediction. If the meaning of “accepted” changes from “validated” to “durably recorded,” revisit the prediction even if the summary still looks the same.

In the [accepted SEC/EDGAR handoff](https://github.com/black-belt-badger/black-belt-badger/issues/70#issuecomment-8202899576), the next real pass tests its predecessor. The reader records a prediction before replay, then records detections, misses, repairs and cost. The pilot has yet to measure the benefit.

One proposed reader exercise is to give two people the same change, one with the source and one with the generated view. Before running it, ask each to predict a distinguishing result, name an assumption and say which observation would overturn the prediction. Record an explicit “unknown” separately from a confident wrong answer. Repeat after changing a dependency while leaving the summary text alone. This tests how well the documentation communicates the consequences of a change.

## Worked example · Hekate Portable

[Hekate #22](https://github.com/black-belt-badger/hekate/issues/22) defers the library experiment. SEC/EDGAR is the first pilot. Implementation waits for the current [SEC/EDGAR release decision](https://github.com/black-belt-badger/sec-edgar-client/issues/45) and [Ollama release decision](https://github.com/black-belt-badger/ollama-api/issues/167) to settle and for the selected release evidence to be pinned.

**Which integer did we validate?** Hekate accepts arbitrary-precision input and stores an accepted value in a narrower representation. The pilot proposes two obligations. **HK-PORT-01** accepts exactly the inclusive range from −9,007,199,254,740,991 to +9,007,199,254,740,991. **HK-PORT-02** says that reading back an accepted value returns the original integer. [Hekate #22](https://github.com/black-belt-badger/hekate/issues/22) · [Pinned implementation](https://github.com/black-belt-badger/hekate/blob/d3514a7db9d3cca29e6c64786544ecc51ba29cb0/packages/hekate-shared/src/Hekate/Contract.hs#L24-L54)

**What we know.** In a disposable experiment, validating *after* narrowing made both +2⁶⁴ and −2⁶⁴ come back as zero. The original implementation rejected both. Five existing examples passed on both versions. Comparing the implementations’ observations with the Quint predicate exposed the two disagreements. The experiment left the Liquid Haskell proof and full release verification open. [Pilot evidence and acceptance criteria](https://github.com/black-belt-badger/hekate/issues/22)

**What we plan to test.** In a disposable fixture, suppose the owner reserves only the largest *positive* value. The old positive endpoint must now be rejected, the negative endpoint must still succeed, and its round trip must still preserve the input. Ask a reader to predict those results. Compare the promise with the model, public function and advertised schema. Regenerate the repository view and show exactly which checks are fresh, stale or missing. A project pinned to the earlier revision should still show the old promise. Advance its pin and verify that the published view changes and the earlier view remains reproducible.

The pilot succeeds as research if a second reader can replay the case, explain the first disagreement and identify what remains unproved. We will compare useful faults found, reader accuracy and verification cost against adding two small regression tests. Wider adoption depends on what that comparison teaches us. [First worked example](https://github.com/black-belt-badger/hekate/issues/22)
