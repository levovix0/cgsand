import pkg/[shady]
import pkg/sigui/[uibase, rendering/rice_backend]
import pkg/rice/shaders
import pkg/pixie/common


type
  ShaderIcon* = ref object of RootObj
  
  UiShaderIcon* = ref object of Uiobj
    icon*: /ShaderIcon
    color*: /Color = /"#ffffff".color

  CloseButtonIcon* = ref object of ShaderIcon
  MinimizeButtonIcon* = ref object of ShaderIcon
  MaximizeButtonIcon* = ref object of ShaderIcon


template makeIcon*(Typ: untyped, body: untyped) {.dirty.} =
  method draw*(this: Typ, ctx: riceContexts.DrawContext, pos: Vec2, size: Vec2, color: Vec4) =
    let shader = ctx.makeShader:
      proc vert(gl_Position: var Vec4, ipos: Vec2, transform: Uniform[Mat4], size: Uniform[Vec2], px: Uniform[Vec2]) =
        var pos {.out.}: Vec2
        transformation(gl_Position, pos, size, px, ipos, transform.Mat4)

      proc frag(glCol: var Vec4, size: Uniform[Vec2]) =
        body

    useAndPassUniforms shader
    ctx.passTransform(shader, pos = pos, size = size)
    draw ctx.rect


method draw*(this: ShaderIcon, ctx: riceContexts.DrawContext, pos: Vec2, size: Vec2, color: Vec4) {.base.} = discard

proc draw*(this: ShaderIcon, ctx: DrawContext, pos: Vec2, size: Vec2, color: Vec4) =
  this.draw(ctx.RiceDrawContext.raw, pos, size, color)

proc draw*(this: ShaderIcon, ctx: DrawContext, area: Uiobj, color: Color) =
  this.draw(ctx.RiceDrawContext.raw, (area.globalXy + ctx.RiceDrawContext.raw.offset) * ctx.scale, area.wh * ctx.scale, color.vec4)

method drawInner*(this: UiShaderIcon, ctx: DrawContext) =
  glEnable(GlBlend)
  glBlendFuncSeparate(GlOne, GlOneMinusSrcAlpha, GlOne, GlOne)
  if this.icon[] != nil:
    this.icon[].draw(ctx, this, this.color[])
  glDisable(GlBlend)


makeIcon CloseButtonIcon:
  let p = vec2(
    pos.x / size.x * 32.0,
    pos.y / size.y * 32.0,
  )

  let a1 = vec2(9.0, 9.0)
  let b1 = vec2(22.0, 22.0)
  let ab1 = b1 - a1
  let t1 = clamp(dot(p - a1, ab1) / dot(ab1, ab1), 0.0, 1.0)
  let d1 = length(p - (a1 + ab1 * t1))

  let a2 = vec2(22.0, 9.0)
  let b2 = vec2(9.0, 22.0)
  let ab2 = b2 - a2
  let t2 = clamp(dot(p - a2, ab2) / dot(ab2, ab2), 0.0, 1.0)
  let d2 = length(p - (a2 + ab2 * t2))

  let intensity = clamp(1.0 - min(d1, d2) / 1.5, 0.0, 1.0)
  glCol = @(color) * intensity


makeIcon MinimizeButtonIcon:
  let p = vec2(
    pos.x / size.x * 32.0,
    pos.y / size.y * 32.0,
  )

  let a = vec2(9.0, (32.0 - 1.0) / 2.0 + 32.0 / 6.0)
  let b = vec2(22.0, (32.0 - 1.0) / 2.0 + 32.0 / 6.0)
  let ab = b - a
  let t = clamp(dot(p - a, ab) / dot(ab, ab), 0.0, 1.0)
  let d = length(p - (a + ab * t))

  let intensity = clamp(1.0 - d / 1.5, 0.0, 1.0)
  glCol = @(color) * intensity


method draw*(this: MaximizeButtonIcon, ctx: riceContexts.DrawContext, pos: Vec2, size: Vec2, color: Vec4) =
  let shader = ctx.makeShader:
    proc vert(gl_Position: var Vec4, ipos: Vec2, transform: Uniform[Mat4], size: Uniform[Vec2], px: Uniform[Vec2]) =
      var pos {.out.}: Vec2
      transformation(gl_Position, pos, size, px, ipos, transform.Mat4)

    proc frag(glCol: var Vec4, size: Uniform[Vec2]) =
      let p = vec2(
        pos.x / size.x * 32.0,
        pos.y / size.y * 32.0,
      ) - vec2((32.0 - 1.0) / 2.0, (32.0 - 1.0) / 2.0)

      let q = abs(p) - vec2(6.5, 6.5) + vec2(4.0, 4.0)
      let extDist = length(max(q, vec2(0.0)))
      let intDist = min(max(q.x, q.y), 0.0)
      let d = abs(extDist + intDist - 4.0)

      let intensity = clamp(1.0 - d / 1.5, 0.0, 1.0)
      glCol = @(color) * intensity

  useAndPassUniforms shader
  ctx.passTransform(shader, pos = pos, size = size)
  draw ctx.rect


