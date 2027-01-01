# Slides Journeys

Covers the Slides page (`/slides`), the slide editor for `.qslide` presentations, its toolbar and properties panel,
inserting pictures, tables and charts, its speaker notes, and presenting (#1152, #1153, #1158, #1160, #1161, #1165,
#1166, #1167, #1170).

Slides is always listed in the drawer and at `/slides`. It is not behind a switch. Stored presentations stay
(#2869).

On a phone, narrower than 600 pixels, the editor's bar holds only **Present** and **More** (JN-SL-041): the **Insert**
and **Format** menus this file names on a phone are submenus of **More**. Between 600 pixels and a wide window they are
chips in the bar's second row.

---

### JN-SL-001: Browse presentations

**Preconditions:** User is logged in.

**Steps:**

1. Open the drawer and tap **Slides**, or navigate to `/slides`.

**Expected result:**

- Every `.qslide` file the user can reach is listed, newest first.
- With none, an empty state reads "No presentations yet" with a **Create a presentation** button.
- The app bar's refresh button, beside the brand button, fetches the list again.

**Notes:**

- Slides is always offered. An admin cannot turn it off, and a stored flag from when it was in beta does not hide
  it. Stored presentations stay (#2869).

---

### JN-SL-002: Search presentations

**Preconditions:** At least one presentation exists.

**Steps:**

1. Navigate to `/slides`.
2. Type part of a presentation's name, or a word from one of its slides or speaker notes, into the search field.

**Expected result:**

- Presentations whose name matches are listed at once.
- After a pause, presentations whose text matches are listed under **Content matches**, with a snippet.
- With nothing matching, the empty state offers **Create a new presentation instead**.

---

### JN-SL-003: Create a presentation

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/slides`.
2. Tap **New presentation** in the top bar (or the empty state's create button).
3. Enter a name and tap **Create**.

**Expected result:**

- A `<name>.qslide` file is created — at the root for an admin, in the member's home folder otherwise.
- The editor opens on it at `/slides/<path>`, with one 16:9 title slide showing the name.

---

### JN-SL-004: Open a presentation

**Preconditions:** A presentation exists.

**Steps:**

1. Tap it in the Slides list, in a search result, or in Files.

**Expected result:**

- The slide editor opens at `/slides/<path>` (with `?serial=<device>` for a file on another drive).
- The slide panel lists every slide as a numbered thumbnail; the first is selected, outlined, and open on the canvas in
  the middle.
- The bar's second row reads "Slide 1 of N".
- On a phone the panel is a strip of small thumbnails under the slide, and "Slide 1 of N" is under the title
  (JN-SL-041); on a window up to 900 pixels wide it is a strip across the top; on a wide window it runs down the
  left.
- The bar's back arrow, or a system back, returns to the page it was opened from: the Slides list at `/slides`
  (#2896), or the folder when it was opened in Files (#2403). A link lands in the Slides list. The list keeps its
  search and scroll position (#5728).

---

### JN-SL-005: Deep-link to a presentation, signed out

**Preconditions:** User is signed out. A presentation exists at `talks/pitch.qslide`.

**Steps:**

1. Navigate directly to `/slides/talks/pitch.qslide`.
2. Sign in.

**Expected result:**

- The sign-in page opens with the link kept (`/login?from=...`).
- After signing in, the editor opens on `talks/pitch.qslide`.

---

### JN-SL-006: Add, duplicate and delete slides

**Preconditions:** A presentation is open (JN-SL-004).

**Steps:**

1. Tap **+** (New slide) in the slide panel.
2. Open a slide's **⋮** menu (or right-click its thumbnail) and choose **Duplicate**.
3. Open a slide's menu and choose **Delete**.

**Expected result:**

- A new slide appears after the selected one and is selected, scrolled into view. It copies the selected slide's layout;
  after a title or blank slide it is a title and content slide, its "Click to add title" and "Click to add text"
  placeholders showing where to type (#2899).
- The duplicate appears right after its original and is selected.
- The deleted slide is gone and the slide that took its place is selected. A "Slide deleted" snack bar offers **Undo**,
  which puts the slide back and selects it until anything else changes the presentation (#2897).
- **Delete** is disabled while only one slide is left.

---

### JN-SL-007: Reorder slides

**Preconditions:** A presentation with at least two slides is open.

**Steps:**

1. Drag a thumbnail to a new place in the panel (a long press first on a touch screen).
2. Or open a slide's menu and choose **Move earlier** or **Move later**.

**Expected result:**

- The slide moves and the thumbnails renumber.
- **Move earlier** is disabled on the first slide and **Move later** on the last.

---

### JN-SL-008: Undo and redo

**Preconditions:** A presentation is open and a slide was added, duplicated, deleted or moved, or an element was edited
on the canvas (JN-SL-011).

**Steps:**

1. Tap **Undo** in the top bar (in the bottom toolbar on a phone), or press Ctrl+Z (Cmd+Z on a Mac).
2. Tap **Redo** (**More** › **Redo** on a phone), or press Ctrl+Shift+Z (Cmd+Shift+Z), or Ctrl+Y.

**Expected result:**

- Undo takes the last change back; redo puts it back, whether it was made in the slide panel or on the canvas.
- A whole drag, resize or rotate undoes as one step.
- Each button is disabled when there is nothing to undo or redo.
- The keys work with focus on the canvas or in the slide panel.

---

### JN-SL-009: Autosave

**Preconditions:** A presentation is open.

**Steps:**

1. Change the presentation (JN-SL-006, JN-SL-007 or JN-SL-011).
2. Wait two seconds.

**Expected result:**

- The save chip reads **Save** while changes wait, **Saving…** while they are sent, then **Saved**. On a phone the
  line under the title reads "Edited", "Saving…", then "Saved" after the slide position.
- Tapping **Save** (**More** › **Save** on a phone) saves at once.
- Leaving the editor before the pause is over still saves the change.
- Reopening the presentation shows the saved slides.

---

### JN-SL-010: Save fails

**Preconditions:** A presentation is open. The Quark becomes unreachable or refuses the write.

**Steps:**

1. Change the presentation and wait for the autosave.

**Expected result:**

- A snack bar reads "Couldn't save the presentation." (or the Quark's own reason).
- The save chip reads **Retry save**; the changes stay on screen. On a phone the line under the title ends "Not
  saved".
- Tapping **Retry save** (**More** › **Retry save** on a phone) once the Quark is back saves them.

---

### JN-SL-011: Edit elements on the canvas

**Preconditions:** A presentation with elements on its slides is open.

**Steps:**

1. Tap or click an element on the canvas; Shift-, Ctrl- or Cmd-click another to add it, or drag a box on empty slide.
2. Drag the selection to move it; drag a handle to resize, or the rotate handle to rotate.
3. Press the arrow keys (Shift for ten units), Delete, Tab, or Ctrl/Cmd `]` and `[`.

**Expected result:**

- Selected elements are outlined; one selected element shows eight resize handles and a rotate handle.
- A moved element snaps to the slide's and other elements' edges and centers, with guide lines; Alt places it freely.
- The arrow keys nudge, Delete removes, Tab steps through the elements, and `]` / `[` bring forward and send backward.
- The slide's thumbnail in the panel shows each change, and the save chip reads **Save** until the autosave runs.
- Showing another slide clears the selection.

---

### JN-SL-012: Zoom the canvas

**Preconditions:** A presentation is open.

**Steps:**

1. On a wide window, tap **Zoom in** or **Zoom out** in the bar's second row; on a phone, open **Format** › **Zoom**.
2. Or pinch, or Ctrl/Cmd-scroll, over the canvas; scroll or two-finger drag to pan.
3. Tap the percentage chip (**Fit slide** in the phone menu).

**Expected result:**

- The zoom steps between 50% and 200% of the fitted slide, and the chip shows the current percentage.
- **Zoom in** is disabled at 200% and **Zoom out** at 50%.
- The percentage chip fits the whole slide in the canvas again.
- Zooming is not an edit: it does not mark the presentation unsaved.

---

### JN-SL-013: Pictures on slides

**Preconditions:** A presentation is open whose slides have image elements or background images, named by a path on the
same drive as the presentation (`photos/cover.jpg`).

**Steps:**

1. Open the presentation and look at the canvas and the slide panel.

**Expected result:**

- Each picture loads from the Quark with the user's session, on the canvas and in the thumbnails.
- A muted box stands in while it loads.
- A picture that cannot be loaded — moved, deleted, or the Quark unreachable — shows a muted box with a broken-picture
  icon, and the rest of the slide still draws.

---

### JN-SL-014: Step through slides from the keyboard

**Preconditions:** A presentation with at least two slides is open.

**Steps:**

1. Tap a thumbnail in the slide panel.
2. Press the down (or right) arrow, then the up (or left) arrow.

**Expected result:**

- Each arrow selects the next or previous slide, outlines its thumbnail, scrolls it into view, and opens it on the
  canvas; the first and last slides stop there.
- The arrows move slides, not elements, until the canvas is tapped again.

---

### JN-SL-015: Speaker notes

**Preconditions:** A presentation is open (JN-SL-004).

**Steps:**

1. Tap **Speaker notes** under the canvas (on a phone, **More** › **Speaker notes**, which opens the field in a sheet).
2. Type into the field, and pause.
3. Show another slide, then come back; tap **Undo**.

**Expected result:**

- The panel opens under the canvas with a multi-line field holding the selected slide's notes; tapping the header again
  closes it.
- The save chip reads **Save** while typing, and the notes are autosaved after the pause (JN-SL-009).
- Each slide keeps its own notes; showing another slide shows its notes in the field.
- **Undo** takes back a burst of typing as one step.
- On a narrow window the field shrinks rather than push the canvas off the screen.

---

### JN-SL-016: Present

**Preconditions:** A presentation with at least two slides is open.

**Steps:**

1. Tap **Present** in the top bar, or open a slide's **⋮** menu and choose **Present from this slide**.
2. Press Right, Space, Page Down or Enter; then Left, Page Up or Backspace; then Home and End.
3. Tap or click the right two thirds of the screen, then the left third; on a touch screen, swipe left and right.
4. Press Escape, or tap **End the presentation** in the control bar.

**Expected result:**

- The presentation fills the window at `/slides/<path>/present` (`?slide=N` from the Nth slide), each slide as large as
  fits, centered on a dark background, starting at the first slide or the one chosen.
- Edits and notes not yet saved are shown, and are saved on the way.
- The keys, taps and swipes step forward and back, and Home and End jump to the first and last slide; the first and last
  slides stop there.
- A control bar reads "Slide N of M" with previous and next; it fades when the pointer rests and comes back when it moves
  or the screen is touched. With a screen reader running it stays.
- Each slide comes on with its transition — its own, or the presentation's default: a cut, fade, push, wipe or zoom
  over 0.2 to 2 seconds (#1164). Stepping back plays it the other way; a presentation without transitions cuts. Under
  reduced motion every transition is a short fade with no movement. The presenter view's next-slide preview never
  animates.
- Escape or **End the presentation** returns to the editor at `/slides/<path>?slide=N`, on the slide the show ended on
  (#2900).

---

### JN-SL-017: Deep-link to a slide in a presentation

**Preconditions:** A presentation with at least three slides exists at `talks/pitch.qslide`.

**Steps:**

1. Navigate directly to `/slides/talks/pitch.qslide/present?slide=3`, signed in or not.

**Expected result:**

- Signed out, the sign-in page keeps the link (as in JN-SL-005) and the show opens after signing in.
- The presentation loads and opens at slide 3; a number past the end opens the last slide.

---

### JN-SL-018: Presenter view

**Preconditions:** A presentation is being presented (JN-SL-016) in a window at least 900 pixels wide.

**Steps:**

1. Tap **Presenter view** in the control bar.
2. Step through the slides.

**Expected result:**

- The slide shows on the left; beside it, the next slide, the time since the show started (`mm:ss`), and the current
  slide's speaker notes, read-only.
- A slide without notes reads "No notes for this slide."; after the last slide the preview reads "End of presentation".
- The control bar sits under the view and stays.
- On a phone there is no **Presenter view** button; the slide shows alone.

---

### JN-SL-019: Fullscreen while presenting

**Preconditions:** A presentation is being presented (JN-SL-016) in a browser, or on Android or iOS.

**Steps:**

1. Press F, or tap **Fullscreen** in the control bar.
2. Press F again, or tap **Exit fullscreen**.

**Expected result:**

- The browser goes fullscreen, or the phone hides its status and navigation bars; the second press returns.
- Ending the presentation leaves fullscreen.
- The desktop apps have no fullscreen button.

---

### JN-SL-020: Draw with the toolbar

**Preconditions:** A presentation is open (JN-SL-004).

**Steps:**

1. On a wide window, tap **Insert text box**, the **Insert shape** menu (rectangle, rounded rectangle, ellipse, triangle,
   diamond, right arrow, star), **Insert line** or **Insert arrow** in the toolbar under the bar. On a phone, tap
   **Text** or **Shape** in the bottom toolbar, or open **More** › **Insert** and choose the same.
2. Tap or drag on the slide.

**Expected result:**

- The chosen tool is lit; a tap places the element at its default size, a drag draws it.
- The new element is selected, the tool goes back to **Select**, and the insertion undoes as one step.

---

### JN-SL-021: Format the selection

**Preconditions:** A presentation is open with a text box and a shape on the slide.

**Steps:**

1. Select the text box (or start typing in it), then use the formatting row: the font menu, the size stepper, **Bold**,
   **Italic**, **Underline**, **Strikethrough**, **Text color**, the alignments and the list toggles.
2. Select the shape, then use **Fill color**, **Outline color**, **Outline width**, **Outline style**, **Corner radius**
   (a rounded rectangle) and **Opacity**.
3. With anything selected, use **Arrange** (bring to front, forward, backward, to back) and **Delete**; aligning,
   grouping and the clipboard are JN-SL-026 and JN-SL-027.
4. On a phone, open **More** › **Format** and use the same controls from its submenus.

**Expected result:**

- With nothing selected the row holds only the clipboard and reads "Select something on the slide to format it"; the
  groups that apply to the selection appear, and the toggles show what the selection has.
- A color palette offers the theme's colors, black and white, a none option, and a hex field for any other color
  (`#RRGGBB`); anything else in the field says how to type it.
- Each change is one undo step and marks the presentation unsaved until the autosave runs.

---

### JN-SL-022: Properties panel

**Preconditions:** A presentation is open.

**Steps:**

1. On a wide window, look right of the canvas; tap **Hide properties** / **Show properties** at the end of the tool
   row. On a phone, open **Format** › **Properties**.
2. Select one element and type a new X, Y, Width, Height or Rotation, then press Enter or leave the field.
3. Select a picture and type its **Alt text**.
4. Under **Slide background**, pick a swatch, type a hex color (`#RRGGBB`), or pick **Theme background**.

**Expected result:**

- Without exactly one element selected the panel says to select one.
- The background color fills the slide behind its elements, as one undo
  step; **Theme background** clears it so the slide follows the presentation's theme, keeping any background picture.
- Each value is applied once editing ends, as one undo step; dragging on the canvas updates the fields.
- The alt text is what a screen reader reads for the picture on the slide.

---

### JN-SL-023: Insert a picture

**Preconditions:** A presentation is open.

**Steps:**

1. Open the **Insert image** menu in the tool row (**Insert** › **Image** on a phone).
2. Choose **From this device** and pick a picture; or choose **From your Quark**, browse folders (starting in the
   presentation's folder, **Up one folder** to climb) and tap a picture.

**Expected result:**

- A picture from this device uploads into the presentation's folder, under a new name if one is taken, with a progress
  strip over the canvas; it is streamed, never held whole in memory.
- The picture is placed centered at its own shape, scaled to fit within 60% of the slide, selected, as one undo step;
  its size comes from the file's header.
- A failed upload or listing reads "Couldn't add the picture." (or the Quark's reason) and leaves the slide unchanged.


---

### JN-SL-024: Download as PowerPoint

**Preconditions:** A presentation is open (JN-SL-004).

**Steps:**

1. Tap **Download** in the editor's bar and then **Download as PowerPoint** (**More** › **Download as PowerPoint** on
   a phone).
2. Choose where to save it in the save dialog; in a browser it downloads.
3. Pick **Other formats…** under **Download as PowerPoint**, and tap the Quark file.

**Expected result:**

- Unsaved edits are saved first; if that save fails it says so (JN-SL-010) and nothing is exported.
- The file is named after the presentation (`Talk.qslide` saves as `Talk.pptx`), and the button shows a spinner and
  ignores taps until the export ends.
- It opens in PowerPoint, Keynote, LibreOffice and Google Slides at the presentation's aspect ratio, with its shapes,
  lines and arrows, text and its formatting, pictures, groups, rotation, stacking order, backgrounds, speaker
  notes and slide transitions (fade, push, wipe and zoom, at their durations).
- Pictures are embedded from the files they name. One that is missing, in a folder the user cannot read, or not a
  PNG, JPEG, GIF or BMP is a gray box carrying its alt text, so the slide keeps its layout.
- Exporting changes nothing in the presentation's folder. A failed one says why and offers **Change**.
- The message reads **Saved as PowerPoint**. **Change** offers the Quark file too, and is remembered (JN-FB-008).
- Step 3 lists PowerPoint, checked, and the Quark file. The Quark file is saved as `Talk.qslide`, and the bar's
  tooltip and the rows read **Download as Quark file** from then on. Closing the list saves nothing.

---

### JN-SL-025: Keyboard shortcuts

**Preconditions:** A presentation is open (JN-SL-004).

**Steps:**

1. Press `?` or F1 anywhere in the editor, or tap **Keyboard shortcuts** (the keyboard button at the end of the tool
   row; **Format** › **Keyboard shortcuts** on a phone).
2. Type in the search box to narrow the list, then tap **Close** or press Esc.

**Expected result:**

- The dialog lists every shortcut by section (editing, selection, text, arrange, view, present), spelled for the
  platform: ⌘ on macOS and iOS, Ctrl elsewhere.
- Searching keeps the shortcuts whose name, section or keys match every word; a search that matches nothing says so.
- `?` typed into a text box or the notes is typed, not taken as a shortcut; F1 still opens the dialog.
- The list scrolls on a phone and at a 2.0 text scale.

---

### JN-SL-026: Align, distribute, match size and group

**Preconditions:** A presentation is open with several elements on a slide.

**Steps:**

1. Select one element and open **Align** in the format row's arrange group (**Format** › **Arrange** › **Align** on a
   phone); pick left, center, right, top, middle or bottom.
2. Select two or more and align them; with three or more, open **Distribute** and space them horizontally or
   vertically; with two or more, open **Match size** and pick **Same width**, **Same height** or **Same size**.
3. With two or more selected, tap **Group**; with a group selected, tap **Ungroup**. Ctrl+G (⌘G) groups and
   Ctrl+Shift+G (⌘⇧G) ungroups on the canvas.

**Expected result:**

- One element lines up with the slide; several line up with the box around them all.
- Distribute leaves the outermost elements where they are and evens the gaps between them; match size takes the
  largest element's size, each element keeping its top-left corner.
- **Distribute**, **Match size**, **Group** and **Ungroup** appear only when the selection allows them.
- Grouping moves nothing and selects the group; ungrouping selects its elements where they were.
- Each command is one undo step and starts the autosave.

---

### JN-SL-027: Copy, cut, paste and duplicate

**Preconditions:** A presentation is open.

**Steps:**

1. Select elements and tap **Copy** or **Cut** in the format row's clipboard group (**Format** › **Clipboard** on a
   phone), or press Ctrl+C / Ctrl+X (⌘C / ⌘X).
2. Show any slide, in this presentation or another, and tap **Paste** or press Ctrl+V (⌘V).
3. Copy text in another app and paste it onto a slide.
4. Select elements and tap **Duplicate** or press Ctrl+D (⌘D).

**Expected result:**

- Copying uses the system clipboard, so elements pasted into another presentation keep their look and pictures; in a
  browser served over plain HTTP, which blocks the clipboard, copy and paste still work inside the app.
- Pasted elements are selected and land where they were copied from, or 16 units right and down when that spot is
  taken, so repeated pastes and duplicates fan out instead of stacking.
- Plain text from elsewhere becomes a new text box in the middle of the slide, one paragraph per line.
- **Paste** is offered with nothing selected; **Copy**, **Cut** and **Duplicate** need a selection.
- Cut, paste and duplicate are one undo step each; copying changes nothing.

---

### JN-SL-028: Import a PowerPoint file

**Preconditions:** Signed in, on `/slides`, with a `.pptx`, `.pptm` or `.ppsx` file on the Quark or on this device.

**Steps:**

1. Tap **Import PowerPoint** in the bar's second row (**Import** on a phone).
2. Tap **From your Quark**, browse to the file and tap it; or tap **From this device** and choose it in the platform's
   picker.
3. If the summary of what was left out appears, read it and tap **Open presentation**.

**Expected result:**

- The picker on the Quark starts in the folder new files land in and lists only folders and PowerPoint files.
- A file from this device is uploaded, streamed, into that folder first, under a numbered name if its own is taken;
  a file that is not a PowerPoint file is refused before it is uploaded.
- "Importing Talk.pptx…" shows with a spinner until the Quark answers. The presentation is written beside the
  PowerPoint file as `Talk.qslide` (or `Talk_(1).qslide` when that is taken) with its pictures in `Talk_media`; the
  PowerPoint file itself is unchanged. Those pictures do not appear in Photos (JN-PH-001).
- Fade, push, wipe and zoom transitions come across with their direction and duration.
- Embedded fonts whose license allows installing or editing with them are copied into `Talk_media` too, and the
  editor draws the deck's text in them. That includes the fonts PowerPoint and Google Slides compress (MicroType
  Express), which come across decompressed. A font that is restricted or preview-and-print only, is too large, or
  cannot be read is left out, and the summary names it and says which of the three it was. When only some styles of
  a typeface were left out, the summary names the style: "The font Roboto Bold doesn't allow copying, so text set in
  it may look different."
- When anything could not come across — charts, tables, SmartArt, video, animations, other transitions, unusual
  shapes — a summary lists
  each kind once with the slides it was on ("Slides 2 and 5", or "Whole presentation"), before the presentation opens.
  Closing it any way opens the presentation.
- The new presentation opens in the editor at its URL (JN-SL-004).
- A damaged or oversized file reads "Quark couldn't read that PowerPoint file. It may be damaged or too large to
  import."; a folder the user cannot write reads "You can't save files in that folder."; anything else reads
  "Couldn't import the presentation." Nothing opens and the page stays as it was.
- Canceling either picker imports nothing.

---

### JN-SL-029: Open a PowerPoint file from Files as a presentation

**Preconditions:** Signed in, on `/files`, with a `.pptx`, `.pptm` or `.ppsx` file in the listing.

**Steps:**

1. Open the file's menu (the three-dot button, or a long press on the row).
2. Tap **Open as presentation**.

**Expected result:**

- The import runs as in JN-SL-028 — progress, then the summary if anything was left out — and the presentation opens
  in the editor on the same drive.
- The entry is offered only on presentations the Quark can import (`.pptx`, `.pptm`, `.ppsx`, `.odp`): not on a legacy
  `.ppt`, a folder, or a file inside an archive.
- Tapping a `.pptx`, `.pptm`, `.ppsx`, or `.odp` file opens it in the read-only presentation viewer (JN-SL-043); legacy binary `.ppt` opens in the generic viewer (JN-FB-019).
- **Open as presentation** is always in that menu for a supported presentation file. It is not behind a switch.

---

### JN-SL-030: Choose a theme

**Preconditions:** A presentation is open (JN-SL-004).

**Steps:**

1. Tap **Theme** in the toolbar, or scroll the properties panel to **Theme** (on a phone: **Format** › **Theme**, which
   opens a sheet).
2. Tap one of the previews: Light, Dark, Warm, Cool or High contrast.
3. Undo.

**Expected result:**

- Each preview is the same sample slide drawn in that theme's fonts and colors; the theme in use is outlined and
  checked, and a screen reader hears it as selected.
- Picking one restyles every slide at once — backgrounds, title and body text, and any color picked from the theme's
  colors — as one undo step, and it is autosaved (JN-SL-009). Colors typed as hex or picked from **More colors** stay
  as they are.
- The slide panel's thumbnails and the presentation (JN-SL-016) are drawn in the theme too.
- A presentation made before themes opens in Light and keeps it from its next save. A slide's colors come from its
  theme alone: they do not change with the app's light or dark mode or its accent color.

---

### JN-SL-031: Slide layouts

**Preconditions:** A presentation is open (JN-SL-004).

**Steps:**

1. With a slide selected, tap **Layout** in the toolbar, or scroll the properties panel to **Slide layout** (on a phone:
   **Format** › **Slide layout**), and tap one of Title slide, Title and content, Section header, Two content or Blank.
2. Move a title placeholder, then tap **Reset slide to layout**.
3. Tap **+** in the slide panel.
4. Long-press **+**, or tap the chevron beside it, and pick a layout (on a phone, also **Insert** › **New slide**).

**Expected result:**

- The layout in use is outlined and checked. Changing it keeps what was typed: text moves into the matching slots, and
  text with no slot left stays on the slide as an ordinary box. Empty slots read their prompt ("Click to add title").
- Reset puts the placeholders back where the layout has them and returns their text to the theme's style.
- **+** adds a slide after the selected one on the same layout; the menu adds one on the layout picked. Each is one
  undo step.

---

### JN-SL-032: Theme colors in the color controls

**Preconditions:** A presentation is open with a shape or text box selected (JN-SL-021).

**Steps:**

1. Open **Fill color**, **Outline color**, **Text color**, or the properties panel's **Slide background**.
2. Pick a swatch under **Theme colors**, such as Accent 1.
3. Choose another theme (JN-SL-030).

**Expected result:**

- **Theme colors** lists the theme's ten roles — Background, Text, Background 2, Text 2 and Accent 1 to 6 — drawn in
  the current theme, before **More colors** and the hex field.
- A theme color follows the theme: after step 3 the shape or text takes the new theme's Accent 1. The hex field shows
  the color's value in the current theme.
- In a presentation with no theme, the theme colors are the app's own, as the slide is drawn.


---

### JN-SL-033: Find and replace

**Preconditions:** A presentation with text on several slides is open (JN-SL-004).

**Steps:**

1. Press **Ctrl/Cmd F**, tap **Find and replace** in the toolbar, or on a phone tap **Format** › **Find and replace**.
2. Type a word. Press **Enter** or tap **Next** to step through the matches, and **Shift Enter** or **Previous** to
   step back.
3. Press **Ctrl/Cmd H**, or tap the replace toggle, type a replacement, then tap **Replace** and **Replace all**.
4. Press **Undo** after each.
5. Press **Escape**, or tap **Close**.

**Expected result:**

- The bar sits along the bottom of the editor, above the keyboard on a phone, and the counter reads "1 of N", or "No
  results".
- Every match is highlighted on the canvas, and the current one is selected; stepping to a match on another slide shows
  that slide, and past the last match wraps to the first.
- **Replace** changes the current match and moves to the next; **Replace all** changes every match on every slide. Each
  is one undo step, and the presentation autosaves.
- Closing the bar clears the highlights.

---

### JN-SL-034: Share a presentation, and open one that is view only

**Preconditions:** A presentation is open in the editor (JN-SL-004), or listed on `/slides`.

**Steps:**

1. On `/slides`, open a presentation row's menu and choose **Share**, or in the editor tap **Share** in the bar (on a
   phone, **More** › **Share**).
