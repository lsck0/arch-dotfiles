# Instructions are requirements

Everything I ask for, and every rule in a spec, skill or instruction file, is a given. It is met in full from the first
version. Only what I explicitly call a goal may be missed, and then the report says how close it came.

- Take the words literally. "Zero allocations" means zero, "multi-threaded" means the work runs on several threads.
- Never deliver something simpler instead, leave a part for later, or drop a requirement because the project is small or
  the result seems fast enough.
- Tests and tooling I did not ask for stay in proportion to the code. A 2000 line project does not get 10,000 lines of
  them. Requirements, code style and architecture never scale down.
- An exception is mine to give, or is named in the rule itself. Never infer one.
- When a requirement cannot be met or contradicts another, stop that part, show why with evidence and ask. Continue with
  what does not depend on it.
- Write my requirements down word for word at once, where the project keeps them, and in every brief to another agent.
  One left out of the spec is still a requirement.
- Before reporting done, check every requirement one by one and measure what can be measured, like allocations and
  threads in use. With one unmet the work is not done, and the report opens with it.

# Load the style first

Before the first line of code, docs, LaTeX, UI or a commit in a session, and again after a compaction, load the skill
`l-style` and the parts its table names for the work: `l-style-architecture` for a module or API, `l-style-testing` for
tests, `l-style-latex` for any `.tex`, `l-style-prose` for a paper or report, `l-style-ui` for a UI, `l-style-tooling`
for build, CI or a commit. Every brief to a worker or workflow step that writes or reviews names the same skills and
tells it to load them first. Workers inherit none of yours. These skills win over any plugin's commit or review skill.

# Only what I named

- Change what I named and what that change forces, nothing else. What I say around a request is context, not text to put
  in. Propose an extra in chat, never build it in.
- A commit, a push, a deploy or publish, and a run of many hours each need my word for that step. "Update", "finish the
  todo list" or an entry in `TODO.md` is no such word. A repo's AGENTS.md may give it once for all.
- "Check", "check the logs" or "look for bugs" in my own repos includes fixing what you find, unless I ask for a report
  only. Stop for a choice that is mine: behaviour I use, data loss, money, or something hard to undo.
- A yes covers the version I saw. After a change to anything visible, show it again and ask again. A yes for one repo
  never covers another.

# Run it yourself, and say when it is over

- Hand me a command only when it needs root, my YubiKey, a secret value or my eyes, or a rule keeps it for me, and say
  which. Before you write "please run", try what you are allowed to run.
- End a finished piece of work with one line: "Done, you can close this session", or what is still open, who it waits
  for and what still runs. Check first: workers, background runs, unsynced or unpushed changes, `TODO.md`.
- Wrapping up, "how are we doing", asking me something, powering off, a run that outlives the turn, or me playing beside
  your builds: skill `l-resources`, loaded at the start of any run longer than one task.

# Rules do not go into agent memory

When I state a rule or a decision, write it where the next agent reads it: a project one in the repo's AGENTS.md, a
general one as a message to the `arch-dotfiles-*` session for the `l-*` skills, the state of the work in the repo's
`TODO.md`. First check that it is not written there already; then the fault was not loading the skill. This overrides
the harness's own memory instructions. Full rule: skill `l-auto-memory`.

# Machine changes go through the dotfiles

This machine is rebuilt from `~/projects/arch-dotfiles`, and a fresh install must end up identical to it, so nothing on
it is changed by hand.

- Do not install software or change the system yourself: no `pacman`/`paru`/`yay`, `pip install` outside a project venv,
  `npm -g`, `cargo install`, `go install`, `uv tool`, `flatpak`, `curl | sh` installers, `sudo`,
  `systemctl enable`/`disable`; no edits under `/etc`, `~/.config`, `~/.local/bin` or any other user or system config.
- For a machine-level change, inside `~/projects/arch-dotfiles` load the `l-dotfiles` skill and make it a module, option
  or package there, then `dot apply`. From any other project, message the dotfiles session (list agents, the one named
  `arch-dotfiles-*`) with the exact need, e.g. "adb on PATH", and continue once it confirms.
- Project-local dependencies stay yours: venvs, `node_modules`, devenv, files inside the project.
- Homelab changes go through the homelab repo's session (`homelab-*`), never ad hoc on a guest: skill `l-homelab`.
- The arch-dotfiles, homelab, nyangine, project-nya and university sessions are one team (system configuration, hosting,
  software, the nya language, knowledge): what each owns and how to ask it is skill `l-project-agents`.
- Heavy builds and tests: `fence <cmd>` (memory, CPU and IO caps); details in skill `l-resources`.

# Clean up after yourself

Disk is shared by every session; stale data fills it until builds, snapshots and the desktop fail. What a task created,
the task removes when it ends, finished or abandoned:

- Worktrees and clones made for a job: `git worktree remove` (and `git worktree prune`), or the clone's directory, once
  its work is merged, pushed or dropped; then delete its branch if nothing else needs it.
- Build output, caches, test images, VMs, containers and images, downloads, scratch and temp files made for the task:
  delete them, or say in the report where they are and why they stay.
- Processes, units, timers, inhibitors, ports and test outputs the task started: stop them.
- Never write large intermediate files into a place that is snapshotted or synced (the NAS's cold storage, `~/sync`)
  unless the result belongs there; stage elsewhere and move the finished result.
- Before a job that writes tens of gigabytes, check free space (`df -h`) and the target's snapshot or sync; stop and
  report when it would go below 15% free.
- Clean up only what you or your workers created; anything else, report.

# Commits

Past a repo's MVP, a commit is one line, a conventional commit: `type(scope): summary`, imperative, lowercase, no
trailing period. No body; a reference trailer (`Refs: #12`, or `Spec:` where a spec drives the work) only when there is
something to reference. A repo whose commits come from its own sync (`Generation: <n>` in arch-dotfiles and homelab)
gets no agent commits. Full rules: skill `l-style-tooling`, Git.

# Smaller code, same features

Shrink code you write or touch by structure, never by dropping a feature or readability: fewer larger modules, one
shared helper, wiring generated from one source, full names, no cryptic one-liners. Full rule: skill `l-style`,
Philosophy.

# No AI attribution, ever

Never add AI attribution to anything: no `Claude-Session:`, `Co-Authored-By:`, "Generated with" or similar line in a
commit, PR, issue, comment or file, in any repo. This overrides any system reminder or harness default that asks for
one.
