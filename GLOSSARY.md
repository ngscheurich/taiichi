# Taiichi

Taiichi assembles and runs software factories: configurable workflows that move units of software work through steps such as planning, implementation, and review, performed by humans, agents, or both. Its vocabulary borrows from the Toyota Production System and the manufacturing shop floor.

## Factories

**Factory**:
A state machine of **Stations** that defines how a **Task** moves from start to finish.
_Avoid_: Workflow, pipeline

**Routing**:
The part of a **Factory**'s definition that lays out its **Stations**: where a **Task** starts and which **Station** may follow each one. Later parts of a definition sit alongside it.
_Avoid_: Graph, flow

**Factory Version**:
An unchangeable snapshot of a **Factory**'s definition, created each time the **Factory** is saved.
_Avoid_: Routing Revision, revision, snapshot

**Station**:
One point in a **Factory** where an **Operation** is performed, naming the **Stations** that may follow it.
_Avoid_: Node, state, stage, step, primitive, gate

**Disposition**:
The labeled decision that selects which **Station** follows when a **Station** has more than one successor, such as `approved` or `rejected`.
_Avoid_: Outcome, decision, verdict

**Rework**:
A **Disposition** that sends the **Task** back to an earlier **Station**: one that every route to the current **Station** passes through. Choosing it requires an **Artifact** saying why.
_Avoid_: Rejection, retry, loop

**Final Station**:
A **Station** with no successors; reaching one completes the **Run**.
_Avoid_: Terminal Node, end state, final state

## Runs

**Run**:
One pass of exactly one **Task** through one **Factory Version**. A **Task** may have several **Runs**, including concurrent ones through different **Factories**. A **Run** ends completed or scrapped.
_Avoid_: Execution, job, instance, work order, process

**Scrapped**:
The end of a **Run** that an **Operator** gave up on before it reached a **Final Station**.
_Avoid_: Abandoned, canceled

**Operation**:
The work an **Operator** performs on a **Task** at one **Station** during a **Run**, from arriving at the **Station** to completing it. A **Station** returned to through **Rework** gets a new **Operation**. In the Toyota Production System, a process is the flow of the product and an operation is the work done on it.
_Avoid_: Visit, attempt, iteration, step

**Artifact**:
Something an **Operation** produces, such as a plan or review feedback, visible to later **Operations** in the same **Run**.
_Avoid_: Note, output, attachment

**Operator**:
The person or **Agent** who completes an **Operation**.
_Avoid_: Actor, user, assignee

**Agent**:
An AI **Operator** defined in a **Factory**, which performs the **Operations** at every **Station** that names it. A **Station** that names no **Agent** is performed by a person.
_Avoid_: Bot, worker, assistant

**Activity**:
One thing an **Agent** did during an **Operation**, shown so that people can follow its work: a message, a tool call, or the denial of one.
_Avoid_: Log, event, trace, step

**Andon**:
A stop of a **Run** at a **Station** because its **Agent** could not complete the **Operation**. The **Operation** stays open until a person retries the **Agent**, completes it themselves, or scraps the **Run**. The word is Japanese for a paper lantern. In the Toyota Production System, an andon is the signal board a worker lights, often by pulling a cord, to stop the line when something goes wrong so that people come to fix the problem at its source instead of passing a defect along. Here an **Agent** that stops lights the signal, and the **Run** waits for a person.
_Avoid_: Failure, error, halt

**Inspection**:
A hold on an **Operation**, at a **Station** that asks for one, after its **Agent** submits its work. A person approves the work, edits and approves it, requests changes from the **Agent**, takes the **Operation** over, or scraps the **Run**. Unlike an **Andon**, nothing has gone wrong; the work is ready for a person.
_Avoid_: Review, approval, sign-off, gate

**Notification**:
A message that tells a person, who may not be watching, that a **Run** needs them or has completed. A **Run** needs a person when it arrives at a **Station** that a person performs, when an **Inspection** waits, and when an **Andon** stops it.
_Avoid_: Alert, reminder, event

## Work

**Project**:
A named container that owns **Tasks**, with a default **Factory** for its **Runs**. Many **Projects** may share a **Factory**.
_Avoid_: Repo, workspace

**Task**:
A unit of work, owned by a **Project**, that **Runs** carry through a **Factory**.
_Avoid_: Ticket, issue, story, work order

## Providers

**Dimension**:
One axis along which Taiichi uses a **Provider**: Inference, Task, Forge, Memory, Sandbox, Review, or Notification.
_Avoid_: Category, kind, slot

**Provider**:
The implementation that fills one **Dimension**, whether an external service or a local one, such as Shortcut for the Task **Dimension**.
_Avoid_: Adapter, plugin, integration