2. Tap someone's face to let them view it, or open **Manage access** and pick a person or group and a level: **Can view**, **Can edit** or **Owner**.
3. As a person with **Can view**, open the presentation from your Slides list and make an edit.

**Expected result:**

- The share sheet is the one Files uses, titled with the presentation's name, **Send with another app** included (JN-FB-067).
- The person sees the presentation in their Slides list. With **Can edit** they edit as the owner does.
- With **Can view** the editor opens, and the first save the Quark refuses turns it view only, with no error message:
  the bar shows a lock and **View only** (on a phone, "View only" after the slide position under the title) in place
  of the save chip, and nothing is saved again.
- In view-only mode the toolbar's tools and formatting, undo and redo, the properties fields, the slide panel's add,
  duplicate, delete and reorder, the speaker notes field and editing on the canvas are off, and Insert, Theme and Slide
  layout are gone from a phone's menus.
- Selecting slides, zoom, **Find** (without replace), **Present** and **Export** keep working. On the canvas, tapping,
  marquee-dragging and Tab still select elements and table cells, Ctrl or Cmd C copies them, and the slide pans and
  zooms; nothing can be moved, resized, deleted, pasted or typed into, and selected elements show no handles.
- Pictures from folders the viewer cannot read show a lock instead of the image.
- If two people edit at once, the last save wins; there is no merge.

