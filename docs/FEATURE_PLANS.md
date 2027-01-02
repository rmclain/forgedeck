# Feature plans

Open a product's **Plans** tab and paste a feature brief (up to 250,000 characters; longer briefs are rejected, never truncated). **Create Plan** starts the configured coding agent to inspect the repository and propose tasks without implementing them. Alternatively, copy **Planning Instructions** to your web conversation and paste the returned JSON into **Import Plan**. Import does not call a model.

Review the proposed tasks, add notes, and untick work to defer. **Approve & Start Next Task** starts a fresh agent session for the first unfinished selected task. After it stops, use **Start Next Task** (on the plan row, the Next task, or in the open plan) to continue in a fresh session, or **Send to Open Terminal** to type a one-line handoff into the agent terminal already open. Each dispatch writes the task's full prompt to `dispatch/task-N.md`, and the one-line handoff points at it. Starting again creates a new run ID; reports from earlier runs are ignored. Stop an older task session before resuming it to avoid concurrent code edits. Execution advances to another task on its own only when **Continue automatically** is ticked on the plan: when a task's checkpoint reports completed and counts, ForgeDeck closes that task's terminal and starts the next task in a fresh session. A task that only needs a check from the person (`needs_check`) doesn't stop it. A blocked, paused, unreadable, or not-counted checkpoint stops it there.

## Editing the plan

While reviewing, and while the plan runs, the person can change its steps in the open plan. **Add Step** adds one of their own with a title and an optional scope; it is marked *Added by you* and gets the next unused ID. Each step not yet done has a menu with **Move Up**, **Move Down**, and **Remove Step**. Finished steps stay. Removing the last open step of a running plan finishes it. Every edit rewrites the task files, so the next dispatched task sees it, and Revise tells the agent which steps the person added so the new version keeps them. Edits never change the plan revision, so checkpoints already written still count.

## Keeping each task inside one context window

A task runs in its own session, so its context starts empty. What fills it is the task itself, so ForgeDeck keeps each session lean:

- The planning prompt asks for tasks that fit one agent session: one area of the code and a handful of files. Bigger work becomes more tasks.
- The task prompt tells the agent to search `brief.md` and logs instead of reading them whole, to send long build and test output to a log file and read only the summary and errors, and to update its checkpoint after each milestone.
- `decisions.md` keeps a short handoff per task (700 characters), with a pointer to the task's full checkpoint. Every task reads it, so it stays small as the plan grows.
- When a task won't fit (its context was compacted or is mostly used), the agent stops at a clean point and writes status `paused` with an exact `nextAction`. With **Continue automatically** on, ForgeDeck closes that terminal and starts the same task in a fresh session, which continues from the checkpoint. It does this up to 3 times per task (`PlanWorkspace.maxResumes`), then leaves the task to the person.
- On the current task's row, **Restart** closes its terminal and picks the task up again in a fresh session, for a session whose context is full. **Mark Done** counts the task as done when the person checked it themselves; the plan then goes on to the next task.
- **Needs your check** lists what finished tasks leave for the person, such as a self-test that needs an unlocked screen or a play test, with exactly what to do. The task's check command (Run Tests) still has to pass first. Tasks that wait on the same command share one row. **It Passed** settles them all; **It Failed** adds a step with what you saw, which runs before the later tasks. The plan finishes once every check is settled, and the queue goes on to the next plan meanwhile.

## Files and ownership

Each plan gets `.forgedeck/plans/<UUID>/` in the selected checkout:

- `brief.md`: the full original request, written by ForgeDeck.
- `proposal.json`: the agent's suggested plan, validated before import.
- `plan.json`: ForgeDeck's saved plan, choices and reported completion state.
- `tasks/task-<ID>.md`: task scope, acceptance criteria, essential feature summary, file references and review notes.
- `decisions.md`: app-owned handoff summaries and decisions imported from validated checkpoints.
- `dispatch/task-<ID>.json`: run ID, revision and dispatch time, written by ForgeDeck.
- `checkpoints/task-<ID>.json`: the latest agent report for that task.
- `history/task-<ID>-<timestamp>.json`: immutable copies of checkpoints observed by ForgeDeck.

The agent writes only proposals and checkpoints. ForgeDeck owns approved definitions. Tasks are ordered by dependency; acceptance criteria and dependencies live in each task's detail. Existing plans and legacy completion reports remain compatible. No portfolio schema change is required.

## Reporting contract

The injected task prompt instructs the agent to read its task and checkpoint, inspect actual code before resuming, and consult the full brief or earlier checkpoints only when necessary. It must report on starting, blocking, and stopping, using `working`, `blocked`, `paused`, `needs_check`, or `completed` status. `needs_check` means the work is finished and only a check the person has to do is left; `checkCommand` names the one command that settles it. Reports carry plan, revision, task and run IDs, changed files, checks and results, unverified criteria, blockers, and the next action.

A completed report advances progress only if it includes a summary and checks, and has no blockers or unverified criteria. These are **agent-reported results**, not independent verification. ForgeDeck does not execute the checks or prove that acceptance criteria were met. The plan review shows reported status, blockers, and next action.

The existing file watcher imports updates while an agent session runs, and reads once more when it exits. The overseer also checks every 5 seconds for each product with a task running, so a finished task is picked up even when another agent's session replaced the watch or the task ran quiet for a long time. Refresh reads them too. Invalid, oversized, stale, mismatched, or symlinked reports are ignored, and the plan row says why; with **Continue automatically** on, the overseer types what to fix into the task's terminal once. Text in a report that looks like a token (a task about secret handling often names patterns such as `TOKEN=`) is masked, and the report still counts. History preserves reports the app observed, not every intermediate write between polls. If an agent crashes without a checkpoint, no completion is inferred.

A task launch is a fresh session: it receives file references and reporting instructions instead of the original brief or the entire plan. Actual token use still depends on what the coding agent reads. Files are local to the repository and can be included by Git; apply the repository's normal policy for generated `.forgedeck` files.

## Starting a new project from a kickoff prompt

In **New Project**, choose **Paste a kickoff prompt** instead of **Describe the idea**. ForgeDeck makes the folder (and Git repository) and the product, then asks the chosen agent to turn the prompt into a feature plan, the same way the Plans tab does. There is no blueprint step: the plan's tasks cover the setup. The prompt is kept in full as the plan's brief (up to 250,000 characters); the README and the product's tagline get only its first line.

With **Suggest skills first** ticked (the default), the agent first suggests skills from the kickoff prompt and stops. The plan waits on the Plans tab under a Skills card: install the skills you want, then press **Start Planning**. That closes the skills session and starts a fresh one for the plan, so the installed skills load.
