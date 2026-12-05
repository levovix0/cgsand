import std/[math, unicode]
import pkg/[vmath, chroma]
import pkg/toscel/[focus, lineEdit]
import pkg/sigui/[uibase, events, mouseArea]
import ../logic/[configuration, code_editor, shortcuts]
import ./[code_editor]


type
  ColorPickAreaKind* = enum
    pickSv
    pickHue
    pickAlpha

  ColorPickArea* = ref object of MouseArea
    ## an interactive area of the color picker popup: the saturation/value
    ## square, the hue bar or the alpha bar; draws itself from the cached
    ## gradient images of its popup
    popup*: ColorPickerPopup
    pickKind*: ColorPickAreaKind

  ColorPickerPopup* = ref object of MouseArea
    ## VS Code-style color editor popup, opened by clicking a color literal
    ## swatch in the code editor (gui/code_editor.nim). Created by
    ## connectColorPicker; the popup node is added to the window lazily on
    ## first use, so it is always above the other panels.
    ##
    ## All changes made in the popup are applied to the editor text live.
    content*: CodeEditorContent
    arrangement*: CodeArrangement
      ## the arrangement the popup was opened for; when the editor replaces
      ## the text (reload, another file opened), the popup closes itself
    lineI*, startCol*, endCol*: int

    panelX*, panelY*: Property[float32]
    hue*, sat*, val*, alpha*: Property[float32]
    hexText*: Property[string]
    hexValid*: Property[bool] = true.property

    svArea*, hueArea*, alphaArea*: ColorPickArea
    hexEdit*: LineEdit

    svImage*, hueImage*, alphaImage*: DrawContextImage
    svImageHue*: float32


const
  CpPad = 10'f32
  CpSvW = 180'f32
  CpSvH = 140'f32
  CpBarW = 16'f32
  CpBarGap = 8'f32
  CpRowH = 28'f32
  CpPreviewW = 24'f32
  CpPanelW = CpPad + CpSvW + CpBarGap + CpBarW * 2 + CpBarGap + CpPad
  CpPanelH = CpPad + CpSvH + CpPad + CpRowH + CpPad
  CpSvImageW = 128
  CpSvImageH = 100
  CpBarImageH = 64


registerComponent ColorPickerPopup
registerComponent ColorPickArea


