## registry of application keyboard shortcuts, in the spirit of Qt:
## a shortcut (analog of QShortcut) is registered in one place together with
## its key sequences, action and context, and automatically appears in the
## "Key combinations" dialog and in menubar hints.
## new shortcuts: `- (shortcut(["Ctrl+O"], "file.open", "Open")): on this.activated: ...`

import std/[strutils, sequtils, tables, algorithm]
import pkg/siwin
import pkg/sigui/[uibase, properties]
import pkg/toscel/focus
import ./configuration


const
  ctrlKeys* = {Key.lcontrol, Key.rcontrol}
  shiftKeys* = {Key.lshift, Key.rshift}
  altKeys* = {Key.lalt, Key.ralt}
  systemKeys* = {Key.lsystem, Key.rsystem}
  allModifierKeys* = ctrlKeys + shiftKeys + altKeys + systemKeys


# ----- key sequences (analog of QKeySequence) -----

proc keySequence*(s: string): set[Key] =
  ## parses a human readable sequence, e.g. "Ctrl+Shift+S" or "Ctrl+Ins";
  ## modifier sides do not matter, a missing or unknown key is a developer error
  for token in s.split('+'):
    let t = token.strip.toLowerAscii
    case t
    of "ctrl", "control": result.incl Key.lcontrol
    of "shift": result.incl Key.lshift
    of "alt": result.incl Key.lalt
    of "super", "meta", "cmd": result.incl Key.lsystem
    of "enter", "return": result.incl Key.enter
    of "esc", "escape": result.incl Key.escape
    of "tab": result.incl Key.tab
    of "space": result.incl Key.space
    of "backspace": result.incl Key.backspace
    of "del", "delete": result.incl Key.del
    of "ins", "insert": result.incl Key.insert
    of "home": result.incl Key.home
    of "end": result.incl Key.End
    of "pageup": result.incl Key.pageUp
    of "pagedown": result.incl Key.pageDown
    of "left": result.incl Key.left
    of "right": result.incl Key.right
    of "up": result.incl Key.up
    of "down": result.incl Key.down
    else:
      if t.len == 1 and t[0] in {'a' .. 'z'}:
        result.incl Key(ord(Key.a) + ord(t[0]) - ord('a'))
      elif t.len == 1 and t[0] in {'1' .. '9'}:
        # siwin names number keys n1 .. n9, n0
        result.incl Key(ord(Key.n1) + ord(t[0]) - ord('1'))
      elif t == "0":
        result.incl Key.n0
      elif t.len >= 2 and t[0] == 'f' and t[1 .. ^1].allIt(it in {'0' .. '9'}):
        let n = t[1 .. ^1].parseInt
        if n in 1 .. 15:
          result.incl Key(ord(Key.f1) + n - 1)
        else:
          raise newException(ValueError, "unknown F-key in shortcut sequence \"" & s & "\": " & t)
      else:
        # enum names ("minus", "pageUp", "n1") so a saved combination round-trips
        var parsed = false
        for candidate in [token.strip, t]:
          try:
            let k = parseEnum[Key](candidate)
            if k != Key.unknown:
              result.incl k
              parsed = true
              break
          except ValueError:
            discard
        if not parsed:
          raise newException(ValueError, "unknown key in shortcut sequence \"" & s & "\", " & t)


proc matchesShortcut*(want, pressed: set[Key]): bool =
  ## `pressed` matches `want` when the non-modifier keys are the same, each
  ## wanted modifier group (ctrl/shift/alt/super, any side) is present and
  ## no extra modifiers are held
  if (want - allModifierKeys) != (pressed - allModifierKeys): return false
  for group in [ctrlKeys, shiftKeys, altKeys, systemKeys]:
    if ((want * group).len > 0) != ((pressed * group).len > 0): return false
  return true


# ----- registry (for the "Key combinations" dialog and menubar hints) -----

type
  AppShortcut* = object
    keys*: seq[set[Key]]
    id*: string
    titleGetter: proc(): string
      ## re-evaluated on every call, so the title follows the current language

var appShortcuts*: seq[AppShortcut]

proc registerShortcutImpl(keys: seq[set[Key]], id: string, titleGetter: proc(): string) =
  ## replaces the shortcut with the same id if it is already registered
  for i, s in appShortcuts:
    if s.id == id:
      appShortcuts[i] = AppShortcut(keys: keys, id: id, titleGetter: titleGetter)
      return
  appShortcuts.add AppShortcut(keys: keys, id: id, titleGetter: titleGetter)