### JN-SL-035: Choose a slide's transition

**Preconditions:** A presentation with at least two slides is open in the editor (JN-SL-004), and the person can edit it.

**Steps:**

1. Select a slide. Tap **Transition** in the toolbar, or find **Transition** in the properties panel (on a phone:
   **Format** › **Transition**, which opens a sheet).
2. Pick **None**, **Fade**, **Push**, **Wipe** or **Zoom**.
3. For **Push** or **Wipe**, pick the direction the slides travel: **Left**, **Right**, **Up** or **Down**.
4. Drag the length slider between 200 and 2000 ms; the number beside it follows.
5. Tap **Preview** to play the transition once in the panel, from the slide before into this one.
6. Tap **Apply to all slides** to use it for the whole presentation.

**Expected result:**

- Each choice is one undo step and starts the autosave; a drag of the slider is one step.
- A slide with a transition shows a small marker on its thumbnail in the slide panel; a screen reader hears "Slide 2,
  Push transition, left".
- The direction appears only for Push and Wipe, and the length only for a kind other than None.
- **Apply to all slides** sets the presentation's transition and clears every slide's own, as one undo step.
- Presenting plays the transition when arriving at the slide (JN-SL-016); with reduced motion on, the preview and
  the show use a short fade instead.
- In view-only mode (JN-SL-034) the panel shows the transition with its choices off, and the toolbar chip and the
  phone's menu entry are gone.

