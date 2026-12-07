# Tape drawer

The tape drawer is a local list of the rolls you own. Each roll has a name, a balance, an optional price and optional notes. Open **Printer**, then **Tape drawer**. Nothing leaves your Mac, and no print, feed or purchase is made from it.

## Add a roll

Choose **Add Roll…**. A roll needs a name. Everything else is optional.

- **Stock, width and label length** describe the roll. If the printer is connected they are filled in from what it reports.
- **Left now** is the balance: millimetres for continuous tape, labels for die-cut. Say how you know it (measured, counted, estimated or just entered). The app records your answer and shows it back. It does not score it.
- **Price paid, currency and roll length when new** give a cost per metre (continuous) or per label (die-cut). Without the roll length there is no unit cost, so no job cost is shown.
- **Chip ID.** If the printer reports a chip the drawer has not seen, the form offers to use it. A roll with a chip is recognised whenever it is loaded. A roll without one is not, so you tell the app when you change roll.

Two untagged rolls of the same stock are kept apart: name them *Studio white A* and *Studio white B*. The printer cannot tell them apart, so the drawer moves each roll's balance in and out of the print ledger when you change roll.

## Change roll

Put the new roll in the printer, then choose **Load** on its row. The roll that was loaded goes back on the shelf with its balance. A roll recorded in another printer comes out of that printer. **Unload** takes the roll out without loading another. **Load** needs a connected physical printer. The simulator uses no tape.

If the roll has a chip, connecting or rechecking the tape does this for you. A chip that matches no roll in the drawer only produces a warning and an **Add This Roll…** button. The printer's report is compared with what you saved (stock kind, width, die-cut label length). A mismatch is shown as a warning and never changes your record.

## Balance and corrections

Confirmed prints reduce the loaded roll's balance exactly once, in the same print usage as before. The drawer never deducts and never replays a saved queue or History. A roll on the shelf keeps the balance it had when it came out.

Open **Details…** and use **Save Correction** after a jam, a manual feed, or printing from another app or device. The row shows the facts behind each balance: who set it and how, when, how much confirmed output has been deducted since, and how many times the roll has been loaded since. The existing **Set amount** and **Adjust** controls under Print usage record a correction on the loaded roll in the same way.

## Cost and shortage

- The queue shows **Tape cost about …** only when the loaded roll has a price and a roll length, the printer reports nothing that contradicts the saved roll, and the batch has labels. The figure is the estimate the queue already shows (label length plus any die-cut gap, times copies) times your cost per millimetre or per label. It adds nothing for leader, feed or trimmed waste, because the app has no measurement of those.
- **Estimated roll shortage** appears only when the loaded roll has a balance. A roll with no balance has no shortage.
- Nothing recommends a roll, a purchase or a quantity.

## Material notes

Record how a roll behaved: freezer, fridge, dishwasher, moisture, heat, sunlight, outdoors or other. Add what you know about the conditions (temperature, humidity, hours, what the label was stuck to, density), a result and a note. The notes describe that roll only. They do not change a setting and are not combined into advice.

## Presets

A roll can name a stock preset. It is applied when you load the roll or the printer's chip recognises it. Presets still match on their own by chip or size, and the drawer never changes a preset.

## Retire a roll

**Retire Roll** hides a finished roll and keeps its history and notes. A loaded roll cannot be retired. Retired rolls can be restored from the list below the drawer, provided their name and chip are not in use.

## Storage and two apps

The drawer is saved as `stock-drawer.json` beside `print-usage.json` in the app's support folder. It holds the rolls, which roll is recorded in which printer, and an append-only history (the latest 2,000 lines, with millisecond times).

A roll change or correction writes both files in one step, taking the print-usage lock first and the drawer lock second. A second copy of the app, `e11print` and the MCP server can print at the same time. Every update re-reads the files under the lock, so no copy's older picture overwrites another's changes. Prints from `e11print` and MCP reduce the same balance as prints from the app. If the second write fails, the drawer already names the new roll while the ledger still holds the old number. A balance is duplicated, never lost, and loading the roll again repairs it. A damaged drawer file is reported and left untouched.

## Limits

- Prints made outside Supvan Print, `e11print` and the MCP server are not counted. Correct the balance afterwards.
- The printer's own roll counter has been unreliable on the tested roll (see [Printer capabilities](PRINTER-CAPABILITIES.md)), so the drawer does not use it.
- The drawer is not exposed through MCP or the CLI.
- A roll's stock kind and chip ID are fixed once added. To change either, retire the roll and add it again.

## Tests

`StockDrawerTests` (core, runs on Linux) covers balances, roll changes, the untagged pair, chip movement between printers, cost and shortage rules, notes, storage and two-process concurrency against a checked-in fixture under `Tests/SupvanLabelsTests/Fixtures/stock-drawer`. `StockDrawerAppTests` covers the Printer-page model, one ledger without double deduction, presets, the simulator and two app instances. They use temporary directories and the simulated printer only.
