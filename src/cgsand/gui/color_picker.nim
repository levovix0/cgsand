import std/[math, unicode]
import pkg/[vmath, chroma, shady]
import pkg/toscel/[focus, lineEdit]
import pkg/sigui/[uibase, events, mouseArea, rendering/rice_backend]
import pkg/rice/shaders
import ../logic/[configuration, code_editor, shortcuts]
import ./[code_editor, icons]


type
  SaturationValueSquare* = ref object of ShaderIcon
  HueBar* = ref object of ShaderIcon
  AlphaBar* = ref object of ShaderIcon

  ColorPickAreaKind* = enum
    saturation_value
    hue
    alpha

  ColorPickArea* = ref object of MouseArea
    ## an interactive area of the color picker popup: saturation/value square and hue/alpha bar
    popup: ColorPickerPopup
    pickKind*: /ColorPickAreaKind

  ColorPickerPopup* = ref object of MouseArea
    ## VS Code-style color editor popup, opened by clicking a color literal swatch in the code editor (gui/code_editor.nim).
    ## Created by connectColorPicker; the popup node is added to the window lazily on first use, so it is always above the other panels.
    ## All changes made in the popup are applied to the editor text live.
    content*: CodeEditorContent
    arrangement*: CodeArrangement
    lineI*, startCol*, endCol*: int

    panelX*, panelY*: /float32
    color*: /Color
    hsv*: ColorHSV
    hexText*: /string
    hexValid*: /bool = /true

    hexEdit*: LineEdit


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


registerComponent ColorPickerPopup
registerComponent ColorPickArea



proc hsvaColorVec4*(h, s, v, a: float32): Vec4 =
  # shaders currently can't handle custom types like Color from chroma, so the must define this for Vec4
  let c = v * s
  let hh = (((h mod 360) + 360) mod 360) / 60
  let x = c * (1 - abs(hh mod 2 - 1))
  var r1, g1, b1: float32
  case hh.int
  of 0: r1 = c; g1 = x; b1 = 0
  of 1: r1 = x; g1 = c; b1 = 0
  of 2: r1 = 0; g1 = c; b1 = x
  of 3: r1 = 0; g1 = x; b1 = c
  of 4: r1 = x; g1 = 0; b1 = c
  else: r1 = c; g1 = 0; b1 = x
  let m = v - c
  result = vec4(r1 + m, g1 + m, b1 + m, a)


proc withAlpha*(c: Color, a: float32): Color = color(c.r, c.g, c.b, a)



method init*(this: ColorPickArea) =
  procCall this.super.init()
  this.makeLayout:
    cursor = (ref Cursor)(kind: builtin, builtin: BuiltinCursor.cross)

makeIcon SaturationValueSquare:
  glCol = hsvaColorVec4(@(color.r * 360), pos.x / size.x, 1 - pos.y / size.y, 1)

makeIcon HueBar:
  glCol = hsvaColorVec4(pos.y / size.y * 360, 1, 1, 1)

makeIcon AlphaBar:
  let c =
    if (((pos.x / size.x * 2) mod 1) > 0.5) == (((pos.y / size.x * 2) mod 1) > 0.5):
      vec4(0.4, 0.4, 0.4, 1)
    else:
      vec4(0.2, 0.2, 0.2, 1)
  glCol = @(color) * (1 - pos.y / size.y) + c * (pos.y / size.y)


