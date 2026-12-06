import std/[unicode, streams, strutils, math]
import pkg/[chroma]
import pkg/sigui/properties
import ../[configuration]

# todo: use tree-splitter

type
  CodeKind* = enum
    sText

    sComment
    
    sKeyword
    sControlFlow
    sOperator
    sOperatorWord
    sFunction
    sType
    sBuiltinType
    sStringLit
    sCharLit
    sNumberLit
    sError

    sStringLitEscape
    sCharLitEscape

    sTodoComment

    sLineNumber

  NimParseState* = object
    pos: int
    last: CodeKind
    inQuote, inComment: bool
    inMultiline: bool



proc color*(sk: CodeKind): Color =
  case sk
  of sKeyword:
    colorTheme[].sKeyword
  of sOperatorWord:
    colorTheme[].sOperatorWord
  of sBuiltinType:
    colorTheme[].sBuiltinType
  of sControlFlow:
    colorTheme[].sControlFlow
  of sType:
    colorTheme[].sType
  of sStringLit, sCharLit:
    colorTheme[].sStringLit
  of sStringLitEscape, sCharLitEscape:
    colorTheme[].sStringLitEscape
  of sNumberLit:
    colorTheme[].sNumberLit
  of sFunction:
    colorTheme[].sFunction
  of sComment:
    colorTheme[].sComment
  of sTodoComment:
    colorTheme[].sTodoComment
  of sLineNumber:
    colorTheme[].sLineNumber
  of sError:
    colorTheme[].sError
  else:
    colorTheme[].sText