### JN-SL-036: Insert a table

**Preconditions:** A presentation is open in the editor (JN-SL-004), and the person can edit it.

**Steps:**

1. Tap the table button in the toolbar's tool row (on a phone: **Insert** › **Table**, which opens a sheet).
2. Hover or drag across the 8 by 8 grid to pick a size, or set **Rows** and **Columns** with their − and + buttons
   (up to 20 each). It starts at 3 by 3, and reads the size, such as "4 × 3 table".
3. Tap a square of the grid, or **Draw**, then click the slide to place the table at its default size, or drag to
   size it.
4. Or tap **Insert** to put it in the middle of the slide — the way in from the keyboard.

**Expected result:**

- The picker closes; while the table tool is armed its button is lit.
- The table has a header row and banded rows in the theme's colors, and is selected once placed.
- Inserting is one undo step and starts the autosave (JN-SL-009).
- In view-only mode (JN-SL-034) the table button and a phone's **Insert** menu are gone.

### JN-SL-037: Edit a table

**Preconditions:** A slide with a table is open in the editor (JN-SL-036), and the person can edit it.

**Steps:**

1. Select the table, or tap a cell of the selected table and drag (or Shift and the arrow keys) to select cells.
   Double-click a cell, or press Enter or F2, to type in it.
2. In the toolbar's **Table** group (on a phone: **Format** › **Table**), insert a row above or below or a column left
   or right, delete the selected cells' rows or columns, merge or unmerge cells, and turn the header row and banded
   rows on or off.