# --- CPU-drawn icons ---
# todo: use svg instead

proc antialiasedIcon(sz: int32, thickness: float32, color: Color, combinedDist: proc(p: Vec2): float32): Image =
  ## paints pixels of an icon defined by `combinedDist` returning the distance
  ## to the nearest drawn line (positive outside)
  let image = newImage(sz, sz)
  for y in 0..<sz:
    for x in 0..<sz:
      let idx = y * sz + x
      let p = vec2(x.float, y.float)
      let intensity = 1.0 - clamp(abs(combinedDist(p)) / thickness, 0.0, 1.0)
      if intensity > 0.0:
        let alpha = color.a * intensity
        image.data[idx] = rgbx(
          uint8(color.r * alpha * 255.0),
          uint8(color.g * alpha * 255.0),
          uint8(color.b * alpha * 255.0),
          uint8(alpha * 255.0),
        )
  return image

proc sdRoundBox(p, b: Vec2, r: float32): float32 =
  ## SDF for a rounded rectangle centered at (0,0), with half-dimensions b and radius r
  let q = abs(p) - b + vec2(r, r)
  min(max(q.x, q.y), 0.0'f32) + length(max(q, vec2(0.0'f32, 0.0'f32))) - r

proc sdSegment(p, a, b: Vec2): float32 =
  ## SDF for a segment from a to b
  let pa = p - a
  let ba = b - a
  let h = clamp(dot(pa, ba) / dot(ba, ba), 0.0'f32, 1.0'f32)
  length(pa - ba * h)

proc filesIcon*(scale: float32, color: Color = color(1, 1, 1)): Image =
  ## VS Code style explorer icon: two sheets with rounded corners and a bent edge
  let sz = (32 * scale).round.int32
  let thickness = 1.6 * scale
  let s = scale

  # Parameters for the front sheet
  let fMin = vec2(10.0 * s, 5.0 * s)
  let fMax = vec2(25.0 * s, 24.0 * s)
  let fCenter = (fMin + fMax) * 0.5'f32
  let fHalf = (fMax - fMin) * 0.5'f32
  let radius = 2.2 * s
  let foldSize = 5.5 * s # Size of the bent corner

  # The back sheet is offset to the left and down relative to the front
  let offset = vec2(-3.5 * s, 3.5 * s)
  let bCenter = fCenter + offset

  proc combinedDist(p: Vec2): float32 =
    # Front sheet (cut the top-right corner with a diagonal plane)
    let boxFront = sdRoundBox(p - fCenter, fHalf, radius)
    # Cut normal at 45 degrees: (1, -1) / sqrt(2)
    let cutPlane = ((p.x - (fMax.x - foldSize)) - (p.y - fMin.y)) * 0.70710678'f32
    let frontShape = max(boxFront, cutPlane)
    let frontOutline = abs(frontShape)

    # Corner fold lines (inner corner)
    let corner = vec2(fMax.x - foldSize, fMin.y + foldSize)
    let foldH = sdSegment(p, vec2(fMax.x - foldSize, fMin.y), corner)
    let foldV = sdSegment(p, corner, vec2(fMax.x, fMin.y + foldSize))
    let foldLines = min(foldH, foldV)

    # Back sheet (cutting the area overlapped by the front sheet, considering the line thickness)
    let boxBack = sdRoundBox(p - bCenter, fHalf, radius)
    let backOutline = max(abs(boxBack), -(frontShape - thickness * 0.85'f32))

    min(min(frontOutline, foldLines), backOutline)

  result = antialiasedIcon(sz, thickness, color, combinedDist)

proc sceneTreeIcon*(scale: float32, color: Color = color(1, 1, 1)): Image =
  ## Icon for a build tree (Outline / Hierarchy)
  let sz = (32 * scale).round.int32
  let thickness = 1.6 * scale
  let s = scale
  let r = 1.2 * s

  proc combinedDist(p: Vec2): float32 =
    # Root node (top rectangle)
    let rootBox = abs(sdRoundBox(p - vec2(12.5 * s, 7.5 * s), vec2(5.5 * s, 2.2 * s), r))

    # Child nodes (shifted to the right)
    let child1 = abs(sdRoundBox(p - vec2(19.5 * s, 16.0 * s), vec2(6.0 * s, 2.2 * s), r))
    let child2 = abs(sdRoundBox(p - vec2(19.5 * s, 24.5 * s), vec2(6.0 * s, 2.2 * s), r))

    # Tree connecting lines (trunk and branches)
    let trunk = sdSegment(p, vec2(9.5 * s, 9.7 * s), vec2(9.5 * s, 24.5 * s))
    let branch1 = sdSegment(p, vec2(9.5 * s, 16.0 * s), vec2(13.5 * s, 16.0 * s))
    let branch2 = sdSegment(p, vec2(9.5 * s, 24.5 * s), vec2(13.5 * s, 24.5 * s))

    let nodes = min(rootBox, min(child1, child2))
    let lines = min(trunk, min(branch1, branch2))
    min(nodes, lines)

  result = antialiasedIcon(sz, thickness, color, combinedDist)
