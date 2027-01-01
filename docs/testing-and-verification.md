# Testing in the Haskell Software Factory

**Black Belt Badger · Research and design proposal · 1 January 2027**

Companion to the [Requirements Management design](requirements-management.md) and its [adversarial review](requirements-management-review.md). This research proposal records findings and suggested experiments. Adoption, changes to release criteria and implementation remain separate decisions.

## 1. The decision

Give **Testing and Verification** the same standing in BBB as **Requirements Management**. The first question on input is “What must a caller be able to rely on?” The last question on output is “What did this exact distribution demonstrate, and where does the evidence stop?” Keep the answer to both questions together on the existing requirement page.

A release should deliver working software and an inspectable account of its guarantees. During refinement, decide which observations would distinguish acceptable behavior from a plausible mistake. During verification, compare those expectations with the results from the actual artifact. If the observations reveal a missing decision, bring the smallest distinguishing case back to the owner.

**Start with one change.** Make the five calls inside one existing SEC/EDGAR Client example separately observable. Demonstrate that omitting the truncated-body case leaves a visible gap even when the enclosing example passes. Do this before commissioning a new framework, adding a CI job or asking every team to annotate every test.

### The two directions

| Input and owner | What to decide before implementation | Evidence to return |
|---|---|---|
| Stakeholder need | Which user task matters and how could it fail? | An independent caller completes the task, predicts an adverse case and explains the limits. |
| Product or package promise | Which observable outcome is required or forbidden? | An acceptance example at the public boundary and a counterexample that distinguishes competing readings. |
| Interface or protocol | Which peer, representation and failure semantics matter? | Consumer and provider contract examples, actual encoding or decoding, and a real boundary check when the claim depends on it. |
| Component behavior | Which state transitions, effects or invariants matter? | Model traces replayed against the component, deterministic failures and observable effects. |
| Local rule | What must always hold for a value or function? | Examples, properties and, where useful, a checked refinement with stated assumptions. |
| Delivery constraint | Which build, dependency or environment is promised? | Evidence from the selected package, installed consumer or named deployment. |

