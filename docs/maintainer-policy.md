# Maintainer decisions, delegation and independent review

BBB uses the same decision rules for human contributors and agents. The maintainer has final responsibility for the project and acts as Product Owner. An assigned contributor owns the engineering decisions needed to deliver the agreed outcome. An outside contributor can propose a change and open a PR. Authority to act for the project comes from the repository’s published working agreement or an assignment from its maintainer.

## Who decides?

| Situation | Decision owner and next action |
|---|---|
| A change fits the agreed requirement, compatibility policy and assignment | The contributor chooses the design, tests, refactoring and fixes. Carry the work through the authorized stopping point. Another implementation choice within those limits needs no new approval. |
| A routine change is ready to merge, or deploy to a lower environment | A delegate can decide and act when the working agreement or assignment covers that action and target. Check the current revision, required reviews, checks and environment rules. A repository can give standing authority for a class of changes. |
| A change alters product direction, priority, a public guarantee or supported compatibility | Bring the trade-off and affected users to the maintainer. Published compatibility commitments bind everyone, including the maintainer. A deliberate break needs an explicit product decision and the applicable versioning, migration and communication steps. |
| A release is ready for publication or promotion to a higher environment | The maintainer makes the go, hold or rollback decision from a current summary. Record the artifact digest, target and decision on the release issue. A delegate may execute the approved action on those inputs. |

Each repository names its maintainer role or contact route and identifies its lower and higher environments where applicable. Contributors can use the owning issue to resolve a boundary that the local working agreement leaves open. Continue independent work within scope while that decision is pending.

## What delegation means

A delegation is a recorded “you can decide and do this.” Use an ordinary issue comment or a standing rule in the contributor guide. Say who may act, what outcome and actions they own, which repository or environment they cover, the constraints, and when the authority ends. Completion of a named task can be the expiry. Record any extension, narrowing or revocation at the same location. Before an action such as merge or deployment, check the latest decision there. After expiry or revocation, further action needs current authority.

## Independent review and the decision summary

An independent reviewer is a person or fresh agent who did not author the change under review. Work from the requirement and pinned inputs, form a prediction, then inspect the change and challenge a plausible failure. Use the repository’s review rules. Record the reviewer role, commit, relevant dependency or artifact pins, scope, checks and outcomes, outstanding risks, and a technical verdict with a link to evidence. If inputs change, identify and recheck affected conclusions and record which evidence still applies.

Agents can consume the detailed evidence and resolve engineering findings themselves. For a business or operational decision, the factory prepares a short human-readable summary on the owning issue. Lead with the decision needed and the recommended action. Give the user-visible change, exact candidate and target, compatibility impact, review and check results, what is still unknown, and the consequence of holding or rolling back. Link the detailed receipts. Refresh the summary if the candidate, target or material evidence changes. A passing technical verdict supplies evidence for the person or delegate who owns the next action.

## Worked example

A maintainer writes on a CLI issue, “The assigned agent may fix truncated output, choose the implementation and merge after independent review and passing CI. Preserve successful output bytes and supported compiler versions. This authority ends at merge or withdrawal.”

The agent chooses where to flush output. A fresh reviewer compares the successful transcript byte for byte and confirms that a closed output pipe produces the expected failure. The reviewer records a pass for revision A and links both results. A later edit to error handling produces revision B. The agent obtains a fresh verdict covering that edit and green checks on B, confirms the assignment is current, and merges without asking the maintainer to choose the fix. If the assignment expired before merge, the delegate would take the ready PR back to the maintainer.

The release summary now reads, “Publish the patch candidate to Hackage. Successful output is byte-identical. Closed-pipe failures are now reported. The supported compiler checks passed. Holding keeps the old failure mode available to users.” The actual summary includes the landed revision, candidate version, archive digest, installed-package check and review links. The maintainer can decide from that summary. Publication proceeds on the recorded candidate after approval.

## Adopting this policy

Add a link from the normal contributor entry point and state the local authority in plain language. For example, “Follow the [BBB maintainer policy](https://github.com/black-belt-badger/black-belt-badger/blob/main/docs/maintainer-policy.md). The maintainer records assignments on the owning issue. An assigned agent may fix, test and open a PR. The issue states who may merge. Publication requires the maintainer’s release decision.” Adapt that example to the repository’s existing approvals and environment rules.