proc hsvToColor*(h, s, v, a: float32): Color =
  let c = v * s
  let hh = (((h mod 360) + 360) mod 360) / 60
  let x = c * (1 - abs(hh mod 2 - 1))
  var r1, g1, b1: float32
  case hh.int
  of 0: (r1, g1, b1) = (c, x, 0'f32)
  of 1: (r1, g1, b1) = (x, c, 0'f32)
  of 2: (r1, g1, b1) = (0'f32, c, x)
  of 3: (r1, g1, b1) = (0'f32, x, c)
  of 4: (r1, g1, b1) = (x, 0'f32, c)
  else: (r1, g1, b1) = (c, 0'f32, x)
  let m = v - c
  color(r1 + m, g1 + m, b1 + m, a)


proc colorToHsv*(c: Color): tuple[h, s, v: float32] =
  let maxc = max(c.r, max(c.g, c.b))
  let minc = min(c.r, min(c.g, c.b))
  let d = maxc - minc
  result.v = maxc
  result.s = if maxc > 0: d / maxc else: 0
  if d == 0:
    result.h = 0
  elif maxc == c.r:
    result.h = 60 * (((c.g - c.b) / d) mod 6)
  elif maxc == c.g:
    result.h = 60 * ((c.b - c.r) / d + 2)
  else:
    result.h = 60 * ((c.r - c.g) / d + 4)
  if result.h < 0: result.h += 360


proc buildSvImage*(this: ColorPickerPopup, ctx: DrawContext) =
  var data = newSeq[uint8](CpSvImageW * CpSvImageH * 4)
  for y in 0 ..< CpSvImageH:
    for x in 0 ..< CpSvImageW:
      let c = hsvToColor(
        this.hue[], x.float32 / (CpSvImageW - 1), 1 - y.float32 / (CpSvImageH - 1), 1,
      )
      let o = (y * CpSvImageW + x) * 4
      data[o] = uint8(round(c.r * 255))
      data[o + 1] = uint8(round(c.g * 255))
      data[o + 2] = uint8(round(c.b * 255))
      data[o + 3] = 255
  this.svImage = ctx.imageFromBuffer(ivec2(CpSvImageW, CpSvImageH), addr data[0])
  this.svImageHue = this.hue[]


proc buildBarImage(this: ColorPickerPopup, ctx: DrawContext, alpha: bool) =
  var data = newSeq[uint8](CpBarImageH * 4)
  for y in 0 ..< CpBarImageH:
    let t = y.float32 / (CpBarImageH - 1)
    let c = if alpha: color(1'f32, 1'f32, 1'f32, 1 - t)
            else: hsvToColor(t * 360, 1, 1, 1)
    data[y * 4] = uint8(round(c.r * 255))
    data[y * 4 + 1] = uint8(round(c.g * 255))
    data[y * 4 + 2] = uint8(round(c.b * 255))
    data[y * 4 + 3] = uint8(round(c.a * 255))
  let image = ctx.imageFromBuffer(ivec2(1, CpBarImageH), addr data[0])
  if alpha: this.alphaImage = image
  else: this.hueImage = image


method drawInner*(this: ColorPickArea, ctx: DrawContext) =
  let popup = this.popup
  let pos = this.globalXy
  let size = vec2(this.w[], this.h[])
  let dark = color(0'f32, 0'f32, 0'f32, 0.9)
  let light = color(1'f32, 1'f32, 1'f32, 0.9)

  case this.pickKind
  of pickSv:
    if popup.svImage == nil or popup.svImageHue != popup.hue[]:
      popup.buildSvImage(ctx)
    ctx.drawImage(rect(pos, size), popup.svImage, color(1, 1, 1, 1), radius = 3)
    let m = pos + vec2(popup.sat[] * this.w[], (1 - popup.val[]) * this.h[])
    ctx.drawRect(rect(m - vec2(4, 4), vec2(8, 8)), dark, thickness = 1)
    ctx.drawRect(rect(m - vec2(3, 3), vec2(6, 6)), light, thickness = 1)

  of pickHue:
    if popup.hueImage == nil:
      popup.buildBarImage(ctx, alpha = false)
    ctx.drawImage(rect(pos, size), popup.hueImage, color(1, 1, 1, 1), radius = 3)
    let y = pos.y + popup.hue[] / 360 * this.h[]
    ctx.drawRect(rect(vec2(pos.x - 1, y - 4), vec2(this.w[] + 2, 8)), dark, thickness = 1)
    ctx.drawRect(rect(vec2(pos.x, y - 3), vec2(this.w[], 6)), light, thickness = 1)

  of pickAlpha:
    if popup.alphaImage == nil:
      popup.buildBarImage(ctx, alpha = true)
    ctx.fillRect(rect(pos, size), colorTheme[].bgScrollBar, radius = 3)
    ctx.drawImage(rect(pos, size), popup.alphaImage, color(1, 1, 1, 1), radius = 3)
    let x = pos.x + popup.alpha[] * this.w[]
    ctx.drawRect(rect(vec2(x - 4, pos.y - 1), vec2(8, this.h[] + 2)), dark, thickness = 1)
    ctx.drawRect(rect(vec2(x - 3, pos.y), vec2(6, this.h[])), light, thickness = 1)


proc close*(this: ColorPickerPopup) =
  this.visibility[] = collapsed
  setFocus this.content


proc applyToText*(this: ColorPickerPopup, c: Color) =
  ## replaces the edited color literal with the formatted hex of `c`
  let content = this.content
  if content.arrangement != this.arrangement or
      this.lineI >= content.arrangement.lines.len:
    this.close()
    return
  let hex = formatColorHex(c, this.alpha[] < 0.999'f32)
  let arr = content.arrangement
  arr.deleteAt(this.lineI, this.startCol, this.lineI, this.endCol)
  arr.insertAt(this.lineI, this.startCol, hex.toRunes)
  this.endCol = this.startCol + hex.len
  finishEdit arr
  content.updateHeight()
  content.saveFile()


proc syncColor*(this: ColorPickerPopup) =
  let c = hsvToColor(this.hue[], this.sat[], this.val[], this.alpha[])
  this.hexText[] = formatColorHex(c, this.alpha[] < 0.999'f32)
  this.hexValid[] = true
  this.applyToText(c)
  redraw(this)
  redraw(this.content)


proc applySv*(this: ColorPickerPopup, x, y: float32) =
  this.sat[] = clamp(x / CpSvW, 0'f32, 1'f32)
  this.val[] = clamp(1 - y / CpSvH, 0'f32, 1'f32)
  this.syncColor()


proc applyHue*(this: ColorPickerPopup, y: float32) =
  this.hue[] = clamp(y / CpSvH, 0'f32, 1'f32) * 360
  this.syncColor()


proc applyAlpha*(this: ColorPickerPopup, y: float32) =
  this.alpha[] = clamp(1 - y / CpSvH, 0'f32, 1'f32)
  this.syncColor()


proc applyHex*(this: ColorPickerPopup, text: string) =
  try:
    let c = parseColorLiteral(text)
    let (h, s, v) = colorToHsv(c)
    this.hue[] = h
    this.sat[] = s
    this.val[] = v
    this.alpha[] = c.a
    this.syncColor()
  except ValueError:
    this.hexValid[] = false


proc open*(this: ColorPickerPopup, lineI, startCol, endCol: int, globalPos: Vec2) =
  ## shows the popup over the color literal at the given arrangement position
  let content = this.content
  if content.arrangement == nil or lineI >= content.arrangement.lines.len:
    return
  let line = content.arrangement.lines[lineI]
  if startCol >= line.runes.len: return
  var c: Color
  try:
    c = parseColorLiteral($line.runes[startCol ..< min(endCol, line.runes.len)])
  except ValueError:
    return

  this.arrangement = content.arrangement
  this.lineI = lineI
  this.startCol = startCol
  this.endCol = endCol
  let (h, s, v) = colorToHsv(c)
  this.hue[] = h
  this.sat[] = s
  this.val[] = v
  this.alpha[] = c.a
  this.svImage = nil  # force a rebuild for the new hue
  this.hexText[] = formatColorHex(c, c.a < 0.999'f32)
  this.hexValid[] = true
  this.panelX[] = clamp(globalPos.x, 0'f32, max(this.root.w[] - CpPanelW, 0'f32))
  this.panelY[] = clamp(globalPos.y + 18'f32, 0'f32, max(this.root.h[] - CpPanelH, 0'f32))
  content.pushUndoSnapshot()
  setFocus this.hexEdit
  this.visibility[] = visible
  redraw(this)


method init*(this: ColorPickerPopup) =
  procCall this.super.init()

  this.makeLayout:
    x = 0
    y = 0
    w = binding: parent.w[]
    h = binding: parent.h[]
    visibility = collapsed

    # the popup claims all mouse events over itself, so clicks on the panel
    # don't reach the editor underneath; a click outside of the panel closes it
    on this.pressed[] == true:
      let p = this.mouseXy[]
      if not (p.x in root.panelX[] .. root.panelX[] + CpPanelW and
          p.y in root.panelY[] .. root.panelY[] + CpPanelH):
        root.close()

    on this.scrolled:
      root.close()

    - (shortcut(["Esc"], "edit.closeColorPicker", "Close color picker", context = scWidgetWithChildren)):
      on this.activated: root.close()

    - UiRect.new:
      x = binding: root.panelX[]
      y = binding: root.panelY[]
      w = CpPanelW
      h = CpPanelH
      radius = 6
      color = colorTheme[].bgOverlay

    - UiRectBorder.new:
      x = binding: root.panelX[]
      y = binding: root.panelY[]
      w = CpPanelW
      h = CpPanelH
      radius = 6
      borderWidth = 1
      color = colorTheme[].borderOverlay

    - ColorPickArea.new as root.svArea:
      x = binding: root.panelX[] + CpPad
      y = binding: root.panelY[] + CpPad
      w = CpSvW
      h = CpSvH
      cursor = (ref Cursor)(kind: builtin, builtin: BuiltinCursor.cross)

      on this.moved:
        if this.pressed[]:
          root.applySv(this.mouseX[], this.mouseY[])

    - ColorPickArea.new as root.hueArea:
      x = binding: root.panelX[] + CpPad + CpSvW + CpBarGap
      y = binding: root.panelY[] + CpPad
      w = CpBarW
      h = CpSvH
      cursor = (ref Cursor)(kind: builtin, builtin: BuiltinCursor.cross)

      on this.moved:
        if this.pressed[]:
          root.applyHue(this.mouseY[])

    - ColorPickArea.new as root.alphaArea:
      x = binding: root.panelX[] + CpPad + CpSvW + CpBarGap * 2 + CpBarW
      y = binding: root.panelY[] + CpPad
      w = CpBarW
      h = CpSvH
      cursor = (ref Cursor)(kind: builtin, builtin: BuiltinCursor.cross)

      on this.moved:
        if this.pressed[]:
          root.applyAlpha(this.mouseY[])

    - UiRect.new:
      # preview of the edited color
      x = binding: root.panelX[] + CpPad
      y = binding: root.panelY[] + CpPad + CpSvH + CpPad + (CpRowH - CpPreviewW) / 2
      w = CpPreviewW
      h = CpPreviewW
      radius = 3
      color = binding: hsvToColor(root.hue[], root.sat[], root.val[], root.alpha[])

    - UiRectBorder.new:
      x = binding: root.panelX[] + CpPad
      y = binding: root.panelY[] + CpPad + CpSvH + CpPad + (CpRowH - CpPreviewW) / 2
      w = CpPreviewW
      h = CpPreviewW
      radius = 3
      borderWidth = 1
      color = colorTheme[].borderOverlay

    - LineEdit.new as root.hexEdit:
      x = binding: root.panelX[] + CpPad + CpPreviewW + CpBarGap
      y = binding: root.panelY[] + CpPad + CpSvH + CpPad
      w = CpPanelW - CpPad * 2 - CpPreviewW - CpBarGap
      h = CpRowH
      text = binding: root.hexText[]
      root.hexText[] = binding: this.text[]
      valid = binding: root.hexValid[]

      on this.textArea.textEdited:
        root.applyHex(this.text[])

  this.svArea.popup = this
  this.svArea.pickKind = pickSv
  this.hueArea.popup = this
  this.hueArea.pickKind = pickHue
  this.alphaArea.popup = this
  this.alphaArea.pickKind = pickAlpha


proc connectColorPicker*(content: CodeEditorContent): ColorPickerPopup =
  ## creates the color editor popup for `content` and connects it to the
  ## editor's color-swatch-click events
  let popup = ColorPickerPopup.new()
  popup.content = content

  content.colorPickerRequested.connectTo popup, req:
    if popup.parent == nil:
      content.root.addChild(popup)
      initIfNeeded(popup)
    popup.open(req.lineI, req.startCol, req.endCol, req.globalPos)

  # close when the editor text is replaced under the popup
  # (file reload, another file opened)
  content.root.onTick.connectTo popup:
    if popup.visibility[] == visible and
        (popup.arrangement == nil or content.arrangement != popup.arrangement):
      popup.close()

  result = popup