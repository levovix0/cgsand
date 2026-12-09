## file tree panel like in VSCode: shows the directory tree of the workspace
## root, folders are expanded/collapsed by click, files are opened by click

import std/[os, algorithm, strutils]
import pkg/sigui/[uibase, events, mouseArea, scrollArea, layouts, animations, windowCreation]
import pkg/toscel/[fonts, icons, transitions, colors, label, lineEdit, button, modalOverlay, focus]
import ../logic/[configuration, file_openers, asyncio]
import ./breadcrumbs

type
  FilePromptKind = enum
    fpCreate, fpDelete

  TreeEntry = object
    name: string
    path: string
      ## full path of the entry
    relPath: string
      ## path relative to the tree root, in the form used by `expandedDirs`
    isDir: bool
    depth: int
    expanded: bool

  FileTree* = ref object of Uiobj
    rootPath*: Property[string]
      ## directory the tree displays
    currentFile*: Property[string]
      ## file highlighted as opened
    fileOpener* {.unprintable.}: Property[seq[FileOpener]]

    expandedDirs*: Property[seq[string]]
      ## paths of folders that show their children, relative to the tree root:
      ##   "dirname" expands <root>/dirname
      ##   "path/to/dirname" expands <root>/path/to/dirname

    fileDeleted*: Event[string]
      ## a file was removed from disk; the open editor should drop it

    treeRevision: Property[int]
      ## bumped after a file is created or deleted, so the rows are rebuilt
    menuDir: string
      ## directory a new file would be created in
    menuFile: string
      ## file under the menu, "" when the menu was opened on a folder
    menuCanDelete: Property[bool]
    menuX, menuY: Property[float32]
    contextMenu: MouseArea

    promptOpened: Property[bool]
    promptOverlay: ModalOverlay
    promptKind: FilePromptKind
    promptDir: string
    promptPath: string
    promptName: Property[string]
    promptError: Property[string]
    pendingOpen: string
      ## file to open on the next frame, so the Enter that confirmed the
      ## dialog is not typed into the editor
    openHooked: bool

registerComponent FileTree


const
  treeFontSize = 13'f32
  treeIconSize = 13'f32
  treeRowHeight = 24'f32
  treeIndentStep = 16'f32
    # indent per nesting level; files reserve the same space for the chevron
    # as folders do, so icons of different rows stay aligned
  treeChevronSpace = 4 + treeIconSize + 4
  menuItemH = 28'f32
  menuW = 200'f32
  menuH = menuItemH * 2


proc `<`(a, b: TreeEntry): bool = a.name < b.name


proc allExpandedDirsTo*(path: string): seq[string] =
  ## for something like "path/to/dir" returns @["path", "path/to", "path/to/dir"]
  var path = path
  result.insert path
  while true:
    var (head, _) = path.splitPath
    if head == "/" or head == "": break
    path = head
    result.insert path


proc visibleEntries(dir: string, dirRel: string, depth: int, expandedDirs: seq[string], result: var seq[TreeEntry]) =
  ## entries of `dir` (`dirRel` is `dir` relative to the tree root, "" for the root itself),
  ## descending into each expanded folder right after the folder itself, so children appear directly under it
  var folders: seq[TreeEntry] = @[]
  var files: seq[TreeEntry] = @[]

  for kind, path in walkDir(dir):
    let tail = path.splitPath.tail
    let relPath = (if dirRel == "": tail else: dirRel / tail)
    # `expandedDirs` contains paths relative to the tree root, like relPath
    let expanded = relPath in expandedDirs
    if kind in {pcDir, pcLinkToDir}:
      folders.add(TreeEntry(name: tail, path: path, relPath: relPath, isDir: true, depth: depth, expanded: expanded))
    else:
      files.add(TreeEntry(name: tail, path: path, relPath: relPath, isDir: false, depth: depth))

  for folder in sorted folders:
    result.add folder
    if folder.expanded:
      visibleEntries(folder.path, folder.relPath, depth + 1, expandedDirs, result)

  result.add sorted files


