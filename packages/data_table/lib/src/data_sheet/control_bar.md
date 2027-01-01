# DataSheet Control Bar — Intended Features

This file documents the intended capabilities for the `DataSheetControlBar` companion widget. The control bar is optional
— apps may provide their own controls and call methods on `DataSheetController` directly.

Legend: ✅ implemented · 🔜 planned · ❌ out of scope for this package

## Essential Controls

- ✅ Insert Row Before / After — `insertRowAt(index)`
- ✅ Insert Column Before / After — `insertColumnAt(index)`
  - With no selection these anchor to the sheet edges — "before" targets the top/left, "after" appends — so the bar needs
    no separate append button. Column inserts are disabled while the sheet has no rows, since columns live inside rows.
- ✅ Delete Row — `deleteRowAt(index, count:)`, every row the selection covers
- ✅ Delete Column — `deleteColumnAt(index, count:)`, every column the selection covers

## Editing & Bulk Operations

- ✅ Undo / Redo — snapshot-based, 100-step depth
- ✅ Duplicate Row — `duplicateRow(index)`
- ✅ Duplicate Column — `duplicateColumn(index)`
- ✅ Clear Row — `clearRow(index, count:)` (empties all values in every selected row)
- ✅ Clear Column — `clearColumn(index, count:)`
- ✅ Clear Cell / Range — `clearCell(row, col)`, `clearRange(range)`
- ✅ Fill Down — `fillDownRange(range)` copies the selection's top row through the rest of it; a one-row selection fills
  to the bottom of the sheet
- ✅ Fill Right — `fillRightRange(range)` copies the selection's left column through the rest of it; a one-column
  selection fills to the right edge
- ✅ Copy / Cut / Paste — `data_sheet_copy`, `data_sheet_cut`, `data_sheet_paste`; act on the selection through the
  bar's `clipboard` (see Clipboard below)
- ✅ Clear selected cells — `data_sheet_clear_range`, `clearRange(range)`, one undo step
- ✅ Bulk Edit — paste one value over a range (`pasteValues(range, [[value]])`) to fill it

## Selection & Navigation

- ✅ Go To Cell — dialog, sets selection via `DataSheetSelectionModel.goTo(row, col)`
- ✅ Select All — Ctrl/Cmd+A, `selection.selectRange(...)`; Escape clears the selection
- ✅ Rectangular selection — `DataSheetSelectionModel` keeps an anchor (the highlighted cell) and an extent; `range`
  returns the normalized `CellRange` and `extendTo` / `selectRange` move it. Drag (mouse), long-press drag (touch),
  Shift+click, Shift+arrows, and column/row header clicks all drive it, and the formula bar's name box shows `B2:D9`.
  Range cells and their headers are tinted from the theme's primary color.
- ✅ Range operations — copy, cut, paste, clear, fill, and row/column delete and clear act on the whole selection
  (`selection.contextRange`), each as one undo step. Insert, duplicate, and sort still anchor to the highlighted cell.
- 🔜 Find (highlight results) — `findCells()` exists on controller; UI highlight not yet wired

## Clipboard

The package never touches the platform clipboard. `DataSheet` and `DataSheetControlBar` both take a
`DataSheetClipboard` — a `read` and a `write` the app supplies — and default to the shared in-app
`DataSheetClipboard.memory`. Quark's `SheetTabView` passes one backed by `lib/utils/clipboard_utils.dart`, falling back
to memory where the browser blocks the clipboard.

- `rangeToTsv(range)` — the range's raw text (formulas copy as formulas; their references do not shift), tab-separated. A value
  holding a tab, newline or `"` is quoted with its quotes doubled, as Google Sheets and Excel write it.
- `DataSheetController.parseTsv(text)` — reads that format back: quoted fields may hold tabs and newlines, LF and CRLF
  both end a row, one trailing line ending is dropped, and ragged rows are padded.
- `pasteTsv(text, range)` — parses, then `pasteValues(range, rows)`: one undo step, then selects what it wrote. The block lands at the range's top-left. When
  the range is a whole number of blocks tall and wide the block tiles it (so one value fills the range); otherwise it
  pastes once at its own size, adding rows and columns past the sheet's edge.

## Sort, Filter & Transform