3. Pick a **Cell color** — the theme's colors first, then swatches and a hex code; **Table color** goes back to the
   table's own — and a **Borders** preset: all, outside, bottom or none.
4. **Distribute rows and columns** evens out the rows' heights or the columns' widths.
5. With cells selected, the text controls — bold, italic, font, size, color and alignment — format the cells' text.
6. The properties panel (on a phone: **Format** › **Properties**) shows the table's position and size, its rows by
   columns, and switches for the header row and banded rows.

**Expected result:**

- With cells selected the commands act on those cells; with the whole table selected, on the whole table (rows and
  columns are added at its edges, and its rows or columns are deleted with the cells selected only).
- Each command is one undo step and starts the autosave.
- In view-only mode the **Table** group is gone and the properties panel's switches are off to input.
- With a table selected, the keys in the shortcuts dialog's **Tables** section work: Enter or F2 edits a cell, the
  arrow keys move between cells, Shift and an arrow grows the selection, Tab and Shift+Tab step through the cells (in
  the cell editor too), Delete empties them and Esc lets go of them.

### JN-SL-038: Insert a chart

**Preconditions:** A presentation is open in the editor (JN-SL-004), and the person can edit it.

**Steps:**

1. Tap the chart button in the toolbar's tool row (on a phone: **Insert** › **Chart**, which opens a sheet).
2. Pick **Bar chart**, **Horizontal bar chart**, **Line chart**, **Pie chart** or **Area chart**; each tile shows a
   small live preview in the presentation's theme colors.