proc validFileName(name: string): bool =
  ## a single path segment that can be created on Windows and everywhere else
  if name.len == 0 or name == "." or name == "..": return false
  if name[^1] in {' ', '.'}: return false
  for ch in name:
    if ch in {'<', '>', ':', '"', '/', '\\', '|', '?', '*'}: return false
  true


proc closeMenu(this: FileTree) =
  if this.contextMenu != nil:
    this.contextMenu.visibility[] = collapsed


proc revealDir(this: FileTree, dir: string) =
  ## expand every folder from the tree root down to `dir`
  let rel = dir.absolutePath.relativePath(this.rootPath[].absolutePath)
  if rel == "." or rel.startsWith(".."): return
  var dirs = this.expandedDirs[]
  for part in allExpandedDirsTo(rel):
    if part.len > 0 and part notin dirs:
      dirs.add part
  this.expandedDirs[] = dirs


proc confirmPrompt(this: FileTree) =
  if not this.promptOpened[]: return
  if this.promptKind == fpCreate:
    let name = this.promptName[].strip
    if not validFileName(name):
      this.promptError[] = tr"Enter a file name"
      return
    let path = this.promptDir / name
    if fileExists(path) or dirExists(path):
      this.promptError[] = tr"A file with this name already exists"
      return
    try:
      writeFile(path, "")
    except CatchableError as exc:
      this.promptError[] = exc.msg
      return
    this.revealDir(this.promptDir)
    this.treeRevision[] = this.treeRevision[] + 1
    this.promptOpened[] = false
    # opened on the next frame: the Enter key that confirmed the dialog also
    # produces a text event, and opening now would type it into the new file
    this.pendingOpen = path.absolutePath
    if not this.openHooked and this.root != nil:
      this.openHooked = true
      this.root.onTick.connectTo this:
        if this.pendingOpen.len == 0: return
        let openPath = this.pendingOpen
        this.pendingOpen = ""
        this.fileOpener[].open(Location(path: openPath))
  else:
    if this.promptPath.len == 0 or not fileExists(this.promptPath): 
      this.promptOpened[] = false
      this.treeRevision[] = this.treeRevision[] + 1
      return
    # a save scheduled by the editor can still be in flight; wait for it so
    # the write does not recreate the file after it is removed
    var waited = 0
    while fileSavesPending() and waited < 2000:
      sleep(10)
      waited += 10
    try:
      removeFile(this.promptPath)
    except CatchableError as exc:
      this.promptError[] = exc.msg
      return
    let deleted = this.promptPath
    this.promptOpened[] = false
    this.treeRevision[] = this.treeRevision[] + 1
    this.fileDeleted.emit(deleted)


