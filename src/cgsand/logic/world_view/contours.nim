## closed contours of the 2d curves of a world

import pkg/[ecs, vmath]
import ../../lib/[sandbox, geom2d]


proc outerContours*(w: World): seq[Path2] =
  ## outer contours of all 2d curves of the world (see sigeo `outerContours`):
  ## closed loops are assembled out of the curves, split at their intersections.
  ## open curves and inner loops are not part of the result.
  ## curves of nested sub-worlds are not included
  var curves: seq[OwnedCurve2]
  w.forEach (
    curve: Curve2|(OwnedCurve2|LineSection2|CircleArc2|EllipseArc2|Path2),
    t: Transform3||dmat4(),
  ):
    if t == dmat4():
      curves.add curve.toOwnedCurve2
    else:
      curves.add curve.transform(t)
  buildIntersectionGraph(curves, 1e-6).outerContours()
