# CropTack design guidelines

[简体中文](DESIGN.md) · [Design decisions](#design-decisions) · [Interaction](#interaction) · [Icons and text](#icons-and-text) · [Tool options](#tool-options) · [Interactive guide](Design/guide.html) · [Design tokens](Sources/DesignTokens.swift) · [Window inventory](WINDOWS.md) · [Development](DEVELOPMENT.md)

Keep the capture or pinned image in view. People should be able to see the selection, predict the next action and leave at any time. Choose a component before deciding placement, hierarchy and behavior. Measurements below use macOS logical points (pt) unless they describe the underlying image, annotation text or strokes.

## Design decisions

Start a review with three questions. What does the person need to see now? Where are they likely to click next? Will that action change the desktop, the original content or the output?

- **Keep frequent actions within reach.** Reserve the main row for ongoing status, time-sensitive actions and a way to finish. Put less frequent choices in the expanded surface and give read-only information less prominence. Show shortcuts in menus or tooltips. Leave space open until a new control has a clear use.
- **Compact layouts can have several rows.** Expand related options from the control that opens them, on the same translucent system material. Keep the main row, the target under the pointer and the order of actions stable when space permits. Align labels and switches in separate columns. Group or wrap controls before shrinking type, reducing hit targets or dropping essential words. Use motion to show where options come from and respect Reduce Motion.
- **Distinguish the interface from the result.** Give visibility, capture scope and output separate controls and state. Name the target explicitly. “Show Recording Controls” changes the desktop. “Record CropTack Windows” changes the video. Provide another discoverable way to restore a control before letting it hide itself.
- **Make state visible.** Use familiar symbols for immediate actions, switches with stable labels for ongoing settings and separate controls for independent inputs. Drive feedback with real data. Use the accent for selection and reversible states. Reserve semantic system colors for their intended meanings. Shape, position or text should convey state in a still frame and in an inactive window.
- **Write what helps people decide.** Offer familiar choices and show exact values where people verify the result. Name the action and its target. Listing unrelated things that stay the same can suggest a link between them. Use “Record System Audio” and “Black Out Video” without adding assurances about playback or audio settings. Keep scope, risks and recovery instructions that could change a decision.

When several designs are plausible, compare interactive prototypes on the same task. A layout from one version can work well with an interaction from another. Check materials, optical alignment, focus and both languages in native windows. For actions that affect output, inspect the resulting file.

## Choosing a component

| Purpose | Component | Placement and dismissal |
| --- | --- | --- |
| Dimensions or keyboard hints | [SelectionLabel](Sources/FloatingSurface.swift) | Dimensions follow the selection. Keep hints clear of the selection, dimensions and tools. Hide optional hints if space runs out. Keep errors visible. |
| Capture and pin markup | [CaptureTools](Sources/CaptureTools.swift) | Start 9 pt below the selection and flip above when needed. Follow the pin without changing zoom. Scroll the tools before adding another row of options. |
| Edit dimensions | [SizeEditor](Sources/SizeEditor.swift) | Replace the dimension label in place or center the panel in the overlay before selection. Tab changes fields, Return applies and Esc cancels. |
| Review a detected URL | [LinkStrip](Sources/LinkStrip.swift) | Attach 8 pt below the pin or flip above. Preview leaves focus alone. Enable Open only while editing a valid address. |
| Zoom or opacity | [PinFeedback](Sources/PinFeedback.swift) HUD | Anchor 8 pt outside the pin and adapt at screen edges. Keep opacity independent of the pin. Let pointer events pass through. |
| Results or recovery | [PinFeedback](Sources/PinFeedback.swift) notice | Center one notice at a time near the bottom of its window or available screen. Accept clicks only for a recovery action. |
| QR codes and barcodes | [ScanStrip](Sources/ScanStrip.swift) | Keep the main action, details and close control on one row. Expanded text is selectable and scrolls internally. |
| Scrolling capture | [Scrolling](Sources/Scrolling.swift) | Keep the panel outside the capture area where possible. Anchor its top and actions during expansion. At the limit, highlight Save Segment and Continue if available. Collapse to highlight Pin again. |
| Area recording | [RecordingBar](Sources/RecordingBar.swift) | Keep controls outside the area when possible and reachable even on a full display. Drag the timer to move them. Expand options in place. Keep Stop and Show Recording Controls in the menu bar. |
| Settings, menus, permissions and files | Native controls | Reuse the settings window. Use system menu selection, key equivalents, disabled states, permissions and file panels. |

## Materials and shapes

- **Native glass.** Use one [FloatingSurface](Sources/FloatingSurface.swift) per surface. Use `NSGlassEffectView` on macOS 26 and later, with the popover material of `NSVisualEffectView` on earlier systems. Sample inside the window for capture overlays and behind the window for standalone panels. Keep content above a single live material layer.
- **Visual hierarchy.** Favor room for content. Use material, weight and spacing to group controls. Emphasize one action per group. Passive hints accept no input. Keep HUD shadows subtle.
- **Spacing.** Allow 4 pt within groups and place dividers in gaps. Use 8 pt outside a pin or for compact padding, 12 pt for body padding and 11 pt horizontally for hints. Wrap or truncate long text and provide access to its full content.
- **Corners.** Give a pill a radius of half its single-row height and retain that radius when it expands. Fixed-size and scrolling panels use 22 pt. Circular swatches measure 16 pt across on 24 pt centers. Collapse swatches and style groups before scaling the row uniformly.
- **Precision.** Compare visible strokes, negative space and the center line. Keep font sizes and targets stable while adjusting artwork within its template.

## Sizes and alignment

| Component | Dimensions in pt | Layout |
| --- | --- | --- |
| Dimensions / hint | Heights 22 / 24 | Horizontal padding 8 / 11. Use tabular digits. |
| Toolbar | Height 36, radius 18 | Standard targets 30 × 30, wide targets 32 × 30, circular highlight 26 across. |
| Options | Add 29, control height 26 | Use 32 pt centers for adjacent round options. Center the visible group. Collapse controls into menus first and preserve main toolbar spacing. |
| Size editor | Inline 356 × 38, fixed 352 × 193 | Center the units, locks and confirmation with the fields. Ratio and size locks are independent. |
| Link | Main row 34, width 160–480 | Reserve 32 on each side. Center each icon 17 from the adjacent edge. Errors add 19 below the row. |
| HUD / passive notice / recovery | 28 / at least 30 / at least 36 | Recovery button height 26. Measure text with its actual font. Grow vertically and center the contents together. |
| Scan bar | Height 36, buttons 28 | Detail viewport 22–112. Preserve the main row on expansion. |
| Scrolling capture | Width 274, collapsed height 174 | Expand up to 520 within the usable screen. Button height 24. |

### Capture guides

When drawing or resizing a selection, use 1.5 pt dashed crosshairs by default and thirds in the accent color at 90% opacity. Black or white strokes in the gaps keep the guides visible against similar colors. In the 17 × 17 pixel magnifier, solid lines of the same color meet the target box on all four sides. Leave the pixel inside clear. Near screen edges, move the crosshairs with the sampled pixel. G toggles the chosen aids for this capture without changing the selection, exported image or undo history.

Capture → Customize Guides previews changes on a light and dark sample. Select at least one of crosshair, thirds and magnifier. The main switch controls only these three aids. Choose 1, 1.5, 2 or 2.5 pt at 50%, 70%, 90% or 100% opacity. The outside mask offers 20%, 34% (default), 50% or 65%. The border offers 1, 2 (default) or 3 pt. Magnifier cells measure 6, 8 (default) or 10 pt with a fixed 1.5 pt reticle. Handles and hit areas stay unchanged. Tab moves focus, Space toggles a checkbox or opens a menu, and arrows select a value. Restore Guide Defaults changes the draft. Return saves for future captures and Esc discards changes. Size editors remember the last successfully applied unit.

Fewer hints keeps essential steps and errors visible. Manual scanning with ⌘B remains available when automatic suggestions are off. Pin shadows offer Off, Light and Standard. Light halves the shadow layer opacity.

### Canvas guides

Use thin accent outlines for selected marks, a dashed marquee with a light fill for selection and thin alignment guides while moving. Short end ticks show equal spacing. Appearance offers 1 (default) or 1.5 pt guides. Disable snapping or choose 2, 3 (default) or 5 pt. Convert through pin zoom into image coordinates. Hold Control to hide guides and suspend snapping. Keep guides out of exports and undo history.

### Toolbar geometry

Standard width 30 plus a 4 pt gap gives a 34 pt pitch. Adjacent highlights have 34 − 26 = 8 pt of clear space. Place all tools, paging arrows, history and output actions on the same axis. Target width affects hit testing only. Keep margins symmetric and dividers within gaps. Scrolling moves only the tool viewport. Hover, press, selection, disabled state and theme changes preserve the centers.

Show editable stroke width, font size, brush size and opacity with units and vertically stacked arrows. Scroll over a number to adjust it or hold Shift for larger steps. The pen cursor shows a round or square tip with the selected color and opacity, no outline and a centered hotspot. Convert source pixels at the current canvas scale. Draw the cursor at least 4 pt across while keeping actual strokes in source pixels. For Pen, Mosaic and Blur brushes, hold Shift to start a horizontal, vertical or 45° segment at the current tip. Center the cursor on the snapped endpoint. Release Shift to keep that segment and continue freehand from its end. Repeated switches within one stroke share one undo step. When drawing lines, arrows or polygons, the crosshair also follows the snapped endpoint. Keep the round and square tips of Pen, Mosaic and Blur ready to paint over earlier strokes. Only a Shift-click with Pen connects to the last stroke. Dragging back to the starting point never connects. Hold V for temporary selection or Command-click a stroke. Esc cancels a drag and ⌘Z undoes a completed stroke.

### Optical alignment

1. Use medium SF Symbols at 14 pt, 13 for text styles and 11 for paging. Use semibold for the Open arrow. Route custom art through `FloatingSymbol.centered` as well. Preserve aspect ratio, vectors and template tinting.
2. Render a 20 × 20 pt template at 2×. Pixels at least 25% opaque define visible bounds. Weight all pixels by alpha at their pixel centers to estimate the ink centroid.
3. Average the bounding-box center and the centroid. For symmetric art with less than 0.1 sample pixel of antialiasing noise, use the bounds center. Round offsets to whole sample pixels and account for opposite bitmap and AppKit Y axes. Cache by symbol, size and weight. Draw from the original.
4. Measure the final rendering. At 2× keep the estimated center within one device pixel (0.5 pt) of the circle center. Inspect actual and enlarged views, especially pointers, pins, download arrows, locks and eyedroppers. Check direction, stroke weight and space around tips.

## Color and typography

Use dynamic system colors including `labelColor` and `secondaryLabelColor`. Use [AppColor.accent](Sources/AppColor.swift) for primary actions. Choose black or white foregrounds from relative luminance. Use a 32% accent overlay on selected tools. Link preview uses 16%, editing 32% plus an outline. Pair green, blue, orange and red with distinct symbols and text for success, information, warning and error. Use black on yellow for scans. Annotation colors belong to the image and stay constant across themes.

| Use | Size and weight | Token |
| --- | --- | --- |
| Fixed panel title / value | 15 Semibold / Medium | panelTitle / panelSize |
| Scrolling heading / detail / size input | 13 Semibold / Regular / Medium | heading / body / size |
| Scan action / notice / address | 12.5 Semibold / Medium / Regular | scanAction / notice / address |
| Hint and buttons / dimensions and HUD | 12 Medium / Semibold | hint / digits |
| URL error | 11.5 Medium | error |

Use system fallback fonts, tabular digits for changing numbers and actual font metrics for centering. Round link input line height up to an even number. Settings use native controls, 12 pt group radii, a 21 pt semibold app name, 13 pt medium groups and 12 pt regular descriptions. Size for both languages. Annotation text follows image coordinates independently of interface typography.

## Interaction

Specify what changes, how people discover the control, how they see results and how they recover. Share names, order, gestures and feedback across captures and pins. Provide a visible control or input alternative to gestures. Try the examples under Interaction in the [offline guide](Design/guide.html).

### Experimental recording

Recording starts disabled in General. Use the menu or press ⌘R on an unmarked rectangle. Explain that the area is fixed and alerts can enter it. Use familiar 1080p and 1440p labels based on 16:9, with long-edge limits of 1920 and 2560 px. Preserve the selected aspect ratio, show the actual output dimensions separately and never upscale. Press Return to start. Esc cancels the countdown or returns to selection. Check screen recording access before each recording or retake and again after a countdown. Start again explicitly after granting access.

- **Main row.** Put the timer on the left. Follow it with microphone, system audio, blackout, disclosure and Start or Stop. Reuse the editor’s round buttons and optical alignment. Start and Stop share the rightmost position. Return focus to the original app while keeping the bar movable. Reuse the app’s menu bar icon. Put Stop first in its menu and show ⌃⌥⌘R there when registered.
- **Input feedback.** The microphone and speaker control independent sources. Start with both off. A slash indicates off. An enabled but quiet input has no waves. Each icon responds to its own level before mixing. Blackout turns the video black while the timer and active audio inputs continue. Highlight Restore Video with the accent color.
- **Expanded options.** Give Highlight Clicks and Record CropTack Windows separate rows. The latter starts off for each recording and controls whether the video includes the bar, pins and settings within the selection. Show Recording Controls in the menu independently controls desktop visibility. Always exclude the area border. Draw click highlights independently. Use a hollow ring on press, leave a gap for right clicks, follow drags and fade on release. During recording, show pointer status and quality as read-only information in the footer.

Open the editor as soon as recording succeeds. Save the complete original in the background. Show the saving state or filename in the title and offer Show in Finder on success. Keep the timeline visible below the video with the entire clip initially selected. Drag either handle or press I or O to align it with the playhead. Esc cancels a drag. ⌘A selects all. Space plays up to the selection end. Show the format and duration for ⌘S. Exporting a selection preserves the timeline. Only offer a file drag for a matching output.

Order the bottom actions as Undo, Redo, Delete and More. On trash hover show the affected segment in red and the remaining duration. Disable deletion when all is selected. Click or press Delete to join the remaining sides. Use More to trim before further edits. Offer retake only for recordings with a known capture area in this session. ⌘Z and ⇧⌘Z restore the timeline, selection and playhead. Confirm before discarding unexported edits. Closing a preview leaves submitted exports running.

In General, use Save Location beside Screen Recording to select Downloads (the default), another folder or Set Filename Prefix. Tab to the menu, press Space to open, Return to confirm or Esc to cancel. Hover for the folder path. Clear the prefix to restore CropTack. Append the local recording start time and add a number for duplicates. If the chosen folder fails, try Downloads and notify the user without changing the preference. If both fail, keep a preview and offer a manual save with ⌘S. A one-time folder change leaves the preference intact.

Under Recordings and Exports, choose Recording History or Open Video. Show the last 100 saved files, newest first. Search filenames, use arrow keys to select and press Return or double-click to edit. Removing an entry keeps the file. Undo the last removal with ⌘Z before closing. In the history window press ⌘O to open a local MP4 or MOV, or Esc to cancel. Do not register as a video file handler with macOS. Reuse the existing editor when reopening a file. Report missing or unsupported files. Export edits to a separate MP4.

### Icons and text

Before considering width, decide what someone needs to know before clicking. **Omit the action label only when the target and outcome are clear without hovering.**

| Choice | When to use it | Example |
| --- | --- | --- |
| Icon only | Familiar, frequent, context-specific actions that are easy to reverse or have another confirmation step. | Undo, Redo and paging in fixed positions. An inline checkmark applies the visible dimensions. The cross exits that editor. |
| Explicit text | Similar actions, important consequences, scope decisions or missing context. | Apply Size, Save Segment and Continue, Discard Changes. Name the outcome before losing unsaved work. |
| Icon with text | The symbol aids scanning, while text identifies the target, value, status or next step. | Keep the address between the link symbol and Open arrow. Explain errors and provide a clear action such as Retry. |

- **Context.** A chain between width and height locks the ratio. In Settings, label it “Lock aspect ratio”. Distinguish the ratio lock from the size lock. Pair a standalone ↗ with “Open link”. Give adjacent actions distinct labels if the same symbol could describe both.
- **Semantics.** Decorative icons have no hover behavior, Tab stop or repeated announcement. An icon and label form a single button. Give toggles stable names and expose their state beyond color. Give icon buttons localized names, tooltips and applicable shortcuts. Keep risks and prerequisites visible.
- **Narrow layouts.** Remove redundant decoration or move secondary actions first. Page tool groups. Keep units and provide access to full URLs. Preserve the verb and object for primary, destructive and recovery actions. Verify each language at its intended font size.

### Tool options

Try [Tool options in the interactive guide](Design/guide.html). Captures and pins share these controls. The demo shows only relevant tools and history. Preserve main toolbar order, spacing and fixed actions. See the [user guide](GUIDE.md) for shipped behavior.

Use symbols for types, previews for styles and numbers with units for values. Keep the same property in the same position. Retain text for font names, color values and visually ambiguous options. Give adjacent pixel fields distinct identifying icons within each target.

| Tool | Options in order | Behavior |
| --- | --- | --- |
| Mosaic and blur | Grid or soft circle, region or round/square tip, brush size, block size or blur radius | Reflect the effect in the main icon. Hide brush size for regions. Match pen tip order and footprint. Switching effects keeps the region and strength. Changing between region and brush applies to the next stroke. Ignore empty regions. Sample only the image and underlying marks inside the crop. Match picked colors to copied and exported pixels. Commit the current stroke before ⌘C or ⌘S. |
| Number | Swatches, badge, format, diameter, selected index | Compare filled and outlined circles and rounded squares plus text alone using one glyph. Preview 1, A and a. Continue from Z to AA. Diameter uses source px. Hide the unitless index without a selection. Edit only the current badge. |
| Lines and arrows | Swatches, line or arrow, path, pattern, start, end, line width | Use four 32 × 24 pt buttons and 32 × 22 pt menu items. Reuse each 20 × 20 pt template at the same scale and align the chevrons separately on the right. Show two full dashes or five dots. Show tips alone, pointing left at the start and right at the end. |
| Shape | Swatches, rectangle/ellipse/polygon/freeform, outline/fill, line width | Match the outline and fill icons to the shape. Hide width for fill and restore it for outline. |
| Image frame | Thumbnail menu from the toolbar | Compare a fixed sample crop without a frame, in light and dark windows, on a mist gradient and on white paper. Retain names and selection. Apply to the whole output and keep source and annotation coordinates intact. |

On solid badges, choose black or white text by luminance. Keep the chosen color on outlines and plain text, adding a contrasting stroke on complex backgrounds. Fit glyphs using measured bounds and padding. Preserve diameter, center and target. Test 1, 888, 1000 and AA on white, yellow and dark colors.

**Shared layout.** Line and arrow modes, text styles, shapes, brush tips, badges and effects share a 32 pt pitch. Font and line menus share a 24 pt button height and an 8 × 6 pt chevron template. Allow room for text. Limit the diameter symbol to 15 × 15 pt of visible ink and the plain digit to 12 pt in height. Compare stroke weight and whitespace across tools side by side.

**Shared colors.** [AnnotationPalette](Sources/AnnotationPalette.swift) provides the same eight presets, custom color and screen sampler. Reserve space for the widest style group. Collapse presets and custom color into a 20 pt current swatch first. Keep the sampler visible until it must move into the menu, then collapse shapes to the current sample. Badges always use the current swatch and can collapse their styles. Scale the row uniformly only as a last resort. Click the swatch or use Tab and Space, arrow keys and Return. Esc cancels. Color applies to the current annotation or next stroke. ⌘Z undoes a change to an existing annotation.

Use 32 pt centers and 26 pt circular highlights. Separate groups with gaps or dividers and recenter visible controls. Keep color, selection and output distinct. Include the property in help and accessible names and expose the selected option.

**Numeric fields.** Place the property icon to the left. In a 54 × 26 pt field, place 12 pt tabular digits and the 11 pt secondary unit on one baseline with a 3 pt gap. Center their combined measured width. Recenter when the digit count changes and keep digits stationary as arrows appear or disappear. Center a unitless index in its editable area. The badge color swatch opens the palette directly without a dropdown chevron.

**Inline steppers.** Show px or % at rest. On hover, replace the unit with two roughly 6 × 3 pt chevrons, each with an 18 × 13 pt target. Restore the unit on pointer exit. Keep arrows visible when a stepper button has keyboard focus. Include the unit in the accessible field name. On devices without hover, show units and steppers side by side. Test pointer entry, exit and Tab navigation with 5 px, 256 px, 100% and a four-digit index.

Preview keyboard and pointer changes immediately. Support typing, steppers and scrolling. Right-click the diameter, index, block size or blur radius for presets. Return or Tab commits, Esc cancels or closes the menu. Each style change and continuous adjustment on one target has its own undo step.

### Wheel and numeric input

**Give each gesture one purpose.** Resolve the pointer location before direction and modifiers. Only visible, enabled values accept adjustments. Treat the number, unit and steppers as one target. Consume adjustments at a boundary or during text input to prevent accidental pin zoom.

| Pointer location | Scroll | Other input |
| --- | --- | --- |
| Smart selection before confirmation | Cycle through element, region, window and screen | Click to confirm. During manual scrolling capture, the source window scrolls. |
| Toolbar icons and gaps | Browse tools without changing selection | Swipe horizontally or use arrows. Keep history and output fixed. |
| Toolbar value | Scroll up to increase or down to decrease | Shift accelerates. Horizontal gestures browse tools. Provide direct input and steppers for editable values. |
| Capture or pin canvas with Pen | Adjust brush size. Freeze settings during a stroke. | Command-scroll or Control-scroll adjusts brush opacity. Shift accelerates. Also support toolbar input. |
| Other tools on a pin | Zoom around the pointer. Prioritize vertical navigation while editing a very long image. | Control-scroll adjusts pin opacity by five percentage points within 10–100%. Option-scroll pans oversized content. |

Use **source px** for annotations regardless of canvas zoom and **pt** for interface layout. Adding five percentage points to 60% gives 65%.

| Parameter | Step | Shift | Range |
| --- | --- | --- | --- |
| Line width / brush size / font size | 1 px | 5 px | 1–32 / 1–256 / 8–256 px respectively |
| Pen opacity | 1 percentage point | 5 percentage points | 1–100% |
| Badge diameter / mosaic block / blur radius | 2 px | 10 px | Diameter 10–256 px, both effects 2–80 px |
| Badge index | 1 | 1 | Starts at 1. Change only this badge. |

**Proposed point adjustments.** The current [size editor](Sources/SizeEditor.swift) supports typing and switching between px and pt. For wheel input, step by 1 displayed unit or 5 with Shift. On a 2× display, 120 pt is 240 px. One step gives 121 pt or 242 px. Switch to px without resizing and add one pixel to reach 243 px or 121.5 pt. Store integer source pixels to avoid drift. With the ratio locked, update both dimensions and stop when either reaches the screen limit. Change only the draft until Return applies or Esc cancels.

1. **Recognize intent.** Share direction, axis, cancellation and momentum handling. Smart selection moves one level at a time and pins zoom continuously. Keep each parameter gesture on its original surface and target. [ParameterWheel](Sources/ParameterWheel.swift) normalizes device direction and uses one step per wheel detent. Trackpad gestures use the initial target and dominant axis. Accumulate 18 precise scroll units per step, capped at four steps per event. Clear residual movement on reversal. Leaving a target must leave its neighbors alone. Cancellation and momentum stop adjustments. Tool browsing may coast.
2. **Provide immediate feedback.** Update the value and preview in place. Preserve pointer position, canvas location and insertion point. Stop at limits without wrapping. Let already oversized marks move gradually back into range. Without a selection, preset the next stroke. Otherwise update applicable selected marks.
3. **Group undo.** Combine a continuous adjustment of one property on one mark. Split on a new gesture, device, target, property or a gap over 0.4 seconds. A return to the starting value or a blocked step leaves no empty entry. Commit changes during text editing with that edit.

### Testing OCR speed on this Mac

In Text Recognition settings, click Test OCR Speed or use Tab and Space. Show progress, first and repeated times, missing components and failures within the settings window. Recommend an engine only when at least two read the sample correctly. Use a subtitle in the menu and pop-up for the recommendation. Keep the checkmark on the selected engine. Esc, switching pages or closing settings cancels the test and preserves the last result. Offer Back and Test Again. Users can always reselect their previous engine.

### Reviewing OCR on a pin

Drag to select a continuous range in reading order. In Settings → Pins, choose Command (default) or Control for rectangular text selection. Use the mouse or Tab, Space and arrow keys. Esc dismisses the menu without changing the key. The choice is saved and applies to the next drag on existing pins. Hold the chosen key and drag anywhere on the pin to show a dashed rectangle and highlight only the characters inside it on each line. Choose the mode at mouse-down, ahead of moving the pin or dragging selected text out. Command-click opens a link. Dragging back to the press point never opens it. Esc during the drag restores the previous selection. Drag again to replace it. Selection leaves image undo history untouched. ⌘C copies the highlights with line breaks. ⌘A selects all text. For tables, ⇧⌘T also offers column selection in the grid. Shift-drag still exports PNG.

Links, text and tables share [InlinePanel](Sources/InlinePanel.swift) for anchoring, screen avoidance and editing shortcuts. Hovering a table reveals its dimensions outside the pin without taking focus. Allow the pointer to cross the gap. Ordinary text drags retain priority. Show a grid or input only on request. Use the link row height and radius, separate content from actions and label the copy scope.

- Press ⇧⌘T or choose Review Table. Drag or use headers to select a range. Offer whole rows and columns in the actions menu when headers do not fit. Keep the image visible and show the recognized or corrected value in the field. Tab and Shift-Tab move horizontally. Return moves down. In grid adjustment, drag interior dividers only. One drag creates one undo step.
- Press ⇧⌘E or use the context menu to review selected text, defaulting to all recognized text. Return copies and Shift-Return inserts a line break. Respect input method composition. Escape cancels the draft before leaving each mode. Keep grids and corrections out of the image and clear them on recognition.
- Choose AI Review in the text strip or table actions, or press ⌘Return. Before macOS 27, keep OpenAI and Bedrock available and disable Claude with the version requirement in its menu item. Preview the recipient and the draft or selected cells. Images are opt-in. Send explicitly, compare suggestions and apply selected changes as one undoable edit. Esc cancels. Ignore stale replies. Only copy on request.

### Focus, dismissal and recovery

- **Development instances.** Show the same instance name in the menu bar tooltip and Settings. Include the commit and working tree status in Settings. Reserve release shortcuts by default. If both alternate pairs are taken, capture from the menu or choose Global Shortcuts. Esc cancels editing.
- **Screen recording access.** If access is unconfirmed at launch, on capture or during a manual check, “Request or Verify Access” hands control to macOS. Leave focus on the system prompt and stop the pending capture. If access is still denied on the next attempt, offer “Open System Settings” separately from retrying the request. Return selects the default action. Esc dismisses the app alert. Users can revoke access in System Settings. In Troubleshoot Update, give the two steps separate paragraphs and show the selectable app path in its own group. Keep Show in Finder, Check Screen Access… and Close in one equal-width row. Use Tab and Space to operate the buttons. Close returns to Capture settings.

- Background checks keep focus where it is. Show the available version in the menu and General settings. Keep Check for Updates keyboard accessible when automatic checks are off. Cancel keeps the current version. If pins or tasks block a restart, explain how to retry.

- **Preview safely.** Hover reveals information and a click begins interaction. Link previews leave focus alone. Edit after selection and open only a valid URL with explicit confirmation. Keep the original drag target when moving across other controls.
- **Route keys to the editor first.** Prioritize input methods, active text fields, local panels and then the canvas. Protect numeric drafts from scrolling. Return or Tab commits a toolbar field. Signal invalid values and restore the last valid value. Tab moves between size fields and invalid dimensions stay available for correction. Esc closes one layer and returns focus to the originating canvas or insertion point.
- **Keep feedback near the result.** Show parameter changes in the preview and transient status in a HUD. Explain corrections in place and preserve recoverable input. Offer Undo or Retry where possible. Explain the scope of irreversible loss before proceeding and offer Cancel.

## States, motion and accessibility

| State | Appearance | Behavior |
| --- | --- | --- |
| Default / primary | Transparent icon or pill with 9% label color / solid accent | Localized names, help and accessibility labels for each icon |
| Hover / press | Main toolbar 10% / 20% foreground overlay, pills 9% / 20%, Open arrow 13% / 26% | Respond immediately. Release or exit restores appearance without movement or scaling. |
| Selection / focus | Circular selection and system focus indicator | Keep independent. Preserve Tab order, Return, Esc and input method priority. |
| Disabled / error | System disabled semantics, 5% pill background. Include error text and color. | Disabled controls do nothing. Preserve correctable input and a recovery action. |

Use window animation `.none` for capture, pins, scans and notices. Retain native control transitions. Avoid bounce, delays and loops. Honor Reduce Motion for optional animation. Check readability with Reduce Transparency and Increase Contrast.

HUDs stay visible for 0.8 s by default. Users can extend this to 2 s or turn them off. Repeated changes extend the same timer. Success lasts 1.5 s, information 2.5 s, warnings and errors 4 s, and recovery notices 6 s. Pause a recovery timer on hover or keyboard focus, then resume the remaining time. Keep editor focus intact.

## Maintenance and review

Update both language editions together. The offline guide matches browser preferences on first use. Switch languages in the header. Examples, help, accessibility labels and checklist items share an embedded catalog. For a new language, add the selector option, translations, corresponding guidelines and source package entry. Run `make check-design` to verify keys and placeholders.

Predict actions without tooltips, then verify names, state and focus with the keyboard and a screen reader. Test both mouse and trackpad for vertical changes, horizontal browsing, Shift, reversal, exit, momentum and limits. Scroll during input, press Esc and undo and redo repeated changes. Check adjacent values, selection and zoom. Round-trip odd pixel counts at 1× and 2×.

1. Consult the [window inventory](WINDOWS.md) and existing components. Store shared values by purpose in [DesignTokens.swift](Sources/DesignTokens.swift). Keep unrelated values independent even when numerically equal. Use L10n for the app and separate handbook examples.
2. Run `make design` to refresh the [offline guide](Design/guide.html). Extend the [export mapping](Tools/DesignGuide.swift) when needed. Update documentation and layout tests. The read-only `make check-design` runs with regular tests.
3. Compare components, states, appearances and guides in the handbook, then verify actual AppKit windows. At 1× each point maps to one CSS pixel in the simulated preview.
4. Run `make check-localizations` and `make test`. Run relevant window tests for real focus, shortcuts and capture. Use `make test-full` for full regression. Keep expected geometry independent from the implementation.
5. Check both languages, light and dark modes, narrow layouts, long URLs, errors and disabled controls. Save original and 2× close-ups of real windows. Inspect centering, edges, targets, focus, occlusion and paging. For changes to capture or pins, compare latency, CPU and memory on identical first and repeated inputs.