proc parseNimCode*(s: openArray[Rune], state: NimParseState, len = 100): tuple[segments: seq[CodeKind], state: NimParseState] =
  result.state = state
  result.segments = newSeq[CodeKind](len)

  proc parseNext(s: openArray[Rune], state: var NimParseState, res: var seq[CodeKind]) =
    template rune(s: string): Rune = static(s.runeAt(0))
    template runes(s: string): seq[Rune] = static(s.toRunes)
    
    template peek(i: int = 0): Rune =
      if state.pos + i < s.len: s[state.pos + i] else: return
    
    template skip(n: int = 1) =
      inc state.pos, n
    
    template exist(n: int): bool =
      state.pos + n < s.len
    
    template add(kind: CodeKind, llen: int = 1) =
      let i = llen
      for j in state.pos ..< state.pos + i:
        if j >= res.len: return
        res[j] = kind
      skip i
    
    template set(kind: CodeKind, p: int, len: int = 1) =
      let pp = p
      let i = len
      for j in state.pos + pp ..< state.pos + pp + i:
        res[j] = kind
    
    template ident =
      var l = 1
      
      while true:
        if not exist(l): break
        let r = peek(l)
        if (not r.isAlpha) and (r notin "0123456789_".runes): break
        inc l

      let kind =
        if peek().isUpper:
          sType

        else:
          case $s[state.pos ..< state.pos + l]
          of "func", "proc", "template", "iterator", "converter", "macro", "method",
            "addr", "asm", "bind", "concept", "const", "discard", "distinct", "enum", "export", "from",
            "import", "include", "interface", "let", "mixin", "nil", "object", "of", "out", "ptr",
            "ref", "static", "tuple", "type", "using", "var", "true", "false", "off", "on", "low", "high", "lent", "sink":
            sKeyword

          of "block", "break", "case", "continue", "defer", "do", "elif", "else", "end", "except",
            "finally", "for", "if", "raise", "return", "try", "when", "while", "yield":
            sControlFlow
          
          of "and", "as", "cast", "div", "in", "isnot", "is", "mod", "notin", "not", "or", "shl", "shr", "xor", "echo":
            sOperatorWord
          
          of "int8", "int16", "int32", "int64", "uint8", "uint16", "uint32", "uint64", "float32", "float64",
            "int", "float", "string", "bool", "byte", "uint", "seq", "set", "char", "void", "auto", "any", "pointer", "array":
            sBuiltinType
        
          elif exist(l) and (peek(l) == "(".rune or peek(l) == "\"".rune):
            sFunction
        
          else: sText
      
      add kind, l
    
    template comment =
      var l = 1
      var isTodo: bool
      var wasAlpha: bool

      template checkTodo =
        if (not wasAlpha) and (not isTodo) and (
          (peek(l).toLower == rune"t") and
          (exist(l + 1) and peek(l + 1).toLower == rune"o") and
          (exist(l + 2) and peek(l + 2).toLower == rune"d") and
          (exist(l + 3) and peek(l + 3).toLower == rune"o") and
          (exist(l + 4) and (not peek(l + 4).isAlpha))
        ):
          isTodo = true
          inc l, 4
          continue

        elif (not wasAlpha) and (not isTodo) and (
          (peek(l).toLower == rune"t") and
          (exist(l + 1) and peek(l + 1).toLower == rune"o") and
          (exist(l + 2) and peek(l + 2).isWhiteSpace) and
          (exist(l + 3) and peek(l + 3).toLower == rune"d") and
          (exist(l + 4) and peek(l + 4).toLower == rune"o") and
          (exist(l + 5) and (not peek(l + 5).isAlpha))
        ):
          isTodo = true
          inc l, 5
          continue
      
      if exist(l) and peek(l) == rune"[":  # multiline comment
        while true:
          if not exist(l): break
          checkTodo
          if (
            (peek(l) == rune"]") and
            (exist(l + 1) and peek(l + 1) == rune"#")
          ):
            inc l, 2
            break
          if (not wasAlpha) and (peek(l).isAlpha): wasAlpha = true
          inc l
      
      else:  # single line comment
        while true:
          if not exist(l): break
          checkTodo
          let r = peek(l)
          if r == "\n".rune: break
          if (not wasAlpha) and (r.isAlpha): wasAlpha = true
          inc l
      
      if isTodo: add sTodoComment, l
      else:      add sComment, l
    
    template number =
      var l = 1
      var wasDot: bool
      var wasQuote: bool
      var wasExponent: bool
      var digits = "0123456789_".runes

      if (peek(0) == rune"0") and ((peek(l) == rune"x") or (peek(l) == rune"X")) and exist(l + 1) and (peek(l + 1) in "0123456789abcdefABCDEF_".runes):
        inc l
        digits = "0123456789abcdefABCDEF_".runes
      
      elif (peek(0) == rune"0") and ((peek(l) == rune"o") or (peek(l) == rune"O")) and exist(l + 1) and (peek(l + 1) in "01234567_".runes):
        inc l
        digits = "01234567_".runes
      
      elif (peek(0) == rune"0") and ((peek(l) == rune"b") or (peek(l) == rune"B")) and exist(l + 1) and (peek(l + 1) in "01_".runes):
        inc l
        digits = "01_".runes

      while true:
        if not exist(l): break
        let r = peek(l)
        if not wasQuote and not wasExponent and peek(l) == rune"e":
          wasExponent = true
          if peek(l + 1) == rune"+" or peek(l + 1) == rune"-": inc l
        elif wasQuote:
          if (not r.isAlpha) and (r notin "0123456789_".runes):
            break
        else:
          if (not wasDot) and (r == rune"."):
            wasDot = true
          elif (not wasQuote) and (r == rune"'") and exist(l + 1) and (peek(l + 1).isAlpha):
            wasQuote = true
          elif (r notin digits):
            break
        inc l
      
      add sNumberLit, l
      # todo: errors in numbers

    template escape(r, l, onError, onEscape) {.dirty.} =
      if r == "\\".rune:
        inc l

        template nishex(i): bool = exist(l + i) and peek(l + i) in "0123456789abcdefABCDEF".runes

        if exist(l) and peek(l) in "nrt\\0'\"?abfv".runes:
          let n {.used.} = 2
          onEscape
          inc l
          continue
        
        elif exist(l) and peek(l) == rune"X":
          if nishex(1) and nishex(2):
              let n {.used.} = 4
              onEscape
              inc l, 3
              continue
          onError
        
        elif exist(l) and peek(l) == rune"u":
          if nishex(1) and nishex(2) and nishex(3) and nishex(4):
              let n {.used.} = 6
              onEscape
              inc l, 5
              continue
          onError
        
        elif exist(l) and peek(l) == rune"U":
          if nishex(1) and nishex(2) and nishex(3) and nishex(4) and nishex(5) and nishex(6) and nishex(7) and nishex(8):
              let n {.used.} = 10
              onEscape
              inc l, 9
              continue
          onError
        
        elif exist(l) and peek(l) in "012".runes:
          if exist(l + 1) and peek(l + 1) in "012345".runes:
            if exist(l + 2) and peek(l + 2) in "0123456789".runes:
              let n {.used.} = 4
              onEscape
              inc l, 3
              continue
          onError
        
        else:
          onError

    template str =
      let ignoreEscape = state.pos > 0 and peek(-1).isAlpha
      var l = 1
      var isError: bool
      var sets: seq[(CodeKind, int, int)]
      
      while true:
        if not exist(l): isError = true; break
        let r = peek(l)
        if not ignoreEscape:
          escape(r, l) do:
            sets.add (sError, l - 1, 2)
          do:
            sets.add (sStringLitEscape, l - 1, n)
        inc l
        if r == "\"".rune: break
        if r == "\n".rune: isError = true; break
      
      if isError:
        add sError, l
      else:
        add sStringLit, l
        skip -l
        for (k, p, n) in sets:
          set k, p, n
        skip l

    template pragma =
      var l = 3

      while true:
        if not exist(l): break
        if peek(l-1) == ".".rune and peek(l) == "}".rune: break
        inc l
      
      add sText, 2
      add sKeyword, l-3
      add sText, 2
  
    template multilineStr =
      var l = 1
      var isError: bool
      var sets: seq[(CodeKind, int, int)]
      var quoteCount = 0

      while true:
        if not exist(l): isError = true; break
        let r = peek(l)
        inc l
        if r == "\"".rune:
          inc quoteCount
          if quoteCount == 3: break
        else:
          quoteCount = 0
      
      if isError:
        add sError, l
      else:
        add sStringLit, l
        skip -l
        for (k, p, n) in sets:
          set k, p, n
        skip l
    
    # todo: raw strings

    template chr =
      var l = 1
      var isError: bool
      var isEscape: bool
      
      while true:
        if not exist(l): isError = true; break
        let r = peek(l)
        escape(r, l) do:
          isError = true
        do:
          if isEscape: isError = true
          isEscape = true
        inc l
        if r == rune"'": break
        if r == "\n".rune: isError = true; break
        if l > 2: isError = true
      
      if isError:
        add sError, l
      elif isEscape:
        add sStringLitEscape, l
      else:
        add sStringLit, l

    let r = peek()
    if r.isAlpha:                  ident
    elif r == rune"'":             chr
    elif r == rune"#":             comment
    elif r in "0123456789".runes:  number
    
    elif r == "\"".rune and peek(1) == r and peek(2) == r:
      multilineStr
    
    elif r == "\"".rune:           str
    elif r == "*".rune and (peek(1) == ":".rune or peek(1) == ",".rune or peek(-1).isAlpha):
      add sControlFlow
    elif r == "{".rune and peek(1) == ".".rune: pragma
    else:
      add sText
    
    # todo: operators

  
  for _ in 1..len:
    if result.state.pos > s.high: return
    s.parseNext(result.state, result.segments)