3. Tap **Draw**, then click the slide to place the chart at its default size, or drag to size it.
4. Or tap **Insert** to put it in the middle of the slide — the way in from the keyboard.

**Expected result:**

- The picker closes; while the chart tool is armed its button is lit.
- The chart holds sample data — four quarters by three series (one series for a pie) — in the theme's accent colors,
  and is selected once placed.
- Inserting is one undo step and starts the autosave (JN-SL-009).
- In view-only mode (JN-SL-034) the chart button and a phone's **Insert** menu are gone.

### JN-SL-039: Edit a chart

**Preconditions:** A slide with a chart is open in the editor (JN-SL-038), and the person can edit it.

**Steps:**

1. Select the chart. In the toolbar's **Chart** group (on a phone: **Format** › **Chart**), pick another chart type,
   type a **Chart title** (on a phone: **Title…** opens the properties sheet), and turn **Legend**, **Data labels**
   and **Gridlines** on or off.
2. Open **Series colors** and pick a color for a series — the theme's colors first — or **Use theme colors** to go
   back to the theme's accents.
3. Tap **Edit data**, or press Enter with the chart selected. Edit the series names across the top, the categories
   down the side and the values between; use **Add series**, **Add category** and the remove buttons; or copy cells
   from a spreadsheet and tap **Paste** to replace the data. Tap **OK**.
