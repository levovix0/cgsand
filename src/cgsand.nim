import std/[os, math]
import pkg/[ecs]
import pkg/siwin
import pkg/sigui/[uibase, window, mouseArea, animations, windowCreation]
import pkg/toscel/dialogs
import ./cgsand/gui/[code_editor, hex_editor, document_view, title_bar, terminal, splitter, breadcrumbs, file_tree, scene_tree, activity_bar, settings, find_replace, color_picker]
import ./cgsand/logic/[configuration, scripts, file_openers, shortcuts]
import ./cgsand/logic/world_view/[renderer]

when defined(inspector):
  import pkg/sigui/inspector


scripts.scriptEntityBounds = renderer.entityBoundsCallback
scripts.scriptWorldBounds = renderer.worldBoundsCallback
scripts.scriptTextSize = renderer.textSizeCallback


const
  activityBarWidth = 40'f32
  fileTreePanelWidth = 220'f32


type
  CgsandApp* = ref object
    window*: UiWindow
    documentView*: DocumentView
    codeEditor*: CodeEditor
    hexEditor*: HexEditor
    findPanel*: FindReplacePanel
    colorPicker*: ColorPickerPopup
    fileTree*: FileTree
    sceneTree*: SceneTree
    activityBar*: ActivityBar
    breadcrumbs*: Breadcrumbs
    settingsWindow*: SettingsWindow
    terminal*: Terminal
    titleBar*: TitleBar


