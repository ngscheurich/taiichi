# Taiichi

Taiichi assembles and runs software factories: configurable workflows that move units of software work through steps such as planning, implementation and review, performed by humans, agents or both.

## Factories

**Factory**:
A state machine of **Nodes** that defines how a **Task** moves from start to finish.
_Avoid_: Workflow, pipeline

**Factory Version**:
An unchangeable snapshot of a **Factory**'s definition, created each time the **Factory** is saved.
_Avoid_: Revision, snapshot

**Node**:
One step in a **Factory**, naming the **Nodes** that may follow it.
_Avoid_: State, stage, step, primitive, gate

**Outcome**:
The labelled result that selects which **Node** follows when a **Node** has more than one successor, such as `approved` or `rejected`.
_Avoid_: Decision, verdict

**Terminal Node**:
A **Node** with no successors; reaching one ends the **Run**.
_Avoid_: End state, final state

## Runs

**Run**:
One pass of exactly one **Task** through one **Factory Version**. A **Task** may have several **Runs**, including concurrent ones through different **Factories**. A **Run** ends completed or abandoned.
_Avoid_: Execution, job, instance

**Visit**:
One entry into a **Node** during a **Run**. A **Node** revisited after a rejection gets a new **Visit**.
_Avoid_: Attempt, iteration, step

**Artifact**:
Something a **Visit** produces, such as a plan or review feedback, visible to later **Visits** in the same **Run**.
_Avoid_: Note, output, attachment

**Actor**:
The person or agent who completes a **Visit**.
_Avoid_: User, assignee

## Work

**Project**:
A named container that owns **Tasks**, with a default **Factory** for its **Runs**. Many **Projects** may share a **Factory**.
_Avoid_: Repo, workspace

**Task**:
A unit of work, owned by a **Project**, that **Runs** carry through a **Factory**.
_Avoid_: Ticket, issue, story