proc shortcutKeys*(id: string): seq[set[Key]] =
  ## key sequences of the registered shortcut, empty when there is none
  for s in appShortcuts:
    if s.id == id:
      return s.keys
  result = @[]


proc shortcutTitle*(id: string): string =
  ## current (translated) title of the registered shortcut, "" when there is none
  for s in appShortcuts:
    if s.id == id:
      return s.titleGetter()
  result = ""


# ----- user overrides (editor commands) -----

var
  defaultKeysById: Table[string, seq[set[Key]]]
  shortcutOverrides: Table[string, seq[string]]
    ## id -> canonical sequences; a present empty seq clears the shortcut
  rebindingId: string

proc keysCanonical(keys: set[Key]): string

var shortcutsRevision* = 0.property
  ## bumped whenever a binding changes, so the key-combinations list rebuilds

var shortcutsChanged*: Event[void]
  ## a binding was saved; menubar hints listen to this


proc shortcutRebindable*(id: string): bool =
  ## commands of the code editor (and the hex editor, where the id is shared)
  id.startsWith("edit.")


proc capturedShortcutId*(): string = rebindingId


proc loadShortcutOverrides() =
  shortcutOverrides.clear()
  let raw = config.editorShortcuts[]
  if raw.len == 0: return
  for part in raw.split('|'):
    let eq = part.find('=')
    if eq <= 0: continue
    let id = part[0 ..< eq].strip
    let rest = part[eq + 1 .. ^1].strip
    var seqs: seq[string]
    if rest.len > 0:
      for token in rest.split(','):
        let token = token.strip
        if token.len == 0: continue
        try:
          discard keySequence(token)
          seqs.add token
        except ValueError:
          discard
    shortcutOverrides[id] = seqs


proc persistShortcutOverrides() =
  var ids = toSeq(shortcutOverrides.keys)
  ids.sort()
  var parts: seq[string]
  for id in ids:
    parts.add id & "=" & shortcutOverrides[id].join(",")
  let encoded = parts.join("|")
  if config.editorShortcuts[] != encoded:
    config.editorShortcuts[] = encoded


proc keysOfOverride(id: string): seq[set[Key]] =
  for token in shortcutOverrides[id]:
    try:
      result.add keySequence(token)
    except ValueError:
      discard


proc claimedByOther(id: string, keys: set[Key]): bool =
  ## true when another command's saved combination is this same binding.
  ## defaults are hidden only while that combination is taken; giving it back
  ## restores them, so a stolen Ctrl+S returns to Save on its own
  for other, tokens in shortcutOverrides:
    if other == id: continue
    for token in tokens:
      try:
        if keySequence(token).matchesShortcut(keys): return true
      except ValueError:
        discard


proc resolvedKeys(id: string): seq[set[Key]] =
  ## the sequences a command should use right now
  let base =
    if id in shortcutOverrides: keysOfOverride(id)
    elif id in defaultKeysById: defaultKeysById[id]
    else: return
  for keys in base:
    if not claimedByOther(id, keys):
      result.add keys


proc dedupeOverrides() =
  ## two saved commands must not keep the same combination; the first id wins
  var claimed: seq[set[Key]]
  var ids = toSeq(shortcutOverrides.keys)
  ids.sort()
  for id in ids:
    var kept: seq[string]
    for token in shortcutOverrides[id]:
      try:
        let keys = keySequence(token)
        var taken = false
        for c in claimed:
          if c.matchesShortcut(keys):
            taken = true
            break
        if not taken:
          claimed.add keys
          kept.add token
      except ValueError:
        discard
    shortcutOverrides[id] = kept


proc activeSequences(id: string): seq[set[Key]] =
  resolvedKeys(id)


loadShortcutOverrides()
dedupeOverrides()
persistShortcutOverrides()


# ----- Shortcut component (analog of QShortcut) -----

type
  ShortcutContext* = enum
    scWindow
      ## the shortcut is active anywhere in the window, whatever is focused
      ## (analog of Qt::WindowShortcut)
    scWidgetWithChildren
      ## the shortcut is active only when the keyboard focus is inside the
      ## parent subtree (analog of Qt::WidgetWithChildrenShortcut)

  Shortcut* = ref object of Uiobj
    sequences: seq[set[Key]]
      ## several sequences activating one action (like QAction::setShortcuts)
    context: ShortcutContext
    id: string
    titleGetter: proc(): string
      ## re-evaluated on every call, so the title follows the current language
    activated*: Event[void]

registerComponent Shortcut


