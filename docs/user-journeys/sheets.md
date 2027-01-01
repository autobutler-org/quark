# Sheets Journeys

Covers the Sheets page (`/sheets`), the spreadsheet editor for `.qsheet` files, and the read-only workbook viewer (`/workbook/<path>`) for Excel workbooks.

---

### JN-SH-001: Browse spreadsheets list

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/sheets`.

**Expected result:**

- A list of `.qsheet` files stored on the quark is displayed.
- Empty state is shown if no spreadsheets exist.

---

### JN-SH-002: Open an existing spreadsheet

**Preconditions:** At least one `.qsheet` file exists in Files.

**Steps:**

1. Navigate to `/sheets`.
2. Tap a spreadsheet in the list.

**Expected result:**

- Spreadsheet editor opens (`SpreadsheetEditorPage`) with the file contents loaded.
- URL updates to `/sheets/<path-to-file>?from=/sheets`.
- The editor's back arrow, or a system back, returns to the Sheets list. A spreadsheet opened from Files returns to
  its folder, as a deep link does (#2403). The list keeps its search and scroll position, and shows what changed: a
  new spreadsheet, a new name (#5728).

---

### JN-SH-003: Create a new spreadsheet

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/sheets`.
2. Tap the **New spreadsheet** FAB or button.
3. Enter a filename/title.
4. Confirm.

**Expected result:**

- New `.qsheet` file is created on the quark.
- Editor opens for the new file with an empty grid.

---

### JN-SH-004: Edit a cell and save

**Preconditions:** A spreadsheet is open (JN-SH-002 or JN-SH-003).

**Steps:**

1. Tap a cell in the grid.
2. Enter a value.
3. Confirm the cell edit (tap away or press Enter).
4. Trigger save (explicit save button, or autosave).

**Expected result:**

- Cell value is updated in the grid.
- Changes are persisted to the quark.
- Re-opening the spreadsheet shows the saved content.

---

### JN-SH-005: Deep-link directly to a spreadsheet

**Preconditions:** A `.qsheet` file exists at `data/budget.qsheet`.

**Steps:**

1. Navigate directly to `/sheets/data/budget.qsheet`.

**Expected result:**

- Spreadsheet editor opens with the correct file.

---

### JN-SH-006: Open spreadsheet from a specific storage device

**Preconditions:** Multiple devices are connected. A spreadsheet exists on a non-default device.

**Steps:**

1. Navigate to `/sheets/<path>?serial=<device-serial>`.

**Expected result:**

- Editor opens the file from the specified device.

---

### JN-SH-007: Read a workbook, inspect its properties, and open it as a Quark sheet

**Preconditions:** User is logged in with the Files app grant, and an `.xlsx`, `.xlsm`, `.ods`, or `.xls` file exists on the quark.

**Steps:**

1. Tap the workbook in Files, or navigate directly to `/workbook/<path>` (or `/view/<path>`, which redirects there).
2. Select cells to inspect their values, try typing into a cell, and switch between sheets using the tab strip.
3. Tap **Properties** (the info icon button) in the app bar.
4. Close the sheet and tap **Open as Quark sheet** in the app bar (when the account holds the Sheets app grant).
5. Tap **Download** in the app bar.

**Expected result:**

- Tapping an `.xlsx`, `.xlsm`, `.ods`, or `.xls` file in Files opens the read-only workbook viewer (`WorkbookViewerPage`) directly at `/workbook/<path>` (keeping `?serial=<device-serial>`) rather than prompting to convert to `.qsheet` upfront.
- Sheets render in a read-only `DataSheet` with a tab strip to switch tabs; cells and the formula bar are read-only and the add-tab button is hidden.
- **Properties** opens a bottom sheet showing saved metadata from `GET /api/v1/previews/properties` with the viewer's parsed sheet count taking precedence, labeled "Counts from this preview.". If loading fails, a plain error message and **Retry** are shown.
- **Open as Quark sheet** converts the workbook into a sibling `<name>.qsheet` without changing the original and opens it in the spreadsheet editor (back returns to `/workbook/<path>`). If that `.qsheet` already exists, a conflict dialog offers **Open existing**, **Replace**, or **Cancel**.
- **Download** saves the original file.

**Notes:**

- **Open as Quark sheet** is hidden when the account does not hold the Sheets app grant.
- Macros are never opened, and formulas display their cached values.
- A password-protected `.ods` or `.xls` is refused, never prompted for, and the viewer shows a plain error.
- **Properties** is not shown for an `.xls`, whose metadata the Quark does not read.

---

### JN-SH-008: Download a spreadsheet as Excel

**Preconditions:** A spreadsheet with two tabs is open in the editor (JN-SH-002).

**Steps:**

1. Add a total such as `=SUM(A1:A3)`, and before it saves, tap **Download** in the control bar and then
   **Download as Excel** (**More** › **Download as Excel** on a phone).
2. Open the file that was saved in Excel, Google Sheets, Numbers or LibreOffice.
3. Back in Quark, pick **Other formats…** under **Download as Excel**, and tap the Quark file.

**Expected result:**

- The sheet is saved first, then a workbook named after it (`Budget.qsheet` saves as `Budget.xlsx`), with no question
  about the format. If the save fails it says so and nothing is downloaded.
- The message reads **Saved as Excel**. **Change** offers CSV (JN-SH-009) and the Quark file too, and is remembered
  (JN-FB-008).
- Step 3 lists Excel, checked, CSV and the Quark file. The Quark file is saved as `Budget.qsheet`, and the entry reads
  **Download as Quark file** from then on, in the control bar's tooltip too.
- Each tab is a worksheet, with its values, bold, italic, colors, alignment, number formats, column widths and frozen
  panes.
- The total shows its number, in a phone's preview too, and changing a cell it adds up updates it. A formula Excel has no
  counterpart for arrives as its result.

---

### JN-SH-009: Download a tab as CSV

**Preconditions:** A spreadsheet with two tabs is open in the editor (JN-SH-002). The second tab, **Notes**, holds a
total such as `=SUM(A1:A3)` and a cell with a comma in it.

**Steps:**

1. Open the **Notes** tab and tap **Download** (**More** › **Download** on a phone).
2. Tap **Change** in the message and pick **CSV**.
3. Open the file that was saved in Excel, Numbers, LibreOffice or a text editor.

**Expected result:**

- The sheet is saved first, then `Budget.qsheet` saves as `Budget.csv`. The message reads **Saved the Notes tab as
  CSV**, still with **Change**. A workbook of one tab says **Saved as CSV**.
- The file holds the **Notes** tab only, each cell as it shows: the total as its number, never the formula, and the
  cell with a comma in one column. Accented letters and other scripts come through, in Excel too.
- Formatting and the other tab are left out, and so are the empty rows and columns past the last one that shows
  anything.
- The next **Download** of any spreadsheet saves CSV without asking. From Files (JN-FB-008), where no tab is open, the
  CSV holds the first tab.
- A Quark too old to write CSV says the file could not be downloaded and still offers **Change**.