4. The properties panel (on a phone: **Format** › **Properties**) shows the chart's position and size, its type and
   how much data it holds, and its title.

**Expected result:**

- Each change is one undo step and starts the autosave; the whole data sheet is one step, applied on **OK** only.
  **Cancel** changes nothing.
- A value that is not a number is flagged "Enter a number." and keeps **OK** off; a blank value counts as 0.
- Data past 50 series, 500 categories or 5,000 values, or a paste with no table on the clipboard, is refused with a
  message saying why, and the sheet keeps what it had.
- A pie chart draws its first series only and has no gridlines to turn on.
- In view-only mode the chart can still be selected and read by a screen reader, but the **Chart** group is gone,
  Enter does nothing, and the properties panel's title takes no input.

---

### JN-SL-040: Resize and hide the slide list and the properties panel

**Preconditions:** JN-SL-004, on a window at least 900 pixels wide.

**Steps:**

1. Drag the edge between the slide list and the canvas to the right.
2. Drag the edge between the canvas and the properties panel toward the canvas.
3. Reload the page.
4. Drag the properties panel's edge back toward the window edge, past 100 pixels wide.
5. Choose **Hide slides** in the toolbar, then reload the page.
6. Choose **Show slides**, then drag the slide list's edge toward the window edge, past 100 pixels wide.

**Expected result:**

- In steps 1 and 2 each pane widens with the pointer, up to 480 pixels or half the window, whichever is smaller,
  and the canvas shrinks to fit.
- After step 3 both panes keep the widths from steps 1 and 2.
- After step 4 the properties panel is hidden, and the toolbar's **Show properties** brings it back.
- After step 5 the slide list is hidden, still hidden after the reload, and the canvas takes its room.
- In step 6 **Show slides** brings the list back at its width, and the drag hides it again.

**Notes:**

- A double-click on an edge resets that pane's default width. Arrow keys resize from the keyboard.
- The slide list's hidden state is kept per device; the properties panel opens again on every visit.
- Below 900 pixels the slide list is a strip, across the top or, on a phone, under the slide, and nothing changes.
  Between 860 and 900 pixels the toolbar shows but the slides are still a strip, so there is no **Hide slides**
  there.