proc shortcut*(sequences: openArray[string], id: string, text: static string, context: ShortcutContext = scWindow): Shortcut =
  ## creates a shortcut to be used as a makeLayout node:
  ## `- (shortcut(["Ctrl+O"], "file.open", "Open")): on this.activated: ...`
  ## `text` is re-translated on every display, so language switching works live.
  ## a saved override for `id` replaces the default sequences
  proc titleGetter(): string = tr(text)
  let defaults = sequences.mapIt(keySequence(it))
  if id notin defaultKeysById:
    defaultKeysById[id] = defaults
  Shortcut(
    sequences: activeSequences(id),
    context: context,
    id: id,
    titleGetter: titleGetter,
  )


proc focusInSubtree(n: Uiobj, subtree: Uiobj): bool =
  var n = n
  while n != nil:
    if n == subtree: return true
    n = n.parent
  result = false


proc contextActive(this: Shortcut): bool =
  case this.context
  of scWindow: true
  of scWidgetWithChildren: focusInSubtree(currentFocus[], this.parent)


var liveShortcuts: Table[string, seq[Shortcut]]


proc refreshBindings() =
  ## pushes the resolved sequences into the dialog registry and the live widgets
  for s in appShortcuts.mitems:
    s.keys = resolvedKeys(s.id)
  for id, widgets in liveShortcuts:
    let keys = resolvedKeys(id)
    for w in widgets:
      w.sequences = keys


proc writeKeys(id: string, keys: seq[set[Key]]) =
  ## stores `keys` when they differ from the default, and updates every command,
  ## because another command may have been lending this combination
  let defaults = if id in defaultKeysById: defaultKeysById[id] else: @[]
  if id in defaultKeysById and keys == defaults:
    if id in shortcutOverrides: shortcutOverrides.del(id)
  else:
    shortcutOverrides[id] = keys.mapIt(keysCanonical(it))
  refreshBindings()


proc finishRebind() =
  persistShortcutOverrides()
  rebindingId = ""
  shortcutsChanged.emit()
  shortcutsRevision[] = shortcutsRevision[] + 1


proc stripFromOtherOverrides(id: string, keys: set[Key]) =
  ## drops this combination from other saved overrides, so two commands
  ## never both keep it. a command that only had it as a default gets it
  ## back automatically once nobody's override claims it
  for other in toSeq(shortcutOverrides.keys):
    if other == id: continue
    var kept: seq[string]
    var changed = false
    for token in shortcutOverrides[other]:
      try:
        if keySequence(token).matchesShortcut(keys):
          changed = true
        else:
          kept.add token
      except ValueError:
        discard
    if changed:
      shortcutOverrides[other] = kept


proc assignShortcut*(id: string, keys: set[Key]) =
  ## gives `id` this one combination
  if (keys - allModifierKeys).len != 1: return
  stripFromOtherOverrides(id, keys)
  writeKeys(id, @[keys])
  finishRebind()


proc resetShortcut*(id: string) =
  if id in defaultKeysById:
    writeKeys(id, defaultKeysById[id])
  finishRebind()


proc cancelShortcutCapture*() =
  if rebindingId.len == 0: return
  rebindingId = ""
  shortcutsRevision[] = shortcutsRevision[] + 1


proc beginRebind*(id: string) =
  if not shortcutRebindable(id): return
  if rebindingId == id:
    cancelShortcutCapture()
    return
  rebindingId = id
  shortcutsRevision[] = shortcutsRevision[] + 1


method init(this: Shortcut) =
  procCall this.super.init()
  registerShortcutImpl(this.sequences, this.id, this.titleGetter)
  liveShortcuts.mgetOrPut(this.id, @[]).add this


method recieve(this: Shortcut, signal: Signal) =
  if signal of WindowEvent and signal.WindowEvent.event of KeyEvent and signal.WindowEvent.handled == false:
    let e = (ref KeyEvent)signal.WindowEvent.event
    if e.pressed and this.contextActive():
      let pressed = e.window.keyboard.pressed
      for keys in this.sequences:
        if keys.matchesShortcut(pressed):
          signal.WindowEvent.handled = true
          this.activated.emit()
          break

  procCall this.super.recieve(signal)


# ----- display -----

