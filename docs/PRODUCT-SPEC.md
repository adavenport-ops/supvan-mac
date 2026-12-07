# Supvan Print product spec

This spec records who the product serves, when a feature is worth building and how we decide whether to keep it. See the [roadmap](PRODUCT-ROADMAP.md) for planned work and the [design system](DESIGN-SYSTEM.md) for interaction decisions.

## The job

Help people turn the information already in front of them into one or more labels they trust before using tape. Start from a short description, a list, an image or a spreadsheet. Use the printer that is already on the desk. Let people find and reproduce the same result later.

The first audience is people who own a supported small thermal printer and label things repeatedly. A workshop labelling tools and cables, a seller repeating stock labels and a household organising storage all exercise this job. Repeat workflows in workshops and small businesses are a hypothesis for frequent use. Their relative demand remains an open question.

The product opportunity starts with supported printers whose companion software limits desktop access or makes repeat printing slow. Prove a better daily workflow on hardware we can test. Expand to new hardware when a profile can describe its stock, limits and behaviour accurately enough to support clear previews and dependable print recovery.

## What pantry proves

Pantry is a simple example people can run without setting up a business inventory. It puts realistic variations in one job. Some jars need two copies. Some items already have a label. The list can start on a phone beside the shelves. The Mac presents the same dots for approval, with total copies and estimated tape.

The same workflow can label bins in a workshop, equipment for an event or stock on shelves. The test is whether a person can finish the set without laying out each label by hand, losing edits or discovering a problem after printing. Treat pantry as sample content until there is evidence for a dedicated workflow or more prominent placement.

## Workflow contract

| Stage | The user can verify |
| --- | --- |
| Start | Which printer and stock the draft uses and where the label content came from |
| Edit | Every label, copy count, duplicate warning and item included in the job |
| Review | What will print in order, how many copies and how much tape the job is estimated to use |
| Approve | Which exact artwork enters the queue. Editing the content requires a fresh preview |
| Print | What completed, what still needs attention and what can be retried safely |
| Reprint | The saved artwork and dates from the original print |

Treat the printer-ready raster as the proof. Clients can present it at different scales. Channel-specific descriptions, source records and device chrome should leave its dots intact.

## When to prioritise a feature

A feature should reduce repeated work, prevent waste or make a task possible with a supported printer. Before extending a workflow, compare time to a correct proof, corrections before print, wasted tape and how often people return to the same task. A practical first study is to ask five owners to create a 10-item set using their usual method and using Supvan Print, then repeat it with a different list. Record tasks with several copies, a duplicate and a width constraint. Observe printer setup separately so it does not hide editor friction. These are proposed evaluation steps.

A new platform should earn its place with a job people need there. The phone is already beside the objects being labelled. The Mac already handles printing and queue recovery. A native app or hosted service needs evidence of additional value, such as recurring use away from the Mac, or reliable printing on an independently supported platform.

## Feature spec checklist

For each substantial change, record the intended user and trigger, the workflow and alternatives considered, pre-print and failure states, what the user approves, the acceptance checks and how we will measure success. Link the Figma frame, code entry point, Help guide and generated illustration. Update the guide when the control, terminology or recovery path changes.