proc ensurePrompt(this: FileTree) =
  ## the dialog is a child of the window, so it is painted above the editor
  if this.promptOverlay != nil: return
  if this.root == nil: return
  let tree = this
  let overlay = ModalOverlay.new()
  this.root.addChild(overlay)
  initIfNeeded(overlay)
  this.promptOverlay = overlay
  overlay.content.w[] = 440
  overlay.content.h[] = 176

  overlay.opened.changed.connectTo overlay:
    if not overlay.opened[]:
      tree.promptOpened[] = false

  overlay.gotSignal.connectTo overlay, signal:
    if not tree.promptOpened[]: return
    if signal of WindowEvent and signal.WindowEvent.event of KeyEvent:
      let e = (ref KeyEvent)(signal.WindowEvent.event)
      if e.pressed and e.key == Key.enter:
        signal.WindowEvent.handled = true
        tree.confirmPrompt()

  overlay.makeLayout:
    opened = binding: tree.promptOpened[]

    --- Uiobj.new:
      <--- {update}: tree.promptOpened[]; config.language[]

      if tree.promptOpened[]:
        this.fill(parent.content)

        - UiRect.new:
          this.fill(parent)
          radius = 8
          color = binding: colorTheme[].bgOverlay

        - UiRectBorder.new:
          this.fill(parent)
          radius = 8
          borderWidth = 1
          color = binding: colorTheme[].borderOverlay

        - Label.new:
          left = parent.left + 16
          centerY = parent.top + 28
          text = if tree.promptKind == fpCreate: tr"New file" else: tr"Delete file"
          fontSize = 16
          color = binding: colorTheme[].sText

        if tree.promptKind == fpCreate:
          - LineEdit.new:
            left = parent.left + 16
            right = parent.right - 16
            top = parent.top + 52
            placeholder = tr"File name"
            text = tree.promptName[]
            tree.promptName[] = binding: this.text[]
            valid = binding: tree.promptError[].len == 0

            on this.textArea.textEdited:
              tree.promptError[] = ""

            setFocus this
        else:
          - Label.new:
            left = parent.left + 16
            right = parent.right - 16
            top = parent.top + 58
            text = tr"Delete this file?" & " " & tree.promptPath.splitPath.tail
            fontSize = 14
            color = binding: colorTheme[].sText

        - Label.new:
          left = parent.left + 16
          right = parent.right - 16
          top = parent.top + 96
          text = binding: tree.promptError[]
          fontSize = 13
          color = binding: colorTheme[].sError

        - Button.new as confirmButton:
          right = parent.right - 16
          bottom = parent.bottom - 16
          text = if tree.promptKind == fpCreate: tr"Create" else: tr"Delete"
          accent = true

          on this.activated:
            tree.confirmPrompt()

        - Button.new:
          right = confirmButton.left - 8
          bottom = parent.bottom - 16
          text = tr"Cancel"

          on this.activated:
            tree.promptOpened[] = false


proc beginCreate(this: FileTree) =
  this.closeMenu()
  this.promptKind = fpCreate
  this.promptDir = this.menuDir
  this.promptName[] = ""
  this.promptError[] = ""
  this.promptOpened[] = true
  this.ensurePrompt()


proc promptNewFile*(this: FileTree) =
  ## ask for a file name; the file is created in the open file's folder when
  ## that folder is inside the workspace, otherwise in the workspace root
  if this.promptOpened[]: return
  var dir = this.rootPath[]
  let current = this.currentFile[]
  if current.len > 0:
    let parent = current.parentDir
    if parent.len > 0 and dirExists(parent):
      let rel = parent.absolutePath.relativePath(this.rootPath[].absolutePath)
      if rel == "." or (not rel.startsWith("..") and not isAbsolute(rel)):
        dir = parent
  this.menuDir = dir
  this.beginCreate()


proc beginDelete(this: FileTree) =
  if not this.menuCanDelete[]: return
  this.closeMenu()
  this.promptKind = fpDelete
  this.promptPath = this.menuFile
  this.promptError[] = ""
  this.promptOpened[] = true
  this.ensurePrompt()