- ✅ Sort by column — `sortByColumn(col, ascending)` with dialog
- ✅ Remove Duplicate Rows — `removeDuplicateRows()`
- ✅ Column filters — a funnel on each column header (`col_filter_<c>`) and the bar's Filter button
  (`data_sheet_filter`, the selected column) open a popover: a value checklist with search and "Select all" (which
  acts on the values the search matches), blanks listed as "(Blanks)", and one optional condition (text contains /
  does not contain, equals, greater than, less than). `setColumnFilter(col, ColumnFilter(...))`, one undo step. Values
  are what a cell displays, so formulas filter by result.
  - Filtering hides rows without deleting them: row numbers keep their original indices, and `visibleRows` /
    `isRowHidden(r)` map between the two. Frozen rows are headers and are never hidden or listed.
  - Copy, cut, clear, fill and Delete Row act on the visible rows of the selection only; paste runs down visible rows,
    skipping hidden ones, and the arrow keys step over hidden rows.
  - Filters apply when set: a row edited to a value the filter excludes stays visible until the filters next change.
    Inserted rows are visible; sort carries hidden rows with their data; inserting or deleting a column moves its
    filter with it; importing CSV clears every filter.
  - A filtered column's header is tinted from the theme's tertiary color and its funnel filled; its tooltip says how
    many rows are shown.
- ✅ Clear filters — `data_sheet_clear_filters`, `clearFilters()`, one undo step. A badge counts the filtered columns.
- 🔜 Apply column transformations (trim, case, parse)

## Formatting

`DataSheetFormatBar` is the formatting toolbar, a row of its own beside the control bar. Narrower than its
`compactBreakpoint` (600 px) it folds into one labeled "Format" menu (`format_menu`), never an anonymous overflow.

- ✅ Per-cell format — `CellFormat` (bold, italic, text color, fill, alignment, number format and decimals), kept
  sparsely by cell: `formatAt(row, col)`, `formats`, and only cells that have one are stored
- ✅ Apply to a range — `applyFormat(range, (f) => f.withBold(true))`, one undo step over the visible rows; the toggles
  show the highlighted cell's format, and Bold on a range whose first cell is bold turns it off everywhere
- ✅ Bold / Italic — `format_bold`, `format_italic`
- ✅ Text color / Fill — `format_text_color`, `format_fill`; menus of `DataSheetSwatch`es plus Default / None. The app
  supplies the colors (Quark derives them from `QuarkTokens`); `DataSheetPalette` is the package's documented default
- ✅ Alignment — `format_align_left`, `format_align_center`, `format_align_right`; choosing the current one restores the
  default
- ✅ Number format — `format_number`: Automatic, Number (`1,234.56`), Currency (`$1,234.56`), Percent (`12.34%`), Date
  (a serial day as `yyyy-mm-dd`); `format_decimals_decrease` / `format_decimals_increase` step 0–10 places.
  `formatCellValue` / `formattedValueAt` change only the text shown: the stored value, `displayValueAt`, formulas, sort
  and filters all read the raw value, and text or errors show as they are
- ✅ Clear formatting — `format_clear`, `clearFormats(range)`; values are kept
- ✅ Formats follow their cells — insert, delete and duplicate row or column, sort, and remove duplicates move them;
  filters leave them in place; CSV import clears them. Delete empties values and keeps formats, as in Google Sheets
- ✅ Copy / paste within the sheet — `copyRange` remembers the copied cells' formats, and pasting that same text back
  (`pasteTsv`) applies them, tiled like the values; text from anywhere else pastes values only. Cut clears the source's
  formats along with its values
- 🔜 Conditional formatting rules

## Find & Replace

- ✅ Find — `findCells(query)` on controller
- ✅ Replace All — `replaceCells(from, to)` with dialog, case-sensitive toggle

## Import / Export / Persistence

- ✅ Export CSV — `exportCsv()` returns RFC-4180 string; shown in copy-able dialog
- ✅ Import CSV — `loadFromCsv(csv)` replaces table; dialog accepts pasted text
- ✅ Download — `DataSheetControlBar(onDownload:)` adds the button; the host builds the file. Quark streams
  every tab from its server as an `.xlsx`, formulas included. `downloadLabel` names what it saves, and
  `onDownloadOtherFormats` turns the button into a menu with an "Other formats…" item
- 🔜 Save / Load named templates

## View & Layout