method drawInner*(this: ColorPickArea, ctx: DrawContext) =
  let popup = this.popup
  let pos = this.globalXy
  let dark = color(0'f32, 0'f32, 0'f32)
  let light = color(1'f32, 1'f32, 1'f32)
  let color = popup.color[]
  let hsv = popup.hsv

  case this.pickKind[]
  of saturation_value:
    let m = pos + vec2(hsv.s / 100 * this.w[], (1 - hsv.v / 100) * this.h[])
    SaturationValueSquare().draw(ctx, this, color(hsv.h / 360, 1, 1))
    ctx.drawRect(rect(m - vec2(4, 4), vec2(8, 8)), dark, thickness = 1)
    ctx.drawRect(rect(m - vec2(3, 3), vec2(6, 6)), light, thickness = 1)

  of hue:
    let y = pos.y + hsv.h / 360 * this.h[]
    HueBar().draw(ctx, this, color.withAlpha(1))
    ctx.drawRect(rect(vec2(pos.x - 1, y - 4), vec2(this.w[] + 2, 8)), dark, thickness = 1)
    ctx.drawRect(rect(vec2(pos.x, y - 3), vec2(this.w[], 6)), light, thickness = 1)

  of alpha:
    let y = pos.y + (1 - color.a) * this.h[]
    AlphaBar().draw(ctx, this, color.withAlpha(1))
    ctx.drawRect(rect(vec2(pos.x - 1, y - 4), vec2(this.w[] + 2, 8)), dark, thickness = 1)
    ctx.drawRect(rect(vec2(pos.x, y - 3), vec2(this.w[], 6)), light, thickness = 1)


proc close*(this: ColorPickerPopup) =
  if this.visibility[] == collapsed: return
  # opening the picker pushed a snapshot; drop it when the text never changed,
  # so a cancelled edit does not consume the redo stack
  if this.content != nil:
    this.content.discardUnchangedUndoSnapshot()
  this.visibility[] = collapsed
  setFocus this.content


proc applyToText*(this: ColorPickerPopup, c: Color) =
  ## replaces the edited color literal with the formatted hex of `c`
  let content = this.content
  if content.arrangement != this.arrangement or
      this.lineI >= content.arrangement.lines.len:
    this.close()
    return
  let before = content.arrangement.fileContent()
  let hex = formatColorHex(c, this.color[].a < 0.999'f32)
  let arr = content.arrangement
  arr.deleteAt(this.lineI, this.startCol, this.lineI, this.endCol)
  arr.insertAt(this.lineI, this.startCol, hex.toRunes)
  this.endCol = this.startCol + hex.len
  finishEdit arr
  if arr.fileContent() != before:
    content.clearRedoHistory()
  content.updateHeight()
  content.saveFile()


proc syncColor*(this: ColorPickerPopup) =
  this.hexText[] = formatColorHex(this.color[], this.color[].a < 0.999'f32)
  this.hexValid[] = true
  this.applyToText(this.color[])
  redraw(this)
  redraw(this.content)


proc applySv*(this: ColorPickerPopup, s, v: float32) =
  this.hsv = hsv(
    this.hsv.h,
    s.clamp(0, 1) * 100,
    v.clamp(0, 1) * 100,
  )
  this.color[] = this.hsv.color.withAlpha(this.color[].a)
  this.syncColor()


proc applyHue*(this: ColorPickerPopup, h: float32) =
  this.hsv = hsv(
    h.clamp(0, 1) * 360,
    this.hsv.s,
    this.hsv.v,
  )
  this.color[] = this.hsv.color.withAlpha(this.color[].a)
  this.syncColor()


proc applyAlpha*(this: ColorPickerPopup, a: float32) =
  this.color[] = this.color[].withAlpha(a.clamp(0, 1))
  this.syncColor()


proc applyHex*(this: ColorPickerPopup, text: string) =
  try:
    this.color[] = parseColorLiteral(text)
    this.hsv = this.color[].hsv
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
  let c =
    try: parseColorLiteral($line.runes[startCol ..< min(endCol, line.runes.len)])
    except ValueError: return

  this.arrangement = content.arrangement
  this.lineI = lineI
  this.startCol = startCol
  this.endCol = endCol
  this.color[] = c
  this.hsv = this.color[].hsv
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

    - UiRect():
      x = binding: root.panelX[]
      y = binding: root.panelY[]
      w = CpPanelW
      h = CpPanelH
      radius = 6
      color = colorTheme[].bgOverlay

    - UiRectBorder():
      x = binding: root.panelX[]
      y = binding: root.panelY[]
      w = CpPanelW
      h = CpPanelH
      radius = 6
      borderWidth = 1
      color = colorTheme[].borderOverlay

    - ColorPickArea(popup: root) as svRect:
      x = binding: root.panelX[] + CpPad
      y = binding: root.panelY[] + CpPad
      w = CpSvW
      h = CpSvH
      pickKind = saturation_value

      on this.moved:
        if this.pressed[]:
          root.applySv(this.mouseX[] / this.w[], 1 - this.mouseY[] / this.h[])
      on this.pressed[] == true:
        root.applySv(this.mouseX[] / this.w[], 1 - this.mouseY[] / this.h[])

    - ColorPickArea(popup: root) as hueRect:
      this.fillVertical(svRect)
      left = svRect.right + CpBarGap
      w = CpBarW
      pickKind = hue

      on this.moved:
        if this.pressed[]:
          root.applyHue(this.mouseY[] / this.h[])
      on this.pressed[] == true:
        root.applyHue(this.mouseY[] / this.h[])

    - ColorPickArea(popup: root):
      this.fillVertical(svRect)
      left = hueRect.right + CpBarGap
      w = CpBarW
      pickKind = alpha

      on this.moved:
        if this.pressed[]:
          root.applyAlpha(1 - this.mouseY[] / this.h[])
      on this.pressed[] == true:
        root.applyAlpha(1 - this.mouseY[] / this.h[])

    - UiRect() as previewColor:
      # preview of the edited color
      top = root.hexEdit.top
      left = svRect.left
      w = CpPreviewW
      h = CpPreviewW
      radius = 3
      color = binding: root.color[]

      - UiRectBorder(fill parent):
        radius = parent.radius[] - 1
        color = binding: colorTheme[].borderOverlay

    - LineEdit() as root.hexEdit:
      x = binding: root.panelX[] + CpPad + CpPreviewW + CpBarGap
      y = binding: root.panelY[] + CpPad + CpSvH + CpPad
      w = CpPanelW - CpPad * 2 - CpPreviewW - CpBarGap
      h = CpRowH
      text = binding: root.hexText[]
      root.hexText[] = binding: this.text[]
      valid = binding: root.hexValid[]

      on this.textArea.textEdited:
        root.applyHex(this.text[])


proc connectColorPicker*(content: CodeEditorContent): ColorPickerPopup =
  ## creates the color editor popup for `content` and connects it to the editor's color-swatch-click events
  let popup = ColorPickerPopup.new()
  popup.content = content

  content.colorPickerRequested.connectTo popup, req:
    if popup.parent == nil:
      content.root.addChild(popup)
      initIfNeeded(popup)
    popup.open(req.lineI, req.startCol, req.endCol, req.globalPos)

  # close when the editor text is replaced under the popup (file reload, another file opened)
  content.root.onTick.connectTo popup:
    if popup.visibility[] == visible and
        (popup.arrangement == nil or content.arrangement != popup.arrangement):
      popup.close()

  result = popup
