# Supvan Print design system

Supvan Print uses native controls and platform typography for navigation, search, forms and keyboard interaction. A small shared design system covers labels, proof, quantities, tape, confirmation and printer states. [Maintainer Figma working file](https://www.figma.com/design/XnmDwqqsUZ0mCOpKmYp4aM)

## Foundations

| Role | Design decision |
| --- | --- |
| App surfaces and text | Use the platform or browser semantic backgrounds, primary text, secondary text and separators. Check light and dark appearances. |
| Primary action | Use native accent styling on Mac and the existing green action styling in the phone editor. Prefer one primary action per decision. |
| Proof | Centre the actual printer-ready monochrome artwork on a white proof surface. Preserve the dot aspect ratio and use pixelated scaling. Keep that surface white in dark mode. |
| Information | Pair state colour with text and, where helpful, an icon. Place quantity and estimated tape near the approval action. |
| Layout | Use 4, 8, 12, 16, 24 and 32 pt spacing tokens for app-owned components. Respect native control sizes, touch targets, safe areas and zoom. |
| Type | Use system UI type. Reserve bold for hierarchy and decision points. Use tabular numerals for comparable counts and tape lengths. |

## Main workspace

The Queue places **Create labels** beside the job list. Native segmented controls switch between a description and a pasted list. The printer connection bar always has **Printer Help**. The proof is a monochrome tape strip with a millimetre ruler, and feedback uses brief transitions as a proof appears, a draft is staged or confirmed print progress changes. Honour system Reduce Motion. [Figma workspace frames](https://www.figma.com/design/XnmDwqqsUZ0mCOpKmYp4aM?node-id=4-108) · [21st preview and segmented control references](https://21st.dev/@educalvolpz/components/animated-tabs)

## Shared components

- **Label proof** shows the actual rendered artwork, label name, dimensions and an accessible text description.
- **Batch summary** shows quantities and estimated tape next to approval. A duplicate remains visible and the user can include it deliberately.
- **Review action** uses the verb that takes effect at that point. On the phone it is **Send to Mac**. On the Mac it is **Approve and Add to Queue**. Printing remains a separate Queue action.
- **Help result** shows the matching section, guide and a short excerpt. Selecting the result opens the section. The same sidebar displays the full guide directory when the query is empty.
- **Status** uses consistent terms for drafts, approvals, queue state and recovery. Show what happened and the next available action.

## Figma and implementation

Model the representative workflow, including empty, populated, warning and recovery states. Use reusable components and semantic variables with light and dark modes. Use [Apple’s Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) and the platform UI kits for platform chrome. Compare the [Apple search field guidance](https://developer.apple.com/design/human-interface-guidelines/search-fields) when changing search placement. The phone browser uses the project’s existing CSS. A future native Android client can use Material conventions with the same proof and workflow states.

For a Figma design review, use this brief.

> Model Quick Label, the phone label editor, Mac approval and searchable Help as one workflow. Use the platform controls and the Supvan proof, batch summary and state components. Show a single label, a set with one duplicate and a tape warning, an expired phone session, a partial print and a reprint. Annotate what each action changes and verify the same proof pixels across phone and Mac. Check touch targets, keyboard navigation, VoiceOver order, light and dark appearances, and narrow widths. Flag duplicated controls, unclear copy and steps a first-time user can skip.

The product spec owns the workflow contract. The Figma file owns design exploration and proposed composition. Versioned help screenshots come from sample builds so they track the controls people actually see.

## Refresh Help illustrations

Run `scripts/refresh-help-screenshots.sh` on a Mac. It renders synthetic examples with the simulated printer and refreshes the tracked PNGs in `docs/help-images/`. Inspect the changed images alongside the guide. Add new sample states in `Snapshots.swift` and include their names in the refresh script. Keep example data synthetic and exclude private labels and printer identifiers.
