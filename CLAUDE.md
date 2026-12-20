# Repo Notes

docker-ingress-routing-daemon (DIRD) is a single bash daemon,
`docker-ingress-routing-daemon`, that modifies Docker Swarm's ingress mesh routing so that
service containers see each connection's true client source IP, purely through policy routing and
firewall (iptables) rules — with no reverse proxy and no change to the workload. `README.md`
documents the mechanism, options and limitations; read its "The solution" section before changing
the daemon.

- The daemon runs on **every** swarm node and plays two roles at once. For a node acting as a
  **load balancer**, it inhibits Docker Swarm's SNAT on incoming ingress traffic and adds a
  firewall rule that writes the node's `NODE_ID` into the IP TOS byte of packets bound for a
  service container. For a node **hosting service containers**, it watches for newly launched
  containers and installs, inside each container's network namespace, the firewall and policy
  routing rules that map the TOS value to a connection mark and route reverse-path traffic back to
  the originating load balancer. `NODE_ID` is the final byte of a node's ingress-network IP; the
  TOS byte holds 8 bits, so the model supports up to 256 load-balancer nodes.
- The script is organised as a few functions over a single event loop: `log()` (journald-aware
  when run under systemd), `quit()` (the `EXIT`/`TERM`/`INT` trap, which propagates the signal to
  the whole process group so child `nsenter`/`iptables` commands are torn down), `detect_ingress()`
  (finds the `ingress` network's subnet and gateway and confirms the `ingress_sbox` namespace is
  reachable), `route_ingress()` (the core: applies the mangle/CONNMARK rules, sysctls and
  per-load-balancer policy routing tables inside a service container's namespace), and `usage()`.
- The main loop scans pre-existing containers once (under `--preexisting`), then reads
  `docker events` and configures each service container as it starts. `shopt -s lastpipe` must stay
  set so that the `docker events | while read ...` loop runs in the main shell process, not a
  subshell: the loop keeps shell state across iterations and is terminated through the process group
  on exit.
- The daemon operates on other namespaces with `nsenter` (`--net=/var/run/docker/netns/...`) and
  edits live `iptables` and `ip rule`/`ip route` state, on the host and inside containers. It must
  run as root, and it changes no container's own filesystem — only kernel routing and firewall
  state. The companion `etc/systemd/system/dird.service` runs it with
  `--install --preexisting --iptables-wait --ingress-gateway-ips <node ingress IPs>`.
- Option arguments are comma-, space- or repetition-separated lists (`--ingress-gateway-ips`,
  `--services`, `--tcp-ports`, `--udp-ports`). Keep `usage()` and the option parser in step with
  each other, and with the README, whenever an option is added or changed.

## Installing and running

- DIRD is a single self-contained script; there is nothing to build. It runs, as root, on every
  swarm node — directly, or through `etc/systemd/system/dird.service`. The README covers the
  options and setup; the point for development is that the daemon edits live kernel firewall and
  routing state on whatever host it runs on.
- Try changes on a disposable swarm (see Testing), never first on a production node: a wrong rule
  can black-hole ingress traffic for every service on that node. `--uninstall` reverts the rules,
  and re-running `--install --preexisting` is idempotent — it skips containers it has already
  configured.

## Testing

DIRD is tested against real single- and multi-node Docker swarms running inside RunCVM VMs, so a
whole swarm — several "nodes", each a VM running its own `dockerd` — runs on one host. The harness
lives in `tests/swarm/`; its own README is the reference for the scenarios it runs and how to run
them.

- Requirements: a host with KVM (`/dev/kvm`) and RunCVM installed, i.e. the `runcvm` Docker runtime
  registered. Where neither is present the harness skips rather than fails, and any report says
  plainly what could not be tested there (e.g. "not tested: no KVM").
- The harness installs the **checked-out** daemon on every node — never a copy fetched from a
  branch such as `main`, so the code under test is what runs — forms a swarm, drives traffic from
  the host, and asserts the outcome. It removes every object it creates.
- The namespace-level lab in `tests/mss-mtu/` complements it: that lab proves the routing and MSS
  logic with network namespaces and no Docker; the swarm harness proves the same behaviour through
  Docker's real IPVS ingress mesh and across multiple nodes.

CI (`.github/workflows/ci.yml`) runs the swarm harness on amd64, on ready (non-draft) pull requests
and nightly, under nested KVM on GitHub's `ubuntu-24.04` runners, with a pinned published RunCVM
image installed. Draft pull requests run nothing. The same harness runs on any local KVM host that
has RunCVM installed.

Open each pull request as a draft, add its CI labels (e.g. `ci:all`), then mark it ready: a pull
request opened with a label starts two runs, and CI cancels one of them.

### Adding a test scenario

- **Log what explains a failure.** A failing run is debugged from its log alone: the swarm's VMs
  are gone afterwards and reproducing a failure is slow, sometimes impossible. So on a failed check
  or an expired wait, *before anything is torn down*, capture the state that explains it — the
  relevant nodes' `dockerd` logs, the swarm and service state, the service containers' logs, the
  daemon's own output, and, because DIRD's effect is routing, the `iptables` and `ip rule`/
  `ip route` state inside the container a failing check names. Capture a command's or a wait's
  actual output, not just "expected X, got Y".
- Tests must not download anything at run time beyond pulling (or mirroring) images: CI and sandbox
  networks may deny outbound access from inside a swarm container. Bake every dependency into the
  node and service images at build time, and honour a registry mirror where one is configured.
- Name every Docker object (container, network, volume, service) uniquely, and label it, so that
  concurrent runs do not collide and leftovers from an interrupted run can be found and removed;
  clean up on exit, whether the run passed or failed.
- Give every wait a deadline; never loop on a condition without a timeout and a clear failure
  message. Allow for RunCVM VMs taking tens of seconds to boot, and longer under software emulation.
- A scenario exits 0 to pass and non-zero to fail, and skips (logging a reason) when the host cannot
  run it. Assert on observable behaviour and, where it sharpens a failure, on the daemon's own
  effect.

## Language

Use British English spelling in docs, code comments, commit messages and PR descriptions
(e.g. "behaviour", "initialise", "licence" as a noun).

## Writing style: Simplified Technical English

Write `README.md`, and any files added under `docs/`, with the writing rules of ASD-STE100, the
Simplified Technical English standard. The aim is the least effort for the reader. Apply these rules to text that
you add or change. It is not necessary to rewrite other text in the same change.

- **One name for each thing.** Use the same name for an item each time. Do not use synonyms.
  For example, use "load-balancer node" and "service container" consistently. Use the full path
  of a file, such as `/usr/local/bin/docker-ingress-routing-daemon`, not "the daemon script".
- **Short sentences.** Write one idea in each sentence. Aim for 20 words or fewer in an
  instruction and 25 words or fewer in a description. These are targets, not limits. A
  sentence can be longer if it names many literal items, such as option values or file names.
  If a sentence is long for another reason, split it or use a list.
- **Parentheses and semicolons.** A parenthesis can hold a short phrase of about five words or
  fewer, such as an alias, a default or a value. It cannot hold a clause, a condition, an
  exception or a warning. The sentence must be complete and correct without it. Use semicolons
  only to separate the items of a short inline series that a colon introduces, where no item
  could be a sentence on its own. In all other cases, write a separate sentence or a list.
- **Short paragraphs.** Write one topic in each paragraph. Aim for six sentences or fewer.
- **Instructions and descriptions are different.**
  - An instruction tells the reader to do an action. Use the imperative: "Add `--install`."
  - A description gives a fact. Use a statement: "The daemon inhibits the SNAT rule."
  - Do not write a description as an instruction.
- **Required, forbidden and not necessary are different.** Use the correct form:
  - required: "Run the daemon on every node.";
  - forbidden: "Do not edit the ingress rules by hand.";
  - not necessary: "It is not necessary to change the application."
  - Do not use "Do not …" for an action that is only not necessary.
- **One action in each step.** In a procedure, write one action in each numbered step. If two
  actions must occur at the same time, put them in one step.
- **Active voice and concrete verbs.** Write who or what does the action: "The daemon removes the
  SNAT rule", not "the SNAT rule is removed". Use verbs such as "run", "set", "remove"
  and "start". Do not use vague verbs such as "handle", "deal with" or "proceed".
- **Condition first.** Put a condition before the action: "If a node is a load balancer, the
  daemon marks the TOS byte."
- **Warnings.** Start a warning with the instruction, then give the reason.
- **Articles.** Keep "the", "a" and "an". Do not remove them to make a sentence shorter.
- **Technical names.** Names of commands, files, options, variables and products are
  permitted. Put them in code format where they are literal text.

Do not use the ASD-STE100 dictionary of approved words. Use normal technical English words,
but give each word only one meaning in a document.

## Writing code and commit comments

Code comments and commit messages must **strictly** describe the current code's behaviour as
if the current code had been the intended end-state all along — never as a diff against, or a
retelling of the journey from, what came before. Strictly avoid narrative about: previous/prior
behaviour ("used to do X", "the old version had Y", "no longer Z"); the process that produced
the change ("refactored to...", "switched from...to...", "fixed a bug where..."); or things
tested/verified along the way ("confirmed live", "tested via...", "verified that..."). None of
that describes what the code *is* — it describes how it got there, and it rots the moment the
prior state is no longer live in anyone's head.

The **only** exception: documenting a specific edge case the current code depends on, where
*without* that documentation there's a real risk a future change silently regresses it — e.g. a
non-obvious kernel/iptables/Docker quirk, an ordering requirement, or an external contract the code
must keep satisfying. Even then, phrase it as a property of the current code ("X must happen
before Y, because Z" / "must stay a `<foo>` because the caller assumes..."), not as an account of
the bug that revealed it or how it was fixed.

This applies everywhere — inline code comments, doc comments, docs, and commit messages alike.
See "Commit messages" below for the specific, narrower case of branch-provenance/lineage
narrative. Testing done for a change belongs in its pull request description, not in the code
or the commit message.

Scope: this repo only — other repos have their own conventions; don't apply this rule there,
and don't edit their docs when sweeping this one.

## Repo scope: reference only this repo's own files

Docs, code comments and commit messages here should reference only files within this repo —
never a file that happens to exist elsewhere in the workspace (another checked-out repo, a
sibling directory, a scratch or plan file), whatever it is. If something relevant lives outside
this repo, incorporate the point that's actually relevant here directly, in this repo's own
words, rather than gesturing at such non-repo files. Public upstream projects (Docker, moby,
iproute2, iptables, RunCVM) may be named, with a URL where useful.

## Sweep for violations of the rules above before committing

Before committing non-trivial work, and always before a branch is merged to `main`, run a
compliance sweep of the changed files against the rules above: British English; the
Simplified Technical English rules, for `README.md` and `docs/`; no narrative history in docs
or comments; reference only this repo's own files; PR descriptions and commit messages clear and
self-contained, i.e. understandable by a reader who has only the
repository and the pull request (not the conversation, plan or branch history that produced
them).

Use disposable Haiku subagents, parallelised by area if appropriate, to read full files into
their context and judge them by a direct semantic reading — not grep/rg keyword search, which
misses paraphrased narrative and can only catch an external reference whose name is already
known in advance — then submit only a compact findings report (file:line, the text, which
rule, a one-line reason). Reserve a stronger model for adjudicating findings the sweep flags
as uncertain. Exclude vendored, generated and binary content.

- **Sweep `main` separately.** Violations already on `main`, in files a branch never touches,
  are fixed in their own small pull request rather than folded into an unrelated branch.
- **Where the fixes land.** Gather sweep fixes into one dedicated commit (per branch), rather
  than distributing each fix to the commit that introduced it.

## Commit authorship

Every commit's **Author** must be the real human contributor — never
`Claude <noreply@anthropic.com>`. Credit Claude via a `Co-Authored-By:` trailer instead, and
add no other Claude-related trailers or links: in particular, no `Claude-Session:` trailer
(a session link is meaningless to anyone else reading the history). In a
fresh environment, check `git config user.name` and `user.email` before the first commit, and
ask for the contributor's identity if it isn't set to it. Fix an unpushed bad-author commit
with `git commit --amend --author=...`; never rewrite one that's already shared without
explicit sign-off.

## Commit messages

Keep commit messages that land on `main` focused on the current change's *why* — not the
branch's own process history. Drop provenance/lineage narrative that becomes stale or
unreachable once the source branch is deleted, e.g. "Originally authored on `<branch>` (commit
`<hash>`)" or "Rebased directly onto main, reconciling with...". A `Raw-History:` trailer (see
below) is for genuine squash-rewrites, where it points at the one place the discarded pre-squash
history survives; a straight rebase that keeps each commit's own message and hash needs no such
trailer, since nothing is being discarded.

