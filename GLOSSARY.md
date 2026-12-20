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

**Operation**:
The work an **Actor** performs on a **Task** at one **Node** during a **Run**, from entering the **Node** to completing it. A **Node** returned to after a rejection gets a new **Operation**. The term comes from the Toyota Production System, where a process is the flow of the product and an operation is the work done on it.
_Avoid_: Visit, attempt, iteration, step

**Artifact**:
Something an **Operation** produces, such as a plan or review feedback, visible to later **Operations** in the same **Run**.
_Avoid_: Note, output, attachment

**Actor**:
The person or agent who completes an **Operation**.
_Avoid_: User, assignee

## Work

**Project**:
A named container that owns **Tasks**, with a default **Factory** for its **Runs**. Many **Projects** may share a **Factory**.
_Avoid_: Repo, workspace

**Task**:
A unit of work, owned by a **Project**, that **Runs** carry through a **Factory**.
_Avoid_: Ticket, issue, story
