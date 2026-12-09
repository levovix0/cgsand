import std/[json, os, macros]
import pkg/[localize, chroma, jsony]
import pkg/sigui/[events, properties, uiobj]
import pkg/toscel/[colors]
import ./fonts
export fonts
export localize except locale

requireLocalesToBeTranslated ("ru", "")

type
  ColorTheme* = object
    cActive*: Color
    cInActive*: Color
    cMiddle*: Color

    bgScrollBar*: Color
    bgVerticalLine*: Color
    bgLineNumbers*: Color
    bgLineNumbersSelect*: Color
    bgTextArea*: Color
    bgCanvasHatch1*: Color
      ## the two alternating stripe colors of the document view canvas around the page
    bgCanvasHatch2*: Color
    bgWorld*: Color
    bgStatusBar*: Color
    bgExplorer*: Color
    bgSelectionLabel*: Color
    bgSelection*: Color
    bgTitleBar*: Color
    bgTitleBarSelect*: Color

    bgOverlay*: Color
      ## background of dropdown menus, popovers and dialogs
    borderOverlay*: Color
      ## border of dropdown menus, popovers and dialogs
    fgMuted*: Color
      ## dimmed foreground text (separators, hints)

    sKeyword*: Color
    sOperatorWord*: Color
    sBuiltinType*: Color
    sControlFlow*: Color
    sType*: Color
    sStringLit*: Color
    sStringLitEscape*: Color
    sNumberLit*: Color
    sFunction*: Color
    sComment*: Color
    sTodoComment*: Color
    sError*: Color

    sErrorSquiggle*: Color
      ## squiggle underline under lines with errors in the code editor
    sWarningSquiggle*: Color
      ## squiggle underline under lines with warnings in the code editor

    sLineNumber*: Color

    sSelection*: Color
      ## fill of the selected text in the code editor
    sWordHighlight*: Color
      ## fill under all occurrences of the word or selection under the cursor
    sSearchHighlight*: Color
      ## fill under all matches of the find/replace search in the code editor

    sText*: Color

  WriteJob = tuple[path, text: string]


macro genconfig(typename, body: untyped) =
  type Types = seq[tuple[name: NimNode, recList: NimNode]]
  var types: Types
  var propertyComment: string

  proc impl(x: NimNode, recList: var NimNode, path: NimNode) =
    if x.kind == nnkStmtList:
      for x in x:
        impl(x, recList, path)

    elif x.kind == nnkCall and x[1].kind == nnkStmtList and (x[1].len != 1 or x[1][0].kind in {nnkCall, nnkCommentStmt}):
      let subName = ident(path.strVal & "/" & x[0].strVal)
      subName.copyLineInfo(x[0])
      var subRecList = nnkRecList.newTree()
      impl(x[1], subRecList, subName)
      types.add (name: subName, recList: subRecList)
      recList.add newIdentDefs(nnkPostfix.newTree(ident("*"), x[0]), subName)
    
    elif x.kind == nnkCall:
      let name = x[0]
      
      var typ = newEmptyNode()
      var init = newEmptyNode()
      var typinit = x[1]
      if typinit.kind == nnkStmtList: typinit = typinit[0]
      if typinit.kind == nnkAsgn:
        typ = typinit[0]
        init = typinit[1]
      else:
        typ = typinit
      
      recList.add nnkIdentDefs.newTree(
        nnkPostfix.newTree(ident("*"), name),
        nnkBracketExpr.newTree(bindSym("Property"), typ),
        newCall(nnkBracketExpr.newTree(bindSym("property"), typ), init),
      )
      propertyComment = ""  # todo: remember property comment to show it in the config editor

    elif x.kind == nnkCommentStmt:
      if propertyComment != "": propertyComment.add "\n"
      propertyComment.add x.strVal
    
    else:
      error("unexpected syntax", x)
  
  var recList = nnkRecList.newTree()
  for x in body:
    impl(x, recList, ident("Config"))

  result = nnkTypeSection.newTree(
    nnkTypeDef.newTree(
      nnkPostfix.newTree(ident("*"), typename),
      newEmptyNode(),
      nnkObjectTy.newTree(
        newEmptyNode(),
        newEmptyNode(),
        recList
      )
    )
  )

  for (name, recList) in types:
    result.add nnkTypeDef.newTree(
      name,
      newEmptyNode(),
      nnkObjectTy.newTree(
        newEmptyNode(),
        newEmptyNode(),
        recList
      )
    )


genconfig Config:
  scriptFile: string = "examples/tutorial_use.nim"

  ## interface language: "en", "ru", "" = system language
  language: string = ""

  ## interface theme: "dark" or "light"
  uiTheme: string = "dark"

  window:
    w: int = 1280
    h: int = 720
    maximized: bool = false

  codeEditorVisible: bool = true
  terminalVisible: bool = true

  ## show the file tree panel to the left of the code editor;
  ## toggled by the activity bar icons, not by the menu item
  fileTreeVisible: bool = true

  ## show the activity bar (the icon column on the far left) together with
  ## the left panel it controls
  activityBarVisible: bool = true

  ## which view the activity bar shows in the left panel: "files" or "scene"
  leftPanelView: string = "files"

  # todo: make proper attachable and floating panels in toscel
  codeEditorPortion: float = 1
  previewPortion: float = 1
  terminalPortion: float = 0.5

  ## terminal shell executable, empty = platform default (fish on linux, powershell on windows)
  shellPath: string = ""

  ## how many lines of scrollback history the terminal main screen keeps (0 disables history)
  terminalScrollbackLines: int = 1000

  ## terminal and code editor font: a font file path or a font name
  ## (e.g. "firacode"), empty = auto-detect a monospace system font
  fontMonospace: string = ""

  ## code editor diagnostics backend: "off", "nimsuggest" or "nimCheck"
  diagnosticsBackend: string = "nimCheck"
  
  nimCompiler: string = "nim"
  nimsuggest: string = "nimsuggest"

  ## overrides for editor shortcuts: "edit.undo=Ctrl+Y|edit.copy=Ctrl+Shift+C"
  ## an id with an empty value clears that shortcut; a missing id keeps the default
  editorShortcuts: string = ""



