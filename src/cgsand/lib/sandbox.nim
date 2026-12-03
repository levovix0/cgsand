{.used.}
import std/macros
import pkg/ecs except add
import pkg/[sigeo/core, chroma]
import pkg/sigeo/surfaces/[grids]
import pkg/sigui/colorutils
export ecs except add
export core, chroma, colorutils

when defined(script):
  import std/os
  static: retainTypeIds(currentSourcePath().parentDir / "typeids.txt")



type
  SourceLocation* = object
    ## hidden component, attached to every entity created with `doc.add`:
    ## the source location of the statement that generated the entity,
    ## used by the app to jump from the scene tree to the generating code

    file*: string
    line*: int
    col*: int


type
  CanvasSettings* = object
    ## global, add this to the `doc` to apply
    ## add any other global settings to an entity with CanvasSettings

    size*: V2               ## in abstract units
    mmScale*: float32 = 10  ## (paper page) millimeters per abstract unit
    autoSize*: bool = true  ## if true, `size` is ignored and calculated from document content bounds insted
    margin*: V2 = v2(0, 0)  ## extra page space around auto-sized content
    foreground*: Color = color(1, 1, 1)
    background*: Color = color(0, 0, 0, 0)


  PositionAt* = enum
    ## can be added to an entity with Text to specify which point of a text Position2 defines
    PositionAtTopLeft
    PositionAtTopRight
    PositionAtBottomLeft
    PositionAtBottomRight
    PositionAtLeft
    PositionAtRight
    PositionAtTop
    PositionAtBottom
    PositionAtCenter

  Position2* = Point2
    ## used for non-geometry objects that can be displayed (Text)


  AxisYDirection* = enum
    ## can be added to an entity with CanvasSettings, to specify if axisY is directed up (it is down by default)
    AxisYDown
    AxisYUp
  

  Transform3* = M4
    ## can be added to arbitrary transform 2D/3D object (for example, rotate text) in 3D space. Applied before Position2
  
  
  Text* = string
    ## draws text

  FontSize* = float
    ## defines height of a line of text


  Stroke* = object
    ## stroke curves
  
  Fill* = object
    ## fill closed curves


  Thickness* = float
    ## defines thickness of lines (attachable to 2d curves)
  
  PixelThickness* = float
    ## thickness of lines in pixels. Stays the same no matter how viewport transforms
  

  Hatching* = object
    ## periodic hatching for fill of closed paths/curves. Can be added to a Curve2 or Path
    angle*: float = Pi/4
    period*: float
  
  Dashing* = object
    ## periodic dashing for the stroke of paths/curves. Can be added to any kind of Curve2
    pattern*: seq[float] = @[1, 0.5, 0, 0.5]
      ## each i*2 is considered a line length, each i*2+1 is considered a space length
      ## if line length is a 0, it is considered a dot

  DashingScale* = float
    ## scale applied to the Dashing pattern, before automatic adjustments.
    ## can be added to an entity with CanvasSettings to define a default (it is 1 by default)


  DarkTheme* = bool
    ## set in cache by the app to indicate the current UI theme; scripts read this at startup

  CacheVariable* = string
    ## a name for an entity, that persists between script re-runs
  

  OwnerModule* = string


  SubWorld* = World
    ## attach to an entity with Position2 (and optionally Transform3) to render another world as a sub-canvas
    ## the sub-world is drawn at Position2 in the outer world's coordinate space
    ## the sub-world's background is transparent; its own globals (foreground, font, etc.) are used

  PolygonalSurface3* = ref Grid3
    ## ref-wrapped Grid3 for ECS component storage; use polygonalSurface3() to construct
  

  NoBounds* = object
    ## ignore this entity when calculating bounds
  
  Layer* = int
    ##The order in which worlds are drawn, 0 by default 


converter polygonalSurface3*(grid: Grid3): PolygonalSurface3 =
  new result
  result[] = grid


template add*(w: World, bodies: varargs[untyped]) =
  ## same as `ecs.add`, but attaches a hidden `SourceLocation` component
  ## with the place in the source code that generated the entity
  ## (replaces `ecs.add` for scripts: `doc.add ...` calls this)
  let src = instantiationInfo(fullPaths = true)
  discard ecs.spawn(w, bodies, SourceLocation(file: src.filename, line: src.line, col: src.column))


when defined(script) or defined(nimcheck):
  var textSizeImpl* {.exportc: "sandbox_textSizeImpl", dynlib.}: proc(text: string, fontSize: FontSize): vmath.Vec2 {.cdecl.}
  var entityBoundsImpl* {.exportc: "sandbox_entityBoundsImpl", dynlib.}: proc(world: World, eid: EntityId): Bounds2 {.cdecl.}
  var worldBoundsImpl* {.exportc: "sandbox_worldBoundsImpl", dynlib.}: proc(world: World): Bounds2 {.cdecl.}


  proc textSize*(text: string, fontSize: FontSize): V2 =
    if textSizeImpl != nil:
      let r = textSizeImpl(text, fontSize)
      return v2(r.x.Float, r.y.Float)


  proc entityBounds*(world: World, eid: EntityId): Bounds2 =
    if entityBoundsImpl != nil: return entityBoundsImpl(world, eid)

  proc worldBounds*(world: World): Bounds2 =
    if worldBoundsImpl != nil: return worldBoundsImpl(world)


  proc bounds*(world: World, eid: EntityId): Bounds2 =
    if entityBoundsImpl != nil: return entityBoundsImpl(world, eid)

  proc world*(world: World): Bounds2 =
    if worldBoundsImpl != nil: return worldBoundsImpl(world)
  
  
  var doc* {.exportc: "world_instance", dynlib.} = World()
    ## in the sandbox we have an entire World!

  var cache* {.exportc: "cache_instance", dynlib.}: ptr World
  
  var reserveCache = World()
  if cache == nil: cache = reserveCache.addr

  proc handleErrorAfterNimMain: bool {.exportc, dynlib.} =
    try: discard
    except Defect:
      echo "script defect: ", getCurrentExceptionMsg() & "\n" & getCurrentException().getStackTrace()
      result = true
    except:
      echo "script error: ", getCurrentExceptionMsg() & "\n" & getCurrentException().getStackTrace()
      result = true

  proc syncCacheFromDoc {.exportc, dynlib.} =
    if cache == nil: return
    cache[].forEach (eid: EntityId, CacheVariable, float):
      cache[].despawn(eid)
    doc.forEach (cv: CacheVariable, v: float):
      discard cache[].spawn(cv, v)
  

  var globals* = doc.spawn CanvasSettings()