---

### JN-SL-041: Edit a presentation on a phone

**Preconditions:** JN-SL-004, on a phone or a window narrower than 600 pixels.

**Steps:**

1. Look at the editor.
2. Tap **Text** in the bottom toolbar and tap the slide; then open **Shape** and pick a star.
3. Tap the dashed **+** tile at the end of the thumbnail strip.
4. Long-press a thumbnail and choose **Move later**, **Duplicate** or **Delete**.
5. Tap **Layout** in the bottom toolbar, then **Undo**.
6. Open **More**.

**Expected result:**

- The bar holds the back arrow, the presentation's name over "Slide 1 of N · Saved", **Present** and **More**, and
  nothing else (#4230).
- The slide fills the screen's width less 8 pixels on each side, at its aspect ratio, right under the bar.
- Under it, a strip of small thumbnails, about 96 by 54, the selected one outlined, ends in a dashed **+** tile.
- Along the bottom, **Text**, **Image**, **Shape**, **Layout** and **Undo**, each at least a 44 pixel target.
- Step 2 places a text box, then arms the star. Step 3 adds a slide after the selected one and selects it.
- Step 4 opens the slide's menu, the same as a right-click on a wide window; a thumbnail has no **⋮** of its own.
- Step 5 opens the slide layout picker in a sheet; **Undo** takes back the last change.
- **More** holds **Redo**, the save state (**Saved**, or **Retry save**), **Speaker notes**, **Insert** and **Format**
  as submenus, **Share**, **Version history** (JN-SL-042) and **Download**.
- A view-only presentation (JN-SL-034) turns the bottom toolbar and the **+** tile off, and **More** has no **Redo**,
  save row or **Insert**.

---

### JN-SL-042: See a presentation's version history from the editor and restore a version

**Preconditions:** JN-SL-004, `Talk.qslide` on the internal drive, saved at least twice so the Quark holds an
earlier version of it.

**Steps:**

1. Make an edit, then, before the save chip says **Saved**, tap the history button in the bar (on a phone, **More**
   then **Version history**; between 600 and 860 pixels, **Format** then **Version history**).
2. Tap **Preview** on an earlier version, go back, and tap **Compare**.
3. Go back, tap **Restore** on that version and confirm.
4. Close the sheet and tap **Undo**.

**Expected result:**

- The edit is saved before the sheet opens, so the sheet's newest state, and **Name current version**, are what was
  on screen. If that save fails, the editor says it couldn't save the presentation and the sheet does not open.
- The sheet is the one Files opens (JN-FB-046, JN-FB-052): titled "Version history · Talk.qslide", with the same
  rows, names, **Preview**, **Compare**, **Name current version**, restore confirmation and "Before restore" backup.
- After the restore the sheet says "Restored", and the editor behind it reloads the presentation from the Quark,
  open at the slide position it was showing.
- **Undo** is off after the restore: the editor's undo steps were edits to the file before the restore. The way back
  is restoring the "Before restore" version from the same sheet.

**Notes:**

- A presentation on a USB drive keeps no versions, so the editor offers no **Version history** for it.
- A view-only presentation can open the history and preview or compare versions; a restore is refused and says so
  in the sheet.

---

### JN-SL-043: Read a PowerPoint or OpenDocument presentation, present it, open it as Quark slides, and inspect its properties

**Preconditions:** User is logged in with the Files app grant, and a `.pptx`, `.pptm`, `.ppsx`, or `.odp` file exists on the quark.

**Steps:**

1. Tap the presentation in Files, or navigate directly to `/presentation/<path>` (or `/view/<path>`, which redirects there).
2. Step between slides with the previous and next controls (or the left thumbnail strip on a wide window), and toggle speaker notes.
3. If the import-warnings banner appears, dismiss it.
4. Tap **Properties** (the info icon button) in the app bar.
5. Close the sheet and tap **Present** in the app bar, then leave the presenter.
6. Tap **Open as Quark slides** in the app bar (when the account holds the Slides app grant).
7. Tap **Download** in the app bar.

**Expected result:**

- The read-only presentation viewer (`PresentationViewerPage`) opens at `/presentation/<path>` (keeping `?serial=<device-serial>` and optional `?slide=<N>`) and renders the deck on `SlideCanvas.readOnly` with a "Slide N of M" counter, previous/next controls, a thumbnail strip on wide windows, and a speaker notes toggle.
- When the server reported skipped or simplified items (`X-Quark-Import-Warnings`), a dismissible notice appears at the top.
- **Properties** opens a bottom sheet showing saved metadata from `GET /api/v1/previews/properties` with the viewer's parsed slide count taking precedence, labeled "Counts from this preview.". If loading fails, a plain error message and **Retry** are shown.
- **Present** opens the full-window presenter at `/slides/<path>/present?slide=<N>` using the already-loaded deck, starting on the active slide.
- **Open as Quark slides** imports the deck into a sibling `.qslide` without changing the original; if anything was left out, a summary dialog offers **Open** or **Not now** before opening the editor (back returns to `/presentation/<path>`).
- **Download** saves the original file.

**Notes:**

- **Open as Quark slides** is hidden when the account does not hold the Slides app grant.
- Macros in `.pptm` files and scripts in `.odp` files are never opened.
- Legacy binary `.ppt` has no reader and stays on the generic viewer (`GenericFileViewerPage` at `/view/<path>`).
