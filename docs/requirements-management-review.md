# How much process earns its place in a Haskell package?

**Research note · 29 December 2026 · [BBB #64](https://github.com/black-belt-badger/black-belt-badger/issues/64)**

**30 December 2026 decision pointer.** The maintainer subsequently selected SEC/EDGAR. In the history example below, “complete history” means successful traversal of the issuer’s advertised files. The trial and crossover comparison below describe the 29 December proposal. The four accepted decisions, including the clarified record lifecycle and release gate, govern the pilot. [Current decisions and status](https://github.com/black-belt-badger/black-belt-badger/issues/66)

A contributor changes an internal helper, moves a declaration, then discovers that a caller relied on the old behavior. How quickly can one maintainer tell which change broke the caller, reproduce the failure and ship a repair?

For this review, **Anarchitecture / Dev-as-ops** means one developer can try a design, break it, observe the consequences and operate the fix through GitHub and Hackage. The [BBB design under review](https://github.com/black-belt-badger/black-belt-badger/blob/628bb3179a3375540cfd44381caf4b13d72d3e70/docs/requirements-management.md) tries to make that work intelligible to the next reader. Its largest risk is making every experiment pay for the most demanding release claim.

**Recommendation for discussion.** Keep one example that distinguishes two readings of a public promise and a short record of the decision. Let package maintainers choose the checks that can expose the relevant mistake. Keep release evidence specific enough to identify the actual consumer. Defer the end-to-end trial until the package layout and ordinary verification commands settle. Start by trying to beat the existing issue, test and release record on one small change.

## Where speed helps and where a mistake persists

| Change | Cheapest useful feedback | What would justify more work? |
| --- | --- | --- |
| Move a helper or try a different representation on a branch | Run the nearest existing example. Revert or discard the experiment freely. | A moved public declaration can lose its documentation or attach a contract to its neighbor. Check that association where embedded contracts exist. |
| Change an observable promise | Put the old and new answer for one input in the issue or PR. Exercise the installed interface and a neighboring case that should survive. | Consumers can disagree even with an unchanged type. Identify who accepts the new meaning, the affected version line and one downstream caller. |
| Publish or repair a Hackage release | Rehearse the candidate and inspect what a clean consumer selects. Verify indexed bytes and the public documentation after publication. | A source mistake needs a corrected release. A metadata revision may suffice for a permissible dependency-bound correction. Preserve which one occurred. |

This trades cheap local failure against the cost of exporting a mistake. Hackage allows a candidate to be tried before the one-time upload of a version. The Package Versioning Policy helps communicate interface changes. A type-preserving change to an accepted integer range still needs an example to explain its consequences. GHC's work with downstream packages shows both the benefit of trying real callers and the maintenance burden of keeping that sample useful. One affected consumer is a reasonable starting point here. [Hackage uploads](https://hackage-content.haskell.org/upload) · [Haskell PVP](https://pvp.haskell.org/) · [GHC's head.hackage experience](https://ghc.gitlab.haskell.org/homepage/blog/20200611-head-hackage.html)

**The objection to moving fast.** One person can change a function, its tests and its documentation in one sitting and accidentally encode the same misconception three times. A contributor arriving six months later bears the cost. The cheapest challenge is to state the old and new observable results *before* inspecting the patch. Let the implementing agent try alternatives. Keep the decision about an incompatible public promise with the maintainer. An independent reader can dispute the interpretation even when the code passes.

**The objection to the full design.** If moving a helper forces edits in a model, a proof, generated diagrams and a second repository, the method itself has coupled a local decision to unrelated readers. Parnas's criterion of organizing modules around decisions likely to change applies to the factory too. Put the observable promise at the public boundary. Link the implementation-specific checks to it. A package should still be able to build, test and repair itself while the project site is unavailable. [Parnas on decomposition](https://www.cs.lafayette.edu/~gexia/cs301/resources/parnas.html)

## Three attempts to get the wrong answer from good records

### 1. Which API does this release use?

**Observed in public archives.** The top-level `sec-edgar-client.cabal` raised its API lower bound from 0.1.0.0 to 0.1.1.0. In the 0.1.1.0 archive, a second descriptor under `examples/downstream/` pins both libraries to 0.1.0.0. A search for the first Cabal file can pick the example. Both files describe real components. Neither tells us which dependency a particular run loaded. [Earlier package](https://hackage-content.haskell.org/package/sec-edgar-client-0.1.0.0/src/sec-edgar-client.cabal) · [Released package](https://hackage-content.haskell.org/package/sec-edgar-client-0.1.1.0/src/sec-edgar-client.cabal) · [Bundled example](https://hackage-content.haskell.org/package/sec-edgar-client-0.1.1.0/src/examples/downstream/filing-replay.cabal)

**Follow the promise.** The caller wants to distinguish an absent filing from an incomplete search. In the published fixture the root, file 001 and file 002 contain 2, 1 and 2 rows. Accession `0000829224-20-000001` occurs zero, zero and one times respectively. This review counted those rows directly. The recorded clean install used API and Client 0.1.1.0 and found the target. A missing file 002 and malformed columns each produced a named error with no partial result. Those runtime results come from the release record. The fixture establishes coverage of the files advertised by this root. [Original request](https://github.com/black-belt-badger/sec-edgar-client/issues/30) · [Packaged walkthrough](https://hackage-content.haskell.org/package/sec-edgar-client-0.1.1.0/src/manual/filing-history.md) · [Published consumer results](https://github.com/black-belt-badger/sec-edgar-client/issues/36#issuecomment-8196536446)

**Try to break the conclusion.** Imagine file 002 returns 404 and the caller receives the first three rows as a success. The types, dependency versions and happy-path counts could all agree. A single failure example discriminates between “return what we found” and “return a complete history or name the failed file.” That example belongs with the public operation even if the traversal moves to a different module.

**Consequence.** Give a dependency edge a caller, component and revision. Show the declared range, selected package and observed behavior separately. If a reader can already recover these from the release issue in minutes, a new graph has little to add for this question.

### 2. Can a version and an archive hash reconstruct the solve?

**Observed on Hackage.** For `aeson-2.3.2.0`, the descriptor inside the archive matched revision 0 byte for byte. Revision 1 adds QuickCheck 2.19 to the permitted series. The source archive stays fixed while the allowed dependency set grows. This makes a version-only answer ambiguous even when the source digest is right. It establishes a change in permitted choices. An actual selection still needs the build plan. [Revision history and hashes](https://hackage-content.haskell.org/package/aeson-2.3.2.0/revisions/) · [Cabal index state](https://cabal.readthedocs.io/en/stable/cabal-project-description-file.html#cfg-field-index-state)

| Download | SHA-256 observed |
| --- | --- |
| Source archive | `c30d187d60fb81b0f93f72442ee6b1abd2709fc3b5e3befcf4173f6b30983458` |
| Cabal revision 0 | `9d6c5c6288b90c63694ebd045f6ec244aa24eb264050adc0882ea447bc6de5e8` |
| Cabal revision 1 | `9adf079015348cf24eacbe1f474c549aa7ccb59a412a61997368bf87cb732c66` |

For a claim about a released build, retain the archive and selected descriptor digests, compiler, flags, index state and the relevant plan edges with installed unit evidence. Keep the Stack lock as evidence of its own build. A fresh solve answers what installs today. Store the old observation if the question is what ran then.

### 3. Which example goes first?

The [original README](https://github.com/black-belt-badger/black-belt-badger/blob/628bb3179a3375540cfd44381caf4b13d72d3e70/README.md) still named Hekate as the first trial when [Hekate #22](https://github.com/black-belt-badger/hekate/issues/22) already deferred that choice. Portable remains a useful worked example. Selection of a smaller repository for the first end-to-end pilot is open.

This is a live example of a stale summary. A perfectly deterministic rebuild of yesterday's inputs would have reproduced the old answer. Give changing decisions one owner and link to that record. Label a frozen view with its revision. A view advertised as current needs a way to notice that the owner moved on. For a single decision, removing the duplicate scheduling sentence may solve the problem more cheaply than automating synchronization.

## How far to take ES, CQRS and PP

### Event sourcing

The strongest case is a dispute across releases. An accepted amendment can precede its implementation by months, a fix can be backported, and an earlier demo can keep using the old behavior. GHC tracks acceptance and implementation separately. In six open-source projects studied by Rath and colleagues, only about 60% of commits on average linked to issues. That observation cautions against inferring decisions from commit messages alone. It gives no estimate for BBB. [GHC proposals](https://github.com/ghc-proposals/ghc-proposals) · [Traceability in the Wild](https://arxiv.org/abs/1804.02433)

The cost is maintaining enough history to rebuild the promised state. A study covering 19 event-sourced systems identified schema evolution and rebuilding projections as practical challenges. The study supplies failure modes to try, with no estimate of their frequency in a small Haskell library. [Overeem et al.](https://arxiv.org/abs/2104.01146)

Try reading an old decision after adding a new field such as the intended release line. If the original scope is unknowable, show that gap. Silently applying the latest default would rewrite the promise. A selective narrative and a checked-out Git snapshot are useful even when neither can replay the decisions. For a genuine [event-sourcing](https://martinfowler.com/eaaDev/EventSourcing.html) trial, pick one obligation, delete its current view and fold accepted decisions from an explicit starting point. Reconstruct the promise at two releases without reading today's summary. Try two amendments to the same predecessor on the same release line. Surface the conflict for the owner. A timestamp winner would conceal a disagreement.

Keep the decision as a small reviewed text change with a stable ID, scope, predecessor, responsible role and distinguishing input. Preserve the accepted wording at a Git permalink. A move of the defining function only changes its location. A withdrawal needs a reason and a reference to the old decision. Record implementation, publication and consumption independently. Replaying a record must never publish a package. If checking out a tag and reading its example answers every real question, stop there.

### Command Query Responsibility Segregation

A package author asks “may this input now succeed?” A downstream maintainer asks “which of my installed versions accepts it?” Different models for these questions can be useful. Each extra writable summary also creates another opportunity for drift. CQRS adds complexity even when both models share one store. [CQRS trade-offs](https://martinfowler.com/bliki/CQRS.html)

Start with an owner-reviewed change and a disposable table answering one repeated question. Cabal's short changelog fragments are a useful scale reference. Commit generated output when the diff helps a reviewer or a release needs a durable snapshot. For a bulky graph or Pages site, first try publishing from pinned inputs and retaining a compact manifest. Compare review time and missed changes with the proposed committed views. Delete a relationship, rebuild from an empty directory and check that the old edge disappears. A clean rebuild tests reproducibility. A separately derived example tests meaning. [Cabal contributor practice](https://github.com/haskell/cabal/blob/c98a97f1560e64d390acfa08ea395a23cef78581/CONTRIBUTING.md#L579-L604)

### Polyglot persistence

Git, GitHub Issues and Hackage already answer different questions. Their identifiers, retention and update rules differ. Multiple output formats alone say little about the need for another storage technology. A graph may earn its place when repeated questions span several independently pinned consumers. First answer one such question by scanning manifests, then measure how much a disposable index improves the answer and how quickly it can be rebuilt. [Polyglot persistence](https://martinfowler.com/bliki/PolyglotPersistence.html)

Try the handoff signed out, with the Actions artifact missing. GitHub requires sign-in for artifact downloads and defaults to 90 days of retention. Keep the small witness, outcome and rerun instructions in durable public text. A run URL helps investigation. A rerun today supplies a new observation. Keep a past failure visible after a successful retry and tie each verdict to its tested head or merge, event and attempt. [Artifact access and retention](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts) · [GitHub merge refs](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#how-the-merge-branch-affects-your-workflow)

## Can four checks agree and still be wrong?

Yes. Suppose a reader interprets “validate the integer” as validation of the value *after* narrowing it. A sentence, model, proof and test written from that premise can agree on the wrong input. Generate repetitive material such as indexes and navigation from one source. Preserve at least one independently chosen boundary case for a contested promise. Drasil demonstrates why sharing domain knowledge can prevent transcription drift. Independent descriptions also drift and cost time to reconcile. The reason to keep one is a distinct way to detect a consequential mistake. [Drasil](https://github.com/JacquesCarette/Drasil) · [BBB comparison question](https://github.com/black-belt-badger/black-belt-badger/issues/22)

| Technique | Strongest use here | How to challenge it |
| --- | --- | --- |
| EARS, a structured sentence about expected behavior | Expose the trigger, actor and response for a public call. | Ask a fresh reader for one accepted and one rejected input before showing code. A study of ten participants outside Haskell found completeness a recurring difficulty. Its results motivate the question but cannot establish a productivity gain here. [Ebrahimi Salari et al.](https://www.ipr.mdu.se/pdf_publications/7171.pdf) |
| Hspec and QuickCheck | Give a caller immediate feedback and keep a small failing example. | Exercise both sides of each boundary. Use `checkCoverage` to enforce intended coverage and retain the actual failing input as well as a seed. A generator can miss an entire class of faults. [QuickCheck](https://hackage-content.haskell.org/package/QuickCheck-2.15.0.1/docs/Test-QuickCheck.html#v:checkCoverage) |
| Quint | Explore interactions where order, retries or cancellation change the answer. | Record the checker, bounds and a reachable witness. Replay the same steps against Haskell. An unreachable success state can make a conditional invariant pass vacuously. [Quint model-based testing](https://github.com/quint-co/quint/blob/2cc1e378af2d6099e952de647182488c54e7d4be/docs/content/docs/model-based-testing.mdx) |
| Liquid Haskell | Establish a reusable invariant over a real definition beyond a finite sample. | Inspect the precise model of machine arithmetic and conversions. State what the solver assumed. The project's overflow example concerns addition, so it motivates auditing the conversion used here without settling it. [Library verification study](https://arxiv.org/abs/1401.6227) · [Arithmetic example](https://ucsd-progsys.github.io/liquidhaskell/blogposts/2017-03-20-arithmetic-overflows.lhs/) |

**The strongest objection to the Portable result is experimental.** The published comparison changed the inputs and the checking method together. Five existing examples missed a deliberately introduced narrowing fault. Ten observations compared with Quint exposed it at ±2⁶⁴. That establishes a missed case. The incremental value of Quint for this predicate remains unknown. [Reported experiment](https://github.com/black-belt-badger/hekate/issues/22)

If the contract experiment resumes, give each executable check the same original, losslessly encoded integers. Include ±2⁶⁴, both endpoints, immediate neighbors, zero and 2⁵³+1. Compare two direct regression examples, then boundary-focused properties, then the independent model. Score a proof separately by its exact theorem and assumptions. Hold back a one-sided endpoint error, a reject-all implementation, a schema-only change and a harmless refactor. The reject-all variant satisfies “every accepted value round-trips” unless acceptance is checked too. A harmless move should preserve the promise. Track surviving errors and false alarms. Equal results on these examples leave other inputs open. [FitSpec's Haskell mutation experiments](https://eprints.whiterose.ac.uk/id/eprint/118200/1/FitSpec.pdf)

## What would change the recommendation?

**Measure the cost at the point where work waits.** For one public package change the first PR attempt used 13 successful jobs. The interval from first job start to last finish was 12 min 15 s. Summed job durations were 129 min 19 s. The corresponding push used seven jobs, spanning 10 min 30 s and summing to 63 min 11 s. These are elapsed job times from GitHub. They exclude pre-start queue time, say nothing about billing, and cannot isolate the cost of requirements work. They show why adding even a small step to every matrix cell needs a reason. [PR jobs](https://api.github.com/repos/black-belt-badger/sec-edgar-client/actions/runs/52583082460/attempts/1/jobs) · [Push jobs](https://api.github.com/repos/black-belt-badger/sec-edgar-client/actions/runs/52586641911/attempts/1/jobs)

**Proposed trial after simplification.** Choose a small public package with a stable ordinary build, an offline caller, an owner and a real change with two plausible outcomes. Keep the existing supported compiler coverage. Time the following comparison locally before proposing any additional hosted job.

1. Give one reader the issue, diff, tests and release note. Give another the same evidence plus a compact generated view. Ask each for the old and new result, the consumer pin, one unsupported claim and the first example that would disprove their answer. Record an explicit unknown separately from a confident error. With one available maintainer, a fresh agent reading only public material can test discoverability. Label that result as an agent exercise.
2. Repeat on a second case with the assignments reversed. Include one stale consumer pin and one edit that preserves behavior. Record time to first correct answer, maintainer minutes spent updating records, time to repair stale evidence, and which errors each addition caught. Keep both cases small. Two trials inform a local choice and give little basis for an organization-wide mandate.
3. **Keep** a view that corrects a material mistake or repeatedly saves more reading time than its upkeep. **Simplify** when one witness and a release note give the same answer sooner. **Stop** an added check that repeatedly blocks harmless changes without finding a distinct defect. **Reconsider** a richer history or a second store when an actual backport or cross-package query defeats the simpler record. Publish the unfavorable result too.

The first useful outcome could be a shorter contribution path. When an agent proposes a change, a maintainer should be able to run the distinguishing example, disagree with the proposed interpretation and discard the experiment without synchronizing several repositories.

## Recheck the observations

These are read-only inspections of public files and job timestamps. They reproduce the counts and metadata comparison above. The release issue supplies the separate runtime evidence. Run in an empty scratch directory with Bash, curl, tar, jq and GNU core utilities.

```bash
set -euo pipefail
hackage=https://hackage-content.haskell.org/package
for version in 0.1.0.0 0.1.1.0; do
  pkg=sec-edgar-client-$version
  curl -fsSL "$hackage/$pkg/$pkg.tar.gz" -o "$pkg.tar.gz"
  tar -xOf "$pkg.tar.gz" "$pkg/sec-edgar-client.cabal" | grep 'sec-edgar-api >='
done
tar -xOf "$pkg.tar.gz" "$pkg/examples/downstream/filing-replay.cabal" | grep 'sec-edgar-'
fixture() { tar -xOf "$pkg.tar.gz" "$pkg/examples/responses/$1"; }
fixture submissions-history.json > root.json
jq '.filings.recent' root.json > recent.json
jq -r '.filings.files[].name' root.json
for file in CIK0000829224-submissions-00{1,2}.json; do
  fixture "$file" > "$file"
done
jq -s 'map(.accessionNumber | [length, (map(select(. == "0000829224-20-000001")) | length)])' \
  recent.json CIK0000829224-submissions-00{1,2}.json

pkg=aeson-2.3.2.0
curl -fsSL "$hackage/$pkg/$pkg.tar.gz" -o "$pkg.tar.gz"
for rev in 0 1; do
  curl -fsSL "$hackage/$pkg/revision/$rev.cabal" -o "r$rev.cabal"
done
tar -xOf "$pkg.tar.gz" "$pkg/aeson.cabal" | cmp - r0.cabal
sha256sum "$pkg.tar.gz" r0.cabal r1.cabal
grep 'QuickCheck .*2.14.3' r{0,1}.cabal

runs=https://api.github.com/repos/black-belt-badger/sec-edgar-client/actions/runs
for run in 52583082460 52586641911; do
  curl -fsSL "$runs/$run/attempts/1/jobs" | jq '
    select(.total_count == (.jobs | length)) |
    [.jobs[] | [.started_at, .completed_at] | map(fromdateiso8601)] |
    {jobs: length, span_seconds: ((map(.[1]) | max) - (map(.[0]) | min)),
     job_seconds: (map(.[1] - .[0]) | add)}'
done
```
