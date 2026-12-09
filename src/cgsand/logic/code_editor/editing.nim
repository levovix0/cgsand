## high-level operations for editing code arrangements

import std/[unicode, algorithm, strutils]
import ./[arrangements, selection, editbase]


# --- selection deletion ---

proc deleteSelectionOf(arr: CodeArrangement, cursorI: int) =
  ## Delete cursor cursorI's selection. Move cursor to selection start. Clear hasSelection.
  if not arr.cursors[cursorI].hasSelection: return
  let (sl, sc, el, ec) = selectionBounds(arr.cursors[cursorI], arr.selectionMode)
  case arr.selectionMode
  of LineSelection:
    arr.deleteAt(sl, sc, el, ec)
  of BlockSelection:
    for lineI in countdown(el, sl):
      let a = min(sc, arr.lines[lineI].runes.len)
      let b = min(ec, arr.lines[lineI].runes.len)
      if a < b: arr.deleteAt(lineI, a, lineI, b)
  arr.cursors[cursorI].line = sl
  arr.cursors[cursorI].col = min(sc, arr.lines[sl].runes.len)
  arr.cursors[cursorI].snapCol = arr.cursors[cursorI].col
  arr.cursors[cursorI].hasSelection = false


# --- integrated editing procs ---

proc insert*(arr: CodeArrangement, text: string) =
  ## Insert text at every active cursor.
  # Windows puts CRLF in the clipboard. Internally each CodeArrangementLine is
  # newline-free, so normalize all external line endings before splitting.
  let runes = text.replace("\r\n", "\n").replace("\r", "\n").toRunes
  if runes.len == 0: return
  for cursorI in arr.sortedCursorIndices():
    deleteSelectionOf(arr, cursorI)
    let c = arr.cursors[cursorI]
    arr.insertAt(c.line, c.col, runes)
    arr.cursors[cursorI].snapCol = arr.cursors[cursorI].col
  arr.collapseDuplicatedCursors()


proc closingBracket(openCh: Rune): Rune =
  case openCh
  of Rune('('): Rune(')')
  of Rune('['): Rune(']')
  of Rune('{'): Rune('}')
  else: Rune('\0')


proc selectionHasText(arr: CodeArrangement, cursorI: int): bool =
  let c = arr.cursors[cursorI]
  if c.isDuplicate or not c.hasSelection: return false
  let (sl, sc, el, ec) = selectionBounds(c, arr.selectionMode)
  case arr.selectionMode
  of LineSelection:
    sl != el or sc != ec
  of BlockSelection:
    if sc >= ec: return false
    for lineI in sl .. el:
      if lineI < 0 or lineI >= arr.lines.len: continue
      let n = arr.lines[lineI].runes.len
      if min(sc, n) < min(ec, n): return true
    false


proc placeCursor(arr: CodeArrangement, cursorI, line, col: int) =
  arr.setSelection(cursorI, line, col, line, col)


proc surroundSelections*(arr: CodeArrangement, text: string): bool =
  ## When `text` is `(`, `[` or `{` and a cursor has a selection, wrap that
  ## selection in the matching brackets and leave the cursor after the closer.
  ## Cursors without a selection, in the same edit, just receive the opener.
  ## Returns false when nothing was wrapped, so the caller inserts `text` as usual.
  let typed = text.toRunes
  if typed.len != 1: return false
  let openCh = typed[0]
  let closeCh = closingBracket(openCh)
  if closeCh == Rune('\0'): return false

  var any = false
  for cursorI in 0 ..< arr.cursors.len:
    if arr.selectionHasText(cursorI):
      any = true
      break
  if not any: return false

  for cursorI in arr.sortedCursorIndices():
    if not arr.selectionHasText(cursorI):
      arr.deleteSelectionOf(cursorI)
      let c = arr.cursors[cursorI]
      arr.insertAt(c.line, c.col, @[openCh])
      continue

    let (sl, sc, el, ec) = selectionBounds(arr.cursors[cursorI], arr.selectionMode)
    case arr.selectionMode
    of LineSelection:
      arr.insertAt(el, ec, @[closeCh])
      arr.insertAt(sl, sc, @[openCh])
      # the opener shifts the closer by one only when both land on the same line
      if sl == el:
        arr.placeCursor(cursorI, sl, ec + 2)
      else:
        arr.placeCursor(cursorI, el, ec + 1)
    of BlockSelection:
      var placeLine = el
      var placeCol = min(ec, arr.lines[el].runes.len)
      var wrappedEnd = false
      for lineI in countdown(el, sl):
        if lineI < 0 or lineI >= arr.lines.len: continue
        let n = arr.lines[lineI].runes.len
        let a = min(sc, n)
        let b = min(ec, n)
        if a >= b: continue
        arr.insertAt(lineI, b, @[closeCh])
        arr.insertAt(lineI, a, @[openCh])
        if lineI == el:
          wrappedEnd = true
          placeCol = b + 2
      if not wrappedEnd:
        placeCol = min(placeCol, arr.lines[el].runes.len)
      arr.placeCursor(cursorI, placeLine, placeCol)

  arr.collapseDuplicatedCursors()
  true


