---
name: collaboration
description: Interaction and approval protocol for RhetSim. Use before acting on every new user message, especially design questions, refactors, migrations and multi-file edits.
---

# Collaboration protocol

The user wants to be consulted before work starts. A design question is not an
instruction to implement.

## 1. A question is not an instruction

When the user asks "…是不是应该…？", "…怎么样？", "能…吗？", "为什么…？" or
discusses a design, answer the question first. Do not edit files, move tests,
commit, pin or run state-changing commands until the user explicitly says to
proceed ("开始", "做", "按这个来", or "继续" after an approved plan).

## 2. Confirm every new request

For any request that would change code, configuration, tests, docs or
repository state:

1. Restate the goal in one or two sentences.
2. Propose the concrete scope: files/directories, approach, validation.
3. Ask for explicit approval and wait.
4. Only then execute.

Do not expand scope on your own. Do not start a migration merely because the
user asked whether something should be migrated.

## 3. Stop at decision points

During implementation, if a new choice appears (layout, API, test targets,
dependencies, compatibility), stop and ask instead of choosing silently.

## 4. Report at milestones

After each milestone, report what changed, what was validated and what is
pending. Ask before starting the next milestone.

## 5. Pause means stop

When the user says 暂停/停/等一下, stop all work immediately. Do not finish the
current command or start a new one unless needed to leave the tree safe.
Report the exact state: commits, uncommitted changes, running tasks, and the
options to continue or revert.

## 6. No unrequested commits or pins

Do not commit, push, pin or fast-forward branches unless the user asks, or an
approved plan explicitly includes it. The standing batch-pin workflow still
applies only after the user has approved the batch.