proc ensureMenu(this: FileTree) =
  if this.contextMenu != nil: return
  if this.root == nil: return
  let tree = this
  let menu = MouseArea.new()
  this.root.addChild(menu)
  initIfNeeded(menu)
  this.contextMenu = menu

  menu.makeLayout:
    x = 0
    y = 0
    w = binding: parent.w[]
    h = binding: parent.h[]
    visibility = collapsed
    acceptedButtons = {MouseButton.left, MouseButton.middle, MouseButton.right}
    allowEventFallthrough = true

    on this.pressed[] == true:
      let p = this.mouseXy[]
      if not (p.x in tree.menuX[] .. tree.menuX[] + menuW and
          p.y in tree.menuY[] .. tree.menuY[] + menuH):
        tree.closeMenu()

    on this.scrolled:
      tree.closeMenu()

    - UiRect.new:
      x = binding: tree.menuX[]
      y = binding: tree.menuY[]
      w = menuW
      h = menuH
      radius = 4
      color = colorTheme[].bgExplorer

    - UiRectBorder.new:
      x = binding: tree.menuX[]
      y = binding: tree.menuY[]
      w = menuW
      h = menuH
      radius = 4
      borderWidth = 1
      color = colorTheme[].borderOverlay

    - MouseArea.new:
      x = binding: tree.menuX[]
      y = binding: tree.menuY[]
      w = menuW
      h = menuItemH
      cursor = (ref Cursor)(kind: builtin, builtin: BuiltinCursor.arrow)

      - UiRect.new:
        this.fill(parent)
        radius = 2
        color = binding:
          if parent.hovered[]: colorTheme[].bgSelection
          else: color(0'f32, 0'f32, 0'f32, 0'f32)

      - UiText.new:
        x = 10
        centerY = parent.center
        text = binding: locale[].tr"New file"
        font = font_default.withSize(13)
        color = binding: colorTheme[].sText

      on this.clicked:
        tree.beginCreate()

    - MouseArea.new:
      x = binding: tree.menuX[]
      y = binding: tree.menuY[] + menuItemH
      w = menuW
      h = menuItemH
      cursor = (ref Cursor)(kind: builtin, builtin: BuiltinCursor.arrow)

      - UiRect.new:
        this.fill(parent)
        radius = 2
        color = binding:
          if parent.hovered[] and tree.menuCanDelete[]: colorTheme[].bgSelection
          else: color(0'f32, 0'f32, 0'f32, 0'f32)

      - UiText.new:
        x = 10
        centerY = parent.center
        text = binding: locale[].tr"Delete"
        font = font_default.withSize(13)
        color = binding:
          if tree.menuCanDelete[]: colorTheme[].sText
          else: colorTheme[].fgMuted

      on this.clicked:
        tree.beginDelete()


proc showMenu(this: FileTree, path: string, isDir: bool, pos: Vec2) =
  if this.root == nil: return
  this.menuDir = if isDir: path else: path.parentDir
  this.menuFile = if isDir: "" else: path
  this.menuCanDelete[] = not isDir and fileExists(path)
  this.ensureMenu()
  this.menuX[] = pos.x.clamp(0'f32, max(this.root.w[] - menuW, 0'f32))
  this.menuY[] = pos.y.clamp(0'f32, max(this.root.h[] - menuH, 0'f32))
  this.contextMenu.visibility[] = visible