const CanvasSettings_A4_Vertical* = CanvasSettings(
  size: v2(210, 297),
  mmScale: 1,
  autoSize: false,
)

const CanvasSettings_A4_Horizontal* = CanvasSettings(
  size: v2(297, 210),
  mmScale: 1,
  autoSize: false,
)



proc `[]`*[T](w: World, t: typedesc[T]): var T =
  var res: ptr T
  w.forEach (singletonValue: var T):
    res = singletonValue.addr
  if res == nil:
    ecs.add(w, T.default)
    w.forEach (singletonValue: var T):
      res = singletonValue.addr
  res[]

proc `[]=`*[T](w: World, t: typedesc[T], v: T) =
  var got = false
  w.forEach (singletonValue: var T):
    singletonValue = v
    got = true
  if not got:
    ecs.add(w, v)

proc getOrDefault*[T](w: World, t: typedesc[T], v: T): T =
  var res: ptr T
  w.forEach (singletonValue: var T):
    res = singletonValue.addr
  if res == nil:
    v
  else:
    res[]

proc mgetOrPut*[T](w: World, t: typedesc[T], v: T): var T =
  var res: ptr T
  w.forEach (singletonValue: var T):
    res = singletonValue.addr
  if res == nil:
    ecs.add(w, v)
    w.forEach (singletonValue: var T):
      res = singletonValue.addr
  res[]

template hasSingleton*[T](w: World, t: typedesc[T]): bool =
  var hasV = false
  w.forEach (t): hasV = true
  hasV



proc excl*[T](arr: var seq[T], v: T) =
  let i = arr.find(v)
  if i != -1: arr.delete i


proc `<`*(a, b: EntityId): bool = a.entityGeneration < b.entityGeneration and a.entityIndex < b.entityIndex



proc factor*(posAt: PositionAt): V2 =
  case posAt
  of PositionAtTopLeft: v2(0, 0)
  of PositionAtTopRight: v2(1, 0)
  of PositionAtBottomLeft: v2(0, 1)
  of PositionAtBottomRight: v2(1, 1)
  of PositionAtLeft: v2(0, 1/2)
  of PositionAtRight: v2(1, 1/2)
  of PositionAtTop: v2(1/2, 0)
  of PositionAtBottom: v2(1/2, 1)
  of PositionAtCenter: v2(1/2, 1/2)


proc at*(bounds: Bounds2, posAt: PositionAt): Point2 =
  let f = posAt.factor()
  let x = bounds.min.x + f.x * (bounds.max.x - bounds.min.x)
  let axisYDir = when defined(script): doc[globals, AxisYDirection] else: AxisYDown
  let y =
    if axisYDir == AxisYUp: bounds.max.y - f.y * (bounds.max.y - bounds.min.y)
    else: bounds.min.y + f.y * (bounds.max.y - bounds.min.y)
  p2(x, y)

proc left*(bounds: Bounds2): Point2 = bounds.at(PositionAtLeft)
proc right*(bounds: Bounds2): Point2 = bounds.at(PositionAtRight)
proc top*(bounds: Bounds2): Point2 = bounds.at(PositionAtTop)
proc bottom*(bounds: Bounds2): Point2 = bounds.at(PositionAtBottom)
proc topLeft*(bounds: Bounds2): Point2 = bounds.at(PositionAtTopLeft)
proc topRight*(bounds: Bounds2): Point2 = bounds.at(PositionAtTopRight)
proc bottomLeft*(bounds: Bounds2): Point2 = bounds.at(PositionAtBottomLeft)
proc bottomRight*(bounds: Bounds2): Point2 = bounds.at(PositionAtBottomRight)



proc bgColor*(doc: World): Color =
  result = color(0, 0, 0, 0)
  doc.forEach (c: CanvasSettings): return c.background

proc fgColor*(doc: World): Color =
  result = color(1, 1, 1)
  doc.forEach (c: CanvasSettings): return c.foreground

proc fontSize*(doc: World): FontSize =
  result = 1
  doc.forEach (CanvasSettings, FontSize): return the FontSize



template withDocument*(newDoc: World, body: untyped) =
  let prevDoc = doc
  doc = newDoc
  body
  doc = prevDoc



template mainModule*(body: untyped) =
  when isMainModule:
    try:
      body
    except Defect:
      echo getCurrentExceptionMsg()
      echo getCurrentException().getStackTrace()
    except:
      echo getCurrentExceptionMsg()
      echo getCurrentException().getStackTrace()