proc parseHook*(s: string, i: var int, res: var Color) =
  var str: string
  parseHook(s, i, str)
  res = str.toColor

proc dumpHook*(s: var string, v: Color) =
  dumpHook(s, v.toHtmlHex)


proc parseHook*[T](s: string, i: var int, res: var Property[T]) =
  parseHook(s, i, res.unsafeVal)

proc dumpHook*[T](s: var string, v: Property[T]) =
  dumpHook(s, v.unsafeVal)



proc getConfigFilePath*(): string =
  # Checking local path next to the binary
  let localPath = getAppDir() / "config.json"
  if fileExists(localPath):
    return localPath
    
  # If there is no local path, we return the system path.
  return getConfigDir() / "cgsand" / "config.json"

let configFilePath* = getConfigFilePath()
echo "using config file: ", configFilePath

const editorStatesKey* = "editorStates"

proc isPortableMode*(): bool =
  ## config.json near the binary
  configFilePath == getAppDir() / "config.json"

proc readConfigJson(): JsonNode =
  try:
    result = readFile(configFilePath).parseJson
  except CatchableError:
    result = newJObject()
  if result.kind != JObject:
    result = newJObject()


# --- FIFO file write job queue ---

var gWriteChan: Channel[WriteJob]
var gWriter: Thread[void]

proc writerLoop() {.thread.} =
  while true:
    let job = gWriteChan.recv()
    if job.path.len == 0: break  # stop signal
    try:
      createDir(job.path.parentDir)
      let tmp = job.path & ".tmp"
      writeFile(tmp, job.text)
      moveFile(tmp, job.path)  # move the full file after write
    except CatchableError: discard

gWriteChan.open()
createThread(gWriter, writerLoop)

proc enqueueWrite*(path, text: string) =
  ## copies text to the queue
  gWriteChan.send((path: path, text: text))

proc stopConfigWriter*() =
  ## waits reads, must be called before application exits
  gWriteChan.send((path: "", text: ""))
  joinThread(gWriter)


# --- global in-memory config.json (for the main thread) ---

var gConfigRoot = readConfigJson()

proc flushConfigRoot() =
  enqueueWrite(configFilePath, gConfigRoot.pretty)

proc loadEditorStates*(): JsonNode =
  if gConfigRoot.hasKey(editorStatesKey): gConfigRoot[editorStatesKey]
  else: newJObject()

proc setEditorStates*(states: JsonNode) =
  ## используется только в портативном режиме
  gConfigRoot[editorStatesKey] = states
  flushConfigRoot()

proc save*(cfg: Config) =
  try:
    # update only the Config keys
    for k, v in cfg.toJson.parseJson:
      gConfigRoot[k] = v
    flushConfigRoot()
  except: discard

proc loadConfig*: Config =
  if fileExists(configFilePath):
    try:
      fromJson(readFile(configFilePath), Config)
    except: Config()
  else: Config()

var config* = loadConfig()


proc getShellCommand*(): string =
  ## shell executable used by the terminal:
  ## `shellPath` from the config, or a platform default
  if config.shellPath[].len > 0:
    return config.shellPath[]

  when defined(windows):
    "powershell"
  else:
    let fish = findExe("fish")
    if fish.len > 0: return fish

    result = getEnv("SHELL")
    if result.len == 0: result = "/bin/sh"


proc subscribe[T](v: var T) =
  when T is Property:
    v.changed.firstHandHandler = proc(env: pointer) {.nimcall.} =
      save config
  else:
    for field in v.fields:
      subscribe field

subscribe config


const vscodeThemeJson = staticRead("../../../themes/vscode.json")
const lightThemeJson = staticRead("../../../themes/light.json")

let darkColorTheme = vscodeThemeJson.fromJson(ColorTheme)
let lightColorTheme = lightThemeJson.fromJson(ColorTheme)

var colorTheme* = darkColorTheme.property
  ## current color theme of the editor and app chrome;
  ## read as `colorTheme.field` (bindings track it automatically),
  ## switched by `applyUiTheme`


var configEvents: EventHandler
  ## global event handler for reacting to config property changes

var locale*: Property[LangVar]


proc applyLanguage*() =
  ## applies the language selected in the config to the global locale
  if config.language[].len > 0:
    globalLocale[0] = (config.language[], "")
  else:
    globalLocale[0] = systemLocale()
  locale[] = globalLocale


proc applyUiTheme*() =
  ## switches the whole interface (toscel widgets + editor + terminal) to the
  ## theme selected in the config
  if config.uiTheme[] == "light":
    colorTheme[] = lightColorTheme
    setToscelTheme(ttkLight)
  else:
    colorTheme[] = darkColorTheme
    setToscelTheme(ttkDark)


applyLanguage()
applyUiTheme()

config.language.changed.connectTo configEvents: applyLanguage()
config.uiTheme.changed.connectTo configEvents: applyUiTheme()


let font_monospace* = findMonospaceTypeface(config.fontMonospace[])