Format: a subject line of at most about 72 characters, in the imperative or as a
`<component>: <summary>` (e.g. `docker-ingress-routing-daemon: ...`, `tests: ...`); a blank line; a body
wrapped at 72 columns explaining what the change does and why, with user-visible options and
behaviour stated explicitly.

Pull request descriptions, unlike commit messages, are not hard-wrapped: write each paragraph
and list item as a single line. GitHub renders a line break within a paragraph or list item in
a description as a visible break, so wrapped text displays as ragged, broken lines.

A pull request's test steps go in one `bash` code block, which can be copied and run as a
whole. Announce each step with `echo`, and after each command whose outcome matters, `echo`
its exit status alongside the status expected, e.g.
`echo "=== second run exit status: $? (expect 1)"`, so that the output makes sense when pasted
back. Don't use `set -e`: chain with `&&` each step that is meaningless or unsafe after an
earlier one fails (e.g. a test run after its setup), and leave independent steps unchained, so
they run regardless.

A pull request may be raised while its tests are still running. Its description then says which
results are pending; as they come in, record them there, and push any fixes they call for to
the branch.

## Merging to `main`

`main` takes only clean commits. Every pull request lands by squash merge, with a commit
message written for `main` (not GitHub's default concatenation of the branch's commit
subjects), its subject ending in the pull request's number (e.g. `(#60)`). Before merging a
branch with more than one commit, preserve its history with a tag,
`git tag raw/<branch> origin/<branch> && git push origin raw/<branch>`, and end the squash
message with a trailer citing it:
```
Raw-History: raw/<branch> (<original-tip-short-hash>)
```