This takes the pairing of **verification and validation** from the [V-model](https://ops.fhwa.dot.gov/seits/sections/section3/3_2.html) and the feedback economics from the [test pyramid](https://martinfowler.com/articles/practical-test-pyramid.html). Use the pairing during each change. A requirement can need several observations. A single observation can support several requirements. [NASA’s traceability guidance](https://swehb.nasa.gov/spaces/SWEHBVD/pages/102695427/SWE-052%2B-%2BBidirectional%2BTraceability) is useful for this relationship. BBB can implement it with Git, existing manifests and a small Haskell comparison.

## 2. What is already working

[BBB’s mandate](https://github.com/black-belt-badger/black-belt-badger/issues/2) assigns the shared method to BBB and concrete behavior to each project. The [requirements design](https://github.com/black-belt-badger/black-belt-badger/blob/main/docs/requirements-management.md) and [adversarial review](https://github.com/black-belt-badger/black-belt-badger/blob/main/docs/requirements-management-review.md) establish independent witnesses, limits and generated views. The [pilot coverage decision](https://github.com/black-belt-badger/black-belt-badger/issues/68) already asks for both a source inventory and a behavior inventory. Build on that agreement.

The early design mentions 25 library requirements. The [approved amendments](https://github.com/black-belt-badger/black-belt-badger/issues/67#issuecomment-8237293983) and [released trio](https://github.com/black-belt-badger/black-belt-badger/issues/167#issuecomment-8286691036) are a better baseline for implementation. I examined the three released Git revisions and compared their actual registers.

| Release and pinned register | Requirement rows | Registered cases | Selected cases | Selected links | Cases linked to multiple rows |
|---|---:|---:|---:|---:|---:|
| [API 0.1.3.1](https://github.com/black-belt-badger/sec-edgar-api/blob/aa022d6cff73a2250be80a6c1919c3dc5517331f/design/requirements/requirements.tsv) | 22 | 248 | 69 | 75 | 5 |
| [Client 0.1.3.1](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/design/requirements/requirements.tsv) | 15 | 46 | 46 | 62 | 15 |
| [Original Demo 0.1.1.1](https://github.com/black-belt-badger/sec-edgar-demo/blob/2970dff91a2e07fe54f5db1de8ea733532b8848e/design/requirements/requirements.tsv) | 18 | 63 | 48 | 77 | 19 |
| **Total** | **55** | **357** | **163** | **214** | **39** |

There are **52 distinct IDs**. The API owns 19 library requirements and the Client 12. The Demo has 18, including checks on its own verification tools. Three caller duties appear in both library registers with local context. Keep the two occurrences distinguishable. A passing library test can illustrate a caller duty, but cannot certify that an application meets it.

**Method.** For each release I expanded the `Witness` column into tuples of repository, requirement ID with its recorded revision, group and case. I compared the complete multiset with the reverse expansion of `Selected witness for` in the [API](https://github.com/black-belt-badger/sec-edgar-api/blob/aa022d6cff73a2250be80a6c1919c3dc5517331f/design/evidence/cases.tsv), [Client](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/design/evidence/cases.tsv) and [Demo](https://github.com/black-belt-badger/sec-edgar-demo/blob/2970dff91a2e07fe54f5db1de8ea733532b8848e/design/evidence/cases.tsv) case registers. I also compared the ordered IDs with each `derived/manifest.json`. All 214 links matched in both directions. All three ID lists matched. The remaining 194 case rows have no selected link in this field. Selection is a reviewed subset. Those 194 rows cannot be classified as missing tests from this comparison.

**Control.** Demo cases O00 through O14 occur in both `origins` and `offline verifier`. In a scratch copy of the reverse relation I replaced the two selected `origins/O05` links with `offline verifier/O05`. Total counts and a comparison omitting the group still matched. The full comparison reported two missing and two unexpected links, affecting DEMO-16.r1 and DEMO-17.r1. This validates the identity rule already used by the [Demo generator](https://github.com/black-belt-badger/sec-edgar-demo/blob/2970dff91a2e07fe54f5db1de8ea733532b8848e/scripts/derive.mjs#L123-L130). Retain the same group when recording runtime observations.

**What the counts mean.** These are static links. [BBB’s release review](https://github.com/black-belt-badger/black-belt-badger/issues/66#issuecomment-8286702487) separately reports 500 passing Hspec examples and four reader exercises. A case, a selected link, an Hspec example and a generated input each count something different. I did not rerun the released suites or evaluate every proof. The recommendation to retain the pilot layers is still with the maintainer.

## 3. The whole pyramid

Support all five scopes across the factory. For each obligation choose the cheapest test that can actually observe the relevant fault. Add a broader test when an assembly, representation, runtime or deployment can introduce a distinct failure. When assessing the whole portfolio, look for missing boundaries and excessive cost before comparing counts.

| Scope, from base to top | Haskell implementation | Distinct failure it should detect |
|---|---|---|
| **Unit and pure domain** | Named Hspec examples, QuickCheck properties, small finite enumerations. Exercise exported functions when possible. | Conversion before validation, off-by-one, normalization, loss of order or duplicates. |
| **Component** | Run the actual public operation with a scripted transport, virtual clock, in-memory store or pure interpreter. Assert value and effect trace. | A retry after cancellation, a discarded cause, a partial result, a hidden extra read. |
| **Contract and integration** | Independent wire examples, raw bytes and malformed payloads, loopback peers, real database or process boundaries where promised. | Shared encoder/decoder mistake, wrong status precedence, gzip truncation, transaction or resource lifetime errors. |
| **System and distribution** | Build both supported archive forms, consume public modules in a clean project, inspect the resolved dependency plan and run installed executables outside the source tree. | Undeclared dependency, private import, wrong package with the right version, missing installed data. |
| **End to end** | A small number of complete caller tasks against the shipped entry point. Capture exact outputs, exit, diagnostics, effects and failure behavior. Use a pseudo-terminal for interactive behavior. | Individually correct parts compose incorrectly, external behavior differs after installation, terminal or output failure is hidden. |

**Acceptance is a purpose.** A pure library can satisfy an acceptance example through a single public function. Its complete end-to-end journey might be a separate package importing the published API, reading real fixture bytes and obtaining a useful result. A terminal application needs an installed binary. A deployed service may need a real service boundary. A loopback peer gives reproducibility and leaves live provider behavior open. [Google’s testing chapter](https://abseil.io/resources/swe-book/html/ch11.html) separates scope from resource size, and [Vocke’s treatment of acceptance](https://martinfowler.com/articles/practical-test-pyramid.html#AcceptanceTestsDoYourFeaturesWorkCorrectly) explains why acceptance can occur at several scopes.

Keep four other dimensions separate from scope.

- **Technique** includes example, generated property, state machine, differential or metamorphic comparison, golden bytes, fault injection and mutation. A property can drive an installed program.
- **Evidence kind** includes an owner decision, refinement proof, bounded model result, implementation replay, runtime observation and human validation. Each answers a different question.
- **Execution environment** records process, filesystem, loopback, database, external provider and hardware dependencies. A fast in-process HTTP test and a socket test can have different blind spots.
- **Cadence** covers local feedback, pull request, landed revision, scheduled exploration, candidate, published release and deployment. The same test can run in more than one context.

The [EARS syntax](https://alistairmavin.com/ears/) expresses the obligation. [Liquid Haskell](https://eric.seidel.io/pub/realworldliquid-haskell14.pdf) checks a predicate on the definition under its assumptions. [Quint and TLC](https://quint.sh/docs/model-checkers) explore a specified model within recorded bounds. A [replay driver](https://quint.sh/docs/model-based-testing) tests whether the implementation agrees on chosen traces. An Hspec assertion observes a specific execution. Keep all five answers visible. A length invariant can survive a permutation. A model over decoded values can miss a byte-level parser failure.

## 4. Three worked investigations

### A. A parser that quietly became more permissive

**API-03.r1.** A caller relies on rejection of malformed company identifiers. The library treats the entire raw input as significant. In [BBB experiment #119](https://github.com/black-belt-badger/black-belt-badger/issues/119), trimming whitespace before validation passed all 61 examples at the earlier pin. Three independent observations caught it. The published implementation was correct.

The [0.1.3.1 test](https://github.com/black-belt-badger/sec-edgar-api/blob/aa022d6cff73a2250be80a6c1919c3dc5517331f/test/FilingsSpec.hs#L50-L59) now explicitly rejects leading, internal and trailing whitespace, including all three original inputs. The [requirement page](https://github.com/black-belt-badger/sec-edgar-api/blob/aa022d6cff73a2250be80a6c1919c3dc5517331f/derived/developer/API-03.r1.md) selects four representative model cases. The new parser regression deserves its own runtime link. Do not silently repurpose similarly named ticker cases.

**Design implication.** Keep the literal adverse input alongside the positive neighbor. Add a generated property that starts with a valid identifier, inserts whitespace at a chosen position and requires rejection of the whole input. Preserve the position during shrinking. An accepted-value round trip alone permits a parser that accepts far too much or rejects everything.

### B. The first implementation pilot

**CLIENT-12.r1.** A good filing index permits the text request. An invalid index must stop retrieval. A later failure must retain its cause. [One Hspec item](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/test/ReadFilingSpec.hs#L206-L219) executes five variants. The [retrieval guide](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/design/retrieval/README.md) associates the item with several model observations.

| Runtime variant | Observation after the call completes | Existing model connection |
|---|---|---|
| Partial index, HTTP 206 | Validation failure, only the index GET | Additional runtime boundary |
| Unrelated index, HTTP 200 | Validation failure, only the index GET | R17 |
| Text request returns 403 | Preserve the HTTP cause, two GETs | R19 |
| Text request returns 206 | Validation failure, two GETs | Additional runtime boundary |
| Text request returns 200 with a byte removed | Validation failure, two GETs | R20 |

An Hspec formatter sees the enclosing item. Deleting the last tuple could leave its name and success unchanged. That is a proposed negative control, not a reported defect. Either turn each variant into a named `it` with a stable key or have a test helper emit an observation after the expected error and the completed request trace have both been checked. **Prefer five named examples for this first trial.** No new public library API is necessary.

Run the original, remove only the R20 input in a disposable copy, then restore it. Require a precise missing-R20 report with R19 intact. Next arrange a wrong status expectation and require a behavioral mismatch, then a truncated result file and require an incomplete run. Keep both additional runtime cases even though the model mapping is partial.

The [installed consumer](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/design/requirements/README.md#L96-L106) checks blank identity and local ticker interpretation. It sends no GET. A passing installation cannot establish installed complete-submission retrieval. Preserve the [private injection boundary](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/design/requirements/support.tsv#L2-L7). Only add a broader caller test when the public interface and a controlled environment can support it.

### C. From a bounded example to an end-user task

**CLIENT-08.r1 and CLIENT-09.r1.** The [existing history tests](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/test/FilingHistorySpec.hs#L62-L154) already do something unusually valuable. R03 advertises 017, 001, 017. All succeed and the result preserves repetitions. R07 makes 001 return 404 after 017 succeeds. The exact filename and cause must reach the caller. No partial rows may escape and the second 017 must never start. R08 covers a malformed file and R09 covers cancellation.

The [model](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/design/retrieval/README.md#L9-L35) handles up to three history descriptors. Extend the *runtime* domain with QuickCheck. Generate lengths including zero, one, three and more than three, repeated descriptors and overlapping rows. For each nonempty generated list choose or enumerate failure positions by occurrence. The same filename can succeed once and fail later.

~~~haskell
-- Independent expectation for a file failure at zero-based index i.
-- The generator guarantees 0 <= i < length files.
expectedGets :: a -> [a] -> Int -> [a]
expectedGets root files i = root : take (i + 1) files
~~~

Compare the full observed GET sequence, exact error constructor, name and cause. Test root failure separately. For success, compare the complete list with recent rows followed by the batches in supplied order. For cancellation, require the exception and the applicable pacing behavior. Avoid catching cancellation as a normal domain error. Shrink the history while keeping a valid failure position and, where relevant, a later descriptor that would reveal forbidden continuation. Use [QuickCheck coverage checks](https://hackage-content.haskell.org/package/QuickCheck-2.15.0.1/docs/Test-QuickCheck.html#v:checkCoverage) for long lists, duplicates, interior failures and repeated failing names. Save the minimal input, seed, size, generator and package versions.

**DEMO-06.r1 is a separate user task.** The [original Demo](https://github.com/black-belt-badger/sec-edgar-demo/blob/2970dff91a2e07fe54f5db1de8ea733532b8848e/README.md) summarizes recent rows. Its success cannot prove historical retrieval. Its [installed checks](https://github.com/black-belt-badger/sec-edgar-demo/blob/2970dff91a2e07fe54f5db1de8ea733532b8848e/ci/VerifyInstall.hs#L418-L452) and [output tests](https://github.com/black-belt-badger/sec-edgar-demo/blob/2970dff91a2e07fe54f5db1de8ea733532b8848e/ci/terminal/Main.hs#L72-L83) are the right place to check installed data, exact bytes, empty input, broken pipe and full device. Its keyboard behavior needs a terminal. The separate Brick Demo repository remains outside this pilot.

The [packaged fixture](https://github.com/black-belt-badger/sec-edgar-demo/blob/2970dff91a2e07fe54f5db1de8ea733532b8848e/fixtures/submissions.json) contains two 10-K rows in descending date order. The [reader exercise](https://github.com/black-belt-badger/sec-edgar-api/issues/77#issuecomment-8286564718) also tried reversing the arrays. Keep that insight in a permanent check. I compared four deliberately wrong transformations on symbolic rows. For the proposed sample, preserve the two original rows and append a synthetic 2026 8-K. The benchmark expectation is the literal source sequence 2025, 2024, 2026.

| Wrong transformation | Original two rows expose it | New three rows expose it | Distinguishing orders among six permutations |
|---|---|---|---:|
| Sort ascending by date | Yes | Yes | 5 |
| Sort descending by date | No | Yes | 5 |
| Reverse the input | Yes | Yes | 6 |
| Keep only 10-K | No | Yes | 6 |

This was a small data experiment. It did not mutate the released executable. Use all six permutations at the inexpensive projection boundary. Run one deliberately mixed order in a disposable installed copy with a hand-written expected output, checking stdout, stderr and exit code. Keep the original data integrity check before altering the copy. A user should be able to tell the difference between no rows and bad input.

## 5. The smallest useful Haskell design

Keep the existing requirement rows, source ownership, case registers and generated views. Add a **verification plan** for the selected runtime observations and a **run record** for what actually happened. Generate the release view from them. The plan is reviewed alongside the requirement. The runner must not discover the expected set solely from the tests it happens to execute. Otherwise deleting a test also deletes the evidence that it is missing.

### Identity and ownership

| Record | Contents | Authority |
|---|---|---|
| Promise | Local repository, recorded ID and revision, owner, source or decision, trigger, required response, forbidden outcome, scope and limit | Existing authored requirement and decision history |
| Planned observation | Stable check and variant IDs, links to one or more clauses, optional model case, expected observation and review source, scope, required execution contexts, applicability and reason | Owning project, reviewed independently of implementation |
| Run | Run and attempt ID, exact source and artifact identity, input and fixture digests, compiler, plan, test binary, relevant configuration, start and completion, process result and log locator | Existing CI or release driver |
| Observation | Run ID, stable check and variant, context, actual value or bounded trace and digest, assertion outcome, exception or minimized failure, duration | Hspec adapter, model driver, consumer or process verifier |
| Decision | Supported, contradicted or unresolved scope, explicit exclusions, owner, rationale, date and supersession | Derived support summary plus separate human decision |

Use a local key for each check even when it has no model counterpart. Keep model case identity as a separate optional link. A related case, a selected witness, an executed assertion and a passing proof are different relations. Descriptive Hspec names and line numbers help navigation but are fragile keys. An internal regression can point to a design rule, bug or verifier obligation. Avoid inventing a public requirement for every helper.

~~~haskell
-- Design sketch for the comparison core. No production dependency.
data Scope = Unit | Component | Integration | System | EndToEnd
data Outcome = Passed | Mismatch | Pending | DidNotRun | RunnerError

data CaseKey = CaseKey Repo Group CaseId
data CheckKey = CheckKey Repo Suite CheckId Variant
data Expected = Expected CheckKey Context
-- One row per required execution, with a separate relation to promises.
-- A case referenced by five promises still needs one execution per context.
~~~

**A concrete example.** The planned Client check might be `complete.text.truncated-200` with scope `Component`, fixture digest, `CLIENT-12.r1`, model link `retrieval/R20`, profile `checkout/ghc-9.10.3/scripted`, two expected starts and a validation error. Its observed record needs the actual starts, error classification and terminal assertion result. A review claim about a real connection requires its own context. Never label an injected transport as a socket.

### How to collect results

1. **Keep Hspec discovery.** On the first project, give every selected variant a stable visible key. A test-only [formatter](https://hspec.github.io/extending-hspec-formatter.html) can collect `ItemDone`, path and outcome using [hspec-api](https://hackage-content.haskell.org/package/hspec-api). Register through a discovery hook if the locked version supports it. Keep ordinary local output available. A separately built observer should accept the same schema from plain IO, PTY and model drivers.
2. **Control selection.** Inspect the pinned driver's [options](https://hspec.github.io/options.html). Where supported, use `--ignore-dot-hspec` and `--fail-on=empty,focused,pending`, control inherited Hspec environment options, and reject dry runs or unintended filters as full evidence. A narrow developer run is useful if labeled partial. Record the selected tests and final exit. A green build with execution disabled supplies no run.
3. **Record completion honestly.** Emit one completed observation after all relevant assertions. A property needs its final QuickCheck result, distribution and replay details. A loop needs stable variant events or separate items. Keep output per process and per attempt. Flush failures and require an explicit end record. A crash, timeout or failing teardown prevents a complete pass.
4. **Compare structured data.** Use a small pure Haskell function over maps of expected and observed keys with multiplicities. Diagnose duplicates before reducing to a map. Reject a result from another digest, build profile or test binary. Group failures by affected promises. Preserve a minimal counterexample and one healthy neighbor.
5. **Publish two views.** The developer view shows each expected observation, actual outcome, evidence path, exclusions and open gaps. The reader view answers a concrete consumer question with one worked example and a boundary. Generate both from the same relations. Keep final commit, archive hashes and final CI receipts outside the artifact they identify, as the [existing evidence guide](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/design/evidence/README.md) already requires.

The [Stack test command](https://docs.haskellstack.org/en/stable/commands/test_command/) and [Cabal test-suite interface](https://cabal.readthedocs.io/en/stable/cabal-package-description-file.html#test-suites) remain the build entry points. Run the existing suite first. In the pilot, measure the adapter on the default locked profile before adding it elsewhere. Keep the existing compiler checks, supported distributions and archive consumers. A new test-only dependency can affect a source distribution's solve, so verify all supported plans before committing it.

### Deciding what the evidence supports

| Condition | Report | Consequence for the affected promise |
|---|---|---|
| All required observations match the right context and the run closes cleanly | Supported in the named scope | Present the exact boundary and evidence. |
| A valid observation violates the accepted expectation | Contradicted | Preserve it even if other checks pass. Repair the code or seek an explicit owner decision. |
| A planned variant, run completion or required context is absent | Missing or incomplete | Identify the precise gap. A passing neighbor cannot fill it. |
| Inputs, witness semantics, environment or tested artifact differ | Stale or wrong context | Retain historical evidence and renew only the affected claim where existing policy permits. |
| The runner failed, skipped or timed out | Failed to run or skipped | Investigate the harness separately. A broken runner is inconclusive about product behavior. |
| A deliberate fault survives or a control fails for the wrong reason | Adequacy unresolved | Inspect the oracle, equivalence and scope. Do not claim a product failure from a surviving mutant alone. |
| A check legitimately does not apply | Out of scope, with owner and reason | Keep it visible. A caller duty remains a caller duty. |

Aggregate with care. An unresolved contradiction stays visible even when an obligation also has missing evidence. If two alternative witnesses are genuinely interchangeable, approve that choice in the plan. Otherwise require every selected check in each specified context. Report retries separately. A later pass after a flaky failure needs triage. Distinguish the automated recommendation from the maintainer’s release decision. [NASA’s results guidance](https://swehb.nasa.gov/spaces/SWEHBVD/pages/102695451/SWE-068%2B-%2BEvaluate%2BTest%2BResults) provides a useful reference for baseline, configuration and discrepancy records.

## 6. Which tools earn a place

| Problem | Default or experiment | Why and where it stops |
|---|---|---|
| Concrete behavior and laws | Keep [Hspec with QuickCheck](https://hspec.github.io/quickcheck.html). | Existing skills and Hpack setup transfer. The [original QuickCheck work](https://www.cs.tufts.edu/~nr/cs257/archive/john-hughes/quick.pdf) makes generator design central. `cover` reports a distribution. `checkCoverage` can fail statistically. Keep exact boundary tests even with many generated values. |
| Stateful protocols | Reuse existing Quint/TLC scenarios. Trial [quickcheck-lockstep](https://hackage-content.haskell.org/package/quickcheck-lockstep) or [quickcheck-state-machine](https://github.com/stevana/quickcheck-state-machine) for a changing stateful API. | Lockstep compares a sequence of observed responses with a reference model. Start with a simple prefix oracle for history. Pay for a state-machine library when preconditions, handles or concurrent histories justify it. |
| Concurrency and time | Start with scripted clocks, barriers and controlled cancellation. Evaluate [Déjà Fu](https://hackage-content.haskell.org/package/dejafu) or [io-sim](https://github.com/IntersectMBO/io-sim) for schedule-sensitive failures. | Cost includes adapting effects to the harness. Preserve real IO checks for OS behavior, socket cleanup and resource lifetime. Save a reproducible schedule and its bounds. |
| Adapters | Use [Servant's testing patterns](https://docs.servant.dev/en/latest/cookbook/testing/Testing.html), raw WAI requests and loopback tests where appropriate. Use [testcontainers-hs](https://github.com/testcontainers/testcontainers-hs) for an actual database if a project has one. | A generated client may share the same mistaken schema. Include independently supplied bytes. A scripted database cannot establish transaction isolation, migration or restart behavior. Avoid infrastructure that the product never uses. |
| Packaging and consumers | Reuse [BBB verification tools](https://github.com/black-belt-badger/haskell-verification-tools) including `archive-inventory`, `cabal-origin`, `quint-tlc` and `interactive-process`. | File identity, resolved dependencies and process outcomes are separate. A pipe cannot stand in for a terminal. The [joint consumer](https://github.com/black-belt-badger/black-belt-badger/tree/main/checks/joint) is a precedent with its own historical pins. |
| Test adequacy | Begin with targeted semantic faults. Evaluate [FitSpec](https://hackage-content.haskell.org/package/fitspec) for pure function properties and the [Sydtest mutation plugin](https://hackage-content.haskell.org/package/sydtest-mutation-plugin-0.6.0.0) on a separate profile. | FitSpec varies functions against properties. The Sydtest plugin instruments source. Version 0.6.0.0 requires GHC ≥ 9.12. BBB’s [default profile](https://github.com/black-belt-badger/sec-edgar-client/blob/005f5800d9f16eae47c968140477834530589830/stack.yaml) uses [GHC 9.10.3](https://www.stackage.org/lts-24.67). Test a 9.12.x lane separately. The [Hspec bridge](https://hackage-content.haskell.org/package/sydtest-hspec) alone establishes no compatibility with this mutation workflow. |
| Code reach and resource use | [GHC HPC](https://downloads.haskell.org/ghc/latest/docs/users_guide/profiling.html#observing-code-coverage) for unexercised expressions and alternatives. [tasty-bench](https://hackage-content.haskell.org/package/tasty-bench) or an existing benchmark for controlled comparisons. | Use separate builds for coverage and timing. Force the intended amount of evaluation in lazy code. Keep full workload latency and memory measurements separate from microbenchmarks. |

These are applicability recommendations. I did not perform a full dependency solve or compile the optional tools. Preserve [BBB’s Stack-first policy](https://github.com/black-belt-badger/black-belt-badger/issues/27), current release pins and public runtime dependencies. [BBB #17](https://github.com/black-belt-badger/black-belt-badger/issues/17) is the vehicle for evaluating optional mutation support. [BBB #18](https://github.com/black-belt-badger/black-belt-badger/issues/18) is the natural place for the short agent examples.

### Quality requirements travel through the same path

An input such as “low latency” is unfinished. Agree the workload, input sizes, hardware, concurrency, warm-up, sampling window, statistic, threshold and treatment of errors first. Then compare a repeatable baseline and candidate under the same conditions. Report uncertainty. Shared hosted runners are poor grounds for a hard fine-grained timing promise. The same discipline applies to bounded memory, maximum reads, cancellation latency and recovery.

For recovery, name the interruption point and permitted observable state after restart. Check the pure transition, generated sequences and durable store separately. For a CLI, check accessible text, exit codes, stdout and stderr independently. For a library API, test compatibility by compiling a downstream caller against the supported versions. For an external provider, preserve dated recordings, bound the claim to that capture and use only separately authorized live checks. A successful provider observation expires with its context.

## 7. Independence in an agentic factory

Generate mechanical links, indexes and reports once. Keep independent judgment about the expected result. The Haskell [Drasil project](https://github.com/JacquesCarette/Drasil) shows how several views can share domain knowledge. If the same generator supplies both the implementation and every expected answer, agreement can preserve a mistaken interpretation.

1. **The owner and requirements reviewer** settle an example, an unwanted outcome and the ownership boundary. Freeze the expected result before showing the implementation to the independent test author. For existing software, distinguish reconstructed behavior from an approved promise.
2. **The implementer** owns the code and local checks. A second agent can derive a distinguishing test from the decision and public contract alone. Record any overlap in context. Two agents reading the same solution provide limited independence.
3. **The verifier** runs the held-out case against the unmodified candidate first, then a targeted fault and an innocuous refactor. Verify the precise assertion that changed. Compilation failure, timeout or unrelated breakage is inconclusive. Keep a passing neighbor to test specificity.
4. **The maintainer** resolves disagreements. If the requirement was ambiguous, record the accepted revision and re-evaluate dependent promises. If the test was weak, repair the test and keep the requirement revision. If the environment was wrong, renew the run. Preserve all three histories separately.

There is evidence for taking this risk seriously. A [2026 preprint on LLM-generated tests](https://arxiv.org/abs/2607.05139) reports roughly 25% fault detection from independent generation versus 14% after seeing faulty code in its experiments. These are experimental figures from other tasks. They do not predict BBB results. [Inozemtseva and Holmes](https://www.cs.ubc.ca/~rtholmes/papers/icse_2014_inozemtseva.pdf) found only low-to-moderate association between coverage and mutation effectiveness after controlling suite size in five Java systems. The local CIK counterexample is the more direct reason to measure discrimination here.

## 8. Rollout and exit criteria

### Keep feedback fast

| Moment | What runs or changes |
|---|---|
| Refinement | Resolve the authority and ambiguity. Record one accepted and one forbidden outcome and identify the observable boundary. |
| Local work | Focused examples, small properties, one affected model replay or process check. Label a filtered run as partial. |
| Pull request | Keep required current lanes. Compare changed plans with actual observations and a healthy neighbor. Run the proposed comparison in report-only mode first. |
| Landed revision | Reconcile push evidence against the landed tree, dependency pins and actual build. Separate head, proposed merge and main. |
| Scheduled or risk-triggered | Longer generated histories, schedule exploration, mutation, performance or recovery where a distinct risk justifies them. Convert minimized failures into fast local regressions. |
| Candidate and publication | Verify exact archives, descriptor revision, origins, isolated install, a representative caller task and documentation. Verify published bytes separately after publication. |
| Deployment, when applicable | Compare the intended environment with a scoped observation of the running system. Production evidence is separate from build evidence. |

[The pilot cost record](https://github.com/black-belt-badger/sec-edgar-api/issues/77#issuecomment-8286682804) reports 133 CI jobs, 987 minutes 22 seconds of summed runner time and 14 hours 48 seconds of host elapsed time across two windows. These include build, publication, waiting and review. They do not measure the incremental cost of testing. Measure added work on the same pin and runner class, separating cold and warm setup, build, execution, reporting, critical path and human time. Run the comparison once per distinct evidence set. Keep compiler-specific tests where the compiler is part of the promise.

### Four proposed increments

| Order | Owner and deliverable | An observable exit |
|---|---|---|
| **1. Runtime identity** | SEC/EDGAR Client. Split or instrument the five variants under CLIENT-12. Preserve the existing cases and generated views. | Suppressing R20 leaves R19 intact and reports the missing observation. Duplicate events, a wrong profile and a truncated run are detected. A harmless description change preserves the stable check identity. |
| **2. Fault detection** | Client and API. Add the generated history property and expose the existing parser regression. | Detect stop-too-late, partial-success, lost-cause and trim-before-validate controls for the intended reasons. Demonstrate a passing original and keep the smallest useful witnesses. |
| **3. Installed acceptance** | Original Demo. Extend the disposable installed summary check. | The mixed-order fixture catches descending sort and filtering. Verify empty versus missing, broken pipe, correct package origin and no reliance on a checkout. Link the results to the reader question. |
| **4. Transfer** | BBB and a second adopter after the pilot decision. Share only the comparison core and adapter conventions that repeat. | Another package can use the scheme without SEC-specific types. Compare defects detected, false alarms, time to diagnose and maintenance cost against its existing workflow. |

An appropriate second case is the [already fixed Ollama API #128](https://github.com/black-belt-badger/ollama-api/issues/128). A missing message in a reply-bearing single response, an explicitly empty answer, a tool-only reply and a stream terminator after valid progress require different expectations. Exercise public decoding, chunk boundaries, a scripted Client and an archive consumer. A stochastic model is unnecessary for that protocol claim. Respect the separate [comparison](https://github.com/black-belt-badger/ollama-api/issues/175) and [adoption decision](https://github.com/black-belt-badger/ollama-api/issues/178).

**Decision rule.** Retain checks that find a distinct consequential fault or reduce repeated diagnosis at an acceptable cost. Simplify checks that duplicate the same observation. Stop adding infrastructure when it reports only counts. Keep individual surviving faults and false alarms visible, along with missing, stale and contradicted obligations. Compare old and new results on the same inputs.

**Definition of done for the first trial.** A reviewer can start from CLIENT-12.r1, find the exact R20 input, see the expected error and request trace, discover which build ran it and reproduce the result. Starting from a failed run, the same reviewer can reach the owning decision and distinguish a mistaken implementation from an omitted check. That is the symmetry worth standardizing.