proc duplicateSelectionsOrLines*(arr: CodeArrangement) =
  ## With selections, duplicate every selected fragment immediately after
  ## itself and keep the copies selected. Without selections, duplicate every
  ## unique line containing a cursor and move those cursors to the copies.
  var hasSelections = false
  for cursor in arr.cursors:
    if not cursor.isDuplicate and cursor.hasSelection:
      hasSelections = true
      break

  if hasSelections:
    var order: seq[tuple[line, col, cursorI: int]]
    for cursorI, cursor in arr.cursors:
      if cursor.isDuplicate or not cursor.hasSelection: continue
      let (_, _, endLine, endCol) = selectionBounds(cursor, arr.selectionMode)
      order.add (endLine, endCol, cursorI)
    order.sort(SortOrder.Descending)

    for item in order:
      let text = arr.selectedText(item.cursorI)
      let runes = text.toRunes
      if runes.len == 0: continue
      let (_, _, endLine, endCol) = selectionBounds(arr.cursors[item.cursorI], arr.selectionMode)

      var copyEndLine = endLine
      var copyEndCol = endCol
      for r in runes:
        if r == Rune('\n'):
          inc copyEndLine
          copyEndCol = 0
        else:
          inc copyEndCol

      arr.insertAt(endLine, endCol, runes)
      arr.setSelection(item.cursorI, endLine, endCol, copyEndLine, copyEndCol)

  else:
    var targetLines: seq[int]
    for cursor in arr.cursors:
      if not cursor.isDuplicate and cursor.line notin targetLines:
        targetLines.add cursor.line
    targetLines.sort(SortOrder.Descending)

    for lineI in targetLines:
      if lineI < 0 or lineI >= arr.lines.len: continue
      let content = arr.lines[lineI].runes
      var affected: seq[tuple[cursorI, col: int]]
      for cursorI, cursor in arr.cursors:
        if cursor.line == lineI:
          affected.add (cursorI, cursor.col)

      arr.insertAt(lineI, content.len, @[Rune('\n')] & content)
      for item in affected:
        let col = min(item.col, content.len)
        arr.setSelection(item.cursorI, lineI + 1, col, lineI + 1, col)

  arr.collapseDuplicatedCursors()


proc joinLineWithNext*(arr: CodeArrangement, line: int) =
  if line < 0 or line >= arr.lines.len - 1: return
  arr.deleteAt(line, arr.lines[line].runes.len, line + 1, 0)


proc deleteBack*(arr: CodeArrangement) =
  ## Backspace: delete char before cursor or selection.
  for cursorI in arr.sortedCursorIndices():
    let c = arr.cursors[cursorI]
    if c.hasSelection:
      arr.deleteSelectionOf(cursorI)
    elif c.col > 0:
      arr.deleteAt(c.line, c.col - 1, c.line, c.col)
    elif c.line > 0:
      arr.joinLineWithNext(c.line - 1)
  arr.collapseDuplicatedCursors()


proc deleteForward*(arr: CodeArrangement) =
  ## Delete key: delete char after cursor or selection.
  for cursorI in arr.sortedCursorIndices():
    let c = arr.cursors[cursorI]
    if c.hasSelection:
      arr.deleteSelectionOf(cursorI)
    else:
      let lineLen = arr.lines[c.line].runes.len
      if c.col < lineLen:
        arr.deleteAt(c.line, c.col, c.line, c.col + 1)
      elif c.line < arr.lines.len - 1:
        arr.deleteAt(c.line, lineLen, c.line + 1, 0)
  arr.collapseDuplicatedCursors()