Once the changes in a pull request whose branch has more than one commit are complete (its
tests may still be running), its description ends with a "Squash commit message" section, for
use when it is squash-merged. The section
holds the subject and body in a fenced block, which keeps the body's 72-column wrapping. They
follow the rules in "Commit messages", with the subject ending in the pull request's number
(e.g. `(#60)`) as GitHub's own squash subjects do, and the body ending with the
`Raw-History:` trailer for the branch's tip and any `Co-Authored-By:` trailers. The message
describes the pull request's final diff against its base, not the branch's commits one by
one, and is updated whenever the branch changes.

### Stacked pull requests

When one pull request's branch is based on another's, update the dependent branch by merging
the base branch into it, not by rebasing, while both are open. Once the base lands on `main`,
merge `main` into the dependent branch (the squashed content is identical, so this resolves
cleanly) and retarget its pull request to `main`; its squash then contains only its own
change.

## Checking whether a branch already landed

Before concluding a **multi-commit** branch is unmerged, check for the `Raw-History:` trailer
— a squash-merged branch won't show up via a plain `git diff` or
`git merge-base --is-ancestor` check:

```sh
git log origin/main --format='%H %s' | while read hash subject; do
  raw=$(git show -s --format='%B' "$hash" | grep -oP 'Raw-History:\s*\K.*')
  [ -n "$raw" ] && echo "$hash  $subject  ::  $raw"
done
```

A single-commit branch carries no trailer; check whether its content is already on `main`.

## Messaging other Claude sessions

Messages between Claude sessions (e.g. one testing on another host) are fire-and-forget: a
successful send does not show that the message arrived, and a recipient otherwise replies only
once it has finished the work the message asks for, which may take hours. To tell a lost
message from one still being worked on:

- **Sending.** Give each message a first line that identifies it (e.g. "PR #44 swarm test on
  the L1"), and ask the recipient to acknowledge receipt immediately, before acting on the rest
  of the message. This includes a message reporting results, so that its sender knows they
  arrived; only an acknowledgement itself asks for none.
- **Receiving.** When a message asks for an acknowledgement, send it first, before any other
  work on the message: name the message by its first line, and say whether you will act on it,
  and if not, why. Then do the work, and send the results as a separate message.
- **No acknowledgement.** Where none arrives by the recipient's next reply, or within a few
  minutes of a recipient that is idle, treat the message as lost and send it again, saying it
  is a resend. A recipient that receives the same message twice acknowledges and acts on it
  once.