proc keyDisplay(k: Key): string =
  case k
  of Key.lcontrol, Key.rcontrol: "Ctrl"
  of Key.lshift, Key.rshift: "Shift"
  of Key.lalt, Key.ralt: "Alt"
  of Key.lsystem, Key.rsystem: "Super"
  of Key.enter: "Enter"
  of Key.escape: "Esc"
  of Key.tab: "Tab"
  of Key.space: "Space"
  of Key.backspace: "Backspace"
  of Key.del: "Del"
  of Key.insert: "Ins"
  of Key.left: "←"
  of Key.right: "→"
  of Key.up: "↑"
  of Key.down: "↓"
  of Key.pageUp: "PageUp"
  of Key.pageDown: "PageDown"
  of Key.home: "Home"
  of Key.End: "End"
  else:
    let name = $k
    if name.len == 1:
      name.toUpperAscii
    elif name.startsWith("n") and name.len == 2 and name[1].isDigit:
      $name[1]
    elif name.startsWith("f") and name.len >= 2 and name[1 .. ^1].allIt(it.isDigit):
      name.toUpperAscii
    else:
      name.capitalizeAscii()


proc capturedSequence(pressed: set[Key], main: Key): set[Key] =
  ## the combination the user just pressed: `main` plus the modifiers held
  if main in allModifierKeys or main == Key.unknown: return
  result.incl main
  if (pressed * ctrlKeys).len > 0: result.incl Key.lcontrol
  if (pressed * shiftKeys).len > 0: result.incl Key.lshift
  if (pressed * altKeys).len > 0: result.incl Key.lalt
  if (pressed * systemKeys).len > 0: result.incl Key.lsystem


proc keysDisplay*(keys: set[Key]): string =
  ## human readable key combination, e.g. "Ctrl+Shift+S"
  const modifierOrder = [
    Key.lcontrol, Key.rcontrol,
    Key.lalt, Key.ralt,
    Key.lshift, Key.rshift,
    Key.lsystem, Key.rsystem,
  ]

  var ordered: seq[Key]
  for k in modifierOrder:
    if k in keys: ordered.add k

  for k in keys:
    if k notin modifierOrder:
      ordered.add k

  result = ordered.mapIt(keyDisplay(it)).join("+")


proc keysCanonical(keys: set[Key]): string =
  ## text keySequence can parse again, including punctuation and arrow keys
  var parts: seq[string]
  if (keys * ctrlKeys).len > 0: parts.add "Ctrl"
  if (keys * altKeys).len > 0: parts.add "Alt"
  if (keys * shiftKeys).len > 0: parts.add "Shift"
  if (keys * systemKeys).len > 0: parts.add "Super"
  for k in keys:
    if k notin allModifierKeys:
      parts.add $k
  result = parts.join("+")


proc acceptableShortcut(keys: set[Key]): bool =
  ## a hotkey, not a typing key: Ctrl, Alt or Super, or a function key.
  ## a bare letter would also be inserted into the editor
  if (keys - allModifierKeys).len != 1: return false
  if (keys * (ctrlKeys + altKeys + systemKeys)).len > 0: return true
  for k in keys - allModifierKeys:
    return k in Key.f1 .. Key.f15
  false


proc sequencesDisplay*(keys: seq[set[Key]]): string =
  ## all sequences of a shortcut, e.g. "Ctrl+Shift+C, Ctrl+Ins"
  keys.mapIt(keysDisplay(it)).join(", ")


proc shortcutDisplay*(id: string): string =
  ## display of the registered shortcut for menubar hints, "" when there is none
  sequencesDisplay(shortcutKeys(id))


# ----- capture of a new combination -----

type
  ShortcutCapture* = ref object of Uiobj
    ## invisible widget placed last in the window so it sees a key before
    ## any shortcut, while the user is assigning an editor command

registerComponent ShortcutCapture


proc modifiersHeld(pressed: set[Key]): bool =
  (pressed * allModifierKeys).len > 0


method recieve(this: ShortcutCapture, signal: Signal) =
  if rebindingId.len > 0 and signal of WindowEvent and signal.WindowEvent.handled == false:
    if signal.WindowEvent.event of TextInputEvent:
      # the key is a new shortcut, not text for the editor
      signal.WindowEvent.handled = true
    elif signal.WindowEvent.event of KeyEvent:
      let e = (ref KeyEvent)signal.WindowEvent.event
      if e.pressed and not e.repeated and not e.generated and e.window != nil:
        signal.WindowEvent.handled = true
        if e.key == Key.escape:
          cancelShortcutCapture()
        elif e.key == Key.backspace and not modifiersHeld(e.window.keyboard.pressed):
          resetShortcut(rebindingId)
        elif e.key notin allModifierKeys:
          let keys = capturedSequence(e.window.keyboard.pressed, e.key)
          if acceptableShortcut(keys):
            assignShortcut(rebindingId, keys)

  procCall this.super.recieve(signal)