const colorLiteralHexDigits = static("0123456789abcdefABCDEF".toRunes)
const colorLiteralTrailing = static("0123456789_".toRunes)

proc colorLiteralLenAt*(s: openArray[Rune], i: int): int =
  ## rune length of a "#rgb"/"#rgba"/"#rrggbb"/"#rrggbbaa" literal starting
  ## at rune `i`, 0 when there is none; independent of the syntax parser,
  ## so colors are found post-factum everywhere, including inside strings
  if i < 0 or i >= s.len or s[i] != Rune('#'): return
  var hexLen = 0
  while hexLen < 8 and i + 1 + hexLen < s.len and
      s[i + 1 + hexLen] in colorLiteralHexDigits:
    inc hexLen
  if hexLen in {3, 4, 6, 8} and
      not (i + 1 + hexLen < s.len and
          (s[i + 1 + hexLen].isAlpha or s[i + 1 + hexLen] in colorLiteralTrailing)):
    result = hexLen + 1


proc findColorLiterals*(s: openArray[Rune]): seq[tuple[startCol, len: int]] =
  ## rune ranges of all color literals on the line, including inside strings and comments
  var i = 0
  while i < s.len:
    let l = colorLiteralLenAt(s, i)
    if l > 0:
      result.add (i, l)
      inc i, l
    else:
      inc i


proc parseColorLiteral*(text: string): Color =
  ## parses a "#rgb"/"#rgba"/"#rrggbb"/"#rrggbbaa" color literal;
  ## raises ValueError if the text is not one of those
  if text.len == 0 or text[0] != '#':
    raise newException(ValueError, "not a color literal")
  let hex = text[1 .. ^1]

  proc hexVal(c: char): int =
    if c in {'0'..'9'}: ord(c) - ord('0')
    elif c.toUpperAscii in {'A'..'F'}: ord(c.toUpperAscii) - ord('A') + 10
    else: raise newException(ValueError, "invalid hex digit in color")

  case hex.len
  of 3, 4:
    var ch: array[3, float32]
    for i in 0 ..< 3:
      ch[i] = hexVal(hex[i]).float32 / 15
    let a = if hex.len == 4: hexVal(hex[3]).float32 / 15 else: 1'f32
    color(ch[0], ch[1], ch[2], a)
  of 6, 8:
    var ch: array[3, float32]
    for i in 0 ..< 3:
      ch[i] = (hexVal(hex[2*i]) * 16 + hexVal(hex[2*i + 1])).float32 / 255
    let a = if hex.len == 8: (hexVal(hex[6]) * 16 + hexVal(hex[7])).float32 / 255 else: 1'f32
    color(ch[0], ch[1], ch[2], a)
  else:
    raise newException(ValueError, "invalid color literal length")


proc formatColorHex*(c: Color, withAlpha = false): string =
  ## formats a color as "#rrggbb" (or "#rrggbbaa" with withAlpha)
  proc hexByte(v: float32): string =
    toHex uint8(clamp(round(v * 255), 0'f32, 255'f32).int)
  result = ("#" & hexByte(c.r) & hexByte(c.g) & hexByte(c.b)).toLowerAscii
  if withAlpha:
    result.add hexByte(c.a).toLowerAscii


proc nextLineParseState*(state: NimParseState): NimParseState =
  ## returns parse state for the start of the next line (resets position, preserves multi-line flags)
  result.inQuote = state.inQuote
  result.inComment = state.inComment
  result.inMultiline = state.inMultiline