proc setupApp*(win: UiWindow): CgsandApp =
  ## builds the whole application UI inside an already created window `win`:
  ## document view, code editor, file tree, breadcrumbs, terminal and title bar
  ##
  ## does not create a window and does not run the event loop, so it can be
  ## used with a headless window (sigui/testutils) to test the app without
  ## showing anything on screen:
  ##
  ## .. code-block:: nim
  ##   import sigui/testutils, cgsand
  ##   let win = newHeadlessUiWindow(size = ivec2(1280, 800))
  ##   let app = setupApp(win)
  ##   win.frame()
  ##   app.codeEditor.open(Location(path: "examples/tutorial_use.nim"))
  ##   win.frame()
  var app = CgsandApp(window: win)
  result = app

  # whether the editor pane currently shows the hex editor (a binary file)
  # instead of the code editor; switched by the file openers
  var hexShown = false.property

  win.makeLayout:
    this.clearColor = "#00000000".color

    proc onWindowResize =
      # siwin window title/border regions are in device pixels (see windowPartAt)
      let uiScale = win.uiScale[]
      when defined(windows):
        let titleStartX = app.titleBar.titleRegionStartX[]
        let titleEndX = app.titleBar.w[] - app.titleBar.windowControlsWidth
        win.siwinWindow.setTitleRegion(
          (app.titleBar.globalXy + vec2(titleStartX, 0)) * uiScale,
          vec2(max(titleEndX - titleStartX, 0), app.titleBar.h[]) * uiScale,
        )
      else:
        win.siwinWindow.setTitleRegion(app.titleBar.globalXy * uiScale, app.titleBar.wh * uiScale)
      win.siwinWindow.setBorderWidth(10 * uiScale, 0, 40 * uiScale)

    defer: onWindowResize()
    on this.w.changed:
      onWindowResize()
      if not win.siwinWindow.minimized:
        config.window.w[] = this.w[].int
    on this.h.changed:
      onWindowResize()
      if not win.siwinWindow.minimized:
        config.window.h[] = this.h[].int
    on ResizeEvent:
      # also fired when only the UI scale changes (e.g. monitor change on Wayland),
      # in which case w/h properties do not change
      onWindowResize()

    proc normalizePortions =
      let scale = config.codeEditorPortion[] + config.previewPortion[] + config.terminalPortion[]
      if not scale.almostEqual(1):
        config.codeEditorPortion{} /= scale
        config.previewPortion{} /= scale
        config.terminalPortion{} /= scale
        config.codeEditorPortion.changed.emit()
        config.previewPortion.changed.emit()
        config.terminalPortion.changed.emit()


    - RectShadow.new:
      this.fill(parent)
      radius = 7.5
      blurRadius = 10
      color = "#00000060".color


    - ClipRect.new as contentArea:
      this.fill(parent, 10)
      radius = 7.5

      on StateBoolChangedEvent:
        if e.kind == maximized:
          config.window.maximized[] = e.value

      radius = binding:
        if config.window.maximized[]: 0'f32
        else: 7.5

      binding:
        if config.window.maximized[]:
          this.fill(parent, 0)
        else:
          this.fill(parent, 10)


      - UiRect.new:
        this.fill(parent)
        color = binding: colorTheme[].bgTextArea


      - DocumentView.new as app.documentView:
        # the editor pane edge; anchors are used instead of the code editor's
        # visibility because the collapsed code editor resolves its `right`
        # anchor to zero size (while the hex editor may still be shown)
        this.left = binding:
          if config.codeEditorVisible[]:
            (if hexShown[]: app.hexEditor.right else: app.codeEditor.right)
          else:
            # with the editor closed, the activity bar and the file/scene tree
            # are still shown (when enabled), so the document view starts
            # to the right of them
            parent.left + (if config.activityBarVisible[]: activityBarWidth else: 0'f32) +
              app.fileTree.w[] + app.sceneTree.w[]
        this.right = binding:
          if app.terminal.visibility[] == collapsed: parent.right
          else: app.terminal.left
        top = app.titleBar.bottom
        bottom = parent.bottom


      - ActivityBar.new as app.activityBar:
        this.left = parent.left
        top = app.titleBar.bottom
        bottom = parent.bottom
        w = activityBarWidth
        # hidden by the "View - Activity bar" menu item, together with the
        # file/scene tree panel
        visibility = binding:
          if config.activityBarVisible[]: Visibility.visible
          else: Visibility.collapsed


      # todo: use palettes from toscel
      - FileTree.new as app.fileTree:
        this.left = parent.left + activityBarWidth
        top = app.titleBar.bottom
        bottom = parent.bottom
        w = binding:
          (if config.activityBarVisible[] and config.fileTreeVisible[] and
              config.leftPanelView[] == "files": fileTreePanelWidth else: 0'f32)
        visibility = binding:
          if config.activityBarVisible[] and config.fileTreeVisible[] and
              config.leftPanelView[] == "files":
            Visibility.visible
          else: Visibility.collapsed

        rootPath = getCurrentDir()
        currentFile = binding: config.scriptFile[]
        expandedDirs = this.currentFile[].parentDir.relativePath(this.rootPath[]).allExpandedDirsTo


      - SceneTree.new as app.sceneTree:
        this.left = parent.left + activityBarWidth
        top = app.titleBar.bottom
        bottom = parent.bottom
        w = binding:
          (if config.activityBarVisible[] and config.fileTreeVisible[] and
              config.leftPanelView[] == "scene": fileTreePanelWidth else: 0'f32)
        visibility = binding:
          if config.activityBarVisible[] and config.fileTreeVisible[] and
              config.leftPanelView[] == "scene":
            Visibility.visible
          else: Visibility.collapsed

        script = binding: app.documentView.script[]
        scriptStage = binding: app.documentView.scriptStage[]

      # the document view highlights the entities selected in the scene tree
      app.documentView.highlightedEntities[] = binding(app.documentView): app.sceneTree.selected[]


      - CodeEditor.new as app.codeEditor:
        w = binding: round(
          parent.w[] * config.codeEditorPortion[] /
          (config.codeEditorPortion[] + config.previewPortion[] + config.terminalPortion[])
        ) - (if config.activityBarVisible[]: activityBarWidth else: 0'f32) -
          app.fileTree.w[] - app.sceneTree.w[]
        this.left = binding:
          parent.left + (if config.activityBarVisible[]: activityBarWidth else: 0'f32) +
            app.fileTree.w[] + app.sceneTree.w[]
        this.fillVertical(parent)
        top = app.titleBar.bottom + 24
        bottom = parent.bottom
        visibility = binding:
          if config.codeEditorVisible[] and not hexShown[]: Visibility.visible
          else: Visibility.collapsed

      # the scene tree follows the code editor cursor: the entities generated
      # by the doc.add statement under the cursor are selected in the tree and
      # highlighted on the scene
      app.sceneTree.cursorFile[] = binding(app.codeEditor): app.codeEditor.cursorPath[]
      app.sceneTree.cursorLine[] = binding(app.codeEditor): app.codeEditor.cursorLine[]


      - HexEditor.new as app.hexEditor:
        # the same area of the editor pane as the code editor, so only one of
        # the two editors is visible at a time (see hexShown below)
        w = binding: round(
          parent.w[] * config.codeEditorPortion[] /
          (config.codeEditorPortion[] + config.previewPortion[] + config.terminalPortion[])
        ) - (if config.activityBarVisible[]: activityBarWidth else: 0'f32) -
          app.fileTree.w[] - app.sceneTree.w[]
        this.left = binding:
          parent.left + (if config.activityBarVisible[]: activityBarWidth else: 0'f32) +
            app.fileTree.w[] + app.sceneTree.w[]
        this.fillVertical(parent)
        top = app.titleBar.bottom + 24
        bottom = parent.bottom
        visibility = binding:
          if config.codeEditorVisible[] and hexShown[]: Visibility.visible
          else: Visibility.collapsed

      - Breadcrumbs() as app.breadcrumbs:
        # the same horizontal span as the editor pane; anchored to the editor
        # that is currently shown, because the collapsed one resolves its
        # anchors to zero size
        this.left = binding:
          (if hexShown[]: app.hexEditor.left else: app.codeEditor.left)
        this.right = binding:
          (if hexShown[]: app.hexEditor.right else: app.codeEditor.right)
        top = app.titleBar.bottom
        bottom = app.titleBar.bottom + 24
        visibility = binding:
          if config.codeEditorVisible[]: Visibility.visible
          else: Visibility.collapsed
        rootPath = getCurrentDir()
        currentFile = binding: config.scriptFile[]


      - Terminal.new as app.terminal:
        w = binding: round(
          parent.w[] * config.terminalPortion[] /
          (config.codeEditorPortion[] + config.previewPortion[] + config.terminalPortion[])
        )
        right = parent.right
        top = app.titleBar.bottom
        bottom = parent.bottom
        visibility = if config.terminalVisible[]: Visibility.visible else: Visibility.collapsed

        on this.visibility.changed:
          config.terminalVisible[] = this.visibility[] == visible


      - TitleBar(codeEditor: app.codeEditor, hexEditor: app.hexEditor, terminal: app.terminal) as app.titleBar:
        this.fillHorizontal(parent)
        h = 40

        doc = binding:
          if app.documentView.scriptStage[] == Idle and app.documentView.script[] != nil:
            app.documentView.script[].world
          else: nil

        currentFile = binding: config.scriptFile[]

        on this.titleRegionStartX.changed:
          onWindowResize()


      # --- application shortcuts (also listed in the "Key combinations" dialog
      # and shown as hints in the menubar) ---

      - (shortcut(["Ctrl+Shift+N"], "file.new", "New file")):
        on this.activated:
          app.fileTree.promptNewFile()

      - (shortcut(["Ctrl+O"], "file.open", "Open")):
        on this.activated:
          app.titleBar.openScript()

      - (shortcut(["Ctrl+S"], "file.save", "Save")):
        on this.activated:
          app.titleBar.saveScript()

      - (shortcut(["Ctrl+Shift+S"], "file.saveAs", "Save as")):
        on this.activated:
          app.titleBar.saveScriptAs()

      - (shortcut(["F5"], "app.recompile", "Recompile")):
        on this.activated:
          app.documentView.recompileScript()


      - Splitter.new:  # (codeEditor / document view)
        # hugs the editor pane edge; anchored to the editor that is currently
        # shown, because the collapsed one resolves its anchors to zero size
        this.fillVertical(parent)
        this.left = binding:
          (if hexShown[]: app.hexEditor.right else: app.codeEditor.right) - 2
        this.right = binding:
          (if hexShown[]: app.hexEditor.right else: app.codeEditor.right) + 2
        visibility = binding:
          (if config.codeEditorVisible[]: Visibility.visible else: Visibility.collapsed)
        anchorGlobalX = binding:
          app.codeEditor.globalX[] -
          (if config.activityBarVisible[]: activityBarWidth else: 0'f32) -
          app.fileTree.w[] - app.sceneTree.w[]

        on this.resized:
          config.codeEditorPortion[] = max(e, 0) / contentArea.w[]
          normalizePortions()


      - Splitter.new:  # (document view / terminal)
        this.achor = app.terminal.left
        anchorGlobalX = binding: app.terminal.globalX[] + app.terminal.w[]

        on this.resized:
          config.terminalPortion[] = max(-e, 0) / contentArea.w[]
          normalizePortions()


      # --- settings window, created last so that it is above everything ---

      - SettingsWindow.new as app.settingsWindow:
        visibility = binding:
          if app.settingsWindow.opened[]: Visibility.visible else: Visibility.collapsed

      app.titleBar.settingsOverlay = app.settingsWindow


    app.documentView.outputChannel[] = app.terminal.outputChannel


    let fileOpener = @[
      FileOpener HexEditorFileOpener(editor: app.hexEditor),
      FileOpener CodeEditorFileOpener(editor: app.codeEditor),
    ]

    app.titleBar.fileOpener[] = fileOpener
    app.terminal.fileOpener = fileOpener
    app.breadcrumbs.fileOpener[] = fileOpener
    app.fileTree.fileOpener[] = fileOpener
    app.sceneTree.fileOpener[] = fileOpener

    # the editor pane shows the hex editor while the opened file is binary
    # and the code editor otherwise; the current file of the app follows
    # whichever editor opened a file last
    app.hexEditor.openedFile.connectTo app.hexEditor:
      hexShown[] = true
      config.scriptFile[] = app.hexEditor.content.path[]
    app.codeEditor.openedFile.connectTo app.codeEditor:
      hexShown[] = false
      config.scriptFile[] = app.codeEditor.content.path[]

    app.titleBar.rebuildMenuBar()

    app.titleBar.newFileRequested.connectTo app.titleBar:
      app.fileTree.promptNewFile()

    app.fileTree.fileDeleted.connectTo app.fileTree, path:
      let gone = path.absolutePath.normalizedPath
      let keptDirs = app.fileTree.expandedDirs[]
      if app.hexEditor.content.path[].len > 0 and
          app.hexEditor.content.path[].absolutePath.normalizedPath == gone:
        app.hexEditor.closeIfPath(path)
        hexShown[] = false
      app.codeEditor.closeIfPath(path)
      if config.scriptFile[].len > 0 and
          config.scriptFile[].absolutePath.normalizedPath == gone:
        # the code editor may still hold another file that was hidden by the
        # hex view; keep that as the current file, otherwise clear it
        if app.codeEditor.content.path[].len > 0:
          config.scriptFile[] = app.codeEditor.content.path[]
        else:
          config.scriptFile[] = ""
          app.fileTree.expandedDirs[] = keptDirs

    # find & replace panel for the code editor, reacts to the editor
    # Ctrl+F / Ctrl+H / F3 / Shift+F3 shortcuts
    app.findPanel = connectFindReplace(app.codeEditor)

    # color editor popup for the code editor, opened by clicking a color
    # literal swatch (#rrggbb) in the code
    app.colorPicker = connectColorPicker(app.codeEditor.content)


    # the startup file (the current script) goes through the opener chain too,
    # so a binary file opens in the hex editor like any other
    block openStartupFile:
      let target = Location(path: config.scriptFile[])
      var opened = false
      for opener in fileOpener:
        if opener.canOpen(target):
          opener.open(target)
          opened = true
          break
      if not opened:
        # no opener accepted it — show the reason in the code editor
        app.codeEditor.open(target)


    on DropEvent:
      let files = win.siwinWindow.dragndropClipboard.files
      if files.len > 0:
        fileOpener.open(Location(path: files[0]))


when isMainModule:
  when defined(useX11):
    let win = newSiwinGlobals(x11).newOpenglWindow(
      size = ivec2(config.window.w[].int32, config.window.h[].int32),
      title = "cgsand",
      frameless = true,
      transparent = true,
    ).newUiWindow
  else:
    let win = newUiWindow(
      size = ivec2(config.window.w[].int32, config.window.h[].int32),
      title = "cgsand",
      frameless = true,
      transparent = true,
    )
  win.siwinWindow.maximized = config.window.maximized[]

  # results of system file dialogs (opened from the menu) are delivered on tick
  win.installFileDialogPolling()

  discard setupApp(win)

  when defined(inspector):
    openInspector win
  run win


when isMainModule:
  static: storeTypeids(currentSourcePath().parentDir / "cgsand/lib/typeids.txt")
  updateTranslations()