- ✅ Pixel column widths and row heights — `columnWidths` / `rowHeights`, `setColumnWidth`, `setRowHeight`. These
  replaced flex factors: `fromTable(columnFlex:)` and a saved `columnFlex` key still load, each factor becoming that
  many default widths, and saved lists of the wrong length or with bad values are fitted to the sheet.
- ✅ Drag-to-resize columns and rows — drag a column header's right edge or a row number's bottom edge
  (`col_resize_<c>`, `row_resize_<r>`). `beginResize()` makes each drag one undo step. A selected header's edge grows
  a 24px grip so a phone can reach it: tap the header, then drag the grip.
- ✅ Auto-fit — double-click (or double-tap) a resize edge; `autoSizeColumn` / `autoSizeRow`, each one undo step
- ✅ Freeze rows / columns — the Freeze menu (`data_sheet_freeze`): none, 1, 2, or up to the selected row or column;
  `setFrozenRows` / `setFrozenColumns`, each one undo step. Frozen rows and columns stay put, with the column headers and row
  numbers, while the rest scrolls; a divider marks the edge, and frozen panes never cover more than 75% of the grid.
  Inserting or deleting inside the frozen band moves its edge.
- ✅ Layout persistence — `layoutToJson()` / `DataSheetController.fromLayoutJson()`: `columnWidths`, `rowHeights`,
  `frozenRows`, `frozenColumns` and `filters` (a list of `{column, hidden, condition}`), saved beside the data in each
  `.qsheet` tab, and `formats` (a list of `{row, col, ...format}`, one per formatted cell). Missing keys load as
  defaults, so older sheets load unfiltered and unformatted; unreadable filter and format entries are skipped.
- 🔜 Toggle gridlines visibility
- 🔜 Column type / format metadata (text, number, date)

## Advanced Data Features

- ✅ Formula bar / expression evaluation — `DataSheetFormulaBar` (name box + fx field) over `quark_formula`; cells
  starting with `=` evaluate, and the cell editor and the bar edit the same text
- ✅ Function autocomplete — typing a name after `=`, an operator, `(` or `,` lists the matching built-ins from
  `quark_formula`'s `builtinRegistry` (signature and one-line description each, `formula_suggestion_<NAME>`) under the
  cell editor or the bar. Up/Down move, Tab or Enter accepts and writes `NAME(`, Escape closes the list, a tap
  accepts. `functionQueryAt` / `acceptFunction` hold the text logic
- ✅ Reference picking — while a formula is edited (in the cell or the bar), clicking a cell writes `B2` at the caret
  and dragging writes `B2:D9` (long-press first on touch); a pick straight after replaces it. Where no reference fits
  the caret (after a value), the click commits the edit and moves the selection as usual. `pickReference` holds the
  text logic
- ✅ Reference colors — each reference's text in the cell editor and the bar, and the outline of the cells it names,
  share one color (`formulaReferences`, `FormulaTextEditingController`, `activeRefColors`). With no edit in progress
  the selected formula cell's references are outlined
- ✅ Error display — a formula error shows as a chip (`r<row>c<col>_error`) with its code (`#DIV/0!`, `#REF!`, `#NAME?`,
  `#VALUE!`); its tooltip and semantics label carry the reason, and selecting the cell spells the reason out under the
  formula bar (`data_sheet_formula_error`). `errorAt(row, col)` returns the `ErrorValue`
- 🔜 Per-cell validation rules

## UX / Accessibility

- ✅ Tooltip labels on every toolbar button
- ✅ Disabled states — buttons are null (disabled) when no row/column is selected
- ✅ Context-sensitive enabling — row/column buttons require a cell to be highlighted
- 🔜 Keyboard shortcuts for toolbar actions
- 🔜 Localization / i18n

## Extensibility & Integration

- ✅ Accepts `DataSheetController` (required)
- ✅ Selection model (`DataSheetSelectionModel`) exposed on the controller so custom bars can read it
- 🔜 `onAction` callback hooks for telemetry
- 🔜 Custom builder slot for replacing individual button groups

## Architecture Notes

- `DataSheetSelectionModel` is owned by `DataSheetController` and propagates its changes through the controller's `notifyListeners`,
  so any `ListenableBuilder(listenable: controller)` reacts to both data and selection changes.
- The control bar uses `ListenableBuilder` internally; no external state management needed.
- Library widgets do not embed `MaterialApp` or assume `Directionality` — the host app provides the material tree.
- All mutating controller methods push an undo snapshot before making changes.
