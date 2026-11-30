## persistent per-file editor state: remembers the cursor position and scroll
## offset of each opened file, so reopening a file restores where the user
## left off instead of jumping to the top
## portable mode: the states are stored under "editorStates" in config.json


import std/[json, os, tables]
import ./configuration


type FileEditorState* = object
  line*, col*: int     ## cursor position, 0-based
  scrollY*: float32    ## vertical scroll offset in pixels


var gStates: Table[string, FileEditorState]
var gLoaded = false

proc stateFilePath*(): string =
  getConfigDir() / "cgsand" / "editor_state.json"

proc stateKey(path: string): string =
  path.absolutePath.normalizedPath

proc loadStates() =
  try:
    let statesJson =
      if isPortableMode(): loadEditorStates()
      else:
        try: readFile(stateFilePath()).parseJson
        except CatchableError: newJObject()  # missing or corrupted state file
    if statesJson.kind == JObject:
      for path, node in statesJson:
        gStates[path] = FileEditorState(
          line: node{"line"}.getInt(0),
          col: node{"col"}.getInt(0),
          scrollY: node{"scrollY"}.getFloat(0),
        )
  except CatchableError:
    discard

proc ensureLoaded() =
  if not gLoaded:
    gLoaded = true
    loadStates()

proc editorState*(path: string): FileEditorState =
  ## last saved cursor/scroll state for `path`; the default state when unknown,
  ## so callers can simply compare it against FileEditorState()
  ensureLoaded()
  gStates.getOrDefault(stateKey(path))

proc setEditorState*(path: string, state: FileEditorState) =
  ## update the state of `path` and queue the write of all states
  if path.len == 0: return
  ensureLoaded()
  let key = stateKey(path)
  if gStates.getOrDefault(key) == state: return
  gStates[key] = state

  var statesJson = newJObject()
  for savedPath, s in gStates:
    statesJson[savedPath] = %*{"line": s.line, "col": s.col, "scrollY": s.scrollY}

  if isPortableMode():
    setEditorStates(statesJson)
  else:
    enqueueWrite(stateFilePath(), statesJson.pretty)