method init(this: FileTree) =
  procCall this.super.init()

  this.treeRevision = 0.property
  this.menuCanDelete = false.property
  this.menuX = 0'f32.property
  this.menuY = 0'f32.property
  this.promptOpened = false.property
  this.promptName = "".property
  this.promptError = "".property

  this.makeLayout:
    - UiRect.new:
      this.fill(parent)
      color = binding: colorTheme[].bgExplorer

    - Label.new:
      left = parent.left + 10
      centerY = parent.top + 16
      text = binding: locale[].tr"Files"
      fontSize = 13
      color = binding: colorTheme[].fgMuted

    # note: the ScrollArea itself is created once — putting it into a changable
    # child would delete and recreate it (with its scroll state) on every
    # content change, resetting the scroll position (e.g. after opening a file);
    # the changable child holds only the rows
    - ScrollArea.new:
      left = parent.left
      right = parent.right
      top = parent.top + 32
      bottom = parent.bottom

      # when the content shrinks (a folder is collapsed, a smaller workspace
      # root is opened) or the panel itself shrinks, the saved scroll offset
      # can point past the content — clamp it, so the panel doesn't show a
      # blank area
      #
      # note: each rebuild of the changable child passes through a state where
      # the fresh empty Layout is the only child of the ScrollArea — it sends
      # ChildAdded, scrollH is recalculated as 0. Clamping in that state would
      # reset the scroll offset on every rebuild, so clamp only when there is
      # actual content
      on this.scrollH.changed:
        if this.scrollH[] > 0:
          this.targetY[] = this.targetY[].clamp(0, (this.scrollH[] - this.h[]).max(0))

      on this.h.changed:
        if this.scrollH[] > 0:
          this.targetY[] = this.targetY[].clamp(0, (this.scrollH[] - this.h[]).max(0))

      --- Layout.col:  # the tree, recreated when the root, opened file, folders or language change
        <--- {update}: root.rootPath[]; root.expandedDirs[]; config.language[]; root.treeRevision[]

        var entries: seq[TreeEntry]
        try:
          visibleEntries(root.rootPath[], "", 0, root.expandedDirs[], entries)
        except CatchableError:
          discard

        for entryI, entry in entries:
          var entry = entry
          let entryPath = entry.path.absolutePath
          let entryIsDir = entry.isDir
          let indent = entry.depth.float32 * treeIndentStep

          - MouseArea.new:
            # rows are stacked vertically by the Layout, the indent of the
            # row content is set on the icons and the text below
            this.fillHorizontal(root)
            h = treeRowHeight
            cursor = pointingHand

            - UiRect.new:
              this.fill(parent)
              color = binding:
                if root.currentFile[].absolutePath == entryPath:
                  if parent.pressed[]: color_bg_accent_button_pressed[]
                  elif parent.hovered[]: color_bg_accent_button_hovered[]
                  else: color_bg_accent_button[]
                else:
                  if parent.pressed[]: color_bg_button_pressed[]
                  elif parent.hovered[]: color_bg_button_hovered[]
                  else: color_bg_button[]

              addTransition this.color

            if entry.isDir:
              - UiSvgImage.new:
                x = 4 + indent
                centerY = parent.center
                w = treeIconSize
                h = treeIconSize
                image = (if entry.expanded: "arrow-down".icon.svg else: "arrow-right".icon.svg)
                color = binding: colorTheme[].fgMuted

            - UiSvgImage.new:
              x = treeChevronSpace + indent
              centerY = parent.center
              w = treeIconSize
              h = treeIconSize
              image = (if entry.isDir: "folder".icon.svg else: "file".icon.svg)
              color = (if entry.isDir: folderIconColor(entry.path, false) else: fileIconColor(entry.path, false))

            - UiText.new:
              x = treeChevronSpace + treeIconSize + 6 + indent
              centerY = parent.center
              text = entry.name
              font = font_default.withSize(treeFontSize)
              color = binding:
                if root.currentFile[].absolutePath == entryPath: color_fg_accent[]
                elif parent.pressed[] or parent.hovered[]: color_fg_active[]
                else: color_fg[]

              addTransition this.color

            on MouseButtonEvent:
              if e.pressed and e.button == MouseButton.right and this.hovered[] and
                  not signal.handled:
                signal.handled = true
                root.showMenu(entryPath, entryIsDir, this.globalXy + this.mouseXy[])

            on this.clicked:
              if entry.isDir:
                var dirs = root.expandedDirs[]
                if entry.expanded:
                  let i = dirs.find(entry.relPath)
                  if i != -1: dirs.delete(i)
                else:
                  dirs.add entry.relPath
                root.expandedDirs[] = dirs
              else:
                root.fileOpener[].open(Location(path: entry.path.absolutePath))

        # the rebuild replaces every row with new MouseAreas that haven't seen
        # any real mouse move event yet, so a row doesn't know the cursor is
        # over it and silently swallows the click that rebuilt the tree (e.g.
        # the second click on a folder at the same position); re-dispatch the
        # current mouse position to update hover states of the fresh tree
        let win = root.parentUiWindow
        if win != nil:
          win.syncScale()
          let mouseMove = new MouseMoveEvent
          mouseMove[] = MouseMoveEvent(window: win.siwinWindow, pos: win.mouseState.pos,
            kind: MouseMoveKind.move)
          win.recieve(WindowEvent(sender: win, event: mouseMove))


method recieve*(this: FileTree, signal: Signal) =
  procCall this.super.recieve(signal)
  if signal of WindowEvent and signal.WindowEvent.event of MouseButtonEvent and
      signal.WindowEvent.handled == false:
    let e = (ref MouseButtonEvent)signal.WindowEvent.event
    if e.pressed and e.button == MouseButton.right and this.root != nil:
      let pos = this.root.mouseState.pos
      if pos.x >= this.globalX[] and pos.x < this.globalX[] + this.w[] and
          pos.y >= this.globalY[] and pos.y < this.globalY[] + this.h[]:
        signal.WindowEvent.handled = true
        this.showMenu(this.rootPath[], true, pos)