proc deleteLines*(arr: CodeArrangement) =
  ## Shift+Delete: delete the line under each cursor, or the lines spanned by each selection.
  ## Cursors keep their column on the line that takes the deleted line's place.
  var ranges: seq[tuple[sl, el: int]]
  for cursorI in arr.sortedCursorIndices():
    let c = arr.cursors[cursorI]
    if c.hasSelection:
      let (sl, _, el, ec) = selectionBounds(c, arr.selectionMode)
      # a selection ending at column 0 spans no part of line el
      ranges.add (sl, if ec == 0 and el > sl: el - 1 else: el)
    else:
      ranges.add (c.line, c.line)

  ranges.sort SortOrder.Ascending
  var merged: seq[tuple[sl, el: int]]
  for r in ranges:
    if merged.len > 0 and r.sl <= merged[^1].el + 1:
      merged[^1].el = max(merged[^1].el, r.el)
    else:
      merged.add r

  # bottom-up, so the line numbers of the ranges above stay valid
  for i in countdown(merged.high, 0):
    let (sl, el) = merged[i]
    if el < arr.lines.high:
      arr.deleteAt(sl, 0, el + 1, 0)
    elif sl > 0:
      # also remove the newline before the last line, so none is left behind
      arr.deleteAt(sl - 1, arr.lines[sl - 1].runes.len, el, arr.lines[el].runes.len)
    else:
      # the only line in the file: keep one empty line behind
      arr.deleteAt(0, 0, el, arr.lines[el].runes.len)

  # deleteAt can leave a cursor column past the end of the shortened line
  for i in 0 ..< arr.cursors.len:
    var c = arr.cursors[i]
    c.line = c.line.clamp(0, arr.lines.high)
    c.col = c.col.clamp(0, arr.lines[c.line].runes.len)
    c.hasSelection = false
    c.snapCol = c.col
    arr.cursors[i] = c
  arr.collapseDuplicatedCursors()


proc insertNewline*(arr: CodeArrangement) =
  ## Enter: split current line at cursor, auto-indent to match current line.
  for cursorI in arr.sortedCursorIndices():
    arr.deleteSelectionOf(cursorI)
    let c = arr.cursors[cursorI]
    var indentRunes: seq[Rune]
    for r in arr.lines[c.line].runes:
      if r == Rune(' ') or r == Rune('\t'): indentRunes.add r
      else: break
    arr.insertAt(c.line, c.col, @[Rune('\n')] & indentRunes)
    arr.cursors[cursorI].line = c.line + 1
    arr.cursors[cursorI].col = indentRunes.len
    arr.cursors[cursorI].snapCol = arr.cursors[cursorI].col
    arr.cursors[cursorI].hasSelection = false
  arr.collapseDuplicatedCursors()


proc allSelectedLineNumbers(arr: CodeArrangement): seq[int] =
  var lines: seq[int]
  for cursor in arr.cursors:
    let selr = cursor.selectionBounds(arr.selectionMode)
    for lineI in selr.sl..selr.el:
      if lineI notin lines: lines.add lineI
  lines

proc indent*(arr: CodeArrangement) =
  for lineI in arr.allSelectedLineNumbers:
    arr.insertAt(lineI, 0, " ".repeat(arr.indentationSpaces).toRunes)
  arr.collapseDuplicatedCursors()

proc dedent*(arr: CodeArrangement) =
  for lineI in arr.allSelectedLineNumbers:
    let toRemove = min(arr.lines[lineI].indent, arr.indentationSpaces)
    arr.deleteAt(lineI, 0, lineI, toRemove)
  arr.collapseDuplicatedCursors()



proc moveLinesUp*(arr: CodeArrangement, selr: SelectionBounds) =
  if selr.sl <= 0: return
  let lineI = selr.sl-1
  let line = arr.selectedText((lineI, 0, lineI, arr.lines[lineI].runes.len))
  arr.deleteAt(lineI, 0, lineI, arr.lines[lineI].runes.len)
  arr.joinLineWithNext(lineI)
  # selr.sc and selr.sl now is offset by one line down
  arr.insertAt(selr.el, 0, (line & "\n").toRunes)

proc moveLinesDown*(arr: CodeArrangement, selr: SelectionBounds) =
  if selr.sl <= 0: return
  let lineI = selr.el+1
  let line = arr.selectedText((lineI, 0, lineI, arr.lines[lineI].runes.len))
  arr.deleteAt(lineI, 0, lineI, arr.lines[lineI].runes.len)
  arr.joinLineWithNext(lineI)
  arr.insertAt(selr.sl, 0, (line & "\n").toRunes)


proc moveLinesUp*(arr: CodeArrangement) =
  for cursorI in arr.sortedCursorIndices().reversed:
    let selr = arr.cursors[cursorI].selectionBounds(arr.selectionMode)
    moveLinesUp(arr, selr)

proc moveLinesDown*(arr: CodeArrangement) =
  for cursorI in arr.sortedCursorIndices():
    let selr = arr.cursors[cursorI].selectionBounds(arr.selectionMode)
    moveLinesDown(arr, selr)

